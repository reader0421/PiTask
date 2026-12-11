import Foundation
import Testing
@testable import PiTaskCore

@Suite("PiTask Stage M3 GitDomain Tests")
struct PiTaskM3GitTests {
    @Test("GitService scans status, reads full-file context diffs, stages, commits, and searches")
    func gitServiceFullWorkflow() async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("pitask-git-tests-\(UUID().uuidString.prefix(8).lowercased())", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let git = GitService()

        // 1. Non-git directory returns isGitRepo == false cleanly
        let nonGit = await git.scanStatus(repoPath: root.path)
        #expect(nonGit.isGitRepo == false)

        // 2. Initialize real git repo & create initial commit
        try runShell("git init && git config user.email test@pitask.dev && git config user.name PiTask", cwd: root)
        let helloURL = root.appendingPathComponent("hello.swift")
        try "let a = 1\nlet b = 2\nlet c = 3\n".write(to: helloURL, atomically: true, encoding: .utf8)
        try await git.stage(repoPath: root.path, paths: ["hello.swift"])
        try await git.commit(repoPath: root.path, message: "Initial commit")

        // 3. Modify tracked file + add untracked file
        try "let a = 1\nlet b = 42\nlet c = 3\nlet d = 4\n".write(to: helloURL, atomically: true, encoding: .utf8)
        let extraURL = root.appendingPathComponent("notes.md")
        try "# Notes\nsearch_needle_token\n".write(to: extraURL, atomically: true, encoding: .utf8)

        let status = await git.scanStatus(repoPath: root.path)
        #expect(status.isGitRepo == true)
        #expect(status.dirtyCount == 2)
        #expect(status.changedFiles.contains { $0.path == "hello.swift" && !$0.staged })
        #expect(status.changedFiles.contains { $0.path == "notes.md" && $0.untracked })

        // 4. Full-file context diff preserves entire original & modified contents
        let diff = await git.readFullFileDiff(repoPath: root.path, filePath: "hello.swift", staged: false)
        #expect(diff.originalContent == "let a = 1\nlet b = 2\nlet c = 3\n")
        #expect(diff.modifiedContent == "let a = 1\nlet b = 42\nlet c = 3\nlet d = 4\n")

        // 5. Commit log & file tree & search
        let commits = await git.recentCommits(repoPath: root.path)
        #expect(commits.count == 1)
        #expect(commits.first?.subject == "Initial commit")

        let tree = await git.listFileTree(repoPath: root.path)
        #expect(tree.map(\.name).contains("hello.swift"))

        let matches = await git.search(repoPath: root.path, query: "search_needle_token")
        #expect(matches.contains { $0.path == "notes.md" && $0.line == 2 })
    }

    private func runShell(_ cmd: String, cwd: URL) throws {
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/bin/sh")
        proc.arguments = ["-c", cmd]
        proc.currentDirectoryURL = cwd
        try proc.run()
        proc.waitUntilExit()
        guard proc.terminationStatus == 0 else {
            throw PiTaskError.processError("Shell command failed: \(cmd)")
        }
    }
}
