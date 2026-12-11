import PiTaskCore
import PiTaskDesignSystem
import SwiftUI

struct TaskTreeSidebarView: View {
    @Bindable var appState: PiTaskAppState
    @State private var showNewTaskSheet = false
    @State private var newTaskParentId: String?

    var body: some View {
        VStack(spacing: 0) {
            // Project & Status filters
            VStack(spacing: 8) {
                Picker(L10n.t("项目", "Project"), selection: $appState.projectFilter) {
                    Text(L10n.t("全部项目", "All Projects")).tag(ProjectFilter.all)
                    Text(L10n.t("无归属项目", "No Project")).tag(ProjectFilter.none)
                    if !appState.projects.isEmpty {
                        Divider()
                        ForEach(appState.projects) { proj in
                            Text(proj.name).tag(ProjectFilter.project(proj.id))
                        }
                    }
                }
                .labelsHidden()
                .onChange(of: appState.projectFilter) { _, _ in appState.reloadAll() }

                Picker(L10n.t("状态", "Status"), selection: $appState.statusFilter) {
                    Text(L10n.t("进行中", "Active")).tag(TaskStatusFilter.activeAndTodo)
                    Text(L10n.t("已完成", "Done")).tag(TaskStatusFilter.done)
                    Text(L10n.t("已归档", "Archived")).tag(TaskStatusFilter.archived)
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .onChange(of: appState.statusFilter) { _, _ in appState.reloadAll() }
            }
            .padding(10)

            Divider()

            if appState.taskTree.isEmpty {
                ContentUnavailableView(
                    L10n.t("暂无任务", "No Tasks"),
                    systemImage: "checklist",
                    description: Text(L10n.t("点击下方「新建任务」开始一条结构化 Pi 任务流。", "Create a task to start a structured Pi stream."))
                )
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                List(selection: $appState.selectedTaskId) {
                    ForEach(appState.taskTree) { node in
                        TaskTreeRowView(
                            node: node,
                            depth: 0,
                            appState: appState,
                            onAddSubtask: { parentId in
                                newTaskParentId = parentId
                                showNewTaskSheet = true
                            }
                        )
                    }
                }
                .listStyle(.sidebar)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }

            Divider()

            HStack {
                Button {
                    newTaskParentId = nil
                    showNewTaskSheet = true
                } label: {
                    Label(L10n.t("新建任务", "New Task"), systemImage: "plus")
                }
                .buttonStyle(.borderless)
                Spacer()
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
        }
        .sheet(isPresented: $showNewTaskSheet) {
            CreateTaskSheetView(
                appState: appState,
                parentId: newTaskParentId,
                isPresented: $showNewTaskSheet
            )
        }
    }
}

private struct TaskTreeRowView: View {
    let node: TaskTreeNode
    let depth: Int
    @Bindable var appState: PiTaskAppState
    let onAddSubtask: (String) -> Void

    var body: some View {
        Group {
            HStack(spacing: 6) {
                StreamStatusDot(status: appState.streamStatusByTask[node.task.id] ?? .stopped)

                VStack(alignment: .leading, spacing: 2) {
                    Text(node.task.title)
                        .font(.subheadline.weight(depth == 0 ? .medium : .regular))
                        .lineLimit(1)
                    HStack(spacing: 6) {
                        Text(node.task.id)
                            .font(.caption2.monospaced())
                            .foregroundStyle(.secondary)
                        if node.milestonesTotal > 0 {
                            Text("\(node.milestonesDone)/\(node.milestonesTotal)")
                                .font(.caption2.monospaced())
                                .foregroundStyle(.secondary)
                        }
                    }
                }

                Spacer(minLength: 4)

                if node.unreadInboxCount > 0 {
                    Text("\(node.unreadInboxCount)")
                        .font(.caption2.bold())
                        .padding(.horizontal, 6)
                        .padding(.vertical, 1)
                        .background(Color.orange.opacity(0.2))
                        .foregroundStyle(.orange)
                        .clipShape(Capsule())
                }
            }
            .padding(.leading, CGFloat(depth) * 14)
            .tag(node.task.id)
            .contextMenu {
                Button(L10n.t("新建子任务…", "Add Subtask…")) {
                    onAddSubtask(node.task.id)
                }
                Divider()
                Button(L10n.t("标记完成", "Mark Done")) {
                    _ = try? appState.env.tasks.updateTask(node.task.id, status: .done)
                    appState.reloadAll()
                }
                Button(L10n.t("归档任务", "Archive")) {
                    _ = try? appState.env.tasks.updateTask(node.task.id, status: .archived)
                    appState.reloadAll()
                }
            }

            ForEach(node.children) { child in
                TaskTreeRowView(node: child, depth: depth + 1, appState: appState, onAddSubtask: onAddSubtask)
            }
        }
    }
}

private struct CreateTaskSheetView: View {
    @Bindable var appState: PiTaskAppState
    let parentId: String?
    @Binding var isPresented: Bool

    @State private var title = ""
    @State private var goal = ""
    @State private var selectedProjectId = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(parentId == nil ? L10n.t("新建任务", "New Task") : L10n.t("在 \(parentId!) 下新建子任务", "New Subtask under \(parentId!)"))
                .font(.headline)

            TextField(L10n.t("任务标题", "Task title"), text: $title)
                .textFieldStyle(.roundedBorder)

            if parentId == nil {
                Picker(L10n.t("所属项目", "Project"), selection: $selectedProjectId) {
                    Text(L10n.t("无归属项目", "No Project")).tag("")
                    ForEach(appState.projects) { proj in
                        Text("\(proj.name) (\(proj.slug))").tag(proj.id)
                    }
                }
            }

            Text(L10n.t("任务目标（写入任务 README.md）", "Goal (saved to Task README.md)"))
                .font(.caption)
                .foregroundStyle(.secondary)
            TextEditor(text: $goal)
                .frame(height: 80)
                .overlay(RoundedRectangle(cornerRadius: 6).stroke(Color.primary.opacity(0.15)))

            HStack {
                Button(L10n.t("取消", "Cancel")) { isPresented = false }
                Spacer()
                Button(L10n.t("创建", "Create")) {
                    appState.createTask(title: title, parentId: parentId, projectId: selectedProjectId, goal: goal)
                    isPresented = false
                }
                .buttonStyle(.borderedProminent)
                .disabled(title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .padding(20)
        .frame(width: 420)
    }
}
