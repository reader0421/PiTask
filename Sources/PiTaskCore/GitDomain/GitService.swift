import Foundation

/// Non-interactive Git CLI service powering repository scanning, graph/diff/search, staging/commit, and commands.
public struct GitService: Sendable {
    private let runner: any ProcessRunning
    public let gitBinary: String

    public init(
        runner: any ProcessRunning = SystemProcessRunner(),
        gitBinary: String = "/usr/bin/git"
    ) {
        self.runner = runner
        self.gitBinary = gitBinary
    }

    // MARK: - Status & Project Scanning

    public func status(repoPath: String, allUntracked: Bool = false) async throws -> GitStatusReport {
        let normalizedPath = PiTaskPaths.normalizePath(repoPath).path
        guard FileManager.default.fileExists(atPath: normalizedPath) else {
            return GitStatusReport(isGitRepo: false, path: normalizedPath)
        }

        let inside = try? await runGit(normalizedPath, ["rev-parse", "--is-inside-work-tree"])
        guard inside?.trimmingCharacters(in: .whitespacesAndNewlines) == "true" else {
            return GitStatusReport(isGitRepo: false, path: normalizedPath)
        }

        var statusArgs = ["status", "--porcelain=v2", "--branch", "-z"]
        if allUntracked {
            statusArgs.append("--untracked-files=all")
        }
        let porcelainData = try await runGitRaw(normalizedPath, statusArgs)
        let records = splitNullTerminatedRecords(porcelainData)
        let branchInfo = parseBranchHeader(records)
        let changes = parsePorcelainChanges(records)

        let recentCommits = (try? await readCommitSummaries(normalizedPath, revision: "HEAD", limit: 10)) ?? []
        var unpushedCommits: [GitCommitSummary] = []
        if branchInfo.upstream != nil && branchInfo.ahead > 0 {
            unpushedCommits = (try? await readCommitSummaries(normalizedPath, revision: "@{upstream}..HEAD", limit: max(10, branchInfo.ahead))) ?? []
        }
        var remoteCommits: [GitCommitSummary] = []
        if branchInfo.upstream != nil && branchInfo.behind > 0 {
            remoteCommits = (try? await readCommitSummaries(normalizedPath, revision: "HEAD..@{upstream}", limit: max(10, branchInfo.behind))) ?? []
        }

        let operation = await detectOperation(normalizedPath)

        return GitStatusReport(
            isGitRepo: true,
            path: normalizedPath,
            branch: branchInfo.branch,
            oid: branchInfo.oid,
            upstream: branchInfo.upstream,
            ahead: branchInfo.ahead,
            behind: branchInfo.behind,
            detached: branchInfo.branch == "(detached)",
            dirty: !changes.isEmpty,
            operation: operation,
            changes: changes,
            recentCommits: recentCommits,
            unpushedCommits: unpushedCommits,
            remoteCommits: remoteCommits
        )
    }

    public func scanProjects(_ projects: [ProjectDefinition]) async throws -> [RepoScanItem] {
        var items: [RepoScanItem] = []
        for project in projects {
            for repo in project.repositories {
                let report = try await status(repoPath: repo.path)
                items.append(
                    RepoScanItem(
                        projectId: project.id,
                        projectSlug: project.slug,
                        projectName: project.name,
                        repositoryId: repo.id,
                        repositorySlug: repo.slug,
                        repositoryName: repo.name,
                        path: repo.path,
                        status: report
                    )
                )
            }
        }
        return items
    }

    // MARK: - Remote Sync

    public func fetch(repoPath: String) async throws {
        _ = try await runGit(repoPath, ["-c", "http.version=HTTP/1.1", "-c", "credential.interactive=false", "fetch", "--prune"])
    }

    public func pull(repoPath: String) async throws {
        _ = try await runGit(repoPath, ["-c", "http.version=HTTP/1.1", "-c", "credential.interactive=false", "pull", "--ff-only"])
    }

    public func push(repoPath: String) async throws {
        _ = try await runGit(repoPath, ["-c", "http.version=HTTP/1.1", "-c", "credential.interactive=false", "push"])
    }

    // MARK: - Log, Diff, Branches, Search & Files

    public func log(
        repoPath: String,
        limit: Int = 50,
        query: String? = nil,
        branch: String? = nil
    ) async throws -> [GitCommitGraphEntry] {
        var args = [
            "log",
            "--max-count=\(max(1, limit))",
            "--format=%H%x1f%h%x1f%P%x1f%D%x1f%an%x1f%aI%x1f%s",
        ]
        if let query, !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            args.append("--grep=\(query)")
            args.append("--regexp-ignore-case")
        }
        if let branch, !branch.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            args.append(try Self.revisionArgument(branch, label: "branch"))
        }

        let raw = (try? await runGit(repoPath, args)) ?? ""
        return raw
            .split(whereSeparator: \.isNewline)
            .compactMap { line -> GitCommitGraphEntry? in
                let cols = line.split(separator: "\u{1F}", omittingEmptySubsequences: false).map(String.init)
                guard cols.count >= 7, !cols[0].isEmpty else { return nil }
                let parents = cols[2].split(separator: " ").map(String.init).filter { !$0.isEmpty }
                let refs = cols[3]
                    .split(separator: ",")
                    .map { $0.trimmingCharacters(in: .whitespaces) }
                    .filter { !$0.isEmpty }
                return GitCommitGraphEntry(
                    hash: cols[0],
                    shortHash: cols[1],
                    parentHashes: parents,
                    refs: refs,
                    author: cols[4],
                    authoredAt: cols[5],
                    subject: cols[6]
                )
            }
    }

    public func commitDiff(repoPath: String, hash: String) async throws -> String {
        let cleanHash = try Self.revisionArgument(hash, label: "commit hash")
        return try await runGit(repoPath, ["show", "--stat", "--patch", "--no-color", cleanHash])
    }

    public func workingDiff(repoPath: String, staged: Bool = false, filePath: String? = nil) async throws -> String {
        var args = ["--literal-pathspecs", "diff", "--no-color"]
        if staged {
            args.append("--staged")
        }
        if let filePath, !filePath.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            args.append("--")
            args.append(filePath)
        }
        return try await runGit(repoPath, args)
    }

    public func compareDiff(repoPath: String, baseRef: String, targetRef: String) async throws -> String {
        let base = try Self.revisionArgument(baseRef, label: "base ref")
        let target = try Self.revisionArgument(targetRef, label: "target ref")
        return try await runGit(repoPath, ["diff", "--no-color", "\(base)...\(target)"])
    }

    public func branches(repoPath: String) async throws -> [GitBranchInfo] {
        let raw = try await runGit(
            repoPath,
            ["for-each-ref", "--format=%(HEAD)\u{1F}%(refname:short)\u{1F}%(upstream:short)\u{1F}%(objectname:short)", "refs/heads"]
        )
        return raw
            .split(whereSeparator: \.isNewline)
            .compactMap { line -> GitBranchInfo? in
                let cols = line.split(separator: "\u{1F}", omittingEmptySubsequences: false).map(String.init)
                guard cols.count >= 4, !cols[1].isEmpty else { return nil }
                return GitBranchInfo(
                    name: cols[1],
                    isCurrent: cols[0] == "*",
                    upstream: cols[2].isEmpty ? nil : cols[2],
                    commitHash: cols[3]
                )
            }
    }

    public func checkout(repoPath: String, branch: String, create: Bool = false) async throws {
        let cleanBranch = try Self.revisionArgument(branch, label: "branch name")
        let args = create ? ["switch", "-c", cleanBranch] : ["switch", cleanBranch]
        _ = try await runGit(repoPath, args)
    }

    public func stage(repoPath: String, paths: [String] = []) async throws {
        if paths.isEmpty {
            _ = try await runGit(repoPath, ["add", "-A"])
        } else {
            _ = try await runGit(repoPath, ["--literal-pathspecs", "add", "--"] + paths)
        }
    }

    public func unstage(repoPath: String, paths: [String] = []) async throws {
        if paths.isEmpty {
            _ = try await runGit(repoPath, ["reset", "HEAD"])
        } else {
            _ = try await runGit(repoPath, ["--literal-pathspecs", "reset", "HEAD", "--"] + paths)
        }
    }

    @discardableResult
    public func commit(repoPath: String, message: String, stageAll: Bool = false) async throws -> String {
        let cleanMessage = try TaskValidation.requireText(message, label: "commit message")
        if stageAll {
            try await stage(repoPath: repoPath)
        }
        _ = try await runGit(repoPath, ["commit", "-m", cleanMessage])
        return try await runGit(repoPath, ["rev-parse", "--short", "HEAD"]).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    public func listFiles(repoPath: String) async throws -> [String] {
        try splitNullTerminatedRecords(await runGitRaw(repoPath, ["ls-files", "-z"]))
    }

    public func searchContent(repoPath: String, query: String, limit: Int = 100) async throws -> [GitSearchMatch] {
        let cleanQuery = try TaskValidation.requireText(query, label: "search query")
        let output = try await runner.run(
            executableURL: URL(fileURLWithPath: gitBinary),
            arguments: ["-C", repoPath, "-c", "core.quotepath=false", "grep", "-n", "-I", "--no-color", "-F", "--", cleanQuery],
            environment: nonInteractiveEnv()
        )
        // `git grep` exits 1 when there are zero matches
        if output.exitCode == 1 && output.stderrString.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return []
        }
        guard output.exitCode == 0 else {
            throw PiTaskError.ioError("git grep failed (\(output.exitCode)): \(output.stderrString.trimmingCharacters(in: .whitespacesAndNewlines))")
        }

        var matches: [GitSearchMatch] = []
        for line in output.stdoutString.split(whereSeparator: \.isNewline) {
            let parts = line.split(separator: ":", maxSplits: 2, omittingEmptySubsequences: false).map(String.init)
            guard parts.count == 3, let lineNum = Int(parts[1]) else { continue }
            matches.append(GitSearchMatch(path: parts[0], lineNumber: lineNum, lineText: parts[2]))
            if matches.count >= max(1, limit) { break }
        }
        return matches
    }

    public func runRepositoryCommand(
        repoPath: String,
        command: String,
        workingSubdir: String? = nil
    ) async throws -> ProcessOutput {
        let cleanCmd = try TaskValidation.requireText(command, label: "repository command")
        let baseURL = URL(fileURLWithPath: PiTaskPaths.normalizePath(repoPath).path, isDirectory: true)
        let workingURL: URL
        if let workingSubdir, !workingSubdir.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            workingURL = try Self.workspaceURL(root: baseURL, path: workingSubdir)
        } else {
            workingURL = baseURL
        }
        return try await runner.run(
            executableURL: URL(fileURLWithPath: "/bin/zsh"),
            arguments: ["-lc", cleanCmd],
            currentDirectoryURL: workingURL,
            environment: ProcessInfo.processInfo.environment
        )
    }

    // MARK: - Internal Helpers

    static func revisionArgument(_ raw: String, label: String) throws -> String {
        let value = try TaskValidation.requireText(raw, label: label)
        guard !value.hasPrefix("-"), !value.contains("\0") else {
            throw PiTaskError.invalidInput("Invalid \(label).")
        }
        return value
    }

    static func workspaceURL(root: URL, path: String) throws -> URL {
        guard !path.hasPrefix("/"), !path.contains("\0"), !path.split(separator: "/").contains("..") else {
            throw PiTaskError.invalidInput("Expected a repository-relative path.")
        }
        let base = root.standardizedFileURL.resolvingSymlinksInPath()
        let url = base.appendingPathComponent(path).standardizedFileURL.resolvingSymlinksInPath()
        guard url.pathComponents.starts(with: base.pathComponents) else {
            throw PiTaskError.invalidInput("Path resolves outside the repository.")
        }
        return url
    }

    private func nonInteractiveEnv() -> [String: String] {
        var env = ProcessInfo.processInfo.environment
        env["GIT_TERMINAL_PROMPT"] = "0"
        env["GIT_ASKPASS"] = ""
        env["SSH_ASKPASS"] = ""
        return env
    }

    func runGit(_ repoPath: String, _ args: [String]) async throws -> String {
        let data = try await runGitRaw(repoPath, args)
        return (String(data: data, encoding: .utf8) ?? "").trimmingCharacters(in: .newlines)
    }

    func runGitRaw(_ repoPath: String, _ args: [String]) async throws -> Data {
        let output = try await runGitOutput(repoPath, args)
        guard output.exitCode == 0 else {
            let err = output.stderrString.trimmingCharacters(in: .whitespacesAndNewlines)
            throw PiTaskError.ioError("git \(args.first ?? "") failed (\(output.exitCode)): \(err)")
        }
        return output.stdout
    }

    func runGitOutput(_ repoPath: String, _ args: [String]) async throws -> ProcessOutput {
        let normalizedPath = PiTaskPaths.normalizePath(repoPath).path
        return try await runner.run(
            executableURL: URL(fileURLWithPath: gitBinary),
            arguments: ["-C", normalizedPath, "-c", "core.quotepath=false"] + args,
            environment: nonInteractiveEnv()
        )
    }

    private func readCommitSummaries(_ repoPath: String, revision: String, limit: Int) async throws -> [GitCommitSummary] {
        let raw = try await runGit(repoPath, ["log", "--max-count=\(limit)", "--format=%h%x1f%aI%x1f%an%x1f%s", revision])
        return raw
            .split(whereSeparator: \.isNewline)
            .compactMap { line -> GitCommitSummary? in
                let cols = line.split(separator: "\u{1F}", omittingEmptySubsequences: false).map(String.init)
                guard cols.count >= 4, !cols[0].isEmpty else { return nil }
                return GitCommitSummary(hash: cols[0], authoredAt: cols[1], author: cols[2], subject: cols[3])
            }
    }

    private func detectOperation(_ repoPath: String) async -> GitOperationKind? {
        let candidates: [(String, GitOperationKind)] = [
            ("rebase-merge", .rebase),
            ("rebase-apply", .rebase),
            ("MERGE_HEAD", .merge),
            ("CHERRY_PICK_HEAD", .cherryPick),
            ("REVERT_HEAD", .revert),
            ("sequencer", .sequencer),
        ]
        let fm = FileManager.default
        let baseURL = URL(fileURLWithPath: repoPath, isDirectory: true)
        for (marker, kind) in candidates {
            if let loc = try? await runGit(repoPath, ["rev-parse", "--git-path", marker]) {
                let trimmed = loc.trimmingCharacters(in: .whitespacesAndNewlines)
                let resolved = trimmed.hasPrefix("/") ? trimmed : baseURL.appendingPathComponent(trimmed).path
                if fm.fileExists(atPath: resolved) {
                    return kind
                }
            }
        }
        return nil
    }

    private func splitNullTerminatedRecords(_ data: Data) -> [String] {
        var records: [String] = []
        var start = data.startIndex
        for idx in data.indices where data[idx] == 0 {
            if idx > start {
                if let str = String(data: data[start..<idx], encoding: .utf8) {
                    records.append(str)
                }
            }
            start = data.index(after: idx)
        }
        if start < data.endIndex, let str = String(data: data[start..<data.endIndex], encoding: .utf8), !str.isEmpty {
            records.append(str)
        }
        return records
    }

    private func parseBranchHeader(_ records: [String]) -> (branch: String?, oid: String?, upstream: String?, ahead: Int, behind: Int) {
        func headerValue(_ key: String) -> String? {
            let prefix = "# \(key) "
            guard let line = records.first(where: { $0.hasPrefix(prefix) }) else { return nil }
            return String(line.dropFirst(prefix.count))
        }

        let branch = headerValue("branch.head")
        let oid = headerValue("branch.oid")
        let upstream = headerValue("branch.upstream")
        var ahead = 0
        var behind = 0
        if let ab = headerValue("branch.ab") {
            let parts = ab.split(separator: " ")
            if parts.count == 2, parts[0].hasPrefix("+"), parts[1].hasPrefix("-") {
                ahead = Int(parts[0].dropFirst()) ?? 0
                behind = Int(parts[1].dropFirst()) ?? 0
            }
        }
        return (branch, oid, upstream, ahead, behind)
    }

    private func parsePorcelainChanges(_ records: [String]) -> [GitFileChange] {
        var changes: [GitFileChange] = []
        var idx = 0
        while idx < records.count {
            let record = records[idx]
            if record.hasPrefix("# ") {
                idx += 1
                continue
            }
            if record.hasPrefix("? ") {
                let path = String(record.dropFirst(2))
                changes.append(GitFileChange(code: "??", path: path, staged: false, unstaged: true, untracked: true))
                idx += 1
                continue
            }
            if record.hasPrefix("1 ") {
                let parts = record.split(separator: " ", maxSplits: 8, omittingEmptySubsequences: false).map(String.init)
                if parts.count >= 9 {
                    let xy = parts[1]
                    let staged = xy.first != "."
                    let unstaged = xy.dropFirst().first != "."
                    changes.append(GitFileChange(code: xy, path: parts[8], staged: staged, unstaged: unstaged, untracked: false))
                }
                idx += 1
                continue
            }
            if record.hasPrefix("2 ") {
                let parts = record.split(separator: " ", maxSplits: 9, omittingEmptySubsequences: false).map(String.init)
                let origPath = (idx + 1 < records.count) ? records[idx + 1] : nil
                if parts.count >= 10 {
                    let xy = parts[1]
                    let staged = xy.first != "."
                    let unstaged = xy.dropFirst().first != "."
                    changes.append(GitFileChange(code: xy, path: parts[9], originalPath: origPath, staged: staged, unstaged: unstaged, untracked: false))
                }
                idx += 2
                continue
            }
            if record.hasPrefix("u ") {
                let parts = record.split(separator: " ", maxSplits: 10, omittingEmptySubsequences: false).map(String.init)
                if parts.count >= 11 {
                    let xy = parts[1]
                    changes.append(GitFileChange(code: xy, path: parts[10], staged: true, unstaged: true, untracked: false))
                }
                idx += 1
                continue
            }
            idx += 1
        }
        return changes
    }
}
