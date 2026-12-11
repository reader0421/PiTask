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
                Picker("Project", selection: $appState.projectFilter) {
                    Text("All Projects").tag(ProjectFilter.all)
                    Text("No Project").tag(ProjectFilter.none)
                    if !appState.projects.isEmpty {
                        Divider()
                        ForEach(appState.projects) { proj in
                            Text(proj.name).tag(ProjectFilter.project(proj.id))
                        }
                    }
                }
                .labelsHidden()
                .onChange(of: appState.projectFilter) { _, _ in appState.reloadAll() }

                Picker("Status", selection: $appState.statusFilter) {
                    ForEach(TaskStatusFilter.allCases) { st in
                        Text(LocalizedStringKey(st.rawValue)).tag(st)
                    }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .onChange(of: appState.statusFilter) { _, _ in appState.reloadAll() }
            }
            .padding(10)

            Divider()

            if appState.taskTree.isEmpty {
                ContentUnavailableView(
                    "No Tasks",
                    systemImage: "checklist",
                    description: Text("Create a task to start a structured Pi stream.")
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
                    Label("New Task", systemImage: "plus")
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
                Button("Add Subtask…") {
                    onAddSubtask(node.task.id)
                }
                Divider()
                Button("Mark Done") {
                    _ = try? appState.env.tasks.updateTask(node.task.id, status: .done)
                    appState.reloadAll()
                }
                Button("Archive") {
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
            Text(parentId == nil ? "New Task" : "New Subtask under \(parentId!)")
                .font(.headline)

            TextField("Task title", text: $title)
                .textFieldStyle(.roundedBorder)

            if parentId == nil {
                Picker("Project", selection: $selectedProjectId) {
                    Text("No Project").tag("")
                    ForEach(appState.projects) { proj in
                        Text("\(proj.name) (\(proj.slug))").tag(proj.id)
                    }
                }
            }

            Text("Goal (saved to Task README.md)")
                .font(.caption)
                .foregroundStyle(.secondary)
            TextEditor(text: $goal)
                .frame(height: 80)
                .overlay(RoundedRectangle(cornerRadius: 6).stroke(Color.primary.opacity(0.15)))

            HStack {
                Button("Cancel") { isPresented = false }
                Spacer()
                Button("Create") {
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
