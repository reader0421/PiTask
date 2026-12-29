import AppKit
import PiTaskCore
import PiTaskDesignSystem
import SwiftUI

// MARK: - Task File Tree Model (Ported from Workbench TaskFileExplorerView)

struct TaskFileNode: Identifiable, Hashable, Sendable {
    let url: URL
    let name: String
    let relativePath: String
    let isDirectory: Bool
    let children: [TaskFileNode]

    var id: String { url.standardizedFileURL.path }

    var fileCount: Int {
        if !isDirectory { return 1 }
        return children.reduce(0) { $0 + $1.fileCount }
    }

    static func scan(rootURL: URL, maxDepth: Int = 5) -> [TaskFileNode] {
        let stdRoot = rootURL.standardizedFileURL
        return scanChildren(dirURL: stdRoot, rootPath: stdRoot.path, depth: 0, maxDepth: maxDepth)
    }

    private static func scanChildren(dirURL: URL, rootPath: String, depth: Int, maxDepth: Int) -> [TaskFileNode] {
        guard depth <= maxDepth else { return [] }
        let fm = FileManager.default
        guard let urls = try? fm.contentsOfDirectory(
            at: dirURL,
            includingPropertiesForKeys: [.isDirectoryKey, .isHiddenKey, .isSymbolicLinkKey],
            options: [.skipsHiddenFiles]
        ) else {
            return []
        }

        let ignoredNames: Set<String> = [".DS_Store", ".git", "node_modules", ".build", "segments", "subtasks"]
        var nodes: [TaskFileNode] = []
        for url in urls {
            let name = url.lastPathComponent
            if ignoredNames.contains(name) { continue }
            let values = try? url.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
            if values?.isSymbolicLink == true { continue }
            let isDir = values?.isDirectory ?? false
            let stdPath = url.standardizedFileURL.path
            let rel = stdPath.hasPrefix(rootPath + "/")
                ? String(stdPath.dropFirst(rootPath.count + 1))
                : name
            let children = isDir
                ? scanChildren(dirURL: url, rootPath: rootPath, depth: depth + 1, maxDepth: maxDepth)
                : []
            nodes.append(TaskFileNode(url: url, name: name, relativePath: rel, isDirectory: isDir, children: children))
        }

        return nodes.sorted { lhs, rhs in
            if depth == 0 {
                let lhsScratch = lhs.isDirectory && lhs.name.lowercased() == "scratch"
                let rhsScratch = rhs.isDirectory && rhs.name.lowercased() == "scratch"
                if lhsScratch != rhsScratch { return !lhsScratch }
            }
            let lhsReadme = !lhs.isDirectory && lhs.name.lowercased() == "readme.md"
            let rhsReadme = !rhs.isDirectory && rhs.name.lowercased() == "readme.md"
            if lhsReadme != rhsReadme { return lhsReadme }
            if depth == 0 {
                let lhsArtifacts = lhs.isDirectory && lhs.name.lowercased() == "artifacts"
                let rhsArtifacts = rhs.isDirectory && rhs.name.lowercased() == "artifacts"
                if lhsArtifacts != rhsArtifacts { return lhsArtifacts }
            }
            if lhs.isDirectory != rhs.isDirectory { return lhs.isDirectory }
            return lhs.name.localizedStandardCompare(rhs.name) == .orderedAscending
        }
    }

    func filtered(by query: String) -> TaskFileNode? {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !q.isEmpty else { return self }
        if !isDirectory {
            return (name.lowercased().contains(q) || relativePath.lowercased().contains(q)) ? self : nil
        }
        let matchingChildren = children.compactMap { $0.filtered(by: q) }
        if !matchingChildren.isEmpty || name.lowercased().contains(q) {
            return TaskFileNode(url: url, name: name, relativePath: relativePath, isDirectory: true, children: matchingChildren)
        }
        return nil
    }
}

func taskFileIconName(_ name: String) -> String {
    let lower = name.lowercased()
    if lower.hasSuffix(".md") || lower.hasSuffix(".markdown") { return "doc.richtext" }
    if lower.hasSuffix(".json") || lower.hasSuffix(".yaml") || lower.hasSuffix(".yml") { return "curlybraces" }
    if lower.hasSuffix(".swift") || lower.hasSuffix(".ts") || lower.hasSuffix(".py") || lower.hasSuffix(".sh") { return "chevron.left.forwardslash.chevron.right" }
    if lower.hasSuffix(".png") || lower.hasSuffix(".jpg") || lower.hasSuffix(".jpeg") || lower.hasSuffix(".webp") { return "photo" }
    return "doc.text"
}

// MARK: - Reusable File Tree List (Used by both Split Standalone & Compact Stacked Modes)

struct TaskFileTreeListView: View {
    let nodes: [TaskFileNode]
    @Binding var selectedURL: URL?
    let compact: Bool
    let onCopyText: (String) -> Void
    var onAppendToComposer: ((TaskFileNode) -> Void)? = nil
    var onRefresh: (() -> Void)? = nil

    @State private var searchQuery = ""
    @State private var expandedDirs: Set<String> = []
    @State private var initialized = false

    private var filteredNodes: [TaskFileNode] {
        let q = searchQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { return nodes }
        return nodes.compactMap { $0.filtered(by: q) }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if !compact || nodes.reduce(0, { $0 + $1.fileCount }) > 5 {
                HStack(spacing: 6) {
                    PiTaskSearchField(L10n.t("过滤文件...", "Filter files..."), text: $searchQuery)
                    if let onRefresh {
                        Button {
                            onRefresh()
                        } label: {
                            Image(systemName: "arrow.clockwise")
                        }
                        .buttonStyle(PiTaskGhostButtonStyle())
                        .help(L10n.t("刷新文件树", "Refresh Files"))
                    }
                }
                .padding(.horizontal, compact ? 0 : 8)
                .padding(.top, compact ? 0 : 8)
            }

            if filteredNodes.isEmpty {
                Text(nodes.isEmpty ? L10n.t("任务目录暂无文件", "No Files in Task Folder") : L10n.t("无匹配文件", "No Matching Files"))
                    .font(.system(size: 11.5))
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .center)
                    .padding(.vertical, 20)
            } else if compact {
                VStack(alignment: .leading, spacing: 2) {
                    ForEach(filteredNodes) { node in
                        fileNodeRow(node, depth: 0)
                    }
                }
                .padding(8)
                .background(PiTaskTheme.cardBackground, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).stroke(PiTaskTheme.subtleBorder, lineWidth: 1))
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 2) {
                        ForEach(filteredNodes) { node in
                            fileNodeRow(node, depth: 0)
                        }
                    }
                    .padding(.horizontal, 6)
                    .padding(.vertical, 4)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .onAppear {
            applyInitialExpansionIfNeeded(from: nodes)
        }
        .onChange(of: nodes) { _, newNodes in
            if newNodes.isEmpty {
                initialized = false
                expandedDirs.removeAll()
            } else {
                applyInitialExpansionIfNeeded(from: newNodes)
            }
        }
        .onChange(of: selectedURL) { _, newURL in
            if let newURL {
                expandAncestors(of: newURL)
            }
        }
    }

    private func applyInitialExpansionIfNeeded(from currentNodes: [TaskFileNode]) {
        if !initialized, !currentNodes.isEmpty {
            for node in currentNodes where node.isDirectory && node.relativePath.lowercased() != "scratch" {
                expandedDirs.insert(node.id)
            }
            initialized = true
        }
        if let selectedURL {
            expandAncestors(of: selectedURL)
        } else if !currentNodes.isEmpty {
            selectedURL = currentNodes.first(where: { !$0.isDirectory && $0.name.lowercased() == "readme.md" })?.url
                ?? currentNodes.first(where: { !$0.isDirectory })?.url
        }
    }

    private func clearScratchDirectory(_ node: TaskFileNode) {
        let dirURL = node.url.standardizedFileURL
        guard node.isDirectory,
              node.relativePath.lowercased() == "scratch",
              dirURL.lastPathComponent.lowercased() == "scratch",
              ((try? dirURL.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink) ?? true) == false
        else { return }
        let fm = FileManager.default
        if let items = try? fm.contentsOfDirectory(at: dirURL, includingPropertiesForKeys: nil) {
            for item in items {
                try? fm.removeItem(at: item)
            }
        }
        if let sel = selectedURL?.standardizedFileURL.path, sel.hasPrefix(dirURL.path + "/") {
            selectedURL = nil
        }
        onRefresh?()
    }

    private func expandAncestors(of url: URL) {
        var dir = url.deletingLastPathComponent().standardizedFileURL
        for _ in 0..<8 {
            expandedDirs.insert(dir.path)
            let parent = dir.deletingLastPathComponent().standardizedFileURL
            if parent.path == dir.path { break }
            dir = parent
        }
    }

    private func fileNodeRow(_ node: TaskFileNode, depth: Int) -> AnyView {
        let isExpanded = expandedDirs.contains(node.id) || !searchQuery.isEmpty
        let isSelected = selectedURL?.standardizedFileURL.path == node.id

        return AnyView(
            VStack(alignment: .leading, spacing: 1) {
                Button {
                    if node.isDirectory {
                        if expandedDirs.contains(node.id) {
                            expandedDirs.remove(node.id)
                        } else {
                            expandedDirs.insert(node.id)
                        }
                    } else {
                        selectedURL = node.url
                    }
                } label: {
                    HStack(spacing: 5) {
                        if depth > 0 {
                            Color.clear.frame(width: CGFloat(depth) * 12)
                        }
                        if node.isDirectory {
                            let isScratch = node.relativePath.lowercased() == "scratch"
                            Image(systemName: isExpanded ? "chevron.down" : "chevron.right")
                                .font(.system(size: 9, weight: .semibold))
                                .foregroundStyle(.tertiary)
                                .frame(width: 10)
                            Image(systemName: isExpanded ? "folder.fill" : "folder")
                                .font(.system(size: 11))
                                .foregroundStyle(isScratch ? .secondary : PiTaskTheme.warnColor)
                        } else {
                            Color.clear.frame(width: 10)
                            Image(systemName: taskFileIconName(node.name))
                                .font(.system(size: 11))
                                .foregroundStyle(isSelected ? PiTaskModuleAccent.task.color : .secondary)
                        }
                        Text(node.name)
                            .font(.system(size: 12, weight: isSelected ? .semibold : .regular))
                            .foregroundStyle(isSelected ? .primary : .secondary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                        Spacer()
                        if node.isDirectory {
                            Text("\(node.fileCount)")
                                .font(.system(size: 10, design: .monospaced))
                                .foregroundStyle(.tertiary)
                        }
                    }
                    .padding(.horizontal, 6)
                    .padding(.vertical, 4.5)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(
                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                            .fill(isSelected ? PiTaskModuleAccent.task.color.opacity(0.15) : Color.clear)
                    )
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .contextMenu {
                    if !node.isDirectory, let onAppendToComposer {
                        Button {
                            onAppendToComposer(node)
                        } label: {
                            Label(L10n.t("追加到对话中", "Append to Conversation"), systemImage: "text.append")
                        }
                        Divider()
                    }
                    Button(L10n.t("在访达中显示", "Reveal in Finder")) {
                        NSWorkspace.shared.activateFileViewerSelecting([node.url])
                    }
                    Button(L10n.t("使用默认应用打开", "Open with Default App")) {
                        NSWorkspace.shared.open(node.url)
                    }
                    Divider()
                    Button(L10n.t("复制绝对路径", "Copy Absolute Path")) {
                        onCopyText(node.url.path)
                    }
                    if node.isDirectory, node.relativePath.lowercased() == "scratch", node.fileCount > 0 {
                        Divider()
                        Button(role: .destructive) {
                            clearScratchDirectory(node)
                        } label: {
                            Label(L10n.t("清空 scratch/ 临时文件", "Clear scratch/ Temporary Files"), systemImage: "trash")
                        }
                    }
                }

                if node.isDirectory && isExpanded {
                    ForEach(node.children) { child in
                        fileNodeRow(child, depth: depth + 1)
                    }
                }
            }
        )
    }
}

// MARK: - Reusable File Content Preview Pane

struct TaskFileContentPreviewView: View {
    let fileURL: URL?
    let rootURL: URL
    let standalone: Bool
    let onCopyText: (String) -> Void

    var body: some View {
        if let fileURL, FileManager.default.fileExists(atPath: fileURL.path) {
            let ext = fileURL.pathExtension.lowercased()
            let content = (try? String(contentsOf: fileURL, encoding: .utf8)) ?? ""
            let rel = fileURL.path.hasPrefix(rootURL.path + "/")
                ? String(fileURL.path.dropFirst(rootURL.path.count + 1))
                : fileURL.lastPathComponent

            VStack(alignment: .leading, spacing: 0) {
                HStack(spacing: 8) {
                    Image(systemName: taskFileIconName(fileURL.lastPathComponent))
                        .font(.system(size: 12))
                        .foregroundStyle(PiTaskModuleAccent.task.color)
                    Text(rel)
                        .font(.system(size: 12, weight: .semibold, design: .monospaced))
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Spacer()

                    if !content.isEmpty {
                        Button {
                            onCopyText(content)
                        } label: {
                            if standalone {
                                Label(L10n.t("复制内容", "Copy"), systemImage: "doc.on.clipboard")
                            } else {
                                Image(systemName: "doc.on.clipboard")
                            }
                        }
                        .buttonStyle(PiTaskGhostButtonStyle())
                        .help(L10n.t("复制文件内容", "Copy File Content"))
                    }

                    Button {
                        onCopyText(fileURL.path)
                    } label: {
                        Image(systemName: "doc.on.doc")
                    }
                    .buttonStyle(PiTaskGhostButtonStyle())
                    .help(L10n.t("复制绝对路径", "Copy Absolute Path"))

                    Button {
                        NSWorkspace.shared.activateFileViewerSelecting([fileURL])
                    } label: {
                        Image(systemName: "folder")
                    }
                    .buttonStyle(PiTaskGhostButtonStyle())
                    .help(L10n.t("在访达中显示", "Reveal in Finder"))

                    Button {
                        NSWorkspace.shared.open(fileURL)
                    } label: {
                        Image(systemName: "arrow.up.forward.app")
                    }
                    .buttonStyle(PiTaskGhostButtonStyle())
                    .help(L10n.t("外部打开", "Open Externally"))
                }
                .padding(.horizontal, standalone ? 16 : 12)
                .padding(.vertical, standalone ? 10 : 8)
                .background(standalone ? PiTaskTheme.headerBackground : Color.clear)

                Rectangle().fill(PiTaskTheme.subtleBorder).frame(height: 1)

                if standalone {
                    ScrollView {
                        previewBody(fileURL: fileURL, ext: ext, content: content)
                            .padding(18)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    previewBody(fileURL: fileURL, ext: ext, content: content)
                        .padding(12)
                }
            }
            .background(standalone ? PiTaskTheme.canvasBackground : PiTaskTheme.cardBackground)
            .clipShape(RoundedRectangle(cornerRadius: standalone ? 0 : PiTaskTheme.cardCornerRadius, style: .continuous))
            .overlay {
                if !standalone {
                    RoundedRectangle(cornerRadius: PiTaskTheme.cardCornerRadius, style: .continuous)
                        .stroke(PiTaskTheme.subtleBorder, lineWidth: 1)
                }
            }
        } else {
            PiTaskEmptyState(
                icon: "doc.text.magnifyingglass",
                title: L10n.t("从左侧选择文件预览", "Select a File to Preview"),
                subtitle: L10n.t("支持 Markdown 渲染预览与纯文本/代码只读查阅。", "Supports rendered Markdown and plain-text/code preview."),
                accent: PiTaskModuleAccent.task.color
            )
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    @ViewBuilder
    private func previewBody(fileURL: URL, ext: String, content: String) -> some View {
        if PiTaskAppState.isImageFile(path: fileURL.path), let nsImage = NSImage(contentsOfFile: fileURL.path) {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    let sizeLabel = PiTaskMediaHelper.pixelSizeLabel(for: nsImage)
                    if !sizeLabel.isEmpty {
                        PiTaskStatusBadge(sizeLabel, tone: .neutral)
                    }
                    Spacer()
                    Button {
                        PiTaskMediaHelper.copyImageToPasteboard(nsImage)
                    } label: {
                        Label(L10n.t("复制图片", "Copy Image"), systemImage: "doc.on.doc")
                    }
                    .buttonStyle(PiTaskGhostButtonStyle())
                }
                Image(nsImage: nsImage)
                    .resizable()
                    .aspectRatio(contentMode: .fit)
                    .frame(maxWidth: .infinity, maxHeight: standalone ? 620 : 340, alignment: .center)
                    .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).stroke(PiTaskTheme.subtleBorder, lineWidth: 1))
            }
        } else if content.isEmpty {
            Text(L10n.t("（空文件或二进制文件，可点击右上角外部打开）", "(Empty or binary file — open externally)"))
                .font(.system(size: 12))
                .foregroundStyle(.secondary)
                .padding(.vertical, 8)
        } else if ext == "md" || ext == "markdown" {
            StreamingMarkdownView(
                String(content.prefix(48_000)),
                baseDirectory: fileURL.deletingLastPathComponent().path
            )
        } else {
            ScrollView(.horizontal, showsIndicators: true) {
                Text(NativeSyntaxHighlighter.highlight(code: String(content.prefix(48_000)), language: ext))
                    .font(.system(size: 12, design: .monospaced))
                    .lineSpacing(3.5)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }
}

// MARK: - Compact Stacked Mode (For Narrow Right Quick-Sidebar)

struct TaskFileExplorerView: View {
    let nodes: [TaskFileNode]
    let rootURL: URL
    @Binding var selectedURL: URL?
    let onCopyText: (String) -> Void
    var onAppendToComposer: ((TaskFileNode) -> Void)? = nil
    var onRefresh: (() -> Void)? = nil

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            TaskFileTreeListView(
                nodes: nodes,
                selectedURL: $selectedURL,
                compact: true,
                onCopyText: onCopyText,
                onAppendToComposer: onAppendToComposer,
                onRefresh: onRefresh
            )

            if selectedURL != nil {
                TaskFileContentPreviewView(
                    fileURL: selectedURL,
                    rootURL: rootURL,
                    standalone: false,
                    onCopyText: onCopyText
                )
            }
        }
    }
}
