import AppKit
import SwiftUI
import PiTaskCore
import PiTaskDesignSystem

struct CodeFileTarget: Equatable {
    let path: String
    let revision: String?
    let line: Int?
}

private enum CodeSidebarMode: String, CaseIterable, Identifiable {
    case files
    case search
    var id: String { rawValue }
    var title: String {
        switch self {
        case .files: return L10n.t("文件", "Files")
        case .search: return L10n.t("搜索", "Search")
        }
    }
}

private enum MarkdownViewMode: String, CaseIterable, Identifiable {
    case preview
    case source
    var id: String { rawValue }
    var title: String {
        switch self {
        case .preview: return L10n.t("预览", "Preview")
        case .source: return L10n.t("源码", "Source")
        }
    }
}

/// Full Code Browser matching original CodeBrowser.vue:
/// - Lazy collapsible directory tree (folders/files/symlinks + show-ignored toggle)
/// - Full-text `git grep` search jumping straight to the matched line in Monaco
/// - `⌘P` Quick File Palette overlay
/// - Markdown native preview / Monaco source toggle
/// - Monaco read-only syntax-highlighted code viewer with font size controls
struct CodeFileBrowserView: View {
    @Environment(PiTaskAppState.self) private var appState

    let repository: RepositoryDefinition
    @Binding var target: CodeFileTarget?

    @AppStorage("pitask.code.fontSize") private var fontSize = 13

    @State private var mode: CodeSidebarMode = .files
    @State private var sideHidden = false
    @State private var showIgnored = false

    // Lazy directory tree state
    @State private var dirChildren: [String: [GitDirectoryEntry]] = [:]
    @State private var expandedDirs: Set<String> = []
    @State private var treeError: String?

    // Full-text grep
    @State private var grepQuery = ""
    @State private var grepMatches: [GitSearchMatch] = []
    @State private var isSearching = false
    @State private var grepError: String?

    // Opened file
    @State private var selectedPath: String?
    @State private var selectedRevision: String?
    @State private var highlightLine: Int?
    @State private var fileResult: GitFileReadResult?
    @State private var mediaPayload: CodeMediaPreviewPayload?
    @State private var readingFile = false
    @State private var fileError: String?
    @State private var markdownMode: MarkdownViewMode = .preview

    // ⌘P Quick Open Palette
    @State private var paletteOpen = false
    @State private var paletteQuery = ""
    @State private var allRepoFiles: [String] = []
    @State private var loadingAllFiles = false

    private struct TreeRow: Identifiable {
        let entry: GitDirectoryEntry
        let depth: Int
        let isOpen: Bool
        var id: String { entry.path }
    }

    private var visibleTreeRows: [TreeRow] {
        var result: [TreeRow] = []
        func walk(_ dir: String, depth: Int) {
            guard let items = dirChildren[dir] else { return }
            for item in items {
                let open = expandedDirs.contains(item.path)
                result.append(TreeRow(entry: item, depth: depth, isOpen: open))
                if item.kind == .directory && open {
                    walk(item.path, depth: depth + 1)
                }
            }
        }
        walk("", depth: 0)
        return result
    }

    private var isMarkdown: Bool {
        guard let selectedPath else { return false }
        let lower = selectedPath.lowercased()
        return lower.hasSuffix(".md") || lower.hasSuffix(".markdown")
    }

    private var paletteMatches: [String] {
        let tokens = paletteQuery
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
            .split(whereSeparator: \.isWhitespace)
            .map(String.init)
        if tokens.isEmpty {
            return Array(allRepoFiles.prefix(60))
        }
        return Array(
            allRepoFiles.filter { path in
                let lower = path.lowercased()
                return tokens.allSatisfy { lower.contains($0) }
            }.prefix(60)
        )
    }

    var body: some View {
        ZStack {
            HStack(spacing: 0) {
                if !sideHidden {
                    sidebarPane
                        .frame(width: 280)
                    Rectangle().fill(PiTaskTheme.subtleBorder).frame(width: 1)
                }
                editorPane
            }

            if paletteOpen {
                quickOpenPaletteOverlay
            }
        }
        .task(id: repository.id) {
            dirChildren = [:]
            expandedDirs = []
            selectedPath = nil
            fileResult = nil
            mediaPayload = nil
            allRepoFiles = []
            await reloadTree()
            if let target {
                await openFile(path: target.path, revision: target.revision, line: target.line)
            }
        }
        .onChange(of: target) { _, newTarget in
            if let newTarget {
                Task {
                    await openFile(path: newTarget.path, revision: newTarget.revision, line: newTarget.line)
                }
            }
        }
        .onChange(of: showIgnored) { _, _ in
            Task { await reloadTree() }
        }
        // Hidden ⌘P shortcut button
        .background(
            Button("") { openPalette() }
                .keyboardShortcut("p", modifiers: .command)
                .hidden()
        )
    }

    // MARK: - Sidebar

    private var sidebarPane: some View {
        VStack(spacing: 0) {
            HStack(spacing: 6) {
                PiTaskSegmentedBar(
                    selection: $mode,
                    items: CodeSidebarMode.allCases.map { PiTaskSegmentedItem($0, title: $0.title) },
                    compact: true
                )
                Spacer()
                Button("⌘P") {
                    openPalette()
                }
                .buttonStyle(PiTaskGhostButtonStyle())
                .help(L10n.t("按文件名快速查找 (⌘P)", "Quick open file by name (⌘P)"))

                Button {
                    sideHidden = true
                } label: {
                    Image(systemName: "sidebar.leading")
                }
                .buttonStyle(PiTaskGhostButtonStyle())
                .help(L10n.t("收起文件树", "Hide file tree"))
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 7)
            .background(PiTaskTheme.headerBackground)

            Rectangle().fill(PiTaskTheme.subtleBorder).frame(height: 1)

            if mode == .files {
                fileTreeContent
            } else {
                grepContent
            }
        }
        .background(PiTaskTheme.sidebarBackground)
    }

    private var fileTreeContent: some View {
        VStack(spacing: 0) {
            if let treeError {
                PiTaskEmptyState(icon: "exclamationmark.triangle", title: treeError, accent: PiTaskTheme.errorColor)
            } else if visibleTreeRows.isEmpty && dirChildren[""] != nil {
                PiTaskEmptyState(icon: "folder", title: L10n.t("目录为空", "Directory is empty"), accent: PiTaskModuleAccent.code.color)
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 1) {
                        ForEach(visibleTreeRows) { row in
                            treeRowButton(row)
                        }
                    }
                    .padding(6)
                }
            }

            Rectangle().fill(PiTaskTheme.subtleBorder).frame(height: 1)
            HStack {
                Toggle(L10n.t("显示被忽略的文件", "Show ignored files"), isOn: $showIgnored)
                    .toggleStyle(.checkbox)
                    .font(.system(size: 11.5))
                    .foregroundStyle(.secondary)
                Spacer()
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
        }
    }

    private func treeRowButton(_ row: TreeRow) -> some View {
        let isSelected = row.entry.kind != .directory && row.entry.path == selectedPath
        return Button {
            if row.entry.kind == .directory {
                Task { await toggleDirectory(row.entry.path) }
            } else if row.entry.kind == .file {
                Task { await openFile(path: row.entry.path, revision: nil, line: nil) }
            }
        } label: {
            HStack(spacing: 5) {
                if row.entry.kind == .directory {
                    Image(systemName: row.isOpen ? "chevron.down" : "chevron.right")
                        .font(.system(size: 9, weight: .semibold))
                        .foregroundStyle(.secondary)
                        .frame(width: 11)
                    Image(systemName: row.isOpen ? "folder.fill" : "folder")
                        .font(.system(size: 12))
                        .foregroundStyle(PiTaskTheme.accent.opacity(0.85))
                } else {
                    Spacer().frame(width: 11)
                    Image(systemName: row.entry.kind == .symlink ? "link" : fileIcon(for: row.entry.name))
                        .font(.system(size: 11.5))
                        .foregroundStyle(.secondary)
                }
                Text(row.entry.name)
                    .font(.system(size: 12, weight: isSelected ? .semibold : .regular, design: row.entry.kind == .directory ? .default : .monospaced))
                    .foregroundStyle(row.entry.ignored ? .tertiary : (isSelected ? .primary : .secondary))
                    .lineLimit(1)
                    .truncationMode(.middle)
                Spacer(minLength: 4)
            }
            .padding(.leading, CGFloat(6 + row.depth * 14))
            .padding(.trailing, 8)
            .padding(.vertical, 4)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: 5, style: .continuous)
                    .fill(isSelected ? PiTaskModuleAccent.code.color.opacity(0.18) : Color.clear)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(row.entry.path)
        .contextMenu {
            treeRowContextMenu(for: row)
        }
    }

    @ViewBuilder
    private func treeRowContextMenu(for row: TreeRow) -> some View {
        let fullURL = URL(fileURLWithPath: repository.path)
            .appendingPathComponent(row.entry.path)
            .standardizedFileURL
        let parentDirURL = row.entry.kind == .directory ? fullURL : fullURL.deletingLastPathComponent()

        if row.entry.kind == .directory {
            Button {
                NSWorkspace.shared.open(fullURL)
            } label: {
                Label(L10n.t("在 Finder 中打开目录", "Open Folder in Finder"), systemImage: "folder")
            }

            Button {
                NSWorkspace.shared.activateFileViewerSelecting([fullURL])
            } label: {
                Label(L10n.t("在 Finder 中定位", "Reveal in Finder"), systemImage: "magnifyingglass")
            }

            Divider()

            Button {
                appState.copyToClipboard(fullURL.path, label: L10n.t("已复制目录路径", "Folder path copied"))
            } label: {
                Label(L10n.t("复制目录完整路径", "Copy Full Folder Path"), systemImage: "doc.on.doc")
            }

            Button {
                appState.copyToClipboard(row.entry.path, label: L10n.t("已复制相对路径", "Relative path copied"))
            } label: {
                Label(L10n.t("复制相对路径", "Copy Relative Path"), systemImage: "link")
            }
        } else {
            Button {
                NSWorkspace.shared.activateFileViewerSelecting([fullURL])
            } label: {
                Label(L10n.t("在 Finder 中定位文件", "Reveal File in Finder"), systemImage: "magnifyingglass")
            }

            Button {
                NSWorkspace.shared.open(parentDirURL)
            } label: {
                Label(L10n.t("在 Finder 中打开所在目录", "Open Enclosing Folder in Finder"), systemImage: "folder")
            }

            Divider()

            Button {
                appState.copyToClipboard(fullURL.path, label: L10n.t("已复制文件路径", "File path copied"))
            } label: {
                Label(L10n.t("复制文件完整路径", "Copy Full File Path"), systemImage: "doc.on.doc")
            }

            Button {
                appState.copyToClipboard(parentDirURL.path, label: L10n.t("已复制目录路径", "Folder path copied"))
            } label: {
                Label(L10n.t("复制所在目录路径", "Copy Enclosing Folder Path"), systemImage: "folder.badge.plus")
            }

            Button {
                appState.copyToClipboard(row.entry.path, label: L10n.t("已复制相对路径", "Relative path copied"))
            } label: {
                Label(L10n.t("复制相对路径", "Copy Relative Path"), systemImage: "link")
            }
        }
    }

    private var grepContent: some View {
        VStack(spacing: 0) {
            HStack(spacing: 6) {
                Image(systemName: "magnifyingglass")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                TextField(L10n.t("搜索代码内容，回车开始", "Search code content, press Enter"), text: $grepQuery)
                    .textFieldStyle(.plain)
                    .font(.system(size: 12))
                    .onSubmit { Task { await runGrep() } }
                if isSearching {
                    ProgressView().controlSize(.small)
                }
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 5)
            .background(
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill(PiTaskTheme.inputBackground)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .stroke(PiTaskTheme.subtleBorder, lineWidth: 1)
            )
            .padding(8)

            Rectangle().fill(PiTaskTheme.subtleBorder).frame(height: 1)

            if let grepError {
                PiTaskEmptyState(icon: "exclamationmark.triangle", title: grepError, accent: PiTaskTheme.errorColor)
            } else if grepMatches.isEmpty {
                PiTaskEmptyState(
                    icon: "text.magnifyingglass",
                    title: grepQuery.isEmpty ? L10n.t("输入关键词全文搜索", "Enter a keyword to search") : L10n.t("没有找到匹配内容", "No matches found"),
                    accent: PiTaskModuleAccent.code.color
                )
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 2) {
                        ForEach(grepMatches) { match in
                            Button {
                                Task { await openFile(path: match.path, revision: nil, line: match.lineNumber) }
                            } label: {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text("\(match.path):\(match.lineNumber)")
                                        .font(.system(size: 11, weight: .semibold, design: .monospaced))
                                        .foregroundStyle(PiTaskTheme.accent)
                                        .lineLimit(1)
                                        .truncationMode(.middle)
                                    Text(match.lineText.trimmingCharacters(in: .whitespaces))
                                        .font(.system(size: 11, design: .monospaced))
                                        .foregroundStyle(.secondary)
                                        .lineLimit(2)
                                }
                                .padding(.horizontal, 8)
                                .padding(.vertical, 5)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .background(
                                    RoundedRectangle(cornerRadius: 5, style: .continuous)
                                        .fill(
                                            selectedPath == match.path && highlightLine == match.lineNumber
                                                ? PiTaskModuleAccent.code.color.opacity(0.18)
                                                : Color.clear
                                        )
                                )
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(6)
                }
            }
        }
    }

    // MARK: - Main Editor Pane

    private var editorPane: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                if sideHidden {
                    Button {
                        sideHidden = false
                    } label: {
                        Label(L10n.t("文件树", "Files"), systemImage: "sidebar.leading")
                    }
                    .buttonStyle(PiTaskGhostButtonStyle())
                }

                if let selectedPath {
                    Text(selectedPath)
                        .font(.system(size: 12, weight: .semibold, design: .monospaced))
                        .lineLimit(1)
                        .truncationMode(.middle)

                    PiTaskStatusBadge(
                        selectedRevision != nil
                            ? L10n.t("只读 · \(fileResult?.revisionLabel ?? mediaPayload?.revisionLabel ?? "历史版本")", "Read-only · \(fileResult?.revisionLabel ?? mediaPayload?.revisionLabel ?? "Revision")")
                            : L10n.t("只读 · 工作区", "Read-only · Working Tree"),
                        tone: selectedRevision != nil ? .warn : .neutral
                    )

                    if selectedRevision != nil {
                        Button(L10n.t("看工作区版本", "View Working Copy")) {
                            Task { await openFile(path: selectedPath, revision: nil, line: nil) }
                        }
                        .buttonStyle(PiTaskGhostButtonStyle())
                    }

                    if let line = highlightLine {
                        PiTaskStatusBadge("L\(line)", tone: .warn)
                    }
                } else {
                    Text(L10n.t("代码预览", "Code Preview"))
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(.secondary)
                }

                Spacer()

                if isMarkdown && selectedPath != nil {
                    PiTaskSegmentedBar(
                        selection: $markdownMode,
                        items: MarkdownViewMode.allCases.map { PiTaskSegmentedItem($0, title: $0.title) },
                        compact: true
                    )
                }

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
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .background(PiTaskTheme.headerBackground)

            Rectangle().fill(PiTaskTheme.subtleBorder).frame(height: 1)

            if selectedPath == nil {
                PiTaskEmptyState(
                    icon: "doc.plaintext",
                    title: L10n.t("从左侧目录树选择文件，或按 ⌘P 快速查找", "Select a file from the tree or press ⌘P to quick open"),
                    accent: PiTaskModuleAccent.code.color
                )
            } else if readingFile {
                VStack(spacing: 8) {
                    ProgressView()
                    Text(L10n.t("正在读取文件…", "Loading file…")).font(.caption).foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if let fileError {
                PiTaskEmptyState(icon: "exclamationmark.triangle", title: fileError, accent: PiTaskTheme.errorColor)
            } else if let mediaPayload, let selectedPath {
                CodeMediaPreviewView(payload: mediaPayload, path: selectedPath)
            } else if let fileResult {
                if let notice = fileResult.notice {
                    PiTaskEmptyState(icon: "doc.zipper", title: notice, accent: PiTaskModuleAccent.code.color)
                } else if isMarkdown && markdownMode == .preview {
                    ScrollView {
                        StreamingMarkdownView(fileResult.content)
                            .padding(18)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .background(PiTaskTheme.canvasBackground)
                } else {
                    MonacoFileView(
                        content: fileResult.content,
                        path: fileResult.path,
                        fontSize: fontSize,
                        line: highlightLine
                    )
                }
            }
        }
        .background(PiTaskTheme.canvasBackground)
    }

    // MARK: - ⌘P Quick File Palette Overlay

    private var quickOpenPaletteOverlay: some View {
        ZStack(alignment: .top) {
            Color.black.opacity(0.45)
                .ignoresSafeArea()
                .onTapGesture { paletteOpen = false }

            VStack(spacing: 0) {
                HStack(spacing: 8) {
                    Image(systemName: "magnifyingglass")
                        .foregroundStyle(.secondary)
                    TextField(L10n.t("输入文件名或路径片段（空格分隔多关键词）...", "Type a filename or path fragment (space-separated)…"), text: $paletteQuery)
                        .textFieldStyle(.plain)
                        .font(.system(size: 13))
                        .onSubmit {
                            if let first = paletteMatches.first {
                                paletteOpen = false
                                Task { await openFile(path: first, revision: nil, line: nil) }
                            }
                        }
                    Button("ESC") { paletteOpen = false }
                        .buttonStyle(PiTaskGhostButtonStyle())
                }
                .padding(12)

                Rectangle().fill(PiTaskTheme.subtleBorder).frame(height: 1)

                if loadingAllFiles {
                    HStack(spacing: 8) {
                        ProgressView().controlSize(.small)
                        Text(L10n.t("正在索引仓库文件…", "Indexing repository files…")).font(.caption).foregroundStyle(.secondary)
                    }
                    .padding(20)
                } else if paletteMatches.isEmpty {
                    Text(L10n.t("没有匹配的文件", "No matching files"))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .padding(20)
                } else {
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 2) {
                            ForEach(paletteMatches, id: \.self) { path in
                                Button {
                                    paletteOpen = false
                                    Task { await openFile(path: path, revision: nil, line: nil) }
                                } label: {
                                    HStack(spacing: 8) {
                                        Image(systemName: fileIcon(for: path))
                                            .font(.system(size: 11))
                                            .foregroundStyle(.secondary)
                                        Text(path)
                                            .font(.system(size: 12, design: .monospaced))
                                            .lineLimit(1)
                                            .truncationMode(.middle)
                                        Spacer()
                                    }
                                    .padding(.horizontal, 12)
                                    .padding(.vertical, 6)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)
                            }
                        }
                        .padding(6)
                    }
                    .frame(maxHeight: 340)
                }
            }
            .frame(width: 560)
            .background(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(PiTaskTheme.cardBackground)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .stroke(PiTaskTheme.subtleBorder, lineWidth: 1)
            )
            .shadow(color: .black.opacity(0.35), radius: 24, y: 12)
            .padding(.top, 48)
        }
    }

    // MARK: - Actions

    private func reloadTree() async {
        dirChildren = [:]
        treeError = nil
        await loadDirectory("")
        for dir in expandedDirs {
            await loadDirectory(dir)
        }
    }

    private func loadDirectory(_ directory: String) async {
        do {
            let entries = try await appState.gitService().listDirectory(
                repoPath: repository.path,
                directory: directory,
                showIgnored: showIgnored
            )
            dirChildren[directory] = entries
        } catch {
            if directory.isEmpty {
                treeError = error.localizedDescription
            }
        }
    }

    private func toggleDirectory(_ path: String) async {
        if expandedDirs.contains(path) {
            expandedDirs.remove(path)
        } else {
            expandedDirs.insert(path)
            if dirChildren[path] == nil {
                await loadDirectory(path)
            }
        }
    }

    private func openFile(path: String, revision: String?, line: Int?) async {
        selectedPath = path
        selectedRevision = revision
        highlightLine = line
        markdownMode = (line != nil) ? .source : .preview
        fileError = nil
        fileResult = nil
        mediaPayload = nil
        readingFile = true

        // Auto-expand ancestor directories in tree
        let parts = path.split(separator: "/").map(String.init)
        if parts.count > 1 {
            var prefix = ""
            for dir in parts.dropLast() {
                prefix = prefix.isEmpty ? dir : "\(prefix)/\(dir)"
                expandedDirs.insert(prefix)
                if dirChildren[prefix] == nil {
                    await loadDirectory(prefix)
                }
            }
        }

        if let mediaKind = CodeMediaKind.detect(path: path) {
            await loadMediaFile(path: path, revision: revision, kind: mediaKind)
            readingFile = false
            return
        }

        do {
            fileResult = try await appState.gitService().readRepositoryFile(
                repoPath: repository.path,
                path: path,
                revision: revision
            )
        } catch {
            fileResult = nil
            fileError = error.localizedDescription
        }
        readingFile = false
    }

    private func loadMediaFile(path: String, revision: String?, kind: CodeMediaKind) async {
        let isWorkspace = (revision == nil || revision?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == true)
        let workspaceURL = URL(fileURLWithPath: repository.path)
            .appendingPathComponent(path)
            .standardizedFileURL

        switch kind {
        case .image:
            do {
                let blob = try await appState.gitService().readRepositoryBlob(
                    repoPath: repository.path,
                    path: path,
                    revision: revision
                )
                if blob.data.isEmpty && blob.size > 0 {
                    mediaPayload = CodeMediaPreviewPayload(
                        kind: kind,
                        fileURL: isWorkspace ? workspaceURL : nil,
                        image: nil,
                        fileSize: blob.size,
                        revisionLabel: blob.revisionLabel,
                        notice: L10n.t("图片文件过大（>25MB），请使用外部应用打开。", "Image exceeds 25 MB inline preview limit. Open externally.")
                    )
                } else {
                    mediaPayload = CodeMediaPreviewPayload(
                        kind: kind,
                        fileURL: isWorkspace ? workspaceURL : nil,
                        image: NSImage(data: blob.data),
                        fileSize: blob.size,
                        revisionLabel: blob.revisionLabel,
                        notice: nil
                    )
                }
            } catch {
                fileError = error.localizedDescription
            }

        case .video:
            if isWorkspace {
                let attrs = try? FileManager.default.attributesOfItem(atPath: workspaceURL.path)
                let size = (attrs?[.size] as? NSNumber)?.int64Value ?? 0
                mediaPayload = CodeMediaPreviewPayload(
                    kind: kind,
                    fileURL: workspaceURL,
                    image: nil,
                    fileSize: size,
                    revisionLabel: nil,
                    notice: nil
                )
            } else {
                mediaPayload = CodeMediaPreviewPayload(
                    kind: kind,
                    fileURL: nil,
                    image: nil,
                    fileSize: 0,
                    revisionLabel: revision.map { String($0.prefix(8)) },
                    notice: nil
                )
            }
        }
    }

    private func runGrep() async {
        let q = grepQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { return }
        isSearching = true
        grepError = nil
        do {
            grepMatches = try await appState.gitService().searchContent(
                repoPath: repository.path,
                query: q,
                limit: 200
            )
        } catch {
            grepError = error.localizedDescription
            grepMatches = []
        }
        isSearching = false
    }

    private func openPalette() {
        paletteOpen = true
        paletteQuery = ""
        if allRepoFiles.isEmpty {
            loadingAllFiles = true
            Task {
                allRepoFiles = (try? await appState.gitService().listFiles(repoPath: repository.path)) ?? []
                loadingAllFiles = false
            }
        }
    }

    private func fileIcon(for name: String) -> String {
        let ext = (name.split(separator: ".").last.map(String.init) ?? "").lowercased()
        switch ext {
        case "swift", "ts", "tsx", "js", "jsx", "vue", "php", "go", "py", "rs", "java", "kt":
            return "doc.text.fill"
        case "sql":
            return "cylinder"
        case "json", "yaml", "yml", "toml", "xml":
            return "curlybraces"
        case "md", "markdown":
            return "doc.richtext"
        case "png", "jpg", "jpeg", "gif", "webp", "heic", "heif", "bmp", "tiff", "tif", "ico", "icns", "svg":
            return "photo"
        case "mp4", "mov", "m4v", "webm", "mkv", "avi":
            return "film"
        case "sh", "zsh", "bash":
            return "terminal"
        default:
            return "doc"
        }
    }
}
