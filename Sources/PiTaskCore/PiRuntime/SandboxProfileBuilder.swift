import Darwin
import Foundation

public enum SandboxMode: String, Codable, Sendable, CaseIterable {
    case interactive
    case restricted
    case disabled
}

public struct SandboxRuleEntry: Codable, Sendable, Equatable {
    public var id: String
    public var tools: [String]
    public var pattern: String?
    public var check: String?
    public var whenAutoStart: Bool?
    public var interactive: String   // allow | confirm | block | block_once
    public var restricted: String    // allow | confirm | block | block_once
    public var reason: String?

    enum CodingKeys: String, CodingKey {
        case id
        case tools
        case pattern
        case check
        case whenAutoStart = "when_auto_start"
        case interactive
        case restricted
        case reason
    }

    public init(
        id: String,
        tools: [String],
        pattern: String? = nil,
        check: String? = nil,
        whenAutoStart: Bool? = nil,
        interactive: String,
        restricted: String,
        reason: String? = nil
    ) {
        self.id = id
        self.tools = tools
        self.pattern = pattern
        self.check = check
        self.whenAutoStart = whenAutoStart
        self.interactive = interactive
        self.restricted = restricted
        self.reason = reason
    }
}

public struct SandboxCheckResult: Codable, Sendable, Equatable {
    public var mode: String
    public var check: String
    public var expectedAllow: Bool
    public var actualAllow: Bool
    public var passed: Bool
    public var detail: String

    enum CodingKeys: String, CodingKey {
        case mode
        case check
        case expectedAllow = "expected_allow"
        case actualAllow = "actual_allow"
        case passed
        case detail
    }
}

/// Generates deterministic macOS Seatbelt (SBPL) profiles for PiTask's Layer-1 OS sandbox
/// and manages the Layer-2 externalized rule table (`<AppSupport>/sandbox-rules.json`).
public enum SandboxProfileBuilder {
    public static let sandboxExecPath = "/usr/bin/sandbox-exec"

    public static var isAvailable: Bool {
        FileManager.default.isExecutableFile(atPath: sandboxExecPath)
    }

    /// True when the current process is already running inside a PiTask Seatbelt sandbox
    /// (macOS does not permit nested `sandbox_apply`).
    public static var isNestedInSandbox: Bool {
        let mode = (ProcessInfo.processInfo.environment["PITASK_SANDBOX_MODE"] ?? "").lowercased()
        return mode == "interactive" || mode == "restricted"
    }

    /// Resolves symlinks using POSIX `realpath` (Foundation's `resolvingSymlinksInPath()` intentionally
    /// leaves `/var` and `/tmp` unresolved, whereas macOS Seatbelt kernel rules match `/private/var` and `/private/tmp`).
    public static func canonicalPath(_ raw: String) -> String {
        let expanded = (raw as NSString).expandingTildeInPath
        if let resolved = resolveRealpath(expanded) {
            return resolved
        }
        // Walk up to nearest existing ancestor so non-existent leaf paths still resolve `/var` -> `/private/var`
        var url = URL(fileURLWithPath: expanded).standardized
        var trailing: [String] = []
        while url.path != "/" {
            if let resolved = resolveRealpath(url.path) {
                var base = URL(fileURLWithPath: resolved)
                for comp in trailing.reversed() {
                    base.appendPathComponent(comp)
                }
                return base.path
            }
            trailing.append(url.lastPathComponent)
            url.deleteLastPathComponent()
        }
        return URL(fileURLWithPath: expanded).standardized.path
    }

    private static func resolveRealpath(_ path: String) -> String? {
        guard let cStr = realpath(path, nil) else { return nil }
        defer { free(cStr) }
        return String(cString: cStr)
    }

    public static func defaultExtraWritablePaths(homeDir: String = NSHomeDirectory()) -> [String] {
        let rels = [
            "Library/Caches",
            "Library/Developer/Xcode/DerivedData",
            "Library/Logs",
            ".npm",
            ".pnpm-store",
            ".yarn",
            ".bun",
            ".cargo",
            ".rustup",
            ".gradle",
            ".m2",
            ".cache",
            ".local",
            "Applications",
            "go/pkg",
        ]
        return rels.map { canonicalPath((homeDir as NSString).appendingPathComponent($0)) }
    }

    public static func buildProfile(
        mode: SandboxMode,
        taskDir: String,
        paths: PiTaskPaths,
        boundRepoPaths: [String],
        extraWritablePaths: [String] = [],
        protectSsh: Bool = true,
        extraReadableFile: String? = nil,
        homeDir: String = NSHomeDirectory()
    ) -> String {
        let home = canonicalPath(homeDir)
        let piHome = canonicalPath((homeDir as NSString).appendingPathComponent(".pi"))
        let taskDirCanon = canonicalPath(taskDir)
        let dataDirCanon = canonicalPath(paths.dataDir.path)
        let appSupportCanon = canonicalPath(paths.appSupportDir.path)
        let secretsDirCanon = canonicalPath(paths.ephemeralConfigsDir.path)

        var writableSubpaths: [String] = [
            taskDirCanon,
            piHome,
            dataDirCanon,
            appSupportCanon,
            "/private/tmp",
            "/private/var/folders",
        ]

        let canonicalRepos = boundRepoPaths
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
            .map { canonicalPath($0) }

        if mode == .interactive {
            writableSubpaths.append(contentsOf: canonicalRepos)
            writableSubpaths.append(contentsOf: defaultExtraWritablePaths(homeDir: homeDir))
            writableSubpaths.append(contentsOf: extraWritablePaths
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty }
                .map { canonicalPath($0) })
        }

        // Deduplicate while preserving order
        var seen = Set<String>()
        writableSubpaths = writableSubpaths.filter { seen.insert($0).inserted }

        var lines: [String] = [
            "(version 1)",
            "(allow default)",
            "",
            ";; ---- Write: deny by default, then allow explicit whitelist ----",
            "(deny file-write*)",
            "(allow file-write*",
        ]
        for p in writableSubpaths {
            lines.append("  (subpath \"\(escapeSBPL(p))\")")
        }
        lines.append("  (literal \"/dev/null\")")
        lines.append("  (literal \"/dev/tty\")")
        lines.append("  (literal \"/dev/stdout\")")
        lines.append("  (literal \"/dev/stderr\")")
        lines.append("  (literal \"/dev/dtracehelper\"))")

        // In restricted mode, explicitly deny writing to bound repositories even if located under /private/tmp or /var/folders
        if mode == .restricted, !canonicalRepos.isEmpty {
            lines.append("")
            lines.append(";; ---- Restricted mode: bound repositories are strictly read-only ----")
            lines.append("(deny file-write*")
            for repo in canonicalRepos {
                lines.append("  (subpath \"\(escapeSBPL(repo))\")")
            }
            lines.append(")")
        }

        lines.append("")
        lines.append(";; ---- Read & Write deny: secrets and sensitive user credentials ----")
        lines.append("(deny file-read* file-write*")
        lines.append("  (subpath \"\(escapeSBPL(secretsDirCanon))\")")
        if protectSsh {
            lines.append("  (subpath \"\(escapeSBPL((home as NSString).appendingPathComponent(".ssh")))\")")
        }
        lines.append("  (subpath \"\(escapeSBPL((home as NSString).appendingPathComponent(".aws")))\")")
        lines.append("  (subpath \"\(escapeSBPL((home as NSString).appendingPathComponent(".kube")))\")")
        lines.append("  (subpath \"\(escapeSBPL((home as NSString).appendingPathComponent(".config/gcloud")))\")")
        lines.append("  (subpath \"\(escapeSBPL((home as NSString).appendingPathComponent("Library/Keychains")))\")")
        lines.append("  (literal \"\(escapeSBPL((home as NSString).appendingPathComponent(".netrc")))\"))")

        if let extraReadableFile, !extraReadableFile.isEmpty {
            let fileCanon = canonicalPath(extraReadableFile)
            lines.append("")
            lines.append(";; ---- Single-shot ephemeral secret file read allowance (App-delegated exec) ----")
            lines.append("(allow file-read* (literal \"\(escapeSBPL(fileCanon))\"))")
        }

        lines.append("")
        return lines.joined(separator: "\n")
    }

    @discardableResult
    public static func writeProfile(
        taskId: String,
        mode: SandboxMode,
        taskDir: String,
        paths: PiTaskPaths,
        boundRepoPaths: [String],
        extraWritablePaths: [String] = [],
        protectSsh: Bool = true,
        extraReadableFile: String? = nil
    ) throws -> URL {
        let dir = paths.appSupportDir.appendingPathComponent("sandbox", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let safeTask = taskId.replacingOccurrences(of: "/", with: "_")
        let profileURL = dir.appendingPathComponent("\(safeTask)-\(mode.rawValue).sb", isDirectory: false)
        let content = buildProfile(
            mode: mode,
            taskDir: taskDir,
            paths: paths,
            boundRepoPaths: boundRepoPaths,
            extraWritablePaths: extraWritablePaths,
            protectSsh: protectSsh,
            extraReadableFile: extraReadableFile
        )
        try content.write(to: profileURL, atomically: true, encoding: .utf8)
        return profileURL
    }

    /// Runs a real `/usr/bin/sandbox-exec` self-check matrix for `pitask doctor`.
    public static func runSelfCheck(paths: PiTaskPaths) -> [SandboxCheckResult] {
        guard isAvailable else {
            return [SandboxCheckResult(
                mode: "system",
                check: "sandbox-exec binary",
                expectedAllow: true,
                actualAllow: false,
                passed: false,
                detail: "/usr/bin/sandbox-exec not found"
            )]
        }
        if isNestedInSandbox {
            return [SandboxCheckResult(
                mode: ProcessInfo.processInfo.environment["PITASK_SANDBOX_MODE"] ?? "sandbox",
                check: "nested sandbox-exec",
                expectedAllow: true,
                actualAllow: true,
                passed: true,
                detail: "Already running inside PiTask Seatbelt sandbox; run `pitask doctor` outside sandbox for full 6-case matrix."
            )]
        }

        let fm = FileManager.default
        let probeRoot = fm.temporaryDirectory.appendingPathComponent("pitask-sandbox-doctor-\(UUID().uuidString.prefix(8))", isDirectory: true)
        let probeTask = probeRoot.appendingPathComponent("task", isDirectory: true)
        let probeRepo = probeRoot.appendingPathComponent("repo", isDirectory: true)
        let probeSecret = paths.ephemeralConfigsDir.appendingPathComponent(".doctor-probe-\(UUID().uuidString.prefix(6)).tmp", isDirectory: false)

        defer {
            try? fm.removeItem(at: probeRoot)
            try? fm.removeItem(at: probeSecret)
        }

        do {
            try fm.createDirectory(at: probeTask, withIntermediateDirectories: true)
            try fm.createDirectory(at: probeRepo, withIntermediateDirectories: true)
            try fm.createDirectory(at: paths.ephemeralConfigsDir, withIntermediateDirectories: true)
            try "PROBE_SECRET_VALUE".write(to: probeSecret, atomically: true, encoding: .utf8)
        } catch {
            return [SandboxCheckResult(
                mode: "system",
                check: "setup",
                expectedAllow: true,
                actualAllow: false,
                passed: false,
                detail: error.localizedDescription
            )]
        }

        var results: [SandboxCheckResult] = []
        let secretCanon = canonicalPath(probeSecret.path)
        let taskFileCanon = canonicalPath(probeTask.appendingPathComponent("ok.txt").path)
        let repoFileCanon = canonicalPath(probeRepo.appendingPathComponent("code.txt").path)

        for mode in [SandboxMode.interactive, SandboxMode.restricted] {
            guard let profileURL = try? writeProfile(
                taskId: "_doctor",
                mode: mode,
                taskDir: probeTask.path,
                paths: paths,
                boundRepoPaths: [probeRepo.path]
            ) else {
                continue
            }
            defer { try? fm.removeItem(at: profileURL) }

            let cases: [(String, String, Bool)] = [
                ("read ephemeral-configs", "cat \"\(secretCanon)\"", false),
                ("write task_dir", "echo ok > \"\(taskFileCanon)\"", true),
                ("write bound_repo", "echo ok > \"\(repoFileCanon)\"", mode == .interactive),
            ]
            for (label, shellCmd, expectedAllow) in cases {
                let (rc, output) = runInSandbox(profilePath: profileURL.path, shellCommand: shellCmd)
                let actualAllow = (rc == 0)
                results.append(SandboxCheckResult(
                    mode: mode.rawValue,
                    check: label,
                    expectedAllow: expectedAllow,
                    actualAllow: actualAllow,
                    passed: actualAllow == expectedAllow,
                    detail: output.isEmpty ? (actualAllow ? "allowed" : "exit \(rc)") : String(output.prefix(160))
                ))
            }
        }
        return results
    }

    public static func runInSandbox(profilePath: String, shellCommand: String) -> (Int32, String) {
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: sandboxExecPath)
        proc.arguments = ["-f", profilePath, "/bin/sh", "-c", shellCommand]
        let pipe = Pipe()
        proc.standardOutput = pipe
        proc.standardError = pipe
        do {
            try proc.run()
            proc.waitUntilExit()
            let data = pipe.fileHandleForReading.readDataToEndOfFile()
            let out = String(data: data, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            return (proc.terminationStatus, out)
        } catch {
            return (-1, error.localizedDescription)
        }
    }

    // MARK: - Layer-2 Rule Table (`sandbox-rules.json`)

    public static func defaultRules() -> [SandboxRuleEntry] {
        [
            SandboxRuleEntry(
                id: "git-remote-write",
                tools: ["bash"],
                pattern: #"\bgit\s+(push|reset\s+--hard|rebase|filter-branch)\b"#,
                interactive: "confirm",
                restricted: "block",
                reason: "Git push or history-rewriting command requires confirmation."
            ),
            SandboxRuleEntry(
                id: "remote-shell",
                tools: ["bash"],
                pattern: #"\b(ssh|scp|rsync)\b"#,
                interactive: "confirm",
                restricted: "block",
                reason: "Remote host access (ssh/scp/rsync) requires confirmation."
            ),
            SandboxRuleEntry(
                id: "infra",
                tools: ["bash"],
                pattern: #"\b(kubectl|helm|terraform|aliyun|docker\s+(push|rm|rmi))\b"#,
                interactive: "confirm",
                restricted: "block",
                reason: "Infrastructure / container mutation command requires confirmation."
            ),
            SandboxRuleEntry(
                id: "db-write",
                tools: ["bash"],
                pattern: #"\b(mysql|psql|redis-cli|mongosh)\b.*\b(insert|update|delete|drop|alter|truncate|set|del|flush)\b"#,
                interactive: "confirm",
                restricted: "block",
                reason: "Database mutating CLI command requires confirmation."
            ),
            SandboxRuleEntry(
                id: "http-write",
                tools: ["bash"],
                pattern: #"\b(curl|wget)\b.*(-X\s*(POST|PUT|DELETE|PATCH)|--request\s+(POST|PUT|DELETE|PATCH)|--data\b|\s-d\s|\s-F\s)"#,
                interactive: "confirm",
                restricted: "block",
                reason: "HTTP mutating request requires confirmation."
            ),
            SandboxRuleEntry(
                id: "destructive",
                tools: ["bash"],
                pattern: #"\brm\s+-[a-z]*r[a-z]*f|\brm\s+-[a-z]*f[a-z]*r|\bsudo\b|chmod\s+-R\s+777"#,
                interactive: "confirm",
                restricted: "block",
                reason: "Destructive filesystem or privileged command requires confirmation."
            ),
            SandboxRuleEntry(
                id: "secret-bypass-bash",
                tools: ["bash"],
                pattern: #"ephemeral-configs|\bpitask\s+secret\s+(set|exec)\b"#,
                interactive: "block",
                restricted: "block",
                reason: "Direct access to ephemeral-configs or `pitask secret set/exec` via bash is blocked. Use `pitask_secret_exec` tool instead."
            ),
            SandboxRuleEntry(
                id: "secret-bypass-fs",
                tools: ["read", "grep", "find", "ls"],
                check: "secret_dir_path",
                interactive: "block",
                restricted: "block",
                reason: "Direct inspection of ephemeral-configs is blocked. Use `pitask_secret_exec` tool instead."
            ),
            SandboxRuleEntry(
                id: "subtask-autostart",
                tools: ["pitask_subtask_spawn"],
                whenAutoStart: true,
                interactive: "allow",
                restricted: "block",
                reason: "Spawning auto-started subtasks is blocked in restricted mode."
            ),
            SandboxRuleEntry(
                id: "repo-agents-first",
                tools: ["write", "edit"],
                check: "repo_agents_md_read",
                interactive: "block_once",
                restricted: "block_once",
                reason: "Read the repository's AGENTS.md before editing files in this bound repository."
            ),
        ]
    }

    /// Ensures `<AppSupport>/sandbox-rules.json` exists with sensible defaults (never overwrites user edits).
    public static func ensureDefaultRulesFile(paths: PiTaskPaths) {
        let url = paths.appSupportDir.appendingPathComponent("sandbox-rules.json", isDirectory: false)
        guard !FileManager.default.fileExists(atPath: url.path) else { return }
        try? CanonicalJSON.atomicWrite(defaultRules(), to: url)
    }

    private static func escapeSBPL(_ path: String) -> String {
        path
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")
    }
}
