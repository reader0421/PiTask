import Foundation

extension SnapshotManager {

    // On a new machine the first task/job write would replace a transferred
    // snapshot, even if startup itself did not write anything. Call under the
    // same writer lock as the insert, including temporary-session promotion.
    func checkFirstTaskWrite(_ db: SQLiteDatabase) throws {
        guard try db.query("SELECT 1 FROM tasks LIMIT 1").isEmpty else { return }
        if try !decodeEnvelope(db, TaskSnapshotItem.self, filename: "tasks.json").isEmpty {
            throw PiTaskError.conflict("Existing task snapshots found. Review them and run pitask rebuild before creating tasks.")
        }
    }

    func checkFirstJobWrite(_ db: SQLiteDatabase) throws {
        guard try db.query("SELECT 1 FROM jobs LIMIT 1").isEmpty else { return }
        if try !decodeEnvelope(db, JobSnapshotItem.self, filename: "jobs.json").isEmpty {
            throw PiTaskError.conflict("Existing job snapshots found. Review them and run pitask rebuild before creating jobs.")
        }
    }

    func checkFirstTodoWrite(_ db: SQLiteDatabase) throws {
        guard try db.query("SELECT 1 FROM todos LIMIT 1").isEmpty else { return }
        if try !decodeEnvelope(db, TodoSnapshotItem.self, filename: "todos.json").isEmpty {
            throw PiTaskError.conflict("Existing todo snapshots found. Review them and run pitask rebuild before creating todos.")
        }
    }

    public func rebuild(into db: SQLiteDatabase) throws -> RebuildReport {
        try db.inTransaction {
            guard try db.query("SELECT 1 FROM pending_snapshot_exports LIMIT 1").isEmpty else {
                throw PiTaskError.conflict("Unpublished SQLite changes. Run pitask init in the original workspace before rebuilding.")
            }
            return try restore(into: db)
        }
    }

    private func restore(into db: SQLiteDatabase) throws -> RebuildReport {
        let tasks = try decodeEnvelope(db, TaskSnapshotItem.self, filename: "tasks.json")
        let milestones = try decodeEnvelope(db, MilestoneSnapshotItem.self, filename: "milestones.json")
        let checkpoints = try decodeEnvelope(db, CheckpointSnapshotItem.self, filename: "checkpoints.json")
        let inbox = try decodeEnvelope(db, InboxSnapshotItem.self, filename: "inbox.json")
        let todos = try decodeEnvelope(db, TodoSnapshotItem.self, filename: "todos.json")
        let jobs = try decodeEnvelope(db, JobSnapshotItem.self, filename: "jobs.json")
        let listFiles = try decodeListSnapshots()
        let listIDs = Set(listFiles.map(\.id))
        for row in try db.query("SELECT id FROM lists") {
            let id = try row.int64("id")
            guard listIDs.contains(id) else {
                throw PiTaskError.validationError("Missing snapshot for list #\(id).")
            }
        }
        guard Set(jobs.map(\.id)).count == jobs.count else {
            throw PiTaskError.validationError("Duplicate job ID in jobs.json.")
        }

        // Sort tasks topologically (parents before children)
        let orderedTasks = try topologicalSortTasks(tasks)

        var totalListRecords = 0

        // Keep task/job identities in place. Deleting and re-inserting them
        // cascades into local segments, subscriptions, wake events, logs and runs.
        try db.execute("DELETE FROM list_revisions;")
        try db.execute("DELETE FROM list_records;")
        try db.execute("DELETE FROM lists;")
        let jobIDs = Set(jobs.map(\.id))
        for row in try db.query("SELECT id FROM jobs") {
            let id = try row.string("id")
            if !jobIDs.contains(id) {
                try db.execute("DELETE FROM jobs WHERE id = ?", bindings: [.text(id)])
            }
        }
        try db.execute("DELETE FROM todos;")
        try db.execute("DELETE FROM inbox;")
        try db.execute("DELETE FROM checkpoints;")
        try db.execute("DELETE FROM milestone_deps;")
        try db.execute("DELETE FROM milestones;")
        // Release old tree and unique session links before assigning restored ones.
        try db.execute("UPDATE tasks SET parent_id = NULL, source_session_id = NULL;")
        let taskIDs = Set(tasks.map(\.id))
        for row in try db.query("SELECT id FROM tasks") {
            let id = try row.string("id")
            if !taskIDs.contains(id) {
                try db.execute("DELETE FROM tasks WHERE id = ?", bindings: [.text(id)])
            }
        }

        for t in orderedTasks {
            let kindRaw = t.kind ?? TaskKind.standard.rawValue
            guard TaskKind(rawValue: kindRaw) != nil else {
                throw PiTaskError.validationError("Invalid task kind '\(kindRaw)' on task '\(t.id)'.")
            }
            try db.execute(
                """
                INSERT INTO tasks (id, parent_id, milestone_id, project_id, kind, title, status, wake_policy, path, archive_note, sort_order, created_at, updated_at, source_session_id, project_ids_json, launch_json)
                VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
                ON CONFLICT(id) DO UPDATE SET
                    parent_id = excluded.parent_id, milestone_id = excluded.milestone_id,
                    project_id = excluded.project_id, kind = excluded.kind,
                    title = excluded.title, status = excluded.status,
                    wake_policy = excluded.wake_policy, path = excluded.path,
                    archive_note = excluded.archive_note, sort_order = excluded.sort_order,
                    created_at = excluded.created_at, updated_at = excluded.updated_at,
                    source_session_id = excluded.source_session_id, project_ids_json = excluded.project_ids_json,
                    launch_json = excluded.launch_json;
                """,
                bindings: [
                    .text(t.id),
                    t.parentId.map { .text($0) } ?? .null,
                    t.milestoneId.map { .text($0) } ?? .null,
                    .text(t.projectId),
                    .text(kindRaw),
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
                INSERT INTO todos (id, title, task_id, source_task_id, project_id, due_at, status, note, actor, created_at, updated_at)
                VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?);
                """,
                bindings: [
                    .text(todo.id),
                    .text(todo.title),
                    todo.taskId.map { .text($0) } ?? .null,
                    todo.sourceTaskId.map { .text($0) } ?? .null,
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
                VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
                ON CONFLICT(id) DO UPDATE SET
                    task_id = excluded.task_id, project_id = excluded.project_id,
                    title = excluded.title, schedule_kind = excluded.schedule_kind,
                    interval_seconds = excluded.interval_seconds, next_run_at = excluded.next_run_at,
                    until_at = excluded.until_at, max_runs = excluded.max_runs,
                    run_count = excluded.run_count, shell_command = excluded.shell_command,
                    working_directory = excluded.working_directory, inbox_trigger = excluded.inbox_trigger,
                    wake_override = excluded.wake_override, status = excluded.status,
                    last_run_at = excluded.last_run_at, last_status = excluded.last_status,
                    last_summary = excluded.last_summary, actor = excluded.actor,
                    created_at = excluded.created_at, updated_at = excluded.updated_at;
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

    private func decodeEnvelope<T: Codable & Sendable & Equatable>(_ db: SQLiteDatabase, _ type: T.Type, filename: String) throws -> [T] {
        let url = paths.snapshotsDir.appendingPathComponent(filename)
        guard FileManager.default.fileExists(atPath: url.path) else {
            // Older/CLI-only workspaces may not have exported an unused domain.
            // Never treat a missing file as permission to clear a populated table.
            let table = url.deletingPathExtension().lastPathComponent
            guard try db.query("SELECT 1 FROM \(table) LIMIT 1").isEmpty else {
                throw PiTaskError.validationError("Missing snapshot \(filename) for nonempty table.")
            }
            return []
        }
        let envelope = try CanonicalJSON.decode(SnapshotEnvelope<T>.self, from: url)
        guard envelope.schemaVersion == 1 else {
            throw PiTaskError.validationError("Unsupported snapshot version in \(filename).")
        }
        return envelope.items
    }

    private func decodeListSnapshots() throws -> [ListSnapshotFile] {
        guard FileManager.default.fileExists(atPath: paths.listSnapshotsDir.path) else { return [] }
        let urls = try FileManager.default.contentsOfDirectory(at: paths.listSnapshotsDir, includingPropertiesForKeys: nil)
            .filter { $0.pathExtension == "json" }
            .sorted { $0.lastPathComponent < $1.lastPathComponent }
        return try urls.map { url in
            let file = try CanonicalJSON.decode(ListSnapshotFile.self, from: url)
            guard file.schemaVersion == 1, url.lastPathComponent == "\(file.id).json",
                  file.records.allSatisfy({ $0.listId == file.id }),
                  file.revisions.allSatisfy({ $0.listId == file.id }) else {
                throw PiTaskError.validationError("Invalid list snapshot \(url.lastPathComponent).")
            }
            return file
        }
    }

    private func topologicalSortTasks(_ tasks: [TaskSnapshotItem]) throws -> [TaskSnapshotItem] {
        var seen = Set<String>()
        var children: [String: [TaskSnapshotItem]] = [:]
        var ordered: [TaskSnapshotItem] = []
        for task in tasks.sorted(by: { $0.id < $1.id }) {
            guard seen.insert(task.id).inserted else {
                throw PiTaskError.validationError("Duplicate task ID in tasks.json.")
            }
            try TaskScaffolder.validateID(task.id)
            try validateTaskDirectory(task)
            if let parent = task.parentId {
                children[parent, default: []].append(task)
            } else {
                ordered.append(task)
            }
        }
        var index = 0
        while index < ordered.count {
            let parent = ordered[index]
            for child in children[parent.id] ?? [] {
                ordered.append(child)
            }
            index += 1
        }
        guard ordered.count == tasks.count else {
            throw PiTaskError.validationError("Cyclic or missing task parent in tasks.json.")
        }
        return ordered
    }

    private func validateTaskDirectory(_ task: TaskSnapshotItem) throws {
        guard TaskStatus(rawValue: task.status) != nil,
              !task.path.contains("\0"),
              !task.path.hasPrefix("/"),
              !task.path.hasSuffix("/")
        else {
            throw PiTaskError.validationError("Invalid task directory for \(task.id).")
        }
        if task.path == TaskScaffolder.flatRelativePath(id: task.id) {
            return
        }
        // Legacy snapshot compatibility (`tasks/<status>/<id>-<title>` or nested `.../subtasks/<id>-<title>`).
        let parts = task.path.split(separator: "/", omittingEmptySubsequences: false)
        guard parts.count >= 2,
              parts[0] == "tasks",
              parts.allSatisfy({ !$0.isEmpty && $0 != "." && $0 != ".." }),
              let leaf = parts.last,
              leaf == Substring(task.id) || leaf.hasPrefix(task.id + "-")
        else {
            throw PiTaskError.validationError("Invalid task directory for \(task.id).")
        }
    }
}
