import Foundation

/// Lightweight, non-blocking JSONL diagnostic logger for tracking timeline lifecycle,
/// ScrollView geometry anomalies, and user-marked blank screen snapshots.
/// Writes strictly structural/numeric metadata (no message bodies or secrets).
public final class StreamDiagnosticsLogger: @unchecked Sendable {
    public let logFileURL: URL
    public let maxBytes: Int

    private let queue = DispatchQueue(label: "org.pitask.stream-diag", qos: .utility)

    public convenience init(paths: PiTaskPaths, maxBytes: Int = 5 * 1024 * 1024) {
        let url = paths.logsDir.appendingPathComponent("stream-diag.jsonl", isDirectory: false)
        self.init(logFileURL: url, maxBytes: maxBytes)
    }

    public init(logFileURL: URL, maxBytes: Int = 5 * 1024 * 1024) {
        self.logFileURL = logFileURL
        self.maxBytes = max(1024, maxBytes)
    }

    public func record(event: String, taskId: String? = nil, fields: [String: JSONValue] = [:]) {
        var obj: [String: JSONValue] = fields
        obj["ts"] = .string(ISO8601Clock.nowString())
        obj["event"] = .string(event)
        if let taskId, !taskId.isEmpty {
            obj["task_id"] = .string(taskId)
        }
        guard let encoded = try? CanonicalJSON.encodeCompact(JSONValue.object(obj)),
              let data = (encoded + "\n").data(using: .utf8)
        else { return }

        let targetURL = logFileURL
        let limit = maxBytes
        queue.async {
            Self.appendLine(data, to: targetURL, maxBytes: limit)
        }
    }

    public func flushSync() {
        queue.sync {}
    }

    private static func appendLine(_ data: Data, to url: URL, maxBytes: Int) {
        let fm = FileManager.default
        let dir = url.deletingLastPathComponent()
        try? fm.createDirectory(at: dir, withIntermediateDirectories: true)

        if let attrs = try? fm.attributesOfItem(atPath: url.path),
           let size = attrs[.size] as? NSNumber,
           size.intValue >= maxBytes
        {
            let prevURL = dir.appendingPathComponent(
                url.deletingPathExtension().lastPathComponent + ".prev." + url.pathExtension,
                isDirectory: false
            )
            try? fm.removeItem(at: prevURL)
            try? fm.moveItem(at: url, to: prevURL)
        }

        if fm.fileExists(atPath: url.path), let handle = try? FileHandle(forWritingTo: url) {
            _ = try? handle.seekToEnd()
            try? handle.write(contentsOf: data)
            try? handle.close()
        } else {
            try? data.write(to: url, options: .atomic)
        }
    }
}
