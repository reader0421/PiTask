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

                PiTaskSegmentedBar(
                    selection: $appState.statusFilter,
                    items: [
                        PiTaskSegmentedItem(.activeAndTodo, title: L10n.t("进行中", "Active")),
                        PiTaskSegmentedItem(.done, title: L10n.t("已完成", "Done")),
                        PiTaskSegmentedItem(.archived, title: L10n.t("已归档", "Archived")),
                    ],
                    compact: true
                )
                .onChange(of: appState.statusFilter) { _, _ in appState.reloadAll() }
            }
            .padding(10)

            Rectangle().fill(PiTaskTheme.subtleBorder).frame(height: 1)

            if appState.taskTree.isEmpty {
                PiTaskEmptyState(
                    icon: "checklist",
                    title: L10n.t("暂无任务", "No Tasks"),
                    subtitle: L10n.t("点击下方「新建任务」开启一条结构化 Pi 任务流。", "Click New Task below to start a structured Pi stream."),
                    accent: PiTaskModuleAccent.task.color
                )
            } else {
                ScrollView {
                    LazyVStack(spacing: 3) {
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
                    .padding(8)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }

            Rectangle().fill(PiTaskTheme.subtleBorder).frame(height: 1)

            HStack {
                Button {
                    newTaskParentId = nil
                    showNewTaskSheet = true
                } label: {
                    Label(L10n.t("新建任务", "New Task"), systemImage: "plus")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(PiTaskPrimaryButtonStyle(accent: PiTaskModuleAccent.task.color))
            }
            .padding(10)
            .background(PiTaskTheme.headerBackground)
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
        let isSelected = appState.selectedTaskId == node.task.id
        VStack(spacing: 2) {
            Button {
                appState.selectedTaskId = node.task.id
            } label: {
                HStack(spacing: 7) {
                    StreamStatusDot(status: appState.streamStatusByTask[node.task.id] ?? .stopped)

                    VStack(alignment: .leading, spacing: 2) {
                        Text(node.task.title)
                            .font(.system(size: 12.5, weight: depth == 0 ? .semibold : .medium))
                            .foregroundStyle(.primary)
                            .lineLimit(1)
                        HStack(spacing: 6) {
                            Text(node.task.id)
                                .font(.system(size: 10.5, design: .monospaced))
                                .foregroundStyle(.secondary)
                            if node.milestonesTotal > 0 {
                                Text("\(node.milestonesDone)/\(node.milestonesTotal)")
                                    .font(.system(size: 10.5, weight: .medium, design: .monospaced))
                                    .foregroundStyle(node.milestonesDone == node.milestonesTotal ? PiTaskTheme.okColor : .secondary)
                            }
                        }
                    }

                    Spacer(minLength: 4)

                    if node.unreadInboxCount > 0 {
                        PiTaskStatusBadge("\(node.unreadInboxCount)", tone: .warn)
                    }
                }
                .padding(.leading, CGFloat(depth) * 14)
                .pitaskSidebarRow(isSelected: isSelected, accent: PiTaskModuleAccent.task.color)
            }
            .buttonStyle(.plain)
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
            HStack(spacing: 8) {
                PiTaskModuleIconBadge(.task, size: 24)
                Text(parentId == nil ? L10n.t("新建任务", "New Task") : L10n.t("在 \(parentId!) 下新建子任务", "New Subtask under \(parentId!)"))
                    .font(.system(size: 15, weight: .semibold))
            }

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

            PiTaskSectionLabel(L10n.t("任务目标（写入任务 README.md）", "Goal (saved to Task README.md)"))
            TextEditor(text: $goal)
                .font(.system(size: 12.5))
                .frame(height: 88)
                .scrollContentBackground(.hidden)
                .padding(6)
                .background(PiTaskTheme.inputBackground)
                .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 7, style: .continuous).stroke(PiTaskTheme.strongBorder, lineWidth: 1))

            HStack {
                Button(L10n.t("取消", "Cancel")) { isPresented = false }
                    .buttonStyle(PiTaskGhostButtonStyle())
                Spacer()
                Button(L10n.t("创建", "Create")) {
                    appState.createTask(title: title, parentId: parentId, projectId: selectedProjectId, goal: goal)
                    isPresented = false
                }
                .buttonStyle(PiTaskPrimaryButtonStyle(accent: PiTaskModuleAccent.task.color))
                .disabled(title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .padding(20)
        .frame(width: 440)
        .background(PiTaskTheme.canvasBackground)
    }
}
