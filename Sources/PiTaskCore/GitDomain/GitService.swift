import Foundation

/// Non-blocking multi-repo Git inspection, full-file context diffing, file tree browsing,
/// code search (`rg`/`git grep`), basic Git mutations, and external Opener execution.
public final class GitService: Sendable {
    public init() {}

    // MARK: - Status Scanning

    public func scanStatus(repoPath: String) async -> RepoGitStatus {
        let fm = FileManager.default
        let gitMarker = URL(fileURLWithPath: repoPath, isDirectory: true).appendingPathComponent(".git").path
        guard fm.fileExists(atPath: gitMarker) else {
            return RepoGitStatus(repoPath: repoPath, isGitRepo: false)
        }

        let res = await runGit(["status", "--porcelain=v2", "--branch"], cwd: repoPath)
        guard res.exitCode == 0 else {
            return RepoGitStatus(repoPath: repoPath, isGitRepo: false)
        }

        var branch = "HEAD"
        var ahead = 0
        var behind = 0
        var files: [GitChangedFile] = []

        for line in res.stdout.components(separatedBy: .newlines) where !line.isEmpty {
            if line.hasPrefix("# branch.head ") {
                branch = String(line.dropFirst("# branch.head ".count))
            } else if line.hasPrefix("# branch.ab ") {
                let parts = line.dropFirst("# branch.ab ".count).split(separator: " ")
                for part in parts {
                    if part.hasPrefix("+"), let n = Int(part.dropFirst()) { ahead = n }
                    if part.hasPrefix("-"), let n = Int(part.dropFirst()) { behind = n }
                }
            } else if line.hasPrefix("1 ") || line.hasPrefix("2 ") {
                // Ordinary or renamed entry: `1 XY sub mH mI mW hH hI path`
                let parts = line.split(separator: " ", maxSplits: 8, omittingEmptySubsequences: false)
                if parts.count >= 9 {
                    let xy = String(parts[1])
                    let rawPath = String(parts[8])
                    let path = line.hasPrefix("2 ")
                        ? (rawPath.split(separator: "\t").first.map(String.init) ?? rawPath)
                        : rawPath
                    let xChar = xy.first ?? "."
                    let yChar = xy.dropFirst().first ?? "."
                    if xChar != "." {
                        files.append(GitChangedFile(path: path, statusCode: String(xChar), staged: true))
                    }
                    if yChar != "." {
                        files.append(GitChangedFile(path: path, statusCode: String(yChar), staged: false))
                    }
                }
            } else if line.hasPrefix("? ") {
                let path = String(line.dropFirst(2))
                files.append(GitChangedFile(path: path, statusCode: "?", staged: false, untracked: true))
            }
        }

        return RepoGitStatus(
            repoPath: repoPath,
            isGitRepo: true,
            branch: branch,
            ahead: ahead,
            behind: behind,
            changedFiles: files.sorted { ($0.staged ? 0 : 1, $0.path) < ($1.staged ? 0 : 1, $1.path) }
        )
    }

    // MARK: - Full-Context File & Diff Reading

    /// Reads the complete original and complete modified file content for Monaco Diff Editor
    /// (preserving full file context rather than truncated 3-line hunks).
    public func readFullFileDiff(repoPath: String, filePath: String, staged: Bool) async -> FullFileDiffPayload {
        let original: String
        let modified: String

        if staged {
            let headRes = await runGit(["show", "HEAD:\(filePath)"], cwd: repoPath)
            original = headRes.exitCode == 0 ? headRes.stdout : ""
            let idxRes = await runGit(["show", ":\(filePath)"], cwd: repoPath)
            modified = idxRes.exitCode == 0 ? idxRes.stdout : ""
        } else {
            let idxRes = await runGit(["show", ":\(filePath)"], cwd: repoPath)
            if idxRes.exitCode == 0 {
                original = idxRes.stdout
            } else {
                let headRes = await runGit(["show", "HEAD:\(filePath)"], cwd: repoPath)
                original = headRes.exitCode == 0 ? headRes.stdout : ""
            }
            let fileURL = URL(fileURLWithPath: repoPath, isDirectory: true).appendingPathComponent(filePath)
            if let data = try? Data(contentsOf: fileURL) {
                if Self.looksBinary(data) {
                    return FullFileDiffPayload(path: filePath, originalContent: "", modifiedContent: "", isBinary: true)
                }
                modified = String(data: data, encoding: .utf8) ?? ""
            } else {
                modified = ""
            }
        }

        return FullFileDiffPayload(path: filePath, originalContent: original, modifiedContent: modified, isBinary: false)
    }

    public func readFileContent(repoPath: String, relativePath: String) async throws -> String {
        let fileURL = URL(fileURLWithPath: repoPath, isDirectory: true).appendingPathComponent(relativePath)
        let data = try Data(contentsOf: fileURL)
        if Self.looksBinary(data) {
            return "[Binary file: \(data.count) bytes]"
        }
        return String(data: data, encoding: .utf8) ?? String(decoding: data, as: UTF8.self)
    }

    // MARK: - File Tree & Search

    public func listFileTree(repoPath: String, maxDepth: Int = 5) async -> [RepoFileNode] {
        await Task.detached(priority: .utility) {
            Self.buildTree(
                at: URL(fileURLWithPath: repoPath, isDirectory: true),
                relativePrefix: "",
                depth: 0,
                maxDepth: maxDepth
            )
        }.value
    }

    public func search(repoPath: String, query: String, maxResults: Int = 100) async -> [CodeSearchMatch] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return [] }

        if let rgPath = ShellEnvironmentResolver.shared.resolveExecutable("rg") {
            let res = await runProcess(
                executable: rgPath,
                args: ["--vimgrep", "--max-count", "5", "--smart-case", trimmed, "."],
                cwd: repoPath
            )
            if res.exitCode == 0 || !res.stdout.isEmpty {
                return parseVimgrep(res.stdout, maxResults: maxResults)
            }
        }

        let gitRes = await runGit(["grep", "-n", "-I", "--column", trimmed], cwd: repoPath)
        guard gitRes.exitCode == 0 else { return [] }
        return parseVimgrep(gitRes.stdout, maxResults: maxResults)
    }

    // MARK: - Commit Log & Commit Diff

    public func recentCommits(repoPath: String, limit: Int = 30) async -> [GitCommitSummary] {
        let res = await runGit(
            ["log", "-n", "\(limit)", "--pretty=format:%H%x1f%h%x1f%an%x1f%ad%x1f%s", "--date=short"],
            cwd: repoPath
        )
        guard res.exitCode == 0 else { return [] }
        return res.stdout.components(separatedBy: .newlines).compactMap { line in
            let parts = line.split(separator: "\u{1F}", omittingEmptySubsequences: false).map(String.init)
            guard parts.count >= 5 else { return nil }
            return GitCommitSummary(hash: parts[0], shortHash: parts[1], author: parts[2], date: parts[3], subject: parts[4])
        }
    }

    public func commitChangedFiles(repoPath: String, hash: String) async -> [String] {
        let res = await runGit(["diff-tree", "--no-commit-id", "--name-only", "-r", hash], cwd: repoPath)
        guard res.exitCode == 0 else { return [] }
        return res.stdout.components(separatedBy: .newlines).filter { !$0.isEmpty }
    }

    public func commitFileDiff(repoPath: String, hash: String, filePath: String) async -> FullFileDiffPayload {
        let beforeRes = await runGit(["show", "\(hash)^:\(filePath)"], cwd: repoPath)
        let afterRes = await runGit(["show", "\(hash):\(filePath)"], cwd: repoPath)
        return FullFileDiffPayload(
            path: filePath,
            originalContent: beforeRes.exitCode == 0 ? beforeRes.stdout : "",
            modifiedContent: afterRes.exitCode == 0 ? afterRes.stdout : "",
            isBinary: false
        )
    }

    // MARK: - Basic Git Operations

    public func stage(repoPath: String, paths: [String]) async throws {
        guard !paths.isEmpty else { return }
        let res = await runGit(["add", "--"] + paths, cwd: repoPath)
        guard res.exitCode == 0 else {
            throw PiTaskError.processError(res.stderr.isEmpty ? "git add failed" : res.stderr)
        }
    }

    public func unstage(repoPath: String, paths: [String]) async throws {
        guard !paths.isEmpty else { return }
        let res = await runGit(["restore", "--staged", "--"] + paths, cwd: repoPath)
        guard res.exitCode == 0 else {
            throw PiTaskError.processError(res.stderr.isEmpty ? "git restore --staged failed" : res.stderr)
        }
    }

    public func commit(repoPath: String, message: String) async throws {
        let trimmed = message.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            throw PiTaskError.invalidInput("Commit message cannot be empty.")
        }
        let res = await runGit(["commit", "-m", trimmed], cwd: repoPath)
        guard res.exitCode == 0 else {
            throw PiTaskError.processError(res.stderr.isEmpty ? res.stdout : res.stderr)
        }
    }

    public func listBranches(repoPath: String) async -> [String] {
        let res = await runGit(["branch", "--format=%(refname:short)"], cwd: repoPath)
        guard res.exitCode == 0 else { return [] }
        return res.stdout.components(separatedBy: .newlines).filter { !$0.isEmpty }
    }

    public func checkoutBranch(repoPath: String, branch: String) async throws {
        let res = await runGit(["checkout", branch], cwd: repoPath)
        guard res.exitCode == 0 else {
            throw PiTaskError.processError(res.stderr.isEmpty ? "git checkout failed" : res.stderr)
        }
    }

    // MARK: - External Opener

    public func openWithOpener(_ opener: OpenerDefinition, path: String) throws {
        guard let bin = ShellEnvironmentResolver.shared.resolveExecutable(opener.command) else {
            throw PiTaskError.notFound("Opener command '\(opener.command)' not found in PATH.")
        }
        let args = opener.args.map { $0.replacingOccurrences(of: "{{path}}", with: path) }
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: bin)
        proc.arguments = args
        proc.environment = ShellEnvironmentResolver.shared.childEnvironment()
        try proc.run()
    }

    // MARK: - Private Helpers

    private static let ignoredDirNames: Set<String> = [
        ".git", ".build", ".swiftpm", "node_modules", ".DS_Store", "DerivedData", "Pods", ".venv", "__pycache__",
    ]

    private static func buildTree(at url: URL, relativePrefix: String, depth: Int, maxDepth: Int) -> [RepoFileNode] {
        guard depth <= maxDepth else { return [] }
        let fm = FileManager.default
        guard let urls = try? fm.contentsOfDirectory(
            at: url,
            includingPropertiesForKeys: [.isDirectoryKey],
            options: [.skipsHiddenFiles]
        ) else { return [] }

        var nodes: [RepoFileNode] = []
        for childURL in urls {
            let name = childURL.lastPathComponent
            if ignoredDirNames.contains(name) { continue }
            let isDir = (try? childURL.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) ?? false
            let rel = relativePrefix.isEmpty ? name : "\(relativePrefix)/\(name)"
            let children = isDir ? buildTree(at: childURL, relativePrefix: rel, depth: depth + 1, maxDepth: maxDepth) : nil
            nodes.append(RepoFileNode(name: name, relativePath: rel, isDirectory: isDir, children: children))
        }
        return nodes.sorted { lhs, rhs in
            if lhs.isDirectory != rhs.isDirectory { return lhs.isDirectory }
            return lhs.name.localizedCaseInsensitiveCompare(rhs.name) == .orderedAscending
        }
    }

    private func parseVimgrep(_ output: String, maxResults: Int) -> [CodeSearchMatch] {
        var matches: [CodeSearchMatch] = []
        for line in output.components(separatedBy: .newlines) where !line.isEmpty {
            let parts = line.split(separator: ":", maxSplits: 3, omittingEmptySubsequences: false)
            guard parts.count >= 4,
                  let lineNum = Int(parts[1]),
                  let colNum = Int(parts[2])
            else { continue }
            var path = String(parts[0])
            if path.hasPrefix("./") { path = String(path.dropFirst(2)) }
            matches.append(CodeSearchMatch(
                path: path,
                line: lineNum,
                column: colNum,
                snippet: String(parts[3]).trimmingCharacters(in: .whitespaces)
            ))
            if matches.count >= maxResults { break }
        }
        return matches
    }

    private static func looksBinary(_ data: Data) -> Bool {
        let probeCount = min(data.count, 4096)
        guard probeCount > 0 else { return false }
        return data.prefix(probeCount).contains(0x00)
    }

    private struct ProcessOutput: Sendable {
        let exitCode: Int32
        let stdout: String
        let stderr: String
    }

    private func runGit(_ args: [String], cwd: String) async -> ProcessOutput {
        guard let gitBin = ShellEnvironmentResolver.shared.resolveExecutable("git") else {
            return ProcessOutput(exitCode: 127, stdout: "", stderr: "git not found")
        }
        return await runProcess(executable: gitBin, args: args, cwd: cwd)
    }

    private func runProcess(executable: String, args: [String], cwd: String) async -> ProcessOutput {
        await Task.detached(priority: .utility) {
            let proc = Process()
            proc.executableURL = URL(fileURLWithPath: executable)
            proc.arguments = args
            proc.currentDirectoryURL = URL(fileURLWithPath: cwd, isDirectory: true)
            proc.environment = ShellEnvironmentResolver.shared.childEnvironment()

            let outPipe = Pipe()
            let errPipe = Pipe()
            proc.standardOutput = outPipe
            proc.standardError = errPipe
            proc.standardInput = FileHandle.nullDevice

            do {
                try proc.run()
            } catch {
                return ProcessOutput(exitCode: -1, stdout: "", stderr: error.localizedDescription)
            }

            let outData = outPipe.fileHandleForReading.readDataToEndOfFile()
            let errData = errPipe.fileHandleForReading.readDataToEndOfFile()
            proc.waitUntilExit()

            return ProcessOutput(
                exitCode: proc.terminationStatus,
                stdout: String(data: outData, encoding: .utf8) ?? "",
                stderr: String(data: errData, encoding: .utf8) ?? ""
            )
        }.value
    }
}
