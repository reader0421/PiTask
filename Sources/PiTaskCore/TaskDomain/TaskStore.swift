import Foundation

/// Core CRUD and state machine store for Tasks, Milestones (DAG), Checkpoints, and Inbox.
public final class TaskStore: Sendable {
    public let db: SQLiteDatabase
    public let paths: PiTaskPaths
    public let snapshots: SnapshotManager
    public let secrets: EphemeralConfigStore

    public init(
        db: SQLiteDatabase,
        paths: PiTaskPaths,
        snapshots: SnapshotManager? = nil,
        secrets: EphemeralConfigStore? = nil
    ) {
        self.db = db
        self.paths = paths
        self.snapshots = snapshots ?? SnapshotManager(paths: paths)
        self.secrets = secrets ?? EphemeralConfigStore(paths: paths)
    }

    // MARK: - Task CRUD

    public func listTasks(
        projectId: String? = nil,
        status: TaskStatus? = nil,
        parentId: String?? = nil
    ) throws -> [TaskRecord] {
        var clauses: [String] = []
        var bindings: [SQLiteValue] = []

        if let status {
            clauses.append("status = ?")
            bindings.append(.text(status.rawValue))
        }
        if let parentId {
            if let pid = parentId {
                clauses.append("parent_id = ?")
                bindings.append(.text(pid))
            } else {
                clauses.append("parent_id IS NULL")
            }
        }

        let whereClause = clauses.isEmpty ? "" : " WHERE " + clauses.joined(separator: " AND ")
        let rows = try db.query("SELECT * FROM tasks\(whereClause) ORDER BY sort_order ASC, created_at ASC, id ASC;", bindings: bindings)
        let records = try rows.map(decodeTask)
        let byId = Dictionary(uniqueKeysWithValues: records.map { ($0.id, $0) })
        return try records.compactMap { record in
            let task = try resolvingProject(record, cached: byId).task
            return projectId == nil || task.projectId == projectId ? task : nil
        }
    }

    private func storedTask(_ id: String) throws -> TaskRecord? {
        let rows = try db.query("SELECT * FROM tasks WHERE id = ?;", bindings: [.text(id)])
        return try rows.first.map(decodeTask)
    }

    // Empty project_id is a live inheritance link. Never persist a resolved value on an unrelated edit.
    private func resolvingProject(_ record: TaskRecord, cached: [String: TaskRecord] = [:]) throws
        -> (task: TaskRecord, ancestor: TaskRecord?) {
        var task = record
        var parent = task.parentId
        var visited: Set<String> = [task.id]
        while task.projectId.isEmpty, let id = parent, !id.isEmpty, visited.insert(id).inserted,
              let owner = try cached[id] ?? storedTask(id) {
            if !owner.projectId.isEmpty {
                task.projectId = owner.projectId
                return (task, owner)
            }
            parent = owner.parentId
        }
        return (task, nil)
    }

    public func taskWithProjectSource(_ id: String) throws -> (task: TaskRecord, ancestor: TaskRecord?)? {
        guard let task = try storedTask(id) else { return nil }
        return try resolvingProject(task)
    }

    public func getTask(_ id: String) throws -> TaskRecord? {
        try taskWithProjectSource(id)?.task
    }

    public func requireTask(_ id: String) throws -> TaskRecord {
        guard let task = try getTask(id) else {
            throw PiTaskError.notFound("Task not found: '\(id)'")
        }
        return task
    }

    public func buildTree(projectId: String? = nil, includeArchived: Bool = false) throws -> [TaskTreeNode] {
        let allTasks = try listTasks(projectId: projectId).filter { includeArchived || $0.status != .archived }
        let milestoneRows = try db.query("SELECT task_id, title, status FROM milestones ORDER BY sort_order ASC, id ASC;")
        var mTotal: [String: Int] = [:]
        var mDone: [String: Int] = [:]
        var mBlocked: [String: Int] = [:]
        var activeMilestoneByTask: [String: String] = [:]
        for row in milestoneRows {
            let tid = try row.string("task_id")
            let st = try row.string("status")
            mTotal[tid, default: 0] += 1
            if st == MilestoneStatus.done.rawValue {
                mDone[tid, default: 0] += 1
            } else if st == MilestoneStatus.blocked.rawValue {
                mBlocked[tid, default: 0] += 1
            } else if st == MilestoneStatus.active.rawValue, activeMilestoneByTask[tid] == nil {
                activeMilestoneByTask[tid] = try row.string("title")
            }
        }

        let inboxRows = try db.query("SELECT to_task_id, COUNT(*) AS cnt FROM inbox WHERE state = 'unread' GROUP BY to_task_id;")
        var unreadMap: [String: Int] = [:]
        for row in inboxRows {
            unreadMap[try row.string("to_task_id")] = try row.int("cnt")
        }

        let todoRows = try db.query("SELECT task_id, COUNT(*) AS cnt FROM todos WHERE status = 'open' AND task_id IS NOT NULL GROUP BY task_id;")
        var openTodoMap: [String: Int] = [:]
        for row in todoRows {
            if let tid = try row.optionalString("task_id") {
                openTodoMap[tid] = try row.int("cnt")
            }
        }

        let ckptRows = try db.query("""
            SELECT c.id, c.task_id, c.summary, c.level, c.meta_json, c.actor, c.created_at
            FROM checkpoints c
            INNER JOIN (
                SELECT task_id, MAX(id) AS max_id FROM checkpoints GROUP BY task_id
            ) latest ON c.id = latest.max_id;
        """)
        var latestCkptMap: [String: CheckpointRecord] = [:]
        for row in ckptRows {
            let ckpt = try decodeCheckpoint(row)
            latestCkptMap[ckpt.taskId] = ckpt
        }

        let taskIdSet = Set(allTasks.map(\.id))
        var childrenByParent: [String: [TaskRecord]] = [:]
        var roots: [TaskRecord] = []

        for task in allTasks {
            if let pid = task.parentId, taskIdSet.contains(pid) {
                childrenByParent[pid, default: []].append(task)
            } else {
                roots.append(task)
            }
        }

        func makeNode(_ task: TaskRecord) -> TaskTreeNode {
            let kids = (childrenByParent[task.id] ?? []).map(makeNode)
            return TaskTreeNode(
                task: task,
                milestonesTotal: mTotal[task.id] ?? 0,
                milestonesDone: mDone[task.id] ?? 0,
                milestonesBlocked: mBlocked[task.id] ?? 0,
                unreadInboxCount: unreadMap[task.id] ?? 0,
                openTodosCount: openTodoMap[task.id] ?? 0,
                activeMilestoneTitle: activeMilestoneByTask[task.id],
                latestCheckpoint: latestCkptMap[task.id],
                children: kids
            )
        }

        return roots.map(makeNode)
    }

    public func moveTaskSibling(taskId: String, direction: Int) throws {
        let task = try requireTask(taskId)
        let siblings: [TaskRecord]
        if let parentId = task.parentId, !parentId.isEmpty {
            siblings = try listTasks().filter { $0.parentId == parentId }
        } else {
            siblings = try listTasks().filter { $0.parentId == nil || $0.parentId?.isEmpty == true }
        }
        guard let idx = siblings.firstIndex(where: { $0.id == taskId }) else { return }
        let targetIdx = idx + direction
        guard targetIdx >= 0 && targetIdx < siblings.count else { return }
        var reordered = siblings
        reordered.swapAt(idx, targetIdx)
        try db.inTransaction {
            for (order, item) in reordered.enumerated() {
                try db.execute(
                    "UPDATE tasks SET sort_order = ? WHERE id = ?;",
                    bindings: [.integer(Int64(order)), .text(item.id)]
                )
            }
        }
        try snapshots.exportTasks(from: db)
    }

    /// Reorders `taskId` among its same-parent siblings, placing it before or after `targetTaskId`.
    public func reorderTask(taskId: String, relativeTo targetTaskId: String, insertAfter: Bool) throws {
        guard taskId != targetTaskId else { return }
        let source = try requireTask(taskId)
        let target = try requireTask(targetTaskId)
        let sourceParent = source.parentId?.isEmpty == true ? nil : source.parentId
        let targetParent = target.parentId?.isEmpty == true ? nil : target.parentId
        guard sourceParent == targetParent else { return }

        var siblings: [TaskRecord]
        if let parentId = sourceParent {
            siblings = try listTasks().filter { $0.parentId == parentId }
        } else {
            siblings = try listTasks().filter { $0.parentId == nil || $0.parentId?.isEmpty == true }
        }

        guard let fromIdx = siblings.firstIndex(where: { $0.id == taskId }) else { return }
        let moved = siblings.remove(at: fromIdx)
        guard let targetIdx = siblings.firstIndex(where: { $0.id == targetTaskId }) else { return }
        let insertionIdx = insertAfter ? (targetIdx + 1) : targetIdx
        siblings.insert(moved, at: min(max(0, insertionIdx), siblings.count))

        try db.inTransaction {
            for (order, item) in siblings.enumerated() {
                try db.execute(
                    "UPDATE tasks SET sort_order = ? WHERE id = ?;",
                    bindings: [.integer(Int64(order)), .text(item.id)]
                )
            }
        }
        try snapshots.exportTasks(from: db)
    }

    @discardableResult
    public func createTask(
        id customId: String? = nil,
        title: String,
        parentId: String? = nil,
        projectId: String = "",
        projectSlug: String? = nil,
        status: TaskStatus = .active,
        wakePolicy: WakePolicy? = nil,
        goal: String = "",
        launch: TaskLaunchOptions = .init(),
        sortOrder: Int = 0,
        now: Date = Date()
    ) throws -> TaskRecord {
        let task = try db.inTransaction {
            try insertTask(id: customId, title: title, parentId: parentId, projectId: projectId,
                           status: status, wakePolicy: wakePolicy, launch: launch, sortOrder: sortOrder, now: now)
        }
        try TaskScaffolder.scaffoldDirectory(paths: paths, relativePath: task.path, taskId: task.id,
                                             title: task.title, goal: goal, projectSlug: projectSlug)
        try snapshots.exportTasks(from: db)
        return task
    }

    /// Caller owns the transaction, directory creation and post-commit snapshot.
    func insertTask(id customId: String? = nil, title: String, parentId: String? = nil,
                    projectId: String, status: TaskStatus = .active, wakePolicy: WakePolicy? = nil,
                    launch: TaskLaunchOptions = .init(), sortOrder: Int = 0, now: Date = Date()) throws -> TaskRecord {
        let cleanTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanTitle.isEmpty else {
            throw PiTaskError.invalidInput("Task title cannot be empty.")
        }

        var parentTask: TaskRecord?
        if let parentId, !parentId.isEmpty {
            parentTask = try requireTask(parentId)
        }

        let config = (try? PiTaskConfig.load(from: paths)) ?? PiTaskConfig()
        let resolvedWake = wakePolicy ?? config.defaultWakePolicy
        let taskId = try resolveOrGenerateTaskId(customId: customId, parentId: parentTask?.id, now: now)
        let relPath = TaskScaffolder.relativePath(
            id: taskId,
            title: cleanTitle,
            status: status,
            parentRelativePath: parentTask?.path
        )
        let nowStr = ISO8601Clock.nowString(date: now)

        try db.execute(
            """
            INSERT INTO tasks (id, parent_id, project_id, title, status, wake_policy, path, archive_note, sort_order, created_at, updated_at, launch_json)
            VALUES (?, ?, ?, ?, ?, ?, ?, '', ?, ?, ?, ?);
            """,
            bindings: [
                .text(taskId),
                parentTask.map { .text($0.id) } ?? .null,
                .text(projectId),
                .text(cleanTitle),
                .text(status.rawValue),
                .text(resolvedWake.rawValue),
                .text(relPath),
                .integer(Int64(sortOrder)),
                .text(nowStr),
                .text(nowStr),
                try launch.encoded(),
            ]
        )
        return try requireTask(taskId)
    }

    @discardableResult
    public func updateTask(
        _ id: String,
        title: String? = nil,
        projectId: String? = nil,
        status: TaskStatus? = nil,
        wakePolicy: WakePolicy? = nil,
        archiveNote: String? = nil,
        sortOrder: Int? = nil,
        now: Date = Date()
    ) throws -> TaskRecord {
        guard var task = try storedTask(id) else {
            throw PiTaskError.notFound("Task not found: '\(id)'")
        }
        let oldStatus = task.status
        let oldPath = task.path

        if let title {
            let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else {
                throw PiTaskError.invalidInput("Task title cannot be empty.")
            }
            task.title = trimmed
        }
        if let projectId {
            task.projectId = projectId
        }
        if let status {
            task.status = status
        }
        if let wakePolicy {
            task.wakePolicy = wakePolicy
        }
        if let archiveNote {
            task.archiveNote = archiveNote
        }
        if let sortOrder {
            task.sortOrder = sortOrder
        }

        var newPath = oldPath
        if task.parentId == nil, task.status != oldStatus {
            let folderName = URL(fileURLWithPath: oldPath).lastPathComponent
            newPath = "tasks/\(task.status.rawValue)/\(folderName)"
            try TaskScaffolder.moveRootTaskDirectoryIfNeeded(
                paths: paths,
                fromRelativePath: oldPath,
                toRelativePath: newPath
            )
            task.path = newPath
        }

        let nowStr = ISO8601Clock.nowString(date: now)
        task.updatedAt = nowStr

        try db.inTransaction {
            try db.execute(
                """
                UPDATE tasks
                SET title = ?, project_id = ?, status = ?, wake_policy = ?, path = ?, archive_note = ?, sort_order = ?, updated_at = ?
                WHERE id = ?;
                """,
                bindings: [
                    .text(task.title),
                    .text(task.projectId),
                    .text(task.status.rawValue),
                    .text(task.wakePolicy.rawValue),
                    .text(task.path),
                    .text(task.archiveNote),
                    .integer(Int64(task.sortOrder)),
                    .text(nowStr),
                    .text(task.id),
                ]
            )

            // Update descendant relative paths when a root task moves across status directories
            if newPath != oldPath {
                let prefix = oldPath + "/"
                let descendants = try db.query("SELECT id, path FROM tasks WHERE path LIKE ?;", bindings: [.text(prefix + "%")])
                for row in descendants {
                    let descId = try row.string("id")
                    let descPath = try row.string("path")
                    if descPath.hasPrefix(prefix) {
                        let suffix = String(descPath.dropFirst(prefix.count))
                        let updatedDescPath = newPath + "/" + suffix
                        try db.execute(
                            "UPDATE tasks SET path = ?, updated_at = ? WHERE id = ?;",
                            bindings: [.text(updatedDescPath), .text(nowStr), .text(descId)]
                        )
                    }
                }
            }
        }

        // Purge task-scoped secrets marked purge_on_task_done when transitioning to done/archived
        if (task.status == .done || task.status == .archived) && (oldStatus != .done && oldStatus != .archived) {
            _ = secrets.purgeForCompletedTask(taskId: task.id)
            let cancelNow = ISO8601Clock.nowString(date: now)
            _ = try? db.execute(
                "UPDATE task_subscriptions SET status = 'cancelled', updated_at = ? WHERE task_id = ? AND status = 'active';",
                bindings: [.text(cancelNow), .text(task.id)]
            )
            _ = try? db.execute(
                "UPDATE tasks SET needs_review = 0 WHERE id = ?;",
                bindings: [.text(task.id)]
            )
            let logStore = LogStreamStore(db: db, paths: paths)
            _ = try? logStore.finishForCompletedTask(taskId: task.id, now: now)
        }

        try snapshots.exportTasks(from: db)
        return try resolvingProject(task).task
    }

    // MARK: - Milestones (DAG)

    public func listMilestones(taskId: String) throws -> [MilestoneRecord] {
        _ = try requireTask(taskId)
        let rows = try db.query(
            "SELECT * FROM milestones WHERE task_id = ? ORDER BY sort_order ASC, id ASC;",
            bindings: [.text(taskId)]
        )
        let depRows = try db.query(
            "SELECT milestone_id, depends_on_id FROM milestone_deps WHERE task_id = ? ORDER BY milestone_id ASC, depends_on_id ASC;",
            bindings: [.text(taskId)]
        )

        var depsByMilestone: [String: [String]] = [:]
        for row in depRows {
            depsByMilestone[try row.string("milestone_id"), default: []].append(try row.string("depends_on_id"))
        }

        var statusById: [String: MilestoneStatus] = [:]
        for row in rows {
            let id = try row.string("id")
            let status = MilestoneStatus(rawValue: try row.string("status")) ?? .pending
            statusById[id] = status
        }

        return try rows.map { row in
            let id = try row.string("id")
            let status = MilestoneStatus(rawValue: try row.string("status")) ?? .pending
            let deps = depsByMilestone[id] ?? []
            let blockedBy = deps.filter { statusById[$0] != .done }
            let ready = status == .pending && blockedBy.isEmpty
            return MilestoneRecord(
                id: id,
                taskId: try row.string("task_id"),
                title: try row.string("title"),
                status: status,
                note: try row.string("note"),
                sortOrder: try row.int("sort_order"),
                dependsOn: deps,
                blockedBy: blockedBy,
                ready: ready,
                createdAt: try row.string("created_at"),
                updatedAt: try row.string("updated_at")
            )
        }
    }

    @discardableResult
    public func addMilestone(
        taskId: String,
        id customId: String? = nil,
        title: String,
        status: MilestoneStatus = .pending,
        note: String = "",
        dependsOn: [String] = [],
        sortOrder: Int? = nil,
        now: Date = Date()
    ) throws -> MilestoneRecord {
        _ = try requireTask(taskId)
        let cleanTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanTitle.isEmpty else {
            throw PiTaskError.invalidInput("Milestone title cannot be empty.")
        }

        let existing = try listMilestones(taskId: taskId)
        let resolvedId: String
        if let customId, !customId.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            resolvedId = customId.trimmingCharacters(in: .whitespacesAndNewlines)
        } else {
            resolvedId = nextMilestoneId(existing: existing)
        }
        if existing.contains(where: { $0.id == resolvedId }) {
            throw PiTaskError.conflict("Milestone '\(resolvedId)' already exists on task '\(taskId)'.")
        }

        let existingIds = Set(existing.map(\.id))
        for dep in dependsOn {
            if dep == resolvedId {
                throw PiTaskError.validationError("Milestone '\(resolvedId)' cannot depend on itself.")
            }
            if !existingIds.contains(dep) {
                throw PiTaskError.notFound("Dependency milestone '\(dep)' not found on task '\(taskId)'.")
            }
        }

        let order = sortOrder ?? existing.count
        let nowStr = ISO8601Clock.nowString(date: now)

        try db.inTransaction {
            try db.execute(
                """
                INSERT INTO milestones (id, task_id, title, status, note, sort_order, created_at, updated_at)
                VALUES (?, ?, ?, ?, ?, ?, ?, ?);
                """,
                bindings: [
                    .text(resolvedId),
                    .text(taskId),
                    .text(cleanTitle),
                    .text(status.rawValue),
                    .text(note),
                    .integer(Int64(order)),
                    .text(nowStr),
                    .text(nowStr),
                ]
            )
            for dep in Set(dependsOn).sorted() {
                try db.execute(
                    "INSERT INTO milestone_deps (task_id, milestone_id, depends_on_id) VALUES (?, ?, ?);",
                    bindings: [.text(taskId), .text(resolvedId), .text(dep)]
                )
            }
        }

        try snapshots.exportMilestones(from: db)
        guard let created = try listMilestones(taskId: taskId).first(where: { $0.id == resolvedId }) else {
            throw PiTaskError.notFound("Milestone '\(resolvedId)' not found after insert.")
        }
        return created
    }

    @discardableResult
    public func updateMilestone(
        taskId: String,
        id: String,
        title: String? = nil,
        status: MilestoneStatus? = nil,
        note: String? = nil,
        sortOrder: Int? = nil,
        now: Date = Date()
    ) throws -> MilestoneRecord {
        let milestones = try listMilestones(taskId: taskId)
        guard var target = milestones.first(where: { $0.id == id }) else {
            throw PiTaskError.notFound("Milestone '\(id)' not found on task '\(taskId)'.")
        }

        if let title {
            let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else {
                throw PiTaskError.invalidInput("Milestone title cannot be empty.")
            }
            target.title = trimmed
        }
        if let status {
            target.status = status
        }
        if let note {
            target.note = note
        }
        if let sortOrder {
            target.sortOrder = sortOrder
        }

        let nowStr = ISO8601Clock.nowString(date: now)
        try db.inTransaction {
            try db.execute(
                """
                UPDATE milestones
                SET title = ?, status = ?, note = ?, sort_order = ?, updated_at = ?
                WHERE task_id = ? AND id = ?;
                """,
                bindings: [
                    .text(target.title),
                    .text(target.status.rawValue),
                    .text(target.note),
                    .integer(Int64(target.sortOrder)),
                    .text(nowStr),
                    .text(taskId),
                    .text(id),
                ]
            )
        }

        try snapshots.exportMilestones(from: db)
        guard let updated = try listMilestones(taskId: taskId).first(where: { $0.id == id }) else {
            throw PiTaskError.notFound("Milestone '\(id)' not found after update.")
        }
        return updated
    }

    @discardableResult
    public func addMilestoneDependency(taskId: String, milestoneId: String, dependsOnId: String) throws -> MilestoneRecord {
        if milestoneId == dependsOnId {
            throw PiTaskError.validationError("Milestone '\(milestoneId)' cannot depend on itself.")
        }
        let milestones = try listMilestones(taskId: taskId)
        let idSet = Set(milestones.map(\.id))
        guard idSet.contains(milestoneId) else {
            throw PiTaskError.notFound("Milestone '\(milestoneId)' not found on task '\(taskId)'.")
        }
        guard idSet.contains(dependsOnId) else {
            throw PiTaskError.notFound("Dependency milestone '\(dependsOnId)' not found on task '\(taskId)'.")
        }

        // Cycle check: does `dependsOnId` already reach `milestoneId`?
        var adj: [String: [String]] = [:]
        for m in milestones {
            adj[m.id] = m.dependsOn
        }
        if reaches(from: dependsOnId, target: milestoneId, adjacency: adj) {
            throw PiTaskError.validationError("Adding dependency '\(milestoneId) -> \(dependsOnId)' would create a cycle.")
        }

        try db.inTransaction {
            try db.execute(
                "INSERT OR IGNORE INTO milestone_deps (task_id, milestone_id, depends_on_id) VALUES (?, ?, ?);",
                bindings: [.text(taskId), .text(milestoneId), .text(dependsOnId)]
            )
        }
        try snapshots.exportMilestones(from: db)
        guard let updated = try listMilestones(taskId: taskId).first(where: { $0.id == milestoneId }) else {
            throw PiTaskError.notFound("Milestone '\(milestoneId)' not found.")
        }
        return updated
    }

    @discardableResult
    public func removeMilestoneDependency(taskId: String, milestoneId: String, dependsOnId: String) throws -> MilestoneRecord {
        _ = try requireTask(taskId)
        try db.inTransaction {
            try db.execute(
                "DELETE FROM milestone_deps WHERE task_id = ? AND milestone_id = ? AND depends_on_id = ?;",
                bindings: [.text(taskId), .text(milestoneId), .text(dependsOnId)]
            )
        }
        try snapshots.exportMilestones(from: db)
        guard let updated = try listMilestones(taskId: taskId).first(where: { $0.id == milestoneId }) else {
            throw PiTaskError.notFound("Milestone '\(milestoneId)' not found on task '\(taskId)'.")
        }
        return updated
    }

    // MARK: - Checkpoints

    public func listCheckpoints(taskId: String, limit: Int = 50) throws -> [CheckpointRecord] {
        _ = try requireTask(taskId)
        let rows = try db.query(
            "SELECT * FROM checkpoints WHERE task_id = ? ORDER BY id DESC LIMIT ?;",
            bindings: [.text(taskId), .integer(Int64(max(1, limit)))]
        )
        return try rows.map(decodeCheckpoint)
    }

    @discardableResult
    public func addCheckpoint(
        taskId: String,
        summary: String,
        level: CheckpointLevel = .ok,
        pct: Int? = nil,
        meta: [String: JSONValue] = [:],
        actor: String = "cli",
        now: Date = Date()
    ) throws -> CheckpointRecord {
        _ = try requireTask(taskId)
        let cleanSummary = summary.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanSummary.isEmpty else {
            throw PiTaskError.invalidInput("Checkpoint summary cannot be empty.")
        }
        var mergedMeta = meta
        if let pct {
            let clamped = min(max(pct, 0), 100)
            mergedMeta["pct"] = .number(Double(clamped))
        }
        let metaJson = try CanonicalJSON.encodeCompact(mergedMeta)
        let nowStr = ISO8601Clock.nowString(date: now)

        let insertedId: Int64 = try db.inTransaction {
            try db.execute(
                """
                INSERT INTO checkpoints (task_id, summary, level, meta_json, actor, created_at)
                VALUES (?, ?, ?, ?, ?, ?);
                """,
                bindings: [
                    .text(taskId),
                    .text(cleanSummary),
                    .text(level.rawValue),
                    .text(metaJson),
                    .text(actor),
                    .text(nowStr),
                ]
            )
            return try db.lastInsertRowID()
        }

        try snapshots.exportCheckpoints(from: db)
        let rows = try db.query("SELECT * FROM checkpoints WHERE id = ?;", bindings: [.integer(insertedId)])
        guard let first = rows.first else {
            throw PiTaskError.notFound("Checkpoint #\(insertedId) not found after insert.")
        }
        return try decodeCheckpoint(first)
    }

    // MARK: - Inbox (with `ref` idempotent deduplication)

    public func listInbox(taskId: String, state: InboxState? = nil) throws -> [InboxMessage] {
        _ = try requireTask(taskId)
        var sql = "SELECT * FROM inbox WHERE to_task_id = ?"
        var bindings: [SQLiteValue] = [.text(taskId)]
        if let state {
            sql += " AND state = ?"
            bindings.append(.text(state.rawValue))
        }
        sql += " ORDER BY id DESC;"
        let rows = try db.query(sql, bindings: bindings)
        return try rows.map(decodeInbox)
    }

    public func listAllInbox(state: InboxState? = nil, limit: Int = 500) throws -> [InboxMessage] {
        var sql = "SELECT * FROM inbox"
        var bindings: [SQLiteValue] = []
        if let state {
            sql += " WHERE state = ?"
            bindings.append(.text(state.rawValue))
        }
        sql += " ORDER BY id DESC LIMIT ?;"
        bindings.append(.integer(Int64(max(1, limit))))
        let rows = try db.query(sql, bindings: bindings)
        return try rows.map(decodeInbox)
    }

    @discardableResult
    public func sendInbox(
        toTaskId: String,
        fromTaskId: String = "",
        kind: InboxKind = .report,
        summary: String,
        payloadJson: String = "{}",
        replyTo: Int64? = nil,
        checkpoint: Int64? = nil,
        suppressWake: Bool = false,
        ref: String = "",
        level: CheckpointLevel = .ok,
        actor: String = "cli",
        now: Date = Date()
    ) throws -> InboxSendResult {
        _ = try requireTask(toTaskId)
        let cleanSummary = summary.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanSummary.isEmpty else {
            throw PiTaskError.invalidInput("Inbox summary cannot be empty.")
        }
        let cleanRef = ref.trimmingCharacters(in: .whitespacesAndNewlines)
        var payload = payloadJson
        var body = cleanSummary
        if replyTo != nil || checkpoint != nil || suppressWake {
            var fields = try JSONDecoder().decode([String: JSONValue].self, from: Data(payloadJson.utf8))
            if let replyTo {
                guard !fromTaskId.isEmpty, fromTaskId != toTaskId,
                      try !db.query("SELECT 1 FROM inbox WHERE id = ? AND to_task_id = ? AND from_task_id = ?",
                        bindings: [.integer(replyTo), .text(fromTaskId), .text(toTaskId)]).isEmpty else {
                    throw PiTaskError.invalidInput("Reply must go back to the original sender.")
                }
                fields["reply_to"] = .number(Double(replyTo))
            }
            if let checkpoint {
                guard let row = try db.query("SELECT summary FROM checkpoints WHERE id = ? AND task_id = ?",
                    bindings: [.integer(checkpoint), .text(fromTaskId)]).first else {
                    throw PiTaskError.invalidInput("Checkpoint does not belong to sender.")
                }
                fields["checkpoint_id"] = .number(Double(checkpoint))
                body += "\n[\(fromTaskId) · #\(checkpoint)] \(try row.string("summary"))"
            }
            if suppressWake || replyTo != nil { fields["no_wake"] = .bool(true) }
            payload = try CanonicalJSON.encodeCompact(fields)
        }
        let nowStr = ISO8601Clock.nowString(date: now)

        let result: (Int64, Bool) = try db.inTransaction {
            if !cleanRef.isEmpty {
                let existing = try db.query(
                    "SELECT id FROM inbox WHERE to_task_id = ? AND ref = ? AND from_task_id = ? AND state = 'unread' ORDER BY id DESC LIMIT 1;",
                    bindings: [.text(toTaskId), .text(cleanRef), .text(fromTaskId)]
                )
                if let row = existing.first {
                    let existingId = try row.int64("id")
                    try db.execute(
                        """
                        UPDATE inbox
                        SET from_task_id = ?, kind = ?, summary = ?, payload_json = ?, level = ?, actor = ?, created_at = ?
                        WHERE id = ?;
                        """,
                        bindings: [
                            .text(fromTaskId),
                            .text(kind.rawValue),
                            .text(body),
                            .text(payload),
                            .text(level.rawValue),
                            .text(actor),
                            .text(nowStr),
                            .integer(existingId),
                        ]
                    )
                    return (existingId, true)
                }
            }

            try db.execute(
                """
                INSERT INTO inbox (to_task_id, from_task_id, kind, summary, payload_json, ref, level, state, actor, created_at, acked_at)
                VALUES (?, ?, ?, ?, ?, ?, ?, 'unread', ?, ?, NULL);
                """,
                bindings: [
                    .text(toTaskId),
                    .text(fromTaskId),
                    .text(kind.rawValue),
                    .text(body),
                    .text(payload),
                    .text(cleanRef),
                    .text(level.rawValue),
                    .text(actor),
                    .text(nowStr),
                ]
            )
            return (try db.lastInsertRowID(), false)
        }

        try snapshots.exportInbox(from: db)
        let rows = try db.query("SELECT * FROM inbox WHERE id = ?;", bindings: [.integer(result.0)])
        guard let first = rows.first else {
            throw PiTaskError.notFound("Inbox message #\(result.0) not found.")
        }
        return InboxSendResult(message: try decodeInbox(first), deduplicated: result.1)
    }

    @discardableResult
    public func ackInbox(id: Int64, now: Date = Date()) throws -> InboxMessage {
        let nowStr = ISO8601Clock.nowString(date: now)
        let updatedCount: Int32 = try db.inTransaction {
            try db.execute(
                "UPDATE inbox SET state = 'acked', acked_at = ? WHERE id = ?;",
                bindings: [.text(nowStr), .integer(id)]
            )
            return try db.changes()
        }
        guard updatedCount > 0 else {
            throw PiTaskError.notFound("Inbox message #\(id) not found.")
        }
        try snapshots.exportInbox(from: db)
        let rows = try db.query("SELECT * FROM inbox WHERE id = ?;", bindings: [.integer(id)])
        guard let first = rows.first else {
            throw PiTaskError.notFound("Inbox message #\(id) not found.")
        }
        return try decodeInbox(first)
    }

    @discardableResult
    public func ackInboxBatch(ids: [Int64], now: Date = Date()) throws -> InboxBatchAckResult {
        var uniqueIds: [Int64] = []
        var seen = Set<Int64>()
        for id in ids where !seen.contains(id) {
            seen.insert(id)
            uniqueIds.append(id)
        }
        guard !uniqueIds.isEmpty else {
            throw PiTaskError.invalidInput("At least one inbox ID is required.")
        }

        let nowStr = ISO8601Clock.nowString(date: now)
        let placeholders = Array(repeating: "?", count: uniqueIds.count).joined(separator: ", ")
        let idBindings = uniqueIds.map(SQLiteValue.integer)

        let updatedCount: Int32 = try db.inTransaction {
            var bindings: [SQLiteValue] = [.text(nowStr)]
            bindings.append(contentsOf: idBindings)
            try db.execute(
                "UPDATE inbox SET state = 'acked', acked_at = ? WHERE id IN (\(placeholders));",
                bindings: bindings
            )
            return try db.changes()
        }
        guard updatedCount > 0 else {
            let idList = uniqueIds.map { "#\($0)" }.joined(separator: ", ")
            throw PiTaskError.notFound("No matching inbox messages found for \(idList).")
        }

        try snapshots.exportInbox(from: db)
        let rows = try db.query(
            "SELECT * FROM inbox WHERE id IN (\(placeholders)) ORDER BY id ASC;",
            bindings: idBindings
        )
        let messages = try rows.map(decodeInbox)
        return InboxBatchAckResult(
            ackedCount: messages.count,
            ackedIds: messages.map(\.id),
            messages: messages
        )
    }

    @discardableResult
    public func ackAllUnreadInbox(taskId: String, now: Date = Date()) throws -> InboxBatchAckResult {
        _ = try requireTask(taskId)
        let rows = try db.query(
            "SELECT id FROM inbox WHERE to_task_id = ? AND state = 'unread' ORDER BY id ASC;",
            bindings: [.text(taskId)]
        )
        let unreadIds = try rows.map { try $0.int64("id") }
        guard !unreadIds.isEmpty else {
            return InboxBatchAckResult(ackedCount: 0, ackedIds: [], messages: [])
        }
        return try ackInboxBatch(ids: unreadIds, now: now)
    }

    // MARK: - Private Helpers

    private func resolveOrGenerateTaskId(customId: String?, parentId: String?, now: Date) throws -> String {
        if let customId, !customId.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            let clean = customId.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !clean.contains("/"), !clean.contains("\0"), clean != ".", clean != ".." else {
                throw PiTaskError.invalidInput("Invalid task ID.")
            }
            if try getTask(clean) != nil {
                throw PiTaskError.conflict("Task ID '\(clean)' already exists.")
            }
            return clean
        }

        if let parentId {
            let siblings = try db.query("SELECT id FROM tasks WHERE parent_id = ?;", bindings: [.text(parentId)])
            var nextNum = siblings.count + 1
            while true {
                let candidate = "\(parentId).\(nextNum)"
                if try getTask(candidate) == nil {
                    return candidate
                }
                nextNum += 1
            }
        }

        let df = DateFormatter()
        df.locale = Locale(identifier: "en_US_POSIX")
        df.timeZone = TimeZone(secondsFromGMT: 0)
        df.dateFormat = "yyyyMMdd"
        let prefix = "T-\(df.string(from: now))-"
        let existing = try db.query("SELECT id FROM tasks WHERE id LIKE ?;", bindings: [.text(prefix + "%")])
        var maxSeq = 0
        for row in existing {
            let existingId = try row.string("id")
            let suffix = String(existingId.dropFirst(prefix.count))
            if let num = Int(suffix), num > maxSeq {
                maxSeq = num
            }
        }
        return String(format: "%@%02d", prefix, maxSeq + 1)
    }

    private func nextMilestoneId(existing: [MilestoneRecord]) -> String {
        var maxNum = 0
        for m in existing {
            if m.id.hasPrefix("M-"), let n = Int(m.id.dropFirst(2)), n > maxNum {
                maxNum = n
            } else if m.id.hasPrefix("M"), let n = Int(m.id.dropFirst(1)), n > maxNum {
                maxNum = n
            }
        }
        return "M-\(maxNum + 1)"
    }

    private func reaches(from start: String, target: String, adjacency: [String: [String]]) -> Bool {
        var visited = Set<String>()
        var stack = [start]
        while let current = stack.popLast() {
            if current == target { return true }
            guard visited.insert(current).inserted else { continue }
            for next in adjacency[current] ?? [] {
                stack.append(next)
            }
        }
        return false
    }

    public func setNeedsReview(taskId: String, needsReview: Bool) throws {
        try db.execute(
            "UPDATE tasks SET needs_review = ? WHERE id = ?;",
            bindings: [.integer(needsReview ? 1 : 0), .text(taskId)]
        )
    }

    private func decodeTask(_ row: SQLiteRow) throws -> TaskRecord {
        TaskRecord(
            launch: try TaskLaunchOptions.decode(row),
            id: try row.string("id"),
            parentId: try row.optionalString("parent_id"),
            projectId: try row.string("project_id"),
            title: try row.string("title"),
            status: TaskStatus(rawValue: try row.string("status")) ?? .active,
            wakePolicy: WakePolicy(rawValue: try row.string("wake_policy")) ?? .onAttention,
            path: try row.string("path"),
            archiveNote: try row.string("archive_note"),
            sortOrder: try row.int("sort_order"),
            needsReview: (try? row.bool("needs_review")) ?? false,
            createdAt: try row.string("created_at"),
            updatedAt: try row.string("updated_at")
        )
    }

    private func decodeCheckpoint(_ row: SQLiteRow) throws -> CheckpointRecord {
        let metaJson = try row.string("meta_json")
        var pct: Int?
        if let data = metaJson.data(using: .utf8),
           let dict = try? JSONDecoder().decode([String: JSONValue].self, from: data),
           case let .number(n) = dict["pct"]
        {
            pct = Int(n)
        }
        return CheckpointRecord(
            id: try row.int64("id"),
            taskId: try row.string("task_id"),
            summary: try row.string("summary"),
            level: CheckpointLevel(rawValue: try row.string("level")) ?? .ok,
            metaJson: metaJson,
            pct: pct,
            actor: try row.string("actor"),
            createdAt: try row.string("created_at")
        )
    }

    private func decodeInbox(_ row: SQLiteRow) throws -> InboxMessage {
        InboxMessage(
            id: try row.int64("id"),
            toTaskId: try row.string("to_task_id"),
            fromTaskId: try row.string("from_task_id"),
            kind: InboxKind(rawValue: try row.string("kind")) ?? .report,
            summary: try row.string("summary"),
            payloadJson: try row.string("payload_json"),
            ref: try row.string("ref"),
            level: CheckpointLevel(rawValue: try row.string("level")) ?? .ok,
            state: InboxState(rawValue: try row.string("state")) ?? .unread,
            actor: try row.string("actor"),
            createdAt: try row.string("created_at"),
            ackedAt: try row.optionalString("acked_at")
        )
    }
}
