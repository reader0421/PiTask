import Foundation

/// Store for cross-task todos (`todos` table + `snapshots/todos.json`).
public final class TodoStore: Sendable {
    public let db: SQLiteDatabase
    public let snapshots: SnapshotManager

    public init(db: SQLiteDatabase, snapshots: SnapshotManager) {
        self.db = db
        self.snapshots = snapshots
    }

    public func list(
        taskId: String? = nil,
        projectId: String? = nil,
        status: TodoStatus? = nil
    ) throws -> [TodoRecord] {
        var clauses: [String] = []
        var bindings: [SQLiteValue] = []
        if let taskId {
            clauses.append("task_id = ?")
            bindings.append(.text(taskId))
        }
        if let projectId {
            clauses.append("project_id = ?")
            bindings.append(.text(projectId))
        }
        if let status {
            clauses.append("status = ?")
            bindings.append(.text(status.rawValue))
        }
        let whereClause = clauses.isEmpty ? "" : " WHERE " + clauses.joined(separator: " AND ")
        let rows = try db.query("SELECT * FROM todos\(whereClause) ORDER BY created_at DESC, id ASC;", bindings: bindings)
        return try rows.map(decodeTodo)
    }

    @discardableResult
    public func add(
        id customId: String? = nil,
        title: String,
        taskId: String? = nil,
        projectId: String = "",
        dueAt: String = "",
        note: String = "",
        actor: String = "cli",
        now: Date = Date()
    ) throws -> TodoRecord {
        let cleanTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanTitle.isEmpty else {
            throw PiTaskError.invalidInput("Todo title cannot be empty.")
        }
        let id = (customId?.trimmingCharacters(in: .whitespacesAndNewlines)).flatMap { $0.isEmpty ? nil : $0 }
            ?? "TD-\(String(UUID().uuidString.prefix(8)).uppercased())"
        let nowStr = ISO8601Clock.nowString(date: now)

        try db.inTransaction {
            try db.execute(
                """
                INSERT INTO todos (id, title, task_id, project_id, due_at, status, note, actor, created_at, updated_at)
                VALUES (?, ?, ?, ?, ?, 'open', ?, ?, ?, ?);
                """,
                bindings: [
                    .text(id),
                    .text(cleanTitle),
                    taskId.flatMap { $0.isEmpty ? nil : .text($0) } ?? .null,
                    .text(projectId),
                    .text(dueAt),
                    .text(note),
                    .text(actor),
                    .text(nowStr),
                    .text(nowStr),
                ]
            )
        }
        try snapshots.exportTodos(from: db)
        let rows = try db.query("SELECT * FROM todos WHERE id = ?;", bindings: [.text(id)])
        guard let first = rows.first else {
            throw PiTaskError.notFound("Todo '\(id)' not found after insert.")
        }
        return try decodeTodo(first)
    }

    @discardableResult
    public func updateStatus(id: String, status: TodoStatus, note: String? = nil, now: Date = Date()) throws -> TodoRecord {
        let nowStr = ISO8601Clock.nowString(date: now)
        let updated: Int32 = try db.inTransaction {
            if let note {
                try db.execute(
                    "UPDATE todos SET status = ?, note = ?, updated_at = ? WHERE id = ?;",
                    bindings: [.text(status.rawValue), .text(note), .text(nowStr), .text(id)]
                )
            } else {
                try db.execute(
                    "UPDATE todos SET status = ?, updated_at = ? WHERE id = ?;",
                    bindings: [.text(status.rawValue), .text(nowStr), .text(id)]
                )
            }
            return try db.changes()
        }
        guard updated > 0 else {
            throw PiTaskError.notFound("Todo not found: '\(id)'")
        }
        try snapshots.exportTodos(from: db)
        let rows = try db.query("SELECT * FROM todos WHERE id = ?;", bindings: [.text(id)])
        guard let first = rows.first else {
            throw PiTaskError.notFound("Todo '\(id)' not found.")
        }
        return try decodeTodo(first)
    }

    private func decodeTodo(_ row: SQLiteRow) throws -> TodoRecord {
        TodoRecord(
            id: try row.string("id"),
            title: try row.string("title"),
            taskId: try row.optionalString("task_id"),
            projectId: try row.string("project_id"),
            dueAt: try row.string("due_at"),
            status: TodoStatus(rawValue: try row.string("status")) ?? .open,
            note: try row.string("note"),
            actor: try row.string("actor"),
            createdAt: try row.string("created_at"),
            updatedAt: try row.string("updated_at")
        )
    }
}
