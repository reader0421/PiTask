import AppKit
import PiTaskCore
import PiTaskDesignSystem
import SwiftUI

private enum CodePaneMode: String, CaseIterable, Identifiable {
    case changes
    case files
    case search
    case commits
    var id: String { rawValue }

    var label: String {
        switch self {
        case .changes: return L10n.t("变更", "Changes")
        case .files: return L10n.t("文件", "Files")
        case .search: return L10n.t("搜索", "Search")
        case .commits: return L10n.t("提交", "Commits")
        }
    }
}

private enum ViewerContent: Equatable {
    case empty
    case file(path: String, content: String, line: Int?)
    case diff(payload: FullFileDiffPayload)
}

struct CodeWorkspaceWindowView: View {
    @Bindable var appState: PiTaskAppState

    @State private var selectedRepo: RepositoryDefinition?
    @State private var statusByRepoPath: [String: RepoGitStatus] = [:]
    @State private var mode: CodePaneMode = .changes

    @State private var fileTree: [RepoFileNode] = []
    @State private var searchQuery = ""
    @State private var searchMatches: [CodeSearchMatch] = []
    @State private var commits: [GitCommitSummary] = []
    @State private var selectedCommit: GitCommitSummary?
    @State private var commitFiles: [String] = []

    @State private var viewer: ViewerContent = .empty
    @State private var sideBySide = true
    @State private var diffCommand: MonacoDiffCommand?
    @State private var diffChangeCount = 0
    @State private var commitMessage = ""
    @State private var branches: [String] = []
    @State private var statusBanner: String?
    @State private var repoSwitcherWidth: CGFloat = 228
    @State private var explorerWidth: CGFloat = 285
    @State private var repoDragStart: CGFloat?
    @State private var explorerDragStart: CGFloat?

    private var openers: [OpenerDefinition] {
        (try? PiTaskConfig.load(from: appState.env.paths))?.openers ?? PiTaskConfig.defaultOpeners
    }

    var body: some View {
        VStack(spacing: 0) {
            PiTaskWindowHeader(
                title: L10n.t("综合代码检视", "Code Workspace"),
                subtitle: selectedRepo?.path ?? L10n.t("多项目 × 多代码库空间", "Multi-Project / Multi-Repo"),
                module: .code
            ) {
                HStack(spacing: 6) {
                    if let repo = selectedRepo {
                        Menu {
                            ForEach(openers) { opener in
                                Button(opener.name) {
                                    try? appState.git.openWithOpener(opener, path: repo.path)
                                }
                            }
                        } label: {
                            Label(L10n.t("外部打开", "Open In"), systemImage: "arrow.up.forward.app")
                        }
                        .menuStyle(.borderlessButton)
                        .fixedSize()
                        .padding(.horizontal, 8)
                        .padding(.vertical, 4)
                        .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(PiTaskTheme.cardBackground))
                        .overlay(RoundedRectangle(cornerRadius: 7, style: .continuous).stroke(PiTaskTheme.strongBorder, lineWidth: 1))
                    }

                    Button {
                        Task {
                            await refreshAllRepoStatuses()
                            if let repo = selectedRepo { await loadRepoData(repo) }
                        }
                    } label: {
                        Label(L10n.t("刷新 Git", "Refresh Git"), systemImage: "arrow.clockwise")
                    }
                    .buttonStyle(PiTaskGhostButtonStyle())
                }
            }

            HStack(spacing: 0) {
                projectRepoSwitcher
                    .frame(width: repoSwitcherWidth)
                    .frame(maxHeight: .infinity)
                    .background(PiTaskTheme.sidebarBackground)

                PiTaskSplitDivider(
                    leadingBackground: PiTaskTheme.sidebarBackground,
                    trailingBackground: PiTaskTheme.headerBackground,
                    onDragBegan: { repoDragStart = repoSwitcherWidth },
                    onDragChanged: { delta in
                        let base = repoDragStart ?? repoSwitcherWidth
                        repoSwitcherWidth = min(max(base + delta, 180), 320)
                    },
                    onDragEnded: { repoDragStart = nil }
                )

                repoExplorerColumn
                    .frame(width: explorerWidth)
                    .frame(maxHeight: .infinity)
                    .background(PiTaskTheme.headerBackground)

                PiTaskSplitDivider(
                    leadingBackground: PiTaskTheme.headerBackground,
                    trailingBackground: PiTaskTheme.canvasBackground,
                    onDragBegan: { explorerDragStart = explorerWidth },
                    onDragChanged: { delta in
                        let base = explorerDragStart ?? explorerWidth
                        explorerWidth = min(max(base + delta, 220), 420)
                    },
                    onDragEnded: { explorerDragStart = nil }
                )

                monacoViewerColumn
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(PiTaskTheme.canvasBackground)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .background(PiTaskTheme.canvasBackground)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .task {
            await refreshAllRepoStatuses()
            if selectedRepo == nil {
                selectedRepo = appState.projects.first?.repositories.first
            }
            if let repo = selectedRepo {
                await loadRepoData(repo)
            }
        }
        .onChange(of: appState.turnEndedCounter) { _, _ in
            Task {
                await refreshAllRepoStatuses()
                if let repo = selectedRepo {
                    await refreshActiveRepoAfterTurn(repo)
                }
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            Task { await refreshAllRepoStatuses() }
        }
    }

    // MARK: - Left: Project -> Repository Spatial Switcher

    private var projectRepoSwitcher: some View {
        List {
            ForEach(appState.projects) { project in
                Section(project.name) {
                    if project.repositories.isEmpty {
                        Text(L10n.t("未绑定代码库", "No bound repositories"))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    } else {
                        ForEach(project.repositories) { repo in
                            let st = statusByRepoPath[repo.path]
                            Button {
                                selectedRepo = repo
                                viewer = .empty
                                Task { await loadRepoData(repo) }
                            } label: {
                                HStack(spacing: 6) {
                                    Image(systemName: st?.isGitRepo == true ? "chevron.left.forwardslash.chevron.right" : "folder")
                                        .font(.caption)
                                        .foregroundStyle(selectedRepo?.id == repo.id ? Color.accentColor : .secondary)
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(repo.name)
                                            .font(.subheadline.weight(selectedRepo?.id == repo.id ? .semibold : .regular))
                                            .lineLimit(1)
                                        if let st, st.isGitRepo {
                                            Text(st.branch)
                                                .font(.caption2.monospaced())
                                                .foregroundStyle(.secondary)
                                        }
                                    }
                                    Spacer()
                                    if let st, st.dirtyCount > 0 {
                                        Text("\(st.dirtyCount)")
                                            .font(.caption2.bold())
                                            .padding(.horizontal, 6)
                                            .padding(.vertical, 1)
                                            .background(Color.orange.opacity(0.2))
                                            .foregroundStyle(.orange)
                                            .clipShape(Capsule())
                                    }
                                }
                                .padding(.vertical, 2)
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
            }
        }
        .listStyle(.sidebar)
    }

    // MARK: - Middle: Changes / Files / Search / Commits

    private var repoExplorerColumn: some View {
        VStack(spacing: 0) {
            PiTaskSegmentedBar(
                selection: $mode,
                items: CodePaneMode.allCases.map { PiTaskSegmentedItem($0, title: $0.label) },
                compact: true
            )
            .padding(10)

            Rectangle().fill(PiTaskTheme.subtleBorder).frame(height: 1)

            if let repo = selectedRepo {
                switch mode {
                case .changes:
                    changesPane(repo: repo)
                case .files:
                    filesPane(repo: repo)
                case .search:
                    searchPane(repo: repo)
                case .commits:
                    commitsPane(repo: repo)
                }
            } else {
                ContentUnavailableView(L10n.t("请选择代码库", "Select a Repository"), systemImage: "folder.badge.gearshape")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
    }

    @ViewBuilder
    private func changesPane(repo: RepositoryDefinition) -> some View {
        let status = statusByRepoPath[repo.path]
        VStack(spacing: 0) {
            if let status, status.isGitRepo {
                if status.changedFiles.isEmpty {
                    ContentUnavailableView(L10n.t("工作区干净", "Working Tree Clean"), systemImage: "checkmark.circle")
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    List {
                        let stagedFiles = status.changedFiles.filter(\.staged)
                        let unstagedFiles = status.changedFiles.filter { !$0.staged }

                        if !stagedFiles.isEmpty {
                            Section(L10n.t("已暂存 (\(stagedFiles.count))", "Staged (\(stagedFiles.count))")) {
                                ForEach(stagedFiles) { file in
                                    changedFileRow(repo: repo, file: file)
                                }
                            }
                        }
                        if !unstagedFiles.isEmpty {
                            Section(L10n.t("未暂存变更 (\(unstagedFiles.count))", "Changes (\(unstagedFiles.count))")) {
                                ForEach(unstagedFiles) { file in
                                    changedFileRow(repo: repo, file: file)
                                }
                            }
                        }
                    }
                    .listStyle(.inset)
                }

                Divider()
                VStack(spacing: 6) {
                    TextField(L10n.t("输入提交说明…", "Commit message…"), text: $commitMessage)
                        .textFieldStyle(.roundedBorder)
                    HStack {
                        if !branches.isEmpty {
                            Menu(status.branch) {
                                ForEach(branches, id: \.self) { b in
                                    Button(b) {
                                        Task {
                                            try? await appState.git.checkoutBranch(repoPath: repo.path, branch: b)
                                            await loadRepoData(repo)
                                        }
                                    }
                                }
                            }
                            .font(.caption)
                        }
                        Spacer()
                        Button(L10n.t("提交", "Commit")) {
                            let msg = commitMessage
                            commitMessage = ""
                            Task {
                                do {
                                    try await appState.git.commit(repoPath: repo.path, message: msg)
                                    statusBanner = nil
                                    await loadRepoData(repo)
                                } catch {
                                    statusBanner = error.localizedDescription
                                }
                            }
                        }
                        .buttonStyle(.borderedProminent)
                        .disabled(commitMessage.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    }
                }
                .padding(10)
            } else {
                ContentUnavailableView(L10n.t("非 Git 仓库目录", "Not a Git Repository"), systemImage: "folder", description: Text(L10n.t("可切换到「文件」页签浏览目录内容。", "Browse files in the Files tab.")))
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
    }

    private func changedFileRow(repo: RepositoryDefinition, file: GitChangedFile) -> some View {
        HStack(spacing: 6) {
            Text(file.statusCode)
                .font(.caption2.monospaced().bold())
                .foregroundStyle(file.staged ? .green : .orange)
                .frame(width: 14)
            Button {
                Task {
                    let payload = await appState.git.readFullFileDiff(repoPath: repo.path, filePath: file.path, staged: file.staged)
                    viewer = .diff(payload: payload)
                }
            } label: {
                Text(file.path)
                    .font(.caption.monospaced())
                    .lineLimit(1)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .buttonStyle(.plain)

            Button {
                Task {
                    if file.staged {
                        try? await appState.git.unstage(repoPath: repo.path, paths: [file.path])
                    } else {
                        try? await appState.git.stage(repoPath: repo.path, paths: [file.path])
                    }
                    await refreshAllRepoStatuses()
                }
            } label: {
                Image(systemName: file.staged ? "minus.circle" : "plus.circle")
                    .font(.caption)
            }
            .buttonStyle(.borderless)
        }
    }

    private func filesPane(repo: RepositoryDefinition) -> some View {
        List {
            OutlineGroup(fileTree, children: \.children) { node in
                Button {
                    if !node.isDirectory {
                        Task {
                            if let content = try? await appState.git.readFileContent(repoPath: repo.path, relativePath: node.relativePath) {
                                viewer = .file(path: node.relativePath, content: content, line: nil)
                            }
                        }
                    }
                } label: {
                    Label(node.name, systemImage: node.isDirectory ? "folder" : "doc.text")
                        .font(.caption)
                        .lineLimit(1)
                }
                .buttonStyle(.plain)
            }
        }
        .listStyle(.inset)
    }

    private func searchPane(repo: RepositoryDefinition) -> some View {
        VStack(spacing: 0) {
            HStack {
                TextField(L10n.t("使用 rg / git grep 搜索代码…", "Search with rg / git grep…"), text: $searchQuery)
                    .textFieldStyle(.roundedBorder)
                    .onSubmit {
                        Task { searchMatches = await appState.git.search(repoPath: repo.path, query: searchQuery) }
                    }
                Button(L10n.t("搜索", "Go")) {
                    Task { searchMatches = await appState.git.search(repoPath: repo.path, query: searchQuery) }
                }
            }
            .padding(10)

            List(searchMatches) { match in
                Button {
                    Task {
                        if let content = try? await appState.git.readFileContent(repoPath: repo.path, relativePath: match.path) {
                            viewer = .file(path: match.path, content: content, line: match.line)
                        }
                    }
                } label: {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("\(match.path):\(match.line)")
                            .font(.caption2.monospaced().bold())
                        Text(match.snippet)
                            .font(.caption2.monospaced())
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                }
                .buttonStyle(.plain)
            }
            .listStyle(.inset)
        }
    }

    private func commitsPane(repo: RepositoryDefinition) -> some View {
        VStack(spacing: 0) {
            List(commits) { commit in
                Button {
                    selectedCommit = commit
                    Task {
                        commitFiles = await appState.git.commitChangedFiles(repoPath: repo.path, hash: commit.hash)
                    }
                } label: {
                    VStack(alignment: .leading, spacing: 2) {
                        HStack {
                            Text(commit.shortHash).font(.caption2.monospaced()).foregroundStyle(.secondary)
                            Spacer()
                            Text(commit.date).font(.caption2).foregroundStyle(.tertiary)
                        }
                        Text(commit.subject).font(.caption).lineLimit(1)
                    }
                }
                .buttonStyle(.plain)
            }
            .listStyle(.inset)

            if let commit = selectedCommit, !commitFiles.isEmpty {
                Divider()
                List(commitFiles, id: \.self) { filePath in
                    Button {
                        Task {
                            let payload = await appState.git.commitFileDiff(repoPath: repo.path, hash: commit.hash, filePath: filePath)
                            viewer = .diff(payload: payload)
                        }
                    } label: {
                        Text(filePath).font(.caption.monospaced()).lineLimit(1)
                    }
                    .buttonStyle(.plain)
                }
                .frame(height: 160)
            }
        }
    }

    // MARK: - Right: Offline Monaco Viewer (`pitask-monaco://`)

    private var monacoViewerColumn: some View {
        VStack(spacing: 0) {
            if let banner = statusBanner {
                HStack {
                    Text(banner).font(.caption).foregroundStyle(.red)
                    Spacer()
                    Button("Dismiss") { statusBanner = nil }.font(.caption).buttonStyle(.borderless)
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 6)
                .background(Color.red.opacity(0.1))
            }

            switch viewer {
            case .empty:
                ContentUnavailableView(
                    L10n.t("完整上下文代码与 Diff 检视器", "Full-Context Code & Diff Viewer"),
                    systemImage: "doc.text.magnifyingglass",
                    description: Text(L10n.t("在左侧选择变更文件、目录文件或提交记录，使用本地离线 Monaco 检视。", "Select a changed file, repo file, or commit on the left to inspect with offline Monaco."))
                )
                .frame(maxWidth: .infinity, maxHeight: .infinity)

            case let .file(path, content, line):
                HStack {
                    Text(path).font(.caption.monospaced().weight(.semibold))
                    Spacer()
                    Text(L10n.t("离线 Monaco", "Offline Monaco")).font(.caption2).foregroundStyle(.secondary)
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
                Divider()
                MonacoFileView(content: content, path: path, line: line)

            case let .diff(payload):
                HStack(spacing: 10) {
                    Text(payload.path).font(.caption.monospaced().weight(.semibold))
                    if diffChangeCount > 0 {
                        Text(L10n.t("\(diffChangeCount) 处变更", "\(diffChangeCount) changes"))
                            .font(.caption2.monospaced())
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button { diffCommand = MonacoDiffCommand(.previous) } label: { Image(systemName: "chevron.up") }
                        .buttonStyle(.borderless)
                    Button { diffCommand = MonacoDiffCommand(.next) } label: { Image(systemName: "chevron.down") }
                        .buttonStyle(.borderless)
                    Picker(L10n.t("对比模式", "Diff Style"), selection: $sideBySide) {
                        Text(L10n.t("并排对比", "Side-by-Side")).tag(true)
                        Text(L10n.t("行内对比", "Inline")).tag(false)
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    .frame(width: 170)
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 6)
                Divider()
                if payload.isBinary {
                    ContentUnavailableView("Binary File", systemImage: "doc.zipper")
                } else {
                    MonacoDiffView(
                        original: payload.originalContent,
                        modified: payload.modifiedContent,
                        path: payload.path,
                        sideBySide: sideBySide,
                        command: diffCommand,
                        onChangeCount: { diffChangeCount = $0 }
                    )
                }
            }
        }
    }

    // MARK: - Async Data Loading

    private func refreshAllRepoStatuses() async {
        let allRepos = appState.projects.flatMap(\.repositories)
        await withTaskGroup(of: (String, RepoGitStatus).self) { group in
            for repo in allRepos {
                group.addTask {
                    let st = await appState.git.scanStatus(repoPath: repo.path)
                    return (repo.path, st)
                }
            }
            for await (path, st) in group {
                statusByRepoPath[path] = st
            }
        }
    }

    private func loadRepoData(_ repo: RepositoryDefinition) async {
        async let st = appState.git.scanStatus(repoPath: repo.path)
        async let tree = appState.git.listFileTree(repoPath: repo.path)
        async let log = appState.git.recentCommits(repoPath: repo.path)
        async let br = appState.git.listBranches(repoPath: repo.path)

        statusByRepoPath[repo.path] = await st
        fileTree = await tree
        commits = await log
        branches = await br
    }

    private func refreshActiveRepoAfterTurn(_ repo: RepositoryDefinition) async {
        statusByRepoPath[repo.path] = await appState.git.scanStatus(repoPath: repo.path)
        if case let .diff(current) = viewer {
            let refreshed = await appState.git.readFullFileDiff(repoPath: repo.path, filePath: current.path, staged: false)
            viewer = .diff(payload: refreshed)
        }
    }
}
