import SwiftUI
import PiTaskCore
import PiTaskDesignSystem

private enum CompareViewMode: String, CaseIterable, Identifiable {
    case files = "文件"
    case commits = "提交"
    var id: String { rawValue }
}

/// Branch Compare View matching original BranchCompareView.vue:
/// - Source -> Target pickers (local & remote) + swap + fetch/refresh
/// - Summary bar (+additions -deletions, commit/file count, target ahead, merge conflict dry-run)
/// - Dual view: File Tree + Monaco Diff | Commit List (click commit to inspect its Monaco Diff)
struct CodeBranchCompareView: View {
    @Environment(PiTaskAppState.self) private var appState

    let repository: RepositoryDefinition
    let onOpenFileInCode: (String, String?) -> Void

    @State private var refs = GitCompareRefs(local: [], remote: [], defaultSource: "", defaultTarget: "")
    @State private var source = ""
    @State private var target = ""
    @State private var result: GitBranchCompareResult?
    @State private var isLoading = false
    @State private var isFetching = false
    @State private var errorMessage: String?
    @State private var viewMode: CompareViewMode = .files
    @State private var showConflicts = false

    @State private var openedCommit: (hash: String, subject: String, entries: [GitDiffFileEntry])?

    var body: some View {
        VStack(spacing: 0) {
            compareToolbar
            Rectangle().fill(PiTaskTheme.subtleBorder).frame(height: 1)

            if let errorMessage {
                PiTaskEmptyState(icon: "exclamationmark.triangle", title: errorMessage, accent: PiTaskTheme.errorColor)
            } else if source.isEmpty || target.isEmpty {
                PiTaskEmptyState(icon: "arrow.triangle.branch", title: "当前仓库分支不足，无法对比", accent: PiTaskModuleAccent.code.color)
            } else if source == target {
                PiTaskEmptyState(icon: "equal.circle", title: "来源分支与目标分支相同", accent: PiTaskModuleAccent.code.color)
            } else if isLoading && result == nil {
                VStack(spacing: 8) {
                    ProgressView()
                    Text("正在计算分支差异与冲突预演…").font(.caption).foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if let result {
                summaryBar(result)
                Rectangle().fill(PiTaskTheme.subtleBorder).frame(height: 1)

                if result.commitCount == 0 && result.entries.isEmpty {
                    PiTaskEmptyState(
                        icon: "checkmark.circle",
                        title: "\(result.source) 相对 \(result.target) 没有额外提交",
                        accent: PiTaskTheme.okColor
                    )
                } else if let opened = openedCommit {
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
                            onOpenFileInCode(path, opened.hash)
                        },
                        onClose: {
                            openedCommit = nil
                        }
                    )
                } else if viewMode == .files {
                    CodeDiffWorkspaceView(
                        entries: result.entries,
                        emptyMessage: "\(result.source) 相对分叉点没有文件改动",
                        loadDiff: { entry in
                            try await appState.gitService().compareFilePair(
                                repoPath: repository.path,
                                baseOid: result.baseOid,
                                sourceOid: result.sourceOid,
                                path: entry.path,
                                originalPath: entry.originalPath
                            )
                        },
                        onOpenInCode: { path in
                            onOpenFileInCode(path, result.sourceOid)
                        }
                    )
                } else {
                    commitListView(result)
                }
            }
        }
        .background(PiTaskTheme.canvasBackground)
        .task(id: repository.id) {
            await initializeRefsAndCompare()
        }
    }

    private var compareToolbar: some View {
        HStack(spacing: 8) {
            Text("来源")
                .font(.system(size: 11.5))
                .foregroundStyle(.secondary)
            Picker("来源分支", selection: $source) {
                if !refs.local.isEmpty {
                    Section("本地分支") {
                        ForEach(refs.local, id: \.self) { Text($0).tag($0) }
                    }
                }
                if !refs.remote.isEmpty {
                    Section("远端分支") {
                        ForEach(refs.remote, id: \.self) { Text($0).tag($0) }
                    }
                }
            }
            .pitaskPickerChrome(compact: true)
            .frame(width: 185)
            .onChange(of: source) { _, _ in Task { await runCompare() } }

            Image(systemName: "arrow.right")
                .font(.system(size: 11))
                .foregroundStyle(.secondary)

            Text("目标")
                .font(.system(size: 11.5))
                .foregroundStyle(.secondary)
            Picker("目标分支", selection: $target) {
                if !refs.remote.isEmpty {
                    Section("远端分支") {
                        ForEach(refs.remote, id: \.self) { Text($0).tag($0) }
                    }
                }
                if !refs.local.isEmpty {
                    Section("本地分支") {
                        ForEach(refs.local, id: \.self) { Text($0).tag($0) }
                    }
                }
            }
            .pitaskPickerChrome(compact: true)
            .frame(width: 185)
            .onChange(of: target) { _, _ in Task { await runCompare() } }

            Button {
                let oldSource = source
                source = target
                target = oldSource
                Task { await runCompare() }
            } label: {
                Image(systemName: "arrow.left.arrow.right")
            }
            .buttonStyle(PiTaskGhostButtonStyle())
            .help("交换来源与目标分支")

            Button {
                Task { await fetchAndCompare() }
            } label: {
                if isFetching {
                    ProgressView().controlSize(.small)
                } else {
                    Label("Fetch 并刷新", systemImage: "arrow.clockwise")
                }
            }
            .buttonStyle(PiTaskGhostButtonStyle())
            .disabled(isFetching || isLoading)

            Spacer()

            if let result, result.commitCount > 0, openedCommit == nil {
                PiTaskSegmentedBar(
                    selection: $viewMode,
                    items: [
                        PiTaskSegmentedItem(.files, title: "文件", badge: "\(result.entries.count)"),
                        PiTaskSegmentedItem(.commits, title: "提交", badge: "\(result.commitCount)"),
                    ],
                    compact: true
                )
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 7)
        .background(PiTaskTheme.headerBackground)
    }

    private func summaryBar(_ result: GitBranchCompareResult) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 10) {
                Text("将带来 \(result.commitCount) 个提交 · \(result.entries.count) 个文件")
                    .font(.system(size: 12, weight: .semibold))

                if result.additions > 0 || result.deletions > 0 {
                    HStack(spacing: 4) {
                        Text("+\(result.additions)")
                            .foregroundStyle(PiTaskTheme.okColor)
                        Text("−\(result.deletions)")
                            .foregroundStyle(PiTaskTheme.errorColor)
                    }
                    .font(.system(size: 11.5, weight: .semibold, design: .monospaced))
                }

                if result.targetAhead > 0 {
                    PiTaskStatusBadge("目标领先 \(result.targetAhead) 个提交", tone: .warn)
                }

                if result.conflicts.isEmpty {
                    PiTaskStatusBadge("预演无冲突", tone: .ok, showDot: true)
                } else {
                    Button {
                        showConflicts.toggle()
                    } label: {
                        PiTaskStatusBadge("\(result.conflicts.count) 个文件可能冲突", tone: .error, showDot: true)
                    }
                    .buttonStyle(.plain)
                }

                Spacer()
            }

            if showConflicts && !result.conflicts.isEmpty {
                VStack(alignment: .leading, spacing: 2) {
                    ForEach(result.conflicts, id: \.self) { file in
                        Text("• \(file)")
                            .font(.system(size: 11, design: .monospaced))
                            .foregroundStyle(PiTaskTheme.errorColor)
                    }
                }
                .padding(8)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .fill(PiTaskTheme.errorColor.opacity(0.08))
                )
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 7)
        .background(PiTaskTheme.sidebarBackground)
    }

    private func commitListView(_ result: GitBranchCompareResult) -> some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 4) {
                ForEach(result.commits) { commit in
                    Button {
                        Task {
                            let entries = (try? await appState.gitService().commitChangedFiles(
                                repoPath: repository.path,
                                hash: commit.hash
                            )) ?? []
                            openedCommit = (hash: commit.hash, subject: commit.subject, entries: entries)
                        }
                    } label: {
                        HStack(spacing: 10) {
                            Text(String(commit.hash.prefix(8)))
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
                        .padding(.vertical, 8)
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

    private func initializeRefsAndCompare() async {
        openedCommit = nil
        errorMessage = nil
        do {
            let loaded = try await appState.gitService().listCompareRefs(repoPath: repository.path)
            refs = loaded
            source = loaded.defaultSource
            target = loaded.defaultTarget
            await runCompare()
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func runCompare() async {
        openedCommit = nil
        showConflicts = false
        errorMessage = nil
        guard !source.isEmpty, !target.isEmpty, source != target else {
            result = nil
            return
        }
        isLoading = true
        do {
            result = try await appState.gitService().compareBranches(
                repoPath: repository.path,
                source: source,
                target: target
            )
        } catch {
            errorMessage = error.localizedDescription
            result = nil
        }
        isLoading = false
    }

    private func fetchAndCompare() async {
        isFetching = true
        _ = try? await appState.gitService().fetch(repoPath: repository.path)
        isFetching = false
        await initializeRefsAndCompare()
    }
}
