import Darwin
import Foundation

/// Evaluates user-configured command prefix whitelists for `ACPPermissionMode.auto` ("智能自动")
/// across both Codex (`item/commandExecution/requestApproval`) and Antigravity ACP
/// (`session/request_permission`), and extracts clean reusable prefixes when users click
/// "Always Allow" on an approval card.
public enum CommandWhitelistApprovalPolicy {
    private static let shellBinaries: Set<String> = ["sh", "bash", "zsh"]
    private static let shellInlineFlags: Set<String> = ["-c", "-lc", "-cl"]

    /// Read-only filter commands allowed on the right-hand side of a pipe when the upstream
    /// command already matched the user's whitelist.
    private static let safePipeFilters: Set<String> = [
        "head", "tail", "grep", "rg", "jq", "wc", "sort", "uniq", "cat", "cut", "tr", "less", "more",
    ]

    /// Generic shells/interpreters that should never be auto-suggested as a bare 1-token prefix
    /// when clicking "Always Allow", to prevent accidentally whitelisting arbitrary code execution.
    private static let unsafeBarePrefixBinaries: Set<String> = [
        "sh", "bash", "zsh", "fish", "csh", "tcsh", "dash",
        "python", "python3", "node", "bun", "deno", "php", "ruby", "perl", "osascript",
        "env", "sudo", "xargs", "eval", "exec", "nohup", "caffeinate",
    ]

    /// Normalizes raw whitelist entries (trimming, skipping blank/comment lines, collapsing spaces, deduplicating).
    public static func normalizePrefixes(_ raw: [String]) -> [String] {
        var seen: Set<String> = []
        var result: [String] = []
        for entry in raw {
            let trimmed = entry.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty, !trimmed.hasPrefix("#") else { continue }
            let tokens = tokenizePrefixRule(trimmed)
            guard !tokens.isEmpty else { continue }
            let normalized = tokens.joined(separator: " ")
            if seen.insert(normalized).inserted {
                result.append(normalized)
            }
        }
        return result
    }

    /// Parses a multi-line text editor value into normalized whitelist prefixes.
    public static func parsePrefixesText(_ text: String) -> [String] {
        normalizePrefixes(text.components(separatedBy: .newlines))
    }

    /// Evaluates whether a command execution approval request is fully covered by `allowedPrefixes`.
    /// Rejects shell injection constructs (`$(...)`, backticks, background `&`, process substitution)
    /// and rejects any chained command not covered by the whitelist (except leading `cd` and safe
    /// read-only pipe filters). Output redirections are only permitted to `/dev/null` or inside
    /// `taskWorkingDirectory`.
    public static func canAutoApproveCommand(
        commandValue: JSONValue?,
        cwdPath: String?,
        taskWorkingDirectory: URL,
        allowedPrefixes: [String]
    ) -> Bool {
        let rules = normalizePrefixes(allowedPrefixes).map(tokenizePrefixRule).filter { !$0.isEmpty }
        guard !rules.isEmpty, let commandValue else { return false }

        let initialCwd = resolveInitialCwd(cwdPath: cwdPath, taskWorkingDirectory: taskWorkingDirectory)
        guard let script = extractScript(from: commandValue) else { return false }

        switch script {
        case let .argv(argv):
            let stmt = ParsedStatement(tokens: argv, outputRedirs: [], isPipeRight: false)
            var cwd = initialCwd
            var matchedWhitelist = false
            guard validateStatement(
                stmt,
                rules: rules,
                effectiveCwd: &cwd,
                taskWorkingDirectory: taskWorkingDirectory,
                matchedWhitelist: &matchedWhitelist
            ) else {
                return false
            }
            return matchedWhitelist

        case let .shell(rawScript):
            guard let statements = parseShellStatements(rawScript) else { return false }
            var cwd = initialCwd
            var matchedWhitelist = false
            for stmt in statements {
                if stmt.tokens.isEmpty && stmt.outputRedirs.isEmpty { continue }
                guard validateStatement(
                    stmt,
                    rules: rules,
                    effectiveCwd: &cwd,
                    taskWorkingDirectory: taskWorkingDirectory,
                    matchedWhitelist: &matchedWhitelist
                ) else {
                    return false
                }
            }
            return matchedWhitelist
        }
    }

    /// Extracts a clean, reusable command prefix (stripping `/bin/zsh -lc`, leading `cd`, inline env vars,
    /// and executable directory paths) suitable for persisting into `autoApproveCommandPrefixes`.
    public static func suggestPrefix(from commandValue: JSONValue?) -> String? {
        guard let commandValue, let script = extractScript(from: commandValue) else { return nil }

        let firstTokens: [String]?
        switch script {
        case let .argv(argv):
            firstTokens = stripInlineEnvAssignments(argv)
        case let .shell(rawScript):
            guard let statements = parseShellStatements(rawScript) else { return nil }
            var candidate: [String]?
            for stmt in statements {
                let stripped = stripInlineEnvAssignments(stmt.tokens)
                guard !stripped.isEmpty else { continue }
                if stripped[0] == "cd" { continue }
                candidate = stripped
                break
            }
            firstTokens = candidate
        }

        guard let tokens = firstTokens, !tokens.isEmpty else { return nil }
        let binary = URL(fileURLWithPath: tokens[0]).lastPathComponent
        guard isValidCommandName(binary) else { return nil }

        if tokens.count >= 2, isCleanSubcommandToken(tokens[1]) {
            return "\(binary) \(tokens[1])"
        }

        if unsafeBarePrefixBinaries.contains(binary.lowercased()) {
            return nil
        }
        return binary
    }

    // MARK: - Validation Helpers

    private enum ExtractedScript {
        case argv([String])
        case shell(String)
    }

    private struct ParsedStatement {
        var tokens: [String]
        var outputRedirs: [String]
        var isPipeRight: Bool
    }

    private static func extractScript(from commandValue: JSONValue) -> ExtractedScript? {
        switch commandValue {
        case let .array(items):
            var argv: [String] = []
            for item in items {
                guard case let .string(s) = item else { return nil }
                argv.append(s)
            }
            guard !argv.isEmpty else { return nil }
            let base = URL(fileURLWithPath: argv[0]).lastPathComponent
            if argv.count == 3, shellBinaries.contains(base), shellInlineFlags.contains(argv[1]) {
                return .shell(argv[2])
            }
            return .argv(argv)

        case let .string(raw):
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { return nil }
            if let unwrapped = tryUnwrapOuterShellCommand(trimmed) {
                return .shell(unwrapped)
            }
            return .shell(trimmed)

        default:
            return nil
        }
    }

    private static func validateStatement(
        _ stmt: ParsedStatement,
        rules: [[String]],
        effectiveCwd: inout URL,
        taskWorkingDirectory: URL,
        matchedWhitelist: inout Bool
    ) -> Bool {
        // Validate any output redirections stay within `/dev/null` or `taskWorkingDirectory`.
        for redir in stmt.outputRedirs {
            guard isSafeOutputRedirection(redir, cwd: effectiveCwd, taskWorkingDirectory: taskWorkingDirectory) else {
                return false
            }
        }

        let tokens = stripInlineEnvAssignments(stmt.tokens)
        guard !tokens.isEmpty else { return false }

        let binary = URL(fileURLWithPath: tokens[0]).lastPathComponent
        if binary == "cd" {
            guard tokens.count <= 2 else { return false }
            if tokens.count == 2 {
                let target = (tokens[1] as NSString).expandingTildeInPath
                if target.hasPrefix("/") {
                    effectiveCwd = URL(fileURLWithPath: target, isDirectory: true).standardizedFileURL
                } else {
                    effectiveCwd = effectiveCwd.appendingPathComponent(target, isDirectory: true).standardizedFileURL
                }
            }
            return true
        }

        var normalizedTokens = tokens
        normalizedTokens[0] = binary

        if rules.contains(where: { matchesRule($0, tokens: normalizedTokens) }) {
            matchedWhitelist = true
            return true
        }

        if stmt.isPipeRight, safePipeFilters.contains(binary) {
            return true
        }

        return false
    }

    private static func matchesRule(_ rule: [String], tokens: [String]) -> Bool {
        guard !rule.isEmpty, tokens.count >= rule.count else { return false }
        let ruleBin = URL(fileURLWithPath: rule[0]).lastPathComponent
        guard tokens[0] == ruleBin else { return false }
        for idx in 1..<rule.count {
            if tokens[idx] != rule[idx] { return false }
        }
        return true
    }

    private static func stripInlineEnvAssignments(_ tokens: [String]) -> [String] {
        var idx = 0
        while idx < tokens.count && isInlineEnvAssignment(tokens[idx]) {
            idx += 1
        }
        return Array(tokens[idx...])
    }

    private static func isInlineEnvAssignment(_ token: String) -> Bool {
        guard let eq = token.firstIndex(of: "="), eq > token.startIndex else { return false }
        let key = token[..<eq]
        guard let first = key.first, first.isLetter || first == "_" else { return false }
        return key.allSatisfy { $0.isLetter || $0.isNumber || $0 == "_" }
    }

    private static func isValidCommandName(_ name: String) -> Bool {
        guard !name.isEmpty, name.count <= 64 else { return false }
        return name.allSatisfy { $0.isLetter || $0.isNumber || $0 == "-" || $0 == "_" || $0 == "." }
    }

    private static func isCleanSubcommandToken(_ token: String) -> Bool {
        guard token.count >= 2, token.count <= 24 else { return false }
        guard let first = token.first, first.isLetter else { return false }
        return token.allSatisfy { $0.isLetter || $0.isNumber || $0 == "-" || $0 == "_" }
    }

    private static func tokenizePrefixRule(_ raw: String) -> [String] {
        raw.split(whereSeparator: { $0 == " " || $0 == "\t" }).map(String.init)
    }

    private static func resolveInitialCwd(cwdPath: String?, taskWorkingDirectory: URL) -> URL {
        if let raw = cwdPath?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty {
            let expanded = (raw as NSString).expandingTildeInPath
            if expanded.hasPrefix("/") {
                return URL(fileURLWithPath: expanded, isDirectory: true).standardizedFileURL
            }
            return taskWorkingDirectory.appendingPathComponent(expanded, isDirectory: true).standardizedFileURL
        }
        return taskWorkingDirectory.standardizedFileURL
    }

    private static func isSafeOutputRedirection(_ rawPath: String, cwd: URL, taskWorkingDirectory: URL) -> Bool {
        let trimmed = rawPath.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !trimmed.contains("\0") else { return false }
        if trimmed == "/dev/null" { return true }
        if trimmed.contains("*") || trimmed.contains("?") || trimmed.contains("[") || trimmed.contains("{") {
            return false
        }
        let expanded = (trimmed as NSString).expandingTildeInPath
        let candidate: URL = expanded.hasPrefix("/")
            ? URL(fileURLWithPath: expanded).standardizedFileURL
            : cwd.appendingPathComponent(expanded).standardizedFileURL
        let resolvedCandidate = resolveExistingAncestors(of: candidate)
        let resolvedTask = resolveExistingAncestors(of: taskWorkingDirectory.standardizedFileURL)
        return resolvedCandidate.path.hasPrefix(resolvedTask.path + "/")
    }

    private static func resolveExistingAncestors(of standardizedURL: URL) -> URL {
        let fm = FileManager.default
        var current = standardizedURL.standardizedFileURL
        var trailing: [String] = []

        while current.path != "/" {
            var st = stat()
            if lstat(current.path, &st) == 0 || fm.fileExists(atPath: current.path) {
                var resolved = current.resolvingSymlinksInPath().standardizedFileURL
                for comp in trailing.reversed() {
                    resolved.appendPathComponent(comp)
                }
                return resolved.standardizedFileURL
            }
            trailing.append(current.lastPathComponent)
            let parent = current.deletingLastPathComponent().standardizedFileURL
            if parent.path == current.path { break }
            current = parent
        }
        var resolved = current.resolvingSymlinksInPath().standardizedFileURL
        for comp in trailing.reversed() {
            resolved.appendPathComponent(comp)
        }
        return resolved.standardizedFileURL
    }

    // MARK: - Shell Unwrapping & Safe Statement Lexer

    private static func tryUnwrapOuterShellCommand(_ raw: String) -> String? {
        let chars = Array(raw)
        var i = 0
        var tokens: [String] = []

        while i < chars.count {
            while i < chars.count && (chars[i] == " " || chars[i] == "\t") { i += 1 }
            if i >= chars.count { break }

            let c = chars[i]
            if c == ";" || c == "|" || c == "&" || c == "<" || c == ">" || c == "\n" || c == "(" || c == ")" || c == "`" || c == "$" {
                return nil
            }

            var token = ""
            while i < chars.count {
                let ch = chars[i]
                if ch == " " || ch == "\t" { break }
                if ch == ";" || ch == "|" || ch == "&" || ch == "<" || ch == ">" || ch == "\n" || ch == "(" || ch == ")" || ch == "`" || ch == "$" {
                    return nil
                }
                if ch == "'" {
                    i += 1
                    while i < chars.count && chars[i] != "'" {
                        token.append(chars[i])
                        i += 1
                    }
                    guard i < chars.count, chars[i] == "'" else { return nil }
                    i += 1
                } else if ch == "\"" {
                    i += 1
                    while i < chars.count && chars[i] != "\"" {
                        if chars[i] == "\\" {
                            guard i + 1 < chars.count else { return nil }
                            let next = chars[i + 1]
                            if next == "\"" || next == "\\" || next == "$" || next == "`" || next == "\n" {
                                if next != "\n" { token.append(next) }
                                i += 2
                                continue
                            }
                            token.append("\\")
                            token.append(next)
                            i += 2
                            continue
                        }
                        if chars[i] == "`" || chars[i] == "$" { return nil }
                        token.append(chars[i])
                        i += 1
                    }
                    guard i < chars.count, chars[i] == "\"" else { return nil }
                    i += 1
                } else if ch == "\\" {
                    guard i + 1 < chars.count else { return nil }
                    token.append(chars[i + 1])
                    i += 2
                } else {
                    token.append(ch)
                    i += 1
                }
            }
            tokens.append(token)
            if tokens.count > 3 { return nil }
        }

        guard tokens.count == 3 else { return nil }
        let base = URL(fileURLWithPath: tokens[0]).lastPathComponent
        guard shellBinaries.contains(base), shellInlineFlags.contains(tokens[1]) else {
            return nil
        }
        return tokens[2]
    }

    private static func parseShellStatements(_ script: String) -> [ParsedStatement]? {
        let chars = Array(script)
        var i = 0
        var statements: [ParsedStatement] = []
        var currentTokens: [String] = []
        var currentOutRedirs: [String] = []
        var currentIsPipeRight = false

        func flushStatement(nextIsPipeRight: Bool) {
            if !currentTokens.isEmpty || !currentOutRedirs.isEmpty {
                statements.append(ParsedStatement(
                    tokens: currentTokens,
                    outputRedirs: currentOutRedirs,
                    isPipeRight: currentIsPipeRight
                ))
            }
            currentTokens = []
            currentOutRedirs = []
            currentIsPipeRight = nextIsPipeRight
        }

        func readWord() -> String? {
            while i < chars.count && (chars[i] == " " || chars[i] == "\t") { i += 1 }
            guard i < chars.count else { return nil }
            let startC = chars[i]
            if startC == ";" || startC == "|" || startC == "&" || startC == "<" || startC == ">" || startC == "\n" || startC == "(" || startC == ")" {
                return nil
            }
            var word = ""
            var sawQuotedEmpty = false
            while i < chars.count {
                let ch = chars[i]
                if ch == " " || ch == "\t" || ch == ";" || ch == "|" || ch == "&" || ch == "<" || ch == ">" || ch == "\n" {
                    break
                }
                if ch == "(" || ch == ")" || ch == "`" || ch == "$" {
                    return nil
                }
                if ch == "'" {
                    i += 1
                    let startQuote = i
                    while i < chars.count && chars[i] != "'" {
                        word.append(chars[i])
                        i += 1
                    }
                    guard i < chars.count, chars[i] == "'" else { return nil }
                    if i == startQuote { sawQuotedEmpty = true }
                    i += 1
                } else if ch == "\"" {
                    i += 1
                    let startQuote = i
                    while i < chars.count && chars[i] != "\"" {
                        if chars[i] == "\\" {
                            guard i + 1 < chars.count else { return nil }
                            let next = chars[i + 1]
                            if next == "\"" || next == "\\" || next == "$" || next == "`" || next == "\n" {
                                if next != "\n" { word.append(next) }
                                i += 2
                                continue
                            }
                            word.append("\\")
                            word.append(next)
                            i += 2
                            continue
                        }
                        if chars[i] == "`" || chars[i] == "$" { return nil }
                        word.append(chars[i])
                        i += 1
                    }
                    guard i < chars.count, chars[i] == "\"" else { return nil }
                    if i == startQuote { sawQuotedEmpty = true }
                    i += 1
                } else if ch == "\\" {
                    guard i + 1 < chars.count else { return nil }
                    let next = chars[i + 1]
                    if next == "\n" {
                        i += 2
                        continue
                    }
                    word.append(next)
                    i += 2
                } else {
                    word.append(ch)
                    i += 1
                }
            }
            return (word.isEmpty && !sawQuotedEmpty) ? nil : word
        }

        while i < chars.count {
            let ch = chars[i]
            if ch == " " || ch == "\t" || ch == "\r" {
                i += 1
                continue
            }
            if ch == "#" && currentTokens.isEmpty && currentOutRedirs.isEmpty {
                while i < chars.count && chars[i] != "\n" { i += 1 }
                continue
            }
            if ch == "\n" || ch == ";" {
                flushStatement(nextIsPipeRight: false)
                i += 1
                continue
            }
            if ch == "&" {
                if i + 1 < chars.count && chars[i + 1] == "&" {
                    flushStatement(nextIsPipeRight: false)
                    i += 2
                    continue
                }
                if i + 1 < chars.count && chars[i + 1] == ">" {
                    i += 2
                    if i < chars.count && chars[i] == ">" { i += 1 }
                    guard let target = readWord() else { return nil }
                    currentOutRedirs.append(target)
                    continue
                }
                // Reject background execution `&`
                return nil
            }
            if ch == "|" {
                if i + 1 < chars.count && chars[i + 1] == "|" {
                    flushStatement(nextIsPipeRight: false)
                    i += 2
                    continue
                }
                flushStatement(nextIsPipeRight: true)
                i += 1
                continue
            }
            // Reject process substitution / subshells / command substitution
            if ch == "(" || ch == ")" || ch == "`" || ch == "$" {
                return nil
            }
            // Handle fd redirections like `2>&1`, `1>&2`, `2>/dev/null`, `2>>file`
            if (ch == "1" || ch == "2"), i + 1 < chars.count, chars[i + 1] == ">" {
                i += 2
                if i < chars.count && chars[i] == "&" {
                    i += 1
                    guard i < chars.count, (chars[i] == "1" || chars[i] == "2") else { return nil }
                    i += 1
                    continue
                }
                if i < chars.count && chars[i] == ">" { i += 1 }
                guard let target = readWord() else { return nil }
                currentOutRedirs.append(target)
                continue
            }
            if ch == ">" {
                i += 1
                if i < chars.count && chars[i] == ">" { i += 1 }
                if i < chars.count && chars[i] == "&" {
                    i += 1
                    guard i < chars.count, (chars[i] == "1" || chars[i] == "2") else { return nil }
                    i += 1
                    continue
                }
                guard let target = readWord() else { return nil }
                currentOutRedirs.append(target)
                continue
            }
            if ch == "<" {
                // Reject input redirections / heredocs / process substitution `<(...)`
                return nil
            }

            guard let word = readWord() else { return nil }
            currentTokens.append(word)
        }

        flushStatement(nextIsPipeRight: false)
        return statements
    }
}
