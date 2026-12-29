import Foundation

public struct SubtaskSpawnRequest: Sendable, Equatable {
    public var parentTaskId: String
    public var title: String
    public var goal: String
    public var milestones: [String]
    public var autoStart: Bool
    public var initialPrompt: String
    public var launch: TaskLaunchOptions

    public init(
        parentTaskId: String,
        title: String,
        goal: String = "",
        milestones: [String] = [],
        autoStart: Bool = true,
        initialPrompt: String = "",
        launch: TaskLaunchOptions = .init()
    ) {
        self.parentTaskId = parentTaskId
        self.title = title
        self.goal = goal
        self.milestones = milestones
        self.autoStart = autoStart
        self.initialPrompt = initialPrompt
        self.launch = launch
    }
}

public struct SubtaskSpawnOutcome: Sendable, Equatable {
    public var task: TaskRecord
    public var started: Bool
    public var confirmationRequired: Bool
    public var confirmationGranted: Bool
}

/// Manages the pool of `PiTaskStreamSession` actors (no hardcoded concurrency cap),
/// broadcasts runtime events to UI/Hooks subscribers, and coordinates subtask spawning.
public actor PiRuntimeManager {
    /// Keeps relay handoffs advisory so a stale "next action" cannot lock the new segment's direction.
    static let handoffHint = "_Starting hint written by the previous segment, not an order: verify it against the current task/repository state and change course if it no longer holds._"
    public nonisolated let env: PiTaskEnvironment
    public nonisolated let segmentStore: StreamSegmentStore

    private let bridgeExtensionPath: String?
    private let pitaskBinPath: String?
    private let launchOverride: PiLaunchOverride?
    private let acpLaunchOverride: ACPLaunchOverride?
    private let codexLaunchOverride: ACPLaunchOverride?

    private var sessions: [String: any AgentStreamDriver] = [:]
    private var closingSessions = Set<String>()
    private var shutDown = false
    private var subscribers: [UUID: AsyncStream<PiRuntimeEvent>.Continuation] = [:]

    public init(
        env: PiTaskEnvironment,
        bridgeExtensionPath: String? = nil,
        pitaskBinPath: String? = nil,
        launchOverride: PiLaunchOverride? = nil,
        acpLaunchOverride: ACPLaunchOverride? = nil,
        codexLaunchOverride: ACPLaunchOverride? = nil
    ) {
        self.env = env
        self.segmentStore = StreamSegmentStore(db: env.db, paths: env.paths)
        self.bridgeExtensionPath = bridgeExtensionPath
        self.pitaskBinPath = pitaskBinPath
        self.launchOverride = launchOverride
        self.acpLaunchOverride = acpLaunchOverride
        self.codexLaunchOverride = codexLaunchOverride
    }

    // MARK: - Event Bus

    public func subscribe() -> AsyncStream<PiRuntimeEvent> {
        let id = UUID()
        return AsyncStream { continuation in
            guard !shutDown else { continuation.finish(); return }
            subscribers[id] = continuation
            continuation.onTermination = { [weak self] _ in
                Task { await self?.removeSubscriber(id) }
            }
        }
    }

    private func removeSubscriber(_ id: UUID) {
        subscribers.removeValue(forKey: id)
    }

    public func emit(_ event: PiRuntimeEvent) {
        for (_, cont) in subscribers {
            cont.yield(event)
        }
    }

    // MARK: - Session Pool

    public func existingSession(for taskId: String) -> (any AgentStreamDriver)? {
        sessions[taskId]
    }

    public func session(for taskId: String) throws -> any AgentStreamDriver {
        guard !shutDown else { throw PiTaskError.conflict("Pi runtime has shut down.") }
        guard !closingSessions.contains(taskId) else { throw PiTaskError.conflict("Session is being closed") }
        let targetRuntime = segmentStore.runtimeKind(for: taskId)
        if let existing = sessions[taskId], existing.runtimeKind == targetRuntime {
            return existing
        }
        let owner = try env.streamOwner(taskId)
        let config = (try? PiTaskConfig.load(from: env.paths)) ?? PiTaskConfig()
        let taskDir = env.paths.resolveRelativeDataPath(owner.path)
        let activeSeg = try? segmentStore.activeSegment(taskId: taskId)
        let activeSegmentIndex = activeSeg?.segmentIndex ?? 1

        let created: any AgentStreamDriver
        switch targetRuntime {
        case .pi:
            created = PiTaskStreamSession(
                taskId: taskId,
                projectId: owner.primaryProject,
                isTemporary: owner.isTemporary,
                taskWorkingDirectory: taskDir,
                paths: env.paths,
                segmentStore: segmentStore,
                piBinary: config.piBinaryPath,
                bridgeExtensionPath: bridgeExtensionPath,
                pitaskBinPath: pitaskBinPath,
                launchOverride: launchOverride
            ) { [weak self] event in
                await self?.emit(event)
            }
        case .agyACP:
            let additionalDirs = resolveAdditionalDirectories(for: owner)
            let systemAppend = buildACPSystemPromptAppend(for: owner, taskDir: taskDir)
            let launchOptions = Self.compatibleLaunchOptions(
                for: owner,
                targetRuntime: .agyACP,
                segmentIndex: activeSegmentIndex
            )
            created = ACPStreamSession(
                taskId: taskId,
                projectId: owner.primaryProject,
                isTemporary: owner.isTemporary,
                taskWorkingDirectory: taskDir,
                additionalDirectories: additionalDirs,
                paths: env.paths,
                segmentStore: segmentStore,
                agyBinary: config.agyBinaryPath,
                autoApprovePermissions: config.agyAutoApprovePermissions,
                defaultPermissionMode: config.agyDefaultMode,
                autoWakeMaxTurns: config.autoWakeMaxTurns,
                pitaskBinPath: pitaskBinPath,
                initialSystemPromptAppend: systemAppend,
                initialLaunchOptions: launchOptions,
                launchOverride: acpLaunchOverride
            ) { [weak self] event in
                await self?.emit(event)
            }
        case .codexAppServer:
            let additionalDirs = resolveAdditionalDirectories(for: owner)
            let systemAppend = buildACPSystemPromptAppend(for: owner, taskDir: taskDir)
            let launchOptions = Self.compatibleLaunchOptions(
                for: owner,
                targetRuntime: .codexAppServer,
                segmentIndex: activeSegmentIndex
            )
            created = CodexAppServerSession(
                taskId: taskId,
                projectId: owner.primaryProject,
                isTemporary: owner.isTemporary,
                taskWorkingDirectory: taskDir,
                additionalDirectories: additionalDirs,
                paths: env.paths,
                segmentStore: segmentStore,
                codexBinary: config.codexBinaryPath,
                autoApprovePermissions: config.codexAutoApprovePermissions,
                defaultPermissionMode: config.codexDefaultMode,
                autoWakeMaxTurns: config.autoWakeMaxTurns,
                pitaskBinPath: pitaskBinPath,
                initialSystemPromptAppend: systemAppend,
                initialLaunchOptions: launchOptions,
                launchOverride: codexLaunchOverride
            ) { [weak self] event in
                await self?.emit(event)
            }
        }
        sessions[taskId] = created
        return created
    }

    private static func compatibleLaunchOptions(
        for owner: StreamOwner,
        targetRuntime: AgentRuntimeKind,
        segmentIndex: Int
    ) -> TaskLaunchOptions? {
        guard case let .task(task) = owner, let launch = task.launch else {
            return nil
        }
        // `TaskLaunchOptions` is a creation-time preference for segment #1; once a task
        // rotates to segment #2+ (or switches runtime), segment metadata owns model state.
        guard segmentIndex <= 1, launch.effectiveRuntime == targetRuntime else {
            return nil
        }
        let providerLower = (launch.provider ?? "").trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let modelTrimmed = (launch.model ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let modelLower = modelTrimmed.lowercased()

        switch targetRuntime {
        case .codexAppServer:
            if (!providerLower.isEmpty && providerLower != "openai")
                || modelLower.hasPrefix("gemini")
                || modelLower.hasPrefix("claude")
            {
                return TaskLaunchOptions(runtime: .codexAppServer, thinking: launch.thinking)
            }
        case .agyACP:
            if (!providerLower.isEmpty && providerLower != "antigravity")
                || modelLower.hasPrefix("gpt-")
                || modelLower.hasPrefix("o1")
                || modelLower.hasPrefix("o3")
                || modelLower.hasPrefix("o4")
                || modelLower.hasPrefix("codex")
            {
                return TaskLaunchOptions(runtime: .agyACP, thinking: launch.thinking)
            }
        case .pi:
            break
        }
        return launch
    }

    private func resolveAdditionalDirectories(for owner: StreamOwner) -> [String] {
        let ownerId: String
        var projectIds: [String] = []
        switch owner {
        case let .task(task):
            ownerId = task.id
            projectIds.append(contentsOf: task.allProjectIds)
            if let refs = try? env.sessions.projectIds(for: task.id) {
                projectIds.append(contentsOf: refs)
            }
        case let .temporary(session):
            ownerId = session.id
            projectIds.append(contentsOf: session.projectIds)
            if let refs = try? env.sessions.projectIds(for: session.id) {
                projectIds.append(contentsOf: refs)
            }
        }

        var seenProjectIds = Set<String>()
        var seenPaths = Set<String>()
        var resolved: [String] = []
        for pid in projectIds where !pid.isEmpty && seenProjectIds.insert(pid).inserted {
            guard let project = try? env.projects.resolveProject(pid, includeArchived: true) else { continue }
            for repo in project.repositories {
                let path = URL(fileURLWithPath: repo.path).standardizedFileURL.path
                if FileManager.default.fileExists(atPath: path), seenPaths.insert(path).inserted {
                    resolved.append(path)
                }
            }
        }
        let logDir = LogStreamStore.taskLogsDirectory(for: ownerId, paths: env.paths)
        try? FileManager.default.createDirectory(at: logDir, withIntermediateDirectories: true)
        let logPath = logDir.standardizedFileURL.path
        if FileManager.default.fileExists(atPath: logPath), seenPaths.insert(logPath).inserted {
            resolved.append(logPath)
        }
        return resolved
    }

    /// Assembles deterministic `TaskBrief` anchor context for an Antigravity ACP segment
    /// (milestones, checkpoints, structured lists, unread inbox, repo paths, secret summaries, and `last_handoff`).
    public nonisolated func buildACPSystemPromptAppend(for owner: StreamOwner, taskDir: URL) -> String {
        switch owner {
        case let .temporary(session):
            var lines: [String] = [
                "# PiTask Temporary Session Context",
                "- Working directory (cwd): \(taskDir.path)",
                "- File Placement: Keep deliverables/exports worth reviewing in `artifacts/`, and put one-off Python/shell probe scripts, raw data dumps, and disposable intermediate files in `scratch/` (never clutter cwd root or bound repositories).",
                "- Use read-only `pitask_scoped` MCP project discovery tools (`pitask_project_list`, `pitask_project_search`, `pitask_project_context`, `pitask_project_path`) when the user mentions a registered project (prefer `pitask_scoped` over any global `pitask` MCP entry).",
            ]
            let refIds = (try? env.sessions.projectIds(for: session.id)) ?? session.projectIds
            let refLines = referencedRepositoriesSummary(for: refIds, excludingProjectId: nil)
            if !refLines.isEmpty {
                lines.append("- Referenced Repositories:")
                lines.append(contentsOf: refLines)
            }
            return lines.joined(separator: "\n")
        case let .task(task):
            var lines: [String] = [
                "# PiTask Structured Task Context",
                "- Task ID: \(task.id)",
                "- Title: \(task.title)",
                "- Kind: \(task.kind == .steward ? "steward (Resident Project Coordinator)" : "standard")",
                "- Status: \(task.status.rawValue)",
                "- Task Working Directory (cwd): \(taskDir.path)",
                "- Isolation & File Placement Rule: Keep structured task deliverables worth retaining or referencing across tasks (specs, audit/verification reports, SQL/patch drafts, checklists, attachments) in `artifacts/`. Put ALL one-off probe/analysis scripts (`*.py`, `*.sh`), raw log/data dumps, and disposable test stubs inside `scratch/` (so `scratch/` can be safely wiped in bulk; do NOT scatter temporary scripts in cwd root or mix them into `artifacts/`). Only write verified code and finalized long-lived docs into bound repositories.",
                "- Tool Rule: Prefer the preloaded task-bound `pitask_scoped` MCP tools (`pitask_task_brief`, `pitask_add_milestone`, `pitask_update_milestone`, `pitask_add_checkpoint`, `pitask_send_inbox`, `pitask_ack_inbox`, `pitask_upsert_list_item`, `pitask_history_search`, `pitask_secret_request`, `pitask_secret_exec`, `pitask_log`, `pitask_handoff`, `pitask_subtask_spawn`, `pitask_manage_subscription`, `pitask_create_job`, etc.) over any global `pitask` server. `task_id` defaults to `\(task.id)` when omitted and cross-task collaboration works identically by passing explicit IDs.",
                "- Progress Tracking (scale to the task): quick or single-step work needs no milestones. For genuinely multi-stage work, record concrete deliverable stages with `depends_on` via `pitask_add_milestone(milestones: [...])` (avoid vague labels like 'Research'/'Coding'), keep the current stage `active`, and sync `status`/`note` at real stage transitions via `pitask_update_milestone` (supports inline `checkpoint_summary` & `checkpoint_pct`). Checkpoints are in-stage heartbeats. Bookkeeping serves the work: revise or skip planned stages freely when findings change the approach.",
                "- Async Wait Rule: Never block a turn with `sleep` loops or repeated polling when waiting >20s (e.g. post-release DB/log/metric verification, cron/FC windows, or CI pipelines). Schedule a 0-Token check via `pitask_create_job(schedule_kind: \"once\", delay_seconds: ...)` (or `pitask_manage_subscription` for external callbacks) and end the turn — PiTask executes it at 0 token cost and automatically wakes this task with the result.",
            ]
            if let brief = try? env.briefBuilder.build(taskId: task.id) {
                lines.append("- Active Segment: #\(brief.activeSegmentIndex)")
                if let project = brief.project {
                    lines.append("- Project: \(project.name) (`\(project.slug)`)")
                    if project.repositories.isEmpty {
                        lines.append("- Bound Repositories: None")
                    } else {
                        lines.append("- Bound Repositories:")
                        for repo in project.repositories {
                            lines.append("  - `\(repo.slug)` (\(repo.name)): \(repo.path)")
                        }
                    }
                } else {
                    lines.append("- Bound Repositories: None")
                }

                if !brief.secondaryProjects.isEmpty {
                    let secHeader = brief.secondaryProjects.map { "\($0.name) (`\($0.slug)`)" }.joined(separator: ", ")
                    lines.append("- Secondary Managed Projects: \(secHeader)")
                }

                var combinedRefs = brief.secondaryProjects.map(\.id)
                for rid in ((try? env.sessions.projectIds(for: task.id)) ?? []) where !combinedRefs.contains(rid) {
                    combinedRefs.append(rid)
                }
                let refLines = referencedRepositoriesSummary(for: combinedRefs, excludingProjectId: brief.project?.id)
                if !refLines.isEmpty {
                    lines.append("- Referenced Repositories:")
                    lines.append(contentsOf: refLines)
                }

                if let parent = brief.parent {
                    lines.append("- Parent Task: \(parent.id) (\(parent.title), \(parent.status.rawValue))")
                }
                if !brief.children.isEmpty {
                    let childSummary = brief.children.map { "\($0.id)[\($0.status.rawValue)] \($0.title)" }.joined(separator: "; ")
                    lines.append("- Direct Subtasks: \(childSummary)")
                }

                if let handoff = brief.lastHandoff {
                    lines.append("## Previous Segment Handoff")
                    lines.append(Self.handoffHint)
                    lines.append(handoff.formattedMarkdown)
                } else if let note = brief.lastHandoffNote, !note.isEmpty {
                    lines.append("## Previous Segment Handoff")
                    lines.append(Self.handoffHint)
                    lines.append(note)
                }

                if !brief.milestones.isEmpty {
                    let doneCount = brief.milestones.filter { $0.status == .done }.count
                    lines.append("## Milestones (\(doneCount)/\(brief.milestones.count) done)")
                    for ms in brief.milestones {
                        let blocked = ms.blockedBy.isEmpty ? "" : " [blocked_by: \(ms.blockedBy.joined(separator: ","))]"
                        let ready = (ms.status == .pending && ms.ready) ? " [ready]" : ""
                        let notePart = ms.note.isEmpty ? "" : " — \(ms.note)"
                        lines.append("- \(ms.id) [\(ms.status.rawValue)]\(ready)\(blocked) \(ms.title)\(notePart)")
                    }
                } else {
                    lines.append("## Milestones (0 defined)")
                    lines.append("- None (optional; add via `pitask_add_milestone` only if the work proves multi-stage).")
                }

                if !brief.recentCheckpoints.isEmpty {
                    lines.append("## Recent Checkpoints")
                    for cp in brief.recentCheckpoints.prefix(5) {
                        let pctPart = cp.pct.map { " (\($0)%)" } ?? ""
                        lines.append("- #\(cp.id) [\(cp.level.rawValue)]\(pctPart) \(cp.summary)")
                    }
                }

                if !brief.activeLists.isEmpty {
                    lines.append("## Active Structured Lists")
                    for list in brief.activeLists {
                        lines.append("- `\(list.key)` (\(list.title)): \(list.activeRecordCount) active record(s)")
                    }
                }

                if !brief.unreadInbox.isEmpty {
                    lines.append("## Unread Inbox (\(brief.unreadInbox.count))")
                    for msg in brief.unreadInbox.prefix(10) {
                        let from = msg.fromTaskId.isEmpty ? msg.actor : msg.fromTaskId
                        let repeatTag = msg.repeatCount > 1 ? " (repeated x\(msg.repeatCount) since \(msg.firstSeenAt.isEmpty ? msg.createdAt : msg.firstSeenAt))" : ""
                        let cooldownTag = msg.wakeAfter.isEmpty ? "" : " [cooldown until \(msg.wakeAfter)]"
                        lines.append("- #\(msg.id) [\(msg.level.rawValue)/\(msg.kind.rawValue)]\(repeatTag)\(cooldownTag) from \(from): \(msg.summary)")
                    }
                }

                if !brief.availableSecrets.isEmpty {
                    lines.append("## Available Ephemeral Secret Slots (Metadata Only)")
                    for sec in brief.availableSecrets {
                        lines.append("- `\(sec.id)` [\(sec.status.rawValue)] keys=\(sec.fieldKeys.joined(separator: ",")) remaining=\(sec.remainingSeconds)s")
                    }
                }

                if !brief.readmeExcerpt.isEmpty {
                    lines.append("## Task README Excerpt")
                    lines.append(String(brief.readmeExcerpt.prefix(1200)))
                }
            }
            return lines.joined(separator: "\n")
        }
    }

    private nonisolated func referencedRepositoriesSummary(for projectIds: [String], excludingProjectId: String?) -> [String] {
        var seen = Set<String>()
        var out: [String] = []
        for pid in projectIds where !pid.isEmpty && pid != excludingProjectId && seen.insert(pid).inserted {
            guard let project = try? env.projects.resolveProject(pid, includeArchived: true) else { continue }
            for repo in project.repositories {
                out.append("  - `\(project.slug)/\(repo.slug)` (\(project.name)): \(repo.path)")
            }
        }
        return out
    }

    /// Routes sideband MCP tool execution results (from `pitask.sock`) into the active driver
    /// so ACP sessions render rich `PiTaskToolCapsuleView` cards and left rail anchors without duplicates.
    public func ingestSidebandMCPToolResult(
        taskId: String,
        callId: String,
        toolName: String,
        isError: Bool,
        resultJson: String
    ) async {
        if let existing = sessions[taskId] {
            await existing.ingestSidebandMCPToolResult(
                callId: callId,
                toolName: toolName,
                isError: isError,
                resultJson: resultJson
            )
            return
        }
        let normalized = ACPStreamSession.normalizeToolName(toolName)
        emit(.toolCompleted(
            taskId: taskId,
            toolCallId: callId,
            toolName: normalized.displayName,
            isPiTaskTool: true,
            isError: isError,
            resultText: String(resultJson.prefix(24_000)),
            images: []
        ))
    }

    public func status(for taskId: String) async -> TaskStreamStatus {
        guard let session = sessions[taskId] else { return .stopped }
        return await session.status
    }

    public func runningTaskIds() async -> [String] {
        var running: [String] = []
        for (id, session) in sessions {
            let st = await session.status
            if st == .running || st == .relaying {
                running.append(id)
            }
        }
        return running.sorted()
    }

    public func waitingInputTaskIds() async -> [String] {
        var waiting: [String] = []
        for (id, session) in sessions {
            if await session.status == .waitingInput {
                waiting.append(id)
            }
        }
        return waiting.sorted()
    }

    @discardableResult
    public func prompt(taskId: String, message: String, images: [PiImageContent] = []) async throws -> PiRPCResponse {
        let session = try session(for: taskId)
        return try await session.prompt(message, images: images)
    }

    @discardableResult
    public func steer(taskId: String, message: String, images: [PiImageContent] = []) async throws -> PiRPCResponse {
        let session = try session(for: taskId)
        return try await session.steer(message, images: images)
    }

    @discardableResult
    public func followUp(taskId: String, message: String, images: [PiImageContent] = []) async throws -> PiRPCResponse {
        let session = try session(for: taskId)
        return try await session.followUp(message, images: images)
    }

    public func queuedFollowUps(for taskId: String) async -> [QueuedFollowUp] {
        guard let session = sessions[taskId] else { return [] }
        return await session.queuedFollowUps()
    }

    @discardableResult
    public func cancelQueuedFollowUp(taskId: String, id: String) async -> QueuedFollowUp? {
        guard let session = sessions[taskId] else { return nil }
        return await session.cancelQueuedFollowUp(id: id)
    }

    @discardableResult
    public func performFlushThenRelay(
        taskId: String,
        reason: String = "manual_relay",
        skipFlushPrompt: Bool = false,
        targetRuntime: AgentRuntimeKind? = nil
    ) async throws -> StreamSegmentRecord {
        let currentRuntime = segmentStore.runtimeKind(for: taskId)
        let nextRuntime = targetRuntime ?? currentRuntime

        if nextRuntime == currentRuntime {
            let session = try session(for: taskId)
            return try await session.performFlushThenRelay(reason: reason, skipFlushPrompt: skipFlushPrompt)
        }

        // Cross-engine segmented relay (e.g. Pi <-> Antigravity ACP)
        guard try !env.sessions.contains(taskId) else {
            throw PiTaskError.conflict("Promote the session before structured relay")
        }
        if let existing = sessions[taskId] {
            let st = await existing.status
            guard !st.isBusy else {
                throw PiTaskError.conflict("Task \(taskId) must be idle before switching runtime (current: \(st)).")
            }
        }

        var capture = RelayFlushCapture()
        if let existing = sessions[taskId] {
            let st = await existing.status
            capture.provider = await existing.lastProvider
            capture.modelId = await existing.lastModelId
            if !skipFlushPrompt && st == .idle {
                // Best-effort flush; if the old runtime is rate-limited/quota-exhausted,
                // degrade cleanly to deterministic TaskBrief handoff so the switch always succeeds.
                if let flushed = try? await existing.flushForCrossEngineRelay() {
                    capture = flushed
                }
            }
            await stopSession(taskId: taskId)
        }

        if capture.handoffNote.isEmpty && capture.handoffJson.isEmpty {
            capture.handoffNote = buildDeterministicFallbackHandoff(taskId: taskId, from: currentRuntime, to: nextRuntime)
            capture.handoffSource = "deterministic_brief"
        }

        let effectiveReason = reason == "manual_relay"
            ? "switch_runtime:\(currentRuntime.rawValue)->\(nextRuntime.rawValue)"
            : reason

        let newSegment = try segmentStore.sealAndRotate(
            taskId: taskId,
            relayReason: effectiveReason,
            handoffNote: capture.handoffNote,
            handoffJson: capture.handoffJson,
            handoffSource: capture.handoffSource,
            tokensBeforeRelay: capture.tokensBeforeRelay,
            provider: capture.provider,
            modelId: capture.modelId,
            targetRuntime: nextRuntime
        )
        emit(.relayCompleted(taskId: taskId, newSegment: newSegment))
        return newSegment
    }

    private func buildDeterministicFallbackHandoff(
        taskId: String,
        from currentRuntime: AgentRuntimeKind,
        to nextRuntime: AgentRuntimeKind
    ) -> String {
        var parts: [String] = ["\(currentRuntime.shortName) → \(nextRuntime.shortName)"]
        if let brief = try? env.briefBuilder.build(taskId: taskId) {
            if !brief.milestones.isEmpty {
                let done = brief.milestones.filter { $0.status == .done }.count
                let active = brief.milestones.first { $0.status == .active }?.title
                    ?? brief.milestones.first { $0.status == .pending && $0.ready }?.title
                if let active {
                    parts.append("里程碑 \(done)/\(brief.milestones.count)，当前：\(active)")
                } else {
                    parts.append("里程碑 \(done)/\(brief.milestones.count)")
                }
            }
            if let latestCp = brief.recentCheckpoints.first {
                parts.append("最近检查点：\(latestCp.summary)")
            }
            if !brief.unreadInbox.isEmpty {
                parts.append("未读收件箱 \(brief.unreadInbox.count) 条")
            }
        }
        return parts.joined(separator: " · ")
    }

    /// Reserve the owner across awaits so UI refreshes cannot respawn its process
    /// while the transcript is being moved. Recheck the actor's state, not just the UI.
    public func closeTemporarySession(_ id: String, action: TemporarySessionAction) async throws -> TaskRecord? {
        guard try env.sessions.contains(id), closingSessions.insert(id).inserted else {
            throw PiTaskError.conflict("Temporary session is not available")
        }
        defer { closingSessions.remove(id) }
        if let current = sessions[id] {
            try await current.retireTemporarySession()
            sessions.removeValue(forKey: id)
        }
        switch action {
        case .promote(let title, let projectId, let projectIds):
            return try env.sessions.promote(id, title: title, projectId: projectId, projectIds: projectIds, useConfirmedReferences: true)
        case .discard: try env.sessions.discard(id)
        case .expire(let days): _ = try env.sessions.discardIfExpired(id, days: days)
        }
        return nil
    }

    public func switchEmptySessionRuntime(
        taskId: String,
        to targetRuntime: AgentRuntimeKind
    ) async throws -> StreamSegmentRecord {
        if let existing = sessions[taskId] {
            let st = await existing.status
            guard !st.isBusy else {
                throw PiTaskError.conflict("Session is busy.")
            }
            await stopSession(taskId: taskId)
        }
        return try segmentStore.switchUnstartedSegmentRuntime(taskId: taskId, to: targetRuntime)
    }

    public func stopSession(taskId: String) async {
        guard let session = sessions[taskId] else { return }
        let ownsClose = closingSessions.insert(taskId).inserted
        await session.retire()
        if ownsClose {
            if sessions[taskId] === session { sessions[taskId] = nil }
            closingSessions.remove(taskId)
        }
    }

    /// Gracefully shuts down all live `pi --mode rpc` child processes (called on app quit).
    public func shutdownAll() async {
        shutDown = true
        let active = Array(sessions.values)
        await withTaskGroup(of: Void.self) { group in
            for session in active {
                group.addTask {
                    await session.retire()
                }
            }
        }
        sessions.removeAll()
        for (_, cont) in subscribers {
            cont.finish()
        }
        subscribers.removeAll()
    }

    // MARK: - Subtask Dispatch (`confirm` vs `auto`)

    public func spawnSubtask(
        _ request: SubtaskSpawnRequest,
        dispatchModeOverride: SubtaskDispatchMode? = nil,
        confirmHandler: (@Sendable (SubtaskSpawnRequest) async -> Bool)? = nil
    ) async throws -> SubtaskSpawnOutcome {
        let config = (try? PiTaskConfig.load(from: env.paths)) ?? PiTaskConfig()
        let mode = dispatchModeOverride ?? config.subtaskDispatchMode

        var shouldStart = request.autoStart
        var confirmationRequired = false
        var confirmationGranted = true

        if request.autoStart && mode == .confirm {
            confirmationRequired = true
            if let confirmHandler {
                confirmationGranted = await confirmHandler(request)
                shouldStart = confirmationGranted
            } else {
                confirmationGranted = false
                shouldStart = false
            }
        }

        let parent = try env.tasks.requireTask(request.parentTaskId)
        let projectSlug = parent.projectId.isEmpty ? nil : (try? env.projects.find(parent.projectId))?.slug
        let inheritedLaunch: TaskLaunchOptions = {
            if request.launch.runtime != nil { return request.launch }
            let parentRuntime = segmentStore.runtimeKind(for: parent.id)
            return TaskLaunchOptions(
                runtime: parentRuntime,
                provider: request.launch.provider,
                model: request.launch.model,
                thinking: request.launch.thinking
            )
        }()
        let subtask = try env.tasks.createTask(
            title: request.title,
            parentId: parent.id,
            projectSlug: projectSlug,
            status: shouldStart ? .active : .todo,
            goal: request.goal, launch: inheritedLaunch
        )

        for msTitle in request.milestones where !msTitle.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            _ = try env.tasks.addMilestone(taskId: subtask.id, title: msTitle)
        }

        if shouldStart {
            let promptText = request.initialPrompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                ? "Begin working on subtask \(subtask.id): \(subtask.title).\n\nGoal: \(request.goal)"
                : request.initialPrompt
            _ = try await prompt(taskId: subtask.id, message: promptText)
        }

        return SubtaskSpawnOutcome(
            task: subtask,
            started: shouldStart,
            confirmationRequired: confirmationRequired,
            confirmationGranted: confirmationGranted
        )
    }
}
