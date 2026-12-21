import Foundation

public enum TodoTriageAction: String, Codable, Sendable, CaseIterable {
    case moveToProject = "move_to_project"
    case moveToTask = "move_to_task"
    case markDone = "mark_done"
    case dismiss = "dismiss"
}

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
        status: TodoStatus? = nil,
        unassignedTaskOnly: Bool = false
    ) throws -> [TodoRecord] {
        var clauses: [String] = []
        var bindings: [SQLiteValue] = []
        if unassignedTaskOnly {
            clauses.append("task_id IS NULL")
        } else if let taskId {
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
        sourceTaskId: String? = nil,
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
        let cleanTaskId = normalizeOptionalId(taskId)
        let cleanSourceTaskId = normalizeOptionalId(sourceTaskId)

        try snapshots.mutate(.todos, in: db) {
            try snapshots.checkFirstTodoWrite(db)
            try db.execute(
                """
                INSERT INTO todos (id, title, task_id, source_task_id, project_id, due_at, status, note, actor, created_at, updated_at)
                VALUES (?, ?, ?, ?, ?, ?, 'open', ?, ?, ?, ?);
                """,
                bindings: [
                    .text(id),
                    .text(cleanTitle),
                    cleanTaskId.map { .text($0) } ?? .null,
                    cleanSourceTaskId.map { .text($0) } ?? .null,
                    .text(projectId.trimmingCharacters(in: .whitespacesAndNewlines)),
                    .text(dueAt.trimmingCharacters(in: .whitespacesAndNewlines)),
                    .text(note),
                    .text(actor),
                    .text(nowStr),
                    .text(nowStr),
                ]
            )
        }
        let rows = try db.query("SELECT * FROM todos WHERE id = ?;", bindings: [.text(id)])
        guard let first = rows.first else {
            throw PiTaskError.notFound("Todo '\(id)' not found after insert.")
        }
        return try decodeTodo(first)
    }

    @discardableResult
    public func updateStatus(id: String, status: TodoStatus, note: String? = nil, now: Date = Date()) throws -> TodoRecord {
        let nowStr = ISO8601Clock.nowString(date: now)
        try snapshots.mutate(.todos, in: db) {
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
            guard try db.changes() > 0 else {
                throw PiTaskError.notFound("Todo not found: '\(id)'")
            }
        }
        let rows = try db.query("SELECT * FROM todos WHERE id = ?;", bindings: [.text(id)])
        guard let first = rows.first else {
            throw PiTaskError.notFound("Todo '\(id)' not found.")
        }
        return try decodeTodo(first)
    }

    @discardableResult
    public func update(
        id: String,
        title: String? = nil,
        note: String? = nil,
        dueAt: String? = nil,
        status: TodoStatus? = nil,
        taskId: String?? = nil,
        projectId: String? = nil,
        sourceTaskId: String?? = nil,
        now: Date = Date()
    ) throws -> TodoRecord {
        let existingRows = try db.query("SELECT * FROM todos WHERE id = ?;", bindings: [.text(id)])
        guard let existingRow = existingRows.first else {
            throw PiTaskError.notFound("Todo not found: '\(id)'")
        }
        let existing = try decodeTodo(existingRow)

        var sets: [String] = []
        var bindings: [SQLiteValue] = []
        if let title {
            let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else {
                throw PiTaskError.invalidInput("Todo title cannot be empty.")
            }
            sets.append("title = ?")
            bindings.append(.text(trimmed))
        }
        if let note {
            sets.append("note = ?")
            bindings.append(.text(note.trimmingCharacters(in: .whitespacesAndNewlines)))
        }
        if let dueAt {
            sets.append("due_at = ?")
            bindings.append(.text(dueAt.trimmingCharacters(in: .whitespacesAndNewlines)))
        }
        if let status {
            sets.append("status = ?")
            bindings.append(.text(status.rawValue))
        }
        if let projectId {
            sets.append("project_id = ?")
            bindings.append(.text(projectId.trimmingCharacters(in: .whitespacesAndNewlines)))
        }
        if let rawNewTaskId = taskId {
            let normalizedNewTaskId = normalizeOptionalId(rawNewTaskId)
            sets.append("task_id = ?")
            bindings.append(normalizedNewTaskId.map { .text($0) } ?? .null)

            // Automatically preserve the original task as structured provenance when moving/detaching.
            if sourceTaskId == nil,
               existing.sourceTaskId == nil,
               let oldTaskId = existing.taskId,
               oldTaskId != normalizedNewTaskId
            {
                sets.append("source_task_id = ?")
                bindings.append(.text(oldTaskId))
            }
        }
        if let rawSourceTaskId = sourceTaskId {
            let normalizedSource = normalizeOptionalId(rawSourceTaskId)
            sets.append("source_task_id = ?")
            bindings.append(normalizedSource.map { .text($0) } ?? .null)
        }
        guard !sets.isEmpty else {
            return existing
        }
        let nowStr = ISO8601Clock.nowString(date: now)
        sets.append("updated_at = ?")
        bindings.append(.text(nowStr))
        bindings.append(.text(id))
        try snapshots.mutate(.todos, in: db) {
            try db.execute(
                "UPDATE todos SET \(sets.joined(separator: ", ")) WHERE id = ?;",
                bindings: bindings
            )
            guard try db.changes() > 0 else {
                throw PiTaskError.notFound("Todo not found: '\(id)'")
            }
        }
        let rows = try db.query("SELECT * FROM todos WHERE id = ?;", bindings: [.text(id)])
        guard let first = rows.first else {
            throw PiTaskError.notFound("Todo '\(id)' not found.")
        }
        return try decodeTodo(first)
    }

    @discardableResult
    public func triageTaskTodos(
        fromTaskId: String,
        action: TodoTriageAction,
        targetTaskId: String? = nil,
        targetProjectId: String? = nil,
        now: Date = Date()
    ) throws -> [TodoRecord] {
        let cleanFrom = fromTaskId.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanFrom.isEmpty else {
            throw PiTaskError.invalidInput("Source task ID cannot be empty.")
        }
        let nowStr = ISO8601Clock.nowString(date: now)
        var affectedIds: [String] = []

        try snapshots.mutate(.todos, in: db) {
            let idRows = try db.query(
                "SELECT id FROM todos WHERE task_id = ? AND status = 'open' ORDER BY created_at DESC, id ASC;",
                bindings: [.text(cleanFrom)]
            )
            affectedIds = try idRows.map { try $0.string("id") }
            guard !affectedIds.isEmpty else { return }

            switch action {
            case .moveToProject:
                let cleanProj = targetProjectId?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                if !cleanProj.isEmpty {
                    try db.execute(
                        """
                        UPDATE todos
                        SET task_id = NULL,
                            source_task_id = COALESCE(source_task_id, task_id),
                            project_id = CASE WHEN project_id = '' THEN ? ELSE project_id END,
                            updated_at = ?
                        WHERE task_id = ? AND status = 'open';
                        """,
                        bindings: [.text(cleanProj), .text(nowStr), .text(cleanFrom)]
                    )
                } else {
                    try db.execute(
                        """
                        UPDATE todos
                        SET task_id = NULL,
                            source_task_id = COALESCE(source_task_id, task_id),
                            updated_at = ?
                        WHERE task_id = ? AND status = 'open';
                        """,
                        bindings: [.text(nowStr), .text(cleanFrom)]
                    )
                }

            case .moveToTask:
                guard let cleanTarget = normalizeOptionalId(targetTaskId) else {
                    throw PiTaskError.invalidInput("Target task ID is required when moving todos to another task.")
                }
                guard cleanTarget != cleanFrom else { return }
                try db.execute(
                    """
                    UPDATE todos
                    SET task_id = ?,
                        source_task_id = COALESCE(source_task_id, task_id),
                        updated_at = ?
                    WHERE task_id = ? AND status = 'open';
                    """,
                    bindings: [.text(cleanTarget), .text(nowStr), .text(cleanFrom)]
                )

            case .markDone:
                try db.execute(
                    "UPDATE todos SET status = 'done', updated_at = ? WHERE task_id = ? AND status = 'open';",
                    bindings: [.text(nowStr), .text(cleanFrom)]
                )

            case .dismiss:
                try db.execute(
                    "UPDATE todos SET status = 'dismissed', updated_at = ? WHERE task_id = ? AND status = 'open';",
                    bindings: [.text(nowStr), .text(cleanFrom)]
                )
            }
        }

        guard !affectedIds.isEmpty else { return [] }
        let placeholders = Array(repeating: "?", count: affectedIds.count).joined(separator: ", ")
        let rows = try db.query(
            "SELECT * FROM todos WHERE id IN (\(placeholders)) ORDER BY created_at DESC, id ASC;",
            bindings: affectedIds.map { .text($0) }
        )
        return try rows.map(decodeTodo)
    }

    private func normalizeOptionalId(_ raw: String?) -> String? {
        guard let trimmed = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty else {
            return nil
        }
        return trimmed
    }

    private func decodeTodo(_ row: SQLiteRow) throws -> TodoRecord {
        TodoRecord(
            id: try row.string("id"),
            title: try row.string("title"),
            taskId: try row.optionalString("task_id"),
            sourceTaskId: try row.optionalString("source_task_id"),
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
