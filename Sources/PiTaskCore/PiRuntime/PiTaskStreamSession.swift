import Darwin
import Foundation

/// Actor-isolated subprocess session managing a single Task's `pi --mode rpc` stream,
/// strict `0x0A` JSONL framing, 30fps delta coalescing, `extension_ui` bridging, and Flush-then-Relay.
public actor PiTaskStreamSession: AgentStreamDriver {
    public nonisolated let taskId: String
    public nonisolated let projectId: String
    public nonisolated let isTemporary: Bool
    public nonisolated let runtimeKind: AgentRuntimeKind = .pi
    public nonisolated let supportsMidTurnSteer: Bool = true
    private var retired = false
    public let taskWorkingDirectory: URL
    public let paths: PiTaskPaths
    public let segmentStore: StreamSegmentStore

    private let piBinary: String
    private let bridgeExtensionPath: String?
    private let pitaskBinPath: String?
    private let launchOverride: PiLaunchOverride?
    private let eventHandler: @Sendable (PiRuntimeEvent) async -> Void

    private var process: Process?
    private var input: PiRPCInput?
    private var stopping: Task<Void, Never>?
    private var responding = Set<String>()
    private var stdoutPipe: Pipe?
    private var stderrPipe: Pipe?

    private var stdoutSplitter = ByteLineSplitter()
    private var stderrSplitter = ByteLineSplitter()
    private var stdoutReaderTask: Task<Void, Never>?
    private var stderrReaderTask: Task<Void, Never>?
    private var coalescer: DeltaCoalescer?

    private var requestCounter: Int = 0
    private struct PendingRequest {
        let continuation: CheckedContinuation<PiRPCResponse, Error>
        let ticket: PiRPCInput.Ticket
        let timeout: Task<Void, Never>?

        func finish(_ result: Result<PiRPCResponse, Error>) {
            timeout?.cancel()
            ticket.cancel()
            continuation.resume(with: result)
        }
    }

    private let commandTimeout: Duration
    private var pendingRequests: [String: PendingRequest] = [:]
    private var relaySettlement: AsyncThrowingStream<String, Error>.Continuation?

    public private(set) var status: TaskStreamStatus = .stopped
    public private(set) var currentSegment: StreamSegmentRecord?
    public private(set) var pendingUIRequests: [String: ExtensionUIRequest] = [:]
    public private(set) var lastUsage: PiUsageSnapshot?
    public private(set) var lastAssistantText: String = ""
    private var invocationFailure: String?
    private var invocationAborted = false
    private var awaitingSettlement = false
    public private(set) var lastProvider: String = ""
    public private(set) var lastModelId: String = ""

    private var currentMessageText = ""
    private var currentMessageThinking = ""
    private var currentMessageRole = "assistant"
    private var activeToolNames: [String: String] = [:]

    public init(
        taskId: String,
        projectId: String,
        isTemporary: Bool = false,
        taskWorkingDirectory: URL,
        paths: PiTaskPaths,
        segmentStore: StreamSegmentStore,
        piBinary: String = "pi",
        bridgeExtensionPath: String? = nil,
        pitaskBinPath: String? = nil,
        launchOverride: PiLaunchOverride? = nil,
        commandTimeout: Duration = .seconds(30),
        eventHandler: @escaping @Sendable (PiRuntimeEvent) async -> Void
    ) {
        self.taskId = taskId
        self.projectId = projectId
        self.isTemporary = isTemporary
        self.taskWorkingDirectory = taskWorkingDirectory
        self.paths = paths
        self.segmentStore = segmentStore
        self.piBinary = piBinary
        self.bridgeExtensionPath = bridgeExtensionPath
        self.pitaskBinPath = pitaskBinPath
        self.launchOverride = launchOverride
        self.commandTimeout = commandTimeout
        self.eventHandler = eventHandler
    }

    // MARK: - Lifecycle

    public func retireTemporarySession() async throws {
        guard isTemporary, !status.isBusy, !awaitingSettlement, pendingUIRequests.isEmpty,
              pendingRequests.isEmpty else {
            throw PiTaskError.conflict("Session still has work in progress")
        }
        retired = true
        await stop()
    }

    public func startIfNeeded() async throws {
        try Task.checkCancellation()
        guard stopping == nil else { throw PiTaskError.conflict("Session is stopping") }
        guard !retired else { throw PiTaskError.conflict("Session has closed") }
        if let process, process.isRunning {
            return
        }
        try await startProcess()
    }

    private func startProcess() async throws {
        guard !retired, stopping == nil else { throw PiTaskError.conflict("Session has closed") }
        if process?.isRunning == true { return }
        if process != nil {
            // The child has exited but its termination callback is still queued.
            disconnectIO()
            failAllWaiters(with: PiTaskError.processError("Pi RPC process exited."))
            pendingUIRequests.removeAll()
            awaitingSettlement = false
            process = nil
        }
        let segment = try segmentStore.ensureActiveSegment(taskId: taskId)
        self.currentSegment = segment
        let sessionFileURL = segmentStore.absoluteURL(for: segment)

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

        var envOverrides: [String: String] = [
            "PITASK_BIN": resolvedPitaskBin,
            "PITASK_DATA_DIR": paths.dataDir.path,
            "PITASK_APP_SUPPORT_DIR": paths.appSupportDir.path,
            isTemporary ? "PITASK_SESSION_ID" : "PITASK_TASK_ID": taskId,
            "PITASK_ACTOR": "pi:\(taskId):seg-\(segment.segmentIndex)",
        ]
        if !projectId.isEmpty {
            envOverrides["PITASK_PROJECT_ID"] = projectId
        }
        proc.environment = ShellEnvironmentResolver.shared.childEnvironment(
            overrides: envOverrides,
            additionalPathDirs: extraPathDirs
        )

        // A nested launch must not inherit a different owner's bridge identity.
        proc.environment?.removeValue(forKey: isTemporary ? "PITASK_TASK_ID" : "PITASK_SESSION_ID")
        if projectId.isEmpty { proc.environment?.removeValue(forKey: "PITASK_PROJECT_ID") }

        if let launchOverride {
            proc.executableURL = URL(fileURLWithPath: launchOverride.executablePath)
            proc.arguments = launchOverride.argumentsBuilder(sessionFileURL.path, bridgeExtensionPath)
        } else {
            guard let resolvedPi = ShellEnvironmentResolver.shared.resolveExecutable(piBinary, additionalPathDirs: extraPathDirs) else {
                throw PiTaskError.notFound("Could not locate `\(piBinary)` executable in login shell PATH.")
            }
            var piArgs = ["--mode", "rpc", "--session", sessionFileURL.path]
            piArgs += try segmentStore.startupArguments(for: segment)
            if let bridgeExtensionPath, FileManager.default.fileExists(atPath: bridgeExtensionPath) {
                piArgs.append(contentsOf: ["-e", bridgeExtensionPath])
            }
            proc.executableURL = URL(fileURLWithPath: resolvedPi)
            proc.arguments = piArgs
        }

        let inPipe = Pipe()
        let writer = try PiRPCInput(inPipe.fileHandleForWriting)
        let outPipe = Pipe()
        let errPipe = Pipe()
        proc.standardInput = inPipe
        proc.standardOutput = outPipe
        proc.standardError = errPipe

        self.input = writer
        self.stdoutPipe = outPipe
        self.stderrPipe = errPipe
        self.stdoutSplitter = ByteLineSplitter()
        self.stderrSplitter = ByteLineSplitter()

        let tid = self.taskId
        let handler = self.eventHandler
        self.coalescer = DeltaCoalescer(intervalMilliseconds: 33) { batch in
            await handler(.deltaBatch(taskId: tid, batch: batch))
        }

        let (stdoutStream, stdoutContinuation) = AsyncStream<Data>.makeStream()
        let (stderrStream, stderrContinuation) = AsyncStream<Data>.makeStream()

        self.stdoutReaderTask = Task { [weak self] in
            for await chunk in stdoutStream {
                guard !Task.isCancelled else { return }
                await self?.handleStdoutChunk(chunk)
            }
            if !Task.isCancelled { await self?.handleStdoutEOF() }
        }
        self.stderrReaderTask = Task { [weak self] in
            for await chunk in stderrStream {
                guard !Task.isCancelled else { return }
                await self?.handleStderrChunk(chunk)
            }
        }

        outPipe.fileHandleForReading.readabilityHandler = { handle in
            let chunk = handle.availableData
            if chunk.isEmpty {
                handle.readabilityHandler = nil
                stdoutContinuation.finish()
            } else {
                stdoutContinuation.yield(chunk)
            }
        }

        errPipe.fileHandleForReading.readabilityHandler = { handle in
            let chunk = handle.availableData
            if chunk.isEmpty {
                handle.readabilityHandler = nil
                stderrContinuation.finish()
            } else {
                stderrContinuation.yield(chunk)
            }
        }

        proc.terminationHandler = { [weak self] terminated in
            let code = terminated.terminationStatus
            Task { await self?.handleProcessTerminated(terminated, exitCode: code) }
        }

        do {
            try proc.run()
        } catch {
            outPipe.fileHandleForReading.readabilityHandler = nil
            errPipe.fileHandleForReading.readabilityHandler = nil
            stdoutContinuation.finish()
            stderrContinuation.finish()
            disconnectIO()
            coalescer = nil
            throw PiTaskError.processError("Failed to launch pi RPC process: \(error.localizedDescription)")
        }

        self.process = proc
        await setStatus(.idle)
    }

    public func retire() async {
        retired = true
        await stop()
    }

    private func disconnectIO() {
        stdoutPipe?.fileHandleForReading.readabilityHandler = nil
        stderrPipe?.fileHandleForReading.readabilityHandler = nil
        stdoutReaderTask?.cancel()
        stderrReaderTask?.cancel()
        stdoutReaderTask = nil
        stderrReaderTask = nil
        input?.close()
        input = nil
        stdoutPipe = nil
        stderrPipe = nil
        responding.removeAll()
    }

    /// All concurrent callers wait for the same shutdown. Its grace period
    /// must still run if the original caller has already been cancelled.
    public func stop() async {
        if let stopping { return await stopping.value }
        let shutdown = Task { await self.stopProcess() }
        stopping = shutdown
        await shutdown.value
        stopping = nil
    }

    private func stopProcess() async {
        let child = process
        let previous = coalescer
        process = nil
        coalescer = nil
        disconnectIO()
        pendingUIRequests.removeAll()
        awaitingSettlement = false
        failAllWaiters(with: PiTaskError.processError("Pi RPC session stopped."))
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
        await previous?.flushNow()
        await previous?.cancel()
        await setStatus(.stopped)
    }

    // MARK: - Outgoing RPC Commands

    @discardableResult
    public func prompt(_ message: String, images: [PiImageContent] = []) async throws -> PiRPCResponse {
        try await startIfNeeded()
        var payload: [String: JSONValue] = ["message": .string(message)]
        if !images.isEmpty {
            payload["images"] = .array(images.map { $0.toRPCJSON() })
        }
        return try await sendCommand(type: "prompt", payload: payload)
    }

    @discardableResult
    public func steer(_ message: String, images: [PiImageContent] = []) async throws -> PiRPCResponse {
        try await startIfNeeded()
        var payload: [String: JSONValue] = ["message": .string(message)]
        if !images.isEmpty {
            payload["images"] = .array(images.map { $0.toRPCJSON() })
        }
        return try await sendCommand(type: "steer", payload: payload)
    }

    @discardableResult
    public func followUp(_ message: String, images: [PiImageContent] = []) async throws -> PiRPCResponse {
        try await startIfNeeded()
        var payload: [String: JSONValue] = ["message": .string(message)]
        if !images.isEmpty {
            payload["images"] = .array(images.map { $0.toRPCJSON() })
        }
        return try await sendCommand(type: "follow_up", payload: payload)
    }

    @discardableResult
    public func abort() async throws -> PiRPCResponse {
        guard process?.isRunning == true else {
            throw PiTaskError.notReady("Pi RPC session is not running.")
        }
        return try await sendCommand(type: "abort", payload: [:])
    }

    @discardableResult
    public func getState() async throws -> PiRPCResponse {
        try await startIfNeeded()
        let response = try await sendCommand(type: "get_state", payload: [:])
        if case let .object(data) = response.data {
            if case let .object(model) = data["model"] {
                if case let .string(p) = model["provider"] { lastProvider = p }
                if case let .string(m) = model["id"] { lastModelId = m }
            }
        }
        return response
    }

    @discardableResult
    public func setModel(provider: String, modelId: String) async throws -> PiRPCResponse {
        try await startIfNeeded()
        let res = try await sendCommand(type: "set_model", payload: [
            "provider": .string(provider),
            "modelId": .string(modelId),
        ])
        if res.success {
            lastProvider = provider
            lastModelId = modelId
        }
        return res
    }

    @discardableResult
    public func setThinkingLevel(_ level: ThinkingLevel) async throws -> PiRPCResponse {
        try await startIfNeeded()
        return try await sendCommand(type: "set_thinking_level", payload: [
            "level": .string(level.rawValue),
        ])
    }

    public func getStateSnapshot() async throws -> PiSessionStateSnapshot {
        let response = try await getState()
        var snap = PiSessionStateSnapshot()
        if case let .object(data) = response.data {
            if case let .object(model) = data["model"] {
                if case let .string(p) = model["provider"] { snap.provider = p }
                if case let .string(mid) = model["id"] { snap.modelId = mid }
                if case let .string(mname) = model["name"] { snap.modelName = mname }
                if case let .number(cw) = model["contextWindow"] { snap.contextWindow = Int(exactly: cw) ?? 0 }
            }
            if case let .string(tl) = data["thinkingLevel"], let parsed = ThinkingLevel(rawValue: tl) {
                snap.thinkingLevel = parsed
            }
            if case let .bool(ac) = data["autoCompactionEnabled"] {
                snap.autoCompactionEnabled = ac
            }
            if case let .bool(ic) = data["isCompacting"] {
                snap.isCompacting = ic
            }
        }
        return snap
    }

    public func getAvailableModels() async throws -> [PiModelInfo] {
        try await startIfNeeded()
        let response = try await sendCommand(type: "get_available_models", payload: [:])
        guard response.success,
              case let .object(data) = response.data,
              case let .array(modelsArray) = data["models"]
        else {
            return []
        }
        var results: [PiModelInfo] = []
        for item in modelsArray {
            guard case let .object(obj) = item,
                  case let .string(modelId) = obj["id"],
                  case let .string(provider) = obj["provider"]
            else { continue }
            let name: String
            if case let .string(n) = obj["name"], !n.isEmpty {
                name = n
            } else {
                name = modelId
            }
            let reasoning: Bool
            if case let .bool(r) = obj["reasoning"] {
                reasoning = r
            } else {
                reasoning = false
            }
            let contextWindow: Int
            if case let .number(cw) = obj["contextWindow"] {
                contextWindow = Int(exactly: cw) ?? 0
            } else {
                contextWindow = 0
            }
            results.append(PiModelInfo(
                provider: provider,
                modelId: modelId,
                name: name,
                reasoning: reasoning,
                contextWindow: contextWindow
            ))
        }
        return results
    }

    public func getCommands() async throws -> [PiCommandInfo] {
        try await startIfNeeded()
        let response = try await sendCommand(type: "get_commands", payload: [:])
        guard response.success,
              case let .object(data) = response.data,
              case let .array(cmdsArray) = data["commands"]
        else {
            return []
        }
        var results: [PiCommandInfo] = []
        for item in cmdsArray {
            guard case let .object(obj) = item,
                  case let .string(name) = obj["name"]
            else { continue }
            let desc: String
            if case let .string(d) = obj["description"] { desc = d } else { desc = "" }
            let src: String
            if case let .string(s) = obj["source"] { src = s } else { src = "builtin" }
            results.append(PiCommandInfo(name: name, description: desc, source: src))
        }
        return results
    }

    @discardableResult
    public func compact(customInstructions: String? = nil) async throws -> PiRPCResponse {
        try await startIfNeeded()
        var payload: [String: JSONValue] = [:]
        if let customInstructions, !customInstructions.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            payload["customInstructions"] = .string(customInstructions)
        }
        return try await sendCommand(type: "compact", payload: payload)
    }

    @discardableResult
    public func setAutoCompaction(_ enabled: Bool) async throws -> PiRPCResponse {
        try await startIfNeeded()
        return try await sendCommand(type: "set_auto_compaction", payload: [
            "enabled": .bool(enabled),
        ])
    }

    public func getSessionStats() async throws -> PiSessionStats {
        try await startIfNeeded()
        let response = try await sendCommand(type: "get_session_stats", payload: [:])
        var stats = PiSessionStats()
        guard response.success, case let .object(data) = response.data else {
            return stats
        }
        stats.userMessages = intField(data, "userMessages") ?? 0
        stats.assistantMessages = intField(data, "assistantMessages") ?? 0
        stats.toolCalls = intField(data, "toolCalls") ?? 0
        stats.totalMessages = intField(data, "totalMessages") ?? 0
        if case let .number(c) = data["cost"] {
            stats.cost = c
        }
        if case let .object(tokens) = data["tokens"] {
            stats.inputTokens = intField(tokens, "input") ?? 0
            stats.outputTokens = intField(tokens, "output") ?? 0
            stats.cacheReadTokens = intField(tokens, "cacheRead") ?? 0
            stats.cacheWriteTokens = intField(tokens, "cacheWrite") ?? 0
            stats.totalTokens = intField(tokens, "total") ?? (stats.inputTokens + stats.outputTokens)
        }
        if case let .object(ctx) = data["contextUsage"] {
            stats.contextTokens = intField(ctx, "tokens") ?? 0
            stats.contextWindow = intField(ctx, "contextWindow") ?? 0
            if case let .number(pct) = ctx["percent"] {
                stats.contextPercent = pct
            } else if stats.contextWindow > 0 {
                stats.contextPercent = Double(stats.contextTokens) / Double(stats.contextWindow) * 100.0
            }
        }
        return stats
    }

    public func respondToUIRequest(_ response: ExtensionUIResponse) async throws {
        guard pendingUIRequests[response.id] != nil else {
            throw PiTaskError.notFound("No pending extension_ui_request with id '\(response.id)'.")
        }
        guard let input, responding.insert(response.id).inserted else {
            throw PiTaskError.conflict("UI request is already being answered or the session closed.")
        }
        defer { if self.input === input { responding.remove(response.id) } }
        let data = try Self.encodeFrame(response.toJSONObject())
        try await withCheckedThrowingContinuation { continuation in
            input.enqueue(data, ticket: .init()) { continuation.resume(with: $0) }
        }
        guard self.input === input else { throw PiTaskError.processError("Session closed while answering UI request.") }
        pendingUIRequests.removeValue(forKey: response.id)
        await eventHandler(.uiRequestResolved(taskId: taskId, requestId: response.id))
        if pendingUIRequests.isEmpty && status == .waitingInput {
            await setStatus(.running)
        }
    }

    // MARK: - Flush-then-Relay (One Task, One Stream Continuity)

    /// Executes the 3-step Flush-then-Relay state machine:
    /// 1. Flush: prompt active segment to persist any unrecorded milestones/checkpoints/lists and emit a concise handoff note.
    /// 2. Seal & Rotate: seal current segment in SQLite and allocate `segment-000(N+1).jsonl`.
    /// 3. Re-anchor: switch `pi --mode rpc` to the new segment file (or restart gracefully onto the new segment).
    public func flushForCrossEngineRelay() async throws -> RelayFlushCapture {
        guard !isTemporary else { throw PiTaskError.conflict("Promote the session before structured relay") }
        guard !awaitingSettlement, !status.isBusy else {
            throw PiTaskError.conflict("Flush-then-Relay can only run when task stream is idle (current: \(status)).")
        }
        if process?.isRunning == true { _ = try? await getState() }
        let provider = lastProvider
        let modelId = lastModelId
        var handoffNote = ""
        var handoffJson = ""
        var handoffSource = ""

        if process?.isRunning == true {
            let flushInstruction = """
            [PiTask Structured Relay — Step 1/3: Flush]
            Before rotating to a fresh context segment:
            1. Sync milestone `status`, outcome `note`, and `depends_on` (batch-creating missing deliverable milestones via `pitask_milestone` if multi-step work has none), plus any unrecorded checkpoints or structured list updates via `pitask_milestone` / `pitask_checkpoint` / `pitask_list`.
            2. Update the current task's `README.md` (in Task Dir cwd) to concisely reflect the current goal, confirmed decisions, key artifact paths, and next steps.
            3. Call `pitask_handoff` ONCE with `current_state`, `next_action`, and any `blockers`, `open_questions`, or `key_refs` (list any finalized architecture/design/SOP candidates worth distilling into bound repositories later, but do NOT modify repository docs during Flush).
            """
            var captured = try await flushForRelay(flushInstruction)
            var activeAfterFlush = try? segmentStore.activeSegment(taskId: taskId)
            if activeAfterFlush?.handoffJson.isEmpty ?? true {
                let retryInstruction = """
                [PiTask Structured Relay — Handoff Required]
                Please call the `pitask_handoff` tool now with `current_state` and `next_action` so the next segment receives a structured handoff.
                """
                let retryCaptured = try await flushForRelay(retryInstruction)
                if !retryCaptured.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    captured = retryCaptured
                }
                activeAfterFlush = try? segmentStore.activeSegment(taskId: taskId)
            }

            if let seg = activeAfterFlush, !seg.handoffJson.isEmpty {
                handoffJson = seg.handoffJson
                handoffNote = seg.handoffNote
                handoffSource = "structured"
            } else {
                handoffNote = Self.truncateAtSentenceBoundary(
                    captured.trimmingCharacters(in: .whitespacesAndNewlines),
                    maxLength: 320
                )
                handoffSource = "fallback"
            }
        }

        return RelayFlushCapture(
            handoffNote: handoffNote,
            handoffJson: handoffJson,
            handoffSource: handoffSource,
            tokensBeforeRelay: lastUsage?.totalTokens ?? 0,
            provider: provider,
            modelId: modelId
        )
    }

    @discardableResult
    public func performFlushThenRelay(
        reason: String = "manual_relay",
        skipFlushPrompt: Bool = false
    ) async throws -> StreamSegmentRecord {
        guard !isTemporary else { throw PiTaskError.conflict("Promote the session before structured relay") }
        let canRelay: Bool = {
            if awaitingSettlement { return false }
            if skipFlushPrompt { return !status.isBusy }
            return status == .idle || status == .stopped
        }()
        guard canRelay else {
            throw PiTaskError.conflict("Flush-then-Relay can only run when task stream is idle (current: \(status)).")
        }

        await setStatus(.relaying)
        do {
            return try await rotateSegment(reason: reason, skipFlushPrompt: skipFlushPrompt)
        } catch {
            if status == .relaying { await setStatus(process?.isRunning == true ? .idle : .stopped) }
            throw error
        }
    }

    private func rotateSegment(reason: String, skipFlushPrompt: Bool) async throws -> StreamSegmentRecord {
        if process?.isRunning == true { _ = try await getState() }
        let provider = lastProvider
        let modelId = lastModelId
        var handoffNote = ""
        var handoffJson = ""
        var handoffSource = ""

        if !skipFlushPrompt, process?.isRunning == true {
            let flushInstruction = """
            [PiTask Structured Relay — Step 1/3: Flush]
            Before rotating to a fresh context segment:
            1. Sync milestone `status`, outcome `note`, and `depends_on` (batch-creating missing deliverable milestones via `pitask_milestone` if multi-step work has none), plus any unrecorded checkpoints or structured list updates via `pitask_milestone` / `pitask_checkpoint` / `pitask_list`.
            2. Update the current task's `README.md` (in Task Dir cwd) to concisely reflect the current goal, confirmed decisions, key artifact paths, and next steps.
            3. Call `pitask_handoff` ONCE with `current_state`, `next_action`, and any `blockers`, `open_questions`, or `key_refs` (list any finalized architecture/design/SOP candidates worth distilling into bound repositories later, but do NOT modify repository docs during Flush).
            """
            var captured = try await flushForRelay(flushInstruction)

            // Check if the model submitted structured handoff via `pitask_handoff`
            var activeAfterFlush = try? segmentStore.activeSegment(taskId: taskId)
            if activeAfterFlush?.handoffJson.isEmpty ?? true {
                // Retry once with an explicit reminder
                let retryInstruction = """
                [PiTask Structured Relay — Handoff Required]
                Please call the `pitask_handoff` tool now with `current_state` and `next_action` so the next segment receives a structured handoff.
                """
                let retryCaptured = try await flushForRelay(retryInstruction)
                if !retryCaptured.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    captured = retryCaptured
                }
                activeAfterFlush = try? segmentStore.activeSegment(taskId: taskId)
            }

            if let seg = activeAfterFlush, !seg.handoffJson.isEmpty {
                handoffJson = seg.handoffJson
                handoffNote = seg.handoffNote
                handoffSource = "structured"
            } else {
                handoffNote = Self.truncateAtSentenceBoundary(
                    captured.trimmingCharacters(in: .whitespacesAndNewlines),
                    maxLength: 320
                )
                handoffSource = "fallback"
            }
        }

        try Task.checkCancellation()
        guard !retired, stopping == nil, status == .relaying else {
            throw PiTaskError.conflict("Session closed before relay.")
        }
        // Step 2: Seal & Rotate
        let newSegment = try segmentStore.sealAndRotate(
            taskId: taskId,
            relayReason: reason,
            handoffNote: handoffNote,
            handoffJson: handoffJson,
            handoffSource: handoffSource,
            tokensBeforeRelay: lastUsage?.totalTokens ?? 0,
            provider: provider,
            modelId: modelId,
            targetRuntime: .pi
        )
        self.currentSegment = newSegment
        let newPath = segmentStore.absoluteURL(for: newSegment).path

        // Step 3: Re-anchor onto new segment
        if process?.isRunning == true {
            let switchResult = try? await sendCommand(type: "switch_session", payload: ["sessionPath": .string(newPath)])
            let cancelled: Bool
            if case let .object(data) = switchResult?.data, case .bool(true) = data["cancelled"] {
                cancelled = true
            } else { cancelled = false }
            if switchResult?.success != true || cancelled {
                await stop()
                try await startProcess()
            }
        }

        // Rotation is already committed. Publish its divider even if the provider
        // rejects the inherited model, and surface that failure instead of hiding it.
        var restoreError: Error?
        if process?.isRunning == true, !provider.isEmpty, !modelId.isEmpty {
            do {
                let state = try await getStateSnapshot()
                if state.provider != provider || state.modelId != modelId {
                    try await setModel(provider: provider, modelId: modelId)
                    let restored = try await getStateSnapshot()
                    guard restored.provider == provider, restored.modelId == modelId else {
                        throw PiTaskError.conflict("Pi did not restore \(provider)/\(modelId)")
                    }
                }
            } catch { restoreError = error }
        }
        lastUsage = nil
        await setStatus(process?.isRunning == true ? .idle : .stopped)
        await eventHandler(.relayCompleted(taskId: taskId, newSegment: newSegment))
        if let restoreError {
            throw PiTaskError.processError("Relay completed, but could not restore \(provider)/\(modelId): \(restoreError.localizedDescription)")
        }
        return newSegment
    }

    // MARK: - Low-level Wire Protocol

    private static func encodeFrame(_ obj: [String: JSONValue]) throws -> Data {
        Data((try CanonicalJSON.encodeCompact(obj) + "\n").utf8)
    }

    private func sendCommand(type: String, payload: [String: JSONValue]) async throws -> PiRPCResponse {
        try Task.checkCancellation()
        guard let input, stopping == nil else { throw PiTaskError.processError("Pi RPC stdin is closed.") }
        requestCounter += 1
        let reqId = "req-\(requestCounter)"
        var obj = payload
        obj["id"] = .string(reqId)
        obj["type"] = .string(type)
        let frame = try Self.encodeFrame(obj)
        let ticket = PiRPCInput.Ticket()

        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                // A prompt acknowledgement is separate from agent_settled.
                // Explicit compaction itself can involve a lengthy model call.
                var timer: Task<Void, Never>?
                if type != "compact" {
                    timer = Task { [weak self, commandTimeout] in
                        do { try await Task.sleep(for: commandTimeout) } catch { return }
                        await self?.finishRequest(reqId, .failure(PiTaskError.processError("Pi RPC '\(type)' timed out.")))
                    }
                }
                pendingRequests[reqId] = PendingRequest(continuation: continuation, ticket: ticket, timeout: timer)
                input.enqueue(frame, ticket: ticket) { [weak self] result in
                    if case let .failure(error) = result {
                        Task { await self?.finishRequest(reqId, .failure(error)) }
                    }
                }
            }
        } onCancel: {
            ticket.cancel()
            Task { await self.finishRequest(reqId, .failure(CancellationError())) }
        }
    }

    private func finishRequest(_ id: String, _ result: Result<PiRPCResponse, Error>) {
        pendingRequests.removeValue(forKey: id)?.finish(result)
    }

    /// Register before writing the prompt. A fast process can settle even
    /// before its command response is handled. A rejected prompt leaves no waiter.
    private func flushForRelay(_ instruction: String) async throws -> String {
        let (stream, continuation) = AsyncThrowingStream<String, Error>.makeStream()
        relaySettlement = continuation
        defer {
            continuation.finish()
            relaySettlement = nil
        }
        _ = try await sendCommand(type: "prompt", payload: ["message": .string(instruction)])
        var iterator = stream.makeAsyncIterator()
        guard let text = try await iterator.next() else { throw CancellationError() }
        try Task.checkCancellation()
        return text
    }

    // MARK: - Incoming Frame Routing

    private func handleStdoutChunk(_ chunk: Data) async {
        let frames = stdoutSplitter.append(chunk)
        for frame in frames {
            guard !Task.isCancelled else { return }
            await processIncomingFrame(frame)
        }
    }

    private func handleStdoutEOF() async {
        if let tail = stdoutSplitter.finish() {
            await processIncomingFrame(tail)
        }
        await coalescer?.flushNow()
    }

    private func handleStderrChunk(_ chunk: Data) async {
        let frames = stderrSplitter.append(chunk)
        for frame in frames {
            if let line = String(data: frame, encoding: .utf8), !line.isEmpty {
                await eventHandler(.stderrLine(taskId: taskId, line: line))
            }
        }
    }

    private func handleProcessTerminated(_ terminated: Process, exitCode: Int32) async {
        guard process === terminated else { return }
        awaitingSettlement = false
        let previous = coalescer
        await previous?.flushNow()
        await previous?.cancel()
        guard process === terminated else { return }
        coalescer = nil
        process = nil
        disconnectIO()
        pendingUIRequests.removeAll()
        failAllWaiters(with: PiTaskError.processError("Pi RPC process exited with code \(exitCode)."))
        if status != .stopped {
            await setStatus(exitCode == 0 ? .stopped : .error("Process exited with code \(exitCode)"))
        }
        await eventHandler(.processExited(taskId: taskId, exitCode: exitCode))
    }

    private func processIncomingFrame(_ frame: Data) async {
        guard let obj = try? JSONDecoder().decode([String: JSONValue].self, from: frame),
              case let .string(eventType) = obj["type"]
        else {
            return
        }

        switch eventType {
        case "response":
            handleResponseEvent(obj)

        case "agent_start":
            awaitingSettlement = true
            lastAssistantText = ""
            invocationFailure = nil
            invocationAborted = false
            if status != .relaying {
                await setStatus(.running)
            }

        case "agent_end":
            // Pi may still retry or continue queued work. Never notify from a low-level run.
            await coalescer?.flushNow()

        case "compaction_start", "auto_compaction_start", "compaction_end", "auto_compaction_end":
            await eventHandler(.compactionChanged(taskId: taskId, active: eventType.hasSuffix("_start")))

        case "auto_retry_start":
            if let attempt = intField(obj, "attempt"), let maximum = intField(obj, "maxAttempts") {
                await eventHandler(.retrying(taskId: taskId, attempt: attempt, maximum: maximum))
            }

        case "auto_retry_end":
            if case .bool(false) = obj["success"], invocationFailure == nil {
                invocationFailure = PiInvocationFailure.diagnostic(stringField(obj, "finalError") ?? "")
                await eventHandler(.messageCompleted(taskId: taskId, role: "error", text: invocationFailure ?? "", thinking: "", usage: nil))
            }

        case "agent_settled":
            guard awaitingSettlement else { return }
            awaitingSettlement = false
            if case .bool(true) = obj["aborted"] { invocationAborted = true }
            let failure = invocationAborted ? nil : invocationFailure
            let finalText = invocationAborted || failure != nil ? "" : lastAssistantText
            await coalescer?.flushNow()
            if invocationAborted {
                relaySettlement?.finish(throwing: CancellationError())
            } else if let failure {
                relaySettlement?.finish(throwing: PiTaskError.processError(failure))
            } else {
                relaySettlement?.yield(finalText)
            }
            if status != .relaying {
                await setStatus(.idle)
                await eventHandler(.agentEnded(taskId: taskId, projectId: projectId, finalText: finalText, failure: failure))
            }

        case "turn_start":
            break

        case "turn_end":
            await coalescer?.flushNow()
            await eventHandler(.turnEnded(taskId: taskId, projectId: projectId))

        case "message_start":
            currentMessageText = ""
            currentMessageThinking = ""
            if case let .object(msg) = obj["message"], case let .string(role) = msg["role"] {
                currentMessageRole = role
            } else {
                currentMessageRole = "assistant"
            }

        case "message_update":
            await handleMessageUpdate(obj)

        case "message_end":
            await coalescer?.flushNow()
            var finalText = currentMessageText
            var finalThinking = currentMessageThinking
            var finalImages: [PiImageContent] = []
            var usage: PiUsageSnapshot?

            if case let .object(msg) = obj["message"] {
                if case let .string(role) = msg["role"] {
                    currentMessageRole = role
                }
                let collectText = finalText.isEmpty
                if case let .array(blocks) = msg["content"] {
                    for block in blocks {
                        guard case let .object(b) = block, case let .string(bType) = b["type"] else { continue }
                        if collectText, bType == "text", case let .string(t) = b["text"] { finalText += t }
                        if collectText, bType == "thinking", case let .string(th) = b["thinking"] { finalThinking += th }
                        if bType == "image",
                           case let .string(imgData) = b["data"],
                           case let .string(mime) = b["mimeType"],
                           !imgData.isEmpty
                        {
                            finalImages.append(PiImageContent(data: imgData, mimeType: mime))
                        }
                    }
                }
                if case let .object(u) = msg["usage"] {
                    usage = parseUsage(u)
                    lastUsage = usage
                }
            }
            if currentMessageRole == "assistant", case let .object(msg) = obj["message"] {
                invocationFailure = PiInvocationFailure.summary(msg)
                if case .string("aborted") = msg["stopReason"] { invocationAborted = true }
                lastAssistantText = invocationFailure == nil && !invocationAborted ? finalText : ""
            }
            if currentMessageRole == "user" || currentMessageRole == "assistant" {
                await eventHandler(.messageCompleted(
                    taskId: taskId,
                    role: currentMessageRole,
                    text: finalText,
                    thinking: finalThinking,
                    images: finalImages,
                    usage: usage
                ))
            }
            if currentMessageRole == "assistant", let invocationFailure {
                await eventHandler(.messageCompleted(taskId: taskId, role: "error", text: invocationFailure, thinking: "", usage: nil))
            }
            currentMessageText = ""
            currentMessageThinking = ""

        case "tool_execution_start":
            await coalescer?.flushNow()
            let callId = stringField(obj, "toolCallId") ?? UUID().uuidString
            let toolName = stringField(obj, "toolName") ?? "tool"
            activeToolNames[callId] = toolName
            await eventHandler(.toolStarted(
                taskId: taskId,
                toolCallId: callId,
                toolName: toolName,
                isPiTaskTool: toolName.hasPrefix("pitask_")
            ))

        case "tool_execution_update":
            let callId = stringField(obj, "toolCallId") ?? ""
            if let partial = extractPartialText(obj["partialResult"]) {
                await coalescer?.appendToolUpdate(toolCallId: callId, partial: partial)
            }

        case "tool_execution_end":
            await coalescer?.flushNow()
            let callId = stringField(obj, "toolCallId") ?? ""
            let toolName = stringField(obj, "toolName") ?? activeToolNames[callId] ?? "tool"
            activeToolNames.removeValue(forKey: callId)
            let isError: Bool
            if case let .bool(err) = obj["isError"] { isError = err } else { isError = false }
            let resultText = extractPartialText(obj["result"]) ?? ""
            let resultImages = extractResultImages(obj["result"], idPrefix: "tool-\(callId)")
            await eventHandler(.toolCompleted(
                taskId: taskId,
                toolCallId: callId,
                toolName: toolName,
                isPiTaskTool: toolName.hasPrefix("pitask_"),
                isError: isError,
                resultText: resultText,
                images: resultImages
            ))

        case "extension_ui_request":
            await coalescer?.flushNow()
            if let req = parseUIRequest(obj) {
                if req.isBlocking {
                    pendingUIRequests[req.id] = req
                    await setStatus(.waitingInput)
                }
                await eventHandler(.uiRequest(taskId: taskId, request: req))
            }

        default:
            break
        }
    }

    private func handleResponseEvent(_ obj: [String: JSONValue]) {
        let id = stringField(obj, "id")
        let command = stringField(obj, "command") ?? ""
        let success: Bool
        if case let .bool(ok) = obj["success"] { success = ok } else { success = false }
        let errorMsg = stringField(obj, "error")
        let response = PiRPCResponse(id: id, command: command, success: success, data: obj["data"], error: errorMsg)

        guard let id else { return }
        if success {
            finishRequest(id, .success(response))
        } else {
            finishRequest(id, .failure(PiTaskError.processError(errorMsg ?? "RPC command '\(command)' failed.")))
        }
    }

    private func handleMessageUpdate(_ obj: [String: JSONValue]) async {
        guard case let .object(ev) = obj["assistantMessageEvent"],
              case let .string(evType) = ev["type"]
        else { return }

        switch evType {
        case "text_delta":
            if let delta = stringField(ev, "delta") {
                currentMessageText += delta
                await coalescer?.appendText(delta)
            }
        case "thinking_delta":
            if let delta = stringField(ev, "delta") {
                currentMessageThinking += delta
                await coalescer?.appendThinking(delta)
            }
        default:
            break
        }
    }

    private func parseUIRequest(_ obj: [String: JSONValue]) -> ExtensionUIRequest? {
        guard let id = stringField(obj, "id"),
              let method = stringField(obj, "method")
        else { return nil }
        var options: [String]?
        if case let .array(arr) = obj["options"] {
            options = arr.compactMap {
                if case let .string(s) = $0 { return s }
                return nil
            }
        }
        return ExtensionUIRequest(
            id: id,
            method: method,
            title: stringField(obj, "title"),
            message: stringField(obj, "message"),
            options: options,
            placeholder: stringField(obj, "placeholder"),
            prefill: stringField(obj, "prefill"),
            statusText: stringField(obj, "statusText"),
            notifyType: stringField(obj, "notifyType")
        )
    }

    private func parseUsage(_ obj: [String: JSONValue]) -> PiUsageSnapshot {
        let input = intField(obj, "input") ?? intField(obj, "inputTokens") ?? 0
        let output = intField(obj, "output") ?? intField(obj, "outputTokens") ?? 0
        let total = intField(obj, "totalTokens") ?? (input + output)
        return PiUsageSnapshot(inputTokens: input, outputTokens: output, totalTokens: total)
    }

    private func extractPartialText(_ value: JSONValue?) -> String? {
        guard let value else { return nil }
        switch value {
        case let .string(s):
            return s
        case let .object(obj):
            if case let .array(content) = obj["content"] {
                let texts = content.compactMap { item -> String? in
                    if case let .object(b) = item, case let .string(t) = b["text"] { return t }
                    return nil
                }
                return texts.isEmpty ? nil : texts.joined()
            }
            return nil
        default:
            return nil
        }
    }

    private func extractResultImages(_ value: JSONValue?, idPrefix: String) -> [PiImageContent] {
        guard case let .object(obj) = value,
              case let .array(content) = obj["content"]
        else { return [] }
        var images: [PiImageContent] = []
        for (idx, item) in content.enumerated() {
            guard case let .object(b) = item,
                  case let .string(type) = b["type"],
                  type == "image",
                  case let .string(data) = b["data"],
                  case let .string(mime) = b["mimeType"],
                  !data.isEmpty
            else { continue }
            images.append(PiImageContent(id: "\(idPrefix)-img-\(idx)", data: data, mimeType: mime))
        }
        return images
    }

    private func stringField(_ obj: [String: JSONValue], _ key: String) -> String? {
        if case let .string(s) = obj[key] { return s }
        return nil
    }

    private func intField(_ obj: [String: JSONValue], _ key: String) -> Int? {
        if case let .number(n) = obj[key] { return Int(exactly: n) }
        return nil
    }

    private func setStatus(_ next: TaskStreamStatus) async {
        guard status != next else { return }
        status = next
        await eventHandler(.statusChanged(taskId: taskId, status: next))
    }

    private func failAllWaiters(with error: Error) {
        let reqs = pendingRequests
        pendingRequests.removeAll()
        for (_, cont) in reqs {
            cont.finish(.failure(error))
        }
        relaySettlement?.finish(throwing: error)
    }

    /// Truncates fallback handoff text cleanly on a sentence or newline boundary rather than mid-sentence.
    public static func truncateAtSentenceBoundary(_ text: String, maxLength: Int) -> String {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard maxLength > 1, trimmed.count > maxLength else { return trimmed }
        let prefix = String(trimmed.prefix(maxLength))
        let boundaryChars: Set<Character> = ["。", "！", "？", ".", "!", "?", "\n"]
        let minUseful = max(12, min(maxLength / 4, 24))
        if let lastBoundary = prefix.lastIndex(where: { boundaryChars.contains($0) }) {
            let candidate = String(prefix[...lastBoundary]).trimmingCharacters(in: .whitespacesAndNewlines)
            if candidate.count >= minUseful {
                return candidate
            }
        }
        return String(trimmed.prefix(maxLength - 1)).trimmingCharacters(in: .whitespacesAndNewlines) + "…"
    }
}
