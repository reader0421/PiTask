import PiTaskCore
import PiTaskDesignSystem
import SwiftUI

/// Reusable, searchable, status-filtered tree task picker.
/// Defaults to showing only `.active` tasks; users explicitly opt into `.todo`, `.done`, or `.archived`.
/// Emphasizes full task titles while de-emphasizing task IDs.
struct TaskPickerButton: View {
    @Binding var selection: String
    let tasks: [TaskRecord]
    let projects: [ProjectDefinition]
    var noneLabel: String = L10n.t("无（根任务）", "None (Root Task)")
    var icon: String = "checklist"
    var excludingTaskIds: Set<String> = []
    var defaultProjectFilter: String = ""

    @State private var showPopover = false

    private var selectedTask: TaskRecord? {
        guard !selection.isEmpty else { return nil }
        return tasks.first { $0.id == selection }
    }

    var body: some View {
        HStack(spacing: 4) {
            Button {
                showPopover.toggle()
            } label: {
                HStack(spacing: 7) {
                    Image(systemName: icon)
                        .font(.system(size: 11.5))
                        .foregroundStyle(.secondary)

                    if let task = selectedTask {
                        HStack(spacing: 6) {
                            Circle()
                                .fill(taskStatusColor(task.status))
                                .frame(width: 6.5, height: 6.5)
                            Text(task.title)
                                .font(.system(size: 12.5, weight: .medium))
                                .foregroundStyle(.primary)
                                .lineLimit(1)
                                .truncationMode(.tail)
                            Text(task.id)
                                .font(.system(size: 10, design: .monospaced))
                                .foregroundStyle(.tertiary)
                                .lineLimit(1)
                        }
                    } else {
                        Text(noneLabel)
                            .font(.system(size: 12.5))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }

                    Spacer(minLength: 4)

                    Image(systemName: "chevron.up.chevron.down")
                        .font(.system(size: 9.5, weight: .semibold))
                        .foregroundStyle(.tertiary)
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 6.5)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(
                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                        .fill(PiTaskTheme.inputBackground)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                        .stroke(showPopover ? PiTaskTheme.accent.opacity(0.65) : PiTaskTheme.strongBorder, lineWidth: 1)
                )
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .popover(isPresented: $showPopover, arrowEdge: .bottom) {
                TaskPickerPopover(
                    selection: $selection,
                    isPresented: $showPopover,
                    tasks: tasks,
                    projects: projects,
                    noneLabel: noneLabel,
                    excludingTaskIds: excludingTaskIds,
                    initialProjectFilter: defaultProjectFilter
                )
            }

            if !selection.isEmpty {
                Button {
                    selection = ""
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: 12))
                        .foregroundStyle(.tertiary)
                }
                .buttonStyle(.plain)
                .help(L10n.t("清除选择", "Clear selection"))
            }
        }
    }
}

private struct TaskPickerPopover: View {
    @Binding var selection: String
    @Binding var isPresented: Bool
    let tasks: [TaskRecord]
    let projects: [ProjectDefinition]
    let noneLabel: String
    let excludingTaskIds: Set<String>

    @State private var searchText = ""
    @State private var enabledStatuses: Set<TaskStatus> = [.active]
    @State private var projectFilter: String
    @State private var collapsedIds: Set<String> = []
    @FocusState private var searchFocused: Bool

    init(
        selection: Binding<String>,
        isPresented: Binding<Bool>,
        tasks: [TaskRecord],
        projects: [ProjectDefinition],
        noneLabel: String,
        excludingTaskIds: Set<String>,
        initialProjectFilter: String
    ) {
        self._selection = selection
        self._isPresented = isPresented
        self.tasks = tasks
        self.projects = projects
        self.noneLabel = noneLabel
        self.excludingTaskIds = excludingTaskIds
        _projectFilter = State(initialValue: initialProjectFilter)
    }

    private var projectNameById: [String: String] {
        Dictionary(uniqueKeysWithValues: projects.map { ($0.id, $0.name) })
    }

    private var activeProjects: [ProjectDefinition] {
        projects.filter { !$0.archived }.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    private struct FlattenedNode: Identifiable {
        let task: TaskRecord
        let depth: Int
        let hasChildren: Bool
        let isContextOnly: Bool
        var id: String { task.id }
    }

    private var visibleRows: [FlattenedNode] {
        let eligible = tasks.filter { !excludingTaskIds.contains($0.id) }
        let byId = Dictionary(uniqueKeysWithValues: eligible.map { ($0.id, $0) })
        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()

        func matches(_ task: TaskRecord) -> Bool {
            guard enabledStatuses.contains(task.status) else { return false }
            if projectFilter == "__none__" {
                if !task.projectId.isEmpty { return false }
            } else if !projectFilter.isEmpty {
                if task.projectId != projectFilter { return false }
            }
            if !query.isEmpty {
                let projName = projectNameById[task.projectId]?.lowercased() ?? ""
                return task.title.lowercased().contains(query)
                    || task.id.lowercased().contains(query)
                    || projName.contains(query)
            }
            return true
        }

        var matchedIds = Set<String>()
        for task in eligible where matches(task) {
            matchedIds.insert(task.id)
        }

        // Include ancestors of matched tasks so tree hierarchy stays intact
        var includedIds = matchedIds
        for id in matchedIds {
            var cursor = byId[id]?.parentId
            var guardCount = 0
            while let pid = cursor, guardCount < 16 {
                guardCount += 1
                if byId[pid] != nil {
                    includedIds.insert(pid)
                    cursor = byId[pid]?.parentId
                } else {
                    break
                }
            }
        }

        let includedTasks = eligible.filter { includedIds.contains($0.id) }
        var childrenMap: [String?: [TaskRecord]] = [:]
        for task in includedTasks {
            let parentKey: String? = {
                if let pid = task.parentId, includedIds.contains(pid) {
                    return pid
                }
                return nil
            }()
            childrenMap[parentKey, default: []].append(task)
        }
        for key in childrenMap.keys {
            childrenMap[key]?.sort { a, b in
                if a.sortOrder != b.sortOrder { return a.sortOrder < b.sortOrder }
                return a.updatedAt > b.updatedAt
            }
        }

        var result: [FlattenedNode] = []
        let forceExpand = !query.isEmpty

        func visit(parentId: String?, depth: Int) {
            guard let list = childrenMap[parentId] else { return }
            for task in list {
                let kids = childrenMap[task.id] ?? []
                let isContextOnly = !matchedIds.contains(task.id)
                result.append(FlattenedNode(
                    task: task,
                    depth: depth,
                    hasChildren: !kids.isEmpty,
                    isContextOnly: isContextOnly
                ))
                if !kids.isEmpty, (forceExpand || !collapsedIds.contains(task.id)) {
                    visit(parentId: task.id, depth: depth + 1)
                }
            }
        }

        visit(parentId: nil, depth: 0)
        return result
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            // Search box
            HStack(spacing: 6) {
                Image(systemName: "magnifyingglass")
                    .font(.system(size: 11.5))
                    .foregroundStyle(.secondary)
                TextField(L10n.t("搜索任务标题、项目或 ID…", "Search task title, project, or ID…"), text: $searchText)
                    .textFieldStyle(.plain)
                    .font(.system(size: 12.5))
                    .focused($searchFocused)
                if !searchText.isEmpty {
                    Button {
                        searchText = ""
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .font(.system(size: 11))
                            .foregroundStyle(.tertiary)
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 9)
            .padding(.vertical, 6)
            .background(
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .fill(PiTaskTheme.inputBackground)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .stroke(PiTaskTheme.strongBorder, lineWidth: 1)
            )

            // Status filter chips (default: active only; others opt-in)
            HStack(spacing: 6) {
                statusToggleChip(.active, title: L10n.t("进行中", "Active"))
                statusToggleChip(.todo, title: L10n.t("待办", "Todo"))
                statusToggleChip(.done, title: L10n.t("已完成", "Done"))
                statusToggleChip(.archived, title: L10n.t("已归档", "Archived"))
                Spacer(minLength: 4)
            }

            if !activeProjects.isEmpty {
                PiTaskSelect(
                    selection: $projectFilter,
                    options: [
                        PiTaskSelectOption("", title: L10n.t("全部项目", "All Projects")),
                        PiTaskSelectOption("__none__", title: L10n.t("无归属项目", "No Project")),
                    ] + activeProjects.map { PiTaskSelectOption($0.id, title: $0.name) },
                    icon: "folder",
                    compact: true
                )
            }

            Rectangle().fill(PiTaskTheme.subtleBorder).frame(height: 1)

            // Tree list
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 2) {
                    // None / clear option
                    Button {
                        selection = ""
                        isPresented = false
                    } label: {
                        HStack(spacing: 8) {
                            Image(systemName: "minus.circle")
                                .font(.system(size: 11.5))
                                .foregroundStyle(.secondary)
                            Text(noneLabel)
                                .font(.system(size: 12.5, weight: selection.isEmpty ? .semibold : .regular))
                                .foregroundStyle(selection.isEmpty ? PiTaskTheme.accent : .secondary)
                            Spacer()
                            if selection.isEmpty {
                                Image(systemName: "checkmark")
                                    .font(.system(size: 11, weight: .semibold))
                                    .foregroundStyle(PiTaskTheme.accent)
                            }
                        }
                        .padding(.horizontal, 8)
                        .padding(.vertical, 6)
                        .background(
                            RoundedRectangle(cornerRadius: 6, style: .continuous)
                                .fill(selection.isEmpty ? PiTaskTheme.accent.opacity(0.10) : Color.clear)
                        )
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)

                    if visibleRows.isEmpty {
                        VStack(spacing: 6) {
                            Text(L10n.t("没有匹配的任务", "No matching tasks"))
                                .font(.system(size: 12.5, weight: .medium))
                                .foregroundStyle(.secondary)
                            Text(L10n.t("默认仅显示「进行中」任务，可点击上方状态筛选查看更多。", "Only Active tasks are shown by default. Toggle other statuses above to see more."))
                                .font(.system(size: 11))
                                .foregroundStyle(.tertiary)
                                .multilineTextAlignment(.center)
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 28)
                    } else {
                        ForEach(visibleRows) { node in
                            taskRow(node)
                        }
                    }
                }
            }
            .frame(maxHeight: 310)
        }
        .padding(12)
        .frame(width: 440)
        .background(PiTaskTheme.cardBackground)
        .onAppear {
            DispatchQueue.main.async { searchFocused = true }
        }
    }

    private func statusToggleChip(_ status: TaskStatus, title: String) -> some View {
        let isOn = enabledStatuses.contains(status)
        let color = taskStatusColor(status)
        return Button {
            if isOn {
                if enabledStatuses.count > 1 {
                    enabledStatuses.remove(status)
                }
            } else {
                enabledStatuses.insert(status)
            }
        } label: {
            HStack(spacing: 4) {
                Circle()
                    .fill(isOn ? color : Color.secondary.opacity(0.35))
                    .frame(width: 6, height: 6)
                Text(title)
                    .font(.system(size: 11, weight: isOn ? .semibold : .regular))
            }
            .foregroundStyle(isOn ? .primary : .secondary)
            .padding(.horizontal, 8)
            .padding(.vertical, 3.5)
            .background(
                Capsule()
                    .fill(isOn ? color.opacity(0.14) : Color.primary.opacity(0.04))
            )
            .overlay(
                Capsule()
                    .stroke(isOn ? color.opacity(0.45) : PiTaskTheme.subtleBorder, lineWidth: 1)
            )
        }
        .buttonStyle(.plain)
    }

    private func taskRow(_ node: FlattenedNode) -> some View {
        let task = node.task
        let isSelected = selection == task.id
        let isCollapsed = collapsedIds.contains(task.id)
        let projName = projectNameById[task.projectId]

        return HStack(alignment: .top, spacing: 6) {
            if node.depth > 0 {
                Spacer()
                    .frame(width: CGFloat(node.depth) * 16)
            }

            if node.hasChildren {
                Button {
                    if isCollapsed {
                        collapsedIds.remove(task.id)
                    } else {
                        collapsedIds.insert(task.id)
                    }
                } label: {
                    Image(systemName: isCollapsed ? "chevron.right" : "chevron.down")
                        .font(.system(size: 9.5, weight: .semibold))
                        .foregroundStyle(.tertiary)
                        .frame(width: 14, height: 18)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            } else {
                Spacer().frame(width: 14)
            }

            Button {
                selection = task.id
                isPresented = false
            } label: {
                HStack(alignment: .top, spacing: 7) {
                    Circle()
                        .fill(taskStatusColor(task.status))
                        .frame(width: 7, height: 7)
                        .padding(.top, 5)

                    VStack(alignment: .leading, spacing: 2) {
                        Text(task.title)
                            .font(.system(size: 12.5, weight: isSelected ? .semibold : .medium))
                            .foregroundStyle(node.isContextOnly ? .secondary : .primary)
                            .lineLimit(2)
                            .fixedSize(horizontal: false, vertical: true)
                            .multilineTextAlignment(.leading)

                        HStack(spacing: 6) {
                            Text(task.id)
                                .font(.system(size: 10, design: .monospaced))
                                .foregroundStyle(.tertiary)
                            if let projName, !projName.isEmpty {
                                Text("·")
                                    .font(.system(size: 10))
                                    .foregroundStyle(.quaternary)
                                Text(projName)
                                    .font(.system(size: 10.5))
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                            }
                            if node.isContextOnly {
                                Text(L10n.t("（上级上下文）", "(ancestor)"))
                                    .font(.system(size: 10))
                                    .foregroundStyle(.tertiary)
                            }
                        }
                    }

                    Spacer(minLength: 4)

                    if isSelected {
                        Image(systemName: "checkmark")
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(PiTaskTheme.accent)
                            .padding(.top, 3)
                    }
                }
                .padding(.horizontal, 6)
                .padding(.vertical, 5)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .fill(isSelected ? PiTaskTheme.accent.opacity(0.10) : Color.clear)
                )
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 4)
    }
}

private func taskStatusColor(_ status: TaskStatus) -> Color {
    switch status {
    case .active: return PiTaskTheme.okColor
    case .todo: return PiTaskTheme.infoColor
    case .done: return Color.secondary
    case .archived: return Color.secondary.opacity(0.55)
    }
}
