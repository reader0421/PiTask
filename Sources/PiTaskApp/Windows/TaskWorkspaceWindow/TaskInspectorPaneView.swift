import AppKit
import PiTaskCore
import PiTaskDesignSystem
import SwiftUI

private enum InspectorTab: String, CaseIterable, Identifiable {
    case overview
    case logs
    case subscriptions
    case jobs
    case files
    case milestones
    case checkpoints
    case inbox
    case todos
    case lists

    var id: String { rawValue }

    var label: String {
        switch self {
        case .overview: return L10n.t("概览", "Overview")
        case .logs: return L10n.t("输出", "Output")
        case .subscriptions: return L10n.t("订阅", "Subs")
        case .jobs: return L10n.t("定时", "Jobs")
        case .files: return L10n.t("文件", "Files")
        case .milestones: return L10n.t("里程碑", "Milestones")
        case .checkpoints: return L10n.t("检查点", "Checkpoints")
        case .inbox: return L10n.t("收件箱", "Inbox")
        case .todos: return L10n.t("待办", "Todos")
        case .lists: return L10n.t("清单", "Lists")
        }
    }
}

private enum InspectorInboxFilter: String, CaseIterable, Identifiable {
    case unread
    case acked
    case all

    var id: String { rawValue }
}

private enum InspectorTodoFilter: String, CaseIterable, Identifiable {
    case all
    case open
    case done
    case dismissed

    var id: String { rawValue }
}

struct TaskInspectorPaneView: View {
    @Bindable var appState: PiTaskAppState
    var pinnedTaskId: String? = nil
    var isStandaloneWindow: Bool = false
    var preferSplitFilesLayout: Bool = false

    @State private var sessionTab: InspectorTab = .files
    @State private var editingTodoId: String? = nil
    @State private var isEditingTaskTitle = false
    @State private var taskTitleDraft = ""

    private var useSplitFilesLayout: Bool {
        (isStandaloneWindow || preferSplitFilesLayout) && tab == .files
    }

    @Environment(\.openWindow) private var openWindow
    @State private var tab: InspectorTab = .overview
    @State private var fileTreeNodes: [TaskFileNode] = []
    @State private var scannedTaskDir: String = ""
    @State private var fileScanTask: Task<Void, Never>?
    @State private var loadedReadmeDir: String = ""
    @State private var loadedReadmeText: String? = nil
    @State private var readmeLoadTask: Task<Void, Never>?
    @State private var selectedFileURL: URL?
    @State private var showStandaloneFileTree = true
    @State private var selectedListID: Int64?
    @State private var checkpointVisibleLimit = 20

    // Inline / Sheet quick-create states
    @State private var showAddMilestoneSheet = false
    @State private var inboxDraft: InboxDraft?
    @State private var showStatusPopover = false
    @State private var showProjectPopover = false
    @State private var copiedTaskID = false
    @State private var newCheckpointSummary = ""
    @State private var newCheckpointLevel: CheckpointLevel = .ok
    @State private var newTodoTitle = ""
    @State private var todoFilter: InspectorTodoFilter = .all
    @State private var inboxFilter: InspectorInboxFilter = .all
    @State private var showArchivedLists = false

    private var resolvedBrief: TaskBrief? {
        if let pinnedTaskId {
            return appState.loadTaskBrief(taskId: pinnedTaskId)
        }
        return appState.activeBrief
    }

    var body: some View {
        if let brief = resolvedBrief {
            let temporary = appState.isTemporarySession(brief.task.id)
            let visibleTab = temporary ? sessionTab : tab
            let split = temporary ? preferSplitFilesLayout && visibleTab == .files : useSplitFilesLayout
            VStack(alignment: .leading, spacing: 0) {
                // Flush borderless header + tab bar (Workbench style)
                VStack(alignment: .leading, spacing: 10) {
                    if temporary {
                        Button {
                            NSWorkspace.shared.open(URL(fileURLWithPath: brief.taskDir, isDirectory: true))
                        } label: {
                            Label(L10n.catalog("Session folder"), systemImage: "folder")
                        }
                        .buttonStyle(PiTaskGhostButtonStyle())
                    } else {
                        taskDetailHeader(brief)
                    }

                    HStack(spacing: 8) {
                        ScrollView(.horizontal, showsIndicators: false) {
                            PiTaskSegmentedBar(
                                selection: temporary ? $sessionTab : $tab,
                                items: temporary ? [
                                    PiTaskSegmentedItem(InspectorTab.overview, title: InspectorTab.overview.label),
                                    PiTaskSegmentedItem(InspectorTab.logs, title: InspectorTab.logs.label),
                                    PiTaskSegmentedItem(InspectorTab.files, title: InspectorTab.files.label),
                                    PiTaskSegmentedItem(InspectorTab.lists, title: L10n.catalog("Secrets"))
                                ] : InspectorTab.allCases.map { item in
                                    PiTaskSegmentedItem(item, title: item.label, badge: tabBadge(item, brief: brief))
                                },
                                compact: true
                            )
                        }

                        if split {
                            Button {
                                withAnimation(.easeInOut(duration: 0.16)) {
                                    showStandaloneFileTree.toggle()
                                }
                            } label: {
                                Label(
                                    showStandaloneFileTree ? L10n.t("隐藏文件树", "Hide Tree") : L10n.t("显示文件树", "Show Tree"),
                                    systemImage: "sidebar.left"
                                )
                            }
                            .buttonStyle(PiTaskGhostButtonStyle())
                        }
                    }
                }
                .padding(.horizontal, 14)
                .padding(.top, 12)
                .padding(.bottom, split ? 10 : 4)
                .background(PiTaskTheme.sidebarBackground)

                if split {
                    Rectangle()
                        .fill(PiTaskTheme.subtleBorder)
                        .frame(height: 1)
                    if scannedTaskDir == brief.taskDir {
                        standaloneFilesSplitTab(brief).id(brief.task.id)
                    }
                } else if temporary && (visibleTab == .logs || visibleTab == .overview) {
                    TemporarySessionInspector(appState: appState, brief: brief, output: visibleTab == .logs)
                        .id(brief.task.id + visibleTab.rawValue)
                } else if visibleTab == .logs {
                    Rectangle()
                        .fill(PiTaskTheme.subtleBorder)
                        .frame(height: 1)
                    TaskLiveLogsTabView(appState: appState, taskId: brief.task.id)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    ScrollView {
                        VStack(alignment: .leading, spacing: 12) {
                            switch visibleTab {
                            case .overview:
                                overviewTab(brief)
                            case .logs:
                                EmptyView()
                            case .subscriptions:
                                TaskSubscriptionsTabView(appState: appState, taskId: brief.task.id)
                            case .jobs:
                                TaskJobsTabView(appState: appState, taskId: brief.task.id)
                            case .files:
                                if scannedTaskDir == brief.taskDir {
                                    filesTab(brief).id(brief.task.id)
                                }
                            case .milestones:
                                milestonesTab(brief)
                            case .checkpoints:
                                checkpointsTab(brief)
                            case .inbox:
                                inboxTab(brief)
                            case .todos:
                                todosTab(brief)
                            case .lists:
                                if temporary { secretSlots(brief) } else { listsAndSecretsTab(brief) }
                            }
                        }
                        .padding(14)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
            .onAppear {
                syncFileTreeIfNeeded(taskDir: brief.taskDir)
                loadReadmeAsync(taskDir: brief.taskDir, force: false)
                consumeRequestedInspectorFile(taskDir: brief.taskDir)
            }
            .onChange(of: appState.outputRequest, initial: true) { _, request in
                guard !isStandaloneWindow, request?.task == brief.task.id else { return }
                if temporary { sessionTab = .logs; appState.outputRequest = nil }
                else { tab = .logs }
            }
            .onChange(of: appState.subscriptionRequest, initial: true) { _, request in
                guard !isStandaloneWindow, request?.task == brief.task.id, !temporary else { return }
                tab = .subscriptions
            }
            .onChange(of: brief.taskDir) { _, newDir in
                selectedListID = nil
                checkpointVisibleLimit = 20
                syncFileTreeIfNeeded(taskDir: newDir)
                loadReadmeAsync(taskDir: newDir, force: false)
            }
            .onChange(of: appState.requestedInspectorFileURL) { _, _ in
                consumeRequestedInspectorFile(taskDir: brief.taskDir)
            }
            .onChange(of: appState.turnEndedCounter) { _, _ in
                rescanFileTree(taskDir: brief.taskDir)
                loadReadmeAsync(taskDir: brief.taskDir, force: true)
            }
            .sheet(item: $inboxDraft) { draft in
                TaskInboxComposeSheet(appState: appState, draft: draft)
            }
            .sheet(isPresented: $showAddMilestoneSheet) {
                AddMilestoneSheetView(appState: appState, taskId: brief.task.id)
            }
        } else {
            PiTaskEmptyState(
                icon: "doc.text.magnifyingglass",
                title: L10n.t("选择一个任务", "Select a Task"),
                subtitle: L10n.t("在左侧任务树中选择任务，即可查看任务文档、文件树、里程碑、收件箱、清单与检查点。", "Select a task to view README, files, milestones, inbox, lists, and checkpoints."),
                accent: PiTaskModuleAccent.task.color
            )
        }
    }

    private func consumeRequestedInspectorFile(taskDir: String) {
        guard let target = appState.requestedInspectorFileURL else { return }
        if let id = appState.selectedTaskId, appState.isTemporarySession(id) {
            sessionTab = .files
        } else {
            tab = .files
        }
        rescanFileTree(taskDir: taskDir)
        selectedFileURL = target
        appState.requestedInspectorFileURL = nil
    }

    private func syncFileTreeIfNeeded(taskDir: String) {
        guard scannedTaskDir != taskDir else { return }
        rescanFileTree(taskDir: taskDir)
    }

    private func rescanFileTree(taskDir: String) {
        if scannedTaskDir != taskDir {
            selectedFileURL = nil
            fileTreeNodes = []
        }
        fileScanTask?.cancel()
        let dirURL = URL(fileURLWithPath: taskDir, isDirectory: true)
        fileScanTask = Task { @MainActor in
            try? await Task.sleep(nanoseconds: 20_000_000)
            guard !Task.isCancelled else { return }
            let nodes = await Task.detached(priority: .utility) {
                if FileManager.default.fileExists(atPath: dirURL.path) {
                    return TaskFileNode.scan(rootURL: dirURL)
                }
                return []
            }.value
            guard !Task.isCancelled else { return }
            fileTreeNodes = nodes
            scannedTaskDir = taskDir
        }
    }

    private func loadReadmeAsync(taskDir: String, force: Bool) {
        if !force && loadedReadmeDir == taskDir { return }
        if loadedReadmeDir != taskDir {
            loadedReadmeText = nil
        }
        readmeLoadTask?.cancel()
        let readmeURL = URL(fileURLWithPath: taskDir, isDirectory: true).appendingPathComponent("README.md")
        readmeLoadTask = Task { @MainActor in
            if !force {
                try? await Task.sleep(nanoseconds: 20_000_000)
                guard !Task.isCancelled else { return }
            }
            let content = await Task.detached(priority: .utility) { () -> String? in
                guard let full = try? String(contentsOf: readmeURL, encoding: .utf8) else { return nil }
                return String(full.prefix(16_000))
            }.value
            guard !Task.isCancelled else { return }
            loadedReadmeText = content
            loadedReadmeDir = taskDir
        }
    }

    private func tabBadge(_ item: InspectorTab, brief: TaskBrief) -> String? {
        switch item {
        case .overview:
            return nil
        case .logs:
            let count = appState.logStreams(for: brief.task.id).count
            return count > 0 ? "\(count)" : nil
        case .subscriptions:
            let active = appState.activeSubscriptions(for: brief.task.id).count
            let total = appState.allSubscriptions.filter { $0.taskId == brief.task.id }.count
            if active > 0 { return "\(active)" }
            return total > 0 ? "\(total)" : nil
        case .jobs:
            let taskJobs = appState.allJobs.filter { $0.taskId == brief.task.id }
            let active = taskJobs.filter { $0.status == .active }.count
            if active > 0 { return "\(active)" }
            return taskJobs.isEmpty ? nil : "\(taskJobs.count)"
        case .files:
            let count = fileTreeNodes.reduce(0) { $0 + $1.fileCount }
            return count > 0 ? "\(count)" : nil
        case .milestones:
            return brief.milestones.isEmpty ? nil : "\(brief.milestones.count)"
        case .checkpoints:
            return appState.activeTaskCheckpoints.isEmpty ? nil : "\(appState.activeTaskCheckpoints.count)"
        case .inbox:
            return brief.unreadInbox.isEmpty ? nil : "\(brief.unreadInbox.count)"
        case .todos:
            return brief.openTodos.isEmpty ? nil : "\(brief.openTodos.count)"
        case .lists:
            let total = brief.activeLists.count + brief.availableSecrets.count
            return total > 0 ? "\(total)" : nil
        }
    }

    // MARK: - Flush Borderless Task Header (Workbench Style)

    private func taskDetailHeader(_ brief: TaskBrief) -> some View {
        let linkedProject = appState.projects.first {
            !brief.task.projectId.isEmpty && ($0.id == brief.task.projectId || $0.slug == brief.task.projectId)
        }
        return VStack(alignment: .leading, spacing: 8) {
            // Row 1: Click-to-copy Task ID + Status Pill + Project Pill + Quick Actions
            HStack(spacing: 6) {
                Button {
                    appState.copyToClipboard(brief.task.id)
                    withAnimation(.easeOut(duration: 0.14)) {
                        copiedTaskID = true
                    }
                    Task {
                        try? await Task.sleep(nanoseconds: 1_500_000_000)
                        withAnimation(.easeOut(duration: 0.14)) {
                            copiedTaskID = false
                        }
                    }
                } label: {
                    HStack(spacing: 4) {
                        if copiedTaskID {
                            Image(systemName: "checkmark")
                                .font(.system(size: 9.5, weight: .bold))
                            Text(L10n.t("已复制", "Copied"))
                                .font(.system(size: 10.5, weight: .semibold))
                        } else {
                            Text(brief.task.id)
                                .font(.system(size: 11, weight: .semibold, design: .monospaced))
                                .lineLimit(1)
                        }
                    }
                    .foregroundStyle(copiedTaskID ? PiTaskTheme.okColor : PiTaskModuleAccent.task.color)
                    .padding(.horizontal, 6.5)
                    .padding(.vertical, 3.5)
                    .background(
                        RoundedRectangle(cornerRadius: 5, style: .continuous)
                            .fill((copiedTaskID ? PiTaskTheme.okColor : PiTaskModuleAccent.task.color).opacity(0.14))
                    )
                }
                .buttonStyle(.plain)
                .help(L10n.t("点击复制任务 ID（\(brief.task.id)）", "Click to copy Task ID (\(brief.task.id))"))

                let statusColor = taskStatusColor(brief.task.status)
                Button {
                    showStatusPopover.toggle()
                } label: {
                    HStack(spacing: 4) {
                        Circle()
                            .fill(statusColor)
                            .frame(width: 6, height: 6)
                        Text(statusLabel(brief.task.status))
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(statusColor)
                            .lineLimit(1)
                        Image(systemName: "chevron.down")
                            .font(.system(size: 8, weight: .bold))
                            .foregroundStyle(statusColor.opacity(0.8))
                    }
                    .padding(.horizontal, 7.5)
                    .padding(.vertical, 3.5)
                    .background(statusColor.opacity(0.12), in: Capsule())
                    .overlay(Capsule().stroke(statusColor.opacity(showStatusPopover ? 0.55 : 0.28), lineWidth: 1))
                }
                .buttonStyle(.plain)
                .help(L10n.t("切换任务状态", "Change task status"))
                .popover(isPresented: $showStatusPopover, arrowEdge: .bottom) {
                    VStack(alignment: .leading, spacing: 2) {
                        ForEach([TaskStatus.active, .todo, .done, .archived], id: \.self) { st in
                            let isCur = brief.task.status == st
                            let c = taskStatusColor(st)
                            Button {
                                appState.updateTaskStatus(taskId: brief.task.id, status: st)
                                showStatusPopover = false
                            } label: {
                                HStack(spacing: 8) {
                                    Circle().fill(c).frame(width: 6.5, height: 6.5)
                                    Text(statusLabel(st))
                                        .font(.system(size: 12, weight: isCur ? .semibold : .regular))
                                        .foregroundStyle(.primary)
                                    Spacer(minLength: 12)
                                    if isCur {
                                        Image(systemName: "checkmark")
                                            .font(.system(size: 10, weight: .bold))
                                            .foregroundStyle(c)
                                    }
                                }
                                .padding(.horizontal, 8)
                                .padding(.vertical, 5.5)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .background(
                                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                                        .fill(isCur ? c.opacity(0.14) : Color.clear)
                                )
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(6)
                    .frame(width: 140)
                    .background(PiTaskTheme.cardBackground)
                }

                let hasProject = !brief.task.projectId.isEmpty
                let currentProjectName: String = {
                    guard hasProject else { return L10n.t("项目", "Project") }
                    if let proj = linkedProject { return proj.name }
                    return brief.task.projectId
                }()
                let projColor: Color = hasProject ? PiTaskTheme.infoColor : .secondary
                Button {
                    showProjectPopover.toggle()
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "folder")
                            .font(.system(size: 9.5, weight: .medium))
                            .foregroundStyle(projColor)
                        Text(currentProjectName)
                            .font(.system(size: 11, weight: .medium))
                            .foregroundStyle(hasProject ? projColor : .secondary)
                            .lineLimit(1)
                        Image(systemName: "chevron.down")
                            .font(.system(size: 8, weight: .bold))
                            .foregroundStyle(projColor.opacity(0.75))
                    }
                    .padding(.horizontal, 7.5)
                    .padding(.vertical, 3.5)
                    .background(hasProject ? projColor.opacity(0.11) : PiTaskTheme.inputBackground, in: Capsule())
                    .overlay(Capsule().stroke(showProjectPopover ? PiTaskTheme.accent.opacity(0.5) : (hasProject ? projColor.opacity(0.28) : PiTaskTheme.subtleBorder), lineWidth: 1))
                }
                .buttonStyle(.plain)
                .help(L10n.t("设置或修改此任务所属的项目", "Assign project"))
                .popover(isPresented: $showProjectPopover, arrowEdge: .bottom) {
                    ScrollView {
                        VStack(alignment: .leading, spacing: 2) {
                            let source = try? appState.env.tasks.taskWithProjectSource(brief.task.id)
                            let automatic = brief.task.projectId.isEmpty || source?.ancestor != nil
                            let defaultTitle = brief.task.parentId == nil ? L10n.t("未关联项目", "No Project")
                                : L10n.t("继承父任务项目", "Inherit parent project")
                            projectPopoverOption(title: defaultTitle, isSelected: automatic) {
                                appState.updateTaskProject(taskId: brief.task.id, projectId: "")
                                showProjectPopover = false
                            }
                            Rectangle().fill(PiTaskTheme.subtleBorder).frame(height: 1).padding(.vertical, 3)
                            ForEach(appState.projects.filter { !$0.archived }) { project in
                                let isSelected = !automatic && (brief.task.projectId == project.id || brief.task.projectId == project.slug)
                                projectPopoverOption(title: project.name, isSelected: isSelected) {
                                    appState.updateTaskProject(taskId: brief.task.id, projectId: project.id)
                                    showProjectPopover = false
                                }
                            }
                        }
                        .padding(6)
                    }
                    .frame(minWidth: 165, maxWidth: 240, maxHeight: 240)
                    .background(PiTaskTheme.cardBackground)
                }

                Spacer(minLength: 4)

                if !isStandaloneWindow {
                    Button {
                        openWindow(id: "task-detail", value: brief.task.id)
                    } label: {
                        Image(systemName: "macwindow.badge.plus")
                    }
                    .buttonStyle(PiTaskGhostButtonStyle(iconOnly: true))
                    .help(L10n.t("在独立窗口打开任务详情", "Open Task Detail in Separate Window"))
                }

                Button {
                    NSWorkspace.shared.open(URL(fileURLWithPath: brief.taskDir, isDirectory: true))
                } label: {
                    Image(systemName: "folder")
                }
                .buttonStyle(PiTaskGhostButtonStyle(iconOnly: true))
                .help(L10n.t("在访达中打开任务目录", "Open Task Folder in Finder"))
            }

            // Row 2: Full task title (inline editable) + optional parent jump badge
            if isEditingTaskTitle {
                HStack(spacing: 6) {
                    PiTaskTextField(L10n.t("输入任务标题…", "Task title…"), text: $taskTitleDraft)
                        .onSubmit {
                            if appState.updateTaskTitle(taskId: brief.task.id, title: taskTitleDraft) {
                                isEditingTaskTitle = false
                            }
                        }
                    Button(L10n.t("保存", "Save")) {
                        if appState.updateTaskTitle(taskId: brief.task.id, title: taskTitleDraft) {
                            isEditingTaskTitle = false
                        }
                    }
                    .buttonStyle(PiTaskPrimaryButtonStyle(accent: PiTaskModuleAccent.task.color))
                    .disabled(taskTitleDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)

                    Button(L10n.t("取消", "Cancel")) {
                        isEditingTaskTitle = false
                    }
                    .buttonStyle(PiTaskGhostButtonStyle())
                    .keyboardShortcut(.cancelAction)
                }
            } else {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text(brief.task.title)
                        .font(.system(size: 14.5, weight: .semibold))
                        .foregroundStyle(.primary)
                        .fixedSize(horizontal: false, vertical: true)
                        .contentShape(Rectangle())
                        .onTapGesture {
                            taskTitleDraft = brief.task.title
                            isEditingTaskTitle = true
                        }
                        .help(L10n.t("点击重命名任务", "Click to rename task"))

                    Button {
                        taskTitleDraft = brief.task.title
                        isEditingTaskTitle = true
                    } label: {
                        Image(systemName: "pencil")
                            .font(.system(size: 11))
                            .foregroundStyle(.tertiary)
                    }
                    .buttonStyle(.plain)
                    .help(L10n.t("重命名任务", "Rename Task"))

                    if let parent = brief.parent {
                        Button {
                            appState.selectedTaskId = parent.id
                        } label: {
                            PiTaskStatusBadge(L10n.t("父: \(parent.id)", "Parent: \(parent.id)"), tone: .neutral)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .help(L10n.t("跳转到父任务 \(parent.id)", "Jump to parent \(parent.id)"))
                    }
                }
            }
        }
    }

    private func projectPopoverOption(title: String, isSelected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 8) {
                Image(systemName: "checkmark")
                    .font(.system(size: 10, weight: .bold))
                    .foregroundStyle(isSelected ? PiTaskTheme.accent : .clear)
                    .frame(width: 12)
                Text(title)
                    .font(.system(size: 12, weight: isSelected ? .semibold : .regular))
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                Spacer(minLength: 8)
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 5.5)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill(isSelected ? PiTaskTheme.accent.opacity(0.14) : Color.clear)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private func taskStatusColor(_ status: TaskStatus) -> Color {
        switch status {
        case .active: return PiTaskTheme.okColor
        case .todo: return PiTaskTheme.infoColor
        case .done: return PiTaskModuleAccent.task.color
        case .archived: return .secondary
        }
    }

    // MARK: - Overview Tab (Workbench Summary Tiles + Highlight Cards + Rendered README)

    @ViewBuilder
    private func overviewTab(_ brief: TaskBrief) -> some View {
        let doneMilestones = brief.milestones.filter { $0.status == .done }.count
        let activeMilestone = brief.milestones.first(where: { $0.status == .active })?.title
        let fileCount = fileTreeNodes.reduce(0) { $0 + $1.fileCount }

        // Adaptive compact summary tiles grid (2-col on narrow sidebar, 3-col when wide / standalone)
        let tileColumns = [GridItem(.adaptive(minimum: 150), spacing: 6)]
        LazyVGrid(columns: tileColumns, spacing: 6) {
            overviewSummaryTile(
                title: L10n.t("里程碑", "Milestones"),
                value: "\(doneMilestones)/\(brief.milestones.count)",
                subtitle: activeMilestone ?? (brief.milestones.isEmpty ? L10n.t("暂无", "None") : L10n.t("全部已完成", "All Done")),
                icon: "flag.fill",
                accent: PiTaskModuleAccent.task.color
            ) { tab = .milestones }

            overviewSummaryTile(
                title: L10n.t("任务文件", "Task Files"),
                value: "\(fileCount)",
                subtitle: L10n.t("点击浏览文件树", "Browse files"),
                icon: "folder.fill",
                accent: PiTaskTheme.warnColor
            ) { tab = .files }

            overviewSummaryTile(
                title: L10n.t("收件箱", "Inbox"),
                value: brief.unreadInbox.isEmpty ? L10n.t("0 未读", "0 unread") : L10n.t("\(brief.unreadInbox.count) 未读", "\(brief.unreadInbox.count) unread"),
                subtitle: brief.unreadInbox.isEmpty ? L10n.t("已清空", "All clear") : L10n.t("待处理回执", "Pending items"),
                icon: "tray.fill",
                accent: brief.unreadInbox.isEmpty ? .secondary : PiTaskTheme.warnColor
            ) { tab = .inbox }

            overviewSummaryTile(
                title: L10n.t("待办", "Todos"),
                value: "\(brief.openTodos.count)",
                subtitle: brief.openTodos.isEmpty ? L10n.t("无未完成待办", "No open todos") : L10n.t("进行中待办", "Open todos"),
                icon: "checklist",
                accent: brief.openTodos.isEmpty ? .secondary : PiTaskTheme.infoColor
            ) { tab = .todos }

            overviewSummaryTile(
                title: L10n.t("清单 / 凭据", "Lists / Secrets"),
                value: "\(brief.activeLists.count) · \(brief.availableSecrets.count)",
                subtitle: L10n.t("清单 \(brief.activeLists.count) · 凭据槽 \(brief.availableSecrets.count)", "Lists \(brief.activeLists.count) · Secrets \(brief.availableSecrets.count)"),
                icon: "tablecells",
                accent: PiTaskModuleAccent.secret.color
            ) { tab = .lists }

            overviewSummaryTile(
                title: L10n.t("检查点", "Checkpoints"),
                value: "\(appState.activeTaskCheckpoints.count)",
                subtitle: appState.activeTaskCheckpoints.first.map { ISO8601Clock.formatLocalShort($0.createdAt) } ?? L10n.t("暂无记录", "None"),
                icon: "waveform.path.ecg",
                accent: PiTaskTheme.okColor
            ) { tab = .checkpoints }
        }

        // Latest Checkpoint Highlight Card
        if let latest = appState.activeTaskCheckpoints.first {
            latestCheckpointCard(latest)
                .contentShape(Rectangle())
                .onTapGesture { tab = .checkpoints }
        }

        // Unread Inbox Banner Card
        if !brief.unreadInbox.isEmpty {
            unreadInboxBannerCard(brief)
        }

        // Bound Repositories Strip
        if let repos = brief.project?.repositories, !repos.isEmpty {
            BoundRepositoriesCard(
                repos: repos,
                onOpenInCodeWindow: { repo in
                    appState.requestedCodeRepositoryID = repo.id
                    openWindow(id: "code-workspace")
                },
                onCopyPath: { path in
                    appState.copyToClipboard(path)
                }
            )
        }

        // Rendered README.md Card (loaded asynchronously off the main thread)
        let readmeURL = URL(fileURLWithPath: brief.taskDir, isDirectory: true).appendingPathComponent("README.md")
        let isReadmeLoaded = (loadedReadmeDir == brief.taskDir)
        let readmeFull = isReadmeLoaded ? (loadedReadmeText ?? brief.readmeExcerpt) : brief.readmeExcerpt
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Image(systemName: "doc.richtext")
                    .font(.system(size: 11.5))
                    .foregroundStyle(PiTaskModuleAccent.task.color)
                Text("README.md")
                    .font(.system(size: 12, weight: .semibold, design: .monospaced))
                Spacer()
                Button {
                    appState.copyToClipboard(readmeURL.path)
                } label: {
                    Image(systemName: "doc.on.doc")
                }
                .buttonStyle(PiTaskGhostButtonStyle(iconOnly: true))
                .help(L10n.t("复制 README 路径", "Copy README path"))

                Button {
                    NSWorkspace.shared.open(readmeURL)
                } label: {
                    Image(systemName: "arrow.up.forward.app")
                }
                .buttonStyle(PiTaskGhostButtonStyle(iconOnly: true))
                .help(L10n.t("外部编辑 README.md", "Open README.md"))
            }

            Rectangle().fill(PiTaskTheme.subtleBorder).frame(height: 1)

            if !isReadmeLoaded {
                HStack(spacing: 8) {
                    ProgressView()
                        .controlSize(.small)
                    Text(L10n.t("正在加载文档…", "Loading README…"))
                        .font(.system(size: 11.5))
                        .foregroundStyle(.secondary)
                }
                .padding(.vertical, 6)
            } else if readmeFull.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                Text(L10n.t("（暂无内容）", "(Empty)"))
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
            } else {
                StreamingMarkdownView(readmeFull)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .pitaskCard(padding: 12)
    }

    private func overviewSummaryTile(
        title: String,
        value: String,
        subtitle: String,
        icon: String,
        accent: Color,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: 3) {
                HStack(alignment: .firstTextBaseline, spacing: 5) {
                    Image(systemName: icon)
                        .font(.system(size: 10.5, weight: .semibold))
                        .foregroundStyle(accent)
                    Text(title)
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                    Spacer(minLength: 4)
                    Text(value)
                        .font(.system(size: 13.5, weight: .bold).monospacedDigit())
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                }
                Text(subtitle)
                    .font(.system(size: 10))
                    .foregroundStyle(.tertiary)
                    .lineLimit(1)
                    .truncationMode(.tail)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .pitaskCard(padding: 8)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private func latestCheckpointCard(_ ckpt: CheckpointRecord) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                PiTaskStatusBadge(ckpt.level.rawValue.uppercased(), tone: levelTone(ckpt.level), showDot: true)
                Text(L10n.t("最新检查点", "Latest Checkpoint"))
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundStyle(.secondary)
                Spacer()
                Text(ISO8601Clock.formatLocalShort(ckpt.createdAt))
                    .font(.system(size: 10.5, design: .monospaced))
                    .foregroundStyle(.secondary)
            }
            Text(ckpt.summary)
                .font(.system(size: 12.5))
                .lineSpacing(3)
                .textSelection(.enabled)
            if let pct = ckpt.pct {
                HStack(spacing: 8) {
                    PiTaskProgressBar(value: Double(pct), tint: PiTaskTheme.okColor, height: 5)
                    Text("\(pct)%")
                        .font(.system(size: 11, weight: .semibold).monospacedDigit())
                        .foregroundStyle(.secondary)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .pitaskCard(padding: 12)
    }

    private func unreadInboxBannerCard(_ brief: TaskBrief) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Label(L10n.t("未读回执 (\(brief.unreadInbox.count))", "Unread Inbox (\(brief.unreadInbox.count))"), systemImage: "tray.full.fill")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(PiTaskTheme.warnColor)
                Spacer()
                Button(L10n.t("喂入对话", "Feed")) {
                    appState.feedUnreadInboxToStream(taskId: brief.task.id)
                }
                .buttonStyle(PiTaskPrimaryButtonStyle(accent: PiTaskTheme.warnColor))

                Button(L10n.t("全部已读", "Ack All")) {
                    appState.ackAllInbox(taskId: brief.task.id)
                }
                .buttonStyle(PiTaskGhostButtonStyle())
            }
            ForEach(brief.unreadInbox.prefix(3)) { item in
                HStack(alignment: .top, spacing: 6) {
                    Text("\(item.fromTaskId) · \(item.kind.rawValue)")
                        .font(.system(size: 10.5, weight: .semibold, design: .monospaced))
                        .foregroundStyle(.secondary)
                    Text(item.summary)
                        .font(.system(size: 11.5))
                        .lineLimit(2)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .pitaskCard(padding: 12, highlighted: true, accent: PiTaskTheme.warnColor)
    }

    // MARK: - Files Tab (Split in Standalone Window, Stacked in Quick Sidebar)

    @ViewBuilder
    private func standaloneFilesSplitTab(_ brief: TaskBrief) -> some View {
        let rootURL = URL(fileURLWithPath: brief.taskDir, isDirectory: true)
        if showStandaloneFileTree {
            PiTaskSplitLayout(sidebarWidth: 240, minSidebarWidth: 180, maxSidebarWidth: 360) {
                TaskFileTreeListView(
                    nodes: fileTreeNodes,
                    selectedURL: $selectedFileURL,
                    compact: false,
                    onCopyText: { appState.copyToClipboard($0) },
                    onAppendToComposer: { node in
                        appState.appendFileReferenceToComposer(
                            taskId: brief.task.id,
                            name: node.name,
                            relativePath: node.relativePath
                        )
                    },
                    onRefresh: { rescanFileTree(taskDir: brief.taskDir) }
                )
            } detail: {
                TaskFileContentPreviewView(
                    fileURL: selectedFileURL,
                    rootURL: rootURL,
                    standalone: true,
                    onCopyText: { appState.copyToClipboard($0) }
                )
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            TaskFileContentPreviewView(
                fileURL: selectedFileURL,
                rootURL: rootURL,
                standalone: true,
                onCopyText: { appState.copyToClipboard($0) }
            )
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    @ViewBuilder
    private func filesTab(_ brief: TaskBrief) -> some View {
        let rootURL = URL(fileURLWithPath: brief.taskDir, isDirectory: true)
        HStack {
            Text(brief.task.path.isEmpty ? brief.taskDir : brief.task.path)
                .font(.system(size: 11, design: .monospaced))
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .truncationMode(.middle)
            Spacer()
            Button {
                rescanFileTree(taskDir: brief.taskDir)
            } label: {
                Image(systemName: "arrow.clockwise")
            }
            .buttonStyle(PiTaskGhostButtonStyle(iconOnly: true))
            .help(L10n.t("刷新文件树", "Refresh Files"))
        }

        TaskFileExplorerView(
            nodes: fileTreeNodes,
            rootURL: rootURL,
            selectedURL: $selectedFileURL,
            onCopyText: { appState.copyToClipboard($0) },
            onAppendToComposer: { node in
                appState.appendFileReferenceToComposer(
                    taskId: brief.task.id,
                    name: node.name,
                    relativePath: node.relativePath
                )
            }
        )
    }

    // MARK: - Milestones Tab (Workbench DAG Cards)

    @ViewBuilder
    private func milestonesTab(_ brief: TaskBrief) -> some View {
        let doneCount = brief.milestones.filter { $0.status == .done }.count

        HStack {
            if !brief.milestones.isEmpty {
                HStack(spacing: 6) {
                    Text(L10n.t("完成进度", "Progress"))
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(.secondary)
                    Text("\(doneCount)/\(brief.milestones.count)")
                        .font(.system(size: 12, weight: .bold, design: .monospaced))
                        .foregroundStyle(doneCount == brief.milestones.count ? PiTaskTheme.okColor : .primary)
                }
            } else {
                PiTaskSectionLabel(L10n.t("里程碑 DAG", "Milestones DAG"))
            }
            Spacer()
            Button {
                showAddMilestoneSheet = true
            } label: {
                Label(L10n.t("新增里程碑", "Add Milestone"), systemImage: "plus")
            }
            .buttonStyle(PiTaskPrimaryButtonStyle(accent: PiTaskModuleAccent.task.color))
        }

        if !brief.milestones.isEmpty {
            PiTaskProgressBar(
                value: Double(doneCount) / Double(brief.milestones.count) * 100.0,
                tint: PiTaskTheme.okColor,
                height: 5
            )
        }

        if brief.milestones.isEmpty {
            PiTaskEmptyState(
                icon: "flag",
                title: L10n.t("暂无里程碑", "No Milestones"),
                subtitle: L10n.t("点击右上角新增里程碑，支持前置依赖 DAG 校验。", "Add milestones with optional DAG dependencies."),
                accent: PiTaskModuleAccent.task.color
            )
            .frame(minHeight: 220)
        } else {
            ForEach(brief.milestones) { ms in
                VStack(alignment: .leading, spacing: 6) {
                    HStack(spacing: 6) {
                        milestoneStatusBadge(ms)
                        Text(ms.id)
                            .font(.system(size: 11, weight: .bold, design: .monospaced))
                            .foregroundStyle(.secondary)
                        Spacer()
                        if ms.status != .done {
                            Button(L10n.t("完成", "Done")) {
                                appState.updateMilestoneStatus(taskId: brief.task.id, milestoneId: ms.id, status: .done)
                            }
                            .buttonStyle(PiTaskGhostButtonStyle())
                        }
                        PiTaskSelect(
                            selection: Binding(
                                get: { ms.status },
                                set: { appState.updateMilestoneStatus(taskId: brief.task.id, milestoneId: ms.id, status: $0) }
                            ),
                            options: [
                                PiTaskSelectOption(MilestoneStatus.pending, title: L10n.t("待开始", "Pending")),
                                PiTaskSelectOption(MilestoneStatus.active, title: L10n.t("进行中", "Active")),
                                PiTaskSelectOption(MilestoneStatus.blocked, title: L10n.t("受阻", "Blocked")),
                                PiTaskSelectOption(MilestoneStatus.done, title: L10n.t("已完成", "Done")),
                            ],
                            compact: true
                        )
                        .frame(width: 88)
                    }

                    Text(ms.title)
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(.primary)

                    if !ms.note.isEmpty {
                        Text(ms.note)
                            .font(.system(size: 12))
                            .foregroundStyle(.secondary)
                            .lineSpacing(3)
                            .textSelection(.enabled)
                    }

                    if !ms.blockedBy.isEmpty {
                        Text(L10n.t("等待前置：\(ms.blockedBy.joined(separator: ", "))", "Blocked by: \(ms.blockedBy.joined(separator: ", "))"))
                            .font(.system(size: 11, weight: .medium))
                            .foregroundStyle(PiTaskTheme.warnColor)
                    } else if ms.ready && ms.status == .pending {
                        Text(L10n.t("前置已就绪，可开始推进", "Ready to start"))
                            .font(.system(size: 11, weight: .medium))
                            .foregroundStyle(PiTaskTheme.okColor)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .pitaskCard(
                    padding: 12,
                    highlighted: ms.status == .blocked,
                    accent: PiTaskTheme.errorColor
                )
            }
        }
    }

    private func milestoneStatusBadge(_ ms: MilestoneRecord) -> some View {
        switch ms.status {
        case .done:
            return PiTaskStatusBadge(L10n.t("已完成", "Done"), tone: .ok, showDot: true)
        case .active:
            return PiTaskStatusBadge(L10n.t("进行中", "Active"), tone: .info, showDot: true)
        case .blocked:
            return PiTaskStatusBadge(L10n.t("受阻", "Blocked"), tone: .error, showDot: true)
        case .pending:
            return PiTaskStatusBadge(ms.ready ? L10n.t("就绪", "Ready") : L10n.t("待开始", "Pending"), tone: ms.ready ? .ok : .neutral)
        }
    }

    // MARK: - Checkpoints Tab (Workbench Paginated Cards)

    @ViewBuilder
    private func checkpointsTab(_ brief: TaskBrief) -> some View {
        let allCheckpoints = appState.activeTaskCheckpoints
        let totalCount = allCheckpoints.count
        let visibleCount = min(checkpointVisibleLimit, totalCount)
        let visibleItems = Array(allCheckpoints.prefix(visibleCount))
        let remainingCount = max(0, totalCount - visibleCount)

        // Quick Add Checkpoint
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                PiTaskTextField(L10n.t("记录阶段检查点摘要…", "Record checkpoint summary…"), text: $newCheckpointSummary)
                PiTaskSelect(
                    selection: $newCheckpointLevel,
                    options: [
                        PiTaskSelectOption(CheckpointLevel.ok, title: "OK"),
                        PiTaskSelectOption(CheckpointLevel.warn, title: "WARN"),
                        PiTaskSelectOption(CheckpointLevel.error, title: "ERR"),
                    ],
                    compact: true
                )
                .frame(width: 78)
                Button(L10n.t("记录", "Add")) {
                    let s = newCheckpointSummary
                    newCheckpointSummary = ""
                    appState.addCheckpoint(taskId: brief.task.id, summary: s, level: newCheckpointLevel, pct: nil)
                }
                .buttonStyle(PiTaskPrimaryButtonStyle(accent: PiTaskModuleAccent.task.color))
                .disabled(newCheckpointSummary.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }

        if allCheckpoints.isEmpty {
            PiTaskEmptyState(
                icon: "checkmark.seal",
                title: L10n.t("暂无检查点记录", "No Checkpoints Yet"),
                accent: PiTaskModuleAccent.task.color
            )
            .frame(minHeight: 200)
        } else {
            HStack {
                Text(L10n.t("共 \(totalCount) 条检查点（当前显示 \(visibleCount) 条）", "\(totalCount) checkpoints (showing \(visibleCount))"))
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(.secondary)
                Spacer()
                if remainingCount > 0 {
                    Button(L10n.t("展开全部", "Show All")) {
                        checkpointVisibleLimit = totalCount
                    }
                    .buttonStyle(PiTaskGhostButtonStyle())
                }
            }

            ForEach(visibleItems) { cp in
                VStack(alignment: .leading, spacing: 6) {
                    HStack(spacing: 6) {
                        PiTaskStatusBadge(cp.level.rawValue.uppercased(), tone: levelTone(cp.level), showDot: true)
                        Text("#\(cp.id)")
                            .font(.system(size: 10.5, design: .monospaced))
                            .foregroundStyle(.secondary)
                        Text(cp.actor)
                            .font(.system(size: 10.5))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                        Spacer()
                        Text(ISO8601Clock.formatLocalShort(cp.createdAt))
                            .font(.system(size: 10.5, design: .monospaced))
                            .foregroundStyle(.secondary)
                    }
                    Text(cp.summary)
                        .font(.system(size: 12.5))
                        .lineSpacing(3)
                        .textSelection(.enabled)
                    if let pct = cp.pct {
                        HStack(spacing: 8) {
                            PiTaskProgressBar(value: Double(pct), tint: PiTaskTheme.okColor, height: 4)
                            Text("\(pct)%")
                                .font(.system(size: 11, weight: .semibold).monospacedDigit())
                                .foregroundStyle(.secondary)
                        }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .pitaskCard(padding: 12)
            }

            if remainingCount > 0 {
                HStack(spacing: 8) {
                    Spacer()
                    Button(L10n.t("加载更多（+\(min(20, remainingCount))）", "Load More (+\(min(20, remainingCount)))")) {
                        checkpointVisibleLimit += 20
                    }
                    .buttonStyle(PiTaskGhostButtonStyle())
                    Spacer()
                }
            }
        }
    }

    // MARK: - Inbox Tab

    @ViewBuilder
    private func inboxTab(_ brief: TaskBrief) -> some View {
        let taskInbox = appState.allInboxItems
            .filter { $0.toTaskId == brief.task.id }
            .sorted { a, b in
                if a.state != b.state { return a.state == .unread }
                return a.id > b.id
            }
        let unreadCount = taskInbox.filter { $0.state == .unread }.count
        let ackedCount = taskInbox.filter { $0.state == .acked }.count
        let displayedInbox: [InboxMessage] = {
            switch inboxFilter {
            case .unread: return taskInbox.filter { $0.state == .unread }
            case .acked: return taskInbox.filter { $0.state == .acked }
            case .all: return taskInbox
            }
        }()

        HStack(spacing: 10) {
            PiTaskSectionLabel(L10n.t("自动唤醒策略", "Auto-Wake Policy"))
            PiTaskSegmentedBar(
                selection: Binding(
                    get: { brief.task.wakePolicy },
                    set: { appState.updateTaskWakePolicy(taskId: brief.task.id, policy: $0) }
                ),
                items: [
                    PiTaskSegmentedItem(.manual, title: L10n.t("手动", "Manual")),
                    PiTaskSegmentedItem(.onAttention, title: L10n.t("高优唤醒", "Attention")),
                    PiTaskSegmentedItem(.always, title: L10n.t("总是", "Always")),
                ],
                compact: true
            )
        }
        .pitaskCard(padding: 8)

        HStack(spacing: 8) {
            Button { inboxDraft = InboxDraft(sender: brief.task) } label: {
                Label(L10n.t("发给其他任务", "Message another task"), systemImage: "square.and.pencil")
            }
            .buttonStyle(PiTaskGhostButtonStyle())

            if !brief.unreadInbox.isEmpty {
                Button {
                    appState.feedUnreadInboxToStream(taskId: brief.task.id)
                } label: {
                    Label(L10n.t("喂入对话流 (\(brief.unreadInbox.count))", "Feed to Stream (\(brief.unreadInbox.count))"), systemImage: "paperplane")
                }
                .buttonStyle(PiTaskPrimaryButtonStyle(accent: PiTaskModuleAccent.task.color))

                Button(L10n.t("全部已读", "Ack All")) {
                    appState.ackAllInbox(taskId: brief.task.id)
                }
                .buttonStyle(PiTaskGhostButtonStyle())
            }
        }

        if !taskInbox.isEmpty {
            PiTaskSegmentedBar(
                selection: $inboxFilter,
                items: [
                    PiTaskSegmentedItem(InspectorInboxFilter.all, title: L10n.t("全部", "All"), badge: "\(taskInbox.count)"),
                    PiTaskSegmentedItem(InspectorInboxFilter.unread, title: L10n.t("未读", "Unread"), badge: unreadCount > 0 ? "\(unreadCount)" : nil),
                    PiTaskSegmentedItem(InspectorInboxFilter.acked, title: L10n.t("已读", "Acked"), badge: ackedCount > 0 ? "\(ackedCount)" : nil),
                ],
                compact: true
            )
        }

        if displayedInbox.isEmpty {
            PiTaskEmptyState(
                icon: "tray",
                title: inboxFilter == .unread
                    ? L10n.t("暂无未读收件箱消息", "No Unread Inbox Messages")
                    : L10n.t("暂无收件箱消息", "No Inbox Messages"),
                accent: PiTaskModuleAccent.task.color
            )
            .frame(minHeight: 180)
        } else {
            ForEach(displayedInbox) { item in
                let isAcked = item.state == .acked
                VStack(alignment: .leading, spacing: 6) {
                    HStack(spacing: 6) {
                        PiTaskStatusBadge(item.kind.rawValue, tone: .neutral)
                        PiTaskStatusBadge(item.level.rawValue.uppercased(), tone: levelTone(item.level), showDot: !isAcked)
                        if isAcked {
                            PiTaskStatusBadge(L10n.t("已读", "Acked"), tone: .neutral)
                        }
                        Text("#\(item.id)")
                            .font(.system(size: 11, weight: .semibold, design: .monospaced))
                            .foregroundStyle(.secondary)
                        Spacer()
                        if !isAcked {
                            Button(L10n.t("已读", "Ack")) {
                                appState.ackInboxMessage(id: item.id)
                            }
                            .buttonStyle(PiTaskGhostButtonStyle())
                        }
                    }
                    HStack {
                        if let sender = appState.taskDirectory.first(where: { $0.id == item.fromTaskId && $0.status != .archived && $0.id != brief.task.id }) {
                            Text(sender.title).lineLimit(1).help(sender.id)
                            Spacer()
                            Button(L10n.t("回复", "Reply")) { inboxDraft = InboxDraft(sender: brief.task, reply: item) }
                                .buttonStyle(PiTaskGhostButtonStyle())
                        } else { Text(item.fromTaskId).lineLimit(1) }
                    }.font(.callout)
                    if let id = item.replyTo {
                        Text(L10n.t("回复 #\(id)", "Reply to #\(id)")).font(.caption).foregroundStyle(.secondary)
                    }
                    Text(item.summary)
                        .font(.system(size: 12.5))
                        .foregroundStyle(isAcked ? .secondary : .primary)
                        .textSelection(.enabled)
                    Text(ISO8601Clock.formatLocalShort(item.createdAt))
                        .font(.system(size: 10.5, design: .monospaced))
                        .foregroundStyle(.tertiary)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .pitaskCard(padding: 12, highlighted: !isAcked, accent: PiTaskTheme.warnColor)
                .opacity(isAcked ? 0.8 : 1.0)
            }
        }
    }

    // MARK: - Todos Tab

    @ViewBuilder
    private func todosTab(_ brief: TaskBrief) -> some View {
        let taskTodos = appState.allTodos
            .filter { $0.taskId == brief.task.id }
            .sorted { a, b in
                let rank: (TodoStatus) -> Int = { s in
                    switch s {
                    case .open: return 0
                    case .done: return 1
                    case .dismissed: return 2
                    }
                }
                if rank(a.status) != rank(b.status) {
                    return rank(a.status) < rank(b.status)
                }
                return a.updatedAt > b.updatedAt
            }
        let openCount = taskTodos.filter { $0.status == .open }.count
        let doneCount = taskTodos.filter { $0.status == .done }.count
        let dismissedCount = taskTodos.filter { $0.status == .dismissed }.count

        let displayedTodos: [TodoRecord] = {
            switch todoFilter {
            case .all: return taskTodos
            case .open: return taskTodos.filter { $0.status == .open }
            case .done: return taskTodos.filter { $0.status == .done }
            case .dismissed: return taskTodos.filter { $0.status == .dismissed }
            }
        }()

        VStack(alignment: .leading, spacing: 6) {
            TodoMultilineInput(
                placeholder: L10n.t("新建待办事项…（支持多行，⌘↩ 快速添加）", "New todo item… (multi-line, ⌘↩ to add)"),
                text: $newTodoTitle,
                minLines: 2,
                maxLines: 5,
                onSubmit: {
                    let t = newTodoTitle.trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !t.isEmpty else { return }
                    newTodoTitle = ""
                    appState.addTodo(taskId: brief.task.id, title: t)
                }
            )
            HStack {
                Text(L10n.t("点击下方待办可快速编辑", "Click any todo below to quick-edit"))
                    .font(.system(size: 10.5))
                    .foregroundStyle(.tertiary)
                Spacer()
                Button(L10n.t("添加", "Add")) {
                    let t = newTodoTitle.trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !t.isEmpty else { return }
                    newTodoTitle = ""
                    appState.addTodo(taskId: brief.task.id, title: t)
                }
                .buttonStyle(PiTaskPrimaryButtonStyle(accent: PiTaskModuleAccent.task.color))
                .disabled(newTodoTitle.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }

        if !taskTodos.isEmpty {
            HStack(spacing: 8) {
                ScrollView(.horizontal, showsIndicators: false) {
                    PiTaskSegmentedBar(
                        selection: $todoFilter,
                        items: [
                            PiTaskSegmentedItem(InspectorTodoFilter.all, title: L10n.t("全部", "All"), badge: "\(taskTodos.count)"),
                            PiTaskSegmentedItem(InspectorTodoFilter.open, title: L10n.t("未完成", "Open"), badge: openCount > 0 ? "\(openCount)" : nil),
                            PiTaskSegmentedItem(InspectorTodoFilter.done, title: L10n.t("已完成", "Done"), badge: doneCount > 0 ? "\(doneCount)" : nil),
                            PiTaskSegmentedItem(InspectorTodoFilter.dismissed, title: L10n.t("已取消", "Dismissed"), badge: dismissedCount > 0 ? "\(dismissedCount)" : nil),
                        ],
                        compact: true
                    )
                }

                if openCount > 0 {
                    Menu {
                        let projName = brief.project?.name
                        Button {
                            appState.triageTaskTodos(
                                fromTaskId: brief.task.id,
                                action: .moveToProject,
                                targetProjectId: brief.task.projectId
                            )
                        } label: {
                            Label(
                                projName.map { L10n.t("全部转为「\($0)」项目待办", "Move All to \"\($0)\" Backlog") }
                                    ?? L10n.t("全部脱离任务（转为独立待办）", "Detach All (Standalone)"),
                                systemImage: "folder.badge.plus"
                            )
                        }
                        if let parentId = brief.task.parentId, !parentId.isEmpty {
                            let parentTitle = appState.allTasks.first(where: { $0.id == parentId })?.title ?? parentId
                            Button {
                                appState.triageTaskTodos(
                                    fromTaskId: brief.task.id,
                                    action: .moveToTask,
                                    targetTaskId: parentId
                                )
                            } label: {
                                Label(
                                    L10n.t("全部上移至父任务（\(parentTitle)）", "Move All to Parent (\(parentTitle))"),
                                    systemImage: "arrow.up.to.line"
                                )
                            }
                        }
                    } label: {
                        Label(L10n.t("整理", "Triage"), systemImage: "tray.and.arrow.up")
                            .font(.system(size: 11, weight: .medium))
                    }
                    .menuStyle(.borderlessButton)
                    .fixedSize()
                    .help(L10n.t("批量将未完成待办转为项目待办或上移至父任务（保留出处链接）", "Batch move open todos to project backlog or parent task"))
                }
            }
        }

        if displayedTodos.isEmpty {
            PiTaskEmptyState(
                icon: "checklist",
                title: todoFilter == .open
                    ? L10n.t("暂无未完成待办", "No Open Todos")
                    : L10n.t("暂无匹配的待办事项", "No Matching Todos"),
                accent: PiTaskModuleAccent.task.color
            )
            .frame(minHeight: 180)
        } else {
            ForEach(displayedTodos) { td in
                if editingTodoId == td.id {
                    TodoInlineEditor(
                        todo: td,
                        projects: appState.projects,
                        tasks: appState.allTasks,
                        parentTaskId: brief.task.parentId,
                        onSave: { title, note, dueAt, projectId, taskId in
                            if appState.updateTodo(
                                id: td.id,
                                title: title,
                                note: note,
                                dueAt: dueAt,
                                taskId: .some(taskId),
                                projectId: projectId
                            ) {
                                editingTodoId = nil
                            }
                        },
                        onCancel: { editingTodoId = nil }
                    )
                } else {
                    let isClosed = td.status != .open
                    HStack(alignment: .top, spacing: 8) {
                        Button {
                            appState.updateTodoStatus(id: td.id, status: td.status == .open ? .done : .open)
                        } label: {
                            Image(systemName: td.status == .done ? "checkmark.circle.fill" : (td.status == .dismissed ? "minus.circle.fill" : "circle"))
                                .font(.system(size: 14))
                                .foregroundStyle(td.status == .done ? PiTaskTheme.okColor : .secondary)
                        }
                        .buttonStyle(.plain)
                        .help(td.status == .open ? L10n.t("标记为已完成", "Mark Done") : L10n.t("重新打开", "Reopen"))

                        VStack(alignment: .leading, spacing: 3) {
                            HStack(spacing: 6) {
                                Text(td.title)
                                    .font(.system(size: 12.5, weight: .medium))
                                    .strikethrough(isClosed, color: .secondary)
                                    .foregroundStyle(isClosed ? .secondary : .primary)
                                    .fixedSize(horizontal: false, vertical: true)
                                if td.status == .dismissed {
                                    PiTaskStatusBadge(L10n.t("已取消", "Dismissed"), tone: .neutral)
                                }
                            }
                            if !td.note.isEmpty {
                                Text(td.note)
                                    .font(.system(size: 11))
                                    .foregroundStyle(.secondary)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                            HStack(spacing: 8) {
                                if !td.dueAt.isEmpty {
                                    Text(L10n.t("截止：\(td.dueAt)", "Due: \(td.dueAt)"))
                                        .font(.system(size: 10.5, design: .monospaced))
                                        .foregroundStyle(isClosed ? .secondary : PiTaskTheme.warnColor)
                                }
                                if isClosed, !td.updatedAt.isEmpty {
                                    Text(L10n.t("完结：\(PiTaskTimeFormat.shortTimestamp(td.updatedAt))", "Closed: \(PiTaskTimeFormat.shortTimestamp(td.updatedAt))"))
                                        .font(.system(size: 10, design: .monospaced))
                                        .foregroundStyle(.tertiary)
                                }
                                if let sourceId = td.sourceTaskId, !sourceId.isEmpty, sourceId != td.taskId {
                                    Button {
                                        appState.selectedTaskId = sourceId
                                    } label: {
                                        let sourceTitle = appState.allTasks.first(where: { $0.id == sourceId })?.title ?? sourceId
                                        Text(L10n.t("源自：\(sourceTitle)", "From: \(sourceTitle)"))
                                            .font(.system(size: 10))
                                            .foregroundStyle(.tertiary)
                                            .underline()
                                    }
                                    .buttonStyle(.plain)
                                    .help(L10n.t("点击查看发现该待办的原任务（\(sourceId)）", "Jump to origin task (\(sourceId))"))
                                }
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .contentShape(Rectangle())
                        .onTapGesture {
                            editingTodoId = td.id
                        }

                        HStack(spacing: 6) {
                            if td.status == .open {
                                Button {
                                    appState.detachTodoToProject(id: td.id)
                                } label: {
                                    Image(systemName: "arrow.uturn.left.circle")
                                        .font(.system(size: 11.5))
                                        .foregroundStyle(.tertiary)
                                }
                                .buttonStyle(.plain)
                                .help(L10n.t("脱离任务，转入项目待办池（保留出处链接）", "Detach into project backlog (preserves origin link)"))
                            }

                            Button {
                                editingTodoId = td.id
                            } label: {
                                Image(systemName: "pencil")
                                    .font(.system(size: 11))
                                    .foregroundStyle(.tertiary)
                            }
                            .buttonStyle(.plain)
                            .help(L10n.t("编辑待办", "Edit Todo"))

                            if td.status == .open {
                                Button {
                                    appState.updateTodoStatus(id: td.id, status: .dismissed)
                                } label: {
                                    Image(systemName: "xmark")
                                        .font(.system(size: 10.5, weight: .semibold))
                                        .foregroundStyle(.tertiary)
                                }
                                .buttonStyle(.plain)
                                .help(L10n.t("取消此待办", "Dismiss Todo"))
                            }
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .pitaskCard(padding: 10)
                }
            }
        }
    }

    // MARK: - Lists & Ephemeral Secrets Tab

    @ViewBuilder
    private func listsAndSecretsTab(_ brief: TaskBrief) -> some View {
        let taskLists = appState.allLists.filter { $0.list.taskId == brief.task.id }
        let archivedListsCount = taskLists.filter { $0.list.state == .archived }.count
        let visibleLists = showArchivedLists ? taskLists : taskLists.filter { $0.list.state == .active }

        // Structured Lists (Workbench switcher chips)
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                PiTaskSectionLabel(L10n.t("结构化宽表清单 (\(visibleLists.count))", "Structured Lists (\(visibleLists.count))"))
                Spacer()
                if archivedListsCount > 0 {
                    Button {
                        showArchivedLists.toggle()
                    } label: {
                        Text(showArchivedLists ? L10n.t("隐藏已归档", "Hide Archived") : L10n.t("含已归档 (\(archivedListsCount))", "Archived (\(archivedListsCount))"))
                            .font(.system(size: 10.5, weight: .medium))
                            .foregroundStyle(showArchivedLists ? PiTaskTheme.accent : .secondary)
                    }
                    .buttonStyle(.plain)
                }
            }
            if visibleLists.isEmpty {
                Text(L10n.t("暂无关联清单，可通过 `pitask_list` 或 `pitask list create` 创建。", "No structured lists yet."))
                    .font(.system(size: 11.5))
                    .foregroundStyle(.secondary)
            } else {
                let activeSummary = visibleLists.first(where: { $0.id == selectedListID }) ?? visibleLists.first
                if visibleLists.count > 1 {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 6) {
                            ForEach(visibleLists, id: \.id) { summary in
                                let isSelected = activeSummary?.id == summary.id
                                Button {
                                    selectedListID = summary.id
                                } label: {
                                    HStack(spacing: 4) {
                                        Text(summary.list.title)
                                            .font(.system(size: 11.5, weight: isSelected ? .semibold : .medium))
                                        Text("\(summary.activeRecords)")
                                            .font(.system(size: 10, weight: .semibold).monospacedDigit())
                                            .padding(.horizontal, 4.5)
                                            .padding(.vertical, 0.5)
                                            .background((isSelected ? PiTaskModuleAccent.task.color : Color.secondary).opacity(0.16), in: Capsule())
                                    }
                                    .foregroundStyle(isSelected ? PiTaskModuleAccent.task.color : .primary)
                                    .padding(.horizontal, 8)
                                    .padding(.vertical, 4)
                                    .background(
                                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                                            .fill(isSelected ? PiTaskModuleAccent.task.color.opacity(0.14) : PiTaskTheme.inputBackground)
                                    )
                                    .overlay(
                                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                                            .stroke(isSelected ? PiTaskModuleAccent.task.color.opacity(0.4) : PiTaskTheme.subtleBorder, lineWidth: 1)
                                    )
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    }
                }

                if let summary = activeSummary {
                    Divider()
                    StructuredListBrowserView(appState: appState, summary: summary)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .pitaskCard(padding: 12)

        secretSlots(brief)
    }

    private func secretSlots(_ brief: TaskBrief) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            PiTaskSectionLabel(L10n.t("关联临时环境变量槽 (\(brief.availableSecrets.count))", "Ephemeral Secret Slots (\(brief.availableSecrets.count))"))
            if brief.availableSecrets.isEmpty {
                Text(L10n.t("当前任务/项目暂无生效的临时凭据槽。", "No active secret slots bound to this task or project."))
                    .font(.system(size: 11.5))
                    .foregroundStyle(.secondary)
            } else {
                ForEach(brief.availableSecrets) { sec in
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(sec.title).font(.system(size: 12, weight: .semibold))
                            Text("\(sec.id) · \(sec.status.rawValue) · \(sec.remainingSeconds / 60)m")
                                .font(.system(size: 10.5, design: .monospaced))
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                        Button("+4h") {
                            appState.extendSecretSlot(id: sec.id, addSeconds: 4 * 3600)
                        }
                        .buttonStyle(PiTaskGhostButtonStyle())

                        Button(role: .destructive) {
                            appState.deleteSecretSlot(id: sec.id)
                        } label: {
                            Image(systemName: "flame.fill")
                                .foregroundStyle(PiTaskTheme.errorColor)
                        }
                        .buttonStyle(.borderless)
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .pitaskCard(padding: 12)
    }

    // MARK: - Helpers

    private func statusLabel(_ status: TaskStatus) -> String {
        switch status {
        case .active: return L10n.t("进行中", "Active")
        case .todo: return L10n.t("待办", "Todo")
        case .done: return L10n.t("已完成", "Done")
        case .archived: return L10n.t("已归档", "Archived")
        }
    }

    private func taskStatusTone(_ status: TaskStatus) -> PiTaskBadgeTone {
        switch status {
        case .active: return .ok
        case .todo: return .info
        case .done: return .tinted(PiTaskModuleAccent.task.color)
        case .archived: return .neutral
        }
    }

    private func levelTone(_ level: CheckpointLevel) -> PiTaskBadgeTone {
        switch level {
        case .ok: return .ok
        case .warn: return .warn
        case .error: return .error
        }
    }
}

// MARK: - Add Milestone Sheet (Workbench Style)

private struct AddMilestoneSheetView: View {
    @Bindable var appState: PiTaskAppState
    @Environment(\.dismiss) private var dismiss

    let taskId: String
    @State private var title = ""
    @State private var status: MilestoneStatus = .pending
    @State private var dependsText = ""
    @State private var note = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 8) {
                Text(L10n.t("新增里程碑", "Add Milestone"))
                    .font(.system(size: 15, weight: .semibold))
                PiTaskStatusBadge(taskId, tone: .tinted(PiTaskModuleAccent.task.color))
                Spacer()
            }

            PiTaskFormField(L10n.t("里程碑标题", "Title")) {
                PiTaskTextField(L10n.t("例如：完成全量对账与切读验证", "e.g. Complete reconciliation & cutover"), text: $title)
            }

            PiTaskFormField(L10n.t("初始状态", "Initial Status")) {
                PiTaskSegmentedBar(
                    selection: $status,
                    items: [
                        PiTaskSegmentedItem(MilestoneStatus.pending, title: L10n.t("待开始", "Pending")),
                        PiTaskSegmentedItem(MilestoneStatus.active, title: L10n.t("进行中", "Active")),
                        PiTaskSegmentedItem(MilestoneStatus.blocked, title: L10n.t("受阻", "Blocked")),
                    ],
                    compact: true
                )
            }

            PiTaskFormField(L10n.t("前置依赖 ID（逗号分隔，如 M-1, M-2）", "Depends On (comma-separated, e.g. M-1, M-2)")) {
                PiTaskTextField("M-1, M-2", text: $dependsText, monospaced: true)
            }

            PiTaskFormField(L10n.t("备注（可选）", "Note (Optional)")) {
                PiTaskTextField(L10n.t("验收口径或风险说明", "Acceptance criteria or notes"), text: $note)
            }

            HStack {
                Spacer()
                Button(L10n.t("取消", "Cancel")) { dismiss() }
                    .buttonStyle(PiTaskGhostButtonStyle())
                    .keyboardShortcut(.cancelAction)
                Button(L10n.t("创建", "Create")) {
                    let deps = dependsText
                        .split(separator: ",")
                        .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                        .filter { !$0.isEmpty }
                    appState.addMilestone(taskId: taskId, title: title, status: status, dependsOn: deps, note: note)
                    dismiss()
                }
                .buttonStyle(PiTaskPrimaryButtonStyle(accent: PiTaskModuleAccent.task.color))
                .disabled(title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(width: 440)
        .background(PiTaskTheme.cardBackground)
    }
}

private struct BoundRepositoriesCard: View {
    let repos: [TaskBriefRepoRef]
    let onOpenInCodeWindow: (TaskBriefRepoRef) -> Void
    let onCopyPath: (String) -> Void

    @State private var hoveredRepoId: String?

    private var columns: [GridItem] {
        repos.count == 1
            ? [GridItem(.flexible())]
            : [GridItem(.adaptive(minimum: 210, maximum: 420), spacing: 8)]
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 6) {
                PiTaskSectionLabel(L10n.t("关联代码库 (\(repos.count))", "Bound Repositories (\(repos.count))"))
                Spacer()
                Text(L10n.t("点击打开代码窗", "Click to open"))
                    .font(.system(size: 10.5))
                    .foregroundStyle(.tertiary)
            }

            LazyVGrid(columns: columns, spacing: 8) {
                ForEach(repos, id: \.id) { repo in
                    let isHovered = hoveredRepoId == repo.id
                    Button {
                        onOpenInCodeWindow(repo)
                    } label: {
                        VStack(alignment: .leading, spacing: 4) {
                            HStack(spacing: 6) {
                                Image(systemName: "chevron.left.forwardslash.chevron.right")
                                    .font(.system(size: 11, weight: .semibold))
                                    .foregroundStyle(PiTaskModuleAccent.code.color)
                                Text(repo.name)
                                    .font(.system(size: 12, weight: .semibold))
                                    .foregroundStyle(.primary)
                                    .lineLimit(1)
                                Spacer(minLength: 4)
                                Image(systemName: "arrow.up.forward")
                                    .font(.system(size: 10, weight: .semibold))
                                    .foregroundStyle(isHovered ? PiTaskTheme.accent : Color.secondary.opacity(0.6))
                            }
                            Text(shortenedPath(repo.path))
                                .font(.system(size: 10.5, design: .monospaced))
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                                .truncationMode(.middle)
                        }
                        .padding(.horizontal, 10)
                        .padding(.vertical, 8)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(
                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                .fill(isHovered ? PiTaskTheme.accent.opacity(0.08) : PiTaskTheme.surfaceElevated.opacity(0.55))
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                .stroke(isHovered ? PiTaskTheme.accent.opacity(0.45) : PiTaskTheme.subtleBorder, lineWidth: 1)
                        )
                        .contentShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                    }
                    .buttonStyle(.plain)
                    .onHover { hovering in
                        if hovering {
                            hoveredRepoId = repo.id
                        } else if hoveredRepoId == repo.id {
                            hoveredRepoId = nil
                        }
                    }
                    .help("\(repo.path)\n\(L10n.t("点击在代码窗口中打开", "Click to open in Code Window"))")
                    .contextMenu {
                        Button {
                            onOpenInCodeWindow(repo)
                        } label: {
                            Label(L10n.t("在代码窗口中打开", "Open in Code Window"), systemImage: "macwindow")
                        }
                        Button {
                            NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: repo.path)])
                        } label: {
                            Label(L10n.t("在 Finder 中显示", "Reveal in Finder"), systemImage: "folder")
                        }
                        Button {
                            onCopyPath(repo.path)
                        } label: {
                            Label(L10n.t("复制仓库路径", "Copy Path"), systemImage: "doc.on.doc")
                        }
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .pitaskCard(padding: 12)
    }

    private func shortenedPath(_ raw: String) -> String {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        if raw == home { return "~" }
        if raw.hasPrefix(home + "/") {
            return "~" + raw.dropFirst(home.count)
        }
        return raw
    }
}
