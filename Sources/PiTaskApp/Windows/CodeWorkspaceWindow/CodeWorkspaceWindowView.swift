import AppKit
import SwiftUI
import PiTaskCore
import PiTaskDesignSystem

private enum CodeSidebarSelection: Hashable {
    case attention
    case repository(String)
}

/// Primary Single-Window Code Workspace:
/// - Left collapsible sidebar: "待处理" attention dashboard + Collapsible Project -> Repository tree
/// - Right pane: switches directly between repositories in the same window (with optional pop-out window button)
struct CodeWorkspaceWindowView: View {
    @Environment(PiTaskAppState.self) private var appState
    @Environment(\.openWindow) private var openWindow

    @State private var selection: CodeSidebarSelection = .attention
    @State private var searchText = ""
    @State private var expandedProjectIDs: Set<String> = []
    @State private var sidebarHidden = false
    @State private var busyRepoIDs: Set<String> = []
    @State private var isBatchPushing = false
    @State private var actionFeedback: String?
    @State private var showOpenerSettingsSheet = false
    @State private var showArchivedProjects = false
    @State private var addRepoForProject: ProjectDefinition?
    @State private var showGlobalAddRepoSheet = false
    @State private var pendingRemoveRepo: (project: ProjectDefinition, repo: RepositoryDefinition)?
    @State private var pendingRenameRepo: RenameRepoTarget?

    private struct RenameRepoTarget: Identifiable {
        let project: ProjectDefinition
        let repo: RepositoryDefinition
        var id: String { repo.id }
    }

    private var visibleProjects: [ProjectDefinition] {
        showArchivedProjects ? appState.projects : appState.projects.filter { !$0.archived }
    }

    private var archivedProjectCount: Int {
        appState.projects.filter(\.archived).count
    }

    private var scanByRepoID: [String: RepoScanItem] {
        Dictionary(uniqueKeysWithValues: appState.repoScanItems.map { ($0.repositoryId, $0) })
    }

    private var totalRepoCount: Int {
        visibleProjects.reduce(0) { $0 + $1.repositories.count }
    }

    private var attentionItems: [RepoScanItem] {
        let visibleRepoIDs = Set(visibleProjects.flatMap { $0.repositories.map(\.id) })
        return appState.repoScanItems.filter { visibleRepoIDs.contains($0.repositoryId) && $0.status.isAbnormal }
    }

    private var safePushableItems: [RepoScanItem] {
        attentionItems.filter { isSafePushable($0.status) }
    }

    private var manualAttentionItems: [RepoScanItem] {
        attentionItems.filter { !isSafePushable($0.status) || $0.status.dirty }
    }

    private var filteredProjects: [(project: ProjectDefinition, repos: [RepositoryDefinition])] {
        let tokens = searchText
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
            .split(whereSeparator: { $0.isWhitespace })
            .map(String.init)
        if tokens.isEmpty {
            return visibleProjects.map { ($0, $0.repositories) }
        }
        return visibleProjects.compactMap { project in
            let projectHaystack = Self.searchableText([
                project.name,
                project.slug,
                project.description,
                project.tags.joined(separator: " "),
            ])
            let matchedRepos = project.repositories.filter { repo in
                let scan = scanByRepoID[repo.id]
                let dirName = URL(fileURLWithPath: repo.path).lastPathComponent
                let combinedHaystack = projectHaystack + " " + Self.searchableText([
                    repo.name,
                    repo.slug,
                    dirName,
                    repo.path,
                    scan?.status.branch ?? "",
                ])
                return tokens.allSatisfy { combinedHaystack.contains($0) }
            }
            if !matchedRepos.isEmpty {
                return (project, matchedRepos)
            }
            if tokens.allSatisfy({ projectHaystack.contains($0) }) {
                return (project, project.repositories)
            }
            return nil
        }
    }

    /// Builds a lowercased search haystack containing original text, full pinyin (no spaces),
    /// and pinyin initials so Chinese, English, aliases, folder names, and abbreviations all match.
    private static func searchableText(_ fields: [String]) -> String {
        let joined = fields.filter { !$0.isEmpty }.joined(separator: " ")
        guard !joined.isEmpty else { return "" }
        let lower = joined.lowercased()
        guard let latin = lower.applyingTransform(.toLatin, reverse: false)?
            .applyingTransform(.stripDiacritics, reverse: false)
        else {
            return lower
        }
        let words = latin.split(whereSeparator: { !$0.isLetter && !$0.isNumber })
        let fullPinyin = words.joined()
        let initials = String(words.compactMap(\.first))
        return "\(lower) \(latin) \(fullPinyin) \(initials)"
    }

    private var selectedResolvedRepo: (project: ProjectDefinition, repo: RepositoryDefinition)? {
        guard case let .repository(repoID) = selection else { return nil }
        return appState.findProjectAndRepo(byRepoID: repoID)
    }

    var body: some View {
        VStack(spacing: 0) {
            PiTaskWindowHeader(title: "代码", module: .code) {
                HStack(spacing: 8) {
                    Button {
                        sidebarHidden.toggle()
                    } label: {
                        Image(systemName: "sidebar.leading")
                    }
                    .buttonStyle(PiTaskGhostButtonStyle())
                    .help(sidebarHidden ? "显示项目仓库树" : "收起项目仓库树")

                    PiTaskStatusBadge("仓库 \(totalRepoCount)", tone: .neutral)
                    PiTaskStatusBadge(
                        attentionItems.count > 0 ? "待处理 \(attentionItems.count)" : "状态正常",
                        tone: attentionItems.count > 0 ? .warn : .ok,
                        showDot: true
                    )

                    Button {
                        showGlobalAddRepoSheet = true
                    } label: {
                        Label("添加仓库", systemImage: "plus")
                    }
                    .buttonStyle(PiTaskGhostButtonStyle())
                    .disabled(visibleProjects.isEmpty)
                    .help("为指定项目绑定新的本地 Git 代码库")

                    Button {
                        showOpenerSettingsSheet = true
                    } label: {
                        Label("Opener 设置", systemImage: "slider.horizontal.3")
                    }
                    .buttonStyle(PiTaskGhostButtonStyle())
                    .help("管理全局 Opener 与默认打开工具")

                    Button {
                        Task { await appState.scanAllRepositories() }
                    } label: {
                        if appState.isScanningRepos {
                            ProgressView().controlSize(.small)
                        } else {
                            Label("全量扫描", systemImage: "arrow.triangle.2.circlepath")
                        }
                    }
                    .buttonStyle(PiTaskPrimaryButtonStyle(accent: PiTaskModuleAccent.code.color))
                    .disabled(appState.isScanningRepos)
                }
            }

            if sidebarHidden {
                mainWorkspacePane
            } else {
                PiTaskSplitLayout(sidebarWidth: 260, minSidebarWidth: 200, maxSidebarWidth: 400) {
                    projectRepoTreeSidebar
                } detail: {
                    mainWorkspacePane
                }
            }
        }
        .sheet(isPresented: $showOpenerSettingsSheet) {
            CodeOpenerSettingsSheet()
                .environment(appState)
        }
        .sheet(item: $addRepoForProject, onDismiss: {
            Task { await appState.scanAllRepositories() }
        }) { project in
            CodeGlobalAddRepoSheet(projects: [project])
                .environment(appState)
        }
        .sheet(isPresented: $showGlobalAddRepoSheet, onDismiss: {
            Task { await appState.scanAllRepositories() }
        }) {
            CodeGlobalAddRepoSheet(projects: visibleProjects)
                .environment(appState)
        }
        .sheet(item: $pendingRenameRepo) { target in
            CodeRenameRepoSheet(project: target.project, repo: target.repo)
                .environment(appState)
        }
        .alert(
            "移除代码库？",
            isPresented: Binding(
                get: { pendingRemoveRepo != nil },
                set: { if !$0 { pendingRemoveRepo = nil } }
            ),
            presenting: pendingRemoveRepo
        ) { target in
            Button("取消", role: .cancel) {
                pendingRemoveRepo = nil
            }
            Button("确认移除", role: .destructive) {
                let removedID = target.repo.id
                appState.removeProjectRepository(projectRef: target.project.id, repoRef: removedID)
                if selection == .repository(removedID) {
                    selection = .attention
                }
                pendingRemoveRepo = nil
                Task { await appState.scanAllRepositories() }
            }
        } message: { target in
            Text("将把「\(target.repo.name)」从项目「\(target.project.name)」中移除登记（不会删除本地磁盘文件）。")
        }
        .onAppear {
            consumeRequestedCodeRepositoryIfNeeded()
        }
        .onChange(of: appState.requestedCodeRepositoryID) { _, _ in
            consumeRequestedCodeRepositoryIfNeeded()
        }
        .onChange(of: appState.turnEndedCounter) { _, _ in
            Task { await appState.scanAllRepositories() }
        }
        .task {
            consumeRequestedCodeRepositoryIfNeeded()
            if appState.repoScanItems.isEmpty && !visibleProjects.isEmpty {
                await appState.scanAllRepositories()
            }
            // If nothing needs attention on launch, default directly to the first repository
            if selection == .attention, attentionItems.isEmpty,
               let firstRepo = visibleProjects.first?.repositories.first
            {
                selection = .repository(firstRepo.id)
            }
        }
        .frame(minWidth: 1120, minHeight: 700)
    }

    private func consumeRequestedCodeRepositoryIfNeeded() {
        guard let targetID = appState.requestedCodeRepositoryID else { return }
        selection = .repository(targetID)
        if let resolved = appState.findProjectAndRepo(byRepoID: targetID) {
            expandedProjectIDs.insert(resolved.project.id)
            if resolved.project.archived {
                showArchivedProjects = true
            }
        }
        appState.requestedCodeRepositoryID = nil
    }

    // MARK: - Left Sidebar: Attention + Collapsible Project -> Repository Tree

    private var projectRepoTreeSidebar: some View {
        VStack(alignment: .leading, spacing: 8) {
            Button {
                selection = .attention
            } label: {
                HStack(spacing: 8) {
                    Image(systemName: "tray.full.fill")
                        .font(.system(size: 12))
                        .foregroundStyle(appState.abnormalRepoCount > 0 ? PiTaskTheme.warnColor : .secondary)
                    Text("待处理")
                        .font(.system(size: 12.5, weight: selection == .attention ? .semibold : .medium))
                    Spacer()
                    if appState.abnormalRepoCount > 0 {
                        PiTaskStatusBadge("\(appState.abnormalRepoCount)", tone: .warn)
                    } else {
                        PiTaskStatusBadge("0", tone: .neutral)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .pitaskSidebarRow(isSelected: selection == .attention, accent: PiTaskModuleAccent.code.color)
            }
            .buttonStyle(.plain)
            .padding(.horizontal, 8)
            .padding(.top, 10)

            PiTaskSearchField("搜别名 / 目录 / 拼音 / 分支...", text: $searchText)
                .padding(.horizontal, 10)

            Rectangle().fill(PiTaskTheme.subtleBorder).frame(height: 1)

            ScrollView {
                LazyVStack(alignment: .leading, spacing: 2) {
                    ForEach(filteredProjects, id: \.project.id) { item in
                        projectSection(project: item.project, repos: item.repos)
                    }
                }
                .padding(.horizontal, 6)
                .padding(.vertical, 6)
            }

            if archivedProjectCount > 0 {
                Rectangle().fill(PiTaskTheme.subtleBorder).frame(height: 1)
                Toggle("显示已归档项目 (\(archivedProjectCount))", isOn: $showArchivedProjects)
                    .toggleStyle(.checkbox)
                    .font(.system(size: 11.5))
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 7)
            }
        }
    }

    private func projectSection(project: ProjectDefinition, repos: [RepositoryDefinition]) -> some View {
        let hasQuery = !searchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        let isCollapsed = !hasQuery && !expandedProjectIDs.contains(project.id)
        return VStack(alignment: .leading, spacing: 1) {
            HStack(spacing: 4) {
                Button {
                    if expandedProjectIDs.contains(project.id) {
                        expandedProjectIDs.remove(project.id)
                    } else {
                        expandedProjectIDs.insert(project.id)
                    }
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: isCollapsed ? "chevron.right" : "chevron.down")
                            .font(.system(size: 9, weight: .semibold))
                            .foregroundStyle(.tertiary)
                            .frame(width: 10)
                        Image(systemName: isCollapsed ? "folder" : "folder.fill")
                            .font(.system(size: 11))
                            .foregroundStyle(project.archived ? .tertiary : .secondary)
                        Text(project.name)
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(project.archived ? .tertiary : .secondary)
                            .lineLimit(1)
                        if project.archived {
                            Text("归档")
                                .font(.system(size: 9))
                                .padding(.horizontal, 4)
                                .padding(.vertical, 1)
                                .background(Color.secondary.opacity(0.16), in: Capsule())
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                        Text("\(repos.count)")
                            .font(.system(size: 10, design: .monospaced))
                            .foregroundStyle(.tertiary)
                    }
                    .padding(.leading, 6)
                    .padding(.vertical, 5)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)

                Button {
                    addRepoForProject = project
                } label: {
                    Image(systemName: "plus")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(.secondary)
                        .frame(width: 20, height: 20)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help("为「\(project.name)」添加代码库")
            }
            .padding(.trailing, 4)
            .contextMenu {
                Button("为「\(project.name)」添加代码库...") {
                    addRepoForProject = project
                }
            }

            if !isCollapsed {
                ForEach(repos) { repo in
                    repoTreeRow(project: project, repo: repo)
                }
            }
        }
        .padding(.bottom, 4)
    }

    private func repoTreeRow(project: ProjectDefinition, repo: RepositoryDefinition) -> some View {
        let isSelected = selection == .repository(repo.id)
        let scan = scanByRepoID[repo.id]
        let dotColor = healthDotColor(for: scan?.status)

        return Button {
            selection = .repository(repo.id)
        } label: {
            HStack(spacing: 6) {
                Circle()
                    .fill(dotColor)
                    .frame(width: 6.5, height: 6.5)

                VStack(alignment: .leading, spacing: 1) {
                    Text(repo.name)
                        .font(.system(size: 12, weight: isSelected ? .semibold : .regular))
                        .foregroundStyle(isSelected ? .primary : .secondary)
                        .lineLimit(1)
                    if let branch = scan?.status.branch, !branch.isEmpty {
                        Text(branch)
                            .font(.system(size: 10, design: .monospaced))
                            .foregroundStyle(.tertiary)
                            .lineLimit(1)
                    }
                }

                Spacer(minLength: 4)

                if let st = scan?.status {
                    HStack(spacing: 3) {
                        if st.dirty {
                            Text("\(st.changes.count)M")
                                .font(.system(size: 9.5, weight: .semibold, design: .monospaced))
                                .foregroundStyle(PiTaskTheme.warnColor)
                        }
                        if st.ahead > 0 {
                            Text("↑\(st.ahead)")
                                .font(.system(size: 9.5, weight: .semibold, design: .monospaced))
                                .foregroundStyle(PiTaskTheme.accent)
                        }
                        if st.behind > 0 {
                            Text("↓\(st.behind)")
                                .font(.system(size: 9.5, weight: .semibold, design: .monospaced))
                                .foregroundStyle(PiTaskTheme.errorColor)
                        }
                    }
                }
            }
            .padding(.leading, 18)
            .padding(.trailing, 8)
            .padding(.vertical, 5)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill(isSelected ? PiTaskModuleAccent.code.color.opacity(0.18) : Color.clear)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .contextMenu {
            Button("在独立窗口打开") {
                openWindow(id: "code-repo", value: repo.id)
            }
            Button("在 Finder 中显示") {
                NSWorkspace.shared.selectFile(nil, inFileViewerRootedAtPath: repo.path)
            }
            Button("复制路径") {
                appState.copyToClipboard(repo.path, label: "已复制路径")
            }
            Divider()
            Button("编辑显示名称...") {
                pendingRenameRepo = RenameRepoTarget(project: project, repo: repo)
            }
            Button("移除代码库...", role: .destructive) {
                pendingRemoveRepo = (project: project, repo: repo)
            }
        }
    }

    // MARK: - Right Main Pane (In-Window Repo Workspace or Pending Dashboard)

    @ViewBuilder
    private var mainWorkspacePane: some View {
        if appState.projects.isEmpty || totalRepoCount == 0 {
            PiTaskEmptyState(
                icon: "chevron.left.forwardslash.chevron.right",
                title: "尚未注册任何代码仓库",
                subtitle: "可通过右上角「+ 添加代码库」或 `pitask project repo add` 添加代码库",
                accent: PiTaskModuleAccent.code.color
            )
        } else if let resolved = selectedResolvedRepo {
            CodeRepositoryWorkspaceView(
                project: resolved.project,
                repository: resolved.repo,
                showPopOutButton: true
            )
        } else {
            attentionDashboardPane
        }
    }

    // MARK: - Pending Attention Dashboard

    private var attentionDashboardPane: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                HStack(alignment: .center) {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(attentionItems.isEmpty ? "当前无需处理" : "有 \(attentionItems.count) 个代码库需要处理")
                            .font(.system(size: 18, weight: .semibold))
                        Text("共 \(appState.projects.count) 个项目、\(totalRepoCount) 个代码库")
                            .font(.system(size: 12))
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button {
                        Task { await pushAllSafe() }
                    } label: {
                        if isBatchPushing {
                            ProgressView().controlSize(.small)
                        } else {
                            Label(
                                safePushableItems.isEmpty ? "批量安全推送" : "批量安全推送 \(safePushableItems.count) 个",
                                systemImage: "arrow.up.circle.fill"
                            )
                        }
                    }
                    .buttonStyle(PiTaskPrimaryButtonStyle(accent: PiTaskModuleAccent.code.color))
                    .disabled(safePushableItems.isEmpty || isBatchPushing)
                }

                if let actionFeedback {
                    HStack {
                        PiTaskStatusBadge(actionFeedback, tone: .ok, showDot: true)
                        Spacer()
                        Button("清除") { self.actionFeedback = nil }
                            .buttonStyle(.borderless)
                            .font(.caption)
                    }
                }

                if !safePushableItems.isEmpty {
                    VStack(alignment: .leading, spacing: 8) {
                        HStack(spacing: 6) {
                            Image(systemName: "arrow.up.circle.fill")
                                .foregroundStyle(PiTaskTheme.accent)
                            Text("可以安全推送")
                                .font(.system(size: 14, weight: .semibold))
                            PiTaskStatusBadge("\(safePushableItems.count)", tone: .neutral)
                        }

                        VStack(spacing: 6) {
                            ForEach(safePushableItems) { item in
                                safePushRow(item)
                            }
                        }
                    }
                }

                if !manualAttentionItems.isEmpty {
                    VStack(alignment: .leading, spacing: 8) {
                        HStack(spacing: 6) {
                            Image(systemName: "exclamationmark.circle.fill")
                                .foregroundStyle(PiTaskTheme.warnColor)
                            Text("需要人工处理")
                                .font(.system(size: 14, weight: .semibold))
                            PiTaskStatusBadge("\(manualAttentionItems.count)", tone: .warn)
                        }

                        VStack(spacing: 6) {
                            ForEach(manualAttentionItems) { item in
                                manualAttentionRow(item)
                            }
                        }
                    }
                }

                if attentionItems.isEmpty {
                    PiTaskEmptyState(
                        icon: "checkmark.seal.fill",
                        title: "所有代码库状态正常",
                        subtitle: "点击左侧任意仓库即可浏览代码、提交图谱与分支对比",
                        accent: PiTaskTheme.okColor
                    )
                    .frame(minHeight: 220)
                }
            }
            .padding(20)
        }
        .background(PiTaskTheme.canvasBackground)
    }

    private func safePushRow(_ item: RepoScanItem) -> some View {
        let isBusy = busyRepoIDs.contains(item.repositoryId)
        return HStack(spacing: 12) {
            Button {
                selection = .repository(item.repositoryId)
            } label: {
                HStack(spacing: 12) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(item.repositoryName)
                            .font(.system(size: 13, weight: .semibold))
                        Text(item.projectName)
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                    }
                    .frame(width: 180, alignment: .leading)

                    PiTaskStatusBadge(item.status.branch ?? "—", tone: .neutral)
                        .frame(width: 110, alignment: .leading)

                    Text("↑\(item.status.ahead) 个提交")
                        .font(.system(size: 12, weight: .semibold, design: .monospaced))
                        .foregroundStyle(PiTaskTheme.accent)
                        .frame(width: 86, alignment: .leading)

                    Text(item.status.unpushedCommits.first?.subject ?? "待推送提交")
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                    Spacer()
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            Button {
                Task { await pushSingle(item) }
            } label: {
                if isBusy {
                    ProgressView().controlSize(.small)
                } else {
                    Label("推送", systemImage: "arrow.up")
                }
            }
            .buttonStyle(PiTaskPrimaryButtonStyle(accent: PiTaskModuleAccent.code.color))
            .disabled(isBusy)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .background(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(PiTaskTheme.cardBackground)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .stroke(PiTaskTheme.subtleBorder, lineWidth: 1)
        )
    }

    private func manualAttentionRow(_ item: RepoScanItem) -> some View {
        Button {
            selection = .repository(item.repositoryId)
        } label: {
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(item.repositoryName)
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(.primary)
                    Text(item.projectName)
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                }
                .frame(width: 180, alignment: .leading)

                PiTaskStatusBadge(item.status.branch ?? "—", tone: .neutral)
                    .frame(width: 110, alignment: .leading)

                HStack(spacing: 6) {
                    if !item.status.isGitRepo {
                        PiTaskStatusBadge("非 Git 仓库", tone: .error)
                    } else {
                        if item.status.behind > 0 {
                            PiTaskStatusBadge("落后 ↓\(item.status.behind)", tone: .error)
                        }
                        if item.status.ahead > 0 {
                            PiTaskStatusBadge("领先 ↑\(item.status.ahead)", tone: .warn)
                        }
                        if item.status.upstream == nil {
                            PiTaskStatusBadge("未设上游", tone: .warn)
                        }
                        if let op = item.status.operation {
                            PiTaskStatusBadge(op.rawValue, tone: .error)
                        }
                    }
                }
                .frame(width: 180, alignment: .leading)

                if item.status.dirty {
                    PiTaskStatusBadge("\(item.status.changes.count) 个文件未提交", tone: .warn)
                }

                Spacer()

                HStack(spacing: 4) {
                    Text("查看")
                        .font(.system(size: 12, weight: .medium))
                    Image(systemName: "chevron.right")
                        .font(.system(size: 10))
                }
                .foregroundStyle(.secondary)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(PiTaskTheme.cardBackground)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .stroke(PiTaskTheme.subtleBorder, lineWidth: 1)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    // MARK: - Helpers

    private func isSafePushable(_ status: GitStatusReport) -> Bool {
        status.isGitRepo
            && !status.detached
            && status.operation == nil
            && status.upstream != nil
            && status.ahead > 0
            && status.behind == 0
    }

    private func healthDotColor(for status: GitStatusReport?) -> Color {
        guard let status else { return Color.secondary.opacity(0.4) }
        if !status.isGitRepo || status.dirty || status.behind > 0 || status.detached || status.operation != nil {
            return PiTaskTheme.errorColor
        }
        if status.upstream == nil || status.ahead > 0 {
            return PiTaskTheme.warnColor
        }
        return PiTaskTheme.okColor
    }

    private func pushSingle(_ item: RepoScanItem) async {
        busyRepoIDs.insert(item.repositoryId)
        defer { busyRepoIDs.remove(item.repositoryId) }
        do {
            try await appState.gitService().push(repoPath: item.path)
            actionFeedback = "已推送 \(item.projectName)/\(item.repositoryName)"
            await appState.scanAllRepositories()
        } catch {
            appState.errorMessage = "推送失败：\(error.localizedDescription)"
        }
    }

    private func pushAllSafe() async {
        isBatchPushing = true
        defer { isBatchPushing = false }
        var okCount = 0
        var failMessages: [String] = []
        for item in safePushableItems {
            do {
                try await appState.gitService().push(repoPath: item.path)
                okCount += 1
            } catch {
                failMessages.append("\(item.repositoryName): \(error.localizedDescription)")
            }
        }
        await appState.scanAllRepositories()
        if failMessages.isEmpty {
            actionFeedback = "批量安全推送完成，共推送 \(okCount) 个仓库"
        } else {
            appState.errorMessage = "成功 \(okCount) 个，失败 \(failMessages.count) 个：\(failMessages.first ?? "")"
        }
    }
}

private struct CodeGlobalAddRepoSheet: View {
    @Environment(PiTaskAppState.self) private var appState
    @Environment(\.dismiss) private var dismiss

    let projects: [ProjectDefinition]

    @State private var selectedProjectId: String = ""
    @State private var repoPath = ""
    @State private var name = ""
    @State private var slug = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 2) {
                Text("添加代码仓库")
                    .font(.system(size: 15, weight: .semibold))
                Text("选择所属项目与本地 Git 仓库目录，自动纳入代码工作台扫描。")
                    .font(.system(size: 11.5))
                    .foregroundStyle(.secondary)
            }

            PiTaskFormField("所属项目") {
                PiTaskSelect(
                    selection: $selectedProjectId,
                    options: projects.map { PiTaskSelectOption($0.id, title: $0.name) },
                    icon: "folder"
                )
            }

            PiTaskFormField("本地仓库目录", hint: "必填") {
                HStack(spacing: 8) {
                    PiTaskTextField("/Users/.../repo", text: $repoPath, monospaced: true)
                    Button("选择目录") {
                        let panel = NSOpenPanel()
                        panel.canChooseFiles = false
                        panel.canChooseDirectories = true
                        panel.allowsMultipleSelection = false
                        if panel.runModal() == .OK, let url = panel.url {
                            repoPath = url.path
                            if name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                                name = url.lastPathComponent
                            }
                        }
                    }
                    .buttonStyle(PiTaskGhostButtonStyle())
                }
            }

            HStack(spacing: 10) {
                PiTaskFormField("显示名称", hint: "留空则使用目录名") {
                    PiTaskTextField("例如：后台 API", text: $name)
                }
                PiTaskFormField("Slug", hint: "可选") {
                    PiTaskTextField("例如：backend-api", text: $slug, monospaced: true)
                }
            }

            HStack {
                Spacer()
                Button("取消") { dismiss() }
                    .buttonStyle(PiTaskGhostButtonStyle())
                    .keyboardShortcut(.cancelAction)
                Button("添加") {
                    let cleanPath = repoPath.trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !selectedProjectId.isEmpty, !cleanPath.isEmpty else { return }
                    appState.addProjectRepository(
                        projectRef: selectedProjectId,
                        path: cleanPath,
                        name: name,
                        slug: slug
                    )
                    dismiss()
                }
                .buttonStyle(PiTaskPrimaryButtonStyle(accent: PiTaskModuleAccent.code.color))
                .disabled(selectedProjectId.isEmpty || repoPath.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(18)
        .frame(width: 520)
        .background(PiTaskTheme.canvasBackground)
        .onAppear {
            if selectedProjectId.isEmpty, let first = projects.first {
                selectedProjectId = first.id
            }
        }
    }
}

private struct CodeRenameRepoSheet: View {
    @Environment(PiTaskAppState.self) private var appState
    @Environment(\.dismiss) private var dismiss

    let project: ProjectDefinition
    let repo: RepositoryDefinition

    @State private var displayName: String = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 2) {
                Text("编辑代码库显示名称")
                    .font(.system(size: 15, weight: .semibold))
                Text("\(project.name) · \(repo.path)")
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }

            PiTaskFormField("显示名称") {
                PiTaskTextField("输入新的代码库名称", text: $displayName)
            }

            HStack {
                Spacer()
                Button("取消") { dismiss() }
                    .buttonStyle(PiTaskGhostButtonStyle())
                    .keyboardShortcut(.cancelAction)
                Button("保存") {
                    appState.renameProjectRepository(projectRef: project.id, repoID: repo.id, newName: displayName)
                    dismiss()
                }
                .buttonStyle(PiTaskPrimaryButtonStyle(accent: PiTaskModuleAccent.code.color))
                .disabled(displayName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(18)
        .frame(width: 440)
        .background(PiTaskTheme.canvasBackground)
        .onAppear {
            displayName = repo.name
        }
    }
}
