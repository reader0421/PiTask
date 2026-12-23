import AppKit
import SwiftUI
import PiTaskCore
import PiTaskDesignSystem

/// Full Commit Graph View with Canvas multi-lane Bezier lines, branch filter, commit search,
/// commit detail inspector, and drill-down into Monaco Diff for any changed file.
struct CodeCommitGraphView: View {
    @Environment(PiTaskAppState.self) private var appState

    let repository: RepositoryDefinition
    let refreshToken: Int
    let onOpenFileInCode: (String, String?) -> Void

    @State private var selectedBranch = ""
    @State private var localBranches: [String] = []
    @State private var remoteBranches: [String] = []
    @State private var query = ""
    @State private var activeQuery = ""
    @State private var commits: [GitGraphCommit] = []
    @State private var hasMore = false
    @State private var unpulledCount = 0
    @State private var isLoading = false
    @State private var isLoadingMore = false
    @State private var isFetching = false
    @State private var errorMessage: String?

    @State private var selectedHash: String?
    @State private var commitDetail: GitCommitDetail?
    @State private var loadingDetail = false
    @State private var collapsedDetailDirs: Set<String> = []

    // Drill-down diff when user clicks a changed file in commit detail
    @State private var openedDiffCommit: (hash: String, initialPath: String, entries: [GitDiffFileEntry])?

    private static let rowHeight: CGFloat = 30
    private static let columnWidth: CGFloat = 14
    private static let maxColumns = 16
    private static let lanePalette: [Color] = [
        Color(red: 0.34, green: 0.65, blue: 1.00), // Blue
        Color(red: 0.25, green: 0.78, blue: 0.56), // Emerald
        Color(red: 0.96, green: 0.66, blue: 0.24), // Amber
        Color(red: 0.74, green: 0.49, blue: 0.98), // Purple
        Color(red: 0.96, green: 0.42, blue: 0.55), // Rose
        Color(red: 0.23, green: 0.78, blue: 0.85), // Cyan
        Color(red: 0.92, green: 0.54, blue: 0.30), // Orange
        Color(red: 0.56, green: 0.80, blue: 0.32), // Lime
    ]

    private var searchActive: Bool {
        !activeQuery.isEmpty
    }

    private var graphLayout: CommitGraphLayoutResult {
        searchActive ? CommitGraphLayoutResult(rows: [], width: 0) : CommitGraphLayoutResult.compute(for: commits)
    }

    private var graphWidth: CGFloat {
        guard !searchActive else { return 0 }
        let cols = min(max(1, graphLayout.width), Self.maxColumns)
        return CGFloat(cols) * Self.columnWidth + 8
    }

    private var branchColors: [String: Color] {
        var map: [String: Color] = [:]
        for (idx, row) in graphLayout.rows.enumerated() where idx < commits.count {
            let color = Self.laneColor(row.color)
            for ref in commits[idx].refs where ref.type == .local || ref.type == .remote {
                map[ref.name] = color
            }
        }
        return map
    }

    var body: some View {
        Group {
            if let opened = openedDiffCommit {
                CodeDiffWorkspaceView(
                    entries: opened.entries,
                    initialPath: opened.initialPath,
                    title: L10n.t("提交 \(opened.hash.prefix(8)) 改动文件", "Commit \(opened.hash.prefix(8)) Changes"),
                    loadDiff: { entry in
                        try await appState.gitService().commitFilePair(
                            repoPath: repository.path,
                            hash: opened.hash,
                            path: entry.path,
                            originalPath: entry.originalPath
                        )
                    },
                    onOpenInCode: { path in
                        onOpenFileInCode(path, opened.hash)
                    },
                    onClose: {
                        openedDiffCommit = nil
                    }
                )
            } else {
                mainGraphContent
            }
        }
        .task(id: "\(repository.id)-\(refreshToken)") {
            await loadInitial()
        }
    }

    private var mainGraphContent: some View {
        VStack(spacing: 0) {
            toolbar
            Rectangle().fill(PiTaskTheme.subtleBorder).frame(height: 1)

            HStack(spacing: 0) {
                commitListPane
                Rectangle().fill(PiTaskTheme.subtleBorder).frame(width: 1)
                detailInspectorPane
                    .frame(width: 340)
            }
        }
    }

    private var toolbar: some View {
        HStack(spacing: 8) {
            let branchOptions: [PiTaskSelectOption<String>] = [PiTaskSelectOption("", title: L10n.t("全部分支", "All Branches"))]
                + localBranches.map { PiTaskSelectOption($0, title: $0) }
                + remoteBranches.map { PiTaskSelectOption($0, title: L10n.t("远端 · \($0)", "Remote · \($0)")) }
            PiTaskSelect(
                selection: $selectedBranch,
                options: branchOptions,
                placeholder: L10n.t("全部分支", "All Branches"),
                icon: "arrow.triangle.branch",
                compact: true
            )
            .frame(width: 185)
            .onChange(of: selectedBranch) { _, _ in
                Task { await loadInitial() }
            }

            HStack(spacing: 6) {
                Image(systemName: "magnifyingglass")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                TextField(L10n.t("搜索提交信息，回车开始", "Search commit messages, press Enter"), text: $query)
                    .textFieldStyle(.plain)
                    .font(.system(size: 12))
                    .onSubmit {
                        activeQuery = query.trimmingCharacters(in: .whitespacesAndNewlines)
                        Task { await loadInitial() }
                    }
                if !query.isEmpty || searchActive {
                    Button {
                        query = ""
                        activeQuery = ""
                        Task { await loadInitial() }
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .frame(width: 240)
            .background(
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill(PiTaskTheme.inputBackground)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .stroke(PiTaskTheme.subtleBorder, lineWidth: 1)
            )

            Button {
                Task { await fetchAndReload() }
            } label: {
                if isFetching {
                    ProgressView().controlSize(.small)
                } else {
                    Label(L10n.t("Fetch 并刷新", "Fetch & Refresh"), systemImage: "arrow.clockwise")
                }
            }
            .buttonStyle(PiTaskGhostButtonStyle())
            .disabled(isFetching || isLoading)

            Spacer()

            Text(summaryText)
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
                .lineLimit(1)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 7)
        .background(PiTaskTheme.headerBackground)
    }

    private var summaryText: String {
        if searchActive {
            return L10n.t("搜索命中 \(commits.count) 条提交（搜索结果不显示分支线）", "Matched \(commits.count) commits (graph hidden during search)")
        }
        var parts = [L10n.t("已加载 \(commits.count) 个提交", "Loaded \(commits.count) commits")]
        if unpulledCount > 0 {
            parts.append(L10n.t("\(unpulledCount) 个未拉取（浅色）", "\(unpulledCount) unpulled (dimmed)"))
        }
        return parts.joined(separator: " · ")
    }

    private var commitListPane: some View {
        Group {
            if let errorMessage {
                PiTaskEmptyState(icon: "exclamationmark.triangle", title: errorMessage, accent: PiTaskTheme.errorColor)
            } else if isLoading && commits.isEmpty {
                VStack(spacing: 8) {
                    ProgressView()
                    Text(L10n.t("正在读取提交图谱…", "Loading commit graph…")).font(.caption).foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if commits.isEmpty {
                PiTaskEmptyState(
                    icon: "point.3.connected.trianglepath.dotted",
                    title: searchActive ? L10n.t("没有匹配的提交", "No matching commits") : L10n.t("暂无提交历史", "No commit history"),
                    accent: PiTaskModuleAccent.code.color
                )
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 0) {
                        ForEach(Array(commits.enumerated()), id: \.element.id) { index, commit in
                            let rowLayout = (!searchActive && index < graphLayout.rows.count) ? graphLayout.rows[index] : nil
                            commitRow(commit: commit, layout: rowLayout)
                        }
                        if hasMore {
                            HStack {
                                Spacer()
                                Button {
                                    Task { await loadMore() }
                                } label: {
                                    if isLoadingMore {
                                        ProgressView().controlSize(.small)
                                    } else {
                                        Text(L10n.t("加载更多提交…", "Load more commits…"))
                                    }
                                }
                                .buttonStyle(PiTaskGhostButtonStyle())
                                .disabled(isLoadingMore)
                                Spacer()
                            }
                            .padding(.vertical, 10)
                        }
                    }
                }
            }
        }
        .background(PiTaskTheme.canvasBackground)
    }

    private func commitRow(commit: GitGraphCommit, layout: CommitGraphRowLayout?) -> some View {
        let isSelected = commit.hash == selectedHash
        return Button {
            selectedHash = commit.hash
            Task { await loadDetail(hash: commit.hash) }
        } label: {
            HStack(spacing: 6) {
                if let layout {
                    Canvas { context, size in
                        drawGraphRow(context: &context, size: size, layout: layout)
                    }
                    .frame(width: graphWidth, height: Self.rowHeight)
                }

                HStack(spacing: 4) {
                    ForEach(commit.refs, id: \.self) { ref in
                        refPill(ref, laneColor: layout.map { Self.laneColor($0.color) })
                    }
                    Text(commit.subject)
                        .font(.system(size: 12.5, weight: isSelected ? .semibold : .regular))
                        .foregroundStyle(commit.unpulled ? .secondary : .primary)
                        .lineLimit(1)
                        .truncationMode(.tail)
                }
                .frame(maxWidth: .infinity, alignment: .leading)

                Text(commit.author)
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .frame(width: 96, alignment: .trailing)

                Text(Self.shortDate(commit.authoredAt))
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundStyle(.tertiary)
                    .frame(width: 110, alignment: .trailing)

                Text(commit.shortHash)
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundStyle(.secondary)
                    .frame(width: 62, alignment: .trailing)
            }
            .padding(.horizontal, 10)
            .frame(height: Self.rowHeight)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                isSelected
                    ? PiTaskModuleAccent.code.color.opacity(0.18)
                    : Color.clear
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .opacity(commit.unpulled ? 0.62 : 1.0)
    }

    private func drawGraphRow(context: inout GraphicsContext, size: CGSize, layout: CommitGraphRowLayout) {
        let midY = size.height / 2
        func xPos(_ col: Int) -> CGFloat {
            CGFloat(min(col, Self.maxColumns - 1)) * Self.columnWidth + Self.columnWidth / 2 + 2
        }

        func strokeSegment(_ line: CommitGraphLine, y1: CGFloat, y2: CGFloat) {
            let x1 = xPos(line.from)
            let x2 = xPos(line.to)
            var path = Path()
            path.move(to: CGPoint(x: x1, y: y1))
            if abs(x1 - x2) < 0.5 {
                path.addLine(to: CGPoint(x: x2, y: y2))
            } else {
                let mid = (y1 + y2) / 2
                path.addCurve(
                    to: CGPoint(x: x2, y: y2),
                    control1: CGPoint(x: x1, y: mid),
                    control2: CGPoint(x: x2, y: mid)
                )
            }
            let baseColor = Self.laneColor(line.color).opacity(line.dim ? 0.45 : 0.92)
            context.stroke(path, with: .color(baseColor), style: StrokeStyle(lineWidth: 2, lineCap: .round))
        }

        for line in layout.top {
            strokeSegment(line, y1: 0, y2: midY)
        }
        for line in layout.bottom {
            strokeSegment(line, y1: midY, y2: size.height)
        }

        let cx = xPos(layout.column)
        let dotColor = Self.laneColor(layout.color).opacity(layout.dim ? 0.55 : 1.0)
        let radius: CGFloat = layout.isMerge ? 3.8 : 4.0
        let rect = CGRect(x: cx - radius, y: midY - radius, width: radius * 2, height: radius * 2)
        if layout.isMerge {
            context.fill(Path(ellipseIn: rect), with: .color(PiTaskTheme.canvasBackground))
            context.stroke(Path(ellipseIn: rect), with: .color(dotColor), style: StrokeStyle(lineWidth: 2))
        } else {
            context.fill(Path(ellipseIn: rect), with: .color(dotColor))
        }
    }

    private func refPill(_ ref: GitCommitRef, laneColor: Color?) -> some View {
        let color: Color = {
            if ref.type == .tag { return PiTaskTheme.warnColor }
            if ref.type == .head { return PiTaskTheme.accent }
            return laneColor ?? PiTaskTheme.accent
        }()
        return HStack(spacing: 3) {
            if ref.type == .tag {
                Image(systemName: "tag.fill").font(.system(size: 8))
            } else if ref.isCurrent {
                Image(systemName: "checkmark").font(.system(size: 8, weight: .bold))
            }
            Text(ref.name)
                .font(.system(size: 10, weight: ref.isCurrent ? .bold : .medium, design: .monospaced))
                .lineLimit(1)
        }
        .padding(.horizontal, 5)
        .padding(.vertical, 1.5)
        .foregroundStyle(ref.isCurrent ? Color.white : color)
        .background(
            RoundedRectangle(cornerRadius: 4, style: .continuous)
                .fill(ref.isCurrent ? color : color.opacity(0.15))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 4, style: .continuous)
                .stroke(color.opacity(0.45), lineWidth: 0.75)
        )
    }

    // MARK: - Right Commit Detail Panel

    private var detailInspectorPane: some View {
        VStack(spacing: 0) {
            HStack {
                Text(L10n.t("提交详情", "Commit Details"))
                    .font(.system(size: 12, weight: .semibold))
                Spacer()
                if let detail = commitDetail {
                    Button {
                        appState.copyToClipboard(detail.hash, label: L10n.t("已复制提交哈希", "Commit hash copied"))
                    } label: {
                        Label(String(detail.hash.prefix(8)), systemImage: "doc.on.doc")
                    }
                    .buttonStyle(PiTaskGhostButtonStyle())
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 7)
            .background(PiTaskTheme.headerBackground)

            Rectangle().fill(PiTaskTheme.subtleBorder).frame(height: 1)

            if selectedHash == nil {
                PiTaskEmptyState(
                    icon: "cursorarrow.click",
                    title: L10n.t("点击左侧提交", "Select a Commit"),
                    subtitle: L10n.t("查看提交信息、所在分支和改动文件", "Inspect commit metadata, branches, and changed files"),
                    accent: PiTaskModuleAccent.code.color
                )
            } else if loadingDetail {
                VStack(spacing: 8) {
                    ProgressView()
                    Text(L10n.t("正在读取提交详情…", "Loading commit details…")).font(.caption).foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if let detail = commitDetail {
                ScrollView {
                    VStack(alignment: .leading, spacing: 14) {
                        VStack(alignment: .leading, spacing: 6) {
                            Text(detail.subject)
                                .font(.system(size: 13.5, weight: .semibold))
                                .textSelection(.enabled)
                            if !detail.body.isEmpty {
                                Text(detail.body)
                                    .font(.system(size: 12))
                                    .foregroundStyle(.secondary)
                                    .textSelection(.enabled)
                            }
                        }

                        VStack(alignment: .leading, spacing: 5) {
                            detailMetaRow(L10n.t("提交", "Commit"), value: detail.hash, mono: true)
                            detailMetaRow(L10n.t("作者", "Author"), value: "\(detail.author) · \(Self.shortDate(detail.authoredAt))")
                            if detail.committer != detail.author {
                                detailMetaRow(L10n.t("提交者", "Committer"), value: detail.committer)
                            }
                            detailMetaRow(
                                L10n.t("父提交", "Parents"),
                                value: detail.parents.isEmpty ? L10n.t("无（首次提交）", "None (initial commit)") : detail.parents.map { String($0.prefix(8)) }.joined(separator: ", "),
                                mono: !detail.parents.isEmpty
                            )
                        }

                        Divider()

                        VStack(alignment: .leading, spacing: 6) {
                            Text(L10n.t("包含此提交的分支", "Branches Containing Commit"))
                                .font(.system(size: 11.5, weight: .semibold))
                                .foregroundStyle(.secondary)

                            branchChipsRow(
                                label: L10n.t("本地", "Local"),
                                items: detail.localBranches,
                                current: detail.currentBranch,
                                type: .local,
                                empty: L10n.t("无", "None")
                            )
                            branchChipsRow(
                                label: L10n.t("远端", "Remote"),
                                items: detail.remoteBranches,
                                current: nil,
                                type: .remote,
                                empty: L10n.t("无（尚未推送或未 Fetch）", "None (not pushed or fetched)")
                            )
                            if !detail.tags.isEmpty {
                                branchChipsRow(
                                    label: L10n.t("标签", "Tags"),
                                    items: detail.tags,
                                    current: nil,
                                    type: .tag,
                                    empty: ""
                                )
                            }
                        }

                        Divider()

                        VStack(alignment: .leading, spacing: 6) {
                            HStack(spacing: 6) {
                                Text(L10n.t("改动文件", "Changed Files"))
                                    .font(.system(size: 11.5, weight: .semibold))
                                    .foregroundStyle(.secondary)
                                PiTaskStatusBadge("\(detail.changedFiles.count)", tone: .neutral)
                                if detail.parents.count > 1 {
                                    Text(L10n.t("与第一父提交比较", "Compared against first parent"))
                                        .font(.system(size: 10.5))
                                        .foregroundStyle(.tertiary)
                                }
                            }

                            if detail.changedFiles.isEmpty {
                                Text(L10n.t("这个提交没有文件改动", "No file changes in this commit"))
                                    .font(.caption)
                                    .foregroundStyle(.tertiary)
                            } else {
                                let rows = DiffFileTreeBuilder.visibleRows(
                                    for: detail.changedFiles,
                                    collapsedPaths: collapsedDetailDirs
                                )
                                VStack(alignment: .leading, spacing: 1) {
                                    ForEach(rows) { row in
                                        detailFileTreeRow(row, detail: detail)
                                    }
                                }
                            }
                        }
                    }
                    .padding(12)
                }
            }
        }
        .background(PiTaskTheme.sidebarBackground)
    }

    private func detailMetaRow(_ label: String, value: String, mono: Bool = false) -> some View {
        HStack(alignment: .top, spacing: 8) {
            Text(label)
                .font(.system(size: 11))
                .foregroundStyle(.tertiary)
                .frame(width: 44, alignment: .leading)
            Text(value)
                .font(mono ? .system(size: 11, design: .monospaced) : .system(size: 11.5))
                .foregroundStyle(.secondary)
                .textSelection(.enabled)
        }
    }

    private func branchChipsRow(
        label: String,
        items: [String],
        current: String?,
        type: GitCommitRefType,
        empty: String
    ) -> some View {
        HStack(alignment: .top, spacing: 6) {
            Text(label)
                .font(.system(size: 11))
                .foregroundStyle(.tertiary)
                .frame(width: 30, alignment: .leading)
            if items.isEmpty {
                Text(empty)
                    .font(.system(size: 11))
                    .foregroundStyle(.tertiary)
            } else {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 70), spacing: 4)], alignment: .leading, spacing: 4) {
                    ForEach(items.prefix(12), id: \.self) { name in
                        refPill(
                            GitCommitRef(name: name, type: type, isCurrent: name == current),
                            laneColor: branchColors[name]
                        )
                    }
                }
            }
        }
    }

    @ViewBuilder
    private func detailFileTreeRow(_ row: DiffTreeRow, detail: GitCommitDetail) -> some View {
        switch row.kind {
        case let .directory(count):
            let expanded = !collapsedDetailDirs.contains(row.path)
            Button {
                if expanded { collapsedDetailDirs.insert(row.path) }
                else { collapsedDetailDirs.remove(row.path) }
            } label: {
                HStack(spacing: 5) {
                    Image(systemName: expanded ? "chevron.down" : "chevron.right")
                        .font(.system(size: 9, weight: .semibold))
                        .foregroundStyle(.secondary)
                        .frame(width: 10)
                    Image(systemName: "folder.fill")
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                    Text(row.name)
                        .font(.system(size: 11.5))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                    Spacer()
                    Text("\(count)")
                        .font(.system(size: 10, design: .monospaced))
                        .foregroundStyle(.tertiary)
                }
                .padding(.leading, CGFloat(4 + row.depth * 14))
                .padding(.vertical, 3.5)
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

        case let .file(entry):
            Button {
                openedDiffCommit = (hash: detail.hash, initialPath: entry.path, entries: detail.changedFiles)
            } label: {
                HStack(spacing: 5) {
                    Text(entry.state)
                        .font(.system(size: 10, weight: .bold, design: .monospaced))
                        .foregroundStyle(DiffFileTreeBuilder.stateColor(entry.state))
                        .frame(width: 14)
                    Text(row.name)
                        .font(.system(size: 11.5, design: .monospaced))
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Spacer()
                    Image(systemName: "chevron.right")
                        .font(.system(size: 9))
                        .foregroundStyle(.tertiary)
                }
                .padding(.leading, CGFloat(12 + row.depth * 14))
                .padding(.trailing, 4)
                .padding(.vertical, 4)
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help(L10n.t("点击查看 \(entry.path) 的 Monaco Diff", "Click to view Monaco diff for \(entry.path)"))
        }
    }

    // MARK: - Data Loading

    private func loadInitial() async {
        isLoading = true
        errorMessage = nil
        do {
            let page = try await appState.gitService().commitGraph(
                repoPath: repository.path,
                branch: selectedBranch.isEmpty ? nil : selectedBranch,
                query: activeQuery.isEmpty ? nil : activeQuery,
                skip: 0,
                limit: 120
            )
            commits = page.commits
            hasMore = page.hasMore
            localBranches = page.localBranches
            remoteBranches = page.remoteBranches
            unpulledCount = page.unpulledCount
            if let current = selectedHash, commits.contains(where: { $0.hash == current }) {
                await loadDetail(hash: current)
            } else if let first = commits.first {
                selectedHash = first.hash
                await loadDetail(hash: first.hash)
            } else {
                selectedHash = nil
                commitDetail = nil
            }
        } catch {
            errorMessage = error.localizedDescription
        }
        isLoading = false
    }

    private func loadMore() async {
        guard !isLoadingMore, hasMore else { return }
        isLoadingMore = true
        do {
            let page = try await appState.gitService().commitGraph(
                repoPath: repository.path,
                branch: selectedBranch.isEmpty ? nil : selectedBranch,
                query: activeQuery.isEmpty ? nil : activeQuery,
                skip: commits.count,
                limit: 120
            )
            commits.append(contentsOf: page.commits)
            hasMore = page.hasMore
        } catch {
            errorMessage = error.localizedDescription
        }
        isLoadingMore = false
    }

    private func fetchAndReload() async {
        isFetching = true
        _ = try? await appState.gitService().fetch(repoPath: repository.path)
        isFetching = false
        await loadInitial()
    }

    private func loadDetail(hash: String) async {
        loadingDetail = true
        collapsedDetailDirs = []
        do {
            commitDetail = try await appState.gitService().commitDetail(repoPath: repository.path, hash: hash)
        } catch {
            commitDetail = nil
        }
        loadingDetail = false
    }

    private static func laneColor(_ index: Int) -> Color {
        lanePalette[abs(index) % lanePalette.count]
    }

    private static func shortDate(_ iso: String) -> String {
        ISO8601Clock.formatLocal(iso, includeSeconds: false)
    }
}
