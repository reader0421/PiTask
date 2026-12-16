import AppKit
import PiTaskCore
import PiTaskDesignSystem
import SwiftUI

enum ListBrowserMode: String, CaseIterable, Identifiable {
    case data
    case structure
    case history

    var id: String { rawValue }

    var label: String {
        switch self {
        case .data: return L10n.t("数据", "Data")
        case .structure: return L10n.t("结构", "Schema")
        case .history: return L10n.t("历史", "History")
        }
    }
}

enum ListDataPresentation: String, CaseIterable, Identifiable {
    case table
    case card

    var id: String { rawValue }

    var label: String {
        switch self {
        case .table: return L10n.t("表格", "Table")
        case .card: return L10n.t("卡片", "Cards")
        }
    }
}

enum ListFilterOperator: String, CaseIterable, Identifiable {
    case contains
    case equals
    case notEquals
    case isEmpty
    case notEmpty

    var id: String { rawValue }

    var label: String {
        switch self {
        case .contains: return L10n.t("包含", "Contains")
        case .equals: return L10n.t("等于", "Equals")
        case .notEquals: return L10n.t("不等于", "Not Equals")
        case .isEmpty: return L10n.t("为空", "Is Empty")
        case .notEmpty: return L10n.t("非空", "Not Empty")
        }
    }

    var needsValue: Bool {
        self != .isEmpty && self != .notEmpty
    }
}

struct ListFilterRule: Identifiable, Equatable {
    let id: UUID
    var fieldKey: String
    var op: ListFilterOperator
    var value: String

    init(id: UUID = UUID(), fieldKey: String, op: ListFilterOperator = .contains, value: String = "") {
        self.id = id
        self.fieldKey = fieldKey
        self.op = op
        self.value = value
    }
}

struct StructuredListBrowserView: View {
    @Bindable var appState: PiTaskAppState
    let summary: GlobalListSummary

    @State private var browserData = ListBrowserData()
    @State private var browserMode: ListBrowserMode = .data
    @State private var presentation: ListDataPresentation = .table
    @State private var searchText = ""
    @State private var showFilterBar = false
    @State private var filterRules: [ListFilterRule] = []
    @State private var showColumnPopover = false
    @State private var hiddenColumns: Set<String> = []
    @State private var customColumnWidths: [String: CGFloat] = [:]
    @State private var columnDragStartWidths: [String: CGFloat] = [:]

    @State private var sortColumn = "_id"
    @State private var sortAscending = true
    @State private var selectedRecordID: Int64?
    @State private var hoveredRecordID: Int64?
    @State private var isEditingSelectedRow = false
    @State private var showAddRecordSheet = false
    @State private var pendingArchiveRecord: ListRecordItem?
    @State private var exportFeedback: String?

    var body: some View {
        let list = summary.list
        let rawRecords = browserData.listID == list.id ? browserData.rows : []
        let fields = list.fields
        let allColumns = orderedFieldKeys(fields: fields, records: rawRecords)
        let visibleColumns = allColumns.filter { !hiddenColumns.contains($0) }
        let filteredRecords = applyFiltersAndSearch(rawRecords)
        let sorted = sortedRecords(filteredRecords)
        let selectedRecord = sorted.first(where: { $0.id == selectedRecordID })

        VStack(alignment: .leading, spacing: 10) {
            headerSection(list: list)

            switch browserMode {
            case .data:
                dataToolbar(
                    allColumns: allColumns,
                    fields: fields,
                    filteredCount: sorted.count,
                    totalCount: rawRecords.count,
                    recordsToExport: sorted
                )

                if showFilterBar {
                    universalFilterBar(allColumns: allColumns, fields: fields)
                }

                if sorted.isEmpty {
                    PiTaskEmptyState(
                        icon: "tablecells",
                        title: L10n.t("无匹配数据行", "No Matching Rows"),
                        subtitle: rawRecords.isEmpty
                            ? L10n.t("当前清单暂无数据，可点击右上角“+ 新增行”录入", "No records yet. Click \"+ Add Row\" to insert one.")
                            : L10n.t("尝试调整筛选条件或清空全文搜索", "Try adjusting your filters or clearing the search text."),
                        accent: PiTaskModuleAccent.task.color
                    )
                    .frame(maxWidth: .infinity, minHeight: 160)
                } else if presentation == .table {
                    databaseGridView(
                        columns: visibleColumns,
                        fields: fields,
                        records: sorted
                    )
                } else {
                    cardPresentationView(
                        columns: visibleColumns,
                        fields: fields,
                        records: sorted
                    )
                }

                if let selectedRecord {
                    ListRowInspectorDrawer(
                        appState: appState,
                        list: list,
                        record: selectedRecord,
                        columns: allColumns,
                        fields: fields,
                        isEditing: $isEditingSelectedRow,
                        onClose: {
                            selectedRecordID = nil
                            isEditingSelectedRow = false
                        },
                        onRequestArchive: {
                            pendingArchiveRecord = selectedRecord
                        }
                    )
                }

            case .structure:
                schemaInspectorView(list: list, fields: fields, columns: allColumns, totalRows: rawRecords.count)

            case .history:
                revisionHistoryView(listId: list.id)
            }
        }
        .loadList(.init(listID: list.id, generation: appState.listRefreshGeneration, history: browserMode == .history),
                  data: $browserData, state: appState)
        .onChange(of: summary.id) { _, _ in
            filterRules.removeAll()
            hiddenColumns.removeAll()
            customColumnWidths.removeAll()
            selectedRecordID = nil
            isEditingSelectedRow = false
            sortColumn = "_id"
            sortAscending = true
            browserMode = .data
        }
        .sheet(isPresented: $showAddRecordSheet) {
            ListRecordEditorSheet(appState: appState, list: list, columns: allColumns)
        }
        .confirmationDialog(
            L10n.t("确认归档数据行？", "Archive Row?"),
            isPresented: Binding(
                get: { pendingArchiveRecord != nil },
                set: { if !$0 { pendingArchiveRecord = nil } }
            ),
            titleVisibility: .visible
        ) {
            if let rec = pendingArchiveRecord {
                Button(L10n.t("归档行 #\(rec.id)", "Archive Row #\(rec.id)"), role: .destructive) {
                    if appState.archiveListItem(listId: list.id, recordId: rec.id) {
                        if selectedRecordID == rec.id {
                            selectedRecordID = nil
                            isEditingSelectedRow = false
                        }
                    }
                    pendingArchiveRecord = nil
                }
            }
            Button(L10n.t("取消", "Cancel"), role: .cancel) { pendingArchiveRecord = nil }
        } message: {
            Text(L10n.t("归档后该行将从活跃数据视图隐藏（修订历史保留）。", "Archived rows are hidden from active views while preserving revision history."))
        }
    }

    // MARK: - Header

    private func headerSection(list: StructuredList) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 8) {
                Image(systemName: "tablecells")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(PiTaskModuleAccent.task.color)
                Text(list.title)
                    .font(.system(size: 14.5, weight: .semibold))
                    .lineLimit(1)
                PiTaskStatusBadge("\(list.key) · rev \(list.revision)", tone: .neutral)
                if list.state == .archived {
                    PiTaskStatusBadge(L10n.t("已归档", "Archived"), tone: .neutral)
                }

                Spacer(minLength: 8)

                PiTaskSegmentedBar(
                    selection: $browserMode,
                    items: ListBrowserMode.allCases.map { PiTaskSegmentedItem($0, title: $0.label) },
                    compact: true
                )
            }

            if !list.description.isEmpty {
                Text(list.description)
                    .font(.system(size: 11.5))
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
            }
        }
    }

    // MARK: - Toolbar & Filter Bar

    private func dataToolbar(
        allColumns: [String],
        fields: [String: ListFieldDefinition],
        filteredCount: Int,
        totalCount: Int,
        recordsToExport: [ListRecordItem]
    ) -> some View {
        let activeRuleCount = filterRules.filter { !$0.op.needsValue || !$0.value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }.count

        return ViewThatFits(in: .horizontal) {
            HStack(spacing: 8) {
                toolbarLeftControls(allColumns: allColumns, fields: fields, activeRuleCount: activeRuleCount)
                PiTaskSearchField(L10n.t("全文搜索...", "Search..."), text: $searchText)
                    .frame(minWidth: 140, maxWidth: 240)
                Spacer(minLength: 4)
                toolbarRightControls(allColumns: allColumns, fields: fields, filteredCount: filteredCount, totalCount: totalCount, recordsToExport: recordsToExport)
            }

            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 6) {
                    toolbarLeftControls(allColumns: allColumns, fields: fields, activeRuleCount: activeRuleCount)
                    Spacer(minLength: 4)
                    toolbarRightControls(allColumns: allColumns, fields: fields, filteredCount: filteredCount, totalCount: totalCount, recordsToExport: recordsToExport)
                }
                PiTaskSearchField(L10n.t("全文搜索...", "Search..."), text: $searchText)
            }
        }
    }

    @ViewBuilder
    private func toolbarLeftControls(allColumns: [String], fields: [String: ListFieldDefinition], activeRuleCount: Int) -> some View {
        PiTaskSegmentedBar(
            selection: $presentation,
            items: ListDataPresentation.allCases.map { PiTaskSegmentedItem($0, title: $0.label) },
            compact: true
        )

        Button {
            withAnimation(.easeOut(duration: 0.14)) {
                showFilterBar.toggle()
                if showFilterBar && filterRules.isEmpty, let firstCol = allColumns.first {
                    filterRules.append(ListFilterRule(fieldKey: firstCol))
                }
            }
        } label: {
            HStack(spacing: 5) {
                Image(systemName: "line.3.horizontal.decrease")
                    .font(.system(size: 11, weight: .semibold))
                Text(L10n.t("筛选", "Filter"))
                if activeRuleCount > 0 {
                    Text("\(activeRuleCount)")
                        .font(.system(size: 10, weight: .bold).monospacedDigit())
                        .padding(.horizontal, 5)
                        .padding(.vertical, 1)
                        .background(PiTaskTheme.accent.opacity(0.22), in: Capsule())
                }
            }
            .foregroundStyle(activeRuleCount > 0 ? PiTaskTheme.accent : .primary)
        }
        .buttonStyle(PiTaskGhostButtonStyle())

        Button {
            showColumnPopover.toggle()
        } label: {
            HStack(spacing: 5) {
                Image(systemName: "slider.horizontal.3")
                    .font(.system(size: 11))
                Text(L10n.t("列 (\(allColumns.count - hiddenColumns.count)/\(allColumns.count))", "Cols (\(allColumns.count - hiddenColumns.count)/\(allColumns.count))"))
            }
        }
        .buttonStyle(PiTaskGhostButtonStyle())
        .popover(isPresented: $showColumnPopover, arrowEdge: .bottom) {
            columnVisibilityPopover(allColumns: allColumns, fields: fields)
        }
    }

    @ViewBuilder
    private func toolbarRightControls(
        allColumns: [String],
        fields: [String: ListFieldDefinition],
        filteredCount: Int,
        totalCount: Int,
        recordsToExport: [ListRecordItem]
    ) -> some View {
        if let exportFeedback {
            Text(exportFeedback)
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(PiTaskTheme.okColor)
        }

        Text(filteredCount == totalCount
             ? L10n.t("\(totalCount) 行", "\(totalCount) rows")
             : L10n.t("\(filteredCount) / \(totalCount) 行", "\(filteredCount) / \(totalCount) rows"))
            .font(.system(size: 11, design: .monospaced))
            .foregroundStyle(.secondary)

        Menu {
            Button(L10n.t("复制 CSV（当前筛选结果）", "Copy CSV (Filtered)")) {
                copyRecordsAsCSV(columns: allColumns.filter { !hiddenColumns.contains($0) }, records: recordsToExport)
                flashExportFeedback(L10n.t("已复制 CSV", "Copied CSV"))
            }
            Button(L10n.t("复制 JSON（当前筛选结果）", "Copy JSON (Filtered)")) {
                copyRecordsAsJSON(records: recordsToExport)
                flashExportFeedback(L10n.t("已复制 JSON", "Copied JSON"))
            }
        } label: {
            HStack(spacing: 4) {
                Image(systemName: "square.and.arrow.up")
                    .font(.system(size: 11))
                Text(L10n.t("导出", "Export"))
                    .font(.system(size: 11.5, weight: .medium))
            }
            .padding(.horizontal, 9)
            .padding(.vertical, 4.5)
            .background(
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .fill(PiTaskTheme.cardBackground)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .stroke(PiTaskTheme.strongBorder, lineWidth: 1)
            )
        }
        .menuStyle(.borderlessButton)
        .fixedSize()

        Button {
            showAddRecordSheet = true
        } label: {
            Label(L10n.t("新增行", "Add Row"), systemImage: "plus")
        }
        .buttonStyle(PiTaskPrimaryButtonStyle(accent: PiTaskModuleAccent.task.color))
    }

    private func flashExportFeedback(_ text: String) {
        exportFeedback = text
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.8) {
            if exportFeedback == text { exportFeedback = nil }
        }
    }

    private func columnVisibilityPopover(allColumns: [String], fields: [String: ListFieldDefinition]) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text(L10n.t("显示列与列宽", "Columns & Widths"))
                    .font(.system(size: 12.5, weight: .semibold))
                Spacer()
                Button(L10n.t("重置", "Reset")) {
                    hiddenColumns.removeAll()
                    customColumnWidths.removeAll()
                }
                .buttonStyle(.borderless)
                .font(.system(size: 11.5))
            }
            Divider()
            ScrollView {
                VStack(alignment: .leading, spacing: 6) {
                    ForEach(allColumns, id: \.self) { key in
                        let isVisible = !hiddenColumns.contains(key)
                        Toggle(isOn: Binding(
                            get: { isVisible },
                            set: { checked in
                                if checked {
                                    hiddenColumns.remove(key)
                                } else if allColumns.count - hiddenColumns.count > 1 {
                                    hiddenColumns.insert(key)
                                }
                            }
                        )) {
                            HStack(spacing: 6) {
                                Text(key)
                                    .font(.system(size: 12))
                                if let type = fields[key]?.type {
                                    Text(type.rawValue)
                                        .font(.system(size: 10, design: .monospaced))
                                        .foregroundStyle(.tertiary)
                                }
                            }
                        }
                        .toggleStyle(.checkbox)
                    }
                }
            }
            .frame(maxHeight: 240)
        }
        .padding(12)
        .frame(width: 240)
    }

    private func universalFilterBar(allColumns: [String], fields: [String: ListFieldDefinition]) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            ForEach($filterRules) { $rule in
                let spec = fields[rule.fieldKey]
                HStack(spacing: 8) {
                    Picker("", selection: $rule.fieldKey) {
                        ForEach(allColumns, id: \.self) { key in
                            Text(key).tag(key)
                        }
                    }
                    .labelsHidden()
                    .frame(width: 140)

                    Picker("", selection: $rule.op) {
                        ForEach(ListFilterOperator.allCases) { op in
                            Text(op.label).tag(op)
                        }
                    }
                    .labelsHidden()
                    .frame(width: 96)

                    if rule.op.needsValue {
                        if spec?.type == .select, let options = spec?.options, !options.isEmpty {
                            Picker("", selection: $rule.value) {
                                Text(L10n.t("选择值...", "Choose...")).tag("")
                                ForEach(options, id: \.self) { opt in
                                    Text(opt).tag(opt)
                                }
                            }
                            .labelsHidden()
                            .frame(minWidth: 140, maxWidth: 240)
                        } else if spec?.type == .bool {
                            Picker("", selection: $rule.value) {
                                Text(L10n.t("全部", "All")).tag("")
                                Text("true").tag("true")
                                Text("false").tag("false")
                            }
                            .labelsHidden()
                            .frame(width: 110)
                        } else {
                            PiTaskTextField(L10n.t("输入匹配值...", "Match value..."), text: $rule.value)
                                .frame(minWidth: 140, maxWidth: 260)
                        }
                    } else {
                        Spacer()
                    }

                    Button {
                        filterRules.removeAll { $0.id == rule.id }
                    } label: {
                        Image(systemName: "xmark")
                            .font(.system(size: 10.5, weight: .semibold))
                            .foregroundStyle(.secondary)
                            .frame(width: 24, height: 24)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
            }

            HStack(spacing: 8) {
                Button {
                    if let first = allColumns.first {
                        filterRules.append(ListFilterRule(fieldKey: first))
                    }
                } label: {
                    Label(L10n.t("添加条件", "Add Condition"), systemImage: "plus")
                }
                .buttonStyle(PiTaskGhostButtonStyle())

                if !filterRules.isEmpty {
                    Button(L10n.t("清空条件", "Clear")) {
                        filterRules.removeAll()
                    }
                    .buttonStyle(PiTaskGhostButtonStyle())
                }
                Spacer()
            }
        }
        .pitaskCard(padding: 10)
    }

    // MARK: - Database Data Grid

    private func databaseGridView(
        columns: [String],
        fields: [String: ListFieldDefinition],
        records: [ListRecordItem]
    ) -> some View {
        let widths = Dictionary(uniqueKeysWithValues: columns.map { key in
            (key, resolvedColumnWidth(for: key, spec: fields[key], records: records))
        })
        let idWidth: CGFloat = 54
        let updatedWidth: CGFloat = 132
        let totalWidth = idWidth + columns.reduce(CGFloat(0)) { $0 + (widths[$1] ?? 150) } + updatedWidth
        let gridHeight = min(max(CGFloat(records.count) * 35 + 34, 140), 460)

        return ScrollView(.horizontal, showsIndicators: true) {
            VStack(spacing: 0) {
                HStack(spacing: 0) {
                    gridHeaderCell(title: "#", column: "_id", width: idWidth, resizable: false)
                    ForEach(columns, id: \.self) { key in
                        gridHeaderCell(
                            title: key,
                            column: key,
                            width: widths[key] ?? 150,
                            resizable: true
                        )
                    }
                    gridHeaderCell(title: L10n.t("更新时间", "Updated"), column: "_updated", width: updatedWidth, resizable: false)
                }
                .frame(width: totalWidth, height: 32, alignment: .leading)
                .background(PiTaskTheme.surfaceElevated.opacity(0.72))

                Rectangle()
                    .fill(PiTaskTheme.strongBorder)
                    .frame(width: totalWidth, height: 1)

                ScrollView(.vertical, showsIndicators: true) {
                    LazyVStack(spacing: 0) {
                        ForEach(Array(records.enumerated()), id: \.element.id) { idx, rec in
                            let isSelected = selectedRecordID == rec.id
                            let isHovered = hoveredRecordID == rec.id

                            Button {
                                if selectedRecordID == rec.id {
                                    selectedRecordID = nil
                                    isEditingSelectedRow = false
                                } else {
                                    selectedRecordID = rec.id
                                    isEditingSelectedRow = false
                                }
                            } label: {
                                HStack(spacing: 0) {
                                    Text("#\(rec.id)")
                                        .font(.system(size: 11, weight: .medium, design: .monospaced))
                                        .foregroundStyle(isSelected ? PiTaskTheme.accent : .secondary)
                                        .padding(.horizontal, 8)
                                        .frame(width: idWidth, height: 34, alignment: .leading)
                                        .overlay(alignment: .trailing) {
                                            Rectangle().fill(PiTaskTheme.subtleBorder).frame(width: 1)
                                        }

                                    ForEach(columns, id: \.self) { key in
                                        gridCellView(value: rec.data[key], spec: fields[key])
                                            .padding(.horizontal, 8)
                                            .frame(width: widths[key] ?? 150, height: 34, alignment: .leading)
                                            .overlay(alignment: .trailing) {
                                                Rectangle().fill(PiTaskTheme.subtleBorder).frame(width: 1)
                                            }
                                    }

                                    Text(PiTaskTimeFormat.shortTimestamp(rec.updatedAt))
                                        .font(.system(size: 11, design: .monospaced))
                                        .foregroundStyle(.secondary)
                                        .lineLimit(1)
                                        .padding(.horizontal, 8)
                                        .frame(width: updatedWidth, height: 34, alignment: .leading)
                                }
                                .frame(width: totalWidth, height: 34, alignment: .leading)
                                .background(
                                    isSelected
                                        ? PiTaskTheme.accent.opacity(0.16)
                                        : (isHovered
                                            ? PiTaskTheme.surfaceElevated.opacity(0.55)
                                            : (idx % 2 == 1 ? PiTaskTheme.inputBackground.opacity(0.42) : Color.clear))
                                )
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .onHover { hovering in
                                hoveredRecordID = hovering ? rec.id : (hoveredRecordID == rec.id ? nil : hoveredRecordID)
                            }

                            Rectangle()
                                .fill(PiTaskTheme.subtleBorder)
                                .frame(width: totalWidth, height: 1)
                        }
                    }
                }
                .frame(width: totalWidth, height: gridHeight - 33)
            }
        }
        .pitaskCard(padding: 0)
    }

    private func gridHeaderCell(title: String, column: String, width: CGFloat, resizable: Bool) -> some View {
        let isSorted = sortColumn == column
        return ZStack(alignment: .trailing) {
            Button {
                if sortColumn == column {
                    sortAscending.toggle()
                } else {
                    sortColumn = column
                    sortAscending = true
                }
            } label: {
                HStack(spacing: 4) {
                    Text(title)
                        .font(.system(size: 11.5, weight: .semibold))
                        .foregroundStyle(isSorted ? .primary : .secondary)
                        .lineLimit(1)
                    Spacer(minLength: 2)
                    if isSorted {
                        Image(systemName: sortAscending ? "chevron.up" : "chevron.down")
                            .font(.system(size: 9, weight: .bold))
                            .foregroundStyle(PiTaskTheme.accent)
                    }
                }
                .padding(.horizontal, 8)
                .frame(width: width, height: 32, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            Rectangle()
                .fill(PiTaskTheme.subtleBorder)
                .frame(width: 1, height: 32)

            if resizable {
                Color.clear
                    .frame(width: 10, height: 32)
                    .contentShape(Rectangle())
                    .onHover { hovering in
                        if hovering {
                            NSCursor.resizeLeftRight.push()
                        } else {
                            NSCursor.pop()
                        }
                    }
                    .highPriorityGesture(
                        DragGesture(minimumDistance: 1, coordinateSpace: .global)
                            .onChanged { value in
                                if columnDragStartWidths[column] == nil {
                                    columnDragStartWidths[column] = width
                                }
                                let start = columnDragStartWidths[column] ?? width
                                customColumnWidths[column] = min(max(start + value.translation.width, 64), 520)
                            }
                            .onEnded { _ in
                                columnDragStartWidths.removeValue(forKey: column)
                            }
                    )
            }
        }
        .frame(width: width, height: 32)
    }

    @ViewBuilder
    private func gridCellView(value: JSONValue?, spec: ListFieldDefinition?) -> some View {
        let text = value?.displayString ?? ""
        if value == nil || value == .null || text.isEmpty {
            Text("NULL")
                .font(.system(size: 11, design: .monospaced))
                .italic()
                .foregroundStyle(.tertiary)
        } else if let spec, spec.type == .select {
            PiTaskStatusBadge(text, tone: selectBadgeTone(for: text))
        } else if let spec, spec.type == .bool, let value {
            let isTrue = (value == .bool(true))
            Text(isTrue ? "true" : "false")
                .font(.system(size: 11, weight: .medium, design: .monospaced))
                .padding(.horizontal, 6)
                .padding(.vertical, 2)
                .background(
                    RoundedRectangle(cornerRadius: 4, style: .continuous)
                        .fill(PiTaskTheme.surfaceElevated)
                )
                .foregroundStyle(.secondary)
        } else if let spec, spec.type == .link {
            Text(text)
                .font(.system(size: 12))
                .foregroundStyle(PiTaskTheme.accent)
                .lineLimit(1)
                .truncationMode(.middle)
        } else {
            Text(text)
                .font(spec?.type == .date || spec?.type == .number ? .system(size: 12, design: .monospaced) : .system(size: 12))
                .foregroundStyle(.primary)
                .lineLimit(1)
                .truncationMode(.tail)
        }
    }

    private func selectBadgeTone(for text: String) -> PiTaskBadgeTone {
        let lower = text.lowercased()
        if ["done", "completed", "passed", "ok", "已解决", "已完成", "通过", "正常"].contains(where: { lower.contains($0) }) {
            return .ok
        }
        if ["error", "failed", "blocked", "critical", "失败", "受阻", "严重", "异常"].contains(where: { lower.contains($0) }) {
            return .error
        }
        if ["pending", "todo", "warn", "待排查", "待处理", "进行中", "观察"].contains(where: { lower.contains($0) }) {
            return .warn
        }
        return .neutral
    }

    // MARK: - Card Presentation

    private func cardPresentationView(
        columns: [String],
        fields: [String: ListFieldDefinition],
        records: [ListRecordItem]
    ) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            ForEach(records) { rec in
                let isSelected = selectedRecordID == rec.id
                VStack(alignment: .leading, spacing: 7) {
                    Button {
                        selectedRecordID = (selectedRecordID == rec.id) ? nil : rec.id
                        isEditingSelectedRow = false
                    } label: {
                        HStack(spacing: 8) {
                            Text("#\(rec.id)")
                                .font(.system(size: 11.5, weight: .bold, design: .monospaced))
                                .foregroundStyle(isSelected ? PiTaskTheme.accent : .secondary)
                            PiTaskStatusBadge("rev \(rec.revision)", tone: .neutral)
                            Spacer()
                            Text(PiTaskTimeFormat.shortTimestamp(rec.updatedAt))
                                .font(.system(size: 11, design: .monospaced))
                                .foregroundStyle(.secondary)
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)

                    VStack(alignment: .leading, spacing: 4) {
                        ForEach(columns, id: \.self) { key in
                            let val = rec.data[key]?.displayString ?? ""
                            HStack(alignment: .top, spacing: 6) {
                                Text("\(key)：")
                                    .font(.system(size: 11.5, weight: .medium))
                                    .foregroundStyle(.secondary)
                                    .frame(width: 90, alignment: .trailing)
                                if val.isEmpty {
                                    Text("NULL")
                                        .font(.system(size: 11, design: .monospaced))
                                        .italic()
                                        .foregroundStyle(.tertiary)
                                } else {
                                    Text(val)
                                        .font(.system(size: 12))
                                        .textSelection(.enabled)
                                        .frame(maxWidth: .infinity, alignment: .leading)
                                }
                            }
                        }
                    }
                }
                .pitaskCard(padding: 12, highlighted: isSelected, accent: PiTaskTheme.accent)
            }
        }
    }

    // MARK: - Schema & History

    private func schemaInspectorView(
        list: StructuredList,
        fields: [String: ListFieldDefinition],
        columns: [String],
        totalRows: Int
    ) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 16) {
                schemaMetaItem(L10n.t("表名", "Key"), "\(list.taskId).\(list.key)")
                schemaMetaItem(L10n.t("状态", "State"), list.state.rawValue)
                schemaMetaItem(L10n.t("修订", "Rev"), "rev \(list.revision)")
                schemaMetaItem(L10n.t("活跃行", "Active Rows"), "\(totalRows)")
                schemaMetaItem(L10n.t("更新时间", "Updated"), PiTaskTimeFormat.shortTimestamp(list.updatedAt))
                Spacer()
            }
            .pitaskCard(padding: 10)

            VStack(spacing: 0) {
                HStack(spacing: 0) {
                    Text(L10n.t("字段 Key", "Field")).frame(width: 150, alignment: .leading)
                    Text(L10n.t("类型", "Type")).frame(width: 84, alignment: .leading)
                    Text(L10n.t("必填", "Req")).frame(width: 56, alignment: .leading)
                    Text(L10n.t("可选值 / 说明", "Options / Description")).frame(maxWidth: .infinity, alignment: .leading)
                }
                .font(.system(size: 11.5, weight: .semibold))
                .foregroundStyle(.secondary)
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
                .background(PiTaskTheme.surfaceElevated.opacity(0.65))

                ForEach(Array(columns.enumerated()), id: \.element) { idx, key in
                    let spec = fields[key]
                    Rectangle().fill(PiTaskTheme.subtleBorder).frame(height: 1)
                    HStack(spacing: 0) {
                        Text(key)
                            .font(.system(size: 12, weight: .medium, design: .monospaced))
                            .frame(width: 150, alignment: .leading)
                        Text(spec?.type.rawValue ?? "text")
                            .font(.system(size: 11.5, design: .monospaced))
                            .foregroundStyle(.secondary)
                            .frame(width: 84, alignment: .leading)
                        Text((spec?.required == true) ? "YES" : "NO")
                            .font(.system(size: 11, design: .monospaced))
                            .foregroundStyle((spec?.required == true) ? .primary : .tertiary)
                            .frame(width: 56, alignment: .leading)
                        Text([spec?.options?.joined(separator: " | "), spec?.description].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · "))
                            .font(.system(size: 11.5))
                            .foregroundStyle(.secondary)
                            .textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 8)
                    .background(idx % 2 == 1 ? PiTaskTheme.inputBackground.opacity(0.4) : Color.clear)
                }
            }
            .pitaskCard(padding: 0)
        }
    }

    private func schemaMetaItem(_ label: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(label)
                .font(.system(size: 10.5))
                .foregroundStyle(.secondary)
            Text(value)
                .font(.system(size: 12, weight: .semibold, design: .monospaced))
                .textSelection(.enabled)
        }
    }

    private func revisionHistoryView(listId: Int64) -> some View {
        let revisions = browserData.listID == listId ? browserData.revisions : []
        return Group {
            if revisions.isEmpty {
                PiTaskEmptyState(icon: "clock", title: L10n.t("暂无修订历史", "No Revision History"), accent: PiTaskModuleAccent.task.color)
                    .frame(minHeight: 160)
            } else {
                VStack(spacing: 0) {
                    HStack(spacing: 0) {
                        Text("Rev").frame(width: 52, alignment: .leading)
                        Text(L10n.t("动作", "Action")).frame(width: 115, alignment: .leading)
                        Text(L10n.t("行 ID", "Row")).frame(width: 58, alignment: .leading)
                        Text(L10n.t("操作者", "Actor")).frame(width: 110, alignment: .leading)
                        Text(L10n.t("时间", "Time")).frame(width: 120, alignment: .leading)
                        Text(L10n.t("变更载荷", "Payload")).frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 8)
                    .background(PiTaskTheme.surfaceElevated.opacity(0.65))

                    ForEach(Array(revisions.enumerated()), id: \.element.id) { idx, rev in
                        Rectangle().fill(PiTaskTheme.subtleBorder).frame(height: 1)
                        HStack(alignment: .top, spacing: 0) {
                            Text("r\(rev.revision)")
                                .font(.system(size: 11.5, weight: .semibold, design: .monospaced))
                                .frame(width: 52, alignment: .leading)
                            Text(rev.action)
                                .font(.system(size: 11.5, design: .monospaced))
                                .frame(width: 115, alignment: .leading)
                            Text(rev.recordId.map { "#\($0)" } ?? "—")
                                .font(.system(size: 11.5, design: .monospaced))
                                .foregroundStyle(.secondary)
                                .frame(width: 58, alignment: .leading)
                            Text(rev.actor)
                                .font(.system(size: 11.5))
                                .lineLimit(1)
                                .frame(width: 110, alignment: .leading)
                            Text(PiTaskTimeFormat.shortTimestamp(rev.occurredAt))
                                .font(.system(size: 11, design: .monospaced))
                                .foregroundStyle(.secondary)
                                .frame(width: 120, alignment: .leading)
                            Text(rev.changesJson)
                                .font(.system(size: 11, design: .monospaced))
                                .foregroundStyle(.secondary)
                                .textSelection(.enabled)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                        .padding(.horizontal, 12)
                        .padding(.vertical, 8)
                        .background(idx % 2 == 1 ? PiTaskTheme.inputBackground.opacity(0.4) : Color.clear)
                    }
                }
                .pitaskCard(padding: 0)
            }
        }
    }

    // MARK: - Query, Sort, Column Sizing & Export

    private func applyFiltersAndSearch(_ records: [ListRecordItem]) -> [ListRecordItem] {
        let needle = searchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return records.filter { rec in
            if !needle.isEmpty {
                let idMatch = "#\(rec.id)".contains(needle) || String(rec.id) == needle
                let fieldMatch = rec.data.values.contains { $0.displayString.lowercased().contains(needle) }
                guard idMatch || fieldMatch else { return false }
            }

            for rule in filterRules {
                let actual = rec.data[rule.fieldKey]?.displayString ?? ""
                let target = rule.value.trimmingCharacters(in: .whitespacesAndNewlines)
                switch rule.op {
                case .contains:
                    guard target.isEmpty || actual.localizedCaseInsensitiveContains(target) else { return false }
                case .equals:
                    guard target.isEmpty || actual == target else { return false }
                case .notEquals:
                    guard target.isEmpty || actual != target else { return false }
                case .isEmpty:
                    guard actual.isEmpty else { return false }
                case .notEmpty:
                    guard !actual.isEmpty else { return false }
                }
            }
            return true
        }
    }

    private func sortedRecords(_ records: [ListRecordItem]) -> [ListRecordItem] {
        records.sorted { lhs, rhs in
            let ascending: Bool
            switch sortColumn {
            case "_id":
                ascending = lhs.id < rhs.id
            case "_updated":
                ascending = lhs.updatedAt < rhs.updatedAt
            default:
                let lv = lhs.data[sortColumn]?.displayString ?? ""
                let rv = rhs.data[sortColumn]?.displayString ?? ""
                if let ln = Double(lv), let rn = Double(rv) {
                    ascending = ln < rn
                } else {
                    ascending = lv.localizedStandardCompare(rv) == .orderedAscending
                }
            }
            return sortAscending ? ascending : !ascending
        }
    }

    private func orderedFieldKeys(fields: [String: ListFieldDefinition], records: [ListRecordItem]) -> [String] {
        var allKeys = Set(fields.keys)
        for rec in records {
            allKeys.formUnion(rec.data.keys)
        }
        return allKeys.sorted { lhs, rhs in
            let lRank = fieldDisplayRank(for: lhs, spec: fields[lhs], records: records)
            let rRank = fieldDisplayRank(for: rhs, spec: fields[rhs], records: records)
            if lRank != rRank { return lRank < rRank }
            return lhs < rhs
        }
    }

    private func fieldDisplayRank(for key: String, spec: ListFieldDefinition?, records: [ListRecordItem]) -> Int {
        switch spec?.type {
        case .select: return 1
        case .date, .number, .bool: return 2
        case .link: return 3
        case .text, nil:
            return averageLength(for: key, records: records) > 28 ? 5 : 0
        }
    }

    private func resolvedColumnWidth(for key: String, spec: ListFieldDefinition?, records: [ListRecordItem]) -> CGFloat {
        if let custom = customColumnWidths[key] {
            return custom
        }
        switch spec?.type {
        case .bool: return 74
        case .number: return 88
        case .date: return 108
        case .select: return 126
        case .link: return 200
        case .text, nil:
            let avg = averageLength(for: key, records: records)
            if avg > 40 { return 280 }
            if avg > 18 { return 195 }
            return 140
        }
    }

    private func averageLength(for key: String, records: [ListRecordItem]) -> Int {
        let sample = records.prefix(20).compactMap { $0.data[key]?.displayString }
        guard !sample.isEmpty else { return 0 }
        return sample.reduce(0) { $0 + $1.count } / sample.count
    }

    private func copyRecordsAsCSV(columns: [String], records: [ListRecordItem]) {
        func escapeCSV(_ raw: String) -> String {
            if raw.contains(",") || raw.contains("\"") || raw.contains("\n") {
                return "\"" + raw.replacingOccurrences(of: "\"", with: "\"\"") + "\""
            }
            return raw
        }
        var lines: [String] = []
        let header = ["id"] + columns + ["updated_at"]
        lines.append(header.map(escapeCSV).joined(separator: ","))
        for rec in records {
            let row = ["\(rec.id)"] + columns.map { rec.data[$0]?.displayString ?? "" } + [rec.updatedAt]
            lines.append(row.map(escapeCSV).joined(separator: ","))
        }
        appState.copyToClipboard(lines.joined(separator: "\n"))
    }

    private func copyRecordsAsJSON(records: [ListRecordItem]) {
        let payload = records.map { rec -> [String: Any] in
            var dict: [String: Any] = ["id": rec.id, "updated_at": rec.updatedAt]
            for (k, v) in rec.data {
                dict[k] = v.displayString
            }
            return dict
        }
        if let data = try? JSONSerialization.data(withJSONObject: payload, options: [.prettyPrinted, .sortedKeys]),
           let text = String(data: data, encoding: .utf8)
        {
            appState.copyToClipboard(text)
        }
    }
}

// MARK: - Row Inspector & Inline Editor Drawer

private struct ListRowInspectorDrawer: View {
    @Bindable var appState: PiTaskAppState
    let list: StructuredList
    let record: ListRecordItem
    let columns: [String]
    let fields: [String: ListFieldDefinition]
    @Binding var isEditing: Bool
    let onClose: () -> Void
    let onRequestArchive: () -> Void

    @State private var draftValues: [String: String] = [:]

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Text(L10n.t("行详情 #\(record.id)", "Row #\(record.id)"))
                    .font(.system(size: 13, weight: .semibold))
                PiTaskStatusBadge("rev \(record.revision)", tone: .neutral)
                Text(PiTaskTimeFormat.shortTimestamp(record.updatedAt))
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundStyle(.secondary)
                Spacer()

                if isEditing {
                    Button(L10n.t("取消", "Cancel")) {
                        isEditing = false
                    }
                    .buttonStyle(PiTaskGhostButtonStyle())

                    Button(L10n.t("保存", "Save")) {
                        let built = buildJSONValues(from: draftValues, fields: fields, columns: columns)
                        if appState.upsertListItem(listId: list.id, recordId: record.id, data: built) {
                            isEditing = false
                        }
                    }
                    .buttonStyle(PiTaskPrimaryButtonStyle(accent: PiTaskModuleAccent.task.color))
                } else {
                    Button(L10n.t("编辑", "Edit")) {
                        loadDraft()
                        isEditing = true
                    }
                    .buttonStyle(PiTaskGhostButtonStyle())

                    Button(role: .destructive) {
                        onRequestArchive()
                    } label: {
                        Text(L10n.t("归档", "Archive"))
                    }
                    .buttonStyle(PiTaskGhostButtonStyle())
                }

                Button {
                    onClose()
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 10.5, weight: .semibold))
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
            }

            Divider()

            VStack(alignment: .leading, spacing: 6) {
                ForEach(columns, id: \.self) { key in
                    let spec = fields[key]
                    HStack(alignment: .top, spacing: 10) {
                        Text(key)
                            .font(.system(size: 11.5, weight: .medium, design: .monospaced))
                            .foregroundStyle(.secondary)
                            .frame(width: 110, alignment: .trailing)

                        if isEditing {
                            fieldEditorControl(key: key, spec: spec, binding: Binding(
                                get: { draftValues[key] ?? "" },
                                set: { draftValues[key] = $0 }
                            ))
                        } else {
                            let val = record.data[key]?.displayString ?? ""
                            if val.isEmpty {
                                Text("NULL")
                                    .font(.system(size: 11.5, design: .monospaced))
                                    .italic()
                                    .foregroundStyle(.tertiary)
                            } else {
                                Text(val)
                                    .font(.system(size: 12))
                                    .textSelection(.enabled)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                            }
                        }
                    }
                }
            }
        }
        .pitaskCard(padding: 12, highlighted: true, accent: PiTaskTheme.accent)
        .onChange(of: record.id) { _, _ in
            isEditing = false
        }
    }

    private func loadDraft() {
        var map: [String: String] = [:]
        for key in columns {
            map[key] = record.data[key]?.displayString ?? ""
        }
        draftValues = map
    }
}

// MARK: - Add Row Sheet

private struct ListRecordEditorSheet: View {
    @Bindable var appState: PiTaskAppState
    @Environment(\.dismiss) private var dismiss
    let list: StructuredList
    let columns: [String]

    @State private var draftValues: [String: String] = [:]

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text(L10n.t("新增数据行 · \(list.title)", "Add Row · \(list.title)"))
                    .font(.headline)
                Spacer()
                PiTaskStatusBadge(list.key, tone: .neutral)
            }

            Divider()

            ScrollView {
                VStack(alignment: .leading, spacing: 10) {
                    ForEach(columns, id: \.self) { key in
                        let spec = list.fields[key]
                        VStack(alignment: .leading, spacing: 4) {
                            HStack(spacing: 4) {
                                Text(key)
                                    .font(.system(size: 12, weight: .medium))
                                if spec?.required == true {
                                    Text("*").foregroundStyle(PiTaskTheme.errorColor)
                                }
                                if let type = spec?.type {
                                    Text(type.rawValue)
                                        .font(.system(size: 10, design: .monospaced))
                                        .foregroundStyle(.tertiary)
                                }
                            }
                            fieldEditorControl(key: key, spec: spec, binding: Binding(
                                get: { draftValues[key] ?? "" },
                                set: { draftValues[key] = $0 }
                            ))
                        }
                    }
                }
            }
            .frame(maxHeight: 360)

            Divider()

            HStack {
                Spacer()
                Button(L10n.t("取消", "Cancel")) { dismiss() }
                    .buttonStyle(PiTaskGhostButtonStyle())
                Button(L10n.t("保存行", "Save Row")) {
                    let built = buildJSONValues(from: draftValues, fields: list.fields, columns: columns)
                    if appState.upsertListItem(listId: list.id, recordId: nil, data: built) {
                        dismiss()
                    }
                }
                .buttonStyle(PiTaskPrimaryButtonStyle(accent: PiTaskModuleAccent.task.color))
            }
        }
        .padding(18)
        .frame(width: 520)
    }
}

@MainActor
@ViewBuilder
private func fieldEditorControl(
    key: String,
    spec: ListFieldDefinition?,
    binding: Binding<String>
) -> some View {
    if spec?.type == .select, let options = spec?.options, !options.isEmpty {
        Picker("", selection: binding) {
            Text(L10n.t("（未选择）", "(None)")).tag("")
            ForEach(options, id: \.self) { opt in
                Text(opt).tag(opt)
            }
        }
        .labelsHidden()
        .frame(maxWidth: 260, alignment: .leading)
    } else if spec?.type == .bool {
        Picker("", selection: binding) {
            Text("—").tag("")
            Text("true").tag("true")
            Text("false").tag("false")
        }
        .labelsHidden()
        .frame(width: 120, alignment: .leading)
    } else {
        PiTaskTextField(spec?.description ?? key, text: binding)
    }
}

private func buildJSONValues(
    from drafts: [String: String],
    fields: [String: ListFieldDefinition],
    columns: [String]
) -> [String: JSONValue] {
    var result: [String: JSONValue] = [:]
    for key in columns {
        let raw = (drafts[key] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !raw.isEmpty else { continue }
        switch fields[key]?.type {
        case .number:
            if let num = Double(raw) {
                result[key] = .number(num)
            } else {
                result[key] = .string(raw)
            }
        case .bool:
            result[key] = .bool(raw.lowercased() == "true")
        default:
            result[key] = .string(raw)
        }
    }
    return result
}
