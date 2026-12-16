import Foundation
import PiTaskCore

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

    public func addTodo(taskId: String?, title: String, projectId: String? = nil, dueAt: String = "") {
        do {
            let resolvedProjectId = projectId ?? (taskId != nil ? (activeBrief?.task.projectId ?? "") : "")
            _ = try env.todos.add(
                title: title,
                taskId: (taskId?.isEmpty == true) ? nil : taskId,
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
    public func updateTodo(id: String, title: String, note: String? = nil, dueAt: String? = nil) -> Bool {
        do {
            _ = try env.todos.update(id: id, title: title, note: note, dueAt: dueAt)
            reloadAll()
            return true
        } catch {
            errorBanner = error.localizedDescription
            return false
        }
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
