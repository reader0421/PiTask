import PiTaskCore
import PiTaskDesignSystem
import SwiftUI

/// Global Structured Lists Browser View (ported from Workbench ListsTabView + StructuredListDetailView).
struct GlobalStructuredListsView: View {
    @Bindable var appState: PiTaskAppState
    let onJumpToTask: (String) -> Void

    @State private var selectedListID: Int64?
    @State private var showArchived = false
    @State private var searchText = ""
    @State private var groupByField = ""

    private var displayedLists: [GlobalListSummary] {
        appState.allLists.filter { showArchived || $0.list.state == .active }
    }

    private var archivedCount: Int {
        appState.allLists.filter { $0.list.state == .archived }.count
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
                if displayedLists.isEmpty {
                    PiTaskEmptyState(
                        icon: "tablecells",
                        title: L10n.t("暂无活跃结构化清单", "No Active Structured Lists"),
                        subtitle: archivedCount > 0
                            ? L10n.t("可勾选下方「显示已归档」查看 \(archivedCount) 个历史清单", "Enable Show Archived below to view \(archivedCount) archived lists")
                            : L10n.t("可通过 `pitask list create` 创建强类型宽表清单。", "Create typed wide-table lists via `pitask list create`."),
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
                                        Text("\(item.list.taskId)/\(item.list.key) · \(item.activeRecords) 条")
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

                if archivedCount > 0 {
                    Rectangle().fill(PiTaskTheme.subtleBorder).frame(height: 1)
                    HStack {
                        Toggle(L10n.t("显示已归档 (\(archivedCount))", "Show Archived (\(archivedCount))"), isOn: $showArchived)
                            .toggleStyle(.checkbox)
                            .font(.system(size: 12))
                            .foregroundStyle(.secondary)
                        Spacer()
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 9)
                }
            }
        } detail: {
            if let summary = selectedSummary {
                listDetailStage(summary)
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
        let allItems = appState.loadListItems(listId: list.id)
        let q = searchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let filteredItems = q.isEmpty ? allItems : allItems.filter { rec in
            rec.data.values.contains { $0.displayString.lowercased().contains(q) } || "#\(rec.id)".contains(q)
        }
        let stats = groupByField.isEmpty ? nil : appState.listStats(listId: list.id, groupBy: groupByField)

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
                                Text(key.isEmpty ? "（空）" : key)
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
                                Text(key)
                                    .font(.system(size: 11, weight: .semibold))
                                    .foregroundStyle(.secondary)
                                    .frame(width: 160, alignment: .leading)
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
                                    Text(rec.data[key]?.displayString ?? "")
                                        .font(.system(size: 12))
                                        .foregroundStyle(.primary)
                                        .lineLimit(2)
                                        .textSelection(.enabled)
                                        .frame(width: 160, alignment: .leading)
                                        .padding(.horizontal, 8)
                                }
                            }
                            .padding(.vertical, 7)

                            Rectangle().fill(PiTaskTheme.subtleBorder.opacity(0.6)).frame(height: 1)
                        }
                    }
                    .background(PiTaskTheme.cardBackground)
                    .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).stroke(PiTaskTheme.subtleBorder, lineWidth: 1))
                }
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(PiTaskTheme.canvasBackground)
    }
}
