import AppKit
import PiTaskCore
import SwiftUI

/// Pure native SwiftUI streaming Markdown renderer modeled after Claude Desktop / ChatGPT / Codex:
/// - Clean editorial typography (14pt prose, headings, blockquotes, lists, dividers)
/// - Inline local Markdown image rendering (`![alt](path)`) with click-to-preview & copy-image
/// - In-window link interception for local files (relative paths, `file://`, and plain-text `/Users/...` paths)
/// - Native dark/light-adaptive syntax highlighting for fenced code blocks
public struct StreamingMarkdownView: View {
    public let markdown: String
    public let baseDirectory: String?
    public let isStreaming: Bool
    public let onPreviewImage: ((_ title: String, _ image: NSImage, _ filePath: String?) -> Void)?
    public let onOpenLocalPath: ((_ path: String, _ line: Int?) -> Void)?

    /// Threshold above which a single Markdown message switches from `VStack` to `LazyVStack`
    /// so very long reports do not instantiate hundreds of blocks on the main thread at once.
    public static let lazyBlockThreshold = 24

    public init(
        _ markdown: String,
        baseDirectory: String? = nil,
        isStreaming: Bool = false,
        onPreviewImage: ((_ title: String, _ image: NSImage, _ filePath: String?) -> Void)? = nil,
        onOpenLocalPath: ((_ path: String, _ line: Int?) -> Void)? = nil
    ) {
        self.markdown = markdown
        self.baseDirectory = baseDirectory
        self.isStreaming = isStreaming
        self.onPreviewImage = onPreviewImage
        self.onOpenLocalPath = onOpenLocalPath
    }

    public var body: some View {
        let blocks = MarkdownRenderCache.shared.blocks(for: markdown, isStreaming: isStreaming)
        Group {
            if blocks.count > Self.lazyBlockThreshold {
                LazyVStack(alignment: .leading, spacing: 10) {
                    blockList(blocks)
                }
            } else {
                VStack(alignment: .leading, spacing: 10) {
                    blockList(blocks)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder
    private func blockList(_ blocks: [MarkdownBlock]) -> some View {
        ForEach(Array(blocks.enumerated()), id: \.offset) { _, block in
            MarkdownBlockRowView(
                block: block,
                baseDirectory: baseDirectory,
                onPreviewImage: onPreviewImage,
                onOpenLocalPath: onOpenLocalPath
            )
            .equatable()
        }
    }

    struct ImageSpec: Equatable, Sendable {
        let alt: String
        let source: String
    }

    enum MarkdownBlock: Equatable {
        case heading(level: Int, text: String)
        case blockquote(String)
        case bullet(indent: Int, text: String)
        case checklist(indent: Int, checked: Bool, text: String)
        case numbered(indent: Int, prefix: String, text: String)
        case divider
        case image(alt: String, source: String)
        case imageGallery([ImageSpec])
        case prose(String)
        case code(language: String, code: String, isStreamingIncomplete: Bool)
        case table(headers: [String], alignments: [TableColumnAlignment], rows: [[String]])
        case directive(icon: String, title: String, detail: String?)
    }

    enum TableColumnAlignment: Equatable {
        case leading, center, trailing

        var horizontal: HorizontalAlignment {
            switch self {
            case .center: return .center
            case .trailing: return .trailing
            case .leading: return .leading
            }
        }
    }

    static func parseBlocks(_ source: String, isStreaming: Bool = false) -> [MarkdownBlock] {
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

        var idx = 0
        while idx < lines.count {
            let line = lines[idx]
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix("```") {
                if !inCode {
                    flushProse()
                    inCode = true
                    codeLang = String(trimmed.dropFirst(3)).trimmingCharacters(in: .whitespaces)
                    codeLines.removeAll(keepingCapacity: true)
                } else {
                    blocks.append(.code(language: codeLang, code: codeLines.joined(separator: "\n"), isStreamingIncomplete: false))
                    inCode = false
                    codeLang = ""
                    codeLines.removeAll(keepingCapacity: true)
                }
                idx += 1
                continue
            }

            if inCode {
                codeLines.append(line)
                idx += 1
                continue
            }

            if trimmed.isEmpty {
                flushProse()
                idx += 1
                continue
            }

            // GFM Markdown Table detection: header row + separator row (`|---|---|`)
            if trimmed.contains("|"),
               idx + 1 < lines.count,
               let alignments = parseTableSeparator(lines[idx + 1])
            {
                let headers = parseTableCells(trimmed)
                if !headers.isEmpty {
                    flushProse()
                    var rows: [[String]] = []
                    idx += 2
                    while idx < lines.count {
                        let rowTrimmed = lines[idx].trimmingCharacters(in: .whitespaces)
                        if rowTrimmed.isEmpty || !rowTrimmed.contains("|") {
                            break
                        }
                        rows.append(parseTableCells(rowTrimmed))
                        idx += 1
                    }
                    blocks.append(.table(headers: headers, alignments: alignments, rows: rows))
                    continue
                }
            }

            let isLastStreamingLine = isStreaming && idx == lines.count - 1
            if let parsedImages = parseImageOnlyLine(trimmed, allowIncompleteTrailing: isLastStreamingLine) {
                flushProse()
                if parsedImages.count == 1, let only = parsedImages.first {
                    blocks.append(.image(alt: only.alt, source: only.source))
                } else if !parsedImages.isEmpty {
                    blocks.append(.imageGallery(parsedImages))
                }
            } else if isHorizontalRule(trimmed) {
                flushProse()
                blocks.append(.divider)
            } else if let heading = parseHeading(trimmed) {
                flushProse()
                blocks.append(.heading(level: heading.level, text: heading.text))
            } else if trimmed == ">" || trimmed.hasPrefix("> ") {
                flushProse()
                var quoteLines: [String] = []
                while idx < lines.count {
                    let qt = lines[idx].trimmingCharacters(in: .whitespaces)
                    if qt == ">" {
                        quoteLines.append("")
                        idx += 1
                    } else if qt.hasPrefix("> ") {
                        quoteLines.append(String(qt.dropFirst(2)))
                        idx += 1
                    } else {
                        break
                    }
                }
                blocks.append(.blockquote(quoteLines.joined(separator: "\n")))
                continue
            } else if trimmed.hasPrefix("- [ ] ") || trimmed.hasPrefix("* [ ] ") {
                flushProse()
                let indent = leadingIndentLevel(of: line)
                blocks.append(.checklist(indent: indent, checked: false, text: String(trimmed.dropFirst(6))))
            } else if trimmed.hasPrefix("- [x] ") || trimmed.hasPrefix("- [X] ") || trimmed.hasPrefix("* [x] ") || trimmed.hasPrefix("* [X] ") {
                flushProse()
                let indent = leadingIndentLevel(of: line)
                blocks.append(.checklist(indent: indent, checked: true, text: String(trimmed.dropFirst(6))))
            } else if trimmed.hasPrefix("- ") || trimmed.hasPrefix("* ") || trimmed.hasPrefix("+ ") {
                flushProse()
                let indent = leadingIndentLevel(of: line)
                blocks.append(.bullet(indent: indent, text: String(trimmed.dropFirst(2))))
            } else if let directive = CodexDirectiveParser.parseLine(trimmed) {
                flushProse()
                let info = CodexDirectiveParser.renderInfo(for: directive)
                blocks.append(.directive(icon: info.icon, title: info.title, detail: info.detail))
            } else if isStreaming && idx == lines.count - 1 && CodexDirectiveParser.isIncompleteStreamingDirectiveLine(trimmed) {
                flushProse()
            } else if let dotIdx = trimmed.firstIndex(of: "."),
                      dotIdx != trimmed.startIndex,
                      trimmed[..<dotIdx].allSatisfy(\.isNumber),
                      trimmed.index(after: dotIdx) < trimmed.endIndex,
                      trimmed[trimmed.index(after: dotIdx)] == " "
            {
                flushProse()
                let indent = leadingIndentLevel(of: line)
                let prefix = String(trimmed[...dotIdx])
                let body = String(trimmed[trimmed.index(dotIdx, offsetBy: 2)...])
                blocks.append(.numbered(indent: indent, prefix: prefix, text: body))
            } else {
                proseLines.append(line)
            }
            idx += 1
        }

        if inCode {
            blocks.append(.code(language: codeLang, code: codeLines.joined(separator: "\n"), isStreamingIncomplete: isStreaming))
        } else {
            flushProse()
        }
        return blocks
    }

    /// Finds the byte-safe split point at the last blank-line boundary (`\n\n`) that is outside
    /// any fenced code block, allowing streaming updates to reuse already-closed prefix blocks.
    static func streamingStablePrefixEnd(in source: String) -> String.Index? {
        var inCode = false
        var lastSafeEnd: String.Index?
        var idx = source.startIndex
        while idx < source.endIndex {
            let lineEnd = source[idx...].firstIndex(of: "\n") ?? source.endIndex
            let line = source[idx..<lineEnd]
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix("```") {
                inCode.toggle()
            } else if !inCode && trimmed.isEmpty, lineEnd < source.endIndex {
                let nextIdx = source.index(after: lineEnd)
                if nextIdx < source.endIndex {
                    lastSafeEnd = nextIdx
                }
            }
            if lineEnd == source.endIndex { break }
            idx = source.index(after: lineEnd)
        }
        return lastSafeEnd
    }

    private static func parseHeading(_ trimmed: String) -> (level: Int, text: String)? {
        var hashes = 0
        var idx = trimmed.startIndex
        while idx < trimmed.endIndex, trimmed[idx] == "#", hashes < 6 {
            hashes += 1
            idx = trimmed.index(after: idx)
        }
        guard hashes >= 1, hashes <= 6, idx < trimmed.endIndex, trimmed[idx] == " " else {
            return nil
        }
        var title = String(trimmed[trimmed.index(after: idx)...]).trimmingCharacters(in: .whitespaces)
        // Strip optional closing ATX hashes (e.g. `## Title ##`)
        if title.hasSuffix("#") {
            let withoutTrailingHashes = title.reversed().drop(while: { $0 == "#" })
            if withoutTrailingHashes.first == " " {
                title = String(withoutTrailingHashes.reversed()).trimmingCharacters(in: .whitespaces)
            }
        }
        guard !title.isEmpty else { return nil }
        return (hashes, title)
    }

    private static func isHorizontalRule(_ trimmed: String) -> Bool {
        let compact = trimmed.filter { $0 != " " && $0 != "\t" }
        guard compact.count >= 3, let first = compact.first else { return false }
        guard first == "-" || first == "*" || first == "_" else { return false }
        return compact.allSatisfy { $0 == first }
    }

    private static func leadingIndentLevel(of line: String) -> Int {
        var spaces = 0
        for ch in line {
            if ch == " " {
                spaces += 1
            } else if ch == "\t" {
                spaces += 2
            } else {
                break
            }
        }
        return min(4, spaces / 2)
    }

    private static func parseTableCells(_ line: String) -> [String] {
        var s = line.trimmingCharacters(in: .whitespaces)
        if s.hasPrefix("|") { s.removeFirst() }
        if s.hasSuffix("|") { s.removeLast() }
        // Split on unescaped `|`
        var cells: [String] = []
        var current = ""
        var escaped = false
        for ch in s {
            if escaped {
                current.append(ch)
                escaped = false
            } else if ch == "\\" {
                escaped = true
            } else if ch == "|" {
                cells.append(current.trimmingCharacters(in: .whitespaces))
                current = ""
            } else {
                current.append(ch)
            }
        }
        cells.append(current.trimmingCharacters(in: .whitespaces))
        return cells
    }

    private static func parseTableSeparator(_ line: String) -> [TableColumnAlignment]? {
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        guard trimmed.contains("|"), trimmed.contains("-") else { return nil }
        let rawCells = parseTableCells(trimmed)
        guard !rawCells.isEmpty else { return nil }
        var alignments: [TableColumnAlignment] = []
        for cell in rawCells {
            let c = cell.trimmingCharacters(in: .whitespaces)
            guard c.count >= 2 else { return nil }
            let startsColon = c.hasPrefix(":")
            let endsColon = c.hasSuffix(":")
            let inner = c.trimmingCharacters(in: CharacterSet(charactersIn: ":"))
            guard !inner.isEmpty, inner.allSatisfy({ $0 == "-" }) else { return nil }
            if startsColon && endsColon {
                alignments.append(.center)
            } else if endsColon {
                alignments.append(.trailing)
            } else {
                alignments.append(.leading)
            }
        }
        return alignments
    }

    static func cleanImageDestination(_ raw: String) -> String? {
        var src = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        // Strip optional markdown title `"..."` or `'...'` after URL
        if let quoteSpace = src.range(of: " \""), src.hasSuffix("\"") {
            src = String(src[..<quoteSpace.lowerBound]).trimmingCharacters(in: .whitespaces)
        } else if let singleQuoteSpace = src.range(of: " '"), src.hasSuffix("'") {
            src = String(src[..<singleQuoteSpace.lowerBound]).trimmingCharacters(in: .whitespaces)
        }
        if src.hasPrefix("<"), src.hasSuffix(">"), src.count > 2 {
            src = String(src.dropFirst().dropLast()).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return src.isEmpty ? nil : src
    }

    /// Parses a line containing one or more standalone Markdown images (`![alt](src)`), separated only
    /// by whitespace or `<br>` tags, using balanced bracket/parenthesis matching instead of greedy end-of-line matching.
    static func parseImageOnlyLine(_ trimmed: String, allowIncompleteTrailing: Bool = false) -> [ImageSpec]? {
        guard trimmed.hasPrefix("![") else { return nil }
        var images: [ImageSpec] = []
        var idx = trimmed.startIndex

        while idx < trimmed.endIndex {
            // Skip spaces/tabs and inline <br> separators between consecutive images
            while idx < trimmed.endIndex {
                let ch = trimmed[idx]
                if ch == " " || ch == "\t" {
                    idx = trimmed.index(after: idx)
                    continue
                }
                let rest = trimmed[idx...]
                if rest.lowercased().hasPrefix("<br"),
                   let closeAngle = rest.firstIndex(of: ">"),
                   trimmed.distance(from: idx, to: closeAngle) <= 6
                {
                    idx = trimmed.index(after: closeAngle)
                    continue
                }
                break
            }
            if idx >= trimmed.endIndex { break }

            guard trimmed[idx] == "!" else { return nil }
            let bracketIdx = trimmed.index(after: idx)
            guard bracketIdx < trimmed.endIndex, trimmed[bracketIdx] == "[" else {
                if allowIncompleteTrailing && !images.isEmpty { break }
                return nil
            }
            guard let parsed = InlineMarkdownText.parseMarkdownLink(in: trimmed, from: bracketIdx),
                  let src = cleanImageDestination(parsed.destination)
            else {
                if allowIncompleteTrailing && !images.isEmpty { break }
                return nil
            }
            images.append(ImageSpec(alt: parsed.label, source: src))
            idx = parsed.endIndex
        }

        return images.isEmpty ? nil : images
    }

    public static func resolveLocalPath(_ raw: String, baseDirectory: String?) -> (path: String, line: Int?)? {
        var cleaned = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if cleaned.hasPrefix("<"), cleaned.hasSuffix(">"), cleaned.count > 2 {
            cleaned = String(cleaned.dropFirst().dropLast()).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        guard !cleaned.isEmpty else { return nil }
        let lower = cleaned.lowercased()
        if lower.hasPrefix("http://") || lower.hasPrefix("https://") || lower.hasPrefix("mailto:") || lower.hasPrefix("pitask://") {
            return nil
        }

        var lineNumber: Int? = nil
        if lower.hasPrefix("file://") {
            if let url = URL(string: cleaned) {
                if let frag = url.fragment {
                    if frag.hasPrefix("L"), let n = Int(frag.dropFirst().prefix(while: \.isNumber)) {
                        lineNumber = n
                    } else if let n = Int(frag) {
                        lineNumber = n
                    }
                }
                cleaned = url.path
            } else {
                // Unencoded file:// URL (e.g. containing CJK characters or spaces)
                cleaned = String(cleaned.dropFirst("file://".count))
                cleaned = cleaned.removingPercentEncoding ?? cleaned
                if let hashIdx = cleaned.lastIndex(of: "#") {
                    let frag = String(cleaned[cleaned.index(after: hashIdx)...])
                    if frag.hasPrefix("L"), let n = Int(frag.dropFirst().prefix(while: \.isNumber)) {
                        lineNumber = n
                        cleaned = String(cleaned[..<hashIdx])
                    } else if let n = Int(frag) {
                        lineNumber = n
                        cleaned = String(cleaned[..<hashIdx])
                    }
                }
            }
        } else {
            cleaned = cleaned.removingPercentEncoding ?? cleaned
            // Parse optional `:123` or `#L123` suffix
            if let hashIdx = cleaned.lastIndex(of: "#") {
                let frag = String(cleaned[cleaned.index(after: hashIdx)...])
                if frag.hasPrefix("L"), let n = Int(frag.dropFirst().prefix(while: \.isNumber)) {
                    lineNumber = n
                    cleaned = String(cleaned[..<hashIdx])
                }
            } else if let colonIdx = cleaned.lastIndex(of: ":") {
                let tail = String(cleaned[cleaned.index(after: colonIdx)...])
                if !tail.isEmpty, tail.allSatisfy(\.isNumber), let n = Int(tail) {
                    lineNumber = n
                    cleaned = String(cleaned[..<colonIdx])
                }
            }
        }

        if cleaned.hasPrefix("~") {
            cleaned = (cleaned as NSString).expandingTildeInPath
        }
        if cleaned.hasPrefix("/") {
            return (URL(fileURLWithPath: cleaned).standardizedFileURL.path, lineNumber)
        }
        if let baseDirectory, !baseDirectory.isEmpty {
            let resolved = URL(fileURLWithPath: baseDirectory, isDirectory: true)
                .appendingPathComponent(cleaned)
                .standardizedFileURL.path
            return (resolved, lineNumber)
        }
        return nil
    }

    /// A link or local file path discovered in a Markdown message, used by message context menus.
    public struct MarkdownExtractedLink: Identifiable, Hashable, Sendable {
        public enum Kind: Hashable, Sendable {
            case localFile(path: String, line: Int?)
            case localDirectory(path: String)
            case webURL(URL)
        }

        public let id: String
        public let label: String
        public let kind: Kind
        public let exists: Bool

        public var displayTitle: String {
            let trimmed = label.trimmingCharacters(in: .whitespacesAndNewlines)
            switch kind {
            case let .localFile(path, line):
                let name = URL(fileURLWithPath: path).lastPathComponent
                let lineSuffix = line.map { ":\($0)" } ?? ""
                if trimmed.isEmpty || trimmed == path || trimmed.hasPrefix("/") || trimmed.hasPrefix("file://") {
                    return name + lineSuffix
                }
                return trimmed
            case let .localDirectory(path):
                let name = URL(fileURLWithPath: path).lastPathComponent
                if trimmed.isEmpty || trimmed == path || trimmed.hasPrefix("/") || trimmed.hasPrefix("file://") {
                    return name.isEmpty ? path : name
                }
                return trimmed
            case let .webURL(url):
                if trimmed.isEmpty || trimmed == url.absoluteString {
                    return url.host ?? url.absoluteString
                }
                return trimmed
            }
        }
    }

    /// Extracts unique clickable links (Markdown links, bare local paths, and bare http/https URLs)
    /// from a Markdown document while skipping fenced code blocks and inline code spans.
    public static func extractLinks(from markdown: String, baseDirectory: String?) -> [MarkdownExtractedLink] {
        var results: [MarkdownExtractedLink] = []
        var seen = Set<String>()

        func appendLocal(_ rawDest: String, label: String, requireExists: Bool) {
            guard let resolved = resolveLocalPath(rawDest, baseDirectory: baseDirectory) else { return }
            var isDir: ObjCBool = false
            let exists = FileManager.default.fileExists(atPath: resolved.path, isDirectory: &isDir)
            if requireExists && !exists { return }
            let kind: MarkdownExtractedLink.Kind = (exists && isDir.boolValue)
                ? .localDirectory(path: resolved.path)
                : .localFile(path: resolved.path, line: resolved.line)
            let key = "local:\(resolved.path)#\(resolved.line ?? 0)"
            guard seen.insert(key).inserted else { return }
            results.append(MarkdownExtractedLink(id: key, label: label, kind: kind, exists: exists))
        }

        func appendWeb(_ rawURL: String, label: String) {
            var cleaned = rawURL.trimmingCharacters(in: .whitespacesAndNewlines)
            if cleaned.hasPrefix("<"), cleaned.hasSuffix(">"), cleaned.count > 2 {
                cleaned = String(cleaned.dropFirst().dropLast())
            }
            guard let url = URL(string: cleaned),
                  let scheme = url.scheme?.lowercased(),
                  scheme == "http" || scheme == "https"
            else { return }
            let key = "web:\(url.absoluteString)"
            guard seen.insert(key).inserted else { return }
            results.append(MarkdownExtractedLink(id: key, label: label, kind: .webURL(url), exists: true))
        }

        // Strip fenced code blocks line-by-line first
        var nonCodeLines: [String] = []
        var inFence = false
        for line in markdown.split(separator: "\n", omittingEmptySubsequences: false) {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix("```") || trimmed.hasPrefix("~~~") {
                inFence.toggle()
                continue
            }
            if !inFence {
                nonCodeLines.append(String(line))
            }
        }
        let body = nonCodeLines.joined(separator: "\n")

        // Walk inline text: skip `...`, collect [label](dest), and scan outside segments for bare paths & URLs
        var idx = body.startIndex
        var plainStart = idx
        let bareURLRegex = try? NSRegularExpression(pattern: #"https?://[^\s<>\)\]\`"']+"#)

        func scanPlainSegment(_ seg: Substring) {
            guard !seg.isEmpty else { return }
            let str = String(seg)
            let ns = str as NSString
            if let pathRegex = InlineMarkdownText.plainLocalPathRegex {
                for m in pathRegex.matches(in: str, range: NSRange(location: 0, length: ns.length)) where m.numberOfRanges >= 2 {
                    let rawPath = ns.substring(with: m.range(at: 1))
                    appendLocal(rawPath, label: rawPath, requireExists: true)
                }
            }
            if let bareURLRegex {
                for m in bareURLRegex.matches(in: str, range: NSRange(location: 0, length: ns.length)) {
                    var raw = ns.substring(with: m.range)
                    while let last = raw.last, ".,;:!?，。；：！？".contains(last) {
                        raw.removeLast()
                    }
                    appendWeb(raw, label: raw)
                }
            }
        }

        while idx < body.endIndex {
            let ch = body[idx]
            if ch == "`" {
                scanPlainSegment(body[plainStart..<idx])
                var ticks = 0
                var cur = idx
                while cur < body.endIndex, body[cur] == "`" {
                    ticks += 1
                    cur = body.index(after: cur)
                }
                let closer = String(repeating: "`", count: ticks)
                if let closeRange = body.range(of: closer, range: cur..<body.endIndex) {
                    idx = closeRange.upperBound
                } else {
                    idx = cur
                }
                plainStart = idx
                continue
            }
            if ch == "[", let parsed = InlineMarkdownText.parseMarkdownLink(in: body, from: idx) {
                scanPlainSegment(body[plainStart..<idx])
                let dest = parsed.destination.trimmingCharacters(in: .whitespacesAndNewlines)
                let lower = dest.lowercased()
                if lower.hasPrefix("http://") || lower.hasPrefix("https://") {
                    appendWeb(dest, label: parsed.label)
                } else if !lower.hasPrefix("mailto:") && !lower.hasPrefix("pitask://") {
                    appendLocal(dest, label: parsed.label, requireExists: false)
                }
                idx = parsed.endIndex
                plainStart = idx
                continue
            }
            idx = body.index(after: idx)
        }
        scanPlainSegment(body[plainStart..<body.endIndex])
        return results
    }
}

// MARK: - Render Cache (Bounded MainActor LRU Caches + Streaming Prefix Reuse)

@MainActor
final class MarkdownRenderCache {
    static let shared = MarkdownRenderCache()

    private final class BlocksBox: NSObject {
        let source: String
        let blocks: [StreamingMarkdownView.MarkdownBlock]
        init(source: String, blocks: [StreamingMarkdownView.MarkdownBlock]) {
            self.source = source
            self.blocks = blocks
        }
    }

    private final class AttributedBox: NSObject {
        let source: String
        let value: AttributedString
        init(source: String, value: AttributedString) {
            self.source = source
            self.value = value
        }
    }

    private let blocksCache = NSCache<NSString, BlocksBox>()
    private let inlineCache = NSCache<NSString, AttributedBox>()
    private let highlightCache = NSCache<NSString, AttributedBox>()
    private let imageCache = NSCache<NSString, NSImage>()
    private let fileExistsCache = NSCache<NSString, NSNumber>()

    // Single-slot incremental streaming state so long reports avoid O(N^2) reparsing per 33ms tick.
    private var streamingPrefix: String = ""
    private var streamingPrefixBlocks: [StreamingMarkdownView.MarkdownBlock] = []

    private init() {
        blocksCache.countLimit = 256
        inlineCache.countLimit = 2048
        highlightCache.countLimit = 512
        imageCache.countLimit = 64
        fileExistsCache.countLimit = 1024
    }

    func blocks(for markdown: String, isStreaming: Bool) -> [StreamingMarkdownView.MarkdownBlock] {
        if isStreaming {
            if markdown.count > 1200 {
                if !streamingPrefix.isEmpty, markdown.hasPrefix(streamingPrefix) {
                    let tail = String(markdown.dropFirst(streamingPrefix.count))
                    if let extraEnd = StreamingMarkdownView.streamingStablePrefixEnd(in: tail) {
                        let newlyStable = String(tail[..<extraEnd])
                        let remaining = String(tail[extraEnd...])
                        streamingPrefix += newlyStable
                        streamingPrefixBlocks.append(contentsOf: StreamingMarkdownView.parseBlocks(newlyStable, isStreaming: false))
                        return streamingPrefixBlocks + StreamingMarkdownView.parseBlocks(remaining, isStreaming: true)
                    }
                    return streamingPrefixBlocks + StreamingMarkdownView.parseBlocks(tail, isStreaming: true)
                } else if let splitEnd = StreamingMarkdownView.streamingStablePrefixEnd(in: markdown) {
                    let prefix = String(markdown[..<splitEnd])
                    let tail = String(markdown[splitEnd...])
                    streamingPrefix = prefix
                    streamingPrefixBlocks = StreamingMarkdownView.parseBlocks(prefix, isStreaming: false)
                    return streamingPrefixBlocks + StreamingMarkdownView.parseBlocks(tail, isStreaming: true)
                }
            }
            return StreamingMarkdownView.parseBlocks(markdown, isStreaming: true)
        }

        let key = cacheKey(for: markdown, salt: "blk")
        if let hit = blocksCache.object(forKey: key), hit.source == markdown {
            return hit.blocks
        }
        let parsed = StreamingMarkdownView.parseBlocks(markdown, isStreaming: false)
        blocksCache.setObject(BlocksBox(source: markdown, blocks: parsed), forKey: key)
        return parsed
    }

    func inlineAttributedString(for text: String, linkifyLocalPaths: Bool, baseDirectory: String? = nil) -> AttributedString? {
        let baseKey = baseDirectory ?? ""
        let key = cacheKey(for: text, salt: linkifyLocalPaths ? "inl1:\(baseKey)" : "inl0")
        if let hit = inlineCache.object(forKey: key), hit.source == text {
            return hit.value
        }
        let normalized = MarkdownInlineSanitizer.replaceHTMLBreaksOutsideCodeSpans(text)
        let prepared = linkifyLocalPaths
            ? InlineMarkdownText.linkifyPlainLocalPaths(in: normalized, baseDirectory: baseDirectory)
            : normalized
        guard let attributed = try? AttributedString(
            markdown: prepared,
            options: AttributedString.MarkdownParsingOptions(
                interpretedSyntax: .inlineOnlyPreservingWhitespace
            )
        ) else {
            return nil
        }
        inlineCache.setObject(AttributedBox(source: text, value: attributed), forKey: key)
        return attributed
    }

    func highlightedCode(code: String, language: String) -> AttributedString {
        let key = cacheKey(for: code, salt: "hl:\(language.lowercased())")
        if let hit = highlightCache.object(forKey: key), hit.source == code {
            return hit.value
        }
        let value = NativeSyntaxHighlighter.highlight(code: code, language: language)
        highlightCache.setObject(AttributedBox(source: code, value: value), forKey: key)
        return value
    }

    func image(atPath path: String) -> NSImage? {
        let key = path as NSString
        if let cached = imageCache.object(forKey: key) {
            return cached
        }
        guard let loaded = NSImage(contentsOfFile: path) else { return nil }
        imageCache.setObject(loaded, forKey: key)
        return loaded
    }

    func fileExists(atPath path: String) -> Bool {
        let key = path as NSString
        if let cached = fileExistsCache.object(forKey: key) {
            return cached.boolValue
        }
        let exists = FileManager.default.fileExists(atPath: path)
        fileExistsCache.setObject(NSNumber(value: exists), forKey: key)
        return exists
    }

    private func cacheKey(for text: String, salt: String) -> NSString {
        "\(salt):\(text.utf8.count):\(text.hashValue)" as NSString
    }
}

// MARK: - Equatable Block Renderer

private struct MarkdownBlockRowView: View, Equatable {
    let block: StreamingMarkdownView.MarkdownBlock
    let baseDirectory: String?
    let onPreviewImage: ((_ title: String, _ image: NSImage, _ filePath: String?) -> Void)?
    let onOpenLocalPath: ((_ path: String, _ line: Int?) -> Void)?

    nonisolated static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.block == rhs.block && lhs.baseDirectory == rhs.baseDirectory
    }

    var body: some View {
        switch block {
        case let .heading(level, text):
            InlineMarkdownText(
                text: text,
                font: headingFont(for: level),
                baseDirectory: baseDirectory,
                onPreviewImage: onPreviewImage,
                onOpenLocalPath: onOpenLocalPath
            )
            .foregroundStyle(level >= 6 ? .secondary : .primary)
            .padding(.top, headingTopPadding(for: level))

        case let .blockquote(text):
            HStack(alignment: .top, spacing: 10) {
                RoundedRectangle(cornerRadius: 1.5)
                    .fill(PiTaskTheme.accent.opacity(0.6))
                    .frame(width: 3)
                InlineMarkdownText(
                    text: text,
                    font: .system(size: 13.5),
                    baseDirectory: baseDirectory,
                    onPreviewImage: onPreviewImage,
                    onOpenLocalPath: onOpenLocalPath
                )
                .foregroundStyle(.secondary)
            }
            .padding(.vertical, 2)

        case let .bullet(indent, text):
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(bulletGlyph(for: indent))
                    .font(.system(size: indent == 0 ? 14 : 12.5, weight: .bold))
                    .foregroundStyle(.secondary)
                InlineMarkdownText(
                    text: text,
                    font: .system(size: 14),
                    baseDirectory: baseDirectory,
                    onPreviewImage: onPreviewImage,
                    onOpenLocalPath: onOpenLocalPath
                )
            }
            .padding(.leading, 4 + CGFloat(indent) * 16)

        case let .checklist(indent, checked, text):
            HStack(alignment: .firstTextBaseline, spacing: 7) {
                Image(systemName: checked ? "checkmark.square.fill" : "square")
                    .font(.system(size: 12.5, weight: .medium))
                    .foregroundStyle(checked ? PiTaskTheme.okColor : Color.secondary)
                InlineMarkdownText(
                    text: text,
                    font: .system(size: 14),
                    baseDirectory: baseDirectory,
                    onPreviewImage: onPreviewImage,
                    onOpenLocalPath: onOpenLocalPath
                )
                .foregroundStyle(checked ? .secondary : .primary)
            }
            .padding(.leading, 4 + CGFloat(indent) * 16)

        case let .numbered(indent, prefix, text):
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text(prefix)
                    .font(.system(size: 13.5, weight: .medium).monospacedDigit())
                    .foregroundStyle(.secondary)
                InlineMarkdownText(
                    text: text,
                    font: .system(size: 14),
                    baseDirectory: baseDirectory,
                    onPreviewImage: onPreviewImage,
                    onOpenLocalPath: onOpenLocalPath
                )
            }
            .padding(.leading, 4 + CGFloat(indent) * 16)

        case .divider:
            Rectangle()
                .fill(PiTaskTheme.subtleBorder)
                .frame(height: 1)
                .padding(.vertical, 4)

        case let .image(alt, source):
            MarkdownInlineImageView(
                alt: alt,
                source: source,
                baseDirectory: baseDirectory,
                onPreviewImage: onPreviewImage,
                onOpenLocalPath: onOpenLocalPath
            )

        case let .imageGallery(images):
            MarkdownImageGalleryView(
                images: images,
                baseDirectory: baseDirectory,
                onPreviewImage: onPreviewImage,
                onOpenLocalPath: onOpenLocalPath
            )

        case let .prose(text):
            InlineMarkdownText(
                text: text,
                font: .system(size: 14),
                baseDirectory: baseDirectory,
                onPreviewImage: onPreviewImage,
                onOpenLocalPath: onOpenLocalPath
            )

        case let .code(language, code, isStreamingIncomplete):
            if language.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == "mermaid" {
                MermaidDiagramBlockView(code: code, isStreamingIncomplete: isStreamingIncomplete)
            } else {
                CodeFenceBlockView(language: language, code: code, skipHighlight: isStreamingIncomplete && code.count > 400)
            }

        case let .table(headers, alignments, rows):
            MarkdownTableView(
                headers: headers,
                alignments: alignments,
                rows: rows,
                baseDirectory: baseDirectory,
                onPreviewImage: onPreviewImage,
                onOpenLocalPath: onOpenLocalPath
            )

        case let .directive(icon, title, detail):
            HStack(alignment: .top, spacing: 8) {
                Image(systemName: icon)
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundStyle(icon == "checkmark.circle.fill" ? PiTaskTheme.okColor : PiTaskTheme.accent)
                    .padding(.top, 1.5)
                VStack(alignment: .leading, spacing: 2) {
                    Text(verbatim: title)
                        .font(.system(size: 12.5, weight: .medium))
                        .foregroundStyle(.primary)
                        .textSelection(.enabled)
                    if let detail, !detail.isEmpty {
                        Text(verbatim: detail)
                            .font(.system(size: 12))
                            .foregroundStyle(.secondary)
                            .lineLimit(4)
                            .textSelection(.enabled)
                    }
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 7)
            .background(PiTaskTheme.surfaceElevated, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .stroke(PiTaskTheme.subtleBorder, lineWidth: 1)
            )
        }
    }

    private func headingFont(for level: Int) -> Font {
        switch level {
        case 1: return .system(size: 18, weight: .bold)
        case 2: return .system(size: 16, weight: .semibold)
        case 3: return .system(size: 15, weight: .semibold)
        case 4: return .system(size: 14, weight: .semibold)
        default: return .system(size: 13.5, weight: .semibold)
        }
    }

    private func headingTopPadding(for level: Int) -> CGFloat {
        switch level {
        case 1: return 8
        case 2: return 7
        case 3: return 5
        case 4: return 4
        default: return 3
        }
    }

    private func bulletGlyph(for indent: Int) -> String {
        switch indent {
        case 0: return "•"
        case 1: return "◦"
        default: return "▪"
        }
    }
}

// MARK: - Inline Markdown Image & Multi-Image Gallery Blocks

private struct MarkdownImageGalleryView: View {
    let images: [StreamingMarkdownView.ImageSpec]
    let baseDirectory: String?
    var maxItemWidth: CGFloat = 228
    var maxItemHeight: CGFloat = 240
    let onPreviewImage: ((_ title: String, _ image: NSImage, _ filePath: String?) -> Void)?
    let onOpenLocalPath: ((_ path: String, _ line: Int?) -> Void)?

    private var rows: [[StreamingMarkdownView.ImageSpec]] {
        var result: [[StreamingMarkdownView.ImageSpec]] = []
        var idx = 0
        while idx < images.count {
            let end = min(idx + 2, images.count)
            result.append(Array(images[idx..<end]))
            idx = end
        }
        return result
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            ForEach(Array(rows.enumerated()), id: \.offset) { _, row in
                HStack(alignment: .top, spacing: 10) {
                    ForEach(Array(row.enumerated()), id: \.offset) { _, item in
                        MarkdownInlineImageView(
                            alt: item.alt,
                            source: item.source,
                            baseDirectory: baseDirectory,
                            maxWidth: maxItemWidth,
                            maxHeight: maxItemHeight,
                            onPreviewImage: onPreviewImage,
                            onOpenLocalPath: onOpenLocalPath
                        )
                    }
                }
            }
        }
    }
}

private struct MarkdownInlineImageView: View {
    let alt: String
    let source: String
    let baseDirectory: String?
    var maxWidth: CGFloat = 460
    var maxHeight: CGFloat = 320
    let onPreviewImage: ((_ title: String, _ image: NSImage, _ filePath: String?) -> Void)?
    let onOpenLocalPath: ((_ path: String, _ line: Int?) -> Void)?

    @State private var isHovered = false
    @State private var copied = false

    private var resolvedPath: String? {
        guard let primary = StreamingMarkdownView.resolveLocalPath(source, baseDirectory: baseDirectory)?.path else {
            return nil
        }
        if MarkdownRenderCache.shared.fileExists(atPath: primary) {
            return primary
        }
        // Fallback: if AI wrote a bare relative filename like `./434-thumb.jpg` for an image saved in `artifacts/`
        if let baseDirectory, !baseDirectory.isEmpty,
           !source.hasPrefix("/"), !source.lowercased().hasPrefix("file://")
        {
            var rel = source.trimmingCharacters(in: .whitespacesAndNewlines)
            if rel.hasPrefix("./") { rel = String(rel.dropFirst(2)) }
            if !rel.hasPrefix("artifacts/") {
                let candidate = URL(fileURLWithPath: baseDirectory, isDirectory: true)
                    .appendingPathComponent("artifacts")
                    .appendingPathComponent(rel)
                    .standardizedFileURL.path
                if MarkdownRenderCache.shared.fileExists(atPath: candidate) {
                    return candidate
                }
            }
        }
        return primary
    }

    var body: some View {
        if let path = resolvedPath, let nsImage = MarkdownRenderCache.shared.image(atPath: path) {
            let title = alt.isEmpty ? URL(fileURLWithPath: path).lastPathComponent : alt
            VStack(alignment: .leading, spacing: 5) {
                ZStack(alignment: .topTrailing) {
                    Button {
                        if let onPreviewImage {
                            onPreviewImage(title, nsImage, path)
                        } else {
                            onOpenLocalPath?(path, nil)
                        }
                    } label: {
                        Image(nsImage: nsImage)
                            .resizable()
                            .aspectRatio(contentMode: .fit)
                            .frame(maxWidth: maxWidth, maxHeight: maxHeight, alignment: .leading)
                            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                            .overlay(
                                RoundedRectangle(cornerRadius: 10, style: .continuous)
                                    .stroke(isHovered ? PiTaskTheme.accent.opacity(0.75) : PiTaskTheme.subtleBorder, lineWidth: 1)
                            )
                    }
                    .buttonStyle(.plain)
                    .help(L10n.t("点击在应用内放大预览", "Click to preview full image"))

                    if isHovered || copied {
                        Button {
                            copyNSImage(nsImage)
                            copied = true
                            DispatchQueue.main.asyncAfter(deadline: .now() + 1.3) { copied = false }
                        } label: {
                            HStack(spacing: 4) {
                                Image(systemName: copied ? "checkmark" : "doc.on.doc")
                                    .font(.system(size: 9.5, weight: .bold))
                                Text(copied ? L10n.t("已复制", "Copied") : L10n.t("复制图片", "Copy Image"))
                                    .font(.system(size: 10, weight: .semibold))
                            }
                            .foregroundStyle(.white)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 4)
                            .background(copied ? PiTaskTheme.okColor : Color.black.opacity(0.72), in: Capsule())
                        }
                        .buttonStyle(.plain)
                        .padding(8)
                        .transition(.opacity)
                    }
                }
                .contextMenu {
                    if let onPreviewImage {
                        Button { onPreviewImage(title, nsImage, path) } label: {
                            Label(L10n.t("预览大图", "Preview Image"), systemImage: "eye")
                        }
                    }
                    Button { copyNSImage(nsImage) } label: {
                        Label(L10n.t("复制图片", "Copy Image"), systemImage: "doc.on.doc")
                    }
                    Button {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(path, forType: .string)
                    } label: {
                        Label(L10n.t("复制完整路径", "Copy Full Path"), systemImage: "link")
                    }
                    Button {
                        NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: path)])
                    } label: {
                        Label(L10n.t("在访达中显示", "Reveal in Finder"), systemImage: "folder")
                    }
                }
                .onHover { isHovered = $0 }

                if !alt.isEmpty {
                    Text(alt)
                        .font(.system(size: 11.5))
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                        .frame(maxWidth: maxWidth, alignment: .leading)
                }
            }
            .padding(.vertical, 2)
        } else {
            let copyTarget = resolvedPath ?? source
            HStack(spacing: 6) {
                Image(systemName: "photo")
                    .font(.system(size: 11.5))
                    .foregroundStyle(.secondary)
                Text(alt.isEmpty ? source : "\(alt) (\(source))")
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .background(PiTaskTheme.inputBackground, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).stroke(PiTaskTheme.subtleBorder, lineWidth: 1))
            .contextMenu {
                Button {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(copyTarget, forType: .string)
                } label: {
                    Label(L10n.t("复制图片路径", "Copy Image Path"), systemImage: "doc.on.doc")
                }
            }
        }
    }

    private func copyNSImage(_ image: NSImage) {
        let pb = NSPasteboard.general
        pb.clearContents()
        if let tiff = image.tiffRepresentation,
           let rep = NSBitmapImageRep(data: tiff),
           let png = rep.representation(using: .png, properties: [:])
        {
            pb.declareTypes([.png, .tiff], owner: nil)
            pb.setData(png, forType: .png)
            pb.setData(tiff, forType: .tiff)
        } else {
            pb.writeObjects([image])
        }
    }
}

// MARK: - Inline Markdown Text with In-Window Link & Plain-Path Interception

private struct InlineMarkdownText: View {
    let text: String
    let font: Font
    let baseDirectory: String?
    var compactImages: Bool = false
    var onPreviewImage: ((_ title: String, _ image: NSImage, _ filePath: String?) -> Void)? = nil
    let onOpenLocalPath: ((_ path: String, _ line: Int?) -> Void)?

    enum InlineSegment: Equatable {
        case text(String)
        case images([StreamingMarkdownView.ImageSpec])
    }

    static let plainLocalPathRegex: NSRegularExpression? = try? NSRegularExpression(
        pattern: #"(?<![(\[`"'/\w<])(/(?:Users|tmp|var|opt|Applications)/[^\s`'"\)\]\><,;，。！？；：]+)"#
    )

    var body: some View {
        Group {
            if let segments = Self.splitMixedInlineImages(in: text) {
                VStack(alignment: .leading, spacing: 6) {
                    ForEach(Array(segments.enumerated()), id: \.offset) { _, seg in
                        switch seg {
                        case let .text(chunk):
                            singleTextView(chunk)
                        case let .images(imgs):
                            if imgs.count == 1, let only = imgs.first {
                                MarkdownInlineImageView(
                                    alt: only.alt,
                                    source: only.source,
                                    baseDirectory: baseDirectory,
                                    maxWidth: compactImages ? 220 : 460,
                                    maxHeight: compactImages ? 180 : 320,
                                    onPreviewImage: onPreviewImage,
                                    onOpenLocalPath: onOpenLocalPath
                                )
                            } else {
                                MarkdownImageGalleryView(
                                    images: imgs,
                                    baseDirectory: baseDirectory,
                                    maxItemWidth: compactImages ? 180 : 228,
                                    maxItemHeight: compactImages ? 160 : 240,
                                    onPreviewImage: onPreviewImage,
                                    onOpenLocalPath: onOpenLocalPath
                                )
                            }
                        }
                    }
                }
            } else {
                singleTextView(text)
            }
        }
        .font(font)
        .lineSpacing(5)
        .textSelection(.enabled)
        .frame(maxWidth: .infinity, alignment: .leading)
        .environment(\.openURL, OpenURLAction { url in
            guard let onOpenLocalPath else { return .systemAction }
            let scheme = url.scheme?.lowercased()
            if scheme == "http" || scheme == "https" || scheme == "mailto" || scheme == "pitask" {
                return .systemAction
            }
            if let resolved = StreamingMarkdownView.resolveLocalPath(url.absoluteString, baseDirectory: baseDirectory) {
                onOpenLocalPath(resolved.path, resolved.line)
                return .handled
            }
            return .systemAction
        })
    }

    @ViewBuilder
    private func singleTextView(_ chunk: String) -> some View {
        if let attributed = MarkdownRenderCache.shared.inlineAttributedString(
            for: chunk,
            linkifyLocalPaths: onOpenLocalPath != nil,
            baseDirectory: baseDirectory
        ) {
            Text(attributed)
        } else {
            Text(MarkdownInlineSanitizer.replaceHTMLBreaksOutsideCodeSpans(chunk))
        }
    }

    /// Splits inline text containing `![alt](src)` (outside inline code spans) into text and image runs.
    /// Returns `nil` on the 99% fast path where no valid `![alt](src)` image exists.
    static func splitMixedInlineImages(in source: String) -> [InlineSegment]? {
        guard source.contains("![") else { return nil }
        var segments: [InlineSegment] = []
        var foundImage = false
        var idx = source.startIndex
        var textStart = idx

        func flushText(upTo end: String.Index) {
            let trimmed = String(source[textStart..<end]).trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty {
                segments.append(.text(trimmed))
            }
        }

        func appendImage(_ spec: StreamingMarkdownView.ImageSpec) {
            foundImage = true
            if case let .images(existing) = segments.last {
                segments[segments.count - 1] = .images(existing + [spec])
            } else {
                segments.append(.images([spec]))
            }
        }

        while idx < source.endIndex {
            let ch = source[idx]
            if ch == "`" {
                var ticks = 0
                var cur = idx
                while cur < source.endIndex, source[cur] == "`" {
                    ticks += 1
                    cur = source.index(after: cur)
                }
                let closer = String(repeating: "`", count: ticks)
                if let closeRange = source.range(of: closer, range: cur..<source.endIndex) {
                    idx = closeRange.upperBound
                } else {
                    idx = cur
                }
                continue
            }
            if ch == "!",
               case let bracketIdx = source.index(after: idx),
               bracketIdx < source.endIndex,
               source[bracketIdx] == "[",
               let parsed = parseMarkdownLink(in: source, from: bracketIdx),
               let cleanedSrc = StreamingMarkdownView.cleanImageDestination(parsed.destination)
            {
                flushText(upTo: idx)
                appendImage(StreamingMarkdownView.ImageSpec(alt: parsed.label, source: cleanedSrc))
                idx = parsed.endIndex
                textStart = idx
                continue
            }
            idx = source.index(after: idx)
        }
        if !foundImage { return nil }
        flushText(upTo: source.endIndex)
        return segments
    }

    /// Parses `[label](destination)` starting at `start` (which must be `[`).
    static func parseMarkdownLink(
        in source: String,
        from start: String.Index
    ) -> (label: String, destination: String, endIndex: String.Index)? {
        guard start < source.endIndex, source[start] == "[" else { return nil }
        var idx = source.index(after: start)
        var bracketDepth = 1
        while idx < source.endIndex, bracketDepth > 0 {
            let ch = source[idx]
            if ch == "\\" {
                idx = source.index(after: idx)
                if idx < source.endIndex { idx = source.index(after: idx) }
                continue
            }
            if ch == "[" { bracketDepth += 1 }
            else if ch == "]" { bracketDepth -= 1; if bracketDepth == 0 { break } }
            else if ch == "\n" { return nil }
            idx = source.index(after: idx)
        }
        guard bracketDepth == 0, idx < source.endIndex else { return nil }
        let label = String(source[source.index(after: start)..<idx])
        let afterCloseBracket = source.index(after: idx)
        guard afterCloseBracket < source.endIndex, source[afterCloseBracket] == "(" else { return nil }
        var destIdx = source.index(after: afterCloseBracket)
        var parenDepth = 1
        while destIdx < source.endIndex, parenDepth > 0 {
            let ch = source[destIdx]
            if ch == "\\" {
                destIdx = source.index(after: destIdx)
                if destIdx < source.endIndex { destIdx = source.index(after: destIdx) }
                continue
            }
            if ch == "(" { parenDepth += 1 }
            else if ch == ")" { parenDepth -= 1; if parenDepth == 0 { break } }
            else if ch == "\n" { return nil }
            destIdx = source.index(after: destIdx)
        }
        guard parenDepth == 0, destIdx < source.endIndex else { return nil }
        let dest = String(source[source.index(after: afterCloseBracket)..<destIdx])
        return (label, dest, source.index(after: destIdx))
    }

    private static func encodedFileURLString(path: String, line: Int?) -> String {
        var s = URL(fileURLWithPath: path).absoluteString
        if let line { s += "#L\(line)" }
        return s
    }

    /// Normalizes existing Markdown links with local paths (percent-encoding CJK/spaces so
    /// `AttributedString(markdown:)` parses them cleanly without nesting) and converts standalone
    /// absolute local file paths outside existing links & code spans into clickable `file://` links.
    @MainActor
    static func linkifyPlainLocalPaths(in source: String, baseDirectory: String? = nil) -> String {
        let hasMarkdownLink = source.contains("](")
        let hasPlainPath = source.contains("/Users/") || source.contains("/tmp/") || source.contains("/var/") || source.contains("/opt/") || source.contains("/Applications/")
        guard hasMarkdownLink || hasPlainPath else { return source }

        var output = ""
        output.reserveCapacity(source.count + 64)
        var idx = source.startIndex
        var plainStart = idx

        func flushPlain(_ seg: Substring) {
            guard !seg.isEmpty else { return }
            let str = String(seg)
            guard let regex = plainLocalPathRegex,
                  str.contains("/Users/") || str.contains("/tmp/") || str.contains("/var/") || str.contains("/opt/") || str.contains("/Applications/")
            else {
                output.append(str)
                return
            }
            let ns = str as NSString
            let matches = regex.matches(in: str, range: NSRange(location: 0, length: ns.length))
            guard !matches.isEmpty else {
                output.append(str)
                return
            }
            var replaced = str
            for match in matches.reversed() {
                guard match.numberOfRanges >= 2 else { continue }
                let range = match.range(at: 1)
                let rawPath = ns.substring(with: range)
                guard let resolved = StreamingMarkdownView.resolveLocalPath(rawPath, baseDirectory: nil),
                      MarkdownRenderCache.shared.fileExists(atPath: resolved.path)
                else { continue }
                let fileURLString = encodedFileURLString(path: resolved.path, line: resolved.line)
                if let swiftRange = Range(range, in: replaced) {
                    replaced.replaceSubrange(swiftRange, with: "[\(rawPath)](\(fileURLString))")
                }
            }
            output.append(replaced)
        }

        while idx < source.endIndex {
            let ch = source[idx]
            if ch == "`" {
                flushPlain(source[plainStart..<idx])
                var ticks = 0
                var cur = idx
                while cur < source.endIndex, source[cur] == "`" {
                    ticks += 1
                    cur = source.index(after: cur)
                }
                let closer = String(repeating: "`", count: ticks)
                if let closeRange = source.range(of: closer, range: cur..<source.endIndex) {
                    output.append(contentsOf: source[idx..<closeRange.upperBound])
                    idx = closeRange.upperBound
                } else {
                    output.append(contentsOf: source[idx..<cur])
                    idx = cur
                }
                plainStart = idx
                continue
            }
            if ch == "[", let parsed = parseMarkdownLink(in: source, from: idx) {
                flushPlain(source[plainStart..<idx])
                let trimmedDest = parsed.destination.trimmingCharacters(in: .whitespacesAndNewlines)
                let lowerDest = trimmedDest.lowercased()
                if !lowerDest.hasPrefix("http://"),
                   !lowerDest.hasPrefix("https://"),
                   !lowerDest.hasPrefix("mailto:"),
                   !lowerDest.hasPrefix("pitask://"),
                   let resolved = StreamingMarkdownView.resolveLocalPath(trimmedDest, baseDirectory: baseDirectory)
                {
                    let encoded = encodedFileURLString(path: resolved.path, line: resolved.line)
                    output.append("[\(parsed.label)](\(encoded))")
                } else {
                    output.append(contentsOf: source[idx..<parsed.endIndex])
                }
                idx = parsed.endIndex
                plainStart = idx
                continue
            }
            idx = source.index(after: idx)
        }
        flushPlain(source[plainStart..<source.endIndex])
        return output
    }
}

// MARK: - Native GFM Markdown Table View

private struct MarkdownTableView: View {
    let headers: [String]
    let alignments: [StreamingMarkdownView.TableColumnAlignment]
    let rows: [[String]]
    let baseDirectory: String?
    let onPreviewImage: ((_ title: String, _ image: NSImage, _ filePath: String?) -> Void)?
    let onOpenLocalPath: ((_ path: String, _ line: Int?) -> Void)?

    private var columnCount: Int {
        max(headers.count, rows.map(\.count).max() ?? 0)
    }

    private func alignment(at col: Int) -> Alignment {
        guard col < alignments.count else { return .leading }
        switch alignments[col].horizontal {
        case .center: return .center
        case .trailing: return .trailing
        default: return .leading
        }
    }

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            Grid(alignment: .leading, horizontalSpacing: 0, verticalSpacing: 0) {
                // Header Row
                GridRow {
                    ForEach(0..<columnCount, id: \.self) { col in
                        let text = col < headers.count ? headers[col] : ""
                        InlineMarkdownText(
                            text: text,
                            font: .system(size: 12.5, weight: .semibold),
                            baseDirectory: baseDirectory,
                            compactImages: true,
                            onPreviewImage: onPreviewImage,
                            onOpenLocalPath: onOpenLocalPath
                        )
                        .foregroundStyle(.primary)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 8)
                        .frame(maxWidth: .infinity, alignment: alignment(at: col))
                    }
                }
                .background(PiTaskTheme.surfaceElevated.opacity(0.65))

                Rectangle()
                    .fill(PiTaskTheme.strongBorder)
                    .frame(height: 1)
                    .gridCellUnsizedAxes(.horizontal)

                // Body Rows
                ForEach(Array(rows.enumerated()), id: \.offset) { rowIdx, row in
                    GridRow {
                        ForEach(0..<columnCount, id: \.self) { col in
                            let text = col < row.count ? row[col] : ""
                            InlineMarkdownText(
                                text: text,
                                font: .system(size: 12.5),
                                baseDirectory: baseDirectory,
                                compactImages: true,
                                onPreviewImage: onPreviewImage,
                                onOpenLocalPath: onOpenLocalPath
                            )
                            .foregroundStyle(.primary.opacity(0.92))
                            .padding(.horizontal, 12)
                            .padding(.vertical, 7.5)
                            .frame(maxWidth: .infinity, alignment: alignment(at: col))
                        }
                    }
                    .background(rowIdx % 2 == 1 ? PiTaskTheme.surfaceElevated.opacity(0.22) : Color.clear)

                    if rowIdx < rows.count - 1 {
                        Rectangle()
                            .fill(PiTaskTheme.subtleBorder)
                            .frame(height: 1)
                            .gridCellUnsizedAxes(.horizontal)
                    }
                }
            }
        }
        .background(PiTaskTheme.cardBackground)
        .clipShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .stroke(PiTaskTheme.subtleBorder, lineWidth: 1)
        )
    }
}

// MARK: - Syntax-Highlighted Fenced Code Block

private struct CodeFenceBlockView: View {
    let language: String
    let code: String
    var skipHighlight: Bool = false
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
                Group {
                    if skipHighlight {
                        Text(verbatim: code)
                    } else {
                        Text(MarkdownRenderCache.shared.highlightedCode(code: code, language: language))
                    }
                }
                    .font(.system(size: 12.5, design: .monospaced))
                    .lineSpacing(3.5)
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

// MARK: - Native Zero-Dependency Syntax Highlighter (Light / Dark Adaptive)

public enum NativeSyntaxHighlighter {
    private static let keywordColor = Color(nsColor: NSColor(name: nil) { app in
        app.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            ? NSColor(srgbRed: 0.78, green: 0.57, blue: 0.92, alpha: 1) // Soft Purple
            : NSColor(srgbRed: 0.61, green: 0.15, blue: 0.69, alpha: 1)
    })
    private static let typeColor = Color(nsColor: NSColor(name: nil) { app in
        app.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            ? NSColor(srgbRed: 0.35, green: 0.78, blue: 0.75, alpha: 1) // Teal
            : NSColor(srgbRed: 0.05, green: 0.48, blue: 0.52, alpha: 1)
    })
    private static let stringColor = Color(nsColor: NSColor(name: nil) { app in
        app.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            ? NSColor(srgbRed: 0.87, green: 0.62, blue: 0.45, alpha: 1) // Warm Coral/Amber
            : NSColor(srgbRed: 0.76, green: 0.22, blue: 0.14, alpha: 1)
    })
    private static let commentColor = Color(nsColor: NSColor(name: nil) { app in
        app.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            ? NSColor(srgbRed: 0.48, green: 0.56, blue: 0.50, alpha: 1) // Muted Green-Gray
            : NSColor(srgbRed: 0.42, green: 0.47, blue: 0.43, alpha: 1)
    })
    private static let numberColor = Color(nsColor: NSColor(name: nil) { app in
        app.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            ? NSColor(srgbRed: 0.71, green: 0.84, blue: 0.62, alpha: 1) // Soft Lime
            : NSColor(srgbRed: 0.11, green: 0.43, blue: 0.69, alpha: 1)
    })
    private static let functionColor = Color(nsColor: NSColor(name: nil) { app in
        app.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            ? NSColor(srgbRed: 0.46, green: 0.70, blue: 0.98, alpha: 1) // Sky Blue
            : NSColor(srgbRed: 0.16, green: 0.36, blue: 0.76, alpha: 1)
    })

    private static let commonKeywords: Set<String> = [
        "type", "interface", "class", "struct", "enum", "protocol", "extension", "actor",
        "function", "func", "def", "fn", "let", "const", "var", "mut", "static", "final",
        "public", "private", "internal", "fileprivate", "open", "protected", "export", "import", "from", "as",
        "return", "if", "else", "elif", "switch", "case", "default", "for", "while", "do", "in", "of",
        "break", "continue", "guard", "defer", "try", "catch", "throw", "throws", "finally",
        "async", "await", "yield", "new", "nil", "null", "undefined", "true", "false", "self", "Self", "this", "super",
        "select", "where", "insert", "update", "delete", "create", "table", "index", "into", "values", "set",
        "SELECT", "FROM", "WHERE", "INSERT", "UPDATE", "DELETE", "CREATE", "TABLE", "AND", "OR", "NOT", "LIMIT", "ORDER", "BY",
    ]

    private static let builtinTypes: Set<String> = [
        "string", "number", "boolean", "void", "any", "unknown", "never", "object", "Record", "Promise", "Array",
        "String", "Int", "Int64", "Double", "Float", "Bool", "Data", "URL", "Date", "UUID", "Set", "Dictionary",
        "View", "Color", "NSImage", "CGFloat", "Error", "Result", "Task", "MainActor", "Sendable", "Codable",
    ]

    private static let typeRegex = try? NSRegularExpression(pattern: #"\b[A-Z][A-Za-z0-9_]*\b"#)
    private static let functionRegex = try? NSRegularExpression(pattern: #"\b([a-zA-Z_][a-zA-Z0-9_]*)\s*(?=\()"#)
    private static let wordRegex = try? NSRegularExpression(pattern: #"\b[A-Za-z_][A-Za-z0-9_]*\b"#)
    private static let numberRegex = try? NSRegularExpression(pattern: #"\b\d+(?:\.\d+)?\b"#)
    private static let doubleStringRegex = try? NSRegularExpression(pattern: #""(?:\\.|[^"\\])*""#)
    private static let singleStringRegex = try? NSRegularExpression(pattern: #"'(?:\\.|[^'\\])*'"#)
    private static let backtickStringRegex = try? NSRegularExpression(pattern: #"`(?:\\.|[^`\\])*`"#)
    private static let slashCommentRegex = try? NSRegularExpression(pattern: #"//[^\n]*"#)
    private static let blockCommentRegex = try? NSRegularExpression(pattern: #"/\*[\s\S]*?\*/"#)
    private static let hashCommentRegex = try? NSRegularExpression(pattern: #"#[^\n]*"#)

    public static func highlight(code: String, language: String) -> AttributedString {
        var attributed = AttributedString(code)
        guard !code.isEmpty, code.count <= 40_000 else { return attributed }

        let lang = language.lowercased()
        let isHashComment = ["py", "python", "sh", "bash", "zsh", "shell", "yaml", "yml", "toml", "rb", "ruby"].contains(lang)

        // Apply in priority order (lowest -> highest so strings & comments win over keywords inside them)
        applyRegex(typeRegex, color: typeColor, in: code, to: &attributed)
        applyRegex(functionRegex, color: functionColor, group: 1, in: code, to: &attributed)
        applyWordSet(builtinTypes, color: typeColor, in: code, to: &attributed)
        applyWordSet(commonKeywords, color: keywordColor, in: code, to: &attributed)
        applyRegex(numberRegex, color: numberColor, in: code, to: &attributed)

        // Strings (double, single, backtick template)
        applyRegex(doubleStringRegex, color: stringColor, in: code, to: &attributed)
        applyRegex(singleStringRegex, color: stringColor, in: code, to: &attributed)
        applyRegex(backtickStringRegex, color: stringColor, in: code, to: &attributed)

        // Comments (highest priority)
        applyRegex(slashCommentRegex, color: commentColor, in: code, to: &attributed)
        applyRegex(blockCommentRegex, color: commentColor, in: code, to: &attributed)
        if isHashComment {
            applyRegex(hashCommentRegex, color: commentColor, in: code, to: &attributed)
        }

        return attributed
    }

    private static func applyRegex(
        _ regex: NSRegularExpression?,
        color: Color,
        group: Int = 0,
        in source: String,
        to attributed: inout AttributedString
    ) {
        guard let regex else { return }
        let ns = source as NSString
        for match in regex.matches(in: source, range: NSRange(location: 0, length: ns.length)) {
            guard group < match.numberOfRanges else { continue }
            let nsRange = match.range(at: group)
            guard nsRange.location != NSNotFound,
                  let swiftRange = Range(nsRange, in: source),
                  let attrStart = AttributedString.Index(swiftRange.lowerBound, within: attributed),
                  let attrEnd = AttributedString.Index(swiftRange.upperBound, within: attributed)
            else { continue }
            attributed[attrStart..<attrEnd].foregroundColor = color
        }
    }

    private static func applyWordSet(_ words: Set<String>, color: Color, in source: String, to attributed: inout AttributedString) {
        guard let regex = wordRegex else { return }
        let ns = source as NSString
        for match in regex.matches(in: source, range: NSRange(location: 0, length: ns.length)) {
            let word = ns.substring(with: match.range)
            guard words.contains(word),
                  let swiftRange = Range(match.range, in: source),
                  let attrStart = AttributedString.Index(swiftRange.lowerBound, within: attributed),
                  let attrEnd = AttributedString.Index(swiftRange.upperBound, within: attributed)
            else { continue }
            attributed[attrStart..<attrEnd].foregroundColor = color
        }
    }
}
