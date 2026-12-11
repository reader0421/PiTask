import AppKit
import PiTaskCore
import PiTaskDesignSystem
import SwiftUI

// MARK: - Task File Tree Model (Ported from Workbench TaskFileExplorerView)

struct TaskFileNode: Identifiable, Hashable {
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
            includingPropertiesForKeys: [.isDirectoryKey, .isHiddenKey],
            options: [.skipsHiddenFiles]
        ) else {
            return []
        }

        let ignoredNames: Set<String> = [".DS_Store", ".git", "node_modules", ".build", "segments"]
        var nodes: [TaskFileNode] = []
        for url in urls {
            let name = url.lastPathComponent
            if ignoredNames.contains(name) { continue }
            let values = try? url.resourceValues(forKeys: [.isDirectoryKey])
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
            let lhsReadme = !lhs.isDirectory && lhs.name.lowercased() == "readme.md"
            let rhsReadme = !rhs.isDirectory && rhs.name.lowercased() == "readme.md"
            if lhsReadme != rhsReadme { return lhsReadme }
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

// MARK: - Task File Explorer View (Tree + Inline Preview)

struct TaskFileExplorerView: View {
    let nodes: [TaskFileNode]
    let rootURL: URL
    @Binding var selectedURL: URL?
    let onCopyText: (String) -> Void

    @State private var searchQuery = ""
    @State private var expandedDirs: Set<String> = []
    @State private var initialized = false

    private var filteredNodes: [TaskFileNode] {
        let q = searchQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { return nodes }
        return nodes.compactMap { $0.filtered(by: q) }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if nodes.reduce(0, { $0 + $1.fileCount }) > 5 {
                PiTaskSearchField(L10n.t("过滤任务文件...", "Filter task files..."), text: $searchQuery)
            }

            if filteredNodes.isEmpty {
                PiTaskEmptyState(
                    icon: "folder",
                    title: nodes.isEmpty ? L10n.t("任务目录暂无文件", "No Files in Task Folder") : L10n.t("无匹配文件", "No Matching Files"),
                    accent: PiTaskModuleAccent.task.color
                )
                .frame(minHeight: 160)
            } else {
                VStack(alignment: .leading, spacing: 2) {
                    ForEach(filteredNodes) { node in
                        fileNodeRow(node, depth: 0)
                    }
                }
                .padding(8)
                .background(PiTaskTheme.cardBackground, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).stroke(PiTaskTheme.subtleBorder, lineWidth: 1))
            }

            if let fileURL = selectedURL, FileManager.default.fileExists(atPath: fileURL.path) {
                taskFilePreviewCard(fileURL: fileURL)
            }
        }
        .onAppear {
            if !initialized {
                for node in nodes where node.isDirectory {
                    expandedDirs.insert(node.id)
                }
                initialized = true
            }
            if selectedURL == nil {
                selectedURL = nodes.first(where: { !$0.isDirectory && $0.name.lowercased() == "readme.md" })?.url
                    ?? nodes.first(where: { !$0.isDirectory })?.url
            }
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
                            Image(systemName: isExpanded ? "chevron.down" : "chevron.right")
                                .font(.system(size: 9, weight: .semibold))
                                .foregroundStyle(.tertiary)
                                .frame(width: 10)
                            Image(systemName: isExpanded ? "folder.fill" : "folder")
                                .font(.system(size: 11))
                                .foregroundStyle(PiTaskTheme.warnColor)
                        } else {
                            Color.clear.frame(width: 10)
                            Image(systemName: iconForFile(node.name))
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
                    .padding(.vertical, 4)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(
                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                            .fill(isSelected ? PiTaskModuleAccent.task.color.opacity(0.15) : Color.clear)
                    )
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .contextMenu {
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
                }

                if node.isDirectory && isExpanded {
                    ForEach(node.children) { child in
                        fileNodeRow(child, depth: depth + 1)
                    }
                }
            }
        )
    }

    private func taskFilePreviewCard(fileURL: URL) -> some View {
        let ext = fileURL.pathExtension.lowercased()
        let content = (try? String(contentsOf: fileURL, encoding: .utf8)) ?? ""
        let rel = fileURL.path.hasPrefix(rootURL.path + "/")
            ? String(fileURL.path.dropFirst(rootURL.path.count + 1))
            : fileURL.lastPathComponent

        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Image(systemName: iconForFile(fileURL.lastPathComponent))
                    .font(.system(size: 11.5))
                    .foregroundStyle(PiTaskModuleAccent.task.color)
                Text(rel)
                    .font(.system(size: 11.5, weight: .semibold, design: .monospaced))
                    .lineLimit(1)
                    .truncationMode(.middle)
                Spacer()
                Button {
                    onCopyText(fileURL.path)
                } label: {
                    Image(systemName: "doc.on.doc")
                }
                .buttonStyle(PiTaskGhostButtonStyle())
                .help(L10n.t("复制路径", "Copy Path"))

                Button {
                    NSWorkspace.shared.open(fileURL)
                } label: {
                    Image(systemName: "arrow.up.forward.app")
                }
                .buttonStyle(PiTaskGhostButtonStyle())
                .help(L10n.t("外部打开", "Open Externally"))
            }

            Rectangle().fill(PiTaskTheme.subtleBorder).frame(height: 1)

            if content.isEmpty {
                Text(L10n.t("（空文件或二进制文件，可点击右上角外部打开）", "(Empty or binary file — open externally)"))
                    .font(.system(size: 11.5))
                    .foregroundStyle(.secondary)
                    .padding(.vertical, 8)
            } else if ext == "md" || ext == "markdown" {
                StreamingMarkdownView(String(content.prefix(24_000)))
            } else {
                ScrollView(.horizontal, showsIndicators: true) {
                    Text(String(content.prefix(24_000)))
                        .font(.system(size: 11.5, design: .monospaced))
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
        }
        .pitaskCard(padding: 12)
    }

    private func iconForFile(_ name: String) -> String {
        let lower = name.lowercased()
        if lower.hasSuffix(".md") || lower.hasSuffix(".markdown") { return "doc.richtext" }
        if lower.hasSuffix(".json") || lower.hasSuffix(".yaml") || lower.hasSuffix(".yml") { return "curlybraces" }
        if lower.hasSuffix(".swift") || lower.hasSuffix(".ts") || lower.hasSuffix(".py") || lower.hasSuffix(".sh") { return "chevron.left.forwardslash.chevron.right" }
        if lower.hasSuffix(".png") || lower.hasSuffix(".jpg") || lower.hasSuffix(".jpeg") || lower.hasSuffix(".webp") { return "photo" }
        return "doc.text"
    }
}
