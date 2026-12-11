import AppKit
import PiTaskCore
import SwiftUI

private enum InspectorTab: String, CaseIterable, Identifiable {
    case overview = "Overview"
    case milestones = "Milestones"
    case inbox = "Inbox"
    case checkpoints = "Checkpoints"
    case listsAndSecrets = "Lists & Secrets"
    var id: String { rawValue }
}

struct TaskInspectorPaneView: View {
    @Bindable var appState: PiTaskAppState
    @State private var tab: InspectorTab = .overview
    @State private var newMilestoneTitle = ""
    @State private var newCheckpointSummary = ""
    @State private var newTodoTitle = ""

    var body: some View {
        if let brief = appState.activeBrief {
            VStack(spacing: 0) {
                Picker("Inspector", selection: $tab) {
                    ForEach(InspectorTab.allCases) { item in
                        Text(LocalizedStringKey(item.rawValue)).tag(item)
                    }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .padding(10)

                Divider()

                ScrollView {
                    VStack(alignment: .leading, spacing: 14) {
                        switch tab {
                        case .overview:
                            overviewSection(brief)
                        case .milestones:
                            milestonesSection(brief)
                        case .inbox:
                            inboxSection(brief)
                        case .checkpoints:
                            checkpointsAndTodosSection(brief)
                        case .listsAndSecrets:
                            listsAndSecretsSection(brief)
                        }
                    }
                    .padding(12)
                }
            }
        } else {
            ContentUnavailableView("No Task Selected", systemImage: "info.circle")
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    // MARK: - Overview

    @ViewBuilder
    private func overviewSection(_ brief: TaskBrief) -> some View {
        GroupBox("Task Directory") {
            VStack(alignment: .leading, spacing: 6) {
                Text(brief.taskDir)
                    .font(.caption.monospaced())
                    .textSelection(.enabled)
                Button {
                    NSWorkspace.shared.open(URL(fileURLWithPath: brief.taskDir, isDirectory: true))
                } label: {
                    Label("Reveal in Finder", systemImage: "folder")
                        .font(.caption)
                }
                .buttonStyle(.bordered)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }

        GroupBox("Bound Repositories") {
            if let repos = brief.project?.repositories, !repos.isEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    ForEach(repos, id: \.id) { repo in
                        HStack {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(repo.name).font(.caption.weight(.semibold))
                                Text(repo.path).font(.caption2.monospaced()).foregroundStyle(.secondary).lineLimit(1)
                            }
                            Spacer()
                            Button {
                                NSWorkspace.shared.open(URL(fileURLWithPath: repo.path, isDirectory: true))
                            } label: {
                                Image(systemName: "arrow.up.forward.square")
                            }
                            .buttonStyle(.borderless)
                        }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            } else {
                Text("No bound repositories (Repo-Optional task)")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }

        GroupBox("README.md") {
            Text(brief.readmeExcerpt.isEmpty ? "(Empty)" : brief.readmeExcerpt)
                .font(.caption)
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    // MARK: - Milestones (DAG)

    @ViewBuilder
    private func milestonesSection(_ brief: TaskBrief) -> some View {
        HStack {
            TextField("New milestone title…", text: $newMilestoneTitle)
                .textFieldStyle(.roundedBorder)
            Button("Add") {
                let title = newMilestoneTitle
                newMilestoneTitle = ""
                appState.addMilestone(taskId: brief.task.id, title: title)
            }
            .disabled(newMilestoneTitle.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        }

        if brief.milestones.isEmpty {
            Text("No milestones defined yet.")
                .font(.caption)
                .foregroundStyle(.secondary)
        } else {
            ForEach(brief.milestones) { m in
                HStack(alignment: .top, spacing: 8) {
                    Button {
                        let next: MilestoneStatus = (m.status == .done) ? .pending : .done
                        appState.updateMilestoneStatus(taskId: brief.task.id, milestoneId: m.id, status: next)
                    } label: {
                        Image(systemName: m.status == .done ? "checkmark.circle.fill" : "circle")
                            .foregroundStyle(m.status == .done ? .green : .secondary)
                    }
                    .buttonStyle(.plain)

                    VStack(alignment: .leading, spacing: 3) {
                        HStack(spacing: 6) {
                            Text(m.id).font(.caption2.monospaced()).foregroundStyle(.secondary)
                            Text(m.title).font(.subheadline.weight(.medium))
                        }
                        HStack(spacing: 6) {
                            Text(m.status.rawValue)
                                .font(.caption2)
                                .padding(.horizontal, 5)
                                .padding(.vertical, 1)
                                .background(Color.primary.opacity(0.06))
                                .clipShape(Capsule())
                            if m.ready {
                                Text("ready")
                                    .font(.caption2.bold())
                                    .foregroundStyle(.green)
                            } else if !m.blockedBy.isEmpty {
                                Text("blocked by \(m.blockedBy.joined(separator: ", "))")
                                    .font(.caption2)
                                    .foregroundStyle(.orange)
                            }
                        }
                    }
                    Spacer()
                }
                .padding(8)
                .background(Color.primary.opacity(0.03))
                .clipShape(RoundedRectangle(cornerRadius: 8))
            }
        }
    }

    // MARK: - Inbox & Wake Policy

    @ViewBuilder
    private func inboxSection(_ brief: TaskBrief) -> some View {
        GroupBox("Auto-Wake Policy") {
            Picker("Wake Policy", selection: Binding(
                get: { brief.task.wakePolicy },
                set: { appState.updateTaskWakePolicy(taskId: brief.task.id, policy: $0) }
            )) {
                Text("Manual").tag(WakePolicy.manual)
                Text("On Attention").tag(WakePolicy.onAttention)
                Text("Always").tag(WakePolicy.always)
            }
            .pickerStyle(.segmented)
            .labelsHidden()
        }

        if !brief.unreadInbox.isEmpty {
            Button {
                appState.feedUnreadInboxToStream(taskId: brief.task.id)
            } label: {
                Label("Feed \(brief.unreadInbox.count) Unread to Stream", systemImage: "paperplane")
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)
        }

        if brief.unreadInbox.isEmpty {
            Text("No unread inbox messages.")
                .font(.caption)
                .foregroundStyle(.secondary)
        } else {
            ForEach(brief.unreadInbox) { msg in
                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Text("#\(msg.id) · \(msg.kind.rawValue)")
                            .font(.caption2.monospaced().bold())
                            .foregroundStyle(msg.level == .error ? .red : (msg.level == .warn ? .orange : .secondary))
                        Spacer()
                        Button("Ack") {
                            appState.ackInboxMessage(id: msg.id)
                        }
                        .font(.caption2)
                        .buttonStyle(.bordered)
                    }
                    Text(msg.summary)
                        .font(.caption)
                }
                .padding(8)
                .background(Color.orange.opacity(0.07))
                .clipShape(RoundedRectangle(cornerRadius: 8))
            }
        }
    }

    // MARK: - Checkpoints & Todos

    @ViewBuilder
    private func checkpointsAndTodosSection(_ brief: TaskBrief) -> some View {
        GroupBox("Checkpoints") {
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    TextField("Record checkpoint…", text: $newCheckpointSummary)
                        .textFieldStyle(.roundedBorder)
                    Button("Add") {
                        let s = newCheckpointSummary
                        newCheckpointSummary = ""
                        appState.addCheckpoint(taskId: brief.task.id, summary: s, pct: nil)
                    }
                    .disabled(newCheckpointSummary.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }

                ForEach(brief.recentCheckpoints) { cp in
                    VStack(alignment: .leading, spacing: 2) {
                        HStack {
                            Text(cp.level.rawValue.uppercased())
                                .font(.caption2.bold())
                                .foregroundStyle(cp.level == .error ? .red : (cp.level == .warn ? .orange : .green))
                            if let pct = cp.pct {
                                Text("\(pct)%").font(.caption2.monospaced())
                            }
                            Spacer()
                            Text(cp.createdAt).font(.caption2).foregroundStyle(.tertiary)
                        }
                        Text(cp.summary).font(.caption)
                    }
                    .padding(.vertical, 4)
                    Divider()
                }
            }
        }

        GroupBox("Open Todos") {
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    TextField("New todo…", text: $newTodoTitle)
                        .textFieldStyle(.roundedBorder)
                    Button("Add") {
                        let t = newTodoTitle
                        newTodoTitle = ""
                        appState.addTodo(taskId: brief.task.id, title: t)
                    }
                    .disabled(newTodoTitle.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }

                ForEach(brief.openTodos) { td in
                    HStack {
                        Button {
                            appState.completeTodo(id: td.id)
                        } label: {
                            Image(systemName: "circle")
                        }
                        .buttonStyle(.plain)
                        Text(td.title).font(.caption)
                        Spacer()
                    }
                }
            }
        }
    }

    // MARK: - Structured Lists & Ephemeral Secrets

    @ViewBuilder
    private func listsAndSecretsSection(_ brief: TaskBrief) -> some View {
        GroupBox("Ephemeral Secret Slots") {
            if brief.availableSecrets.isEmpty {
                Text("No active secret slots bound to this task or project.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
            } else {
                VStack(alignment: .leading, spacing: 8) {
                    ForEach(brief.availableSecrets) { sec in
                        HStack {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(sec.title).font(.caption.weight(.semibold))
                                Text("\(sec.id) · \(sec.status.rawValue) · \(sec.remainingSeconds / 60)m left")
                                    .font(.caption2.monospaced())
                                    .foregroundStyle(.secondary)
                            }
                            Spacer()
                            Button("+4h") {
                                appState.extendSecretSlot(id: sec.id, addSeconds: 4 * 3600)
                            }
                            .font(.caption2)
                            .buttonStyle(.bordered)

                            Button(role: .destructive) {
                                appState.deleteSecretSlot(id: sec.id)
                            } label: {
                                Image(systemName: "flame.fill")
                            }
                            .buttonStyle(.borderless)
                        }
                    }
                }
            }
        }

        GroupBox("Structured Lists") {
            if brief.activeLists.isEmpty {
                Text("No structured lists created for this task.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
            } else {
                VStack(alignment: .leading, spacing: 10) {
                    ForEach(brief.activeLists, id: \.id) { list in
                        VStack(alignment: .leading, spacing: 4) {
                            HStack {
                                Text(list.title).font(.caption.weight(.semibold))
                                Spacer()
                                Text("\(list.activeRecordCount) rows")
                                    .font(.caption2.monospaced())
                                    .foregroundStyle(.secondary)
                            }
                            let records = appState.activeListsRecords[list.id] ?? []
                            ForEach(records.prefix(10)) { rec in
                                let rowText = rec.data.sorted { $0.key < $1.key }
                                    .map { "\($0.key): \($0.value.displayString)" }
                                    .joined(separator: " · ")
                                Text("#\(rec.id) \(rowText)")
                                    .font(.caption2.monospaced())
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                            }
                        }
                        Divider()
                    }
                }
            }
        }
    }
}
