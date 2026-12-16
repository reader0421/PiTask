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
    private(set) var taskDirectory: [TaskRecord] = []
    public var allInboxItems: [InboxMessage] = []
    public var allLogStreams: [LogStreamRecord] = []
    public var allSubscriptions: [TaskSubscriptionRecord] = []
    public var allTodos: [TodoRecord] = []
    public var allLists: [GlobalListSummary] = []
    public var lastRefreshedAt: String?
    public var projectFilter: ProjectFilter = .all
    public var statusFilter: TaskStatusFilter = .activeAndTodo
    public var selectedTaskId: String? {
        didSet {
            if selectedTaskId != oldValue {
                if let newId = selectedTaskId {
                    if isTemporarySession(newId) { touchTemporarySession(newId, message: nil) }
                }
                reloadSelectedTaskContext()
                rememberProjects(referencedProjectIds)
                presentPendingPromotion()
            }
        }
    }

    // Selected Task Detail & Stream State
    public var activeBrief: TaskBrief?
    public var activeTaskCheckpoints: [CheckpointRecord] = []
    public var activeListsRecords: [Int64: [ListRecordItem]] = [:]
    public internal(set) var timelineByTask = StreamTimelineCache()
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
    public var selectedThinkingLevel: ThinkingLevel = .medium
    public var currentModelLabel: String = "pi default"
    public var currentProvider: String = ""
    public var currentModelId: String = ""
    public var currentContextWindow: Int = 0
    public var availableModels: [PiModelInfo] = []
    public var availableCommands: [PiCommandInfo] = []
    public var isLoadingPiCapabilities = false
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
    @ObservationIgnored private var infoNoticeDismissTask: Task<Void, Never>?
    public var errorMessage: String? {
        get { errorBanner }
        set { errorBanner = newValue }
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

    public init() {
        do {
            let environment = try PiTaskEnvironment()
            _ = try environment.initializeWorkspace()
            self.env = environment
        } catch {
            fatalError("Failed to initialize PiTaskEnvironment: \(error)")
        }

        let bridgePath = Bundle.module.path(forResource: "pitask-bridge", ofType: "ts", inDirectory: "Resources/pi-extensions")
            ?? Bundle.main.path(forResource: "pitask-bridge", ofType: "ts", inDirectory: "pi-extensions")

        self.runtime = PiRuntimeManager(env: env, bridgeExtensionPath: bridgePath)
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

        NotificationCenter.default.addObserver(
            forName: NSApplication.willTerminateNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            guard let self else { return }
            MainActor.assumeIsolated {
                self.sessionHotKey.disable()
                self.remoteReplyBridge.setEnabled(false)
                self.subscriptionSweepTask?.cancel()
                self.ipcServer?.stop()
                self.cleanupEphemeralPromptInspectFiles()
            }
            Task {
                await self.scheduler.stopTicker()
                await self.wakeCoordinator.cancelAll()
                await self.runtime.shutdownAll()
            }
        }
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

    // MARK: - Reloading

    public func reloadAll() {
        do {
            var loadedConfig = (try? PiTaskConfig.load(from: env.paths)) ?? PiTaskConfig()
            let hasLegacyOrMissingBuiltIn = loadedConfig.openers.contains { item in
                (item.id == "vscode" && item.command == "code")
                    || (item.id == "cursor" && item.command == "cursor")
                    || (item.id == "zed" && item.command == "zed")
                    || !item.isAvailableOnCurrentMac()
            }
            if hasLegacyOrMissingBuiltIn {
                loadedConfig.reconcileInstalledOpeners()
                try? loadedConfig.save(to: env.paths)
            }
            config = loadedConfig
            projects = try env.projects.list(includeArchived: true)
            temporarySessions = try env.sessions.list()
            let projectIdFilter: String?
            switch projectFilter {
            case .all: projectIdFilter = nil
            case .none: projectIdFilter = ""
            case let .project(pid): projectIdFilter = pid
            }
            let includeArchived = (statusFilter == .archived)
            let fullTree = try env.tasks.buildTree(projectId: projectIdFilter, includeArchived: true)
            allTaskTree = fullTree
            allTasks = try env.tasks.listTasks(projectId: projectIdFilter)
            taskDirectory = try projectIdFilter == nil ? allTasks : env.tasks.listTasks()
            allInboxItems = (try? env.tasks.listAllInbox(limit: 500)) ?? []
            allLogStreams = (try? env.logs.list(includeArchived: true)) ?? []
            allSubscriptions = (try? env.subscriptions.list(limit: 500)) ?? []
            allTodos = (try? env.todos.list()) ?? []
            allLists = (try? env.lists.listAll(includeArchived: true)) ?? []
            syncPersistedNeedsReview()
            let rawTree = includeArchived ? fullTree : try env.tasks.buildTree(projectId: projectIdFilter, includeArchived: false)
            taskTree = filterTree(rawTree, by: statusFilter)
            allSecretSlots = try env.secrets.list()
            lastRefreshedAt = ISO8601Clock.nowString()

            if selectedTaskId == nil, let first = taskTree.first ?? allTaskTree.first {
                selectedTaskId = first.task.id
            } else {
                reloadSelectedTaskContext()
            }
        } catch {
            errorBanner = error.localizedDescription
        }
    }

    public func loadTaskBrief(taskId: String) -> TaskBrief? {
        if activeBrief?.task.id == taskId {
            return activeBrief
        }
        return try? env.workspaceBrief(taskId)
    }

    private func loadTimelineIfNeeded(_ taskId: String) {
        guard timelineByTask[taskId] == nil else { return }
        let store = runtime.segmentStore
        do {
            try timelineByTask.loadIfNeeded(taskId) { try store.loadSplicedTimeline(taskId: taskId) }
        } catch {
            errorBanner = error.localizedDescription
        }
    }

    public func reloadSelectedTaskContext() {
        referencedProjectIds = []
        guard let taskId = selectedTaskId else {
            activeBrief = nil
            activeTaskCheckpoints = []
            activeListsRecords = [:]
            return
        }
        do {
            let brief = try env.workspaceBrief(taskId)
            activeBrief = brief
            let extra = try env.sessions.projectIds(for: taskId)
            referencedProjectIds = (brief.task.projectId.isEmpty ? [] : [brief.task.projectId]) + extra.filter { $0 != brief.task.projectId }
            activeTaskCheckpoints = isTemporarySession(taskId) ? [] : (try? env.tasks.listCheckpoints(taskId: taskId, limit: 500)) ?? brief.recentCheckpoints
            var recordsMap: [Int64: [ListRecordItem]] = [:]
            for list in brief.activeLists {
                recordsMap[list.id] = (try? env.lists.listItems(listId: list.id)) ?? []
            }
            activeListsRecords = recordsMap
            loadTimelineIfNeeded(taskId)
        } catch {
            if activeBrief?.task.id != taskId { activeBrief = nil }
            errorBanner = error.localizedDescription
        }
    }

    private func syncPersistedNeedsReview() {
        for task in allTasks {
            if task.status == .done || task.status == .archived {
                if taskAttentionByTask[task.id] == .completed || taskAttentionByTask[task.id] == .errored {
                    taskAttentionByTask.removeValue(forKey: task.id)
                }
            } else if task.needsReview && taskAttentionByTask[task.id] == nil {
                taskAttentionByTask[task.id] = .completed
            }
        }
        for session in temporarySessions {
            if session.needsReview && taskAttentionByTask[session.id] == nil {
                taskAttentionByTask[session.id] = .completed
            }
        }
    }

    private func filterTree(_ nodes: [TaskTreeNode], by filter: TaskStatusFilter) -> [TaskTreeNode] {
        nodes.compactMap { node in
            let matches: Bool
            switch filter {
            case .activeAndTodo: matches = (node.task.status == .active || node.task.status == .todo)
            case .needsReview:
                matches = (node.task.status == .active || node.task.status == .todo)
                    && (needsReview(for: node.task.id)
                        || taskAttentionByTask[node.task.id] == .needsInput
                        || taskAttentionByTask[node.task.id] == .secretRequested)
            case .done: matches = (node.task.status == .done)
            case .archived: matches = (node.task.status == .archived)
            }
            let filteredKids = filterTree(node.children, by: filter)
            if matches || !filteredKids.isEmpty {
                var copy = node
                copy.children = filteredKids
                return copy
            }
            return nil
        }
    }

    // MARK: - Task & Milestone Actions

    @discardableResult
    public func createTask(
        title: String,
        parentId: String? = nil,
        projectId: String = "",
        status: TaskStatus = .active,
        goal: String = "",
        launch: TaskLaunchOptions = .init()
    ) -> String? {
        do {
            let projSlug = projectId.isEmpty ? nil : (try? env.projects.find(projectId))?.slug
            let task = try env.tasks.createTask(
                title: title,
                parentId: parentId,
                projectId: projectId,
                projectSlug: projSlug,
                status: status,
                goal: goal, launch: launch
            )
            reloadAll()
            selectedTaskId = task.id
            return task.id
        } catch {
            errorBanner = error.localizedDescription
            return nil
        }
    }

    public func updateTaskStatus(taskId: String, status: TaskStatus) {
        do {
            _ = try env.tasks.updateTask(taskId, status: status)
            reloadAll()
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
        do {
            _ = try env.tasks.updateMilestone(taskId: taskId, id: milestoneId, status: status)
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

    // MARK: - Live Log Streams

    @discardableResult
    public func createLogStream(taskId: String, title: String, command: String = "") -> LogStreamRecord? {
        do {
            let rec = try env.logs.create(taskId: taskId, title: title, command: command)
            reloadAll()
            return rec
        } catch {
            errorBanner = error.localizedDescription
            return nil
        }
    }

    public func updateLogStreamStatus(id: String, status: LogStreamStatus) {
        do {
            _ = try env.logs.update(id: id, status: status)
            reloadAll()
        } catch {
            errorBanner = error.localizedDescription
        }
    }

    public func deleteLogStream(id: String) {
        do {
            try env.logs.delete(id: id, removeFile: true)
            reloadAll()
        } catch {
            errorBanner = error.localizedDescription
        }
    }

    public func addCheckpoint(taskId: String, summary: String, level: CheckpointLevel = .ok, pct: Int?) {
        do {
            _ = try env.tasks.addCheckpoint(taskId: taskId, summary: summary, level: level, pct: pct, actor: "user")
            reloadAll()
        } catch {
            errorBanner = error.localizedDescription
        }
    }

    public func addTodo(taskId: String?, title: String, projectId: String? = nil, dueAt: String = "") {
        do {
            let resolvedProjectId = projectId ?? (taskId != nil ? (activeBrief?.task.projectId ?? "") : "")
            _ = try env.todos.add(
                title: title,
                taskId: (taskId?.isEmpty == true) ? nil : taskId,
                projectId: resolvedProjectId,
                dueAt: dueAt,
                actor: "user"
            )
            reloadAll()
        } catch {
            errorBanner = error.localizedDescription
        }
    }

    public func completeTodo(id: String) {
        updateTodoStatus(id: id, status: .done)
    }

    public func updateTodoStatus(id: String, status: TodoStatus) {
        do {
            _ = try env.todos.updateStatus(id: id, status: status)
            reloadAll()
        } catch {
            errorBanner = error.localizedDescription
        }
    }

    public func loadListItems(listId: Int64, includeArchived: Bool = false) -> [ListRecordItem] {
        (try? env.lists.listItems(listId: listId, includeArchived: includeArchived)) ?? []
    }

    public func loadListRevisions(listId: Int64, limit: Int = 150) -> [ListRevisionRecord] {
        (try? env.lists.listRevisions(listId: listId, limit: limit)) ?? []
    }

    @discardableResult
    public func upsertListItem(listId: Int64, recordId: Int64? = nil, data: [String: JSONValue]) -> Bool {
        do {
            _ = try env.lists.upsertItem(listId: listId, recordId: recordId, data: data, actor: "user")
            activeListsRecords[listId] = loadListItems(listId: listId)
            reloadAll()
            return true
        } catch {
            errorBanner = error.localizedDescription
            return false
        }
    }

    @discardableResult
    public func archiveListItem(listId: Int64, recordId: Int64) -> Bool {
        do {
            try env.lists.archiveItem(listId: listId, recordId: recordId, actor: "user")
            activeListsRecords[listId] = loadListItems(listId: listId)
            reloadAll()
            return true
        } catch {
            errorBanner = error.localizedDescription
            return false
        }
    }

    public func listStats(listId: Int64, groupBy: String? = nil) -> ListStats? {
        try? env.lists.stats(listId: listId, groupBy: groupBy)
    }

    public func archiveList(listId: Int64) {
        do {
            _ = try env.lists.archiveList(listId: listId, actor: "user")
            reloadAll()
        } catch {
            errorBanner = error.localizedDescription
        }
    }

    // MARK: - Subscription Channel Actions

    @discardableResult
    public func createSubscription(
        taskId: String,
        title: String,
        mode: SubscriptionMode = .oneshot,
        ttlSeconds: Int = 7200,
        onTimeout: SubscriptionTimeoutBehavior = .notify,
        resumeHint: String = "",
        matchRef: String = "",
        maxDeliveries: Int = 30
    ) -> TaskSubscriptionRecord? {
        do {
            let rec = try env.subscriptions.create(
                taskId: taskId,
                title: title,
                mode: mode,
                ttlSeconds: ttlSeconds,
                onTimeout: onTimeout,
                resumeHint: resumeHint,
                matchRef: matchRef,
                maxDeliveries: maxDeliveries
            )
            reloadAll()
            return rec
        } catch {
            errorBanner = error.localizedDescription
            return nil
        }
    }

    public func emitSubscription(
        id: String,
        summary: String,
        level: CheckpointLevel = .ok,
        payloadJson: String = "",
        closeChannel: Bool = false,
        actor: String = "user"
    ) {
        do {
            let result = try env.subscriptions.emit(
                subscriptionId: id,
                summary: summary,
                level: level,
                payloadJson: payloadJson,
                closeChannel: closeChannel,
                actor: actor
            )
            reloadAll()
            Task {
                _ = await self.wakeCoordinator.handleSubscriptionDelivery(result)
            }
        } catch {
            errorBanner = error.localizedDescription
        }
    }

    public func cancelSubscription(id: String) {
        do {
            _ = try env.subscriptions.cancel(id: id)
            reloadAll()
        } catch {
            errorBanner = error.localizedDescription
        }
    }

    public func loadSubscriptionDeliveries(subscriptionId: String, limit: Int = 50) -> [SubscriptionDeliveryRecord] {
        (try? env.subscriptions.listDeliveries(subscriptionId: subscriptionId, limit: limit)) ?? []
    }

    public func cleanExpiredLogStreams() {
        let reconciled = (try? env.logs.reconcileExitedProcesses()) ?? 0
        let purged = (try? env.logs.purgeExpired(olderThanDays: logRetentionDays)) ?? 0
        if reconciled > 0 || purged > 0 {
            reloadAll()
        }
    }

    public func purgeFinishedLogStreams(taskId: String? = nil) {
        do {
            _ = try env.logs.reconcileExitedProcesses()
            let removed = try env.logs.purgeFinished(taskId: taskId)
            if removed > 0 {
                reloadAll()
            }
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
        timelineByTask.append(to: taskId, .message(id: id, segmentIndex: activeBrief?.activeSegmentIndex ?? 1,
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
        let segIdx = activeBrief?.activeSegmentIndex ?? 1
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
                let diagnostic = PiInvocationFailure.diagnostic(error.localizedDescription)
                timelineByTask.append(to: taskId, .message(id: UUID().uuidString, segmentIndex: segIdx, role: "error", text: diagnostic, thinking: "", images: [], timestamp: ISO8601Clock.nowString()))
                markInvocationFailed(taskId, diagnostic)
            }
        }
    }

    public func refreshLiveModelLabel(for taskId: String) async {
        guard let sess = await runtime.existingSession(for: taskId) else { return }
        if let snap = try? await sess.getStateSnapshot() {
            applySessionSnapshot(snap, for: taskId)
        }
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

    public func refreshSessionStats(for taskId: String) {
        Task {
            guard let sess = try? await runtime.session(for: taskId) else { return }
            if var stats = try? await sess.getSessionStats() {
                let metrics = runtime.segmentStore.activeSegmentRelayMetrics(taskId: taskId)
                stats.compactionCountSinceRelay = metrics.compactionCount
                stats.segmentStartedAt = metrics.startedAt
                stats.taskTotal = runtime.segmentStore.computeTaskCumulativeStats(taskId: taskId)
                self.sessionStatsByTask[taskId] = stats
                if self.selectedTaskId == taskId && stats.contextWindow > 0 {
                    self.currentContextWindow = stats.contextWindow
                }
            }
        }
    }

    public func loadPiCapabilities(for taskId: String, force: Bool = false) {
        if isLoadingPiCapabilities { return }
        if !force && !availableModels.isEmpty {
            Task { await refreshLiveModelLabel(for: taskId) }
            refreshSessionStats(for: taskId)
            return
        }
        isLoadingPiCapabilities = true
        Task {
            defer { self.isLoadingPiCapabilities = false }
            do {
                let sess = try await runtime.session(for: taskId)
                async let stateSnap = sess.getStateSnapshot()
                async let models = sess.getAvailableModels()
                async let commands = sess.getCommands()
                async let stats = sess.getSessionStats()

                let snap = try await stateSnap
                let fetchedModels = try await models
                let fetchedCommands = try await commands

                guard self.selectedTaskId == taskId else { return }
                self.applySessionSnapshot(snap, for: taskId)
                if !fetchedModels.isEmpty {
                    self.availableModels = fetchedModels
                }
                self.availableCommands = fetchedCommands

                if var fetchedStats = try? await stats {
                    let metrics = runtime.segmentStore.activeSegmentRelayMetrics(taskId: taskId)
                    fetchedStats.compactionCountSinceRelay = metrics.compactionCount
                    fetchedStats.segmentStartedAt = metrics.startedAt
                    self.sessionStatsByTask[taskId] = fetchedStats
                }
            } catch {
                self.errorBanner = error.localizedDescription
            }
        }
    }

    private(set) var switchingModelTasks: Set<String> = []

    public func selectModel(_ model: PiModelInfo, for taskId: String) {
        guard streamStatusByTask[taskId] != .relaying, switchingModelTasks.insert(taskId).inserted else { return }
        Task {
            defer { switchingModelTasks.remove(taskId) }
            do {
                let sess = try await runtime.session(for: taskId)
                let res = try await sess.setModel(provider: model.provider, modelId: model.modelId)
                if !res.success {
                    self.errorBanner = res.error ?? "切换模型失败"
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

    public func compactSession(for taskId: String) {
        guard !(isCompactingByTask[taskId] ?? false) else { return }
        isCompactingByTask[taskId] = true
        Task {
            defer { self.isCompactingByTask[taskId] = false }
            do {
                let sess = try await runtime.session(for: taskId)
                let res = try await sess.compact()
                if !res.success {
                    self.errorBanner = res.error ?? "压缩上下文失败"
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
        let echo = appendSubmission(taskId, trimmed, images)
        Task {
            do {
                _ = try await runtime.followUp(taskId: taskId, message: trimmed, images: images)
            } catch {
                timelineByTask.cancelEcho(taskId, id: echo)
                self.errorBanner = error.localizedDescription
            }
        }
    }

    public func abortStream(taskId: String) {
        Task {
            if let sess = await runtime.existingSession(for: taskId) {
                _ = try? await sess.abort()
            }
        }
    }

    public func triggerStructuredRelay(taskId: String) {
        guard !switchingModelTasks.contains(taskId) else { return }
        Task {
            do {
                _ = try await runtime.performFlushThenRelay(taskId: taskId, reason: "manual_relay")
                reloadSelectedTaskContext()
            } catch {
                self.errorBanner = error.localizedDescription
            }
            if selectedTaskId == taskId { await refreshLiveModelLabel(for: taskId) }
        }
    }

    public func triggerExternalAgentRelay(taskId: String) {
        guard !switchingModelTasks.contains(taskId), !isTemporarySession(taskId) else { return }
        let currentStatus = streamStatusByTask[taskId] ?? .stopped
        Task {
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

    public func setThinkingLevel(_ level: ThinkingLevel, for taskId: String) {
        selectedThinkingLevel = level
        Task {
            do {
                let sess = try await runtime.session(for: taskId)
                let res = try await sess.setThinkingLevel(level)
                if !res.success {
                    self.errorBanner = res.error ?? "切换思考强度失败"
                }
            } catch {
                self.errorBanner = error.localizedDescription
            }
        }
    }

    public func respondToUIRequest(taskId: String, response: ExtensionUIResponse) {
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
            ? "Please process these \(unread.count) unread inbox items and acknowledge them in a single batch call via pitask_inbox_ack(ids: [...]) or pitask_inbox_ack(all: true) when handled:"
            : "Please process this unread inbox item and call pitask_inbox_ack when handled:"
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

    // MARK: - Code Workspace (Multi-Repo Scan, Openers & Repo Management)

    public var abnormalRepoCount: Int {
        repoScanItems.filter { $0.status.isAbnormal }.count
    }

    public func findProjectAndRepo(byRepoID repoID: String) -> (project: ProjectDefinition, repo: RepositoryDefinition)? {
        for proj in projects {
            if let repo = proj.repositories.first(where: { $0.id == repoID }) {
                return (proj, repo)
            }
        }
        return nil
    }

    public func scanAllRepositories(fetchRemote: Bool = false) async {
        guard !isScanningRepos else { return }
        isScanningRepos = true
        defer { isScanningRepos = false }

        let pairs: [(ProjectDefinition, RepositoryDefinition)] = projects.flatMap { p in
            p.repositories.map { (p, $0) }
        }
        let gitService = self.git
        let results: [RepoScanItem] = await withTaskGroup(of: RepoScanItem?.self) { group in
            for (proj, repo) in pairs {
                group.addTask {
                    if fetchRemote {
                        _ = try? await gitService.fetch(repoPath: repo.path)
                    }
                    guard let status = try? await gitService.status(repoPath: repo.path) else {
                        return nil
                    }
                    return RepoScanItem(
                        projectId: proj.id,
                        projectSlug: proj.slug,
                        projectName: proj.name,
                        repositoryId: repo.id,
                        repositorySlug: repo.slug,
                        repositoryName: repo.name,
                        path: repo.path,
                        status: status
                    )
                }
            }
            var items: [RepoScanItem] = []
            for await item in group {
                if let item { items.append(item) }
            }
            return items
        }
        repoScanItems = results.sorted { ($0.projectSlug, $0.repositorySlug) < ($1.projectSlug, $1.repositorySlug) }
    }

    public func gitService() -> GitService {
        git
    }

    public func updateRepositoryScanStatus(project: ProjectDefinition, repository: RepositoryDefinition, status: GitStatusReport) {
        updateRepositoryScanStatus(repoID: repository.id, status: status)
    }

    public func updateRepositoryScanStatus(repoID: String, status: GitStatusReport) {
        if let idx = repoScanItems.firstIndex(where: { $0.repositoryId == repoID }) {
            repoScanItems[idx].status = status
        } else if let found = findProjectAndRepo(byRepoID: repoID) {
            repoScanItems.append(RepoScanItem(
                projectId: found.project.id,
                projectSlug: found.project.slug,
                projectName: found.project.name,
                repositoryId: found.repo.id,
                repositorySlug: found.repo.slug,
                repositoryName: found.repo.name,
                path: found.repo.path,
                status: status
            ))
        }
    }

    public func recordRepoWindowUsage(repo: RepositoryDefinition, project: ProjectDefinition) {
        let nowStr = ISO8601Clock.nowString()
        _ = try? env.db.execute(
            """
            INSERT INTO repo_usage (repo_id, project_id, last_opened_at, open_count_24h)
            VALUES (?, ?, ?, 1)
            ON CONFLICT(repo_id) DO UPDATE SET
                last_opened_at = excluded.last_opened_at,
                open_count_24h = repo_usage.open_count_24h + 1;
            """,
            bindings: [.text(repo.id), .text(project.id), .text(nowStr)]
        )
    }

    public func copyToClipboard(_ text: String, label: String? = nil) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }

    public func openRepository(_ repo: RepositoryDefinition, project: ProjectDefinition, openerId: String? = nil) {
        let chosenID = (openerId?.trimmingCharacters(in: .whitespacesAndNewlines)).flatMap { $0.isEmpty ? nil : $0 }
            ?? repo.defaultOpenerId
            ?? config.defaultOpenerId
        guard let opener = config.openers.first(where: { $0.id == chosenID }) ?? config.openers.first else {
            errorBanner = "未找到可用的外部编辑器 Opener"
            return
        }
        guard opener.isAvailableOnCurrentMac() else {
            errorBanner = "本机未安装「\(opener.name)」，请在 Opener 设置中重新探测或更换默认编辑器。"
            return
        }
        guard let bin = ShellEnvironmentResolver.shared.resolveExecutable(opener.command) else {
            errorBanner = "找不到外部命令：\(opener.command)"
            return
        }
        let args = opener.args.map {
            $0.replacingOccurrences(of: "{{path}}", with: repo.path)
                .replacingOccurrences(of: "{path}", with: repo.path)
        }
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: bin)
        proc.arguments = args
        proc.environment = ShellEnvironmentResolver.shared.childEnvironment()
        do {
            try proc.run()
            recordRepoWindowUsage(repo: repo, project: project)
        } catch {
            errorBanner = error.localizedDescription
        }
    }

    public func redetectInstalledOpeners() {
        config.reconcileInstalledOpeners()
        try? config.save(to: env.paths)
    }

    public func setGlobalDefaultOpener(_ openerId: String) {
        config.defaultOpenerId = openerId
        try? config.save(to: env.paths)
    }

    public func setRepositoryDefaultOpener(projectRef: String, repoID: String, openerID: String?) {
        guard var proj = try? env.projects.require(projectRef),
              let idx = proj.repositories.firstIndex(where: { $0.id == repoID })
        else { return }
        proj.repositories[idx].defaultOpenerId = openerID
        proj.updatedAt = ISO8601Clock.nowString()
        try? CanonicalJSON.atomicWrite(proj, to: env.paths.projectsDir.appendingPathComponent("\(proj.slug).json"))
        reloadAll()
    }

    public func saveOpener(_ opener: OpenerDefinition) {
        if let idx = config.openers.firstIndex(where: { $0.id == opener.id }) {
            config.openers[idx] = opener
        } else {
            config.openers.append(opener)
        }
        try? config.save(to: env.paths)
    }

    public func removeOpener(id: String) {
        config.openers.removeAll { $0.id == id }
        if config.defaultOpenerId == id, let first = config.openers.first {
            config.defaultOpenerId = first.id
        }
        try? config.save(to: env.paths)
    }

    @discardableResult
    public func addProjectRepository(projectRef: String, path: String, name: String?, slug: String?) -> RepositoryDefinition? {
        do {
            let trimmedPath = path.trimmingCharacters(in: .whitespacesAndNewlines)
            let dirName = URL(fileURLWithPath: trimmedPath).lastPathComponent
            let cleanSlug = (slug?.trimmingCharacters(in: .whitespacesAndNewlines)).flatMap { $0.isEmpty ? nil : $0 }
                ?? dirName.lowercased().replacingOccurrences(of: " ", with: "-").filter { "abcdefghijklmnopqrstuvwxyz0123456789-_".contains($0) }
            let resolvedSlug = cleanSlug.isEmpty ? "repo-\(Int.random(in: 100...999))" : cleanSlug
            let resolvedName = (name?.trimmingCharacters(in: .whitespacesAndNewlines)).flatMap { $0.isEmpty ? nil : $0 } ?? dirName
            let updated = try env.projects.addRepository(to: projectRef, slug: resolvedSlug, name: resolvedName, path: trimmedPath)
            hooks.dispatch(event: "project.updated", projectId: updated.id, payload: [
                "action": .string("repo_added"),
                "project_id": .string(updated.id),
                "project_slug": .string(updated.slug),
                "repository_count": .number(Double(updated.repositories.count)),
            ])
            reloadAll()
            return updated.repositories.first { $0.slug == resolvedSlug.lowercased() }
        } catch {
            errorBanner = error.localizedDescription
            return nil
        }
    }

    public func removeProjectRepository(projectRef: String, repoRef: String) {
        do {
            let updated = try env.projects.removeRepository(from: projectRef, repoIdentifier: repoRef)
            hooks.dispatch(event: "project.updated", projectId: updated.id, payload: [
                "action": .string("repo_removed"),
                "project_id": .string(updated.id),
                "project_slug": .string(updated.slug),
                "repository_count": .number(Double(updated.repositories.count)),
            ])
            repoScanItems.removeAll { $0.repositoryId == repoRef || $0.repositorySlug == repoRef }
            reloadAll()
        } catch {
            errorBanner = error.localizedDescription
        }
    }

    public func renameProjectRepository(projectRef: String, repoID: String, newName: String) {
        guard var proj = try? env.projects.require(projectRef),
              let idx = proj.repositories.firstIndex(where: { $0.id == repoID || $0.slug == repoID })
        else { return }
        let trimmed = newName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        proj.repositories[idx].name = trimmed
        proj.updatedAt = ISO8601Clock.nowString()
        try? CanonicalJSON.atomicWrite(proj, to: env.paths.projectsDir.appendingPathComponent("\(proj.slug).json"))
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
            case (.auto, .running), (.steer, .running): sendSteer(taskId: taskId, message: message)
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
                            title: "PiTask · 需要填写临时凭据",
                            body: "「\(title)」正在等待你填写临时凭据槽（\(slotId)）",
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

        case let .messageCompleted(taskId, role, text, thinking, usage):
            guard role == "user" || role == "assistant" || role == "error" else { return }
            if role == "assistant" {
                streamingTextByTask[taskId] = ""
                streamingThinkingByTask[taskId] = ""
            }
            if let usage {
                usageByTask[taskId] = usage
            }
            if role == "user", timelineByTask.consumeEcho(taskId, text: Self.stripPiImageDimensionNotes(text)) { return }
            if !text.isEmpty || !thinking.isEmpty {
                timelineByTask.append(to: taskId, .message(id: "msg-\(UUID().uuidString)", segmentIndex: activeBrief?.activeSegmentIndex ?? 1,
                    role: role, text: text, thinking: thinking, images: [], timestamp: ISO8601Clock.nowString()))
            }

        case let .toolStarted(taskId, callId, toolName, isPiTaskTool):
            let segIdx = activeBrief?.activeSegmentIndex ?? 1
            timelineByTask.append(to: taskId,
                .toolActivity(
                    id: "tool-\(callId)",
                    segmentIndex: segIdx,
                    toolName: toolName,
                    summary: "Running…",
                    isPiTaskTool: isPiTaskTool,
                    isError: false,
                    images: [],
                    timestamp: ISO8601Clock.nowString()
                )
            )

        case let .toolCompleted(taskId, callId, toolName, isPiTaskTool, isError, resultText, images):
            let entryId = "tool-\(callId)"
            let segIdx = activeBrief?.activeSegmentIndex ?? 1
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
                    handleAutoStartSubtaskIfApproved(resultText: resultText)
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
                    title: "PiTask · 等待人工确认",
                    body: summary.isEmpty ? "「\(taskName)」正在等待你确认操作" : "「\(taskName)」\(summary)",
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
                    let segIdx = activeBrief?.activeSegmentIndex ?? 1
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
            dispatchWorkspaceHook(event: "pi.turn_ended", projectId: projectId, taskId: taskId)
            reloadAll()
            refreshPromptInspectState(for: taskId)
            refreshSessionStats(for: taskId)

        case let .agentEnded(taskId, projectId, finalText, failure):
            timelineByTask.clearEchoes(taskId)
            retryProgressByTask[taskId] = nil
            if isTemporarySession(taskId) {
                touchTemporarySession(taskId, message: nil)
                presentPendingPromotion()
            }
            let cleanedFinal = finalText.trimmingCharacters(in: .whitespacesAndNewlines)
            if let failure {
                markInvocationFailed(taskId, failure)
            } else if !cleanedFinal.isEmpty {
                notifyReply(taskId: taskId, projectId: projectId, lastExcerpt: String(cleanedFinal.prefix(600)))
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

        case let .wakeDispatched(taskId, _, _):
            let currentCost = sessionStatsByTask[taskId]?.cost ?? 0
            wakeCostBaselineByTask[taskId] = currentCost

        case let .processExited(taskId, exitCode):
            isCompactingByTask[taskId] = false
            timelineByTask.clearEchoes(taskId)
            retryProgressByTask[taskId] = nil
            handleProcessExit(taskId: taskId, exitCode: exitCode)
        case .wakeCircuitBreakerTripped, .stderrLine:
            break
        }
    }

    private func notifyReply(taskId: String, projectId: String, lastExcerpt: String) {
            let taskName = taskTitle(for: taskId)
            let hasPendingBlock = !(pendingUIRequestsByTask[taskId]?.isEmpty ?? true)
                || taskAttentionByTask[taskId] == .secretRequested
            let hasActiveSubscriptions = !activeSubscriptions(for: taskId).isEmpty
            if !hasPendingBlock && !hasActiveSubscriptions {
                setNeedsReview(taskId, true)
                if !isViewingLatest(taskId) {
                    let notifExcerpt = lastExcerpt.isEmpty
                        ? "任务已回复，点击查看详情"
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
                    title: "PiTask · 任务进程异常退出",
                    body: "「\(taskName)」退出码 \(exitCode)，点击查看详情",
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

    private func handleAutoStartSubtaskIfApproved(resultText: String) {
        let trimmed = resultText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let data = trimmed.data(using: .utf8),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let approved = json["auto_start_approved"] as? Bool,
              approved,
              let taskObj = json["task"] as? [String: Any],
              let subtaskId = taskObj["id"] as? String,
              !subtaskId.isEmpty
        else {
            return
        }

        let rawPrompt = (json["initial_prompt"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let kickoffPrompt: String
        if !rawPrompt.isEmpty {
            kickoffPrompt = rawPrompt
        } else {
            kickoffPrompt = "请先调用 pitask_brief 读取本子任务目标与里程碑，开始执行任务并在完成后通过 pitask_inbox_send 向父任务汇报结果。"
        }
        sendPrompt(taskId: subtaskId, message: kickoffPrompt)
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
