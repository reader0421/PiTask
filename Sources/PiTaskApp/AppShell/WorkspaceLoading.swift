import Foundation
import PiTaskCore

extension PiTaskAppState {
    // MARK: - Reloading

    public func reloadAll() {
        let startTime = CFAbsoluteTimeGetCurrent()
        do {
            var loadedConfig = (try? PiTaskConfig.load(from: env.paths)) ?? PiTaskConfig()
            let hasLegacyOrMissingBuiltIn = loadedConfig.openers.contains { item in
                (item.id == "vscode" && item.command == "code")
                    || (item.id == "cursor" && item.command == "cursor")
                    || (item.id == "zed" && item.command == "zed")
                    || !item.isAvailableOnCurrentMac()
            }
            if hasLegacyOrMissingBuiltIn {
                loadedConfig.reconcileInstalledOpeners()
                try? loadedConfig.save(to: env.paths)
            }
            config = loadedConfig
            projects = try env.projects.list(includeArchived: true)
            temporarySessions = try env.sessions.list()
            let projectIdFilter: String?
            switch projectFilter {
            case .all: projectIdFilter = nil
            case .none: projectIdFilter = ""
            case let .project(pid): projectIdFilter = pid
            }
            let includeArchived = (statusFilter == .archived)
            let navigation = try env.tasks.navigation(projectId: projectIdFilter)
            let fullTree = navigation.tree(includeArchived: true)
            allTaskTree = fullTree
            allTasks = navigation.tasks
            taskDirectory = navigation.directory
            allInboxItems = (try? env.tasks.listAllInbox(limit: 500)) ?? []
            allLogStreams = (try? env.logs.list(includeArchived: true)) ?? []
            allSubscriptions = (try? env.subscriptions.list(limit: 500)) ?? []
            allTodos = (try? env.todos.list()) ?? []
            allLists = (try? env.lists.listAll(includeArchived: true)) ?? []
            listRefreshGeneration &+= 1
            syncPersistedNeedsReview()
            let rawTree = includeArchived ? fullTree : navigation.tree(includeArchived: false)
            taskTree = filterTree(rawTree, by: statusFilter)
            allSecretSlots = try env.secrets.list()
            lastRefreshedAt = ISO8601Clock.nowString()

            if selectedTaskId == nil, let first = taskTree.first ?? allTaskTree.first {
                selectedTaskId = first.task.id
            } else {
                reloadSelectedTaskContext()
            }
            let elapsedMs = (CFAbsoluteTimeGetCurrent() - startTime) * 1000.0
            if elapsedMs >= 50.0 {
                recordStreamDiag("reload_all_slow", taskId: selectedTaskId, fields: [
                    "duration_ms": .number((elapsedMs * 10).rounded() / 10),
                    "tasks_count": .number(Double(allTasks.count)),
                    "has_brief": .bool(activeBrief != nil),
                    "timeline_count": .number(Double(selectedTaskId.flatMap { timelineByTask[$0]?.count } ?? 0)),
                ])
            }
            if let tid = selectedTaskId, activeBrief == nil {
                recordStreamDiag("brief_missing_after_reload", taskId: tid, fields: [
                    "timeline_count": .number(Double(timelineByTask[tid]?.count ?? 0)),
                ])
            }
        } catch {
            errorBanner = error.localizedDescription
        }
    }

    public func loadTaskBrief(taskId: String) -> TaskBrief? {
        if activeBrief?.task.id == taskId {
            return activeBrief
        }
        return try? env.workspaceBrief(taskId)
    }

    func loadTimelineIfNeeded(_ taskId: String) {
        let store = runtime.segmentStore
        do {
            guard let load = try timelineByTask.beginLoading(taskId, snapshot: {
                try store.timelineSnapshot(taskId: taskId)
            }) else { return }
            let loadStart = CFAbsoluteTimeGetCurrent()
            recordStreamDiag("timeline_load_begin", taskId: taskId, fields: [
                "is_empty_on_disk": .bool(load.snapshot.isEmptyOnDisk),
            ])
            if load.snapshot.isEmptyOnDisk {
                _ = timelineByTask.finishLoading(load, history: [])
                timelineLoads[taskId] = nil
                recordStreamDiag("timeline_load_finish", taskId: taskId, fields: [
                    "history_count": .number(0),
                    "merged_count": .number(Double(timelineByTask[taskId]?.count ?? 0)),
                    "duration_ms": .number(0),
                    "failed": .bool(false),
                ])
                return
            }
            let read = Task.detached(priority: .userInitiated) {
                try store.loadSplicedTimeline(snapshot: load.snapshot)
            }
            timelineLoads[taskId] = Task { [weak self] in
                let result = await withTaskCancellationHandler {
                    await read.result
                } onCancel: {
                    read.cancel()
                }
                let history = try? result.get()
                guard let self, !Task.isCancelled,
                      self.timelineByTask.finishLoading(load, history: history) else { return }
                self.timelineLoads[taskId] = nil
                let loadMs = (CFAbsoluteTimeGetCurrent() - loadStart) * 1000.0
                self.recordStreamDiag("timeline_load_finish", taskId: taskId, fields: [
                    "history_count": .number(Double(history?.count ?? 0)),
                    "merged_count": .number(Double(self.timelineByTask[taskId]?.count ?? 0)),
                    "duration_ms": .number((loadMs * 10).rounded() / 10),
                    "failed": .bool(history == nil),
                ])
                if case .failure(let error) = result { self.errorBanner = error.localizedDescription }
            }
        } catch {
            errorBanner = error.localizedDescription
        }
    }

    func evictTimeline(_ id: String) {
        let prevCount = timelineByTask[id]?.count ?? 0
        timelineLoads.removeValue(forKey: id)?.cancel()
        timelineByTask.evict(id)
        recordStreamDiag("timeline_evict", taskId: id, fields: [
            "prev_count": .number(Double(prevCount)),
            "is_selected": .bool(selectedTaskId == id),
        ])
    }

    func streamSegmentIndex(for taskId: String) -> Int {
        if let activeBrief, activeBrief.task.id == taskId { return activeBrief.activeSegmentIndex }
        return (try? runtime.segmentStore.activeSegment(taskId: taskId)?.segmentIndex) ?? 1
    }

    public func reloadSelectedTaskContext() {
        referencedProjectIds = []
        guard let taskId = selectedTaskId else {
            activeBrief = nil
            activeTaskCheckpoints = []
            return
        }
        do {
            let brief = try env.workspaceBrief(taskId)
            activeBrief = brief
            let extra = try env.sessions.projectIds(for: taskId)
            referencedProjectIds = (brief.task.projectId.isEmpty ? [] : [brief.task.projectId]) + extra.filter { $0 != brief.task.projectId }
            activeTaskCheckpoints = isTemporarySession(taskId) ? [] : (try? env.tasks.listCheckpoints(taskId: taskId, limit: 500)) ?? brief.recentCheckpoints
            loadTimelineIfNeeded(taskId)
        } catch {
            if activeBrief?.task.id != taskId { activeBrief = nil }
            errorBanner = error.localizedDescription
        }
    }

    private func syncPersistedNeedsReview() {
        for task in allTasks {
            if task.status == .done || task.status == .archived {
                if taskAttentionByTask[task.id] == .completed || taskAttentionByTask[task.id] == .errored {
                    taskAttentionByTask.removeValue(forKey: task.id)
                }
            } else if task.needsReview && taskAttentionByTask[task.id] == nil {
                taskAttentionByTask[task.id] = .completed
            }
        }
        for session in temporarySessions {
            if session.needsReview && taskAttentionByTask[session.id] == nil {
                taskAttentionByTask[session.id] = .completed
            }
        }
    }

    func filterTree(_ nodes: [TaskTreeNode], by filter: TaskStatusFilter) -> [TaskTreeNode] {
        nodes.compactMap { node in
            let matches: Bool
            switch filter {
            case .activeAndTodo: matches = (node.task.status == .active || node.task.status == .todo)
            case .needsReview:
                matches = (node.task.status == .active || node.task.status == .todo)
                    && (needsReview(for: node.task.id)
                        || taskAttentionByTask[node.task.id] == .needsInput
                        || taskAttentionByTask[node.task.id] == .secretRequested)
            case .done: matches = (node.task.status == .done)
            case .archived: matches = (node.task.status == .archived)
            }
            let filteredKids = filterTree(node.children, by: filter)
            if matches || !filteredKids.isEmpty {
                var copy = node
                copy.children = filteredKids
                return copy
            }
            return nil
        }
    }
}
