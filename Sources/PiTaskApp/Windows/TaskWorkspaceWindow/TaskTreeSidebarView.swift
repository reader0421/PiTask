import AppKit
import PiTaskCore
import PiTaskDesignSystem
import SwiftUI
import UniformTypeIdentifiers

enum TaskSidebarMetrics {
    static let leadingInset: CGFloat = 4
    static let chevronWidth: CGFloat = 16
    static let indentStep: CGFloat = 16
    static let iconSlotWidth: CGFloat = 13
    static let iconTitleSpacing: CGFloat = 6
    static let compactRowSpacing: CGFloat = 2
    static let detailedRowSpacing: CGFloat = 2.5
    static let compactRowVerticalPadding: CGFloat = 6.5
    static let detailedRowVerticalPadding: CGFloat = 6.5

    static var levelZeroIconLeading: CGFloat { leadingInset + chevronWidth }

    static func treeGuideOffset(forParentDepth depth: Int) -> CGFloat {
        leadingInset + CGFloat(depth) * indentStep + chevronWidth * 0.5 - 0.5
    }
}

struct TaskSidebarSectionHeader<TrailingAction: View>: View {
    let title: String
    let count: Int
    let isExpanded: Bool
    let hasCollapsedAttention: Bool
    let attentionHelp: String
    let onToggle: () -> Void
    @ViewBuilder let trailingAction: () -> TrailingAction

    @State private var isHovered = false

    init(
        title: String,
        count: Int,
        isExpanded: Bool,
        hasCollapsedAttention: Bool,
        attentionHelp: String,
        onToggle: @escaping () -> Void,
        @ViewBuilder trailingAction: @escaping () -> TrailingAction
    ) {
        self.title = title
        self.count = count
        self.isExpanded = isExpanded
        self.hasCollapsedAttention = hasCollapsedAttention
        self.attentionHelp = attentionHelp
        self.onToggle = onToggle
        self.trailingAction = trailingAction
    }

    var body: some View {
        HStack(spacing: 4) {
            Button(action: onToggle) {
                HStack(spacing: 5) {
                    Text(title)
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(isHovered ? Color.primary.opacity(0.85) : Color.secondary)
                        .lineLimit(1)

                    Text("\(count)")
                        .font(.system(size: 10, weight: .medium).monospacedDigit())
                        .foregroundStyle(.tertiary)

                    if !isExpanded && hasCollapsedAttention {
                        Circle()
                            .fill(PiTaskTheme.warnColor)
                            .frame(width: 6.5, height: 6.5)
                            .help(attentionHelp)
                    }

                    Spacer(minLength: 4)
                }
                .padding(.vertical, 4)
                .padding(.leading, 8)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            trailingAction()

            Button(action: onToggle) {
                Image(systemName: "chevron.right")
                    .font(.system(size: 8.5, weight: .semibold))
                    .foregroundStyle(isHovered ? Color.secondary : Color.secondary.opacity(0.55))
                    .rotationEffect(.degrees(isExpanded ? 90 : 0))
                    .animation(.easeOut(duration: 0.14), value: isExpanded)
                    .frame(width: 18, height: 18)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .padding(.trailing, 4)
            .help(isExpanded ? L10n.t("折叠分组", "Collapse section") : L10n.t("展开分组", "Expand section"))
        }
        .onHover { isHovered = $0 }
    }
}

extension TaskSidebarSectionHeader where TrailingAction == EmptyView {
    init(
        title: String,
        count: Int,
        isExpanded: Bool,
        hasCollapsedAttention: Bool,
        attentionHelp: String,
        onToggle: @escaping () -> Void
    ) {
        self.init(
            title: title,
            count: count,
            isExpanded: isExpanded,
            hasCollapsedAttention: hasCollapsedAttention,
            attentionHelp: attentionHelp,
            onToggle: onToggle,
            trailingAction: { EmptyView() }
        )
    }
}

enum TaskTreeDisplayMode: String, CaseIterable, Identifiable {
    case compact
    case detailed

    static let storageKey = "pitask.sidebar.displayMode"

    var id: String { rawValue }
}

private struct TaskDropTarget: Equatable {
    let taskId: String
    let insertAfter: Bool
}

struct TaskTreeSidebarView: View {
    @Bindable var appState: PiTaskAppState

    @AppStorage(TaskTreeDisplayMode.storageKey) private var displayModeRaw: String = TaskTreeDisplayMode.compact.rawValue
    @AppStorage("pitask.sidebar.stewardsExpanded") private var stewardsExpanded: Bool = true
    @AppStorage("pitask.sidebar.tasksExpanded") private var standardTasksExpanded: Bool = true
    @State private var searchText = ""
    @State private var selectedStatuses: Set<TaskStatus> = [.active, .todo]
    @State private var needsReviewOnly = false
    @State private var expandedTaskIDs: Set<String> = []
    @State private var showNewTaskSheet = false
    @State private var newTaskParentId: String?
    @State private var newTaskDefaultKind: TaskKind = .standard
    @State private var renamingTask: TaskRecord?
    @State private var renameTaskTitleDraft = ""
    @State private var reparentingTask: TaskRecord?
    @State private var draggingTaskId: String?
    @State private var draggingParentId: String?
    @State private var draggingTaskKind: TaskKind?
    @State private var dropTarget: TaskDropTarget?

    private var displayMode: TaskTreeDisplayMode {
        TaskTreeDisplayMode(rawValue: displayModeRaw) ?? .compact
    }

    private var isAllStatusesSelected: Bool {
        selectedStatuses.count == TaskStatus.allCases.count
    }

    private var selectedProjectFilterLabel: String {
        switch appState.projectFilter {
        case .all: return L10n.t("全部项目", "All Projects")
        case .none: return L10n.t("无归属项目", "No Project")
        case let .project(pid):
            return appState.projects.first(where: { $0.id == pid })?.name ?? L10n.t("全部项目", "All Projects")
        }
    }

    private var filteredTree: [TaskTreeNode] {
        let q = searchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        func filterNodes(_ nodes: [TaskTreeNode]) -> [TaskTreeNode] {
            nodes.compactMap { node in
                let filteredChildren = filterNodes(node.children)
                let matchesStatus = selectedStatuses.contains(node.task.status)
                let matchesReview: Bool
                if needsReviewOnly {
                    let att = appState.taskAttentionByTask[node.task.id]
                    matchesReview = (att == .completed || att == .errored || att == .needsInput || att == .secretRequested)
                } else {
                    matchesReview = true
                }
                let matchesQuery = q.isEmpty
                    || node.task.id.lowercased().contains(q)
                    || node.task.title.lowercased().contains(q)
                    || (node.latestCheckpoint?.summary.lowercased().contains(q) ?? false)
                    || (node.activeMilestoneTitle?.lowercased().contains(q) ?? false)
                if (matchesStatus && matchesReview && matchesQuery) || !filteredChildren.isEmpty {
                    var copy = node
                    copy.children = filteredChildren
                    return copy
                }
                return nil
            }
        }
        return filterNodes(appState.allTaskTree)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            // Search and task display mode
            HStack(spacing: 6) {
                PiTaskSearchField(L10n.t("搜索 ID / 标题 / 检查点...", "Search ID / Title / Checkpoint..."), text: $searchText)
                Button {
                    withAnimation(.easeOut(duration: 0.14)) {
                        displayModeRaw = (displayMode == .compact ? TaskTreeDisplayMode.detailed : .compact).rawValue
                    }
                } label: {
                    Image(systemName: displayMode == .compact ? "list.bullet" : "list.bullet.below.rectangle")
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(displayMode == .detailed ? PiTaskTheme.accent : .secondary)
                }
                .buttonStyle(PiTaskGhostButtonStyle(iconOnly: true))
                .help(
                    displayMode == .compact
                        ? L10n.t("当前：精简模式（点击切换为详细模式）", "Compact mode (click for Detailed)")
                        : L10n.t("当前：详细模式（点击切换为精简模式）", "Detailed mode (click for Compact)")
                )
            }
            .padding(.horizontal, 10)
            .padding(.top, 10)

            HStack(spacing: 6) {
                if !appState.projects.isEmpty {
                    Menu {
                        Picker(selection: $appState.projectFilter) {
                            Text(L10n.t("全部项目", "All Projects")).tag(ProjectFilter.all)
                            Text(L10n.t("无归属项目", "No Project")).tag(ProjectFilter.none)
                            ForEach(appState.projects.filter { !$0.archived }) { project in
                                Text(project.name).tag(ProjectFilter.project(project.id))
                            }
                        } label: { EmptyView() }
                        .pickerStyle(.inline)
                    } label: {
                        Label(selectedProjectFilterLabel, systemImage: "folder")
                            .lineLimit(1)
                    }
                    .menuStyle(.borderlessButton)
                    .foregroundStyle(appState.projectFilter == .all ? Color.secondary : PiTaskTheme.accent)
                    .help(selectedProjectFilterLabel)
                    .onChange(of: appState.projectFilter) { _, _ in appState.reloadAll() }
                }
                Spacer(minLength: 0)
                HStack(spacing: 0) {
                    Button {
                        appState.createTemporarySession()
                    } label: {
                        Image(systemName: "plus.bubble")
                            .font(.system(size: 12, weight: .medium))
                            .foregroundStyle(.primary)
                            .frame(width: 26, height: 26)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(L10n.catalog("New Temporary Session"))
                    .help(L10n.t(
                        "单击按默认引擎（\(appState.preferredTemporaryRuntime.shortName)）新建临时会话 (⇧⌘N)",
                        "Click for \(appState.preferredTemporaryRuntime.shortName) temporary session (⇧⌘N)"
                    ))

                    Rectangle()
                        .fill(PiTaskTheme.subtleBorder)
                        .frame(width: 1, height: 14)

                    Menu {
                        ForEach(AgentRuntimeKind.allCases, id: \.rawValue) { kind in
                            Button {
                                appState.createTemporarySession(runtime: kind)
                            } label: {
                                Label(
                                    L10n.t("新建 \(kind.shortName) 临时会话", "New \(kind.shortName) Temporary Session"),
                                    systemImage: appState.preferredTemporaryRuntime == kind ? "checkmark" : kind.iconName
                                )
                            }
                        }
                    } label: {
                        Image(systemName: "chevron.down")
                            .font(.system(size: 8.5, weight: .semibold))
                            .foregroundStyle(.secondary)
                            .frame(width: 18, height: 26)
                            .contentShape(Rectangle())
                    }
                    .menuStyle(.borderlessButton)
                    .menuIndicator(.hidden)
                    .fixedSize()
                    .help(L10n.t("选择临时会话引擎（Pi / Antigravity / Codex）", "Choose runtime for temporary session"))
                }
                .frame(height: 26)
                .background(
                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                        .fill(PiTaskTheme.cardBackground)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                        .stroke(PiTaskTheme.strongBorder, lineWidth: 1)
                )
                .fixedSize()
                Button {
                    newTaskParentId = nil
                    newTaskDefaultKind = .standard
                    showNewTaskSheet = true
                } label: {
                    Label(L10n.catalog("New Task"), systemImage: "plus")
                        .fixedSize()
                }
                .buttonStyle(PiTaskPrimaryButtonStyle(accent: PiTaskModuleAccent.task.color))
                .keyboardShortcut("n", modifiers: .command)
                .help(L10n.t("新建任务 (⌘N)", "New Task (⌘N)"))
            }
            .padding(.horizontal, 10)

            let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
            let sessions = appState.temporarySessions.filter { session in
                query.isEmpty || session.displayTitle.localizedCaseInsensitiveContains(query)
                    || session.id.localizedCaseInsensitiveContains(query)
            }
            let visibleSessions = sessions.filter { !needsReviewOnly || appState.taskAttentionByTask[$0.id] != nil }
            let tree = filteredTree
            PiTaskFlowLayout(horizontalSpacing: 5, verticalSpacing: 5) {
                    let reviewCount = appState.allTasks.filter {
                        ($0.status == .active || $0.status == .todo) && appState.taskAttentionByTask[$0.id] != nil
                    }.count + appState.temporarySessions.filter { appState.taskAttentionByTask[$0.id] != nil }.count
                    if reviewCount > 0 || needsReviewOnly {
                        Button {
                            withAnimation(.easeOut(duration: 0.14)) {
                                needsReviewOnly.toggle()
                                if needsReviewOnly {
                                    selectedStatuses = [.active, .todo]
                                }
                            }
                        } label: {
                            filterCountChip(
                                title: L10n.t("待处理", "Review"),
                                count: reviewCount,
                                color: PiTaskTheme.warnColor,
                                isSelected: needsReviewOnly
                            )
                        }
                        .buttonStyle(.plain)
                        .help(L10n.t("仅查看等待你人工处理或确认的任务", "Filter tasks waiting for your review or input"))
                    }

                    ForEach([TaskStatus.active, .todo, .done, .archived], id: \.self) { status in
                        let isSelected = !needsReviewOnly && selectedStatuses.contains(status)
                        let count = appState.allTasks.filter { $0.status == status }.count
                        let color = statusFilterColor(status)
                        Button {
                            withAnimation(.easeOut(duration: 0.14)) {
                                needsReviewOnly = false
                                if isSelected {
                                    selectedStatuses.remove(status)
                                    if selectedStatuses.isEmpty {
                                        selectedStatuses = [.active, .todo]
                                    }
                                } else {
                                    selectedStatuses.insert(status)
                                }
                            }
                        } label: {
                            filterCountChip(
                                title: statusLabel(status),
                                count: count,
                                color: color,
                                isSelected: isSelected
                            )
                        }
                        .buttonStyle(.plain)
                    }

                    Button {
                        withAnimation(.easeOut(duration: 0.14)) {
                            needsReviewOnly = false
                            if isAllStatusesSelected {
                                selectedStatuses = [.active, .todo]
                            } else {
                                selectedStatuses = Set(TaskStatus.allCases)
                            }
                        }
                    } label: {
                        filterCountChip(
                            title: L10n.t("全部", "All"),
                            count: appState.allTasks.count,
                            color: PiTaskModuleAccent.task.color,
                            isSelected: !needsReviewOnly && isAllStatusesSelected
                        )
                    }
                    .buttonStyle(.plain)
                    .help(isAllStatusesSelected ? L10n.t("再次点击恢复默认（进行中 + 待办）", "Click again for default (Active + Todo)") : L10n.t("选中全部状态", "Show all statuses"))
            }
            .padding(.horizontal, 10)
            .fixedSize(horizontal: false, vertical: true)

            if tree.isEmpty && visibleSessions.isEmpty {
                PiTaskEmptyState(
                    icon: "checklist",
                    title: L10n.t("暂无匹配任务", "No Matching Tasks"),
                    subtitle: L10n.t("调整筛选条件或按 ⌘N 创建任务", "Adjust filters or press ⌘N to create a task"),
                    accent: PiTaskModuleAccent.task.color
                )
            } else {
                ScrollView {
                    let stewardNodes = tree.filter { $0.task.kind == .steward }
                    let standardNodes = tree.filter { $0.task.kind != .steward }
                    let autoRevealSections = !query.isEmpty || needsReviewOnly
                    let hasSessions = !visibleSessions.isEmpty
                    let hasStewards = !stewardNodes.isEmpty
                    let showStandardHeader = hasStewards || hasSessions
                    LazyVStack(alignment: .leading, spacing: displayMode == .compact ? TaskSidebarMetrics.compactRowSpacing : TaskSidebarMetrics.detailedRowSpacing) {
                        if hasSessions {
                            TemporarySessionSidebar(appState: appState, sessions: visibleSessions,
                                                    revealMatches: autoRevealSections)
                        }
                        if hasStewards {
                            if hasSessions {
                                sidebarSectionDivider
                            }
                            stewardSectionHeader(nodes: stewardNodes, forceExpanded: autoRevealSections)
                            if stewardsExpanded || autoRevealSections {
                                let stewardSiblingIds = stewardNodes.map(\.task.id)
                                ForEach(stewardNodes) { node in
                                    taskTreeRow(node: node, siblingIds: stewardSiblingIds)
                                }
                            }
                        }
                        if !standardNodes.isEmpty {
                            if showStandardHeader {
                                sidebarSectionDivider
                                standardTasksSectionHeader(nodes: standardNodes, forceExpanded: autoRevealSections)
                            }
                            if !showStandardHeader || standardTasksExpanded || autoRevealSections {
                                let standardSiblingIds = standardNodes.map(\.task.id)
                                ForEach(standardNodes) { node in
                                    taskTreeRow(node: node, siblingIds: standardSiblingIds)
                                }
                            }
                        }
                    }
                    .padding(.horizontal, 6)
                    .padding(.vertical, 6)
                }
                .scrollIndicators(.hidden)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }

            Rectangle()
                .fill(PiTaskTheme.subtleBorder)
                .frame(height: 1)

            sidebarStatusFooter
        }
        .sheet(isPresented: $showNewTaskSheet) {
            CreateTaskSheetView(
                appState: appState,
                defaultParentId: newTaskParentId,
                defaultKind: newTaskDefaultKind,
                isPresented: $showNewTaskSheet
            ) { newTaskId, initialStatus in
                selectedStatuses.insert(initialStatus)
                if let pid = newTaskParentId, !pid.isEmpty {
                    expandedTaskIDs.insert(pid)
                }
                appState.selectedTaskId = newTaskId
            }
        }
        .alert(
            L10n.t("重命名任务", "Rename Task"),
            isPresented: Binding(
                get: { renamingTask != nil },
                set: { if !$0 { renamingTask = nil } }
            )
        ) {
            TextField(L10n.t("输入新的任务标题", "Enter new task title"), text: $renameTaskTitleDraft)
            Button(L10n.t("取消", "Cancel"), role: .cancel) {
                renamingTask = nil
            }
            Button(L10n.t("保存", "Save")) {
                if let task = renamingTask {
                    _ = appState.updateTaskTitle(taskId: task.id, title: renameTaskTitleDraft)
                }
                renamingTask = nil
            }
        } message: {
            if let task = renamingTask {
                Text("\(task.id)")
            }
        }
        .sheet(item: $reparentingTask) { task in
            ReparentTaskSheetView(
                appState: appState,
                task: task,
                onDismiss: { reparentingTask = nil }
            ) { newParentId in
                if let newParentId, !newParentId.isEmpty {
                    expandedTaskIDs.insert(newParentId)
                }
                reparentingTask = nil
            }
        }
        .task(id: draggingTaskId) {
            guard draggingTaskId != nil else { return }
            try? await Task.sleep(for: .milliseconds(180))
            while !Task.isCancelled, draggingTaskId != nil {
                if NSEvent.pressedMouseButtons == 0 {
                    clearDragState()
                    break
                }
                try? await Task.sleep(for: .milliseconds(120))
            }
        }
    }

    private func clearDragState() {
        draggingTaskId = nil
        draggingParentId = nil
        draggingTaskKind = nil
        dropTarget = nil
    }

    private var sidebarStatusFooter: some View {
        let activeCount = appState.allTasks.filter { $0.status == .active }.count
        let todoCount = appState.allTasks.filter { $0.status == .todo }.count
        let dotColor: Color = activeCount > 0 ? PiTaskTheme.okColor : .secondary

        return HStack(spacing: 8) {
            Circle()
                .fill(dotColor)
                .frame(width: 7, height: 7)
            Text(L10n.t("进行中 \(activeCount) · 待办 \(todoCount)", "Active \(activeCount) · Todo \(todoCount)"))
                .font(.system(size: 11.5, weight: .medium))
                .foregroundStyle(.secondary)
            Spacer()
            Button {
                appState.remoteNotificationsEnabled.toggle()
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: appState.remoteNotificationsEnabled ? "bell.badge.fill" : "bell.slash")
                        .font(.system(size: 10, weight: .semibold))
                    Text(L10n.t("远程通知", "Notify"))
                        .font(.system(size: 10.5, weight: appState.remoteNotificationsEnabled ? .semibold : .medium))
                }
                .foregroundStyle(appState.remoteNotificationsEnabled ? PiTaskTheme.accent : .secondary)
                .padding(.horizontal, 7)
                .padding(.vertical, 3)
                .background(
                    (appState.remoteNotificationsEnabled ? PiTaskTheme.accent.opacity(0.15) : PiTaskTheme.inputBackground),
                    in: Capsule()
                )
                .overlay(
                    Capsule().stroke(
                        appState.remoteNotificationsEnabled ? PiTaskTheme.accent.opacity(0.45) : PiTaskTheme.subtleBorder,
                        lineWidth: 1
                    )
                )
            }
            .buttonStyle(.plain)
            .help(L10n.t(
                "手动开关远程通知。重启默认关闭，不影响远程回复。",
                "Manually control remote notifications. Off at launch. Replies are independent."
            ))
        }
        .padding(.horizontal, 12)
        .padding(.bottom, 8)
        .padding(.top, 2)
    }

    private func filterCountChip(title: String, count: Int, color: Color, isSelected: Bool) -> some View {
        HStack(spacing: 4) {
            Text(title)
                .font(.system(size: 11, weight: isSelected ? .semibold : .medium))
            Text("\(count)")
                .font(.system(size: 10, weight: .semibold).monospacedDigit())
                .fixedSize()
                .padding(.horizontal, 4.5)
                .padding(.vertical, 0.5)
                .background(
                    (isSelected ? color : Color.secondary).opacity(0.18),
                    in: Capsule()
                )
        }
        .fixedSize()
        .foregroundStyle(isSelected ? color : .secondary)
        .padding(.horizontal, 7.5)
        .padding(.vertical, 4)
        .background(
            RoundedRectangle(cornerRadius: 6, style: .continuous)
                .fill(isSelected ? color.opacity(0.13) : PiTaskTheme.inputBackground)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 6, style: .continuous)
                .stroke(isSelected ? color.opacity(0.4) : PiTaskTheme.subtleBorder, lineWidth: 1)
        )
        .contentShape(Rectangle())
    }

    private func statusLabel(_ status: TaskStatus) -> String {
        switch status {
        case .active: return L10n.t("进行中", "Active")
        case .todo: return L10n.t("待办", "Todo")
        case .done: return L10n.t("已完成", "Done")
        case .archived: return L10n.t("已归档", "Archived")
        }
    }

    private func statusFilterColor(_ status: TaskStatus) -> Color {
        switch status {
        case .active: return PiTaskTheme.okColor
        case .todo: return PiTaskTheme.infoColor
        case .done: return PiTaskModuleAccent.task.color
        case .archived: return .secondary
        }
    }

    private func subtreeNeedsAttention(_ nodes: [TaskTreeNode]) -> Bool {
        for node in nodes {
            let st = appState.streamStatusByTask[node.task.id] ?? .stopped
            if st == .waitingInput || appState.taskAttentionByTask[node.task.id] != nil || node.unreadInboxCount > 0 {
                return true
            }
            if subtreeNeedsAttention(node.children) { return true }
        }
        return false
    }

    private var sidebarSectionDivider: some View {
        Rectangle()
            .fill(PiTaskTheme.subtleBorder.opacity(0.75))
            .frame(height: 1)
            .padding(.horizontal, 8)
            .padding(.top, 9)
            .padding(.bottom, 5)
    }

    @ViewBuilder
    private func stewardSectionHeader(nodes: [TaskTreeNode], forceExpanded: Bool) -> some View {
        let isOpen = stewardsExpanded || forceExpanded
        let hasAttention = subtreeNeedsAttention(nodes)
        TaskSidebarSectionHeader(
            title: L10n.t("常驻主控", "Project Stewards"),
            count: nodes.count,
            isExpanded: isOpen,
            hasCollapsedAttention: hasAttention,
            attentionHelp: L10n.t("有常驻主控或其子任务待你处理", "A project steward or its subtask needs attention"),
            onToggle: {
                withAnimation(.easeOut(duration: 0.14)) {
                    stewardsExpanded.toggle()
                }
            }
        ) {
            Button {
                newTaskParentId = nil
                newTaskDefaultKind = .steward
                showNewTaskSheet = true
            } label: {
                Image(systemName: "plus")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(.secondary)
                    .frame(width: 18, height: 18)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help(L10n.t("新建常驻主控", "New Project Steward"))
        }
    }

    @ViewBuilder
    private func standardTasksSectionHeader(nodes: [TaskTreeNode], forceExpanded: Bool) -> some View {
        let isOpen = standardTasksExpanded || forceExpanded
        let hasAttention = subtreeNeedsAttention(nodes)
        TaskSidebarSectionHeader(
            title: L10n.t("任务", "Tasks"),
            count: nodes.count,
            isExpanded: isOpen,
            hasCollapsedAttention: hasAttention,
            attentionHelp: L10n.t("有任务待你处理", "A task needs your review"),
            onToggle: {
                withAnimation(.easeOut(duration: 0.14)) {
                    standardTasksExpanded.toggle()
                }
            }
        )
    }

    private func taskTreeRow(node: TaskTreeNode, siblingIds: [String]) -> some View {
        WorkbenchStyleTaskTreeRow(
            node: node,
            depth: 0,
            siblingIds: siblingIds,
            displayMode: displayMode,
            appState: appState,
            expandedTaskIDs: $expandedTaskIDs,
            draggingTaskId: $draggingTaskId,
            draggingParentId: $draggingParentId,
            draggingTaskKind: $draggingTaskKind,
            dropTarget: $dropTarget,
            onSelectTask: { taskId in
                clearDragState()
                appState.selectedTaskId = taskId
            },
            onCreateSubtask: { parentId in
                newTaskParentId = parentId
                newTaskDefaultKind = .standard
                showNewTaskSheet = true
            },
            onRenameTask: { task in
                renamingTask = task
                renameTaskTitleDraft = task.title
            },
            onReparentTask: { task in
                reparentingTask = task
            }
        )
    }
}

// MARK: - Task Tree Row (Full-Height Expand Hit Zone + Rich Indicators + Context Menu)

private struct WorkbenchStyleTaskTreeRow: View {
    let node: TaskTreeNode
    let depth: Int
    let siblingIds: [String]
    let displayMode: TaskTreeDisplayMode
    @Bindable var appState: PiTaskAppState
    @Environment(\.openWindow) private var openWindow
    @Binding var expandedTaskIDs: Set<String>
    @Binding var draggingTaskId: String?
    @Binding var draggingParentId: String?
    @Binding var draggingTaskKind: TaskKind?
    @Binding var dropTarget: TaskDropTarget?
    let onSelectTask: (String) -> Void
    let onCreateSubtask: (String) -> Void
    let onRenameTask: (TaskRecord) -> Void
    let onReparentTask: (TaskRecord) -> Void

    @State private var isHovered = false
    @State private var isChevronHovered = false
    @State private var rowHeight: CGFloat = 34

    private var normalizedParentId: String? {
        guard let pid = node.task.parentId, !pid.isEmpty else { return nil }
        return pid
    }

    private var isSelected: Bool { appState.selectedTaskId == node.task.id }
    private var isExpanded: Bool { expandedTaskIDs.contains(node.task.id) }
    private var streamStatus: TaskStreamStatus { appState.streamStatusByTask[node.task.id] ?? .stopped }
    private var attentionState: TaskAttentionState? { appState.taskAttentionByTask[node.task.id] }
    private var isLiveStreamActive: Bool {
        streamStatus == .running || streamStatus == .relaying || streamStatus == .waitingInput
    }
    private var hasDescendantAttention: Bool {
        guard !isExpanded, !node.children.isEmpty else { return false }
        func check(_ children: [TaskTreeNode]) -> Bool {
            for child in children {
                let st = appState.streamStatusByTask[child.task.id] ?? .stopped
                if st == .waitingInput || appState.taskAttentionByTask[child.task.id] != nil {
                    return true
                }
                if check(child.children) { return true }
            }
            return false
        }
        return check(node.children)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: displayMode == .compact ? TaskSidebarMetrics.compactRowSpacing : TaskSidebarMetrics.detailedRowSpacing) {
            HStack(spacing: 0) {
                Color.clear
                    .frame(width: TaskSidebarMetrics.leadingInset + CGFloat(depth) * TaskSidebarMetrics.indentStep)
                    .contentShape(Rectangle())
                    .onTapGesture {
                        onSelectTask(node.task.id)
                    }

                if !node.children.isEmpty {
                    Button {
                        withAnimation(.easeOut(duration: 0.14)) {
                            if isExpanded {
                                expandedTaskIDs.remove(node.task.id)
                            } else {
                                expandedTaskIDs.insert(node.task.id)
                            }
                        }
                    } label: {
                        Image(systemName: "chevron.right")
                            .font(.system(size: 8.5, weight: .bold))
                            .foregroundStyle(isChevronHovered ? Color.primary : Color.secondary.opacity(0.65))
                            .rotationEffect(.degrees(isExpanded ? 90 : 0))
                            .animation(.easeOut(duration: 0.14), value: isExpanded)
                            .frame(width: TaskSidebarMetrics.chevronWidth)
                            .frame(maxHeight: .infinity)
                            .background(
                                RoundedRectangle(cornerRadius: 5, style: .continuous)
                                    .fill(isChevronHovered ? Color.primary.opacity(0.08) : Color.clear)
                            )
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .onHover { isChevronHovered = $0 }
                    .help(isExpanded ? L10n.t("收起子任务", "Collapse subtasks") : L10n.t("展开子任务", "Expand subtasks"))
                } else {
                    Color.clear
                        .frame(width: TaskSidebarMetrics.chevronWidth)
                        .contentShape(Rectangle())
                        .onTapGesture {
                            onSelectTask(node.task.id)
                        }
                }

                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: TaskSidebarMetrics.iconTitleSpacing) {
                        if isLiveStreamActive {
                            StreamStatusDot(status: streamStatus)
                                .frame(width: TaskSidebarMetrics.iconSlotWidth, height: TaskSidebarMetrics.iconSlotWidth)
                        } else if node.task.kind == .steward {
                            Image(systemName: "shield.lefthalf.filled")
                                .font(.system(size: 10, weight: .semibold))
                                .foregroundStyle(leadingDotColor)
                                .frame(width: TaskSidebarMetrics.iconSlotWidth, height: TaskSidebarMetrics.iconSlotWidth)
                        } else {
                            Circle()
                                .fill(leadingDotColor)
                                .frame(width: 6.5, height: 6.5)
                                .frame(width: TaskSidebarMetrics.iconSlotWidth, height: TaskSidebarMetrics.iconSlotWidth)
                        }

                        Text(node.task.title)
                            .font(.system(size: 13, weight: isSelected ? .semibold : .medium))
                            .foregroundStyle(isSelected ? Color.primary : Color.primary.opacity(0.92))
                            .lineLimit(1)

                        Spacer(minLength: 4)

                        if streamStatus == .waitingInput || attentionState == .needsInput {
                            Text(L10n.t("待确认", "Confirm"))
                                .font(.system(size: 9.5, weight: .semibold))
                                .padding(.horizontal, 5)
                                .padding(.vertical, 1.5)
                                .background(PiTaskTheme.errorColor.opacity(0.18), in: Capsule())
                                .foregroundStyle(PiTaskTheme.errorColor)
                        } else if attentionState == .secretRequested {
                            Text(L10n.t("待填凭据", "Secret"))
                                .font(.system(size: 9.5, weight: .semibold))
                                .padding(.horizontal, 5)
                                .padding(.vertical, 1.5)
                                .background(PiTaskModuleAccent.secret.color.opacity(0.18), in: Capsule())
                                .foregroundStyle(PiTaskModuleAccent.secret.color)
                        } else if attentionState == .errored {
                            Text(L10n.t("异常", "Error"))
                                .font(.system(size: 9.5, weight: .semibold))
                                .padding(.horizontal, 5)
                                .padding(.vertical, 1.5)
                                .background(PiTaskTheme.errorColor.opacity(0.18), in: Capsule())
                                .foregroundStyle(PiTaskTheme.errorColor)
                        } else if attentionState == .completed {
                            Text(L10n.t("待处理", "Review"))
                                .font(.system(size: 9.5, weight: .semibold))
                                .padding(.horizontal, 5)
                                .padding(.vertical, 1.5)
                                .background(PiTaskTheme.warnColor.opacity(0.18), in: Capsule())
                                .foregroundStyle(PiTaskTheme.warnColor)
                        } else if !appState.activeSubscriptions(for: node.task.id).isEmpty {
                            Image(systemName: "antenna.radiowaves.left.and.right")
                                .font(.system(size: 9.5, weight: .semibold))
                                .foregroundStyle(PiTaskTheme.accent.opacity(0.8))
                                .help(L10n.t("正在等待外部订阅通道回调", "Waiting on active subscription channel"))
                        } else if hasDescendantAttention {
                            Circle()
                                .fill(PiTaskTheme.warnColor)
                                .frame(width: 7, height: 7)
                                .help(L10n.t("子任务待你处理或待确认", "A subtask needs your review or input"))
                        }

                        if displayMode == .compact {
                            if node.unreadInboxCount > 0 {
                                Text(L10n.t("回执 \(node.unreadInboxCount)", "Inbox \(node.unreadInboxCount)"))
                                    .font(.system(size: 9.5, weight: .bold).monospacedDigit())
                                    .padding(.horizontal, 5)
                                    .padding(.vertical, 1.5)
                                    .background(PiTaskTheme.warnColor.opacity(0.18), in: Capsule())
                                    .foregroundStyle(PiTaskTheme.warnColor)
                            }

                            if node.openTodosCount > 0 {
                                Text(L10n.t("待办 \(node.openTodosCount)", "Todo \(node.openTodosCount)"))
                                    .font(.system(size: 9.5, weight: .medium).monospacedDigit())
                                    .padding(.horizontal, 5)
                                    .padding(.vertical, 1.5)
                                    .background(PiTaskTheme.warnColor.opacity(0.10), in: Capsule())
                                    .foregroundStyle(PiTaskTheme.warnColor)
                            }

                            if node.task.status == .done || node.task.status == .archived {
                                Text(node.task.status == .done ? L10n.t("已完成", "Done") : L10n.t("已归档", "Archived"))
                                    .font(.system(size: 9.5, weight: .medium))
                                    .padding(.horizontal, 5)
                                    .padding(.vertical, 1.5)
                                    .background(
                                        (node.task.status == .done ? PiTaskModuleAccent.task.color : Color.secondary).opacity(0.14),
                                        in: Capsule()
                                    )
                                    .foregroundStyle(node.task.status == .done ? PiTaskModuleAccent.task.color : .secondary)
                            }
                        }
                    }

                    if displayMode == .detailed {
                        if let msTitle = node.activeMilestoneTitle, !msTitle.isEmpty {
                            HStack(spacing: 4) {
                                Image(systemName: "flag.fill")
                                    .font(.system(size: 9))
                                    .foregroundStyle(PiTaskModuleAccent.task.color.opacity(0.9))
                                Text(msTitle)
                                    .font(.system(size: 11.5, weight: .medium))
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                                    .truncationMode(.tail)
                            }
                        }

                        if let ckpt = node.latestCheckpoint,
                           !ckpt.summary.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                        {
                            HStack(spacing: 4) {
                                Image(systemName: "waveform.path.ecg")
                                    .font(.system(size: 9, weight: .semibold))
                                    .foregroundStyle(checkpointLevelColor(ckpt.level))
                                Text(ckpt.summary)
                                    .font(.system(size: 11.5))
                                    .foregroundStyle(Color.primary.opacity(0.7))
                                    .lineLimit(1)
                                    .truncationMode(.tail)
                            }
                        }

                        HStack(spacing: 6) {
                            Text(node.task.id)
                                .font(.system(size: 10, design: .monospaced))
                                .foregroundStyle(.secondary)

                            if node.task.status == .done || node.task.status == .archived {
                                Text(node.task.status == .done ? L10n.t("已完成", "Done") : L10n.t("已归档", "Archived"))
                                    .font(.system(size: 9.5, weight: .medium))
                                    .padding(.horizontal, 5)
                                    .padding(.vertical, 1)
                                    .background(
                                        (node.task.status == .done ? PiTaskModuleAccent.task.color : Color.secondary).opacity(0.14),
                                        in: Capsule()
                                    )
                                    .foregroundStyle(node.task.status == .done ? PiTaskModuleAccent.task.color : .secondary)
                            }

                            if node.milestonesTotal > 0 {
                                Text("\(node.milestonesDone)/\(node.milestonesTotal)")
                                    .font(.system(size: 10, weight: .medium).monospacedDigit())
                                    .padding(.horizontal, 5)
                                    .padding(.vertical, 1)
                                    .background(
                                        (node.milestonesBlocked > 0 ? PiTaskTheme.errorColor : (node.milestonesDone == node.milestonesTotal ? PiTaskTheme.okColor : Color.secondary)).opacity(0.15),
                                        in: Capsule()
                                    )
                                    .foregroundStyle(node.milestonesBlocked > 0 ? PiTaskTheme.errorColor : (node.milestonesDone == node.milestonesTotal ? PiTaskTheme.okColor : .secondary))
                            }

                            if node.unreadInboxCount > 0 {
                                Text(L10n.t("回执 \(node.unreadInboxCount)", "Inbox \(node.unreadInboxCount)"))
                                    .font(.system(size: 9.5, weight: .bold))
                                    .padding(.horizontal, 5)
                                    .padding(.vertical, 1)
                                    .background(PiTaskTheme.warnColor.opacity(0.18), in: Capsule())
                                    .foregroundStyle(PiTaskTheme.warnColor)
                            }

                            if node.openTodosCount > 0 {
                                Text(L10n.t("待办 \(node.openTodosCount)", "Todo \(node.openTodosCount)"))
                                    .font(.system(size: 9.5, weight: .medium))
                                    .foregroundStyle(PiTaskTheme.warnColor)
                            }

                            Spacer(minLength: 0)
                        }
                    }
                }
                .padding(.leading, 0)
                .padding(.trailing, 8)
                .padding(.vertical, displayMode == .compact ? TaskSidebarMetrics.compactRowVerticalPadding : TaskSidebarMetrics.detailedRowVerticalPadding)
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
                .onTapGesture {
                    onSelectTask(node.task.id)
                }
            }
            .fixedSize(horizontal: false, vertical: true)
            .background(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(
                        isSelected
                            ? PiTaskModuleAccent.task.color.opacity(0.16)
                            : (isHovered ? PiTaskTheme.surfaceElevated.opacity(0.72) : Color.clear)
                    )
            )
            .overlay(alignment: .leading) {
                if isSelected {
                    RoundedRectangle(cornerRadius: 1.5, style: .continuous)
                        .fill(PiTaskModuleAccent.task.color)
                        .frame(width: 2.5)
                        .padding(.vertical, 6)
                }
            }
            .overlay(alignment: .top) {
                if dropTarget == TaskDropTarget(taskId: node.task.id, insertAfter: false) {
                    dropIndicatorLine
                        .offset(y: -1)
                }
            }
            .overlay(alignment: .bottom) {
                if dropTarget == TaskDropTarget(taskId: node.task.id, insertAfter: true) {
                    dropIndicatorLine
                        .offset(y: 1)
                }
            }
            .background(
                GeometryReader { proxy in
                    Color.clear
                        .onAppear { rowHeight = proxy.size.height }
                        .onChange(of: proxy.size.height) { _, newHeight in rowHeight = newHeight }
                }
            )
            .opacity(draggingTaskId == node.task.id ? 0.45 : 1.0)
            .onDrag {
                draggingTaskId = node.task.id
                draggingParentId = normalizedParentId
                draggingTaskKind = node.task.kind
                return NSItemProvider(object: node.task.id as NSString)
            }
            .onDrop(
                of: [.plainText],
                delegate: TaskRowDropDelegate(
                    targetTaskId: node.task.id,
                    targetParentId: normalizedParentId,
                    targetTaskKind: node.task.kind,
                    rowHeight: rowHeight,
                    draggingTaskId: $draggingTaskId,
                    draggingParentId: $draggingParentId,
                    draggingTaskKind: $draggingTaskKind,
                    dropTarget: $dropTarget
                ) { sourceId, targetId, insertAfter in
                    withAnimation(.easeOut(duration: 0.14)) {
                        appState.reorderTask(taskId: sourceId, relativeTo: targetId, insertAfter: insertAfter)
                    }
                }
            )
            .onHover { isHovered = $0 }
            .contextMenu {
                if appState.needsReview(for: node.task.id) {
                    Button(L10n.t("标记已处理", "Mark Reviewed")) {
                        appState.markReviewed(node.task.id)
                    }
                } else if node.task.status == .active || node.task.status == .todo {
                    Button(L10n.t("标为待处理", "Mark Needs Review")) {
                        appState.setNeedsReview(node.task.id, true)
                    }
                }
                Divider()
                Button(L10n.t("在独立窗口打开详情", "Open Detail in New Window")) {
                    openWindow(id: "task-detail", value: node.task.id)
                }
                Button(L10n.t("重命名任务…", "Rename Task…")) {
                    onRenameTask(node.task)
                }
                Button(L10n.t("新建子任务…", "Add Subtask…")) {
                    onCreateSubtask(node.task.id)
                }
                if normalizedParentId == nil {
                    if node.task.kind == .steward {
                        Button(L10n.t("转为普通任务", "Convert to Standard Task")) {
                            appState.updateTaskKind(taskId: node.task.id, kind: .standard)
                        }
                    } else {
                        Button(L10n.t("设为常驻主控", "Set as Project Steward")) {
                            appState.updateTaskKind(taskId: node.task.id, kind: .steward)
                        }
                    }
                }
                if let pid = node.task.parentId, !pid.isEmpty {
                    Button(L10n.t("设为独立根任务", "Promote to Root Task")) {
                        _ = appState.updateTaskParent(taskId: node.task.id, parentId: nil)
                    }
                }
                if node.task.kind != .steward {
                    Button(L10n.t("移动到父任务…", "Move to Parent Task…")) {
                        onReparentTask(node.task)
                    }
                }
                Divider()
                if let idx = siblingIds.firstIndex(of: node.task.id) {
                    Button(L10n.t("上移", "Move Up")) {
                        appState.moveTaskSibling(taskId: node.task.id, direction: -1)
                    }
                    .disabled(idx == 0)

                    Button(L10n.t("下移", "Move Down")) {
                        appState.moveTaskSibling(taskId: node.task.id, direction: 1)
                    }
                    .disabled(idx >= siblingIds.count - 1)
                    Divider()
                }
                Menu(L10n.t("修改状态", "Set Status")) {
                    ForEach([TaskStatus.active, .todo, .done, .archived], id: \.self) { st in
                        Button(statusLabel(st)) {
                            appState.updateTaskStatus(taskId: node.task.id, status: st)
                        }
                    }
                }
                Divider()
                Button(L10n.t("在访达中打开任务目录", "Reveal Task Folder in Finder")) {
                    let dir = appState.env.paths.dataDir.appendingPathComponent(node.task.path, isDirectory: true)
                    NSWorkspace.shared.open(dir)
                }
                Button(L10n.t("复制任务 ID (\(node.task.id))", "Copy Task ID (\(node.task.id))")) {
                    appState.copyToClipboard(node.task.id)
                }
            }

            if isExpanded && !node.children.isEmpty {
                let childSiblingIds = node.children.map(\.task.id)
                VStack(alignment: .leading, spacing: displayMode == .compact ? TaskSidebarMetrics.compactRowSpacing : TaskSidebarMetrics.detailedRowSpacing) {
                    ForEach(node.children) { child in
                        WorkbenchStyleTaskTreeRow(
                            node: child,
                            depth: depth + 1,
                            siblingIds: childSiblingIds,
                            displayMode: displayMode,
                            appState: appState,
                            expandedTaskIDs: $expandedTaskIDs,
                            draggingTaskId: $draggingTaskId,
                            draggingParentId: $draggingParentId,
                            draggingTaskKind: $draggingTaskKind,
                            dropTarget: $dropTarget,
                            onSelectTask: onSelectTask,
                            onCreateSubtask: onCreateSubtask,
                            onRenameTask: onRenameTask,
                            onReparentTask: onReparentTask
                        )
                    }
                }
                .overlay(alignment: .leading) {
                    Rectangle()
                        .fill(Color.primary.opacity(0.08))
                        .frame(width: 1)
                        .padding(.vertical, 4)
                        .padding(.leading, TaskSidebarMetrics.treeGuideOffset(forParentDepth: depth))
                        .allowsHitTesting(false)
                }
            }
        }
    }

    private var dropIndicatorLine: some View {
        HStack(spacing: 0) {
            Circle()
                .fill(PiTaskTheme.accent)
                .frame(width: 5, height: 5)
            Rectangle()
                .fill(PiTaskTheme.accent)
                .frame(height: 2)
        }
        .padding(.leading, CGFloat(depth) * 14 + 6)
        .padding(.trailing, 6)
        .allowsHitTesting(false)
    }

    private var leadingDotColor: Color {
        if displayMode == .detailed, let level = node.latestCheckpoint?.level {
            return checkpointLevelColor(level)
        }
        switch node.task.status {
        case .active: return PiTaskTheme.okColor
        case .todo: return PiTaskTheme.infoColor
        case .done: return PiTaskModuleAccent.task.color
        case .archived: return .secondary
        }
    }

    private func checkpointLevelColor(_ level: CheckpointLevel) -> Color {
        switch level {
        case .ok: return PiTaskTheme.okColor
        case .warn: return PiTaskTheme.warnColor
        case .error: return PiTaskTheme.errorColor
        }
    }

    private func statusLabel(_ status: TaskStatus) -> String {
        switch status {
        case .active: return L10n.t("进行中", "Active")
        case .todo: return L10n.t("待办", "Todo")
        case .done: return L10n.t("已完成", "Done")
        case .archived: return L10n.t("已归档", "Archived")
        }
    }
}

// MARK: - Create Task Sheet (Workbench Style)

private struct CreateTaskSheetView: View {
    @Bindable var appState: PiTaskAppState
    let defaultParentId: String?
    let defaultKind: TaskKind
    @Binding var isPresented: Bool
    var onCreated: ((String, TaskStatus) -> Void)? = nil

    @State private var title = ""
    @State private var goal = ""
    @State private var parentId = ""
    @State private var selectedProjectId = ""
    @State private var secondaryProjectIds: Set<String> = []
    @State private var kind: TaskKind = .standard
    @State private var status: TaskStatus = .active
    @State private var selectedRuntime: AgentRuntimeKind = .pi
    @State private var modelChoice = ""
    @State private var provider = ""
    @State private var model = ""
    @State private var thinking = ""
    @State private var parentModel: PiSessionStateSnapshot?
    @State private var parentError: String?

    private var launch: TaskLaunchOptions {
        if selectedRuntime != .pi {
            return .init(runtime: selectedRuntime)
        }
        let level = thinking.isEmpty ? nil : thinking
        if modelChoice.isEmpty { return .init(runtime: .pi, thinking: level) }
        if modelChoice == "inherit" {
            return .init(runtime: .pi, provider: parentModel?.provider ?? "", model: parentModel?.modelId ?? "", thinking: level)
        }
        if modelChoice == "custom" { return .init(runtime: .pi, provider: provider, model: model, thinking: level) }
        let selected = appState.availableModels.first { $0.id == modelChoice }
        return .init(runtime: .pi, provider: selected?.provider ?? "", model: selected?.modelId ?? "", thinking: level)
    }

    private var modelControls: some View {
        VStack(alignment: .leading, spacing: 8) {
            PiTaskFormField(L10n.t("运行时引擎", "Runtime")) {
                PiTaskSegmentedBar(
                    selection: $selectedRuntime,
                    items: [
                        PiTaskSegmentedItem(AgentRuntimeKind.pi, title: "Pi"),
                        PiTaskSegmentedItem(AgentRuntimeKind.agyACP, title: "Antigravity"),
                        PiTaskSegmentedItem(AgentRuntimeKind.codexAppServer, title: "Codex"),
                    ],
                    compact: true
                )
            }

            if selectedRuntime == .agyACP {
                Text(L10n.t(
                    "使用本机 agy acp --stdio 启动会话，模型与思考档位将在会话建立后按实时协商列表切换；后续也可通过结构化接力随时与其他引擎互切。",
                    "Starts via local `agy acp --stdio`. Model and thinking level switch from negotiated options once started; can relay across engines anytime."
                ))
                .font(.system(size: 11.5))
                .foregroundStyle(.secondary)
            } else if selectedRuntime == .codexAppServer {
                Text(L10n.t(
                    "使用本机 codex app-server --stdio 启动会话，复用 ~/.codex 登录态与原生沙箱，模型与推理强度在对话建立后实时切换；支持原生中途插话纠偏与结构化跨引擎接力。",
                    "Starts via local `codex app-server --stdio` using ~/.codex auth and sandbox. Supports mid-turn steer and cross-engine relay anytime."
                ))
                .font(.system(size: 11.5))
                .foregroundStyle(.secondary)
            } else {
                HStack {
                    Picker(L10n.t("执行模型", "Model"), selection: $modelChoice) {
                        Text(L10n.t("全局默认", "Pi default")).tag("")
                        if !parentId.isEmpty { Text(L10n.t("继承父任务模型", "Use parent model")).tag("inherit") }
                        ForEach(appState.availableModels) { item in Text(item.id).tag(item.id) }
                        Text(L10n.t("手动指定…", "Enter manually…")).tag("custom")
                    }
                    Picker(L10n.t("推理等级", "Thinking"), selection: $thinking) {
                        Text(L10n.t("默认", "Default")).tag("")
                        ForEach(ThinkingLevel.allCases, id: \.rawValue) { Text($0.rawValue).tag($0.rawValue) }
                    }.frame(width: 150)
                }
                if modelChoice == "custom" {
                    HStack {
                        PiTaskTextField("Provider", text: $provider)
                        PiTaskTextField("Model ID", text: $model)
                    }
                } else if modelChoice == "inherit" {
                    if let parentError { Text(parentError).foregroundStyle(.red) }
                    else if let parentModel { Text(parentModel.provider + "/" + parentModel.modelId).font(.caption) }
                    else { ProgressView().controlSize(.small) }
                }
            }
        }
        .onChange(of: parentId) { _, _ in
            parentModel = nil
            if parentId.isEmpty && modelChoice == "inherit" { modelChoice = "" }
        }
        .task(id: modelChoice == "inherit" ? parentId : "") {
            parentModel = nil
            parentError = nil
            guard modelChoice == "inherit", !parentId.isEmpty else { return }
            do {
                let session = try await appState.runtime.session(for: parentId)
                let snapshot = try await session.getStateSnapshot()
                guard !Task.isCancelled else { return }
                guard !snapshot.provider.isEmpty && !snapshot.modelId.isEmpty else { throw PiTaskError.notReady("Parent model unavailable") }
                parentModel = snapshot
            } catch { if !Task.isCancelled { parentError = error.localizedDescription } }
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                HStack(spacing: 8) {
                    PiTaskModuleIconBadge(.task, size: 26)
                    Text(
                        !parentId.isEmpty
                            ? L10n.t("新建子任务 · \(parentId)", "New Subtask · \(parentId)")
                            : (kind == .steward ? L10n.t("新建常驻主控", "New Project Steward") : L10n.t("新建任务", "New Task"))
                    )
                        .font(.system(size: 15, weight: .semibold))
                }
                Spacer()
                Button {
                    isPresented = false
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(.secondary)
                        .frame(width: 24, height: 24)
                        .background(PiTaskTheme.surfaceElevated, in: Circle())
                }
                .buttonStyle(.plain)
            }

            PiTaskFormField(L10n.t("任务标题", "Task Title")) {
                PiTaskTextField(L10n.t("例如：支付回调链路异常排查与补偿", "e.g. Payment callback retry investigation"), text: $title)
            }

            if parentId.isEmpty {
                PiTaskFormField(L10n.t("任务类型", "Task Type")) {
                    PiTaskSegmentedBar(
                        selection: $kind,
                        items: [
                            PiTaskSegmentedItem(TaskKind.standard, title: L10n.t("普通任务", "Standard Task")),
                            PiTaskSegmentedItem(TaskKind.steward, title: L10n.t("常驻主控", "Project Steward")),
                        ],
                        compact: true
                    )
                }
            }

            HStack(spacing: 12) {
                PiTaskFormField(L10n.t("初始状态", "Initial Status")) {
                    PiTaskSegmentedBar(
                        selection: $status,
                        items: [
                            PiTaskSegmentedItem(TaskStatus.active, title: L10n.t("进行中", "Active")),
                            PiTaskSegmentedItem(TaskStatus.todo, title: L10n.t("待办", "Todo")),
                        ],
                        compact: true
                    )
                }
                .frame(width: 150)

                PiTaskFormField(L10n.t("关联项目（可选）", "Project (Optional)")) {
                    PiTaskSelect(
                        selection: $selectedProjectId,
                        options: [PiTaskSelectOption("", title: parentId.isEmpty
                            ? L10n.t("无归属项目", "No Project")
                            : L10n.t("继承父任务项目", "Inherit parent project"))]
                            + appState.projects.filter { !$0.archived }.map { PiTaskSelectOption($0.id, title: "\($0.name) (\($0.slug))") },
                        icon: "folder",
                        compact: true
                    )
                }
            }
            .onChange(of: selectedProjectId) { _, newPrimary in
                secondaryProjectIds.remove(newPrimary)
            }

            if !selectedProjectId.isEmpty && (kind == .steward || !secondaryProjectIds.isEmpty) {
                let candidateProjects = appState.projects.filter { !$0.archived && $0.id != selectedProjectId }
                if !candidateProjects.isEmpty {
                    PiTaskFormField(L10n.t("兼管项目（可选，用于新旧多项目合管）", "Secondary Managed Projects (Optional)")) {
                        Menu {
                            ForEach(candidateProjects) { proj in
                                Button {
                                    if secondaryProjectIds.contains(proj.id) {
                                        secondaryProjectIds.remove(proj.id)
                                    } else {
                                        secondaryProjectIds.insert(proj.id)
                                    }
                                } label: {
                                    Label(proj.name, systemImage: secondaryProjectIds.contains(proj.id) ? "checkmark.circle.fill" : "circle")
                                }
                            }
                        } label: {
                            let names = candidateProjects.filter { secondaryProjectIds.contains($0.id) }.map(\.name)
                            HStack(spacing: 6) {
                                Image(systemName: "folder.badge.plus")
                                    .font(.system(size: 11))
                                    .foregroundStyle(.secondary)
                                Text(names.isEmpty ? L10n.t("未选择兼管项目", "None") : names.joined(separator: "、"))
                                    .font(.system(size: 12))
                                    .foregroundStyle(names.isEmpty ? .secondary : .primary)
                                    .lineLimit(1)
                                Spacer()
                                Image(systemName: "chevron.up.chevron.down")
                                    .font(.system(size: 9, weight: .semibold))
                                    .foregroundStyle(.tertiary)
                            }
                            .padding(.horizontal, 8)
                            .padding(.vertical, 5)
                            .background(PiTaskTheme.inputBackground, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                            .overlay(RoundedRectangle(cornerRadius: 7, style: .continuous).stroke(PiTaskTheme.strongBorder, lineWidth: 1))
                        }
                        .menuStyle(.borderlessButton)
                    }
                }
            }

            if kind != .steward {
                PiTaskFormField(L10n.t("归属父任务（可选）", "Parent Task (Optional)")) {
                    TaskPickerButton(
                        selection: $parentId,
                        tasks: appState.allTasks,
                        projects: appState.projects,
                        noneLabel: L10n.t("无（根任务）", "None (Root Task)"),
                        icon: "checklist",
                        defaultProjectFilter: selectedProjectId
                    )
                }
            }

            modelControls

            PiTaskFormField(L10n.t("任务目标（写入任务 README.md，可选）", "Goal (written to Task README.md)")) {
                TextEditor(text: $goal)
                    .font(.system(size: 12.5))
                    .frame(height: 84)
                    .scrollContentBackground(.hidden)
                    .padding(6)
                    .background(PiTaskTheme.inputBackground)
                    .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 7, style: .continuous).stroke(PiTaskTheme.strongBorder, lineWidth: 1))
            }

            HStack {
                Spacer()
                Button(L10n.t("取消", "Cancel")) { isPresented = false }
                    .buttonStyle(PiTaskGhostButtonStyle())
                    .keyboardShortcut(.cancelAction)

                Button {
                    let effectiveParent = (kind == .steward || parentId.isEmpty) ? nil : parentId
                    let orderedSecondary = appState.projects.map(\.id).filter { secondaryProjectIds.contains($0) && $0 != selectedProjectId }
                    if let createdId = appState.createTask(
                        title: title,
                        parentId: effectiveParent,
                        projectId: selectedProjectId,
                        secondaryProjectIds: orderedSecondary,
                        kind: effectiveParent == nil ? kind : .standard,
                        status: status,
                        goal: goal, launch: launch
                    ) {
                        onCreated?(createdId, status)
                        isPresented = false
                    }
                } label: {
                    Label(
                        kind == .steward && parentId.isEmpty ? L10n.t("创建主控", "Create Steward") : L10n.t("创建任务", "Create Task"),
                        systemImage: "plus"
                    )
                }
                .buttonStyle(PiTaskPrimaryButtonStyle(accent: PiTaskModuleAccent.task.color))
                .disabled(title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || (try? launch.arguments()) == nil)
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(width: 480)
        .background(PiTaskTheme.cardBackground)
        .onAppear {
            if let defaultParentId, !defaultParentId.isEmpty {
                parentId = defaultParentId
                kind = .standard
            } else {
                kind = defaultKind
            }
            if case let .project(pid) = appState.projectFilter {
                selectedProjectId = pid
            }
        }
    }
}

// MARK: - Reparent Task Sheet

private struct ReparentTaskSheetView: View {
    @Bindable var appState: PiTaskAppState
    let task: TaskRecord
    let onDismiss: () -> Void
    let onSaved: (String?) -> Void

    @State private var selectedParentId: String

    init(
        appState: PiTaskAppState,
        task: TaskRecord,
        onDismiss: @escaping () -> Void,
        onSaved: @escaping (String?) -> Void
    ) {
        self.appState = appState
        self.task = task
        self.onDismiss = onDismiss
        self.onSaved = onSaved
        let currentParent = (task.parentId?.isEmpty == false) ? (task.parentId ?? "") : ""
        self._selectedParentId = State(initialValue: currentParent)
    }

    var body: some View {
        let excluded = appState.descendantTaskIds(of: task.id)
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Image(systemName: "arrow.up.and.down.text.horizontal")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(PiTaskTheme.accent)
                Text(L10n.t("调整父子层级", "Move Task Hierarchy"))
                    .font(.system(size: 14, weight: .semibold))
                Spacer()
            }

            VStack(alignment: .leading, spacing: 4) {
                Text(task.title)
                    .font(.system(size: 13, weight: .medium))
                    .lineLimit(2)
                Text(task.id)
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundStyle(.secondary)
            }
            .padding(10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(PiTaskTheme.inputBackground)
            )

            VStack(alignment: .leading, spacing: 6) {
                Text(L10n.t("目标父任务", "Target Parent Task"))
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(.secondary)
                TaskPickerButton(
                    selection: $selectedParentId,
                    tasks: appState.allTasks,
                    projects: appState.projects,
                    noneLabel: L10n.t("无（独立根任务）", "None (Independent Root Task)"),
                    icon: "arrow.turn.down.right",
                    excludingTaskIds: excluded,
                    defaultProjectFilter: task.projectId
                )
                Text(L10n.t(
                    "仅更新任务层级关系，磁盘目录 tasks/\(task.id) 保持不变。",
                    "Only updates logical hierarchy; the directory tasks/\(task.id) stays unchanged."
                ))
                .font(.system(size: 11))
                .foregroundStyle(.tertiary)
            }

            Spacer(minLength: 0)

            HStack {
                Button(L10n.t("取消", "Cancel")) {
                    onDismiss()
                }
                .keyboardShortcut(.cancelAction)

                Spacer()

                Button(L10n.t("保存", "Save")) {
                    let target: String? = selectedParentId.isEmpty ? nil : selectedParentId
                    if appState.updateTaskParent(taskId: task.id, parentId: target) {
                        onSaved(target)
                    }
                }
                .buttonStyle(PiTaskPrimaryButtonStyle(accent: PiTaskModuleAccent.task.color))
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(18)
        .frame(width: 420, height: 245)
    }
}

// MARK: - Task Tree Drag-and-Drop Reorder Delegate

private struct TaskRowDropDelegate: DropDelegate {
    let targetTaskId: String
    let targetParentId: String?
    let targetTaskKind: TaskKind
    let rowHeight: CGFloat
    @Binding var draggingTaskId: String?
    @Binding var draggingParentId: String?
    @Binding var draggingTaskKind: TaskKind?
    @Binding var dropTarget: TaskDropTarget?
    let onReorder: (_ sourceId: String, _ targetId: String, _ insertAfter: Bool) -> Void

    private var isSelfTarget: Bool {
        guard let sourceId = draggingTaskId else { return false }
        return sourceId == targetTaskId
    }

    private var canAcceptDrop: Bool {
        guard let sourceId = draggingTaskId, sourceId != targetTaskId else { return false }
        guard draggingParentId == targetParentId else { return false }
        if targetParentId == nil {
            return (draggingTaskKind ?? .standard) == targetTaskKind
        }
        return true
    }

    func validateDrop(info: DropInfo) -> Bool {
        isSelfTarget || canAcceptDrop
    }

    func dropEntered(info: DropInfo) {
        if isSelfTarget {
            if dropTarget != nil { dropTarget = nil }
            return
        }
        guard canAcceptDrop else { return }
        let insertAfter = info.location.y >= max(12, rowHeight) * 0.5
        let next = TaskDropTarget(taskId: targetTaskId, insertAfter: insertAfter)
        if dropTarget != next {
            dropTarget = next
        }
    }

    func dropUpdated(info: DropInfo) -> DropProposal? {
        if isSelfTarget {
            if dropTarget != nil { dropTarget = nil }
            return DropProposal(operation: .move)
        }
        guard canAcceptDrop else {
            return DropProposal(operation: .forbidden)
        }
        let insertAfter = info.location.y >= max(12, rowHeight) * 0.5
        let next = TaskDropTarget(taskId: targetTaskId, insertAfter: insertAfter)
        if dropTarget != next {
            dropTarget = next
        }
        return DropProposal(operation: .move)
    }

    func dropExited(info: DropInfo) {
        if dropTarget?.taskId == targetTaskId {
            dropTarget = nil
        }
    }

    func performDrop(info: DropInfo) -> Bool {
        let wasSelf = isSelfTarget
        let accepted = canAcceptDrop
        let sourceId = draggingTaskId
        let insertAfter = info.location.y >= max(12, rowHeight) * 0.5
        draggingTaskId = nil
        draggingParentId = nil
        draggingTaskKind = nil
        dropTarget = nil
        if wasSelf {
            return true
        }
        guard let sourceId, accepted else {
            return false
        }
        onReorder(sourceId, targetTaskId, insertAfter)
        return true
    }
}
