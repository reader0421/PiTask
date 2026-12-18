import Darwin
import Foundation

// MARK: - Live Log Stream Models

public enum LogStreamStatus: String, Codable, Sendable, CaseIterable {
    case active
    case finished
    case failed
    case archived
}

public struct LogStreamRecord: Codable, Sendable, Equatable, Identifiable {
    public var id: String
    public var taskId: String
    public var title: String
    public var command: String
    public var filePath: String
    public var status: LogStreamStatus
    public var pid: Int32?
    public var note: String
    public var createdAt: String
    public var updatedAt: String
    public var finishedAt: String?
    /// Real-time POSIX PID probe when `pid` is set (`nil` if no PID was registered).
    public var processAlive: Bool?
    /// Current managed output file size in bytes (best-effort snapshot at query time).
    public var fileSizeBytes: UInt64?

    public init(
        id: String,
        taskId: String,
        title: String,
        command: String = "",
        filePath: String,
        status: LogStreamStatus = .active,
        pid: Int32? = nil,
        note: String = "",
        createdAt: String,
        updatedAt: String,
        finishedAt: String? = nil,
        processAlive: Bool? = nil,
        fileSizeBytes: UInt64? = nil
    ) {
        self.id = id
        self.taskId = taskId
        self.title = title
        self.command = command
        self.filePath = filePath
        self.status = status
        self.pid = pid
        self.note = note
        self.createdAt = createdAt
        self.updatedAt = updatedAt
        self.finishedAt = finishedAt
        self.processAlive = processAlive
        self.fileSizeBytes = fileSizeBytes
    }

    enum CodingKeys: String, CodingKey {
        case id
        case taskId = "task_id"
        case title
        case command
        case filePath = "file_path"
        case status
        case pid
        case note
        case createdAt = "created_at"
        case updatedAt = "updated_at"
        case finishedAt = "finished_at"
        case processAlive = "process_alive"
        case fileSizeBytes = "file_size_bytes"
    }

    /// Zero-overhead POSIX probe to check whether the associated background process is still alive.
    public var isProcessAlive: Bool {
        guard status == .active else { return false }
        return Self.probeProcessAlive(pid) ?? false
    }

    public static func probeProcessAlive(_ pid: Int32?) -> Bool? {
        guard let pid, pid > 0 else { return nil }
        if kill(pid, 0) == 0 { return true }
        return errno == EPERM
    }
}

public struct LogTailResult: Codable, Sendable, Equatable {
    public var id: String
    public var taskId: String
    public var title: String
    public var filePath: String
    public var status: LogStreamStatus
    public var fileSizeBytes: UInt64
    public var lineCount: Int
    public var content: String

    enum CodingKeys: String, CodingKey {
        case id
        case taskId = "task_id"
        case title
        case filePath = "file_path"
        case status
        case fileSizeBytes = "file_size_bytes"
        case lineCount = "line_count"
        case content
    }
}

public struct LogReadChunk: Sendable, Equatable {
    public var appendedText: String
    public var resetBuffer: Bool
    public var newOffset: UInt64
    public var fileSize: UInt64
    public var modifiedAt: Date?

    public init(
        appendedText: String,
        resetBuffer: Bool,
        newOffset: UInt64,
        fileSize: UInt64,
        modifiedAt: Date?
    ) {
        self.appendedText = appendedText
        self.resetBuffer = resetBuffer
        self.newOffset = newOffset
        self.fileSize = fileSize
        self.modifiedAt = modifiedAt
    }
}

// MARK: - LogStreamStore

public final class LogStreamStore: Sendable {
    private let db: SQLiteDatabase
    private let paths: PiTaskPaths

    public init(db: SQLiteDatabase, paths: PiTaskPaths) {
        self.db = db
        self.paths = paths
    }

    @discardableResult
    public func create(
        taskId: String,
        title: String,
        command: String = "",
        pid: Int32? = nil,
        customId: String? = nil,
        note: String = "",
        now: Date = Date()
    ) throws -> LogStreamRecord {
        let cleanTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanTitle.isEmpty else {
            throw PiTaskError.invalidInput("Log stream title cannot be empty.")
        }

        let taskRows = try db.query("SELECT id FROM tasks WHERE id = ?;", bindings: [.text(taskId)])
        guard !taskRows.isEmpty else {
            throw PiTaskError.notFound("Task '\(taskId)' not found.")
        }

        let streamId: String
        if let customId, !customId.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            streamId = Self.sanitizeFileSegment(customId.trimmingCharacters(in: .whitespacesAndNewlines))
        } else {
            streamId = "L-\(UUID().uuidString.prefix(8).uppercased())"
        }

        if try get(id: streamId) != nil {
            throw PiTaskError.conflict("Log stream '\(streamId)' already exists.")
        }

        let dirURL = Self.taskLogsDirectory(for: taskId, paths: paths)
        try FileManager.default.createDirectory(at: dirURL, withIntermediateDirectories: true)

        let fileURL = dirURL.appendingPathComponent("\(streamId).log", isDirectory: false)
        if !FileManager.default.fileExists(atPath: fileURL.path) {
            FileManager.default.createFile(atPath: fileURL.path, contents: Data(), attributes: nil)
        }

        let nowStr = ISO8601Clock.nowString(date: now)
        try db.execute(
            """
            INSERT INTO log_streams (id, task_id, title, command, file_path, status, pid, note, created_at, updated_at, finished_at)
            VALUES (?, ?, ?, ?, ?, 'active', ?, ?, ?, ?, NULL);
            """,
            bindings: [
                .text(streamId),
                .text(taskId),
                .text(cleanTitle),
                .text(command),
                .text(fileURL.path),
                pid.map { .integer(Int64($0)) } ?? .null,
                .text(note),
                .text(nowStr),
                .text(nowStr),
            ]
        )

        return try require(id: streamId)
    }

    public func get(id: String) throws -> LogStreamRecord? {
        let rows = try db.query("SELECT * FROM log_streams WHERE id = ?;", bindings: [.text(id)])
        return try rows.first.map(decode)
    }

    public func require(id: String) throws -> LogStreamRecord {
        guard let rec = try get(id: id) else {
            throw PiTaskError.notFound("Log stream '\(id)' not found.")
        }
        return rec
    }

    public func list(
        taskId: String? = nil,
        status: LogStreamStatus? = nil,
        includeArchived: Bool = false
    ) throws -> [LogStreamRecord] {
        var clauses: [String] = []
        var bindings: [SQLiteValue] = []
        if let taskId, !taskId.isEmpty {
            clauses.append("task_id = ?")
            bindings.append(.text(taskId))
        }
        if let status {
            clauses.append("status = ?")
            bindings.append(.text(status.rawValue))
        } else if !includeArchived {
            clauses.append("status != 'archived'")
        }
        var sql = "SELECT * FROM log_streams"
        if !clauses.isEmpty {
            sql += " WHERE " + clauses.joined(separator: " AND ")
        }
        sql += " ORDER BY CASE status WHEN 'active' THEN 0 WHEN 'failed' THEN 1 WHEN 'finished' THEN 2 ELSE 3 END, updated_at DESC;"
        let rows = try db.query(sql, bindings: bindings)
        return try rows.map(decode)
    }

    @discardableResult
    public func update(
        id: String,
        title: String? = nil,
        status: LogStreamStatus? = nil,
        pid: Int32? = nil,
        note: String? = nil,
        now: Date = Date()
    ) throws -> LogStreamRecord {
        let existing = try require(id: id)
        let newTitle = title?.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty ?? existing.title
        let newStatus = status ?? existing.status
        let newPid = pid ?? existing.pid
        let newNote = note ?? existing.note
        let nowStr = ISO8601Clock.nowString(date: now)
        let finishedAt: String? = {
            if newStatus == .finished || newStatus == .failed || newStatus == .archived {
                return existing.finishedAt ?? nowStr
            }
            return nil
        }()

        try db.execute(
            """
            UPDATE log_streams
            SET title = ?, status = ?, pid = ?, note = ?, updated_at = ?, finished_at = ?
            WHERE id = ?;
            """,
            bindings: [
                .text(newTitle),
                .text(newStatus.rawValue),
                newPid.map { .integer(Int64($0)) } ?? .null,
                .text(newNote),
                .text(nowStr),
                finishedAt.map(SQLiteValue.text) ?? .null,
                .text(id),
            ]
        )
        return try require(id: id)
    }

    public func delete(id: String, removeFile: Bool = true) throws {
        let existing = try require(id: id)
        try db.execute("DELETE FROM log_streams WHERE id = ?;", bindings: [.text(id)])
        if removeFile, FileManager.default.fileExists(atPath: existing.filePath) {
            try? FileManager.default.removeItem(atPath: existing.filePath)
        }
    }

    /// Transitions any `active` log stream whose registered POSIX PID has exited to `finished`.
    @discardableResult
    public func reconcileExitedProcesses(now: Date = Date()) throws -> Int {
        let active = try list(status: .active, includeArchived: false)
        let nowStr = ISO8601Clock.nowString(date: now)
        var updated = 0
        for rec in active {
            guard let pid = rec.pid, LogStreamRecord.probeProcessAlive(pid) == false else { continue }
            try db.execute(
                """
                UPDATE log_streams
                SET status = 'finished', updated_at = ?, finished_at = COALESCE(finished_at, ?)
                WHERE id = ? AND status = 'active';
                """,
                bindings: [.text(nowStr), .text(nowStr), .text(rec.id)]
            )
            updated += 1
        }
        return updated
    }

    /// Marks `active` streams without a live PID under a completed/archived task as `finished`.
    @discardableResult
    public func finishForCompletedTask(taskId: String, now: Date = Date()) throws -> Int {
        let active = try list(taskId: taskId, status: .active, includeArchived: false)
        let nowStr = ISO8601Clock.nowString(date: now)
        var updated = 0
        for rec in active {
            if let pid = rec.pid, LogStreamRecord.probeProcessAlive(pid) == true {
                continue
            }
            try db.execute(
                """
                UPDATE log_streams
                SET status = 'finished', updated_at = ?, finished_at = COALESCE(finished_at, ?)
                WHERE id = ? AND status = 'active';
                """,
                bindings: [.text(nowStr), .text(nowStr), .text(rec.id)]
            )
            updated += 1
        }
        return updated
    }

    /// Deletes non-active log streams (and their disk files) older than `days` days.
    @discardableResult
    public func purgeExpired(olderThanDays days: Int, now: Date = Date()) throws -> Int {
        guard days > 0 else { return 0 }
        let cutoff = ISO8601Clock.nowString(date: now.addingTimeInterval(-Double(days) * 86_400))
        let rows = try db.query(
            """
            SELECT id, file_path FROM log_streams
            WHERE status != 'active' AND COALESCE(finished_at, updated_at) <= ?;
            """,
            bindings: [.text(cutoff)]
        )
        guard !rows.isEmpty else { return 0 }
        let fm = FileManager.default
        var removed = 0
        for row in rows {
            let id = try row.string("id")
            let path = try row.string("file_path")
            try db.execute("DELETE FROM log_streams WHERE id = ?;", bindings: [.text(id)])
            if fm.fileExists(atPath: path) {
                try? fm.removeItem(atPath: path)
            }
            removed += 1
        }
        return removed
    }

    /// Deletes all finished/failed/archived log streams (and their disk files), optionally scoped to one task.
    @discardableResult
    public func purgeFinished(taskId: String? = nil) throws -> Int {
        let rows: [SQLiteRow]
        if let taskId, !taskId.isEmpty {
            rows = try db.query(
                "SELECT id, file_path FROM log_streams WHERE task_id = ? AND status != 'active';",
                bindings: [.text(taskId)]
            )
        } else {
            rows = try db.query("SELECT id, file_path FROM log_streams WHERE status != 'active';")
        }
        guard !rows.isEmpty else { return 0 }
        let fm = FileManager.default
        var removed = 0
        for row in rows {
            let id = try row.string("id")
            let path = try row.string("file_path")
            try db.execute("DELETE FROM log_streams WHERE id = ?;", bindings: [.text(id)])
            if fm.fileExists(atPath: path) {
                try? fm.removeItem(atPath: path)
            }
            removed += 1
        }
        return removed
    }

    /// Reads the tail lines of a managed log stream without loading huge files into memory.
    public func tail(id: String, lines: Int = 100, maxBytes: Int = 256 * 1024) throws -> LogTailResult {
        let rec = try require(id: id)
        let clampedLines = max(1, min(lines, 2000))
        let chunk = Self.readIncremental(filePath: rec.filePath, fromOffset: nil, initialTailBytes: maxBytes)
        let allLines = chunk.appendedText.components(separatedBy: "\n")
        let trimmedTrailing = allLines.last == "" ? Array(allLines.dropLast()) : allLines
        let tailSlice = trimmedTrailing.suffix(clampedLines)
        return LogTailResult(
            id: rec.id,
            taskId: rec.taskId,
            title: rec.title,
            filePath: rec.filePath,
            status: rec.status,
            fileSizeBytes: chunk.fileSize,
            lineCount: tailSlice.count,
            content: tailSlice.joined(separator: "\n")
        )
    }

    /// Reads new bytes appended after `fromOffset`, or the last `initialTailBytes` when `fromOffset == nil`.
    /// Handles file truncation/recreation gracefully by setting `resetBuffer = true`.
    public static func readIncremental(
        filePath: String,
        fromOffset: UInt64?,
        initialTailBytes: Int = 512 * 1024,
        maxDeltaBytes: Int = 512 * 1024
    ) -> LogReadChunk {
        let fm = FileManager.default
        guard let attrs = try? fm.attributesOfItem(atPath: filePath) else {
            return LogReadChunk(appendedText: "", resetBuffer: false, newOffset: fromOffset ?? 0, fileSize: 0, modifiedAt: nil)
        }
        let fileSize = (attrs[.size] as? NSNumber)?.uint64Value ?? 0
        let modifiedAt = attrs[.modificationDate] as? Date

        guard fileSize > 0 else {
            let truncated = (fromOffset ?? 0) > 0
            return LogReadChunk(appendedText: "", resetBuffer: truncated, newOffset: 0, fileSize: 0, modifiedAt: modifiedAt)
        }

        guard let handle = FileHandle(forReadingAtPath: filePath) else {
            return LogReadChunk(appendedText: "", resetBuffer: false, newOffset: fromOffset ?? 0, fileSize: fileSize, modifiedAt: modifiedAt)
        }
        defer { try? handle.close() }

        let startOffset: UInt64
        let resetBuffer: Bool
        if let fromOffset {
            if fileSize < fromOffset {
                // File was truncated or recreated; reload tail
                startOffset = fileSize > UInt64(initialTailBytes) ? (fileSize - UInt64(initialTailBytes)) : 0
                resetBuffer = true
            } else if fileSize == fromOffset {
                return LogReadChunk(appendedText: "", resetBuffer: false, newOffset: fromOffset, fileSize: fileSize, modifiedAt: modifiedAt)
            } else {
                // Cap single delta read if a huge burst occurred
                if fileSize - fromOffset > UInt64(maxDeltaBytes) {
                    startOffset = fileSize - UInt64(maxDeltaBytes)
                    resetBuffer = true
                } else {
                    startOffset = fromOffset
                    resetBuffer = false
                }
            }
        } else {
            startOffset = fileSize > UInt64(initialTailBytes) ? (fileSize - UInt64(initialTailBytes)) : 0
            resetBuffer = true
        }

        do {
            try handle.seek(toOffset: startOffset)
            let data = try handle.readToEnd() ?? Data()
            var text = String(decoding: data, as: UTF8.self)
            // If we jumped into the middle of a large file, drop the partial first line for cleanliness
            if startOffset > 0, resetBuffer, let nl = text.firstIndex(of: "\n") {
                text = String(text[text.index(after: nl)...])
            }
            return LogReadChunk(
                appendedText: text,
                resetBuffer: resetBuffer,
                newOffset: startOffset + UInt64(data.count),
                fileSize: fileSize,
                modifiedAt: modifiedAt
            )
        } catch {
            return LogReadChunk(appendedText: "", resetBuffer: false, newOffset: fromOffset ?? 0, fileSize: fileSize, modifiedAt: modifiedAt)
        }
    }

    private func decode(_ row: SQLiteRow) throws -> LogStreamRecord {
        let rawStatus = try row.string("status")
        let status = LogStreamStatus(rawValue: rawStatus) ?? .active
        let filePath = try row.string("file_path")
        let pid = try row.optionalInt64("pid").map(Int32.init)
        let fileSize: UInt64? = {
            guard let attrs = try? FileManager.default.attributesOfItem(atPath: filePath),
                  let num = attrs[.size] as? NSNumber
            else { return nil }
            return num.uint64Value
        }()
        return LogStreamRecord(
            id: try row.string("id"),
            taskId: try row.string("task_id"),
            title: try row.string("title"),
            command: try row.string("command"),
            filePath: filePath,
            status: status,
            pid: pid,
            note: try row.string("note"),
            createdAt: try row.string("created_at"),
            updatedAt: try row.string("updated_at"),
            finishedAt: try row.optionalString("finished_at"),
            processAlive: status == .active ? LogStreamRecord.probeProcessAlive(pid) : false,
            fileSizeBytes: fileSize
        )
    }

    public static func taskLogsDirectory(for taskId: String, paths: PiTaskPaths) -> URL {
        paths.logsDir.appendingPathComponent(sanitizeFileSegment(taskId), isDirectory: true)
    }

    public static func sanitizeFileSegment(_ raw: String) -> String {
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-_."))
        let cleaned = raw.unicodeScalars.map { allowed.contains($0) ? Character($0) : "-" }
        let str = String(cleaned).trimmingCharacters(in: CharacterSet(charactersIn: "-"))
        return str.isEmpty ? "log" : String(str.prefix(64))
    }
}

private extension String {
    var nilIfEmpty: String? {
        isEmpty ? nil : self
    }
}
