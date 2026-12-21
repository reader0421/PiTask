import Foundation
import PiTaskCore
import PiTaskDesignSystem

extension PiTaskAppState {
    // MARK: - Live Log Streams

    @discardableResult
    public func createLogStream(taskId: String, title: String, command: String = "") -> LogStreamRecord? {
        do {
            let rec = try env.logs.create(taskId: taskId, title: title, command: command)
            reloadAll()
            return rec
        } catch {
            errorBanner = error.localizedDescription
            return nil
        }
    }

    public func updateLogStreamStatus(id: String, status: LogStreamStatus) {
        do {
            _ = try env.logs.update(id: id, status: status)
            reloadAll()
        } catch {
            errorBanner = error.localizedDescription
        }
    }

    public func deleteLogStream(id: String) {
        do {
            try env.logs.delete(id: id, removeFile: true)
            reloadAll()
        } catch {
            errorBanner = error.localizedDescription
        }
    }

    public func addCheckpoint(taskId: String, summary: String, level: CheckpointLevel = .ok, pct: Int?) {
        do {
            _ = try env.tasks.addCheckpoint(taskId: taskId, summary: summary, level: level, pct: pct, actor: "user")
            reloadAll()
        } catch {
            errorBanner = error.localizedDescription
        }
    }

    public func addTodo(
        taskId: String?,
        title: String,
        projectId: String? = nil,
        dueAt: String = "",
        sourceTaskId: String? = nil
    ) {
        do {
            let resolvedProjectId = projectId ?? (taskId != nil ? (activeBrief?.task.projectId ?? "") : "")
            _ = try env.todos.add(
                title: title,
                taskId: (taskId?.isEmpty == true) ? nil : taskId,
                sourceTaskId: (sourceTaskId?.isEmpty == true) ? nil : sourceTaskId,
                projectId: resolvedProjectId,
                dueAt: dueAt,
                actor: "user"
            )
            reloadAll()
        } catch {
            errorBanner = error.localizedDescription
        }
    }

    public func completeTodo(id: String) {
        updateTodoStatus(id: id, status: .done)
    }

    public func updateTodoStatus(id: String, status: TodoStatus) {
        do {
            _ = try env.todos.updateStatus(id: id, status: status)
            reloadAll()
        } catch {
            errorBanner = error.localizedDescription
        }
    }

    @discardableResult
    public func updateTodo(
        id: String,
        title: String,
        note: String? = nil,
        dueAt: String? = nil,
        taskId: String?? = nil,
        projectId: String? = nil
    ) -> Bool {
        do {
            _ = try env.todos.update(
                id: id,
                title: title,
                note: note,
                dueAt: dueAt,
                taskId: taskId,
                projectId: projectId
            )
            reloadAll()
            return true
        } catch {
            errorBanner = error.localizedDescription
            return false
        }
    }

    public func detachTodoToProject(id: String) {
        do {
            _ = try env.todos.update(id: id, taskId: .some(nil))
            reloadAll()
        } catch {
            errorBanner = error.localizedDescription
        }
    }

    public func detachTodosToProject(ids: [String]) {
        guard !ids.isEmpty else { return }
        do {
            for id in ids {
                _ = try env.todos.update(id: id, taskId: .some(nil))
            }
            reloadAll()
        } catch {
            errorBanner = error.localizedDescription
        }
    }

    public func moveTodoToTask(id: String, targetTaskId: String) {
        do {
            _ = try env.todos.update(id: id, taskId: .some(targetTaskId))
            reloadAll()
        } catch {
            errorBanner = error.localizedDescription
        }
    }

    public func triageTaskTodos(
        fromTaskId: String,
        action: TodoTriageAction,
        targetTaskId: String? = nil,
        targetProjectId: String? = nil,
        thenSetStatus: TaskStatus? = nil
    ) {
        do {
            _ = try env.todos.triageTaskTodos(
                fromTaskId: fromTaskId,
                action: action,
                targetTaskId: targetTaskId,
                targetProjectId: targetProjectId
            )
            if let thenSetStatus {
                _ = try env.tasks.updateTask(fromTaskId, status: thenSetStatus)
            }
            pendingTaskCloseTriage = nil
            reloadAll()
        } catch {
            errorBanner = error.localizedDescription
        }
    }

    @discardableResult
    public func promoteTodoToTask(todoId: String, closeOriginalTodo: Bool = true) -> String? {
        guard let todo = allTodos.first(where: { $0.id == todoId }) ?? (try? env.todos.list()).flatMap({ $0.first(where: { $0.id == todoId }) }) else {
            errorBanner = L10n.t("未找到该待办事项", "Todo item not found")
            return nil
        }
        guard let newTaskId = createTask(
            title: todo.title,
            parentId: nil,
            projectId: todo.projectId,
            status: .active,
            goal: todo.note
        ) else {
            return nil
        }
        if closeOriginalTodo {
            let suffix = L10n.t("已转为任务 \(newTaskId)", "Promoted to task \(newTaskId)")
            let updatedNote = todo.note.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                ? suffix
                : "\(todo.note)\n\(suffix)"
            do {
                _ = try env.todos.updateStatus(id: todo.id, status: .done, note: updatedNote)
                reloadAll()
            } catch {
                errorBanner = error.localizedDescription
            }
        }
        return newTaskId
    }

    @discardableResult
    public func upsertListItem(listId: Int64, recordId: Int64? = nil, data: [String: JSONValue]) -> Bool {
        do {
            _ = try env.lists.upsertItem(listId: listId, recordId: recordId, data: data, actor: "user")
            reloadAll()
            return true
        } catch {
            errorBanner = error.localizedDescription
            return false
        }
    }

    @discardableResult
    public func archiveListItem(listId: Int64, recordId: Int64) -> Bool {
        do {
            try env.lists.archiveItem(listId: listId, recordId: recordId, actor: "user")
            reloadAll()
            return true
        } catch {
            errorBanner = error.localizedDescription
            return false
        }
    }

    public func archiveList(listId: Int64) {
        do {
            _ = try env.lists.archiveList(listId: listId, actor: "user")
            reloadAll()
        } catch {
            errorBanner = error.localizedDescription
        }
    }

    // MARK: - Subscription Channel Actions

    @discardableResult
    public func createSubscription(
        taskId: String,
        title: String,
        mode: SubscriptionMode = .oneshot,
        ttlSeconds: Int = 7200,
        onTimeout: SubscriptionTimeoutBehavior = .notify,
        resumeHint: String = "",
        matchRef: String = "",
        maxDeliveries: Int = 30
    ) -> TaskSubscriptionRecord? {
        do {
            let rec = try env.subscriptions.create(
                taskId: taskId,
                title: title,
                mode: mode,
                ttlSeconds: ttlSeconds,
                onTimeout: onTimeout,
                resumeHint: resumeHint,
                matchRef: matchRef,
                maxDeliveries: maxDeliveries
            )
            reloadAll()
            return rec
        } catch {
            errorBanner = error.localizedDescription
            return nil
        }
    }

    public func emitSubscription(
        id: String,
        summary: String,
        level: CheckpointLevel = .ok,
        payloadJson: String = "",
        closeChannel: Bool = false,
        actor: String = "user"
    ) {
        do {
            let result = try env.subscriptions.emit(
                subscriptionId: id,
                summary: summary,
                level: level,
                payloadJson: payloadJson,
                closeChannel: closeChannel,
                actor: actor
            )
            reloadAll()
            Task {
                _ = await self.wakeCoordinator.handleSubscriptionDelivery(result)
            }
        } catch {
            errorBanner = error.localizedDescription
        }
    }

    public func cancelSubscription(id: String) {
        do {
            _ = try env.subscriptions.cancel(id: id)
            reloadAll()
        } catch {
            errorBanner = error.localizedDescription
        }
    }

    public func loadSubscriptionDeliveries(subscriptionId: String, limit: Int = 50) -> [SubscriptionDeliveryRecord] {
        (try? env.subscriptions.listDeliveries(subscriptionId: subscriptionId, limit: limit)) ?? []
    }

    public func cleanExpiredLogStreams() {
        let reconciled = (try? env.logs.reconcileExitedProcesses()) ?? 0
        let purged = (try? env.logs.purgeExpired(olderThanDays: logRetentionDays)) ?? 0
        if reconciled > 0 || purged > 0 {
            reloadAll()
        }
    }

    public func purgeFinishedLogStreams(taskId: String? = nil) {
        do {
            _ = try env.logs.reconcileExitedProcesses()
            let removed = try env.logs.purgeFinished(taskId: taskId)
            if removed > 0 {
                reloadAll()
            }
        } catch {
            errorBanner = error.localizedDescription
        }
    }
}
