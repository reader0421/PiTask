import PiTaskCore
import PiTaskDesignSystem
import SwiftUI

/// Global Inbox Summary & Reading View (ported from Workbench TaskInboxSummaryView).
struct GlobalInboxSummaryView: View {
    @Bindable var appState: PiTaskAppState
    let onJumpToTask: (String) -> Void

    @State private var filterMode: InboxFilterMode = .unread
    @State private var onlyAlertLevels = false
    @State private var searchText = ""
    @State private var selectedGroupTaskID: String?

    private enum InboxFilterMode: String, CaseIterable, Identifiable {
        case unread = "未读"
        case all = "全部"
        var id: String { rawValue }
    }

    private struct TaskInboxGroup: Identifiable {
        let taskId: String
        let task: TaskRecord?
        let projectName: String?
        let items: [InboxMessage]

        var id: String { taskId }
        var unreadCount: Int { items.filter { $0.state == .unread }.count }
        var latestItem: InboxMessage? { items.first }
        var maxSeverityRank: Int {
            items.filter { $0.state == .unread }.map(\.levelRank).max()
                ?? items.map(\.levelRank).max()
                ?? 0
        }
        var displayTitle: String { task?.title ?? taskId }
    }

    private var taskByID: [String: TaskRecord] {
        Dictionary(uniqueKeysWithValues: appState.allTasks.map { ($0.id, $0) })
    }

    private var projectNameByKey: [String: String] {
        var map: [String: String] = [:]
        for p in appState.projects {
            map[p.id] = p.name
            map[p.slug] = p.name
        }
        return map
    }

    private var unreadTotalCount: Int {
        appState.allInboxItems.filter { $0.state == .unread }.count
    }

    private var filteredItems: [InboxMessage] {
        let q = searchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let tasks = taskByID
        return appState.allInboxItems.filter { item in
            if filterMode == .unread && item.state != .unread { return false }
            if onlyAlertLevels && item.level == .ok { return false }
            guard !q.isEmpty else { return true }
            let taskTitle = tasks[item.toTaskId]?.title.lowercased() ?? ""
            return item.summary.lowercased().contains(q)
                || item.toTaskId.lowercased().contains(q)
                || item.fromTaskId.lowercased().contains(q)
                || item.ref.lowercased().contains(q)
                || item.actor.lowercased().contains(q)
                || taskTitle.contains(q)
        }
    }

    private var groups: [TaskInboxGroup] {
        let tasks = taskByID
        let projects = projectNameByKey
        let grouped = Dictionary(grouping: filteredItems, by: \.toTaskId)
        return grouped.map { taskId, items in
            let sortedItems = items.sorted { lhs, rhs in
                if lhs.state != rhs.state { return lhs.state == .unread }
                return lhs.id > rhs.id
            }
            let task = tasks[taskId]
            let projName = task.flatMap { t in t.projectId.isEmpty ? nil : projects[t.projectId] }
            return TaskInboxGroup(taskId: taskId, task: task, projectName: projName, items: sortedItems)
        }
        .sorted { lhs, rhs in
            if (lhs.unreadCount > 0) != (rhs.unreadCount > 0) { return lhs.unreadCount > 0 }
            if lhs.maxSeverityRank != rhs.maxSeverityRank { return lhs.maxSeverityRank > rhs.maxSeverityRank }
            return (lhs.latestItem?.id ?? 0) > (rhs.latestItem?.id ?? 0)
        }
    }

    private var activeGroup: TaskInboxGroup? {
        guard let selectedGroupTaskID else { return nil }
        return groups.first { $0.taskId == selectedGroupTaskID }
    }

    var body: some View {
        PiTaskSplitLayout(sidebarWidth: 310, minSidebarWidth: 250, maxSidebarWidth: 400) {
            leftSidebar
        } detail: {
            readingStage
        }
    }

    private var leftSidebar: some View {
        VStack(spacing: 0) {
            VStack(spacing: 8) {
                PiTaskSearchField(L10n.t("搜索任务、信件内容、来源...", "Search tasks, content, sender..."), text: $searchText)

                HStack(spacing: 6) {
                    filterPill(
                        title: L10n.t("未读", "Unread"),
                        count: unreadTotalCount,
                        isSelected: filterMode == .unread,
                        color: PiTaskTheme.warnColor
                    ) { filterMode = .unread }

                    filterPill(
                        title: L10n.t("全部", "All"),
                        count: appState.allInboxItems.count,
                        isSelected: filterMode == .all,
                        color: PiTaskModuleAccent.task.color
                    ) { filterMode = .all }

                    Spacer(minLength: 4)

                    Button {
                        onlyAlertLevels.toggle()
                    } label: {
                        HStack(spacing: 3) {
                            Image(systemName: "exclamationmark.triangle.fill")
                                .font(.system(size: 10))
                            Text(L10n.t("仅告警", "Alerts"))
                                .font(.system(size: 11, weight: .medium))
                        }
                        .foregroundStyle(onlyAlertLevels ? PiTaskTheme.errorColor : .secondary)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 4)
                        .background(
                            RoundedRectangle(cornerRadius: 6, style: .continuous)
                                .fill(onlyAlertLevels ? PiTaskTheme.errorColor.opacity(0.14) : PiTaskTheme.inputBackground)
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: 6, style: .continuous)
                                .stroke(onlyAlertLevels ? PiTaskTheme.errorColor.opacity(0.4) : PiTaskTheme.subtleBorder, lineWidth: 1)
                        )
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(10)

            Rectangle().fill(PiTaskTheme.subtleBorder).frame(height: 1)

            // "All Tasks Summary" row
            Button {
                selectedGroupTaskID = nil
            } label: {
                HStack(spacing: 8) {
                    Image(systemName: "tray.full.fill")
                        .font(.system(size: 12))
                        .foregroundStyle(unreadTotalCount > 0 ? PiTaskTheme.warnColor : .secondary)
                    Text(L10n.t("全部任务汇总", "All Tasks Summary"))
                        .font(.system(size: 12.5, weight: selectedGroupTaskID == nil ? .semibold : .medium))
                    Spacer()
                    PiTaskStatusBadge("\(filteredItems.count)", tone: unreadTotalCount > 0 ? .warn : .neutral)
                }
                .pitaskSidebarRow(isSelected: selectedGroupTaskID == nil, accent: PiTaskModuleAccent.task.color)
            }
            .buttonStyle(.plain)
            .padding(.horizontal, 8)
            .padding(.top, 8)

            if groups.isEmpty {
                PiTaskEmptyState(
                    icon: "tray",
                    title: filterMode == .unread ? L10n.t("暂无未读信件", "No Unread Inbox") : L10n.t("暂无收件箱记录", "Inbox Empty"),
                    accent: PiTaskModuleAccent.task.color
                )
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 3) {
                        ForEach(groups) { group in
                            Button {
                                selectedGroupTaskID = group.taskId
                            } label: {
                                VStack(alignment: .leading, spacing: 3) {
                                    HStack(spacing: 6) {
                                        Text(group.displayTitle)
                                            .font(.system(size: 12.5, weight: selectedGroupTaskID == group.taskId ? .semibold : .medium))
                                            .foregroundStyle(.primary)
                                            .lineLimit(1)
                                        Spacer()
                                        if group.unreadCount > 0 {
                                            PiTaskStatusBadge("\(group.unreadCount)", tone: group.maxSeverityRank >= 2 ? .error : .warn)
                                        }
                                    }
                                    HStack(spacing: 6) {
                                        Text(group.taskId)
                                            .font(.system(size: 10, design: .monospaced))
                                            .foregroundStyle(.secondary)
                                        if let proj = group.projectName {
                                            Text(proj)
                                                .font(.system(size: 10))
                                                .foregroundStyle(.tertiary)
                                                .lineLimit(1)
                                        }
                                    }
                                    if let latest = group.latestItem {
                                        Text(latest.summary)
                                            .font(.system(size: 11))
                                            .foregroundStyle(.secondary)
                                            .lineLimit(1)
                                    }
                                }
                                .pitaskSidebarRow(isSelected: selectedGroupTaskID == group.taskId, accent: PiTaskModuleAccent.task.color)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(8)
                }
            }
        }
    }

    private var readingStage: some View {
        let displayGroups = activeGroup.map { [$0] } ?? groups
        return VStack(spacing: 0) {
            HStack(spacing: 10) {
                if let g = activeGroup {
                    Text(g.displayTitle)
                        .font(.system(size: 15, weight: .semibold))
                        .lineLimit(1)
                    PiTaskStatusBadge(g.taskId, tone: .tinted(PiTaskModuleAccent.task.color))
                } else {
                    Text(L10n.t("收件箱全局汇总", "Global Inbox Summary"))
                        .font(.system(size: 15, weight: .semibold))
                    PiTaskStatusBadge(L10n.t("\(groups.count) 个任务 · \(filteredItems.count) 条", "\(groups.count) tasks · \(filteredItems.count) items"), tone: .neutral)
                }
                Spacer()
                if let g = activeGroup {
                    if g.unreadCount > 0 {
                        Button {
                            appState.feedUnreadInboxToStream(taskId: g.taskId)
                            onJumpToTask(g.taskId)
                        } label: {
                            Label(L10n.t("喂入对话并前往", "Feed & Open"), systemImage: "paperplane")
                        }
                        .buttonStyle(PiTaskPrimaryButtonStyle(accent: PiTaskTheme.warnColor))

                        Button(L10n.t("本任务全部已读", "Ack Task")) {
                            appState.ackAllInbox(taskId: g.taskId)
                        }
                        .buttonStyle(PiTaskGhostButtonStyle())
                    }
                    Button {
                        onJumpToTask(g.taskId)
                    } label: {
                        Label(L10n.t("打开任务", "Open Task"), systemImage: "arrow.right.circle")
                    }
                    .buttonStyle(PiTaskGhostButtonStyle())
                }
            }
            .padding(.horizontal, 18)
            .padding(.vertical, 12)
            .background(PiTaskTheme.headerBackground)

            Rectangle().fill(PiTaskTheme.subtleBorder).frame(height: 1)

            if displayGroups.isEmpty {
                PiTaskEmptyState(
                    icon: "tray",
                    title: L10n.t("收件箱已清空", "Inbox All Clear"),
                    subtitle: L10n.t("定时巡检异常或子任务回执都会汇总到这里，可一键跳转到任务或喂入 Pi 对话流。", "Scheduled alerts and subtask reports appear here."),
                    accent: PiTaskModuleAccent.task.color
                )
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 14) {
                        ForEach(displayGroups) { group in
                            groupCard(group)
                        }
                    }
                    .padding(18)
                }
            }
        }
        .background(PiTaskTheme.canvasBackground)
    }

    private func groupCard(_ group: TaskInboxGroup) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Text(group.displayTitle)
                    .font(.system(size: 13.5, weight: .semibold))
                PiTaskStatusBadge(group.taskId, tone: .neutral)
                if group.unreadCount > 0 {
                    PiTaskStatusBadge(L10n.t("\(group.unreadCount) 未读", "\(group.unreadCount) unread"), tone: .warn, showDot: true)
                }
                Spacer()
                if group.unreadCount > 0 {
                    Button(L10n.t("喂入对话", "Feed")) {
                        appState.feedUnreadInboxToStream(taskId: group.taskId)
                        onJumpToTask(group.taskId)
                    }
                    .buttonStyle(PiTaskGhostButtonStyle())

                    Button(L10n.t("全部已读", "Ack All")) {
                        appState.ackAllInbox(taskId: group.taskId)
                    }
                    .buttonStyle(PiTaskGhostButtonStyle())
                }
                Button(L10n.t("前往任务 →", "Open Task →")) {
                    onJumpToTask(group.taskId)
                }
                .buttonStyle(PiTaskGhostButtonStyle())
            }

            ForEach(group.items) { item in
                HStack(alignment: .top, spacing: 10) {
                    VStack(alignment: .leading, spacing: 5) {
                        HStack(spacing: 6) {
                            PiTaskStatusBadge(item.kind.rawValue, tone: .neutral)
                            PiTaskStatusBadge(item.level.rawValue.uppercased(), tone: levelTone(item.level), showDot: true)
                            if item.state == .acked {
                                PiTaskStatusBadge(L10n.t("已读", "Acked"), tone: .neutral)
                            }
                            Text(L10n.t("来自 \(item.fromTaskId)", "from \(item.fromTaskId)"))
                                .font(.system(size: 11, weight: .medium, design: .monospaced))
                                .foregroundStyle(.secondary)
                            Text(ISO8601Clock.formatLocalShort(item.createdAt))
                                .font(.system(size: 11, design: .monospaced))
                                .foregroundStyle(.tertiary)
                        }
                        Text(item.summary)
                            .font(.system(size: 13))
                            .lineSpacing(3)
                            .textSelection(.enabled)
                    }
                    Spacer(minLength: 8)
                    if item.state == .unread {
                        Button(L10n.t("已读", "Ack")) {
                            appState.ackInboxMessage(id: item.id)
                        }
                        .buttonStyle(PiTaskGhostButtonStyle())
                    }
                }
                .padding(10)
                .background(
                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                        .fill(item.state == .unread ? PiTaskTheme.inputBackground : Color.clear)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                        .stroke(item.state == .unread ? PiTaskTheme.subtleBorder : PiTaskTheme.subtleBorder.opacity(0.5), lineWidth: 1)
                )
            }
        }
        .pitaskCard(padding: 14, highlighted: group.unreadCount > 0, accent: group.maxSeverityRank >= 2 ? PiTaskTheme.errorColor : PiTaskTheme.warnColor)
    }

    private func filterPill(title: String, count: Int, isSelected: Bool, color: Color, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 4) {
                Text(title).font(.system(size: 11.5, weight: isSelected ? .semibold : .medium))
                Text("\(count)")
                    .font(.system(size: 10, weight: .semibold).monospacedDigit())
                    .padding(.horizontal, 5)
                    .padding(.vertical, 0.5)
                    .background((isSelected ? color : Color.secondary).opacity(0.18), in: Capsule())
            }
            .foregroundStyle(isSelected ? color : .secondary)
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .background(
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill(isSelected ? color.opacity(0.14) : PiTaskTheme.inputBackground)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .stroke(isSelected ? color.opacity(0.4) : PiTaskTheme.subtleBorder, lineWidth: 1)
            )
        }
        .buttonStyle(.plain)
    }

    private func levelTone(_ level: CheckpointLevel) -> PiTaskBadgeTone {
        switch level {
        case .ok: return .ok
        case .warn: return .warn
        case .error: return .error
        }
    }
}

private extension InboxMessage {
    var levelRank: Int {
        switch level {
        case .error: return 2
        case .warn: return 1
        case .ok: return 0
        }
    }
}
