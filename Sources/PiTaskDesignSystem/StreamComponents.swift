import AppKit
import PiTaskCore
import SwiftUI

// MARK: - Stream Status Breathing Indicator

public struct StreamStatusDot: View {
    public let status: TaskStreamStatus

    public init(status: TaskStreamStatus) {
        self.status = status
    }

    public var body: some View {
        Circle()
            .fill(dotColor)
            .frame(width: 8, height: 8)
            .overlay(
                Circle()
                    .stroke(dotColor.opacity(0.35), lineWidth: isAnimated ? 3 : 0)
            )
    }

    private var dotColor: Color {
        switch status {
        case .running: return PiTaskTheme.okColor
        case .waitingInput: return PiTaskTheme.errorColor
        case .relaying: return PiTaskTheme.accent
        case .error: return PiTaskTheme.warnColor
        case .idle, .stopped: return .secondary.opacity(0.45)
        }
    }

    private var isAnimated: Bool {
        switch status {
        case .running, .waitingInput, .relaying: return true
        default: return false
        }
    }
}

// MARK: - Collapsible Thinking Block

public struct ThinkingBlockView: View {
    public let thinking: String
    @State private var expanded = false

    public init(thinking: String) {
        self.thinking = thinking
    }

    public var body: some View {
        DisclosureGroup(isExpanded: $expanded) {
            Text(thinking)
                .font(.caption.monospaced())
                .foregroundStyle(.secondary)
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.top, 4)
        } label: {
            Label(L10n.t("思考过程", "Thinking Process"), systemImage: "brain")
                .font(.caption.weight(.medium))
                .foregroundStyle(.secondary)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
        .background(PiTaskTheme.inputBackground)
        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).stroke(PiTaskTheme.subtleBorder, lineWidth: 1))
    }
}

// MARK: - PiTask Structured State Capsule (`pitask_*` tools)

public struct PiTaskToolCapsuleView: View {
    public let toolName: String
    public let summary: String
    public let isError: Bool
    @State private var expanded = false

    public init(toolName: String, summary: String, isError: Bool = false) {
        self.toolName = toolName
        self.summary = summary
        self.isError = isError
    }

    public var body: some View {
        let oneLine = humanReadableSummary
        let canExpand = !summary.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && summary != "Running…"

        VStack(alignment: .leading, spacing: 6) {
            Button {
                if canExpand {
                    withAnimation(.easeInOut(duration: 0.16)) {
                        expanded.toggle()
                    }
                }
            } label: {
                HStack(spacing: 8) {
                    Image(systemName: iconName)
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(isError ? PiTaskTheme.errorColor : PiTaskTheme.accent)
                    Text(displayTitle)
                        .font(.system(size: 11.5, weight: .semibold))
                        .foregroundStyle(.primary)
                    if !oneLine.isEmpty {
                        Text(oneLine)
                            .font(.system(size: 11.5))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .truncationMode(.tail)
                    }
                    Spacer(minLength: 4)
                    if canExpand {
                        Image(systemName: expanded ? "chevron.up" : "chevron.down")
                            .font(.system(size: 9.5, weight: .semibold))
                            .foregroundStyle(.tertiary)
                    }
                }
                .padding(.horizontal, 11)
                .padding(.vertical, 6.5)
                .background((isError ? PiTaskTheme.errorColor : PiTaskTheme.accent).opacity(0.09))
                .clipShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 9, style: .continuous)
                        .stroke((isError ? PiTaskTheme.errorColor : PiTaskTheme.accent).opacity(0.24), lineWidth: 1)
                )
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            if expanded && canExpand {
                ScrollView(.horizontal, showsIndicators: true) {
                    Text(summary)
                        .font(.system(size: 11, design: .monospaced))
                        .foregroundStyle(.secondary)
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .frame(maxHeight: 240)
                .padding(10)
                .background(PiTaskTheme.cardBackground, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).stroke(PiTaskTheme.subtleBorder, lineWidth: 1))
            }
        }
    }

    private var iconName: String {
        switch toolName {
        case "pitask_brief": return "doc.text.magnifyingglass"
        case "pitask_milestone": return "flag.checkered"
        case "pitask_checkpoint": return "checkmark.seal"
        case "pitask_inbox_send", "pitask_inbox_ack": return "tray.full"
        case "pitask_subtask_spawn": return "arrow.triangle.branch"
        case "pitask_list": return "tablecells"
        case "pitask_secret_request", "pitask_secret_exec": return "key.fill"
        default: return "sparkles"
        }
    }

    private var displayTitle: String {
        switch toolName {
        case "pitask_brief": return L10n.t("任务简报", "Task Brief")
        case "pitask_milestone": return L10n.t("里程碑", "Milestone")
        case "pitask_checkpoint": return L10n.t("检查点", "Checkpoint")
        case "pitask_inbox_send": return L10n.t("投递收件箱", "Send Inbox")
        case "pitask_inbox_ack": return L10n.t("已读收件箱", "Ack Inbox")
        case "pitask_subtask_spawn": return L10n.t("派发子任务", "Spawn Subtask")
        case "pitask_list": return L10n.t("结构化清单", "Structured List")
        case "pitask_secret_request": return L10n.t("申请临时凭据", "Request Secret")
        case "pitask_secret_exec": return L10n.t("注入执行", "Secret Exec")
        default:
            return toolName.replacingOccurrences(of: "pitask_", with: "").replacingOccurrences(of: "_", with: " ").capitalized
        }
    }

    private var humanReadableSummary: String {
        let trimmed = summary.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty { return "" }
        if trimmed == "Running…" { return L10n.t("执行中…", "Running…") }

        if trimmed.hasPrefix("{"),
           let data = trimmed.data(using: .utf8),
           let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        {
            if toolName == "pitask_brief" {
                var parts: [String] = []
                if let task = json["task"] as? [String: Any] {
                    if let tid = task["id"] as? String { parts.append(tid) }
                    if let title = task["title"] as? String, !title.isEmpty { parts.append(title) }
                }
                if let ms = json["milestones"] as? [Any] {
                    parts.append(L10n.t("\(ms.count) 里程碑", "\(ms.count) milestones"))
                }
                if let unread = json["unread_inbox"] as? [Any], !unread.isEmpty {
                    parts.append(L10n.t("\(unread.count) 未读", "\(unread.count) unread"))
                }
                if let todos = json["open_todos"] as? [Any], !todos.isEmpty {
                    parts.append(L10n.t("\(todos.count) 待办", "\(todos.count) todos"))
                }
                if !parts.isEmpty {
                    return parts.joined(separator: " · ")
                }
            }
            if let msgObj = json["message"] as? [String: Any],
               let msgSummary = msgObj["summary"] as? String, !msgSummary.isEmpty
            {
                if let toId = msgObj["to_task_id"] as? String, !toId.isEmpty {
                    return "→ \(toId) · \(msgSummary)"
                }
                return msgSummary
            }
            if toolName == "pitask_subtask_spawn", let taskObj = json["task"] as? [String: Any] {
                let tid = (taskObj["id"] as? String) ?? ""
                let title = (taskObj["title"] as? String) ?? ""
                let approved = (json["auto_start_approved"] as? Bool) ?? false
                let tag = approved ? L10n.t("已自动启动", "auto-started") : L10n.t("已创建", "created")
                return [tid, title, tag].filter { !$0.isEmpty }.joined(separator: " · ")
            }
            if let s = json["summary"] as? String, !s.isEmpty { return s }
            if let m = json["message"] as? String, !m.isEmpty { return m }
            if let t = json["title"] as? String, !t.isEmpty {
                if let id = json["id"] as? String { return "\(id) · \(t)" }
                return t
            }
            if let err = json["error"] as? String, !err.isEmpty { return err }
            return L10n.t("已完成（点击展开 JSON 详情）", "Completed (click to inspect JSON)")
        }

        return trimmed
            .components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
            .prefix(2)
            .joined(separator: " ")
    }
}

// MARK: - Minimal Single-Line Standard Tool Activity Row (ZERO inline code Diff)

public struct StandardToolActivityRow: View {
    public let toolName: String
    public let summary: String
    public let isError: Bool
    @State private var expanded = false

    public init(toolName: String, summary: String, isError: Bool = false) {
        self.toolName = toolName
        self.summary = summary
        self.isError = isError
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Button {
                if !summary.isEmpty {
                    withAnimation(.easeInOut(duration: 0.15)) {
                        expanded.toggle()
                    }
                }
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: isError ? "exclamationmark.triangle.fill" : "bolt.fill")
                        .font(.caption2)
                        .foregroundStyle(isError ? .red : .secondary)
                    Text(toolName)
                        .font(.caption.monospaced().weight(.medium))
                    if !summary.isEmpty {
                        Text(summary.replacingOccurrences(of: "\n", with: " "))
                            .font(.caption.monospaced())
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                    Spacer()
                    if !summary.isEmpty {
                        Image(systemName: expanded ? "chevron.up" : "chevron.down")
                            .font(.caption2)
                            .foregroundStyle(.tertiary)
                    }
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            if expanded && !summary.isEmpty {
                ScrollView(.horizontal, showsIndicators: true) {
                    Text(summary)
                        .font(.caption2.monospaced())
                        .foregroundStyle(.secondary)
                        .textSelection(.enabled)
                        .padding(8)
                }
                .frame(maxHeight: 160)
                .background(Color.primary.opacity(0.04))
                .clipShape(RoundedRectangle(cornerRadius: 6))
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background(PiTaskTheme.cardBackground)
        .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 7, style: .continuous).stroke(PiTaskTheme.subtleBorder, lineWidth: 1))
    }
}

// MARK: - Segmented Stream Relay Divider

public struct RelayDividerView: View {
    public let segmentIndex: Int
    public let handoffNote: String
    @State private var showNote = false

    public init(segmentIndex: Int, handoffNote: String) {
        self.segmentIndex = segmentIndex
        self.handoffNote = handoffNote
    }

    public var body: some View {
        VStack(spacing: 6) {
            HStack(spacing: 8) {
                Rectangle().fill(Color.accentColor.opacity(0.25)).frame(height: 1)
                Button {
                    if !handoffNote.isEmpty { showNote.toggle() }
                } label: {
                    Label(L10n.t("结构化接力 #\(segmentIndex) · 上下文已重置并锚定最新任务状态", "Structured Relay #\(segmentIndex)"), systemImage: "bolt.horizontal.circle.fill")
                        .font(.caption.weight(.medium))
                        .foregroundStyle(Color.accentColor)
                }
                .buttonStyle(.plain)
                Rectangle().fill(Color.accentColor.opacity(0.25)).frame(height: 1)
            }
            if showNote && !handoffNote.isEmpty {
                Text(handoffNote)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .padding(8)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Color.accentColor.opacity(0.06))
                    .clipShape(RoundedRectangle(cornerRadius: 6))
            }
        }
        .padding(.vertical, 8)
    }
}

// MARK: - Inline Extension UI Interactive Card

public struct InlineExtensionUICard: View {
    public let request: ExtensionUIRequest
    public let onRespond: (ExtensionUIResponse) -> Void

    @State private var textInput: String = ""
    @State private var selectedOption: String = ""

    public init(request: ExtensionUIRequest, onRespond: @escaping (ExtensionUIResponse) -> Void) {
        self.request = request
        self.onRespond = onRespond
        self._textInput = State(initialValue: request.prefill ?? "")
        self._selectedOption = State(initialValue: request.options?.first ?? "")
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Image(systemName: "hand.raised.fill")
                    .foregroundStyle(.orange)
                Text(request.title ?? L10n.t("需要确认 (\(request.method))", "Action Required (\(request.method))"))
                    .font(.headline)
                Spacer()
            }

            if let message = request.message, !message.isEmpty {
                Text(message)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }

            switch request.method {
            case "confirm":
                HStack {
                    Button(L10n.t("拒绝", "Reject"), role: .cancel) {
                        onRespond(ExtensionUIResponse(id: request.id, confirmed: false))
                    }
                    Spacer()
                    Button(L10n.t("同意并继续", "Approve & Continue")) {
                        onRespond(ExtensionUIResponse(id: request.id, confirmed: true))
                    }
                    .buttonStyle(.borderedProminent)
                }

            case "select":
                if let options = request.options, !options.isEmpty {
                    Picker(L10n.t("选择", "Choice"), selection: $selectedOption) {
                        ForEach(options, id: \.self) { opt in
                            Text(opt).tag(opt)
                        }
                    }
                    .pickerStyle(.radioGroup)
                }
                HStack {
                    Button(L10n.t("取消", "Cancel"), role: .cancel) {
                        onRespond(ExtensionUIResponse(id: request.id, cancelled: true))
                    }
                    Spacer()
                    Button(L10n.t("提交", "Submit")) {
                        onRespond(ExtensionUIResponse(id: request.id, value: selectedOption))
                    }
                    .buttonStyle(.borderedProminent)
                }

            default: // input / editor
                TextEditor(text: $textInput)
                    .font(.body.monospaced())
                    .frame(minHeight: 64, maxHeight: 140)
                    .overlay(RoundedRectangle(cornerRadius: 6).stroke(Color.primary.opacity(0.15)))
                HStack {
                    Button(L10n.t("取消", "Cancel"), role: .cancel) {
                        onRespond(ExtensionUIResponse(id: request.id, cancelled: true))
                    }
                    Spacer()
                    Button(L10n.t("提交", "Submit")) {
                        onRespond(ExtensionUIResponse(id: request.id, value: textInput))
                    }
                    .buttonStyle(.borderedProminent)
                }
            }
        }
        .padding(14)
        .background(Color.orange.opacity(0.08))
        .clipShape(RoundedRectangle(cornerRadius: 10))
        .overlay(
            RoundedRectangle(cornerRadius: 10)
                .stroke(Color.orange.opacity(0.35), lineWidth: 1)
        )
    }
}

// MARK: - Inline Zero-Leak Ephemeral Secret Request Card

public struct InlineSecretRequestCard: View {
    public let slot: EphemeralConfigSlot
    public let onSave: (_ values: [String: String], _ fileContent: String, _ ttlSeconds: Int) -> Void
    public let onCancel: () -> Void

    @State private var fieldValues: [String: String]
    @State private var fileText: String
    @State private var ttlHours: Int

    public init(
        slot: EphemeralConfigSlot,
        onSave: @escaping (_ values: [String: String], _ fileContent: String, _ ttlSeconds: Int) -> Void,
        onCancel: @escaping () -> Void
    ) {
        self.slot = slot
        self.onSave = onSave
        self.onCancel = onCancel
        var initial = slot.resolvedEnvMap
        for f in slot.fields where initial[f.key] == nil {
            initial[f.key] = f.defaultValue
        }
        self._fieldValues = State(initialValue: initial)
        self._fileText = State(initialValue: slot.fileContent)
        self._ttlHours = State(initialValue: max(1, slot.ttlSeconds / 3600))
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Image(systemName: "lock.shield.fill")
                    .foregroundStyle(.blue)
                VStack(alignment: .leading, spacing: 2) {
                    Text(slot.title)
                        .font(.headline)
                    Text(L10n.t("零泄露本机临时槽 (`\(slot.id)`) — 仅写本机 0600 文件，绝不进入模型上下文", "Zero-Leak Local Slot (`\(slot.id)`) — Saved directly to 0600 file; never sent to LLM"))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                if slot.kind == .env {
                    Button {
                        if let clip = NSPasteboard.general.string(forType: .string) {
                            let parsed = EphemeralConfigStore.parseDotEnv(clip)
                            for (k, v) in parsed {
                                fieldValues[k] = v
                            }
                        }
                    } label: {
                        Label(L10n.t("粘贴 .env", "Paste .env"), systemImage: "doc.on.clipboard")
                            .font(.caption)
                    }
                    .buttonStyle(.bordered)
                }
            }

            if slot.kind == .env {
                ForEach(slot.fields) { field in
                    VStack(alignment: .leading, spacing: 3) {
                        HStack(spacing: 4) {
                            Text(field.key)
                                .font(.caption.monospaced().weight(.semibold))
                            if !field.label.isEmpty {
                                Text("· \(field.label)")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                            if field.required {
                                Text("*").foregroundStyle(.red)
                            }
                        }
                        let binding = Binding<String>(
                            get: { fieldValues[field.key] ?? "" },
                            set: { fieldValues[field.key] = $0 }
                        )
                        if field.sensitive {
                            SecureField(L10n.t("输入敏感值…", "Enter secret value…"), text: binding)
                                .textFieldStyle(.roundedBorder)
                        } else {
                            TextField(L10n.t("输入值…", "Enter value…"), text: binding)
                                .textFieldStyle(.roundedBorder)
                        }
                    }
                }
            } else {
                TextEditor(text: $fileText)
                    .font(.caption.monospaced())
                    .frame(minHeight: 80, maxHeight: 160)
                    .overlay(RoundedRectangle(cornerRadius: 6).stroke(Color.primary.opacity(0.15)))
            }

            HStack {
                Picker(L10n.t("有效期", "TTL"), selection: $ttlHours) {
                    Text(L10n.t("1 小时", "1h")).tag(1)
                    Text(L10n.t("4 小时", "4h")).tag(4)
                    Text(L10n.t("24 小时", "24h")).tag(24)
                    Text(L10n.t("7 天", "7d")).tag(168)
                }
                .frame(width: 120)

                Spacer()

                Button(L10n.t("暂不填写", "Dismiss"), role: .cancel, action: onCancel)
                Button(L10n.t("保存并继续执行", "Save & Resume")) {
                    onSave(fieldValues, fileText, ttlHours * 3600)
                }
                .buttonStyle(.borderedProminent)
            }
        }
        .padding(14)
        .background(Color.blue.opacity(0.07))
        .clipShape(RoundedRectangle(cornerRadius: 10))
        .overlay(
            RoundedRectangle(cornerRadius: 10)
                .stroke(Color.blue.opacity(0.35), lineWidth: 1)
        )
    }
}
