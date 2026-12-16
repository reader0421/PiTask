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
    public nonisolated let env: PiTaskEnvironment
    public nonisolated let segmentStore: StreamSegmentStore

    private let bridgeExtensionPath: String?
    private let pitaskBinPath: String?
    private let launchOverride: PiLaunchOverride?

    private var sessions: [String: PiTaskStreamSession] = [:]
    private var closingSessions = Set<String>()
    private var shutDown = false
    private var subscribers: [UUID: AsyncStream<PiRuntimeEvent>.Continuation] = [:]

    public init(
        env: PiTaskEnvironment,
        bridgeExtensionPath: String? = nil,
        pitaskBinPath: String? = nil,
        launchOverride: PiLaunchOverride? = nil
    ) {
        self.env = env
        self.segmentStore = StreamSegmentStore(db: env.db, paths: env.paths)
        self.bridgeExtensionPath = bridgeExtensionPath
        self.pitaskBinPath = pitaskBinPath
        self.launchOverride = launchOverride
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

    public func existingSession(for taskId: String) -> PiTaskStreamSession? {
        sessions[taskId]
    }

    public func session(for taskId: String) throws -> PiTaskStreamSession {
        guard !shutDown else { throw PiTaskError.conflict("Pi runtime has shut down.") }
        guard !closingSessions.contains(taskId) else { throw PiTaskError.conflict("Session is being closed") }
        if let existing = sessions[taskId] { return existing }
        let owner = try env.streamOwner(taskId)
        let config = (try? PiTaskConfig.load(from: env.paths)) ?? PiTaskConfig()
        let taskDir = env.paths.resolveRelativeDataPath(owner.path)

        let session = PiTaskStreamSession(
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
        sessions[taskId] = session
        return session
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

    @discardableResult
    public func performFlushThenRelay(
        taskId: String,
        reason: String = "manual_relay",
        skipFlushPrompt: Bool = false
    ) async throws -> StreamSegmentRecord {
        let session = try session(for: taskId)
        return try await session.performFlushThenRelay(reason: reason, skipFlushPrompt: skipFlushPrompt)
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
        let subtask = try env.tasks.createTask(
            title: request.title,
            parentId: parent.id,
            projectSlug: projectSlug,
            status: shouldStart ? .active : .todo,
            goal: request.goal, launch: request.launch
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
