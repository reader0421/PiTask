import Darwin
import Foundation

/// Evaluates whether a Codex `item/commandExecution/requestApproval` or `item/fileChange/requestApproval`
/// request strictly prepares or executes temporary scripts/files inside the current task's `<taskDir>/scratch/`
/// directory, allowing `ACPPermissionMode.auto` ("智能自动") to approve it without human interruption.
public enum CodexScratchApprovalPolicy {
    private static let shellBinaries: Set<String> = ["sh", "bash", "zsh"]
    private static let shellInlineFlags: Set<String> = ["-c", "-lc", "-cl"]

    private static let allowedInlineEnvKeys: Set<String> = [
        "PATH", "TZ", "LANG", "TERM", "UMASK",
        "NO_COLOR", "FORCE_COLOR", "CI",
        "PYTHONUNBUFFERED", "PYTHONDONTWRITEBYTECODE", "PYTHONIOENCODING", "PYTHONUTF8",
    ]

    private static let interpreterNames: Set<String> = [
        "python", "python3", "php", "node", "bun", "sh", "bash", "zsh", "ruby", "perl",
    ]

    public static func canAutoApproveFileChange(
        grantRoot: String?,
        changes: JSONValue?,
        taskWorkingDirectory: URL
    ) -> Bool {
        let ctx = PathContext(taskWorkingDirectory: taskWorkingDirectory, disallowedBinaryRoots: [])
        var sawTarget = false

        if let root = grantRoot?.trimmingCharacters(in: .whitespacesAndNewlines), !root.isEmpty {
            guard ctx.isScratchRootOrInside(root, cwd: taskWorkingDirectory) else { return false }
            sawTarget = true
        }

        if case let .array(items) = changes {
            for item in items {
                guard case let .object(obj) = item,
                      case let .string(path) = obj["path"],
                      !path.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                else {
                    return false
                }
                guard ctx.isStrictlyInsideScratch(path, cwd: taskWorkingDirectory) else {
                    return false
                }
                sawTarget = true
            }
        }

        return sawTarget
    }

    public static func canAutoApproveCommand(
        commandValue: JSONValue?,
        cwdPath: String?,
        taskWorkingDirectory: URL,
        disallowedBinaryRoots: [String] = []
    ) -> Bool {
        guard let commandValue else { return false }
        let ctx = PathContext(
            taskWorkingDirectory: taskWorkingDirectory,
            disallowedBinaryRoots: disallowedBinaryRoots
        )

        let initialCwd: URL = {
            if let raw = cwdPath?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty {
                let expanded = (raw as NSString).expandingTildeInPath
                if expanded.hasPrefix("/") {
                    return URL(fileURLWithPath: expanded, isDirectory: true)
                }
                return taskWorkingDirectory.appendingPathComponent(expanded, isDirectory: true)
            }
            return taskWorkingDirectory
        }()

        switch commandValue {
        case let .array(items):
            var argv: [String] = []
            for item in items {
                guard case let .string(s) = item else { return false }
                argv.append(s)
            }
            guard !argv.isEmpty else { return false }
            let binBase = URL(fileURLWithPath: argv[0]).lastPathComponent
            if argv.count == 3, shellBinaries.contains(binBase), shellInlineFlags.contains(argv[1]) {
                return evaluateShellScript(argv[2], initialCwd: initialCwd, ctx: ctx)
            }
            var cwd = initialCwd
            var hasScratchOp = false
            let stmt = ParsedStatement(tokens: argv, outputRedirs: [], inputRedirs: [], hasQuotedHeredoc: false)
            guard validateStatement(stmt, effectiveCwd: &cwd, hasScratchOp: &hasScratchOp, ctx: ctx) else {
                return false
            }
            return hasScratchOp

        case let .string(raw):
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { return false }
            if let unwrapped = tryUnwrapOuterShellCommand(trimmed) {
                return evaluateShellScript(unwrapped, initialCwd: initialCwd, ctx: ctx)
            }
            return evaluateShellScript(trimmed, initialCwd: initialCwd, ctx: ctx)

        default:
            return false
        }
    }

    // MARK: - Path Resolution & Escape Protection

    private struct PathContext {
        let taskRoot: URL
        let scratchRoot: URL
        let disallowedBinaryRoots: [URL]

        init(taskWorkingDirectory: URL, disallowedBinaryRoots: [String]) {
            let resolvedTask = Self.resolveExistingAncestors(of: taskWorkingDirectory.standardizedFileURL)
            self.taskRoot = resolvedTask
            self.scratchRoot = Self.resolveExistingAncestors(
                of: taskWorkingDirectory.appendingPathComponent("scratch", isDirectory: true).standardizedFileURL
            )
            self.disallowedBinaryRoots = disallowedBinaryRoots
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty }
                .map { Self.resolveExistingAncestors(of: URL(fileURLWithPath: $0).standardizedFileURL) }
                .filter { $0.path != resolvedTask.path }
        }

        /// Resolves symlinks along all existing path prefixes while preserving not-yet-created trailing segments,
        /// and rejects dangling symlinks at the leaf if `lstat` shows a symbolic link whose target cannot be resolved
        /// inside the expected root.
        static func resolveExistingAncestors(of standardizedURL: URL) -> URL {
            let fm = FileManager.default
            var current = standardizedURL.standardizedFileURL
            var trailing: [String] = []

            while current.path != "/" {
                var st = stat()
                if lstat(current.path, &st) == 0 {
                    var resolved = current.resolvingSymlinksInPath().standardizedFileURL
                    for comp in trailing.reversed() {
                        resolved.appendPathComponent(comp)
                    }
                    return resolved.standardizedFileURL
                }
                if fm.fileExists(atPath: current.path) {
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

        func canonicalURL(for rawPath: String, relativeTo cwd: URL) -> URL? {
            let trimmed = rawPath.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty, !trimmed.contains("\0") else { return nil }
            let expanded = (trimmed as NSString).expandingTildeInPath
            let baseResolved = Self.resolveExistingAncestors(of: cwd.standardizedFileURL)
            let candidate: URL
            if expanded.hasPrefix("/") {
                candidate = URL(fileURLWithPath: expanded).standardizedFileURL
            } else {
                candidate = baseResolved.appendingPathComponent(expanded).standardizedFileURL
            }
            return Self.resolveExistingAncestors(of: candidate)
        }

        func isStrictlyInsideScratch(_ rawPath: String, cwd: URL) -> Bool {
            guard !containsGlobCharacters(rawPath),
                  let url = canonicalURL(for: rawPath, relativeTo: cwd),
                  url.path.hasPrefix(scratchRoot.path + "/"),
                  !hasSymlinkInsideScratch(url)
            else { return false }
            return true
        }

        func isScratchRootOrInside(_ rawPath: String, cwd: URL) -> Bool {
            guard !containsGlobCharacters(rawPath),
                  let url = canonicalURL(for: rawPath, relativeTo: cwd),
                  (url.path == scratchRoot.path || url.path.hasPrefix(scratchRoot.path + "/")),
                  !hasSymlinkInsideScratch(url)
            else { return false }
            return true
        }

        /// Rejects both live and dangling symlinks anywhere at or under `<taskRoot>/scratch`.
        private func hasSymlinkInsideScratch(_ candidate: URL) -> Bool {
            var current = candidate.standardizedFileURL
            while current.path.count >= scratchRoot.path.count && current.path.hasPrefix(scratchRoot.path) {
                var st = stat()
                if lstat(current.path, &st) == 0, (st.st_mode & S_IFMT) == S_IFLNK {
                    return true
                }
                if current.path == scratchRoot.path { break }
                let parent = current.deletingLastPathComponent().standardizedFileURL
                if parent.path == current.path { break }
                current = parent
            }
            return false
        }

        func isInsideTaskRoot(_ rawPath: String, cwd: URL, allowGlobs: Bool = false) -> Bool {
            let target: String
            if allowGlobs, containsGlobCharacters(rawPath) {
                guard !rawPath.contains("..") else { return false }
                let prefix = rawPath.prefix { $0 != "*" && $0 != "?" && $0 != "[" }
                let cleaned = String(prefix).trimmingCharacters(in: CharacterSet(charactersIn: "/"))
                target = cleaned.isEmpty ? "." : cleaned
            } else {
                guard !containsGlobCharacters(rawPath) else { return false }
                target = rawPath
            }
            guard let url = canonicalURL(for: target, relativeTo: cwd) else { return false }
            return url.path == taskRoot.path || url.path.hasPrefix(taskRoot.path + "/")
        }

        func isAllowedInterpreterBinary(_ cmd: String, cwd: URL) -> Bool {
            guard !containsGlobCharacters(cmd) else { return false }
            if !cmd.contains("/") {
                return true
            }
            // Reject relative interpreter paths like `./python3` unless inside `scratch/`
            guard cmd.hasPrefix("/") else {
                return isStrictlyInsideScratch(cmd, cwd: cwd)
            }
            guard let resolved = canonicalURL(for: cmd, relativeTo: cwd) else { return false }
            if resolved.path.hasPrefix(scratchRoot.path + "/") {
                return true
            }
            if resolved.path == taskRoot.path || resolved.path.hasPrefix(taskRoot.path + "/") {
                return false
            }
            for root in disallowedBinaryRoots {
                if resolved.path == root.path || resolved.path.hasPrefix(root.path + "/") {
                    return false
                }
            }
            return true
        }

        private func containsGlobCharacters(_ s: String) -> Bool {
            s.contains("*") || s.contains("?") || s.contains("[") || s.contains("{")
        }
    }

    // MARK: - Shell Unwrapping & Statement Lexer

    private struct ParsedStatement {
        var tokens: [String]
        var outputRedirs: [String]
        var inputRedirs: [String]
        var hasQuotedHeredoc: Bool
    }

    /// Unwraps `/bin/zsh -lc '...'` or `/bin/bash -c "..."` when there are no outer chained commands
    /// and no outer command substitutions.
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
                if ch == " " || ch == "\t" {
                    break
                }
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
                        if chars[i] == "`" { return nil }
                        if chars[i] == "$" {
                            if !matchesAllowedPathVar(chars, at: i) {
                                return nil
                            }
                        }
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

    private static func matchesAllowedPathVar(_ chars: [Character], at dollarIdx: Int) -> Bool {
        let rest = String(chars[dollarIdx...])
        if rest.hasPrefix("${PATH}") {
            return true
        }
        if rest.hasPrefix("$PATH") {
            let afterIdx = dollarIdx + 5
            if afterIdx >= chars.count { return true }
            let next = chars[afterIdx]
            return !next.isLetter && !next.isNumber && next != "_"
        }
        return false
    }

    private static func evaluateShellScript(_ script: String, initialCwd: URL, ctx: PathContext) -> Bool {
        guard let statements = parseShellStatements(script) else { return false }
        var effectiveCwd = initialCwd
        var hasScratchOp = false

        for stmt in statements {
            if stmt.tokens.isEmpty && stmt.outputRedirs.isEmpty && stmt.inputRedirs.isEmpty && !stmt.hasQuotedHeredoc {
                continue
            }
            guard validateStatement(stmt, effectiveCwd: &effectiveCwd, hasScratchOp: &hasScratchOp, ctx: ctx) else {
                return false
            }
        }
        return hasScratchOp
    }

    private static func parseShellStatements(_ script: String) -> [ParsedStatement]? {
        let chars = Array(script)
        var i = 0
        var statements: [ParsedStatement] = []

        var currentTokens: [String] = []
        var currentOutRedirs: [String] = []
        var currentInRedirs: [String] = []
        var currentHasQuotedHeredoc = false
        var pendingHeredocs: [(delim: String, stripTabs: Bool)] = []

        func flushStatement() {
            if !currentTokens.isEmpty || !currentOutRedirs.isEmpty || !currentInRedirs.isEmpty || currentHasQuotedHeredoc {
                statements.append(ParsedStatement(
                    tokens: currentTokens,
                    outputRedirs: currentOutRedirs,
                    inputRedirs: currentInRedirs,
                    hasQuotedHeredoc: currentHasQuotedHeredoc
                ))
            }
            currentTokens = []
            currentOutRedirs = []
            currentInRedirs = []
            currentHasQuotedHeredoc = false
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
                if ch == "(" || ch == ")" || ch == "`" {
                    return nil
                }
                if ch == "$" {
                    guard matchesAllowedPathVar(chars, at: i) else { return nil }
                    if i + 1 < chars.count && chars[i + 1] == "{" {
                        word.append("${PATH}")
                        i += 7
                    } else {
                        word.append("$PATH")
                        i += 5
                    }
                    continue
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
                        if chars[i] == "`" { return nil }
                        if chars[i] == "$" {
                            guard matchesAllowedPathVar(chars, at: i) else { return nil }
                            if i + 1 < chars.count && chars[i + 1] == "{" {
                                word.append("${PATH}")
                                i += 7
                            } else {
                                word.append("$PATH")
                                i += 5
                            }
                            continue
                        }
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

        func consumePendingHeredocs() -> Bool {
            for heredoc in pendingHeredocs {
                var matched = false
                while i < chars.count {
                    let lineStart = i
                    while i < chars.count && chars[i] != "\n" { i += 1 }
                    var line = String(chars[lineStart..<i])
                    if line.hasSuffix("\r") { line.removeLast() }
                    if i < chars.count && chars[i] == "\n" { i += 1 }
                    if heredoc.stripTabs {
                        while line.first == "\t" { line.removeFirst() }
                    }
                    if line == heredoc.delim {
                        matched = true
                        break
                    }
                }
                if !matched { return false }
            }
            pendingHeredocs.removeAll()
            return true
        }

        while i < chars.count {
            let ch = chars[i]
            if ch == " " || ch == "\t" || ch == "\r" {
                i += 1
                continue
            }
            if ch == "#" && currentTokens.isEmpty && currentOutRedirs.isEmpty && currentInRedirs.isEmpty {
                while i < chars.count && chars[i] != "\n" { i += 1 }
                continue
            }
            if ch == "\n" {
                i += 1
                flushStatement()
                if !pendingHeredocs.isEmpty {
                    guard consumePendingHeredocs() else { return nil }
                }
                continue
            }
            if ch == ";" {
                i += 1
                flushStatement()
                continue
            }
            if ch == "|" {
                // Reject `||` fallback chains; allow simple `|` only when both stages pass validation
                if i + 1 < chars.count && chars[i + 1] == "|" {
                    return nil
                }
                i += 1
                flushStatement()
                continue
            }
            if ch == "(" || ch == ")" || ch == "`" {
                return nil
            }
            if ch == "&" {
                if i + 1 < chars.count && chars[i + 1] == "&" {
                    i += 2
                    flushStatement()
                    continue
                }
                if i + 1 < chars.count && chars[i + 1] == ">" {
                    i += 2
                    if i < chars.count && chars[i] == ">" { i += 1 }
                    guard let target = readWord() else { return nil }
                    currentOutRedirs.append(target)
                    continue
                }
                // Backgrounding `&` is disallowed
                return nil
            }

            // Redirections with optional fd prefix `1>` / `2>`
            if (ch == "1" || ch == "2"),
               i + 1 < chars.count,
               chars[i + 1] == ">",
               (i == 0 || chars[i - 1] == " " || chars[i - 1] == "\t" || chars[i - 1] == ";" || chars[i - 1] == "\n" || chars[i - 1] == "|")
            {
                i += 2
                if i < chars.count && chars[i] == "&" {
                    i += 1
                    guard i < chars.count && (chars[i] == "1" || chars[i] == "2") else { return nil }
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
                if i < chars.count && chars[i] == "&" {
                    i += 1
                    guard i < chars.count && (chars[i] == "1" || chars[i] == "2") else { return nil }
                    i += 1
                    continue
                }
                if i < chars.count && chars[i] == ">" { i += 1 }
                guard let target = readWord() else { return nil }
                currentOutRedirs.append(target)
                continue
            }

            if ch == "<" {
                if i + 1 < chars.count && chars[i + 1] == "<" {
                    i += 2
                    var stripTabs = false
                    if i < chars.count && chars[i] == "-" {
                        stripTabs = true
                        i += 1
                    }
                    // Reject `<<<` here-strings (which expand variables/command substitutions)
                    if i < chars.count && chars[i] == "<" {
                        return nil
                    }
                    while i < chars.count && (chars[i] == " " || chars[i] == "\t") { i += 1 }
                    // Require single-quoted `'DELIM'` so the shell performs zero expansion inside the heredoc body
                    guard i < chars.count, chars[i] == "'" else { return nil }
                    i += 1
                    var delim = ""
                    while i < chars.count && chars[i] != "'" {
                        let dc = chars[i]
                        guard dc.isLetter || dc.isNumber || dc == "_" else { return nil }
                        delim.append(dc)
                        i += 1
                    }
                    guard !delim.isEmpty, i < chars.count, chars[i] == "'" else { return nil }
                    i += 1
                    pendingHeredocs.append((delim: delim, stripTabs: stripTabs))
                    currentHasQuotedHeredoc = true
                    continue
                }
                i += 1
                guard let target = readWord() else { return nil }
                currentInRedirs.append(target)
                continue
            }

            guard let word = readWord() else { return nil }
            currentTokens.append(word)
        }

        if !pendingHeredocs.isEmpty {
            return nil
        }
        flushStatement()
        return statements
    }

    // MARK: - Statement Allowlist Validation

    private static func validateStatement(
        _ stmt: ParsedStatement,
        effectiveCwd: inout URL,
        hasScratchOp: inout Bool,
        ctx: PathContext
    ) -> Bool {
        // 1. Validate all redirections first
        for outTarget in stmt.outputRedirs {
            if outTarget == "/dev/null" { continue }
            guard ctx.isStrictlyInsideScratch(outTarget, cwd: effectiveCwd) else {
                return false
            }
        }
        for inTarget in stmt.inputRedirs {
            if inTarget == "/dev/null" { continue }
            guard ctx.isInsideTaskRoot(inTarget, cwd: effectiveCwd) else {
                return false
            }
        }

        var tokens = stmt.tokens
        // 2. Strip leading safe `KEY=VALUE` assignments
        while let first = tokens.first, let eqIdx = first.firstIndex(of: "="), eqIdx != first.startIndex {
            let key = String(first[..<eqIdx])
            guard isAllowedEnvKey(key) else { return false }
            tokens.removeFirst()
        }
        guard !tokens.isEmpty else { return false }

        // Optional `env` / `/usr/bin/env` prefix
        let firstBase = URL(fileURLWithPath: tokens[0]).lastPathComponent
        if firstBase == "env" && (tokens[0] == "env" || tokens[0] == "/usr/bin/env") {
            tokens.removeFirst()
            while let next = tokens.first {
                if let eqIdx = next.firstIndex(of: "="), eqIdx != next.startIndex {
                    let key = String(next[..<eqIdx])
                    guard isAllowedEnvKey(key) else { return false }
                    tokens.removeFirst()
                } else {
                    break
                }
            }
            guard !tokens.isEmpty else { return false }
        }

        let cmd = tokens[0]
        let args = Array(tokens.dropFirst())
        let base = URL(fileURLWithPath: cmd).lastPathComponent

        // 3a. Direct execution of a script located strictly inside `<taskDir>/scratch/`
        if (cmd.hasPrefix("./") || cmd.hasPrefix("scratch/") || cmd.hasPrefix("/")),
           ctx.isStrictlyInsideScratch(cmd, cwd: effectiveCwd)
        {
            hasScratchOp = true
            return true
        }

        // 3b. Known script interpreter running a script file inside `<taskDir>/scratch/`
        if interpreterNames.contains(base) {
            guard !stmt.hasQuotedHeredoc,
                  ctx.isAllowedInterpreterBinary(cmd, cwd: effectiveCwd),
                  validateInterpreterArgs(interpreter: base, args: args, cwd: effectiveCwd, ctx: ctx)
            else {
                return false
            }
            hasScratchOp = true
            return true
        }

        // 3c. Scratch preparation helpers
        switch base {
        case "cd":
            guard cmd == "cd", args.count == 1,
                  ctx.isInsideTaskRoot(args[0], cwd: effectiveCwd),
                  let nextCwd = ctx.canonicalURL(for: args[0], relativeTo: effectiveCwd)
            else { return false }
            effectiveCwd = nextCwd
            return true

        case "umask":
            guard cmd == "umask", args.count == 1,
                  !args[0].isEmpty,
                  args[0].allSatisfy({ $0 >= "0" && $0 <= "7" })
            else { return false }
            return true

        case "mkdir":
            guard cmd == "mkdir" || cmd == "/bin/mkdir" else { return false }
            var paths: [String] = []
            for arg in args {
                if arg.hasPrefix("-") {
                    let flags = arg.dropFirst()
                    guard !flags.isEmpty, flags.allSatisfy({ $0 == "p" || $0 == "v" }) else { return false }
                } else {
                    paths.append(arg)
                }
            }
            guard !paths.isEmpty,
                  paths.allSatisfy({ ctx.isScratchRootOrInside($0, cwd: effectiveCwd) })
            else { return false }
            hasScratchOp = true
            return true

        case "chmod":
            guard cmd == "chmod" || cmd == "/bin/chmod" else { return false }
            guard args.count >= 2 else { return false }
            let mode = args[0]
            let validOctal = (3...4).contains(mode.count) && mode.allSatisfy({ $0 >= "0" && $0 <= "7" })
            let validSymbolic = mode.range(of: #"^[ugoa]*[+-][rwxX]+$"#, options: .regularExpression) != nil
            guard validOctal || validSymbolic else { return false }
            let targets = Array(args.dropFirst())
            guard targets.allSatisfy({ ctx.isStrictlyInsideScratch($0, cwd: effectiveCwd) }) else { return false }
            hasScratchOp = true
            return true

        case "cat":
            guard cmd == "cat" || cmd == "/bin/cat",
                  stmt.hasQuotedHeredoc,
                  (args.isEmpty || args == ["-"]),
                  stmt.outputRedirs.contains(where: { $0 != "/dev/null" && ctx.isStrictlyInsideScratch($0, cwd: effectiveCwd) })
            else { return false }
            hasScratchOp = true
            return true

        case "rm", "unlink":
            guard cmd == base || cmd == "/bin/\(base)" else { return false }
            var paths: [String] = []
            for arg in args {
                if arg == "--" { continue }
                if arg.hasPrefix("-") {
                    guard base == "rm" else { return false }
                    let flags = arg.dropFirst()
                    guard !flags.isEmpty, flags.allSatisfy({ $0 == "f" || $0 == "r" || $0 == "R" || $0 == "v" }) else {
                        return false
                    }
                } else {
                    paths.append(arg)
                }
            }
            guard !paths.isEmpty,
                  paths.allSatisfy({ ctx.isStrictlyInsideScratch($0, cwd: effectiveCwd) })
            else { return false }
            hasScratchOp = true
            return true

        // 3d. Benign read-only tail inspection commands often chained after a scratch script
        case "date", "pwd", "true":
            guard cmd == base || cmd == "/bin/\(base)" || cmd == "/usr/bin/\(base)" else { return false }
            if base == "pwd" || base == "true" {
                return args.isEmpty
            }
            return args.allSatisfy { $0.hasPrefix("+") || $0 == "-u" }

        case "ls", "du", "wc", "head", "tail", "stat":
            guard cmd == base || cmd == "/bin/\(base)" || cmd == "/usr/bin/\(base)" else { return false }
            var i = 0
            while i < args.count {
                let arg = args[i]
                if arg == "-n" || arg == "-c" || arg == "-d" || arg == "-f" {
                    i += 2
                    continue
                }
                if arg.hasPrefix("-") {
                    i += 1
                    continue
                }
                guard ctx.isInsideTaskRoot(arg, cwd: effectiveCwd, allowGlobs: true) else {
                    return false
                }
                i += 1
            }
            return true

        default:
            return false
        }
    }

    private static func isAllowedEnvKey(_ key: String) -> Bool {
        if allowedInlineEnvKeys.contains(key) { return true }
        if key.hasPrefix("LC_") && key.dropFirst(3).allSatisfy({ $0.isLetter || $0 == "_" }) {
            return true
        }
        return false
    }

    private static func validateInterpreterArgs(
        interpreter: String,
        args: [String],
        cwd: URL,
        ctx: PathContext
    ) -> Bool {
        guard !args.isEmpty else { return false }
        var idx = 0

        switch interpreter {
        case "python", "python3":
            let safeShortChars: Set<Character> = ["B", "u", "E", "s", "S", "I", "O", "q", "v"]
            while idx < args.count {
                let arg = args[idx]
                if arg == "-W" || arg == "-X" {
                    guard idx + 1 < args.count else { return false }
                    idx += 2
                    continue
                }
                if arg == "-m" {
                    guard idx + 2 < args.count, args[idx + 1] == "py_compile" else { return false }
                    let targets = Array(args[(idx + 2)...])
                    return targets.allSatisfy { ctx.isStrictlyInsideScratch($0, cwd: cwd) }
                }
                if arg.hasPrefix("-") {
                    let flags = arg.dropFirst()
                    guard !flags.isEmpty, flags.allSatisfy({ safeShortChars.contains($0) }) else {
                        return false
                    }
                    idx += 1
                    continue
                }
                return ctx.isStrictlyInsideScratch(arg, cwd: cwd)
            }
            return false

        case "php":
            while idx < args.count {
                let arg = args[idx]
                if arg == "-l" || arg == "-n" {
                    idx += 1
                    continue
                }
                if arg == "-d" {
                    guard idx + 1 < args.count else { return false }
                    let kv = args[idx + 1].lowercased()
                    if kv.contains("auto_prepend_file") || kv.contains("auto_append_file") {
                        return false
                    }
                    idx += 2
                    continue
                }
                if arg == "-f" {
                    guard idx + 1 < args.count else { return false }
                    return ctx.isStrictlyInsideScratch(args[idx + 1], cwd: cwd)
                }
                if arg.hasPrefix("-") {
                    return false
                }
                return ctx.isStrictlyInsideScratch(arg, cwd: cwd)
            }
            return false

        case "node", "bun":
            if interpreter == "bun", args[idx] == "run" {
                idx += 1
            }
            let safeFlags: Set<String> = [
                "--no-warnings", "--trace-warnings", "--experimental-strip-types", "--check",
            ]
            while idx < args.count {
                let arg = args[idx]
                if safeFlags.contains(arg) || (interpreter == "node" && arg == "-c") {
                    idx += 1
                    continue
                }
                if arg.hasPrefix("-") {
                    return false
                }
                return ctx.isStrictlyInsideScratch(arg, cwd: cwd)
            }
            return false

        case "sh", "bash", "zsh":
            let safeShortChars: Set<Character> = ["e", "u", "x", "n"]
            let safeOpts: Set<String> = ["pipefail", "errexit", "nounset", "xtrace"]
            while idx < args.count {
                let arg = args[idx]
                if arg == "-o" || arg == "-euo" {
                    guard idx + 1 < args.count, safeOpts.contains(args[idx + 1]) else { return false }
                    idx += 2
                    continue
                }
                if arg.hasPrefix("-") {
                    let flags = arg.dropFirst()
                    guard !flags.isEmpty, flags.allSatisfy({ safeShortChars.contains($0) }) else {
                        return false
                    }
                    idx += 1
                    continue
                }
                return ctx.isStrictlyInsideScratch(arg, cwd: cwd)
            }
            return false

        case "ruby", "perl":
            while idx < args.count {
                let arg = args[idx]
                if arg == "-w" || arg == "-c" {
                    idx += 1
                    continue
                }
                if arg.hasPrefix("-") {
                    return false
                }
                return ctx.isStrictlyInsideScratch(arg, cwd: cwd)
            }
            return false

        default:
            return false
        }
    }
}
