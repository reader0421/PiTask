import Foundation
import Testing
@testable import PiTaskCore

@Suite("PiTask Stage M3 GitDomain Tests")
struct PiTaskM3GitTests {
    @Test("GitService scans status, reads diffs, stages, commits, and searches")
    func gitServiceFullWorkflow() async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("pitask-git-tests-\(UUID().uuidString.prefix(8).lowercased())", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let git = GitService()

        // 1. Non-git directory returns isGitRepo == false cleanly
        let nonGit = try await git.status(repoPath: root.path)
        #expect(nonGit.isGitRepo == false)

        // 2. Initialize real git repo & create initial commit
        try runShell("git init && git config user.email test@pitask.dev && git config user.name PiTask", cwd: root)
        let helloURL = root.appendingPathComponent("hello.swift")
        try "let a = 1\nlet b = 2\nlet c = 3\n".write(to: helloURL, atomically: true, encoding: .utf8)
        try await git.stage(repoPath: root.path, paths: ["hello.swift"])
        _ = try await git.commit(repoPath: root.path, message: "Initial commit")

        // 3. Modify tracked file + add untracked file
        try "let a = 1\nlet b = 42\nlet c = 3\nlet d = 4\n".write(to: helloURL, atomically: true, encoding: .utf8)
        let extraURL = root.appendingPathComponent("notes.md")
        try "# Notes\nsearch_needle_token\n".write(to: extraURL, atomically: true, encoding: .utf8)

        let status = try await git.status(repoPath: root.path, allUntracked: true)
        #expect(status.isGitRepo == true)
        #expect(status.dirty == true)
        #expect(status.changes.contains { $0.path == "hello.swift" && $0.unstaged })
        #expect(status.changes.contains { $0.path == "notes.md" && $0.untracked })

        // 4. Full-file diff versions & working diff
        let diffText = try await git.workingDiff(repoPath: root.path, staged: false, filePath: "hello.swift")
        #expect(diffText.contains("-let b = 2"))
        #expect(diffText.contains("+let b = 42"))

        // 5. Commit log, file listing & content search
        let commits = try await git.log(repoPath: root.path, limit: 20)
        #expect(commits.count == 1)
        #expect(commits.first?.subject == "Initial commit")

        let files = try await git.listFiles(repoPath: root.path)
        #expect(files.contains("hello.swift"))

        try await git.stage(repoPath: root.path, paths: ["notes.md"])
        let matches = try await git.searchContent(repoPath: root.path, query: "search_needle_token")
        #expect(matches.contains { $0.path == "notes.md" && $0.lineNumber == 2 })
    }

    @Test func repositoryPreviewAndLiteralPathSelection() async throws {
        let parent = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: parent) }
        let root = parent.appendingPathComponent("repo")
        let fm = FileManager.default
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        try runShell("git init && git config user.email test@pitask.dev && git config user.name PiTask", cwd: root)
        let git = GitService()
        let named = "a[1].txt"
        try Data("original".utf8).write(to: root.appendingPathComponent(named))
        try Data("another".utf8).write(to: root.appendingPathComponent("a1.txt"))
        try await git.stage(repoPath: root.path, paths: [named])
        #expect(try await git.listFiles(repoPath: root.path) == [named])
        let staged = try await git.workingFilePair(repoPath: root.path, path: named, staged: true)
        #expect(staged.modified == "original")
        try Data(repeating: 65, count: 1_500_001).write(to: root.appendingPathComponent("large"))
        try await git.stage(repoPath: root.path, paths: ["large"])
        _ = try await git.commit(repoPath: root.path, message: "Test")
        for revision in [nil, "HEAD"] as [String?] {
            let result = try await git.readRepositoryFile(repoPath: root.path, path: "large", revision: revision)
            #expect(result.notice != nil && result.content.isEmpty)
        }
        try fm.createSymbolicLink(at: root.appendingPathComponent("link"), withDestinationURL: parent)
        await #expect(throws: PiTaskError.self) { try await git.listDirectory(repoPath: root.path, directory: "link") }
        await #expect(throws: PiTaskError.self) { try await git.readRepositoryFile(repoPath: root.path, path: "../file") }
        await #expect(throws: PiTaskError.self) { try await git.checkout(repoPath: root.path, branch: "--help") }
    }

    @Test("GitService decodes UTF-8 Chinese filenames across commit details, diff pairs, and search")
    func chineseFilenamesRenderWithoutOctalEscapes() async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("pitask-git-utf8-\(UUID().uuidString.prefix(8).lowercased())", isDirectory: true)
        let docsDir = root.appendingPathComponent("docs", isDirectory: true)
        try FileManager.default.createDirectory(at: docsDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        try runShell("git init && git config user.email test@pitask.dev && git config user.name PiTask && git config core.quotepath true", cwd: root)
        let relPath = "docs/批量上传工具说明.md"
        let fileURL = root.appendingPathComponent(relPath)
        try "# 第一版\n中文内容检索标记\n".write(to: fileURL, atomically: true, encoding: .utf8)

        let git = GitService()
        try await git.stage(repoPath: root.path, paths: [relPath])
        let hash = try await git.commit(repoPath: root.path, message: "docs: 添加中文文档")

        let detail = try await git.commitDetail(repoPath: root.path, hash: hash)
        #expect(detail.changedFiles.map(\.path) == [relPath])

        let pair = try await git.commitFilePair(repoPath: root.path, hash: hash, path: relPath)
        #expect(pair.modified.contains("# 第一版"))

        let matches = try await git.searchContent(repoPath: root.path, query: "中文内容检索标记")
        #expect(matches.first?.path == relPath)

        // Verify defensive unquoter decodes octal-escaped C-quoted git output as well
        #expect(GitService.unquoteGitPath(#""docs/\346\211\271\351\207\217\344\270\212\344\274\240.md""#) == "docs/批量上传.md")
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
