import PiTaskCore
import PiTaskDesignSystem
import SwiftUI

/// Global Todos Pool View (ported from Workbench TodosTabView).
struct GlobalTodosPoolView: View {
    @Bindable var appState: PiTaskAppState
    let onJumpToTask: (String) -> Void

    enum ScopeFilter: String, CaseIterable {
        case all
        case projectBacklog
        case staleClosedTask
    }

    @State private var selectedScope: ScopeFilter = .all
    @State private var selectedBucket: TodoDueBucket? = nil
    @State private var selectedProjectFilter = "" // "" = all, "__standalone__" = no project, else projectId
    @State private var showClosed = false
    @State private var newTitle = ""
    @State private var newDue = ""
    @State private var newProjectId = ""
    @State private var newTaskId = ""
    @State private var editingTodoId: String? = nil

    private let activeBuckets: [TodoDueBucket] = [.overdue, .today, .soon, .later, .unscheduled]

    private var activeProjects: [ProjectDefinition] {
        appState.projects.filter { !$0.archived }.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    private var taskByID: [String: TaskRecord] {
        Dictionary(uniqueKeysWithValues: appState.allTasks.map { ($0.id, $0) })
    }

    private func isBoundToClosedTask(_ todo: TodoRecord) -> Bool {
        guard let tid = todo.taskId, !tid.isEmpty, let task = taskByID[tid] else { return false }
        return task.status == .done || task.status == .archived
    }

    private var projectFilteredTodos: [TodoRecord] {
        appState.allTodos.filter { todo in
            if selectedProjectFilter == "__standalone__" {
                return todo.projectId.isEmpty
            }
            if !selectedProjectFilter.isEmpty {
                return todo.projectId == selectedProjectFilter
            }
            return true
        }
    }

    private var projectBacklogOpenCount: Int {
        projectFilteredTodos.filter { $0.status == .open && ($0.taskId?.isEmpty ?? true) }.count
    }

    private var staleOpenTodos: [TodoRecord] {
        projectFilteredTodos.filter { $0.status == .open && isBoundToClosedTask($0) }
    }

    private var scopedTodos: [TodoRecord] {
        switch selectedScope {
        case .all:
            return projectFilteredTodos
        case .projectBacklog:
            return projectFilteredTodos.filter { $0.taskId?.isEmpty ?? true }
        case .staleClosedTask:
            return projectFilteredTodos.filter { $0.status == .open && isBoundToClosedTask($0) }
        }
    }

    private var openTodos: [TodoRecord] {
        scopedTodos.filter { $0.status == .open }
    }

    private var groupedDisplayedTodos: [(TodoDueBucket, [TodoRecord])] {
        let base = scopedTodos.filter { todo in
            guard showClosed || todo.status == .open || selectedScope == .staleClosedTask else { return false }
            if selectedScope == .staleClosedTask && todo.status != .open { return false }
            if let selectedBucket {
                return todo.dueBucket == selectedBucket
            }
            return true
        }
        let grouped = Dictionary(grouping: base, by: \.dueBucket)
        return TodoDueBucket.allCases
            .sorted { $0.sortRank < $1.sortRank }
            .compactMap { bucket in
                guard let items = grouped[bucket], !items.isEmpty else { return nil }
                return (bucket, items)
            }
    }

    var body: some View {
        PiTaskSplitLayout(sidebarWidth: 240, minSidebarWidth: 200, maxSidebarWidth: 320) {
            VStack(alignment: .leading, spacing: 10) {
                VStack(alignment: .leading, spacing: 6) {
                    Text(L10n.t("按项目筛选", "Filter by Project"))
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(.secondary)
                    PiTaskSelect(
                        selection: $selectedProjectFilter,
                        options: [
                            PiTaskSelectOption("", title: L10n.t("全部项目与独立待办", "All Projects & Standalone")),
                            PiTaskSelectOption("__standalone__", title: L10n.t("仅独立待办（无项目）", "Standalone Only")),
                        ] + activeProjects.map { PiTaskSelectOption($0.id, title: $0.name) },
                        icon: "folder",
                        compact: true
                    )
                }
                .padding(.horizontal, 10)
                .padding(.top, 12)

                VStack(alignment: .leading, spacing: 5) {
                    Text(L10n.t("归属视角", "Scope"))
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 4)

                    bucketFilterButton(
                        title: L10n.t("全部归属", "All Scopes"),
                        count: projectFilteredTodos.filter { $0.status == .open }.count,
                        color: PiTaskModuleAccent.task.color,
                        isSelected: selectedScope == .all
                    ) { selectedScope = .all }

                    bucketFilterButton(
                        title: L10n.t("项目待办（未立项）", "Project Backlog"),
                        count: projectBacklogOpenCount,
                        color: PiTaskTheme.infoColor,
                        isSelected: selectedScope == .projectBacklog
                    ) { selectedScope = .projectBacklog }

                    if !staleOpenTodos.isEmpty || selectedScope == .staleClosedTask {
                        bucketFilterButton(
                            title: L10n.t("已滞留（旧任务已关）", "Stale (Closed Task)"),
                            count: staleOpenTodos.count,
                            color: PiTaskTheme.warnColor,
                            isSelected: selectedScope == .staleClosedTask
                        ) { selectedScope = .staleClosedTask }
                    }
                }
                .padding(.horizontal, 10)

                Rectangle().fill(PiTaskTheme.subtleBorder).frame(height: 1)
                    .padding(.horizontal, 10)

                VStack(spacing: 5) {
                    bucketFilterButton(
                        title: L10n.t("全部未完成", "All Open"),
                        count: openTodos.count,
                        color: PiTaskModuleAccent.task.color,
                        isSelected: selectedBucket == nil
                    ) { selectedBucket = nil }

                    ForEach(activeBuckets, id: \.self) { bucket in
                        let count = openTodos.filter { $0.dueBucket == bucket }.count
                        bucketFilterButton(
                            title: bucketTitle(bucket),
                            count: count,
                            color: bucketColor(bucket),
                            isSelected: selectedBucket == bucket
                        ) {
                            selectedBucket = (selectedBucket == bucket) ? nil : bucket
                        }
                    }
                }
                .padding(.horizontal, 10)

                Spacer()

                Rectangle().fill(PiTaskTheme.subtleBorder).frame(height: 1)

                Toggle(L10n.t("显示已关闭", "Show Closed"), isOn: $showClosed)
                    .toggleStyle(.checkbox)
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 12)
                    .padding(.bottom, 10)
            }
        } detail: {
            VStack(alignment: .leading, spacing: 12) {
                if selectedScope == .staleClosedTask, !staleOpenTodos.isEmpty {
                    HStack(spacing: 10) {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .foregroundStyle(PiTaskTheme.warnColor)
                        Text(L10n.t(
                            "以下 \(staleOpenTodos.count) 条未完成待办仍挂在已完成/已归档的任务上，可一键脱离到各自项目（会保留可点击的出处链接）。",
                            "\(staleOpenTodos.count) open todo(s) are still attached to done/archived tasks. Detach them to their projects (origin links are preserved)."
                        ))
                        .font(.system(size: 12))
                        .foregroundStyle(.primary)
                        Spacer()
                        Button {
                            appState.detachTodosToProject(ids: staleOpenTodos.map(\.id))
                        } label: {
                            Label(L10n.t("批量脱离已完结任务", "Detach All"), systemImage: "arrow.uturn.left.circle")
                        }
                        .buttonStyle(PiTaskPrimaryButtonStyle(accent: PiTaskTheme.warnColor))
                    }
                    .padding(10)
                    .background(PiTaskTheme.warnColor.opacity(0.1), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .stroke(PiTaskTheme.warnColor.opacity(0.28), lineWidth: 1)
                    )
                }

                // Quick Add Bar
                VStack(spacing: 8) {
                    HStack(alignment: .top, spacing: 8) {
                        TodoMultilineInput(
                            placeholder: L10n.t("添加新待办事项…（支持多行，⌘↩ 快速添加）", "Add a new todo item… (multi-line, ⌘↩ to add)"),
                            text: $newTitle,
                            minLines: 2,
                            maxLines: 5,
                            onSubmit: {
                                let cleanTitle = newTitle.trimmingCharacters(in: .whitespacesAndNewlines)
                                guard !cleanTitle.isEmpty else { return }
                                appState.addTodo(
                                    taskId: newTaskId.isEmpty ? nil : newTaskId,
                                    title: cleanTitle,
                                    projectId: newProjectId,
                                    dueAt: newDue.trimmingCharacters(in: .whitespacesAndNewlines)
                                )
                                newTitle = ""
                                newDue = ""
                            }
                        )
                        VStack(alignment: .trailing, spacing: 6) {
                            PiTaskTextField(L10n.t("到期 YYYY-MM-DD HH:MM", "Due YYYY-MM-DD HH:MM"), text: $newDue, monospaced: true)
                                .frame(width: 175)
                            Button {
                                let cleanTitle = newTitle.trimmingCharacters(in: .whitespacesAndNewlines)
                                guard !cleanTitle.isEmpty else { return }
                                appState.addTodo(
                                    taskId: newTaskId.isEmpty ? nil : newTaskId,
                                    title: cleanTitle,
                                    projectId: newProjectId,
                                    dueAt: newDue.trimmingCharacters(in: .whitespacesAndNewlines)
                                )
                                newTitle = ""
                                newDue = ""
                            } label: {
                                Label(L10n.t("添加", "Add"), systemImage: "plus")
                            }
                            .buttonStyle(PiTaskPrimaryButtonStyle(accent: PiTaskModuleAccent.task.color))
                            .disabled(newTitle.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                        }
                    }

                    HStack(spacing: 8) {
                        PiTaskSelect(
                            selection: $newProjectId,
                            options: [PiTaskSelectOption("", title: L10n.t("归属项目：无", "Project: None"))]
                                + activeProjects.map { PiTaskSelectOption($0.id, title: $0.name) },
                            icon: "folder",
                            compact: true
                        )
                        .frame(maxWidth: 220)

                        TaskPickerButton(
                            selection: $newTaskId,
                            tasks: appState.allTasks,
                            projects: appState.projects,
                            noneLabel: L10n.t("关联任务：无（独立待办）", "Task: None (Standalone)"),
                            icon: "checklist",
                            defaultProjectFilter: newProjectId
                        )
                        .frame(maxWidth: 340)

                        Spacer()
                    }
                }
                .pitaskCard(padding: 12)

                if groupedDisplayedTodos.isEmpty {
                    PiTaskEmptyState(
                        icon: "checkmark.circle",
                        title: L10n.t("当前筛选下暂无待办事项", "No Todos Matching Filter"),
                        subtitle: L10n.t("可在上方直接添加独立待办或关联到具体任务。", "Add standalone or task-linked todos above."),
                        accent: PiTaskModuleAccent.task.color
                    )
                } else {
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 14) {
                            ForEach(groupedDisplayedTodos, id: \.0) { bucket, items in
                                VStack(alignment: .leading, spacing: 8) {
                                    HStack(spacing: 6) {
                                        Circle()
                                            .fill(bucketColor(bucket))
                                            .frame(width: 7, height: 7)
                                        Text(bucketTitle(bucket))
                                            .font(.system(size: 12, weight: .semibold))
                                            .foregroundStyle(bucketColor(bucket))
                                        PiTaskStatusBadge("\(items.count)", tone: .neutral)
                                    }

                                    ForEach(items) { todo in
                                        todoRow(todo)
                                    }
                                }
                            }
                        }
                    }
                }
            }
            .padding(16)
            .background(PiTaskTheme.canvasBackground)
        }
    }

    @ViewBuilder
    private func todoRow(_ todo: TodoRecord) -> some View {
        if editingTodoId == todo.id {
            TodoInlineEditor(
                todo: todo,
                projects: appState.projects,
                tasks: appState.allTasks,
                parentTaskId: todo.taskId.flatMap { taskByID[$0]?.parentId },
                onSave: { title, note, dueAt, projectId, taskId in
                    if appState.updateTodo(
                        id: todo.id,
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
            let isClosed = todo.status != .open
            let boundTaskClosed = isBoundToClosedTask(todo)
            HStack(alignment: .top, spacing: 10) {
                Button {
                    appState.updateTodoStatus(id: todo.id, status: isClosed ? .open : .done)
                } label: {
                    Image(systemName: todo.status == .done ? "checkmark.circle.fill" : (todo.status == .dismissed ? "minus.circle.fill" : "circle"))
                        .font(.system(size: 15))
                        .foregroundStyle(todo.status == .done ? PiTaskTheme.okColor : .secondary)
                }
                .buttonStyle(.plain)
                .padding(.top, 1)

                VStack(alignment: .leading, spacing: 4) {
                    Text(todo.title)
                        .font(.system(size: 13, weight: .medium))
                        .strikethrough(isClosed)
                        .foregroundStyle(isClosed ? .secondary : .primary)
                        .fixedSize(horizontal: false, vertical: true)

                    if !todo.note.isEmpty {
                        Text(todo.note)
                            .font(.system(size: 11.5))
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }

                    HStack(spacing: 8) {
                        if !todo.dueAt.isEmpty {
                            Text(todo.dueAt)
                                .font(.system(size: 10.5, design: .monospaced))
                                .foregroundStyle(bucketColor(todo.dueBucket))
                        }
                        if let tid = todo.taskId, !tid.isEmpty {
                            Button {
                                onJumpToTask(tid)
                            } label: {
                                let baseLabel = taskByID[tid].map { "\($0.title) · \(tid)" } ?? tid
                                let label = boundTaskClosed ? L10n.t("已完结 · \(baseLabel)", "Closed · \(baseLabel)") : baseLabel
                                PiTaskStatusBadge(label, tone: boundTaskClosed ? .warn : .info)
                            }
                            .buttonStyle(.plain)
                        }
                        if let sourceId = todo.sourceTaskId, !sourceId.isEmpty, sourceId != todo.taskId {
                            Button {
                                onJumpToTask(sourceId)
                            } label: {
                                let sourceTitle = taskByID[sourceId]?.title ?? sourceId
                                Text(L10n.t("源自：\(sourceTitle)", "From: \(sourceTitle)"))
                                    .font(.system(size: 10.5))
                                    .foregroundStyle(.tertiary)
                                    .underline()
                            }
                            .buttonStyle(.plain)
                            .help(L10n.t("点击查看发现该待办的原任务（\(sourceId)）", "Jump to origin task (\(sourceId))"))
                        }
                        if !todo.projectId.isEmpty,
                           let proj = appState.projects.first(where: { $0.id == todo.projectId || $0.slug == todo.projectId })
                        {
                            PiTaskStatusBadge(proj.name, tone: .neutral)
                        }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
                .onTapGesture {
                    editingTodoId = todo.id
                }

                HStack(spacing: 6) {
                    if !isClosed {
                        if let tid = todo.taskId, !tid.isEmpty {
                            Button {
                                appState.detachTodoToProject(id: todo.id)
                            } label: {
                                Label(
                                    boundTaskClosed
                                        ? L10n.t("脱离旧任务", "Detach")
                                        : L10n.t("脱离任务", "Detach"),
                                    systemImage: "arrow.uturn.left.circle"
                                )
                            }
                            .buttonStyle(PiTaskGhostButtonStyle())
                            .help(L10n.t("解除与当前任务的绑定，转入项目待办池（保留出处链接）", "Detach from task into project backlog (preserves origin link)"))
                        } else {
                            Button {
                                if let newId = appState.promoteTodoToTask(todoId: todo.id) {
                                    onJumpToTask(newId)
                                }
                            } label: {
                                Label(L10n.t("转为任务", "To Task"), systemImage: "arrow.up.right.square")
                            }
                            .buttonStyle(PiTaskGhostButtonStyle())
                            .help(L10n.t("以该待办创建正式新任务，并将本条标记为已完成", "Create a new task from this todo and mark it done"))
                        }
                    }

                    Button {
                        editingTodoId = todo.id
                    } label: {
                        Label(L10n.t("编辑", "Edit"), systemImage: "pencil")
                    }
                    .buttonStyle(PiTaskGhostButtonStyle())

                    if !isClosed {
                        Button(L10n.t("忽略", "Dismiss")) {
                            appState.updateTodoStatus(id: todo.id, status: .dismissed)
                        }
                        .buttonStyle(PiTaskGhostButtonStyle())
                    }
                }
            }
            .pitaskCard(padding: 10)
        }
    }

    private func bucketFilterButton(title: String, count: Int, color: Color, isSelected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack {
                Circle()
                    .fill(color)
                    .frame(width: 6.5, height: 6.5)
                Text(title)
                    .font(.system(size: 12.5, weight: isSelected ? .semibold : .medium))
                Spacer()
                PiTaskStatusBadge("\(count)", tone: count > 0 && isSelected ? .tinted(color) : .neutral)
            }
            .pitaskSidebarRow(isSelected: isSelected, accent: color)
        }
        .buttonStyle(.plain)
    }

    private func bucketTitle(_ bucket: TodoDueBucket) -> String {
        switch bucket {
        case .overdue: return L10n.t("已逾期", "Overdue")
        case .today: return L10n.t("今天到期", "Today")
        case .soon: return L10n.t("未来 7 天", "Next 7 Days")
        case .later: return L10n.t("远期排期", "Later")
        case .unscheduled: return L10n.t("未排期", "Unscheduled")
        case .closed: return L10n.t("已关闭", "Closed")
        }
    }

    private func bucketColor(_ bucket: TodoDueBucket) -> Color {
        switch bucket {
        case .overdue: return PiTaskTheme.errorColor
        case .today: return PiTaskTheme.warnColor
        case .soon: return PiTaskTheme.infoColor
        case .later: return PiTaskModuleAccent.task.color
        case .unscheduled: return .secondary
        case .closed: return .secondary
        }
    }
}
