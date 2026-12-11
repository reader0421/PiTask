import AppKit
import PiTaskCore
import PiTaskDesignSystem
import SwiftUI

struct TaskStreamCenterView: View {
    @Bindable var appState: PiTaskAppState
    @State private var composerText = ""
    @State private var composerHeight: CGFloat = 38
    @State private var attachedPaths: [String] = []

    private let readingColumnMaxWidth: CGFloat = 780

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
                        LazyVStack(alignment: .leading, spacing: 20) {
                            if timeline.isEmpty && liveText.isEmpty && liveThinking.isEmpty {
                                PiTaskEmptyState(
                                    icon: "sparkles",
                                    title: L10n.t("开始推进「\(brief.task.title)」", "Start \"\(brief.task.title)\""),
                                    subtitle: L10n.t("单任务单连续流 · 过程文件隔离在任务目录内，Enter 发送，Shift+Enter 换行。", "One Task, One Stream · Press Enter to send, Shift+Enter for newline."),
                                    accent: PiTaskModuleAccent.task.color
                                )
                                .padding(.top, 56)
                            }

                            ForEach(timeline) { entry in
                                timelineEntryView(entry)
                            }

                            // Live streaming assistant turn (frameless editorial prose)
                            if status == .running || !liveText.isEmpty || !liveThinking.isEmpty {
                                VStack(alignment: .leading, spacing: 10) {
                                    if !liveThinking.isEmpty {
                                        ThinkingBlockView(thinking: liveThinking)
                                    }
                                    if !liveText.isEmpty {
                                        StreamingMarkdownView(liveText)
                                    }
                                    if status == .running {
                                        HStack(spacing: 6) {
                                            ProgressView()
                                                .controlSize(.mini)
                                            Text(liveText.isEmpty
                                                 ? L10n.t("正在思考…", "Thinking…")
                                                 : L10n.t("正在生成…", "Generating…"))
                                                .font(.system(size: 11.5))
                                                .foregroundStyle(.secondary)
                                        }
                                        .padding(.top, 2)
                                    }
                                }
                                .frame(maxWidth: .infinity, alignment: .leading)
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

                            Color.clear.frame(height: 12).id("stream-bottom")
                        }
                        .frame(maxWidth: readingColumnMaxWidth, alignment: .leading)
                        .padding(.horizontal, 28)
                        .padding(.vertical, 20)
                        .frame(maxWidth: .infinity, alignment: .center)
                    }
                    .onChange(of: timeline.count) { _, _ in
                        withAnimation(.easeOut(duration: 0.15)) { proxy.scrollTo("stream-bottom", anchor: .bottom) }
                    }
                    .onChange(of: liveText.count) { _, _ in
                        proxy.scrollTo("stream-bottom", anchor: .bottom)
                    }
                }

                floatingComposer(taskId: taskId, status: status)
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

    // MARK: - Minimal Stream Top Bar

    @ViewBuilder
    private func streamControlBar(taskId: String, brief: TaskBrief, status: TaskStreamStatus) -> some View {
        HStack(spacing: 10) {
            StreamStatusDot(status: status)

            VStack(alignment: .leading, spacing: 2) {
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

            Button {
                appState.triggerStructuredRelay(taskId: taskId)
            } label: {
                Label(L10n.t("结构化接力", "Structured Relay"), systemImage: "bolt.horizontal.circle")
            }
            .buttonStyle(PiTaskGhostButtonStyle())
            .disabled(status != .idle && status != .stopped)
            .help(L10n.t("先将任务状态落盘至 SQLite，再开启新段注入最新 TaskBrief", "Flush structured state to SQLite and rotate to a fresh Pi context segment"))
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 9)
        .background(PiTaskTheme.headerBackground)
    }

    // MARK: - Big Three Style Message Turns

    @ViewBuilder
    private func timelineEntryView(_ entry: StreamTimelineEntry) -> some View {
        switch entry {
        case let .message(_, _, role, text, thinking, _):
            if role == "user" {
                UserMessageBubble(text: text)
            } else {
                AssistantMessageView(text: text, thinking: thinking)
            }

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

    // MARK: - Big Three Floating Pill Composer

    @ViewBuilder
    private func floatingComposer(taskId: String, status: TaskStreamStatus) -> some View {
        let isEmpty = composerText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && attachedPaths.isEmpty

        VStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 6) {
                if !attachedPaths.isEmpty {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 6) {
                            ForEach(attachedPaths, id: \.self) { path in
                                HStack(spacing: 5) {
                                    Image(systemName: "paperclip")
                                        .font(.system(size: 10))
                                    Text(URL(fileURLWithPath: path).lastPathComponent)
                                        .font(.system(size: 11, design: .monospaced))
                                        .lineLimit(1)
                                    Button {
                                        attachedPaths.removeAll { $0 == path }
                                    } label: {
                                        Image(systemName: "xmark.circle.fill")
                                            .font(.system(size: 11))
                                            .foregroundStyle(.secondary)
                                    }
                                    .buttonStyle(.plain)
                                }
                                .padding(.horizontal, 8)
                                .padding(.vertical, 4)
                                .background(PiTaskTheme.surfaceElevated)
                                .clipShape(Capsule())
                            }
                        }
                    }
                    .padding(.horizontal, 12)
                    .padding(.top, 10)
                }

                ZStack(alignment: .topLeading) {
                    if composerText.isEmpty {
                        Text(status == .running
                             ? L10n.t("输入插话纠偏指令（Enter 实时纠偏，Shift+Enter 换行）…", "Type to steer or queue follow-up…")
                             : L10n.t("给 Pi 发送指令…（Enter 发送，Shift+Enter 换行）", "Message Pi… (Enter to send, Shift+Enter for newline)"))
                            .font(.system(size: 13.5))
                            .foregroundStyle(.secondary.opacity(0.7))
                            .padding(.horizontal, 14)
                            .padding(.top, 12)
                            .allowsHitTesting(false)
                    }

                    BigThreeComposerTextView(
                        text: $composerText,
                        measuredHeight: $composerHeight,
                        placeholder: "",
                        minHeight: 36,
                        maxHeight: 180
                    ) {
                        submitComposer(taskId: taskId, status: status)
                    }
                    .frame(height: composerHeight)
                    .padding(.horizontal, 10)
                    .padding(.top, 6)
                }

                // Integrated bottom bar inside the pill (Attach · Model · Thinking  |  Send / Steer / Abort)
                HStack(spacing: 8) {
                    Button {
                        pickAttachment(taskId: taskId)
                    } label: {
                        Image(systemName: "paperclip")
                            .font(.system(size: 13, weight: .medium))
                            .foregroundStyle(.secondary)
                            .frame(width: 28, height: 28)
                            .background(PiTaskTheme.surfaceElevated.opacity(0.5))
                            .clipShape(Circle())
                    }
                    .buttonStyle(.plain)
                    .help(L10n.t("添加附件到任务 artifacts/ 目录", "Attach file to task artifacts/"))

                    // Live Model indicator
                    HStack(spacing: 5) {
                        Image(systemName: "cpu")
                            .font(.system(size: 10.5))
                        Text(appState.currentModelLabel)
                            .font(.system(size: 11.5, weight: .medium))
                            .lineLimit(1)
                    }
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 9)
                    .padding(.vertical, 5)
                    .background(PiTaskTheme.surfaceElevated.opacity(0.55))
                    .clipShape(Capsule())

                    // Thinking level menu pill
                    Menu {
                        ForEach(ThinkingLevel.allCases, id: \.self) { level in
                            Button {
                                appState.setThinkingLevel(level, for: taskId)
                            } label: {
                                if appState.selectedThinkingLevel == level {
                                    Label(level.rawValue, systemImage: "checkmark")
                                } else {
                                    Text(level.rawValue)
                                }
                            }
                        }
                    } label: {
                        HStack(spacing: 4) {
                            Image(systemName: "brain")
                                .font(.system(size: 10.5))
                            Text(L10n.t("思考：\(appState.selectedThinkingLevel.rawValue)", "Think: \(appState.selectedThinkingLevel.rawValue)"))
                                .font(.system(size: 11.5, weight: .medium))
                            Image(systemName: "chevron.up.chevron.down")
                                .font(.system(size: 9))
                        }
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 9)
                        .padding(.vertical, 5)
                        .background(PiTaskTheme.surfaceElevated.opacity(0.55))
                        .clipShape(Capsule())
                    }
                    .menuStyle(.borderlessButton)
                    .fixedSize()

                    Spacer()

                    if status == .running {
                        Button {
                            let payload = buildComposedPayload()
                            guard !payload.isEmpty else { return }
                            clearComposer()
                            appState.sendFollowUp(taskId: taskId, message: payload)
                        } label: {
                            Text(L10n.t("排入下一轮", "Follow-up"))
                                .font(.system(size: 11.5, weight: .medium))
                        }
                        .buttonStyle(PiTaskGhostButtonStyle())
                        .disabled(isEmpty)

                        Button {
                            let payload = buildComposedPayload()
                            guard !payload.isEmpty else { return }
                            clearComposer()
                            appState.sendSteer(taskId: taskId, message: payload)
                        } label: {
                            Label(L10n.t("实时纠偏", "Steer"), systemImage: "arrow.turn.down.right")
                        }
                        .buttonStyle(PiTaskPrimaryButtonStyle())
                        .disabled(isEmpty)

                        Button {
                            appState.abortStream(taskId: taskId)
                        } label: {
                            Image(systemName: "stop.fill")
                                .font(.system(size: 11, weight: .bold))
                                .foregroundStyle(.white)
                                .frame(width: 28, height: 28)
                                .background(PiTaskTheme.errorColor)
                                .clipShape(Circle())
                        }
                        .buttonStyle(.plain)
                        .help(L10n.t("中止当前生成", "Abort generation"))
                    } else {
                        Button {
                            submitComposer(taskId: taskId, status: status)
                        } label: {
                            Image(systemName: "arrow.up")
                                .font(.system(size: 13, weight: .bold))
                                .foregroundStyle(isEmpty ? Color.secondary : Color.white)
                                .frame(width: 30, height: 30)
                                .background(isEmpty ? PiTaskTheme.surfaceElevated : PiTaskTheme.accent)
                                .clipShape(Circle())
                        }
                        .buttonStyle(.plain)
                        .disabled(isEmpty || status == .relaying)
                        .help(L10n.t("发送（Enter）", "Send (Enter)"))
                    }
                }
                .padding(.horizontal, 12)
                .padding(.bottom, 10)
            }
            .background(
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .fill(PiTaskTheme.cardBackground)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .stroke(PiTaskTheme.strongBorder, lineWidth: 1)
            )
            .shadow(color: Color.black.opacity(0.18), radius: 10, x: 0, y: 4)
            .frame(maxWidth: readingColumnMaxWidth)
            .padding(.horizontal, 24)
            .padding(.top, 6)
            .padding(.bottom, 14)
        }
        .frame(maxWidth: .infinity)
        .background(PiTaskTheme.canvasBackground)
    }

    private func buildComposedPayload() -> String {
        let trimmed = composerText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !attachedPaths.isEmpty else { return trimmed }
        let refs = attachedPaths.map { "[Attachment: \($0)]" }.joined(separator: "\n")
        return trimmed.isEmpty ? refs : "\(trimmed)\n\n\(refs)"
    }

    private func clearComposer() {
        composerText = ""
        attachedPaths = []
        composerHeight = 36
    }

    private func submitComposer(taskId: String, status: TaskStreamStatus) {
        guard status != .relaying else { return }
        let payload = buildComposedPayload()
        guard !payload.isEmpty else { return }
        clearComposer()
        if status == .running {
            appState.sendSteer(taskId: taskId, message: payload)
        } else {
            appState.sendPrompt(taskId: taskId, message: payload)
        }
    }

    private func pickAttachment(taskId: String) {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = true
        if panel.runModal() == .OK {
            for url in panel.urls {
                if let copied = appState.copyAttachmentToTaskArtifacts(taskId: taskId, sourceURL: url) {
                    if !attachedPaths.contains(copied) {
                        attachedPaths.append(copied)
                    }
                }
            }
        }
    }
}

// MARK: - Right-Aligned User Bubble (Big Three Style)

private struct UserMessageBubble: View {
    let text: String
    @State private var isHovered = false
    @State private var copied = false

    var body: some View {
        HStack {
            Spacer(minLength: 90)
            VStack(alignment: .trailing, spacing: 4) {
                Text(text)
                    .font(.system(size: 14))
                    .lineSpacing(4)
                    .textSelection(.enabled)
                    .padding(.horizontal, 15)
                    .padding(.vertical, 10)
                    .background(
                        RoundedRectangle(cornerRadius: 16, style: .continuous)
                            .fill(PiTaskTheme.surfaceElevated)
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 16, style: .continuous)
                            .stroke(PiTaskTheme.subtleBorder, lineWidth: 1)
                    )

                HStack(spacing: 8) {
                    Button {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(text, forType: .string)
                        copied = true
                        DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) { copied = false }
                    } label: {
                        Label(copied ? L10n.t("已复制", "Copied") : L10n.t("复制", "Copy"), systemImage: copied ? "checkmark" : "doc.on.doc")
                            .font(.system(size: 10.5))
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                }
                .opacity(isHovered || copied ? 1 : 0)
                .animation(.easeInOut(duration: 0.12), value: isHovered)
            }
            .frame(maxWidth: 580, alignment: .trailing)
        }
        .onHover { isHovered = $0 }
    }
}

// MARK: - Frameless Editorial Assistant Turn (Big Three Style)

private struct AssistantMessageView: View {
    let text: String
    let thinking: String
    @State private var isHovered = false
    @State private var copied = false

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if !thinking.isEmpty {
                ThinkingBlockView(thinking: thinking)
            }
            if !text.isEmpty {
                StreamingMarkdownView(text)
            }

            HStack(spacing: 10) {
                Button {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(text, forType: .string)
                    copied = true
                    DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) { copied = false }
                } label: {
                    Label(copied ? L10n.t("已复制", "Copied") : L10n.t("复制", "Copy"), systemImage: copied ? "checkmark" : "doc.on.doc")
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
                Spacer()
            }
            .padding(.top, 2)
            .opacity(isHovered || copied ? 1 : 0)
            .animation(.easeInOut(duration: 0.12), value: isHovered)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .onHover { isHovered = $0 }
    }
}
