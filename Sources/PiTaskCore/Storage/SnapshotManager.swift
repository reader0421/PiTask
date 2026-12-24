import Foundation

// MARK: - Snapshot Wire Models

public struct TaskSnapshotItem: Codable, Sendable, Equatable {
    public var id: String
    public var parentId: String?
    public var milestoneId: String?
    public var launch: TaskLaunchOptions?
    public var sourceSessionId: String?
    public var projectIds: [String]?
    public var projectId: String
    public var kind: String?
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
        case milestoneId = "milestone_id"
        case launch
        case sourceSessionId = "source_session_id"
        case projectIds = "project_ids"
        case projectId = "project_id"
        case kind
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
    public var sourceTaskId: String?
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
        case sourceTaskId = "source_task_id"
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

    /// Only seed an empty workspace. Existing snapshots can be the sole copy
    /// transferred from another machine. Repair just our committed writes.
    func initializeIfNeeded(from db: SQLiteDatabase) throws {
        try db.inTransaction {
            for dir in [paths.snapshotsDir, paths.listSnapshotsDir] {
                let names = try FileManager.default.contentsOfDirectory(atPath: dir.path)
                if names.contains(where: { $0.hasSuffix(".json") }) { return }
            }
            try writeAll(from: db)
        }
        try retryPendingExports(from: db)
    }

    public func exportAll(from db: SQLiteDatabase) throws {
        try db.inTransaction { try writeAll(from: db) }
    }

    private func writeAll(from db: SQLiteDatabase) throws {
        try writeTasks(from: db)
        try writeMilestones(from: db)
        try writeCheckpoints(from: db)
        try writeInbox(from: db)
        try writeTodos(from: db)
        try writeJobs(from: db)
        try writeLists(from: db)
        try clearPending(from: db)
    }

    /// Every publisher reads, atomically renames and acknowledges under the
    /// same SQLite writer lock. A delayed retry always sees the newest rows.
    func publish(_ domain: Domain, listID: Int64 = 0, from db: SQLiteDatabase, onlyIfPending: Bool = false) throws {
        do {
            try db.inTransaction {
                if onlyIfPending, try !isPending(domain, listID: listID, in: db) { return }
                switch domain {
                case .tasks: try writeTasks(from: db)
                case .milestones: try writeMilestones(from: db)
                case .checkpoints: try writeCheckpoints(from: db)
                case .inbox: try writeInbox(from: db)
                case .todos: try writeTodos(from: db)
                case .jobs: try writeJobs(from: db)
                case .lists:
                    if listID == 0 {
                        try writeLists(from: db)
                    } else {
                        guard let row = try db.query("SELECT * FROM lists WHERE id = ?", bindings: [.integer(listID)]).first else {
                            throw PiTaskError.notFound("Structured list #\(listID) not found during export.")
                        }
                        _ = try writeList(row, from: db)
                    }
                }
                try clearPending(domain, listID: listID, from: db)
            }
        } catch {
            guard onlyIfPending || (try? isPending(domain, listID: listID, in: db)) == true else { throw error }
            throw PiTaskError.ioError(
                "Database changes are saved. Snapshot '\(domain.rawValue)' is pending. " +
                "Fix the destination and run 'pitask init' to retry the export. \(error.localizedDescription)"
            )
        }
    }

    public func exportTasks(from db: SQLiteDatabase) throws {
        try publish(.tasks, from: db)
    }

    private func writeTasks(from db: SQLiteDatabase) throws {
        let rows = try db.query("SELECT * FROM tasks ORDER BY id ASC;")
        let items = try rows.map { row in
            let rawKind = (try? row.string("kind")) ?? TaskKind.standard.rawValue
            return TaskSnapshotItem(
                id: try row.string("id"),
                parentId: try row.optionalString("parent_id"),
                milestoneId: try row.optionalString("milestone_id"),
                launch: try TaskLaunchOptions.decode(row),
                sourceSessionId: try row.optionalString("source_session_id"),
                projectIds: try row.string("project_ids_json") == "[]" ? nil : SessionStore.references(row),
                projectId: try row.string("project_id"),
                kind: rawKind == TaskKind.standard.rawValue ? nil : rawKind,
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
        try publish(.milestones, from: db)
    }

    private func writeMilestones(from db: SQLiteDatabase) throws {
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
        try publish(.checkpoints, from: db)
    }

    private func writeCheckpoints(from db: SQLiteDatabase) throws {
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
        try publish(.inbox, from: db)
    }

    private func writeInbox(from db: SQLiteDatabase) throws {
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
        try publish(.todos, from: db)
    }

    private func writeTodos(from db: SQLiteDatabase) throws {
        let rows = try db.query("SELECT * FROM todos ORDER BY id ASC;")
        let items = try rows.map { row in
            TodoSnapshotItem(
                id: try row.string("id"),
                title: try row.string("title"),
                taskId: try row.optionalString("task_id"),
                sourceTaskId: try row.optionalString("source_task_id"),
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
        try publish(.jobs, from: db)
    }

    private func writeJobs(from db: SQLiteDatabase) throws {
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
        try publish(.lists, from: db)
    }

    private func writeLists(from db: SQLiteDatabase) throws {
        try FileManager.default.createDirectory(at: paths.listSnapshotsDir, withIntermediateDirectories: true)
        let listRows = try db.query("SELECT * FROM lists ORDER BY id ASC;")
        var activeFilenames = Set<String>()
        for row in listRows {
            activeFilenames.insert(try writeList(row, from: db))
        }

        let existing = try FileManager.default.contentsOfDirectory(at: paths.listSnapshotsDir, includingPropertiesForKeys: nil)
        for url in existing where url.pathExtension == "json" && !activeFilenames.contains(url.lastPathComponent) {
            guard Int64(url.deletingPathExtension().lastPathComponent) != nil, !url.hasDirectoryPath else { continue }
            try FileManager.default.removeItem(at: url)
        }
    }

    private func writeList(_ row: SQLiteRow, from db: SQLiteDatabase) throws -> String {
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
        try CanonicalJSON.atomicWrite(snapshot, to: paths.listSnapshotsDir.appendingPathComponent(filename))
        return filename
    }
}
