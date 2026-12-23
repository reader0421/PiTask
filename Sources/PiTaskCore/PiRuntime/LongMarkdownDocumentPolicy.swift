import Foundation

/// Pure policy and O(1)-bounded preview extractor for collapsing very long Markdown
/// assistant outputs into a lightweight document entry in the conversation stream.
public struct LongMarkdownSummary: Sendable, Equatable {
    public let title: String
    public let preview: String
    public let characterCount: Int
    public let lineCount: Int

    public init(title: String, preview: String, characterCount: Int, lineCount: Int) {
        self.title = title
        self.preview = preview
        self.characterCount = characterCount
        self.lineCount = lineCount
    }
}

public enum LongMarkdownDocumentPolicy {
    /// Collapse when UTF-8 size reaches 6,000 bytes (~2,000 CJK chars or ~6,000 ASCII chars)
    /// or when the document reaches 55 lines.
    public static let utf8ByteThreshold = 6_000
    public static let lineCountThreshold = 55

    /// Fast O(N) byte-level check without allocating line arrays or parsing Markdown.
    public static func shouldCollapse(_ text: String) -> Bool {
        let utf8 = text.utf8
        if utf8.count >= utf8ByteThreshold {
            return true
        }
        var lines = 1
        for byte in utf8 where byte == 0x0A {
            lines += 1
            if lines >= lineCountThreshold {
                return true
            }
        }
        return false
    }

    /// Extracts a lightweight title, short plain-text preview, and stats without
    /// parsing the full Markdown AST. Only inspects the leading prefix for title/preview.
    public static func summarize(_ text: String, fallbackTitle: String = "Markdown Document") -> LongMarkdownSummary {
        let utf8 = text.utf8
        var lines = 1
        for byte in utf8 where byte == 0x0A {
            lines += 1
        }
        let charCount = text.count

        // Inspect only the leading prefix (~1,600 chars) so huge documents summarize in <0.1ms.
        let prefixLimit = 1_600
        let prefix = charCount > prefixLimit ? String(text.prefix(prefixLimit)) : text
        let rawLines = prefix.split(separator: "\n", omittingEmptySubsequences: false)

        var extractedTitle: String?
        var previewLines: [String] = []
        var inCodeFence = false

        for rawLine in rawLines {
            let trimmed = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.hasPrefix("```") || trimmed.hasPrefix("~~~") {
                inCodeFence.toggle()
                continue
            }
            if trimmed.isEmpty { continue }

            if extractedTitle == nil, !inCodeFence, trimmed.hasPrefix("#") {
                let heading = stripLeadingHashes(trimmed)
                if !heading.isEmpty {
                    extractedTitle = truncate(stripInlineNoise(heading), maxChars: 72)
                    continue
                }
            }

            if !inCodeFence, isHorizontalRule(trimmed) { continue }

            let cleaned = stripInlineNoise(stripLeadingHashes(trimmed))
            if cleaned.isEmpty { continue }

            if extractedTitle == nil {
                extractedTitle = truncate(cleaned, maxChars: 72)
            } else if previewLines.count < 3 {
                previewLines.append(cleaned)
                if previewLines.joined(separator: " ").count >= 180 {
                    break
                }
            } else {
                break
            }
        }

        let title = extractedTitle?.isEmpty == false ? extractedTitle! : fallbackTitle
        let preview = truncate(previewLines.joined(separator: " "), maxChars: 180)
        return LongMarkdownSummary(
            title: title,
            preview: preview,
            characterCount: charCount,
            lineCount: lines
        )
    }

    private static func stripLeadingHashes(_ line: String) -> String {
        var s = line
        while s.hasPrefix("#") { s.removeFirst() }
        return s.trimmingCharacters(in: .whitespaces)
    }

    private static func isHorizontalRule(_ line: String) -> Bool {
        let compact = line.replacingOccurrences(of: " ", with: "")
        guard compact.count >= 3 else { return false }
        return compact.allSatisfy { $0 == "-" || $0 == "*" || $0 == "_" }
    }

    private static func stripInlineNoise(_ line: String) -> String {
        var s = line
        for token in ["**", "__", "`", "~~"] {
            s = s.replacingOccurrences(of: token, with: "")
        }
        if s.hasPrefix("> ") { s = String(s.dropFirst(2)) }
        else if s.hasPrefix("- ") || s.hasPrefix("* ") { s = String(s.dropFirst(2)) }
        return s.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func truncate(_ text: String, maxChars: Int) -> String {
        guard text.count > maxChars else { return text }
        return String(text.prefix(maxChars)).trimmingCharacters(in: .whitespacesAndNewlines) + "…"
    }
}
