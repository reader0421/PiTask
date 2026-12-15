import AppKit
import PiTaskCore
import PiTaskDesignSystem
import SwiftUI

private enum UsageBreakdownTab: String, CaseIterable, Identifiable {
    case daily
    case model
    case project
    case task

    var id: String { rawValue }
    var label: String {
        switch self {
        case .daily: return L10n.t("按天", "By Day")
        case .model: return L10n.t("按模型", "By Model")
        case .project: return L10n.t("按项目", "By Project")
        case .task: return L10n.t("按任务", "By Task")
        }
    }
}

private enum UsageRangeOption: Int, CaseIterable, Identifiable {
    case days30 = 30
    case days90 = 90
    case days180 = 180
    case all = 0

    var id: Int { rawValue }
    var label: String {
        switch self {
        case .days30: return L10n.t("近 30 天", "30d")
        case .days90: return L10n.t("近 90 天", "90d")
        case .days180: return L10n.t("近半年", "180d")
        case .all: return L10n.t("全部", "All")
        }
    }
}

struct TokenUsageWindowView: View {
    @Bindable var appState: PiTaskAppState
    @Environment(\.openWindow) private var openWindow

    @State private var report: TokenUsageReport = .empty
    @State private var isLoading = false
    @State private var range: UsageRangeOption = .all
    @State private var breakdownTab: UsageBreakdownTab = .daily
    @State private var selectedDate: String?
    @State private var hoveredDate: String?

    var body: some View {
        VStack(spacing: 0) {
            PiTaskWindowHeader(
                title: L10n.t("Token 用量统计", "Token Usage"),
                subtitle: L10n.t("纯 Token 消耗与活跃度统计 · 按天 / 模型 / 项目 / 任务", "Local token usage & activity heatmap · By Day / Model / Project / Task"),
                module: .task
            ) {
                HStack(spacing: 8) {
                    PiTaskSegmentedBar(
                        selection: $range,
                        items: UsageRangeOption.allCases.map { PiTaskSegmentedItem($0, title: $0.label) },
                        compact: true
                    )
                    Button {
                        reloadUsage()
                    } label: {
                        Label(L10n.t("刷新", "Refresh"), systemImage: "arrow.clockwise")
                    }
                    .buttonStyle(PiTaskGhostButtonStyle())
                    .keyboardShortcut("r", modifiers: .command)
                }
            }

            if isLoading && report.totalTokens == 0 {
                VStack(spacing: 10) {
                    ProgressView()
                    Text(L10n.t("正在聚合本地会话 Token 记录…", "Aggregating local token usage…"))
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 14) {
                        summaryKPIStrip
                        heatmapCard
                        breakdownCard
                    }
                    .padding(16)
                }
            }
        }
        .background(PiTaskTheme.canvasBackground)
        .frame(minWidth: 920, minHeight: 620)
        .onAppear { reloadUsage() }
        .onChange(of: range) { _, _ in
            selectedDate = nil
            reloadUsage()
        }
    }

    // MARK: - KPI Strip

    private var summaryKPIStrip: some View {
        HStack(spacing: 10) {
            kpiCard(
                title: L10n.t("总 Tokens", "Total Tokens"),
                value: formatCompact(report.totalTokens),
                subtitle: L10n.t("\(formatInt(report.totalTurns)) 轮请求", "\(formatInt(report.totalTurns)) turns"),
                accent: PiTaskTheme.accent
            )
            kpiCard(
                title: L10n.t("新输入 / 输出", "Input / Output"),
                value: "\(formatCompact(report.totalInput)) / \(formatCompact(report.totalOutput))",
                subtitle: L10n.t("不含缓存读取", "Excl. cache reads"),
                accent: PiTaskModuleAccent.task.color
            )
            kpiCard(
                title: L10n.t("缓存读取", "Cache Read"),
                value: formatCompact(report.totalCacheRead),
                subtitle: String(format: L10n.t("命中率 %.1f%%", "Hit rate %.1f%%"), report.cacheHitRate * 100),
                accent: PiTaskTheme.okColor
            )
            kpiCard(
                title: L10n.t("活跃天数", "Active Days"),
                value: L10n.t("\(report.activeDays) 天", "\(report.activeDays)d"),
                subtitle: L10n.t("当前连续 \(report.currentStreak) 天 · 最长 \(report.longestStreak) 天", "Streak \(report.currentStreak)d · Best \(report.longestStreak)d"),
                accent: PiTaskTheme.warnColor
            )
        }
    }

    private func kpiCard(title: String, value: String, subtitle: String, accent: Color) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title)
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(.secondary)
            Text(value)
                .font(.system(size: 18, weight: .bold, design: .monospaced))
                .foregroundStyle(.primary)
                .lineLimit(1)
                .minimumScaleFactor(0.8)
            Text(subtitle)
                .font(.system(size: 11))
                .foregroundStyle(.tertiary)
                .lineLimit(1)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .pitaskCard(padding: 12)
        .overlay(alignment: .topLeading) {
            RoundedRectangle(cornerRadius: 2)
                .fill(accent.opacity(0.65))
                .frame(width: 24, height: 2.5)
                .padding(.top, 1)
                .padding(.leading, 12)
        }
    }

    // MARK: - GitHub-style Contribution Heatmap

    private var heatmapCard: some View {
        let dailyByDate = Dictionary(uniqueKeysWithValues: report.daily.map { ($0.date, $0) })
        let inspectedKey = hoveredDate ?? selectedDate
        let inspectedDay = inspectedKey.flatMap { dailyByDate[$0] }

        return VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                PiTaskSectionLabel(L10n.t("每日 Token 活跃网格（近 52 周）", "Daily Token Activity (Last 52 Weeks)"))
                Spacer()
                if let inspectedKey {
                    if let d = inspectedDay {
                        HStack(spacing: 8) {
                            Text(d.date)
                                .fontWeight(.semibold)
                            Text(L10n.t("总计 \(formatCompact(d.total))", "Total \(formatCompact(d.total))"))
                                .foregroundStyle(PiTaskTheme.okColor)
                            Text("In \(formatCompact(d.input)) · Cache \(formatCompact(d.cacheRead)) · Out \(formatCompact(d.output)) · \(d.turns)t")
                                .foregroundStyle(.secondary)
                        }
                        .font(.system(size: 11, design: .monospaced))
                    } else {
                        Text(L10n.t("\(inspectedKey) · 无消耗", "\(inspectedKey) · 0 tokens"))
                            .font(.system(size: 11, design: .monospaced))
                            .foregroundStyle(.tertiary)
                    }
                } else {
                    HStack(spacing: 4) {
                        Text(L10n.t("少", "Less"))
                            .font(.system(size: 10))
                            .foregroundStyle(.tertiary)
                        ForEach(0..<5, id: \.self) { level in
                            RoundedRectangle(cornerRadius: 2.5, style: .continuous)
                                .fill(heatmapColor(level: level))
                                .frame(width: 11, height: 11)
                        }
                        Text(L10n.t("多", "More"))
                            .font(.system(size: 10))
                            .foregroundStyle(.tertiary)
                    }
                }
            }

            ContributionHeatmapGrid(
                dailyByDate: dailyByDate,
                selectedDate: $selectedDate,
                hoveredDate: $hoveredDate
            )
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .pitaskCard(padding: 14)
    }

    // MARK: - Breakdown Table

    private var breakdownCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                PiTaskSegmentedBar(
                    selection: $breakdownTab,
                    items: UsageBreakdownTab.allCases.map { PiTaskSegmentedItem($0, title: $0.label) },
                    compact: true
                )
                Spacer()
                Text(L10n.t("按总 Token 降序（日期按最近降序）", "Sorted by total tokens (days newest first)"))
                    .font(.system(size: 11))
                    .foregroundStyle(.tertiary)
            }

            Divider()

            switch breakdownTab {
            case .daily:
                dailyBreakdownList
            case .model:
                modelBreakdownList
            case .project:
                projectBreakdownList
            case .task:
                taskBreakdownList
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .pitaskCard(padding: 14)
    }

    @ViewBuilder
    private var dailyBreakdownList: some View {
        let rows = report.daily.reversed()
        let maxTotal = max(1, report.daily.map(\.total).max() ?? 1)
        if rows.isEmpty {
            emptyBreakdownHint
        } else {
            VStack(spacing: 0) {
                breakdownHeader(firstCol: L10n.t("日期", "Date"))
                ForEach(Array(rows)) { d in
                    let isSelected = selectedDate == d.date
                    breakdownRow(
                        label: d.date,
                        sublabel: nil,
                        ratio: Double(d.total) / Double(maxTotal),
                        total: d.total,
                        input: d.input,
                        cacheRead: d.cacheRead,
                        output: d.output,
                        turns: d.turns,
                        barColor: PiTaskTheme.okColor,
                        highlighted: isSelected
                    )
                    .contentShape(Rectangle())
                    .onTapGesture {
                        selectedDate = (selectedDate == d.date) ? nil : d.date
                    }
                }
            }
        }
    }

    @ViewBuilder
    private var modelBreakdownList: some View {
        let maxTotal = max(1, report.byModel.first?.total ?? 1)
        if report.byModel.isEmpty {
            emptyBreakdownHint
        } else {
            VStack(spacing: 0) {
                breakdownHeader(firstCol: L10n.t("模型", "Model"))
                ForEach(report.byModel) { m in
                    breakdownRow(
                        label: m.model,
                        sublabel: m.provider,
                        ratio: Double(m.total) / Double(maxTotal),
                        total: m.total,
                        input: m.input,
                        cacheRead: m.cacheRead,
                        output: m.output,
                        turns: m.turns,
                        barColor: PiTaskTheme.accent,
                        highlighted: false
                    )
                }
            }
        }
    }

    @ViewBuilder
    private var projectBreakdownList: some View {
        let maxTotal = max(1, report.byProject.first?.total ?? 1)
        if report.byProject.isEmpty {
            emptyBreakdownHint
        } else {
            VStack(spacing: 0) {
                breakdownHeader(firstCol: L10n.t("项目", "Project"))
                ForEach(report.byProject) { p in
                    let title = p.projectName.isEmpty
                        ? L10n.t("未归属项目 / 临时会话", "Unassigned / Temporary")
                        : p.projectName
                    breakdownRow(
                        label: title,
                        sublabel: L10n.t("\(p.taskCount) 个任务", "\(p.taskCount) tasks"),
                        ratio: Double(p.total) / Double(maxTotal),
                        total: p.total,
                        input: p.input,
                        cacheRead: p.cacheRead,
                        output: p.output,
                        turns: p.turns,
                        barColor: PiTaskModuleAccent.project.color,
                        highlighted: false
                    )
                }
            }
        }
    }

    @ViewBuilder
    private var taskBreakdownList: some View {
        let maxTotal = max(1, report.byTask.first?.total ?? 1)
        if report.byTask.isEmpty {
            emptyBreakdownHint
        } else {
            VStack(spacing: 0) {
                breakdownHeader(firstCol: L10n.t("任务 / 会话", "Task / Session"))
                ForEach(report.byTask.prefix(60)) { t in
                    let title = taskDisplayTitle(t.taskId)
                    Button {
                        appState.selectedTaskId = t.taskId
                        openWindow(id: "task-workspace")
                        NSApp.activate(ignoringOtherApps: true)
                    } label: {
                        breakdownRow(
                            label: title,
                            sublabel: t.taskId,
                            ratio: Double(t.total) / Double(maxTotal),
                            total: t.total,
                            input: t.input,
                            cacheRead: t.cacheRead,
                            output: t.output,
                            turns: t.turns,
                            barColor: PiTaskModuleAccent.task.color,
                            highlighted: false
                        )
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
            }
        }
    }

    private var emptyBreakdownHint: some View {
        Text(L10n.t("所选时间范围内暂无 Token 消耗记录。", "No token usage recorded in this range."))
            .font(.callout)
            .foregroundStyle(.secondary)
            .padding(.vertical, 24)
            .frame(maxWidth: .infinity)
    }

    private func breakdownHeader(firstCol: String) -> some View {
        HStack(spacing: 10) {
            Text(firstCol).frame(width: 240, alignment: .leading)
            Text(L10n.t("占比", "Share")).frame(maxWidth: .infinity, alignment: .leading)
            Text("Total").frame(width: 78, alignment: .trailing)
            Text("Input").frame(width: 72, alignment: .trailing)
            Text("Cache Read").frame(width: 82, alignment: .trailing)
            Text("Output").frame(width: 68, alignment: .trailing)
            Text(L10n.t("轮次", "Turns")).frame(width: 56, alignment: .trailing)
        }
        .font(.system(size: 11, weight: .semibold))
        .foregroundStyle(.secondary)
        .padding(.horizontal, 8)
        .padding(.vertical, 6)
    }

    private func breakdownRow(
        label: String,
        sublabel: String?,
        ratio: Double,
        total: Int64,
        input: Int64,
        cacheRead: Int64,
        output: Int64,
        turns: Int,
        barColor: Color,
        highlighted: Bool
    ) -> some View {
        VStack(spacing: 0) {
            Rectangle().fill(PiTaskTheme.subtleBorder).frame(height: 1)
            HStack(spacing: 10) {
                VStack(alignment: .leading, spacing: 1) {
                    Text(label)
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    if let sublabel, !sublabel.isEmpty {
                        Text(sublabel)
                            .font(.system(size: 10, design: .monospaced))
                            .foregroundStyle(.tertiary)
                            .lineLimit(1)
                    }
                }
                .frame(width: 240, alignment: .leading)

                GeometryReader { geo in
                    ZStack(alignment: .leading) {
                        RoundedRectangle(cornerRadius: 3, style: .continuous)
                            .fill(PiTaskTheme.inputBackground)
                            .frame(height: 7)
                        RoundedRectangle(cornerRadius: 3, style: .continuous)
                            .fill(barColor.opacity(0.75))
                            .frame(width: max(3, geo.size.width * min(1, max(0, ratio))), height: 7)
                    }
                    .frame(maxHeight: .infinity, alignment: .center)
                }
                .frame(maxWidth: .infinity, minHeight: 20, maxHeight: 20)

                Text(formatCompact(total))
                    .font(.system(size: 11.5, weight: .semibold, design: .monospaced))
                    .frame(width: 78, alignment: .trailing)
                Text(formatCompact(input))
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundStyle(.secondary)
                    .frame(width: 72, alignment: .trailing)
                Text(formatCompact(cacheRead))
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundStyle(.secondary)
                    .frame(width: 82, alignment: .trailing)
                Text(formatCompact(output))
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundStyle(.secondary)
                    .frame(width: 68, alignment: .trailing)
                Text(formatInt(turns))
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundStyle(.tertiary)
                    .frame(width: 56, alignment: .trailing)
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 6)
            .background(highlighted ? PiTaskTheme.accent.opacity(0.10) : Color.clear)
        }
    }

    // MARK: - Helpers

    private func reloadUsage() {
        isLoading = true
        let paths = appState.env.paths
        let daysParam: Int? = range == .all ? nil : range.rawValue
        let taskProjectMap = Dictionary(uniqueKeysWithValues: appState.allTasks.map { ($0.id, $0.projectId) })
        var mutableNames: [String: String] = [:]
        for p in appState.projects {
            mutableNames[p.id] = p.name
            mutableNames[p.slug] = p.name
        }
        let projectNames = mutableNames
        Task {
            let computed = await Task.detached(priority: .userInitiated) {
                TokenUsageAggregator.aggregate(
                    paths: paths,
                    taskProjectMap: taskProjectMap,
                    projectNames: projectNames,
                    days: daysParam
                )
            }.value
            report = computed
            isLoading = false
        }
    }

    private func taskDisplayTitle(_ taskId: String) -> String {
        if let t = appState.allTasks.first(where: { $0.id == taskId }) {
            return t.title
        }
        if let s = appState.temporarySessions.first(where: { $0.id == taskId }) {
            return s.title.isEmpty ? L10n.t("临时会话", "Temporary Session") : s.title
        }
        return taskId
    }

    private func formatCompact(_ value: Int64) -> String {
        let absVal = Double(value)
        if absVal >= 1_000_000_000 { return String(format: "%.2fB", absVal / 1_000_000_000) }
        if absVal >= 1_000_000 { return String(format: "%.2fM", absVal / 1_000_000) }
        if absVal >= 1_000 { return String(format: "%.1fK", absVal / 1_000) }
        return "\(value)"
    }

    private func formatInt(_ value: Int) -> String {
        let nf = NumberFormatter()
        nf.numberStyle = .decimal
        return nf.string(from: NSNumber(value: value)) ?? "\(value)"
    }
}

// MARK: - GitHub-Style 52-Week Contribution Grid

private struct ContributionHeatmapGrid: View {
    let dailyByDate: [String: DailyTokenUsage]
    @Binding var selectedDate: String?
    @Binding var hoveredDate: String?

    private let weeksCount = 52
    private let cellSize: CGFloat = 12
    private let cellGap: CGFloat = 3

    private struct DayCell: Identifiable {
        let id: String      // YYYY-MM-DD
        let date: Date
        let tokens: Int64
        let isFuture: Bool
    }

    private var gridModel: (weeks: [[DayCell]], monthLabels: [(weekIndex: Int, label: String)], thresholds: [Int64]) {
        var cal = Calendar.current
        cal.firstWeekday = 2 // Monday
        let today = cal.startOfDay(for: Date())

        // Align end to Sunday of the current week so columns are complete Mon..Sun
        let weekday = cal.component(.weekday, from: today) // 1=Sun, 2=Mon..7=Sat
        let daysFromMonday = (weekday + 5) % 7
        let currentWeekMonday = cal.date(byAdding: .day, value: -daysFromMonday, to: today) ?? today
        let startMonday = cal.date(byAdding: .weekOfYear, value: -(weeksCount - 1), to: currentWeekMonday) ?? currentWeekMonday

        let keyFormatter = DateFormatter()
        keyFormatter.calendar = cal
        keyFormatter.locale = Locale(identifier: "en_US_POSIX")
        keyFormatter.dateFormat = "yyyy-MM-dd"

        let monthFormatter = DateFormatter()
        monthFormatter.calendar = cal
        monthFormatter.locale = Locale.current
        monthFormatter.dateFormat = "MMM"

        var weeks: [[DayCell]] = []
        var monthLabels: [(Int, String)] = []
        var lastMonth = -1
        var nonZeroTotals: [Int64] = []

        for w in 0..<weeksCount {
            var col: [DayCell] = []
            for d in 0..<7 {
                let offset = w * 7 + d
                let dt = cal.date(byAdding: .day, value: offset, to: startMonday) ?? startMonday
                let key = keyFormatter.string(from: dt)
                let isFuture = dt > today
                let tokens = isFuture ? 0 : (dailyByDate[key]?.total ?? 0)
                if tokens > 0 { nonZeroTotals.append(tokens) }
                col.append(DayCell(id: key, date: dt, tokens: tokens, isFuture: isFuture))
                if d == 0 {
                    let m = cal.component(.month, from: dt)
                    if m != lastMonth {
                        monthLabels.append((w, monthFormatter.string(from: dt)))
                        lastMonth = m
                    }
                }
            }
            weeks.append(col)
        }

        // Dynamic quartile thresholds for 4 non-zero intensity buckets
        let sorted = nonZeroTotals.sorted()
        let thresholds: [Int64]
        if sorted.isEmpty {
            thresholds = [1, 2, 3]
        } else {
            func pct(_ p: Double) -> Int64 {
                let idx = min(sorted.count - 1, max(0, Int(Double(sorted.count - 1) * p)))
                return sorted[idx]
            }
            thresholds = [pct(0.25), pct(0.55), pct(0.85)]
        }
        return (weeks, monthLabels, thresholds)
    }

    private func intensityLevel(for tokens: Int64, thresholds: [Int64]) -> Int {
        guard tokens > 0 else { return 0 }
        if tokens <= thresholds[0] { return 1 }
        if tokens <= thresholds[1] { return 2 }
        if tokens <= thresholds[2] { return 3 }
        return 4
    }

    var body: some View {
        let model = gridModel
        let colStep = cellSize + cellGap

        ScrollView(.horizontal, showsIndicators: false) {
            VStack(alignment: .leading, spacing: 4) {
                // Month header row
                ZStack(alignment: .leading) {
                    Color.clear.frame(width: 26 + CGFloat(weeksCount) * colStep, height: 14)
                    ForEach(model.monthLabels, id: \.weekIndex) { item in
                        Text(item.label)
                            .font(.system(size: 10))
                            .foregroundStyle(.tertiary)
                            .offset(x: 26 + CGFloat(item.weekIndex) * colStep)
                    }
                }

                HStack(alignment: .top, spacing: 4) {
                    // Weekday labels (Mon / Wed / Fri)
                    VStack(alignment: .trailing, spacing: cellGap) {
                        ForEach(0..<7, id: \.self) { row in
                            let label: String = {
                                switch row {
                                case 0: return L10n.t("一", "M")
                                case 2: return L10n.t("三", "W")
                                case 4: return L10n.t("五", "F")
                                default: return ""
                                }
                            }()
                            Text(label)
                                .font(.system(size: 9.5))
                                .foregroundStyle(.tertiary)
                                .frame(width: 22, height: cellSize, alignment: .trailing)
                        }
                    }

                    // 52 week columns
                    HStack(spacing: cellGap) {
                        ForEach(0..<model.weeks.count, id: \.self) { w in
                            VStack(spacing: cellGap) {
                                ForEach(model.weeks[w]) { cell in
                                    let lvl = cell.isFuture ? -1 : intensityLevel(for: cell.tokens, thresholds: model.thresholds)
                                    let isSelected = selectedDate == cell.id
                                    let isHovered = hoveredDate == cell.id
                                    RoundedRectangle(cornerRadius: 2.5, style: .continuous)
                                        .fill(lvl < 0 ? Color.clear : heatmapColor(level: lvl))
                                        .overlay {
                                            if !cell.isFuture {
                                                RoundedRectangle(cornerRadius: 2.5, style: .continuous)
                                                    .stroke(
                                                        isSelected ? PiTaskTheme.accent : (isHovered ? Color.primary.opacity(0.45) : PiTaskTheme.subtleBorder.opacity(lvl == 0 ? 0.6 : 0)),
                                                        lineWidth: isSelected ? 1.5 : 0.75
                                                    )
                                            }
                                        }
                                        .frame(width: cellSize, height: cellSize)
                                        .onHover { hovering in
                                            guard !cell.isFuture else { return }
                                            if hovering {
                                                hoveredDate = cell.id
                                            } else if hoveredDate == cell.id {
                                                hoveredDate = nil
                                            }
                                        }
                                        .onTapGesture {
                                            guard !cell.isFuture else { return }
                                            selectedDate = (selectedDate == cell.id) ? nil : cell.id
                                        }
                                }
                            }
                        }
                    }
                }
            }
            .padding(.vertical, 2)
        }
    }
}

private func heatmapColor(level: Int) -> Color {
    switch level {
    case 1: return PiTaskTheme.okColor.opacity(0.26)
    case 2: return PiTaskTheme.okColor.opacity(0.50)
    case 3: return PiTaskTheme.okColor.opacity(0.76)
    case 4: return PiTaskTheme.okColor
    default: return PiTaskTheme.inputBackground
    }
}
