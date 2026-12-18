import Foundation

/// Parsed inline assistant directive emitted by OpenAI Codex runtimes
/// (e.g. `::browser-complete{title="..."}`, `::code-comment{...}`, `::automation-update{...}`).
public struct CodexDirective: Equatable, Sendable {
    public let name: String
    public let attributes: [String: String]
    public let rawLine: String

    public init(name: String, attributes: [String: String], rawLine: String) {
        self.name = name
        self.attributes = attributes
        self.rawLine = rawLine
    }
}

/// Presentation-ready summary derived from a parsed `CodexDirective`.
public struct RenderedCodexDirective: Equatable, Sendable {
    public let icon: String
    public let title: String
    public let detail: String?

    public init(icon: String, title: String, detail: String? = nil) {
        self.icon = icon
        self.title = title
        self.detail = detail
    }
}

/// Safe parser & renderer for Codex's internal `::directive{...}` leaf syntax so raw
/// protocol markup never leaks verbatim into the user-visible Markdown stream.
public enum CodexDirectiveParser: Sendable {
    private static let exactNames: Set<String> = [
        "browser-complete",
        "computer-complete",
        "code-comment",
        "automation-update",
    ]

    private static let supportedPrefixes: [String] = [
        "browser-",
        "computer-",
    ]

    private static func isSupportedDirectiveName(_ name: String) -> Bool {
        if exactNames.contains(name) { return true }
        return supportedPrefixes.contains(where: { name.hasPrefix($0) && name.count > $0.count })
    }

    private static func isDirectiveNameChar(_ ch: Character) -> Bool {
        guard ch.isASCII else { return false }
        return (ch >= "a" && ch <= "z") || (ch >= "0" && ch <= "9") || ch == "-"
    }

    private static func isDirectiveNameStart(_ ch: Character) -> Bool {
        ch.isASCII && ch >= "a" && ch <= "z"
    }

    /// Parses a standalone single-line Codex directive such as
    /// `::browser-complete{title="已完成复核用量与工具卡片"}`.
    public static func parseLine(_ line: String) -> CodexDirective? {
        let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.hasPrefix("::"), !trimmed.contains("\n") else { return nil }

        let afterPrefix = trimmed.dropFirst(2)
        guard let braceIdx = afterPrefix.firstIndex(of: "{") else { return nil }
        guard trimmed.hasSuffix("}") else { return nil }

        let name = String(afterPrefix[..<braceIdx])
        guard !name.isEmpty,
              let first = name.first, isDirectiveNameStart(first),
              name.allSatisfy(isDirectiveNameChar),
              isSupportedDirectiveName(name)
        else {
            return nil
        }

        let bodyStart = afterPrefix.index(after: braceIdx)
        let bodyEnd = afterPrefix.index(before: afterPrefix.endIndex)
        guard bodyStart <= bodyEnd else { return nil }

        let rawAttributes = String(afterPrefix[bodyStart..<bodyEnd])
        guard let attributes = parseAttributes(rawAttributes) else { return nil }

        return CodexDirective(name: name, attributes: attributes, rawLine: trimmed)
    }

    /// Returns true when the trailing streaming line looks like an incomplete Codex directive
    /// (e.g. `::` or `::browser-comp` or `::browser-complete{title="...`) so partial markup is
    /// suppressed until the line finishes or diverges.
    public static func isIncompleteStreamingDirectiveLine(_ line: String) -> Bool {
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty, !trimmed.contains("\n") else { return false }
        if parseLine(trimmed) != nil { return false }
        guard trimmed.hasPrefix("::") else { return false }

        let rest = trimmed.dropFirst(2)
        if rest.isEmpty {
            return true
        }

        if let braceIdx = rest.firstIndex(of: "{") {
            let name = String(rest[..<braceIdx])
            guard !name.isEmpty,
                  let first = name.first, isDirectiveNameStart(first),
                  name.allSatisfy(isDirectiveNameChar),
                  isSupportedDirectiveName(name)
            else {
                return false
            }
            return !trimmed.hasSuffix("}")
        }

        let partialName = String(rest)
        guard let first = partialName.first, isDirectiveNameStart(first),
              partialName.allSatisfy(isDirectiveNameChar)
        else {
            return false
        }

        if isSupportedDirectiveName(partialName) {
            return true
        }
        return exactNames.contains(where: { $0.hasPrefix(partialName) })
            || supportedPrefixes.contains(where: { $0.hasPrefix(partialName) || partialName.hasPrefix($0) })
    }

    /// If every non-empty line in `text` is a standalone completion directive (`browser-complete`
    /// or `computer-complete`), returns the concise combined title string; otherwise `nil`.
    public static func parseStandaloneCompletion(_ text: String) -> String? {
        let lines = text.components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        guard !lines.isEmpty else { return nil }

        var titles: [String] = []
        for line in lines {
            guard let directive = parseLine(line),
                  directive.name == "browser-complete" || directive.name == "computer-complete"
            else {
                return nil
            }
            if let title = directive.attributes["title"]?.trimmingCharacters(in: .whitespacesAndNewlines),
               !title.isEmpty
            {
                titles.append(title)
            }
        }
        return titles.isEmpty ? "Browser task completed" : titles.joined(separator: " · ")
    }

    /// Maps a parsed Codex directive into UI-ready icon, title, and optional detail text.
    public static func renderInfo(for directive: CodexDirective) -> RenderedCodexDirective {
        let titleAttr = directive.attributes["title"]?.trimmingCharacters(in: .whitespacesAndNewlines)
        switch directive.name {
        case "browser-complete", "computer-complete":
            let title = (titleAttr?.isEmpty == false) ? titleAttr! : "已完成"
            return RenderedCodexDirective(icon: "checkmark.circle.fill", title: title, detail: nil)

        case "code-comment":
            let title = (titleAttr?.isEmpty == false) ? titleAttr! : "Code Comment"
            var detailParts: [String] = []
            if let file = directive.attributes["file"]?.trimmingCharacters(in: .whitespacesAndNewlines),
               !file.isEmpty
            {
                let start = directive.attributes["start"]?.trimmingCharacters(in: .whitespacesAndNewlines)
                let end = directive.attributes["end"]?.trimmingCharacters(in: .whitespacesAndNewlines)
                if let start, !start.isEmpty {
                    if let end, !end.isEmpty, end != start {
                        detailParts.append("\(file):\(start)-\(end)")
                    } else {
                        detailParts.append("\(file):\(start)")
                    }
                } else {
                    detailParts.append(file)
                }
            }
            if let body = directive.attributes["body"]?.trimmingCharacters(in: .whitespacesAndNewlines),
               !body.isEmpty
            {
                detailParts.append(body)
            }
            return RenderedCodexDirective(
                icon: "text.bubble",
                title: title,
                detail: detailParts.isEmpty ? nil : detailParts.joined(separator: " — ")
            )

        case "automation-update":
            let nameAttr = directive.attributes["name"]?.trimmingCharacters(in: .whitespacesAndNewlines)
            let modeAttr = directive.attributes["mode"]?.trimmingCharacters(in: .whitespacesAndNewlines)
            let title = (nameAttr?.isEmpty == false ? nameAttr : nil)
                ?? (modeAttr?.isEmpty == false ? modeAttr : nil)
                ?? "Automation"
            var detailParts: [String] = []
            for key in ["status", "rrule", "prompt"] {
                if let val = directive.attributes[key]?.trimmingCharacters(in: .whitespacesAndNewlines),
                   !val.isEmpty
                {
                    detailParts.append(val)
                }
            }
            return RenderedCodexDirective(
                icon: "clock.arrow.circlepath",
                title: title,
                detail: detailParts.isEmpty ? nil : detailParts.joined(separator: " · ")
            )

        default:
            let title = (titleAttr?.isEmpty == false) ? titleAttr! : directive.name
            let bodyAttr = directive.attributes["body"]?.trimmingCharacters(in: .whitespacesAndNewlines)
            let msgAttr = directive.attributes["message"]?.trimmingCharacters(in: .whitespacesAndNewlines)
            let detail = (bodyAttr?.isEmpty == false ? bodyAttr : nil)
                ?? (msgAttr?.isEmpty == false ? msgAttr : nil)
            return RenderedCodexDirective(icon: "globe", title: title, detail: detail)
        }
    }

    // MARK: - Attribute Parser

    private static func parseAttributes(_ raw: String) -> [String: String]? {
        var attrs: [String: String] = [:]
        var idx = raw.startIndex

        func skipWhitespaceAndCommas() {
            while idx < raw.endIndex && (raw[idx].isWhitespace || raw[idx] == ",") {
                idx = raw.index(after: idx)
            }
        }

        skipWhitespaceAndCommas()
        while idx < raw.endIndex {
            let keyStart = idx
            while idx < raw.endIndex && (raw[idx].isLetter || raw[idx].isNumber || raw[idx] == "_" || raw[idx] == "-") {
                idx = raw.index(after: idx)
            }
            let key = String(raw[keyStart..<idx])
            guard !key.isEmpty else { return nil }

            while idx < raw.endIndex && raw[idx].isWhitespace {
                idx = raw.index(after: idx)
            }

            guard idx < raw.endIndex && raw[idx] == "=" else {
                // Boolean shorthand attribute
                attrs[key] = "true"
                skipWhitespaceAndCommas()
                continue
            }
            idx = raw.index(after: idx) // skip '='

            while idx < raw.endIndex && raw[idx].isWhitespace {
                idx = raw.index(after: idx)
            }

            guard idx < raw.endIndex else { return nil }
            let quote = raw[idx]
            if quote == "\"" || quote == "'" {
                idx = raw.index(after: idx)
                var value = ""
                var closed = false
                while idx < raw.endIndex {
                    let ch = raw[idx]
                    if ch == "\\" {
                        let nextIdx = raw.index(after: idx)
                        if nextIdx < raw.endIndex {
                            let escaped = raw[nextIdx]
                            switch escaped {
                            case "\"": value.append("\"")
                            case "'": value.append("'")
                            case "\\": value.append("\\")
                            case "n": value.append("\n")
                            case "t": value.append("\t")
                            case "r": value.append("\r")
                            default: value.append(escaped)
                            }
                            idx = raw.index(after: nextIdx)
                            continue
                        }
                        return nil
                    }
                    if ch == quote {
                        idx = raw.index(after: idx)
                        closed = true
                        break
                    }
                    value.append(ch)
                    idx = raw.index(after: idx)
                }
                guard closed else { return nil }
                attrs[key] = value
            } else {
                let valStart = idx
                while idx < raw.endIndex && !raw[idx].isWhitespace && raw[idx] != "," {
                    idx = raw.index(after: idx)
                }
                let value = String(raw[valStart..<idx])
                guard !value.isEmpty else { return nil }
                attrs[key] = value
            }

            skipWhitespaceAndCommas()
        }

        return attrs
    }
}
