import Foundation

public struct ComposerReference: Identifiable, Sendable, Equatable {
    public enum Kind: String, Sendable { case task, project, file }
    public let kind: Kind
    public let title: String
    public let value: String
    public let detail: String
    public var id: String { kind.rawValue + ":" + value }
    public var token: String {
        let label = String(title.prefix(80)).replacingOccurrences(of: "]", with: "］").replacingOccurrences(of: "\n", with: " ")
        return "@\(kind.rawValue)[\(label)](\(value)) "
    }

    public static func fileReference(name: String, relativePath: String) -> Self {
        let normalized = relativePath.hasPrefix("./") ? relativePath : "./" + relativePath
        return Self(kind: .file, title: name, value: normalized, detail: relativePath)
    }

    public static func appending(_ token: String, to draft: String) -> String {
        guard !draft.isEmpty else { return token }
        if let last = draft.last, !last.isWhitespace {
            return draft + " " + token
        }
        return draft + token
    }

    public static func query(in text: String, selection: NSRange) -> (NSRange, String)? {
        guard selection.length == 0, let cursor = Range(selection, in: text)?.lowerBound else { return nil }
        let tail = text[..<cursor].suffix(81)
        guard let start = tail.lastIndex(of: "@") else { return nil }
        if start != text.startIndex {
            let previous = text[text.index(before: start)]
            if previous.isASCII && (previous.isLetter || previous.isNumber || "._-+".contains(previous)) { return nil }
        }
        let query = text[text.index(after: start)..<cursor]
        guard !query.contains(where: { $0.isWhitespace || "[]()@".contains($0) }) else { return nil }
        return (NSRange(start..<cursor, in: text), String(query))
    }

    public static func files(in root: URL) -> [String] {
        guard (try? root.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink) != true else { return [] }
        let root = root.resolvingSymlinksInPath().standardizedFileURL
        let keys: Set<URLResourceKey> = [.isSymbolicLinkKey, .isRegularFileKey, .contentModificationDateKey]
        guard let walker = FileManager.default.enumerator(at: root, includingPropertiesForKeys: Array(keys), options: [.skipsHiddenFiles, .skipsPackageDescendants]) else { return [] }
        var entries: [(String, Date)] = []
        for case let url as URL in walker {
            if Task.isCancelled || entries.count >= 3000 { break }
            if walker.level > 12 || ["node_modules", "ephemeral-configs", "subtasks"].contains(url.lastPathComponent) {
                walker.skipDescendants(); continue
            }
            guard let info = try? url.resourceValues(forKeys: keys), info.isSymbolicLink != true else { walker.skipDescendants(); continue }
            guard info.isRegularFile == true, !url.path.contains(where: \.isNewline), walker.level > 0 else { continue }
            entries.append((url.pathComponents.suffix(walker.level).joined(separator: "/"), info.contentModificationDate ?? .distantPast))
        }
        return entries.sorted { $0.1 > $1.1 }.map(\.0)
    }

    public static func suggestions(query: String, projects: [ProjectDefinition], recent: [String], tasks: [TaskRecord], files: [String]) -> [Self] {
        var needle = query
        var filter: Kind?
        for (prefix, kind) in [("项目", Kind.project), ("任务", .task), ("文件", .file), ("project:", .project), ("task:", .task), ("file:", .file)] where needle.hasPrefix(prefix) {
            filter = kind
            needle = String(query.dropFirst(prefix.count)).trimmingCharacters(in: CharacterSet(charactersIn: ":："))
            break
        }
        func match(_ text: String) -> Bool { needle.isEmpty || text.localizedCaseInsensitiveContains(needle) }
        let p = projects.filter { !$0.archived && match([$0.id, $0.slug, $0.name, ($0.aliases ?? []).joined(separator: " ")].joined(separator: " ")) }
            .sorted { (recent.firstIndex(of: $0.id) ?? Int.max) < (recent.firstIndex(of: $1.id) ?? Int.max) }
            .map { Self(kind: .project, title: $0.name, value: $0.id, detail: $0.slug) }
        let t = tasks.filter { $0.status != .archived && match($0.title + " " + $0.id) }.sorted { $0.updatedAt > $1.updatedAt }
            .map { Self(kind: .task, title: $0.title, value: $0.id, detail: $0.id) }
        let f = files.filter(match).prefix(60).map { Self(kind: .file, title: ($0 as NSString).lastPathComponent, value: "./" + $0, detail: $0) }
        if let filter { return Array((p + t + f).filter { $0.kind == filter }.prefix(60)) }
        return Array((0..<20).flatMap { i in [p, t, f].compactMap { $0.indices.contains(i) ? $0[i] : nil } })
    }
}
