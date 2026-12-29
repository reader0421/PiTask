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
        kind: TaskKind? = nil,
        parentId: String?? = nil
    ) throws -> [TaskRecord] {
        var clauses: [String] = []
        var bindings: [SQLiteValue] = []

        if let status {
            clauses.append("status = ?")
            bindings.append(.text(status.rawValue))
        }
        if let kind {
            clauses.append("kind = ?")
            bindings.append(.text(kind.rawValue))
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
            guard let projectId else { return task }
            if projectId.isEmpty {
                return (task.projectId.isEmpty && task.secondaryProjectIds.isEmpty) ? task : nil
            }
            return task.managesProject(projectId) ? task : nil
        }
    }

    public func findStewards(forProjectId projectId: String, includeInactive: Bool = false) throws -> [TaskRecord] {
        guard !projectId.isEmpty else { return [] }
        let stewards = try listTasks(projectId: projectId, kind: .steward, parentId: .some(nil))
        let filtered = includeInactive ? stewards : stewards.filter { $0.status == .active || $0.status == .todo }
        return filtered.sorted { lhs, rhs in
            let lhsPrimary = (lhs.projectId == projectId)
            let rhsPrimary = (rhs.projectId == projectId)
            if lhsPrimary != rhsPrimary { return lhsPrimary }
            if lhs.sortOrder != rhs.sortOrder { return lhs.sortOrder < rhs.sortOrder }
            return lhs.id < rhs.id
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
                if task.secondaryProjectIds.isEmpty {
                    task.secondaryProjectIds = owner.secondaryProjectIds
                }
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
        try snapshots.mutate(.tasks, in: db) {
            for (order, item) in reordered.enumerated() {
                try db.execute(
                    "UPDATE tasks SET sort_order = ? WHERE id = ?;",
                    bindings: [.integer(Int64(order)), .text(item.id)]
                )
            }
        }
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

        try snapshots.mutate(.tasks, in: db) {
            for (order, item) in siblings.enumerated() {
                try db.execute(
                    "UPDATE tasks SET sort_order = ? WHERE id = ?;",
                    bindings: [.integer(Int64(order)), .text(item.id)]
                )
            }
        }
    }

    @discardableResult
    public func createTask(
        id customId: String? = nil,
        title: String,
        parentId: String? = nil,
        milestoneId: String? = nil,
        projectId: String = "",
        secondaryProjectIds: [String] = [],
        projectSlug: String? = nil,
        kind: TaskKind = .standard,
        status: TaskStatus = .active,
        wakePolicy: WakePolicy? = nil,
        goal: String = "",
        launch: TaskLaunchOptions = .init(),
        sortOrder: Int = 0,
        now: Date = Date()
    ) throws -> TaskRecord {
        let task = try snapshots.mutate(.tasks, in: db) {
            let created = try insertTask(
                id: customId,
                title: title,
                parentId: parentId,
                milestoneId: milestoneId,
                projectId: projectId,
                secondaryProjectIds: secondaryProjectIds,
                kind: kind,
                status: status,
                wakePolicy: wakePolicy,
                launch: launch,
                sortOrder: sortOrder,
                now: now
            )
            try TaskScaffolder.scaffoldDirectory(paths: paths, relativePath: created.path, taskId: created.id,
                                                 title: created.title, goal: goal, projectSlug: projectSlug)
            return created
        }
        return task
    }

    /// Caller owns the transaction, directory creation and post-commit snapshot.
    func insertTask(id customId: String? = nil, title: String, parentId: String? = nil,
                    milestoneId: String? = nil,
                    projectId: String, secondaryProjectIds: [String] = [],
                    kind: TaskKind = .standard, status: TaskStatus = .active, wakePolicy: WakePolicy? = nil,
                    launch: TaskLaunchOptions = .init(), sortOrder: Int = 0, now: Date = Date()) throws -> TaskRecord {
        let cleanTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanTitle.isEmpty else {
            throw PiTaskError.invalidInput("Task title cannot be empty.")
        }

        try snapshots.checkFirstTaskWrite(db)
        var parentTask: TaskRecord?
        if let parentId, !parentId.isEmpty {
            parentTask = try requireTask(parentId)
        }
        if kind == .steward, parentTask != nil {
            throw PiTaskError.invalidInput("A project steward task must be a root task (cannot have a parent task).")
        }
        let normalizedMilestoneId: String? = {
            guard let raw = milestoneId?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else { return nil }
            return raw
        }()
        if let mid = normalizedMilestoneId {
            guard let pid = parentTask?.id else {
                throw PiTaskError.invalidInput("Cannot bind milestone '\(mid)' without a parent task.")
            }
            let exists = try db.query(
                "SELECT 1 FROM milestones WHERE task_id = ? AND id = ? LIMIT 1;",
                bindings: [.text(pid), .text(mid)]
            )
            guard !exists.isEmpty else {
                throw PiTaskError.notFound("Milestone '\(mid)' not found on parent task '\(pid)'.")
            }
        }

        let config = (try? PiTaskConfig.load(from: paths)) ?? PiTaskConfig()
        let resolvedWake = wakePolicy ?? config.defaultWakePolicy
        let taskId = try resolveOrGenerateTaskId(customId: customId)
        let relPath = TaskScaffolder.relativePath(
            id: taskId,
            title: cleanTitle,
            status: status,
            parentRelativePath: parentTask?.path
        )
        let nowStr = ISO8601Clock.nowString(date: now)
        let encodedSecondary = try SessionStore.encoded(secondaryProjectIds, excluding: projectId)

        try db.execute(
            """
            INSERT INTO tasks (id, parent_id, milestone_id, project_id, project_ids_json, kind, title, status, wake_policy, path, archive_note, sort_order, created_at, updated_at, launch_json)
            VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, '', ?, ?, ?, ?);
            """,
            bindings: [
                .text(taskId),
                parentTask.map { .text($0.id) } ?? .null,
                normalizedMilestoneId.map(SQLiteValue.text) ?? .null,
                .text(projectId),
                .text(encodedSecondary),
                .text(kind.rawValue),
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
        parentId: String?? = nil,
        milestoneId: String?? = nil,
        projectId: String? = nil,
        secondaryProjectIds: [String]? = nil,
        kind: TaskKind? = nil,
        status: TaskStatus? = nil,
        wakePolicy: WakePolicy? = nil,
        archiveNote: String? = nil,
        sortOrder: Int? = nil,
        now: Date = Date()
    ) throws -> TaskRecord {
        let (task, oldStatus) = try db.inTransaction {
            let (updated, original) = try applyTaskUpdate(
                id,
                title: title,
                parentId: parentId,
                milestoneId: milestoneId,
                projectId: projectId,
                secondaryProjectIds: secondaryProjectIds,
                kind: kind,
                status: status,
                wakePolicy: wakePolicy,
                archiveNote: archiveNote,
                sortOrder: sortOrder,
                now: now
            )
            try snapshots.markPending(.tasks, in: db)
            return (updated, original.status)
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
            _ = try? pauseActiveJobs(
                forTaskId: task.id,
                reason: "auto-paused: task \(task.id) \(task.status.rawValue)",
                now: now
            )
        }

        try snapshots.exportTasks(from: db)

        if task.status == .archived && oldStatus != .archived {
            _ = TaskDirectoryMigrator.cleanupArchivedJumpSymlinks(db: db, paths: paths)
        }

        return try resolvingProject(task).task
    }

    // MARK: - Scheduled jobs bound to a task lifecycle

    /// IDs of jobs that would keep running for this task.
    public func activeJobIds(forTaskId taskId: String) throws -> [String] {
        try db.query(
            "SELECT id FROM jobs WHERE task_id = ? AND status = 'active' ORDER BY id;",
            bindings: [.text(taskId)]
        ).map { try $0.string("id") }
    }

    /// Pauses (never cancels) active jobs of an inactive task so they can be resumed or transferred later.
    @discardableResult
    public func pauseActiveJobs(forTaskId taskId: String, reason: String, now: Date = Date()) throws -> [String] {
        let ids = try activeJobIds(forTaskId: taskId)
        guard !ids.isEmpty else { return [] }
        let nowStr = ISO8601Clock.nowString(date: now)
        try snapshots.mutate(.jobs, in: db) {
            try db.execute(
                "UPDATE jobs SET status = 'paused', last_summary = ? || ' | ' || last_summary, updated_at = ? WHERE task_id = ? AND status = 'active';",
                bindings: [.text("[\(reason)]"), .text(nowStr), .text(taskId)]
            )
        }
        return ids
    }

    /// Moves active and paused jobs to another live task (e.g. handing a retired task's monitors to a steward).
    @discardableResult
    public func transferJobs(fromTaskId: String, toTaskId: String, now: Date = Date()) throws -> [String] {
        _ = try requireLiveJobTarget(toTaskId, excluding: fromTaskId)
        let ids = try db.query(
            "SELECT id FROM jobs WHERE task_id = ? AND status IN ('active', 'paused') ORDER BY id;",
            bindings: [.text(fromTaskId)]
        ).map { try $0.string("id") }
        guard !ids.isEmpty else { return [] }
        let nowStr = ISO8601Clock.nowString(date: now)
        try snapshots.mutate(.jobs, in: db) {
            try db.execute(
                "UPDATE jobs SET task_id = ?, updated_at = ? WHERE task_id = ? AND status IN ('active', 'paused');",
                bindings: [.text(toTaskId), .text(nowStr), .text(fromTaskId)]
            )
        }
        return ids
    }

    /// Validates that a job can be (re)bound to this task.
    @discardableResult
    public func requireLiveJobTarget(_ taskId: String, excluding: String? = nil) throws -> TaskRecord {
        let target = try requireTask(taskId)
        guard target.status != .archived, target.status != .done else {
            throw PiTaskError.invalidInput("Cannot bind jobs to inactive task \(taskId) [\(target.status.rawValue)].")
        }
        if let excluding, excluding == taskId {
            throw PiTaskError.invalidInput("Job transfer target must differ from the source task.")
        }
        return target
    }

    private func applyTaskUpdate(
        _ id: String,
        title: String?,
        parentId: String??,
        milestoneId: String?? = nil,
        projectId: String?,
        secondaryProjectIds: [String]? = nil,
        kind: TaskKind? = nil,
        status: TaskStatus?,
        wakePolicy: WakePolicy?,
        archiveNote: String?,
        sortOrder: Int?,
        now: Date
    ) throws -> (updated: TaskRecord, original: TaskRecord) {
        guard var task = try storedTask(id) else {
            throw PiTaskError.notFound("Task not found: '\(id)'")
        }
        let original = task
        let oldParentId: String? = (original.parentId?.isEmpty == true) ? nil : original.parentId

        if let title {
            let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else {
                throw PiTaskError.invalidInput("Task title cannot be empty.")
            }
            task.title = trimmed
        }
        if let parentId {
            let rawNewParent = parentId?.trimmingCharacters(in: .whitespacesAndNewlines)
            let normalizedNewParent: String? = (rawNewParent?.isEmpty == true) ? nil : rawNewParent

            if normalizedNewParent != oldParentId {
                if let pid = normalizedNewParent {
                    guard pid != id else {
                        throw PiTaskError.invalidInput("Cannot set task '\(id)' as its own parent.")
                    }
                    _ = try requireTask(pid)
                    // Cycle check: walk ancestors of target parent
                    var cursor: String? = pid
                    var visited = Set<String>([id])
                    while let currentId = cursor, !currentId.isEmpty {
                        guard visited.insert(currentId).inserted else {
                            throw PiTaskError.invalidInput("Cannot move task '\(id)' under its own descendant '\(pid)'.")
                        }
                        cursor = try storedTask(currentId)?.parentId
                    }
                }

                // Preserve effective inherited project when moving an inheriting task to a parent without one.
                if projectId == nil && original.projectId.isEmpty {
                    let oldResolvedProject = try resolvingProject(original).task.projectId
                    if !oldResolvedProject.isEmpty {
                        let newInheritedProject: String
                        if let pid = normalizedNewParent {
                            newInheritedProject = try requireTask(pid).projectId
                        } else {
                            newInheritedProject = ""
                        }
                        if newInheritedProject.isEmpty {
                            task.projectId = oldResolvedProject
                        }
                    }
                }

                task.parentId = normalizedNewParent
                // Moving to a different parent invalidates any previous parent's milestone binding unless explicitly set.
                if milestoneId == nil {
                    task.milestoneId = nil
                }

                if sortOrder == nil {
                    let maxOrderRows: [SQLiteRow]
                    if let pid = normalizedNewParent {
                        maxOrderRows = try db.query(
                            "SELECT COALESCE(MAX(sort_order), -1) AS max_order FROM tasks WHERE parent_id = ?;",
                            bindings: [.text(pid)]
                        )
                    } else {
                        maxOrderRows = try db.query(
                            "SELECT COALESCE(MAX(sort_order), -1) AS max_order FROM tasks WHERE parent_id IS NULL OR parent_id = '';"
                        )
                    }
                    let maxOrder = maxOrderRows.first.map { try? $0.int("max_order") } ?? nil
                    task.sortOrder = (maxOrder ?? -1) + 1
                }
            }
        }
        if let milestoneId {
            let rawMid = milestoneId?.trimmingCharacters(in: .whitespacesAndNewlines)
            let normalizedMid: String? = (rawMid?.isEmpty == true) ? nil : rawMid
            if let mid = normalizedMid {
                guard let pid = task.parentId, !pid.isEmpty else {
                    throw PiTaskError.invalidInput("Cannot bind milestone '\(mid)' on a root task without a parent.")
                }
                let exists = try db.query(
                    "SELECT 1 FROM milestones WHERE task_id = ? AND id = ? LIMIT 1;",
                    bindings: [.text(pid), .text(mid)]
                )
                guard !exists.isEmpty else {
                    throw PiTaskError.notFound("Milestone '\(mid)' not found on parent task '\(pid)'.")
                }
            }
            task.milestoneId = normalizedMid
        }
        if let projectId {
            task.projectId = projectId
        }
        if let secondaryProjectIds {
            task.secondaryProjectIds = secondaryProjectIds
        }
        var seenSecondary: Set<String> = [task.projectId, ""]
        task.secondaryProjectIds = task.secondaryProjectIds
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { seenSecondary.insert($0).inserted }

        if let kind {
            task.kind = kind
        }
        if task.kind == .steward, let pid = task.parentId, !pid.isEmpty {
            throw PiTaskError.invalidInput("A project steward task must be a root task (cannot have a parent task).")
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

        let nowStr = ISO8601Clock.nowString(date: now)
        task.updatedAt = nowStr
        let encodedSecondary = try SessionStore.encoded(task.secondaryProjectIds, excluding: task.projectId)

        try db.execute(
            """
            UPDATE tasks
            SET title = ?, parent_id = ?, milestone_id = ?, project_id = ?, project_ids_json = ?, kind = ?, status = ?, wake_policy = ?, archive_note = ?, sort_order = ?, updated_at = ?
            WHERE id = ?;
            """,
            bindings: [
                .text(task.title),
                task.parentId.map(SQLiteValue.text) ?? .null,
                task.milestoneId.map(SQLiteValue.text) ?? .null,
                .text(task.projectId),
                .text(encodedSecondary),
                .text(task.kind.rawValue),
                .text(task.status.rawValue),
                .text(task.wakePolicy.rawValue),
                .text(task.archiveNote),
                .integer(Int64(task.sortOrder)),
                .text(nowStr),
                .text(task.id),
            ]
        )
        return (task, original)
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
        let linkedRows = try db.query(
            "SELECT id, milestone_id FROM tasks WHERE parent_id = ? AND milestone_id IS NOT NULL AND milestone_id != '' ORDER BY sort_order ASC, id ASC;",
            bindings: [.text(taskId)]
        )

        var depsByMilestone: [String: [String]] = [:]
        for row in depRows {
            depsByMilestone[try row.string("milestone_id"), default: []].append(try row.string("depends_on_id"))
        }

        var linkedByMilestone: [String: [String]] = [:]
        for row in linkedRows {
            if let mid = try row.optionalString("milestone_id"), !mid.isEmpty {
                linkedByMilestone[mid, default: []].append(try row.string("id"))
            }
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
            let blockedBy = deps.filter { !(statusById[$0]?.isSatisfied ?? false) }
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
                linkedTaskIds: linkedByMilestone[id] ?? [],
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

        try snapshots.mutate(.milestones, in: db) {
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

        guard let created = try listMilestones(taskId: taskId).first(where: { $0.id == resolvedId }) else {
            throw PiTaskError.notFound("Milestone '\(resolvedId)' not found after insert.")
        }
        return created
    }

    @discardableResult
    public func addMilestonesBatch(
        taskId: String,
        specs: [MilestoneCreateSpec],
        now: Date = Date()
    ) throws -> [MilestoneRecord] {
        _ = try requireTask(taskId)
        guard !specs.isEmpty else {
            throw PiTaskError.invalidInput("At least one milestone is required.")
        }

        let existing = try listMilestones(taskId: taskId)
        var allocatedIds = Set(existing.map(\.id))
        var nextAutoNum = 0
        for m in existing {
            if m.id.hasPrefix("M-"), let n = Int(m.id.dropFirst(2)), n > nextAutoNum {
                nextAutoNum = n
            } else if m.id.hasPrefix("M"), let n = Int(m.id.dropFirst(1)), n > nextAutoNum {
                nextAutoNum = n
            }
        }

        struct ResolvedItem {
            let id: String
            let title: String
            let status: MilestoneStatus
            let note: String
            var dependsOn: [String]
            let sortOrder: Int
        }

        // Pass 1: allocate IDs and validate titles so cross-references inside the batch work.
        var resolved: [ResolvedItem] = []
        resolved.reserveCapacity(specs.count)
        for (idx, spec) in specs.enumerated() {
            let cleanTitle = spec.title.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !cleanTitle.isEmpty else {
                throw PiTaskError.invalidInput("Milestone title cannot be empty.")
            }
            let resolvedId: String
            if let custom = spec.id?.trimmingCharacters(in: .whitespacesAndNewlines), !custom.isEmpty {
                if allocatedIds.contains(custom) {
                    throw PiTaskError.conflict("Milestone '\(custom)' already exists on task '\(taskId)'.")
                }
                resolvedId = custom
            } else {
                var candidate = ""
                repeat {
                    nextAutoNum += 1
                    candidate = "M-\(nextAutoNum)"
                } while allocatedIds.contains(candidate)
                resolvedId = candidate
            }
            allocatedIds.insert(resolvedId)
            resolved.append(ResolvedItem(
                id: resolvedId,
                title: cleanTitle,
                status: spec.status,
                note: spec.note,
                dependsOn: spec.dependsOn,
                sortOrder: existing.count + idx
            ))
        }

        // Pass 2: normalize dependencies and validate existence + DAG acyclicity.
        var adjacency: [String: [String]] = [:]
        for m in existing {
            adjacency[m.id] = m.dependsOn
        }
        for i in resolved.indices {
            let mid = resolved[i].id
            let normalizedDeps = Array(
                Set(
                    resolved[i].dependsOn
                        .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                        .filter { !$0.isEmpty }
                )
            ).sorted()
            for dep in normalizedDeps {
                if dep == mid {
                    throw PiTaskError.validationError("Milestone '\(mid)' cannot depend on itself.")
                }
                if !allocatedIds.contains(dep) {
                    throw PiTaskError.notFound("Dependency milestone '\(dep)' not found on task '\(taskId)'.")
                }
            }
            resolved[i].dependsOn = normalizedDeps
            adjacency[mid] = normalizedDeps
        }
        for item in resolved {
            for dep in item.dependsOn {
                if reaches(from: dep, target: item.id, adjacency: adjacency) {
                    throw PiTaskError.validationError("Adding dependency '\(item.id) -> \(dep)' would create a cycle.")
                }
            }
        }

        let nowStr = ISO8601Clock.nowString(date: now)
        try snapshots.mutate(.milestones, in: db) {
            // Insert all milestone rows first so forward intra-batch FK references succeed.
            for item in resolved {
                try db.execute(
                    """
                    INSERT INTO milestones (id, task_id, title, status, note, sort_order, created_at, updated_at)
                    VALUES (?, ?, ?, ?, ?, ?, ?, ?);
                    """,
                    bindings: [
                        .text(item.id),
                        .text(taskId),
                        .text(item.title),
                        .text(item.status.rawValue),
                        .text(item.note),
                        .integer(Int64(item.sortOrder)),
                        .text(nowStr),
                        .text(nowStr),
                    ]
                )
            }
            for item in resolved {
                for dep in item.dependsOn {
                    try db.execute(
                        "INSERT INTO milestone_deps (task_id, milestone_id, depends_on_id) VALUES (?, ?, ?);",
                        bindings: [.text(taskId), .text(item.id), .text(dep)]
                    )
                }
            }
        }

        let all = try listMilestones(taskId: taskId)
        let byId = Dictionary(uniqueKeysWithValues: all.map { ($0.id, $0) })
        return resolved.compactMap { byId[$0.id] }
    }

    @discardableResult
    public func updateMilestone(
        taskId: String,
        id: String,
        title: String? = nil,
        status: MilestoneStatus? = nil,
        note: String? = nil,
        dependsOn: [String]? = nil,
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

        let normalizedDeps: [String]?
        if let dependsOn {
            let idSet = Set(milestones.map(\.id))
            let cleaned = Array(
                Set(
                    dependsOn
                        .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                        .filter { !$0.isEmpty }
                )
            ).sorted()
            for dep in cleaned {
                if dep == id {
                    throw PiTaskError.validationError("Milestone '\(id)' cannot depend on itself.")
                }
                if !idSet.contains(dep) {
                    throw PiTaskError.notFound("Dependency milestone '\(dep)' not found on task '\(taskId)'.")
                }
            }
            var adj: [String: [String]] = [:]
            for m in milestones {
                adj[m.id] = (m.id == id) ? cleaned : m.dependsOn
            }
            for dep in cleaned {
                if reaches(from: dep, target: id, adjacency: adj) {
                    throw PiTaskError.validationError("Adding dependency '\(id) -> \(dep)' would create a cycle.")
                }
            }
            normalizedDeps = cleaned
        } else {
            normalizedDeps = nil
        }

        let nowStr = ISO8601Clock.nowString(date: now)
        try snapshots.mutate(.milestones, in: db) {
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
            if let normalizedDeps {
                try db.execute(
                    "DELETE FROM milestone_deps WHERE task_id = ? AND milestone_id = ?;",
                    bindings: [.text(taskId), .text(id)]
                )
                for dep in normalizedDeps {
                    try db.execute(
                        "INSERT INTO milestone_deps (task_id, milestone_id, depends_on_id) VALUES (?, ?, ?);",
                        bindings: [.text(taskId), .text(id), .text(dep)]
                    )
                }
            }
        }

        guard let updated = try listMilestones(taskId: taskId).first(where: { $0.id == id }) else {
            throw PiTaskError.notFound("Milestone '\(id)' not found after update.")
        }
        return updated
    }

    /// Deletes a milestone node (cascading its DAG dependency edges and clearing any subtask milestone links).
    public func deleteMilestone(taskId: String, id: String) throws {
        _ = try requireTask(taskId)
        let existing = try db.query(
            "SELECT 1 FROM milestones WHERE task_id = ? AND id = ? LIMIT 1;",
            bindings: [.text(taskId), .text(id)]
        )
        guard !existing.isEmpty else {
            throw PiTaskError.notFound("Milestone '\(id)' not found on task '\(taskId)'.")
        }

        var clearedSubtaskLink = false
        try db.inTransaction {
            try db.execute(
                "DELETE FROM milestone_deps WHERE task_id = ? AND (milestone_id = ? OR depends_on_id = ?);",
                bindings: [.text(taskId), .text(id), .text(id)]
            )
            try db.execute(
                "DELETE FROM milestones WHERE task_id = ? AND id = ?;",
                bindings: [.text(taskId), .text(id)]
            )
            try db.execute(
                "UPDATE tasks SET milestone_id = NULL WHERE parent_id = ? AND milestone_id = ?;",
                bindings: [.text(taskId), .text(id)]
            )
            clearedSubtaskLink = (try db.changes()) > 0
            try snapshots.markPending(.milestones, in: db)
            if clearedSubtaskLink {
                try snapshots.markPending(.tasks, in: db)
            }
        }
        try snapshots.exportMilestones(from: db)
        if clearedSubtaskLink {
            try snapshots.exportTasks(from: db)
        }
    }

    /// Lightweight reminder returned alongside checkpoint writes when milestones appear out of sync.
    public func milestoneSyncHint(taskId: String) -> String? {
        guard let milestones = try? listMilestones(taskId: taskId) else { return nil }
        let countRows = (try? db.query(
            "SELECT COUNT(*) AS cnt FROM checkpoints WHERE task_id = ?;",
            bindings: [.text(taskId)]
        )) ?? []
        let cpCount = (countRows.first.flatMap { try? $0.int("cnt") }) ?? 0

        if milestones.isEmpty && cpCount >= 2 {
            return "Task has \(cpCount) checkpoints but 0 milestones. For multi-step work, batch-define concrete deliverable stages with depends_on via pitask_add_milestone / pitask_milestone and mark the current stage active."
        }
        let unfinished = milestones.filter { !$0.status.isSatisfied }
        if !unfinished.isEmpty && !unfinished.contains(where: { $0.status == .active || $0.status == .blocked }) {
            let nextReady = unfinished.first(where: { $0.ready }) ?? unfinished[0]
            return "All \(unfinished.count) unfinished milestone(s) are pending. Mark '\(nextReady.id)' active (or done) with an outcome note via pitask_update_milestone / pitask_milestone."
        }
        return nil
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

        try snapshots.mutate(.milestones, in: db) {
            try db.execute(
                "INSERT OR IGNORE INTO milestone_deps (task_id, milestone_id, depends_on_id) VALUES (?, ?, ?);",
                bindings: [.text(taskId), .text(milestoneId), .text(dependsOnId)]
            )
        }
        guard let updated = try listMilestones(taskId: taskId).first(where: { $0.id == milestoneId }) else {
            throw PiTaskError.notFound("Milestone '\(milestoneId)' not found.")
        }
        return updated
    }

    @discardableResult
    public func removeMilestoneDependency(taskId: String, milestoneId: String, dependsOnId: String) throws -> MilestoneRecord {
        _ = try requireTask(taskId)
        try snapshots.mutate(.milestones, in: db) {
            try db.execute(
                "DELETE FROM milestone_deps WHERE task_id = ? AND milestone_id = ? AND depends_on_id = ?;",
                bindings: [.text(taskId), .text(milestoneId), .text(dependsOnId)]
            )
        }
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

        let insertedId: Int64 = try snapshots.mutate(.checkpoints, in: db) {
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
        cooldownSeconds: Int? = nil,
        now: Date = Date()
    ) throws -> InboxSendResult {
        let target = try requireTask(toTaskId)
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
            if suppressWake || (replyTo != nil && kind != .milestone && level == .ok) {
                fields["no_wake"] = .bool(true)
            }
            payload = try CanonicalJSON.encodeCompact(fields)
        }
        let nowStr = ISO8601Clock.nowString(date: now)

        // Repeat tracking: repeated alert/scheduler refs are folded and cooled down instead of
        // re-waking after every acknowledgement; level escalation still wakes immediately.
        let cooldown: Int = {
            guard !cleanRef.isEmpty, !suppressWake, replyTo == nil else { return 0 }
            if let cooldownSeconds { return max(0, cooldownSeconds) }
            let systemSender = fromTaskId.isEmpty || fromTaskId.hasPrefix("scheduler:") || fromTaskId.hasPrefix("pitask:") || fromTaskId.hasPrefix("external:")
            guard kind == .alert || systemSender else { return 0 }
            return ((try? PiTaskConfig.load(from: paths)) ?? PiTaskConfig(openers: [])).inboxRefCooldownSeconds
        }()

        struct Outcome { var id: Int64; var deduplicated: Bool; var escalated = false; var cooldownUntil: String? = nil }
        let result: Outcome = try snapshots.mutate(.inbox, in: db) {
            if !cleanRef.isEmpty {
                let existing = try db.query(
                    "SELECT * FROM inbox WHERE to_task_id = ? AND ref = ? AND from_task_id = ? AND state = 'unread' ORDER BY id DESC LIMIT 1;",
                    bindings: [.text(toTaskId), .text(cleanRef), .text(fromTaskId)]
                )
                if let row = existing.first {
                    let previous = try decodeInbox(row)
                    var mergedPayload = payload
                    var escalated = false
                    var cooldownUntil: String?
                    if cooldown > 0 {
                        var extra: [String: JSONValue] = [
                            InboxRepeatFields.repeatCount: .number(Double(previous.repeatCount + 1)),
                            InboxRepeatFields.firstSeenAt: .string(previous.firstSeenAt.isEmpty ? previous.createdAt : previous.firstSeenAt),
                        ]
                        if !previous.wakeAfter.isEmpty {
                            if Self.levelRank(level) > Self.levelRank(previous.level) {
                                escalated = true
                            } else {
                                extra[InboxRepeatFields.wakeAfter] = .string(previous.wakeAfter)
                                cooldownUntil = previous.wakeAfter
                            }
                        }
                        mergedPayload = try Self.mergePayload(payload, extra)
                    }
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
                            .text(mergedPayload),
                            .text(level.rawValue),
                            .text(actor),
                            .text(nowStr),
                            .integer(previous.id),
                        ]
                    )
                    return Outcome(id: previous.id, deduplicated: true, escalated: escalated, cooldownUntil: cooldownUntil)
                }
            }

            var insertPayload = payload
            var cooldownUntil: String?
            if cooldown > 0, let row = try db.query(
                "SELECT * FROM inbox WHERE to_task_id = ? AND ref = ? AND from_task_id = ? ORDER BY id DESC LIMIT 1;",
                bindings: [.text(toTaskId), .text(cleanRef), .text(fromTaskId)]
            ).first {
                let previous = try decodeInbox(row)
                var extra: [String: JSONValue] = [:]
                // A ref seen again within the cooldown window continues the same repeat chain.
                if let lastSeen = ISO8601Clock.parse(previous.createdAt),
                   now.timeIntervalSince(lastSeen) <= TimeInterval(cooldown) {
                    extra[InboxRepeatFields.repeatCount] = .number(Double(previous.repeatCount + 1))
                    extra[InboxRepeatFields.firstSeenAt] = .string(previous.firstSeenAt.isEmpty ? previous.createdAt : previous.firstSeenAt)
                }
                if let ackedRaw = previous.ackedAt, let acked = ISO8601Clock.parse(ackedRaw) {
                    let until = acked.addingTimeInterval(TimeInterval(cooldown))
                    if now < until, Self.levelRank(level) <= Self.levelRank(previous.level) {
                        let untilStr = ISO8601Clock.nowString(date: until)
                        extra[InboxRepeatFields.wakeAfter] = .string(untilStr)
                        cooldownUntil = untilStr
                    }
                }
                if !extra.isEmpty { insertPayload = try Self.mergePayload(payload, extra) }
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
                    .text(insertPayload),
                    .text(cleanRef),
                    .text(level.rawValue),
                    .text(actor),
                    .text(nowStr),
                ]
            )
            return Outcome(id: try db.lastInsertRowID(), deduplicated: false, cooldownUntil: cooldownUntil)
        }

        let rows = try db.query("SELECT * FROM inbox WHERE id = ?;", bindings: [.integer(result.id)])
        guard let first = rows.first else {
            throw PiTaskError.notFound("Inbox message #\(result.id) not found.")
        }
        return InboxSendResult(
            message: try decodeInbox(first),
            deduplicated: result.deduplicated,
            escalated: result.escalated,
            cooldownUntil: result.cooldownUntil,
            targetInactive: target.status == .archived || target.status == .done
        )
    }

    static func levelRank(_ level: CheckpointLevel) -> Int {
        switch level {
        case .ok: return 0
        case .warn: return 1
        case .error: return 2
        }
    }

    private static func mergePayload(_ payload: String, _ extra: [String: JSONValue]) throws -> String {
        var fields = (try? JSONDecoder().decode([String: JSONValue].self, from: Data(payload.utf8))) ?? [:]
        for key in [InboxRepeatFields.repeatCount, InboxRepeatFields.firstSeenAt, InboxRepeatFields.wakeAfter] {
            fields[key] = nil
        }
        for (key, value) in extra { fields[key] = value }
        return try CanonicalJSON.encodeCompact(fields)
    }

    /// Clears an expired cooldown so the repeat can wake normally; returns the refreshed unread message.
    public func releaseDeferredWake(id: Int64) throws -> InboxMessage? {
        try snapshots.mutate(.inbox, in: db) {
            let rows = try db.query("SELECT * FROM inbox WHERE id = ? AND state = 'unread';", bindings: [.integer(id)])
            guard let row = rows.first else { return nil }
            let message = try decodeInbox(row)
            guard !message.wakeAfter.isEmpty else { return nil }
            let fields = (try? JSONDecoder().decode([String: JSONValue].self, from: Data(message.payloadJson.utf8))) ?? [:]
            let kept = fields.filter { $0.key != InboxRepeatFields.wakeAfter }
            try db.execute(
                "UPDATE inbox SET payload_json = ? WHERE id = ?;",
                bindings: [.text(try CanonicalJSON.encodeCompact(kept)), .integer(id)]
            )
            guard let refreshed = try db.query("SELECT * FROM inbox WHERE id = ?;", bindings: [.integer(id)]).first else { return nil }
            return try decodeInbox(refreshed)
        }
    }

    /// Unread messages whose cooldown has expired and may now wake their task.
    public func dueDeferredInboxIds(now: Date = Date()) throws -> [Int64] {
        let nowStr = ISO8601Clock.nowString(date: now)
        return try db.query(
            """
            SELECT id FROM inbox
            WHERE state = 'unread' AND json_valid(payload_json)
              AND COALESCE(json_extract(payload_json, '$.wake_after'), '') != ''
              AND json_extract(payload_json, '$.wake_after') <= ?
            ORDER BY id ASC;
            """,
            bindings: [.text(nowStr)]
        ).map { try $0.int64("id") }
    }

    @discardableResult
    public func ackInbox(id: Int64, now: Date = Date()) throws -> InboxMessage {
        let nowStr = ISO8601Clock.nowString(date: now)
        try snapshots.mutate(.inbox, in: db) {
            try db.execute(
                "UPDATE inbox SET state = 'acked', acked_at = ? WHERE id = ?;",
                bindings: [.text(nowStr), .integer(id)]
            )
            guard try db.changes() > 0 else {
                throw PiTaskError.notFound("Inbox message #\(id) not found.")
            }
        }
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

        try snapshots.mutate(.inbox, in: db) {
            var bindings: [SQLiteValue] = [.text(nowStr)]
            bindings.append(contentsOf: idBindings)
            try db.execute(
                "UPDATE inbox SET state = 'acked', acked_at = ? WHERE id IN (\(placeholders));",
                bindings: bindings
            )
            guard try db.changes() > 0 else {
                let idList = uniqueIds.map { "#\($0)" }.joined(separator: ", ")
                throw PiTaskError.notFound("No matching inbox messages found for \(idList).")
            }
        }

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

    private func resolveOrGenerateTaskId(customId: String?) throws -> String {
        if let customId, !customId.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            let clean = customId.trimmingCharacters(in: .whitespacesAndNewlines)
            try TaskScaffolder.validateID(clean)
            if try taskOrSessionIdExists(clean) {
                throw PiTaskError.conflict("Task ID '\(clean)' already exists.")
            }
            if let num = Self.parsePlainSequentialTaskNumber(clean) {
                try advanceTaskSequence(toAtLeast: num)
            }
            return clean
        }

        let storedSeq = try db.query("SELECT last_value FROM id_sequences WHERE name = 'task';").first?.int64("last_value") ?? 0
        let rows = try db.query("SELECT id FROM tasks;")
        let totalCount = Int64(rows.count)
        var maxNumeric: Int64 = 0
        for row in rows {
            let existingId = try row.string("id")
            if let num = Self.parsePlainSequentialTaskNumber(existingId), num > maxNumeric {
                maxNumeric = num
            }
        }

        var nextNum = max(storedSeq, totalCount, maxNumeric) + 1
        while try taskOrSessionIdExists("T-\(nextNum)") {
            nextNum += 1
        }
        try advanceTaskSequence(toAtLeast: nextNum)
        return "T-\(nextNum)"
    }

    private func advanceTaskSequence(toAtLeast value: Int64) throws {
        try db.execute(
            """
            INSERT INTO id_sequences (name, last_value) VALUES ('task', ?)
            ON CONFLICT(name) DO UPDATE SET last_value = MAX(id_sequences.last_value, excluded.last_value);
            """,
            bindings: [.integer(value)]
        )
    }

    private func taskOrSessionIdExists(_ id: String) throws -> Bool {
        if try !db.query("SELECT 1 FROM tasks WHERE id = ? LIMIT 1;", bindings: [.text(id)]).isEmpty {
            return true
        }
        if try !db.query("SELECT 1 FROM temporary_sessions WHERE id = ? LIMIT 1;", bindings: [.text(id)]).isEmpty {
            return true
        }
        if try !db.query("SELECT 1 FROM session_cleanup WHERE id = ? LIMIT 1;", bindings: [.text(id)]).isEmpty {
            return true
        }
        return false
    }

    static func parsePlainSequentialTaskNumber(_ id: String) -> Int64? {
        guard id.hasPrefix("T-") else { return nil }
        let digits = id.dropFirst(2)
        guard !digits.isEmpty, digits.allSatisfy({ $0 >= "0" && $0 <= "9" }) else { return nil }
        guard let value = Int64(digits), value > 0, value < 10_000_000 else { return nil }
        return value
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
        let primaryProjectId = try row.string("project_id")
        let secondaryIds: [String] = {
            guard let raw = try? row.string("project_ids_json"), !raw.isEmpty, raw != "[]" else { return [] }
            let parsed = (try? CanonicalJSON.decodeData([String].self, from: Data(raw.utf8))) ?? []
            var seen: Set<String> = [primaryProjectId, ""]
            return parsed.filter { seen.insert($0).inserted }
        }()
        let rawKind = (try? row.string("kind")) ?? TaskKind.standard.rawValue
        return TaskRecord(
            launch: try TaskLaunchOptions.decode(row),
            id: try row.string("id"),
            parentId: try row.optionalString("parent_id"),
            milestoneId: try? row.optionalString("milestone_id"),
            projectId: primaryProjectId,
            secondaryProjectIds: secondaryIds,
            kind: TaskKind(rawValue: rawKind) ?? .standard,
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

    func decodeCheckpoint(_ row: SQLiteRow) throws -> CheckpointRecord {
        let metaJson = try row.string("meta_json")
        var pct: Int?
        if let data = metaJson.data(using: .utf8),
           let dict = try? JSONDecoder().decode([String: JSONValue].self, from: data),
           case let .number(n) = dict["pct"]
        {
            pct = Int(exactly: n)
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
