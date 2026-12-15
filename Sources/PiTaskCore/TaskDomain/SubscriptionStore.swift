import Foundation

public enum SubscriptionMode: String, Codable, Sendable, CaseIterable {
    case oneshot
    case persistent
}

public enum SubscriptionStatus: String, Codable, Sendable, CaseIterable {
    case active
    case fulfilled
    case expired
    case cancelled
}

public enum SubscriptionTimeoutBehavior: String, Codable, Sendable, CaseIterable {
    case notify
    case silent
}

public struct TaskSubscriptionRecord: Codable, Sendable, Equatable, Identifiable {
    public var id: String
    public var taskId: String
    public var title: String
    public var mode: SubscriptionMode
    public var status: SubscriptionStatus
    public var matchRef: String
    public var resumeHint: String
    public var maxDeliveries: Int
    public var deliveryCount: Int
    public var expiresAt: String
    public var onTimeout: SubscriptionTimeoutBehavior
    public var fulfilledAt: String?
    public var lastDeliveryAt: String?
    public var lastSummary: String
    public var createdAt: String
    public var updatedAt: String

    enum CodingKeys: String, CodingKey {
        case id
        case taskId = "task_id"
        case title
        case mode
        case status
        case matchRef = "match_ref"
        case resumeHint = "resume_hint"
        case maxDeliveries = "max_deliveries"
        case deliveryCount = "delivery_count"
        case expiresAt = "expires_at"
        case onTimeout = "on_timeout"
        case fulfilledAt = "fulfilled_at"
        case lastDeliveryAt = "last_delivery_at"
        case lastSummary = "last_summary"
        case createdAt = "created_at"
        case updatedAt = "updated_at"
    }

    /// Standard CLI command that external scripts or webhooks can run to deliver an event into this channel.
    public var emitCommand: String {
        if mode == .persistent {
            return "pitask sub emit \(id) --summary \"<summary>\" --level ok"
        }
        return "pitask sub emit \(id) --summary \"<summary>\" --level ok"
    }

    public func remainingSeconds(at now: Date = Date()) -> Int {
        guard status == .active, let expiry = ISO8601Clock.parse(expiresAt) else { return 0 }
        return max(0, Int(expiry.timeIntervalSince(now)))
    }
}

public struct SubscriptionDeliveryRecord: Codable, Sendable, Equatable, Identifiable {
    public var id: Int64
    public var subscriptionId: String
    public var taskId: String
    public var sequence: Int
    public var level: CheckpointLevel
    public var summary: String
    public var payloadJson: String
    public var actor: String
    public var deliveredAt: String

    enum CodingKeys: String, CodingKey {
        case id
        case subscriptionId = "subscription_id"
        case taskId = "task_id"
        case sequence
        case level
        case summary
        case payloadJson = "payload_json"
        case actor
        case deliveredAt = "delivered_at"
    }
}

public struct SubscriptionEmitResult: Codable, Sendable, Equatable {
    public var subscription: TaskSubscriptionRecord
    public var delivery: SubscriptionDeliveryRecord
    public var channelClosed: Bool

    public init(subscription: TaskSubscriptionRecord, delivery: SubscriptionDeliveryRecord, channelClosed: Bool) {
        self.subscription = subscription
        self.delivery = delivery
        self.channelClosed = channelClosed
    }

    enum CodingKeys: String, CodingKey {
        case subscription
        case delivery
        case channelClosed = "channel_closed"
    }
}

public final class SubscriptionStore: Sendable {
    public let db: SQLiteDatabase

    public init(db: SQLiteDatabase) {
        self.db = db
    }

    @discardableResult
    public func create(
        taskId: String,
        title: String,
        mode: SubscriptionMode = .oneshot,
        ttlSeconds: Int = 7200,
        onTimeout: SubscriptionTimeoutBehavior = .notify,
        resumeHint: String = "",
        matchRef: String = "",
        maxDeliveries: Int = 30,
        customId: String? = nil,
        now: Date = Date()
    ) throws -> TaskSubscriptionRecord {
        let cleanTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanTitle.isEmpty else {
            throw PiTaskError.validationError("Subscription title cannot be empty.")
        }
        let clampedTTL = min(max(60, ttlSeconds), 7 * 24 * 3600)
        let clampedMax = mode == .oneshot ? 1 : min(max(1, maxDeliveries), 500)
        let nowStr = ISO8601Clock.nowString(date: now)
        let expiresStr = ISO8601Clock.nowString(date: now.addingTimeInterval(TimeInterval(clampedTTL)))
        let subId: String
        if let custom = customId?.trimmingCharacters(in: .whitespacesAndNewlines), !custom.isEmpty {
            subId = custom
        } else {
            let day = String(nowStr.prefix(10)).replacingOccurrences(of: "-", with: "")
            let short = String(UUID().uuidString.replacingOccurrences(of: "-", with: "").prefix(6)).lowercased()
            subId = "SUB-\(day)-\(short)"
        }

        try db.inTransaction {
            let taskRows = try db.query("SELECT id FROM tasks WHERE id = ? LIMIT 1;", bindings: [.text(taskId)])
            guard !taskRows.isEmpty else {
                throw PiTaskError.notFound("Task '\(taskId)' not found.")
            }
            try db.execute(
                """
                INSERT INTO task_subscriptions
                    (id, task_id, title, mode, status, match_ref, resume_hint, max_deliveries, delivery_count,
                     expires_at, on_timeout, fulfilled_at, last_delivery_at, last_summary, created_at, updated_at)
                VALUES (?, ?, ?, ?, 'active', ?, ?, ?, 0, ?, ?, NULL, NULL, '', ?, ?);
                """,
                bindings: [
                    .text(subId),
                    .text(taskId),
                    .text(cleanTitle),
                    .text(mode.rawValue),
                    .text(matchRef.trimmingCharacters(in: .whitespacesAndNewlines)),
                    .text(resumeHint.trimmingCharacters(in: .whitespacesAndNewlines)),
                    .integer(Int64(clampedMax)),
                    .text(expiresStr),
                    .text(onTimeout.rawValue),
                    .text(nowStr),
                    .text(nowStr),
                ]
            )
        }
        guard let created = try get(id: subId) else {
            throw PiTaskError.notFound("Subscription '\(subId)' not found after insert.")
        }
        return created
    }

    public func get(id: String) throws -> TaskSubscriptionRecord? {
        let rows = try db.query("SELECT * FROM task_subscriptions WHERE id = ? LIMIT 1;", bindings: [.text(id)])
        return try rows.first.map(decodeSubscription)
    }

    public func list(taskId: String? = nil, status: SubscriptionStatus? = nil, limit: Int = 200) throws -> [TaskSubscriptionRecord] {
        var clauses: [String] = []
        var bindings: [SQLiteValue] = []
        if let taskId, !taskId.isEmpty {
            clauses.append("task_id = ?")
            bindings.append(.text(taskId))
        }
        if let status {
            clauses.append("status = ?")
            bindings.append(.text(status.rawValue))
        }
        var sql = "SELECT * FROM task_subscriptions"
        if !clauses.isEmpty {
            sql += " WHERE " + clauses.joined(separator: " AND ")
        }
        sql += " ORDER BY CASE WHEN status = 'active' THEN 0 ELSE 1 END, updated_at DESC LIMIT ?;"
        bindings.append(.integer(Int64(max(1, limit))))
        let rows = try db.query(sql, bindings: bindings)
        return try rows.map(decodeSubscription)
    }

    public func listDeliveries(subscriptionId: String, limit: Int = 50) throws -> [SubscriptionDeliveryRecord] {
        let rows = try db.query(
            """
            SELECT * FROM task_subscription_deliveries
            WHERE subscription_id = ?
            ORDER BY id DESC
            LIMIT ?;
            """,
            bindings: [.text(subscriptionId), .integer(Int64(max(1, limit)))]
        )
        return try rows.map(decodeDelivery)
    }

    /// Atomically delivers an event into an active subscription channel.
    /// - `oneshot` channels transition to `fulfilled` on the first delivery.
    /// - `persistent` channels remain `active` until `closeChannel == true`, `max_deliveries`, expiry, or cancel.
    @discardableResult
    public func emit(
        subscriptionId: String,
        summary: String,
        level: CheckpointLevel = .ok,
        payloadJson: String = "",
        closeChannel: Bool = false,
        actor: String = "external",
        now: Date = Date()
    ) throws -> SubscriptionEmitResult {
        let cleanSummary = summary.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanSummary.isEmpty else {
            throw PiTaskError.validationError("Delivery summary cannot be empty.")
        }
        let nowStr = ISO8601Clock.nowString(date: now)

        var deliveryId: Int64 = 0
        var closed = false
        try db.inTransaction {
            guard let sub = try get(id: subscriptionId) else {
                throw PiTaskError.notFound("Subscription '\(subscriptionId)' not found.")
            }
            guard sub.status == .active else {
                throw PiTaskError.validationError("Subscription '\(subscriptionId)' is already \(sub.status.rawValue).")
            }
            if let expiry = ISO8601Clock.parse(sub.expiresAt), expiry <= now {
                try db.execute(
                    "UPDATE task_subscriptions SET status = 'expired', updated_at = ? WHERE id = ? AND status = 'active';",
                    bindings: [.text(nowStr), .text(subscriptionId)]
                )
                throw PiTaskError.validationError("Subscription '\(subscriptionId)' has expired.")
            }

            let nextSeq = sub.deliveryCount + 1
            let shouldClose = sub.mode == .oneshot || closeChannel || nextSeq >= sub.maxDeliveries
            closed = shouldClose
            let nextStatus: SubscriptionStatus = shouldClose ? .fulfilled : .active
            let fulfilledAtValue: SQLiteValue = shouldClose ? .text(nowStr) : .null

            try db.execute(
                """
                UPDATE task_subscriptions
                SET status = ?, delivery_count = ?, fulfilled_at = ?, last_delivery_at = ?, last_summary = ?, updated_at = ?
                WHERE id = ? AND status = 'active';
                """,
                bindings: [
                    .text(nextStatus.rawValue),
                    .integer(Int64(nextSeq)),
                    fulfilledAtValue,
                    .text(nowStr),
                    .text(cleanSummary),
                    .text(nowStr),
                    .text(subscriptionId),
                ]
            )
            guard try db.changes() == 1 else {
                throw PiTaskError.validationError("Subscription '\(subscriptionId)' was concurrently closed.")
            }

            try db.execute(
                """
                INSERT INTO task_subscription_deliveries
                    (subscription_id, task_id, sequence, level, summary, payload_json, actor, delivered_at)
                VALUES (?, ?, ?, ?, ?, ?, ?, ?);
                """,
                bindings: [
                    .text(subscriptionId),
                    .text(sub.taskId),
                    .integer(Int64(nextSeq)),
                    .text(level.rawValue),
                    .text(cleanSummary),
                    .text(payloadJson),
                    .text(actor),
                    .text(nowStr),
                ]
            )
            deliveryId = try db.lastInsertRowID()
        }

        guard let updatedSub = try get(id: subscriptionId),
              let deliveryRow = try db.query("SELECT * FROM task_subscription_deliveries WHERE id = ?;", bindings: [.integer(deliveryId)]).first
        else {
            throw PiTaskError.notFound("Failed to reload subscription delivery.")
        }
        return SubscriptionEmitResult(
            subscription: updatedSub,
            delivery: try decodeDelivery(deliveryRow),
            channelClosed: closed
        )
    }

    /// Finds an active subscription for `taskId` whose `match_ref` matches `ref` (exact or trailing `*` prefix)
    /// and atomically delivers into it. Returns `nil` if no subscription matches.
    public func matchAndEmitByRef(
        taskId: String,
        ref: String,
        summary: String,
        level: CheckpointLevel = .ok,
        actor: String = "inbox",
        now: Date = Date()
    ) throws -> SubscriptionEmitResult? {
        let cleanRef = ref.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanRef.isEmpty else { return nil }
        let active = try list(taskId: taskId, status: .active, limit: 100)
        guard let matched = active.first(where: { sub in
            guard !sub.matchRef.isEmpty else { return false }
            if sub.matchRef.hasSuffix("*") {
                let prefix = String(sub.matchRef.dropLast())
                return !prefix.isEmpty && cleanRef.hasPrefix(prefix)
            }
            return sub.matchRef == cleanRef
        }) else {
            return nil
        }
        return try emit(
            subscriptionId: matched.id,
            summary: summary,
            level: level,
            payloadJson: "",
            closeChannel: false,
            actor: actor,
            now: now
        )
    }

    @discardableResult
    public func cancel(id: String, now: Date = Date()) throws -> TaskSubscriptionRecord {
        let nowStr = ISO8601Clock.nowString(date: now)
        try db.inTransaction {
            try db.execute(
                "UPDATE task_subscriptions SET status = 'cancelled', updated_at = ? WHERE id = ? AND status = 'active';",
                bindings: [.text(nowStr), .text(id)]
            )
        }
        guard let updated = try get(id: id) else {
            throw PiTaskError.notFound("Subscription '\(id)' not found.")
        }
        return updated
    }

    public func cancelAllForTask(taskId: String, now: Date = Date()) throws {
        let nowStr = ISO8601Clock.nowString(date: now)
        try db.inTransaction {
            try db.execute(
                "UPDATE task_subscriptions SET status = 'cancelled', updated_at = ? WHERE task_id = ? AND status = 'active';",
                bindings: [.text(nowStr), .text(taskId)]
            )
        }
    }

    /// Atomically expires all active subscriptions whose `expires_at <= now` and returns them.
    public func sweepExpired(now: Date = Date()) throws -> [TaskSubscriptionRecord] {
        let nowStr = ISO8601Clock.nowString(date: now)
        let candidates = try db.query(
            "SELECT * FROM task_subscriptions WHERE status = 'active' AND expires_at <= ? ORDER BY expires_at ASC;",
            bindings: [.text(nowStr)]
        ).map(decodeSubscription)
        guard !candidates.isEmpty else { return [] }

        var expired: [TaskSubscriptionRecord] = []
        try db.inTransaction {
            for sub in candidates {
                try db.execute(
                    "UPDATE task_subscriptions SET status = 'expired', updated_at = ? WHERE id = ? AND status = 'active';",
                    bindings: [.text(nowStr), .text(sub.id)]
                )
                if try db.changes() == 1 {
                    var updated = sub
                    updated.status = .expired
                    updated.updatedAt = nowStr
                    expired.append(updated)
                }
            }
        }
        return expired
    }

    // MARK: - Decoding

    private func decodeSubscription(_ row: SQLiteRow) throws -> TaskSubscriptionRecord {
        TaskSubscriptionRecord(
            id: try row.string("id"),
            taskId: try row.string("task_id"),
            title: try row.string("title"),
            mode: SubscriptionMode(rawValue: try row.string("mode")) ?? .oneshot,
            status: SubscriptionStatus(rawValue: try row.string("status")) ?? .active,
            matchRef: try row.string("match_ref"),
            resumeHint: try row.string("resume_hint"),
            maxDeliveries: try row.int("max_deliveries"),
            deliveryCount: try row.int("delivery_count"),
            expiresAt: try row.string("expires_at"),
            onTimeout: SubscriptionTimeoutBehavior(rawValue: try row.string("on_timeout")) ?? .notify,
            fulfilledAt: try row.optionalString("fulfilled_at"),
            lastDeliveryAt: try row.optionalString("last_delivery_at"),
            lastSummary: try row.string("last_summary"),
            createdAt: try row.string("created_at"),
            updatedAt: try row.string("updated_at")
        )
    }

    private func decodeDelivery(_ row: SQLiteRow) throws -> SubscriptionDeliveryRecord {
        SubscriptionDeliveryRecord(
            id: try row.int64("id"),
            subscriptionId: try row.string("subscription_id"),
            taskId: try row.string("task_id"),
            sequence: try row.int("sequence"),
            level: CheckpointLevel(rawValue: try row.string("level")) ?? .ok,
            summary: try row.string("summary"),
            payloadJson: try row.string("payload_json"),
            actor: try row.string("actor"),
            deliveredAt: try row.string("delivered_at")
        )
    }
}
