import PiTaskCore
import PiTaskDesignSystem
import SwiftUI

/// Multi-line growing input box for todos that focuses reliably even when empty.
struct TodoMultilineInput: View {
    let placeholder: String
    @Binding var text: String
    var minLines: Int = 2
    var maxLines: Int = 6
    var autoFocus: Bool = false
    var onSubmit: (() -> Void)? = nil

    @FocusState private var isFocused: Bool

    var body: some View {
        TextField(placeholder, text: $text, axis: .vertical)
            .textFieldStyle(.plain)
            .focused($isFocused)
            .lineLimit(minLines...maxLines)
            .font(.system(size: 12.5))
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
            .background(
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .fill(PiTaskTheme.inputBackground)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .stroke(isFocused ? PiTaskTheme.accent.opacity(0.65) : PiTaskTheme.strongBorder, lineWidth: 1)
            )
            .contentShape(Rectangle())
            .onTapGesture { isFocused = true }
            .onAppear {
                if autoFocus {
                    DispatchQueue.main.async { isFocused = true }
                }
            }
            .onKeyPress(.return) {
                if NSEvent.modifierFlags.contains(.command), let onSubmit {
                    onSubmit()
                    return .handled
                }
                return .ignored
            }
    }
}

/// Shared inline editor for modifying a todo's title, note, due date, and project/task ownership.
struct TodoInlineEditor: View {
    let todo: TodoRecord
    let projects: [ProjectDefinition]
    let tasks: [TaskRecord]
    var parentTaskId: String? = nil
    let onSave: (_ title: String, _ note: String, _ dueAt: String, _ projectId: String, _ taskId: String?) -> Void
    let onCancel: () -> Void

    @State private var draftTitle: String
    @State private var draftNote: String
    @State private var draftDue: String
    @State private var draftProjectId: String
    @State private var draftTaskId: String

    init(
        todo: TodoRecord,
        projects: [ProjectDefinition] = [],
        tasks: [TaskRecord] = [],
        parentTaskId: String? = nil,
        onSave: @escaping (_ title: String, _ note: String, _ dueAt: String, _ projectId: String, _ taskId: String?) -> Void,
        onCancel: @escaping () -> Void
    ) {
        self.todo = todo
        self.projects = projects
        self.tasks = tasks
        self.parentTaskId = parentTaskId
        self.onSave = onSave
        self.onCancel = onCancel
        _draftTitle = State(initialValue: todo.title)
        _draftNote = State(initialValue: todo.note)
        _draftDue = State(initialValue: todo.dueAt)
        _draftProjectId = State(initialValue: todo.projectId)
        _draftTaskId = State(initialValue: todo.taskId ?? "")
    }

    private var activeProjects: [ProjectDefinition] {
        projects.filter { !$0.archived || $0.id == draftProjectId }
            .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    private var canSave: Bool {
        !draftTitle.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            TodoMultilineInput(
                placeholder: L10n.t("待办内容…", "Todo title…"),
                text: $draftTitle,
                minLines: 2,
                maxLines: 6,
                autoFocus: true,
                onSubmit: saveIfValid
            )

            HStack(spacing: 6) {
                PiTaskTextField(L10n.t("备注（可选）", "Note (optional)"), text: $draftNote)
                PiTaskTextField(L10n.t("截止 YYYY-MM-DD", "Due YYYY-MM-DD"), text: $draftDue, monospaced: true)
                    .frame(width: 145)
            }

            if !projects.isEmpty || !tasks.isEmpty {
                HStack(spacing: 6) {
                    PiTaskSelect(
                        selection: $draftProjectId,
                        options: [PiTaskSelectOption("", title: L10n.t("归属项目：无", "Project: None"))]
                            + activeProjects.map { PiTaskSelectOption($0.id, title: $0.name) },
                        icon: "folder",
                        compact: true
                    )
                    .frame(maxWidth: 190)

                    TaskPickerButton(
                        selection: $draftTaskId,
                        tasks: tasks,
                        projects: projects,
                        noneLabel: L10n.t("关联任务：无（项目待办）", "Task: None (Project Backlog)"),
                        icon: "checklist",
                        defaultProjectFilter: draftProjectId
                    )
                    .frame(maxWidth: .infinity)
                }

                if !draftTaskId.isEmpty {
                    HStack(spacing: 6) {
                        Button {
                            draftTaskId = ""
                        } label: {
                            Label(
                                draftProjectId.isEmpty
                                    ? L10n.t("脱离任务（转为独立待办）", "Detach (Standalone)")
                                    : L10n.t("脱离任务（转为项目待办）", "Detach to Project Backlog"),
                                systemImage: "arrow.uturn.left.circle"
                            )
                            .font(.system(size: 11))
                        }
                        .buttonStyle(PiTaskGhostButtonStyle())

                        if let parentTaskId, !parentTaskId.isEmpty, draftTaskId != parentTaskId {
                            let parentTitle = tasks.first(where: { $0.id == parentTaskId })?.title ?? parentTaskId
                            Button {
                                draftTaskId = parentTaskId
                            } label: {
                                Label(
                                    L10n.t("上移父任务", "Move to Parent"),
                                    systemImage: "arrow.up.to.line"
                                )
                                .font(.system(size: 11))
                            }
                            .buttonStyle(PiTaskGhostButtonStyle())
                            .help(parentTitle)
                        }
                        Spacer()
                    }
                }
            }

            HStack(spacing: 8) {
                Text(L10n.t("⌘↩ 保存 · Esc 取消", "⌘↩ Save · Esc Cancel"))
                    .font(.system(size: 10.5))
                    .foregroundStyle(.tertiary)
                Spacer()
                Button(L10n.t("取消", "Cancel")) {
                    onCancel()
                }
                .buttonStyle(PiTaskGhostButtonStyle())
                .keyboardShortcut(.cancelAction)

                Button(L10n.t("保存", "Save")) {
                    saveIfValid()
                }
                .buttonStyle(PiTaskPrimaryButtonStyle(accent: PiTaskModuleAccent.task.color))
                .disabled(!canSave)
            }
        }
        .padding(10)
        .background(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(PiTaskTheme.cardBackground)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .stroke(PiTaskTheme.accent.opacity(0.45), lineWidth: 1)
        )
    }

    private func saveIfValid() {
        let cleanTitle = draftTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanTitle.isEmpty else { return }
        let cleanTaskId = draftTaskId.trimmingCharacters(in: .whitespacesAndNewlines)
        onSave(
            cleanTitle,
            draftNote.trimmingCharacters(in: .whitespacesAndNewlines),
            draftDue.trimmingCharacters(in: .whitespacesAndNewlines),
            draftProjectId.trimmingCharacters(in: .whitespacesAndNewlines),
            cleanTaskId.isEmpty ? nil : cleanTaskId
        )
    }
}

/// Non-blocking triage dialog shown when closing or archiving a task that still has open todos.
struct TaskCloseTodoTriageSheet: View {
    @Bindable var appState: PiTaskAppState
    let pending: PendingTaskCloseTriage

    private var task: TaskRecord? {
        appState.allTasks.first(where: { $0.id == pending.taskId })
    }

    private var openTodos: [TodoRecord] {
        appState.allTodos.filter { $0.taskId == pending.taskId && $0.status == .open }
    }

    private var parentTask: TaskRecord? {
        guard let parentId = task?.parentId, !parentId.isEmpty else { return nil }
        return appState.allTasks.first(where: { $0.id == parentId })
    }

    private var projectName: String? {
        guard let pid = task?.projectId, !pid.isEmpty else { return nil }
        return appState.projects.first(where: { $0.id == pid || $0.slug == pid })?.name
    }

    private var targetStatusLabel: String {
        pending.targetStatus == .archived
            ? L10n.t("已归档", "Archived")
            : L10n.t("已完成", "Done")
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .top, spacing: 10) {
                Image(systemName: "tray.and.arrow.up.fill")
                    .font(.system(size: 18))
                    .foregroundStyle(PiTaskTheme.warnColor)
                    .padding(.top, 2)
                VStack(alignment: .leading, spacing: 3) {
                    Text(L10n.t("任务仍有 \(openTodos.count) 条未完成待办", "\(openTodos.count) Open Todo(s) Remaining"))
                        .font(.system(size: 15, weight: .semibold))
                    Text(L10n.t(
                        "准备将「\(task?.title ?? pending.taskId)」设为\(targetStatusLabel)。可以先为这些待办选择去向（脱离或迁移后仍会保留出处链接）：",
                        "Before marking \"\(task?.title ?? pending.taskId)\" as \(targetStatusLabel), choose where its open todos should go (origin link is preserved):"
                    ))
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                }
            }

            ScrollView {
                VStack(alignment: .leading, spacing: 6) {
                    ForEach(openTodos) { td in
                        HStack(alignment: .top, spacing: 8) {
                            Image(systemName: "circle")
                                .font(.system(size: 11))
                                .foregroundStyle(.secondary)
                                .padding(.top, 3)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(td.title)
                                    .font(.system(size: 12.5, weight: .medium))
                                    .fixedSize(horizontal: false, vertical: true)
                                if !td.dueAt.isEmpty {
                                    Text(L10n.t("截止：\(td.dueAt)", "Due: \(td.dueAt)"))
                                        .font(.system(size: 10.5, design: .monospaced))
                                        .foregroundStyle(.tertiary)
                                }
                            }
                            Spacer()
                        }
                        .padding(.horizontal, 10)
                        .padding(.vertical, 7)
                        .background(PiTaskTheme.surfaceElevated.opacity(0.65), in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                    }
                }
            }
            .frame(maxHeight: 220)

            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 8) {
                    Button {
                        appState.triageTaskTodos(
                            fromTaskId: pending.taskId,
                            action: .moveToProject,
                            targetProjectId: task?.projectId,
                            thenSetStatus: pending.targetStatus
                        )
                    } label: {
                        Label(
                            projectName.map { L10n.t("全部转为「\($0)」项目待办", "Move All to \"\($0)\" Backlog") }
                                ?? L10n.t("全部脱离任务（转为独立待办）", "Detach All (Standalone)"),
                            systemImage: "folder.badge.plus"
                        )
                    }
                    .buttonStyle(PiTaskPrimaryButtonStyle(accent: PiTaskModuleAccent.task.color))

                    if let parentTask {
                        Button {
                            appState.triageTaskTodos(
                                fromTaskId: pending.taskId,
                                action: .moveToTask,
                                targetTaskId: parentTask.id,
                                thenSetStatus: pending.targetStatus
                            )
                        } label: {
                            Label(
                                L10n.t("全部上移至父任务", "Move All to Parent"),
                                systemImage: "arrow.up.to.line"
                            )
                        }
                        .buttonStyle(PiTaskGhostButtonStyle())
                        .help(parentTask.title)
                    }

                    Spacer()
                }

                HStack(spacing: 8) {
                    Button {
                        appState.triageTaskTodos(
                            fromTaskId: pending.taskId,
                            action: .markDone,
                            thenSetStatus: pending.targetStatus
                        )
                    } label: {
                        Label(L10n.t("全部标记完成并关单", "Mark All Done & Close"), systemImage: "checkmark.circle")
                    }
                    .buttonStyle(PiTaskGhostButtonStyle())

                    Button {
                        appState.pendingTaskCloseTriage = nil
                        appState.updateTaskStatus(taskId: pending.taskId, status: pending.targetStatus, bypassTodoTriage: true)
                    } label: {
                        Text(L10n.t("保留原样直接关单", "Keep & Close Anyway"))
                    }
                    .buttonStyle(PiTaskGhostButtonStyle())

                    Spacer()

                    Button(L10n.t("取消", "Cancel")) {
                        appState.pendingTaskCloseTriage = nil
                    }
                    .buttonStyle(PiTaskGhostButtonStyle())
                    .keyboardShortcut(.cancelAction)
                }
            }
        }
        .padding(18)
        .frame(width: 520)
        .background(PiTaskTheme.cardBackground)
    }
}
