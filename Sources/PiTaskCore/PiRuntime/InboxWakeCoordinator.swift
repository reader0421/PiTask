import Foundation

public enum WakeOverride: String, Codable, Sendable, CaseIterable {
    case inherit
    case manual
    case always
}

/// Evaluates Inbox arrivals against `wake_policy` (`manual` / `on_attention` / `always`),
/// coalesces bursts via debounce (`wake_debounce_ms`), enforces hourly circuit breaker
/// (`max_auto_wakes_per_hour`), and routes wakes to `prompt` (idle) or `follow_up` (running).
public actor InboxWakeCoordinator {
    public let env: PiTaskEnvironment
    public let runtime: PiRuntimeManager

    private let debounceOverrideMs: Int?
    private let maxAutoWakesOverride: Int?

    private var pendingDebounceTasks: [String: Task<Void, Never>] = [:]
    private var pendingTriggerSources: [String: [String]] = [:]

    public init(
        env: PiTaskEnvironment,
        runtime: PiRuntimeManager,
        debounceOverrideMs: Int? = nil,
        maxAutoWakesOverride: Int? = nil
    ) {
        self.env = env
        self.runtime = runtime
        self.debounceOverrideMs = debounceOverrideMs
        self.maxAutoWakesOverride = maxAutoWakesOverride
    }

    /// Evaluates a newly written `InboxSendResult` and schedules an auto-wake if policy permits.
    /// Returns `true` if a wake was scheduled, `false` if suppressed (deduplicated or policy = manual/filtered).
    @discardableResult
    public func handleInboxArrival(
        _ result: InboxSendResult,
        wakeOverride: WakeOverride = .inherit
    ) async throws -> Bool {
        // 1. Idempotent dedup: do NOT re-wake for deduplicated unread inbox updates
        guard !result.deduplicated else {
            return false
        }

        let targetTask = try env.tasks.requireTask(result.message.toTaskId)
        guard shouldWake(task: targetTask, message: result.message, override: wakeOverride) else {
            return false
        }

        let taskId = targetTask.id
        pendingTriggerSources[taskId, default: []].append("inbox:\(result.message.id)")

        let config = (try? PiTaskConfig.load(from: env.paths)) ?? PiTaskConfig()
        let debounceMs = max(0, debounceOverrideMs ?? config.wakeDebounceMs)

        // Reset debounce timer to coalesce bursts of child/scheduler reports
        pendingDebounceTasks[taskId]?.cancel()
        pendingDebounceTasks[taskId] = Task { [weak self] in
            if debounceMs > 0 {
                try? await Task.sleep(nanoseconds: UInt64(debounceMs) * 1_000_000)
            }
            guard !Task.isCancelled else { return }
            await self?.flushWake(for: taskId)
        }
        return true
    }

    public func cancelAll() {
        for (_, task) in pendingDebounceTasks {
            task.cancel()
        }
        pendingDebounceTasks.removeAll()
        pendingTriggerSources.removeAll()
    }

    private func shouldWake(task: TaskRecord, message: InboxMessage, override: WakeOverride) -> Bool {
        switch override {
        case .manual:
            return false
        case .always:
            return true
        case .inherit:
            switch task.wakePolicy {
            case .manual:
                return false
            case .always:
                return true
            case .onAttention:
                return message.level == .warn || message.level == .error || message.kind == .milestone
            }
        }
    }

    private func flushWake(for taskId: String) async {
        pendingDebounceTasks.removeValue(forKey: taskId)
        let sources = pendingTriggerSources.removeValue(forKey: taskId) ?? []
        let triggerSource = sources.joined(separator: ",")

        let config = (try? PiTaskConfig.load(from: env.paths)) ?? PiTaskConfig()
        let limit = max(1, maxAutoWakesOverride ?? config.maxAutoWakesPerHour)

        // Circuit breaker: count wake events in the past hour
        let oneHourAgo = ISO8601Clock.nowString(date: Date().addingTimeInterval(-3600))
        let countLastHour: Int
        do {
            let rows = try env.db.query(
                "SELECT COUNT(*) AS cnt FROM task_wake_events WHERE task_id = ? AND occurred_at >= ?;",
                bindings: [.text(taskId), .text(oneHourAgo)]
            )
            countLastHour = try rows.first?.int("cnt") ?? 0
        } catch {
            return
        }

        if countLastHour >= limit {
            await runtime.emit(.wakeCircuitBreakerTripped(
                taskId: taskId,
                countLastHour: countLastHour,
                limit: limit
            ))
            return
        }

        // Gather all currently unread inbox messages
        guard let unread = try? env.tasks.listInbox(taskId: taskId, state: .unread), !unread.isEmpty else {
            return
        }

        // Record wake event for circuit breaker accounting
        let nowStr = ISO8601Clock.nowString()
        _ = try? env.db.execute(
            "INSERT INTO task_wake_events (task_id, trigger_source, occurred_at) VALUES (?, ?, ?);",
            bindings: [.text(taskId), .text(triggerSource), .text(nowStr)]
        )

        let wakeMessage = formatWakeMessage(unread: unread)
        let currentStatus = await runtime.status(for: taskId)

        do {
            if currentStatus == .running {
                _ = try await runtime.followUp(taskId: taskId, message: wakeMessage)
                await runtime.emit(.wakeDispatched(taskId: taskId, mode: "follow_up", unreadCount: unread.count))
            } else {
                _ = try await runtime.prompt(taskId: taskId, message: wakeMessage)
                await runtime.emit(.wakeDispatched(taskId: taskId, mode: "prompt", unreadCount: unread.count))
            }
        } catch {
            // Best-effort wake; errors are already surfaced via PiRuntime events
        }
    }

    private func formatWakeMessage(unread: [InboxMessage]) -> String {
        let header: String
        if unread.count > 1 {
            header = "[PiTask Inbox Auto-Wake] You have \(unread.count) unread inbox messages. Process them and acknowledge them in ONE batch call via `pitask_inbox_ack` (pass `ids: [...]` or `all: true`) when handled:"
        } else {
            header = "[PiTask Inbox Auto-Wake] You have 1 unread inbox message. Process it and call `pitask_inbox_ack` when handled:"
        }
        var lines: [String] = [header]
        for msg in unread.reversed() {
            let fromTag = msg.fromTaskId.isEmpty ? msg.actor : msg.fromTaskId
            lines.append("- #\(msg.id) [\(msg.level.rawValue)/\(msg.kind.rawValue)] from \(fromTag): \(msg.summary)")
        }
        return lines.joined(separator: "\n")
    }
}
