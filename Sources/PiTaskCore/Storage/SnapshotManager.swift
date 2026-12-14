import Foundation

// MARK: - Snapshot Wire Models

public struct TaskSnapshotItem: Codable, Sendable, Equatable {
    public var id: String
    public var parentId: String?
    public var launch: TaskLaunchOptions?
    public var sourceSessionId: String?
    public var projectIds: [String]?
    public var projectId: String
    public var title: String
    public var status: String
    public var wakePolicy: String
    public var path: String
    public var archiveNote: String
    public var sortOrder: Int
    public var createdAt: String
    public var updatedAt: String

    enum CodingKeys: String, CodingKey {
        case id
        case parentId = "parent_id"
        case launch
        case sourceSessionId = "source_session_id"
        case projectIds = "project_ids"
        case projectId = "project_id"
        case title
        case status
        case wakePolicy = "wake_policy"
        case path
        case archiveNote = "archive_note"
        case sortOrder = "sort_order"
        case createdAt = "created_at"
        case updatedAt = "updated_at"
    }
}

public struct MilestoneSnapshotItem: Codable, Sendable, Equatable {
    public var id: String
    public var taskId: String
    public var title: String
    public var status: String
    public var note: String
    public var sortOrder: Int
    public var dependsOn: [String]
    public var createdAt: String
    public var updatedAt: String

    enum CodingKeys: String, CodingKey {
        case id
        case taskId = "task_id"
        case title
        case status
        case note
        case sortOrder = "sort_order"
        case dependsOn = "depends_on"
        case createdAt = "created_at"
        case updatedAt = "updated_at"
    }
}

public struct CheckpointSnapshotItem: Codable, Sendable, Equatable {
    public var id: Int64
    public var taskId: String
    public var summary: String
    public var level: String
    public var metaJson: String
    public var actor: String
    public var createdAt: String

    enum CodingKeys: String, CodingKey {
        case id
        case taskId = "task_id"
        case summary
        case level
        case metaJson = "meta_json"
        case actor
        case createdAt = "created_at"
    }
}

public struct InboxSnapshotItem: Codable, Sendable, Equatable {
    public var id: Int64
    public var toTaskId: String
    public var fromTaskId: String
    public var kind: String
    public var summary: String
    public var payloadJson: String
    public var ref: String
    public var level: String
    public var state: String
    public var actor: String
    public var createdAt: String
    public var ackedAt: String?

    enum CodingKeys: String, CodingKey {
        case id
        case toTaskId = "to_task_id"
        case fromTaskId = "from_task_id"
        case kind
        case summary
        case payloadJson = "payload_json"
        case ref
        case level
        case state
        case actor
        case createdAt = "created_at"
        case ackedAt = "acked_at"
    }
}

public struct TodoSnapshotItem: Codable, Sendable, Equatable {
    public var id: String
    public var title: String
    public var taskId: String?
    public var projectId: String
    public var dueAt: String
    public var status: String
    public var note: String
    public var actor: String
    public var createdAt: String
    public var updatedAt: String

    enum CodingKeys: String, CodingKey {
        case id
        case title
        case taskId = "task_id"
        case projectId = "project_id"
        case dueAt = "due_at"
        case status
        case note
        case actor
        case createdAt = "created_at"
        case updatedAt = "updated_at"
    }
}

public struct JobSnapshotItem: Codable, Sendable, Equatable {
    public var id: String
    public var taskId: String?
    public var projectId: String
    public var title: String
    public var scheduleKind: String
    public var intervalSeconds: Int
    public var nextRunAt: String
    public var untilAt: String
    public var maxRuns: Int
    public var runCount: Int
    public var shellCommand: String
    public var workingDirectory: String
    public var inboxTrigger: String
    public var wakeOverride: String
    public var status: String
    public var lastRunAt: String
    public var lastStatus: String
    public var lastSummary: String
    public var actor: String
    public var createdAt: String
    public var updatedAt: String

    enum CodingKeys: String, CodingKey {
        case id
        case taskId = "task_id"
        case projectId = "project_id"
        case title
        case scheduleKind = "schedule_kind"
        case intervalSeconds = "interval_seconds"
        case nextRunAt = "next_run_at"
        case untilAt = "until_at"
        case maxRuns = "max_runs"
        case runCount = "run_count"
        case shellCommand = "shell_command"
        case workingDirectory = "working_directory"
        case inboxTrigger = "inbox_trigger"
        case wakeOverride = "wake_override"
        case status
        case lastRunAt = "last_run_at"
        case lastStatus = "last_status"
        case lastSummary = "last_summary"
        case actor
        case createdAt = "created_at"
        case updatedAt = "updated_at"
    }
}

public struct ListRecordSnapshotItem: Codable, Sendable, Equatable {
    public var id: Int64
    public var listId: Int64
    public var dataJson: String
    public var state: String
    public var revision: Int
    public var createdAt: String
    public var updatedAt: String

    enum CodingKeys: String, CodingKey {
        case id
        case listId = "list_id"
        case dataJson = "data_json"
        case state
        case revision
        case createdAt = "created_at"
        case updatedAt = "updated_at"
    }
}

public struct ListRevisionSnapshotItem: Codable, Sendable, Equatable {
    public var id: Int64
    public var listId: Int64
    public var recordId: Int64?
    public var revision: Int
    public var action: String
    public var actor: String
    public var occurredAt: String
    public var changesJson: String

    enum CodingKeys: String, CodingKey {
        case id
        case listId = "list_id"
        case recordId = "record_id"
        case revision
        case action
        case actor
        case occurredAt = "occurred_at"
        case changesJson = "changes_json"
    }
}

public struct ListSnapshotFile: Codable, Sendable, Equatable {
    public var schemaVersion: Int
    public var id: Int64
    public var taskId: String
    public var key: String
    public var title: String
    public var description: String
    public var fieldsJson: String
    public var state: String
    public var revision: Int
    public var createdAt: String
    public var updatedAt: String
    public var records: [ListRecordSnapshotItem]
    public var revisions: [ListRevisionSnapshotItem]

    enum CodingKeys: String, CodingKey {
        case schemaVersion = "schema_version"
        case id
        case taskId = "task_id"
        case key
        case title
        case description
        case fieldsJson = "fields_json"
        case state
        case revision
        case createdAt = "created_at"
        case updatedAt = "updated_at"
        case records
        case revisions
    }
}

public struct SnapshotEnvelope<Item: Codable & Sendable & Equatable>: Codable, Sendable, Equatable {
    public var schemaVersion: Int
    public var items: [Item]

    enum CodingKeys: String, CodingKey {
        case schemaVersion = "schema_version"
        case items
    }

    public init(schemaVersion: Int = 1, items: [Item]) {
        self.schemaVersion = schemaVersion
        self.items = items
    }
}

public struct RebuildReport: Codable, Sendable, Equatable {
    public var tasks: Int
    public var milestones: Int
    public var checkpoints: Int
    public var inbox: Int
    public var todos: Int
    public var lists: Int
    public var listRecords: Int
    public var jobs: Int

    enum CodingKeys: String, CodingKey {
        case tasks
        case milestones
        case checkpoints
        case inbox
        case todos
        case lists
        case listRecords = "list_records"
        case jobs
    }
}

// MARK: - SnapshotManager

/// Atomically exports canonical JSON snapshots after SQLite mutations and rebuilds business tables from snapshots.
public final class SnapshotManager: Sendable {
    public let paths: PiTaskPaths

    public init(paths: PiTaskPaths) {
        self.paths = paths
    }

    public func exportAll(from db: SQLiteDatabase) throws {
        try FileManager.default.createDirectory(at: paths.snapshotsDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: paths.listSnapshotsDir, withIntermediateDirectories: true)

        try exportTasks(from: db)
        try exportMilestones(from: db)
        try exportCheckpoints(from: db)
        try exportInbox(from: db)
        try exportTodos(from: db)
        try exportJobs(from: db)
        try exportLists(from: db)
    }

    public func exportTasks(from db: SQLiteDatabase) throws {
        let rows = try db.query("SELECT * FROM tasks ORDER BY id ASC;")
        let items = try rows.map { row in
            TaskSnapshotItem(
                id: try row.string("id"),
                parentId: try row.optionalString("parent_id"),
                launch: try TaskLaunchOptions.decode(row),
                sourceSessionId: try row.optionalString("source_session_id"),
                projectIds: try row.string("project_ids_json") == "[]" ? nil : SessionStore.references(row),
                projectId: try row.string("project_id"),
                title: try row.string("title"),
                status: try row.string("status"),
                wakePolicy: try row.string("wake_policy"),
                path: try row.string("path"),
                archiveNote: try row.string("archive_note"),
                sortOrder: try row.int("sort_order"),
                createdAt: try row.string("created_at"),
                updatedAt: try row.string("updated_at")
            )
        }
        try CanonicalJSON.atomicWrite(
            SnapshotEnvelope(items: items),
            to: paths.snapshotsDir.appendingPathComponent("tasks.json")
        )
    }

    public func exportMilestones(from db: SQLiteDatabase) throws {
        let depRows = try db.query("SELECT task_id, milestone_id, depends_on_id FROM milestone_deps ORDER BY task_id ASC, milestone_id ASC, depends_on_id ASC;")
        var depMap: [String: [String]] = [:]
        for row in depRows {
            let key = "\(try row.string("task_id"))::\(try row.string("milestone_id"))"
            depMap[key, default: []].append(try row.string("depends_on_id"))
        }

        let rows = try db.query("SELECT * FROM milestones ORDER BY task_id ASC, sort_order ASC, id ASC;")
        let items = try rows.map { row -> MilestoneSnapshotItem in
            let taskId = try row.string("task_id")
            let id = try row.string("id")
            return MilestoneSnapshotItem(
                id: id,
                taskId: taskId,
                title: try row.string("title"),
                status: try row.string("status"),
                note: try row.string("note"),
                sortOrder: try row.int("sort_order"),
                dependsOn: (depMap["\(taskId)::\(id)"] ?? []).sorted(),
                createdAt: try row.string("created_at"),
                updatedAt: try row.string("updated_at")
            )
        }
        try CanonicalJSON.atomicWrite(
            SnapshotEnvelope(items: items),
            to: paths.snapshotsDir.appendingPathComponent("milestones.json")
        )
    }

    public func exportCheckpoints(from db: SQLiteDatabase) throws {
        let rows = try db.query("SELECT * FROM checkpoints ORDER BY id ASC;")
        let items = try rows.map { row in
            CheckpointSnapshotItem(
                id: try row.int64("id"),
                taskId: try row.string("task_id"),
                summary: try row.string("summary"),
                level: try row.string("level"),
                metaJson: try row.string("meta_json"),
                actor: try row.string("actor"),
                createdAt: try row.string("created_at")
            )
        }
        try CanonicalJSON.atomicWrite(
            SnapshotEnvelope(items: items),
            to: paths.snapshotsDir.appendingPathComponent("checkpoints.json")
        )
    }

    public func exportInbox(from db: SQLiteDatabase) throws {
        let rows = try db.query("SELECT * FROM inbox ORDER BY id ASC;")
        let items = try rows.map { row in
            InboxSnapshotItem(
                id: try row.int64("id"),
                toTaskId: try row.string("to_task_id"),
                fromTaskId: try row.string("from_task_id"),
                kind: try row.string("kind"),
                summary: try row.string("summary"),
                payloadJson: try row.string("payload_json"),
                ref: try row.string("ref"),
                level: try row.string("level"),
                state: try row.string("state"),
                actor: try row.string("actor"),
                createdAt: try row.string("created_at"),
                ackedAt: try row.optionalString("acked_at")
            )
        }
        try CanonicalJSON.atomicWrite(
            SnapshotEnvelope(items: items),
            to: paths.snapshotsDir.appendingPathComponent("inbox.json")
        )
    }

    public func exportTodos(from db: SQLiteDatabase) throws {
        let rows = try db.query("SELECT * FROM todos ORDER BY id ASC;")
        let items = try rows.map { row in
            TodoSnapshotItem(
                id: try row.string("id"),
                title: try row.string("title"),
                taskId: try row.optionalString("task_id"),
                projectId: try row.string("project_id"),
                dueAt: try row.string("due_at"),
                status: try row.string("status"),
                note: try row.string("note"),
                actor: try row.string("actor"),
                createdAt: try row.string("created_at"),
                updatedAt: try row.string("updated_at")
            )
        }
        try CanonicalJSON.atomicWrite(
            SnapshotEnvelope(items: items),
            to: paths.snapshotsDir.appendingPathComponent("todos.json")
        )
    }

    public func exportJobs(from db: SQLiteDatabase) throws {
        let rows = try db.query("SELECT * FROM jobs ORDER BY id ASC;")
        let items = try rows.map { row in
            JobSnapshotItem(
                id: try row.string("id"),
                taskId: try row.optionalString("task_id"),
                projectId: try row.string("project_id"),
                title: try row.string("title"),
                scheduleKind: try row.string("schedule_kind"),
                intervalSeconds: try row.int("interval_seconds"),
                nextRunAt: try row.string("next_run_at"),
                untilAt: try row.string("until_at"),
                maxRuns: try row.int("max_runs"),
                runCount: try row.int("run_count"),
                shellCommand: try row.string("shell_command"),
                workingDirectory: try row.string("working_directory"),
                inboxTrigger: try row.string("inbox_trigger"),
                wakeOverride: try row.string("wake_override"),
                status: try row.string("status"),
                lastRunAt: try row.string("last_run_at"),
                lastStatus: try row.string("last_status"),
                lastSummary: try row.string("last_summary"),
                actor: try row.string("actor"),
                createdAt: try row.string("created_at"),
                updatedAt: try row.string("updated_at")
            )
        }
        try CanonicalJSON.atomicWrite(
            SnapshotEnvelope(items: items),
            to: paths.snapshotsDir.appendingPathComponent("jobs.json")
        )
    }

    public func exportLists(from db: SQLiteDatabase) throws {
        try FileManager.default.createDirectory(at: paths.listSnapshotsDir, withIntermediateDirectories: true)
        let listRows = try db.query("SELECT * FROM lists ORDER BY id ASC;")
        var activeFilenames = Set<String>()

        for row in listRows {
            let listId = try row.int64("id")
            let recordRows = try db.query("SELECT * FROM list_records WHERE list_id = ? ORDER BY id ASC;", bindings: [.integer(listId)])
            let records = try recordRows.map { r in
                ListRecordSnapshotItem(
                    id: try r.int64("id"),
                    listId: try r.int64("list_id"),
                    dataJson: try r.string("data_json"),
                    state: try r.string("state"),
                    revision: try r.int("revision"),
                    createdAt: try r.string("created_at"),
                    updatedAt: try r.string("updated_at")
                )
            }

            let revRows = try db.query("SELECT * FROM list_revisions WHERE list_id = ? ORDER BY id ASC;", bindings: [.integer(listId)])
            let revisions = try revRows.map { r in
                ListRevisionSnapshotItem(
                    id: try r.int64("id"),
                    listId: try r.int64("list_id"),
                    recordId: try r.optionalInt64("record_id"),
                    revision: try r.int("revision"),
                    action: try r.string("action"),
                    actor: try r.string("actor"),
                    occurredAt: try r.string("occurred_at"),
                    changesJson: try r.string("changes_json")
                )
            }

            let snapshot = ListSnapshotFile(
                schemaVersion: 1,
                id: listId,
                taskId: try row.string("task_id"),
                key: try row.string("key"),
                title: try row.string("title"),
                description: try row.string("description"),
                fieldsJson: try row.string("fields_json"),
                state: try row.string("state"),
                revision: try row.int("revision"),
                createdAt: try row.string("created_at"),
                updatedAt: try row.string("updated_at"),
                records: records,
                revisions: revisions
            )
            let filename = "\(listId).json"
            activeFilenames.insert(filename)
            try CanonicalJSON.atomicWrite(snapshot, to: paths.listSnapshotsDir.appendingPathComponent(filename))
        }

        // Remove stale list snapshot files
        if let existing = try? FileManager.default.contentsOfDirectory(at: paths.listSnapshotsDir, includingPropertiesForKeys: nil) {
            for url in existing where url.pathExtension == "json" && !activeFilenames.contains(url.lastPathComponent) {
                try? FileManager.default.removeItem(at: url)
            }
        }
    }

    // MARK: - Rebuild from Snapshots

    public func rebuild(into db: SQLiteDatabase) throws -> RebuildReport {
        let tasks = try decodeOptionalEnvelope(TaskSnapshotItem.self, filename: "tasks.json")
        let milestones = try decodeOptionalEnvelope(MilestoneSnapshotItem.self, filename: "milestones.json")
        let checkpoints = try decodeOptionalEnvelope(CheckpointSnapshotItem.self, filename: "checkpoints.json")
        let inbox = try decodeOptionalEnvelope(InboxSnapshotItem.self, filename: "inbox.json")
        let todos = try decodeOptionalEnvelope(TodoSnapshotItem.self, filename: "todos.json")
        let jobs = try decodeOptionalEnvelope(JobSnapshotItem.self, filename: "jobs.json")
        let listFiles = try decodeListSnapshots()

        // Sort tasks topologically (parents before children)
        let orderedTasks = try topologicalSortTasks(tasks)

        var totalListRecords = 0

        try db.inTransaction {
            // Clear business tables in reverse dependency order
            try db.execute("DELETE FROM list_revisions;")
            try db.execute("DELETE FROM list_records;")
            try db.execute("DELETE FROM lists;")
            try db.execute("DELETE FROM jobs;")
            try db.execute("DELETE FROM todos;")
            try db.execute("DELETE FROM inbox;")
            try db.execute("DELETE FROM checkpoints;")
            try db.execute("DELETE FROM milestone_deps;")
            try db.execute("DELETE FROM milestones;")
            // ON DELETE RESTRICT is immediate even for a whole-table delete.
            // Unlink the old tree inside the same rollback-safe rebuild transaction.
            try db.execute("UPDATE tasks SET parent_id = NULL WHERE parent_id IS NOT NULL;")
            try db.execute("DELETE FROM tasks;")

            for t in orderedTasks {
                try db.execute(
                    """
                    INSERT INTO tasks (id, parent_id, project_id, title, status, wake_policy, path, archive_note, sort_order, created_at, updated_at, source_session_id, project_ids_json, launch_json)
                    VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?);
                    """,
                    bindings: [
                        .text(t.id),
                        t.parentId.map { .text($0) } ?? .null,
                        .text(t.projectId),
                        .text(t.title),
                        .text(t.status),
                        .text(t.wakePolicy),
                        .text(t.path),
                        .text(t.archiveNote),
                        .integer(Int64(t.sortOrder)),
                        .text(t.createdAt),
                        .text(t.updatedAt),
                        t.sourceSessionId.map { .text($0) } ?? .null,
                        .text(try CanonicalJSON.encodeCompact(t.projectIds ?? [])),
                        try t.launch?.encoded() ?? .null,
                    ]
                )
            }

            for m in milestones {
                try db.execute(
                    """
                    INSERT INTO milestones (id, task_id, title, status, note, sort_order, created_at, updated_at)
                    VALUES (?, ?, ?, ?, ?, ?, ?, ?);
                    """,
                    bindings: [
                        .text(m.id),
                        .text(m.taskId),
                        .text(m.title),
                        .text(m.status),
                        .text(m.note),
                        .integer(Int64(m.sortOrder)),
                        .text(m.createdAt),
                        .text(m.updatedAt),
                    ]
                )
            }

            for m in milestones {
                for dep in m.dependsOn {
                    try db.execute(
                        "INSERT INTO milestone_deps (task_id, milestone_id, depends_on_id) VALUES (?, ?, ?);",
                        bindings: [.text(m.taskId), .text(m.id), .text(dep)]
                    )
                }
            }

            for cp in checkpoints {
                try db.execute(
                    """
                    INSERT INTO checkpoints (id, task_id, summary, level, meta_json, actor, created_at)
                    VALUES (?, ?, ?, ?, ?, ?, ?);
                    """,
                    bindings: [
                        .integer(cp.id),
                        .text(cp.taskId),
                        .text(cp.summary),
                        .text(cp.level),
                        .text(cp.metaJson),
                        .text(cp.actor),
                        .text(cp.createdAt),
                    ]
                )
            }

            for msg in inbox {
                try db.execute(
                    """
                    INSERT INTO inbox (id, to_task_id, from_task_id, kind, summary, payload_json, ref, level, state, actor, created_at, acked_at)
                    VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?);
                    """,
                    bindings: [
                        .integer(msg.id),
                        .text(msg.toTaskId),
                        .text(msg.fromTaskId),
                        .text(msg.kind),
                        .text(msg.summary),
                        .text(msg.payloadJson),
                        .text(msg.ref),
                        .text(msg.level),
                        .text(msg.state),
                        .text(msg.actor),
                        .text(msg.createdAt),
                        msg.ackedAt.map { .text($0) } ?? .null,
                    ]
                )
            }

            for todo in todos {
                try db.execute(
                    """
                    INSERT INTO todos (id, title, task_id, project_id, due_at, status, note, actor, created_at, updated_at)
                    VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?);
                    """,
                    bindings: [
                        .text(todo.id),
                        .text(todo.title),
                        todo.taskId.map { .text($0) } ?? .null,
                        .text(todo.projectId),
                        .text(todo.dueAt),
                        .text(todo.status),
                        .text(todo.note),
                        .text(todo.actor),
                        .text(todo.createdAt),
                        .text(todo.updatedAt),
                    ]
                )
            }

            for listFile in listFiles {
                try db.execute(
                    """
                    INSERT INTO lists (id, task_id, key, title, description, fields_json, state, revision, created_at, updated_at)
                    VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?);
                    """,
                    bindings: [
                        .integer(listFile.id),
                        .text(listFile.taskId),
                        .text(listFile.key),
                        .text(listFile.title),
                        .text(listFile.description),
                        .text(listFile.fieldsJson),
                        .text(listFile.state),
                        .integer(Int64(listFile.revision)),
                        .text(listFile.createdAt),
                        .text(listFile.updatedAt),
                    ]
                )
                for rec in listFile.records {
                    totalListRecords += 1
                    try db.execute(
                        """
                        INSERT INTO list_records (id, list_id, data_json, state, revision, created_at, updated_at)
                        VALUES (?, ?, ?, ?, ?, ?, ?);
                        """,
                        bindings: [
                            .integer(rec.id),
                            .integer(rec.listId),
                            .text(rec.dataJson),
                            .text(rec.state),
                            .integer(Int64(rec.revision)),
                            .text(rec.createdAt),
                            .text(rec.updatedAt),
                        ]
                    )
                }
                for rev in listFile.revisions {
                    try db.execute(
                        """
                        INSERT INTO list_revisions (id, list_id, record_id, revision, action, actor, occurred_at, changes_json)
                        VALUES (?, ?, ?, ?, ?, ?, ?, ?);
                        """,
                        bindings: [
                            .integer(rev.id),
                            .integer(rev.listId),
                            rev.recordId.map { .integer($0) } ?? .null,
                            .integer(Int64(rev.revision)),
                            .text(rev.action),
                            .text(rev.actor),
                            .text(rev.occurredAt),
                            .text(rev.changesJson),
                        ]
                    )
                }
            }

            for job in jobs {
                try db.execute(
                    """
                    INSERT INTO jobs (id, task_id, project_id, title, schedule_kind, interval_seconds, next_run_at, until_at, max_runs, run_count, shell_command, working_directory, inbox_trigger, wake_override, status, last_run_at, last_status, last_summary, actor, created_at, updated_at)
                    VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?);
                    """,
                    bindings: [
                        .text(job.id),
                        job.taskId.map { .text($0) } ?? .null,
                        .text(job.projectId),
                        .text(job.title),
                        .text(job.scheduleKind),
                        .integer(Int64(job.intervalSeconds)),
                        .text(job.nextRunAt),
                        .text(job.untilAt),
                        .integer(Int64(job.maxRuns)),
                        .integer(Int64(job.runCount)),
                        .text(job.shellCommand),
                        .text(job.workingDirectory),
                        .text(job.inboxTrigger),
                        .text(job.wakeOverride),
                        .text(job.status),
                        .text(job.lastRunAt),
                        .text(job.lastStatus),
                        .text(job.lastSummary),
                        .text(job.actor),
                        .text(job.createdAt),
                        .text(job.updatedAt),
                    ]
                )
            }

            let fkIssues = try db.foreignKeyCheck()
            if !fkIssues.isEmpty {
                throw PiTaskError.validationError("Foreign key check failed during rebuild: \(fkIssues.joined(separator: "; "))")
            }
        }

        return RebuildReport(
            tasks: orderedTasks.count,
            milestones: milestones.count,
            checkpoints: checkpoints.count,
            inbox: inbox.count,
            todos: todos.count,
            lists: listFiles.count,
            listRecords: totalListRecords,
            jobs: jobs.count
        )
    }

    private func decodeOptionalEnvelope<T: Codable & Sendable & Equatable>(_ type: T.Type, filename: String) throws -> [T] {
        let url = paths.snapshotsDir.appendingPathComponent(filename)
        guard FileManager.default.fileExists(atPath: url.path) else { return [] }
        let envelope = try CanonicalJSON.decode(SnapshotEnvelope<T>.self, from: url)
        return envelope.items
    }

    private func decodeListSnapshots() throws -> [ListSnapshotFile] {
        guard FileManager.default.fileExists(atPath: paths.listSnapshotsDir.path) else { return [] }
        let urls = try FileManager.default.contentsOfDirectory(at: paths.listSnapshotsDir, includingPropertiesForKeys: nil)
            .filter { $0.pathExtension == "json" }
            .sorted { $0.lastPathComponent < $1.lastPathComponent }
        return try urls.map { try CanonicalJSON.decode(ListSnapshotFile.self, from: $0) }
    }

    private func topologicalSortTasks(_ tasks: [TaskSnapshotItem]) throws -> [TaskSnapshotItem] {
        var remaining = Dictionary(uniqueKeysWithValues: tasks.map { ($0.id, $0) })
        var inserted = Set<String>()
        var ordered: [TaskSnapshotItem] = []
        ordered.reserveCapacity(tasks.count)

        while !remaining.isEmpty {
            let ready = remaining.values
                .filter { task in
                    guard let parentId = task.parentId, !parentId.isEmpty else { return true }
                    return inserted.contains(parentId)
                }
                .sorted { $0.id < $1.id }

            guard !ready.isEmpty else {
                let ids = remaining.keys.sorted().joined(separator: ", ")
                throw PiTaskError.validationError("Cannot rebuild tasks: cyclic or missing parent reference among [\(ids)]")
            }

            for task in ready {
                ordered.append(task)
                inserted.insert(task.id)
                remaining.removeValue(forKey: task.id)
            }
        }
        return ordered
    }
}
