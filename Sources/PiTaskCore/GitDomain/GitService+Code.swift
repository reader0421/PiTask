import Foundation

public extension GitService {
    private static let maxPreviewBytes = 1_500_000

    // MARK: - Full Commit Graph (with date-order, refs, unpulled detection, pagination)

    func commitGraph(
        repoPath: String,
        branch: String? = nil,
        query: String? = nil,
        skip: Int = 0,
        limit: Int = 120
    ) async throws -> GitCommitGraphPage {
        let refs = try await listCompareRefs(repoPath: repoPath)
        let trimmedQuery = query?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let trimmedBranch = branch?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""

        // Detect commits reachable from remote upstream but not local HEAD
        var unpulledSet = Set<String>()
        if let rawUnpulled = try? await runGit(repoPath, ["rev-list", "--max-count=500", "HEAD..@{upstream}"]) {
            for line in rawUnpulled.split(whereSeparator: \.isNewline) {
                unpulledSet.insert(String(line))
            }
        }

        let pageSize = min(max(1, limit), Int.max - 1)
        let fetchCount = pageSize + 1
        var args = [
            "log",
            "--date-order",
            "--skip=\(max(0, skip))",
            "--max-count=\(fetchCount)",
            "--format=%H%x1f%h%x1f%P%x1f%D%x1f%an%x1f%aI%x1f%s",
        ]
        if !trimmedQuery.isEmpty {
            args.append("--grep=\(trimmedQuery)")
            args.append("--regexp-ignore-case")
        }
        if trimmedBranch.isEmpty {
            args.append("--all")
        } else {
            args.append(try Self.revisionArgument(trimmedBranch, label: "branch"))
        }

        let raw = (try? await runGit(repoPath, args)) ?? ""
        let remoteSet = Set(refs.remote)
        var parsed: [GitGraphCommit] = []
        for line in raw.split(whereSeparator: \.isNewline) {
            let cols = line.split(separator: "\u{1F}", omittingEmptySubsequences: false).map(String.init)
            guard cols.count >= 7, !cols[0].isEmpty else { continue }
            let hash = cols[0]
            let parents = cols[2].split(separator: " ").map(String.init).filter { !$0.isEmpty }
            let parsedRefs = parseCommitRefs(cols[3], remoteBranches: remoteSet)
            parsed.append(
                GitGraphCommit(
                    hash: hash,
                    shortHash: cols[1],
                    parentHashes: parents,
                    refs: parsedRefs,
                    author: cols[4],
                    authoredAt: cols[5],
                    subject: cols[6],
                    unpulled: unpulledSet.contains(hash)
                )
            )
        }

        let hasMore = parsed.count > pageSize
        if hasMore {
            parsed = Array(parsed.prefix(pageSize))
        }

        return GitCommitGraphPage(
            commits: parsed,
            hasMore: hasMore,
            localBranches: refs.local,
            remoteBranches: refs.remote,
            unpulledCount: unpulledSet.count
        )
    }

    // MARK: - Commit Detail & Changed Files

    func commitDetail(repoPath: String, hash: String) async throws -> GitCommitDetail {
        let cleanHash = try Self.revisionArgument(hash, label: "commit hash")
        let metaRaw = try await runGit(
            repoPath,
            ["show", "-s", "--format=%H%x1f%P%x1f%an%x1f%cn%x1f%aI%x1f%s%x1f%b", cleanHash]
        )
        let cols = metaRaw.split(separator: "\u{1F}", maxSplits: 6, omittingEmptySubsequences: false).map(String.init)
        let fullHash = cols.indices.contains(0) ? cols[0] : cleanHash
        let parents = cols.indices.contains(1) ? cols[1].split(separator: " ").map(String.init).filter { !$0.isEmpty } : []
        let author = cols.indices.contains(2) ? cols[2] : ""
        let committer = cols.indices.contains(3) ? cols[3] : author
        let authoredAt = cols.indices.contains(4) ? cols[4] : ""
        let subject = cols.indices.contains(5) ? cols[5] : ""
        let body = cols.indices.contains(6) ? cols[6].trimmingCharacters(in: .whitespacesAndNewlines) : ""

        async let localRaw = (try? await runGit(repoPath, ["branch", "--contains", fullHash, "--format=%(HEAD)\u{1F}%(refname:short)"])) ?? ""
        async let remoteRaw = (try? await runGit(repoPath, ["branch", "-r", "--contains", fullHash, "--format=%(refname:short)"])) ?? ""
        async let tagsRaw = (try? await runGit(repoPath, ["tag", "--points-at", fullHash])) ?? ""
        async let filesRaw = commitChangedFiles(repoPath: repoPath, hash: fullHash)

        var localBranches: [String] = []
        var currentBranch: String?
        for line in await localRaw.split(whereSeparator: \.isNewline) {
            let parts = line.split(separator: "\u{1F}", omittingEmptySubsequences: false).map(String.init)
            guard parts.count >= 2, !parts[1].isEmpty else { continue }
            if parts[0] == "*" { currentBranch = parts[1] }
            localBranches.append(parts[1])
        }

        let remoteBranches = await remoteRaw
            .split(whereSeparator: \.isNewline)
            .map(String.init)
            .filter { !$0.isEmpty && !$0.hasSuffix("/HEAD") }

        let tags = await tagsRaw
            .split(whereSeparator: \.isNewline)
            .map(String.init)
            .filter { !$0.isEmpty }

        let changedFiles = (try? await filesRaw) ?? []

        return GitCommitDetail(
            hash: fullHash,
            subject: subject,
            body: body,
            author: author,
            committer: committer,
            authoredAt: authoredAt,
            parents: parents,
            localBranches: localBranches,
            currentBranch: currentBranch,
            remoteBranches: remoteBranches,
            tags: tags,
            changedFiles: changedFiles
        )
    }

    func commitChangedFiles(repoPath: String, hash: String) async throws -> [GitDiffFileEntry] {
        let cleanHash = try Self.revisionArgument(hash, label: "commit hash")
        let raw = try await runGit(
            repoPath,
            ["diff-tree", "--no-commit-id", "--name-status", "-r", "-M", "--first-parent", "--root", cleanHash]
        )
        return parseNameStatus(raw)
    }

    // MARK: - Monaco File Pair Loaders (Original vs Modified)

    func workingFilePair(
        repoPath: String,
        path: String,
        originalPath: String? = nil,
        staged: Bool = false
    ) async throws -> GitFileDiffContent {
        let normalizedRepo = PiTaskPaths.normalizePath(repoPath).path
        let origRefPath = originalPath ?? path

        if staged {
            let originalData = (try? await readBlobData(repoPath: normalizedRepo, spec: "HEAD:\(origRefPath)")) ?? .empty
            let modifiedData = (try? await readBlobData(repoPath: normalizedRepo, spec: ":0:\(path)")) ?? .empty
            return makeDiffContent(path: path, originalData: originalData, modifiedData: modifiedData)
        } else {
            // Unstaged diff compares index (:0:path) or HEAD against working tree file
            let indexData = try? await readBlobData(repoPath: normalizedRepo, spec: ":0:\(origRefPath)")
            let originalData: Preview
            if let indexData {
                originalData = indexData
            } else {
                originalData = (try? await readBlobData(repoPath: normalizedRepo, spec: "HEAD:\(origRefPath)")) ?? .empty
            }
            let url = try Self.workspaceURL(root: URL(fileURLWithPath: normalizedRepo), path: path)
            let modifiedData = FileManager.default.fileExists(atPath: url.path) ? try readPreview(url) : .empty
            return makeDiffContent(path: path, originalData: originalData, modifiedData: modifiedData)
        }
    }

    func commitFilePair(
        repoPath: String,
        hash: String,
        path: String,
        originalPath: String? = nil
    ) async throws -> GitFileDiffContent {
        let normalizedRepo = PiTaskPaths.normalizePath(repoPath).path
        let origRefPath = originalPath ?? path
        let originalData = (try? await readBlobData(repoPath: normalizedRepo, spec: "\(hash)^:\(origRefPath)")) ?? .empty
        let modifiedData = (try? await readBlobData(repoPath: normalizedRepo, spec: "\(hash):\(path)")) ?? .empty
        return makeDiffContent(path: path, originalData: originalData, modifiedData: modifiedData)
    }

    func compareFilePair(
        repoPath: String,
        baseOid: String,
        sourceOid: String,
        path: String,
        originalPath: String? = nil
    ) async throws -> GitFileDiffContent {
        let normalizedRepo = PiTaskPaths.normalizePath(repoPath).path
        let origRefPath = originalPath ?? path
        let originalData = (try? await readBlobData(repoPath: normalizedRepo, spec: "\(baseOid):\(origRefPath)")) ?? .empty
        let modifiedData = (try? await readBlobData(repoPath: normalizedRepo, spec: "\(sourceOid):\(path)")) ?? .empty
        return makeDiffContent(path: path, originalData: originalData, modifiedData: modifiedData)
    }

    // MARK: - Read Repository File (Workspace or Historical Revision)

    func readRepositoryFile(
        repoPath: String,
        path: String,
        revision: String? = nil
    ) async throws -> GitFileReadResult {
        let normalizedRepo = PiTaskPaths.normalizePath(repoPath).path
        let preview: Preview
        let revLabel: String?
        if let revision, !revision.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            preview = try await readBlobData(repoPath: normalizedRepo, spec: "\(revision):\(path)")
            revLabel = String(revision.prefix(8))
        } else {
            let fileURL = try Self.workspaceURL(root: URL(fileURLWithPath: normalizedRepo), path: path)
            preview = try readPreview(fileURL)
            revLabel = nil
        }

        let data = preview.data
        if preview.size > Self.maxPreviewBytes {
            return GitFileReadResult(
                path: path,
                content: "",
                isBinary: false,
                notice: "File is too large (\(ByteCountFormatter.string(fromByteCount: preview.size, countStyle: .file))) for inline preview. Open it in an external editor.",
                revisionLabel: revLabel
            )
        }
        if isLikelyBinary(data) {
            return GitFileReadResult(
                path: path,
                content: "",
                isBinary: true,
                notice: "Binary files cannot be previewed as text.",
                revisionLabel: revLabel
            )
        }
        let text = String(data: data, encoding: .utf8)
            ?? String(data: data, encoding: .isoLatin1)
            ?? ""
        return GitFileReadResult(
            path: path,
            content: text,
            isBinary: false,
            notice: nil,
            revisionLabel: revLabel
        )
    }

    /// Reads raw binary bytes for media preview (workspace file or historical Git blob).
    func readRepositoryBlob(
        repoPath: String,
        path: String,
        revision: String? = nil,
        maxBytes: Int64 = 25 * 1024 * 1024
    ) async throws -> (data: Data, size: Int64, revisionLabel: String?) {
        let normalizedRepo = PiTaskPaths.normalizePath(repoPath).path
        if let revision, !revision.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            let preview = try await readBlobData(repoPath: normalizedRepo, spec: "\(revision):\(path)", maxBytes: maxBytes)
            return (preview.data, preview.size, String(revision.prefix(8)))
        }
        let fileURL = try Self.workspaceURL(root: URL(fileURLWithPath: normalizedRepo), path: path)
        let attrs = try FileManager.default.attributesOfItem(atPath: fileURL.path)
        let size = (attrs[.size] as? NSNumber)?.int64Value ?? 0
        if size > maxBytes {
            return (Data(), size, nil)
        }
        let data = try Data(contentsOf: fileURL, options: [.mappedIfSafe])
        return (data, size, nil)
    }

    // MARK: - Lazy Directory Tree

    func listDirectory(
        repoPath: String,
        directory: String = "",
        showIgnored: Bool = false
    ) async throws -> [GitDirectoryEntry] {
        let normalizedRepo = PiTaskPaths.normalizePath(repoPath).path
        let dirURL = try Self.workspaceURL(root: URL(fileURLWithPath: normalizedRepo, isDirectory: true), path: directory)

        let fm = FileManager.default
        let items = try fm.contentsOfDirectory(
            at: dirURL,
            includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey],
            options: []
        )

        var rawEntries: [(name: String, relPath: String, kind: GitDirectoryEntryKind)] = []
        for url in items {
            let name = url.lastPathComponent
            if name == ".git" { continue }
            let values = try? url.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
            let kind: GitDirectoryEntryKind
            if values?.isSymbolicLink == true {
                kind = .symlink
            } else if values?.isDirectory == true {
                kind = .directory
            } else {
                kind = .file
            }
            let relPath = directory.isEmpty ? name : "\(directory)/\(name)"
            rawEntries.append((name, relPath, kind))
        }

        var ignoredSet = Set<String>()
        if !rawEntries.isEmpty {
            let pathsToCheck = rawEntries.map { $0.kind == .directory ? "\($0.relPath)/" : $0.relPath }
            if let ignoredRaw = try? await runGitCheckIgnore(repoPath: normalizedRepo, paths: pathsToCheck) {
                for line in ignoredRaw.split(whereSeparator: \.isNewline) {
                    var trimmed = String(line)
                    if trimmed.hasSuffix("/") { trimmed.removeLast() }
                    ignoredSet.insert(trimmed)
                }
            }
        }

        var result: [GitDirectoryEntry] = []
        for item in rawEntries {
            let isIgnored = ignoredSet.contains(item.relPath)
            if isIgnored && !showIgnored { continue }
            result.append(GitDirectoryEntry(name: item.name, path: item.relPath, kind: item.kind, ignored: isIgnored))
        }

        return result.sorted { lhs, rhs in
            if (lhs.kind == .directory) != (rhs.kind == .directory) {
                return lhs.kind == .directory
            }
            return lhs.name.localizedStandardCompare(rhs.name) == .orderedAscending
        }
    }

    // MARK: - Branch Compare (Refs, Summary, Entries, Commits, Conflict Dry-Run)

    func listCompareRefs(repoPath: String) async throws -> GitCompareRefs {
        let localRaw = (try? await runGit(repoPath, ["for-each-ref", "--format=%(HEAD)\u{1F}%(refname:short)", "refs/heads"])) ?? ""
        let remoteRaw = (try? await runGit(repoPath, ["for-each-ref", "--format=%(refname:short)", "refs/remotes"])) ?? ""

        var local: [String] = []
        var current = ""
        for line in localRaw.split(whereSeparator: \.isNewline) {
            let cols = line.split(separator: "\u{1F}", omittingEmptySubsequences: false).map(String.init)
            guard cols.count >= 2, !cols[1].isEmpty else { continue }
            if cols[0] == "*" { current = cols[1] }
            local.append(cols[1])
        }

        let remote = remoteRaw
            .split(whereSeparator: \.isNewline)
            .map(String.init)
            .filter { !$0.isEmpty && !$0.hasSuffix("/HEAD") }

        let defaultSource = current.isEmpty ? (local.first ?? "") : current
        let preferredTargets = ["origin/main", "origin/master", "main", "master", "origin/dev", "dev"]
        let all = remote + local
        let defaultTarget = preferredTargets.first(where: { $0 != defaultSource && all.contains($0) })
            ?? all.first(where: { $0 != defaultSource })
            ?? ""

        return GitCompareRefs(local: local, remote: remote, defaultSource: defaultSource, defaultTarget: defaultTarget)
    }

    func compareBranches(repoPath: String, source: String, target: String) async throws -> GitBranchCompareResult {
        let cleanSource = try Self.revisionArgument(source, label: "source branch")
        let cleanTarget = try Self.revisionArgument(target, label: "target branch")

        let sourceOid = try await runGit(repoPath, ["rev-parse", cleanSource])
        let baseOid = (try? await runGit(repoPath, ["merge-base", cleanTarget, cleanSource])) ?? cleanTarget

        let countsRaw = (try? await runGit(repoPath, ["rev-list", "--left-right", "--count", "\(cleanTarget)...\(cleanSource)"])) ?? "0\t0"
        let countParts = countsRaw.split(whereSeparator: { $0 == "\t" || $0 == " " }).compactMap { Int($0) }
        let targetAhead = countParts.indices.contains(0) ? countParts[0] : 0
        let commitCount = countParts.indices.contains(1) ? countParts[1] : 0

        let nameStatusRaw = (try? await runGit(repoPath, ["diff", "--name-status", "-M", "\(baseOid)..\(sourceOid)"])) ?? ""
        let entries = parseNameStatus(nameStatusRaw)

        let numstatRaw = (try? await runGit(repoPath, ["diff", "--numstat", "\(baseOid)..\(sourceOid)"])) ?? ""
        var additions = 0
        var deletions = 0
        for line in numstatRaw.split(whereSeparator: \.isNewline) {
            let cols = line.split(separator: "\t")
            if cols.count >= 2 {
                additions += Int(cols[0]) ?? 0
                deletions += Int(cols[1]) ?? 0
            }
        }

        let commitsRaw = (try? await runGit(repoPath, ["log", "--max-count=200", "--format=%H%x1f%aI%x1f%an%x1f%s", "\(cleanTarget)..\(cleanSource)"])) ?? ""
        let commits: [GitCommitSummary] = commitsRaw.split(whereSeparator: \.isNewline).compactMap { line in
            let cols = line.split(separator: "\u{1F}", omittingEmptySubsequences: false).map(String.init)
            guard cols.count >= 4, !cols[0].isEmpty else { return nil }
            return GitCommitSummary(hash: cols[0], authoredAt: cols[1], author: cols[2], subject: cols[3])
        }

        // Dry-run conflict check using `git merge-tree --write-tree --name-only` (Git 2.38+)
        var conflicts: [String] = []
        let mergeTreeOut = try? await runGitProcess(repoPath, ["merge-tree", "--write-tree", "--name-only", cleanTarget, cleanSource])
        if let mergeTreeOut, mergeTreeOut.exitCode == 1 {
            let lines = mergeTreeOut.stdoutString.split(whereSeparator: \.isNewline).map(String.init)
            // First line is tree oid; subsequent non-empty lines before blank line are conflicted paths
            for line in lines.dropFirst() {
                if line.trimmingCharacters(in: .whitespaces).isEmpty { break }
                if !line.hasPrefix("CONFLICT") {
                    conflicts.append(line)
                }
            }
        }

        return GitBranchCompareResult(
            source: cleanSource,
            target: cleanTarget,
            sourceOid: sourceOid,
            baseOid: baseOid,
            commitCount: commitCount,
            targetAhead: targetAhead,
            additions: additions,
            deletions: deletions,
            entries: entries,
            commits: commits,
            conflicts: conflicts
        )
    }

    // MARK: - Private Helpers

    private struct Preview {
        let size: Int64
        let data: Data
        static let empty = Preview(size: 0, data: Data())
    }

    private func readPreview(_ url: URL) throws -> Preview {
        let metadata = try url.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey])
        guard metadata.isRegularFile == true else { throw PiTaskError.invalidInput("Expected a regular file.") }
        let size = Int64(metadata.fileSize ?? 0)
        if size > Self.maxPreviewBytes { return Preview(size: size, data: Data()) }
        let file = try FileHandle(forReadingFrom: url)
        defer { try? file.close() }
        let data = try file.read(upToCount: Self.maxPreviewBytes + 1) ?? Data()
        return Preview(size: Int64(data.count), data: data)
    }

    private func readBlobData(repoPath: String, spec: String, maxBytes: Int64 = Int64(GitService.maxPreviewBytes)) async throws -> Preview {
        guard !spec.hasPrefix("-"), !spec.contains("\0") else { throw PiTaskError.invalidInput("Invalid Git object.") }
        // Resolve once to an immutable object so a branch/index update between
        // the size check and the read cannot silently substitute another blob.
        let oid = try await runGit(repoPath, ["rev-parse", "--verify", spec])
        let rawSize = try await runGit(repoPath, ["cat-file", "-s", oid])
        guard let size = Int64(rawSize), size >= 0 else {
            throw PiTaskError.ioError("Invalid Git object size.")
        }
        if size > maxBytes { return Preview(size: size, data: Data()) }
        return Preview(size: size, data: try await runGitRaw(repoPath, ["cat-file", "blob", oid]))
    }

    private func runGitCheckIgnore(repoPath: String, paths: [String]) async throws -> String {
        let output = try await runGitProcess(repoPath, ["check-ignore", "--"] + paths)
        return output.stdoutString
    }

    private func runGitProcess(_ repoPath: String, _ args: [String]) async throws -> ProcessOutput {
        try await runGitOutput(repoPath, args)
    }

    private func isLikelyBinary(_ data: Data) -> Bool {
        let sample = data.prefix(8192)
        return sample.contains(0)
    }

    private func makeDiffContent(path: String, originalData original: Preview, modifiedData modified: Preview) -> GitFileDiffContent {
        if original.size > Self.maxPreviewBytes || modified.size > Self.maxPreviewBytes {
            return GitFileDiffContent(
                path: path,
                original: "",
                modified: "",
                isBinary: false,
                notice: "File is too large for inline diff preview."
            )
        }
        let originalData = original.data
        let modifiedData = modified.data
        if isLikelyBinary(originalData) || isLikelyBinary(modifiedData) {
            return GitFileDiffContent(
                path: path,
                original: "",
                modified: "",
                isBinary: true,
                notice: "Binary files cannot be displayed as a text diff."
            )
        }
        let origText = String(data: originalData, encoding: .utf8) ?? String(data: originalData, encoding: .isoLatin1) ?? ""
        let modText = String(data: modifiedData, encoding: .utf8) ?? String(data: modifiedData, encoding: .isoLatin1) ?? ""
        return GitFileDiffContent(path: path, original: origText, modified: modText)
    }

    private func parseCommitRefs(_ raw: String, remoteBranches: Set<String>) -> [GitCommitRef] {
        guard !raw.trimmingCharacters(in: .whitespaces).isEmpty else { return [] }
        var result: [GitCommitRef] = []
        for token in raw.split(separator: ",") {
            let item = token.trimmingCharacters(in: .whitespaces)
            guard !item.isEmpty else { continue }
            if item.hasPrefix("HEAD -> ") {
                let name = String(item.dropFirst("HEAD -> ".count))
                result.append(GitCommitRef(name: name, type: .local, isCurrent: true))
            } else if item == "HEAD" {
                result.append(GitCommitRef(name: "HEAD", type: .head, isCurrent: true))
            } else if item.hasPrefix("tag: ") {
                let name = String(item.dropFirst("tag: ".count))
                result.append(GitCommitRef(name: name, type: .tag))
            } else if remoteBranches.contains(item) || item.contains("/") {
                if !item.hasSuffix("/HEAD") {
                    result.append(GitCommitRef(name: item, type: .remote))
                }
            } else {
                result.append(GitCommitRef(name: item, type: .local))
            }
        }
        return result
    }

    private func parseNameStatus(_ raw: String) -> [GitDiffFileEntry] {
        var result: [GitDiffFileEntry] = []
        for line in raw.split(whereSeparator: \.isNewline) {
            let cols = line.split(separator: "\t", omittingEmptySubsequences: false).map(String.init)
            guard cols.count >= 2 else { continue }
            let code = String(cols[0].prefix(1))
            if (code == "R" || code == "C"), cols.count >= 3 {
                result.append(GitDiffFileEntry(
                    path: Self.unquoteGitPath(cols[2]),
                    originalPath: Self.unquoteGitPath(cols[1]),
                    state: code
                ))
            } else {
                result.append(GitDiffFileEntry(
                    path: Self.unquoteGitPath(cols[1]),
                    originalPath: nil,
                    state: code
                ))
            }
        }
        return result
    }

    static func unquoteGitPath(_ raw: String) -> String {
        guard raw.count >= 2, raw.hasPrefix("\""), raw.hasSuffix("\"") else {
            return raw
        }
        let inner = Array(raw.dropFirst().dropLast().utf8)
        var out: [UInt8] = []
        out.reserveCapacity(inner.count)
        var i = 0
        while i < inner.count {
            let b = inner[i]
            if b == 0x5C, i + 1 < inner.count { // '\'
                let next = inner[i + 1]
                switch next {
                case 0x61: out.append(0x07); i += 2 // \a
                case 0x62: out.append(0x08); i += 2 // \b
                case 0x74: out.append(0x09); i += 2 // \t
                case 0x6E: out.append(0x0A); i += 2 // \n
                case 0x76: out.append(0x0B); i += 2 // \v
                case 0x66: out.append(0x0C); i += 2 // \f
                case 0x72: out.append(0x0D); i += 2 // \r
                case 0x22: out.append(0x22); i += 2 // \"
                case 0x5C: out.append(0x5C); i += 2 // \\
                case 0x30...0x37:
                    if i + 3 < inner.count,
                       (0x30...0x37).contains(inner[i + 2]),
                       (0x30...0x37).contains(inner[i + 3])
                    {
                        let val = ((inner[i + 1] - 0x30) << 6) | ((inner[i + 2] - 0x30) << 3) | (inner[i + 3] - 0x30)
                        out.append(val)
                        i += 4
                    } else {
                        out.append(next)
                        i += 2
                    }
                default:
                    out.append(next)
                    i += 2
                }
            } else {
                out.append(b)
                i += 1
            }
        }
        return String(decoding: out, as: UTF8.self)
    }
}
