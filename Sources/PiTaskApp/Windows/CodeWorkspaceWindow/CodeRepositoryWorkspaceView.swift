import AppKit
import SwiftUI
import PiTaskCore
import PiTaskDesignSystem

enum CodeWorkspaceTab: String, CaseIterable, Identifiable {
    case code
    case commits
    case changes
    case unpushed
    case unpulled
    case compare

    var id: String { rawValue }

    var title: String {
        switch self {
        case .code: return L10n.t("代码", "Code")
        case .commits: return L10n.t("提交历史", "Commits")
        case .changes: return L10n.t("未提交", "Changes")
        case .unpushed: return L10n.t("未推送", "Unpushed")
        case .unpulled: return L10n.t("未拉取", "Unpulled")
        case .compare: return L10n.t("分支对比", "Compare")
        }
    }
}

/// Complete single-repository workspace embedded directly inside the main Code window
/// (and also reused by pop-out separate repository windows).
struct CodeRepositoryWorkspaceView: View {
    @Environment(PiTaskAppState.self) private var appState
    @Environment(\.openWindow) private var openWindow

    let project: ProjectDefinition
    let repository: RepositoryDefinition
    let showPopOutButton: Bool

    @State private var selectedTab: CodeWorkspaceTab = .code
    @State private var isBusy = false
    @State private var bannerMessage: String?
    @State private var localError: String?

    @State private var statusReport: GitStatusReport?
    @State private var branches: [GitBranchInfo] = []
    @State private var selectedBranchName = ""
    @State private var refreshToken = 0

    // Working changes mode
    @State private var stagedDiffMode = false

    // Unpushed / Unpulled commit drill-down
    @State private var openedSyncCommit: (hash: String, subject: String, entries: [GitDiffFileEntry])?

    // Code Browser jump target (from Diff -> "看源码")
    @State private var codeTarget: CodeFileTarget?

    // New branch / Opener sheet & window focus auto-refresh tracking
    @State private var showNewBranchSheet = false
    @State private var newBranchName = ""
    @State private var showOpenerSettingsSheet = false
    @State private var hostWindowNumber: Int?
    @State private var lastAutoRefreshAt: Date = .distantPast

    private var isGitRepo: Bool {
        statusReport?.isGitRepo ?? true
    }

    private var availableTabs: [CodeWorkspaceTab] {
        if !isGitRepo {
            return [.code]
        }
        return CodeWorkspaceTab.allCases
    }

    private var workingDiffEntries: [GitDiffFileEntry] {
        guard let changes = statusReport?.changes else { return [] }
        let filtered: [GitFileChange]
        if stagedDiffMode {
            filtered = changes.filter(\.staged)
        } else {
            filtered = changes.filter { $0.unstaged || $0.untracked || !$0.staged }
        }
        return filtered.map { change in
            let state: String
            if change.untracked {
                state = "?"
            } else {
                let c = stagedDiffMode ? change.code.first : change.code.dropFirst().first
                let ch = c.map(String.init) ?? "M"
                state = (ch == "." || ch == " ") ? "M" : ch
            }
            return GitDiffFileEntry(path: change.path, originalPath: change.originalPath, state: state)
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            repoHeaderBar
            Rectangle().fill(PiTaskTheme.subtleBorder).frame(height: 1)
            repoTabBar
            Rectangle().fill(PiTaskTheme.subtleBorder).frame(height: 1)
            tabContent
        }
        .background(
            RepoWindowTracker { windowNumber in
                hostWindowNumber = windowNumber
            }
        )
        .background(PiTaskTheme.canvasBackground)
        .task(id: repository.id) {
            selectedTab = .code
            openedSyncCommit = nil
            codeTarget = nil
            bannerMessage = nil
            localError = nil
            stagedDiffMode = false
            appState.recordRepoWindowUsage(repo: repository, project: project)
            consumeRequestedCodeFileJumpIfNeeded()
            await refreshAll()
        }
        .onChange(of: appState.requestedCodeFileJump?.relativePath) { _, _ in
            consumeRequestedCodeFileJumpIfNeeded()
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            triggerAutoRefreshIfEligible(targetWindow: NSApp.keyWindow)
        }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didBecomeKeyNotification)) { notification in
            triggerAutoRefreshIfEligible(targetWindow: notification.object as? NSWindow)
        }
        .onChange(of: appState.turnEndedCounter) { _, _ in
            Task { await refreshAll(silent: true) }
        }
        .sheet(isPresented: $showNewBranchSheet) {
            createBranchSheet
        }
        .sheet(isPresented: $showOpenerSettingsSheet) {
            CodeOpenerSettingsSheet()
                .environment(appState)
        }
    }

    private func consumeRequestedCodeFileJumpIfNeeded() {
        guard let jump = appState.requestedCodeFileJump, jump.repoID == repository.id else { return }
        selectedTab = .code
        codeTarget = CodeFileTarget(path: jump.relativePath, revision: nil, line: jump.line)
        appState.requestedCodeFileJump = nil
    }

    // MARK: - Repo Header Bar

    private var repoHeaderBar: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                VStack(alignment: .leading, spacing: 1) {
                    HStack(spacing: 6) {
                        Text(repository.name)
                            .font(.system(size: 13.5, weight: .semibold))
                        Text(project.name)
                            .font(.system(size: 11.5))
                            .foregroundStyle(.secondary)
                        if let statusReport {
                            if !statusReport.isGitRepo {
                                PiTaskStatusBadge(L10n.t("非 Git", "Not Git"), tone: .warn)
                            } else if statusReport.dirty {
                                PiTaskStatusBadge(L10n.t("未提交 \(statusReport.changes.count)", "\(statusReport.changes.count) dirty"), tone: .warn, showDot: true)
                            } else {
                                PiTaskStatusBadge("clean", tone: .ok, showDot: true)
                            }
                        }
                    }
                    Text(repository.path)
                        .font(.system(size: 10.5, design: .monospaced))
                        .foregroundStyle(.tertiary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }

                Spacer()

                if isGitRepo {
                    branchControls

                    if let statusReport {
                        if statusReport.ahead > 0 {
                            PiTaskStatusBadge("↑\(statusReport.ahead)", tone: .warn)
                        }
                        if statusReport.behind > 0 {
                            PiTaskStatusBadge("↓\(statusReport.behind)", tone: .error)
                        }
                    }

                    Button("Fetch") {
                        runAsync(label: "Fetch") {
                            try await appState.gitService().fetch(repoPath: repository.path)
                            await refreshAll()
                        }
                    }
                    .buttonStyle(PiTaskGhostButtonStyle())
                    .disabled(isBusy)

                    Button("Pull") {
                        runAsync(label: "Pull") {
                            try await appState.gitService().pull(repoPath: repository.path)
                            await refreshAll()
                        }
                    }
                    .buttonStyle(PiTaskGhostButtonStyle())
                    .disabled(isBusy)

                    Button("Push") {
                        runAsync(label: "Push") {
                            try await appState.gitService().push(repoPath: repository.path)
                            await refreshAll()
                        }
                    }
                    .buttonStyle(PiTaskGhostButtonStyle())
                    .disabled(isBusy)
                }

                Button {
                    Task { await refreshAll() }
                } label: {
                    if isBusy {
                        ProgressView().controlSize(.small)
                    } else {
                        Image(systemName: "arrow.clockwise")
                    }
                }
                .buttonStyle(PiTaskGhostButtonStyle())
                .disabled(isBusy)
                .help(L10n.t("刷新当前仓库", "Refresh repository"))

                Menu {
                    let effectiveOpenerName = appState.config.openers.first(where: {
                        $0.id == (repository.defaultOpenerId ?? appState.config.defaultOpenerId)
                    })?.name ?? L10n.t("默认编辑器", "Default Editor")
                    Button(L10n.t("在编辑器打开（\(effectiveOpenerName)）", "Open in Editor (\(effectiveOpenerName))")) {
                        appState.openRepository(repository, project: project)
                    }
                    if let term = appState.config.openers.first(where: { $0.id == appState.config.defaultTerminalOpenerId }) {
                        Button(L10n.t("在终端打开（\(term.name)）", "Open in Terminal (\(term.name))")) {
                            appState.openRepositoryInTerminal(repository, project: project)
                        }
                    }
                    Button(L10n.t("在 Finder 中显示", "Reveal in Finder")) {
                        NSWorkspace.shared.selectFile(nil, inFileViewerRootedAtPath: repository.path)
                    }
                    Button(L10n.t("复制仓库路径", "Copy Repository Path")) {
                        appState.copyToClipboard(repository.path, label: L10n.t("已复制仓库路径", "Repository path copied"))
                    }
                    if !appState.config.openers.isEmpty {
                        Divider()
                        ForEach(appState.config.openers) { opener in
                            Button(opener.name) {
                                appState.openRepository(repository, project: project, openerId: opener.id)
                            }
                        }
                        Divider()
                        Menu(L10n.t("设置本仓库默认 Opener", "Set Default Opener for Repo")) {
                            let globalName = appState.config.openers.first(where: { $0.id == appState.config.defaultOpenerId })?.name ?? appState.config.defaultOpenerId
                            Button {
                                appState.setRepositoryDefaultOpener(projectRef: project.id, repoID: repository.id, openerID: nil)
                            } label: {
                                if repository.defaultOpenerId == nil {
                                    Label(L10n.t("跟随全局默认 (\(globalName))", "Follow Global Default (\(globalName))"), systemImage: "checkmark")
                                } else {
                                    Text(L10n.t("跟随全局默认 (\(globalName))", "Follow Global Default (\(globalName))"))
                                }
                            }
                            Divider()
                            ForEach(appState.config.openers) { opener in
                                Button {
                                    appState.setRepositoryDefaultOpener(projectRef: project.id, repoID: repository.id, openerID: opener.id)
                                } label: {
                                    if repository.defaultOpenerId == opener.id {
                                        Label(opener.name, systemImage: "checkmark")
                                    } else {
                                        Text(opener.name)
                                    }
                                }
                            }
                        }
                    }
                    Divider()
                    Button(L10n.t("管理 Opener 设置…", "Manage Opener Settings…")) {
                        showOpenerSettingsSheet = true
                    }
                } label: {
                    Label(L10n.t("打开", "Open"), systemImage: "arrow.up.forward.app")
                }
                .menuStyle(.borderlessButton)
                .fixedSize()

                if showPopOutButton {
                    Button {
                        openWindow(id: "code-repo", value: repository.id)
                    } label: {
                        Image(systemName: "macwindow.badge.plus")
                    }
                    .buttonStyle(PiTaskGhostButtonStyle())
                    .help(L10n.t("在独立窗口打开此仓库", "Open repository in separate window"))
                }
            }

            if let localError {
                HStack {
                    PiTaskStatusBadge(localError, tone: .error, showDot: true)
                    Spacer()
                    Button(L10n.t("关闭", "Dismiss")) { self.localError = nil }
                        .buttonStyle(.borderless)
                        .font(.caption)
                }
            } else if let bannerMessage {
                HStack(spacing: 8) {
                    PiTaskStatusBadge(bannerMessage, tone: .ok, showDot: true)
                    Spacer()
                    Button(L10n.t("关闭", "Dismiss")) {
                        self.bannerMessage = nil
                    }
                    .buttonStyle(.borderless)
                    .font(.caption)
                }
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(PiTaskTheme.sidebarBackground)
    }

    private var branchControls: some View {
        HStack(spacing: 4) {
            PiTaskSelect(
                selection: Binding(
                    get: { selectedBranchName },
                    set: { target in
                        guard !target.isEmpty, target != selectedBranchName else { return }
                        runAsync(label: L10n.t("切换分支 \(target)", "Checkout \(target)")) {
                            try await appState.gitService().checkout(repoPath: repository.path, branch: target, create: false)
                            await refreshAll()
                        }
                    }
                ),
                options: branches.map { PiTaskSelectOption($0.name, title: $0.name) },
                placeholder: L10n.t("分支", "Branch"),
                icon: "arrow.triangle.branch",
                compact: true
            )
            .frame(width: 165)

            Button {
                newBranchName = ""
                showNewBranchSheet = true
            } label: {
                Image(systemName: "plus")
            }
            .buttonStyle(PiTaskGhostButtonStyle())
            .help(L10n.t("基于当前 HEAD 新建并切换分支", "Create and checkout new branch from HEAD"))
        }
    }

    // MARK: - Tab Bar (with Live Count Badges matching ProjectsView.vue)

    private var repoTabBar: some View {
        HStack(spacing: 4) {
            ForEach(availableTabs) { tab in
                let active = selectedTab == tab
                let badge = badgeCount(for: tab)
                Button {
                    selectedTab = tab
                    openedSyncCommit = nil
                } label: {
                    HStack(spacing: 5) {
                        Text(tab.title)
                            .font(.system(size: 12, weight: active ? .semibold : .medium))
                        if let badge, badge > 0 {
                            Text("\(badge)")
                                .font(.system(size: 10, weight: .semibold, design: .monospaced))
                                .padding(.horizontal, 5)
                                .padding(.vertical, 1)
                                .background(
                                    Capsule()
                                        .fill(badgeColor(for: tab).opacity(active ? 0.25 : 0.16))
                                )
                                .foregroundStyle(badgeColor(for: tab))
                        }
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 5)
                    .foregroundStyle(active ? .primary : .secondary)
                    .background(
                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                            .fill(active ? PiTaskModuleAccent.code.color.opacity(0.18) : Color.clear)
                    )
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
            Spacer()
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 5)
        .background(PiTaskTheme.headerBackground)
    }

    private func badgeCount(for tab: CodeWorkspaceTab) -> Int? {
        guard let statusReport else { return nil }
        switch tab {
        case .changes: return statusReport.changes.count
        case .unpushed: return statusReport.ahead
        case .unpulled: return statusReport.behind
        default: return nil
        }
    }

    private func badgeColor(for tab: CodeWorkspaceTab) -> Color {
        switch tab {
        case .changes, .unpulled: return PiTaskTheme.errorColor
        case .unpushed: return PiTaskTheme.warnColor
        default: return PiTaskTheme.accent
        }
    }

    // MARK: - Tab Content

    @ViewBuilder
    private var tabContent: some View {
        switch selectedTab {
        case .changes:
            CodeDiffWorkspaceView(
                entries: workingDiffEntries,
                emptyMessage: stagedDiffMode
                    ? L10n.t("暂存区没有改动", "No staged changes")
                    : L10n.t("工作区干净，没有未提交修改", "Working tree is clean"),
                loadDiff: { entry in
                    try await appState.gitService().workingFilePair(
                        repoPath: repository.path,
                        path: entry.path,
                        originalPath: entry.originalPath,
                        staged: stagedDiffMode
                    )
                },
                onOpenInCode: { path in
                    jumpToCode(path: path, revision: nil)
                },
                workingChanges: statusReport?.changes ?? [],
                isStagedMode: stagedDiffMode,
                onToggleStagedMode: { staged in
                    stagedDiffMode = staged
                },
                onStagePath: { path in
                    runAsync(label: L10n.t("暂存 \(path)", "Stage \(path)")) {
                        try await appState.gitService().stage(repoPath: repository.path, paths: [path])
                        await refreshStatusOnly()
                    }
                },
                onUnstagePath: { path in
                    runAsync(label: L10n.t("取消暂存 \(path)", "Unstage \(path)")) {
                        try await appState.gitService().unstage(repoPath: repository.path, paths: [path])
                        await refreshStatusOnly()
                    }
                },
                onStageAll: {
                    runAsync(label: L10n.t("全部暂存", "Stage all")) {
                        try await appState.gitService().stage(repoPath: repository.path)
                        stagedDiffMode = true
                        await refreshStatusOnly()
                    }
                },
                onUnstageAll: {
                    runAsync(label: L10n.t("全部取消暂存", "Unstage all")) {
                        try await appState.gitService().unstage(repoPath: repository.path)
                        stagedDiffMode = false
                        await refreshStatusOnly()
                    }
                },
                onCommit: { message in
                    runAsync(label: L10n.t("提交", "Commit")) {
                        let hash = try await appState.gitService().commit(repoPath: repository.path, message: message, stageAll: false)
                        bannerMessage = L10n.t("已创建提交 \(hash)", "Committed \(hash)")
                        await refreshAll()
                    }
                }
            )

        case .unpushed:
            syncCommitsPane(
                commits: statusReport?.unpushedCommits ?? [],
                emptyTitle: L10n.t("没有未推送的提交", "No unpushed commits"),
                actionTitle: L10n.t("推送到远端", "Push to Remote"),
                actionIcon: "arrow.up.circle",
                action: {
                    runAsync(label: L10n.t("推送", "Push")) {
                        try await appState.gitService().push(repoPath: repository.path)
                        await refreshAll()
                    }
                }
            )

        case .unpulled:
            syncCommitsPane(
                commits: statusReport?.remoteCommits ?? [],
                emptyTitle: L10n.t("没有未拉取的远端提交", "No unpulled remote commits"),
                actionTitle: L10n.t("安全拉取 (ff-only)", "Safe Pull (ff-only)"),
                actionIcon: "arrow.down.circle",
                action: {
                    runAsync(label: L10n.t("拉取", "Pull")) {
                        try await appState.gitService().pull(repoPath: repository.path)
                        await refreshAll()
                    }
                }
            )

        case .commits:
            CodeCommitGraphView(
                repository: repository,
                refreshToken: refreshToken,
                onOpenFileInCode: { path, revision in
                    jumpToCode(path: path, revision: revision)
                }
            )

        case .compare:
            CodeBranchCompareView(
                repository: repository,
                onOpenFileInCode: { path, revision in
                    jumpToCode(path: path, revision: revision)
                }
            )

        case .code:
            CodeFileBrowserView(
                repository: repository,
                target: $codeTarget
            )
        }
    }

    // MARK: - Unpushed / Unpulled Commits Pane

    @ViewBuilder
    private func syncCommitsPane(
        commits: [GitCommitSummary],
        emptyTitle: String,
        actionTitle: String,
        actionIcon: String,
        action: @escaping () -> Void
    ) -> some View {
        if let opened = openedSyncCommit {
            CodeDiffWorkspaceView(
                entries: opened.entries,
                title: "\(opened.hash.prefix(8)) · \(opened.subject)",
                loadDiff: { entry in
                    try await appState.gitService().commitFilePair(
                        repoPath: repository.path,
                        hash: opened.hash,
                        path: entry.path,
                        originalPath: entry.originalPath
                    )
                },
                onOpenInCode: { path in
                    jumpToCode(path: path, revision: opened.hash)
                },
                onClose: {
                    openedSyncCommit = nil
                }
            )
        } else if commits.isEmpty {
            PiTaskEmptyState(icon: "checkmark.circle", title: emptyTitle, accent: PiTaskTheme.okColor)
        } else {
            VStack(spacing: 0) {
                HStack {
                    Text(L10n.t("共 \(commits.count) 个提交", "\(commits.count) commits"))
                        .font(.system(size: 12, weight: .semibold))
                    Spacer()
                    Button(action: action) {
                        Label(actionTitle, systemImage: actionIcon)
                    }
                    .buttonStyle(PiTaskPrimaryButtonStyle(accent: PiTaskModuleAccent.code.color))
                    .disabled(isBusy)
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
                .background(PiTaskTheme.headerBackground)

                Rectangle().fill(PiTaskTheme.subtleBorder).frame(height: 1)

                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 6) {
                        ForEach(commits) { commit in
                            Button {
                                Task {
                                    let entries = (try? await appState.gitService().commitChangedFiles(
                                        repoPath: repository.path,
                                        hash: commit.hash
                                    )) ?? []
                                    openedSyncCommit = (hash: commit.hash, subject: commit.subject, entries: entries)
                                }
                            } label: {
                                HStack(spacing: 10) {
                                    Text(commit.hash)
                                        .font(.system(size: 11.5, weight: .semibold, design: .monospaced))
                                        .foregroundStyle(PiTaskTheme.accent)
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(commit.subject)
                                            .font(.system(size: 12.5, weight: .medium))
                                            .foregroundStyle(.primary)
                                            .lineLimit(1)
                                        Text("\(commit.author) · \(ISO8601Clock.formatLocal(commit.authoredAt, includeSeconds: false))")
                                            .font(.system(size: 11))
                                            .foregroundStyle(.secondary)
                                    }
                                    Spacer()
                                    Image(systemName: "chevron.right")
                                        .font(.system(size: 10))
                                        .foregroundStyle(.tertiary)
                                }
                                .padding(.horizontal, 12)
                                .padding(.vertical, 9)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .background(
                                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                                        .fill(PiTaskTheme.cardBackground)
                                )
                                .overlay(
                                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                                        .stroke(PiTaskTheme.subtleBorder, lineWidth: 1)
                                )
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(12)
                }
            }
        }
    }

    // MARK: - Create Branch Sheet

    private var createBranchSheet: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 8) {
                PiTaskModuleIconBadge(.code, size: 26)
                Text(L10n.t("新建并切换分支", "Create & Checkout Branch"))
                    .font(.system(size: 15, weight: .semibold))
                Spacer()
            }
            PiTaskFormField(L10n.t("分支名称", "Branch Name"), hint: L10n.t("将基于当前 HEAD 创建本地分支", "Creates a local branch from current HEAD")) {
                PiTaskTextField(L10n.t("例如 feat/my-feature", "e.g. feat/my-feature"), text: $newBranchName, monospaced: true)
            }
            HStack {
                Spacer()
                Button(L10n.t("取消", "Cancel")) { showNewBranchSheet = false }
                    .buttonStyle(PiTaskGhostButtonStyle())
                    .keyboardShortcut(.cancelAction)
                Button(L10n.t("创建并切换", "Create & Checkout")) {
                    let branch = newBranchName.trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !branch.isEmpty else { return }
                    showNewBranchSheet = false
                    runAsync(label: L10n.t("创建分支 \(branch)", "Create branch \(branch)")) {
                        try await appState.gitService().checkout(repoPath: repository.path, branch: branch, create: true)
                        await refreshAll()
                    }
                }
                .buttonStyle(PiTaskPrimaryButtonStyle(accent: PiTaskModuleAccent.code.color))
                .disabled(newBranchName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(width: 400)
        .background(PiTaskTheme.cardBackground)
    }

    // MARK: - Actions

    private func jumpToCode(path: String, revision: String?) {
        codeTarget = CodeFileTarget(path: path, revision: revision, line: nil)
        selectedTab = .code
    }

    private func triggerAutoRefreshIfEligible(targetWindow: NSWindow?) {
        guard !isBusy else { return }
        if let hostWindowNumber, let targetWindow, targetWindow.windowNumber != hostWindowNumber {
            return
        }
        let now = Date()
        guard now.timeIntervalSince(lastAutoRefreshAt) >= 1.5 else { return }
        lastAutoRefreshAt = now
        Task {
            await refreshAll(silent: true)
        }
    }

    private func refreshAll(silent: Bool = false) async {
        if !silent {
            isBusy = true
        }
        defer {
            if !silent {
                isBusy = false
            }
        }
        let git = appState.gitService()
        do {
            let status = try await git.status(repoPath: repository.path, allUntracked: true)
            statusReport = status
            syncStagedDiffModeIfEmpty(using: status.changes)
            appState.updateRepositoryScanStatus(project: project, repository: repository, status: status)
            if status.isGitRepo {
                let loadedBranches = (try? await git.branches(repoPath: repository.path)) ?? []
                branches = loadedBranches
                selectedBranchName = status.branch ?? loadedBranches.first(where: \.isCurrent)?.name ?? ""
            } else {
                branches = []
                selectedBranchName = ""
                if selectedTab != .code {
                    selectedTab = .code
                }
            }
            lastAutoRefreshAt = Date()
            refreshToken += 1
        } catch {
            if !silent {
                localError = error.localizedDescription
            }
        }
    }

    private func refreshStatusOnly() async {
        let git = appState.gitService()
        if let status = try? await git.status(repoPath: repository.path, allUntracked: true) {
            statusReport = status
            syncStagedDiffModeIfEmpty(using: status.changes)
            appState.updateRepositoryScanStatus(project: project, repository: repository, status: status)
            lastAutoRefreshAt = Date()
        }
    }

    private func syncStagedDiffModeIfEmpty(using changes: [GitFileChange]) {
        let hasStaged = changes.contains(where: \.staged)
        let hasUnstaged = changes.contains { $0.unstaged || $0.untracked || !$0.staged }
        if !stagedDiffMode && !hasUnstaged && hasStaged {
            stagedDiffMode = true
        } else if stagedDiffMode && !hasStaged && hasUnstaged {
            stagedDiffMode = false
        }
    }

    private func runAsync(label: String, _ work: @escaping () async throws -> Void) {
        isBusy = true
        localError = nil
        bannerMessage = nil
        Task {
            defer { isBusy = false }
            do {
                try await work()
                if bannerMessage == nil {
                    bannerMessage = L10n.t("\(label)完成", "\(label) completed")
                }
            } catch {
                localError = L10n.t("\(label)失败：\(error.localizedDescription)", "\(label) failed: \(error.localizedDescription)")
            }
        }
    }

}

private struct RepoWindowTracker: NSViewRepresentable {
    let onWindowResolved: (Int) -> Void

    func makeNSView(context: Context) -> NSView {
        let view = NSView()
        DispatchQueue.main.async {
            if let num = view.window?.windowNumber {
                onWindowResolved(num)
            }
        }
        return view
    }

    func updateNSView(_ nsView: NSView, context: Context) {
        DispatchQueue.main.async {
            if let num = nsView.window?.windowNumber {
                onWindowResolved(num)
            }
        }
    }
}
