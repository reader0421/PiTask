import AppKit
import PiTaskCore
import PiTaskDesignSystem
import SwiftUI

struct TaskStreamCenterView: View {
    @Bindable var appState: PiTaskAppState
    @State private var composerText = ""

    var body: some View {
        if let taskId = appState.selectedTaskId, let brief = appState.activeBrief {
            let status = appState.streamStatusByTask[taskId] ?? .stopped
            let timeline = appState.timelineByTask[taskId] ?? []
            let liveText = appState.streamingTextByTask[taskId] ?? ""
            let liveThinking = appState.streamingThinkingByTask[taskId] ?? ""
            let uiRequests = appState.pendingUIRequestsByTask[taskId] ?? []
            let pendingSecrets = appState.pendingSecretSlotsForSelectedTask

            VStack(spacing: 0) {
                streamControlBar(taskId: taskId, brief: brief, status: status)
                Rectangle().fill(PiTaskTheme.subtleBorder).frame(height: 1)

                ScrollViewReader { proxy in
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 12) {
                            if timeline.isEmpty && liveText.isEmpty && liveThinking.isEmpty {
                                PiTaskEmptyState(
                                    icon: "bubble.left.and.text.bubble.right",
                                    title: L10n.t("单任务单连续流", "One Task, One Stream"),
                                    subtitle: L10n.t("在下方输入指令，将在该任务独立目录内启动 `pi --mode rpc`，过程数据与代码库物理隔离。", "Send a prompt below to launch `pi --mode rpc` isolated in this task's directory."),
                                    accent: PiTaskModuleAccent.task.color
                                )
                                .padding(.top, 40)
                            }

                            ForEach(timeline) { entry in
                                timelineEntryView(entry)
                            }

                            if !liveThinking.isEmpty {
                                ThinkingBlockView(thinking: liveThinking)
                            }
                            if !liveText.isEmpty {
                                StreamingMarkdownView(liveText)
                                    .pitaskCard(padding: 12, highlighted: true, accent: PiTaskTheme.accent)
                            }

                            // Inline blocking extension_ui cards (e.g., subtask confirm)
                            ForEach(uiRequests) { req in
                                InlineExtensionUICard(request: req) { response in
                                    appState.respondToUIRequest(taskId: taskId, response: response)
                                }
                            }

                            // Inline zero-leak ephemeral secret cards (direct 0600 save; never touches RPC)
                            ForEach(pendingSecrets) { slot in
                                InlineSecretRequestCard(
                                    slot: slot,
                                    onSave: { values, fileContent, ttl in
                                        appState.saveSecretSlot(id: slot.id, values: values, fileContent: fileContent, ttlSeconds: ttl)
                                    },
                                    onCancel: {
                                        appState.dismissedSecretSlotIds.insert(slot.id)
                                    }
                                )
                            }

                            Color.clear.frame(height: 1).id("stream-bottom")
                        }
                        .padding(16)
                    }
                    .onChange(of: timeline.count) { _, _ in
                        withAnimation { proxy.scrollTo("stream-bottom", anchor: .bottom) }
                    }
                    .onChange(of: liveText.count) { _, _ in
                        proxy.scrollTo("stream-bottom", anchor: .bottom)
                    }
                }

                Rectangle().fill(PiTaskTheme.subtleBorder).frame(height: 1)
                composerBar(taskId: taskId, status: status)
            }
        } else {
            PiTaskEmptyState(
                icon: "sidebar.left",
                title: L10n.t("选择或新建任务", "Select or Create a Task"),
                subtitle: L10n.t("每个任务拥有唯一一条连续对话流与结构化任务记忆。", "Each task maintains a single continuous Pi stream with structured memory."),
                accent: PiTaskModuleAccent.task.color
            )
        }
    }

    @ViewBuilder
    private func streamControlBar(taskId: String, brief: TaskBrief, status: TaskStreamStatus) -> some View {
        HStack(spacing: 10) {
            StreamStatusDot(status: status)

            VStack(alignment: .leading, spacing: 3) {
                Text(brief.task.title)
                    .font(.system(size: 13.5, weight: .semibold))
                    .lineLimit(1)
                HStack(spacing: 6) {
                    Text(brief.task.id)
                        .font(.system(size: 11, design: .monospaced))
                        .foregroundStyle(.secondary)
                    if let project = brief.project {
                        PiTaskStatusBadge(project.name, tone: .tinted(PiTaskModuleAccent.project.color))
                    }
                    PiTaskStatusBadge(L10n.t("第 \(brief.activeSegmentIndex) 段", "Seg #\(brief.activeSegmentIndex)"), tone: .neutral)
                }
            }

            Spacer()

            if let usage = appState.usageByTask[taskId], usage.totalTokens > 0 {
                PiTaskStatusBadge("\(usage.totalTokens) tok", tone: .info)
            }

            Picker(L10n.t("思考深度", "Thinking"), selection: Binding(
                get: { appState.selectedThinkingLevel },
                set: { appState.setThinkingLevel($0, for: taskId) }
            )) {
                ForEach(ThinkingLevel.allCases, id: \.self) { level in
                    Text(level.rawValue).tag(level)
                }
            }
            .frame(width: 92)
            .labelsHidden()

            Button {
                appState.triggerStructuredRelay(taskId: taskId)
            } label: {
                Label(L10n.t("结构化接力", "Structured Relay"), systemImage: "bolt.horizontal.circle")
            }
            .buttonStyle(PiTaskGhostButtonStyle())
            .disabled(status != .idle && status != .stopped)
            .help(L10n.t("先将任务状态落盘至 SQLite，再开启新段注入最新 TaskBrief", "Flush structured state to SQLite and rotate to a fresh Pi context segment"))
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .background(PiTaskTheme.headerBackground)
    }

    @ViewBuilder
    private func timelineEntryView(_ entry: StreamTimelineEntry) -> some View {
        switch entry {
        case let .message(_, _, role, text, thinking, _):
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 6) {
                    Text(role == "user" ? L10n.t("我", "You") : "Pi")
                        .font(.system(size: 11.5, weight: .semibold))
                        .foregroundStyle(role == "user" ? PiTaskTheme.accent : .secondary)
                    Spacer()
                }
                if !thinking.isEmpty {
                    ThinkingBlockView(thinking: thinking)
                }
                if !text.isEmpty {
                    StreamingMarkdownView(text)
                }
            }
            .pitaskCard(
                padding: 12,
                highlighted: role == "user",
                accent: PiTaskTheme.accent
            )

        case let .toolActivity(_, _, toolName, summary, isPiTaskTool, isError):
            if isPiTaskTool {
                PiTaskToolCapsuleView(toolName: toolName, summary: summary, isError: isError)
            } else {
                StandardToolActivityRow(toolName: toolName, summary: summary, isError: isError)
            }

        case let .relayDivider(_, segIdx, _, handoffNote, _):
            RelayDividerView(segmentIndex: segIdx, handoffNote: handoffNote)
        }
    }

    @ViewBuilder
    private func composerBar(taskId: String, status: TaskStreamStatus) -> some View {
        VStack(spacing: 8) {
            TextEditor(text: $composerText)
                .font(.system(size: 13))
                .frame(minHeight: 56, maxHeight: 124)
                .scrollContentBackground(.hidden)
                .padding(10)
                .background(PiTaskTheme.inputBackground)
                .clipShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 9, style: .continuous).stroke(PiTaskTheme.strongBorder, lineWidth: 1))

            HStack(spacing: 8) {
                if status == .running {
                    Button {
                        appState.abortStream(taskId: taskId)
                    } label: {
                        Label(L10n.t("中止", "Abort"), systemImage: "stop.fill")
                            .foregroundStyle(PiTaskTheme.errorColor)
                    }
                    .buttonStyle(PiTaskGhostButtonStyle())

                    Spacer()

                    Button(L10n.t("排入下一轮", "Queue Follow-up")) {
                        let msg = composerText
                        composerText = ""
                        appState.sendFollowUp(taskId: taskId, message: msg)
                    }
                    .buttonStyle(PiTaskGhostButtonStyle())
                    .disabled(composerText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)

                    Button(L10n.t("实时纠偏", "Steer Now")) {
                        let msg = composerText
                        composerText = ""
                        appState.sendSteer(taskId: taskId, message: msg)
                    }
                    .buttonStyle(PiTaskPrimaryButtonStyle())
                    .disabled(composerText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                } else {
                    Text(status == .relaying
                         ? L10n.t("正在结构化接力…", "Relaying segment…")
                         : L10n.t("运行于独立任务目录（与代码库物理隔离）· ⌘↵ 发送", "Isolated in Task Dir · ⌘↵ Send"))
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                    Spacer()
                    Button {
                        let msg = composerText
                        composerText = ""
                        appState.sendPrompt(taskId: taskId, message: msg)
                    } label: {
                        Label(L10n.t("发送", "Send"), systemImage: "paperplane.fill")
                    }
                    .buttonStyle(PiTaskPrimaryButtonStyle())
                    .keyboardShortcut(.return, modifiers: .command)
                    .disabled(composerText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || status == .relaying)
                }
            }
        }
        .padding(12)
        .background(PiTaskTheme.headerBackground)
    }
}
