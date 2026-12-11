import AppKit
import PiTaskCore
import PiTaskDesignSystem
import SwiftUI

private enum InspectorTab: String, CaseIterable, Identifiable {
    case overview
    case milestones
    case inbox
    case checkpoints
    case listsAndSecrets
    var id: String { rawValue }

    var label: String {
        switch self {
        case .overview: return L10n.t("概览", "Overview")
        case .milestones: return L10n.t("里程碑", "Milestones")
        case .inbox: return L10n.t("收件箱", "Inbox")
        case .checkpoints: return L10n.t("检查点", "Checkpoints")
        case .listsAndSecrets: return L10n.t("清单", "Lists")
        }
    }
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
                PiTaskSegmentedBar(
                    selection: $tab,
                    items: [
                        PiTaskSegmentedItem(.overview, title: InspectorTab.overview.label),
                        PiTaskSegmentedItem(.milestones, title: InspectorTab.milestones.label, badge: brief.milestones.isEmpty ? nil : "\(brief.milestones.count)"),
                        PiTaskSegmentedItem(.inbox, title: InspectorTab.inbox.label, badge: brief.unreadInbox.isEmpty ? nil : "\(brief.unreadInbox.count)"),
                        PiTaskSegmentedItem(.checkpoints, title: InspectorTab.checkpoints.label),
                        PiTaskSegmentedItem(.listsAndSecrets, title: InspectorTab.listsAndSecrets.label),
                    ],
                    compact: true
                )
                .padding(10)

                Rectangle().fill(PiTaskTheme.subtleBorder).frame(height: 1)

                ScrollView {
                    VStack(alignment: .leading, spacing: 12) {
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
            PiTaskEmptyState(
                icon: "info.circle",
                title: L10n.t("未选择任务", "No Task Selected"),
                subtitle: L10n.t("选中左侧任务后可在此查看里程碑 DAG、收件箱、检查点与宽表清单。", "Select a task to inspect milestones, inbox, checkpoints, and lists."),
                accent: PiTaskModuleAccent.task.color
            )
        }
    }

    // MARK: - Overview

    @ViewBuilder
    private func overviewSection(_ brief: TaskBrief) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            PiTaskSectionLabel(L10n.t("任务工作目录", "Task Directory"))
            Text(brief.taskDir)
                .font(.system(size: 11, design: .monospaced))
                .foregroundStyle(.secondary)
                .textSelection(.enabled)
            Button {
                NSWorkspace.shared.open(URL(fileURLWithPath: brief.taskDir, isDirectory: true))
            } label: {
                Label(L10n.t("在访达中打开", "Reveal in Finder"), systemImage: "folder")
            }
            .buttonStyle(PiTaskGhostButtonStyle())
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .pitaskCard(padding: 12)

        VStack(alignment: .leading, spacing: 8) {
            PiTaskSectionLabel(L10n.t("关联代码库", "Bound Repositories"))
            if let repos = brief.project?.repositories, !repos.isEmpty {
                ForEach(repos, id: \.id) { repo in
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(repo.name).font(.system(size: 12, weight: .semibold))
                            Text(repo.path).font(.system(size: 10.5, design: .monospaced)).foregroundStyle(.secondary).lineLimit(1)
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
            } else {
                Text(L10n.t("未绑定代码库（无代码库任务）", "No bound repositories (Repo-Optional task)"))
                    .font(.system(size: 11.5))
                    .foregroundStyle(.secondary)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .pitaskCard(padding: 12)

        VStack(alignment: .leading, spacing: 8) {
            PiTaskSectionLabel("README.md")
            Text(brief.readmeExcerpt.isEmpty ? L10n.t("（暂无内容）", "(Empty)") : brief.readmeExcerpt)
                .font(.system(size: 11.5))
                .foregroundStyle(.secondary)
                .textSelection(.enabled)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .pitaskCard(padding: 12)
    }

    // MARK: - Milestones (DAG)

    @ViewBuilder
    private func milestonesSection(_ brief: TaskBrief) -> some View {
        let doneCount = brief.milestones.filter { $0.status == .done }.count
        if !brief.milestones.isEmpty {
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    PiTaskSectionLabel(L10n.t("里程碑进度", "Milestone Progress"))
                    Spacer()
                    Text("\(doneCount)/\(brief.milestones.count)")
                        .font(.system(size: 11, weight: .semibold, design: .monospaced))
                        .foregroundStyle(PiTaskTheme.okColor)
                }
                PiTaskProgressBar(value: Double(doneCount) / Double(brief.milestones.count) * 100.0)
            }
            .pitaskCard(padding: 12)
        }

        HStack(spacing: 6) {
            TextField(L10n.t("新里程碑标题…", "New milestone title…"), text: $newMilestoneTitle)
                .textFieldStyle(.roundedBorder)
            Button(L10n.t("添加", "Add")) {
                let title = newMilestoneTitle
                newMilestoneTitle = ""
                appState.addMilestone(taskId: brief.task.id, title: title)
            }
            .buttonStyle(PiTaskPrimaryButtonStyle())
            .disabled(newMilestoneTitle.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        }

        if brief.milestones.isEmpty {
            Text(L10n.t("暂未定义里程碑。", "No milestones defined yet."))
                .font(.system(size: 12))
                .foregroundStyle(.secondary)
        } else {
            ForEach(brief.milestones) { m in
                HStack(alignment: .top, spacing: 8) {
                    Button {
                        let next: MilestoneStatus = (m.status == .done) ? .pending : .done
                        appState.updateMilestoneStatus(taskId: brief.task.id, milestoneId: m.id, status: next)
                    } label: {
                        Image(systemName: m.status == .done ? "checkmark.circle.fill" : "circle")
                            .foregroundStyle(m.status == .done ? PiTaskTheme.okColor : .secondary)
                    }
                    .buttonStyle(.plain)

                    VStack(alignment: .leading, spacing: 4) {
                        HStack(spacing: 6) {
                            Text(m.id).font(.system(size: 10.5, design: .monospaced)).foregroundStyle(.secondary)
                            Text(m.title).font(.system(size: 12.5, weight: .medium))
                        }
                        HStack(spacing: 6) {
                            PiTaskStatusBadge(m.status.rawValue, tone: m.status == .done ? .ok : (m.status == .blocked ? .error : .neutral))
                            if m.ready {
                                PiTaskStatusBadge(L10n.t("就绪", "ready"), tone: .ok, showDot: true)
                            } else if !m.blockedBy.isEmpty {
                                PiTaskStatusBadge(L10n.t("阻塞：\(m.blockedBy.joined(separator: ", "))", "blocked: \(m.blockedBy.joined(separator: ", "))"), tone: .warn)
                            }
                        }
                    }
                    Spacer()
                }
                .pitaskCard(padding: 10)
            }
        }
    }

    // MARK: - Inbox & Wake Policy

    @ViewBuilder
    private func inboxSection(_ brief: TaskBrief) -> some View {
        VStack(alignment: .leading, spacing: 8) {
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
        .pitaskCard(padding: 12)

        if !brief.unreadInbox.isEmpty {
            Button {
                appState.feedUnreadInboxToStream(taskId: brief.task.id)
            } label: {
                Label(L10n.t("将 \(brief.unreadInbox.count) 条未读消息喂入对话流", "Feed \(brief.unreadInbox.count) Unread to Stream"), systemImage: "paperplane")
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(PiTaskPrimaryButtonStyle())
        }

        if brief.unreadInbox.isEmpty {
            Text(L10n.t("暂无未读收件箱消息。", "No unread inbox messages."))
                .font(.system(size: 12))
                .foregroundStyle(.secondary)
        } else {
            ForEach(brief.unreadInbox) { msg in
                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        PiTaskStatusBadge("#\(msg.id) · \(msg.kind.rawValue)", tone: msg.level == .error ? .error : (msg.level == .warn ? .warn : .info))
                        Spacer()
                        Button(L10n.t("已读", "Ack")) {
                            appState.ackInboxMessage(id: msg.id)
                        }
                        .buttonStyle(PiTaskGhostButtonStyle())
                    }
                    Text(msg.summary)
                        .font(.system(size: 12))
                }
                .pitaskCard(padding: 10, highlighted: true, accent: PiTaskTheme.warnColor)
            }
        }
    }

    // MARK: - Checkpoints & Todos

    @ViewBuilder
    private func checkpointsAndTodosSection(_ brief: TaskBrief) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            PiTaskSectionLabel(L10n.t("检查点心跳", "Checkpoints"))
            HStack(spacing: 6) {
                TextField(L10n.t("记录阶段进展…", "Record checkpoint…"), text: $newCheckpointSummary)
                    .textFieldStyle(.roundedBorder)
                Button(L10n.t("记录", "Add")) {
                    let s = newCheckpointSummary
                    newCheckpointSummary = ""
                    appState.addCheckpoint(taskId: brief.task.id, summary: s, pct: nil)
                }
                .buttonStyle(PiTaskPrimaryButtonStyle())
                .disabled(newCheckpointSummary.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }

            ForEach(brief.recentCheckpoints) { cp in
                VStack(alignment: .leading, spacing: 3) {
                    HStack {
                        PiTaskStatusBadge(cp.level.rawValue.uppercased(), tone: cp.level == .error ? .error : (cp.level == .warn ? .warn : .ok))
                        if let pct = cp.pct {
                            PiTaskStatusBadge("\(pct)%", tone: .info)
                        }
                        Spacer()
                        Text(cp.createdAt).font(.system(size: 10)).foregroundStyle(.tertiary)
                    }
                    Text(cp.summary).font(.system(size: 12))
                }
                .padding(.vertical, 4)
                Rectangle().fill(PiTaskTheme.subtleBorder).frame(height: 1)
            }
        }
        .pitaskCard(padding: 12)

        VStack(alignment: .leading, spacing: 8) {
            PiTaskSectionLabel(L10n.t("待办事项", "Open Todos"))
            HStack(spacing: 6) {
                TextField(L10n.t("新建待办…", "New todo…"), text: $newTodoTitle)
                    .textFieldStyle(.roundedBorder)
                Button(L10n.t("添加", "Add")) {
                    let t = newTodoTitle
                    newTodoTitle = ""
                    appState.addTodo(taskId: brief.task.id, title: t)
                }
                .buttonStyle(PiTaskPrimaryButtonStyle())
                .disabled(newTodoTitle.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }

            ForEach(brief.openTodos) { td in
                HStack {
                    Button {
                        appState.completeTodo(id: td.id)
                    } label: {
                        Image(systemName: "circle")
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                    Text(td.title).font(.system(size: 12))
                    Spacer()
                }
            }
        }
        .pitaskCard(padding: 12)
    }

    // MARK: - Structured Lists & Ephemeral Secrets

    @ViewBuilder
    private func listsAndSecretsSection(_ brief: TaskBrief) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            PiTaskSectionLabel(L10n.t("关联临时环境变量槽", "Ephemeral Secret Slots"))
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

        VStack(alignment: .leading, spacing: 8) {
            PiTaskSectionLabel(L10n.t("结构化宽表清单", "Structured Lists"))
            if brief.activeLists.isEmpty {
                Text(L10n.t("当前任务暂无结构化清单。", "No structured lists created for this task."))
                    .font(.system(size: 11.5))
                    .foregroundStyle(.secondary)
            } else {
                ForEach(brief.activeLists, id: \.id) { list in
                    VStack(alignment: .leading, spacing: 4) {
                        HStack {
                            Text(list.title).font(.system(size: 12, weight: .semibold))
                            Spacer()
                            PiTaskStatusBadge("\(list.activeRecordCount) rows", tone: .neutral)
                        }
                        let records = appState.activeListsRecords[list.id] ?? []
                        ForEach(records.prefix(10)) { rec in
                            let rowText = rec.data.sorted { $0.key < $1.key }
                                .map { "\($0.key): \($0.value.displayString)" }
                                .joined(separator: " · ")
                            Text("#\(rec.id) \(rowText)")
                                .font(.system(size: 10.5, design: .monospaced))
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }
                    }
                    Rectangle().fill(PiTaskTheme.subtleBorder).frame(height: 1)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .pitaskCard(padding: 12)
    }
}
