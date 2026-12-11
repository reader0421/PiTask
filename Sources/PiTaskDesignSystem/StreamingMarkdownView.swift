import AppKit
import SwiftUI

/// Pure native SwiftUI streaming Markdown renderer modeled after Claude Desktop / ChatGPT / Codex:
/// clean editorial typography (14pt prose, generous line spacing, headings, blockquotes, lists, and fenced code blocks).
public struct StreamingMarkdownView: View {
    public let markdown: String

    public init(_ markdown: String) {
        self.markdown = markdown
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            ForEach(Array(Self.parseBlocks(markdown).enumerated()), id: \.offset) { _, block in
                switch block {
                case let .heading(level, text):
                    InlineMarkdownText(
                        text: text,
                        font: headingFont(for: level)
                    )
                    .padding(.top, level <= 2 ? 6 : 3)

                case let .blockquote(text):
                    HStack(alignment: .top, spacing: 10) {
                        RoundedRectangle(cornerRadius: 1.5)
                            .fill(PiTaskTheme.accent.opacity(0.6))
                            .frame(width: 3)
                        InlineMarkdownText(text: text, font: .system(size: 13.5))
                            .foregroundStyle(.secondary)
                    }
                    .padding(.vertical, 2)

                case let .bullet(text):
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Text("•")
                            .font(.system(size: 14, weight: .bold))
                            .foregroundStyle(.secondary)
                        InlineMarkdownText(text: text, font: .system(size: 14))
                    }
                    .padding(.leading, 4)

                case let .numbered(prefix, text):
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        Text(prefix)
                            .font(.system(size: 13.5, weight: .medium).monospacedDigit())
                            .foregroundStyle(.secondary)
                        InlineMarkdownText(text: text, font: .system(size: 14))
                    }
                    .padding(.leading, 4)

                case .divider:
                    Rectangle()
                        .fill(PiTaskTheme.subtleBorder)
                        .frame(height: 1)
                        .padding(.vertical, 4)

                case let .prose(text):
                    InlineMarkdownText(text: text, font: .system(size: 14))

                case let .code(language, code):
                    CodeFenceBlockView(language: language, code: code)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func headingFont(for level: Int) -> Font {
        switch level {
        case 1: return .system(size: 18, weight: .bold)
        case 2: return .system(size: 16, weight: .semibold)
        default: return .system(size: 14.5, weight: .semibold)
        }
    }

    private enum MarkdownBlock {
        case heading(level: Int, text: String)
        case blockquote(String)
        case bullet(String)
        case numbered(prefix: String, text: String)
        case divider
        case prose(String)
        case code(language: String, code: String)
    }

    private static func parseBlocks(_ source: String) -> [MarkdownBlock] {
        var blocks: [MarkdownBlock] = []
        let lines = source.components(separatedBy: "\n")
        var inCode = false
        var codeLang = ""
        var codeLines: [String] = []
        var proseLines: [String] = []

        func flushProse() {
            let joined = proseLines.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
            if !joined.isEmpty {
                blocks.append(.prose(joined))
            }
            proseLines.removeAll(keepingCapacity: true)
        }

        for line in lines {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix("```") {
                if !inCode {
                    flushProse()
                    inCode = true
                    codeLang = String(trimmed.dropFirst(3)).trimmingCharacters(in: .whitespaces)
                    codeLines.removeAll(keepingCapacity: true)
                } else {
                    blocks.append(.code(language: codeLang, code: codeLines.joined(separator: "\n")))
                    inCode = false
                    codeLang = ""
                    codeLines.removeAll(keepingCapacity: true)
                }
                continue
            }

            if inCode {
                codeLines.append(line)
                continue
            }

            if trimmed.isEmpty {
                flushProse()
                continue
            }

            if trimmed == "---" || trimmed == "***" {
                flushProse()
                blocks.append(.divider)
            } else if trimmed.hasPrefix("### ") {
                flushProse()
                blocks.append(.heading(level: 3, text: String(trimmed.dropFirst(4))))
            } else if trimmed.hasPrefix("## ") {
                flushProse()
                blocks.append(.heading(level: 2, text: String(trimmed.dropFirst(3))))
            } else if trimmed.hasPrefix("# ") {
                flushProse()
                blocks.append(.heading(level: 1, text: String(trimmed.dropFirst(2))))
            } else if trimmed.hasPrefix("> ") {
                flushProse()
                blocks.append(.blockquote(String(trimmed.dropFirst(2))))
            } else if trimmed.hasPrefix("- ") || trimmed.hasPrefix("* ") {
                flushProse()
                blocks.append(.bullet(String(trimmed.dropFirst(2))))
            } else if let dotIdx = trimmed.firstIndex(of: "."),
                      dotIdx != trimmed.startIndex,
                      trimmed[..<dotIdx].allSatisfy(\.isNumber),
                      trimmed.index(after: dotIdx) < trimmed.endIndex,
                      trimmed[trimmed.index(after: dotIdx)] == " "
            {
                flushProse()
                let prefix = String(trimmed[...dotIdx])
                let body = String(trimmed[trimmed.index(dotIdx, offsetBy: 2)...])
                blocks.append(.numbered(prefix: prefix, text: body))
            } else {
                proseLines.append(line)
            }
        }

        if inCode {
            blocks.append(.code(language: codeLang, code: codeLines.joined(separator: "\n")))
        } else {
            flushProse()
        }
        return blocks
    }
}

private struct InlineMarkdownText: View {
    let text: String
    let font: Font

    var body: some View {
        if let attributed = try? AttributedString(
            markdown: text,
            options: AttributedString.MarkdownParsingOptions(
                interpretedSyntax: .inlineOnlyPreservingWhitespace
            )
        ) {
            Text(attributed)
                .font(font)
                .lineSpacing(5)
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
        } else {
            Text(text)
                .font(font)
                .lineSpacing(5)
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

private struct CodeFenceBlockView: View {
    let language: String
    let code: String
    @State private var copied = false

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text(language.isEmpty ? "code" : language)
                    .font(.system(size: 11, weight: .medium, design: .monospaced))
                    .foregroundStyle(.secondary)
                Spacer()
                Button {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(code, forType: .string)
                    copied = true
                    DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) {
                        copied = false
                    }
                } label: {
                    Label(copied ? L10n.t("已复制", "Copied") : L10n.t("复制", "Copy"), systemImage: copied ? "checkmark" : "doc.on.doc")
                        .font(.system(size: 11))
                }
                .buttonStyle(.borderless)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 7)
            .background(PiTaskTheme.surfaceElevated.opacity(0.65))

            ScrollView(.horizontal, showsIndicators: true) {
                Text(code)
                    .font(.system(size: 12.5, design: .monospaced))
                    .lineSpacing(3)
                    .textSelection(.enabled)
                    .padding(12)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .background(PiTaskTheme.inputBackground)
        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .stroke(PiTaskTheme.subtleBorder, lineWidth: 1)
        )
    }
}
