import AppKit
import Foundation
import ImageIO
import Observation
import PiTaskCore
import PiTaskDesignSystem
import UniformTypeIdentifiers
import UserNotifications

public enum TaskAttentionState: String, Sendable, Equatable {
    case completed
    case needsInput
    case secretRequested
    case errored
}

public enum TaskStatusFilter: String, CaseIterable, Identifiable {
    case activeAndTodo = "Active"
    case needsReview = "NeedsReview"
    case done = "Done"
    case archived = "Archived"
    public var id: String { rawValue }
}

public struct PendingTaskCloseTriage: Identifiable, Sendable, Equatable {
    public let id = UUID()
    public let taskId: String
    public let targetStatus: TaskStatus
}

public enum ProjectFilter: Hashable {
    case all
    case none
    case project(String) // project.id
}

@MainActor
@Observable
public final class PiTaskAppState {
    public let env: PiTaskEnvironment
    public let runtime: PiRuntimeManager
    public let wakeCoordinator: InboxWakeCoordinator
    public let hooks: HookDispatcher
    public let scheduler: SchedulerEngine
    public let git = GitService()
    private var ipcServer: UnixSocketIPCServer?
    private static let remoteReplyEnabledKey = "PiTask.RemoteReplyEnabled"
    private static let remoteApprovalsEnabledKey = "PiTask.RemoteApprovalsEnabled"
    @ObservationIgnored public private(set) lazy var remoteReplyBridge = RemoteReplyBridge(
        configurationURL: env.paths.dataDir.appendingPathComponent("hooks/remote-reply.json"),
        environmentOverrides: ["PITASK_DATA_DIR": env.paths.dataDir.path]
    ) { [weak self] action in
        self?.handleRemoteReply(action) ?? .unavailable
    }
    private var runtimeEventTask: Task<Void, Never>?
    private var subscriptionSweepTask: Task<Void, Never>?
    private var wakeCostBaselineByTask: [String: Double] = [:]
    private var taskCollabBaselineByTask: [String: TaskCollabWakeBaseline] = [:]
    private var notificationDelegate: PiTaskNotificationDelegate?

    public var turnEndedCounter: Int = 0

    // Workspace & Navigation
    public var projects: [ProjectDefinition] = []
    var temporarySessions: [TemporarySessionRecord] = []
    let sessionHotKey = TemporarySessionHotKey()
    var sessionHotKeyEnabled = false
    var recentProjectIds = UserDefaults.standard.stringArray(forKey: "PiTask.recentProjects") ?? []
    var referencedProjectIds: [String] = []
    var promotionRequestId: String?
    public var pendingTaskCloseTriage: PendingTaskCloseTriage?
    var pendingSessionPromotions = Set<String>()
    var changingSessions = Set<String>()
    var pendingTemporaryPrompts = Set<String>()
    var sessionRetentionDays = UserDefaults.standard.object(forKey: "PiTask.sessionRetentionDays") as? Int ?? 7 {
        didSet { UserDefaults.standard.set(max(0, sessionRetentionDays), forKey: "PiTask.sessionRetentionDays") }
    }
    var logRetentionDays = UserDefaults.standard.object(forKey: "PiTask.logRetentionDays") as? Int ?? 14 {
        didSet { UserDefaults.standard.set(max(0, logRetentionDays), forKey: "PiTask.logRetentionDays") }
    }
    public var taskTree: [TaskTreeNode] = []
    public var allTaskTree: [TaskTreeNode] = []
    public var allTasks: [TaskRecord] = []
    // Reference and inbox targets are independent of sidebar filters.
    var taskDirectory: [TaskRecord] = []
    public var allInboxItems: [InboxMessage] = []
    public var allLogStreams: [LogStreamRecord] = []
    public var allSubscriptions: [TaskSubscriptionRecord] = []
    public var allTodos: [TodoRecord] = []
    public var allLists: [GlobalListSummary] = []
    public var allJobs: [JobRecord] = []
    public var lastRefreshedAt: String?
    public var projectFilter: ProjectFilter = .all
    public var statusFilter: TaskStatusFilter = .activeAndTodo
    public var selectedTaskId: String? {
        didSet {
            if selectedTaskId != oldValue {
                // A rapid switch can discard an unobserved read. Keep an active
                // buffer if local submissions or live updates already arrived.
                if let oldValue, timelineLoads[oldValue] != nil, timelineByTask[oldValue]?.isEmpty == true {
                    evictTimeline(oldValue)
                }
                if let newId = selectedTaskId {
                    recordStreamDiag("task_selected", taskId: newId, fields: [
                        "old_task_id": .string(oldValue ?? ""),
                        "timeline_count": .number(Double(timelineByTask[newId]?.count ?? 0)),
                        "is_loaded": .bool(timelineByTask.isLoaded(newId)),
                        "is_loading": .bool(timelineByTask.isLoading(newId)),
                    ])
                }
                switchSelectedTaskContextImmediately(to: selectedTaskId)
            }
        }
    }

    // Selected Task Detail & Stream State
    public var activeBrief: TaskBrief?
    public var activeTaskCheckpoints: [CheckpointRecord] = []
    var listRefreshGeneration: UInt = 0
    @ObservationIgnored var timelineLoads: [String: Task<Void, Never>] = [:]
    @ObservationIgnored var selectedTaskContextLoadTask: Task<Void, Never>?
    @ObservationIgnored public let streamDiagnostics: StreamDiagnosticsLogger
    public internal(set) var timelineByTask = StreamTimelineCache()
    @ObservationIgnored private var streamAnchorCache: [String: (revision: UInt64, anchors: [StreamAnchorItem], lastBoundaryIndex: Int?)] = [:]

    func streamAnchorsAndBoundary(for taskId: String) -> (anchors: [StreamAnchorItem], lastContextBoundaryIndex: Int?) {
        let rev = timelineByTask.revision(for: taskId)
        if let cached = streamAnchorCache[taskId], cached.revision == rev {
            return (cached.anchors, cached.lastBoundaryIndex)
        }
        let timeline = timelineByTask[taskId] ?? []
        let anchors = StreamAnchorItem.extract(from: timeline)
        let lastBoundaryIndex: Int? = timeline.lastIndex { entry in
            switch entry {
            case .relayDivider, .compactionDivider: return true
            default: return false
            }
        }
        streamAnchorCache[taskId] = (rev, anchors, lastBoundaryIndex)
        return (anchors, lastBoundaryIndex)
    }
    var retryProgressByTask: [String: String] = [:]
    public var streamStatusByTask: [String: TaskStreamStatus] = [:]
    public var taskAttentionByTask: [String: TaskAttentionState] = [:]
    var followingTaskId: String?

    func needsReview(for taskId: String) -> Bool {
        taskAttentionByTask[taskId] == .completed || taskAttentionByTask[taskId] == .errored
    }

    public var needsReviewCount: Int {
        let activeTaskIds = Set(allTasks.filter { $0.status == .active || $0.status == .todo }.map(\.id))
        let sessionIds = Set(temporarySessions.map(\.id))
        let eligible = activeTaskIds.union(sessionIds)
        return taskAttentionByTask.filter { eligible.contains($0.key) && ($0.value == .completed || $0.value == .errored) }.count
    }

    public func setNeedsReview(_ taskId: String, _ needsReview: Bool) {
        persistNeedsReview(taskId, needsReview)
        if needsReview {
            if taskAttentionByTask[taskId] != .needsInput && taskAttentionByTask[taskId] != .secretRequested && taskAttentionByTask[taskId] != .errored {
                taskAttentionByTask[taskId] = .completed
            }
        } else {
            if taskAttentionByTask[taskId] == .completed || taskAttentionByTask[taskId] == .errored {
                taskAttentionByTask.removeValue(forKey: taskId)
            }
        }
        if statusFilter == .needsReview {
            taskTree = filterTree(allTaskTree, by: statusFilter)
        }
    }

    public func markReviewed(_ taskId: String) {
        setNeedsReview(taskId, false)
    }

    func acknowledgeReply(_ taskId: String) {
        markReviewed(taskId)
    }

    private func persistNeedsReview(_ taskId: String, _ needsReview: Bool) {
        if isTemporarySession(taskId) {
            try? env.sessions.setNeedsReview(taskId, needsReview: needsReview)
        } else {
            try? env.tasks.setNeedsReview(taskId: taskId, needsReview: needsReview)
        }
    }

    private func isViewingLatest(_ taskId: String) -> Bool {
        selectedTaskId == taskId && followingTaskId == taskId && NSApp.isActive
    }
    public var remoteNotificationsEnabled = false {
        didSet { hooks.remoteNotificationsEnabled = remoteNotificationsEnabled }
    }
    public var promptInspectArmedByTask: [String: Bool] = [:]
    public var promptInspectHasSnapshotByTask: [String: Bool] = [:]
    public var streamingTextByTask: [String: String] = [:]
    public var streamingThinkingByTask: [String: String] = [:]
    public var usageByTask: [String: PiUsageSnapshot] = [:]
    public var sessionStatsByTask: [String: PiSessionStats] = [:]
    public var pendingUIRequestsByTask: [String: [ExtensionUIRequest]] = [:]
    public var queuedFollowUpsByTask: [String: [QueuedFollowUp]] = [:]
    @ObservationIgnored private var piQueuedFollowUpsByTask: [String: [QueuedFollowUp]] = [:]
    private var pendingSubtaskStartsByRequestId: [String: (subtaskId: String, kickoffPrompt: String)] = [:]
    private var handledSubtaskDispatchIds = Set<String>()
    public var selectedThinkingLevel: ThinkingLevel = .medium
    public var currentModelLabel: String = "pi default"
    public var currentProvider: String = ""
    public var currentModelId: String = ""
    public var currentContextWindow: Int = 0
    public var availableModels: [PiModelInfo] = []
    public var availableModelsByRuntime: [AgentRuntimeKind: [PiModelInfo]] = [:]
    public var runtimeKindByTask: [String: AgentRuntimeKind] = [:]
    public var preferredTemporaryRuntime: AgentRuntimeKind = UserDefaults.standard
        .string(forKey: "PiTask.preferredTemporaryRuntime")
        .flatMap(AgentRuntimeKind.init(rawValue:)) ?? .pi

    public func availableModels(for taskId: String) -> [PiModelInfo] {
        let kind = runtimeKind(for: taskId)
        if let list = availableModelsByRuntime[kind], !list.isEmpty {
            return list
        }
        return kind == .pi ? availableModels : []
    }
    public var availableCommands: [PiCommandInfo] = []
    public var acpPermissionModeByTask: [String: ACPPermissionMode] = [:]
    public var isLoadingPiCapabilities = false
    private var loadingCapabilitiesTaskId: String?

    public func effectiveACPPermissionMode(for taskId: String) -> ACPPermissionMode {
        let fallback = runtimeKind(for: taskId) == .codexAppServer ? config.codexDefaultMode : config.agyDefaultMode
        return acpPermissionModeByTask[taskId] ?? fallback
    }
    public var isCompactingByTask: [String: Bool] = [:]
    public var autoCompactionEnabledByTask: [String: Bool] = [:]

    // Secrets
    public var allSecretSlots: [EphemeralConfigSlot] = []
    public var dismissedSecretSlotIds: Set<String> = []

    // Code Workspace (Multi-Repo Scanning & Opener Config)
    public var config: PiTaskConfig = PiTaskConfig()
    public var repoScanItems: [RepoScanItem] = []
    public var isScanningRepos = false
    public var requestedCodeRepositoryID: String?
    public var requestedCodeFileJump: (repoID: String, relativePath: String, line: Int?)?
    public var requestedInspectorFileURL: URL?
    struct OutputRequest: Equatable {
        let nonce = UUID()
        let task: String
        let stream: String?
    }
    var outputRequest: OutputRequest?
    struct SubscriptionRequest: Equatable {
        let nonce = UUID()
        let task: String
        let subscriptionId: String?
    }
    var subscriptionRequest: SubscriptionRequest?
    struct ComposerInsertRequest: Equatable {
        let nonce = UUID()
        let taskId: String
        let token: String
    }
    var composerInsertRequest: ComposerInsertRequest?

    func appendFileReferenceToComposer(taskId: String, name: String, relativePath: String) {
        let ref = ComposerReference.fileReference(name: name, relativePath: relativePath)
        composerInsertRequest = ComposerInsertRequest(taskId: taskId, token: ref.token)
    }

    // Feedback
    public var errorBanner: String?
    public var infoNotice: String?
    public var markdownReaderDocuments: [String: MarkdownReaderDocument] = [:]
    public var pinnedMarkdownReaderDocIds: Set<String> = []
    @ObservationIgnored private var infoNoticeDismissTask: Task<Void, Never>?
    public var errorMessage: String? {
        get { errorBanner }
        set { errorBanner = newValue }
    }

    @discardableResult
    public func registerMarkdownReaderDocument(
        id: String,
        taskId: String,
        markdown: String,
        baseDirectory: String?,
        timestamp: String,
        isLiveStreaming: Bool
    ) -> String {
        let targetId = pinnedMarkdownReaderDocIds.contains(id)
            ? "\(id)::doc-\(UUID().uuidString.prefix(6))"
            : id
        let taskTitle = allTasks.first(where: { $0.id == taskId })?.title
            ?? temporarySessions.first(where: { $0.id == taskId })?.title
            ?? taskId
        let summary = LongMarkdownDocumentPolicy.summarize(
            markdown,
            fallbackTitle: L10n.t("Markdown 文档", "Markdown Document")
        )
        markdownReaderDocuments[targetId] = MarkdownReaderDocument(
            id: targetId,
            title: summary.title,
            taskId: taskId,
            taskTitle: taskTitle,
            markdown: markdown,
            baseDirectory: baseDirectory,
            timestamp: timestamp,
            isLiveStreaming: isLiveStreaming
        )
        return targetId
    }

    public func setMarkdownReaderPinned(_ id: String, pinned: Bool, frozenMarkdown: String? = nil) {
        if pinned {
            pinnedMarkdownReaderDocIds.insert(id)
            if let frozenMarkdown, let existing = markdownReaderDocuments[id] {
                let summary = LongMarkdownDocumentPolicy.summarize(
                    frozenMarkdown,
                    fallbackTitle: existing.title
                )
                markdownReaderDocuments[id] = MarkdownReaderDocument(
                    id: existing.id,
                    title: summary.title,
                    taskId: existing.taskId,
                    taskTitle: existing.taskTitle,
                    markdown: frozenMarkdown,
                    baseDirectory: existing.baseDirectory,
                    timestamp: existing.timestamp,
                    isLiveStreaming: false
                )
            }
        } else {
            pinnedMarkdownReaderDocIds.remove(id)
        }
    }

    public func showInfoNotice(_ text: String, durationSeconds: Double = 4.0) {
        infoNoticeDismissTask?.cancel()
        infoNotice = text
        let nanos = UInt64(max(1.0, durationSeconds) * 1_000_000_000)
        infoNoticeDismissTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: nanos)
            guard !Task.isCancelled else { return }
            if self?.infoNotice == text {
                self?.infoNotice = nil
            }
        }
    }

    public func recordStreamDiag(_ event: String, taskId: String? = nil, fields: [String: JSONValue] = [:]) {
        streamDiagnostics.record(event: event, taskId: taskId, fields: fields)
    }

    public func revealStreamDiagnosticsLog() {
        let logURL = streamDiagnostics.logFileURL
        let dirURL = logURL.deletingLastPathComponent()
        try? FileManager.default.createDirectory(at: dirURL, withIntermediateDirectories: true)
        if FileManager.default.fileExists(atPath: logURL.path) {
            NSWorkspace.shared.activateFileViewerSelecting([logURL])
        } else {
            NSWorkspace.shared.open(dirURL)
        }
    }

    public init() {
        var snapshotError: Error?
        do {
            let environment = try PiTaskEnvironment()
            _ = try environment.initializeWorkspace { snapshotError = $0 }
            self.env = environment
        } catch {
            fatalError("Failed to initialize PiTaskEnvironment: \(error)")
        }

        let bridgePath = Bundle.module.path(forResource: "pitask-bridge", ofType: "ts", inDirectory: "Resources/pi-extensions")
            ?? Bundle.main.path(forResource: "pitask-bridge", ofType: "ts", inDirectory: "pi-extensions")

        self.runtime = PiRuntimeManager(env: env, bridgeExtensionPath: bridgePath)
        self.streamDiagnostics = StreamDiagnosticsLogger(paths: env.paths)
        self.wakeCoordinator = InboxWakeCoordinator(env: env, runtime: runtime)
        self.hooks = HookDispatcher(paths: env.paths)
        self.scheduler = SchedulerEngine(env: env, wakeCoordinator: wakeCoordinator, hookDispatcher: hooks)

        startIPCServer()
        startRuntimeEventListener()
        startSubscriptionExpirySweeper()
        setupSystemNotifications()
        Task { await self.scheduler.startTicker() }
        reloadAll()
        do { try env.sessions.resumePendingCleanup() } catch { errorBanner = error.localizedDescription }
        cleanExpiredSessions()
        cleanExpiredLogStreams()
        NotificationCenter.default.addObserver(forName: .NSCalendarDayChanged, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in
                self?.cleanExpiredSessions()
                self?.cleanExpiredLogStreams()
            }
        }
        remoteReplyBridge.setApprovalsEnabled(UserDefaults.standard.bool(forKey: Self.remoteApprovalsEnabledKey))
        remoteReplyBridge.setEnabled(UserDefaults.standard.bool(forKey: Self.remoteReplyEnabledKey))

        if let snapshotError { errorBanner = snapshotError.localizedDescription }
    }

    /// AppKit defers termination until the owned child processes are stopped.
    func prepareForTermination() async {
        sessionHotKey.disable()
        subscriptionSweepTask?.cancel()
        for load in timelineLoads.values { load.cancel() }
        timelineLoads.removeAll()
        runtimeEventTask?.cancel()
        ipcServer?.stop()
        cleanupEphemeralPromptInspectFiles()
        async let bridge: Void = remoteReplyBridge.shutdown()
        async let streams: Void = runtime.shutdownAll()
        async let jobs: Void = scheduler.shutdown()
        async let scripts: Void = hooks.shutdown()
        await wakeCoordinator.cancelAll()
        _ = await (bridge, streams, jobs, scripts)
    }

    // MARK: - Computed Status Counters (MenuBar & Badges)

    public var runningTaskCount: Int {
        streamStatusByTask.values.filter { $0 == .running || $0 == .relaying }.count
    }

    public var waitingInputCount: Int {
        streamStatusByTask.values.filter { $0 == .waitingInput }.count
    }

    public var liveActiveTasks: [(id: String, title: String, status: TaskStreamStatus)] {
        let activePairs = streamStatusByTask
            .filter { $0.value == .running || $0.value == .relaying || $0.value == .waitingInput }
            .sorted { $0.key < $1.key }
        guard !activePairs.isEmpty else { return [] }

        var titleMap: [String: String] = [:]
        func collect(_ nodes: [TaskTreeNode]) {
            for node in nodes {
                titleMap[node.task.id] = node.task.title
                collect(node.children)
            }
        }
        collect(taskTree)

        return activePairs.map { (id, status) in
            let title = titleMap[id] ?? temporarySessions.first(where: { $0.id == id })?.title ?? (try? env.tasks.getTask(id)?.title) ?? id
            return (id: id, title: title, status: status)
        }
    }

    public var pendingSecretSlotsForSelectedTask: [EphemeralConfigSlot] {
        guard let taskId = selectedTaskId else { return [] }
        let projectId = activeBrief?.task.projectId
        return allSecretSlots.filter { slot in
            guard slot.status == .pending, !dismissedSecretSlotIds.contains(slot.id) else { return false }
            if slot.scope == .task { return slot.taskId == taskId }
            if slot.scope == .project { return projectId != nil && !projectId!.isEmpty && slot.projectId == projectId }
            return false
        }
    }

    public var totalUnreadInboxCount: Int {
        allInboxItems.filter { $0.state == .unread }.count
    }

    public var openTodosCount: Int {
        allTodos.filter { $0.status == .open }.count
    }

    public var activeLogStreamsCount: Int {
        allLogStreams.filter { $0.status == .active }.count
    }

    public var activeSubscriptionsCount: Int {
        allSubscriptions.filter { $0.status == .active }.count
    }

    public func activeSubscriptions(for taskId: String) -> [TaskSubscriptionRecord] {
        allSubscriptions.filter { $0.taskId == taskId && $0.status == .active }
    }

    public func logStreams(for taskId: String, includeArchived: Bool = false) -> [LogStreamRecord] {
        allLogStreams.filter { rec in
            rec.taskId == taskId && (includeArchived || rec.status != .archived)
        }
    }

    public var urgentTodosCount: Int {
        allTodos.filter { $0.status == .open && ($0.dueBucket == .overdue || $0.dueBucket == .today) }.count
    }

    public var activeListsCount: Int {
        allLists.filter { $0.list.state == .active }.count
    }

    // MARK: - Task & Milestone Actions

    @discardableResult
    public func createTask(
        title: String,
        parentId: String? = nil,
        projectId: String = "",
        secondaryProjectIds: [String] = [],
        kind: TaskKind = .standard,
        status: TaskStatus = .active,
        goal: String = "",
        launch: TaskLaunchOptions = .init()
    ) -> String? {
        do {
            let projSlug = projectId.isEmpty ? nil : (try? env.projects.find(projectId))?.slug
            let effectiveKind: TaskKind = (parentId == nil || parentId?.isEmpty == true) ? kind : .standard
            let task = try env.tasks.createTask(
                title: title,
                parentId: parentId,
                projectId: projectId,
                secondaryProjectIds: secondaryProjectIds,
                projectSlug: projSlug,
                kind: effectiveKind,
                status: status,
                goal: goal, launch: launch
            )
            runtimeKindByTask[task.id] = launch.effectiveRuntime
            reloadAll()
            selectedTaskId = task.id
            return task.id
        } catch {
            errorBanner = error.localizedDescription
            return nil
        }
    }

    @discardableResult
    public func updateTaskTitle(taskId: String, title: String) -> Bool {
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            errorBanner = L10n.t("任务标题不能为空", "Task title cannot be empty")
            return false
        }
        do {
            _ = try env.tasks.updateTask(taskId, title: trimmed)
            reloadAll()
            return true
        } catch {
            errorBanner = error.localizedDescription
            return false
        }
    }

    public func updateTaskStatus(taskId: String, status: TaskStatus, bypassTodoTriage: Bool = false) {
        if !bypassTodoTriage && (status == .done || status == .archived) {
            let currentStatus = allTasks.first(where: { $0.id == taskId })?.status
            let hasOpenTodos = allTodos.contains(where: { $0.taskId == taskId && $0.status == .open })
            if currentStatus != status && hasOpenTodos {
                pendingTaskCloseTriage = PendingTaskCloseTriage(taskId: taskId, targetStatus: status)
                return
            }
        }
        do {
            let goingInactive = status == .done || status == .archived
            let pausable = goingInactive ? ((try? env.tasks.activeJobIds(forTaskId: taskId)) ?? []) : []
            _ = try env.tasks.updateTask(taskId, status: status)
            reloadAll()
            if !pausable.isEmpty {
                showInfoNotice(
                    L10n.t(
                        "已自动暂停 \(pausable.count) 个定时任务：\(pausable.joined(separator: ", "))",
                        "Auto-paused \(pausable.count) scheduled job(s): \(pausable.joined(separator: ", "))"
                    ),
                    durationSeconds: 8
                )
            }
        } catch {
            errorBanner = error.localizedDescription
        }
    }

    public func updateTaskProject(taskId: String, projectId: String) {
        do {
            _ = try env.tasks.updateTask(taskId, projectId: projectId)
            reloadAll()
        } catch {
            errorBanner = error.localizedDescription
        }
    }

    public func updateTaskSecondaryProjects(taskId: String, secondaryProjectIds: [String]) {
        do {
            _ = try env.tasks.updateTask(taskId, secondaryProjectIds: secondaryProjectIds)
            reloadAll()
        } catch {
            errorBanner = error.localizedDescription
        }
    }

    public func updateTaskKind(taskId: String, kind: TaskKind) {
        do {
            _ = try env.tasks.updateTask(taskId, kind: kind)
            reloadAll()
        } catch {
            errorBanner = error.localizedDescription
        }
    }

    @discardableResult
    public func updateTaskParent(taskId: String, parentId: String?) -> Bool {
        do {
            _ = try env.tasks.updateTask(taskId, parentId: .some(parentId))
            reloadAll()
            return true
        } catch {
            errorBanner = error.localizedDescription
            return false
        }
    }

    public func descendantTaskIds(of rootTaskId: String) -> Set<String> {
        var childrenByParent: [String: [String]] = [:]
        for task in allTasks {
            if let pid = task.parentId, !pid.isEmpty {
                childrenByParent[pid, default: []].append(task.id)
            }
        }
        var result = Set<String>()
        var stack = [rootTaskId]
        while let current = stack.popLast() {
            guard result.insert(current).inserted else { continue }
            stack.append(contentsOf: childrenByParent[current] ?? [])
        }
        return result
    }

    public func moveTaskSibling(taskId: String, direction: Int) {
        do {
            try env.tasks.moveTaskSibling(taskId: taskId, direction: direction)
            reloadAll()
        } catch {
            errorBanner = error.localizedDescription
        }
    }

    public func reorderTask(taskId: String, relativeTo targetTaskId: String, insertAfter: Bool) {
        do {
            try env.tasks.reorderTask(taskId: taskId, relativeTo: targetTaskId, insertAfter: insertAfter)
            reloadAll()
        } catch {
            errorBanner = error.localizedDescription
        }
    }

    public func updateTaskWakePolicy(taskId: String, policy: WakePolicy) {
        do {
            _ = try env.tasks.updateTask(taskId, wakePolicy: policy)
            reloadSelectedTaskContext()
        } catch {
            errorBanner = error.localizedDescription
        }
    }

    public func addMilestone(
        taskId: String,
        title: String,
        status: MilestoneStatus = .pending,
        dependsOn: [String] = [],
        note: String = ""
    ) {
        do {
            _ = try env.tasks.addMilestone(taskId: taskId, title: title, status: status, note: note, dependsOn: dependsOn)
            reloadAll()
        } catch {
            errorBanner = error.localizedDescription
        }
    }

    public func updateMilestoneStatus(taskId: String, milestoneId: String, status: MilestoneStatus) {
        _ = updateMilestone(taskId: taskId, milestoneId: milestoneId, status: status)
    }

    @discardableResult
    public func updateMilestone(
        taskId: String,
        milestoneId: String,
        title: String? = nil,
        status: MilestoneStatus? = nil,
        note: String? = nil,
        dependsOn: [String]? = nil
    ) -> Bool {
        do {
            _ = try env.tasks.updateMilestone(
                taskId: taskId,
                id: milestoneId,
                title: title,
                status: status,
                note: note,
                dependsOn: dependsOn
            )
            reloadAll()
            return true
        } catch {
            errorBanner = error.localizedDescription
            return false
        }
    }

    public func deleteMilestone(taskId: String, milestoneId: String) {
        do {
            try env.tasks.deleteMilestone(taskId: taskId, id: milestoneId)
            reloadAll()
        } catch {
            errorBanner = error.localizedDescription
        }
    }

    public func ackInboxMessage(id: Int64) {
        do {
            _ = try env.tasks.ackInbox(id: id)
            reloadAll()
        } catch {
            errorBanner = error.localizedDescription
        }
    }

    public func ackAllInbox(taskId: String) {
        do {
            _ = try env.tasks.ackAllUnreadInbox(taskId: taskId)
            reloadAll()
        } catch {
            errorBanner = error.localizedDescription
        }
    }

    private func startSubscriptionExpirySweeper() {
        subscriptionSweepTask?.cancel()
        subscriptionSweepTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 15_000_000_000)
                guard !Task.isCancelled, let self else { break }
                var changed = false
                if let reconciled = try? self.env.logs.reconcileExitedProcesses(), reconciled > 0 {
                    changed = true
                }
                if let expired = try? self.env.subscriptions.sweepExpired(), !expired.isEmpty {
                    changed = true
                    self.reloadAll()
                    for item in expired where item.onTimeout == .notify {
                        _ = await self.wakeCoordinator.handleSubscriptionTimeout(item)
                    }
                    continue
                }
                if changed {
                    self.reloadAll()
                }
            }
        }
    }

    // MARK: - Stream & Pi RPC Actions

    private func appendSubmission(_ taskId: String, _ text: String, _ images: [PiImageContent]) -> String {
        acknowledgeReply(taskId)
        loadTimelineIfNeeded(taskId)
        let id = "user-\(UUID().uuidString)"
        timelineByTask.expectEcho(taskId, id: id, text: Self.stripPiImageDimensionNotes(text))
        timelineByTask.append(to: taskId, .message(id: id, segmentIndex: streamSegmentIndex(for: taskId),
            role: "user", text: text, thinking: "", images: images, timestamp: ISO8601Clock.nowString()))
        return id
    }

    public func isExtensionSlashCommand(_ message: String) -> Bool {
        let trimmed = message.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.hasPrefix("/"), trimmed.count > 1 else { return false }
        let afterSlash = trimmed.dropFirst()
        let cmdName = String(afterSlash.prefix { !$0.isWhitespace })
        guard !cmdName.isEmpty else { return false }
        return availableCommands.contains { $0.source == "extension" && $0.name == cmdName }
    }

    public func executeExtensionCommand(taskId: String, commandText: String) {
        let trimmed = commandText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        Task {
            do {
                _ = try await runtime.prompt(taskId: taskId, message: trimmed)
                await refreshLiveModelLabel(for: taskId)
            } catch {
                self.errorBanner = error.localizedDescription
            }
        }
    }

    public func sendPrompt(taskId: String, message: String, images: [PiImageContent] = []) {
        guard !changingSessions.contains(taskId) else { return }
        let trimmed = message.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty || !images.isEmpty else { return }
        if images.isEmpty && isExtensionSlashCommand(trimmed) {
            executeExtensionCommand(taskId: taskId, commandText: trimmed)
            return
        }
        taskCollabBaselineByTask.removeValue(forKey: taskId)
        let segIdx = streamSegmentIndex(for: taskId)
        let echo = appendSubmission(taskId, trimmed, images)

        if isTemporarySession(taskId) {
            pendingTemporaryPrompts.insert(taskId)
            touchTemporarySession(taskId, message: trimmed)
        }
        Task {
            defer {
                pendingTemporaryPrompts.remove(taskId)
                presentPendingPromotion()
            }
            do {
                _ = try await runtime.prompt(taskId: taskId, message: trimmed, images: images)
                await refreshLiveModelLabel(for: taskId)
            } catch {
                timelineByTask.cancelEcho(taskId, id: echo)
                let diagnostic = PiInvocationFailure.userFacingMessage(for: error, runtime: runtimeKind(for: taskId))
                timelineByTask.append(to: taskId, .message(id: UUID().uuidString, segmentIndex: segIdx, role: "error", text: diagnostic, thinking: "", images: [], timestamp: ISO8601Clock.nowString()))
                markInvocationFailed(taskId, diagnostic)
            }
        }
    }

    public func refreshLiveModelLabel(for taskId: String) async {
        let kind = runtime.segmentStore.runtimeKind(for: taskId)
        runtimeKindByTask[taskId] = kind
        if let sess = await runtime.existingSession(for: taskId), sess.runtimeKind == kind {
            if let snap = try? await sess.getStateSnapshot(), runtimeKind(for: taskId) == sess.runtimeKind {
                applySessionSnapshot(snap, for: taskId)
            }
            if kind.supportsPermissionModes, let liveMode = await sess.getPermissionMode(), runtimeKind(for: taskId) == sess.runtimeKind {
                acpPermissionModeByTask[taskId] = liveMode
            }
            return
        }
        guard selectedTaskId == taskId else { return }
        let saved = try? runtime.segmentStore.activeSegment(taskId: taskId)
        let savedModel = Self.sanitizedDisplayModelId(saved?.modelId ?? "", for: kind)
        switch kind {
        case .agyACP:
            currentProvider = "antigravity"
            currentModelId = savedModel
            currentModelLabel = savedModel.isEmpty ? "Antigravity (ACP)" : savedModel
            currentContextWindow = 0
        case .codexAppServer:
            currentProvider = "openai"
            currentModelId = savedModel
            currentModelLabel = savedModel.isEmpty ? "Codex" : savedModel
            currentContextWindow = 0
        case .pi:
            if currentProvider == "antigravity" || currentProvider == "openai" || saved?.provider != nil {
                currentProvider = saved?.provider ?? ""
                currentModelId = savedModel
                currentModelLabel = savedModel.isEmpty ? "pi default" : savedModel
                currentContextWindow = 0
            }
        }
    }

    private static func sanitizedDisplayModelId(_ raw: String, for runtime: AgentRuntimeKind) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "" }
        let lower = trimmed.lowercased()
        switch runtime {
        case .codexAppServer:
            if lower.hasPrefix("gemini") || lower.hasPrefix("claude") { return "" }
        case .agyACP:
            if lower.hasPrefix("gpt-") || lower.hasPrefix("o1") || lower.hasPrefix("o3") || lower.hasPrefix("o4") || lower.hasPrefix("codex") {
                return ""
            }
        case .pi:
            break
        }
        return trimmed
    }

    private func applySessionSnapshot(_ snap: PiSessionStateSnapshot, for taskId: String) {
        autoCompactionEnabledByTask[taskId] = snap.autoCompactionEnabled
        isCompactingByTask[taskId] = snap.isCompacting
        guard selectedTaskId == taskId else { return }
        if !snap.provider.isEmpty { currentProvider = snap.provider }
        if !snap.modelId.isEmpty { currentModelId = snap.modelId }
        if !snap.modelName.isEmpty {
            currentModelLabel = snap.modelName
        } else if !snap.modelId.isEmpty {
            currentModelLabel = snap.modelId
        }
        if snap.contextWindow > 0 { currentContextWindow = snap.contextWindow }
        selectedThinkingLevel = snap.thinkingLevel
    }

    @ObservationIgnored private var statsRequests: [String: UUID] = [:]

    public func refreshSessionStats(for taskId: String) {
        let request = UUID()
        statsRequests[taskId] = request
        Task {
            defer {
                if statsRequests[taskId] == request { statsRequests[taskId] = nil }
            }
            guard let session = try? await runtime.session(for: taskId),
                  var stats = try? await session.getSessionStats(), statsRequests[taskId] == request else { return }
            let store = runtime.segmentStore
            let metrics = await Task.detached(priority: .utility) { store.activeSegmentMetrics(taskId: taskId) }.value
            guard statsRequests[taskId] == request else { return }
            stats.compactionCountSinceRelay = metrics.compactionCount
            stats.segmentStartedAt = metrics.startedAt
            sessionStatsByTask[taskId] = stats
            if selectedTaskId == taskId && stats.contextWindow > 0 {
                currentContextWindow = stats.contextWindow
            }
        }
    }

    public func loadPiCapabilities(for taskId: String, force: Bool = false) {
        let kind = force ? runtime.segmentStore.runtimeKind(for: taskId) : runtimeKind(for: taskId)
        runtimeKindByTask[taskId] = kind
        if selectedTaskId == taskId {
            switch kind {
            case .agyACP where currentProvider != "antigravity":
                currentProvider = "antigravity"
                currentModelId = ""
                currentModelLabel = "Antigravity (ACP)"
                currentContextWindow = 0
            case .codexAppServer where currentProvider != "openai":
                currentProvider = "openai"
                currentModelId = ""
                currentModelLabel = "Codex"
                currentContextWindow = 0
            case .pi where currentProvider == "antigravity" || currentProvider == "openai":
                currentProvider = ""
                currentModelId = ""
                currentModelLabel = "pi default"
                currentContextWindow = 0
            default:
                break
            }
        }
        let cachedModels = availableModels(for: taskId)
        if !force && !cachedModels.isEmpty {
            Task { await refreshLiveModelLabel(for: taskId) }
            refreshSessionStats(for: taskId)
            return
        }
        if !force && loadingCapabilitiesTaskId == taskId { return }
        loadingCapabilitiesTaskId = taskId
        isLoadingPiCapabilities = true
        Task {
            defer {
                if self.loadingCapabilitiesTaskId == taskId {
                    self.loadingCapabilitiesTaskId = nil
                    self.isLoadingPiCapabilities = false
                }
            }
            do {
                let sess = try await runtime.session(for: taskId)
                let actualKind = sess.runtimeKind
                async let stateSnap = sess.getStateSnapshot()
                async let models = sess.getAvailableModels()
                async let commands = sess.getCommands()

                let snap = try await stateSnap
                let fetchedModels = try await models
                let fetchedCommands = try await commands
                let fetchedMode = actualKind.supportsPermissionModes ? await sess.getPermissionMode() : nil

                if !fetchedModels.isEmpty {
                    self.availableModelsByRuntime[actualKind] = fetchedModels
                    if actualKind == .pi {
                        self.availableModels = fetchedModels
                    }
                }
                guard self.runtimeKind(for: taskId) == actualKind else { return }
                if let fetchedMode {
                    self.acpPermissionModeByTask[taskId] = fetchedMode
                }
                guard self.selectedTaskId == taskId else { return }
                self.applySessionSnapshot(snap, for: taskId)
                self.availableCommands = fetchedCommands

                self.refreshSessionStats(for: taskId)
            } catch {
                self.errorBanner = error.localizedDescription
            }
        }
    }

    private(set) var switchingModelTasks: Set<String> = []

    public func selectModel(_ model: PiModelInfo, for taskId: String) {
        let activeKind = runtimeKind(for: taskId)
        if (activeKind == .codexAppServer && model.provider != "openai")
            || (activeKind == .agyACP && model.provider != "antigravity")
        {
            return
        }
        guard streamStatusByTask[taskId] != .relaying, switchingModelTasks.insert(taskId).inserted else { return }
        Task {
            defer { switchingModelTasks.remove(taskId) }
            do {
                let sess = try await runtime.session(for: taskId)
                let res = try await sess.setModel(provider: model.provider, modelId: model.modelId)
                if !res.success {
                    self.errorBanner = res.error ?? L10n.t("切换模型失败", "Failed to switch model")
                }
                if let snap = try? await sess.getStateSnapshot() {
                    self.applySessionSnapshot(snap, for: taskId)
                }
                self.refreshSessionStats(for: taskId)
            } catch {
                self.errorBanner = error.localizedDescription
            }
        }
    }

    public func switchEmptyConversationRuntime(taskId: String, to targetRuntime: AgentRuntimeKind) {
        guard runtimeKind(for: taskId) != targetRuntime,
              !(streamStatusByTask[taskId]?.isBusy ?? false),
              switchingModelTasks.insert(taskId).inserted
        else { return }

        if isTemporarySession(taskId) {
            preferredTemporaryRuntime = targetRuntime
            UserDefaults.standard.set(targetRuntime.rawValue, forKey: "PiTask.preferredTemporaryRuntime")
        }
        runtimeKindByTask[taskId] = targetRuntime
        if selectedTaskId == taskId {
            switch targetRuntime {
            case .agyACP:
                currentProvider = "antigravity"
                currentModelId = ""
                currentModelLabel = "Antigravity (ACP)"
            case .codexAppServer:
                currentProvider = "openai"
                currentModelId = ""
                currentModelLabel = "Codex"
            case .pi:
                currentProvider = ""
                currentModelId = ""
                currentModelLabel = "pi default"
            }
            currentContextWindow = 0
        }

        Task {
            defer { switchingModelTasks.remove(taskId) }
            do {
                _ = try await runtime.switchEmptySessionRuntime(taskId: taskId, to: targetRuntime)
                if selectedTaskId == taskId {
                    reloadSelectedTaskContext()
                }
                loadPiCapabilities(for: taskId, force: true)
            } catch {
                runtimeKindByTask[taskId] = runtime.segmentStore.runtimeKind(for: taskId)
                if selectedTaskId == taskId {
                    await refreshLiveModelLabel(for: taskId)
                }
                errorBanner = error.localizedDescription
            }
        }
    }

    public func setACPPermissionMode(_ mode: ACPPermissionMode, for taskId: String, saveAsDefault: Bool = true) {
        acpPermissionModeByTask[taskId] = mode
        let kind = runtimeKind(for: taskId)
        if saveAsDefault {
            var updated = config
            var changed = false
            if kind == .codexAppServer {
                if updated.codexDefaultMode != mode {
                    updated.codexDefaultMode = mode
                    changed = true
                }
            } else if updated.agyDefaultMode != mode {
                updated.agyDefaultMode = mode
                changed = true
            }
            if changed {
                do {
                    try updated.save(to: env.paths)
                    config = updated
                } catch {
                    errorBanner = error.localizedDescription
                }
            }
        }
        Task {
            do {
                let sess = try await runtime.session(for: taskId)
                try await sess.setPermissionMode(mode)
            } catch {
                errorBanner = error.localizedDescription
            }
        }
    }

    public func compactSession(for taskId: String) {
        guard !(isCompactingByTask[taskId] ?? false) else { return }
        isCompactingByTask[taskId] = true
        Task {
            defer { self.isCompactingByTask[taskId] = false }
            do {
                let sess = try await runtime.session(for: taskId)
                let res = try await sess.compact()
                if !res.success {
                    self.errorBanner = res.error ?? L10n.t("压缩上下文失败", "Failed to compact context")
                }
                if let snap = try? await sess.getStateSnapshot() {
                    self.applySessionSnapshot(snap, for: taskId)
                }
                self.refreshSessionStats(for: taskId)
            } catch {
                self.errorBanner = error.localizedDescription
            }
        }
    }

    public func toggleAutoCompaction(for taskId: String) {
        let next = !(autoCompactionEnabledByTask[taskId] ?? true)
        autoCompactionEnabledByTask[taskId] = next
        Task {
            do {
                let sess = try await runtime.session(for: taskId)
                _ = try await sess.setAutoCompaction(next)
            } catch {
                self.errorBanner = error.localizedDescription
            }
        }
    }

    public func restartSession(for taskId: String) {
        Task {
            await runtime.stopSession(taskId: taskId)
            loadPiCapabilities(for: taskId, force: true)
        }
    }

    public func copyAttachmentToTaskArtifacts(taskId: String, sourceURL: URL) -> String? {
        guard let owner = try? env.streamOwner(taskId) else { return nil }
        let artifactsDir = env.paths.resolveRelativeDataPath(owner.path).appendingPathComponent("artifacts", isDirectory: true)
        try? FileManager.default.createDirectory(at: artifactsDir, withIntermediateDirectories: true)
        let dest = uniqueArtifactURL(in: artifactsDir, preferredName: sourceURL.lastPathComponent)
        do {
            let accessed = sourceURL.startAccessingSecurityScopedResource()
            defer { if accessed { sourceURL.stopAccessingSecurityScopedResource() } }
            try FileManager.default.copyItem(at: sourceURL, to: dest)
            return dest.path
        } catch {
            errorBanner = error.localizedDescription
            return nil
        }
    }

    public func savePastedImageToTaskArtifacts(taskId: String, image: NSImage) -> String? {
        guard let tiff = image.tiffRepresentation,
              let bitmap = NSBitmapImageRep(data: tiff),
              let pngData = bitmap.representation(using: .png, properties: [:])
        else { return nil }
        let cacheDir = env.paths.cacheDir
            .appendingPathComponent("pasted-images", isDirectory: true)
            .appendingPathComponent(taskId, isDirectory: true)
        try? FileManager.default.createDirectory(at: cacheDir, withIntermediateDirectories: true)
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyyMMdd-HHmmss-SSS"
        let name = "screenshot-\(formatter.string(from: Date())).png"
        let dest = uniqueArtifactURL(in: cacheDir, preferredName: name)
        do {
            try pngData.write(to: dest, options: .atomic)
            return dest.path
        } catch {
            errorBanner = error.localizedDescription
            return nil
        }
    }

    private func uniqueArtifactURL(in dir: URL, preferredName: String) -> URL {
        let base = (preferredName as NSString).deletingPathExtension
        let ext = (preferredName as NSString).pathExtension
        var candidate = dir.appendingPathComponent(preferredName)
        var counter = 1
        while FileManager.default.fileExists(atPath: candidate.path) {
            let nextName = ext.isEmpty ? "\(base)-\(counter)" : "\(base)-\(counter).\(ext)"
            candidate = dir.appendingPathComponent(nextName)
            counter += 1
        }
        return candidate
    }

    public static func isImageFile(path: String) -> Bool {
        let ext = URL(fileURLWithPath: path).pathExtension.lowercased()
        return ["png", "jpg", "jpeg", "webp", "gif", "heic", "heif", "tiff", "tif", "bmp"].contains(ext)
    }

    public static func buildImageContent(fromFileAt path: String, maxDimension: Int = 2048) -> PiImageContent? {
        guard isImageFile(path: path) else { return nil }
        let url = URL(fileURLWithPath: path)
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }

        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maxDimension,
        ]
        guard let cgImage = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
                ?? CGImageSourceCreateImageAtIndex(source, 0, nil)
        else { return nil }

        let bitmap = NSBitmapImageRep(cgImage: cgImage)
        let ext = url.pathExtension.lowercased()
        let encoded: (Data, String)? = {
            if ext == "jpg" || ext == "jpeg" {
                if let jpg = bitmap.representation(using: .jpeg, properties: [.compressionFactor: 0.86]) {
                    return (jpg, "image/jpeg")
                }
            }
            if let png = bitmap.representation(using: .png, properties: [:]) {
                if png.count > 2_500_000,
                   let jpg = bitmap.representation(using: .jpeg, properties: [.compressionFactor: 0.85])
                {
                    return (jpg, "image/jpeg")
                }
                return (png, "image/png")
            }
            return nil
        }()
        guard let (bytes, mime) = encoded else { return nil }
        return PiImageContent(
            data: bytes.base64EncodedString(),
            mimeType: mime,
            filePath: path,
            fileName: url.lastPathComponent
        )
    }

    public func sendSteer(taskId: String, message: String, images: [PiImageContent] = []) {
        let trimmed = message.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty || !images.isEmpty else { return }
        if images.isEmpty && isExtensionSlashCommand(trimmed) {
            executeExtensionCommand(taskId: taskId, commandText: trimmed)
            return
        }
        let echo = appendSubmission(taskId, trimmed, images)
        Task {
            do {
                _ = try await runtime.steer(taskId: taskId, message: trimmed, images: images)
            } catch {
                timelineByTask.cancelEcho(taskId, id: echo)
                self.errorBanner = error.localizedDescription
            }
        }
    }

    public func sendFollowUp(taskId: String, message: String, images: [PiImageContent] = []) {
        let trimmed = message.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty || !images.isEmpty else { return }
        if images.isEmpty && isExtensionSlashCommand(trimmed) {
            executeExtensionCommand(taskId: taskId, commandText: trimmed)
            return
        }
        let status = streamStatusByTask[taskId] ?? .stopped
        guard status == .running || status == .waitingInput else {
            sendPrompt(taskId: taskId, message: trimmed, images: images)
            return
        }
        if runtimeKind(for: taskId) == .pi {
            let item = QueuedFollowUp(message: trimmed, images: images)
            piQueuedFollowUpsByTask[taskId, default: []].append(item)
            queuedFollowUpsByTask[taskId] = piQueuedFollowUpsByTask[taskId]
            return
        }
        Task {
            do {
                _ = try await runtime.followUp(taskId: taskId, message: trimmed, images: images)
            } catch {
                self.errorBanner = error.localizedDescription
            }
        }
    }

    public func cancelQueuedFollowUp(
        taskId: String,
        id: String,
        onWithdrawn: (@MainActor (QueuedFollowUp) -> Void)? = nil
    ) {
        if runtimeKind(for: taskId) == .pi {
            guard var list = piQueuedFollowUpsByTask[taskId],
                  let idx = list.firstIndex(where: { $0.id == id })
            else { return }
            let removed = list.remove(at: idx)
            piQueuedFollowUpsByTask[taskId] = list.isEmpty ? nil : list
            queuedFollowUpsByTask[taskId] = list
            onWithdrawn?(removed)
            return
        }
        Task {
            if let removed = await runtime.cancelQueuedFollowUp(taskId: taskId, id: id) {
                onWithdrawn?(removed)
            }
        }
    }

    public func abortStream(taskId: String) {
        if runtimeKind(for: taskId) == .pi {
            piQueuedFollowUpsByTask.removeValue(forKey: taskId)
            queuedFollowUpsByTask[taskId] = []
        }
        Task {
            if let sess = await runtime.existingSession(for: taskId) {
                _ = try? await sess.abort()
            }
        }
    }

    public func triggerStructuredRelay(
        taskId: String,
        targetRuntime: AgentRuntimeKind? = nil,
        skipFlushPrompt: Bool = false
    ) {
        guard !(streamStatusByTask[taskId]?.isBusy ?? false),
              switchingModelTasks.insert(taskId).inserted
        else { return }
        let previousRuntime = runtimeKind(for: taskId)
        Task {
            defer { switchingModelTasks.remove(taskId) }
            do {
                let newSeg = try await runtime.performFlushThenRelay(
                    taskId: taskId,
                    reason: "manual_relay",
                    skipFlushPrompt: skipFlushPrompt,
                    targetRuntime: targetRuntime
                )
                runtimeKindByTask[taskId] = newSeg.runtimeKind
                reloadSelectedTaskContext()
                if newSeg.runtimeKind != previousRuntime {
                    showInfoNotice(L10n.t(
                        "已切换至 \(newSeg.runtimeKind.displayName) 并开启第 \(newSeg.segmentIndex) 段",
                        "Switched to \(newSeg.runtimeKind.displayName) on segment #\(newSeg.segmentIndex)"
                    ))
                    if selectedTaskId == taskId {
                        loadPiCapabilities(for: taskId, force: true)
                    }
                    return
                }
            } catch {
                self.errorBanner = error.localizedDescription
            }
            if selectedTaskId == taskId { await refreshLiveModelLabel(for: taskId) }
        }
    }

    public func triggerExternalAgentRelay(taskId: String) {
        guard !(streamStatusByTask[taskId]?.isBusy ?? false),
              !isTemporarySession(taskId),
              switchingModelTasks.insert(taskId).inserted
        else { return }
        let currentStatus = streamStatusByTask[taskId] ?? .stopped
        Task {
            defer { switchingModelTasks.remove(taskId) }
            do {
                var didFlushSummary = false
                if currentStatus == .idle {
                    _ = try await runtime.performFlushThenRelay(taskId: taskId, reason: "external_relay")
                    reloadSelectedTaskContext()
                    didFlushSummary = true
                }
                let brief = try env.briefBuilder.build(taskId: taskId)
                let lang: ExternalHandoffPromptBuilder.Language = L10n.isChinese ? .zhHans : .en
                let prompt = ExternalHandoffPromptBuilder.render(brief: brief, language: lang)
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(prompt, forType: .string)
                if didFlushSummary {
                    showInfoNotice(L10n.t(
                        "已完成总结落盘并复制外部接力提示词，可直接粘贴给 agy / Codex 继续",
                        "Flushed summary and copied external handoff prompt to clipboard"
                    ))
                } else {
                    showInfoNotice(L10n.t(
                        "当前 Pi 未运行，已基于最新落盘状态复制外部接力提示词",
                        "Pi is stopped — copied external handoff prompt from latest saved state"
                    ))
                }
            } catch {
                self.errorBanner = error.localizedDescription
            }
            if selectedTaskId == taskId { await refreshLiveModelLabel(for: taskId) }
        }
    }

    public func copyExternalHandoffPrompt(taskId: String) {
        guard !isTemporarySession(taskId) else { return }
        do {
            let brief = try env.briefBuilder.build(taskId: taskId)
            let lang: ExternalHandoffPromptBuilder.Language = L10n.isChinese ? .zhHans : .en
            let prompt = ExternalHandoffPromptBuilder.render(brief: brief, language: lang)
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(prompt, forType: .string)
            showInfoNotice(L10n.t(
                "已基于当前任务状态复制外部接力提示词",
                "Copied external handoff prompt from current task state"
            ))
        } catch {
            self.errorBanner = error.localizedDescription
        }
    }

    /// Explicitly starts a visible, human-reviewed knowledge distillation flow inside
    /// the current task stream (propose first -> user reviews -> write to repo).
    public func triggerRepoDistillation(taskId: String) {
        guard !switchingModelTasks.contains(taskId), !isTemporarySession(taskId) else { return }
        do {
            let brief = try env.briefBuilder.build(taskId: taskId)
            let lang: ExternalHandoffPromptBuilder.Language = L10n.isChinese ? .zhHans : .en
            let prompt = ExternalHandoffPromptBuilder.renderRepoDistillationPrompt(brief: brief, language: lang)
            sendPrompt(taskId: taskId, message: prompt)
        } catch {
            self.errorBanner = error.localizedDescription
        }
    }

    public func setThinkingLevel(_ level: ThinkingLevel, for taskId: String) {
        selectedThinkingLevel = level
        Task {
            do {
                let sess = try await runtime.session(for: taskId)
                let res = try await sess.setThinkingLevel(level)
                if !res.success {
                    self.errorBanner = res.error ?? L10n.t("切换思考强度失败", "Failed to change thinking level")
                }
            } catch {
                self.errorBanner = error.localizedDescription
            }
        }
    }

    public func respondToUIRequest(taskId: String, response: ExtensionUIResponse) {
        if let pendingSubtask = pendingSubtaskStartsByRequestId.removeValue(forKey: response.id) {
            pendingUIRequestsByTask[taskId]?.removeAll { $0.id == response.id }
            if pendingUIRequestsByTask[taskId]?.isEmpty == true && taskAttentionByTask[taskId] == .needsInput {
                taskAttentionByTask[taskId] = .none
            }
            if response.confirmed == true && response.cancelled != true {
                _ = try? env.tasks.updateTask(pendingSubtask.subtaskId, status: .active)
                reloadAll()
                sendPrompt(taskId: pendingSubtask.subtaskId, message: pendingSubtask.kickoffPrompt)
            }
            return
        }
        Task {
            do {
                if let sess = await runtime.existingSession(for: taskId) {
                    try await sess.respondToUIRequest(response)
                }
            } catch {
                self.errorBanner = error.localizedDescription
            }
        }
    }

    public func feedUnreadInboxToStream(taskId: String) {
        guard let unread = activeBrief?.unreadInbox, !unread.isEmpty else { return }
        let lines = unread.map { "- #\($0.id) [\($0.level.rawValue)/\($0.kind.rawValue)] \($0.summary)" }.joined(separator: "\n")
        let ackHint = unread.count > 1
            ? "Please process these \(unread.count) unread inbox items and acknowledge them in a single batch call via pitask_inbox(action: \"ack\", ids: [...]) or pitask_inbox(action: \"ack\", all: true) when handled:"
            : "Please process this unread inbox item and call pitask_inbox(action: \"ack\", id: ...) when handled:"
        sendPrompt(taskId: taskId, message: "\(ackHint)\n\(lines)")
    }

    // MARK: - Ephemeral Secrets

    public func saveSecretSlot(id: String, values: [String: String]?, fileContent: String?, ttlSeconds: Int?) {
        do {
            let wasPending = allSecretSlots.first(where: { $0.id == id })?.status == .pending
            let saved = try env.secrets.saveHumanInput(id: id, values: values, fileContent: fileContent, ttlSeconds: ttlSeconds)
            dismissedSecretSlotIds.remove(id)
            reloadAll()

            if let tid = saved.taskId, !tid.isEmpty {
                let stillPending = allSecretSlots.contains { $0.taskId == tid && $0.status == .pending }
                if !stillPending && taskAttentionByTask[tid] == .secretRequested {
                    taskAttentionByTask.removeValue(forKey: tid)
                }

                // Auto-notify the requesting session when a pending slot becomes ready and the session is idle
                // (if the session is already running, e.g. blocked in wait_for_fill, do not interrupt it).
                if wasPending {
                    let status = streamStatusByTask[tid] ?? .stopped
                    if status != .running && status != .relaying && status != .waitingInput {
                        let keyList = saved.values.keys.sorted()
                        let keySummary = keyList.isEmpty ? "" : " (keys: \(keyList.joined(separator: ", ")))"
                        let notice = "[PiTask Secret Ready] Ephemeral secret slot \"\(saved.title)\" (id: \(saved.id)\(keySummary)) has been filled by the user and is now active. Continue the previous step using pitask_secret_exec(slot_id: \"\(saved.id)\", ...)."
                        sendPrompt(taskId: tid, message: notice)
                    }
                }
            }
        } catch {
            errorBanner = error.localizedDescription
        }
    }

    public func extendSecretSlot(id: String, addSeconds: Int) {
        do {
            _ = try env.secrets.extendTTL(id: id, addSeconds: addSeconds)
            reloadAll()
        } catch {
            errorBanner = error.localizedDescription
        }
    }

    public func deleteSecretSlot(id: String) {
        do {
            let tid = allSecretSlots.first(where: { $0.id == id })?.taskId
            _ = try env.secrets.delete(id: id)
            reloadAll()
            if let tid, !tid.isEmpty, taskAttentionByTask[tid] == .secretRequested {
                let stillPending = allSecretSlots.contains { $0.taskId == tid && $0.status == .pending }
                if !stillPending {
                    taskAttentionByTask.removeValue(forKey: tid)
                }
            }
        } catch {
            errorBanner = error.localizedDescription
        }
    }

    public func burnAllSecretSlots() {
        _ = env.secrets.deleteAll()
        for (tid, state) in taskAttentionByTask where state == .secretRequested {
            taskAttentionByTask.removeValue(forKey: tid)
        }
        reloadAll()
    }

    // MARK: - Managed Remote Replies

    func setRemoteReplyEnabled(_ enabled: Bool) {
        UserDefaults.standard.set(enabled, forKey: Self.remoteReplyEnabledKey)
        remoteReplyBridge.setEnabled(enabled)
    }

    func setRemoteApprovalsEnabled(_ enabled: Bool) {
        UserDefaults.standard.set(enabled, forKey: Self.remoteApprovalsEnabledKey)
        remoteReplyBridge.setApprovalsEnabled(enabled)
    }

    private func handleRemoteReply(_ action: RemoteReplyAction) -> RemoteReplyResult {
        func isActive(_ taskId: String) -> Bool {
            (try? env.tasks.getTask(taskId))?.status == .active
        }

        switch action {
        case let .send(taskId, message, mode):
            guard isActive(taskId) else { return .unavailable }
            let status = streamStatusByTask[taskId] ?? .stopped
            switch (mode, status) {
            case (_, .waitingInput), (_, .relaying): return .unavailable
            case (.auto, .running), (.steer, .running):
                if runtimeKind(for: taskId).supportsMidTurnSteer {
                    sendSteer(taskId: taskId, message: message)
                } else {
                    sendFollowUp(taskId: taskId, message: message)
                }
            case (.followUp, .running): sendFollowUp(taskId: taskId, message: message)
            case (.auto, _), (.prompt, .idle), (.prompt, .stopped), (.prompt, .error):
                sendPrompt(taskId: taskId, message: message)
            default: return .unavailable
            }
        case let .abort(taskId):
            guard isActive(taskId), let status = streamStatusByTask[taskId],
                  status == .running || status == .waitingInput else { return .unavailable }
            abortStream(taskId: taskId)
        case let .respond(taskId, requestId, approved):
            guard isActive(taskId), streamStatusByTask[taskId] == .waitingInput else { return .unavailable }
            guard RemoteReplyAction.permitsConfirmation(
                approvalsEnabled: remoteReplyBridge.approvalsEnabled,
                requestId: requestId,
                pending: pendingUIRequestsByTask[taskId] ?? []
            ) else { return .forbidden }
            respondToUIRequest(taskId: taskId, response: .init(id: requestId, confirmed: approved))
        }
        return .accepted
    }

    // MARK: - Runtime & IPC Listeners

    private func startIPCServer() {
        let server = UnixSocketIPCServer(socketURL: env.paths.socketFile) { [weak self] frame in
            guard !RemoteReplyAction.isRemoteEvent(frame.event) else { return }
            Task { @MainActor [weak self] in
                guard let self else { return }
                if frame.event == "session_references", let id = frame.taskId {
                    let previous = self.referencedProjectIds
                    self.reloadAll()
                    if self.selectedTaskId == id { self.rememberProjects(self.referencedProjectIds.filter { !previous.contains($0) }) }
                    return
                }
                if frame.event == "session_promote_requested", let id = frame.taskId, (try? self.env.sessions.contains(id)) == true {
                    self.pendingSessionPromotions.insert(id)
                    self.reloadAll()
                    self.presentPendingPromotion()
                    return
                }
                if frame.event == "secret_requested", let slotId = frame.slotId {
                    self.dismissedSecretSlotIds.remove(slotId)
                    if let tid = frame.taskId, !tid.isEmpty {
                        self.taskAttentionByTask[tid] = .secretRequested
                        let title = self.taskTitle(for: tid)
                        self.postSystemNotification(
                            identifier: "secret-\(slotId)",
                            title: L10n.t("PiTask · 需要填写临时凭据", "PiTask · Secret Input Required"),
                            body: L10n.t(
                                "「\(title)」正在等待你填写临时凭据槽（\(slotId)）",
                                "\"\(title)\" is waiting for ephemeral secret slot (\(slotId))"
                            ),
                            taskId: tid
                        )
                        self.dispatchWorkspaceHook(event: "secret.requested", taskId: tid, payload: [
                            "slot_id": .string(slotId),
                            "task_title": .string(title),
                        ])
                    }
                }
                if frame.event == "secret_updated", let tid = frame.taskId, self.taskAttentionByTask[tid] == .secretRequested {
                    self.taskAttentionByTask.removeValue(forKey: tid)
                }
                if frame.event == "subscription_emitted", let subId = frame.slotId {
                    if let sub = try? self.env.subscriptions.get(id: subId) {
                        let deliveries = (try? self.env.subscriptions.listDeliveries(subscriptionId: subId, limit: 10)) ?? []
                        let targetDelivery = frame.value.flatMap(Int64.init).flatMap { did in
                            deliveries.first(where: { $0.id == did })
                        } ?? deliveries.first
                        if let delivery = targetDelivery {
                            let emitResult = SubscriptionEmitResult(
                                subscription: sub,
                                delivery: delivery,
                                channelClosed: sub.status != .active
                            )
                            Task {
                                _ = await self.wakeCoordinator.handleSubscriptionDelivery(emitResult)
                            }
                        }
                    }
                }
                if frame.event == "mcp_tool_completed",
                   let tid = frame.taskId, !tid.isEmpty,
                   let toolName = frame.toolName, !toolName.isEmpty
                {
                    let callId = frame.requestId ?? "mcp-\(UUID().uuidString.prefix(8))"
                    let isErr = frame.isError ?? false
                    let resultJson = frame.resultJson ?? ""
                    Task {
                        await self.runtime.ingestSidebandMCPToolResult(
                            taskId: tid,
                            callId: callId,
                            toolName: toolName,
                            isError: isErr,
                            resultJson: resultJson
                        )
                    }
                    self.reloadAll()
                    return
                }
                if frame.event == "inbox_received", let tid = frame.taskId {
                    self.hooks.dispatch(event: "inbox.received", taskId: tid)
                    if let latest = (try? self.env.tasks.listInbox(taskId: tid, state: .unread))?.first(where: {
                        frame.requestId == nil || frame.requestId == String($0.id)
                    }) {
                        let sendResult = InboxSendResult(message: latest, deduplicated: false)
                        Task {
                            _ = try? await self.wakeCoordinator.handleInboxArrival(sendResult)
                        }
                    }
                }
                self.reloadAll()
                self.presentPendingPromotion()
            }
        }
        try? server.start()
        self.ipcServer = server
    }

    private func startRuntimeEventListener() {
        runtimeEventTask = Task { [weak self] in
            guard let self else { return }
            let stream = await self.runtime.subscribe()
            for await event in stream {
                await MainActor.run {
                    self.handleRuntimeEvent(event)
                }
            }
        }
    }

    private func handleRuntimeEvent(_ event: PiRuntimeEvent) {
        switch event {
        case let .statusChanged(taskId, status):
            streamStatusByTask[taskId] = status
            if status == .running { markReviewed(taskId) }
            if status == .stopped { timelineByTask.clearEchoes(taskId) }
            recordStreamDiag("status_changed", taskId: taskId, fields: [
                "status": .string(String(describing: status)),
                "timeline_count": .number(Double(timelineByTask[taskId]?.count ?? 0)),
                "is_selected": .bool(selectedTaskId == taskId),
            ])

        case let .deltaBatch(taskId, batch):
            if !batch.textDelta.isEmpty {
                streamingTextByTask[taskId, default: ""] += batch.textDelta
            }
            if !batch.thinkingDelta.isEmpty {
                streamingThinkingByTask[taskId, default: ""] += batch.thinkingDelta
            }

        case let .compactionChanged(taskId, active):
            isCompactingByTask[taskId] = active

        case let .retrying(taskId, attempt, maximum):
            retryProgressByTask[taskId] = "\(attempt)/\(maximum)"

        case let .followUpQueueChanged(taskId, items):
            queuedFollowUpsByTask[taskId] = items

        case let .messageCompleted(taskId, role, text, thinking, images, usage):
            guard role == "user" || role == "assistant" || role == "error" else { return }
            if role == "user", text.hasPrefix("[PiTask Task Dispatch]"), taskCollabBaselineByTask[taskId] == nil {
                taskCollabBaselineByTask[taskId] = TaskCollabWakeBaseline.capture(db: env.db, taskId: taskId)
            }
            let prevStreamingLen = streamingTextByTask[taskId]?.count ?? 0
            let prevCount = timelineByTask[taskId]?.count ?? 0
            if role == "assistant" {
                streamingTextByTask[taskId] = ""
                streamingThinkingByTask[taskId] = ""
            }
            if let usage {
                usageByTask[taskId] = usage
            }
            let echoConsumed = (role == "user")
                && timelineByTask.consumeEcho(taskId, text: Self.stripPiImageDimensionNotes(text))
            if echoConsumed {
                recordStreamDiag("message_completed", taskId: taskId, fields: [
                    "role": .string(role),
                    "text_len": .number(Double(text.count)),
                    "thinking_len": .number(Double(thinking.count)),
                    "image_count": .number(Double(images.count)),
                    "prev_streaming_len": .number(Double(prevStreamingLen)),
                    "prev_count": .number(Double(prevCount)),
                    "new_count": .number(Double(timelineByTask[taskId]?.count ?? 0)),
                    "echo_consumed": .bool(true),
                    "is_selected": .bool(selectedTaskId == taskId),
                ])
                return
            }
            if !text.isEmpty || !thinking.isEmpty || !images.isEmpty {
                timelineByTask.append(to: taskId, .message(id: "msg-\(UUID().uuidString)", segmentIndex: streamSegmentIndex(for: taskId),
                    role: role, text: text, thinking: thinking, images: images, timestamp: ISO8601Clock.nowString()))
            }
            recordStreamDiag("message_completed", taskId: taskId, fields: [
                "role": .string(role),
                "text_len": .number(Double(text.count)),
                "thinking_len": .number(Double(thinking.count)),
                "image_count": .number(Double(images.count)),
                "prev_streaming_len": .number(Double(prevStreamingLen)),
                "prev_count": .number(Double(prevCount)),
                "new_count": .number(Double(timelineByTask[taskId]?.count ?? 0)),
                "echo_consumed": .bool(false),
                "is_selected": .bool(selectedTaskId == taskId),
            ])

        case let .toolStarted(taskId, callId, toolName, isPiTaskTool):
            let segIdx = streamSegmentIndex(for: taskId)
            timelineByTask.updateTool(
                .toolActivity(
                    id: "seg\(segIdx)-tool-\(callId)",
                    segmentIndex: segIdx,
                    toolName: toolName,
                    summary: "Running…",
                    isPiTaskTool: isPiTaskTool,
                    isError: false,
                    images: [],
                    timestamp: ISO8601Clock.nowString()
                ),
                in: taskId
            )

        case let .toolCompleted(taskId, callId, toolName, isPiTaskTool, isError, resultText, images):
            let segIdx = streamSegmentIndex(for: taskId)
            let entryId = "seg\(segIdx)-tool-\(callId)"
            let entry = StreamTimelineEntry.toolActivity(
                id: entryId,
                segmentIndex: segIdx,
                toolName: toolName,
                summary: String(resultText.prefix(24_000)),
                isPiTaskTool: isPiTaskTool,
                isError: isError,
                images: images,
                timestamp: ISO8601Clock.nowString()
            )
            timelineByTask.updateTool(entry, in: taskId)
            if isPiTaskTool {
                reloadAll()
                if toolName == "pitask_subtask_spawn", !isError {
                    handleAutoStartSubtaskIfApproved(parentTaskId: taskId, resultText: resultText)
                }
            }

        case let .uiRequest(taskId, req):
            if req.isBlocking {
                pendingUIRequestsByTask[taskId, default: []].append(req)
                taskAttentionByTask[taskId] = .needsInput
                let taskName = taskTitle(for: taskId)
                let summary = [req.title, req.message].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · ")
                postSystemNotification(
                    identifier: "ui-\(req.id)",
                    title: L10n.t("PiTask · 等待人工确认", "PiTask · Confirmation Required"),
                    body: summary.isEmpty
                        ? L10n.t("「\(taskName)」正在等待你确认操作", "\"\(taskName)\" is waiting for your confirmation")
                        : L10n.t("「\(taskName)」\(summary)", "\"\(taskName)\" \(summary)"),
                    taskId: taskId
                )
                dispatchWorkspaceHook(event: "pi.waiting_input", taskId: taskId, payload: [
                    "request_id": .string(req.id),
                    "method": .string(req.method),
                    "task_title": .string(taskName),
                    "title": .string(req.title ?? ""),
                    "message": .string(req.message ?? ""),
                ])
            } else if req.method == "notify" {
                let text = (req.message ?? req.title ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                if !text.isEmpty {
                    let segIdx = streamSegmentIndex(for: taskId)
                    timelineByTask.append(to: taskId, .message(
                        id: "notify-\(req.id)",
                        segmentIndex: segIdx,
                        role: "notice",
                        text: text,
                        thinking: req.notifyType ?? "info",
                        images: [],
                        timestamp: ISO8601Clock.nowString()
                    ))
                }
            }

        case let .uiRequestResolved(taskId, reqId):
            pendingUIRequestsByTask[taskId]?.removeAll { $0.id == reqId }
            if (pendingUIRequestsByTask[taskId]?.isEmpty ?? true), taskAttentionByTask[taskId] == .needsInput {
                taskAttentionByTask.removeValue(forKey: taskId)
            }

        case let .relayCompleted(taskId, newSegment):
            runtimeKindByTask[taskId] = newSegment.runtimeKind
            let refreshedBrief = loadTaskBrief(taskId: taskId)
            timelineByTask.append(to: taskId,
                .relayDivider(
                    id: "relay-\(taskId)-\(newSegment.segmentIndex)",
                    segmentIndex: newSegment.segmentIndex,
                    relayReason: newSegment.relayReason,
                    handoffNote: refreshedBrief?.lastHandoffNote ?? "",
                    handoff: refreshedBrief?.lastHandoff,
                    handoffSource: refreshedBrief?.lastHandoffSource ?? "",
                    injectedContextPreview: "",
                    sealedAt: newSegment.createdAt
                )
            )
            hooks.dispatch(event: "pi.relay_completed", taskId: taskId, payload: [
                "segment_index": .number(Double(newSegment.segmentIndex)),
            ])
            reloadSelectedTaskContext()

        case let .turnEnded(taskId, projectId):
            turnEndedCounter += 1
            recordStreamDiag("turn_ended", taskId: taskId, fields: [
                "timeline_count": .number(Double(timelineByTask[taskId]?.count ?? 0)),
                "streaming_len": .number(Double(streamingTextByTask[taskId]?.count ?? 0)),
                "is_selected": .bool(selectedTaskId == taskId),
            ])
            dispatchWorkspaceHook(event: "pi.turn_ended", projectId: projectId, taskId: taskId)
            reloadAll()
            refreshPromptInspectState(for: taskId)
            refreshSessionStats(for: taskId)

        case let .agentEnded(taskId, projectId, finalText, failure):
            recordStreamDiag("agent_ended", taskId: taskId, fields: [
                "timeline_count": .number(Double(timelineByTask[taskId]?.count ?? 0)),
                "streaming_len": .number(Double(streamingTextByTask[taskId]?.count ?? 0)),
                "has_failure": .bool(failure != nil),
                "is_selected": .bool(selectedTaskId == taskId),
            ])
            timelineByTask.clearEchoes(taskId)
            retryProgressByTask[taskId] = nil
            if isTemporarySession(taskId) {
                touchTemporarySession(taskId, message: nil)
                presentPendingPromotion()
            }
            let collabBaseline = taskCollabBaselineByTask.removeValue(forKey: taskId)
            let cleanedFinal = finalText.trimmingCharacters(in: .whitespacesAndNewlines)
            if let failure {
                markInvocationFailed(taskId, failure)
            } else if !cleanedFinal.isEmpty {
                notifyReply(
                    taskId: taskId,
                    projectId: projectId,
                    lastExcerpt: String(cleanedFinal.prefix(600)),
                    collabBaseline: collabBaseline
                )
            }
            reloadAll()
            refreshPromptInspectState(for: taskId)
            let pendingBaseline = wakeCostBaselineByTask.removeValue(forKey: taskId)
            if let pendingBaseline {
                Task { [weak self] in
                    guard let self else { return }
                    if let sess = await self.runtime.existingSession(for: taskId),
                       let stats = try? await sess.getSessionStats()
                    {
                        let delta = max(0, stats.cost - pendingBaseline)
                        if delta > 0 {
                            await self.wakeCoordinator.recordWakeCost(taskId: taskId, deltaUsd: delta)
                        }
                    }
                    self.refreshSessionStats(for: taskId)
                }
            } else {
                refreshSessionStats(for: taskId)
            }
            if runtimeKind(for: taskId) == .pi {
                if failure != nil {
                    piQueuedFollowUpsByTask.removeValue(forKey: taskId)
                    queuedFollowUpsByTask[taskId] = []
                } else if var pending = piQueuedFollowUpsByTask[taskId], !pending.isEmpty {
                    let next = pending.removeFirst()
                    piQueuedFollowUpsByTask[taskId] = pending.isEmpty ? nil : pending
                    queuedFollowUpsByTask[taskId] = pending
                    sendPrompt(taskId: taskId, message: next.message, images: next.images)
                }
            }

        case let .wakeDispatched(taskId, _, _, sourceKind, collabBaseline):
            let currentCost = sessionStatsByTask[taskId]?.cost ?? 0
            wakeCostBaselineByTask[taskId] = currentCost
            if sourceKind == "task_collab" {
                let incoming = collabBaseline ?? TaskCollabWakeBaseline.capture(db: env.db, taskId: taskId)
                if let existing = taskCollabBaselineByTask[taskId] {
                    taskCollabBaselineByTask[taskId] = existing.mergedEarlier(with: incoming)
                } else {
                    taskCollabBaselineByTask[taskId] = incoming
                }
            }

        case let .processExited(taskId, exitCode):
            taskCollabBaselineByTask.removeValue(forKey: taskId)
            isCompactingByTask[taskId] = false
            timelineByTask.clearEchoes(taskId)
            retryProgressByTask[taskId] = nil
            handleProcessExit(taskId: taskId, exitCode: exitCode)
        case .wakeCircuitBreakerTripped, .stderrLine:
            break
        }
    }

    private func notifyReply(
        taskId: String,
        projectId: String,
        lastExcerpt: String,
        collabBaseline: TaskCollabWakeBaseline? = nil
    ) {
            let taskName = taskTitle(for: taskId)
            let hasPendingBlock = !(pendingUIRequestsByTask[taskId]?.isEmpty ?? true)
                || taskAttentionByTask[taskId] == .secretRequested
            let hasActiveSubscriptions = !activeSubscriptions(for: taskId).isEmpty
            let suppressBackgroundCollabReview = collabBaseline?.shouldSuppressCompletionReview(
                db: env.db,
                taskId: taskId,
                hasPendingBlock: hasPendingBlock,
                hasActiveSubscriptions: hasActiveSubscriptions
            ) ?? false
            if !hasPendingBlock && !hasActiveSubscriptions && !suppressBackgroundCollabReview {
                setNeedsReview(taskId, true)
                if !isViewingLatest(taskId) {
                    let notifExcerpt = lastExcerpt.isEmpty
                        ? L10n.t("任务已回复，点击查看详情", "Task replied. Click to view details.")
                        : String(lastExcerpt.prefix(120))
                    postSystemNotification(
                        identifier: "agent-\(taskId)-\(Int(Date().timeIntervalSince1970))",
                        title: "PiTask · \(taskName)",
                        body: notifExcerpt,
                        taskId: taskId
                    )
                }
            }
            dispatchWorkspaceHook(event: "pi.agent_ended", projectId: projectId, taskId: taskId, payload: [
                "task_title": .string(taskName),
                "last_assistant_excerpt": .string(lastExcerpt),
            ])
    }

    private func handleProcessExit(taskId: String, exitCode: Int32) {
            if exitCode != 0 {
                taskAttentionByTask[taskId] = .errored
                persistNeedsReview(taskId, true)
                let taskName = taskTitle(for: taskId)
                postSystemNotification(
                    identifier: "exit-\(taskId)-\(Int(Date().timeIntervalSince1970))",
                    title: L10n.t("PiTask · 任务进程异常退出", "PiTask · Runtime Exited Unexpectedly"),
                    body: L10n.t(
                        "「\(taskName)」退出码 \(exitCode)，点击查看详情",
                        "\"\(taskName)\" exited with code \(exitCode). Click for details."
                    ),
                    taskId: taskId
                )
                dispatchWorkspaceHook(event: "pi.process_exited", taskId: taskId, payload: [
                    "task_title": .string(taskName),
                    "exit_code": .number(Double(exitCode)),
                ])
            }
    }

    private func taskTitle(for taskId: String) -> String {
        allTasks.first(where: { $0.id == taskId })?.title ?? temporarySessions.first(where: { $0.id == taskId })?.title ?? taskId
    }

    private func markInvocationFailed(_ taskId: String, _ diagnostic: String) {
        guard taskAttentionByTask[taskId] != .needsInput,
              taskAttentionByTask[taskId] != .secretRequested else { return }
        taskAttentionByTask[taskId] = .errored
        persistNeedsReview(taskId, true)
        if !isViewingLatest(taskId) {
            postSystemNotification(identifier: "model-error-\(taskId)", title: "PiTask · \(taskTitle(for: taskId))", body: diagnostic, taskId: taskId)
        }
    }

    private func setupSystemNotifications() {
        guard Bundle.main.bundleIdentifier != nil else { return }
        let center = UNUserNotificationCenter.current()
        let delegate = PiTaskNotificationDelegate { [weak self] taskId in
            Task { @MainActor [weak self] in
                guard let self else { return }
                NSApp.activate(ignoringOtherApps: true)
                self.selectedTaskId = taskId
            }
        }
        self.notificationDelegate = delegate
        center.delegate = delegate
        center.requestAuthorization(options: [.alert, .sound, .badge]) { _, _ in }
    }

    private func postSystemNotification(identifier: String, title: String, body: String, taskId: String) {
        guard config.systemNotificationsEnabled, Bundle.main.bundleIdentifier != nil else { return }
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        content.sound = .default
        content.userInfo = ["task_id": taskId]
        let req = UNNotificationRequest(identifier: identifier, content: content, trigger: nil)
        UNUserNotificationCenter.current().add(req)
    }

    public func refreshPromptInspectState(for taskId: String) {
        let fm = FileManager.default
        let armPath = env.paths.tmpDir.appendingPathComponent("prompt-inspect-\(taskId).arm").path
        let snapPath = env.paths.tmpDir.appendingPathComponent("prompt-inspect-\(taskId).json").path
        promptInspectArmedByTask[taskId] = fm.fileExists(atPath: armPath)
        promptInspectHasSnapshotByTask[taskId] = fm.fileExists(atPath: snapPath)
    }

    private func cleanupEphemeralPromptInspectFiles() {
        let fm = FileManager.default
        guard let urls = try? fm.contentsOfDirectory(at: env.paths.tmpDir, includingPropertiesForKeys: nil) else { return }
        for url in urls where url.lastPathComponent.hasPrefix("prompt-inspect-") {
            try? fm.removeItem(at: url)
        }
    }

    private static func stripPiImageDimensionNotes(_ raw: String) -> String {
        let lines = raw.components(separatedBy: .newlines).filter { line in
            let t = line.trimmingCharacters(in: .whitespaces)
            return !(t.hasPrefix("[Image: original ") && t.hasSuffix("]"))
        }
        return lines.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func handleAutoStartSubtaskIfApproved(parentTaskId: String, resultText: String) {
        let trimmed = resultText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let data = trimmed.data(using: .utf8),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let taskObj = json["task"] as? [String: Any],
              let subtaskId = taskObj["id"] as? String,
              !subtaskId.isEmpty
        else {
            return
        }
        guard handledSubtaskDispatchIds.insert(subtaskId).inserted else {
            return
        }

        let approved = (json["auto_start_approved"] as? Bool) ?? false
        let requested = (json["auto_start_requested"] as? Bool) ?? false
        let rawPrompt = (json["initial_prompt"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let subtaskTitle = (taskObj["title"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let subtaskGoal = (taskObj["goal"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let kickoffPrompt: String
        if !rawPrompt.isEmpty {
            kickoffPrompt = rawPrompt
        } else {
            kickoffPrompt = L10n.t(
                "请结合系统上下文中的 TaskBrief 开始推进本子任务里程碑，并在完成后通过 pitask_inbox(action: \"send\", ...) 向父任务汇报结果。",
                "Follow the TaskBrief in system context to execute this subtask's milestones, and report results back to the parent task via pitask_inbox(action: \"send\", ...) when done."
            )
        }

        if approved {
            sendPrompt(taskId: subtaskId, message: kickoffPrompt)
            return
        }

        if requested {
            let reqId = "subtask-start-\(subtaskId)"
            let title = L10n.t(
                "启动子任务：\(subtaskTitle.isEmpty ? subtaskId : subtaskTitle) (\(subtaskId))",
                "Start Subtask: \(subtaskTitle.isEmpty ? subtaskId : subtaskTitle) (\(subtaskId))"
            )
            let message = !rawPrompt.isEmpty
                ? rawPrompt
                : (!subtaskGoal.isEmpty ? subtaskGoal : L10n.t("允许 PiTask 在后台自动启动该子任务流？", "Allow PiTask to start this subtask stream in the background?"))
            let uiReq = ExtensionUIRequest(id: reqId, method: "confirm", title: title, message: message, options: nil)
            pendingSubtaskStartsByRequestId[reqId] = (subtaskId: subtaskId, kickoffPrompt: kickoffPrompt)
            pendingUIRequestsByTask[parentTaskId, default: []].append(uiReq)
            taskAttentionByTask[parentTaskId] = .needsInput
        }
    }
}

private final class PiTaskNotificationDelegate: NSObject, UNUserNotificationCenterDelegate, @unchecked Sendable {
    let onSelectTask: @Sendable (String) -> Void

    init(onSelectTask: @escaping @Sendable (String) -> Void) {
        self.onSelectTask = onSelectTask
        super.init()
    }

    func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        willPresent notification: UNNotification,
        withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void
    ) {
        completionHandler([.banner, .sound])
    }

    func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        didReceive response: UNNotificationResponse,
        withCompletionHandler completionHandler: @escaping () -> Void
    ) {
        if let taskId = response.notification.request.content.userInfo["task_id"] as? String, !taskId.isEmpty {
            onSelectTask(taskId)
        }
        completionHandler()
    }
}
