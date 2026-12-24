import Foundation

/// Pure deterministic assembler for `TaskBrief`, used by CLI (`pitask task brief --json`),
/// `pitask-bridge.ts` startup context injection, and Flush-then-Relay re-anchoring.
public final class TaskBriefBuilder: Sendable {
    public let paths: PiTaskPaths
    public let projectStore: ProjectStore
    public let taskStore: TaskStore
    public let todoStore: TodoStore
    public let listStore: ListStore
    public let secretStore: EphemeralConfigStore

    public init(
        paths: PiTaskPaths,
        projectStore: ProjectStore,
        taskStore: TaskStore,
        todoStore: TodoStore,
        listStore: ListStore,
        secretStore: EphemeralConfigStore
    ) {
        self.paths = paths
        self.projectStore = projectStore
        self.taskStore = taskStore
        self.todoStore = todoStore
        self.listStore = listStore
        self.secretStore = secretStore
    }

    public func build(taskId: String, now: Date = Date()) throws -> TaskBrief {
        let task = try taskStore.requireTask(taskId)
        let taskDirURL = paths.resolveRelativeDataPath(task.path)
        let readmeExcerpt = readReadmeExcerpt(in: taskDirURL)

        // 2. Project & repositories topology (primary + secondary managed projects)
        var projectRef: TaskBriefProjectRef?
        if !task.projectId.isEmpty, let project = try projectStore.find(task.projectId) {
            projectRef = TaskBriefProjectRef(
                id: project.id,
                slug: project.slug,
                name: project.name,
                description: project.description,
                repositories: project.repositories.map {
                    TaskBriefRepoRef(id: $0.id, slug: $0.slug, name: $0.name, path: $0.path)
                }
            )
        }
        var secondaryProjectRefs: [TaskBriefProjectRef] = []
        for secId in task.secondaryProjectIds where !secId.isEmpty && secId != task.projectId {
            if let secProj = try projectStore.find(secId) {
                secondaryProjectRefs.append(
                    TaskBriefProjectRef(
                        id: secProj.id,
                        slug: secProj.slug,
                        name: secProj.name,
                        description: secProj.description,
                        repositories: secProj.repositories.map {
                            TaskBriefRepoRef(id: $0.id, slug: $0.slug, name: $0.name, path: $0.path)
                        }
                    )
                )
            }
        }

        // 3. Parent & direct children
        var parentRef: TaskBriefRelationRef?
        if let parentId = task.parentId, let parent = try taskStore.getTask(parentId) {
            parentRef = TaskBriefRelationRef(id: parent.id, title: parent.title, status: parent.status)
        }
        let childTasks = try taskStore.listTasks(parentId: .some(task.id))
        let childRefs = childTasks.map { TaskBriefRelationRef(id: $0.id, title: $0.title, status: $0.status) }

        // 4. Milestones DAG
        let milestones = try taskStore.listMilestones(taskId: task.id)

        // 5. Recent 5 Checkpoints & all unread Inbox messages
        let recentCheckpoints = try taskStore.listCheckpoints(taskId: task.id, limit: 5)
        let unreadInbox = try taskStore.listInbox(taskId: task.id, state: .unread)

        // 6. Active structured lists & open todos
        let lists = try listStore.listForTask(task.id, includeArchived: false)
        let counts = lists.isEmpty ? [:] : try listStore.activeCounts(taskId: task.id)
        let listSummaries = lists.map { list -> TaskBriefListSummary in
            return TaskBriefListSummary(
                id: list.id,
                key: list.key,
                title: list.title,
                fields: list.fields,
                activeRecordCount: counts[list.id, default: 0]
            )
        }
        let openTodos = try todoStore.list(taskId: task.id, status: .open)

        // 7. Available secret summaries (ZERO plaintext values)
        let availableSecrets = try secretStore.listVisibleForTask(
            taskId: task.id,
            projectId: task.projectId.isEmpty ? nil : task.projectId,
            secondaryProjectIds: task.secondaryProjectIds,
            now: now
        ).map { $0.aiSafeSummary(asOf: now) }

        // 8. Active segment & previous handoff note / structured handoff (if segment_index > 1)
        let segRows = try taskStore.db.query(
            """
            SELECT segment_index, handoff_note, handoff_json, handoff_source, is_active
            FROM task_stream_segments
            WHERE task_id = ?
            ORDER BY segment_index DESC
            LIMIT 2;
            """,
            bindings: [.text(task.id)]
        )
        var activeSegmentIndex = 1
        var lastHandoffNote: String?
        var lastHandoff: StructuredHandoff?
        var lastHandoffSource: String?
        if let latest = segRows.first {
            activeSegmentIndex = try latest.int("segment_index")
            if activeSegmentIndex > 1, segRows.count >= 2 {
                let prev = segRows[1]
                let prevNote = try prev.string("handoff_note").trimmingCharacters(in: .whitespacesAndNewlines)
                if !prevNote.isEmpty {
                    lastHandoffNote = prevNote
                }
                let prevJson = ((try? prev.string("handoff_json")) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                if !prevJson.isEmpty, let data = prevJson.data(using: .utf8) {
                    lastHandoff = try? JSONDecoder().decode(StructuredHandoff.self, from: data)
                }
                let prevSource = ((try? prev.string("handoff_source")) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                if !prevSource.isEmpty {
                    lastHandoffSource = prevSource
                }
            }
        }

        return TaskBrief(
            task: task,
            taskDir: taskDirURL.path,
            readmeExcerpt: readmeExcerpt,
            project: projectRef,
            secondaryProjects: secondaryProjectRefs,
            parent: parentRef,
            children: childRefs,
            milestones: milestones,
            recentCheckpoints: recentCheckpoints,
            unreadInbox: unreadInbox,
            activeLists: listSummaries,
            openTodos: openTodos,
            availableSecrets: availableSecrets,
            activeSegmentIndex: activeSegmentIndex,
            lastHandoffNote: lastHandoffNote,
            lastHandoff: lastHandoff,
            lastHandoffSource: lastHandoffSource
        )
    }

    private func readReadmeExcerpt(in taskDir: URL, maxChars: Int = 2000) -> String {
        let readmeURL = taskDir.appendingPathComponent("README.md", isDirectory: false)
        guard let content = try? String(contentsOf: readmeURL, encoding: .utf8) else {
            return ""
        }
        let trimmed = content.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.count <= maxChars {
            return trimmed
        }
        return String(trimmed.prefix(maxChars)) + "\n...(truncated)"
    }
}
