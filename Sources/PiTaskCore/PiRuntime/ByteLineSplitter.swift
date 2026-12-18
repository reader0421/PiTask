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
        var lines: [Data] = []
        var start = chunk.startIndex
        while let lf = chunk[start...].firstIndex(of: 0x0A) {
            buffer.append(chunk[start..<lf])
            if let frame = finish() { lines.append(frame) }
            start = chunk.index(after: lf)
        }
        buffer.append(chunk[start...])
        return lines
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

    /// Stream large transcripts without retaining the complete file and a second
    /// array of all frames. Peak input storage is one chunk plus the longest line.
    static func forEachFrame(in url: URL, byteLimit: Int? = nil, _ visit: (Data) -> Void) throws {
        let file = try FileHandle(forReadingFrom: url)
        defer { try? file.close() }
        var splitter = ByteLineSplitter()
        var remaining = byteLimit ?? Int.max
        while remaining > 0 {
            try Task.checkCancellation()
            guard let bytes = try file.read(upToCount: min(remaining, 64 * 1024)), !bytes.isEmpty else { break }
            remaining -= bytes.count
            for frame in splitter.append(bytes) { visit(frame) }
        }
        if let tail = splitter.finish() { visit(tail) }
    }

    /// Stream frames until `visit` returns `true` (stop) or EOF is reached.
    static func forEachFrameUntilStop(in url: URL, byteLimit: Int? = nil, _ visit: (Data) -> Bool) throws {
        let file = try FileHandle(forReadingFrom: url)
        defer { try? file.close() }
        var splitter = ByteLineSplitter()
        var remaining = byteLimit ?? Int.max
        while remaining > 0 {
            try Task.checkCancellation()
            guard let bytes = try file.read(upToCount: min(remaining, 64 * 1024)), !bytes.isEmpty else { break }
            remaining -= bytes.count
            for frame in splitter.append(bytes) {
                if visit(frame) { return }
            }
        }
        if let tail = splitter.finish() {
            _ = visit(tail)
        }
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
