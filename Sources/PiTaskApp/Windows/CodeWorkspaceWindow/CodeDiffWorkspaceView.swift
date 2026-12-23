import SwiftUI
import PiTaskCore
import PiTaskDesignSystem

// MARK: - Diff File Tree Helper (shared by Changes, Commit Detail, Branch Compare)

struct DiffTreeRow: Identifiable, Hashable {
    enum Kind: Hashable {
        case directory(count: Int)
        case file(GitDiffFileEntry)
    }

    let id: String
    let name: String
    let path: String
    let depth: Int
    let kind: Kind
}

enum DiffFileTreeBuilder {
    private final class DirNode {
        let name: String
        let path: String
        var dirs: [String: DirNode] = [:]
        var files: [GitDiffFileEntry] = []

        init(name: String, path: String) {
            self.name = name
            self.path = path
        }

        var fileCount: Int {
            files.count + dirs.values.reduce(0) { $0 + $1.fileCount }
        }
    }

    static func visibleRows(for entries: [GitDiffFileEntry], collapsedPaths: Set<String>) -> [DiffTreeRow] {
        let root = DirNode(name: "", path: "")
        for entry in entries {
            let parts = entry.path.split(separator: "/").map(String.init)
            guard !parts.isEmpty else { continue }
            var current = root
            var currentPath = ""
            for dirName in parts.dropLast() {
                currentPath = currentPath.isEmpty ? dirName : "\(currentPath)/\(dirName)"
                if let next = current.dirs[dirName] {
                    current = next
                } else {
                    let node = DirNode(name: dirName, path: currentPath)
                    current.dirs[dirName] = node
                    current = node
                }
            }
            current.files.append(entry)
        }

        var rows: [DiffTreeRow] = []
        func walk(_ node: DirNode, depth: Int) {
            let sortedDirs = node.dirs.values.sorted {
                $0.name.localizedStandardCompare($1.name) == .orderedAscending
            }
            for dir in sortedDirs {
                // Compact single-child directory chains like `src/main/java`
                var compactName = dir.name
                var target = dir
                while target.files.isEmpty && target.dirs.count == 1, let only = target.dirs.values.first {
                    compactName += "/\(only.name)"
                    target = only
                }
                rows.append(
                    DiffTreeRow(
                        id: "dir:\(target.path)",
                        name: compactName,
                        path: target.path,
                        depth: depth,
                        kind: .directory(count: target.fileCount)
                    )
                )
                if !collapsedPaths.contains(target.path) {
                    walk(target, depth: depth + 1)
                }
            }

            let sortedFiles = node.files.sorted {
                $0.path.localizedStandardCompare($1.path) == .orderedAscending
            }
            for file in sortedFiles {
                let fileName = file.path.split(separator: "/").last.map(String.init) ?? file.path
                rows.append(
                    DiffTreeRow(
                        id: "file:\(file.id)",
                        name: fileName,
                        path: file.path,
                        depth: depth,
                        kind: .file(file)
                    )
                )
            }
        }

        walk(root, depth: 0)
        return rows
    }

    static func stateColor(_ state: String) -> Color {
        switch state {
        case "A", "?": return PiTaskTheme.okColor
        case "D": return PiTaskTheme.errorColor
        case "U": return PiTaskTheme.errorColor
        case "R", "C": return PiTaskTheme.accent
        default: return PiTaskTheme.warnColor
        }
    }
}

// MARK: - Shared Monaco Diff Workspace (File Tree + Monaco Diff Editor)

struct CodeDiffWorkspaceView: View {
    let entries: [GitDiffFileEntry]
    let initialPath: String?
    let title: String?
    let emptyMessage: String
    let loadDiff: (GitDiffFileEntry) async throws -> GitFileDiffContent
    let onOpenInCode: ((String) -> Void)?
    let onClose: (() -> Void)?

    // Optional working-tree controls
    let workingChanges: [GitFileChange]?
    let isStagedMode: Bool
    let onToggleStagedMode: ((Bool) -> Void)?
    let onStagePath: ((String) -> Void)?
    let onUnstagePath: ((String) -> Void)?
    let onStageAll: (() -> Void)?
    let onUnstageAll: (() -> Void)?
    let onCommit: ((String) -> Void)?

    @AppStorage("pitask.code.diffSideBySide") private var sideBySide = true
    @AppStorage("pitask.code.fontSize") private var fontSize = 13

    @State private var selectedPath: String?
    @State private var collapsedDirs: Set<String> = []
    @State private var sideHidden = false
    @State private var diffContent: GitFileDiffContent?
    @State private var loadingDiff = false
    @State private var diffError: String?
    @State private var changeCount = 0
    @State private var diffCommand: MonacoDiffCommand?
    @State private var commitMessage = ""

    init(
        entries: [GitDiffFileEntry],
        initialPath: String? = nil,
        title: String? = nil,
        emptyMessage: String = L10n.t("没有文件改动", "No file changes"),
        loadDiff: @escaping (GitDiffFileEntry) async throws -> GitFileDiffContent,
        onOpenInCode: ((String) -> Void)? = nil,
        onClose: (() -> Void)? = nil,
        workingChanges: [GitFileChange]? = nil,
        isStagedMode: Bool = false,
        onToggleStagedMode: ((Bool) -> Void)? = nil,
        onStagePath: ((String) -> Void)? = nil,
        onUnstagePath: ((String) -> Void)? = nil,
        onStageAll: (() -> Void)? = nil,
        onUnstageAll: (() -> Void)? = nil,
        onCommit: ((String) -> Void)? = nil
    ) {
        self.entries = entries
        self.initialPath = initialPath
        self.title = title
        self.emptyMessage = emptyMessage
        self.loadDiff = loadDiff
        self.onOpenInCode = onOpenInCode
        self.onClose = onClose
        self.workingChanges = workingChanges
        self.isStagedMode = isStagedMode
        self.onToggleStagedMode = onToggleStagedMode
        self.onStagePath = onStagePath
        self.onUnstagePath = onUnstagePath
        self.onStageAll = onStageAll
        self.onUnstageAll = onUnstageAll
        self.onCommit = onCommit
    }

    private var treeRows: [DiffTreeRow] {
        DiffFileTreeBuilder.visibleRows(for: entries, collapsedPaths: collapsedDirs)
    }

    private var selectedEntry: GitDiffFileEntry? {
        guard let selectedPath else { return nil }
        return entries.first(where: { $0.path == selectedPath })
    }

    private var workingChangeByPath: [String: GitFileChange] {
        guard let workingChanges else { return [:] }
        return Dictionary(uniqueKeysWithValues: workingChanges.map { ($0.path, $0) })
    }

    var body: some View {
        VStack(spacing: 0) {
            if let onClose {
                HStack(spacing: 8) {
                    Button {
                        onClose()
                    } label: {
                        Label(L10n.t("返回", "Back"), systemImage: "chevron.left")
                    }
                    .buttonStyle(PiTaskGhostButtonStyle())

                    if let title {
                        Text(title)
                            .font(.system(size: 12.5, weight: .semibold))
                            .lineLimit(1)
                    }
                    Spacer()
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 6)
                .background(PiTaskTheme.headerBackground)

                Rectangle().fill(PiTaskTheme.subtleBorder).frame(height: 1)
            }

            if entries.isEmpty && (workingChanges?.isEmpty ?? true) {
                PiTaskEmptyState(
                    icon: "checkmark.circle",
                    title: emptyMessage,
                    accent: PiTaskModuleAccent.code.color
                )
            } else {
                HStack(spacing: 0) {
                    if !sideHidden {
                        fileListPane
                            .frame(width: 280)
                        Rectangle().fill(PiTaskTheme.subtleBorder).frame(width: 1)
                    }
                    diffPane
                }
            }
        }
        .onAppear {
            selectInitialIfNeeded()
        }
        .onChange(of: entries) { _, _ in
            selectInitialIfNeeded()
        }
        .onChange(of: isStagedMode) { _, _ in
            if let entry = selectedEntry {
                Task { await fetchDiff(for: entry) }
            }
        }
    }

    private var fileListPane: some View {
        VStack(spacing: 0) {
            HStack(spacing: 6) {
                Text(L10n.t("改动文件 (\(entries.count))", "Changed Files (\(entries.count))"))
                    .font(.system(size: 12, weight: .semibold))
                Spacer()
                if let onStageAll, let onUnstageAll {
                    Button(L10n.t("全暂存", "Stage All"), action: onStageAll)
                        .buttonStyle(PiTaskGhostButtonStyle())
                    Button(L10n.t("全取消", "Unstage All"), action: onUnstageAll)
                        .buttonStyle(PiTaskGhostButtonStyle())
                }
                Button {
                    sideHidden = true
                } label: {
                    Image(systemName: "sidebar.leading")
                }
                .buttonStyle(PiTaskGhostButtonStyle())
                .help(L10n.t("收起改动文件列表", "Hide changed files list"))
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 7)
            .background(PiTaskTheme.headerBackground)

            Rectangle().fill(PiTaskTheme.subtleBorder).frame(height: 1)

            ScrollView {
                if treeRows.isEmpty {
                    VStack(spacing: 8) {
                        Text(isStagedMode ? L10n.t("暂存区暂无文件", "No staged files") : L10n.t("工作区暂无未暂存文件", "No unstaged files"))
                            .font(.system(size: 12))
                            .foregroundStyle(.secondary)
                        if let onToggleStagedMode {
                            Button(isStagedMode ? L10n.t("切换到「未暂存」", "Switch to Unstaged") : L10n.t("切换到「已暂存」", "Switch to Staged")) {
                                onToggleStagedMode(!isStagedMode)
                            }
                            .buttonStyle(PiTaskGhostButtonStyle())
                            .controlSize(.small)
                        }
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 28)
                } else {
                    LazyVStack(alignment: .leading, spacing: 1) {
                        ForEach(treeRows) { row in
                            diffTreeRowView(row)
                        }
                    }
                    .padding(6)
                }
            }

            if let onCommit {
                Rectangle().fill(PiTaskTheme.subtleBorder).frame(height: 1)
                VStack(alignment: .leading, spacing: 6) {
                    TextEditor(text: $commitMessage)
                        .font(.system(size: 12, design: .monospaced))
                        .frame(height: 64)
                        .scrollContentBackground(.hidden)
                        .padding(4)
                        .background(
                            RoundedRectangle(cornerRadius: 6, style: .continuous)
                                .fill(PiTaskTheme.inputBackground)
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: 6, style: .continuous)
                                .stroke(PiTaskTheme.subtleBorder, lineWidth: 1)
                        )
                    HStack {
                        let stagedCount = workingChanges?.filter(\.staged).count ?? 0
                        Text(L10n.t("已暂存 \(stagedCount) 个文件", "\(stagedCount) staged"))
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                        Spacer()
                        Button(L10n.t("提交已暂存", "Commit Staged")) {
                            let msg = commitMessage.trimmingCharacters(in: .whitespacesAndNewlines)
                            guard !msg.isEmpty else { return }
                            onCommit(msg)
                            commitMessage = ""
                        }
                        .buttonStyle(PiTaskPrimaryButtonStyle(accent: PiTaskModuleAccent.code.color))
                        .disabled(commitMessage.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    }
                }
                .padding(8)
                .background(PiTaskTheme.sidebarBackground)
            }
        }
        .background(PiTaskTheme.sidebarBackground)
    }

    @ViewBuilder
    private func diffTreeRowView(_ row: DiffTreeRow) -> some View {
        switch row.kind {
        case let .directory(count):
            let isExpanded = !collapsedDirs.contains(row.path)
            Button {
                if isExpanded {
                    collapsedDirs.insert(row.path)
                } else {
                    collapsedDirs.remove(row.path)
                }
            } label: {
                HStack(spacing: 5) {
                    Image(systemName: isExpanded ? "chevron.down" : "chevron.right")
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
                        .truncationMode(.middle)
                    Spacer()
                    Text("\(count)")
                        .font(.system(size: 10, design: .monospaced))
                        .foregroundStyle(.tertiary)
                }
                .padding(.leading, CGFloat(6 + row.depth * 14))
                .padding(.trailing, 8)
                .padding(.vertical, 4)
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

        case let .file(entry):
            let isSelected = entry.path == selectedPath
            let workChange = workingChangeByPath[entry.path]
            HStack(spacing: 4) {
                Button {
                    selectedPath = entry.path
                    Task { await fetchDiff(for: entry) }
                } label: {
                    HStack(spacing: 5) {
                        Text(entry.state)
                            .font(.system(size: 10, weight: .bold, design: .monospaced))
                            .foregroundStyle(DiffFileTreeBuilder.stateColor(entry.state))
                            .frame(width: 14)
                        Text(row.name)
                            .font(.system(size: 12, design: .monospaced))
                            .foregroundStyle(isSelected ? .primary : .secondary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                        Spacer(minLength: 2)
                    }
                    .padding(.leading, CGFloat(14 + row.depth * 14))
                    .padding(.vertical, 5)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)

                if let workChange {
                    if (workChange.unstaged || workChange.untracked), let onStagePath {
                        Button {
                            onStagePath(workChange.path)
                        } label: {
                            Image(systemName: "plus.circle")
                                .font(.system(size: 12))
                                .foregroundStyle(PiTaskTheme.okColor)
                        }
                        .buttonStyle(.plain)
                        .help(L10n.t("暂存此文件", "Stage file"))
                    }
                    if workChange.staged, let onUnstagePath {
                        Button {
                            onUnstagePath(workChange.path)
                        } label: {
                            Image(systemName: "minus.circle")
                                .font(.system(size: 12))
                                .foregroundStyle(PiTaskTheme.warnColor)
                        }
                        .buttonStyle(.plain)
                        .help(L10n.t("取消暂存", "Unstage file"))
                    }
                }
            }
            .padding(.trailing, 6)
            .background(
                RoundedRectangle(cornerRadius: 5, style: .continuous)
                    .fill(isSelected ? PiTaskModuleAccent.code.color.opacity(0.18) : Color.clear)
            )
            .help(entry.originalPath.map { "\($0) → \(entry.path)" } ?? entry.path)
        }
    }

    private var diffPane: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                if sideHidden {
                    Button {
                        sideHidden = false
                    } label: {
                        Image(systemName: "sidebar.leading")
                    }
                    .buttonStyle(PiTaskGhostButtonStyle())
                    .help(L10n.t("显示改动文件列表", "Show changed files list"))
                }

                if let onToggleStagedMode {
                    PiTaskSegmentedBar(
                        selection: Binding(
                            get: { isStagedMode },
                            set: { onToggleStagedMode($0) }
                        ),
                        items: [
                            PiTaskSegmentedItem(false, title: L10n.t("未暂存", "Unstaged")),
                            PiTaskSegmentedItem(true, title: L10n.t("已暂存", "Staged")),
                        ],
                        compact: true
                    )
                }

                if let entry = selectedEntry {
                    Text(entry.originalPath.map { "\($0) → \(entry.path)" } ?? entry.path)
                        .font(.system(size: 12, weight: .medium, design: .monospaced))
                        .lineLimit(1)
                        .truncationMode(.middle)
                }

                Spacer()

                if changeCount > 0 {
                    PiTaskStatusBadge(L10n.t("\(changeCount) 处变更", "\(changeCount) changes"), tone: .neutral)
                    Button {
                        diffCommand = MonacoDiffCommand(.previous)
                    } label: {
                        Image(systemName: "chevron.up")
                    }
                    .buttonStyle(PiTaskGhostButtonStyle())
                    .help(L10n.t("上一处变更", "Previous change"))

                    Button {
                        diffCommand = MonacoDiffCommand(.next)
                    } label: {
                        Image(systemName: "chevron.down")
                    }
                    .buttonStyle(PiTaskGhostButtonStyle())
                    .help(L10n.t("下一处变更", "Next change"))
                }

                PiTaskSegmentedBar(
                    selection: $sideBySide,
                    items: [
                        PiTaskSegmentedItem(true, title: L10n.t("并排", "Side by Side")),
                        PiTaskSegmentedItem(false, title: L10n.t("行内", "Inline")),
                    ],
                    compact: true
                )

                HStack(spacing: 2) {
                    Button("A−") { fontSize = max(10, fontSize - 1) }
                        .buttonStyle(PiTaskGhostButtonStyle())
                    Text("\(fontSize)")
                        .font(.system(size: 11, design: .monospaced))
                        .foregroundStyle(.secondary)
                        .frame(width: 20)
                    Button("A+") { fontSize = min(22, fontSize + 1) }
                        .buttonStyle(PiTaskGhostButtonStyle())
                }

                if let entry = selectedEntry, let onOpenInCode, entry.state != "D" {
                    Button {
                        onOpenInCode(entry.path)
                    } label: {
                        Label(L10n.t("看源码", "View Source"), systemImage: "doc.text")
                    }
                    .buttonStyle(PiTaskGhostButtonStyle())
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .background(PiTaskTheme.headerBackground)

            Rectangle().fill(PiTaskTheme.subtleBorder).frame(height: 1)

            if loadingDiff {
                VStack(spacing: 8) {
                    ProgressView()
                    Text(L10n.t("正在读取文件差异…", "Loading file diff…"))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if let diffError {
                PiTaskEmptyState(icon: "exclamationmark.triangle", title: diffError, accent: PiTaskTheme.errorColor)
            } else if let diffContent {
                if let notice = diffContent.notice {
                    PiTaskEmptyState(icon: "doc.zipper", title: notice, accent: PiTaskModuleAccent.code.color)
                } else {
                    MonacoDiffView(
                        original: diffContent.original,
                        modified: diffContent.modified,
                        path: diffContent.path,
                        sideBySide: sideBySide,
                        fontSize: fontSize,
                        command: diffCommand,
                        onChangeCount: { count in
                            changeCount = count
                        }
                    )
                }
            } else {
                PiTaskEmptyState(icon: "doc.text.magnifyingglass", title: L10n.t("从左侧选择文件查看差异", "Select a file on the left to view diff"), accent: PiTaskModuleAccent.code.color)
            }
        }
    }

    private func selectInitialIfNeeded() {
        if let initialPath, entries.contains(where: { $0.path == initialPath }) {
            if selectedPath != initialPath || diffContent == nil {
                selectedPath = initialPath
                if let entry = entries.first(where: { $0.path == initialPath }) {
                    Task { await fetchDiff(for: entry) }
                }
            }
            return
        }
        if let current = selectedPath, let entry = entries.first(where: { $0.path == current }) {
            if diffContent == nil {
                Task { await fetchDiff(for: entry) }
            }
            return
        }
        if let first = entries.first {
            selectedPath = first.path
            Task { await fetchDiff(for: first) }
        } else {
            selectedPath = nil
            diffContent = nil
        }
    }

    private func fetchDiff(for entry: GitDiffFileEntry) async {
        loadingDiff = true
        diffError = nil
        changeCount = 0
        do {
            let loaded = try await loadDiff(entry)
            diffContent = loaded
        } catch {
            diffError = error.localizedDescription
            diffContent = nil
        }
        loadingDiff = false
    }
}
