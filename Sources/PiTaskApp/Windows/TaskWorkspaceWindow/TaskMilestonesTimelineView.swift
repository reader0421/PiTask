import PiTaskCore
import PiTaskDesignSystem
import SwiftUI

private enum MilestoneTimelineFilter: String, CaseIterable, Identifiable {
    case all
    case active
    case ready
    case waitingOrBlocked
    case done

    var id: String { rawValue }

    var label: String {
        switch self {
        case .all: return L10n.t("全部", "All")
        case .active: return L10n.t("进行中", "Active")
        case .ready: return L10n.t("待开始", "Ready")
        case .waitingOrBlocked: return L10n.t("受阻·等前置", "Blocked/Wait")
        case .done: return L10n.t("已完成", "Done")
        }
    }

    var tint: Color {
        switch self {
        case .all: return PiTaskModuleAccent.task.color
        case .active: return PiTaskTheme.infoColor
        case .ready: return PiTaskModuleAccent.task.color
        case .waitingOrBlocked: return PiTaskTheme.warnColor
        case .done: return PiTaskTheme.okColor
        }
    }

    func matches(_ ms: MilestoneRecord) -> Bool {
        switch self {
        case .all: return true
        case .active: return ms.status == .active
        case .ready: return ms.status == .pending && ms.ready
        case .waitingOrBlocked: return ms.status == .blocked || (ms.status == .pending && !ms.ready)
        case .done: return ms.status.isSatisfied
        }
    }
}

struct TaskMilestonesTimelineView: View {
    @Bindable var appState: PiTaskAppState
    let brief: TaskBrief
    let scrollProxy: ScrollViewProxy?
    @Binding var showAddMilestoneSheet: Bool

    @State private var filter: MilestoneTimelineFilter = .all
    @State private var searchText = ""
    @State private var showCompletedSection = true
    @State private var hoveredId: String?
    @State private var selectedPopoverId: String?
    @State private var highlightedId: String?
    @State private var editingMilestone: MilestoneRecord?
    @State private var clearHighlightTask: Task<Void, Never>?
    @State private var containerWidth: CGFloat = 440

    private var milestones: [MilestoneRecord] { brief.milestones }

    private var byId: [String: MilestoneRecord] {
        Dictionary(uniqueKeysWithValues: milestones.map { ($0.id, $0) })
    }

    private var dependentsById: [String: [MilestoneRecord]] {
        var map: [String: [MilestoneRecord]] = [:]
        for ms in milestones {
            for depId in ms.dependsOn {
                map[depId, default: []].append(ms)
            }
        }
        return map
    }

    private var isFiltering: Bool {
        filter != .all || !searchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private var filteredMilestones: [MilestoneRecord] {
        let q = searchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return milestones.filter { ms in
            guard filter.matches(ms) else { return false }
            guard !q.isEmpty else { return true }
            return ms.id.lowercased().contains(q)
                || ms.title.lowercased().contains(q)
                || ms.note.lowercased().contains(q)
                || ms.dependsOn.contains { $0.lowercased().contains(q) }
        }
    }

    private var activeFocusId: String? {
        selectedPopoverId ?? hoveredId ?? highlightedId
    }

    private var focusedChain: Set<String>? {
        guard let focus = activeFocusId else { return nil }
        let chain = MilestoneDAGLayout.connectedChainIds(for: focus, in: milestones)
        return chain.isEmpty ? nil : chain
    }

    var body: some View {
        let doneTotal = milestones.filter { $0.status == .done }.count
        let board = MilestoneDAGLayout.compute(milestones: milestones)
        let activeChain = focusedChain

        VStack(alignment: .leading, spacing: 14) {
            // Header + progress
            HStack(spacing: 8) {
                if !milestones.isEmpty {
                    HStack(spacing: 6) {
                        Text(L10n.t("阶段进度", "Stage Progress"))
                            .font(.system(size: 11.5, weight: .medium))
                            .foregroundStyle(.secondary)
                        Text("\(doneTotal)/\(milestones.count)")
                            .font(.system(size: 12, weight: .bold, design: .monospaced))
                            .foregroundStyle(doneTotal == milestones.count ? PiTaskTheme.okColor : .primary)
                        if doneTotal < milestones.count {
                            let pct = Int(round(Double(doneTotal) / Double(max(1, milestones.count)) * 100.0))
                            Text("\(pct)%")
                                .font(.system(size: 10.5, design: .monospaced))
                                .foregroundStyle(.tertiary)
                        }
                    }
                } else {
                    PiTaskSectionLabel(L10n.t("里程碑关系看板", "Milestone Dependency Board"))
                }
                Spacer()
                Button {
                    showAddMilestoneSheet = true
                } label: {
                    Label(L10n.t("新增里程碑", "Add Milestone"), systemImage: "plus")
                }
                .buttonStyle(PiTaskPrimaryButtonStyle(accent: PiTaskModuleAccent.task.color))
            }

            if !milestones.isEmpty {
                PiTaskProgressBar(
                    value: Double(doneTotal) / Double(max(1, milestones.count)) * 100.0,
                    tint: PiTaskTheme.okColor,
                    height: 5
                )

                VStack(alignment: .leading, spacing: 8) {
                    PiTaskFlowLayout(horizontalSpacing: 5, verticalSpacing: 5) {
                        ForEach(MilestoneTimelineFilter.allCases) { item in
                            let count = milestones.filter { item.matches($0) }.count
                            let isSelected = filter == item
                            Button {
                                withAnimation(.easeOut(duration: 0.14)) {
                                    filter = item
                                }
                            } label: {
                                filterChip(item.label, count: count, color: item.tint, isSelected: isSelected)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    if milestones.count >= 4 || !searchText.isEmpty {
                        PiTaskSearchField(
                            L10n.t("筛选 ID / 标题 / 备注 / 依赖…", "Filter ID / title / note / dep…"),
                            text: $searchText
                        )
                    }
                }
            }

            if milestones.isEmpty {
                PiTaskEmptyState(
                    icon: "flag",
                    title: L10n.t("暂无里程碑", "No Milestones"),
                    subtitle: L10n.t(
                        "点击右上角新增里程碑，或让 AI 批量规划带前置依赖的阶段看板。",
                        "Add milestones manually or ask the AI to plan deliverable stages with dependencies."
                    ),
                    accent: PiTaskModuleAccent.task.color
                )
                .frame(minHeight: 220)
            } else if isFiltering {
                let matched = filteredMilestones
                if matched.isEmpty {
                    PiTaskEmptyState(
                        icon: "line.3.horizontal.decrease.circle",
                        title: L10n.t("无匹配里程碑", "No Matching Milestones"),
                        subtitle: L10n.t("清空搜索词或切换上方状态筛选。", "Clear search or switch status filter."),
                        accent: PiTaskModuleAccent.task.color
                    )
                    .frame(minHeight: 160)
                } else {
                    sectionHeader(
                        icon: "line.3.horizontal.decrease.circle.fill",
                        title: L10n.t("筛选结果", "Filtered Results"),
                        count: matched.count,
                        color: PiTaskModuleAccent.task.color
                    )
                    tileGrid(matched, focusedChain: activeChain)
                }
            } else {
                VStack(alignment: .leading, spacing: 24) {
                    // 1. Prerequisite-anchored top-down DAG dependency clusters
                    if !board.clusters.isEmpty {
                        let nodeTotal = board.clusters.reduce(0) { $0 + $1.nodes.count }
                        VStack(alignment: .leading, spacing: 10) {
                            sectionHeader(
                                icon: "point.3.connected.trianglepath.dotted",
                                title: L10n.t("推进与依赖链路", "Dependency Chains"),
                                count: nodeTotal,
                                color: PiTaskTheme.warnColor,
                                subtitle: L10n.t("前置在上，受阻/等待紧随下方 · 悬浮高亮链路 · 点击看详情", "Prerequisites above, blocked below · Hover highlights · Click for details")
                            )
                            dagClustersSection(board.clusters, focusedChain: activeChain)
                        }
                    }

                    // 2. Standalone active / manually blocked (no unfinished dependency edges)
                    if !board.standaloneActive.isEmpty {
                        VStack(alignment: .leading, spacing: 10) {
                            sectionHeader(
                                icon: "bolt.circle.fill",
                                title: L10n.t("独立进行中", "Standalone Active"),
                                count: board.standaloneActive.count,
                                color: PiTaskTheme.infoColor
                            )
                            tileGrid(board.standaloneActive, focusedChain: activeChain)
                        }
                    }

                    // 3. Ready / unstarted with no unfinished prerequisites
                    if !board.readyUnstarted.isEmpty {
                        VStack(alignment: .leading, spacing: 10) {
                            sectionHeader(
                                icon: "circle.dashed",
                                title: L10n.t("未开始（无前置依赖）", "Ready / Unstarted"),
                                count: board.readyUnstarted.count,
                                color: PiTaskModuleAccent.task.color
                            )
                            tileGrid(board.readyUnstarted, focusedChain: activeChain)
                        }
                    }

                    // 4. Completed (collapsible tile grid)
                    if !board.completed.isEmpty {
                        VStack(alignment: .leading, spacing: 10) {
                            sectionHeader(
                                icon: "checkmark.circle.fill",
                                title: L10n.t("已完成", "Completed"),
                                count: board.completed.count,
                                color: PiTaskTheme.okColor,
                                trailingToggleLabel: showCompletedSection ? L10n.t("收起", "Collapse") : L10n.t("展开", "Expand"),
                                onToggle: {
                                    withAnimation(.easeOut(duration: 0.16)) {
                                        showCompletedSection.toggle()
                                    }
                                }
                            )
                            if showCompletedSection {
                                tileGrid(board.completed, focusedChain: activeChain)
                            }
                        }
                    }
                }
            }
        }
        .background(
            GeometryReader { geo in
                Color.clear
                    .onAppear {
                        let w = max(240, geo.size.width)
                        if abs(containerWidth - w) > 1 { containerWidth = w }
                    }
                    .onChange(of: geo.size.width) { _, newWidth in
                        let w = max(240, newWidth)
                        if abs(containerWidth - w) > 1 { containerWidth = w }
                    }
            }
        )
        .sheet(item: $editingMilestone) { ms in
            MilestoneEditorSheetView(
                appState: appState,
                taskId: brief.task.id,
                allMilestones: milestones,
                editing: ms
            )
        }
    }

    // MARK: - Section & Grid Helpers

    private func sectionHeader(
        icon: String,
        title: String,
        count: Int,
        color: Color,
        subtitle: String? = nil,
        trailingToggleLabel: String? = nil,
        onToggle: (() -> Void)? = nil
    ) -> some View {
        HStack(spacing: 6) {
            Image(systemName: icon)
                .font(.system(size: 11.5, weight: .semibold))
                .foregroundStyle(color)
            Text(title)
                .font(.system(size: 11.5, weight: .semibold))
                .foregroundStyle(.secondary)
            Text("\(count)")
                .font(.system(size: 10, weight: .bold).monospacedDigit())
                .padding(.horizontal, 5)
                .padding(.vertical, 1)
                .background(color.opacity(0.14), in: Capsule())
                .foregroundStyle(color)
            if let subtitle {
                Text(subtitle)
                    .font(.system(size: 10))
                    .foregroundStyle(.tertiary)
                    .lineLimit(1)
            }
            Spacer(minLength: 4)
            if let trailingToggleLabel, let onToggle {
                Button(action: onToggle) {
                    Text(trailingToggleLabel)
                        .font(.system(size: 10.5, weight: .medium))
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.top, 2)
    }

    private func tileGrid(_ items: [MilestoneRecord], focusedChain: Set<String>?) -> some View {
        PiTaskFlowLayout(horizontalSpacing: 16, verticalSpacing: 16) {
            ForEach(items) { ms in
                tileView(ms, focusedChain: focusedChain)
            }
        }
    }

    // MARK: - Top-Down DAG Clusters

    private func packClusterRows(_ clusters: [MilestoneDAGCluster], maxWidth: CGFloat, gap: CGFloat = 24) -> [[MilestoneDAGCluster]] {
        var rows: [[MilestoneDAGCluster]] = []
        var currentRow: [MilestoneDAGCluster] = []
        var usedWidth: CGFloat = 0

        for cluster in clusters {
            let cw = CGFloat(cluster.width)
            if currentRow.isEmpty {
                currentRow.append(cluster)
                usedWidth = cw
            } else if usedWidth + gap + cw <= maxWidth {
                currentRow.append(cluster)
                usedWidth += gap + cw
            } else {
                rows.append(currentRow)
                currentRow = [cluster]
                usedWidth = cw
            }
        }
        if !currentRow.isEmpty {
            rows.append(currentRow)
        }
        return rows
    }

    @ViewBuilder
    private func dagClustersSection(_ clusters: [MilestoneDAGCluster], focusedChain: Set<String>?) -> some View {
        let gap: CGFloat = 24
        let rows = packClusterRows(clusters, maxWidth: containerWidth, gap: gap)

        VStack(alignment: .leading, spacing: 18) {
            ForEach(Array(rows.enumerated()), id: \.offset) { _, row in
                let rowWidth = row.reduce(CGFloat(0)) { $0 + CGFloat($1.width) } + gap * CGFloat(max(0, row.count - 1))
                let content = HStack(alignment: .top, spacing: gap) {
                    ForEach(row) { cluster in
                        clusterView(cluster, focusedChain: focusedChain)
                    }
                }
                .padding(.vertical, 4)
                .padding(.horizontal, 2)

                if rowWidth > containerWidth + 1 {
                    ScrollView(.horizontal, showsIndicators: true) {
                        content
                    }
                } else {
                    content
                }
            }
        }
    }

    private func clusterView(_ cluster: MilestoneDAGCluster, focusedChain: Set<String>?) -> some View {
        let padX: CGFloat = 8
        let padY: CGFloat = 6
        let canvasW = CGFloat(cluster.width) + padX * 2
        let canvasH = CGFloat(cluster.height) + padY * 2
        let railYs = computeCorridorRailYs(for: cluster.edges, padY: padY)

        return ZStack(alignment: .topLeading) {
            Canvas { context, _ in
                for edge in cluster.edges {
                    guard edge.waypoints.count >= 2 else { continue }
                    let onChain: Bool
                    if let focusedChain {
                        onChain = focusedChain.contains(edge.fromId) && focusedChain.contains(edge.toId)
                    } else {
                        onChain = false
                    }
                    let targetBlocked = byId[edge.toId]?.status == .blocked
                    let strokeColor: Color
                    let lineWidth: CGFloat
                    if focusedChain != nil {
                        strokeColor = onChain ? PiTaskTheme.accent.opacity(0.95) : Color.secondary.opacity(0.16)
                        lineWidth = onChain ? 2.2 : 1.2
                    } else {
                        strokeColor = (targetBlocked ? PiTaskTheme.errorColor : PiTaskTheme.warnColor).opacity(0.78)
                        lineWidth = 1.6
                    }

                    var path = Path()
                    let pts = edge.waypoints.map { CGPoint(x: CGFloat($0.x) + padX, y: CGFloat($0.y) + padY) }
                    path.move(to: pts[0])
                    var i = 0
                    while i < pts.count - 1 {
                        let a = pts[i]
                        let b = pts[i + 1]
                        if abs(a.x - b.x) < 1.0 {
                            path.addLine(to: b)
                        } else {
                            let segKey = corridorSegmentKey(edgeId: edge.id, segmentIndex: i)
                            let railY = railYs[segKey] ?? ((a.y + b.y) * 0.5)
                            addRoundedOrthogonalSegment(to: &path, from: a, to: b, railY: railY, cornerRadius: 8)
                        }
                        i += 1
                    }
                    context.stroke(
                        path,
                        with: .color(strokeColor),
                        style: StrokeStyle(lineWidth: lineWidth, lineCap: .round, lineJoin: .round)
                    )

                    if let tip = pts.last {
                        var arrow = Path()
                        let halfW: CGFloat = onChain ? 4.2 : 3.5
                        let len: CGFloat = onChain ? 6.5 : 5.8
                        arrow.move(to: tip)
                        arrow.addLine(to: CGPoint(x: tip.x - halfW, y: tip.y - len))
                        arrow.addLine(to: CGPoint(x: tip.x + halfW, y: tip.y - len))
                        arrow.closeSubpath()
                        context.fill(arrow, with: .color(strokeColor))
                    }
                }
            }
            .frame(width: canvasW, height: canvasH)
            .allowsHitTesting(false)

            ForEach(cluster.nodes) { node in
                tileView(node.milestone, focusedChain: focusedChain)
                    .offset(x: CGFloat(node.x) + padX, y: CGFloat(node.y) + padY)
            }
        }
        .frame(width: canvasW, height: canvasH, alignment: .topLeading)
    }

    private func corridorSegmentKey(edgeId: String, segmentIndex: Int) -> String {
        "\(edgeId)#\(segmentIndex)"
    }

    /// Assigns shared horizontal bus rail Y per `(corridor, sourceX)` so fan-out branches share a trunk,
    /// while offsetting distinct horizontally overlapping trunks symmetrically around the corridor midpoint.
    private func computeCorridorRailYs(for edges: [MilestoneLayoutEdge], padY: CGFloat) -> [String: CGFloat] {
        struct SegmentEntry {
            let key: String
            let sourceX: Int
            let minX: Double
            let maxX: Double
            let topY: CGFloat
            let bottomY: CGFloat
        }

        var byCorridor: [Int: [SegmentEntry]] = [:]
        for edge in edges {
            let pts = edge.waypoints
            guard pts.count >= 2 else { continue }
            for i in 0..<(pts.count - 1) {
                let a = pts[i]
                let b = pts[i + 1]
                guard abs(a.x - b.x) >= 1.0, b.y > a.y + 4 else { continue }
                let corridorId = Int(round(a.y))
                byCorridor[corridorId, default: []].append(SegmentEntry(
                    key: corridorSegmentKey(edgeId: edge.id, segmentIndex: i),
                    sourceX: Int(round(a.x)),
                    minX: min(a.x, b.x),
                    maxX: max(a.x, b.x),
                    topY: CGFloat(a.y) + padY,
                    bottomY: CGFloat(b.y) + padY
                ))
            }
        }

        var railYs: [String: CGFloat] = [:]
        for (_, entries) in byCorridor {
            guard let first = entries.first else { continue }
            let midY = (first.topY + first.bottomY) * 0.5
            let minAllowedY = first.topY + 16
            let maxAllowedY = first.bottomY - 16

            // Group by sourceX so fan-out edges from the same parent share one clean bus rail.
            let groups = Dictionary(grouping: entries, by: \.sourceX)
            let orderedGroups = groups.values
                .map { items -> (sourceX: Int, minX: Double, maxX: Double, keys: [String]) in
                    (
                        sourceX: items[0].sourceX,
                        minX: items.map(\.minX).min() ?? 0,
                        maxX: items.map(\.maxX).max() ?? 0,
                        keys: items.map(\.key)
                    )
                }
                .sorted { $0.sourceX < $1.sourceX }

            // Assign tracks only when horizontal spans overlap.
            var trackSpans: [[(Double, Double)]] = []
            var assignedTrack: [Int] = []
            for grp in orderedGroups {
                var placed = -1
                for (tIdx, spans) in trackSpans.enumerated() {
                    let overlaps = spans.contains { !(grp.maxX < $0.0 - 4 || grp.minX > $0.1 + 4) }
                    if !overlaps {
                        placed = tIdx
                        trackSpans[tIdx].append((grp.minX, grp.maxX))
                        break
                    }
                }
                if placed == -1 {
                    placed = trackSpans.count
                    trackSpans.append([(grp.minX, grp.maxX)])
                }
                assignedTrack.append(placed)
            }

            let trackCount = max(1, trackSpans.count)
            let step: CGFloat = 7
            let totalSpan = CGFloat(trackCount - 1) * step
            for (idx, grp) in orderedGroups.enumerated() {
                let offset = CGFloat(assignedTrack[idx]) * step - totalSpan * 0.5
                let clamped = min(max(midY + offset, minAllowedY), maxAllowedY)
                for key in grp.keys {
                    railYs[key] = clamped
                }
            }
        }
        return railYs
    }

    private func addRoundedOrthogonalSegment(
        to path: inout Path,
        from a: CGPoint,
        to b: CGPoint,
        railY: CGFloat,
        cornerRadius: CGFloat
    ) {
        let dirX: CGFloat = b.x > a.x ? 1 : -1
        let maxR = min(
            cornerRadius,
            abs(b.x - a.x) * 0.5,
            max(0, railY - a.y),
            max(0, b.y - railY)
        )
        if maxR < 1 {
            path.addLine(to: CGPoint(x: a.x, y: railY))
            path.addLine(to: CGPoint(x: b.x, y: railY))
            path.addLine(to: b)
            return
        }
        path.addLine(to: CGPoint(x: a.x, y: railY - maxR))
        path.addQuadCurve(
            to: CGPoint(x: a.x + dirX * maxR, y: railY),
            control: CGPoint(x: a.x, y: railY)
        )
        path.addLine(to: CGPoint(x: b.x - dirX * maxR, y: railY))
        path.addQuadCurve(
            to: CGPoint(x: b.x, y: railY + maxR),
            control: CGPoint(x: b.x, y: railY)
        )
        path.addLine(to: b)
    }

    // MARK: - Near-Square Fixed Tile (160 × 124 pt, 3-line title) + Detail Popover

    private func tileView(_ ms: MilestoneRecord, focusedChain: Set<String>?) -> some View {
        let isHighlighted = highlightedId == ms.id
        let isSelected = selectedPopoverId == ms.id
        let isHovered = hoveredId == ms.id
        let isDimmed: Bool = {
            guard let focusedChain else { return false }
            return !focusedChain.contains(ms.id)
        }()
        let isInChain = focusedChain?.contains(ms.id) == true && focusedChain != nil

        let deps = ms.dependsOn
        let doneDepsCount = deps.filter { byId[$0]?.status.isSatisfied == true }.count
        let downstreamCount = (!ms.status.isSatisfied)
            ? (dependentsById[ms.id] ?? []).filter { !$0.status.isSatisfied }.count
            : 0
        let accentColor = nodeDotColor(ms)
        let isDone = ms.status.isSatisfied
        let isSkipped = ms.status == .skipped
        let trimmedNote = ms.note.trimmingCharacters(in: .whitespacesAndNewlines)
        let showInlineNote = (ms.status == .active || ms.status == .blocked) && !trimmedNote.isEmpty
        let linkedSubtasks: [TaskRecord] = ms.linkedTaskIds.compactMap { tid in
            appState.allTasks.first(where: { $0.id == tid })
        }
        let borderColor: Color = {
            if isSelected || isHighlighted { return PiTaskTheme.accent }
            if isInChain { return PiTaskTheme.accent.opacity(0.65) }
            if ms.status == .blocked { return PiTaskTheme.errorColor.opacity(0.65) }
            if isHovered { return accentColor.opacity(0.65) }
            if isDone { return PiTaskTheme.subtleBorder }
            if ms.status == .active { return PiTaskTheme.infoColor.opacity(0.38) }
            return PiTaskTheme.strongBorder.opacity(0.85)
        }()
        let borderWidth: CGFloat = (isSelected || isHighlighted || isInChain) ? 1.6 : 1.0

        return Button {
            selectedPopoverId = (selectedPopoverId == ms.id) ? nil : ms.id
        } label: {
            VStack(alignment: .leading, spacing: 4) {
                // Row 1: status pill + note indicator
                HStack(spacing: 4) {
                    compactStatusPill(ms)
                    Spacer(minLength: 2)
                    if !trimmedNote.isEmpty {
                        Image(systemName: "doc.text")
                            .font(.system(size: 9.5))
                            .foregroundStyle(.tertiary)
                    }
                }

                // Row 2: full-width monospaced ID (no truncation even for M-ZPN-TRANSCODE)
                Text(ms.id)
                    .font(.system(size: 10, weight: .bold, design: .monospaced))
                    .foregroundStyle(isDone ? Color.secondary.opacity(0.75) : Color.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)

                // Row 3: title
                Text(ms.title)
                    .font(.system(size: 11.5, weight: isDone ? .medium : .semibold))
                    .foregroundStyle(isDone ? Color.secondary.opacity(0.82) : Color.primary)
                    .strikethrough(isSkipped, color: .secondary.opacity(0.7))
                    .lineLimit(showInlineNote ? 2 : 3)
                    .lineSpacing(1.5)
                    .multilineTextAlignment(.leading)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .topLeading)

                // Row 3b: inline 1-2 line summary for active/blocked milestones
                if showInlineNote {
                    Text(trimmedNote)
                        .font(.system(size: 10))
                        .foregroundStyle(ms.status == .blocked ? PiTaskTheme.errorColor.opacity(0.85) : Color.secondary)
                        .lineLimit(2)
                        .lineSpacing(1.2)
                        .multilineTextAlignment(.leading)
                        .frame(maxWidth: .infinity, alignment: .topLeading)
                }

                Spacer(minLength: 0)

                // Row 3c: clickable linked subtask capsule(s)
                if !ms.linkedTaskIds.isEmpty {
                    linkedSubtaskBar(taskIds: ms.linkedTaskIds, resolved: linkedSubtasks)
                }

                // Row 3: relationship micro-bar
                HStack(spacing: 6) {
                    if !deps.isEmpty {
                        HStack(spacing: 2.5) {
                            Image(systemName: doneDepsCount == deps.count ? "checkmark.circle.fill" : "arrow.turn.down.right")
                                .font(.system(size: 8.5, weight: .semibold))
                            Text(L10n.t("前置 \(doneDepsCount)/\(deps.count)", "Pre \(doneDepsCount)/\(deps.count)"))
                                .font(.system(size: 9.5, weight: .medium).monospacedDigit())
                        }
                        .foregroundStyle(doneDepsCount == deps.count ? PiTaskTheme.okColor : PiTaskTheme.warnColor)
                    } else {
                        Text(shortTimestamp(ms.updatedAt))
                            .font(.system(size: 9.5, design: .monospaced))
                            .foregroundStyle(.tertiary)
                    }

                    Spacer(minLength: 2)

                    if downstreamCount > 0 {
                        HStack(spacing: 2) {
                            Text(L10n.t("阻塞 \(downstreamCount)", "Blocks \(downstreamCount)"))
                                .font(.system(size: 9.5, weight: .semibold).monospacedDigit())
                            Image(systemName: "arrow.down.right")
                                .font(.system(size: 8.5, weight: .bold))
                        }
                        .foregroundStyle(PiTaskTheme.errorColor.opacity(0.9))
                    }
                }
            }
            .padding(10)
            .frame(
                width: CGFloat(MilestoneDAGLayout.defaultCardWidth),
                height: CGFloat(MilestoneDAGLayout.defaultCardHeight),
                alignment: .topLeading
            )
            .background(
                RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .fill(
                        isSelected
                            ? PiTaskTheme.accent.opacity(0.08)
                            : (isDone ? PiTaskTheme.inputBackground.opacity(0.55) : PiTaskTheme.cardBackground)
                    )
            )
            .overlay(
                RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .stroke(borderColor, lineWidth: borderWidth)
            )
            .contentShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
        }
        .buttonStyle(.plain)
        .opacity(isDimmed ? 0.4 : 1.0)
        .animation(.easeOut(duration: 0.14), value: isDimmed)
        .onHover { hovering in
            if hovering {
                hoveredId = ms.id
            } else if hoveredId == ms.id {
                hoveredId = nil
            }
        }
        .popover(
            isPresented: Binding(
                get: { selectedPopoverId == ms.id },
                set: { if !$0 && selectedPopoverId == ms.id { selectedPopoverId = nil } }
            ),
            arrowEdge: .bottom
        ) {
            detailPopoverView(ms)
        }
        .id("milestone-node-\(ms.id)")
    }

    private func compactStatusPill(_ ms: MilestoneRecord) -> some View {
        let color = nodeDotColor(ms)
        let text: String = {
            switch ms.status {
            case .done: return L10n.t("已完成", "Done")
            case .skipped: return L10n.t("已跳过", "Skipped")
            case .active: return L10n.t("进行中", "Active")
            case .blocked: return L10n.t("受阻", "Blocked")
            case .pending: return ms.ready ? L10n.t("待开始", "Ready") : L10n.t("等待", "Wait")
            }
        }()
        return HStack(spacing: 3.5) {
            switch ms.status {
            case .done:
                Image(systemName: "checkmark")
                    .font(.system(size: 8.5, weight: .bold))
                    .foregroundStyle(color)
            case .skipped:
                Image(systemName: "forward.end.fill")
                    .font(.system(size: 8, weight: .bold))
                    .foregroundStyle(color)
            case .active:
                Circle()
                    .fill(color)
                    .frame(width: 5.5, height: 5.5)
            case .blocked:
                Image(systemName: "exclamationmark.circle.fill")
                    .font(.system(size: 8.5, weight: .bold))
                    .foregroundStyle(color)
            case .pending:
                if ms.ready {
                    Circle()
                        .stroke(color, lineWidth: 1.4)
                        .frame(width: 6, height: 6)
                } else {
                    Image(systemName: "clock")
                        .font(.system(size: 8.5, weight: .semibold))
                        .foregroundStyle(color)
                }
            }
            Text(text)
                .font(.system(size: 9.5, weight: .semibold))
                .foregroundStyle(color)
        }
        .padding(.horizontal, 5.5)
        .padding(.vertical, 1.5)
        .background(color.opacity(ms.status.isSatisfied ? 0.11 : 0.14), in: Capsule())
    }

    @ViewBuilder
    private func linkedSubtaskBar(taskIds: [String], resolved: [TaskRecord]) -> some View {
        if taskIds.count == 1, let tid = taskIds.first {
            let sub = resolved.first
            let statusColor = subtaskStatusColor(sub?.status)
            Button {
                appState.selectedTaskId = tid
                appState.reloadSelectedTaskContext()
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: "link")
                        .font(.system(size: 8.5, weight: .semibold))
                    Text(tid)
                        .font(.system(size: 9.5, weight: .bold, design: .monospaced))
                    if let st = sub?.status {
                        Text("· \(subtaskStatusLabel(st))")
                            .font(.system(size: 9))
                            .lineLimit(1)
                    }
                }
                .foregroundStyle(statusColor)
                .padding(.horizontal, 6)
                .padding(.vertical, 2)
                .background(statusColor.opacity(0.12), in: Capsule())
            }
            .buttonStyle(.plain)
            .help(sub.map { L10n.t("点击跳转到子任务：\($0.id) · \($0.title)", "Open subtask: \($0.id) · \($0.title)") } ?? tid)
        } else {
            let doneCount = resolved.filter { $0.status == .done || $0.status == .archived }.count
            let color: Color = (doneCount == taskIds.count) ? PiTaskTheme.okColor : PiTaskTheme.infoColor
            Button {
                let targetId = resolved.first(where: { $0.status == .active })?.id ?? taskIds[0]
                appState.selectedTaskId = targetId
                appState.reloadSelectedTaskContext()
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: "link")
                        .font(.system(size: 8.5, weight: .semibold))
                    Text(L10n.t("子任务 \(doneCount)/\(taskIds.count)", "Subtasks \(doneCount)/\(taskIds.count)"))
                        .font(.system(size: 9.5, weight: .semibold).monospacedDigit())
                }
                .foregroundStyle(color)
                .padding(.horizontal, 6)
                .padding(.vertical, 2)
                .background(color.opacity(0.12), in: Capsule())
            }
            .buttonStyle(.plain)
            .help(L10n.t("点击跳转到关联子任务，或点击卡片查看全部关联子任务", "Jump to linked subtask or open card to see all"))
        }
    }

    private func subtaskStatusColor(_ status: TaskStatus?) -> Color {
        switch status {
        case .done, .archived: return PiTaskTheme.okColor
        case .active: return PiTaskTheme.infoColor
        case .todo, .none: return .secondary
        }
    }

    private func subtaskStatusLabel(_ status: TaskStatus) -> String {
        switch status {
        case .todo: return L10n.t("待办", "Todo")
        case .active: return L10n.t("进行中", "Active")
        case .done: return L10n.t("已完成", "Done")
        case .archived: return L10n.t("已归档", "Archived")
        }
    }

    @ViewBuilder
    private func detailPopoverView(_ ms: MilestoneRecord) -> some View {
        let deps = ms.dependsOn
        let doneDepsCount = deps.filter { byId[$0]?.status.isSatisfied == true }.count
        let downstream = dependentsById[ms.id] ?? []
        let linkedSubtasks: [(String, TaskRecord?)] = ms.linkedTaskIds.map { tid in
            (tid, appState.allTasks.first(where: { $0.id == tid }))
        }

        VStack(alignment: .leading, spacing: 11) {
            HStack(spacing: 6) {
                milestoneStatusBadge(ms)
                Text(ms.id)
                    .font(.system(size: 11, weight: .bold, design: .monospaced))
                    .foregroundStyle(.secondary)
                Text(shortTimestamp(ms.updatedAt, includeTime: true))
                    .font(.system(size: 10, design: .monospaced))
                    .foregroundStyle(.tertiary)
                Spacer()
                Button {
                    selectedPopoverId = nil
                    DispatchQueue.main.async {
                        editingMilestone = ms
                    }
                } label: {
                    Label(L10n.t("编辑", "Edit"), systemImage: "pencil")
                }
                .buttonStyle(PiTaskGhostButtonStyle())

                Button(role: .destructive) {
                    selectedPopoverId = nil
                    appState.deleteMilestone(taskId: brief.task.id, milestoneId: ms.id)
                } label: {
                    Image(systemName: "trash")
                        .foregroundStyle(PiTaskTheme.errorColor)
                }
                .buttonStyle(PiTaskGhostButtonStyle())
                .help(L10n.t("删除此里程碑节点", "Delete this milestone"))
            }

            Text(ms.title)
                .font(.system(size: 13.5, weight: .semibold))
                .foregroundStyle(.primary)
                .textSelection(.enabled)

            PiTaskSegmentedBar(
                selection: Binding(
                    get: { ms.status },
                    set: { appState.updateMilestoneStatus(taskId: brief.task.id, milestoneId: ms.id, status: $0) }
                ),
                items: [
                    PiTaskSegmentedItem(MilestoneStatus.pending, title: L10n.t("待开始", "Pending")),
                    PiTaskSegmentedItem(MilestoneStatus.active, title: L10n.t("进行中", "Active")),
                    PiTaskSegmentedItem(MilestoneStatus.blocked, title: L10n.t("受阻", "Blocked")),
                    PiTaskSegmentedItem(MilestoneStatus.done, title: L10n.t("已完成", "Done")),
                    PiTaskSegmentedItem(MilestoneStatus.skipped, title: L10n.t("跳过", "Skip")),
                ],
                compact: true
            )

            if !linkedSubtasks.isEmpty {
                VStack(alignment: .leading, spacing: 5) {
                    Text(L10n.t("关联子任务（\(linkedSubtasks.count)）", "Linked Subtasks (\(linkedSubtasks.count))"))
                        .font(.system(size: 10.5, weight: .semibold))
                        .foregroundStyle(PiTaskTheme.infoColor)
                    PiTaskFlowLayout(horizontalSpacing: 5, verticalSpacing: 4) {
                        ForEach(linkedSubtasks, id: \.0) { tid, sub in
                            let color = subtaskStatusColor(sub?.status)
                            Button {
                                selectedPopoverId = nil
                                appState.selectedTaskId = tid
                                appState.reloadSelectedTaskContext()
                            } label: {
                                HStack(spacing: 4) {
                                    Image(systemName: "arrow.turn.down.right")
                                        .font(.system(size: 9, weight: .semibold))
                                        .foregroundStyle(color)
                                    Text(tid)
                                        .font(.system(size: 10, weight: .bold, design: .monospaced))
                                    if let sub {
                                        Text("· \(sub.title)")
                                            .font(.system(size: 10))
                                            .foregroundStyle(.secondary)
                                            .lineLimit(1)
                                    }
                                }
                                .padding(.horizontal, 7)
                                .padding(.vertical, 3)
                                .background(color.opacity(0.12), in: Capsule())
                                .overlay(Capsule().stroke(color.opacity(0.32), lineWidth: 1))
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
            }

            // Outcome / notes box
            VStack(alignment: .leading, spacing: 4) {
                Text(L10n.t("进展备注 / 结论", "Outcome / Notes"))
                    .font(.system(size: 10.5, weight: .medium))
                    .foregroundStyle(.secondary)
                if ms.note.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    Text(L10n.t("暂无备注（点击右上角「编辑」补充）", "No notes yet (click Edit to add)"))
                        .font(.system(size: 11.5))
                        .foregroundStyle(.tertiary)
                        .padding(8)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(PiTaskTheme.inputBackground, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                } else {
                    ScrollView {
                        Text(ms.note)
                            .font(.system(size: 12))
                            .foregroundStyle(.primary)
                            .lineSpacing(3)
                            .textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(8)
                    }
                    .frame(maxHeight: 160)
                    .background(PiTaskTheme.inputBackground, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                }
            }

            if !deps.isEmpty {
                VStack(alignment: .leading, spacing: 5) {
                    Text(L10n.t(
                        "前置依赖（\(doneDepsCount)/\(deps.count) 已完成）",
                        "Prerequisites (\(doneDepsCount)/\(deps.count) done)"
                    ))
                    .font(.system(size: 10.5, weight: .semibold))
                    .foregroundStyle(doneDepsCount == deps.count ? PiTaskTheme.okColor : PiTaskTheme.warnColor)
                    PiTaskFlowLayout(horizontalSpacing: 5, verticalSpacing: 4) {
                        ForEach(deps, id: \.self) { depId in
                            dependencyPill(id: depId, record: byId[depId], isDownstream: false) {
                                jumpToMilestone(depId)
                            }
                        }
                    }
                }
            }

            if !downstream.isEmpty {
                VStack(alignment: .leading, spacing: 5) {
                    Text(L10n.t("下游关联（\(downstream.count) 项）", "Downstream (\(downstream.count))"))
                        .font(.system(size: 10.5, weight: .semibold))
                        .foregroundStyle(.secondary)
                    PiTaskFlowLayout(horizontalSpacing: 5, verticalSpacing: 4) {
                        ForEach(downstream) { child in
                            dependencyPill(id: child.id, record: child, isDownstream: true) {
                                jumpToMilestone(child.id)
                            }
                        }
                    }
                }
            }
        }
        .padding(14)
        .frame(width: 390)
        .background(PiTaskTheme.cardBackground)
    }

    // MARK: - Dependency Pills & Jump

    private func dependencyPill(
        id: String,
        record: MilestoneRecord?,
        isDownstream: Bool,
        action: @escaping () -> Void
    ) -> some View {
        let color = record.map(nodeDotColor) ?? .secondary
        let isDone = record?.status.isSatisfied == true
        let shortTitle = record.map { t in
            let s = t.title.trimmingCharacters(in: .whitespacesAndNewlines)
            return s.count > 16 ? String(s.prefix(16)) + "…" : s
        } ?? L10n.t("未找到", "Missing")
        let iconName: String = {
            if isDownstream { return "arrow.down.right" }
            guard let rec = record else { return "questionmark.circle" }
            switch rec.status {
            case .done: return "checkmark.circle.fill"
            case .skipped: return "forward.end.fill"
            case .active: return "circle.dotted"
            case .blocked: return "exclamationmark.octagon.fill"
            case .pending: return "clock"
            }
        }()

        return Button(action: action) {
            HStack(spacing: 4) {
                Image(systemName: iconName)
                    .font(.system(size: 9.5, weight: .semibold))
                    .foregroundStyle(color)
                Text(id)
                    .font(.system(size: 10, weight: .bold, design: .monospaced))
                    .foregroundStyle(isDone ? Color.secondary : Color.primary)
                Text("· \(shortTitle)")
                    .font(.system(size: 10))
                    .foregroundStyle(.secondary)
                    .strikethrough(isDone && !isDownstream, color: .secondary.opacity(0.6))
                    .lineLimit(1)
            }
            .padding(.horizontal, 7)
            .padding(.vertical, 3)
            .background(color.opacity(isDone ? 0.08 : 0.12), in: Capsule())
            .overlay(
                Capsule().stroke(color.opacity(isDone ? 0.2 : 0.35), lineWidth: 1)
            )
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .help(record.map { "\($0.id) · \($0.title)（\(statusText($0.status))）" } ?? id)
    }

    private func jumpToMilestone(_ targetId: String) {
        guard let target = byId[targetId] else { return }
        selectedPopoverId = nil
        if isFiltering && !filteredMilestones.contains(where: { $0.id == targetId }) {
            filter = .all
            searchText = ""
        }
        if target.status == .done && !showCompletedSection {
            showCompletedSection = true
        }
        clearHighlightTask?.cancel()
        DispatchQueue.main.async {
            withAnimation(.easeInOut(duration: 0.2)) {
                highlightedId = targetId
                scrollProxy?.scrollTo("milestone-node-\(targetId)", anchor: .center)
            }
        }
        clearHighlightTask = Task { @MainActor in
            try? await Task.sleep(nanoseconds: 1_800_000_000)
            if !Task.isCancelled, highlightedId == targetId {
                withAnimation(.easeOut(duration: 0.25)) {
                    highlightedId = nil
                }
            }
        }
    }

    private func filterChip(_ title: String, count: Int, color: Color, isSelected: Bool) -> some View {
        HStack(spacing: 4) {
            Text(title)
                .font(.system(size: 11, weight: isSelected ? .semibold : .medium))
            Text("\(count)")
                .font(.system(size: 10, weight: .semibold).monospacedDigit())
                .padding(.horizontal, 4.5)
                .padding(.vertical, 0.5)
                .background((isSelected ? color : Color.secondary).opacity(0.18), in: Capsule())
        }
        .foregroundStyle(isSelected ? color : .secondary)
        .padding(.horizontal, 8)
        .padding(.vertical, 4)
        .background(
            RoundedRectangle(cornerRadius: 6, style: .continuous)
                .fill(isSelected ? color.opacity(0.13) : PiTaskTheme.inputBackground)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 6, style: .continuous)
                .stroke(isSelected ? color.opacity(0.4) : PiTaskTheme.subtleBorder, lineWidth: 1)
        )
        .contentShape(Rectangle())
    }

    private func nodeDotColor(_ ms: MilestoneRecord) -> Color {
        switch ms.status {
        case .done: return PiTaskTheme.okColor
        case .skipped: return Color.secondary
        case .active: return PiTaskTheme.infoColor
        case .blocked: return PiTaskTheme.errorColor
        case .pending: return ms.ready ? PiTaskModuleAccent.task.color : PiTaskTheme.warnColor
        }
    }

    private func statusText(_ status: MilestoneStatus) -> String {
        switch status {
        case .pending: return L10n.t("待开始", "Pending")
        case .active: return L10n.t("进行中", "Active")
        case .blocked: return L10n.t("受阻", "Blocked")
        case .done: return L10n.t("已完成", "Done")
        case .skipped: return L10n.t("已跳过", "Skipped")
        }
    }

    private func milestoneStatusBadge(_ ms: MilestoneRecord) -> some View {
        switch ms.status {
        case .done:
            return PiTaskStatusBadge(L10n.t("已完成", "Done"), tone: .ok, showDot: true)
        case .skipped:
            return PiTaskStatusBadge(L10n.t("已跳过", "Skipped"), tone: .neutral)
        case .active:
            return PiTaskStatusBadge(L10n.t("进行中", "Active"), tone: .info, showDot: true)
        case .blocked:
            return PiTaskStatusBadge(L10n.t("受阻", "Blocked"), tone: .error, showDot: true)
        case .pending:
            return PiTaskStatusBadge(
                ms.ready ? L10n.t("待开始", "Ready") : L10n.t("等待前置", "Waiting"),
                tone: ms.ready ? .tinted(PiTaskModuleAccent.task.color) : .warn
            )
        }
    }

    private func shortTimestamp(_ iso: String, includeTime: Bool = false) -> String {
        guard iso.count >= 10 else { return "" }
        let start = iso.index(iso.startIndex, offsetBy: 5)
        let dateEnd = iso.index(iso.startIndex, offsetBy: 10)
        let md = String(iso[start..<dateEnd])
        guard includeTime, iso.count >= 16 else { return md }
        let tStart = iso.index(iso.startIndex, offsetBy: 11)
        let tEnd = iso.index(iso.startIndex, offsetBy: 16)
        return "\(md) \(iso[tStart..<tEnd])"
    }
}

// MARK: - Unified Create / Edit Milestone Sheet (with cycle-safe dependency picker)

struct MilestoneEditorSheetView: View {
    @Bindable var appState: PiTaskAppState
    @Environment(\.dismiss) private var dismiss

    let taskId: String
    let allMilestones: [MilestoneRecord]
    let editing: MilestoneRecord?

    @State private var title: String
    @State private var status: MilestoneStatus
    @State private var note: String
    @State private var selectedDeps: Set<String>
    @State private var depFilter = ""

    init(
        appState: PiTaskAppState,
        taskId: String,
        allMilestones: [MilestoneRecord],
        editing: MilestoneRecord? = nil
    ) {
        self.appState = appState
        self.taskId = taskId
        self.allMilestones = allMilestones
        self.editing = editing
        self._title = State(initialValue: editing?.title ?? "")
        self._status = State(initialValue: editing?.status ?? .pending)
        self._note = State(initialValue: editing?.note ?? "")
        self._selectedDeps = State(initialValue: Set(editing?.dependsOn ?? []))
    }

    /// Excludes `self` and any milestone that transitively depends on `self` (cycle prevention).
    private var eligibleDependencies: [MilestoneRecord] {
        var blocked = Set<String>()
        if let editingId = editing?.id {
            var dependents: [String: [String]] = [:]
            for m in allMilestones {
                for d in m.dependsOn {
                    dependents[d, default: []].append(m.id)
                }
            }
            var stack = [editingId]
            while let cur = stack.popLast() {
                guard blocked.insert(cur).inserted else { continue }
                stack.append(contentsOf: dependents[cur] ?? [])
            }
        }
        let q = depFilter.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return allMilestones.filter { ms in
            guard !blocked.contains(ms.id) else { return false }
            guard !q.isEmpty else { return true }
            return ms.id.lowercased().contains(q) || ms.title.lowercased().contains(q)
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 8) {
                Text(editing == nil ? L10n.t("新增里程碑", "Add Milestone") : L10n.t("编辑里程碑", "Edit Milestone"))
                    .font(.system(size: 15, weight: .semibold))
                PiTaskStatusBadge(editing?.id ?? taskId, tone: .tinted(PiTaskModuleAccent.task.color))
                Spacer()
            }

            PiTaskFormField(L10n.t("里程碑标题", "Title")) {
                PiTaskTextField(
                    L10n.t("例如：完成正式库索引构建并验证预演延迟", "e.g. Build prod index & verify query latency"),
                    text: $title
                )
            }

            PiTaskFormField(L10n.t("状态", "Status")) {
                PiTaskSegmentedBar(
                    selection: $status,
                    items: editing == nil ? [
                        PiTaskSegmentedItem(MilestoneStatus.pending, title: L10n.t("待开始", "Pending")),
                        PiTaskSegmentedItem(MilestoneStatus.active, title: L10n.t("进行中", "Active")),
                        PiTaskSegmentedItem(MilestoneStatus.blocked, title: L10n.t("受阻", "Blocked")),
                    ] : [
                        PiTaskSegmentedItem(MilestoneStatus.pending, title: L10n.t("待开始", "Pending")),
                        PiTaskSegmentedItem(MilestoneStatus.active, title: L10n.t("进行中", "Active")),
                        PiTaskSegmentedItem(MilestoneStatus.blocked, title: L10n.t("受阻", "Blocked")),
                        PiTaskSegmentedItem(MilestoneStatus.done, title: L10n.t("已完成", "Done")),
                        PiTaskSegmentedItem(MilestoneStatus.skipped, title: L10n.t("跳过", "Skip")),
                    ],
                    compact: true
                )
            }

            PiTaskFormField(L10n.t("结论 / 进展备注", "Outcome / Notes")) {
                TextEditor(text: $note)
                    .font(.system(size: 12))
                    .scrollContentBackground(.hidden)
                    .padding(6)
                    .frame(height: 82)
                    .background(
                        RoundedRectangle(cornerRadius: 7, style: .continuous)
                            .fill(PiTaskTheme.inputBackground)
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 7, style: .continuous)
                            .stroke(PiTaskTheme.strongBorder, lineWidth: 1)
                    )
            }

            if !allMilestones.isEmpty {
                let candidates = eligibleDependencies
                PiTaskFormField(L10n.t(
                    "前置依赖（已选 \(selectedDeps.count) 项，自动排除可能成环的节点）",
                    "Prerequisites (\(selectedDeps.count) selected, cycle-safe)"
                )) {
                    VStack(alignment: .leading, spacing: 6) {
                        if allMilestones.count > 6 {
                            PiTaskSearchField(L10n.t("筛选候选里程碑…", "Filter milestones…"), text: $depFilter)
                        }
                        if candidates.isEmpty {
                            Text(L10n.t("无可选前置里程碑", "No eligible prerequisites"))
                                .font(.system(size: 11.5))
                                .foregroundStyle(.tertiary)
                                .padding(.vertical, 6)
                        } else {
                            ScrollView {
                                VStack(alignment: .leading, spacing: 4) {
                                    ForEach(candidates) { ms in
                                        let isChecked = selectedDeps.contains(ms.id)
                                        Button {
                                            if isChecked {
                                                selectedDeps.remove(ms.id)
                                            } else {
                                                selectedDeps.insert(ms.id)
                                            }
                                        } label: {
                                            HStack(spacing: 7) {
                                                Image(systemName: isChecked ? "checkmark.square.fill" : "square")
                                                    .font(.system(size: 12.5))
                                                    .foregroundStyle(isChecked ? PiTaskTheme.accent : .secondary)
                                                Text(ms.id)
                                                    .font(.system(size: 10.5, weight: .bold, design: .monospaced))
                                                    .foregroundStyle(.secondary)
                                                Text(ms.title)
                                                    .font(.system(size: 12))
                                                    .foregroundStyle(.primary)
                                                    .lineLimit(1)
                                                Spacer()
                                            }
                                            .padding(.horizontal, 8)
                                            .padding(.vertical, 5)
                                            .background(
                                                RoundedRectangle(cornerRadius: 6, style: .continuous)
                                                    .fill(isChecked ? PiTaskTheme.accent.opacity(0.1) : PiTaskTheme.inputBackground.opacity(0.6))
                                            )
                                            .contentShape(Rectangle())
                                        }
                                        .buttonStyle(.plain)
                                    }
                                }
                            }
                            .frame(maxHeight: 150)
                        }
                    }
                }
            }

            HStack {
                Spacer()
                Button(L10n.t("取消", "Cancel")) { dismiss() }
                    .buttonStyle(PiTaskGhostButtonStyle())
                    .keyboardShortcut(.cancelAction)
                Button(editing == nil ? L10n.t("创建", "Create") : L10n.t("保存", "Save")) {
                    let deps = selectedDeps.sorted()
                    if let editing {
                        if appState.updateMilestone(
                            taskId: taskId,
                            milestoneId: editing.id,
                            title: title,
                            status: status,
                            note: note,
                            dependsOn: deps
                        ) {
                            dismiss()
                        }
                    } else {
                        appState.addMilestone(
                            taskId: taskId,
                            title: title,
                            status: status,
                            dependsOn: deps,
                            note: note
                        )
                        dismiss()
                    }
                }
                .buttonStyle(PiTaskPrimaryButtonStyle(accent: PiTaskModuleAccent.task.color))
                .disabled(title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(width: 480)
        .background(PiTaskTheme.cardBackground)
    }
}
