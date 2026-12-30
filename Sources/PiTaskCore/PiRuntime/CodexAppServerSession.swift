import Darwin
import Foundation

/// Manages a single Task or Temporary Session backed by OpenAI's official first-party
/// Codex structured stdio JSON-RPC server (`codex app-server --stdio`).
///
/// Design invariants:
/// - Strict `0x0A` byte framing via `ByteLineSplitter` + FIFO `AsyncStream<Data>` reader tasks.
/// - 30fps streaming delta coalescing via `DeltaCoalescer`.
/// - Physical isolation: subprocess `cwd` is always the task/session directory; bound repo paths
///   and task log dirs are explicitly granted via `sandboxPolicy.writableRoots`.
/// - Host-scoped MCP injection: passes `-c mcp_servers.pitask_scoped.*` CLI overrides so
///   `pitask mcp --task <taskId>` (or `--session <sessionId>`) runs in-process with `pitask.sock`
///   sideband capsule relay.
/// - Honest persistence: events are persisted locally as `pitask_codex_event` JSONL lines inside
///   `streams/<task-id>/segment-NNNN.jsonl`.
public actor CodexAppServerSession: AgentStreamDriver {
    public nonisolated let taskId: String
    public nonisolated let projectId: String
    public nonisolated let isTemporary: Bool
    public nonisolated let runtimeKind: AgentRuntimeKind = .codexAppServer
    public nonisolated let supportsMidTurnSteer: Bool = true

    public nonisolated let taskWorkingDirectory: URL
    public nonisolated let additionalDirectories: [String]
    public nonisolated let paths: PiTaskPaths
    public nonisolated let segmentStore: StreamSegmentStore

    private let codexBinary: String
    private let autoApprovePermissions: Bool
    private let autoWakeMaxTurns: Int
    private let pitaskBinPath: String?
    private let initialSystemPromptAppend: String?
    private let initialLaunchOptions: TaskLaunchOptions?
    private let launchOverride: ACPLaunchOverride?
    private let onEvent: @Sendable (PiRuntimeEvent) async -> Void

    private var process: Process?
    private var stdinHandle: FileHandle?
    private var stdoutPipe: Pipe?
    private var stderrPipe: Pipe?
    private var stdoutReaderTask: Task<Void, Never>?
    private var stderrReaderTask: Task<Void, Never>?
    private var stdoutSplitter = ByteLineSplitter()
    private var stderrTail = ""
    private var deltaCoalescer: DeltaCoalescer?

    public static let persistentRuleOptionLabel = "Allow always (rule)"

    private enum PendingServerRequestKind: Sendable {
        case commandApproval(proposedAmendment: [String]?, whitelistPrefix: String?)
        case fileChangeApproval
        case permissionsApproval(JSONValue)
        case mcpElicitation
        case userInput(questionIds: [String])
    }

    private var nextRequestId: Int = 1
    private var pendingRPCRequests: [Int: CheckedContinuation<JSONValue, Error>] = [:]
    private var pendingTurnCompletions: [String: CheckedContinuation<TurnCompletionOutcome, Error>] = [:]
    private var pendingApprovals: [String: (
        rpcId: JSONValue,
        kind: PendingServerRequestKind,
        rememberMCPToolKey: String?
    )] = [:]
    private var sessionApprovedMCPTools = Set<String>()

    public private(set) var status: TaskStreamStatus = .stopped
    public private(set) var currentSegment: StreamSegmentRecord?
    public private(set) var lastAssistantText: String = ""
    public private(set) var pendingUIRequests: [String: ExtensionUIRequest] = [:]
    public var lastProvider: String { currentModelId.isEmpty ? "" : "openai" }
    public var lastModelId: String { currentModelId }
    private var retired = false
    private var stopping: Task<Void, Never>?
    private var startupTask: Task<Void, Error>?

    // Negotiated Codex app-server state
    private var threadId: String?
    private var activeTurnId: String?
    private var needsInitialPromptContextFallback = false
    private var currentModelId: String = ""
    private var defaultCodexModelId: String = ""
    private var currentThinkingLevel: ThinkingLevel = .medium
    private var currentPermissionMode: ACPPermissionMode
    private var desiredPermissionMode: ACPPermissionMode
    private var availableModels: [PiModelInfo] = []
    private var modelSupportedEfforts: [String: [ThinkingLevel]] = [:]
    private var modelContextWindows: [String: Int] = [:]
    private var lastUsage: PiUsageSnapshot?
    private var lastContextTokens: Int = 0
    private var lastContextWindow: Int = 0
    private var segmentInputTokens: Int = 0
    private var segmentCacheReadTokens: Int = 0
    private var segmentCacheWriteTokens: Int = 0
    private var segmentOutputTokens: Int = 0
    private var segmentTotalTokens: Int = 0
    private var persistedSegmentInputTokens: Int = 0
    private var persistedSegmentCacheReadTokens: Int = 0
    private var persistedSegmentCacheWriteTokens: Int = 0
    private var persistedSegmentOutputTokens: Int = 0
    private var persistedSegmentTotalTokens: Int = 0
    private var unpersistedInputTokens: Int = 0
    private var unpersistedCacheReadTokens: Int = 0
    private var unpersistedCacheWriteTokens: Int = 0
    private var unpersistedOutputTokens: Int = 0
    private var unpersistedTotalTokens: Int = 0
    private var lastCodexTotalTokens: (input: Int, cacheRead: Int, cacheWrite: Int, output: Int, total: Int)?
    private var lastTurnFailure: String?

    // Active turn accumulation & sideband MCP correlation
    private var turnTextBuffer = ""
    private var turnThinkingBuffer = ""
    private var turnStreamedText = false
    private var activeToolNames: [String: String] = [:]
    private var activeToolSummaries: [String: String] = [:]
    private var pendingToolCallIds = Set<String>()
    private var pendingToolCallOrder: [String] = []
    private var sidebandHandledCallIds: [String: (isError: Bool, summary: String)] = [:]
    private var recentlyCompletedPiTaskCalls: [(callId: String, toolName: String, at: Date)] = []
    private var unmatchedSidebandResults: [(callId: String, toolName: String, isError: Bool, resultJson: String, at: Date)] = []
    private var queuedFollowUps: [QueuedFollowUp] = []
    private var isAutoWakeTurn = false
    private var isAutoWakeGraceTurn = false
    private var inExternalToolWave = false
    private var lastExternalToolCompletedAt: ContinuousClock.Instant?
    private var explorationTurnsInCurrentWake = 0
    private var externalToolCallsInCurrentWake = 0
    private var autoWakeLimitCancelled = false

    private struct TurnCompletionOutcome: Sendable {
        let status: String
        let errorMessage: String?
    }

    public init(
        taskId: String,
        projectId: String = "",
        isTemporary: Bool = false,
        taskWorkingDirectory: URL,
        additionalDirectories: [String] = [],
        paths: PiTaskPaths,
        segmentStore: StreamSegmentStore,
        codexBinary: String = "codex",
        autoApprovePermissions: Bool = false,
        defaultPermissionMode: ACPPermissionMode = .auto,
        autoWakeMaxTurns: Int = 30,
        pitaskBinPath: String? = nil,
        initialSystemPromptAppend: String? = nil,
        initialLaunchOptions: TaskLaunchOptions? = nil,
        launchOverride: ACPLaunchOverride? = nil,
        onEvent: @escaping @Sendable (PiRuntimeEvent) async -> Void
    ) {
        self.taskId = taskId
        self.projectId = projectId
        self.isTemporary = isTemporary
        self.taskWorkingDirectory = taskWorkingDirectory
        self.additionalDirectories = additionalDirectories
        self.paths = paths
        self.segmentStore = segmentStore
        self.codexBinary = codexBinary
        self.autoApprovePermissions = autoApprovePermissions
        self.currentPermissionMode = defaultPermissionMode
        self.desiredPermissionMode = defaultPermissionMode
        self.autoWakeMaxTurns = autoWakeMaxTurns
        self.pitaskBinPath = pitaskBinPath
        self.initialSystemPromptAppend = initialSystemPromptAppend
        self.initialLaunchOptions = initialLaunchOptions
        self.launchOverride = launchOverride
        self.onEvent = onEvent
    }

    // MARK: - Lifecycle

    public func retire() async {
        retired = true
        await stop()
    }

    public func retireTemporarySession() async throws {
        guard isTemporary, !status.isBusy, pendingApprovals.isEmpty else {
            throw PiTaskError.conflict("Session still has work in progress")
        }
        retired = true
        await stop()
    }

    public func startIfNeeded() async throws {
        try Task.checkCancellation()
        guard stopping == nil else { throw PiTaskError.conflict("Session is stopping") }
        guard !retired else { throw PiTaskError.conflict("Session has closed") }
        if let process, process.isRunning, threadId != nil {
            return
        }
        if let existing = startupTask {
            try await existing.value
            return
        }
        let task = Task {
            try await self.startProcessAndHandshake()
        }
        startupTask = task
        do {
            try await task.value
            startupTask = nil
        } catch {
            startupTask = nil
            throw error
        }
    }

    private func startProcessAndHandshake() async throws {
        let segment = try segmentStore.ensureActiveSegment(taskId: taskId, runtime: .codexAppServer)
        self.currentSegment = segment
        try FileManager.default.createDirectory(at: taskWorkingDirectory, withIntermediateDirectories: true)

        let proc = Process()
        proc.currentDirectoryURL = taskWorkingDirectory

        let resolvedPitaskBin = pitaskBinPath
            ?? ShellEnvironmentResolver.shared.resolveExecutable("pitask")
            ?? "pitask"

        var extraPathDirs: [String] = []
        if resolvedPitaskBin.contains("/") {
            extraPathDirs.append(URL(fileURLWithPath: resolvedPitaskBin).deletingLastPathComponent().path)
        }

        proc.environment = ShellEnvironmentResolver.shared.childEnvironment(
            overrides: [
                "PITASK_DATA_DIR": paths.dataDir.path,
                "PITASK_APP_SUPPORT_DIR": paths.appSupportDir.path,
            ],
            additionalPathDirs: extraPathDirs
        )

        if let launchOverride {
            proc.executableURL = URL(fileURLWithPath: launchOverride.executablePath)
            proc.arguments = launchOverride.argumentsBuilder(taskWorkingDirectory.path, additionalDirectories)
        } else {
            guard let resolvedCodex = ShellEnvironmentResolver.shared.resolveExecutable(codexBinary, additionalPathDirs: extraPathDirs) else {
                throw PiTaskError.notFound("Could not locate `\(codexBinary)` executable in login shell PATH.")
            }
            proc.executableURL = URL(fileURLWithPath: resolvedCodex)
            proc.arguments = buildCodexLaunchArguments(pitaskBin: resolvedPitaskBin)
        }

        let inPipe = Pipe()
        let outPipe = Pipe()
        let errPipe = Pipe()
        proc.standardInput = inPipe
        proc.standardOutput = outPipe
        proc.standardError = errPipe

        self.stdinHandle = inPipe.fileHandleForWriting
        self.stdoutPipe = outPipe
        self.stderrPipe = errPipe
        self.stdoutSplitter = ByteLineSplitter()
        self.stderrTail = ""
        self.threadId = nil
        self.activeTurnId = nil

        let tid = taskId
        let eventCallback = onEvent
        self.deltaCoalescer = DeltaCoalescer(intervalMilliseconds: 33) { batch in
            await eventCallback(.deltaBatch(taskId: tid, batch: batch))
        }

        let (stdoutStream, stdoutContinuation) = AsyncStream<Data>.makeStream()
        let (stderrStream, stderrContinuation) = AsyncStream<Data>.makeStream()

        self.stdoutReaderTask?.cancel()
        self.stderrReaderTask?.cancel()
        self.stdoutReaderTask = Task { [weak self] in
            for await chunk in stdoutStream {
                guard !Task.isCancelled else { return }
                await self?.handleStdoutChunk(chunk)
            }
        }
        self.stderrReaderTask = Task { [weak self] in
            for await chunk in stderrStream {
                guard !Task.isCancelled else { return }
                await self?.handleStderrChunk(chunk)
            }
        }

        outPipe.fileHandleForReading.readabilityHandler = { handle in
            let data = handle.availableData
            if data.isEmpty {
                handle.readabilityHandler = nil
                stdoutContinuation.finish()
            } else {
                stdoutContinuation.yield(data)
            }
        }

        errPipe.fileHandleForReading.readabilityHandler = { handle in
            let data = handle.availableData
            if data.isEmpty {
                handle.readabilityHandler = nil
                stderrContinuation.finish()
            } else {
                stderrContinuation.yield(data)
            }
        }

        proc.terminationHandler = { [weak self] terminated in
            guard let self else { return }
            Task { await self.handleProcessExit(status: terminated.terminationStatus) }
        }

        do {
            try proc.run()
        } catch {
            outPipe.fileHandleForReading.readabilityHandler = nil
            errPipe.fileHandleForReading.readabilityHandler = nil
            stdoutContinuation.finish()
            stderrContinuation.finish()
            stdoutReaderTask?.cancel()
            stderrReaderTask?.cancel()
            stdoutReaderTask = nil
            stderrReaderTask = nil
            throw PiTaskError.processError("Failed to launch Codex app-server: \(error.localizedDescription)")
        }

        self.process = proc

        do {
            // 1. Codex app-server initialize + initialized notification
            _ = try await sendRPCRequest(method: "initialize", params: .object([
                "clientInfo": .object([
                    "name": .string("PiTask"),
                    "version": .string("0.8.0"),
                ]),
                "capabilities": .object([
                    "experimentalApi": .bool(false),
                ]),
            ]))
            try sendNotification(method: "initialized", params: nil)

            // 2. Fetch available models cleanly from Codex
            if let modelListResult = try? await sendRPCRequest(method: "model/list", params: .object([:])) {
                parseModelListResult(modelListResult)
            }

            // 3. Resume existing external thread or start a fresh thread
            if !segment.externalSessionId.isEmpty {
                try await resumeThreadOrFail(externalThreadId: segment.externalSessionId, segment: segment)
            } else {
                try await startNewThread(segment: segment)
            }

            await setStatus(.idle)
        } catch {
            await stop()
            throw error
        }
    }

    private func buildCodexLaunchArguments(pitaskBin: String) -> [String] {
        var args = ["app-server", "--stdio"]
        let mcpArgs: [String]
        let scopeEnvKey: String
        if isTemporary {
            mcpArgs = ["mcp", "--session", taskId]
            scopeEnvKey = "PITASK_SESSION_ID"
        } else {
            mcpArgs = ["mcp", "--task", taskId]
            scopeEnvKey = "PITASK_TASK_ID"
        }
        let encodedArgs = mcpArgs.map(Self.tomlQuote).joined(separator: ",")
        let envPairs: [(String, String)] = [
            ("PITASK_DATA_DIR", paths.dataDir.path),
            ("PITASK_APP_SUPPORT_DIR", paths.appSupportDir.path),
            ("PITASK_RUNTIME", "codex"),
            (scopeEnvKey, taskId),
        ]
        let encodedEnv = envPairs
            .map { "\($0.0)=\(Self.tomlQuote($0.1))" }
            .joined(separator: ",")

        args.append(contentsOf: [
            "-c", "mcp_servers.pitask_scoped.command=\(Self.tomlQuote(pitaskBin))",
            "-c", "mcp_servers.pitask_scoped.args=[\(encodedArgs)]",
            "-c", "mcp_servers.pitask_scoped.enabled=true",
            "-c", "mcp_servers.pitask_scoped.env={\(encodedEnv)}",
        ])
        return args
    }

    private func resetSegmentTokenTracking(seed persisted: TaskCumulativeUsageStats? = nil) {
        persistedSegmentInputTokens = persisted?.inputTokens ?? 0
        persistedSegmentCacheReadTokens = persisted?.cacheReadTokens ?? 0
        persistedSegmentCacheWriteTokens = persisted?.cacheWriteTokens ?? 0
        persistedSegmentOutputTokens = persisted?.outputTokens ?? 0
        persistedSegmentTotalTokens = persisted?.totalTokens ?? 0

        unpersistedInputTokens = 0
        unpersistedCacheReadTokens = 0
        unpersistedCacheWriteTokens = 0
        unpersistedOutputTokens = 0
        unpersistedTotalTokens = 0
        lastCodexTotalTokens = nil

        segmentInputTokens = persistedSegmentInputTokens
        segmentCacheReadTokens = persistedSegmentCacheReadTokens
        segmentCacheWriteTokens = persistedSegmentCacheWriteTokens
        segmentOutputTokens = persistedSegmentOutputTokens
        segmentTotalTokens = persistedSegmentTotalTokens
    }

    private func consumeUnpersistedUsagePayload() -> [String: JSONValue]? {
        guard unpersistedTotalTokens > 0
            || unpersistedInputTokens > 0
            || unpersistedOutputTokens > 0
            || unpersistedCacheReadTokens > 0
            || unpersistedCacheWriteTokens > 0
        else {
            return nil
        }
        let payload: [String: JSONValue] = [
            "input": .number(Double(unpersistedInputTokens)),
            "output": .number(Double(unpersistedOutputTokens)),
            "cacheRead": .number(Double(unpersistedCacheReadTokens)),
            "cacheWrite": .number(Double(unpersistedCacheWriteTokens)),
            "totalTokens": .number(Double(unpersistedTotalTokens)),
        ]
        persistedSegmentInputTokens += unpersistedInputTokens
        persistedSegmentCacheReadTokens += unpersistedCacheReadTokens
        persistedSegmentCacheWriteTokens += unpersistedCacheWriteTokens
        persistedSegmentOutputTokens += unpersistedOutputTokens
        persistedSegmentTotalTokens += unpersistedTotalTokens
        unpersistedInputTokens = 0
        unpersistedCacheReadTokens = 0
        unpersistedCacheWriteTokens = 0
        unpersistedOutputTokens = 0
        unpersistedTotalTokens = 0
        return payload
    }

    private func persistRemainingTurnUsageDelta(to segment: StreamSegmentRecord) {
        guard let leftover = consumeUnpersistedUsagePayload() else { return }
        try? segmentStore.appendACPEvent(
            to: segment,
            kind: "usage_delta",
            id: "usage-\(UUID().uuidString.prefix(8))",
            payload: ["usage": .object(leftover)],
            timestamp: ISO8601Clock.nowString(),
            eventType: "pitask_codex_event"
        )
    }

    private func isCompatibleCodexModel(_ modelId: String) -> Bool {
        let trimmed = modelId.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return false }
        let lower = trimmed.lowercased()
        if lower.hasPrefix("gemini") || lower.hasPrefix("claude") {
            return false
        }
        if !availableModels.isEmpty {
            return availableModels.contains { $0.modelId == trimmed }
        }
        return true
    }

    private func fallbackCodexModelId() -> String {
        if !defaultCodexModelId.isEmpty {
            return defaultCodexModelId
        }
        return availableModels.first?.modelId ?? ""
    }

    private func startNewThread(segment: StreamSegmentRecord) async throws {
        resetSegmentTokenTracking()
        var params: [String: JSONValue] = [
            "cwd": .string(taskWorkingDirectory.path),
            "approvalPolicy": .string(codexApprovalPolicyValue(for: desiredPermissionMode)),
            "sandbox": .string(codexSandboxModeValue(for: desiredPermissionMode)),
            // Persist temporary session threads too so restarting PiTask can `thread/resume` seamlessly.
            "ephemeral": .bool(false),
        ]
        let transcriptRecovery = buildLocalTranscriptRecoveryContext(for: segment)
        let combinedInstructions: String? = {
            let parts = [initialSystemPromptAppend, transcriptRecovery]
                .compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty }
            return parts.isEmpty ? nil : parts.joined(separator: "\n\n")
        }()
        if let appendPrompt = combinedInstructions {
            params["developerInstructions"] = .string(appendPrompt)
            needsInitialPromptContextFallback = false
            if segment.segmentIndex > 1, !segmentStore.segmentHasInjectedContext(segment) {
                try? segmentStore.appendACPEvent(
                    to: segment,
                    kind: "injected_context",
                    id: "ctx-\(segment.segmentIndex)",
                    payload: ["text": .string(String(appendPrompt.prefix(4000)))],
                    eventType: "pitask_codex_event"
                )
            }
        }
        let hadPoisonedSegmentModel = !segment.modelId.isEmpty && !isCompatibleCodexModel(segment.modelId)
        if let launchModel = initialLaunchOptions?.model, isCompatibleCodexModel(launchModel) {
            params["model"] = .string(launchModel)
        } else if !segment.modelId.isEmpty, isCompatibleCodexModel(segment.modelId) {
            params["model"] = .string(segment.modelId)
        } else if !isCompatibleCodexModel(currentModelId) {
            currentModelId = fallbackCodexModelId()
        }

        let result = try await sendRPCRequest(method: "thread/start", params: .object(params))
        parseThreadResponse(result)
        guard let tid = threadId, !tid.isEmpty else {
            throw PiTaskError.processError("Codex thread/start did not return thread.id.")
        }
        if !isCompatibleCodexModel(currentModelId) {
            currentModelId = fallbackCodexModelId()
        }

        if let thinkingRaw = initialLaunchOptions?.thinking, let level = ThinkingLevel(rawValue: thinkingRaw) {
            currentThinkingLevel = level
        }
        try? segmentStore.updateExternalSessionId(segmentId: segment.id, taskId: taskId, externalSessionId: tid)
        if !currentModelId.isEmpty || hadPoisonedSegmentModel {
            try? segmentStore.updateSegmentModel(segmentId: segment.id, taskId: taskId, provider: "openai", modelId: currentModelId)
        }
        self.currentSegment = try? segmentStore.activeSegment(taskId: taskId)
    }

    /// Builds a compact transcript recovery block when starting a fresh Codex thread on a segment
    /// that already has persisted local messages (e.g. after promoting a temporary session, or
    /// recovering an older ephemeral temporary session across an App restart).
    private func buildLocalTranscriptRecoveryContext(for segment: StreamSegmentRecord) -> String? {
        guard let entries = try? segmentStore.loadSplicedTimeline(taskId: taskId), !entries.isEmpty else {
            return nil
        }
        var turns: [String] = []
        for entry in entries {
            guard case let .message(_, segIdx, role, text, _, _, _) = entry,
                  segIdx == segment.segmentIndex,
                  role == "user" || role == "assistant"
            else { continue }
            let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { continue }
            let speaker = role == "user" ? "User" : "Assistant"
            let clipped = trimmed.count > 1200 ? String(trimmed.prefix(1200)) + "…" : trimmed
            turns.append("[\(speaker)]: \(clipped)")
        }
        guard !turns.isEmpty else { return nil }
        let recent = turns.suffix(14)
        var joined = recent.joined(separator: "\n\n")
        if joined.count > 12_000 {
            joined = "…" + String(joined.suffix(12_000))
        }
        return """
        ## Prior Conversation Transcript (Recovered from Local PiTask Segment)
        Continue seamlessly from this prior conversation history in the current workspace (\(taskWorkingDirectory.path)):

        \(joined)
        """
    }

    private func resumeThreadOrFail(externalThreadId: String, segment: StreamSegmentRecord) async throws {
        let existingUsage = segmentStore.activeSegmentMetrics(taskId: taskId).usage
        resetSegmentTokenTracking(seed: existingUsage)
        do {
            let params: [String: JSONValue] = [
                "threadId": .string(externalThreadId),
                "cwd": .string(taskWorkingDirectory.path),
                "approvalPolicy": .string(codexApprovalPolicyValue(for: desiredPermissionMode)),
                "sandbox": .string(codexSandboxModeValue(for: desiredPermissionMode)),
                "excludeTurns": .bool(true),
            ]
            let result = try await sendRPCRequest(method: "thread/resume", params: .object(params))
            self.threadId = externalThreadId
            parseThreadResponse(result)
            if !segment.modelId.isEmpty {
                if isCompatibleCodexModel(segment.modelId) {
                    currentModelId = segment.modelId
                } else {
                    if !isCompatibleCodexModel(currentModelId) {
                        currentModelId = fallbackCodexModelId()
                    }
                    try? segmentStore.updateSegmentModel(segmentId: segment.id, taskId: taskId, provider: "openai", modelId: currentModelId)
                    self.currentSegment = try? segmentStore.activeSegment(taskId: taskId)
                }
            } else if !isCompatibleCodexModel(currentModelId) {
                currentModelId = fallbackCodexModelId()
            }
        } catch {
            // Temporary sessions cannot run structured relay, older sessions created with
            // `ephemeral: true` lose their in-memory Codex thread on App restart, and 0-turn
            // prewarmed formal segments never materialized a Codex rollout file on disk before
            // the first prompt. Recover all of these seamlessly in-place.
            if isTemporary || !segmentStore.segmentHasConversationActivity(segment) {
                try await startNewThread(segment: segment)
                return
            }
            let msg = "无法恢复原 Codex 会话（\(externalThreadId)）：\(error.localizedDescription)。已保留本地历史记录，请点击「结构化接力 -> 直接兜底接力」基于最新任务简报开启新分段。"
            await onEvent(.agentEnded(taskId: taskId, projectId: projectId, finalText: "", failure: msg))
            throw PiTaskError.processError(msg)
        }
    }

    private func parseModelListResult(_ result: JSONValue) {
        guard case let .object(obj) = result,
              case let .array(items) = obj["data"]
        else { return }

        var parsed: [PiModelInfo] = []
        var effortsMap: [String: [ThinkingLevel]] = [:]
        var defaultModel: String?

        for item in items {
            guard case let .object(m) = item else { continue }
            if case let .bool(hidden) = m["hidden"], hidden { continue }
            guard let id = stringField(m, "model") ?? stringField(m, "id"), !id.isEmpty else { continue }
            let name = stringField(m, "displayName").flatMap { $0.isEmpty ? nil : $0 } ?? id
            if case let .bool(isDef) = m["isDefault"], isDef, defaultModel == nil {
                defaultModel = id
            }
            var efforts: [ThinkingLevel] = []
            if case let .array(rawEfforts) = m["supportedReasoningEfforts"] {
                for entry in rawEfforts {
                    if case let .object(eo) = entry,
                       let raw = stringField(eo, "reasoningEffort"),
                       let mapped = Self.mapReasoningEffortToThinkingLevel(raw),
                       !efforts.contains(mapped)
                    {
                        efforts.append(mapped)
                    }
                }
            }
            if !efforts.isEmpty {
                effortsMap[id] = efforts
            }
            parsed.append(PiModelInfo(
                provider: "openai",
                modelId: id,
                name: name,
                reasoning: !efforts.isEmpty,
                contextWindow: 0
            ))
        }

        if !parsed.isEmpty {
            availableModels = parsed
            modelSupportedEfforts = effortsMap
            defaultCodexModelId = defaultModel ?? parsed.first?.modelId ?? ""
            if currentModelId.isEmpty || !isCompatibleCodexModel(currentModelId) {
                currentModelId = defaultCodexModelId
            }
        }
    }

    private func parseThreadResponse(_ result: JSONValue) {
        guard case let .object(obj) = result else { return }
        if case let .object(threadObj) = obj["thread"],
           let tid = stringField(threadObj, "id"), !tid.isEmpty
        {
            threadId = tid
        }
        if let model = stringField(obj, "model"), !model.isEmpty {
            currentModelId = model
        }
        if let rawEffort = stringField(obj, "reasoningEffort"),
           let level = Self.mapReasoningEffortToThinkingLevel(rawEffort)
        {
            currentThinkingLevel = level
        }
    }

    public func stop() async {
        if let stopping { return await stopping.value }
        let shutdown = Task { await self.stopProcess() }
        stopping = shutdown
        await shutdown.value
        stopping = nil
    }

    private func stopProcess() async {
        stdoutPipe?.fileHandleForReading.readabilityHandler = nil
        stderrPipe?.fileHandleForReading.readabilityHandler = nil
        stdoutReaderTask?.cancel()
        stderrReaderTask?.cancel()
        stdoutReaderTask = nil
        stderrReaderTask = nil
        if let coalescer = deltaCoalescer {
            await coalescer.flushNow()
            await coalescer.cancel()
        }
        deltaCoalescer = nil

        if let stdinHandle {
            try? stdinHandle.close()
            self.stdinHandle = nil
        }

        let child = process
        process = nil
        stdoutPipe = nil
        stderrPipe = nil
        threadId = nil
        activeTurnId = nil
        failAllPendingRequests(PiTaskError.processError("Codex app-server stopped."))
        failAllPendingTurns(PiTaskError.processError("Codex app-server stopped."))
        pendingApprovals.removeAll()
        pendingUIRequests.removeAll()
        sessionApprovedMCPTools.removeAll()
        let hadQueued = !queuedFollowUps.isEmpty
        queuedFollowUps.removeAll()
        if hadQueued {
            await onEvent(.followUpQueueChanged(taskId: taskId, items: []))
        }
        availableModels.removeAll()
        modelSupportedEfforts.removeAll()
        defaultCodexModelId = ""

        if let child, child.isRunning {
            child.terminate()
            let deadline = ContinuousClock.now + .milliseconds(1500)
            while child.isRunning && ContinuousClock.now < deadline {
                try? await Task.sleep(for: .milliseconds(30))
            }
            if child.isRunning && kill(child.processIdentifier, SIGKILL) == 0 {
                let reapUntil = ContinuousClock.now + .milliseconds(500)
                while child.isRunning && ContinuousClock.now < reapUntil {
                    try? await Task.sleep(for: .milliseconds(10))
                }
            }
        }

        await setStatus(.stopped)
    }

    // MARK: - AgentStreamDriver Commands

    public func prompt(_ message: String, images: [PiImageContent] = []) async throws -> PiRPCResponse {
        try await startIfNeeded()
        guard let tid = threadId else {
            throw PiTaskError.processError("Codex thread is not initialized.")
        }

        let segment = try currentSegment ?? segmentStore.ensureActiveSegment(taskId: taskId, runtime: .codexAppServer)
        self.currentSegment = segment

        let inputs = try await prepareTurnInput(message: message, images: images, segment: segment)
        await setStatus(.running)

        let taskKey = taskId
        Task { [weak self] in
            guard let self else { return }
            await self.runPromptTurnLoop(threadId: tid, initialInputs: inputs, segment: segment)
        }
        return PiRPCResponse(id: "codex-\(taskKey)", command: "prompt", success: true)
    }

    public func steer(_ message: String, images: [PiImageContent] = []) async throws -> PiRPCResponse {
        guard status == .running, let tid = threadId, let turnId = activeTurnId else {
            return try await followUp(message, images: images)
        }

        let segment = try currentSegment ?? segmentStore.ensureActiveSegment(taskId: taskId, runtime: .codexAppServer)
        let inputs = buildUserInputs(message: message, images: images, includeFallbackContext: false)
        do {
            _ = try await sendRPCRequest(method: "turn/steer", params: .object([
                "threadId": .string(tid),
                "expectedTurnId": .string(turnId),
                "input": .array(inputs),
            ]))
            var userPayload: [String: JSONValue] = ["text": .string(message)]
            if !images.isEmpty {
                userPayload["images"] = StreamSegmentStore.encodeUserImages(images)
            }
            try? segmentStore.appendACPEvent(
                to: segment,
                kind: "user_message",
                id: "usr-\(UUID().uuidString.prefix(8))",
                payload: userPayload,
                eventType: "pitask_codex_event"
            )
            await onEvent(.messageCompleted(
                taskId: taskId,
                role: "user",
                text: message,
                thinking: "",
                images: images,
                usage: nil
            ))
            return PiRPCResponse(id: nil, command: "steer", success: true)
        } catch {
            // If turn ended right as steer landed, fall back cleanly to queued follow-up
            return try await followUp(message, images: images)
        }
    }

    public func queuedFollowUps() async -> [QueuedFollowUp] {
        queuedFollowUps
    }

    @discardableResult
    public func cancelQueuedFollowUp(id: String) async -> QueuedFollowUp? {
        guard let idx = queuedFollowUps.firstIndex(where: { $0.id == id }) else { return nil }
        let removed = queuedFollowUps.remove(at: idx)
        await onEvent(.followUpQueueChanged(taskId: taskId, items: queuedFollowUps))
        return removed
    }

    public func followUp(_ message: String, images: [PiImageContent] = []) async throws -> PiRPCResponse {
        if status == .running || status == .waitingInput {
            let item = QueuedFollowUp(message: message, images: images)
            queuedFollowUps.append(item)
            await onEvent(.followUpQueueChanged(taskId: taskId, items: queuedFollowUps))
            return PiRPCResponse(id: item.id, command: "follow_up", success: true)
        }
        return try await prompt(message, images: images)
    }

    public func abort() async throws -> PiRPCResponse {
        let hadQueued = !queuedFollowUps.isEmpty
        queuedFollowUps.removeAll()
        if hadQueued {
            await onEvent(.followUpQueueChanged(taskId: taskId, items: []))
        }
        availableModels.removeAll()
        modelSupportedEfforts.removeAll()
        defaultCodexModelId = ""
        guard let tid = threadId else {
            return PiRPCResponse(id: nil, command: "abort", success: true)
        }
        let targetTurn = activeTurnId ?? ""
        if !targetTurn.isEmpty {
            _ = try? await sendRPCRequest(method: "turn/interrupt", params: .object([
                "threadId": .string(tid),
                "turnId": .string(targetTurn),
            ]))
        }
        return PiRPCResponse(id: nil, command: "abort", success: true)
    }

    private func cancelCurrentTurnOnly() async {
        guard let tid = threadId else { return }
        let targetTurn = activeTurnId ?? ""
        guard !targetTurn.isEmpty else { return }
        _ = try? await sendRPCRequest(method: "turn/interrupt", params: .object([
            "threadId": .string(tid),
            "turnId": .string(targetTurn),
        ]))
    }

    public func getState() async throws -> PiRPCResponse {
        PiRPCResponse(id: nil, command: "get_state", success: true)
    }

    private func refreshAvailableModelsFromServer() async {
        guard process?.isRunning == true else { return }
        if let modelListResult = try? await sendRPCRequest(method: "model/list", params: .object([:])) {
            parseModelListResult(modelListResult)
        }
    }

    public func setModel(provider: String, modelId: String) async throws -> PiRPCResponse {
        try await startIfNeeded()
        if !isCompatibleCodexModel(modelId) {
            await refreshAvailableModelsFromServer()
        }
        guard isCompatibleCodexModel(modelId) else {
            return PiRPCResponse(
                id: nil,
                command: "set_model",
                success: false,
                error: "Model '\(modelId)' is not available on Codex."
            )
        }
        currentModelId = modelId
        if let segment = currentSegment {
            try? segmentStore.updateSegmentModel(segmentId: segment.id, taskId: taskId, provider: "openai", modelId: modelId)
        }
        return PiRPCResponse(id: nil, command: "set_model", success: true)
    }

    public func setThinkingLevel(_ level: ThinkingLevel) async throws -> PiRPCResponse {
        try await startIfNeeded()
        currentThinkingLevel = level
        return PiRPCResponse(id: nil, command: "set_thinking_level", success: true)
    }

    public func getStateSnapshot() async throws -> PiSessionStateSnapshot {
        try await startIfNeeded()
        let matched = availableModels.first(where: { $0.modelId == currentModelId })
        let ctxWindow = lastContextWindow > 0 ? lastContextWindow : (matched?.contextWindow ?? 0)
        return PiSessionStateSnapshot(
            provider: "openai",
            modelId: currentModelId,
            modelName: matched?.name ?? currentModelId,
            thinkingLevel: currentThinkingLevel,
            contextWindow: ctxWindow,
            autoCompactionEnabled: true,
            isCompacting: false
        )
    }

    public func getPermissionMode() async -> ACPPermissionMode? {
        currentPermissionMode
    }

    public func setPermissionMode(_ mode: ACPPermissionMode) async throws {
        desiredPermissionMode = mode
        currentPermissionMode = mode
    }

    public func getAvailableModels() async throws -> [PiModelInfo] {
        try await startIfNeeded()
        await refreshAvailableModelsFromServer()
        return availableModels
    }

    public func getCommands() async throws -> [PiCommandInfo] {
        []
    }

    public func compact(customInstructions: String? = nil) async throws -> PiRPCResponse {
        try await startIfNeeded()
        guard let tid = threadId else {
            throw PiTaskError.processError("Codex thread is not initialized.")
        }
        await onEvent(.compactionChanged(taskId: taskId, active: true))
        do {
            _ = try await sendRPCRequest(method: "thread/compact/start", params: .object([
                "threadId": .string(tid),
            ]))
            await onEvent(.compactionChanged(taskId: taskId, active: false))
            return PiRPCResponse(id: nil, command: "compact", success: true)
        } catch {
            await onEvent(.compactionChanged(taskId: taskId, active: false))
            throw error
        }
    }

    public func setAutoCompaction(_ enabled: Bool) async throws -> PiRPCResponse {
        PiRPCResponse(id: nil, command: "set_auto_compaction", success: true)
    }

    public func getSessionStats() async throws -> PiSessionStats {
        let matched = availableModels.first(where: { $0.modelId == currentModelId })
        let ctxWindow = lastContextWindow > 0 ? lastContextWindow : (matched?.contextWindow ?? 0)
        let activeMetrics = segmentStore.activeSegmentMetrics(taskId: taskId)
        let pct: Double = (ctxWindow > 0 && lastContextTokens > 0)
            ? min(100, Double(lastContextTokens) / Double(ctxWindow) * 100.0)
            : 0
        let hasLiveSegmentTotals = segmentTotalTokens > 0
            || segmentInputTokens > 0
            || segmentCacheReadTokens > 0
            || segmentOutputTokens > 0
        let inp = hasLiveSegmentTotals ? segmentInputTokens : activeMetrics.usage.inputTokens
        let out = hasLiveSegmentTotals ? segmentOutputTokens : activeMetrics.usage.outputTokens
        let cr = hasLiveSegmentTotals ? segmentCacheReadTokens : activeMetrics.usage.cacheReadTokens
        let cw = hasLiveSegmentTotals ? segmentCacheWriteTokens : activeMetrics.usage.cacheWriteTokens
        let tot = hasLiveSegmentTotals ? segmentTotalTokens : activeMetrics.usage.totalTokens
        return PiSessionStats(
            userMessages: activeMetrics.usage.userMessages,
            toolCalls: activeMetrics.usage.toolCalls,
            inputTokens: inp,
            outputTokens: out,
            cacheReadTokens: cr,
            cacheWriteTokens: cw,
            totalTokens: tot,
            cost: 0,
            contextTokens: lastContextTokens,
            contextWindow: ctxWindow,
            contextPercent: pct,
            compactionCountSinceRelay: activeMetrics.compactionCount,
            segmentStartedAt: activeMetrics.startedAt
        )
    }

    public func respondToUIRequest(_ response: ExtensionUIResponse) async throws {
        pendingUIRequests.removeValue(forKey: response.id)
        guard let pending = pendingApprovals.removeValue(forKey: response.id) else { return }

        if response.value == Self.persistentRuleOptionLabel,
           case let .commandApproval(_, whitelistPrefix) = pending.kind,
           let prefix = whitelistPrefix, !prefix.isEmpty
        {
            _ = try? PiTaskConfig.appendAutoApproveCommandPrefix(prefix, in: paths)
        }

        let resultObj = buildApprovalResult(for: pending, response: response)
        try sendJSONLine(.object([
            "jsonrpc": .string("2.0"),
            "id": pending.rpcId,
            "result": resultObj,
        ]))
        await onEvent(.uiRequestResolved(taskId: taskId, requestId: response.id))

        if response.value == Self.persistentRuleOptionLabel,
           case let .commandApproval(_, whitelistPrefix) = pending.kind,
           let prefix = whitelistPrefix, !prefix.isEmpty
        {
            let matchingIds = pendingApprovals.compactMap { entry -> String? in
                if case let .commandApproval(_, otherPrefix) = entry.value.kind, otherPrefix == prefix {
                    return entry.key
                }
                return nil
            }
            for otherId in matchingIds {
                guard let queued = pendingApprovals.removeValue(forKey: otherId) else { continue }
                pendingUIRequests.removeValue(forKey: otherId)
                try? sendJSONLine(.object([
                    "jsonrpc": .string("2.0"),
                    "id": queued.rpcId,
                    "result": .object(["decision": .string("accept")]),
                ]))
                await onEvent(.uiRequestResolved(taskId: taskId, requestId: otherId))
            }
        }

        if response.value == ACPStreamSession.sessionAlwaysAllowOptionLabel,
           let key = pending.rememberMCPToolKey
        {
            sessionApprovedMCPTools.insert(key)
            let matchingIds = pendingApprovals.compactMap { entry in
                entry.value.rememberMCPToolKey == key ? entry.key : nil
            }
            for otherId in matchingIds {
                guard let queued = pendingApprovals.removeValue(forKey: otherId) else { continue }
                pendingUIRequests.removeValue(forKey: otherId)
                let batchResult = buildApprovalResult(for: queued, response: ExtensionUIResponse(
                    id: otherId,
                    value: ACPStreamSession.sessionAlwaysAllowOptionLabel
                ))
                try? sendJSONLine(.object([
                    "jsonrpc": .string("2.0"),
                    "id": queued.rpcId,
                    "result": batchResult,
                ]))
                await onEvent(.uiRequestResolved(taskId: taskId, requestId: otherId))
            }
        }

        if pendingApprovals.isEmpty && status == .waitingInput {
            await setStatus(.running)
        }
    }

    private func buildApprovalResult(
        for pending: (rpcId: JSONValue, kind: PendingServerRequestKind, rememberMCPToolKey: String?),
        response: ExtensionUIResponse
    ) -> JSONValue {
        let lowerVal = (response.value ?? "").lowercased()
        let rejected = response.cancelled || response.confirmed == false
            || lowerVal.contains("deny") || lowerVal.contains("decline") || lowerVal.contains("reject")
        let withAmendment = response.value == Self.persistentRuleOptionLabel
        let forSession = !withAmendment && (
            response.value == ACPStreamSession.sessionAlwaysAllowOptionLabel
            || lowerVal.contains("always")
        )

        switch pending.kind {
        case let .commandApproval(proposedAmendment, _):
            if rejected { return .object(["decision": .string("decline")]) }
            if withAmendment, let amendment = proposedAmendment, !amendment.isEmpty {
                return .object([
                    "decision": .object([
                        "acceptWithExecpolicyAmendment": .object([
                            "execpolicy_amendment": .array(amendment.map(JSONValue.string)),
                        ]),
                    ]),
                ])
            }
            return .object(["decision": .string(forSession ? "acceptForSession" : "accept")])

        case .fileChangeApproval:
            if rejected { return .object(["decision": .string("decline")]) }
            return .object(["decision": .string(forSession ? "acceptForSession" : "accept")])

        case let .permissionsApproval(requestedPermissions):
            if rejected {
                return .object([
                    "permissions": .object([:]),
                    "scope": .string("turn"),
                ])
            }
            return .object([
                "permissions": requestedPermissions,
                "scope": .string(forSession ? "session" : "turn"),
            ])

        case .mcpElicitation:
            if rejected {
                return .object(["action": .string("decline"), "content": .null, "_meta": .null])
            }
            return .object(["action": .string("accept"), "content": .object([:]), "_meta": .null])

        case let .userInput(questionIds):
            var answers: [String: JSONValue] = [:]
            if !rejected, let val = response.value {
                for qid in questionIds {
                    answers[qid] = .object(["answers": .array([.string(val)])])
                }
            } else if response.confirmed == true {
                for qid in questionIds {
                    answers[qid] = .object(["answers": .array([.string("Yes")])])
                }
            }
            return .object(["answers": .object(answers)])
        }
    }

    // MARK: - Turn Execution Loop

    private func prepareTurnInput(
        message: String,
        images: [PiImageContent],
        segment: StreamSegmentRecord
    ) async throws -> [JSONValue] {
        let userEventId = "usr-\(UUID().uuidString.prefix(8))"
        let nowStr = ISO8601Clock.nowString()
        var userPayload: [String: JSONValue] = ["text": .string(message)]
        if !images.isEmpty {
            userPayload["images"] = StreamSegmentStore.encodeUserImages(images)
        }
        try? segmentStore.appendACPEvent(
            to: segment,
            kind: "user_message",
            id: userEventId,
            payload: userPayload,
            timestamp: nowStr,
            eventType: "pitask_codex_event"
        )
        await onEvent(.messageCompleted(
            taskId: taskId,
            role: "user",
            text: message,
            thinking: "",
            images: images,
            usage: nil
        ))

        let includeFallback = needsInitialPromptContextFallback
        needsInitialPromptContextFallback = false
        let inputs = buildUserInputs(message: message, images: images, includeFallbackContext: includeFallback)

        turnTextBuffer = ""
        turnThinkingBuffer = ""
        turnStreamedText = false
        lastTurnFailure = nil
        activeToolNames.removeAll()
        activeToolSummaries.removeAll()
        pendingToolCallIds.removeAll()
        pendingToolCallOrder.removeAll()
        sidebandHandledCallIds.removeAll()
        isAutoWakeTurn = message.hasPrefix("[PiTask Inbox Auto-Wake]")
        isAutoWakeGraceTurn = false
        inExternalToolWave = false
        lastExternalToolCompletedAt = nil
        explorationTurnsInCurrentWake = 0
        externalToolCallsInCurrentWake = 0
        autoWakeLimitCancelled = false

        return inputs
    }

    private func buildUserInputs(
        message: String,
        images: [PiImageContent],
        includeFallbackContext: Bool
    ) -> [JSONValue] {
        var inputs: [JSONValue] = []
        let effectiveText: String
        if includeFallbackContext, let ctx = initialSystemPromptAppend, !ctx.isEmpty {
            effectiveText = "\(ctx)\n\n---\n\n\(message)"
        } else {
            effectiveText = message
        }
        inputs.append(.object([
            "type": .string("text"),
            "text": .string(effectiveText),
            "text_elements": .array([]),
        ]))
        for img in images {
            inputs.append(.object([
                "type": .string("image"),
                "url": .string("data:\(img.mimeType);base64,\(img.data)"),
            ]))
        }
        return inputs
    }

    private func runPromptTurnLoop(
        threadId: String,
        initialInputs: [JSONValue],
        segment: StreamSegmentRecord
    ) async {
        var nextInputs: [JSONValue]? = initialInputs
        var lastFinalText = ""

        while let inputs = nextInputs {
            nextInputs = nil
            do {
                let outcome = try await executeSingleTurn(threadId: threadId, inputs: inputs)
                if let coalescer = deltaCoalescer {
                    await coalescer.flushNow()
                }
                let isTurnErr = (outcome.status == "failed")
                await finalizePendingTools(segment: segment, isError: isTurnErr)
                let finalText = await flushTurnBuffersAsAssistantMessage(segment: segment)
                persistRemainingTurnUsageDelta(to: segment)
                if !finalText.isEmpty {
                    lastAssistantText = finalText
                    lastFinalText = finalText
                }

                await onEvent(.turnEnded(taskId: taskId, projectId: projectId))

                if autoWakeLimitCancelled {
                    autoWakeLimitCancelled = false
                    if isAutoWakeTurn && !isAutoWakeGraceTurn {
                        isAutoWakeTurn = false
                        isAutoWakeGraceTurn = true
                        inExternalToolWave = false
                        let visibleNotice = "[PiTask 自动唤醒已达探索轮次上限（\(autoWakeMaxTurns) 轮）：已停止外部探测，进入结构化记账收尾]"
                        let gracePrompt = """
                        \(visibleNotice)
                        External file, search, and shell tools are now closed for this auto-wake run (limit: \(autoWakeMaxTurns) exploration turns). Do NOT invoke any non-PiTask tools. Using only facts already inspected, immediately persist your triage/conclusions via `pitask_scoped` tools (`pitask_add_milestone` / `pitask_update_milestone` / `pitask_add_checkpoint` / `pitask_ack_inbox`, plus any required `pitask_send_inbox` receipt) and write a concise summary.
                        """
                        let graceEntryId = "usr-grace-\(UUID().uuidString.prefix(8))"
                        let ts = ISO8601Clock.nowString()
                        try? segmentStore.appendACPEvent(
                            to: segment,
                            kind: "user_message",
                            id: graceEntryId,
                            payload: ["text": .string(visibleNotice)],
                            timestamp: ts,
                            eventType: "pitask_codex_event"
                        )
                        await onEvent(.messageCompleted(
                            taskId: taskId,
                            role: "user",
                            text: visibleNotice,
                            thinking: "",
                            images: [],
                            usage: nil
                        ))
                        turnTextBuffer = ""
                        turnThinkingBuffer = ""
                        turnStreamedText = false
                        lastTurnFailure = nil
                        activeToolNames.removeAll()
                        activeToolSummaries.removeAll()
                        pendingToolCallIds.removeAll()
                        pendingToolCallOrder.removeAll()
                        sidebandHandledCallIds.removeAll()
                        nextInputs = buildUserInputs(message: gracePrompt, images: [], includeFallbackContext: false)
                        continue
                    } else {
                        isAutoWakeGraceTurn = false
                        if lastFinalText.isEmpty {
                            let capNote = "自动唤醒轮已达探索步数上限（\(autoWakeMaxTurns) 轮），已停止外部探测工具调用，等待人工检视。"
                            let noteId = "asst-cap-\(UUID().uuidString.prefix(8))"
                            let ts = ISO8601Clock.nowString()
                            try? segmentStore.appendACPEvent(
                                to: segment,
                                kind: "assistant_message",
                                id: noteId,
                                payload: ["text": .string(capNote), "thinking": .string("")],
                                timestamp: ts,
                                eventType: "pitask_codex_event"
                            )
                            await onEvent(.messageCompleted(
                                taskId: taskId,
                                role: "assistant",
                                text: capNote,
                                thinking: "",
                                usage: nil
                            ))
                            lastAssistantText = capNote
                            lastFinalText = capNote
                        }
                    }
                } else if outcome.status == "interrupted" {
                    isAutoWakeGraceTurn = false
                    let hadQueued = !queuedFollowUps.isEmpty
                    queuedFollowUps.removeAll()
                    if hadQueued {
                        await onEvent(.followUpQueueChanged(taskId: taskId, items: []))
                    }
                    await onEvent(.agentEnded(taskId: taskId, projectId: projectId, finalText: "", failure: nil))
                    await setStatus(.idle)
                    return
                } else {
                    isAutoWakeGraceTurn = false
                }

                if isTurnErr {
                    let failureText = outcome.errorMessage ?? lastTurnFailure ?? "Codex turn failed."
                    try? segmentStore.appendACPEvent(
                        to: segment,
                        kind: "error",
                        id: "err-\(UUID().uuidString.prefix(8))",
                        payload: ["text": .string(failureText)],
                        timestamp: ISO8601Clock.nowString(),
                        eventType: "pitask_codex_event"
                    )
                    await onEvent(.messageCompleted(
                        taskId: taskId,
                        role: "error",
                        text: failureText,
                        thinking: "",
                        usage: nil
                    ))
                    let hadQueued = !queuedFollowUps.isEmpty
                    queuedFollowUps.removeAll()
                    if hadQueued {
                        await onEvent(.followUpQueueChanged(taskId: taskId, items: []))
                    }
                    await onEvent(.agentEnded(taskId: taskId, projectId: projectId, finalText: "", failure: failureText))
                    await setStatus(process?.isRunning == true ? .idle : .stopped)
                    return
                }

                if !queuedFollowUps.isEmpty {
                    let queued = queuedFollowUps.removeFirst()
                    await onEvent(.followUpQueueChanged(taskId: taskId, items: queuedFollowUps))
                    if let prepared = try? await prepareTurnInput(
                        message: queued.message,
                        images: queued.images,
                        segment: segment
                    ) {
                        nextInputs = prepared
                        continue
                    }
                }

                await onEvent(.agentEnded(taskId: taskId, projectId: projectId, finalText: lastFinalText, failure: nil))
                await setStatus(.idle)
                return
            } catch {
                if let coalescer = deltaCoalescer {
                    await coalescer.flushNow()
                }
                await finalizePendingTools(segment: segment, isError: true)
                _ = await flushTurnBuffersAsAssistantMessage(segment: segment)
                persistRemainingTurnUsageDelta(to: segment)
                let hadQueued = !queuedFollowUps.isEmpty
                queuedFollowUps.removeAll()
                if hadQueued {
                    await onEvent(.followUpQueueChanged(taskId: taskId, items: []))
                }
                let msg = error.localizedDescription
                try? segmentStore.appendACPEvent(
                    to: segment,
                    kind: "error",
                    id: "err-\(UUID().uuidString.prefix(8))",
                    payload: ["text": .string(msg)],
                    timestamp: ISO8601Clock.nowString(),
                    eventType: "pitask_codex_event"
                )
                await onEvent(.messageCompleted(
                    taskId: taskId,
                    role: "error",
                    text: msg,
                    thinking: "",
                    usage: nil
                ))
                await onEvent(.agentEnded(taskId: taskId, projectId: projectId, finalText: "", failure: msg))
                await setStatus(process?.isRunning == true ? .idle : .stopped)
                return
            }
        }
    }

    private func executeSingleTurn(threadId: String, inputs: [JSONValue]) async throws -> TurnCompletionOutcome {
        var params: [String: JSONValue] = [
            "threadId": .string(threadId),
            "cwd": .string(taskWorkingDirectory.path),
            "input": .array(inputs),
            "approvalPolicy": .string(codexApprovalPolicyValue(for: desiredPermissionMode)),
            "sandboxPolicy": codexSandboxPolicyValue(for: desiredPermissionMode),
        ]
        if !isCompatibleCodexModel(currentModelId) {
            currentModelId = fallbackCodexModelId()
        }
        if isCompatibleCodexModel(currentModelId) {
            params["model"] = .string(currentModelId)
        }
        let effort = codexReasoningEffort(for: currentThinkingLevel, modelId: currentModelId)
        if !effort.isEmpty {
            params["effort"] = .string(effort)
        }

        let startResult = try await sendRPCRequest(method: "turn/start", params: .object(params))
        let startedTurnId: String = {
            if case let .object(obj) = startResult,
               case let .object(turnObj) = obj["turn"],
               let tid = stringField(turnObj, "id"), !tid.isEmpty
            {
                return tid
            }
            return activeTurnId ?? "turn-\(UUID().uuidString.prefix(8))"
        }()
        activeTurnId = startedTurnId

        return try await withCheckedThrowingContinuation { cont in
            pendingTurnCompletions[startedTurnId] = cont
        }
    }

    // MARK: - Sideband MCP Capsule Ingestion

    public func ingestSidebandMCPToolResult(
        callId: String,
        toolName: String,
        isError: Bool,
        resultJson: String
    ) async {
        let normalized = ACPStreamSession.normalizeToolName(toolName)
        let displayName = normalized.displayName
        let compact = String(resultJson.prefix(24_000))
        let now = Date()

        recentlyCompletedPiTaskCalls.removeAll { now.timeIntervalSince($0.at) > 10 }
        unmatchedSidebandResults.removeAll { now.timeIntervalSince($0.at) > 10 }

        if let idx = pendingToolCallOrder.firstIndex(where: { tcId in
            pendingToolCallIds.contains(tcId)
                && sidebandHandledCallIds[tcId] == nil
                && activeToolNames[tcId] == displayName
        }) {
            let matchedCallId = pendingToolCallOrder[idx]
            sidebandHandledCallIds[matchedCallId] = (isError: isError, summary: compact)
            activeToolSummaries[matchedCallId] = compact
            await onEvent(.toolCompleted(
                taskId: taskId,
                toolCallId: matchedCallId,
                toolName: displayName,
                isPiTaskTool: true,
                isError: isError,
                resultText: compact,
                images: []
            ))
            return
        }

        if let recentIdx = recentlyCompletedPiTaskCalls.firstIndex(where: { $0.toolName == displayName }) {
            let matched = recentlyCompletedPiTaskCalls.remove(at: recentIdx)
            await onEvent(.toolCompleted(
                taskId: taskId,
                toolCallId: matched.callId,
                toolName: displayName,
                isPiTaskTool: true,
                isError: isError,
                resultText: compact,
                images: []
            ))
            return
        }

        unmatchedSidebandResults.append((callId: callId, toolName: displayName, isError: isError, resultJson: compact, at: now))
        await onEvent(.toolCompleted(
            taskId: taskId,
            toolCallId: callId,
            toolName: displayName,
            isPiTaskTool: true,
            isError: isError,
            resultText: compact,
            images: []
        ))
    }

    // MARK: - Flush & Relay (Same-Engine and Cross-Engine)

    public func flushForCrossEngineRelay() async throws -> RelayFlushCapture {
        guard !isTemporary else { throw PiTaskError.conflict("Promote the session before structured relay") }
        guard !status.isBusy else {
            throw PiTaskError.conflict("Task \(taskId) must be idle before Structured Relay.")
        }

        var handoffNote = ""
        var handoffJson = ""
        var handoffSource = ""

        if let tid = threadId, process?.isRunning == true, let segment = currentSegment {
            let flushInstruction = """
            [PiTask Structured Relay — Step 1/3: Flush]
            Before rotating to a fresh context segment:
            1. Sync milestone `status`, outcome `note`, and `depends_on` (creating missing deliverable milestones via `pitask_add_milestone` if multi-step work has none), plus any unrecorded checkpoints or structured list updates via `pitask_update_milestone` / `pitask_add_checkpoint` / `pitask_upsert_list_item`.
            2. Update the current task's `README.md` (in Task Dir cwd) to concisely reflect the current goal, confirmed decisions, key artifact paths, and next steps.
            3. Call `pitask_handoff` ONCE with `current_state`, `next_action`, and any `blockers`, `open_questions`, or `key_refs`.
            """
            turnTextBuffer = ""
            turnThinkingBuffer = ""
            turnStreamedText = false
            activeToolNames.removeAll()
            activeToolSummaries.removeAll()
            pendingToolCallIds.removeAll()
            pendingToolCallOrder.removeAll()
            sidebandHandledCallIds.removeAll()

            let flushInputs: [JSONValue] = [
                .object(["type": .string("text"), "text": .string(flushInstruction), "text_elements": .array([])]),
            ]
            _ = try await executeSingleTurn(threadId: tid, inputs: flushInputs)
            if let coalescer = deltaCoalescer {
                await coalescer.flushNow()
            }
            await finalizePendingTools(segment: segment, isError: false)
            let captured = await flushTurnBuffersAsAssistantMessage(segment: segment)
            persistRemainingTurnUsageDelta(to: segment)

            if let refreshedSeg = try? segmentStore.activeSegment(taskId: taskId), !refreshedSeg.handoffJson.isEmpty {
                handoffJson = refreshedSeg.handoffJson
                handoffNote = refreshedSeg.handoffNote
                handoffSource = "structured"
            } else if !captured.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                handoffNote = PiTaskStreamSession.truncateAtSentenceBoundary(captured, maxLength: 320)
                handoffSource = "fallback"
            }
        }

        return RelayFlushCapture(
            handoffNote: handoffNote,
            handoffJson: handoffJson,
            handoffSource: handoffSource,
            tokensBeforeRelay: lastUsage?.totalTokens ?? 0,
            provider: lastProvider,
            modelId: currentModelId
        )
    }

    public func performFlushThenRelay(
        reason: String = "manual_relay",
        skipFlushPrompt: Bool = false
    ) async throws -> StreamSegmentRecord {
        guard !isTemporary else { throw PiTaskError.conflict("Promote the session before structured relay") }
        guard !status.isBusy else {
            throw PiTaskError.conflict("Task \(taskId) must be idle before Structured Relay.")
        }
        await setStatus(.relaying)

        var capture = RelayFlushCapture(provider: lastProvider, modelId: currentModelId)
        if !skipFlushPrompt, process?.isRunning == true, threadId != nil {
            if let flushed = try? await flushForCrossEngineRelay() {
                capture = flushed
            }
        }

        await stop()

        let nextSegment = try segmentStore.sealAndRotate(
            taskId: taskId,
            relayReason: reason,
            handoffNote: capture.handoffNote,
            handoffJson: capture.handoffJson,
            handoffSource: capture.handoffSource,
            tokensBeforeRelay: capture.tokensBeforeRelay,
            provider: capture.provider,
            modelId: capture.modelId,
            targetRuntime: .codexAppServer
        )
        self.currentSegment = nextSegment
        await onEvent(.relayCompleted(taskId: taskId, newSegment: nextSegment))
        await setStatus(.stopped)
        return nextSegment
    }

    // MARK: - Wire I/O & Frame Routing

    private func sendRPCRequest(method: String, params: JSONValue) async throws -> JSONValue {
        let reqId = nextRequestId
        nextRequestId += 1
        let frame: JSONValue = .object([
            "jsonrpc": .string("2.0"),
            "id": .number(Double(reqId)),
            "method": .string(method),
            "params": params,
        ])
        return try await withCheckedThrowingContinuation { cont in
            pendingRPCRequests[reqId] = cont
            do {
                try sendJSONLine(frame)
            } catch {
                pendingRPCRequests.removeValue(forKey: reqId)
                cont.resume(throwing: error)
            }
        }
    }

    private func sendNotification(method: String, params: JSONValue?) throws {
        var obj: [String: JSONValue] = [
            "jsonrpc": .string("2.0"),
            "method": .string(method),
        ]
        if let params {
            obj["params"] = params
        }
        try sendJSONLine(.object(obj))
    }

    private func sendJSONLine(_ value: JSONValue) throws {
        guard let stdinHandle else {
            throw PiTaskError.processError("Codex app-server stdin is closed.")
        }
        let encoded = try CanonicalJSON.encodeCompact(value) + "\n"
        guard let data = encoded.data(using: .utf8) else {
            throw PiTaskError.processError("Failed to UTF-8 encode Codex JSON-RPC frame.")
        }
        try data.withUnsafeBytes { rawBuf in
            guard let base = rawBuf.baseAddress else { return }
            var remaining = rawBuf.count
            var offset = 0
            while remaining > 0 {
                let n = Darwin.write(stdinHandle.fileDescriptor, base.advanced(by: offset), remaining)
                if n < 0 && errno == EINTR { continue }
                guard n > 0 else {
                    throw PiTaskError.processError("Failed writing to Codex app-server stdin: errno=\(errno)")
                }
                offset += n
                remaining -= n
            }
        }
    }

    private func handleStdoutChunk(_ data: Data) async {
        let frames = stdoutSplitter.append(data)
        for frame in frames {
            await processFrame(frame)
        }
    }

    private func handleStderrChunk(_ data: Data) {
        guard let text = String(data: data, encoding: .utf8), !text.isEmpty else { return }
        stderrTail.append(text)
        if stderrTail.count > 2000 {
            stderrTail = String(stderrTail.suffix(2000))
        }
    }

    private func processFrame(_ frame: Data) async {
        guard let obj = try? JSONDecoder().decode([String: JSONValue].self, from: frame) else { return }

        // 1. Response to outgoing client request (Codex may omit "jsonrpc")
        if obj["method"] == nil, let rawId = obj["id"] {
            let intId: Int? = {
                if case let .number(n) = rawId { return Int(n) }
                if case let .string(s) = rawId { return Int(s) }
                return nil
            }()
            if let intId, let cont = pendingRPCRequests.removeValue(forKey: intId) {
                if case let .object(err) = obj["error"] {
                    let msg = stringField(err, "message") ?? "Codex app-server RPC error"
                    cont.resume(throwing: PiTaskError.processError(msg))
                } else {
                    cont.resume(returning: obj["result"] ?? .object([:]))
                }
            }
            return
        }

        // 2. Incoming server request (has id + method) vs server notification (method only)
        guard case let .string(method) = obj["method"] else { return }
        let params: [String: JSONValue] = {
            if case let .object(p) = obj["params"] { return p }
            return [:]
        }()

        if let rpcId = obj["id"] {
            await handleServerRequest(rpcId: rpcId, method: method, params: params)
        } else {
            await handleServerNotification(method: method, params: params)
        }
    }

    // MARK: - Server Notifications

    private func handleServerNotification(method: String, params: [String: JSONValue]) async {
        switch method {
        case "turn/started":
            if case let .object(turnObj) = params["turn"], let tid = stringField(turnObj, "id"), !tid.isEmpty {
                activeTurnId = tid
            }

        case "item/agentMessage/delta":
            if let delta = stringField(params, "delta"), !delta.isEmpty {
                inExternalToolWave = false
                turnTextBuffer.append(delta)
                turnStreamedText = true
                await deltaCoalescer?.appendText(delta)
            }

        case "item/reasoning/summaryTextDelta", "item/reasoning/textDelta":
            if let delta = stringField(params, "delta"), !delta.isEmpty {
                inExternalToolWave = false
                turnThinkingBuffer.append(delta)
                await deltaCoalescer?.appendThinking(delta)
            }

        case "item/started":
            guard case let .object(item) = params["item"],
                  let itemType = stringField(item, "type")
            else { return }
            if itemType == "agentMessage" || itemType == "reasoning" || itemType == "userMessage" || itemType == "contextCompaction" {
                if itemType == "agentMessage" || itemType == "reasoning" {
                    inExternalToolWave = false
                }
                return
            }
            await deltaCoalescer?.flushNow()
            if let segment = currentSegment {
                _ = await flushTurnBuffersAsAssistantMessage(segment: segment)
            }
            let itemId = stringField(item, "id") ?? UUID().uuidString
            let tool = Self.normalizeCodexItem(item)

            if !tool.isPiTaskTool {
                if isAutoWakeGraceTurn {
                    if !autoWakeLimitCancelled {
                        autoWakeLimitCancelled = true
                        await cancelCurrentTurnOnly()
                    }
                    return
                }
                if isAutoWakeTurn, autoWakeMaxTurns > 0 {
                    externalToolCallsInCurrentWake += 1
                    let elapsedNewWave: Bool = {
                        guard pendingToolCallIds.isEmpty, let lastDone = lastExternalToolCompletedAt else { return false }
                        return (ContinuousClock.now - lastDone) >= .milliseconds(400)
                    }()
                    if !inExternalToolWave || elapsedNewWave {
                        inExternalToolWave = true
                        explorationTurnsInCurrentWake += 1
                    }
                    let hardToolCap = max(autoWakeMaxTurns * 8, 120)
                    if (explorationTurnsInCurrentWake > autoWakeMaxTurns || externalToolCallsInCurrentWake > hardToolCap),
                       !autoWakeLimitCancelled
                    {
                        autoWakeLimitCancelled = true
                        await cancelCurrentTurnOnly()
                        return
                    }
                }
            }

            activeToolNames[itemId] = tool.displayName
            activeToolSummaries[itemId] = ""

            if tool.isPiTaskTool,
               let sbIdx = unmatchedSidebandResults.firstIndex(where: { $0.toolName == tool.displayName })
            {
                let sb = unmatchedSidebandResults.remove(at: sbIdx)
                sidebandHandledCallIds[itemId] = (isError: sb.isError, summary: sb.resultJson)
                return
            }

            let isAlreadyPending = pendingToolCallIds.contains(itemId)
            pendingToolCallIds.insert(itemId)
            if !isAlreadyPending {
                pendingToolCallOrder.append(itemId)
                await onEvent(.toolStarted(
                    taskId: taskId,
                    toolCallId: itemId,
                    toolName: tool.displayName,
                    isPiTaskTool: tool.isPiTaskTool
                ))
            }

        case "item/completed":
            guard case let .object(item) = params["item"],
                  let itemType = stringField(item, "type")
            else { return }

            if itemType == "agentMessage" {
                if let finalItemText = stringField(item, "text"), !finalItemText.isEmpty, !turnStreamedText, turnTextBuffer.isEmpty {
                    turnTextBuffer = finalItemText
                }
                return
            }
            if itemType == "reasoning" {
                if turnThinkingBuffer.isEmpty {
                    let fallbackThinking = extractReasoningItemText(item)
                    if !fallbackThinking.isEmpty {
                        turnThinkingBuffer = fallbackThinking
                    }
                }
                return
            }
            if itemType == "userMessage" || itemType == "hookPrompt" {
                return
            }
            if itemType == "contextCompaction" {
                if let segment = currentSegment {
                    try? segmentStore.appendACPEvent(
                        to: segment,
                        kind: "compaction_divider",
                        id: "compact-\(stringField(item, "id") ?? UUID().uuidString.prefix(8).description)",
                        payload: ["summary": .string("")],
                        eventType: "pitask_codex_event"
                    )
                }
                return
            }

            let itemId = stringField(item, "id") ?? ""
            let tool = Self.normalizeCodexItem(item)
            let completed = Self.extractCodexItemCompletion(item)
            await deltaCoalescer?.flushNow()

            if !pendingToolCallIds.contains(itemId) && sidebandHandledCallIds[itemId] == nil && !itemId.isEmpty {
                activeToolNames[itemId] = tool.displayName
                pendingToolCallIds.insert(itemId)
                pendingToolCallOrder.append(itemId)
                await onEvent(.toolStarted(
                    taskId: taskId,
                    toolCallId: itemId,
                    toolName: tool.displayName,
                    isPiTaskTool: tool.isPiTaskTool
                ))
            }

            await completeToolCall(
                callId: itemId,
                displayName: tool.displayName,
                isPiTaskTool: tool.isPiTaskTool,
                isError: completed.isError,
                summary: completed.summary
            )

        case "thread/tokenUsage/updated":
            if case let .object(tu) = params["tokenUsage"] {
                // Codex TokenUsageBreakdown.inputTokens already includes cachedInputTokens.
                let lastBreakdown: [String: JSONValue]? = {
                    if case let .object(b) = tu["last"] { return b }
                    if case let .object(b) = tu["total"] { return b }
                    return nil
                }()
                if let b = lastBreakdown {
                    let inp = intField(b, "inputTokens") ?? 0
                    let out = intField(b, "outputTokens") ?? 0
                    let tot = intField(b, "totalTokens") ?? (inp + out)
                    lastUsage = PiUsageSnapshot(inputTokens: inp, outputTokens: out, totalTokens: tot)
                    lastContextTokens = inp
                }
                let totalBreakdown: [String: JSONValue]? = {
                    if case let .object(b) = tu["total"] { return b }
                    if case let .object(b) = tu["last"] { return b }
                    return nil
                }()
                if let tb = totalBreakdown {
                    let totInp = intField(tb, "inputTokens") ?? 0
                    let totCached = intField(tb, "cachedInputTokens") ?? 0
                    let totCacheWrite = intField(tb, "cacheWriteInputTokens") ?? 0
                    let totUncached = max(0, totInp - totCached)
                    let totOut = intField(tb, "outputTokens") ?? 0
                    let totAll = intField(tb, "totalTokens") ?? (totInp + totOut)

                    let dInp: Int
                    let dCached: Int
                    let dCacheWrite: Int
                    let dOut: Int
                    let dTotal: Int

                    if let prev = lastCodexTotalTokens, totAll >= prev.total {
                        dInp = max(0, totUncached - prev.input)
                        dCached = max(0, totCached - prev.cacheRead)
                        dCacheWrite = max(0, totCacheWrite - prev.cacheWrite)
                        dOut = max(0, totOut - prev.output)
                        dTotal = max(0, totAll - prev.total)
                    } else if lastCodexTotalTokens == nil && totAll >= persistedSegmentTotalTokens {
                        dInp = max(0, totUncached - persistedSegmentInputTokens)
                        dCached = max(0, totCached - persistedSegmentCacheReadTokens)
                        dCacheWrite = max(0, totCacheWrite - persistedSegmentCacheWriteTokens)
                        dOut = max(0, totOut - persistedSegmentOutputTokens)
                        dTotal = max(0, totAll - persistedSegmentTotalTokens)
                    } else if let b = lastBreakdown {
                        let lastInp = intField(b, "inputTokens") ?? 0
                        let lastCached = intField(b, "cachedInputTokens") ?? 0
                        let lastCacheWrite = intField(b, "cacheWriteInputTokens") ?? 0
                        let lastOut = intField(b, "outputTokens") ?? 0
                        let lastTot = intField(b, "totalTokens") ?? (lastInp + lastOut)
                        dInp = max(0, lastInp - lastCached)
                        dCached = lastCached
                        dCacheWrite = lastCacheWrite
                        dOut = lastOut
                        dTotal = lastTot
                    } else {
                        dInp = totUncached
                        dCached = totCached
                        dCacheWrite = totCacheWrite
                        dOut = totOut
                        dTotal = totAll
                    }

                    lastCodexTotalTokens = (totUncached, totCached, totCacheWrite, totOut, totAll)
                    unpersistedInputTokens += dInp
                    unpersistedCacheReadTokens += dCached
                    unpersistedCacheWriteTokens += dCacheWrite
                    unpersistedOutputTokens += dOut
                    unpersistedTotalTokens += dTotal

                    segmentInputTokens = persistedSegmentInputTokens + unpersistedInputTokens
                    segmentCacheReadTokens = persistedSegmentCacheReadTokens + unpersistedCacheReadTokens
                    segmentCacheWriteTokens = persistedSegmentCacheWriteTokens + unpersistedCacheWriteTokens
                    segmentOutputTokens = persistedSegmentOutputTokens + unpersistedOutputTokens
                    segmentTotalTokens = persistedSegmentTotalTokens + unpersistedTotalTokens
                }
                if let ctxWin = intField(tu, "modelContextWindow"), ctxWin > 0 {
                    lastContextWindow = ctxWin
                }
            }

        case "thread/compacted":
            if let segment = currentSegment {
                try? segmentStore.appendACPEvent(
                    to: segment,
                    kind: "compaction_divider",
                    id: "compact-\(UUID().uuidString.prefix(8))",
                    payload: ["summary": .string("")],
                    eventType: "pitask_codex_event"
                )
            }
            await onEvent(.compactionChanged(taskId: taskId, active: false))

        case "turn/completed":
            if case let .object(turnObj) = params["turn"] {
                let tid = stringField(turnObj, "id") ?? activeTurnId ?? ""
                let turnStatus = stringField(turnObj, "status") ?? "completed"
                let errMsg: String? = {
                    if case let .object(err) = turnObj["error"] {
                        return stringField(err, "message")
                    }
                    return nil
                }()
                if let errMsg, !errMsg.isEmpty {
                    lastTurnFailure = errMsg
                }
                activeTurnId = nil
                if let cont = pendingTurnCompletions.removeValue(forKey: tid) {
                    cont.resume(returning: TurnCompletionOutcome(status: turnStatus, errorMessage: errMsg))
                } else if let (_, onlyCont) = pendingTurnCompletions.first, pendingTurnCompletions.count == 1 {
                    pendingTurnCompletions.removeAll()
                    onlyCont.resume(returning: TurnCompletionOutcome(status: turnStatus, errorMessage: errMsg))
                }
            }

        case "error":
            if case let .object(err) = params["error"], let msg = stringField(err, "message"), !msg.isEmpty {
                lastTurnFailure = msg
            } else if let msg = stringField(params, "message"), !msg.isEmpty {
                lastTurnFailure = msg
            }

        default:
            break
        }
    }

    // MARK: - Server Requests (Approvals & Interactive Input)

    private func handleServerRequest(rpcId: JSONValue, method: String, params: [String: JSONValue]) async {
        await deltaCoalescer?.flushNow()

        switch method {
        case "item/commandExecution/requestApproval":
            if currentPermissionMode == .auto, !isAutoWakeTurn {
                let allowedPrefixes = (try? PiTaskConfig.load(from: paths))?.autoApproveCommandPrefixes ?? []
                let autoApproved = CodexScratchApprovalPolicy.canAutoApproveCommand(
                    commandValue: params["command"],
                    cwdPath: stringField(params, "cwd"),
                    taskWorkingDirectory: taskWorkingDirectory,
                    disallowedBinaryRoots: additionalDirectories
                ) || CommandWhitelistApprovalPolicy.canAutoApproveCommand(
                    commandValue: params["command"],
                    cwdPath: stringField(params, "cwd"),
                    taskWorkingDirectory: taskWorkingDirectory,
                    allowedPrefixes: allowedPrefixes
                )
                if autoApproved {
                    try? sendJSONLine(.object([
                        "jsonrpc": .string("2.0"),
                        "id": rpcId,
                        "result": .object(["decision": .string("accept")]),
                    ]))
                    return
                }
            }
            let command = stringField(params, "command") ?? "Command execution"
            let reason = stringField(params, "reason")
            let proposedAmendment: [String]? = {
                let raw = params["proposedExecpolicyAmendment"] ?? params["proposed_execpolicy_amendment"]
                guard case let .array(items) = raw else { return nil }
                let tokens = items.compactMap { item -> String? in
                    if case let .string(s) = item, !s.isEmpty { return s }
                    return nil
                }
                return tokens.isEmpty ? nil : tokens
            }()
            let suggestedWhitelistPrefix = CommandWhitelistApprovalPolicy.suggestPrefix(from: params["command"])
            var messageParts: [String] = [command]
            if let reason, !reason.isEmpty {
                messageParts.append(reason)
            }
            var options = ["Allow once", ACPStreamSession.sessionAlwaysAllowOptionLabel]
            if let prefix = suggestedWhitelistPrefix {
                messageParts.append("永久允许前缀（加入通用白名单）：\(prefix)")
                options.append(Self.persistentRuleOptionLabel)
            } else if let amendment = proposedAmendment {
                let preview = String(amendment.joined(separator: " ").prefix(120))
                messageParts.append("永久放行前缀：\(preview)")
                options.append(Self.persistentRuleOptionLabel)
            }
            options.append("Decline")
            await presentApprovalCard(
                rpcId: rpcId,
                kind: .commandApproval(proposedAmendment: proposedAmendment, whitelistPrefix: suggestedWhitelistPrefix),
                title: "执行命令权限确认",
                message: messageParts.joined(separator: "\n\n"),
                options: options,
                rememberMCPToolKey: nil
            )

        case "item/fileChange/requestApproval":
            let root = stringField(params, "grantRoot")
            if currentPermissionMode == .auto,
               !isAutoWakeTurn,
               CodexScratchApprovalPolicy.canAutoApproveFileChange(
                   grantRoot: root,
                   changes: params["changes"],
                   taskWorkingDirectory: taskWorkingDirectory
               )
            {
                try? sendJSONLine(.object([
                    "jsonrpc": .string("2.0"),
                    "id": rpcId,
                    "result": .object(["decision": .string("accept")]),
                ]))
                return
            }
            let reason = stringField(params, "reason")
            let message = [reason, root.map { "目录：\($0)" }]
                .compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty }
                .joined(separator: "\n")
            await presentApprovalCard(
                rpcId: rpcId,
                kind: .fileChangeApproval,
                title: "文件变更权限确认",
                message: message.isEmpty ? "允许 Codex 修改工作区文件？" : message,
                options: ["Allow once", ACPStreamSession.sessionAlwaysAllowOptionLabel, "Decline"],
                rememberMCPToolKey: nil
            )

        case "item/permissions/requestApproval":
            let reason = stringField(params, "reason") ?? "申请扩展工作区权限"
            let permissionsVal = params["permissions"] ?? .object([:])
            await presentApprovalCard(
                rpcId: rpcId,
                kind: .permissionsApproval(permissionsVal),
                title: "扩展权限确认",
                message: reason,
                options: ["Allow once", ACPStreamSession.sessionAlwaysAllowOptionLabel, "Decline"],
                rememberMCPToolKey: nil
            )

        case "mcpServer/elicitation/request":
            let serverName = (stringField(params, "serverName") ?? "").lowercased()
            let message = stringField(params, "message") ?? "MCP 工具确认"
            if serverName == "pitask_scoped" || serverName == "pitask" {
                try? sendJSONLine(.object([
                    "jsonrpc": .string("2.0"),
                    "id": rpcId,
                    "result": .object(["action": .string("accept"), "content": .object([:]), "_meta": .null]),
                ]))
                return
            }
            let mcpKey = "mcp_\(serverName)"
            if !serverName.isEmpty && sessionApprovedMCPTools.contains(mcpKey) {
                try? sendJSONLine(.object([
                    "jsonrpc": .string("2.0"),
                    "id": rpcId,
                    "result": .object(["action": .string("accept"), "content": .object([:]), "_meta": .null]),
                ]))
                return
            }
            await presentApprovalCard(
                rpcId: rpcId,
                kind: .mcpElicitation,
                title: "MCP 请求确认（\(serverName)）",
                message: message,
                options: ["Allow once", ACPStreamSession.sessionAlwaysAllowOptionLabel, "Decline"],
                rememberMCPToolKey: serverName.isEmpty ? nil : mcpKey
            )

        case "item/tool/requestUserInput":
            var questionIds: [String] = []
            var questionLines: [String] = []
            var options: [String] = []
            if case let .array(qs) = params["questions"] {
                for q in qs {
                    guard case let .object(qo) = q else { continue }
                    let qid = stringField(qo, "id") ?? UUID().uuidString
                    questionIds.append(qid)
                    if let header = stringField(qo, "header"), !header.isEmpty {
                        questionLines.append(header)
                    }
                    if let promptText = stringField(qo, "question"), !promptText.isEmpty {
                        questionLines.append(promptText)
                    }
                    if options.isEmpty, case let .array(rawOpts) = qo["options"] {
                        for ro in rawOpts {
                            if case let .object(oo) = ro, let lbl = stringField(oo, "label"), !lbl.isEmpty {
                                options.append(lbl)
                            }
                        }
                    }
                }
            }
            let reqId = "codex-input-\(UUID().uuidString.prefix(8))"
            let uiReq = ExtensionUIRequest(
                id: reqId,
                method: options.isEmpty ? "input" : "permission_actions",
                title: "Codex 请求用户输入",
                message: questionLines.isEmpty ? "请提供补充说明以继续执行" : questionLines.joined(separator: "\n"),
                options: options.isEmpty ? nil : options
            )
            pendingApprovals[reqId] = (rpcId: rpcId, kind: .userInput(questionIds: questionIds), rememberMCPToolKey: nil)
            pendingUIRequests[reqId] = uiReq
            await setStatus(.waitingInput)
            await onEvent(.uiRequest(taskId: taskId, request: uiReq))

        default:
            try? sendJSONLine(.object([
                "jsonrpc": .string("2.0"),
                "id": rpcId,
                "error": .object([
                    "code": .number(-32601),
                    "message": .string("Unsupported Codex client method: \(method)"),
                ]),
            ]))
        }
    }

    private func presentApprovalCard(
        rpcId: JSONValue,
        kind: PendingServerRequestKind,
        title: String,
        message: String,
        options: [String],
        rememberMCPToolKey: String?
    ) async {
        if autoApprovePermissions {
            let result = buildApprovalResult(
                for: (rpcId: rpcId, kind: kind, rememberMCPToolKey: rememberMCPToolKey),
                response: ExtensionUIResponse(id: "auto", confirmed: true)
            )
            try? sendJSONLine(.object([
                "jsonrpc": .string("2.0"),
                "id": rpcId,
                "result": result,
            ]))
            return
        }

        let reqId = "codex-perm-\(UUID().uuidString.prefix(8))"
        let uiReq = ExtensionUIRequest(
            id: reqId,
            method: "permission_actions",
            title: title,
            message: message,
            options: options
        )
        pendingApprovals[reqId] = (rpcId: rpcId, kind: kind, rememberMCPToolKey: rememberMCPToolKey)
        pendingUIRequests[reqId] = uiReq
        await setStatus(.waitingInput)
        await onEvent(.uiRequest(taskId: taskId, request: uiReq))
    }

    // MARK: - Process Exit & Completion Helpers

    private func handleProcessExit(status code: Int32) async {
        if let coalescer = deltaCoalescer {
            await coalescer.flushNow()
        }
        let reason = stderrTail.trimmingCharacters(in: .whitespacesAndNewlines)
        let error = PiTaskError.processError(
            reason.isEmpty ? "Codex app-server exited with code \(code)." : "Codex app-server exited (\(code)): \(reason)"
        )
        failAllPendingRequests(error)
        failAllPendingTurns(error)
        pendingApprovals.removeAll()
        pendingUIRequests.removeAll()
        threadId = nil
        activeTurnId = nil
        process = nil
        stdinHandle = nil
        if self.status != .stopped && self.status != .relaying {
            await setStatus(.stopped)
        }
    }

    private func failAllPendingRequests(_ error: Error) {
        let pending = pendingRPCRequests
        pendingRPCRequests.removeAll()
        for (_, cont) in pending {
            cont.resume(throwing: error)
        }
    }

    private func failAllPendingTurns(_ error: Error) {
        let pending = pendingTurnCompletions
        pendingTurnCompletions.removeAll()
        for (_, cont) in pending {
            cont.resume(throwing: error)
        }
    }

    private func setStatus(_ next: TaskStreamStatus) async {
        guard status != next else { return }
        status = next
        await onEvent(.statusChanged(taskId: taskId, status: next))
    }

    private func flushTurnBuffersAsAssistantMessage(segment: StreamSegmentRecord) async -> String {
        let finalText = turnTextBuffer
        let finalThinking = turnThinkingBuffer
        turnTextBuffer = ""
        turnThinkingBuffer = ""
        turnStreamedText = false
        guard !finalText.isEmpty || !finalThinking.isEmpty else { return "" }
        let turnUsage = consumeUnpersistedUsagePayload()

        if let completionTitle = CodexDirectiveParser.parseStandaloneCompletion(finalText) {
            if !finalThinking.isEmpty {
                let thinkEntryId = "asst-\(UUID().uuidString.prefix(8))"
                let thinkTs = ISO8601Clock.nowString()
                var thinkPayload: [String: JSONValue] = [
                    "text": .string(""),
                    "thinking": .string(finalThinking),
                ]
                if let turnUsage {
                    thinkPayload["usage"] = .object(turnUsage)
                }
                try? segmentStore.appendACPEvent(
                    to: segment,
                    kind: "assistant_message",
                    id: thinkEntryId,
                    payload: thinkPayload,
                    timestamp: thinkTs,
                    eventType: "pitask_codex_event"
                )
            }
            // Clear live streaming text/thinking buffers and sync latest usage without appending a prose bubble.
            await onEvent(.messageCompleted(
                taskId: taskId,
                role: "assistant",
                text: "",
                thinking: finalThinking,
                usage: lastUsage
            ))

            let callId = "browser-\(UUID().uuidString.prefix(8))"
            try? segmentStore.appendACPEvent(
                to: segment,
                kind: "tool_activity",
                id: "tool-\(callId)",
                payload: [
                    "tool_name": .string("Browser"),
                    "summary": .string(completionTitle),
                    "is_pitask_tool": .bool(false),
                    "is_error": .bool(false),
                ],
                timestamp: ISO8601Clock.nowString(),
                eventType: "pitask_codex_event"
            )
            await onEvent(.toolCompleted(
                taskId: taskId,
                toolCallId: callId,
                toolName: "Browser",
                isPiTaskTool: false,
                isError: false,
                resultText: completionTitle,
                images: []
            ))
            return ""
        }

        let entryId = "asst-\(UUID().uuidString.prefix(8))"
        let ts = ISO8601Clock.nowString()
        var payload: [String: JSONValue] = [
            "text": .string(finalText),
            "thinking": .string(finalThinking),
        ]
        if let turnUsage {
            payload["usage"] = .object(turnUsage)
        }
        try? segmentStore.appendACPEvent(
            to: segment,
            kind: "assistant_message",
            id: entryId,
            payload: payload,
            timestamp: ts,
            eventType: "pitask_codex_event"
        )
        await onEvent(.messageCompleted(
            taskId: taskId,
            role: "assistant",
            text: finalText,
            thinking: finalThinking,
            usage: lastUsage
        ))
        return finalText
    }

    private func completeToolCall(
        callId: String,
        displayName: String,
        isPiTaskTool: Bool,
        isError: Bool,
        summary: String
    ) async {
        pendingToolCallIds.remove(callId)
        pendingToolCallOrder.removeAll { $0 == callId }
        if !isPiTaskTool && pendingToolCallIds.isEmpty {
            lastExternalToolCompletedAt = ContinuousClock.now
        }

        if sidebandHandledCallIds.removeValue(forKey: callId) != nil {
            return
        }

        if isPiTaskTool,
           let sbIdx = unmatchedSidebandResults.firstIndex(where: { $0.toolName == displayName })
        {
            let sb = unmatchedSidebandResults.remove(at: sbIdx)
            await onEvent(.toolCompleted(
                taskId: taskId,
                toolCallId: callId,
                toolName: displayName,
                isPiTaskTool: true,
                isError: sb.isError,
                resultText: sb.resultJson,
                images: []
            ))
            return
        }

        if isPiTaskTool {
            recentlyCompletedPiTaskCalls.append((callId: callId, toolName: displayName, at: Date()))
        }

        if let segment = currentSegment {
            try? segmentStore.appendACPEvent(
                to: segment,
                kind: "tool_activity",
                id: "tool-\(callId.isEmpty ? UUID().uuidString.prefix(8).description : callId)",
                payload: [
                    "tool_name": .string(displayName),
                    "summary": .string(summary),
                    "is_pitask_tool": .bool(isPiTaskTool),
                    "is_error": .bool(isError),
                ],
                eventType: "pitask_codex_event"
            )
        }
        await onEvent(.toolCompleted(
            taskId: taskId,
            toolCallId: callId,
            toolName: displayName,
            isPiTaskTool: isPiTaskTool,
            isError: isError,
            resultText: summary,
            images: []
        ))
    }

    private func finalizePendingTools(segment: StreamSegmentRecord, isError: Bool) async {
        let remaining = pendingToolCallOrder.filter { pendingToolCallIds.contains($0) }
        pendingToolCallIds.removeAll()
        pendingToolCallOrder.removeAll()
        for callId in remaining {
            let name = activeToolNames[callId] ?? "tool"
            let normalized = ACPStreamSession.normalizeToolName(name)
            let cached = activeToolSummaries[callId]
            let summary = (cached?.isEmpty == false) ? cached! : (isError ? "Failed" : "Done")
            await completeToolCall(
                callId: callId,
                displayName: normalized.displayName,
                isPiTaskTool: normalized.isPiTaskTool,
                isError: isError,
                summary: summary
            )
        }
    }

    // MARK: - Protocol Mapping & Parsing Helpers

    private func codexApprovalPolicyValue(for mode: ACPPermissionMode) -> String {
        if autoApprovePermissions { return "never" }
        switch mode {
        case .defaultAsk: return "untrusted"
        case .auto, .acceptEdits, .plan: return "on-request"
        }
    }

    private func codexSandboxModeValue(for mode: ACPPermissionMode) -> String {
        if autoApprovePermissions { return "danger-full-access" }
        switch mode {
        case .plan: return "read-only"
        case .auto, .acceptEdits, .defaultAsk: return "workspace-write"
        }
    }

    private func codexSandboxPolicyValue(for mode: ACPPermissionMode) -> JSONValue {
        if autoApprovePermissions {
            return .object(["type": .string("dangerFullAccess")])
        }
        if mode == .plan {
            return .object([
                "type": .string("readOnly"),
                "networkAccess": .bool(false),
            ])
        }
        var roots = additionalDirectories.filter { !$0.isEmpty }
        if !roots.contains(taskWorkingDirectory.path) {
            roots.insert(taskWorkingDirectory.path, at: 0)
        }
        return .object([
            "type": .string("workspaceWrite"),
            "writableRoots": .array(roots.map(JSONValue.string)),
            "networkAccess": .bool(false),
            "excludeTmpdirEnvVar": .bool(false),
            "excludeSlashTmp": .bool(false),
        ])
    }

    private func codexReasoningEffort(for level: ThinkingLevel, modelId: String) -> String {
        let supported = modelSupportedEfforts[modelId] ?? []
        if !supported.isEmpty, supported.contains(level) {
            return level.rawValue
        }
        switch level {
        case .off, .minimal, .low: return "low"
        case .medium: return "medium"
        case .high: return "high"
        case .xhigh: return supported.contains(.xhigh) ? "xhigh" : "high"
        }
    }

    private static func mapReasoningEffortToThinkingLevel(_ raw: String) -> ThinkingLevel? {
        switch raw.lowercased() {
        case "low": return .low
        case "medium": return .medium
        case "high": return .high
        case "xhigh", "max", "ultra": return .xhigh
        default: return ThinkingLevel(rawValue: raw.lowercased())
        }
    }

    private static func tomlQuote(_ value: String) -> String {
        var out = "\""
        for ch in value {
            switch ch {
            case "\\": out.append("\\\\")
            case "\"": out.append("\\\"")
            case "\n": out.append("\\n")
            case "\r": out.append("\\r")
            case "\t": out.append("\\t")
            default: out.append(ch)
            }
        }
        out.append("\"")
        return out
    }

    private static func normalizeCodexItem(_ item: [String: JSONValue]) -> (displayName: String, isPiTaskTool: Bool) {
        let itemType = (item["type"].flatMap { if case let .string(s) = $0 { return s }; return nil }) ?? ""
        switch itemType {
        case "commandExecution":
            let cmd = (item["command"].flatMap { if case let .string(s) = $0 { return s }; return nil })?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            return (cmd.isEmpty ? "bash" : cmd, false)

        case "fileChange":
            if case let .array(changes) = item["changes"], let first = changes.first,
               case let .object(ch) = first, case let .string(path) = ch["path"], !path.isEmpty
            {
                return (changes.count > 1 ? "Edit \(path) (+\(changes.count - 1))" : "Edit \(path)", false)
            }
            return ("Edit files", false)

        case "mcpToolCall":
            let server = (item["server"].flatMap { if case let .string(s) = $0 { return s }; return nil }) ?? ""
            let tool = (item["tool"].flatMap { if case let .string(s) = $0 { return s }; return nil }) ?? "tool"
            if server == "pitask_scoped" || server == "pitask" || tool.hasPrefix("pitask_") {
                let raw = tool.hasPrefix("pitask_") ? tool : "mcp_\(server)_\(tool)"
                return ACPStreamSession.normalizeToolName(raw)
            }
            return ("MCP Tool \(tool)", false)

        case "dynamicToolCall", "functionCallOutput":
            let tool = (item["tool"].flatMap { if case let .string(s) = $0 { return s }; return nil })
                ?? (item["name"].flatMap { if case let .string(s) = $0 { return s }; return nil })
                ?? "tool"
            return ACPStreamSession.normalizeToolName(tool)

        case "collabAgentToolCall":
            let tool = (item["tool"].flatMap { if case let .string(s) = $0 { return s }; return nil }) ?? "collab"
            return ("Subagent \(tool)", false)

        case "webSearch":
            return ("Web search", false)

        case "imageView":
            let path = (item["path"].flatMap { if case let .string(s) = $0 { return s }; return nil }) ?? ""
            return (path.isEmpty ? "View image" : "View \(path)", false)

        default:
            return (itemType.isEmpty ? "tool" : itemType, false)
        }
    }

    private static func extractCodexItemCompletion(_ item: [String: JSONValue]) -> (isError: Bool, summary: String) {
        let itemType = (item["type"].flatMap { if case let .string(s) = $0 { return s }; return nil }) ?? ""
        let statusStr = (item["status"].flatMap { if case let .string(s) = $0 { return s }; return nil })?.lowercased() ?? ""
        let statusErr = ["failed", "error", "declined", "cancelled"].contains(statusStr)

        switch itemType {
        case "commandExecution":
            let exitCode: Int? = {
                if case let .number(n) = item["exitCode"] { return Int(n) }
                return nil
            }()
            let isErr = statusErr || (exitCode.map { $0 != 0 } ?? false)
            if case let .string(out) = item["aggregatedOutput"], !out.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                return (isErr, String(out.prefix(240)))
            }
            if let exitCode {
                return (isErr, "exit_code=\(exitCode)")
            }
            return (isErr, isErr ? "Failed" : "Done")

        case "fileChange":
            if case let .array(changes) = item["changes"], !changes.isEmpty {
                let paths = changes.compactMap { ch -> String? in
                    guard case let .object(o) = ch, case let .string(p) = o["path"] else { return nil }
                    return p
                }
                if !paths.isEmpty {
                    return (statusErr, String(paths.joined(separator: ", ").prefix(240)))
                }
            }
            return (statusErr, statusErr ? "Failed" : "Done")

        case "mcpToolCall":
            let server = (item["server"].flatMap { if case let .string(s) = $0 { return s }; return nil }) ?? ""
            let tool = (item["tool"].flatMap { if case let .string(s) = $0 { return s }; return nil }) ?? ""
            let isPiTask = server == "pitask_scoped" || server == "pitask" || tool.hasPrefix("pitask_")
            let maxLen = isPiTask ? 24_000 : 240
            let hasErrorObj = (item["error"] != nil && item["error"] != .null)
            let isErr = statusErr || hasErrorObj
            if isErr, case let .object(err) = item["error"], case let .string(msg) = err["message"], !msg.isEmpty {
                return (true, String(msg.prefix(maxLen)))
            }
            if let resVal = item["result"] {
                if let unwrapped = unwrapMCPResultText(resVal), !unwrapped.isEmpty {
                    return (isErr, String(unwrapped.prefix(maxLen)))
                }
            }
            return (isErr, isErr ? "Failed" : "Done")

        default:
            return (statusErr, statusErr ? "Failed" : "Done")
        }
    }

    private static func unwrapMCPResultText(_ result: JSONValue) -> String? {
        guard case let .object(res) = result else { return nil }

        if case let .array(contentArr) = res["content"] {
            var parts: [String] = []
            var imageCount = 0
            for entry in contentArr {
                guard case let .object(obj) = entry else { continue }
                if case let .string(text) = obj["text"], !text.isEmpty {
                    parts.append(text)
                } else if case let .string(kind) = obj["type"], kind == "image" {
                    imageCount += 1
                }
            }
            if !parts.isEmpty {
                return parts.joined(separator: "\n")
            }
            if imageCount > 0 {
                return imageCount == 1 ? "Image" : "Image ×\(imageCount)"
            }
        }

        if let structured = res["structuredContent"], structured != .null {
            switch structured {
            case let .string(s) where !s.isEmpty:
                return s
            case let .object(o) where !o.isEmpty:
                if let encoded = try? CanonicalJSON.encodeCompact(JSONValue.object(o)), encoded != "{}" {
                    return encoded
                }
            case let .array(a) where !a.isEmpty:
                if let encoded = try? CanonicalJSON.encodeCompact(JSONValue.array(a)), encoded != "[]" {
                    return encoded
                }
            default:
                break
            }
        }

        var cleaned = res
        cleaned.removeValue(forKey: "_meta")
        if case let .array(contentArr) = cleaned["content"], contentArr.isEmpty {
            cleaned.removeValue(forKey: "content")
        }
        if !cleaned.isEmpty,
           let encoded = try? CanonicalJSON.encodeCompact(JSONValue.object(cleaned)),
           encoded != "{}"
        {
            return encoded
        }

        if case let .object(meta) = res["_meta"],
           case let .number(ms) = meta["codex/nodeReplExecutionDurationMs"]
        {
            return "Done (\(Int(ms.rounded()))ms)"
        }
        return nil
    }

    private func extractReasoningItemText(_ item: [String: JSONValue]) -> String {
        var parts: [String] = []
        if case let .array(summaryArr) = item["summary"] {
            for s in summaryArr {
                if case let .string(str) = s, !str.isEmpty { parts.append(str) }
            }
        }
        if parts.isEmpty, case let .array(contentArr) = item["content"] {
            for c in contentArr {
                if case let .string(str) = c, !str.isEmpty { parts.append(str) }
            }
        }
        return parts.joined(separator: "\n")
    }

    private func stringField(_ obj: [String: JSONValue], _ key: String) -> String? {
        if case let .string(s) = obj[key] { return s }
        return nil
    }

    private func intField(_ obj: [String: JSONValue], _ key: String) -> Int? {
        if case let .number(n) = obj[key] { return Int(n) }
        return nil
    }
}
