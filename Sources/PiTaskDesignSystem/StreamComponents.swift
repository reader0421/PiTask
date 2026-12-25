import AppKit
import PiTaskCore
import SwiftUI

// MARK: - Stream Timestamp Formatter

public enum PiTaskTimeFormat {
    public static func shortTimestamp(_ iso: String) -> String {
        let trimmed = iso.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "" }
        guard let date = parseISO8601(trimmed) else {
            return String(trimmed.prefix(16))
        }
        let cal = Calendar.current
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = cal.isDateInToday(date) ? "HH:mm" : "MM-dd HH:mm"
        return formatter.string(from: date)
    }

    private static func parseISO8601(_ str: String) -> Date? {
        let f1 = ISO8601DateFormatter()
        f1.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let d = f1.date(from: str) { return d }
        let f2 = ISO8601DateFormatter()
        f2.formatOptions = [.withInternetDateTime]
        return f2.date(from: str)
    }
}

// MARK: - Stream Status Animated Indicator

public struct StreamStatusDot: View {
    public let status: TaskStreamStatus

    @State private var isSpinning = false
    @State private var isPulsing = false

    public init(status: TaskStreamStatus) {
        self.status = status
    }

    public var body: some View {
        Group {
            switch status {
            case .running, .relaying:
                ZStack {
                    Circle()
                        .stroke(dotColor.opacity(0.22), lineWidth: 2)
                    Circle()
                        .trim(from: 0.08, to: 0.82)
                        .stroke(
                            AngularGradient(
                                gradient: Gradient(colors: [
                                    dotColor.opacity(0.15),
                                    dotColor.opacity(0.85),
                                    dotColor,
                                ]),
                                center: .center
                            ),
                            style: StrokeStyle(lineWidth: 2, lineCap: .round)
                        )
                        .rotationEffect(.degrees(isSpinning ? 360 : 0))
                        .animation(
                            .linear(duration: status == .relaying ? 0.75 : 0.95)
                                .repeatForever(autoreverses: false),
                            value: isSpinning
                        )
                }
                .frame(width: 13, height: 13)
                .onAppear {
                    isSpinning = true
                }
                .onDisappear {
                    isSpinning = false
                }

            case .waitingInput:
                ZStack {
                    Circle()
                        .stroke(dotColor.opacity(isPulsing ? 0.0 : 0.7), lineWidth: 1.6)
                        .frame(width: 12, height: 12)
                        .scaleEffect(isPulsing ? 1.55 : 0.85)
                        .animation(
                            .easeOut(duration: 1.25).repeatForever(autoreverses: false),
                            value: isPulsing
                        )
                    Circle()
                        .fill(dotColor)
                        .frame(width: 7.5, height: 7.5)
                }
                .frame(width: 13, height: 13)
                .onAppear {
                    isPulsing = true
                }
                .onDisappear {
                    isPulsing = false
                }

            case .error, .idle, .stopped:
                Circle()
                    .fill(dotColor)
                    .frame(width: 7.5, height: 7.5)
            }
        }
        .accessibilityLabel(statusLabel)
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

    private var statusLabel: String {
        switch status {
        case .running: return L10n.t("运行中", "Running")
        case .waitingInput: return L10n.t("待确认", "Waiting for input")
        case .relaying: return L10n.t("结构化接力中", "Relaying")
        case .error: return L10n.t("异常", "Error")
        case .idle: return L10n.t("空闲", "Idle")
        case .stopped: return L10n.t("已停止", "Stopped")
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
        VStack(alignment: .leading, spacing: 4) {
            Button {
                withAnimation(.easeInOut(duration: 0.14)) {
                    expanded.toggle()
                }
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: "chevron.right")
                        .font(.system(size: 8.5, weight: .semibold))
                        .foregroundStyle(.tertiary)
                        .frame(width: 14, alignment: .center)
                        .rotationEffect(.degrees(expanded ? 90 : 0))
                    Text(L10n.t("思考过程", "Thinking"))
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(.tertiary)
                    Spacer(minLength: 0)
                }
                .padding(.vertical, 2)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            if expanded {
                Text(thinking)
                    .font(.system(size: 11.5))
                    .foregroundStyle(.secondary)
                    .lineSpacing(3)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.leading, 14)
                    .padding(.vertical, 2)
                    .overlay(alignment: .leading) {
                        Rectangle()
                            .fill(PiTaskTheme.subtleBorder)
                            .frame(width: 1.5)
                            .padding(.leading, 6)
                    }
            }
        }
    }
}

// MARK: - PiTask Structured State Capsule (`pitask_*` tools)

public struct PiTaskToolCapsuleView: View {
    public let toolName: String
    public let summary: String
    public let isError: Bool
    @State private var expanded = false
    @State private var showRawJSON = false

    private let openOutput: ((String?) -> Void)?
    private let openSubscription: ((String?) -> Void)?
    public init(
        toolName: String,
        summary: String,
        isError: Bool = false,
        openOutput: ((String?) -> Void)? = nil,
        openSubscription: ((String?) -> Void)? = nil
    ) {
        self.toolName = toolName
        self.summary = summary
        self.isError = isError
        self.openOutput = toolName == "pitask_log" && !isError ? openOutput : nil
        self.openSubscription = toolName == "pitask_subscribe" && !isError ? openSubscription : nil
    }

    private var unwrappedSummary: String {
        let trimmed = summary.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.hasPrefix("{"),
              trimmed.contains("\"content\""),
              let data = trimmed.data(using: .utf8),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let content = obj["content"] as? [[String: Any]]
        else { return summary }
        let texts = content.compactMap { entry -> String? in
            guard let t = entry["text"] as? String, !t.isEmpty else { return nil }
            return t
        }
        return texts.isEmpty ? summary : texts.joined(separator: "\n")
    }

    private var parsedJSON: [String: Any]? {
        let trimmed = unwrappedSummary.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.hasPrefix("{"),
              let data = trimmed.data(using: .utf8),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        else { return nil }
        return obj
    }

    public var body: some View {
        let oneLine = humanReadableSummary
        let canExpand = !summary.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && summary != "Running…"

        VStack(alignment: .leading, spacing: 5) {
            Button {
                if let openOutput {
                    let record = parsedJSON?["data"] as? [String: Any] ?? parsedJSON
                    openOutput(record?["id"] as? String ?? record?["log_id"] as? String)
                } else if let openSubscription {
                    let subObj = parsedJSON?["subscription"] as? [String: Any] ?? parsedJSON
                    openSubscription(subObj?["id"] as? String)
                } else if canExpand {
                    withAnimation(.easeInOut(duration: 0.14)) {
                        expanded.toggle()
                    }
                }
            } label: {
                HStack(spacing: 6) {
                    if let keyIcon = keyIconName {
                        Image(systemName: keyIcon)
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(accentColor)
                            .frame(width: 14, alignment: .center)
                    } else {
                        Circle()
                            .fill(accentColor.opacity(0.55))
                            .frame(width: 4.5, height: 4.5)
                            .frame(width: 14, alignment: .center)
                    }
                    Text(displayTitle)
                        .font(.system(size: 12, weight: isKeyEvent ? .semibold : .medium))
                        .foregroundStyle(titleColor)
                        .fixedSize()
                    if !oneLine.isEmpty {
                        Text(oneLine)
                            .font(.system(size: 11.5))
                            .foregroundStyle(isError ? PiTaskTheme.errorColor.opacity(0.85) : .secondary)
                            .lineLimit(1)
                            .truncationMode(.tail)
                    }
                    Spacer(minLength: 4)
                    if openOutput != nil || openSubscription != nil {
                        Image(systemName: "arrow.up.forward.square")
                            .font(.system(size: 10, weight: .medium))
                            .foregroundStyle(.tertiary)
                    } else if canExpand {
                        Image(systemName: expanded ? "chevron.up" : "chevron.down")
                            .font(.system(size: 9, weight: .semibold))
                            .foregroundStyle(.quaternary)
                    }
                }
                .padding(.vertical, 2)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            .contextMenu {
                if (openOutput != nil || openSubscription != nil) && canExpand {
                    Button(L10n.t("切换详情", "Toggle details")) { expanded.toggle() }
                }
            }
            if expanded && canExpand {
                VStack(alignment: .leading, spacing: 8) {
                    if !showRawJSON, let json = parsedJSON {
                        semanticCard(for: json)
                    } else {
                        ScrollView(.horizontal, showsIndicators: true) {
                            Text(unwrappedSummary)
                                .font(.system(size: 11, design: .monospaced))
                                .foregroundStyle(.secondary)
                                .textSelection(.enabled)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                        .frame(maxHeight: 240)
                    }

                    if parsedJSON != nil {
                        HStack {
                            Spacer()
                            Button {
                                withAnimation(.easeOut(duration: 0.12)) {
                                    showRawJSON.toggle()
                                }
                            } label: {
                                Text(showRawJSON ? L10n.t("返回语义视图", "Semantic View") : L10n.t("原始 JSON", "Raw JSON"))
                                    .font(.system(size: 10, weight: .medium))
                                    .foregroundStyle(.tertiary)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
                .padding(.leading, 14)
                .padding(.vertical, 4)
                .overlay(alignment: .leading) {
                    Rectangle()
                        .fill(accentColor.opacity(0.32))
                        .frame(width: 1.5)
                        .padding(.leading, 6)
                }
            }
        }
    }

    // MARK: - Semantic Expanded Cards

    @ViewBuilder
    private func semanticCard(for json: [String: Any]) -> some View {
        switch toolName {
        case "pitask_brief":
            briefSemanticCard(json)
        case "pitask_inbox", "pitask_inbox_send", "pitask_inbox_ack":
            inboxSemanticCard(json)
        case "pitask_checkpoint":
            checkpointSemanticCard(json)
        case "pitask_milestone":
            milestoneSemanticCard(json)
        case "pitask_subtask_spawn":
            subtaskSemanticCard(json)
        default:
            genericSemanticCard(json)
        }
    }

    @ViewBuilder
    private func briefSemanticCard(_ json: [String: Any]) -> some View {
        let task = json["task"] as? [String: Any]
        let taskId = task?["id"] as? String ?? ""
        let title = task?["title"] as? String ?? ""
        let status = task?["status"] as? String ?? ""
        let segIdx = json["active_segment_index"] as? Int ?? 1
        let project = json["project"] as? [String: Any]
        let projectName = project?["name"] as? String ?? ""
        let repos = (project?["repositories"] as? [[String: Any]]) ?? []
        let milestones = (json["milestones"] as? [Any]) ?? []
        let unreadInbox = (json["unread_inbox"] as? [Any]) ?? []
        let openTodos = (json["open_todos"] as? [Any]) ?? []
        let activeLists = (json["active_lists"] as? [Any]) ?? []
        let taskDir = json["task_dir"] as? String ?? ""

        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 6) {
                if !taskId.isEmpty {
                    PiTaskStatusBadge(taskId, tone: .tinted(PiTaskModuleAccent.task.color))
                }
                if !title.isEmpty {
                    Text(title)
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(.primary)
                }
                Spacer()
                if !status.isEmpty {
                    PiTaskStatusBadge(status, tone: status == "active" ? .ok : .neutral, showDot: true)
                }
                if !projectName.isEmpty {
                    PiTaskStatusBadge(projectName, tone: .info)
                }
                PiTaskStatusBadge(L10n.t("第 \(segIdx) 段", "Seg #\(segIdx)"), tone: .neutral)
            }

            HStack(spacing: 8) {
                metricChip(L10n.t("里程碑", "Milestones"), "\(milestones.count)")
                metricChip(L10n.t("未读回执", "Unread Inbox"), "\(unreadInbox.count)", highlight: unreadInbox.isEmpty ? nil : PiTaskTheme.warnColor)
                metricChip(L10n.t("未完成待办", "Open Todos"), "\(openTodos.count)")
                metricChip(L10n.t("活跃清单", "Lists"), "\(activeLists.count)")
            }

            if !repos.isEmpty {
                VStack(alignment: .leading, spacing: 4) {
                    Text(L10n.t("关联代码库", "Repositories"))
                        .font(.system(size: 10.5, weight: .semibold))
                        .foregroundStyle(.secondary)
                    ForEach(Array(repos.enumerated()), id: \.offset) { _, repo in
                        HStack(spacing: 6) {
                            Image(systemName: "chevron.left.forwardslash.chevron.right")
                                .font(.system(size: 10))
                                .foregroundStyle(PiTaskModuleAccent.code.color)
                            Text((repo["name"] as? String) ?? "")
                                .font(.system(size: 11.5, weight: .medium))
                            Text((repo["path"] as? String) ?? "")
                                .font(.system(size: 10.5, design: .monospaced))
                                .foregroundStyle(.tertiary)
                                .lineLimit(1)
                                .truncationMode(.middle)
                        }
                    }
                }
            }

            if !taskDir.isEmpty {
                HStack(spacing: 6) {
                    Image(systemName: "folder")
                        .font(.system(size: 10))
                        .foregroundStyle(.tertiary)
                    Text(taskDir)
                        .font(.system(size: 10.5, design: .monospaced))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .textSelection(.enabled)
                }
            }
        }
    }

    @ViewBuilder
    private func inboxSemanticCard(_ json: [String: Any]) -> some View {
        if let batchMessages = json["messages"] as? [[String: Any]] {
            let ackedCount = (json["acked_count"] as? Int) ?? batchMessages.count
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 6) {
                    PiTaskStatusBadge(
                        L10n.t("批量已读 \(ackedCount) 条", "Batch Acked \(ackedCount)"),
                        tone: ackedCount > 0 ? .ok : .neutral,
                        showDot: ackedCount > 0
                    )
                    if let ids = json["acked_ids"] as? [Int], !ids.isEmpty {
                        let idText = ids.count <= 6
                            ? ids.map { "#\($0)" }.joined(separator: ", ")
                            : "#\(ids.first!) … #\(ids.last!)"
                        Text(idText)
                            .font(.system(size: 11, design: .monospaced))
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                }

                if batchMessages.isEmpty {
                    Text(L10n.t("当前没有需要确认的未读通知", "No unread inbox messages to acknowledge"))
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                } else {
                    VStack(alignment: .leading, spacing: 5) {
                        ForEach(Array(batchMessages.enumerated()), id: \.offset) { _, item in
                            let mid = item["id"] as? Int
                            let kind = (item["kind"] as? String) ?? "report"
                            let level = (item["level"] as? String) ?? "ok"
                            let fromId = (item["from_task_id"] as? String) ?? ""
                            let itemSummary = (item["summary"] as? String) ?? ""
                            HStack(alignment: .top, spacing: 6) {
                                if let mid {
                                    Text("#\(mid)")
                                        .font(.system(size: 10.5, weight: .semibold, design: .monospaced))
                                        .foregroundStyle(.secondary)
                                        .frame(minWidth: 34, alignment: .leading)
                                }
                                PiTaskStatusBadge(
                                    kind,
                                    tone: level == "error" ? .error : (level == "warn" ? .warn : .neutral)
                                )
                                VStack(alignment: .leading, spacing: 2) {
                                    if !fromId.isEmpty {
                                        Text(fromId)
                                            .font(.system(size: 10, design: .monospaced))
                                            .foregroundStyle(.tertiary)
                                    }
                                    Text(itemSummary)
                                        .font(.system(size: 12))
                                        .foregroundStyle(.primary)
                                        .textSelection(.enabled)
                                }
                                Spacer(minLength: 0)
                            }
                            .padding(.vertical, 3)
                        }
                    }
                }
            }
        } else {
            let msg = (json["message"] as? [String: Any]) ?? json
            let fromId = (msg["from_task_id"] as? String) ?? ""
            let toId = (msg["to_task_id"] as? String) ?? ""
            let kind = (msg["kind"] as? String) ?? "report"
            let level = (msg["level"] as? String) ?? "ok"
            let state = (msg["state"] as? String) ?? ""
            let msgSummary = (msg["summary"] as? String) ?? ""
            let deduplicated = (json["deduplicated"] as? Bool) ?? false

            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 6) {
                    if !fromId.isEmpty || !toId.isEmpty {
                        HStack(spacing: 4) {
                            Text(fromId.isEmpty ? "—" : fromId)
                                .font(.system(size: 11, weight: .medium, design: .monospaced))
                                .foregroundStyle(.secondary)
                            Image(systemName: "arrow.right")
                                .font(.system(size: 9.5, weight: .semibold))
                                .foregroundStyle(PiTaskTheme.accent)
                            Text(toId.isEmpty ? "—" : toId)
                                .font(.system(size: 11, weight: .semibold, design: .monospaced))
                                .foregroundStyle(.primary)
                        }
                        .padding(.horizontal, 7)
                        .padding(.vertical, 3)
                        .background(PiTaskTheme.inputBackground, in: Capsule())
                    }

                    PiTaskStatusBadge(kind, tone: .neutral)
                    PiTaskStatusBadge(level.uppercased(), tone: level == "error" ? .error : (level == "warn" ? .warn : .ok), showDot: true)
                    if !state.isEmpty {
                        PiTaskStatusBadge(state == "unread" ? L10n.t("未读", "Unread") : L10n.t("已读", "Acked"), tone: state == "unread" ? .warn : .neutral)
                    }
                    if deduplicated {
                        PiTaskStatusBadge(L10n.t("去重合并", "Deduplicated"), tone: .info)
                    }
                    Spacer()
                }

                if !msgSummary.isEmpty {
                    Text(msgSummary)
                        .font(.system(size: 12.5))
                        .foregroundStyle(.primary)
                        .lineSpacing(3.5)
                        .textSelection(.enabled)
                }
            }
        }
    }

    @ViewBuilder
    private func checkpointSemanticCard(_ json: [String: Any]) -> some View {
        let id = json["id"] as? Int
        let level = (json["level"] as? String) ?? "ok"
        let text = (json["summary"] as? String) ?? ""
        let pct = json["pct"] as? Int
        let actor = (json["actor"] as? String) ?? ""

        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                PiTaskStatusBadge(level.uppercased(), tone: level == "error" ? .error : (level == "warn" ? .warn : .ok), showDot: true)
                if let id {
                    Text("#\(id)")
                        .font(.system(size: 11, weight: .semibold, design: .monospaced))
                        .foregroundStyle(.secondary)
                }
                if !actor.isEmpty {
                    Text(actor)
                        .font(.system(size: 10.5, design: .monospaced))
                        .foregroundStyle(.tertiary)
                }
                Spacer()
                if let pct {
                    PiTaskStatusBadge("\(pct)%", tone: .info)
                }
            }

            if !text.isEmpty {
                Text(text)
                    .font(.system(size: 12.5))
                    .foregroundStyle(.primary)
                    .lineSpacing(3.5)
                    .textSelection(.enabled)
            }

            if let pct {
                PiTaskProgressBar(value: Double(pct), tint: PiTaskTheme.okColor, height: 5)
            }
        }
    }

    @ViewBuilder
    private func milestoneSemanticCard(_ json: [String: Any]) -> some View {
        if let batch = json["milestones"] as? [[String: Any]], !batch.isEmpty {
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 6) {
                    PiTaskStatusBadge(L10n.t("批量 \(batch.count) 项", "Batch \(batch.count)"), tone: .tinted(PiTaskModuleAccent.task.color))
                    Text(L10n.t("已创建里程碑 DAG", "Created Milestone DAG"))
                        .font(.system(size: 12.5, weight: .semibold))
                        .foregroundStyle(.primary)
                    Spacer()
                }
                ForEach(Array(batch.enumerated()), id: \.offset) { _, item in
                    let mid = (item["id"] as? String) ?? ""
                    let title = (item["title"] as? String) ?? ""
                    let status = (item["status"] as? String) ?? "pending"
                    let deps = (item["depends_on"] as? [String]) ?? []
                    let tone: PiTaskBadgeTone = status == "done" ? .ok : (status == "blocked" ? .error : (status == "active" ? .info : .neutral))
                    HStack(spacing: 6) {
                        if !mid.isEmpty {
                            Text(mid)
                                .font(.system(size: 10.5, weight: .bold, design: .monospaced))
                                .foregroundStyle(.secondary)
                        }
                        Text(title)
                            .font(.system(size: 12))
                            .foregroundStyle(.primary)
                            .lineLimit(1)
                        if !deps.isEmpty {
                            Text("← \(deps.joined(separator: ", "))")
                                .font(.system(size: 10, design: .monospaced))
                                .foregroundStyle(.tertiary)
                                .lineLimit(1)
                        }
                        Spacer(minLength: 4)
                        PiTaskStatusBadge(milestoneStatusLabel(status), tone: tone, showDot: true)
                    }
                    .padding(.vertical, 2)
                }
            }
        } else {
            let mid = (json["id"] as? String) ?? ""
            let title = (json["title"] as? String) ?? ""
            let status = (json["status"] as? String) ?? ""
            let note = (json["note"] as? String) ?? ""
            let blockedBy = (json["blocked_by"] as? [String]) ?? []
            let inlineCP = json["checkpoint"] as? [String: Any]

            VStack(alignment: .leading, spacing: 7) {
                HStack(spacing: 6) {
                    if !mid.isEmpty {
                        PiTaskStatusBadge(mid, tone: .tinted(PiTaskModuleAccent.task.color))
                    }
                    if !title.isEmpty {
                        Text(title)
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(.primary)
                    }
                    Spacer()
                    if !status.isEmpty {
                        let tone: PiTaskBadgeTone = status == "done" ? .ok : (status == "blocked" ? .error : (status == "active" ? .info : .neutral))
                        PiTaskStatusBadge(milestoneStatusLabel(status), tone: tone, showDot: true)
                    }
                }

                if !note.isEmpty {
                    Text(note)
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                        .lineSpacing(3)
                        .textSelection(.enabled)
                }

                if !blockedBy.isEmpty {
                    Text(L10n.t("等待前置：\(blockedBy.joined(separator: ", "))", "Blocked by: \(blockedBy.joined(separator: ", "))"))
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(PiTaskTheme.warnColor)
                }

                if let inlineCP, let cpSummary = inlineCP["summary"] as? String, !cpSummary.isEmpty {
                    HStack(spacing: 5) {
                        Image(systemName: "waveform.path.ecg")
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(PiTaskTheme.okColor)
                        if let cpId = inlineCP["id"] as? Int {
                            Text("#\(cpId)")
                                .font(.system(size: 10.5, weight: .semibold, design: .monospaced))
                                .foregroundStyle(.secondary)
                        }
                        Text(cpSummary)
                            .font(.system(size: 11.5))
                            .foregroundStyle(.secondary)
                            .lineLimit(2)
                    }
                    .padding(.horizontal, 8)
                    .padding(.vertical, 5)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(PiTaskTheme.inputBackground, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                }
            }
        }
    }

    @ViewBuilder
    private func subtaskSemanticCard(_ json: [String: Any]) -> some View {
        let task = json["task"] as? [String: Any]
        let tid = (task?["id"] as? String) ?? ""
        let title = (task?["title"] as? String) ?? ""
        let status = (task?["status"] as? String) ?? ""
        let approved = (json["auto_start_approved"] as? Bool) ?? false
        let prompt = (json["initial_prompt"] as? String) ?? ""

        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                if !tid.isEmpty {
                    PiTaskStatusBadge(tid, tone: .tinted(PiTaskModuleAccent.task.color))
                }
                if !title.isEmpty {
                    Text(title)
                        .font(.system(size: 13, weight: .semibold))
                }
                Spacer()
                PiTaskStatusBadge(
                    approved ? L10n.t("已自动启动", "Auto-Started") : L10n.t("待手动启动", "Pending Start"),
                    tone: approved ? .ok : .neutral,
                    showDot: true
                )
                if !status.isEmpty {
                    PiTaskStatusBadge(status, tone: .neutral)
                }
            }

            if !prompt.isEmpty {
                Text(prompt)
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                    .lineSpacing(3)
                    .textSelection(.enabled)
            }
        }
    }

    @ViewBuilder
    private func genericSemanticCard(_ json: [String: Any]) -> some View {
        let entries = json.keys.sorted().compactMap { key -> (String, String)? in
            guard let val = json[key] else { return nil }
            let rendered = formatAnyValue(val)
            guard !rendered.isEmpty else { return nil }
            return (key, rendered)
        }

        VStack(alignment: .leading, spacing: 5) {
            ForEach(entries, id: \.0) { key, value in
                HStack(alignment: .top, spacing: 8) {
                    Text(key)
                        .font(.system(size: 11, weight: .medium, design: .monospaced))
                        .foregroundStyle(.secondary)
                        .frame(width: 110, alignment: .leading)
                    Text(value)
                        .font(.system(size: 12))
                        .foregroundStyle(.primary)
                        .textSelection(.enabled)
                    Spacer(minLength: 0)
                }
            }
        }
    }

    private func metricChip(_ label: String, _ value: String, highlight: Color? = nil) -> some View {
        VStack(spacing: 2) {
            Text(value)
                .font(.system(size: 12.5, weight: .bold, design: .monospaced))
                .foregroundStyle(highlight ?? .primary)
            Text(label)
                .font(.system(size: 10))
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 6)
        .background(PiTaskTheme.inputBackground, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
    }

    private func milestoneStatusLabel(_ raw: String) -> String {
        switch raw {
        case "done": return L10n.t("已完成", "Done")
        case "active": return L10n.t("进行中", "Active")
        case "blocked": return L10n.t("受阻", "Blocked")
        default: return L10n.t("待开始", "Pending")
        }
    }

    private func formatAnyValue(_ value: Any) -> String {
        if let s = value as? String { return s }
        if let b = value as? Bool { return b ? "true" : "false" }
        if let n = value as? NSNumber { return n.stringValue }
        if let arr = value as? [Any] { return L10n.t("\(arr.count) 项", "\(arr.count) items") }
        if let dict = value as? [String: Any] {
            if let s = dict["summary"] as? String { return s }
            if let t = dict["title"] as? String { return t }
            if let name = dict["name"] as? String { return name }
            return L10n.t("\(dict.count) 个字段", "\(dict.count) fields")
        }
        return ""
    }

    private var isKeyEvent: Bool {
        isError || keyIconName != nil
    }

    private var isKeyInboxMutation: Bool {
        if toolName == "pitask_inbox_send" || toolName == "pitask_inbox_ack" { return true }
        guard toolName == "pitask_inbox", let json = parsedJSON else { return false }
        return json["acked_count"] != nil || json["messages"] != nil || json["message"] != nil || json["to_task_id"] != nil
    }

    /// Key timeline events share the same iconography as the left anchor rail;
    /// secondary queries stay quiet without visual icon clutter.
    private var keyIconName: String? {
        if isError { return "exclamationmark.triangle.fill" }
        if isKeyInboxMutation { return "tray.full.fill" }
        switch toolName {
        case "pitask_milestone": return "flag.fill"
        case "pitask_checkpoint": return "waveform.path.ecg"
        case "pitask_subtask_spawn": return "arrow.triangle.branch"
        case "pitask_handoff": return "bolt.horizontal.circle.fill"
        case "pitask_log": return "terminal.fill"
        case "pitask_subscribe": return "antenna.radiowaves.left.and.right"
        case "pitask_secret_request", "pitask_secret_exec": return "key.fill"
        default: return nil
        }
    }

    private var accentColor: Color {
        if isError { return PiTaskTheme.errorColor }
        if isKeyInboxMutation { return PiTaskTheme.warnColor }
        switch toolName {
        case "pitask_milestone": return PiTaskTheme.accent
        case "pitask_checkpoint": return PiTaskTheme.okColor
        case "pitask_subtask_spawn": return PiTaskTheme.warnColor
        case "pitask_handoff": return PiTaskModuleAccent.task.color
        case "pitask_log", "pitask_subscribe", "pitask_secret_request", "pitask_secret_exec": return PiTaskTheme.accent
        default: return .secondary
        }
    }

    private var titleColor: Color {
        if isError { return PiTaskTheme.errorColor }
        if isKeyInboxMutation { return accentColor }
        switch toolName {
        case "pitask_milestone", "pitask_checkpoint",
             "pitask_subtask_spawn", "pitask_handoff", "pitask_log", "pitask_subscribe", "pitask_secret_request", "pitask_secret_exec":
            return accentColor
        default:
            return .secondary
        }
    }

    private var displayTitle: String {
        switch toolName {
        case "pitask_project": return L10n.t("项目发现", "Project Discovery")
        case "pitask_brief": return L10n.t("任务简报", "Task Brief")
        case "pitask_milestone": return L10n.t("里程碑", "Milestone")
        case "pitask_checkpoint": return L10n.t("检查点", "Checkpoint")
        case "pitask_inbox":
            if let json = parsedJSON {
                if json["acked_count"] != nil || json["messages"] != nil {
                    return L10n.t("已读收件箱", "Ack Inbox")
                }
                if json["message"] != nil || json["to_task_id"] != nil {
                    return L10n.t("投递收件箱", "Send Inbox")
                }
            }
            return L10n.t("查看收件箱", "List Inbox")
        case "pitask_inbox_list": return L10n.t("查看收件箱", "List Inbox")
        case "pitask_inbox_send": return L10n.t("投递收件箱", "Send Inbox")
        case "pitask_inbox_ack": return L10n.t("已读收件箱", "Ack Inbox")
        case "pitask_subtask_spawn": return L10n.t("派发子任务", "Spawn Subtask")
        case "pitask_todo": return L10n.t("待办事项", "Todo")
        case "pitask_list": return L10n.t("结构化清单", "Structured List")
        case "pitask_handoff": return L10n.t("结构化交接", "Structured Handoff")
        case "pitask_log": return L10n.t("实时输出", "Live Output")
        case "pitask_subscribe": return L10n.t("订阅通道", "Subscription")
        case "pitask_history":
            if let json = parsedJSON, json["entries"] != nil, json["hits"] == nil {
                return L10n.t("展开历史片段", "History Read")
            }
            return L10n.t("检索历史对话", "History Search")
        case "pitask_history_search": return L10n.t("检索历史对话", "History Search")
        case "pitask_history_read": return L10n.t("展开历史片段", "History Read")
        case "pitask_job": return L10n.t("定时任务", "Scheduled Job")
        case "pitask_job_list": return L10n.t("定时任务列表", "Scheduled Jobs")
        case "pitask_job_create": return L10n.t("创建定时任务", "Create Job")
        case "pitask_job_manage": return L10n.t("管理定时任务", "Manage Job")
        case "pitask_secret_list": return L10n.t("凭据槽列表", "Secret Slots")
        case "pitask_secret_request": return L10n.t("申请临时凭据", "Request Secret")
        case "pitask_secret_exec": return L10n.t("注入执行", "Secret Exec")
        default:
            return toolName.replacingOccurrences(of: "pitask_", with: "").replacingOccurrences(of: "_", with: " ").capitalized
        }
    }

    private var humanReadableSummary: String {
        let trimmed = unwrappedSummary.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty { return "" }
        if trimmed == "Running…" { return L10n.t("执行中…", "Running…") }

        if trimmed.hasPrefix("["),
           let data = trimmed.data(using: .utf8),
           let array = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]]
        {
            if array.isEmpty {
                return L10n.t("共 0 条记录", "0 items")
            }
            if toolName == "pitask_inbox_list" || toolName == "pitask_inbox" {
                let firstSummary = (array.first?["summary"] as? String) ?? ""
                return firstSummary.isEmpty
                    ? L10n.t("共 \(array.count) 条收件箱消息", "\(array.count) inbox messages")
                    : L10n.t("共 \(array.count) 条收件箱消息 · \(firstSummary)", "\(array.count) inbox messages · \(firstSummary)")
            }
            if toolName == "pitask_log" {
                let firstTitle = (array.first?["title"] as? String) ?? ""
                return firstTitle.isEmpty
                    ? L10n.t("共 \(array.count) 个输出端口", "\(array.count) output streams")
                    : L10n.t("共 \(array.count) 个输出端口 · \(firstTitle)", "\(array.count) output streams · \(firstTitle)")
            }
            if toolName == "pitask_todo" {
                let firstTitle = (array.first?["title"] as? String) ?? ""
                return firstTitle.isEmpty
                    ? L10n.t("共 \(array.count) 条待办", "\(array.count) todos")
                    : L10n.t("共 \(array.count) 条待办 · \(firstTitle)", "\(array.count) todos · \(firstTitle)")
            }
            if toolName == "pitask_job_list" || (toolName == "pitask_job" && array.first?["shell_command"] != nil) {
                let firstTitle = (array.first?["title"] as? String) ?? (array.first?["id"] as? String) ?? ""
                return firstTitle.isEmpty
                    ? L10n.t("共 \(array.count) 个定时任务", "\(array.count) jobs")
                    : L10n.t("共 \(array.count) 个定时任务 · \(firstTitle)", "\(array.count) jobs · \(firstTitle)")
            }
            if toolName == "pitask_job_manage" || toolName == "pitask_job" {
                let firstStatus = (array.first?["status"] as? String) ?? ""
                let firstSummary = (array.first?["summary"] as? String) ?? ""
                let detail = [firstStatus, firstSummary].filter { !$0.isEmpty }.joined(separator: " · ")
                return detail.isEmpty
                    ? L10n.t("共 \(array.count) 条执行记录", "\(array.count) runs")
                    : L10n.t("共 \(array.count) 条执行记录 · \(detail)", "\(array.count) runs · \(detail)")
            }
            return L10n.t("共 \(array.count) 条记录", "\(array.count) items")
        }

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
            if toolName == "pitask_history_search" || (toolName == "pitask_history" && json["hits"] != nil) {
                let total = (json["total_hits"] as? Int) ?? 0
                let hits = (json["hits"] as? [[String: Any]]) ?? []
                if let firstSnippet = hits.first?["snippet"] as? String, !firstSnippet.isEmpty {
                    return L10n.t("命中 \(total) 条 · \(firstSnippet)", "\(total) hit(s) · \(firstSnippet)")
                }
                return L10n.t("命中 \(total) 条", "\(total) hit(s)")
            }
            if toolName == "pitask_history_read" || (toolName == "pitask_history" && json["entries"] != nil) {
                let seg = (json["segment"] as? Int) ?? 1
                let entries = (json["entries"] as? [Any]) ?? []
                return L10n.t("分段 #\(seg) · \(entries.count) 条上下文", "Seg #\(seg) · \(entries.count) entries")
            }
            if toolName == "pitask_handoff" {
                let note = (json["handoff_note"] as? String) ?? ""
                return note.isEmpty ? L10n.t("已提交结构化交接", "Structured handoff saved") : note
            }
            if toolName == "pitask_log" {
                let title = (json["title"] as? String) ?? (json["id"] as? String) ?? ""
                let status = (json["status"] as? String) ?? ""
                if let lineCount = json["line_count"] as? Int {
                    return [title, L10n.t("尾部 \(lineCount) 行", "tail \(lineCount) lines")].filter { !$0.isEmpty }.joined(separator: " · ")
                }
                return [title, status].filter { !$0.isEmpty }.joined(separator: " · ")
            }
            if (toolName == "pitask_inbox_ack" || toolName == "pitask_inbox"), let ackedCount = json["acked_count"] as? Int {
                if ackedCount == 0 {
                    return L10n.t("无未读通知需确认", "No unread notifications to ack")
                }
                let messages = (json["messages"] as? [[String: Any]]) ?? []
                let firstSummary = (messages.first?["summary"] as? String) ?? ""
                if !firstSummary.isEmpty {
                    return L10n.t("批量处理 \(ackedCount) 条未读 · \(firstSummary)", "Batch acked \(ackedCount) unread · \(firstSummary)")
                }
                return L10n.t("批量处理 \(ackedCount) 条未读", "Batch acked \(ackedCount) unread")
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
            if toolName == "pitask_secret_exec", let exitCode = json["exit_code"] as? Int {
                let stdoutLine = ((json["stdout"] as? String) ?? "")
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                    .components(separatedBy: .newlines).first ?? ""
                let stderrLine = ((json["stderr"] as? String) ?? "")
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                    .components(separatedBy: .newlines).first ?? ""
                let snippet = !stdoutLine.isEmpty ? stdoutLine : stderrLine
                let redacted = (json["redacted_count"] as? Int) ?? 0
                let redactTag = redacted > 0 ? L10n.t(" · 已脱敏 \(redacted) 处", " · redacted \(redacted)") : ""
                return snippet.isEmpty
                    ? "exit=\(exitCode)\(redactTag)"
                    : "exit=\(exitCode) · \(snippet)\(redactTag)"
            }
            if let itemKey = json["item_key"] as? String, !itemKey.isEmpty {
                let dataObj = json["data"] as? [String: Any]
                let label = (dataObj?["title"] as? String)
                    ?? (dataObj?["feature"] as? String)
                    ?? (dataObj?["name"] as? String)
                    ?? (dataObj?["summary"] as? String)
                    ?? ""
                let status = (dataObj?["status"] as? String) ?? ""
                return [itemKey, label, status].filter { !$0.isEmpty }.joined(separator: " · ")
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

    private var singleLineTitle: String {
        toolName
            .components(separatedBy: .whitespacesAndNewlines)
            .filter { !$0.isEmpty }
            .joined(separator: " ")
    }

    private var inlinePreview: String {
        let trimmed = summary.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "" }
        if (trimmed == "Done" || trimmed == "Completed") && singleLineTitle.count > 12 {
            return ""
        }
        return trimmed.replacingOccurrences(of: "\n", with: " ")
    }

    private var expandedText: String {
        let isLongTitle = toolName.contains("\n") || singleLineTitle.count > 68
        let trimmedSummary = summary.trimmingCharacters(in: .whitespacesAndNewlines)
        let hasSubstantiveSummary = !trimmedSummary.isEmpty
            && !(trimmedSummary == "Done" && !isLongTitle)
            && !(trimmedSummary == "Completed" && !isLongTitle)
        if isLongTitle && hasSubstantiveSummary {
            return "\(toolName)\n\n---\n\(trimmedSummary)"
        }
        if isLongTitle {
            return toolName
        }
        return hasSubstantiveSummary ? trimmedSummary : ""
    }

    public var body: some View {
        let expandPayload = expandedText
        let preview = inlinePreview
        VStack(alignment: .leading, spacing: 3) {
            Button {
                if !expandPayload.isEmpty {
                    withAnimation(.easeInOut(duration: 0.14)) {
                        expanded.toggle()
                    }
                }
            } label: {
                HStack(spacing: 6) {
                    if isError {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .font(.system(size: 10))
                            .foregroundStyle(PiTaskTheme.errorColor)
                            .frame(width: 14, alignment: .center)
                    } else {
                        Circle()
                            .fill(Color.secondary.opacity(0.35))
                            .frame(width: 4, height: 4)
                            .frame(width: 14, alignment: .center)
                    }
                    Text(singleLineTitle)
                        .font(.system(size: 11, weight: .medium, design: .monospaced))
                        .foregroundStyle(isError ? PiTaskTheme.errorColor : .secondary)
                        .lineLimit(1)
                        .truncationMode(.tail)
                    if !preview.isEmpty {
                        Text(preview)
                            .font(.system(size: 11, design: .monospaced))
                            .foregroundStyle(.tertiary)
                            .lineLimit(1)
                            .truncationMode(.tail)
                    }
                    Spacer(minLength: 4)
                    if !expandPayload.isEmpty {
                        Image(systemName: expanded ? "chevron.up" : "chevron.down")
                            .font(.system(size: 8.5, weight: .semibold))
                            .foregroundStyle(.quaternary)
                    }
                }
                .padding(.vertical, 1.5)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            if expanded && !expandPayload.isEmpty {
                ScrollView([.vertical, .horizontal], showsIndicators: true) {
                    Text(expandPayload)
                        .font(.system(size: 10.5, design: .monospaced))
                        .foregroundStyle(.secondary)
                        .textSelection(.enabled)
                        .padding(6)
                }
                .frame(maxHeight: 180)
                .background(Color.primary.opacity(0.03))
                .clipShape(RoundedRectangle(cornerRadius: 5))
                .padding(.leading, 14)
            }
        }
    }
}

// MARK: - Segmented Stream Relay Divider

public struct RelayDividerView: View {
    public let segmentIndex: Int
    public let relayReason: String
    public let handoffNote: String
    public let handoff: StructuredHandoff?
    public let handoffSource: String
    public let injectedContextPreview: String

    @State private var showDetails = false
    @State private var showInjectedContext = false

    public init(
        segmentIndex: Int,
        relayReason: String = "",
        handoffNote: String,
        handoff: StructuredHandoff? = nil,
        handoffSource: String = "",
        injectedContextPreview: String = ""
    ) {
        self.segmentIndex = segmentIndex
        self.relayReason = relayReason
        self.handoffNote = handoffNote
        self.handoff = handoff
        self.handoffSource = handoffSource
        self.injectedContextPreview = injectedContextPreview
    }

    private var runtimeSwitchBadge: String? {
        guard relayReason.hasPrefix("switch_runtime:") else { return nil }
        let spec = String(relayReason.dropFirst("switch_runtime:".count))
        let parts = spec.components(separatedBy: "->")
        guard parts.count == 2 else { return nil }
        let fromName = AgentRuntimeKind(rawValue: parts[0])?.shortName ?? parts[0]
        let toName = AgentRuntimeKind(rawValue: parts[1])?.shortName ?? parts[1]
        return "\(fromName) → \(toName)"
    }

    private var hasDetails: Bool {
        handoff != nil || !handoffNote.isEmpty || !injectedContextPreview.isEmpty
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Rectangle().fill(Color.accentColor.opacity(0.28)).frame(height: 1)
                Button {
                    if hasDetails {
                        withAnimation(.easeOut(duration: 0.14)) {
                            showDetails.toggle()
                        }
                    }
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: "bolt.horizontal.circle.fill")
                            .font(.system(size: 11.5, weight: .semibold))
                            .foregroundStyle(Color.accentColor)
                        Text(
                            L10n.t(
                                "结构化接力 #\(segmentIndex) · 以上内容模型已不可见（可通过历史检索找回）",
                                "Structured Relay #\(segmentIndex) · Content above is hidden from model (searchable via history)"
                            )
                        )
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(Color.accentColor)
                        .lineLimit(1)

                        if let switchBadge = runtimeSwitchBadge {
                            PiTaskStatusBadge(switchBadge, tone: .info)
                        }
                        if handoffSource == "fallback" {
                            PiTaskStatusBadge(L10n.t("降级摘要", "Fallback"), tone: .warn)
                        } else if handoffSource == "deterministic_brief" {
                            PiTaskStatusBadge(L10n.t("简报兜底", "Brief Fallback"), tone: .warn)
                        }
                        if hasDetails {
                            Image(systemName: showDetails ? "chevron.up" : "chevron.down")
                                .font(.system(size: 9, weight: .semibold))
                                .foregroundStyle(Color.accentColor.opacity(0.75))
                        }
                    }
                }
                .buttonStyle(.plain)
                Rectangle().fill(Color.accentColor.opacity(0.28)).frame(height: 1)
            }

            if showDetails && hasDetails {
                VStack(alignment: .leading, spacing: 8) {
                    if let handoff {
                        VStack(alignment: .leading, spacing: 5) {
                            handoffFieldRow(L10n.t("当前进展", "Current State"), value: handoff.currentState)
                            handoffFieldRow(L10n.t("下一步", "Next Action"), value: handoff.nextAction)
                            if !handoff.blockers.isEmpty {
                                handoffFieldRow(L10n.t("阻塞项", "Blockers"), value: handoff.blockers.joined(separator: "；"))
                            }
                            if !handoff.openQuestions.isEmpty {
                                handoffFieldRow(L10n.t("待决问题", "Open Questions"), value: handoff.openQuestions.joined(separator: "；"))
                            }
                            if !handoff.keyRefs.isEmpty {
                                handoffFieldRow(L10n.t("关键引用", "Key Refs"), value: handoff.keyRefs.joined(separator: ", "))
                            }
                        }
                    } else if !handoffNote.isEmpty {
                        Text(handoffNote)
                            .font(.system(size: 11.5))
                            .foregroundStyle(.secondary)
                            .textSelection(.enabled)
                    }

                    if !injectedContextPreview.isEmpty {
                        VStack(alignment: .leading, spacing: 4) {
                            Button {
                                withAnimation(.easeOut(duration: 0.14)) {
                                    showInjectedContext.toggle()
                                }
                            } label: {
                                HStack(spacing: 4) {
                                    Image(systemName: showInjectedContext ? "chevron.down" : "chevron.right")
                                        .font(.system(size: 9, weight: .semibold))
                                    Text(L10n.t("查看新分段首轮模型实际收到的注入上下文", "Inspect actual injected context received by new segment"))
                                        .font(.system(size: 10.5, weight: .medium))
                                }
                                .foregroundStyle(PiTaskTheme.accent)
                            }
                            .buttonStyle(.plain)

                            if showInjectedContext {
                                ScrollView {
                                    Text(injectedContextPreview)
                                        .font(.system(size: 10.5, design: .monospaced))
                                        .foregroundStyle(.secondary)
                                        .frame(maxWidth: .infinity, alignment: .leading)
                                        .textSelection(.enabled)
                                }
                                .frame(maxHeight: 220)
                                .padding(8)
                                .background(PiTaskTheme.inputBackground, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                            }
                        }
                        .padding(.top, 2)
                    }
                }
                .padding(10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Color.accentColor.opacity(0.06), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .stroke(Color.accentColor.opacity(0.22), lineWidth: 1)
                )
            }
        }
        .padding(.vertical, 8)
    }

    @ViewBuilder
    private func handoffFieldRow(_ label: String, value: String) -> some View {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty {
            HStack(alignment: .top, spacing: 6) {
                Text(label)
                    .font(.system(size: 10.5, weight: .semibold))
                    .foregroundStyle(.secondary)
                    .frame(width: 64, alignment: .leading)
                Text(trimmed)
                    .font(.system(size: 11.5))
                    .foregroundStyle(.primary)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }
}

// MARK: - In-Segment Compaction Boundary Divider

public struct CompactionDividerView: View {
    public let summary: String
    @State private var showSummary = false

    public init(summary: String) {
        self.summary = summary
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                Rectangle().fill(PiTaskTheme.warnColor.opacity(0.28)).frame(height: 1)
                Button {
                    if !summary.isEmpty {
                        withAnimation(.easeOut(duration: 0.14)) {
                            showSummary.toggle()
                        }
                    }
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: "arrow.down.right.and.arrow.up.left")
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(PiTaskTheme.warnColor)
                        Text(
                            summary.isEmpty
                                ? L10n.t("上下文已压缩 · 以上内容模型仅持有摘要", "Context Compacted · Model holds summary only for content above")
                                : L10n.t("上下文已压缩 · 以上内容模型仅持有摘要（点击查看摘要）", "Context Compacted · Model holds summary only (click to inspect)")
                        )
                        .font(.system(size: 10.5, weight: .medium))
                        .foregroundStyle(PiTaskTheme.warnColor)
                        .lineLimit(1)
                    }
                }
                .buttonStyle(.plain)
                Rectangle().fill(PiTaskTheme.warnColor.opacity(0.28)).frame(height: 1)
            }

            if showSummary && !summary.isEmpty {
                ScrollView {
                    Text(summary)
                        .font(.system(size: 11.5))
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .textSelection(.enabled)
                }
                .frame(maxHeight: 200)
                .padding(9)
                .background(PiTaskTheme.warnColor.opacity(0.06), in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                        .stroke(PiTaskTheme.warnColor.opacity(0.22), lineWidth: 1)
                )
            }
        }
        .padding(.vertical, 4)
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
        let displayTitle = request.title ?? L10n.t("需要确认操作", "Action Required")
        let trimmedMessage = (request.message ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let showMessage = !trimmedMessage.isEmpty && trimmedMessage != displayTitle.trimmingCharacters(in: .whitespacesAndNewlines)

        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 7) {
                Image(systemName: "shield.lefthalf.filled")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(PiTaskTheme.warnColor)
                Text(displayTitle)
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(.primary)
                    .lineLimit(2)
                Spacer(minLength: 8)
                Text(L10n.t("待确认", "Approval"))
                    .font(.system(size: 10, weight: .medium))
                    .foregroundStyle(PiTaskTheme.warnColor)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(PiTaskTheme.warnColor.opacity(0.12), in: Capsule())
            }

            if showMessage {
                if request.method == "permission_actions" {
                    Text(verbatim: trimmedMessage)
                        .font(.system(size: 11.5, design: .monospaced))
                        .foregroundStyle(.primary.opacity(0.88))
                        .lineSpacing(3)
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 8)
                        .background(PiTaskTheme.inputBackground, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: 7, style: .continuous)
                                .stroke(PiTaskTheme.subtleBorder, lineWidth: 1)
                        )
                } else {
                    Text(trimmedMessage)
                        .font(.system(size: 12.5))
                        .foregroundStyle(.secondary)
                        .lineSpacing(3)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }

            switch request.method {
            case "confirm":
                HStack(spacing: 8) {
                    Spacer()
                    Button(L10n.t("拒绝", "Reject")) {
                        onRespond(ExtensionUIResponse(id: request.id, confirmed: false))
                    }
                    .buttonStyle(PiTaskGhostButtonStyle())

                    Button(L10n.t("同意并继续", "Approve & Continue")) {
                        onRespond(ExtensionUIResponse(id: request.id, confirmed: true))
                    }
                    .buttonStyle(PiTaskPrimaryButtonStyle(accent: PiTaskTheme.accent))
                }

            case "permission_actions":
                let options = request.options ?? []
                let hasNegativeOption = options.contains(where: Self.isNegativeOption)
                HStack(spacing: 8) {
                    if !hasNegativeOption {
                        Button(L10n.t("取消", "Cancel")) {
                            onRespond(ExtensionUIResponse(id: request.id, cancelled: true))
                        }
                        .buttonStyle(PiTaskGhostButtonStyle())
                    }
                    Spacer()
                    ForEach(options.filter(Self.isNegativeOption), id: \.self) { opt in
                        Button(Self.localizedOptionTitle(opt)) {
                            onRespond(ExtensionUIResponse(id: request.id, value: opt))
                        }
                        .buttonStyle(PiTaskGhostButtonStyle())
                    }
                    let positiveOptions = options.filter { !Self.isNegativeOption($0) }
                    ForEach(Array(positiveOptions.enumerated()), id: \.element) { idx, opt in
                        if idx == 0 {
                            Button(Self.localizedOptionTitle(opt)) {
                                onRespond(ExtensionUIResponse(id: request.id, value: opt))
                            }
                            .buttonStyle(PiTaskPrimaryButtonStyle(accent: PiTaskTheme.accent))
                        } else {
                            Button(Self.localizedOptionTitle(opt)) {
                                onRespond(ExtensionUIResponse(id: request.id, value: opt))
                            }
                            .buttonStyle(PiTaskGhostButtonStyle())
                        }
                    }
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
                HStack(spacing: 8) {
                    Spacer()
                    Button(L10n.t("取消", "Cancel")) {
                        onRespond(ExtensionUIResponse(id: request.id, cancelled: true))
                    }
                    .buttonStyle(PiTaskGhostButtonStyle())

                    Button(L10n.t("提交", "Submit")) {
                        onRespond(ExtensionUIResponse(id: request.id, value: selectedOption))
                    }
                    .buttonStyle(PiTaskPrimaryButtonStyle(accent: PiTaskTheme.accent))
                }

            default: // input / editor
                TextEditor(text: $textInput)
                    .font(.system(size: 12.5, design: .monospaced))
                    .frame(minHeight: 64, maxHeight: 140)
                    .scrollContentBackground(.hidden)
                    .padding(6)
                    .background(PiTaskTheme.inputBackground, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 7, style: .continuous).stroke(PiTaskTheme.subtleBorder, lineWidth: 1))
                HStack(spacing: 8) {
                    Spacer()
                    Button(L10n.t("取消", "Cancel")) {
                        onRespond(ExtensionUIResponse(id: request.id, cancelled: true))
                    }
                    .buttonStyle(PiTaskGhostButtonStyle())

                    Button(L10n.t("提交", "Submit")) {
                        onRespond(ExtensionUIResponse(id: request.id, value: textInput))
                    }
                    .buttonStyle(PiTaskPrimaryButtonStyle(accent: PiTaskTheme.accent))
                }
            }
        }
        .padding(.leading, 14)
        .padding(.trailing, 12)
        .padding(.vertical, 12)
        .background(PiTaskTheme.cardBackground, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(alignment: .leading) {
            RoundedRectangle(cornerRadius: 1.5)
                .fill(PiTaskTheme.warnColor.opacity(0.85))
                .frame(width: 3)
                .padding(.vertical, 8)
                .padding(.leading, 3)
        }
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .stroke(PiTaskTheme.subtleBorder, lineWidth: 1)
        )
        .shadow(color: .black.opacity(0.06), radius: 6, y: 2)
    }

    private static func isNegativeOption(_ opt: String) -> Bool {
        let lower = opt.lowercased()
        return lower.contains("deny") || lower.contains("decline") || lower.contains("reject") || lower.contains("cancel") || lower.contains("拒绝") || lower.contains("取消")
    }

    private static func localizedOptionTitle(_ opt: String) -> String {
        switch opt.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "allow": return L10n.t("允许", "Allow")
        case "allow once": return L10n.t("允许一次", "Allow Once")
        case "allow always": return L10n.t("始终允许", "Allow Always")
        case "allow always (session)": return L10n.t("本会话始终允许", "Allow in Session")
        case "allow always (rule)": return L10n.t("永久允许此类命令", "Always Allow Prefix")
        case "deny": return L10n.t("拒绝", "Deny")
        case "decline": return L10n.t("拒绝", "Decline")
        case "reject", "reject once": return L10n.t("拒绝", "Reject")
        default: return opt
        }
    }
}

// MARK: - Inline Zero-Leak Ephemeral Secret Request Card

public struct InlineSecretRequestCard: View {
    public let slot: EphemeralConfigSlot
    public let onSave: (_ values: [String: String], _ fileContent: String, _ ttlSeconds: Int) -> Void
    public let onCancel: () -> Void

    @State private var fieldValues: [String: String]
    @State private var fileText: String
    @State private var ttlSeconds: Int

    private var ttlChoices: [Int] {
        let base = [300, 1800, 3600, 14400, 86400, 604800]
        return Array(Set(base + [max(60, slot.ttlSeconds)])).sorted()
    }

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
        self._ttlSeconds = State(initialValue: max(60, slot.ttlSeconds))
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
                            let res = EphemeralConfigStore.parseStructuredConfig(clip)
                            for (k, v) in res.values {
                                fieldValues[k] = v
                            }
                        }
                    } label: {
                        Label(L10n.t("粘贴 .env / JSON / YAML", "Paste .env / JSON / YAML"), systemImage: "doc.on.clipboard")
                            .font(.caption)
                    }
                    .buttonStyle(PiTaskGhostButtonStyle())
                } else {
                    Button {
                        if let clip = NSPasteboard.general.string(forType: .string) {
                            fileText = clip
                        }
                    } label: {
                        Label(L10n.t("粘贴 \(slot.fileExtension.uppercased())", "Paste \(slot.fileExtension.uppercased())"), systemImage: "doc.on.clipboard")
                            .font(.caption)
                    }
                    .buttonStyle(PiTaskGhostButtonStyle())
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
                            PiTaskSecureField(L10n.t("输入敏感值…", "Enter secret value…"), text: binding, monospaced: true)
                        } else {
                            PiTaskTextField(L10n.t("输入值…", "Enter value…"), text: binding, monospaced: true)
                        }
                    }
                }
            } else {
                TextEditor(text: $fileText)
                    .font(.system(size: 12, design: .monospaced))
                    .scrollContentBackground(.hidden)
                    .frame(minHeight: 90, maxHeight: 180)
                    .padding(6)
                    .background(PiTaskTheme.inputBackground, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 7, style: .continuous).stroke(PiTaskTheme.strongBorder, lineWidth: 1))
            }

            HStack {
                Picker(L10n.t("有效期", "TTL"), selection: $ttlSeconds) {
                    ForEach(ttlChoices, id: \.self) { sec in
                        Text(Self.formatTTL(sec)).tag(sec)
                    }
                }
                .frame(width: 130)

                Spacer()

                Button(L10n.t("暂不填写", "Dismiss"), role: .cancel, action: onCancel)
                Button(L10n.t("保存并继续执行", "Save & Resume")) {
                    onSave(fieldValues, fileText, ttlSeconds)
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

    private static func formatTTL(_ seconds: Int) -> String {
        if seconds < 60 {
            return L10n.t("\(seconds) 秒", "\(seconds)s")
        }
        if seconds < 3600, seconds % 60 == 0 {
            let mins = seconds / 60
            return L10n.t("\(mins) 分钟", "\(mins)m")
        }
        if seconds < 86400, seconds % 3600 == 0 {
            let hrs = seconds / 3600
            return L10n.t("\(hrs) 小时", "\(hrs)h")
        }
        if seconds % 86400 == 0 {
            let days = seconds / 86400
            return L10n.t("\(days) 天", "\(days)d")
        }
        return L10n.t("\(seconds) 秒", "\(seconds)s")
    }
}
