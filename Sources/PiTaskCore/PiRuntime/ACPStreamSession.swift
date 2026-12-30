import Darwin
import Foundation

/// Manages a single Task or Temporary Session backed by an Agent Client Protocol (ACP)
/// stdio JSON-RPC 2.0 server (Google Antigravity CLI `agy acp --stdio`).
///
/// Design invariants:
/// - Strict `0x0A` byte framing via `ByteLineSplitter` (never `FileHandle.bytes.lines`).
/// - 30fps streaming delta coalescing via `DeltaCoalescer`.
/// - Physical isolation: subprocess `cwd` is always the task/session directory; bound repo paths
///   are passed explicitly via `--add-dir`.
/// - Host-scoped MCP injection: passes `pitask mcp --task <taskId>` (or `--session <sessionId>`)
///   so the server enforces strict ownership and relays rich `pitask_*` capsules over `pitask.sock`.
/// - Honest persistence: ACP events are persisted locally as `pitask_acp_event` JSONL lines inside
///   `streams/<task-id>/segment-NNNN.jsonl` (never faking Pi raw JSONL).
public actor ACPStreamSession: AgentStreamDriver {
    public nonisolated let taskId: String
    public nonisolated let projectId: String
    public nonisolated let isTemporary: Bool
    public nonisolated let runtimeKind: AgentRuntimeKind = .agyACP
    public nonisolated let supportsMidTurnSteer: Bool = false

    public nonisolated let taskWorkingDirectory: URL
    public nonisolated let additionalDirectories: [String]
    public nonisolated let paths: PiTaskPaths
    public nonisolated let segmentStore: StreamSegmentStore

    private let agyBinary: String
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

    public static let sessionAlwaysAllowOptionLabel = "Allow always (session)"

    private var nextRequestId: Int = 1
    private var pendingRPCRequests: [Int: CheckedContinuation<JSONValue, Error>] = [:]
    private var pendingPermissions: [String: (
        rpcId: JSONValue,
        optionIdsByLabel: [String: String],
        fallbackCancel: Bool,
        rememberMCPToolKey: String?,
        allowOptionId: String?,
        whitelistPrefix: String?
    )] = [:]
    private var sessionApprovedMCPTools = Set<String>()

    public private(set) var status: TaskStreamStatus = .stopped
    public private(set) var currentSegment: StreamSegmentRecord?
    public private(set) var lastAssistantText: String = ""
    public private(set) var pendingUIRequests: [String: ExtensionUIRequest] = [:]
    public var lastProvider: String { currentModelId.isEmpty ? "" : "antigravity" }
    public var lastModelId: String { currentModelId }
    private var retired = false
    private var stopping: Task<Void, Never>?
    private var startupTask: Task<Void, Error>?

    // Negotiated ACP state
    private var acpSessionId: String?
    private var supportsSystemPromptAppend = false
    private var supportsResume = false
    private var supportsLoad = false
    private var needsInitialPromptContextFallback = false
    private var isReplayingHistory = false

    private var currentModelId: String = ""
    private var usesConfigOptionModel = false
    private var currentThinkingLevel: ThinkingLevel = .medium
    private var currentPermissionMode: ACPPermissionMode
    private var desiredPermissionMode: ACPPermissionMode
    private var serverReportedPermissionMode: ACPPermissionMode?
    private var availableModels: [PiModelInfo] = []
    private var availableThinkingLevels: [ThinkingLevel] = []
    private var availableCommands: [PiCommandInfo] = []
    private var lastContextTokens: Int = 0
    private var lastContextWindow: Int = 0
    private var lastCostUsd: Double = 0
    private var isCompacting: Bool = false
    private var recordedExplicitCompactionThisTurn: Bool = false

    // Active turn accumulation & sideband MCP correlation
    private var turnTextBuffer = ""
    private var turnThinkingBuffer = ""
    private var activeToolNames: [String: String] = [:]
    private var activeToolSummaries: [String: String] = [:]
    private var pendingToolCallIds = Set<String>()
    private var pendingToolCallOrder: [String] = []
    private var sidebandHandledCallIds: [String: (isError: Bool, summary: String)] = [:]
    private var recentlyCompletedPlaceholderCalls: [(callId: String, toolName: String, at: Date)] = []
    private var unmatchedSidebandResults: [(callId: String, toolName: String, isError: Bool, resultJson: String, at: Date)] = []
    private var queuedFollowUps: [QueuedFollowUp] = []
    private var isAutoWakeTurn = false
    private var isAutoWakeGraceTurn = false
    private var inExternalToolWave = false
    private var lastExternalToolCompletedAt: ContinuousClock.Instant?
    private var explorationTurnsInCurrentWake = 0
    private var externalToolCallsInCurrentWake = 0
    private var autoWakeLimitCancelled = false

    public init(
        taskId: String,
        projectId: String = "",
        isTemporary: Bool = false,
        taskWorkingDirectory: URL,
        additionalDirectories: [String] = [],
        paths: PiTaskPaths,
        segmentStore: StreamSegmentStore,
        agyBinary: String = "agy",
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
        self.agyBinary = agyBinary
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
        guard isTemporary, !status.isBusy, pendingPermissions.isEmpty else {
            throw PiTaskError.conflict("Session still has work in progress")
        }
        retired = true
        await stop()
    }

    public func startIfNeeded() async throws {
        try Task.checkCancellation()
        guard stopping == nil else { throw PiTaskError.conflict("Session is stopping") }
        guard !retired else { throw PiTaskError.conflict("Session has closed") }
        if let process, process.isRunning, acpSessionId != nil {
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
        let segment = try segmentStore.ensureActiveSegment(taskId: taskId, runtime: .agyACP)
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
            guard let resolvedAgy = ShellEnvironmentResolver.shared.resolveExecutable(agyBinary, additionalPathDirs: extraPathDirs) else {
                throw PiTaskError.notFound("Could not locate `\(agyBinary)` executable in login shell PATH.")
            }
            var args = ["acp", "--stdio"]
            for dir in additionalDirectories where !dir.isEmpty {
                args.append(contentsOf: ["--add-dir", dir])
            }
            if autoApprovePermissions {
                args.append("--dangerously-skip-permissions")
            }
            proc.executableURL = URL(fileURLWithPath: resolvedAgy)
            proc.arguments = args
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
        self.acpSessionId = nil
        self.serverReportedPermissionMode = nil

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
            throw PiTaskError.processError("Failed to launch ACP runtime: \(error.localizedDescription)")
        }

        self.process = proc

        // 1. ACP initialize handshake
        do {
            let initResult = try await sendRPCRequest(method: "initialize", params: .object([
                "protocolVersion": .number(1),
                "clientCapabilities": .object([
                    "fs": .object(["readTextFile": .bool(false), "writeTextFile": .bool(false)]),
                    "terminal": .bool(false),
                ]),
                "clientInfo": .object([
                    "name": .string("PiTask"),
                    "version": .string("0.8.0"),
                ]),
            ]))
            parseInitializeCapabilities(initResult)

            // 2. Resume existing external session or create a new ACP session
            let mcpServers = buildScopedMCPServers(pitaskBin: resolvedPitaskBin)
            if !segment.externalSessionId.isEmpty {
                try await resumeOrFail(
                    externalSessionId: segment.externalSessionId,
                    segment: segment,
                    mcpServers: mcpServers
                )
            } else {
                try await createNewSession(segment: segment, mcpServers: mcpServers)
            }

            await setStatus(.idle)
        } catch {
            await stop()
            throw error
        }
    }

    private func parseInitializeCapabilities(_ result: JSONValue) {
        guard case let .object(obj) = result,
              case let .object(caps) = obj["agentCapabilities"]
        else { return }

        if case let .bool(load) = caps["loadSession"] {
            supportsLoad = load
        }
        if case let .object(sc) = caps["sessionCapabilities"] {
            supportsResume = sc["resume"] != nil
            if sc["load"] != nil { supportsLoad = true }
        }
        if case let .object(meta) = caps["_meta"],
           case let .object(agy) = meta["antigravity"],
           case let .object(sp) = agy["systemPrompt"],
           case let .bool(canAppend) = sp["append"]
        {
            supportsSystemPromptAppend = canAppend
        }
    }

    private func buildScopedMCPServers(pitaskBin: String) -> [JSONValue] {
        var args = ["mcp"]
        var envList: [JSONValue] = [
            .object(["name": .string("PITASK_DATA_DIR"), "value": .string(paths.dataDir.path)]),
            .object(["name": .string("PITASK_APP_SUPPORT_DIR"), "value": .string(paths.appSupportDir.path)]),
            .object(["name": .string("PITASK_RUNTIME"), "value": .string("acp")]),
        ]
        if isTemporary {
            args.append(contentsOf: ["--session", taskId])
            envList.append(.object(["name": .string("PITASK_SESSION_ID"), "value": .string(taskId)]))
        } else {
            args.append(contentsOf: ["--task", taskId])
            envList.append(.object(["name": .string("PITASK_TASK_ID"), "value": .string(taskId)]))
        }
        return [
            .object([
                "name": .string("pitask_scoped"),
                "command": .string(pitaskBin),
                "args": .array(args.map { .string($0) }),
                "env": .array(envList),
            ]),
        ]
    }

    private func isCompatibleACPModel(_ modelId: String) -> Bool {
        let trimmed = modelId.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return false }
        let lower = trimmed.lowercased()
        if lower.hasPrefix("gpt-")
            || lower.hasPrefix("o1")
            || lower.hasPrefix("o3")
            || lower.hasPrefix("o4")
            || lower.hasPrefix("codex")
        {
            return false
        }
        if !availableModels.isEmpty {
            return availableModels.contains { $0.modelId == trimmed }
        }
        return true
    }

    private func createNewSession(segment: StreamSegmentRecord, mcpServers: [JSONValue]) async throws {
        lastContextTokens = 0
        lastCostUsd = 0
        isCompacting = false
        recordedExplicitCompactionThisTurn = false
        var params: [String: JSONValue] = [
            "cwd": .string(taskWorkingDirectory.path),
            "mcpServers": .array(mcpServers),
        ]
        if !additionalDirectories.isEmpty {
            params["additionalDirectories"] = .array(additionalDirectories.map(JSONValue.string))
        }
        if let appendPrompt = initialSystemPromptAppend, !appendPrompt.isEmpty {
            if supportsSystemPromptAppend {
                params["_meta"] = .object([
                    "antigravity": .object([
                        "systemPrompt": .object(["append": .string(appendPrompt)]),
                    ]),
                ])
                needsInitialPromptContextFallback = false
            } else {
                needsInitialPromptContextFallback = true
            }
            // Persist injected context snapshot so RelayDividerView can inspect it on segments > 1
            if segment.segmentIndex > 1, !segmentStore.segmentHasInjectedContext(segment) {
                try? segmentStore.appendACPEvent(
                    to: segment,
                    kind: "injected_context",
                    id: "ctx-\(segment.segmentIndex)",
                    payload: ["text": .string(String(appendPrompt.prefix(4000)))]
                )
            }
        }

        let result = try await sendRPCRequest(method: "session/new", params: .object(params))
        parseSessionStateResult(result)
        guard let sessionId = acpSessionId, !sessionId.isEmpty else {
            throw PiTaskError.processError("ACP session/new did not return a sessionId.")
        }
        try? segmentStore.updateExternalSessionId(segmentId: segment.id, taskId: taskId, externalSessionId: sessionId)
        if !currentModelId.isEmpty || (!segment.modelId.isEmpty && !isCompatibleACPModel(segment.modelId)) {
            try? segmentStore.updateSegmentModel(segmentId: segment.id, taskId: taskId, provider: "antigravity", modelId: currentModelId)
        }
        self.currentSegment = try? segmentStore.activeSegment(taskId: taskId)

        // Apply creation-time model / thinking / permission mode preferences
        if serverReportedPermissionMode != desiredPermissionMode {
            try? await setPermissionMode(desiredPermissionMode)
        }
        if let launch = initialLaunchOptions {
            if let model = launch.model, !model.isEmpty, model != currentModelId, isCompatibleACPModel(model) {
                _ = try? await setModel(provider: launch.provider ?? "antigravity", modelId: model)
            }
            if let thinkingRaw = launch.thinking, let level = ThinkingLevel(rawValue: thinkingRaw) {
                _ = try? await setThinkingLevel(level)
            }
        } else if !segment.modelId.isEmpty, segment.modelId != currentModelId, isCompatibleACPModel(segment.modelId) {
            _ = try? await setModel(provider: "antigravity", modelId: segment.modelId)
        }
    }

    private func resumeOrFail(externalSessionId: String, segment: StreamSegmentRecord, mcpServers: [JSONValue]) async throws {
        let method: String
        if supportsResume {
            method = "session/resume"
        } else if supportsLoad {
            method = "session/load"
        } else {
            throw PiTaskError.processError(
                "ACP server does not support resuming session \(externalSessionId). Start a Structured Relay to continue on a new segment."
            )
        }

        isReplayingHistory = (method == "session/load")
        defer { isReplayingHistory = false }

        do {
            var resumeParams: [String: JSONValue] = [
                "sessionId": .string(externalSessionId),
                "cwd": .string(taskWorkingDirectory.path),
                "mcpServers": .array(mcpServers),
            ]
            if !additionalDirectories.isEmpty {
                resumeParams["additionalDirectories"] = .array(additionalDirectories.map(JSONValue.string))
            }
            let result = try await sendRPCRequest(method: method, params: .object(resumeParams))
            self.acpSessionId = externalSessionId
            parseSessionStateResult(result)
            if !segment.modelId.isEmpty, !isCompatibleACPModel(segment.modelId), !currentModelId.isEmpty {
                try? segmentStore.updateSegmentModel(segmentId: segment.id, taskId: taskId, provider: "antigravity", modelId: currentModelId)
                self.currentSegment = try? segmentStore.activeSegment(taskId: taskId)
            }
            if serverReportedPermissionMode != desiredPermissionMode {
                try? await setPermissionMode(desiredPermissionMode)
            }
        } catch {
            // Temporary sessions and 0-turn prewarmed formal segments (with no conversation messages yet)
            // can safely open a fresh ACP session in-place without losing any history.
            if isTemporary || !segmentStore.segmentHasConversationActivity(segment) {
                try await createNewSession(segment: segment, mcpServers: mcpServers)
                return
            }
            // Never silently open a brand new session and pretend resume succeeded when history exists.
            let msg = "无法恢复原 ACP 会话（\(externalSessionId)）：\(error.localizedDescription)。已保留本地历史记录，请点击「结构化接力 -> 直接兜底接力」基于最新任务简报开启新分段。"
            await onEvent(.agentEnded(taskId: taskId, projectId: projectId, finalText: "", failure: msg))
            throw PiTaskError.processError(msg)
        }
    }

    private func parseSessionStateResult(_ result: JSONValue) {
        guard case let .object(obj) = result else { return }
        if case let .string(sid) = obj["sessionId"], !sid.isEmpty {
            acpSessionId = sid
        }

        var configOptionModels: [PiModelInfo] = []
        var configOptionCurrentModel: String?

        // Prefer orthogonal `configOptions` (`model` + `thought_level`) over flattened `models.availableModels`
        // so the model picker shows clean base models while the thinking picker controls `thought_level`.
        if case let .array(options) = obj["configOptions"] {
            for opt in options {
                guard case let .object(optObj) = opt,
                      case let .string(id) = optObj["id"]
                else { continue }
                if id == "thought_level" {
                    if case let .string(curVal) = optObj["currentValue"],
                       let level = ThinkingLevel(rawValue: curVal)
                    {
                        currentThinkingLevel = level
                    }
                    if case let .array(choices) = optObj["options"] {
                        var levels: [ThinkingLevel] = []
                        for ch in choices {
                            if case let .object(co) = ch,
                               case let .string(val) = co["value"],
                               let level = ThinkingLevel(rawValue: val)
                            {
                                levels.append(level)
                            }
                        }
                        if !levels.isEmpty {
                            availableThinkingLevels = levels
                        }
                    }
                } else if id == "mode" {
                    if case let .string(curVal) = optObj["currentValue"],
                       let parsedMode = ACPPermissionMode(rawValue: curVal)
                    {
                        currentPermissionMode = parsedMode
                        serverReportedPermissionMode = parsedMode
                    }
                } else if id == "model" {
                    if case let .string(curVal) = optObj["currentValue"], !curVal.isEmpty {
                        configOptionCurrentModel = curVal
                    }
                    if case let .array(choices) = optObj["options"] {
                        for ch in choices {
                            guard case let .object(co) = ch,
                                  case let .string(val) = co["value"]
                            else { continue }
                            let name: String = {
                                if case let .string(n) = co["name"], !n.isEmpty { return n }
                                return val
                            }()
                            configOptionModels.append(PiModelInfo(
                                provider: "antigravity",
                                modelId: val,
                                name: name,
                                reasoning: true,
                                contextWindow: 0
                            ))
                        }
                    }
                }
            }
        }

        if case let .object(modesObj) = obj["modes"],
           case let .string(modeId) = modesObj["currentModeId"],
           let parsedMode = ACPPermissionMode(rawValue: modeId)
        {
            currentPermissionMode = parsedMode
            serverReportedPermissionMode = parsedMode
        }

        if !configOptionModels.isEmpty {
            usesConfigOptionModel = true
            availableModels = configOptionModels
            if let cur = configOptionCurrentModel {
                currentModelId = cur
            }
            return
        }

        var parsedModels: [PiModelInfo] = []
        if case let .object(modelsObj) = obj["models"] {
            if case let .string(cur) = modelsObj["currentModelId"], !cur.isEmpty {
                currentModelId = cur
            }
            if case let .array(avail) = modelsObj["availableModels"] {
                for item in avail {
                    guard case let .object(m) = item,
                          case let .string(id) = m["modelId"]
                    else { continue }
                    let name: String = {
                        if case let .string(n) = m["name"], !n.isEmpty { return n }
                        return id
                    }()
                    parsedModels.append(PiModelInfo(
                        provider: "antigravity",
                        modelId: id,
                        name: name,
                        reasoning: true,
                        contextWindow: 0
                    ))
                }
            }
        }

        if !parsedModels.isEmpty {
            usesConfigOptionModel = false
            availableModels = parsedModels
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
        acpSessionId = nil
        serverReportedPermissionMode = nil
        failAllPendingRequests(PiTaskError.processError("ACP process stopped."))
        pendingPermissions.removeAll()
        pendingUIRequests.removeAll()
        sessionApprovedMCPTools.removeAll()
        let hadQueued = !queuedFollowUps.isEmpty
        queuedFollowUps.removeAll()
        if hadQueued {
            await onEvent(.followUpQueueChanged(taskId: taskId, items: []))
        }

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
        guard let sessionId = acpSessionId else {
            throw PiTaskError.processError("ACP session is not initialized.")
        }

        let segment = try currentSegment ?? segmentStore.ensureActiveSegment(taskId: taskId, runtime: .agyACP)
        self.currentSegment = segment

        let contentBlocks = try await prepareTurnInput(message: message, images: images, segment: segment)
        await setStatus(.running)

        let tid = taskId
        Task { [weak self] in
            guard let self else { return }
            await self.runPromptTurnLoop(
                sessionId: sessionId,
                initialContentBlocks: contentBlocks,
                segment: segment
            )
        }
        return PiRPCResponse(id: "acp-\(tid)", command: "prompt", success: true)
    }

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
            timestamp: nowStr
        )
        // Emit user message completion so background wakes / subtask kickoffs appear in timeline;
        // interactive composer submissions are deduplicated via StreamTimelineCache.consumeEcho.
        await onEvent(.messageCompleted(
            taskId: taskId,
            role: "user",
            text: message,
            thinking: "",
            images: images,
            usage: nil
        ))

        var contentBlocks: [JSONValue] = []
        let effectiveText: String
        if needsInitialPromptContextFallback, let ctx = initialSystemPromptAppend, !ctx.isEmpty {
            effectiveText = "\(ctx)\n\n---\n\n\(message)"
            needsInitialPromptContextFallback = false
        } else {
            effectiveText = message
        }
        contentBlocks.append(.object([
            "type": .string("text"),
            "text": .string(effectiveText),
        ]))
        for img in images {
            contentBlocks.append(.object([
                "type": .string("image"),
                "data": .string(img.data),
                "mimeType": .string(img.mimeType),
            ]))
        }

        turnTextBuffer = ""
        turnThinkingBuffer = ""
        activeToolNames.removeAll()
        activeToolSummaries.removeAll()
        pendingToolCallIds.removeAll()
        pendingToolCallOrder.removeAll()
        sidebandHandledCallIds.removeAll()
        isAutoWakeTurn = message.hasPrefix("[PiTask Inbox Auto-Wake]")
        recordedExplicitCompactionThisTurn = false
        isAutoWakeGraceTurn = false
        inExternalToolWave = false
        lastExternalToolCompletedAt = nil
        explorationTurnsInCurrentWake = 0
        externalToolCallsInCurrentWake = 0
        autoWakeLimitCancelled = false

        return contentBlocks
    }

    private func runPromptTurnLoop(
        sessionId: String,
        initialContentBlocks: [JSONValue],
        segment: StreamSegmentRecord
    ) async {
        var nextBlocks: [JSONValue]? = initialContentBlocks
        var lastFinalText = ""

        while let contentBlocks = nextBlocks {
            nextBlocks = nil
            do {
                let result = try await sendRPCRequest(method: "session/prompt", params: .object([
                    "sessionId": .string(sessionId),
                    "prompt": .array(contentBlocks),
                ]))
                if let coalescer = deltaCoalescer {
                    await coalescer.flushNow()
                }
                let stopReason: String = {
                    if case let .object(obj) = result, case let .string(r) = obj["stopReason"] { return r }
                    return "end_turn"
                }()

                await finalizePendingTools(segment: segment, isError: false)
                let finalText = await flushTurnBuffersAsAssistantMessage(segment: segment)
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
                            timestamp: ts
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
                        activeToolNames.removeAll()
                        activeToolSummaries.removeAll()
                        pendingToolCallIds.removeAll()
                        pendingToolCallOrder.removeAll()
                        sidebandHandledCallIds.removeAll()
                        nextBlocks = [.object(["type": .string("text"), "text": .string(gracePrompt)])]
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
                                timestamp: ts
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
                } else if stopReason == "cancelled" {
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

                if !queuedFollowUps.isEmpty {
                    let queued = queuedFollowUps.removeFirst()
                    await onEvent(.followUpQueueChanged(taskId: taskId, items: queuedFollowUps))
                    if let prepared = try? await prepareTurnInput(
                        message: queued.message,
                        images: queued.images,
                        segment: segment
                    ) {
                        nextBlocks = prepared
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
                let hadQueued = !queuedFollowUps.isEmpty
                queuedFollowUps.removeAll()
                if hadQueued {
                    await onEvent(.followUpQueueChanged(taskId: taskId, items: []))
                }
                let msg = error.localizedDescription
                let entryId = "err-\(UUID().uuidString.prefix(8))"
                let ts = ISO8601Clock.nowString()
                try? segmentStore.appendACPEvent(
                    to: segment,
                    kind: "error",
                    id: entryId,
                    payload: ["text": .string(msg)],
                    timestamp: ts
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

    public func steer(_ message: String, images: [PiImageContent] = []) async throws -> PiRPCResponse {
        // Never pretend queued follow-up is live steering when ACP does not support mid-turn steer.
        throw PiTaskError.invalidInput("Antigravity (ACP) does not support mid-turn live steering; abort or queue a follow-up instead.")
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
        if status.isBusy {
            let item = QueuedFollowUp(message: message, images: images)
            queuedFollowUps.append(item)
            await onEvent(.followUpQueueChanged(taskId: taskId, items: queuedFollowUps))
            return PiRPCResponse(id: item.id, command: "follow_up", success: true)
        }
        return try await prompt(message, images: images)
    }

    public func abort() async throws -> PiRPCResponse {
        guard let sessionId = acpSessionId else {
            return PiRPCResponse(id: nil, command: "abort", success: true)
        }
        let hadQueued = !queuedFollowUps.isEmpty
        queuedFollowUps.removeAll()
        if hadQueued {
            await onEvent(.followUpQueueChanged(taskId: taskId, items: []))
        }
        try sendJSONLine(.object([
            "jsonrpc": .string("2.0"),
            "method": .string("session/cancel"),
            "params": .object(["sessionId": .string(sessionId)]),
        ]))
        return PiRPCResponse(id: nil, command: "abort", success: true)
    }

    private func cancelCurrentTurnOnly() {
        guard let sessionId = acpSessionId else { return }
        try? sendJSONLine(.object([
            "jsonrpc": .string("2.0"),
            "method": .string("session/cancel"),
            "params": .object(["sessionId": .string(sessionId)]),
        ]))
    }

    public func getState() async throws -> PiRPCResponse {
        try await startIfNeeded()
        return PiRPCResponse(id: nil, command: "get_state", success: true)
    }

    public func setModel(provider: String, modelId: String) async throws -> PiRPCResponse {
        try await startIfNeeded()
        guard isCompatibleACPModel(modelId) else {
            return PiRPCResponse(
                id: nil,
                command: "set_model",
                success: false,
                error: "Model '\(modelId)' is not available on Antigravity (ACP)."
            )
        }
        guard let sessionId = acpSessionId else {
            throw PiTaskError.processError("ACP session is not initialized.")
        }
        if usesConfigOptionModel {
            let result = try await sendRPCRequest(method: "session/set_config_option", params: .object([
                "sessionId": .string(sessionId),
                "configId": .string("model"),
                "value": .string(modelId),
            ]))
            parseSessionStateResult(result)
            currentModelId = modelId
        } else {
            do {
                let result = try await sendRPCRequest(method: "session/set_model", params: .object([
                    "sessionId": .string(sessionId),
                    "modelId": .string(modelId),
                ]))
                parseSessionStateResult(result)
                currentModelId = modelId
            } catch {
                let result = try await sendRPCRequest(method: "session/set_config_option", params: .object([
                    "sessionId": .string(sessionId),
                    "configId": .string("model"),
                    "value": .string(modelId),
                ]))
                parseSessionStateResult(result)
                currentModelId = modelId
            }
        }
        if let segment = currentSegment {
            try? segmentStore.updateSegmentModel(segmentId: segment.id, taskId: taskId, provider: "antigravity", modelId: currentModelId)
        }
        return PiRPCResponse(id: nil, command: "set_model", success: true)
    }

    public func setThinkingLevel(_ level: ThinkingLevel) async throws -> PiRPCResponse {
        try await startIfNeeded()
        guard let sessionId = acpSessionId else {
            throw PiTaskError.processError("ACP session is not initialized.")
        }
        let result = try await sendRPCRequest(method: "session/set_config_option", params: .object([
            "sessionId": .string(sessionId),
            "configId": .string("thought_level"),
            "value": .string(level.rawValue),
        ]))
        parseSessionStateResult(result)
        currentThinkingLevel = level
        return PiRPCResponse(id: nil, command: "set_thinking_level", success: true)
    }

    public func getStateSnapshot() async throws -> PiSessionStateSnapshot {
        try await startIfNeeded()
        let matched = availableModels.first(where: { $0.modelId == currentModelId })
        let ctxWindow = lastContextWindow > 0 ? lastContextWindow : (matched?.contextWindow ?? 0)
        return PiSessionStateSnapshot(
            provider: "antigravity",
            modelId: currentModelId,
            modelName: matched?.name ?? currentModelId,
            thinkingLevel: currentThinkingLevel,
            contextWindow: ctxWindow,
            autoCompactionEnabled: true,
            isCompacting: isCompacting
        )
    }

    public func getPermissionMode() async -> ACPPermissionMode? {
        currentPermissionMode
    }

    public func setPermissionMode(_ mode: ACPPermissionMode) async throws {
        desiredPermissionMode = mode
        if let sessionId = acpSessionId, let process, process.isRunning {
            let result = try await sendRPCRequest(method: "session/set_config_option", params: .object([
                "sessionId": .string(sessionId),
                "configId": .string("mode"),
                "value": .string(mode.rawValue),
            ]))
            parseSessionStateResult(result)
            currentPermissionMode = mode
            serverReportedPermissionMode = mode
        } else {
            currentPermissionMode = mode
        }
    }

    public func getAvailableModels() async throws -> [PiModelInfo] {
        try await startIfNeeded()
        return availableModels
    }

    public func getCommands() async throws -> [PiCommandInfo] {
        try await startIfNeeded()
        return availableCommands
    }

    public func compact(customInstructions: String? = nil) async throws -> PiRPCResponse {
        try await startIfNeeded()
        let trimmed = customInstructions?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let compactPrompt = trimmed.isEmpty ? "/compact" : "/compact \(trimmed)"
        isCompacting = true
        await onEvent(.compactionChanged(taskId: taskId, active: true))
        do {
            _ = try await prompt(compactPrompt)
            isCompacting = false
            if !recordedExplicitCompactionThisTurn, let segment = currentSegment {
                recordedExplicitCompactionThisTurn = true
                try? segmentStore.appendACPEvent(
                    to: segment,
                    kind: "compaction_divider",
                    id: "compact-\(UUID().uuidString.prefix(8))",
                    payload: ["summary": .string("")],
                    eventType: "pitask_acp_event"
                )
            }
            await onEvent(.compactionChanged(taskId: taskId, active: false))
            return PiRPCResponse(id: nil, command: "compact", success: true)
        } catch {
            isCompacting = false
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
        return PiSessionStats(
            userMessages: activeMetrics.usage.userMessages,
            toolCalls: activeMetrics.usage.toolCalls,
            inputTokens: activeMetrics.usage.inputTokens,
            outputTokens: activeMetrics.usage.outputTokens,
            cacheReadTokens: activeMetrics.usage.cacheReadTokens,
            cacheWriteTokens: activeMetrics.usage.cacheWriteTokens,
            totalTokens: max(activeMetrics.usage.totalTokens, lastContextTokens),
            cost: max(activeMetrics.usage.cost, lastCostUsd),
            contextTokens: lastContextTokens,
            contextWindow: ctxWindow,
            contextPercent: pct,
            compactionCountSinceRelay: activeMetrics.compactionCount,
            segmentStartedAt: activeMetrics.startedAt
        )
    }

    public func respondToUIRequest(_ response: ExtensionUIResponse) async throws {
        pendingUIRequests.removeValue(forKey: response.id)
        guard let pending = pendingPermissions.removeValue(forKey: response.id) else { return }
        let outcomeObj: [String: JSONValue]
        if response.cancelled == true || response.confirmed == false {
            outcomeObj = ["outcome": .string("cancelled")]
        } else if response.value == CodexAppServerSession.persistentRuleOptionLabel {
            if let prefix = pending.whitelistPrefix, !prefix.isEmpty {
                _ = try? PiTaskConfig.appendAutoApproveCommandPrefix(prefix, in: paths)
            }
            if let optionId = pending.allowOptionId ?? pending.optionIdsByLabel.values.first {
                outcomeObj = ["outcome": .string("selected"), "optionId": .string(optionId)]
            } else {
                outcomeObj = ["outcome": .string("cancelled")]
            }
        } else if response.value == Self.sessionAlwaysAllowOptionLabel {
            if let key = pending.rememberMCPToolKey {
                sessionApprovedMCPTools.insert(key)
            }
            if let optionId = pending.allowOptionId ?? pending.optionIdsByLabel.values.first {
                outcomeObj = ["outcome": .string("selected"), "optionId": .string(optionId)]
            } else {
                outcomeObj = ["outcome": .string("cancelled")]
            }
        } else if let selectedLabel = response.value, let optionId = pending.optionIdsByLabel[selectedLabel] {
            outcomeObj = ["outcome": .string("selected"), "optionId": .string(optionId)]
        } else if response.confirmed == true, let firstId = pending.optionIdsByLabel.values.first {
            outcomeObj = ["outcome": .string("selected"), "optionId": .string(firstId)]
        } else {
            outcomeObj = ["outcome": .string("cancelled")]
        }

        try sendJSONLine(.object([
            "jsonrpc": .string("2.0"),
            "id": pending.rpcId,
            "result": .object(["outcome": .object(outcomeObj)]),
        ]))
        await onEvent(.uiRequestResolved(taskId: taskId, requestId: response.id))

        if response.value == CodexAppServerSession.persistentRuleOptionLabel,
           let prefix = pending.whitelistPrefix, !prefix.isEmpty
        {
            let matchingIds = pendingPermissions.compactMap { entry in
                entry.value.whitelistPrefix == prefix ? entry.key : nil
            }
            for otherReqId in matchingIds {
                guard let queued = pendingPermissions.removeValue(forKey: otherReqId) else { continue }
                pendingUIRequests.removeValue(forKey: otherReqId)
                if let optionId = queued.allowOptionId ?? queued.optionIdsByLabel.values.first {
                    try? sendJSONLine(.object([
                        "jsonrpc": .string("2.0"),
                        "id": queued.rpcId,
                        "result": .object(["outcome": .object([
                            "outcome": .string("selected"),
                            "optionId": .string(optionId),
                        ])]),
                    ]))
                    await onEvent(.uiRequestResolved(taskId: taskId, requestId: otherReqId))
                }
            }
        }

        if response.value == Self.sessionAlwaysAllowOptionLabel, let key = pending.rememberMCPToolKey {
            let matchingIds = pendingPermissions.compactMap { entry in
                entry.value.rememberMCPToolKey == key ? entry.key : nil
            }
            for otherReqId in matchingIds {
                guard let queued = pendingPermissions.removeValue(forKey: otherReqId) else { continue }
                pendingUIRequests.removeValue(forKey: otherReqId)
                if let optionId = queued.allowOptionId ?? queued.optionIdsByLabel.values.first {
                    try? sendJSONLine(.object([
                        "jsonrpc": .string("2.0"),
                        "id": queued.rpcId,
                        "result": .object(["outcome": .object([
                            "outcome": .string("selected"),
                            "optionId": .string(optionId),
                        ])]),
                    ]))
                    await onEvent(.uiRequestResolved(taskId: taskId, requestId: otherReqId))
                }
            }
        }

        if pendingPermissions.isEmpty && status == .waitingInput {
            await setStatus(.running)
        }
    }

    // MARK: - Sideband MCP Capsule Ingestion (Closed Loop A)

    public func ingestSidebandMCPToolResult(
        callId: String,
        toolName: String,
        isError: Bool,
        resultJson: String
    ) async {
        let normalized = Self.normalizeToolName(toolName)
        let displayName = normalized.displayName
        let compact = String(resultJson.prefix(24_000))
        let now = Date()

        // Prune stale recent placeholder records (> 10s)
        recentlyCompletedPlaceholderCalls.removeAll { now.timeIntervalSince($0.at) > 10 }
        unmatchedSidebandResults.removeAll { now.timeIntervalSince($0.at) > 10 }

        // 1. FIFO match an active in-flight ACP tool call of the same canonical tool name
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

        // 2. Out-of-order race: ACP already completed the tool call with a generic placeholder ("Done")
        if let recentIdx = recentlyCompletedPlaceholderCalls.firstIndex(where: { $0.toolName == displayName }) {
            let matched = recentlyCompletedPlaceholderCalls.remove(at: recentIdx)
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

        // 3. Sideband arrived before ACP emitted tool_call (or ACP omitted tool_call):
        //    remember for correlation AND update timeline immediately so no capsule is ever lost.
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

        if let sessionId = acpSessionId, process?.isRunning == true, let segment = currentSegment {
            let flushInstruction = """
            [PiTask Structured Relay — Step 1/3: Flush]
            Before rotating to a fresh context segment:
            1. Sync milestone `status`, outcome `note`, and `depends_on` (creating missing deliverable milestones via `pitask_add_milestone` if multi-step work has none), plus any unrecorded checkpoints or structured list updates via `pitask_update_milestone` / `pitask_add_checkpoint` / `pitask_upsert_list_item`.
            2. Update the current task's `README.md` (in Task Dir cwd) to concisely reflect the current goal, confirmed decisions, key artifact paths, and next steps.
            3. Call `pitask_handoff` ONCE with `current_state`, `next_action`, and any `blockers`, `open_questions`, or `key_refs`.
            """
            turnTextBuffer = ""
            turnThinkingBuffer = ""
            activeToolNames.removeAll()
            activeToolSummaries.removeAll()
            pendingToolCallIds.removeAll()
            pendingToolCallOrder.removeAll()
            sidebandHandledCallIds.removeAll()

            _ = try await sendRPCRequest(method: "session/prompt", params: .object([
                "sessionId": .string(sessionId),
                "prompt": .array([.object(["type": .string("text"), "text": .string(flushInstruction)])]),
            ]))
            if let coalescer = deltaCoalescer {
                await coalescer.flushNow()
            }
            await finalizePendingTools(segment: segment, isError: false)
            let captured = await flushTurnBuffersAsAssistantMessage(segment: segment)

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
            tokensBeforeRelay: 0,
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
        if !skipFlushPrompt, process?.isRunning == true, acpSessionId != nil {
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
            targetRuntime: .agyACP
        )
        self.currentSegment = nextSegment
        await onEvent(.relayCompleted(taskId: taskId, newSegment: nextSegment))
        await setStatus(.stopped)
        return nextSegment
    }

    // MARK: - Wire I/O & Dispatch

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

    private func sendJSONLine(_ value: JSONValue) throws {
        guard let stdinHandle else {
            throw PiTaskError.processError("ACP stdin is closed.")
        }
        let encoded = try CanonicalJSON.encodeCompact(value) + "\n"
        guard let data = encoded.data(using: .utf8) else {
            throw PiTaskError.processError("Failed to UTF-8 encode ACP JSON-RPC frame.")
        }
        try stdinHandle.write(contentsOf: data)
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

        // 1. Response to our outgoing JSON-RPC request
        if obj["method"] == nil, let rawId = obj["id"] {
            let intId: Int? = {
                if case let .number(n) = rawId { return Int(n) }
                if case let .string(s) = rawId { return Int(s) }
                return nil
            }()
            if let intId, let cont = pendingRPCRequests.removeValue(forKey: intId) {
                if case let .object(err) = obj["error"] {
                    let msg: String = {
                        if case let .string(m) = err["message"] { return m }
                        return "ACP RPC error"
                    }()
                    cont.resume(throwing: PiTaskError.processError(msg))
                } else {
                    cont.resume(returning: obj["result"] ?? .object([:]))
                }
            }
            return
        }

        // 2. Incoming server request or notification
        guard case let .string(method) = obj["method"] else { return }
        let params: [String: JSONValue] = {
            if case let .object(p) = obj["params"] { return p }
            return [:]
        }()

        switch method {
        case "session/update":
            guard !isReplayingHistory else { return }
            await handleSessionUpdate(params)

        case "session/request_permission":
            guard let rpcId = obj["id"] else { return }
            await handlePermissionRequest(rpcId: rpcId, params: params)

        default:
            // If server sends an unknown request with an id, respond with method-not-found so it doesn't hang
            if let rpcId = obj["id"] {
                try? sendJSONLine(.object([
                    "jsonrpc": .string("2.0"),
                    "id": rpcId,
                    "error": .object([
                        "code": .number(-32601),
                        "message": .string("Unsupported client method: \(method)"),
                    ]),
                ]))
            }
        }
    }

    private func handleSessionUpdate(_ params: [String: JSONValue]) async {
        let updateObj: [String: JSONValue]
        if case let .object(nested) = params["update"] {
            updateObj = nested
        } else {
            updateObj = params
        }

        guard case let .string(kind) = updateObj["sessionUpdate"] else { return }

        switch kind {
        case "agent_message_chunk":
            if let text = extractContentText(updateObj["content"]), !text.isEmpty {
                inExternalToolWave = false
                turnTextBuffer.append(text)
                await deltaCoalescer?.appendText(text)
            }

        case "agent_thought_chunk":
            if let text = extractContentText(updateObj["content"]), !text.isEmpty {
                inExternalToolWave = false
                turnThinkingBuffer.append(text)
                await deltaCoalescer?.appendThinking(text)
            }

        case "tool_call":
            await deltaCoalescer?.flushNow()
            if let segment = currentSegment {
                _ = await flushTurnBuffersAsAssistantMessage(segment: segment)
            }
            let callId = stringField(updateObj, "toolCallId") ?? UUID().uuidString
            let rawTitle = stringField(updateObj, "title") ?? stringField(updateObj, "kind") ?? "tool"
            let normalized = Self.normalizeToolName(rawTitle)

            // Enforce exploration-turn budget on auto-wake runs (parallel batches count as 1 turn;
            // first-party pitask_* bookkeeping tools are always permitted so conclusions can be persisted).
            if !normalized.isPiTaskTool {
                if isAutoWakeGraceTurn {
                    if !autoWakeLimitCancelled {
                        autoWakeLimitCancelled = true
                        cancelCurrentTurnOnly()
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
                        cancelCurrentTurnOnly()
                        return
                    }
                }
            }

            activeToolNames[callId] = normalized.displayName
            activeToolSummaries[callId] = ""

            // If sideband already arrived moments earlier for this pitask tool, bind without creating a duplicate row
            if normalized.isPiTaskTool,
               let sbIdx = unmatchedSidebandResults.firstIndex(where: { $0.toolName == normalized.displayName })
            {
                let sb = unmatchedSidebandResults.remove(at: sbIdx)
                sidebandHandledCallIds[callId] = (isError: sb.isError, summary: sb.resultJson)
                return
            }

            let isAlreadyPending = pendingToolCallIds.contains(callId)
            pendingToolCallIds.insert(callId)
            if !isAlreadyPending {
                pendingToolCallOrder.append(callId)
                await onEvent(.toolStarted(taskId: taskId, toolCallId: callId, toolName: normalized.displayName, isPiTaskTool: normalized.isPiTaskTool))
            }

            // Some ACP servers emit a terminal status directly on `tool_call`
            if let statusStr = stringField(updateObj, "status")?.lowercased(),
               Self.isTerminalToolStatus(statusStr)
            {
                let isErr = Self.isErrorToolStatus(statusStr)
                let summary = extractToolOutputSummary(updateObj) ?? (isErr ? "Failed" : "Done")
                await completeToolCall(
                    callId: callId,
                    displayName: normalized.displayName,
                    isPiTaskTool: normalized.isPiTaskTool,
                    isError: isErr,
                    summary: summary
                )
            }

        case "tool_call_update":
            let callId = stringField(updateObj, "toolCallId") ?? ""
            let rawTitle = stringField(updateObj, "title")
            let normalized = rawTitle.map(Self.normalizeToolName)
                ?? activeToolNames[callId].map { Self.normalizeToolName($0) }
                ?? (displayName: "tool", isPiTaskTool: false)
            let statusStr = (stringField(updateObj, "status") ?? "").lowercased()
            let extracted = extractToolOutputSummary(updateObj)
            if !callId.isEmpty {
                activeToolNames[callId] = normalized.displayName
                if let extracted, !extracted.isEmpty {
                    activeToolSummaries[callId] = extracted
                }
            }
            if Self.isTerminalToolStatus(statusStr) {
                let isErr = Self.isErrorToolStatus(statusStr)
                let cached = callId.isEmpty ? nil : activeToolSummaries[callId]
                let summary = extracted ?? ((cached?.isEmpty == false) ? cached! : (isErr ? "Failed" : "Done"))
                await deltaCoalescer?.flushNow()
                await completeToolCall(
                    callId: callId,
                    displayName: normalized.displayName,
                    isPiTaskTool: normalized.isPiTaskTool,
                    isError: isErr,
                    summary: summary
                )
            } else if let extracted, !extracted.isEmpty {
                await deltaCoalescer?.appendToolUpdate(toolCallId: callId, partial: extracted)
            }

        case "config_option_update":
            if case let .array(options) = updateObj["configOptions"] {
                parseSessionStateResult(.object(["configOptions": .array(options)]))
            }

        case "available_commands_update":
            if case let .array(items) = updateObj["availableCommands"] {
                var parsed: [PiCommandInfo] = []
                for item in items {
                    guard case let .object(obj) = item,
                          let name = stringField(obj, "name"),
                          !name.isEmpty
                    else { continue }
                    let desc = stringField(obj, "description") ?? ""
                    parsed.append(PiCommandInfo(name: name, description: desc, source: "acp"))
                }
                availableCommands = parsed
            }

        case "usage_update":
            let prevUsed = lastContextTokens
            let newUsed: Int? = {
                if case let .number(n) = updateObj["used"] { return max(0, Int(n)) }
                return nil
            }()
            let newSize: Int? = {
                if case let .number(n) = updateObj["size"] { return max(0, Int(n)) }
                return nil
            }()
            if case let .object(costObj) = updateObj["cost"],
               case let .number(amount) = costObj["amount"]
            {
                lastCostUsd = max(0, amount)
            }
            if let newSize, newSize > 0 {
                lastContextWindow = newSize
            }
            if let newUsed {
                // Detect implicit background context compaction when context usage drops sharply
                // within the same active segment (e.g. >= 80k dropping by >= 35% and >= 30k).
                if !recordedExplicitCompactionThisTurn,
                   prevUsed >= 80_000,
                   newUsed > 0,
                   (prevUsed - newUsed) >= 30_000,
                   Double(newUsed) <= Double(prevUsed) * 0.65,
                   let segment = currentSegment
                {
                    recordedExplicitCompactionThisTurn = true
                    try? segmentStore.appendACPEvent(
                        to: segment,
                        kind: "compaction_divider",
                        id: "compact-auto-\(UUID().uuidString.prefix(8))",
                        payload: [
                            "summary": .string(""),
                            "tokens_before": .number(Double(prevUsed)),
                            "tokens_after": .number(Double(newUsed)),
                        ],
                        eventType: "pitask_acp_event"
                    )
                    await onEvent(.compactionChanged(taskId: taskId, active: false))
                }
                lastContextTokens = newUsed
            }

        case "compaction_update", "compaction":
            let st = (stringField(updateObj, "status") ?? "").lowercased()
            if st == "in_progress" || st == "started" || st == "running" {
                isCompacting = true
                await onEvent(.compactionChanged(taskId: taskId, active: true))
            } else {
                isCompacting = false
                if !recordedExplicitCompactionThisTurn, let segment = currentSegment {
                    recordedExplicitCompactionThisTurn = true
                    let summary = stringField(updateObj, "summary") ?? ""
                    try? segmentStore.appendACPEvent(
                        to: segment,
                        kind: "compaction_divider",
                        id: "compact-\(stringField(updateObj, "id") ?? UUID().uuidString.prefix(8).description)",
                        payload: ["summary": .string(summary)],
                        eventType: "pitask_acp_event"
                    )
                }
                await onEvent(.compactionChanged(taskId: taskId, active: false))
            }

        default:
            break
        }
    }

    private func handlePermissionRequest(rpcId: JSONValue, params: [String: JSONValue]) async {
        await deltaCoalescer?.flushNow()

        let formattedInput: String? = {
            if case let .object(tc) = params["toolCall"] {
                return Self.formatPermissionInput(tc["rawInput"])
            }
            return nil
        }()
        let rawTitle: String? = {
            if case let .object(tc) = params["toolCall"] {
                return stringField(tc, "title")
            }
            return nil
        }()
        let rawKind: String = {
            if case let .object(tc) = params["toolCall"] {
                return (stringField(tc, "kind") ?? "").lowercased()
            }
            return ""
        }()

        let rawOpts: [JSONValue] = {
            if case let .array(opts) = params["options"] { return opts }
            return []
        }()
        let allowOptionId = Self.extractAllowOptionId(from: rawOpts)

        // First-party PiTask MCP tools (`pitask_scoped` / `pitask`) only manipulate PiTask state
        // (todos, checkpoints, lists, inbox, logs) and already have dedicated confirmation cards
        // where needed (secret slots, subtask dispatch). Auto-approve their ACP permission prompts
        // so `agy` does not block every bookkeeping step behind `Step_Generic`.
        let isFirstPartyPiTaskTool = rawTitle.map { Self.normalizeToolName($0).isPiTaskTool } ?? false
        if isFirstPartyPiTaskTool, let allowOptionId {
            try? sendJSONLine(.object([
                "jsonrpc": .string("2.0"),
                "id": rpcId,
                "result": .object(["outcome": .object([
                    "outcome": .string("selected"),
                    "optionId": .string(allowOptionId),
                ])]),
            ]))
            return
        }

        let externalMCPKey = Self.extractExternalMCPToolKey(rawTitle: rawTitle, rawKind: rawKind)
        if let externalMCPKey, sessionApprovedMCPTools.contains(externalMCPKey), let allowOptionId {
            try? sendJSONLine(.object([
                "jsonrpc": .string("2.0"),
                "id": rpcId,
                "result": .object(["outcome": .object([
                    "outcome": .string("selected"),
                    "optionId": .string(allowOptionId),
                ])]),
            ]))
            return
        }

        let isCommandExecution = ["execute", "command", "bash", "shell"].contains(rawKind)
        let commandValueForWhitelist: JSONValue? = {
            guard isCommandExecution else { return nil }
            if case let .object(tc) = params["toolCall"] {
                if case let .object(inputObj) = tc["rawInput"] {
                    if let cmd = inputObj["command"] ?? inputObj["cmd"] {
                        return cmd
                    }
                } else if let rawInput = tc["rawInput"] {
                    return rawInput
                }
            }
            if let formattedInput, !formattedInput.isEmpty {
                return .string(formattedInput)
            }
            return nil
        }()
        let commandCwdForWhitelist: String? = {
            guard case let .object(tc) = params["toolCall"],
                  case let .object(inputObj) = tc["rawInput"]
            else { return nil }
            return stringField(inputObj, "cwd") ?? stringField(inputObj, "workdir")
        }()

        if isCommandExecution,
           currentPermissionMode == .auto,
           !isAutoWakeTurn,
           let allowOptionId
        {
            let allowedPrefixes = (try? PiTaskConfig.load(from: paths))?.autoApproveCommandPrefixes ?? []
            if CommandWhitelistApprovalPolicy.canAutoApproveCommand(
                commandValue: commandValueForWhitelist,
                cwdPath: commandCwdForWhitelist,
                taskWorkingDirectory: taskWorkingDirectory,
                allowedPrefixes: allowedPrefixes
            ) {
                try? sendJSONLine(.object([
                    "jsonrpc": .string("2.0"),
                    "id": rpcId,
                    "result": .object(["outcome": .object([
                        "outcome": .string("selected"),
                        "optionId": .string(allowOptionId),
                    ])]),
                ]))
                return
            }
        }

        let suggestedWhitelistPrefix = isCommandExecution
            ? CommandWhitelistApprovalPolicy.suggestPrefix(from: commandValueForWhitelist)
            : nil

        let title: String
        var message: String
        if let formattedInput, !formattedInput.isEmpty {
            if let rawTitle, !rawTitle.isEmpty, rawTitle.trimmingCharacters(in: .whitespacesAndNewlines) != formattedInput.trimmingCharacters(in: .whitespacesAndNewlines) {
                title = rawTitle
            } else {
                switch rawKind {
                case "execute", "command", "bash", "shell":
                    title = "执行命令权限确认"
                case "edit", "write", "delete":
                    title = "文件变更权限确认"
                default:
                    title = "操作权限确认"
                }
            }
            message = formattedInput
        } else {
            title = (rawTitle?.isEmpty == false) ? rawTitle! : "操作权限确认"
            message = rawKind.isEmpty ? "请确认是否允许执行该操作" : "操作类型：\(rawKind)"
        }

        var labels: [String] = []
        var optionMap: [String: String] = [:]
        for opt in rawOpts {
            guard case let .object(o) = opt,
                  let optId = stringField(o, "optionId")
            else { continue }
            let label = stringField(o, "name") ?? optId
            labels.append(label)
            optionMap[label] = optId
        }
        if externalMCPKey != nil, allowOptionId != nil, !Self.hasServerAllowAlwaysOption(in: rawOpts) {
            labels.append(Self.sessionAlwaysAllowOptionLabel)
        }
        if let prefix = suggestedWhitelistPrefix, allowOptionId != nil {
            message += "\n\n永久允许前缀（加入通用白名单）：\(prefix)"
            if !labels.contains(CodexAppServerSession.persistentRuleOptionLabel) {
                labels.append(CodexAppServerSession.persistentRuleOptionLabel)
            }
        }

        let reqId = "acp-perm-\(UUID().uuidString.prefix(8))"
        let uiReq = ExtensionUIRequest(
            id: reqId,
            method: labels.isEmpty ? "confirm" : "permission_actions",
            title: title,
            message: message,
            options: labels.isEmpty ? nil : labels
        )
        pendingPermissions[reqId] = (
            rpcId: rpcId,
            optionIdsByLabel: optionMap,
            fallbackCancel: true,
            rememberMCPToolKey: externalMCPKey,
            allowOptionId: allowOptionId,
            whitelistPrefix: suggestedWhitelistPrefix
        )
        pendingUIRequests[reqId] = uiReq
        await setStatus(.waitingInput)
        await onEvent(.uiRequest(taskId: taskId, request: uiReq))
    }

    private func handleProcessExit(status code: Int32) async {
        if let coalescer = deltaCoalescer {
            await coalescer.flushNow()
        }
        let reason = stderrTail.trimmingCharacters(in: .whitespacesAndNewlines)
        failAllPendingRequests(PiTaskError.processError(
            reason.isEmpty ? "ACP process exited with code \(code)." : "ACP process exited (\(code)): \(reason)"
        ))
        pendingPermissions.removeAll()
        pendingUIRequests.removeAll()
        acpSessionId = nil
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

    private func setStatus(_ next: TaskStreamStatus) async {
        guard status != next else { return }
        status = next
        await onEvent(.statusChanged(taskId: taskId, status: next))
    }

    private func stringField(_ obj: [String: JSONValue], _ key: String) -> String? {
        if case let .string(s) = obj[key] { return s }
        return nil
    }

    private func extractContentText(_ value: JSONValue?) -> String? {
        guard let value else { return nil }
        if case let .string(s) = value { return s }
        if case let .object(o) = value, case let .string(s) = o["text"] { return s }
        if case let .array(arr) = value {
            let parts = arr.compactMap { extractContentText($0) }
            return parts.isEmpty ? nil : parts.joined()
        }
        return nil
    }

    private func extractToolOutputSummary(_ obj: [String: JSONValue]) -> String? {
        if let text = extractContentText(obj["content"]), !text.isEmpty {
            return String(text.prefix(240))
        }
        if let rawOut = obj["rawOutput"], let s = try? CanonicalJSON.encodeCompact(rawOut), s != "null" && s != "{}" && s != "\"\"" {
            return String(s.prefix(240))
        }
        return nil
    }

    private func flushTurnBuffersAsAssistantMessage(segment: StreamSegmentRecord) async -> String {
        let finalText = turnTextBuffer
        let finalThinking = turnThinkingBuffer
        turnTextBuffer = ""
        turnThinkingBuffer = ""
        guard !finalText.isEmpty || !finalThinking.isEmpty else { return "" }
        let entryId = "asst-\(UUID().uuidString.prefix(8))"
        let ts = ISO8601Clock.nowString()
        try? segmentStore.appendACPEvent(
            to: segment,
            kind: "assistant_message",
            id: entryId,
            payload: [
                "text": .string(finalText),
                "thinking": .string(finalThinking),
            ],
            timestamp: ts
        )
        await onEvent(.messageCompleted(
            taskId: taskId,
            role: "assistant",
            text: finalText,
            thinking: finalThinking,
            usage: nil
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

        // If MCP sideband already delivered the rich JSON capsule and persisted `mcp_tool_result`,
        // do NOT overwrite it with ACP's generic "Done" or append a duplicate JSONL line.
        if sidebandHandledCallIds.removeValue(forKey: callId) != nil {
            return
        }

        // If an unmatched sideband result for this exact pitask tool arrived just before completion, consume it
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

        if isPiTaskTool && (summary == "Done" || summary == "Failed" || summary.isEmpty) {
            recentlyCompletedPlaceholderCalls.append((callId: callId, toolName: displayName, at: Date()))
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
                ]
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
            let normalized = Self.normalizeToolName(name)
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

    /// Normalizes ACP MCP tool titles (e.g. `Run mcp_pitask_scoped_pitask_add_checkpoint` or `Run mcp_pitask_pitask_add_checkpoint`) into
    /// canonical PiTask capsule tool names (`pitask_checkpoint`) so `PiTaskToolCapsuleView`
    /// and `StreamAnchorRailView` render identically across Pi and Antigravity segments.
    public static func normalizeToolName(_ raw: String) -> (displayName: String, isPiTaskTool: Bool) {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        var extracted = trimmed
        let knownPrefixes = [
            "mcp__pitask_scoped__pitask_",
            "mcp__pitask_scoped__",
            "mcp_pitask_scoped_pitask_",
            "mcp_pitask_scoped_",
            "pitask_scoped:",
            "mcp__pitask__pitask_",
            "mcp__pitask__",
            "mcp_pitask_pitask_",
            "mcp_pitask_",
            "pitask:",
        ]
        for prefix in knownPrefixes {
            if let range = trimmed.range(of: prefix) {
                let suffix = trimmed[range.upperBound...].prefix { !$0.isWhitespace && $0 != "(" && $0 != ":" }
                if !suffix.isEmpty {
                    extracted = suffix.hasPrefix("pitask_") ? String(suffix) : "pitask_\(suffix)"
                    break
                }
            }
        }

        if extracted.hasPrefix("pitask_") {
            return (canonicalCapsuleToolName(for: extracted), true)
        }
        return (extracted.isEmpty ? "tool" : extracted, false)
    }

    /// Maps `pitask mcp` tool names to the canonical capsule tool identifiers used by
    /// `PiTaskToolCapsuleView` and `StreamAnchorRailView`.
    public static func canonicalCapsuleToolName(for rawName: String) -> String {
        switch rawName {
        case "pitask_task_brief": return "pitask_brief"
        case "pitask_add_milestone", "pitask_update_milestone": return "pitask_milestone"
        case "pitask_add_checkpoint", "pitask_list_checkpoints": return "pitask_checkpoint"
        case "pitask_send_inbox": return "pitask_inbox_send"
        case "pitask_ack_inbox": return "pitask_inbox_ack"
        case "pitask_list_inbox": return "pitask_inbox_list"
        case "pitask_create_list", "pitask_query_list", "pitask_upsert_list_item", "pitask_list_stats":
            return "pitask_list"
        case "pitask_list_todos", "pitask_add_todo", "pitask_update_todo":
            return "pitask_todo"
        case "pitask_list_subscriptions", "pitask_manage_subscription":
            return "pitask_subscribe"
        case "pitask_project_list", "pitask_project_search", "pitask_project_context", "pitask_project_path",
             "pitask_list_projects", "pitask_get_project":
            return "pitask_project"
        case "pitask_list_jobs": return "pitask_job_list"
        case "pitask_create_job": return "pitask_job_create"
        case "pitask_manage_job": return "pitask_job_manage"
        default:
            return rawName
        }
    }

    private static func isTerminalToolStatus(_ status: String) -> Bool {
        ["completed", "done", "succeeded", "success", "failed", "error", "cancelled", "rejected"].contains(status)
    }

    private static func isErrorToolStatus(_ status: String) -> Bool {
        ["failed", "error", "cancelled", "rejected"].contains(status)
    }

    private static func extractAllowOptionId(from options: [JSONValue]) -> String? {
        var allowAlwaysId: String?
        var allowOnceId: String?
        var allowNameId: String?
        var firstNonRejectId: String?

        for opt in options {
            guard case let .object(o) = opt,
                  case let .string(optId) = o["optionId"]
            else { continue }
            let kind: String = {
                if case let .string(k) = o["kind"] { return k.lowercased() }
                return ""
            }()
            let name: String = {
                if case let .string(n) = o["name"] { return n.lowercased() }
                return optId.lowercased()
            }()
            let isNegative = name.contains("deny") || name.contains("reject") || name.contains("cancel")
                || kind == "reject_once" || kind == "reject_always"

            if kind == "allow_always", allowAlwaysId == nil {
                allowAlwaysId = optId
            } else if kind == "allow_once", allowOnceId == nil {
                allowOnceId = optId
            } else if !isNegative && (name.contains("allow") || optId.lowercased().contains("allow")), allowNameId == nil {
                allowNameId = optId
            } else if !isNegative, firstNonRejectId == nil {
                firstNonRejectId = optId
            }
        }
        return allowAlwaysId ?? allowOnceId ?? allowNameId ?? firstNonRejectId
    }

    private static func hasServerAllowAlwaysOption(in options: [JSONValue]) -> Bool {
        for opt in options {
            if case let .object(o) = opt,
               case let .string(kind) = o["kind"],
               kind.lowercased() == "allow_always"
            {
                return true
            }
        }
        return false
    }

    public static func extractExternalMCPToolKey(rawTitle: String?, rawKind: String) -> String? {
        guard let rawTitle = rawTitle?.trimmingCharacters(in: .whitespacesAndNewlines),
              !rawTitle.isEmpty,
              !Self.normalizeToolName(rawTitle).isPiTaskTool
        else { return nil }

        let stripped: String
        if rawTitle.lowercased().hasPrefix("run ") {
            stripped = String(rawTitle.dropFirst(4)).trimmingCharacters(in: .whitespacesAndNewlines)
        } else {
            stripped = rawTitle
        }
        let lower = stripped.lowercased()
        if lower.hasPrefix("mcp tool ") {
            let rest = stripped.dropFirst(9).trimmingCharacters(in: .whitespacesAndNewlines)
            let token = rest.prefix { !$0.isWhitespace && $0 != "(" && $0 != ":" }
            return token.isEmpty ? nil : "mcp_tool:\(token.lowercased())"
        }
        if lower.hasPrefix("mcp_") || lower.hasPrefix("mcp__") {
            let token = stripped.prefix { !$0.isWhitespace && $0 != "(" && $0 != ":" }
            return token.isEmpty ? nil : token.lowercased()
        }
        return nil
    }

    private static func formatPermissionInput(_ rawInput: JSONValue?) -> String? {
        guard let rawInput else { return nil }
        if case let .object(obj) = rawInput {
            for key in ["CommandLine", "command", "cmd"] {
                if case let .string(cmd) = obj[key], !cmd.isEmpty {
                    return cmd
                }
            }
            for key in ["TargetFile", "Path", "path", "file_path"] {
                if case let .string(path) = obj[key], !path.isEmpty {
                    return path
                }
            }
            if let encoded = try? CanonicalJSON.encodeCompact(rawInput), encoded != "{}" {
                return String(encoded.prefix(300))
            }
        }
        return nil
    }
}
