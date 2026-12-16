import Foundation

public struct TemporarySessionRecord: Identifiable, Codable, Sendable, Equatable {
    public let id: String
    public let title: String
    public let path: String
    public let projectIds: [String]
    public let pinned: Bool
    public let needsReview: Bool
    public let createdAt: String
    public let updatedAt: String

    enum CodingKeys: String, CodingKey {
        case id, title, path, pinned
        case projectIds = "project_ids", needsReview = "needs_review", createdAt = "created_at", updatedAt = "updated_at"
    }

    public init(
        id: String,
        title: String,
        path: String,
        projectIds: [String],
        pinned: Bool,
        needsReview: Bool = false,
        createdAt: String,
        updatedAt: String
    ) {
        self.id = id
        self.title = title
        self.path = path
        self.projectIds = projectIds
        self.pinned = pinned
        self.needsReview = needsReview
        self.createdAt = createdAt
        self.updatedAt = updatedAt
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        title = try c.decode(String.self, forKey: .title)
        path = try c.decode(String.self, forKey: .path)
        projectIds = try c.decode([String].self, forKey: .projectIds)
        pinned = try c.decode(Bool.self, forKey: .pinned)
        needsReview = try c.decodeIfPresent(Bool.self, forKey: .needsReview) ?? false
        createdAt = try c.decode(String.self, forKey: .createdAt)
        updatedAt = try c.decode(String.self, forKey: .updatedAt)
    }

    func expired(days: Int, now: Date) -> Bool {
        guard days > 0, !pinned, let last = ISO8601Clock.parse(updatedAt) else { return false }
        return now.timeIntervalSince(last) >= Double(days) * 86_400
    }
}

/// Only promoted references and the idempotency key belong in task snapshots.
public final class SessionStore: Sendable {
    let tasks: TaskStore
    var db: SQLiteDatabase { tasks.db }
    var files: SessionFiles { SessionFiles(paths: tasks.paths) }

    init(tasks: TaskStore) { self.tasks = tasks }

    static func contains(_ id: String, db: SQLiteDatabase) throws -> Bool {
        try !db.query("SELECT 1 FROM temporary_sessions WHERE id = ?", bindings: [.text(id)]).isEmpty
    }

    public func contains(_ id: String) throws -> Bool { try Self.contains(id, db: db) }

    static func references(_ row: SQLiteRow) throws -> [String] {
        try CanonicalJSON.decodeData([String].self, from: Data(row.string("project_ids_json").utf8))
    }

    private func decode(_ row: SQLiteRow) throws -> TemporarySessionRecord {
        let id = try row.string("id")
        try SessionFiles.validate(id)
        return try TemporarySessionRecord(id: id, title: row.string("title"), path: "sessions/temporary/\(id)",
                                          projectIds: Self.references(row),
                                          pinned: row.bool("pinned"),
                                          needsReview: (try? row.bool("needs_review")) ?? false,
                                          createdAt: row.string("created_at"),
                                          updatedAt: row.string("updated_at"))
    }

    public func setNeedsReview(_ id: String, needsReview: Bool) throws {
        try db.execute(
            "UPDATE temporary_sessions SET needs_review = ? WHERE id = ?;",
            bindings: [.integer(needsReview ? 1 : 0), .text(id)]
        )
    }

    @discardableResult
    public func create() throws -> TemporarySessionRecord {
        let id = "S-" + UUID().uuidString
        let now = ISO8601Clock.nowString()
        var created: [URL] = []
        do {
            return try db.inTransaction {
                guard try tasks.getTask(id) == nil else { throw PiTaskError.conflict("ID already in use.") }
                try db.execute("INSERT INTO temporary_sessions(id, created_at, updated_at) VALUES (?, ?, ?)",
                               bindings: [.text(id), .text(now), .text(now)])
                try files.create(id, created: &created)
                return try require(id)
            }
        } catch {
            files.rollback(created)
            throw error
        }
    }

    public func list() throws -> [TemporarySessionRecord] {
        try db.query("SELECT * FROM temporary_sessions ORDER BY pinned DESC, updated_at DESC, rowid DESC").map(decode)
    }

    public func require(_ id: String) throws -> TemporarySessionRecord {
        guard let row = try db.query("SELECT * FROM temporary_sessions WHERE id = ?", bindings: [.text(id)]).first else {
            throw PiTaskError.notFound("Temporary session not found: \(id)")
        }
        let record = try decode(row)
        try files.checkWorkspace(record.id)
        return record
    }

    public func touch(_ id: String, firstMessage: String? = nil) throws {
        let title = String((firstMessage ?? "").split(whereSeparator: \.isWhitespace).joined(separator: " ").prefix(48))
        try db.inTransaction {
            _ = try require(id)
            try db.execute("UPDATE temporary_sessions SET updated_at = ?, title = CASE WHEN title = '' THEN ? ELSE title END WHERE id = ?",
                           bindings: [.text(ISO8601Clock.nowString()), .text(title), .text(id)])
        }
    }

    public func setPinned(_ id: String, pinned: Bool) throws {
        try db.inTransaction {
            _ = try require(id)
            try db.execute("UPDATE temporary_sessions SET pinned = ?, updated_at = ? WHERE id = ?",
                           bindings: [.integer(pinned ? 1 : 0), .text(ISO8601Clock.nowString()), .text(id)])
        }
    }

    public func projectIds(for taskId: String) throws -> [String] {
        if try contains(taskId) { return try require(taskId).projectIds }
        guard let row = try db.query("SELECT project_ids_json FROM tasks WHERE id = ?", bindings: [.text(taskId)]).first else {
            throw PiTaskError.notFound("Unknown task or session: \(taskId)")
        }
        let primary = try tasks.requireTask(taskId).projectId
        return try Self.references(row).filter { $0 != primary }
    }

    public func setProjects(_ id: String, projectIds: [String]) throws {
        try updateProjects(id, ids: projectIds, append: false)
    }

    public func addProject(_ id: String, projectId: String) throws {
        try updateProjects(id, ids: [projectId], append: true)
    }

    static func encoded(_ ids: [String], excluding primary: String) throws -> String {
        var seen: Set<String> = [primary, ""]
        return try CanonicalJSON.encodeCompact(ids.filter { seen.insert($0).inserted })
    }

    func validateProjects(_ ids: [String]) throws {
        let requested = Set(ids).subtracting([""])
        guard !requested.isEmpty else { return }
        let available = try ProjectStore(paths: tasks.paths).list().map(\.id)
        guard requested.isSubset(of: available) else {
            throw PiTaskError.invalidInput("A referenced project is missing or archived. Refresh the project selection.")
        }
    }

    private func updateProjects(_ id: String, ids: [String], append: Bool) throws {
        let permanent = try db.inTransaction {
            try validateProjects(ids)
            let refs = append ? try projectIds(for: id) + ids : ids
            let temporary = try contains(id)
            let primary = temporary ? "" : try tasks.requireTask(id).projectId
            let table = temporary ? "temporary_sessions" : "tasks"
            try db.execute("UPDATE \(table) SET project_ids_json = ?, updated_at = ? WHERE id = ?",
                           bindings: [.text(try Self.encoded(refs, excluding: primary)), .text(ISO8601Clock.nowString()), .text(id)])
            if !temporary { try tasks.snapshots.markPending(.tasks, in: db) }
            return !temporary
        }
        if permanent { try exportTasks() }
    }

    // Serialize read + atomic rename across concurrent CLI references, not
    // just the SQL append, so an older export cannot overwrite a newer one.
    func exportTasks() throws {
        try tasks.snapshots.exportTasks(from: db)
    }

    public func expirationCandidates(days: Int = 7, now: Date = Date()) throws -> [TemporarySessionRecord] {
        try list().filter { $0.expired(days: days, now: now) }
    }

    /// Runtime ownership and pending UI prompts must also be checked by the caller.
    @discardableResult
    public func discardIfExpired(_ id: String, days: Int, now: Date = Date()) throws -> Bool {
        try remove(id, days: days, now: now)
    }

    public func discard(_ id: String) throws {
        _ = try remove(id, days: nil, now: Date())
    }

    private func remove(_ id: String, days: Int?, now: Date) throws -> Bool {
        let removed = try db.inTransaction {
            if let days {
                guard try contains(id), try require(id).expired(days: days, now: now) else { return false }
            } else if try !db.query("SELECT 1 FROM session_cleanup WHERE id = ?", bindings: [.text(id)]).isEmpty {
                return true
            }
            guard try contains(id) else { throw PiTaskError.notFound("Temporary session not found: \(id)") }
            try files.checkRemoval(id)
            try retire(id)
            return true
        }
        if removed { try clean(id) }
        return removed
    }

    // Tombstone commits with the owner change. Never delete a source before COMMIT;
    // an interrupted cleanup can be resumed without touching an unrelated directory.
    func retire(_ id: String) throws {
        try db.execute("INSERT INTO session_cleanup(id) VALUES (?)", bindings: [.text(id)])
        try db.execute("DELETE FROM temporary_sessions WHERE id = ?", bindings: [.text(id)])
    }

    func clean(_ id: String) throws {
        try db.inTransaction {
            guard try !db.query("SELECT 1 FROM session_cleanup WHERE id = ?", bindings: [.text(id)]).isEmpty else { return }
            try files.remove(id)
            try files.removeSlots(id, store: tasks.secrets)
            try db.execute("DELETE FROM session_cleanup WHERE id = ?", bindings: [.text(id)])
        }
    }
}
