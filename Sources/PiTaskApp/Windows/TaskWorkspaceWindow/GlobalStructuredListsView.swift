import PiTaskCore
import PiTaskDesignSystem
import SwiftUI

private enum ListFilterMode: String, CaseIterable, Hashable {
    case active
    case archived
    case all
}

/// Global Structured Lists Browser View (ported from Workbench ListsTabView + StructuredListDetailView).
struct GlobalStructuredListsView: View {
    @Bindable var appState: PiTaskAppState
    let onJumpToTask: (String) -> Void

    @State private var browserData = ListBrowserData()
    @State private var selectedListID: Int64?
    @State private var filterMode: ListFilterMode = .active
    @State private var searchText = ""
    @State private var groupByField = ""

    private var activeCount: Int {
        appState.allLists.filter { $0.list.state == .active }.count
    }

    private var archivedCount: Int {
        appState.allLists.filter { $0.list.state == .archived }.count
    }

    private var displayedLists: [GlobalListSummary] {
        switch filterMode {
        case .active:
            return appState.allLists.filter { $0.list.state == .active }
        case .archived:
            return appState.allLists.filter { $0.list.state == .archived }
        case .all:
            return appState.allLists
        }
    }

    private var selectedSummary: GlobalListSummary? {
        if let selectedListID, let match = displayedLists.first(where: { $0.id == selectedListID }) {
            return match
        }
        return displayedLists.first
    }

    var body: some View {
        PiTaskSplitLayout(sidebarWidth: 280, minSidebarWidth: 220, maxSidebarWidth: 380) {
            VStack(spacing: 0) {
                PiTaskSegmentedBar(
                    selection: $filterMode,
                    items: [
                        PiTaskSegmentedItem(ListFilterMode.active, title: L10n.t("活跃", "Active"), badge: activeCount > 0 ? "\(activeCount)" : nil),
                        PiTaskSegmentedItem(ListFilterMode.archived, title: L10n.t("已归档", "Archived"), badge: archivedCount > 0 ? "\(archivedCount)" : nil),
                        PiTaskSegmentedItem(ListFilterMode.all, title: L10n.t("全部", "All"), badge: "\(appState.allLists.count)"),
                    ],
                    compact: true
                )
                .padding(.horizontal, 10)
                .padding(.vertical, 8)

                Rectangle().fill(PiTaskTheme.subtleBorder).frame(height: 1)

                if displayedLists.isEmpty {
                    PiTaskEmptyState(
                        icon: "tablecells",
                        title: filterMode == .archived
                            ? L10n.t("暂无已归档清单", "No Archived Lists")
                            : L10n.t("暂无活跃结构化清单", "No Active Structured Lists"),
                        subtitle: L10n.t("可通过对话中的 `pitask_list` 或 `pitask list create` 创建强类型宽表清单。", "Create typed wide-table lists via `pitask_list` or `pitask list create`."),
                        accent: PiTaskModuleAccent.task.color
                    )
                } else {
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 3) {
                            ForEach(displayedLists) { item in
                                Button {
                                    selectedListID = item.id
                                    searchText = ""
                                    groupByField = ""
                                } label: {
                                    VStack(alignment: .leading, spacing: 3) {
                                        HStack(spacing: 6) {
                                            Text(item.list.title)
                                                .font(.system(size: 13, weight: .semibold))
                                                .foregroundStyle(.primary)
                                                .lineLimit(1)
                                            if item.list.state == .archived {
                                                PiTaskStatusBadge(L10n.t("已归档", "Archived"), tone: .neutral)
                                            }
                                        }
                                        Text("\(item.list.taskId)/\(item.list.key) · \(L10n.t("\(item.activeRecords) 条", "\(item.activeRecords) rows"))")
                                            .font(.system(size: 11, design: .monospaced))
                                            .foregroundStyle(.secondary)
                                            .lineLimit(1)
                                    }
                                    .pitaskSidebarRow(
                                        isSelected: selectedSummary?.id == item.id,
                                        accent: PiTaskModuleAccent.task.color
                                    )
                                }
                                .buttonStyle(.plain)
                            }
                        }
                        .padding(8)
                    }
                }
            }
        } detail: {
            if let summary = selectedSummary {
                listDetailStage(summary)
                    .loadList(.init(listID: summary.id, generation: appState.listRefreshGeneration),
                              data: $browserData, state: appState)
            } else {
                PiTaskEmptyState(
                    icon: "tablecells",
                    title: L10n.t("选择一个结构化清单", "Select a Structured List"),
                    subtitle: L10n.t("宽表清单支持强类型字段校验、分组统计与跨任务汇总。", "Wide-table lists support typed fields, group-by stats, and cross-task browsing."),
                    accent: PiTaskModuleAccent.task.color
                )
            }
        }
    }

    private func listDetailStage(_ summary: GlobalListSummary) -> some View {
        let list = summary.list
        let fieldKeys = list.fields.keys.sorted()
        let allItems = browserData.listID == list.id ? browserData.rows : []
        let q = searchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let filteredItems = q.isEmpty ? allItems : allItems.filter { rec in
            rec.data.values.contains { $0.displayString.lowercased().contains(q) } || "#\(rec.id)".contains(q)
        }
        let stats = groupByField.isEmpty ? nil : try? ListStore.stats(list: list, items: allItems, groupBy: groupByField)

        return VStack(alignment: .leading, spacing: 12) {
            // Header
            HStack(spacing: 10) {
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 8) {
                        Text(list.title)
                            .font(.system(size: 16, weight: .semibold))
                        PiTaskStatusBadge("\(list.taskId)/\(list.key)", tone: .tinted(PiTaskModuleAccent.task.color))
                        PiTaskStatusBadge(L10n.t("\(filteredItems.count) 条", "\(filteredItems.count) rows"), tone: .neutral)
                    }
                    if !list.description.isEmpty {
                        Text(list.description)
                            .font(.system(size: 12))
                            .foregroundStyle(.secondary)
                    }
                }
                Spacer()
                Button {
                    onJumpToTask(list.taskId)
                } label: {
                    Label(L10n.t("前往任务", "Open Task"), systemImage: "arrow.right.circle")
                }
                .buttonStyle(PiTaskGhostButtonStyle())

                if list.state == .active {
                    Button(L10n.t("归档清单", "Archive")) {
                        appState.archiveList(listId: list.id)
                    }
                    .buttonStyle(PiTaskGhostButtonStyle())
                }
            }

            // Search + Group-By Bar
            HStack(spacing: 10) {
                PiTaskSearchField(L10n.t("搜索记录内容...", "Search records..."), text: $searchText)
                    .frame(maxWidth: 300)

                if !fieldKeys.isEmpty {
                    PiTaskSelect(
                        selection: $groupByField,
                        options: [PiTaskSelectOption("", title: L10n.t("分组统计：关闭", "Group By: None"))]
                            + fieldKeys.map { PiTaskSelectOption($0, title: L10n.t("按 \($0) 分组", "Group by \($0)")) },
                        icon: "chart.bar",
                        compact: true
                    )
                    .frame(maxWidth: 220)
                }

                Spacer()
            }

            // Optional Group-By Stats Strip
            if let stats, !stats.counts.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(stats.counts.sorted { $0.value > $1.value }, id: \.key) { key, count in
                            HStack(spacing: 6) {
                                Text(key.isEmpty ? L10n.t("（空）", "(Empty)") : key)
                                    .font(.system(size: 11.5, weight: .medium))
                                PiTaskStatusBadge("\(count)", tone: .info)
                            }
                            .padding(.horizontal, 10)
                            .padding(.vertical, 5)
                            .background(PiTaskTheme.cardBackground, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                            .overlay(RoundedRectangle(cornerRadius: 7, style: .continuous).stroke(PiTaskTheme.subtleBorder, lineWidth: 1))
                        }
                    }
                }
            }

            // Wide Table
            if filteredItems.isEmpty {
                PiTaskEmptyState(
                    icon: "doc.plaintext",
                    title: L10n.t("暂无匹配记录", "No Matching Records"),
                    accent: PiTaskModuleAccent.task.color
                )
            } else {
                ScrollView([.horizontal, .vertical]) {
                    VStack(alignment: .leading, spacing: 0) {
                        // Table Header
                        HStack(spacing: 0) {
                            Text("#")
                                .font(.system(size: 11, weight: .semibold, design: .monospaced))
                                .foregroundStyle(.secondary)
                                .frame(width: 48, alignment: .leading)
                                .padding(.horizontal, 8)
                            ForEach(fieldKeys, id: \.self) { key in
                                HStack(spacing: 4) {
                                    Text(key)
                                        .font(.system(size: 11, weight: .semibold))
                                        .foregroundStyle(.secondary)
                                    if let def = list.fields[key] {
                                        Text(def.type.rawValue)
                                            .font(.system(size: 9.5, design: .monospaced))
                                            .foregroundStyle(.tertiary)
                                    }
                                }
                                .frame(width: 168, alignment: .leading)
                                .padding(.horizontal, 8)
                            }
                        }
                        .padding(.vertical, 8)
                        .background(PiTaskTheme.headerBackground)

                        Rectangle().fill(PiTaskTheme.subtleBorder).frame(height: 1)

                        ForEach(filteredItems) { rec in
                            HStack(spacing: 0) {
                                Text("#\(rec.id)")
                                    .font(.system(size: 11, design: .monospaced))
                                    .foregroundStyle(.tertiary)
                                    .frame(width: 48, alignment: .leading)
                                    .padding(.horizontal, 8)
                                ForEach(fieldKeys, id: \.self) { key in
                                    typedCellView(value: rec.data[key], definition: list.fields[key])
                                        .frame(width: 168, alignment: .leading)
                                        .padding(.horizontal, 8)
                                }
                            }
                            .padding(.vertical, 8)

                            Rectangle().fill(PiTaskTheme.subtleBorder.opacity(0.6)).frame(height: 1)
                        }
                    }
                    .background(PiTaskTheme.cardBackground)
                    .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).stroke(PiTaskTheme.subtleBorder, lineWidth: 1))
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                }
                .defaultScrollAnchor(.topLeading)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(PiTaskTheme.canvasBackground)
    }

    @ViewBuilder
    private func typedCellView(value: JSONValue?, definition: ListFieldDefinition?) -> some View {
        let display = value?.displayString ?? ""
        if display.isEmpty {
            Text("—")
                .font(.system(size: 12))
                .foregroundStyle(.tertiary)
        } else {
            switch definition?.type {
            case .select:
                PiTaskStatusBadge(display, tone: selectTone(for: display), showDot: true)
            case .bool:
                let isTrue: Bool = {
                    if case let .bool(b) = value { return b }
                    return display.lowercased() == "true" || display == "1" || display == "是"
                }()
                HStack(spacing: 4) {
                    Image(systemName: isTrue ? "checkmark.circle.fill" : "minus.circle")
                        .font(.system(size: 11.5, weight: .semibold))
                        .foregroundStyle(isTrue ? PiTaskTheme.okColor : .secondary)
                    Text(isTrue ? L10n.t("是", "Yes") : L10n.t("否", "No"))
                        .font(.system(size: 12, weight: isTrue ? .semibold : .regular))
                        .foregroundStyle(isTrue ? PiTaskTheme.okColor : .secondary)
                }
            case .number:
                Text(display)
                    .font(.system(size: 12, weight: .medium, design: .monospaced))
                    .foregroundStyle(.primary)
                    .textSelection(.enabled)
            case .date:
                Text(display)
                    .font(.system(size: 11.5, design: .monospaced))
                    .foregroundStyle(.secondary)
                    .textSelection(.enabled)
            case .link:
                if let url = URL(string: display), url.scheme?.hasPrefix("http") == true {
                    Link(display, destination: url)
                        .font(.system(size: 12))
                        .lineLimit(1)
                        .truncationMode(.middle)
                } else {
                    Text(display)
                        .font(.system(size: 12))
                        .foregroundStyle(PiTaskTheme.accent)
                        .lineLimit(1)
                        .textSelection(.enabled)
                }
            default:
                Text(display)
                    .font(.system(size: 12))
                    .foregroundStyle(.primary)
                    .lineLimit(2)
                    .textSelection(.enabled)
            }
        }
    }

    private func selectTone(for raw: String) -> PiTaskBadgeTone {
        let lower = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if ["done", "ok", "pass", "passed", "verified", "approved", "通过", "已通过", "完成", "已完成", "正常"].contains(where: { lower.contains($0) }) {
            return .ok
        }
        if ["fail", "failed", "error", "blocked", "rejected", "失败", "报错", "阻塞", "驳回"].contains(where: { lower.contains($0) }) {
            return .error
        }
        if ["pending", "todo", "doing", "wip", "warn", "待验证", "待处理", "进行中", "警告"].contains(where: { lower.contains($0) }) {
            return .warn
        }
        return .tinted(PiTaskTheme.accent)
    }
}
