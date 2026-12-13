import Foundation

public enum WakeOverride: String, Codable, Sendable, CaseIterable {
    case inherit
    case manual
    case always
}

/// Parses `"HH:mm-HH:mm"` quiet-hours windows (supports both same-day and midnight-spanning ranges).
public enum QuietHoursSchedule {
    public static func isInQuietHours(_ spec: String, at date: Date = Date(), calendar: Calendar = .current) -> Bool {
        let trimmed = spec.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return false }
        let parts = trimmed.split(separator: "-").map { $0.trimmingCharacters(in: .whitespaces) }
        guard parts.count == 2,
              let startMin = parseMinutes(parts[0]),
              let endMin = parseMinutes(parts[1]),
              startMin != endMin
        else { return false }

        let comps = calendar.dateComponents([.hour, .minute], from: date)
        let nowMin = (comps.hour ?? 0) * 60 + (comps.minute ?? 0)
        if startMin < endMin {
            return nowMin >= startMin && nowMin < endMin
        } else {
            // Spans midnight (e.g. 23:00-07:30)
            return nowMin >= startMin || nowMin < endMin
        }
    }

    private static func parseMinutes(_ raw: String) -> Int? {
        let comps = raw.split(separator: ":")
        guard comps.count == 2,
              let h = Int(comps[0]),
              let m = Int(comps[1]),
              (0...23).contains(h),
              (0...59).contains(m)
        else { return nil }
        return h * 60 + m
    }
}

/// Evaluates Inbox arrivals against `wake_policy` (`manual` / `on_attention` / `always`),
/// coalesces bursts via debounce (`wake_debounce_ms`), enforces hourly circuit breaker
/// (`max_auto_wakes_per_hour`), and routes wakes to `prompt` (idle) or `follow_up` (running).
public actor InboxWakeCoordinator {
    public let env: PiTaskEnvironment
    public let runtime: PiRuntimeManager

    private let debounceOverrideMs: Int?
    private let maxAutoWakesOverride: Int?
    private let nowProvider: @Sendable () -> Date

    private var pendingDebounceTasks: [String: Task<Void, Never>] = [:]
    private var pendingTriggerSources: [String: [String]] = [:]

    public init(
        env: PiTaskEnvironment,
        runtime: PiRuntimeManager,
        debounceOverrideMs: Int? = nil,
        maxAutoWakesOverride: Int? = nil,
        nowProvider: @escaping @Sendable () -> Date = { Date() }
    ) {
        self.env = env
        self.runtime = runtime
        self.debounceOverrideMs = debounceOverrideMs
        self.maxAutoWakesOverride = maxAutoWakesOverride
        self.nowProvider = nowProvider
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

    /// Records incremental LLM cost (USD) onto the most recent wake event for `taskId`.
    public func recordWakeCost(taskId: String, deltaUsd: Double) {
        guard deltaUsd > 0 else { return }
        if let rows = try? env.db.query(
            "SELECT id FROM task_wake_events WHERE task_id = ? ORDER BY id DESC LIMIT 1;",
            bindings: [.text(taskId)]
        ), let rowId = try? rows.first?.int64("id") {
            _ = try? env.db.execute(
                "UPDATE task_wake_events SET cost_usd = cost_usd + ? WHERE id = ?;",
                bindings: [.double(deltaUsd), .integer(rowId)]
            )
        }
    }

    public func dailyWakeCost(taskId: String? = nil, now: Date = Date()) -> Double {
        let startOfDay = Calendar.current.startOfDay(for: now)
        let startStr = ISO8601Clock.nowString(date: startOfDay)
        do {
            let rows: [SQLiteRow]
            if let taskId {
                rows = try env.db.query(
                    "SELECT COALESCE(SUM(cost_usd), 0) AS total FROM task_wake_events WHERE task_id = ? AND occurred_at >= ?;",
                    bindings: [.text(taskId), .text(startStr)]
                )
            } else {
                rows = try env.db.query(
                    "SELECT COALESCE(SUM(cost_usd), 0) AS total FROM task_wake_events WHERE occurred_at >= ?;",
                    bindings: [.text(startStr)]
                )
            }
            guard let val = rows.first?.value("total") else { return 0 }
            switch val {
            case let .double(d): return d
            case let .integer(i): return Double(i)
            default: return 0
            }
        } catch {
            return 0
        }
    }

    private func flushWake(for taskId: String) async {
        pendingDebounceTasks.removeValue(forKey: taskId)
        let sources = pendingTriggerSources.removeValue(forKey: taskId) ?? []
        let triggerSource = sources.joined(separator: ",")

        let now = nowProvider()
        let config = (try? PiTaskConfig.load(from: env.paths)) ?? PiTaskConfig()

        // Gate 1: Quiet hours — downgrade silently to manual (keep unread inbox for human review)
        if QuietHoursSchedule.isInQuietHours(config.quietHours, at: now) {
            return
        }

        // Gate 2: Daily USD budget circuit breaker (global & per-task)
        let globalSpent = dailyWakeCost(taskId: nil, now: now)
        let taskSpent = dailyWakeCost(taskId: taskId, now: now)
        let dayTag = String(ISO8601Clock.nowString(date: now).prefix(10))
        if config.autoWakeBudgetUsdPerDay > 0, globalSpent >= config.autoWakeBudgetUsdPerDay {
            let msg = String(
                format: "今日全局自动唤醒费用已达上限 ($%.2f / $%.2f)，已自动降级为手动模式。",
                globalSpent, config.autoWakeBudgetUsdPerDay
            )
            _ = try? env.tasks.sendInbox(
                toTaskId: taskId,
                fromTaskId: "pitask:guard",
                kind: .alert,
                summary: msg,
                ref: "budget:global:\(dayTag)",
                level: .warn,
                actor: "pitask:wake-guard"
            )
            return
        }
        if config.autoWakeBudgetUsdPerTaskPerDay > 0, taskSpent >= config.autoWakeBudgetUsdPerTaskPerDay {
            let msg = String(
                format: "本任务今日自动唤醒费用已达上限 ($%.2f / $%.2f)，已自动降级为手动模式。",
                taskSpent, config.autoWakeBudgetUsdPerTaskPerDay
            )
            _ = try? env.tasks.sendInbox(
                toTaskId: taskId,
                fromTaskId: "pitask:guard",
                kind: .alert,
                summary: msg,
                ref: "budget:task:\(taskId):\(dayTag)",
                level: .warn,
                actor: "pitask:wake-guard"
            )
            return
        }

        let limit = max(1, maxAutoWakesOverride ?? config.maxAutoWakesPerHour)

        // Gate 3: Hourly count circuit breaker
        let oneHourAgo = ISO8601Clock.nowString(date: now.addingTimeInterval(-3600))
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

        // Record wake event for circuit breaker & budget accounting
        let nowStr = ISO8601Clock.nowString(date: now)
        _ = try? env.db.execute(
            "INSERT INTO task_wake_events (task_id, trigger_source, occurred_at, cost_usd) VALUES (?, ?, ?, 0);",
            bindings: [.text(taskId), .text(triggerSource), .text(nowStr)]
        )

        let wakeMessage = formatWakeMessage(unread: unread)
        let currentStatus = await runtime.status(for: taskId)

        do {
            if currentStatus == .running {
                _ = try await runtime.followUp(taskId: taskId, message: wakeMessage)
                await runtime.emit(.wakeDispatched(taskId: taskId, mode: "follow_up", unreadCount: unread.count))
            } else {
                // Switch to restricted Seatbelt sandbox if unattended and currently idle/stopped
                if config.autoWakeRestrictedMode, isUnattendedSnapshot(),
                   let task = try? env.tasks.getTask(taskId)
                {
                    let restrictedMode = config.resolveSandboxMode(projectId: task.projectId, restricted: true)
                    let session = try await runtime.session(for: taskId)
                    try? await session.switchSandboxMode(to: restrictedMode)
                }
                _ = try await runtime.prompt(taskId: taskId, message: wakeMessage)
                await runtime.emit(.wakeDispatched(taskId: taskId, mode: "prompt", unreadCount: unread.count))
            }
        } catch {
            // Best-effort wake; errors are already surfaced via PiRuntime events
        }
    }

    private func isUnattendedSnapshot() -> Bool {
        let url = env.paths.appSupportDir.appendingPathComponent("presence.json", isDirectory: false)
        guard let data = try? Data(contentsOf: url),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        else { return false }
        return (obj["unattended"] as? Bool == true) || (obj["screen_locked"] as? Bool == true)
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
