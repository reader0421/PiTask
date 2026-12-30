import Foundation
import Testing
@testable import PiTaskCore

@Suite("Command Whitelist Approval Policy Tests")
struct CommandWhitelistApprovalPolicyTests {
    private func makeTempTaskDir() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("pitask-whitelist-tests-\(UUID().uuidString.prefix(8))", isDirectory: true)
        try FileManager.default.createDirectory(at: dir.appendingPathComponent("artifacts"), withIntermediateDirectories: true)
        return dir
    }

    @Test("Matches unwrapped shell commands, paths, inline env, cd prefix, and safe pipe filters")
    func matchesSafeWhitelistedCommands() throws {
        let taskDir = try makeTempTaskDir()
        defer { try? FileManager.default.removeItem(at: taskDir) }

        let prefixes = ["mycli", "git status", "swift test"]

        // Simple command & /bin/zsh -lc wrapper
        #expect(CommandWhitelistApprovalPolicy.canAutoApproveCommand(
            commandValue: .string("/bin/zsh -lc 'mycli release list --json'"),
            cwdPath: taskDir.path,
            taskWorkingDirectory: taskDir,
            allowedPrefixes: prefixes
        ))

        // Array argv form with /bin/zsh -lc
        #expect(CommandWhitelistApprovalPolicy.canAutoApproveCommand(
            commandValue: .array([.string("/bin/zsh"), .string("-lc"), .string("TZ=UTC /usr/local/bin/mycli sandbox mysql --ephemeral")]),
            cwdPath: taskDir.path,
            taskWorkingDirectory: taskDir,
            allowedPrefixes: prefixes
        ))

        // Leading cd + safe pipe filter + redirection into task dir & 2>&1
        #expect(CommandWhitelistApprovalPolicy.canAutoApproveCommand(
            commandValue: .string("/bin/zsh -lc 'cd /tmp && mycli log query --limit 20 2>&1 | jq . | head -n 5 > \(taskDir.path)/artifacts/out.txt'"),
            cwdPath: taskDir.path,
            taskWorkingDirectory: taskDir,
            allowedPrefixes: prefixes
        ))

        // Multi-token exact prefix match
        #expect(CommandWhitelistApprovalPolicy.canAutoApproveCommand(
            commandValue: .string("git status --short"),
            cwdPath: taskDir.path,
            taskWorkingDirectory: taskDir,
            allowedPrefixes: prefixes
        ))
    }

    @Test("Blocks prefix confusion, chained injections, substitutions, and outside redirections")
    func blocksUnsafeCommands() throws {
        let taskDir = try makeTempTaskDir()
        defer { try? FileManager.default.removeItem(at: taskDir) }

        let prefixes = ["mycli", "git status"]

        // Prefix token boundary: myclix != mycli
        #expect(!CommandWhitelistApprovalPolicy.canAutoApproveCommand(
            commandValue: .string("myclix status"),
            cwdPath: taskDir.path,
            taskWorkingDirectory: taskDir,
            allowedPrefixes: prefixes
        ))

        // Multi-token mismatch: git push != git status
        #expect(!CommandWhitelistApprovalPolicy.canAutoApproveCommand(
            commandValue: .string("git push origin main"),
            cwdPath: taskDir.path,
            taskWorkingDirectory: taskDir,
            allowedPrefixes: prefixes
        ))

        // Chained non-whitelisted command
        #expect(!CommandWhitelistApprovalPolicy.canAutoApproveCommand(
            commandValue: .string("/bin/zsh -lc 'mycli status && rm -rf /tmp/foo'"),
            cwdPath: taskDir.path,
            taskWorkingDirectory: taskDir,
            allowedPrefixes: prefixes
        ))

        // Pipe to non-safe executable
        #expect(!CommandWhitelistApprovalPolicy.canAutoApproveCommand(
            commandValue: .string("mycli export | sh"),
            cwdPath: taskDir.path,
            taskWorkingDirectory: taskDir,
            allowedPrefixes: prefixes
        ))

        // Command substitution $(...)
        #expect(!CommandWhitelistApprovalPolicy.canAutoApproveCommand(
            commandValue: .string("mycli log $(whoami)"),
            cwdPath: taskDir.path,
            taskWorkingDirectory: taskDir,
            allowedPrefixes: prefixes
        ))

        // Backtick substitution
        #expect(!CommandWhitelistApprovalPolicy.canAutoApproveCommand(
            commandValue: .string("mycli log `id`"),
            cwdPath: taskDir.path,
            taskWorkingDirectory: taskDir,
            allowedPrefixes: prefixes
        ))

        // Output redirection outside task directory
        #expect(!CommandWhitelistApprovalPolicy.canAutoApproveCommand(
            commandValue: .string("mycli status > /tmp/escape.txt"),
            cwdPath: taskDir.path,
            taskWorkingDirectory: taskDir,
            allowedPrefixes: prefixes
        ))

        // Bare cd without any whitelisted command
        #expect(!CommandWhitelistApprovalPolicy.canAutoApproveCommand(
            commandValue: .string("cd /tmp"),
            cwdPath: taskDir.path,
            taskWorkingDirectory: taskDir,
            allowedPrefixes: prefixes
        ))
    }

    @Test("Suggests clean reusable prefixes without shell wrappers or one-off args")
    func suggestsCleanPrefixes() {
        #expect(CommandWhitelistApprovalPolicy.suggestPrefix(
            from: .string("/bin/zsh -lc 'cd /Users/demo && /usr/local/bin/mycli release preflight rel-1234 --json'")
        ) == "mycli release")

        #expect(CommandWhitelistApprovalPolicy.suggestPrefix(
            from: .array([.string("/bin/zsh"), .string("-lc"), .string("NO_COLOR=1 git status --short")])
        ) == "git status")

        #expect(CommandWhitelistApprovalPolicy.suggestPrefix(
            from: .string("swift --version")
        ) == "swift")

        // Bare shell or script interpreter without clean subcommand should not be suggested
        #expect(CommandWhitelistApprovalPolicy.suggestPrefix(
            from: .string("python3 /tmp/oneoff.py --arg 1")
        ) == nil)

        #expect(CommandWhitelistApprovalPolicy.suggestPrefix(
            from: .string("mycli status && $(evil)")
        ) == nil)
    }

    @Test("PiTaskConfig persists and deduplicates appended whitelist prefixes")
    func configPersistsAppendedPrefixes() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("pitask-cfg-wl-\(UUID().uuidString.prefix(8))", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)

        let paths = PiTaskPaths(dataDir: root, appSupportDir: root, cacheDir: root)
        let cfg1 = try PiTaskConfig.appendAutoApproveCommandPrefix("  mycli   release ", in: paths)
        #expect(cfg1.autoApproveCommandPrefixes == ["mycli release"])

        let cfg2 = try PiTaskConfig.appendAutoApproveCommandPrefix("mycli release", in: paths)
        #expect(cfg2.autoApproveCommandPrefixes == ["mycli release"])

        let cfg3 = try PiTaskConfig.appendAutoApproveCommandPrefix("git status", in: paths)
        #expect(cfg3.autoApproveCommandPrefixes == ["mycli release", "git status"])

        let reloaded = try PiTaskConfig.load(from: paths)
        #expect(reloaded.autoApproveCommandPrefixes == ["mycli release", "git status"])
    }
}
