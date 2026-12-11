import Foundation

/// Strict byte-level JSONL frame splitter that ONLY splits on ASCII `0x0A` (`\n`),
/// stripping an optional preceding `0x0D` (`\r`).
///
/// Unlike `FileHandle.bytes.lines` or `CharacterSet.newlines`, this splitter NEVER breaks
/// on Unicode `U+2028` (Line Separator) or `U+2029` (Paragraph Separator) inside JSON strings.
public struct ByteLineSplitter: Sendable {
    private var buffer = Data()

    public init() {}

    /// Appends raw bytes from a pipe/stream and returns all complete `0x0A`-terminated frames.
    public mutating func append(_ chunk: Data) -> [Data] {
        guard !chunk.isEmpty else { return [] }
        buffer.append(chunk)
        return drainCompleteLines()
    }

    /// Flushes any trailing bytes remaining at EOF (if non-empty).
    public mutating func finish() -> Data? {
        guard !buffer.isEmpty else { return nil }
        var remaining = buffer
        buffer.removeAll(keepingCapacity: false)
        if remaining.last == 0x0D {
            remaining.removeLast()
        }
        return remaining.isEmpty ? nil : remaining
    }

    private mutating func drainCompleteLines() -> [Data] {
        var lines: [Data] = []
        var searchStart = buffer.startIndex

        while let newlineIdx = buffer[searchStart...].firstIndex(of: 0x0A) {
            var lineEnd = newlineIdx
            if lineEnd > searchStart && buffer[buffer.index(before: lineEnd)] == 0x0D {
                lineEnd = buffer.index(before: lineEnd)
            }
            let frame = Data(buffer[searchStart..<lineEnd])
            if !frame.isEmpty {
                lines.append(frame)
            }
            searchStart = buffer.index(after: newlineIdx)
        }

        if searchStart > buffer.startIndex {
            buffer.removeSubrange(buffer.startIndex..<searchStart)
        }
        return lines
    }

    /// Convenience helper to split a complete file/blob strictly by `0x0A`.
    public static func splitAll(_ data: Data) -> [Data] {
        var splitter = ByteLineSplitter()
        var frames = splitter.append(data)
        if let tail = splitter.finish() {
            frames.append(tail)
        }
        return frames
    }
}
