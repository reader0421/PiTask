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
                Divider()

                ScrollViewReader { proxy in
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 12) {
                            if timeline.isEmpty && liveText.isEmpty && liveThinking.isEmpty {
                                VStack(spacing: 8) {
                                    Image(systemName: "bubble.left.and.text.bubble.right")
                                        .font(.largeTitle)
                                        .foregroundStyle(.tertiary)
                                    Text("One Task, One Stream")
                                        .font(.headline)
                                    Text("Send a prompt below to launch `pi --mode rpc` isolated in this task's directory.")
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 48)
                            }

                            ForEach(timeline) { entry in
                                timelineEntryView(entry)
                            }

                            if !liveThinking.isEmpty {
                                ThinkingBlockView(thinking: liveThinking)
                            }
                            if !liveText.isEmpty {
                                StreamingMarkdownView(liveText)
                                    .padding(12)
                                    .background(Color.primary.opacity(0.03))
                                    .clipShape(RoundedRectangle(cornerRadius: 10))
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

                Divider()
                composerBar(taskId: taskId, status: status)
            }
        } else {
            ContentUnavailableView(
                "Select or Create a Task",
                systemImage: "sidebar.left",
                description: Text("Each task maintains a single continuous Pi stream with structured memory.")
            )
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    @ViewBuilder
    private func streamControlBar(taskId: String, brief: TaskBrief, status: TaskStreamStatus) -> some View {
        HStack(spacing: 10) {
            StreamStatusDot(status: status)

            VStack(alignment: .leading, spacing: 2) {
                Text(brief.task.title)
                    .font(.headline)
                    .lineLimit(1)
                HStack(spacing: 6) {
                    Text(brief.task.id)
                        .font(.caption.monospaced())
                        .foregroundStyle(.secondary)
                    if let project = brief.project {
                        Text(project.name)
                            .font(.caption2.weight(.medium))
                            .padding(.horizontal, 6)
                            .padding(.vertical, 1)
                            .background(Color.accentColor.opacity(0.14))
                            .clipShape(Capsule())
                    }
                    Text("Seg #\(brief.activeSegmentIndex)")
                        .font(.caption2.monospaced())
                        .foregroundStyle(.secondary)
                }
            }

            Spacer()

            if let usage = appState.usageByTask[taskId], usage.totalTokens > 0 {
                Text("\(usage.totalTokens) tok")
                    .font(.caption.monospaced())
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(Color.primary.opacity(0.05))
                    .clipShape(Capsule())
            }

            Picker("Thinking", selection: Binding(
                get: { appState.selectedThinkingLevel },
                set: { appState.setThinkingLevel($0, for: taskId) }
            )) {
                ForEach(ThinkingLevel.allCases, id: \.self) { level in
                    Text(level.rawValue).tag(level)
                }
            }
            .frame(width: 96)
            .labelsHidden()

            Button {
                appState.triggerStructuredRelay(taskId: taskId)
            } label: {
                Label("Structured Relay", systemImage: "bolt.horizontal.circle")
                    .font(.caption.weight(.medium))
            }
            .buttonStyle(.bordered)
            .disabled(status != .idle && status != .stopped)
            .help("Flush structured state to SQLite and rotate to a fresh Pi context segment")
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
    }

    @ViewBuilder
    private func timelineEntryView(_ entry: StreamTimelineEntry) -> some View {
        switch entry {
        case let .message(_, _, role, text, thinking, _):
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Text(role == "user" ? "You" : "Pi")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(role == "user" ? .blue : .secondary)
                    Spacer()
                }
                if !thinking.isEmpty {
                    ThinkingBlockView(thinking: thinking)
                }
                if !text.isEmpty {
                    StreamingMarkdownView(text)
                }
            }
            .padding(12)
            .background(role == "user" ? Color.accentColor.opacity(0.08) : Color.primary.opacity(0.03))
            .clipShape(RoundedRectangle(cornerRadius: 10))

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
                .font(.body)
                .frame(minHeight: 54, maxHeight: 120)
                .scrollContentBackground(.hidden)
                .padding(8)
                .background(Color(nsColor: .textBackgroundColor))
                .clipShape(RoundedRectangle(cornerRadius: 8))
                .overlay(RoundedRectangle(cornerRadius: 8).stroke(Color.primary.opacity(0.15)))

            HStack {
                if status == .running {
                    Button(role: .destructive) {
                        appState.abortStream(taskId: taskId)
                    } label: {
                        Label("Abort", systemImage: "stop.fill")
                    }
                    .buttonStyle(.bordered)

                    Spacer()

                    Button("Queue Follow-up") {
                        let msg = composerText
                        composerText = ""
                        appState.sendFollowUp(taskId: taskId, message: msg)
                    }
                    .buttonStyle(.bordered)
                    .disabled(composerText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)

                    Button("Steer Now") {
                        let msg = composerText
                        composerText = ""
                        appState.sendSteer(taskId: taskId, message: msg)
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(composerText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                } else {
                    Text(status == .relaying ? "Relaying segment…" : "Isolated in Task Dir")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Spacer()
                    Button {
                        let msg = composerText
                        composerText = ""
                        appState.sendPrompt(taskId: taskId, message: msg)
                    } label: {
                        Label("Send", systemImage: "paperplane.fill")
                    }
                    .buttonStyle(.borderedProminent)
                    .keyboardShortcut(.return, modifiers: .command)
                    .disabled(composerText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || status == .relaying)
                }
            }
        }
        .padding(12)
    }
}
