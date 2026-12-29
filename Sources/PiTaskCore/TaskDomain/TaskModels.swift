import Foundation

// MARK: - Task

public enum TaskStatus: String, Codable, Sendable, CaseIterable {
    case todo
    case active
    case done
    case archived
}

public enum TaskKind: String, Codable, Sendable, CaseIterable {
    case standard
    case steward
}

public struct TaskRecord: Codable, Sendable, Equatable, Identifiable {
    public var launch: TaskLaunchOptions? = nil
    public var id: String
    public var parentId: String?
    public var milestoneId: String? = nil
    public var projectId: String
    public var secondaryProjectIds: [String] = []
    public var kind: TaskKind = .standard
    public var title: String
    public var status: TaskStatus
    public var wakePolicy: WakePolicy
    public var path: String
    public var archiveNote: String
    public var sortOrder: Int
    public var needsReview: Bool = false
    public var createdAt: String
    public var updatedAt: String

    public var allProjectIds: [String] {
        var out: [String] = []
        var seen = Set<String>()
        if !projectId.isEmpty, seen.insert(projectId).inserted {
            out.append(projectId)
        }
        for pid in secondaryProjectIds where !pid.isEmpty && seen.insert(pid).inserted {
            out.append(pid)
        }
        return out
    }

    public func managesProject(_ targetId: String) -> Bool {
        guard !targetId.isEmpty else { return false }
        return projectId == targetId || secondaryProjectIds.contains(targetId)
    }

    enum CodingKeys: String, CodingKey {
        case id
        case parentId = "parent_id"
        case milestoneId = "milestone_id"
        case projectId = "project_id"
        case secondaryProjectIds = "secondary_project_ids"
        case kind
        case title
        case status
        case launch
        case wakePolicy = "wake_policy"
        case path
        case archiveNote = "archive_note"
        case sortOrder = "sort_order"
        case needsReview = "needs_review"
        case createdAt = "created_at"
        case updatedAt = "updated_at"
    }

    public init(
        launch: TaskLaunchOptions? = nil,
        id: String,
        parentId: String?,
        milestoneId: String? = nil,
        projectId: String,
        secondaryProjectIds: [String] = [],
        kind: TaskKind = .standard,
        title: String,
        status: TaskStatus,
        wakePolicy: WakePolicy,
        path: String,
        archiveNote: String,
        sortOrder: Int,
        needsReview: Bool = false,
        createdAt: String,
        updatedAt: String
    ) {
        self.launch = launch
        self.id = id
        self.parentId = parentId
        self.milestoneId = milestoneId
        self.projectId = projectId
        self.secondaryProjectIds = secondaryProjectIds
        self.kind = kind
        self.title = title
        self.status = status
        self.wakePolicy = wakePolicy
        self.path = path
        self.archiveNote = archiveNote
        self.sortOrder = sortOrder
        self.needsReview = needsReview
        self.createdAt = createdAt
        self.updatedAt = updatedAt
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        launch = try c.decodeIfPresent(TaskLaunchOptions.self, forKey: .launch)
        id = try c.decode(String.self, forKey: .id)
        parentId = try c.decodeIfPresent(String.self, forKey: .parentId)
        milestoneId = try c.decodeIfPresent(String.self, forKey: .milestoneId)
        projectId = try c.decode(String.self, forKey: .projectId)
        secondaryProjectIds = try c.decodeIfPresent([String].self, forKey: .secondaryProjectIds) ?? []
        kind = try c.decodeIfPresent(TaskKind.self, forKey: .kind) ?? .standard
        title = try c.decode(String.self, forKey: .title)
        status = try c.decode(TaskStatus.self, forKey: .status)
        wakePolicy = try c.decode(WakePolicy.self, forKey: .wakePolicy)
        path = try c.decode(String.self, forKey: .path)
        archiveNote = try c.decode(String.self, forKey: .archiveNote)
        sortOrder = try c.decode(Int.self, forKey: .sortOrder)
        needsReview = try c.decodeIfPresent(Bool.self, forKey: .needsReview) ?? false
        createdAt = try c.decode(String.self, forKey: .createdAt)
        updatedAt = try c.decode(String.self, forKey: .updatedAt)
    }
}

public struct TaskTreeNode: Codable, Sendable, Equatable, Identifiable {
    public var id: String { task.id }
    public var task: TaskRecord
    public var milestonesTotal: Int
    public var milestonesDone: Int
    public var milestonesBlocked: Int
    public var unreadInboxCount: Int
    public var openTodosCount: Int
    public var activeMilestoneTitle: String?
    public var latestCheckpoint: CheckpointRecord?
    public var children: [TaskTreeNode]

    public init(
        task: TaskRecord,
        milestonesTotal: Int = 0,
        milestonesDone: Int = 0,
        milestonesBlocked: Int = 0,
        unreadInboxCount: Int = 0,
        openTodosCount: Int = 0,
        activeMilestoneTitle: String? = nil,
        latestCheckpoint: CheckpointRecord? = nil,
        children: [TaskTreeNode] = []
    ) {
        self.task = task
        self.milestonesTotal = milestonesTotal
        self.milestonesDone = milestonesDone
        self.milestonesBlocked = milestonesBlocked
        self.unreadInboxCount = unreadInboxCount
        self.openTodosCount = openTodosCount
        self.activeMilestoneTitle = activeMilestoneTitle
        self.latestCheckpoint = latestCheckpoint
        self.children = children
    }

    enum CodingKeys: String, CodingKey {
        case task
        case milestonesTotal = "milestones_total"
        case milestonesDone = "milestones_done"
        case milestonesBlocked = "milestones_blocked"
        case unreadInboxCount = "unread_inbox_count"
        case openTodosCount = "open_todos_count"
        case activeMilestoneTitle = "active_milestone_title"
        case latestCheckpoint = "latest_checkpoint"
        case children
    }
}

// MARK: - Milestone (DAG)

public enum MilestoneStatus: String, Codable, Sendable, CaseIterable {
    case pending
    case active
    case blocked
    case done
    case skipped

    /// Whether this milestone satisfies downstream DAG dependencies.
    public var isSatisfied: Bool {
        self == .done || self == .skipped
    }
}

public struct MilestoneRecord: Codable, Sendable, Equatable, Identifiable {
    public var id: String
    public var taskId: String
    public var title: String
    public var status: MilestoneStatus
    public var note: String
    public var sortOrder: Int
    public var dependsOn: [String]
    public var blockedBy: [String]
    public var ready: Bool
    public var linkedTaskIds: [String]
    public var createdAt: String
    public var updatedAt: String

    public init(
        id: String,
        taskId: String,
        title: String,
        status: MilestoneStatus,
        note: String,
        sortOrder: Int,
        dependsOn: [String],
        blockedBy: [String],
        ready: Bool,
        linkedTaskIds: [String] = [],
        createdAt: String,
        updatedAt: String
    ) {
        self.id = id
        self.taskId = taskId
        self.title = title
        self.status = status
        self.note = note
        self.sortOrder = sortOrder
        self.dependsOn = dependsOn
        self.blockedBy = blockedBy
        self.ready = ready
        self.linkedTaskIds = linkedTaskIds
        self.createdAt = createdAt
        self.updatedAt = updatedAt
    }

    enum CodingKeys: String, CodingKey {
        case id
        case taskId = "task_id"
        case title
        case status
        case note
        case sortOrder = "sort_order"
        case dependsOn = "depends_on"
        case blockedBy = "blocked_by"
        case ready
        case linkedTaskIds = "linked_task_ids"
        case createdAt = "created_at"
        case updatedAt = "updated_at"
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        taskId = try c.decode(String.self, forKey: .taskId)
        title = try c.decode(String.self, forKey: .title)
        status = try c.decode(MilestoneStatus.self, forKey: .status)
        note = try c.decode(String.self, forKey: .note)
        sortOrder = try c.decode(Int.self, forKey: .sortOrder)
        dependsOn = try c.decode([String].self, forKey: .dependsOn)
        blockedBy = try c.decode([String].self, forKey: .blockedBy)
        ready = try c.decode(Bool.self, forKey: .ready)
        linkedTaskIds = try c.decodeIfPresent([String].self, forKey: .linkedTaskIds) ?? []
        createdAt = try c.decode(String.self, forKey: .createdAt)
        updatedAt = try c.decode(String.self, forKey: .updatedAt)
    }
}

public struct MilestoneCreateSpec: Codable, Sendable, Equatable {
    public var id: String?
    public var title: String
    public var status: MilestoneStatus
    public var note: String
    public var dependsOn: [String]

    enum CodingKeys: String, CodingKey {
        case id
        case milestoneId = "milestone_id"
        case title
        case status
        case note
        case dependsOn = "depends_on"
    }

    public init(
        id: String? = nil,
        title: String,
        status: MilestoneStatus = .pending,
        note: String = "",
        dependsOn: [String] = []
    ) {
        self.id = id
        self.title = title
        self.status = status
        self.note = note
        self.dependsOn = dependsOn
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let rawId = try c.decodeIfPresent(String.self, forKey: .id)
            ?? c.decodeIfPresent(String.self, forKey: .milestoneId)
        self.id = rawId
        self.title = try c.decode(String.self, forKey: .title)
        if let rawStatus = try c.decodeIfPresent(String.self, forKey: .status),
           let parsed = MilestoneStatus(rawValue: rawStatus.trimmingCharacters(in: .whitespacesAndNewlines).lowercased())
        {
            self.status = parsed
        } else {
            self.status = .pending
        }
        self.note = try c.decodeIfPresent(String.self, forKey: .note) ?? ""
        self.dependsOn = try c.decodeIfPresent([String].self, forKey: .dependsOn) ?? []
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encodeIfPresent(id, forKey: .id)
        try c.encode(title, forKey: .title)
        try c.encode(status.rawValue, forKey: .status)
        try c.encode(note, forKey: .note)
        try c.encode(dependsOn, forKey: .dependsOn)
    }
}

// MARK: - Checkpoint

public enum CheckpointLevel: String, Codable, Sendable, CaseIterable {
    case ok
    case warn
    case error
}

public struct CheckpointRecord: Codable, Sendable, Equatable, Identifiable {
    public var id: Int64
    public var taskId: String
    public var summary: String
    public var level: CheckpointLevel
    public var metaJson: String
    public var pct: Int?
    public var actor: String
    public var createdAt: String

    enum CodingKeys: String, CodingKey {
        case id
        case taskId = "task_id"
        case summary
        case level
        case metaJson = "meta_json"
        case pct
        case actor
        case createdAt = "created_at"
    }
}

// MARK: - Inbox

public enum InboxKind: String, Codable, Sendable, CaseIterable {
    case milestone
    case checkpoint
    case report
    case alert
}

public enum InboxState: String, Codable, Sendable, CaseIterable {
    case unread
    case acked
}

public struct InboxMessage: Codable, Sendable, Equatable, Identifiable {
    public var id: Int64
    public var toTaskId: String
    public var fromTaskId: String
    public var kind: InboxKind
    public var summary: String
    public var payloadJson: String
    private var fields: [String: JSONValue] {
        (try? JSONDecoder().decode([String: JSONValue].self, from: Data(payloadJson.utf8))) ?? [:]
    }
    public var replyTo: Int64? {
        guard case let .number(value) = fields["reply_to"] else { return nil }
        return Int64(exactly: value)
    }
    public var suppressesWake: Bool {
        if fields["no_wake"] == .bool(true) { return true }
        if replyTo != nil {
            return kind != .milestone && level == .ok
        }
        return false
    }
    /// Occurrences folded into this message by ref repeat tracking (1 = first occurrence).
    public var repeatCount: Int {
        guard case let .number(value) = fields[InboxRepeatFields.repeatCount] else { return 1 }
        return max(1, Int(value))
    }
    /// First occurrence time of a continuously repeating ref, or empty when not repeating.
    public var firstSeenAt: String {
        guard case let .string(value) = fields[InboxRepeatFields.firstSeenAt] else { return "" }
        return value
    }
    /// Non-empty while a repeated ref is in cooldown: the message is visible but must not wake before this time.
    public var wakeAfter: String {
        guard case let .string(value) = fields[InboxRepeatFields.wakeAfter] else { return "" }
        return value
    }
    public var ref: String
    public var level: CheckpointLevel
    public var state: InboxState
    public var actor: String
    public var createdAt: String
    public var ackedAt: String?

    enum CodingKeys: String, CodingKey {
        case id
        case toTaskId = "to_task_id"
        case fromTaskId = "from_task_id"
        case kind
        case summary
        case payloadJson = "payload_json"
        case ref
        case level
        case state
        case actor
        case createdAt = "created_at"
        case ackedAt = "acked_at"
    }
}

/// Payload keys used by ref repeat tracking (kept in `payload_json` so snapshots need no schema change).
public enum InboxRepeatFields {
    public static let repeatCount = "repeat_count"
    public static let firstSeenAt = "first_seen_at"
    public static let wakeAfter = "wake_after"
}

public struct InboxSendResult: Codable, Sendable, Equatable {
    public var message: InboxMessage
    public var deduplicated: Bool
    /// A cooldown-deferred repeat escalated in level and should wake immediately.
    public var escalated: Bool
    /// Set when the repeat is in cooldown; the message stays visible but wakes no earlier than this.
    public var cooldownUntil: String?
    /// The recipient task is archived or done, so the message will not wake anyone.
    public var targetInactive: Bool

    enum CodingKeys: String, CodingKey {
        case message
        case deduplicated
        case escalated
        case cooldownUntil = "cooldown_until"
        case targetInactive = "target_inactive"
    }

    public init(message: InboxMessage, deduplicated: Bool, escalated: Bool = false, cooldownUntil: String? = nil, targetInactive: Bool = false) {
        self.message = message
        self.deduplicated = deduplicated
        self.escalated = escalated
        self.cooldownUntil = cooldownUntil
        self.targetInactive = targetInactive
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        message = try c.decode(InboxMessage.self, forKey: .message)
        deduplicated = try c.decode(Bool.self, forKey: .deduplicated)
        escalated = try c.decodeIfPresent(Bool.self, forKey: .escalated) ?? false
        cooldownUntil = try c.decodeIfPresent(String.self, forKey: .cooldownUntil)
        targetInactive = try c.decodeIfPresent(Bool.self, forKey: .targetInactive) ?? false
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(message, forKey: .message)
        try c.encode(deduplicated, forKey: .deduplicated)
        if escalated { try c.encode(true, forKey: .escalated) }
        try c.encodeIfPresent(cooldownUntil, forKey: .cooldownUntil)
        if targetInactive { try c.encode(true, forKey: .targetInactive) }
    }
}

/// Task JSON plus the scheduled jobs touched by a status change (paused on archive/done or transferred).
public struct TaskStatusChangeOutput: Encodable, Sendable {
    public var task: TaskRecord
    public var autoPausedJobs: [String]
    public var transferredJobs: [String]

    enum ExtraKeys: String, CodingKey {
        case autoPausedJobs = "auto_paused_jobs"
        case transferredJobs = "transferred_jobs"
    }

    public init(task: TaskRecord, autoPausedJobs: [String] = [], transferredJobs: [String] = []) {
        self.task = task
        self.autoPausedJobs = autoPausedJobs
        self.transferredJobs = transferredJobs
    }

    public func encode(to encoder: Encoder) throws {
        try task.encode(to: encoder)
        var c = encoder.container(keyedBy: ExtraKeys.self)
        if !autoPausedJobs.isEmpty { try c.encode(autoPausedJobs, forKey: .autoPausedJobs) }
        if !transferredJobs.isEmpty { try c.encode(transferredJobs, forKey: .transferredJobs) }
    }
}

public struct InboxBatchAckResult: Codable, Sendable, Equatable {
    public var ackedCount: Int
    public var ackedIds: [Int64]
    public var messages: [InboxMessage]

    public init(ackedCount: Int, ackedIds: [Int64], messages: [InboxMessage]) {
        self.ackedCount = ackedCount
        self.ackedIds = ackedIds
        self.messages = messages
    }

    enum CodingKeys: String, CodingKey {
        case ackedCount = "acked_count"
        case ackedIds = "acked_ids"
        case messages
    }
}

// MARK: - Todo

public enum TodoStatus: String, Codable, Sendable, CaseIterable {
    case open
    case done
    case dismissed
}

public enum TodoDueBucket: String, Codable, Sendable, CaseIterable, Identifiable {
    case overdue
    case today
    case soon
    case later
    case unscheduled
    case closed

    public var id: String { rawValue }

    public var sortRank: Int {
        switch self {
        case .overdue: return 0
        case .today: return 1
        case .soon: return 2
        case .later: return 3
        case .unscheduled: return 4
        case .closed: return 5
        }
    }
}

public struct TodoRecord: Codable, Sendable, Equatable, Identifiable {
    public var id: String
    public var title: String
    public var taskId: String?
    public var sourceTaskId: String?
    public var projectId: String
    public var dueAt: String
    public var status: TodoStatus
    public var note: String
    public var actor: String
    public var createdAt: String
    public var updatedAt: String

    public init(
        id: String,
        title: String,
        taskId: String?,
        sourceTaskId: String? = nil,
        projectId: String,
        dueAt: String,
        status: TodoStatus,
        note: String,
        actor: String,
        createdAt: String,
        updatedAt: String
    ) {
        self.id = id
        self.title = title
        self.taskId = taskId
        self.sourceTaskId = sourceTaskId
        self.projectId = projectId
        self.dueAt = dueAt
        self.status = status
        self.note = note
        self.actor = actor
        self.createdAt = createdAt
        self.updatedAt = updatedAt
    }

    public var dueBucket: TodoDueBucket {
        if status != .open { return .closed }
        let trimmed = dueAt.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return .unscheduled }

        let now = Date()
        let cal = Calendar.current
        let parsed: Date? = {
            if let iso = ISO8601Clock.parse(trimmed) { return iso }
            let fmt = DateFormatter()
            fmt.locale = Locale(identifier: "en_US_POSIX")
            for pattern in ["yyyy-MM-dd HH:mm", "yyyy-MM-dd"] {
                fmt.dateFormat = pattern
                if let d = fmt.date(from: trimmed) { return d }
            }
            return nil
        }()
        guard let due = parsed else { return .unscheduled }

        let startOfToday = cal.startOfDay(for: now)
        let endOfToday = cal.date(byAdding: .day, value: 1, to: startOfToday) ?? now
        let endOfSoon = cal.date(byAdding: .day, value: 7, to: startOfToday) ?? now

        if due < now && due < startOfToday {
            return .overdue
        }
        if due < now {
            return .overdue
        }
        if due < endOfToday {
            return .today
        }
        if due < endOfSoon {
            return .soon
        }
        return .later
    }

    enum CodingKeys: String, CodingKey {
        case id
        case title
        case taskId = "task_id"
        case sourceTaskId = "source_task_id"
        case projectId = "project_id"
        case dueAt = "due_at"
        case status
        case note
        case actor
        case createdAt = "created_at"
        case updatedAt = "updated_at"
    }
}

// MARK: - Structured Lists

public enum ListFieldType: String, Codable, Sendable, CaseIterable {
    case text
    case number
    case select
    case date
    case link
    case bool
}

public struct ListFieldDefinition: Codable, Sendable, Equatable {
    public var type: ListFieldType
    public var required: Bool
    public var options: [String]?
    public var description: String?

    enum CodingKeys: String, CodingKey {
        case type
        case required
        case options
        case description
    }

    public init(
        type: ListFieldType,
        required: Bool = false,
        options: [String]? = nil,
        description: String? = nil
    ) {
        self.type = type
        self.required = required
        self.options = options
        self.description = description
    }

    public init(from decoder: Decoder) throws {
        if let single = try? decoder.singleValueContainer(),
           let rawType = try? single.decode(ListFieldType.self)
        {
            self.type = rawType
            self.required = false
            self.options = nil
            self.description = nil
            return
        }
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.type = try container.decode(ListFieldType.self, forKey: .type)
        self.required = try container.decodeIfPresent(Bool.self, forKey: .required) ?? false
        self.options = try container.decodeIfPresent([String].self, forKey: .options)
        self.description = try container.decodeIfPresent(String.self, forKey: .description)
    }
}

public enum ListState: String, Codable, Sendable, CaseIterable {
    case active
    case archived
    case deleted
}

public struct StructuredList: Codable, Sendable, Equatable, Identifiable {
    public var id: Int64
    public var taskId: String
    public var key: String
    public var title: String
    public var description: String
    public var fields: [String: ListFieldDefinition]
    public var state: ListState
    public var revision: Int
    public var createdAt: String
    public var updatedAt: String

    enum CodingKeys: String, CodingKey {
        case id
        case taskId = "task_id"
        case key
        case title
        case description
        case fields
        case state
        case revision
        case createdAt = "created_at"
        case updatedAt = "updated_at"
    }
}

public struct ListRecordItem: Codable, Sendable, Equatable, Identifiable {
    public var id: Int64
    public var listId: Int64
    public var data: [String: JSONValue]
    public var state: ListState
    public var revision: Int
    public var createdAt: String
    public var updatedAt: String

    enum CodingKeys: String, CodingKey {
        case id
        case listId = "list_id"
        case data
        case state
        case revision
        case createdAt = "created_at"
        case updatedAt = "updated_at"
    }
}

public struct ListRevisionRecord: Codable, Sendable, Equatable, Identifiable {
    public var id: Int64
    public var listId: Int64
    public var recordId: Int64?
    public var revision: Int
    public var action: String
    public var actor: String
    public var occurredAt: String
    public var changesJson: String

    enum CodingKeys: String, CodingKey {
        case id
        case listId = "list_id"
        case recordId = "record_id"
        case revision
        case action
        case actor
        case occurredAt = "occurred_at"
        case changesJson = "changes_json"
    }
}

public struct ListStats: Codable, Sendable, Equatable {
    public var listId: Int64
    public var key: String
    public var title: String
    public var totalActive: Int
    public var groupByField: String?
    public var counts: [String: Int]

    enum CodingKeys: String, CodingKey {
        case listId = "list_id"
        case key
        case title
        case totalActive = "total_active"
        case groupByField = "group_by_field"
        case counts
    }
}

/// Strongly typed, Sendable dynamic JSON value for structured list records.
public enum JSONValue: Codable, Sendable, Equatable {
    case null
    case bool(Bool)
    case number(Double)
    case string(String)
    case array([JSONValue])
    case object([String: JSONValue])

    public init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        if container.decodeNil() {
            self = .null
        } else if let b = try? container.decode(Bool.self) {
            self = .bool(b)
        } else if let n = try? container.decode(Double.self) {
            self = .number(n)
        } else if let s = try? container.decode(String.self) {
            self = .string(s)
        } else if let arr = try? container.decode([JSONValue].self) {
            self = .array(arr)
        } else if let obj = try? container.decode([String: JSONValue].self) {
            self = .object(obj)
        } else {
            throw DecodingError.dataCorruptedError(in: container, debugDescription: "Unsupported JSON value")
        }
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        switch self {
        case .null:
            try container.encodeNil()
        case let .bool(b):
            try container.encode(b)
        case let .number(n):
            try container.encode(n)
        case let .string(s):
            try container.encode(s)
        case let .array(arr):
            try container.encode(arr)
        case let .object(obj):
            try container.encode(obj)
        }
    }

    public var displayString: String {
        switch self {
        case .null:
            return "(null)"
        case let .bool(b):
            return b ? "true" : "false"
        case let .number(n):
            if n.rounded() == n, abs(n) < 1e15 {
                return String(Int64(n))
            }
            return String(n)
        case let .string(s):
            return s
        case .array, .object:
            return (try? CanonicalJSON.encodeCompact(self)) ?? ""
        }
    }
}

// MARK: - TaskBrief (Deterministic Context Contract)

public struct TaskBriefProjectRef: Codable, Sendable, Equatable {
    public var id: String
    public var slug: String
    public var name: String
    public var description: String
    public var repositories: [TaskBriefRepoRef]

    public init(id: String, slug: String, name: String, description: String, repositories: [TaskBriefRepoRef]) {
        self.id = id
        self.slug = slug
        self.name = name
        self.description = description
        self.repositories = repositories
    }
}

public struct TaskBriefRepoRef: Codable, Sendable, Equatable {
    public var id: String
    public var slug: String
    public var name: String
    public var path: String

    public init(id: String, slug: String, name: String, path: String) {
        self.id = id
        self.slug = slug
        self.name = name
        self.path = path
    }
}

public struct TaskBriefRelationRef: Codable, Sendable, Equatable {
    public var id: String
    public var title: String
    public var status: TaskStatus

    public init(id: String, title: String, status: TaskStatus) {
        self.id = id
        self.title = title
        self.status = status
    }
}

public struct TaskBriefListSummary: Codable, Sendable, Equatable {
    public var id: Int64
    public var key: String
    public var title: String
    public var fields: [String: ListFieldDefinition]
    public var activeRecordCount: Int

    public init(id: Int64, key: String, title: String, fields: [String: ListFieldDefinition], activeRecordCount: Int) {
        self.id = id
        self.key = key
        self.title = title
        self.fields = fields
        self.activeRecordCount = activeRecordCount
    }

    enum CodingKeys: String, CodingKey {
        case id
        case key
        case title
        case fields
        case activeRecordCount = "active_record_count"
    }
}

public struct TaskBrief: Codable, Sendable, Equatable {
    public var task: TaskRecord
    public var taskDir: String
    public var readmeExcerpt: String
    public var project: TaskBriefProjectRef?
    public var secondaryProjects: [TaskBriefProjectRef]
    public var parent: TaskBriefRelationRef?
    public var children: [TaskBriefRelationRef]
    public var milestones: [MilestoneRecord]
    public var recentCheckpoints: [CheckpointRecord]
    public var unreadInbox: [InboxMessage]
    public var activeLists: [TaskBriefListSummary]
    public var openTodos: [TodoRecord]
    /// AI-safe summaries only — NEVER contains secret plaintext values.
    public var availableSecrets: [EphemeralConfigSummary]
    public var activeSegmentIndex: Int
    public var lastHandoffNote: String?
    public var lastHandoff: StructuredHandoff?
    public var lastHandoffSource: String?

    public init(
        task: TaskRecord,
        taskDir: String,
        readmeExcerpt: String,
        project: TaskBriefProjectRef?,
        secondaryProjects: [TaskBriefProjectRef] = [],
        parent: TaskBriefRelationRef?,
        children: [TaskBriefRelationRef],
        milestones: [MilestoneRecord],
        recentCheckpoints: [CheckpointRecord],
        unreadInbox: [InboxMessage],
        activeLists: [TaskBriefListSummary],
        openTodos: [TodoRecord],
        availableSecrets: [EphemeralConfigSummary],
        activeSegmentIndex: Int,
        lastHandoffNote: String?,
        lastHandoff: StructuredHandoff?,
        lastHandoffSource: String?
    ) {
        self.task = task
        self.taskDir = taskDir
        self.readmeExcerpt = readmeExcerpt
        self.project = project
        self.secondaryProjects = secondaryProjects
        self.parent = parent
        self.children = children
        self.milestones = milestones
        self.recentCheckpoints = recentCheckpoints
        self.unreadInbox = unreadInbox
        self.activeLists = activeLists
        self.openTodos = openTodos
        self.availableSecrets = availableSecrets
        self.activeSegmentIndex = activeSegmentIndex
        self.lastHandoffNote = lastHandoffNote
        self.lastHandoff = lastHandoff
        self.lastHandoffSource = lastHandoffSource
    }

    enum CodingKeys: String, CodingKey {
        case task
        case taskDir = "task_dir"
        case readmeExcerpt = "readme_excerpt"
        case project
        case secondaryProjects = "secondary_projects"
        case parent
        case children
        case milestones
        case recentCheckpoints = "recent_checkpoints"
        case unreadInbox = "unread_inbox"
        case activeLists = "active_lists"
        case openTodos = "open_todos"
        case availableSecrets = "available_secrets"
        case activeSegmentIndex = "active_segment_index"
        case lastHandoffNote = "last_handoff_note"
        case lastHandoff = "last_handoff"
        case lastHandoffSource = "last_handoff_source"
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        task = try c.decode(TaskRecord.self, forKey: .task)
        taskDir = try c.decode(String.self, forKey: .taskDir)
        readmeExcerpt = try c.decode(String.self, forKey: .readmeExcerpt)
        project = try c.decodeIfPresent(TaskBriefProjectRef.self, forKey: .project)
        secondaryProjects = try c.decodeIfPresent([TaskBriefProjectRef].self, forKey: .secondaryProjects) ?? []
        parent = try c.decodeIfPresent(TaskBriefRelationRef.self, forKey: .parent)
        children = try c.decode([TaskBriefRelationRef].self, forKey: .children)
        milestones = try c.decode([MilestoneRecord].self, forKey: .milestones)
        recentCheckpoints = try c.decode([CheckpointRecord].self, forKey: .recentCheckpoints)
        unreadInbox = try c.decode([InboxMessage].self, forKey: .unreadInbox)
        activeLists = try c.decode([TaskBriefListSummary].self, forKey: .activeLists)
        openTodos = try c.decode([TodoRecord].self, forKey: .openTodos)
        availableSecrets = try c.decode([EphemeralConfigSummary].self, forKey: .availableSecrets)
        activeSegmentIndex = try c.decode(Int.self, forKey: .activeSegmentIndex)
        lastHandoffNote = try c.decodeIfPresent(String.self, forKey: .lastHandoffNote)
        lastHandoff = try c.decodeIfPresent(StructuredHandoff.self, forKey: .lastHandoff)
        lastHandoffSource = try c.decodeIfPresent(String.self, forKey: .lastHandoffSource)
    }
}
