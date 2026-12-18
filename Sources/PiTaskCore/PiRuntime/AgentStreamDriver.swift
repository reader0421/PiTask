import Foundation

/// Test/integration hook for overriding how an ACP subprocess is launched.
public struct ACPLaunchOverride: Sendable {
    public let executablePath: String
    public let argumentsBuilder: @Sendable (_ cwd: String, _ additionalDirs: [String]) -> [String]

    public init(
        executablePath: String,
        argumentsBuilder: @escaping @Sendable (_ cwd: String, _ additionalDirs: [String]) -> [String]
    ) {
        self.executablePath = executablePath
        self.argumentsBuilder = argumentsBuilder
    }
}

/// Captured handoff state returned by a driver before rotating segments or switching runtimes.
public struct RelayFlushCapture: Sendable, Equatable {
    public var handoffNote: String
    public var handoffJson: String
    public var handoffSource: String
    public var tokensBeforeRelay: Int
    public var provider: String
    public var modelId: String

    public init(
        handoffNote: String = "",
        handoffJson: String = "",
        handoffSource: String = "",
        tokensBeforeRelay: Int = 0,
        provider: String = "",
        modelId: String = ""
    ) {
        self.handoffNote = handoffNote
        self.handoffJson = handoffJson
        self.handoffSource = handoffSource
        self.tokensBeforeRelay = tokensBeforeRelay
        self.provider = provider
        self.modelId = modelId
    }
}

/// Unified runtime driver protocol implemented by first-party structured stdio runtimes:
/// - `PiTaskStreamSession` (`pi --mode rpc`)
/// - `ACPStreamSession` (`agy acp --stdio`)
/// - Future: `CodexAppServerSession` (`codex app-server`)
public protocol AgentStreamDriver: Actor, Sendable {
    nonisolated var taskId: String { get }
    nonisolated var runtimeKind: AgentRuntimeKind { get }
    nonisolated var supportsMidTurnSteer: Bool { get }
    var status: TaskStreamStatus { get }
    var lastProvider: String { get }
    var lastModelId: String { get }
    var lastAssistantText: String { get }
    var pendingUIRequests: [String: ExtensionUIRequest] { get }

    func startIfNeeded() async throws
    func stop() async
    func retire() async
    func retireTemporarySession() async throws

    @discardableResult
    func prompt(_ message: String, images: [PiImageContent]) async throws -> PiRPCResponse
    @discardableResult
    func steer(_ message: String, images: [PiImageContent]) async throws -> PiRPCResponse
    @discardableResult
    func followUp(_ message: String, images: [PiImageContent]) async throws -> PiRPCResponse
    @discardableResult
    func abort() async throws -> PiRPCResponse
    func getState() async throws -> PiRPCResponse
    @discardableResult
    func setModel(provider: String, modelId: String) async throws -> PiRPCResponse
    @discardableResult
    func setThinkingLevel(_ level: ThinkingLevel) async throws -> PiRPCResponse
    func getStateSnapshot() async throws -> PiSessionStateSnapshot
    func getAvailableModels() async throws -> [PiModelInfo]
    func getCommands() async throws -> [PiCommandInfo]
    func compact(customInstructions: String?) async throws -> PiRPCResponse
    func setAutoCompaction(_ enabled: Bool) async throws -> PiRPCResponse
    func getSessionStats() async throws -> PiSessionStats
    func respondToUIRequest(_ response: ExtensionUIResponse) async throws
    func flushForCrossEngineRelay() async throws -> RelayFlushCapture
    func performFlushThenRelay(
        reason: String,
        skipFlushPrompt: Bool
    ) async throws -> StreamSegmentRecord
    func ingestSidebandMCPToolResult(
        callId: String,
        toolName: String,
        isError: Bool,
        resultJson: String
    ) async
    func getPermissionMode() async -> ACPPermissionMode?
    func setPermissionMode(_ mode: ACPPermissionMode) async throws
    func queuedFollowUps() async -> [QueuedFollowUp]
    @discardableResult
    func cancelQueuedFollowUp(id: String) async -> QueuedFollowUp?
}

public extension AgentStreamDriver {
    @discardableResult
    func prompt(_ message: String) async throws -> PiRPCResponse {
        try await prompt(message, images: [])
    }

    @discardableResult
    func steer(_ message: String) async throws -> PiRPCResponse {
        try await steer(message, images: [])
    }

    @discardableResult
    func followUp(_ message: String) async throws -> PiRPCResponse {
        try await followUp(message, images: [])
    }

    func compact() async throws -> PiRPCResponse {
        try await compact(customInstructions: nil)
    }

    func performFlushThenRelay(
        reason: String = "manual_relay",
        skipFlushPrompt: Bool = false
    ) async throws -> StreamSegmentRecord {
        try await performFlushThenRelay(reason: reason, skipFlushPrompt: skipFlushPrompt)
    }

    func ingestSidebandMCPToolResult(
        callId: String,
        toolName: String,
        isError: Bool,
        resultJson: String
    ) async {}

    func getPermissionMode() async -> ACPPermissionMode? { nil }

    func setPermissionMode(_ mode: ACPPermissionMode) async throws {}

    func queuedFollowUps() async -> [QueuedFollowUp] { [] }

    @discardableResult
    func cancelQueuedFollowUp(id: String) async -> QueuedFollowUp? { nil }
}
