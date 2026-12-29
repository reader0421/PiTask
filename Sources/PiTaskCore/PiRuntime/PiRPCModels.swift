import Foundation

// MARK: - Stream Runtime State

public enum TaskStreamStatus: Sendable, Equatable {
    case stopped
    case idle
    case running
    case waitingInput
    case relaying
    case error(String)

    public var isBusy: Bool {
        switch self {
        case .running, .waitingInput, .relaying:
            return true
        case .stopped, .idle, .error:
            return false
        }
    }
}

public enum ThinkingLevel: String, Codable, Sendable, CaseIterable {
    case off
    case minimal
    case low
    case medium
    case high
    case xhigh
}

// MARK: - Structured Relay Handoff Payload

public struct StructuredHandoff: Codable, Sendable, Equatable {
    public var currentState: String
    public var nextAction: String
    public var blockers: [String]
    public var openQuestions: [String]
    public var keyRefs: [String]

    public init(
        currentState: String,
        nextAction: String,
        blockers: [String] = [],
        openQuestions: [String] = [],
        keyRefs: [String] = []
    ) {
        self.currentState = currentState
        self.nextAction = nextAction
        self.blockers = blockers
        self.openQuestions = openQuestions
        self.keyRefs = keyRefs
    }

    enum CodingKeys: String, CodingKey {
        case currentState = "current_state"
        case nextAction = "next_action"
        case blockers
        case openQuestions = "open_questions"
        case keyRefs = "key_refs"
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.currentState = try c.decodeIfPresent(String.self, forKey: .currentState) ?? ""
        self.nextAction = try c.decodeIfPresent(String.self, forKey: .nextAction) ?? ""
        self.blockers = try c.decodeIfPresent([String].self, forKey: .blockers) ?? []
        self.openQuestions = try c.decodeIfPresent([String].self, forKey: .openQuestions) ?? []
        self.keyRefs = try c.decodeIfPresent([String].self, forKey: .keyRefs) ?? []
    }

    public var summaryText: String {
        var parts: [String] = []
        let cs = currentState.trimmingCharacters(in: .whitespacesAndNewlines)
        let na = nextAction.trimmingCharacters(in: .whitespacesAndNewlines)
        if !cs.isEmpty { parts.append(cs) }
        if !na.isEmpty { parts.append("Next: \(na)") }
        return parts.joined(separator: " | ")
    }

    public var formattedMarkdown: String {
        var lines: [String] = []
        let cs = currentState.trimmingCharacters(in: .whitespacesAndNewlines)
        let na = nextAction.trimmingCharacters(in: .whitespacesAndNewlines)
        if !cs.isEmpty { lines.append("- Current state: \(cs)") }
        if !na.isEmpty { lines.append("- Next action: \(na)") }
        if !blockers.isEmpty {
            lines.append("- Blockers: " + blockers.joined(separator: "; "))
        }
        if !openQuestions.isEmpty {
            lines.append("- Open questions: " + openQuestions.joined(separator: "; "))
        }
        if !keyRefs.isEmpty {
            lines.append("- Key refs: " + keyRefs.joined(separator: ", "))
        }
        return lines.joined(separator: "\n")
    }
}

// MARK: - Segmented Stream Index Record (`task_stream_segments`)

public struct StreamSegmentRecord: Codable, Sendable, Equatable, Identifiable {
    public var id: Int64
    public var taskId: String
    public var segmentIndex: Int
    public var jsonlPath: String
    public var relayReason: String
    public var handoffNote: String
    public var handoffJson: String
    public var handoffSource: String
    public var tokensBeforeRelay: Int
    public var provider: String
    public var modelId: String
    public var runtimeKind: AgentRuntimeKind
    public var externalSessionId: String
    public var isActive: Bool
    public var createdAt: String
    public var sealedAt: String?

    public init(
        id: Int64,
        taskId: String,
        segmentIndex: Int,
        jsonlPath: String,
        relayReason: String,
        handoffNote: String,
        handoffJson: String = "",
        handoffSource: String = "",
        tokensBeforeRelay: Int,
        provider: String,
        modelId: String,
        runtimeKind: AgentRuntimeKind = .pi,
        externalSessionId: String = "",
        isActive: Bool,
        createdAt: String,
        sealedAt: String?
    ) {
        self.id = id
        self.taskId = taskId
        self.segmentIndex = segmentIndex
        self.jsonlPath = jsonlPath
        self.relayReason = relayReason
        self.handoffNote = handoffNote
        self.handoffJson = handoffJson
        self.handoffSource = handoffSource
        self.tokensBeforeRelay = tokensBeforeRelay
        self.provider = provider
        self.modelId = modelId
        self.runtimeKind = runtimeKind
        self.externalSessionId = externalSessionId
        self.isActive = isActive
        self.createdAt = createdAt
        self.sealedAt = sealedAt
    }

    public var parsedHandoff: StructuredHandoff? {
        guard !handoffJson.isEmpty,
              let data = handoffJson.data(using: .utf8)
        else { return nil }
        return try? JSONDecoder().decode(StructuredHandoff.self, from: data)
    }

    enum CodingKeys: String, CodingKey {
        case id
        case taskId = "task_id"
        case segmentIndex = "segment_index"
        case jsonlPath = "jsonl_path"
        case relayReason = "relay_reason"
        case handoffNote = "handoff_note"
        case handoffJson = "handoff_json"
        case handoffSource = "handoff_source"
        case tokensBeforeRelay = "tokens_before_relay"
        case provider
        case modelId = "model_id"
        case runtimeKind = "runtime_kind"
        case externalSessionId = "external_session_id"
        case isActive = "is_active"
        case createdAt = "created_at"
        case sealedAt = "sealed_at"
    }
}

// MARK: - Multimodal Image Content (Pi RPC `ImageContent`)

public struct PiImageContent: Codable, Sendable, Equatable, Identifiable {
    public var id: String
    public var data: String
    public var mimeType: String
    public var filePath: String?
    public var fileName: String?

    public init(
        id: String = UUID().uuidString,
        data: String,
        mimeType: String,
        filePath: String? = nil,
        fileName: String? = nil
    ) {
        self.id = id
        self.data = data
        self.mimeType = mimeType
        self.filePath = filePath
        self.fileName = fileName
    }

    public func toRPCJSON() -> JSONValue {
        .object([
            "type": .string("image"),
            "data": .string(data),
            "mimeType": .string(mimeType),
        ])
    }
}

// MARK: - Unified Spliced Timeline Items (One Task, One Stream)

public enum StreamTimelineEntry: Sendable, Equatable, Identifiable {
    case message(id: String, segmentIndex: Int, role: String, text: String, thinking: String, images: [PiImageContent], timestamp: String)
    case toolActivity(id: String, segmentIndex: Int, toolName: String, summary: String, isPiTaskTool: Bool, isError: Bool, images: [PiImageContent], timestamp: String)
    case relayDivider(
        id: String,
        segmentIndex: Int,
        relayReason: String,
        handoffNote: String,
        handoff: StructuredHandoff?,
        handoffSource: String,
        injectedContextPreview: String,
        sealedAt: String
    )
    case compactionDivider(id: String, segmentIndex: Int, summary: String, timestamp: String)

    public var id: String {
        switch self {
        case let .message(id, _, _, _, _, _, _): return id
        case let .toolActivity(id, _, _, _, _, _, _, _): return id
        case let .relayDivider(id, _, _, _, _, _, _, _): return id
        case let .compactionDivider(id, _, _, _): return id
        }
    }
}

// MARK: - Conversation History Search & Read Models

public struct HistorySearchHit: Codable, Sendable, Equatable {
    public var segment: Int
    public var entryId: String
    public var timestamp: String
    public var role: String
    public var tool: String?
    public var visibleToModel: Bool
    public var snippet: String

    enum CodingKeys: String, CodingKey {
        case segment
        case entryId = "entry_id"
        case timestamp
        case role
        case tool
        case visibleToModel = "visible_to_model"
        case snippet
    }
}

public struct HistorySearchResult: Codable, Sendable, Equatable {
    public var totalHits: Int
    public var hits: [HistorySearchHit]
    public var expanded: [HistoryReadResult]?

    enum CodingKeys: String, CodingKey {
        case totalHits = "total_hits"
        case hits
        case expanded
    }

    public init(totalHits: Int, hits: [HistorySearchHit], expanded: [HistoryReadResult]? = nil) {
        self.totalHits = totalHits
        self.hits = hits
        self.expanded = expanded
    }
}

public struct HistoryReadEntry: Codable, Sendable, Equatable {
    public var segment: Int
    public var entryId: String
    public var timestamp: String
    public var role: String
    public var tool: String?
    public var visibleToModel: Bool
    public var content: String
    public var truncated: Bool

    enum CodingKeys: String, CodingKey {
        case segment
        case entryId = "entry_id"
        case timestamp
        case role
        case tool
        case visibleToModel = "visible_to_model"
        case content
        case truncated
    }
}

public struct HistoryReadResult: Codable, Sendable, Equatable {
    public var segment: Int
    public var targetEntryId: String
    public var entries: [HistoryReadEntry]

    enum CodingKeys: String, CodingKey {
        case segment
        case targetEntryId = "target_entry_id"
        case entries
    }
}

// MARK: - Extension UI Request & Response

public struct ExtensionUIRequest: Codable, Sendable, Equatable, Identifiable {
    public var id: String
    public var method: String       // confirm | select | input | editor | notify | setStatus
    public var title: String?
    public var message: String?
    public var options: [String]?
    public var placeholder: String?
    public var prefill: String?
    public var statusText: String?
    public var notifyType: String? = nil

    public init(
        id: String,
        method: String,
        title: String? = nil,
        message: String? = nil,
        options: [String]? = nil,
        placeholder: String? = nil,
        prefill: String? = nil,
        statusText: String? = nil,
        notifyType: String? = nil
    ) {
        self.id = id
        self.method = method
        self.title = title
        self.message = message
        self.options = options
        self.placeholder = placeholder
        self.prefill = prefill
        self.statusText = statusText
        self.notifyType = notifyType
    }

    public var isBlocking: Bool {
        switch method {
        case "confirm", "select", "input", "editor", "permission_actions":
            return true
        default:
            return false
        }
    }
}

public struct ExtensionUIResponse: Sendable, Equatable {
    public var id: String
    public var value: String?
    public var confirmed: Bool?
    public var cancelled: Bool

    public init(id: String, value: String? = nil, confirmed: Bool? = nil, cancelled: Bool = false) {
        self.id = id
        self.value = value
        self.confirmed = confirmed
        self.cancelled = cancelled
    }

    public func toJSONObject() -> [String: JSONValue] {
        var obj: [String: JSONValue] = [
            "type": .string("extension_ui_response"),
            "id": .string(id),
        ]
        if cancelled {
            obj["cancelled"] = .bool(true)
        } else if let confirmed {
            obj["confirmed"] = .bool(confirmed)
        } else if let value {
            obj["value"] = .string(value)
        }
        return obj
    }
}

// MARK: - RPC Response & State Snapshot

public struct PiRPCResponse: Sendable, Equatable {
    public var id: String?
    public var command: String
    public var success: Bool
    public var data: JSONValue?
    public var error: String?
}

public struct PiUsageSnapshot: Codable, Sendable, Equatable {
    public var inputTokens: Int
    public var outputTokens: Int
    public var totalTokens: Int

    public init(inputTokens: Int = 0, outputTokens: Int = 0, totalTokens: Int = 0) {
        self.inputTokens = inputTokens
        self.outputTokens = outputTokens
        self.totalTokens = totalTokens
    }
}

// MARK: - Queued Follow-Up Message

public struct QueuedFollowUp: Codable, Sendable, Equatable, Identifiable {
    public var id: String
    public var message: String
    public var images: [PiImageContent]
    public var createdAt: String

    public init(
        id: String = UUID().uuidString,
        message: String,
        images: [PiImageContent] = [],
        createdAt: String = ISO8601Clock.nowString()
    ) {
        self.id = id
        self.message = message
        self.images = images
        self.createdAt = createdAt
    }
}

// MARK: - Broadcast Runtime Events

public enum PiRuntimeEvent: Sendable, Equatable {
    case statusChanged(taskId: String, status: TaskStreamStatus)
    case deltaBatch(taskId: String, batch: CoalescedDeltaBatch)
    case messageCompleted(taskId: String, role: String, text: String, thinking: String, images: [PiImageContent] = [], usage: PiUsageSnapshot?)
    case toolStarted(taskId: String, toolCallId: String, toolName: String, isPiTaskTool: Bool)
    case toolCompleted(taskId: String, toolCallId: String, toolName: String, isPiTaskTool: Bool, isError: Bool, resultText: String, images: [PiImageContent])
    case turnEnded(taskId: String, projectId: String)
    case agentEnded(taskId: String, projectId: String, finalText: String, failure: String?)
    case compactionChanged(taskId: String, active: Bool)
    case retrying(taskId: String, attempt: Int, maximum: Int)
    case followUpQueueChanged(taskId: String, items: [QueuedFollowUp])
    case uiRequest(taskId: String, request: ExtensionUIRequest)
    case uiRequestResolved(taskId: String, requestId: String)
    case relayCompleted(taskId: String, newSegment: StreamSegmentRecord)
    case wakeDispatched(
        taskId: String,
        mode: String,
        unreadCount: Int,
        sourceKind: String = "passive_inbox",
        collabBaseline: TaskCollabWakeBaseline? = nil
    )
    case wakeCircuitBreakerTripped(taskId: String, countLastHour: Int, limit: Int)
    case processExited(taskId: String, exitCode: Int32)
    case stderrLine(taskId: String, line: String)
}

/// Optional launch override for deterministic Mock Pi RPC testing.
public struct PiLaunchOverride: Sendable {
    public var executablePath: String
    public var argumentsBuilder: @Sendable (_ sessionPath: String, _ extensionPath: String?) -> [String]

    public init(
        executablePath: String,
        argumentsBuilder: @escaping @Sendable (_ sessionPath: String, _ extensionPath: String?) -> [String]
    ) {
        self.executablePath = executablePath
        self.argumentsBuilder = argumentsBuilder
    }
}

public struct PiModelInfo: Codable, Sendable, Equatable, Identifiable, Hashable {
    public var provider: String
    public var modelId: String
    public var name: String
    public var reasoning: Bool
    public var contextWindow: Int

    public var id: String { "\(provider)/\(modelId)" }

    public init(
        provider: String,
        modelId: String,
        name: String,
        reasoning: Bool = false,
        contextWindow: Int = 0
    ) {
        self.provider = provider
        self.modelId = modelId
        self.name = name
        self.reasoning = reasoning
        self.contextWindow = contextWindow
    }

    public var contextWindowLabel: String? {
        guard contextWindow > 0 else { return nil }
        if contextWindow >= 1_000_000 {
            let m = Double(contextWindow) / 1_000_000.0
            return String(format: "%.1fM", m).replacingOccurrences(of: ".0M", with: "M")
        }
        return "\(contextWindow / 1000)K"
    }
}

public struct PiCommandInfo: Codable, Sendable, Equatable, Identifiable, Hashable {
    public var name: String
    public var description: String
    public var source: String

    public var id: String { "\(source):\(name)" }

    public init(name: String, description: String, source: String) {
        self.name = name
        self.description = description
        self.source = source
    }
}

public struct TaskCumulativeUsageStats: Codable, Sendable, Equatable {
    public var segmentCount: Int
    public var userMessages: Int
    public var toolCalls: Int
    public var compactionCount: Int
    public var inputTokens: Int
    public var outputTokens: Int
    public var cacheReadTokens: Int
    public var cacheWriteTokens: Int
    public var totalTokens: Int
    public var cost: Double

    public init(
        segmentCount: Int = 0,
        userMessages: Int = 0,
        toolCalls: Int = 0,
        compactionCount: Int = 0,
        inputTokens: Int = 0,
        outputTokens: Int = 0,
        cacheReadTokens: Int = 0,
        cacheWriteTokens: Int = 0,
        totalTokens: Int = 0,
        cost: Double = 0
    ) {
        self.segmentCount = segmentCount
        self.userMessages = userMessages
        self.toolCalls = toolCalls
        self.compactionCount = compactionCount
        self.inputTokens = inputTokens
        self.outputTokens = outputTokens
        self.cacheReadTokens = cacheReadTokens
        self.cacheWriteTokens = cacheWriteTokens
        self.totalTokens = totalTokens
        self.cost = cost
    }

    public var cacheHitRate: Double? {
        let denom = inputTokens + cacheReadTokens
        guard denom > 0, cacheReadTokens > 0 else { return nil }
        return Double(cacheReadTokens) / Double(denom) * 100.0
    }
}

public struct PiSessionStats: Sendable, Equatable {
    public var userMessages: Int
    public var assistantMessages: Int
    public var toolCalls: Int
    public var totalMessages: Int
    public var inputTokens: Int
    public var outputTokens: Int
    public var cacheReadTokens: Int
    public var cacheWriteTokens: Int
    public var totalTokens: Int
    public var cost: Double
    public var contextTokens: Int
    public var contextWindow: Int
    public var contextPercent: Double
    public var compactionCountSinceRelay: Int
    public var segmentStartedAt: String
    public var taskTotal: TaskCumulativeUsageStats?

    public init(
        userMessages: Int = 0,
        assistantMessages: Int = 0,
        toolCalls: Int = 0,
        totalMessages: Int = 0,
        inputTokens: Int = 0,
        outputTokens: Int = 0,
        cacheReadTokens: Int = 0,
        cacheWriteTokens: Int = 0,
        totalTokens: Int = 0,
        cost: Double = 0,
        contextTokens: Int = 0,
        contextWindow: Int = 0,
        contextPercent: Double = 0,
        compactionCountSinceRelay: Int = 0,
        segmentStartedAt: String = "",
        taskTotal: TaskCumulativeUsageStats? = nil
    ) {
        self.userMessages = userMessages
        self.assistantMessages = assistantMessages
        self.toolCalls = toolCalls
        self.totalMessages = totalMessages
        self.inputTokens = inputTokens
        self.outputTokens = outputTokens
        self.cacheReadTokens = cacheReadTokens
        self.cacheWriteTokens = cacheWriteTokens
        self.totalTokens = totalTokens
        self.cost = cost
        self.contextTokens = contextTokens
        self.contextWindow = contextWindow
        self.contextPercent = contextPercent
        self.compactionCountSinceRelay = compactionCountSinceRelay
        self.segmentStartedAt = segmentStartedAt
        self.taskTotal = taskTotal
    }

    /// True when the active segment has been compacted 5+ times since the last Structured Relay.
    public var recommendsStructuredRelay: Bool {
        compactionCountSinceRelay >= 5
    }

    public var cacheHitRate: Double? {
        let denom = inputTokens + cacheReadTokens
        guard denom > 0 else { return nil }
        return Double(cacheReadTokens) / Double(denom) * 100.0
    }
}

public struct PiSessionStateSnapshot: Sendable, Equatable {
    public var provider: String
    public var modelId: String
    public var modelName: String
    public var thinkingLevel: ThinkingLevel
    public var contextWindow: Int
    public var autoCompactionEnabled: Bool
    public var isCompacting: Bool

    public init(
        provider: String = "",
        modelId: String = "",
        modelName: String = "",
        thinkingLevel: ThinkingLevel = .medium,
        contextWindow: Int = 0,
        autoCompactionEnabled: Bool = true,
        isCompacting: Bool = false
    ) {
        self.provider = provider
        self.modelId = modelId
        self.modelName = modelName
        self.thinkingLevel = thinkingLevel
        self.contextWindow = contextWindow
        self.autoCompactionEnabled = autoCompactionEnabled
        self.isCompacting = isCompacting
    }
}
