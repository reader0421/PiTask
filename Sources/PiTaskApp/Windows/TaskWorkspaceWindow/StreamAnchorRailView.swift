import PiTaskCore
import PiTaskDesignSystem
import SwiftUI

// MARK: - Structured Stream Anchor Model

enum StreamAnchorKind: String, CaseIterable, Identifiable {
    case relay
    case milestone
    case checkpoint
    case inboxOrSubtask
    case userMessage

    var id: String { rawValue }

    var label: String {
        switch self {
        case .relay: return L10n.t("交接分段", "Relay")
        case .milestone: return L10n.t("里程碑", "Milestone")
        case .checkpoint: return L10n.t("检查点", "Checkpoint")
        case .inboxOrSubtask: return L10n.t("收件箱/子任务", "Inbox/Subtask")
        case .userMessage: return L10n.t("用户发言", "User")
        }
    }

    var icon: String {
        switch self {
        case .relay: return "bolt.horizontal.circle.fill"
        case .milestone: return "flag.fill"
        case .checkpoint: return "waveform.path.ecg"
        case .inboxOrSubtask: return "tray.full.fill"
        case .userMessage: return "bubble.left.fill"
        }
    }

    var color: Color {
        switch self {
        case .relay: return PiTaskModuleAccent.task.color
        case .milestone: return PiTaskTheme.accent
        case .checkpoint: return PiTaskTheme.okColor
        case .inboxOrSubtask: return PiTaskTheme.warnColor
        case .userMessage: return Color.secondary.opacity(0.6)
        }
    }

    var isStructured: Bool {
        self != .userMessage
    }
}

struct StreamAnchorItem: Identifiable, Equatable {
    let id: String          // matches StreamTimelineEntry.id
    let kind: StreamAnchorKind
    let iconName: String
    let title: String
    let subtitle: String
    let tint: Color
    let timestamp: String
    let toolName: String?
    let mergedCount: Int
    let detailLines: [String]

    init(
        id: String,
        kind: StreamAnchorKind,
        iconName: String,
        title: String,
        subtitle: String,
        tint: Color,
        timestamp: String,
        toolName: String? = nil,
        mergedCount: Int = 1,
        detailLines: [String] = []
    ) {
        self.id = id
        self.kind = kind
        self.iconName = iconName
        self.title = title
        self.subtitle = subtitle
        self.tint = tint
        self.timestamp = timestamp
        self.toolName = toolName
        self.mergedCount = mergedCount
        self.detailLines = detailLines
    }

    static func extract(from timeline: [StreamTimelineEntry]) -> [StreamAnchorItem] {
        let rawItems: [StreamAnchorItem] = timeline.compactMap { entry in
            switch entry {
            case let .relayDivider(id, segIdx, _, handoffNote, handoff, _, _, sealedAt):
                let displaySub = handoff?.summaryText.isEmpty == false
                    ? handoff!.summaryText
                    : (handoffNote.isEmpty ? L10n.t("开启新上下文分段", "Fresh context segment") : handoffNote)
                return StreamAnchorItem(
                    id: id,
                    kind: .relay,
                    iconName: StreamAnchorKind.relay.icon,
                    title: L10n.t("结构化接力 · 第 \(segIdx) 段", "Structured Relay · Seg #\(segIdx)"),
                    subtitle: displaySub,
                    tint: StreamAnchorKind.relay.color,
                    timestamp: sealedAt
                )

            case let .compactionDivider(id, _, summary, timestamp):
                return StreamAnchorItem(
                    id: id,
                    kind: .relay,
                    iconName: "arrow.down.right.and.arrow.up.left",
                    title: L10n.t("段内压缩", "Compaction"),
                    subtitle: summary.isEmpty ? L10n.t("以上内容已折叠为摘要", "Content above compacted") : String(summary.prefix(120)),
                    tint: PiTaskTheme.warnColor,
                    timestamp: timestamp
                )

            case let .toolActivity(id, _, toolName, summary, isPiTaskTool, isError, _, timestamp):
                guard isPiTaskTool else { return nil }
                switch toolName {
                case "pitask_milestone":
                    return StreamAnchorItem(
                        id: id,
                        kind: .milestone,
                        iconName: StreamAnchorKind.milestone.icon,
                        title: L10n.t("里程碑", "Milestone"),
                        subtitle: compactToolSummary(toolName: toolName, raw: summary),
                        tint: isError ? PiTaskTheme.errorColor : StreamAnchorKind.milestone.color,
                        timestamp: timestamp,
                        toolName: toolName
                    )
                case "pitask_checkpoint":
                    let levelColor = checkpointTint(from: summary, isError: isError)
                    return StreamAnchorItem(
                        id: id,
                        kind: .checkpoint,
                        iconName: StreamAnchorKind.checkpoint.icon,
                        title: L10n.t("检查点", "Checkpoint"),
                        subtitle: compactToolSummary(toolName: toolName, raw: summary),
                        tint: levelColor,
                        timestamp: timestamp,
                        toolName: toolName
                    )
                case "pitask_inbox":
                    let trimmed = summary.trimmingCharacters(in: .whitespacesAndNewlines)
                    // List queries return JSON arrays `[...]` and stay off the anchor rail
                    guard trimmed.hasPrefix("{"),
                          let data = trimmed.data(using: .utf8),
                          let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
                    else { return nil }
                    if json["acked_count"] != nil || json["messages"] != nil {
                        let parsed = parseInboxAckDetails(from: summary)
                        let count = parsed.count
                        let title = count > 1
                            ? L10n.t("批量处理 \(count) 条未读", "Batch Acked \(count) Unread")
                            : L10n.t("已读收件箱", "Ack Inbox")
                        let subtitle = parsed.lines.first ?? compactToolSummary(toolName: toolName, raw: summary)
                        return StreamAnchorItem(
                            id: id,
                            kind: .inboxOrSubtask,
                            iconName: "tray.full.fill",
                            title: title,
                            subtitle: subtitle,
                            tint: isError ? PiTaskTheme.errorColor : StreamAnchorKind.inboxOrSubtask.color,
                            timestamp: timestamp,
                            toolName: "pitask_inbox_ack",
                            mergedCount: max(1, count),
                            detailLines: parsed.lines
                        )
                    }
                    if json["message"] != nil || json["to_task_id"] != nil {
                        return StreamAnchorItem(
                            id: id,
                            kind: .inboxOrSubtask,
                            iconName: "paperplane.fill",
                            title: L10n.t("投递收件箱", "Send Inbox"),
                            subtitle: compactToolSummary(toolName: toolName, raw: summary),
                            tint: isError ? PiTaskTheme.errorColor : StreamAnchorKind.inboxOrSubtask.color,
                            timestamp: timestamp,
                            toolName: "pitask_inbox_send"
                        )
                    }
                    return nil
                case "pitask_inbox_ack":
                    let parsed = parseInboxAckDetails(from: summary)
                    let count = parsed.count
                    let title = count > 1
                        ? L10n.t("批量处理 \(count) 条未读", "Batch Acked \(count) Unread")
                        : L10n.t("已读收件箱", "Ack Inbox")
                    let subtitle: String
                    if count > 1 {
                        subtitle = parsed.lines.first ?? L10n.t("已批量确认 \(count) 条未读通知", "Acknowledged \(count) unread items")
                    } else {
                        subtitle = parsed.lines.first ?? compactToolSummary(toolName: toolName, raw: summary)
                    }
                    return StreamAnchorItem(
                        id: id,
                        kind: .inboxOrSubtask,
                        iconName: "tray.full.fill",
                        title: title,
                        subtitle: subtitle,
                        tint: isError ? PiTaskTheme.errorColor : StreamAnchorKind.inboxOrSubtask.color,
                        timestamp: timestamp,
                        toolName: toolName,
                        mergedCount: max(1, count),
                        detailLines: parsed.lines
                    )
                case "pitask_inbox_send", "pitask_subtask_spawn":
                    let title: String
                    let icon: String
                    if toolName == "pitask_inbox_send" {
                        title = L10n.t("投递收件箱", "Send Inbox")
                        icon = "paperplane.fill"
                    } else {
                        title = L10n.t("派发子任务", "Spawn Subtask")
                        icon = "arrow.triangle.branch"
                    }
                    return StreamAnchorItem(
                        id: id,
                        kind: .inboxOrSubtask,
                        iconName: icon,
                        title: title,
                        subtitle: compactToolSummary(toolName: toolName, raw: summary),
                        tint: isError ? PiTaskTheme.errorColor : StreamAnchorKind.inboxOrSubtask.color,
                        timestamp: timestamp,
                        toolName: toolName
                    )
                default:
                    return nil
                }

            case let .message(id, _, role, text, _, images, timestamp):
                guard role == "user" else { return nil }
                if let envelope = ParsedSystemPromptEnvelope.parse(text) {
                    let meta = systemPromptEnvelopeVisualMeta(for: envelope.kind)
                    let payloadFirstLine = envelope.payloadBody
                        .components(separatedBy: .newlines)
                        .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                        .first(where: { !$0.isEmpty }) ?? meta.title
                    let cleanedSubtitle = payloadFirstLine.hasPrefix("- ")
                        ? String(payloadFirstLine.dropFirst(2))
                        : payloadFirstLine
                    return StreamAnchorItem(
                        id: id,
                        kind: .inboxOrSubtask,
                        iconName: meta.icon,
                        title: meta.title,
                        subtitle: String(cleanedSubtitle.prefix(140)),
                        tint: meta.tint,
                        timestamp: timestamp
                    )
                }
                let firstLine = text
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                    .components(separatedBy: .newlines)
                    .first ?? ""
                let displaySubtitle: String
                if !firstLine.isEmpty {
                    displaySubtitle = String(firstLine.prefix(140))
                } else if !images.isEmpty {
                    displaySubtitle = L10n.t("[\(images.count) 张图片]", "[\(images.count) image(s)]")
                } else {
                    return nil
                }
                return StreamAnchorItem(
                    id: id,
                    kind: .userMessage,
                    iconName: StreamAnchorKind.userMessage.icon,
                    title: L10n.t("我", "You"),
                    subtitle: displaySubtitle,
                    tint: StreamAnchorKind.userMessage.color,
                    timestamp: timestamp
                )
            }
        }

        return mergeConsecutiveInboxAcks(rawItems)
    }

    /// Merge consecutive `pitask_inbox_ack` entries into a single batch anchor
    /// so both the left rail and the progress index stay compact and readable.
    private static func mergeConsecutiveInboxAcks(_ items: [StreamAnchorItem]) -> [StreamAnchorItem] {
        var result: [StreamAnchorItem] = []
        var i = 0
        while i < items.count {
            let item = items[i]
            if item.toolName == "pitask_inbox_ack" {
                var j = i + 1
                while j < items.count && items[j].toolName == "pitask_inbox_ack" {
                    j += 1
                }
                if j - i == 1 {
                    result.append(item)
                } else {
                    let run = items[i..<j]
                    let totalCount = run.reduce(0) { $0 + max(1, $1.mergedCount) }
                    let allDetails: [String] = run.flatMap { entry -> [String] in
                        if !entry.detailLines.isEmpty { return entry.detailLines }
                        return entry.subtitle.isEmpty ? [] : [entry.subtitle]
                    }
                    let hasError = run.contains(where: { $0.tint == PiTaskTheme.errorColor })
                    let first = run.first!
                    let last = run.last!
                    result.append(StreamAnchorItem(
                        id: first.id,
                        kind: .inboxOrSubtask,
                        iconName: "tray.full.fill",
                        title: L10n.t("批量处理 \(totalCount) 条未读", "Batch Acked \(totalCount) Unread"),
                        subtitle: allDetails.first ?? L10n.t("已批量确认 \(totalCount) 条未读通知", "Acknowledged \(totalCount) unread items"),
                        tint: hasError ? PiTaskTheme.errorColor : StreamAnchorKind.inboxOrSubtask.color,
                        timestamp: last.timestamp.isEmpty ? first.timestamp : last.timestamp,
                        toolName: "pitask_inbox_ack",
                        mergedCount: totalCount,
                        detailLines: allDetails
                    ))
                }
                i = j
            } else {
                result.append(item)
                i += 1
            }
        }
        return result
    }

    private static func parseInboxAckDetails(from raw: String) -> (count: Int, lines: [String]) {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.hasPrefix("{"),
              let data = trimmed.data(using: .utf8),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        else {
            let line = String(trimmed.prefix(80))
            return (1, line.isEmpty ? [] : [line])
        }

        if let batchMessages = json["messages"] as? [[String: Any]] {
            let count = (json["acked_count"] as? Int) ?? batchMessages.count
            let lines: [String] = batchMessages.compactMap { item in
                let summary = (item["summary"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                if let mid = item["id"] as? Int {
                    return summary.isEmpty ? "#\(mid)" : "#\(mid) \(summary)"
                }
                return summary.isEmpty ? nil : summary
            }
            return (count, lines)
        }

        let summary = (json["summary"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if let mid = json["id"] as? Int {
            let line = summary.isEmpty ? "#\(mid)" : "#\(mid) \(summary)"
            return (1, [line])
        }
        return (1, summary.isEmpty ? [] : [summary])
    }

    private static func checkpointTint(from raw: String, isError: Bool) -> Color {
        if isError { return PiTaskTheme.errorColor }
        guard let data = raw.trimmingCharacters(in: .whitespacesAndNewlines).data(using: .utf8),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let level = json["level"] as? String
        else { return PiTaskTheme.okColor }
        switch level {
        case "error": return PiTaskTheme.errorColor
        case "warn": return PiTaskTheme.warnColor
        default: return PiTaskTheme.okColor
        }
    }

    private static func compactToolSummary(toolName: String, raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.hasPrefix("{"),
              let data = trimmed.data(using: .utf8),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        else {
            return String(trimmed.prefix(60))
        }

        if toolName == "pitask_milestone" {
            let mid = (json["id"] as? String) ?? ""
            let title = (json["title"] as? String) ?? ""
            let status = (json["status"] as? String) ?? ""
            return [mid, title, status].filter { !$0.isEmpty }.joined(separator: " · ")
        }
        if toolName == "pitask_checkpoint" {
            let s = (json["summary"] as? String) ?? ""
            if let pct = json["pct"] as? Int {
                return "\(pct)% · \(s)"
            }
            return s
        }
        if let msg = json["message"] as? [String: Any], let s = msg["summary"] as? String {
            if let toId = msg["to_task_id"] as? String, !toId.isEmpty {
                return "→ \(toId) · \(s)"
            }
            return s
        }
        if toolName == "pitask_subtask_spawn", let task = json["task"] as? [String: Any] {
            let tid = (task["id"] as? String) ?? ""
            let title = (task["title"] as? String) ?? ""
            return [tid, title].filter { !$0.isEmpty }.joined(separator: " · ")
        }
        if let s = json["summary"] as? String { return s }
        if let t = json["title"] as? String { return t }
        return L10n.t("已完成", "Completed")
    }
}

// MARK: - Floating Left Anchor Rail (Icon-Differentiated Structured Progress Landmarks)

private struct RailAnchorNode: Identifiable, Equatable {
    let id: String          // target entry id to jump to
    let kind: StreamAnchorKind
    let iconName: String
    let title: String
    let subtitle: String
    let tint: Color
    let timestamp: String
    let mergedCount: Int
    let detailLines: [String]
}

struct StreamAnchorRailView: View {
    let anchors: [StreamAnchorItem]
    let onJumpToEntry: (String) -> Void

    @State private var hoveredAnchorId: String?
    @State private var showFullIndexPopover = false
    @State private var isRailHovered = false

    private var railNodes: [RailAnchorNode] {
        // 1. Merge consecutive checkpoints into a single subdued heartbeat node
        var collapsed: [RailAnchorNode] = []
        var i = 0
        while i < anchors.count {
            let item = anchors[i]
            if item.kind == .checkpoint {
                var j = i + 1
                while j < anchors.count && anchors[j].kind == .checkpoint {
                    j += 1
                }
                let run = anchors[i..<j]
                let latest = run.last!
                let resolvedTint: Color = {
                    if run.contains(where: { $0.tint == PiTaskTheme.errorColor }) { return PiTaskTheme.errorColor }
                    if run.contains(where: { $0.tint == PiTaskTheme.warnColor }) { return PiTaskTheme.warnColor }
                    return latest.tint
                }()
                let count = run.count
                collapsed.append(RailAnchorNode(
                    id: latest.id,
                    kind: .checkpoint,
                    iconName: latest.iconName,
                    title: count > 1 ? L10n.t("检查点 ×\(count)", "Checkpoints ×\(count)") : latest.title,
                    subtitle: latest.subtitle,
                    tint: resolvedTint,
                    timestamp: latest.timestamp,
                    mergedCount: count,
                    detailLines: []
                ))
                i = j
            } else {
                collapsed.append(RailAnchorNode(
                    id: item.id,
                    kind: item.kind,
                    iconName: item.iconName,
                    title: item.title,
                    subtitle: item.subtitle,
                    tint: item.tint,
                    timestamp: item.timestamp,
                    mergedCount: item.mergedCount,
                    detailLines: item.detailLines
                ))
                i += 1
            }
        }

        // 2. If there are many nodes, prioritize structured landmarks so the rail stays crisp
        if collapsed.count <= 30 {
            return collapsed
        }
        let structured = collapsed.filter(\.kind.isStructured)
        if !structured.isEmpty {
            return Array(structured.suffix(30))
        }
        return Array(collapsed.suffix(30))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            // Directory Popover Trigger
            Button {
                showFullIndexPopover.toggle()
            } label: {
                Image(systemName: "list.bullet.indent")
                    .font(.system(size: 10.5, weight: .semibold))
                    .foregroundStyle(showFullIndexPopover || isRailHovered ? PiTaskTheme.accent : Color.secondary.opacity(0.6))
                    .frame(width: 24, height: 24)
                    .background(
                        Circle()
                            .fill(showFullIndexPopover || isRailHovered ? PiTaskTheme.cardBackground : Color.clear)
                    )
                    .overlay(
                        Circle()
                            .stroke(showFullIndexPopover || isRailHovered ? PiTaskTheme.subtleBorder : Color.clear, lineWidth: 1)
                    )
            }
            .buttonStyle(.plain)
            .help(L10n.t("展开结构化进度目录（共 \(anchors.count) 个锚点）", "Open Structured Progress Index (\(anchors.count) anchors)"))
            .popover(isPresented: $showFullIndexPopover, arrowEdge: .trailing) {
                StreamAnchorIndexPopover(anchors: anchors) { entryId in
                    showFullIndexPopover = false
                    onJumpToEntry(entryId)
                }
            }

            // Fixed 24pt Icon Rail — hover preview floats in an overlay so layout never shifts
            VStack(alignment: .center, spacing: 4) {
                ForEach(railNodes) { node in
                    let isHovered = hoveredAnchorId == node.id
                    Button {
                        onJumpToEntry(node.id)
                    } label: {
                        markerView(for: node, isHovered: isHovered)
                            .frame(width: 24, height: rowHeight(for: node.kind), alignment: .center)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .overlay(alignment: .leading) {
                        if isHovered {
                            hoverPreviewCard(for: node)
                                .offset(x: 28)
                                .allowsHitTesting(false)
                                .transition(.opacity)
                        }
                    }
                    .zIndex(isHovered ? 10 : 0)
                    .onHover { hovering in
                        withAnimation(.easeOut(duration: 0.12)) {
                            if hovering {
                                hoveredAnchorId = node.id
                            } else if hoveredAnchorId == node.id {
                                hoveredAnchorId = nil
                            }
                        }
                    }
                }
            }
            .frame(width: 24)
            .padding(.vertical, 6)
        }
        .padding(.leading, 6)
        .onHover { hovering in
            withAnimation(.easeOut(duration: 0.14)) {
                isRailHovered = hovering
            }
        }
    }

    private func rowHeight(for kind: StreamAnchorKind) -> CGFloat {
        switch kind {
        case .relay, .milestone: return 18
        case .inboxOrSubtask: return 16
        case .checkpoint: return 14
        case .userMessage: return 11
        }
    }

    @ViewBuilder
    private func markerView(for node: RailAnchorNode, isHovered: Bool) -> some View {
        switch node.kind {
        case .relay:
            Image(systemName: node.iconName)
                .font(.system(size: isHovered ? 13 : 11.5, weight: .semibold))
                .foregroundStyle(node.tint)
        case .milestone:
            Image(systemName: node.iconName)
                .font(.system(size: isHovered ? 13 : 11.5, weight: .semibold))
                .foregroundStyle(node.tint)
        case .inboxOrSubtask:
            Image(systemName: node.iconName)
                .font(.system(size: isHovered ? 11.5 : 9.5, weight: .semibold))
                .foregroundStyle(node.tint.opacity(isHovered ? 1.0 : 0.88))
        case .checkpoint:
            Image(systemName: node.iconName)
                .font(.system(size: isHovered ? 10.5 : 8.5, weight: .semibold))
                .foregroundStyle(node.tint.opacity(isHovered ? 1.0 : 0.55))
        case .userMessage:
            Circle()
                .fill(isHovered ? Color.primary : node.tint.opacity(0.65))
                .frame(width: isHovered ? 6 : 3.5, height: isHovered ? 6 : 3.5)
        }
    }

    @ViewBuilder
    private func hoverPreviewCard(for node: RailAnchorNode) -> some View {
        let timeLabel = PiTaskTimeFormat.shortTimestamp(node.timestamp)
        let isBatchDetails = node.mergedCount > 1 && !node.detailLines.isEmpty
        let isCompact = !isBatchDetails && (node.subtitle.isEmpty || (node.title.count + node.subtitle.count) <= 18)
        Group {
            if isCompact {
                HStack(spacing: 5) {
                    Image(systemName: node.iconName)
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(node.tint)
                    Text(node.title)
                        .font(.system(size: 10.5, weight: .semibold))
                        .foregroundStyle(.primary)
                    if !node.subtitle.isEmpty {
                        Text(node.subtitle)
                            .font(.system(size: 10.5))
                            .foregroundStyle(.secondary)
                    }
                    if !timeLabel.isEmpty {
                        Text(timeLabel)
                            .font(.system(size: 9.5, design: .monospaced))
                            .foregroundStyle(.tertiary)
                    }
                }
                .fixedSize(horizontal: true, vertical: true)
            } else if isBatchDetails {
                let previewLimit = 5
                let shown = Array(node.detailLines.prefix(previewLimit))
                let remaining = max(0, node.detailLines.count - shown.count)
                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 5) {
                        Image(systemName: node.iconName)
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(node.tint)
                        Text(node.title)
                            .font(.system(size: 10.5, weight: .semibold))
                            .foregroundStyle(.primary)
                        Spacer(minLength: 6)
                        if !timeLabel.isEmpty {
                            Text(timeLabel)
                                .font(.system(size: 9.5, design: .monospaced))
                                .foregroundStyle(.tertiary)
                        }
                    }
                    VStack(alignment: .leading, spacing: 2.5) {
                        ForEach(Array(shown.enumerated()), id: \.offset) { _, line in
                            Text("· \(line)")
                                .font(.system(size: 10))
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                                .truncationMode(.tail)
                        }
                        if remaining > 0 {
                            Text(L10n.t("… 另有 \(remaining) 条未读已处理", "… and \(remaining) more handled"))
                                .font(.system(size: 9.5, weight: .medium))
                                .foregroundStyle(.tertiary)
                        }
                    }
                }
                .frame(width: 284, alignment: .leading)
                .fixedSize(horizontal: false, vertical: true)
            } else {
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 5) {
                        Image(systemName: node.iconName)
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(node.tint)
                        Text(node.title)
                            .font(.system(size: 10.5, weight: .semibold))
                            .foregroundStyle(.primary)
                        Spacer(minLength: 6)
                        if !timeLabel.isEmpty {
                            Text(timeLabel)
                                .font(.system(size: 9.5, design: .monospaced))
                                .foregroundStyle(.tertiary)
                        }
                    }
                    Text(node.subtitle)
                        .font(.system(size: 10.5))
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                        .multilineTextAlignment(.leading)
                }
                .frame(width: 268, alignment: .leading)
                .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background(PiTaskTheme.cardBackground, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .stroke(node.tint.opacity(0.45), lineWidth: 1)
        )
        .shadow(color: Color.black.opacity(0.14), radius: 8, y: 2)
    }
}

// MARK: - Full Searchable Structured Progress Index Popover

private struct StreamAnchorIndexPopover: View {
    let anchors: [StreamAnchorItem]
    let onSelect: (String) -> Void

    @State private var filterKind: StreamAnchorKind? = nil
    @State private var searchText = ""
    @State private var hoveredId: String?
    @State private var expandedBatchIds: Set<String> = []

    private var filtered: [StreamAnchorItem] {
        let q = searchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return anchors.filter { item in
            if let filterKind, item.kind != filterKind { return false }
            guard !q.isEmpty else { return true }
            if item.title.lowercased().contains(q) || item.subtitle.lowercased().contains(q) {
                return true
            }
            return item.detailLines.contains { $0.lowercased().contains(q) }
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(L10n.t("结构化对话进度目录", "Structured Progress Index"))
                    .font(.system(size: 12.5, weight: .semibold))
                Spacer()
                PiTaskStatusBadge("\(filtered.count)", tone: .neutral)
            }
            .padding(.horizontal, 10)
            .padding(.top, 10)

            PiTaskSearchField(L10n.t("搜索里程碑、检查点、回执或发言...", "Search milestones, checkpoints, inbox..."), text: $searchText)
                .padding(.horizontal, 10)

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 5) {
                    filterChip(title: L10n.t("全部", "All"), count: anchors.count, isSelected: filterKind == nil, color: PiTaskTheme.accent) {
                        filterKind = nil
                    }
                    ForEach(StreamAnchorKind.allCases) { kind in
                        let cnt = anchors.filter { $0.kind == kind }.count
                        if cnt > 0 {
                            filterChip(title: kind.label, count: cnt, isSelected: filterKind == kind, color: kind.color) {
                                filterKind = (filterKind == kind) ? nil : kind
                            }
                        }
                    }
                }
                .padding(.horizontal, 10)
            }

            Rectangle().fill(PiTaskTheme.subtleBorder).frame(height: 1)

            if filtered.isEmpty {
                PiTaskEmptyState(
                    icon: "list.bullet.indent",
                    title: L10n.t("无匹配进度节点", "No Matching Anchors"),
                    accent: PiTaskModuleAccent.task.color
                )
                .frame(minHeight: 160)
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 3) {
                        ForEach(filtered) { item in
                            let isHovered = hoveredId == item.id
                            let timeLabel = PiTaskTimeFormat.shortTimestamp(item.timestamp)
                            let hasBatchDetails = item.mergedCount > 1 && !item.detailLines.isEmpty
                            let isBatchExpanded = expandedBatchIds.contains(item.id)
                            VStack(alignment: .leading, spacing: 0) {
                                Button {
                                    onSelect(item.id)
                                } label: {
                                    HStack(alignment: .top, spacing: 8) {
                                        Image(systemName: item.iconName)
                                            .font(.system(size: 11, weight: .semibold))
                                            .foregroundStyle(item.tint)
                                            .frame(width: 14)
                                            .padding(.top, 2)
                                        VStack(alignment: .leading, spacing: 2) {
                                            HStack(spacing: 6) {
                                                Text(item.title)
                                                    .font(.system(size: 11.5, weight: .semibold))
                                                    .foregroundStyle(.primary)
                                                Spacer(minLength: 4)
                                                if hasBatchDetails {
                                                    Button {
                                                        if isBatchExpanded {
                                                            expandedBatchIds.remove(item.id)
                                                        } else {
                                                            expandedBatchIds.insert(item.id)
                                                        }
                                                    } label: {
                                                        HStack(spacing: 2) {
                                                            Text(isBatchExpanded ? L10n.t("收起", "Hide") : L10n.t("明细", "Details"))
                                                                .font(.system(size: 9.5, weight: .medium))
                                                            Image(systemName: isBatchExpanded ? "chevron.up" : "chevron.down")
                                                                .font(.system(size: 8.5, weight: .semibold))
                                                        }
                                                        .foregroundStyle(item.tint)
                                                        .padding(.horizontal, 5)
                                                        .padding(.vertical, 1.5)
                                                        .background(item.tint.opacity(0.12), in: Capsule())
                                                    }
                                                    .buttonStyle(.plain)
                                                }
                                                if !timeLabel.isEmpty {
                                                    Text(timeLabel)
                                                        .font(.system(size: 10, design: .monospaced))
                                                        .foregroundStyle(.tertiary)
                                                }
                                            }
                                            if !item.subtitle.isEmpty {
                                                Text(item.subtitle)
                                                    .font(.system(size: 11.5))
                                                    .foregroundStyle(.secondary)
                                                    .lineLimit(2)
                                            }
                                        }
                                        Spacer(minLength: 2)
                                    }
                                    .padding(.horizontal, 8)
                                    .padding(.vertical, 6)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .background(
                                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                                            .fill(isHovered ? PiTaskTheme.surfaceElevated : Color.clear)
                                    )
                                    .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)
                                .onHover { hovering in
                                    if hovering { hoveredId = item.id }
                                    else if hoveredId == item.id { hoveredId = nil }
                                }

                                if hasBatchDetails && isBatchExpanded {
                                    VStack(alignment: .leading, spacing: 3) {
                                        ForEach(Array(item.detailLines.enumerated()), id: \.offset) { _, line in
                                            Text("· \(line)")
                                                .font(.system(size: 10.5))
                                                .foregroundStyle(.secondary)
                                                .lineLimit(2)
                                                .frame(maxWidth: .infinity, alignment: .leading)
                                        }
                                    }
                                    .padding(.leading, 30)
                                    .padding(.trailing, 8)
                                    .padding(.bottom, 6)
                                }
                            }
                        }
                    }
                    .padding(.horizontal, 6)
                    .padding(.bottom, 8)
                }
                .defaultScrollAnchor(.bottom)
            }
        }
        .frame(width: 340, height: 400)
        .background(PiTaskTheme.cardBackground)
    }

    private func filterChip(title: String, count: Int, isSelected: Bool, color: Color, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 4) {
                Text(title).font(.system(size: 10.5, weight: isSelected ? .semibold : .medium))
                Text("\(count)").font(.system(size: 9.5, weight: .semibold).monospacedDigit())
            }
            .foregroundStyle(isSelected ? color : .secondary)
            .padding(.horizontal, 7)
            .padding(.vertical, 3.5)
            .background(
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill(isSelected ? color.opacity(0.14) : PiTaskTheme.inputBackground)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .stroke(isSelected ? color.opacity(0.4) : PiTaskTheme.subtleBorder, lineWidth: 1)
            )
        }
        .buttonStyle(.plain)
    }
}
