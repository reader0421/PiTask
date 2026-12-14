import SwiftUI
import PiTaskCore
import PiTaskDesignSystem

struct InboxDraft: Identifiable {
    let id = UUID()
    let sender: TaskRecord
    var reply: InboxMessage? = nil
}

struct TaskInboxComposeSheet: View {
    let appState: PiTaskAppState
    let draft: InboxDraft
    @Environment(\.dismiss) private var dismiss
    @State private var query = ""
    @State private var targetID = ""
    @State private var text = ""
    @State private var important = false
    @State private var checkpoint: Int64 = 0
    @State private var checkpoints: [CheckpointRecord] = []
    @State private var error: String?

    private var targets: [TaskRecord] {
        appState.taskDirectory.filter { $0.id != draft.sender.id && $0.status != .archived }
    }
    private var target: TaskRecord? { targets.first { $0.id == (draft.reply?.fromTaskId ?? targetID) } }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(draft.reply == nil ? L10n.t("发给其他任务", "Message another task") : L10n.t("回复任务", "Reply to task")).font(.title2.bold())
            Text(L10n.t("来自：", "From: ") + draft.sender.title + " · " + draft.sender.id).lineLimit(1)
            if let reply = draft.reply {
                Text("#\(reply.id) · \(reply.summary)").lineLimit(3).foregroundStyle(.secondary)
            }
            if let target {
                HStack {
                    Label(target.title + " · " + target.id, systemImage: "tray").lineLimit(1)
                    Spacer()
                    if draft.reply == nil { Button(L10n.t("更换", "Change")) { targetID = "" } }
                }
            } else if draft.reply == nil {
                PiTaskSearchField(L10n.t("搜索接收任务的标题或 ID", "Find recipient by title or ID"), text: $query)
                List(targets.filter { query.isEmpty || ($0.title + " " + $0.id).localizedCaseInsensitiveContains(query) }) { item in
                    Button { targetID = item.id } label: {
                        HStack {
                            Text(item.title).lineLimit(1)
                            Spacer()
                            Text(item.id).foregroundStyle(.secondary).font(.caption.monospaced())
                        }.contentShape(Rectangle())
                    }.buttonStyle(.plain)
                }.frame(height: 124)
            } else {
                Text(L10n.t("原任务不可用", "Original task unavailable")).foregroundStyle(.secondary)
            }
            PiTaskTextArea(L10n.t("输入消息…", "Write a message…"), text: $text, minHeight: 86)
            if !checkpoints.isEmpty {
                Picker(L10n.t("附带检查点", "Attach checkpoint"), selection: $checkpoint) {
                    Text(L10n.t("不附带", "None")).tag(Int64(0))
                    ForEach(checkpoints) { item in Text("#\(item.id) \(item.summary.prefix(42))").tag(item.id) }
                }
                if let item = checkpoints.first(where: { $0.id == checkpoint }) {
                    ScrollView { Text(item.summary).textSelection(.enabled) }.frame(maxHeight: 86)
                }
            }
            if draft.reply == nil { Toggle(L10n.t("标为高优先级", "High priority"), isOn: $important) }
            Text(wakeHint).font(.callout).foregroundStyle(.secondary)
            if let error { Text(error).foregroundStyle(.red) }
            HStack {
                Spacer()
                Button(L10n.t("取消", "Cancel")) { dismiss() }.keyboardShortcut(.cancelAction)
                Button(L10n.t("发送", "Send")) { send() }.keyboardShortcut(.return, modifiers: .command)
                    .disabled(target == nil || text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }.padding(20).frame(width: 500)
        .onAppear { checkpoints = (try? appState.env.tasks.listCheckpoints(taskId: draft.sender.id, limit: 500)) ?? [] }
    }

    private var wakeHint: String {
        guard draft.reply == nil, let target, target.status != .done,
              target.wakePolicy == .always || (target.wakePolicy == .onAttention && important) else {
            return L10n.t("仅投递到收件箱，不自动唤醒对方。", "Inbox only. No automatic wake.")
        }
        return L10n.t("接收任务允许自动唤醒，发送后可能开始执行。", "The recipient allows automatic wake and may start working.")
    }

    private func send() {
        guard let target else { return }
        do {
            let store = appState.env.tasks
            guard try store.requireTask(target.id).status != .archived else { throw PiTaskError.conflict("Recipient archived") }
            let result = try store.sendInbox(toTaskId: target.id, fromTaskId: draft.sender.id,
                kind: checkpoint == 0 ? .report : .checkpoint, summary: text, replyTo: draft.reply?.id,
                checkpoint: checkpoint == 0 ? nil : checkpoint, ref: draft.id.uuidString,
                level: important ? .warn : .ok, actor: "user")
            appState.reloadAll()
            appState.hooks.dispatch(event: "inbox.received", taskId: target.id)
            Task { _ = try? await appState.wakeCoordinator.handleInboxArrival(result) }
            dismiss()
        } catch { self.error = error.localizedDescription }
    }
}
