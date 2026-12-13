import Foundation

/// Unified runtime container shared by both `PiTaskApp` and `PiTaskCLI` (`pitask`).
public final class PiTaskEnvironment: Sendable {
    public let paths: PiTaskPaths
    public let db: SQLiteDatabase
    public let snapshots: SnapshotManager
    public let projects: ProjectStore
    public let secrets: EphemeralConfigStore
    public let secretExecutor: SecretExecutor
    public let tasks: TaskStore
    public let todos: TodoStore
    public let lists: ListStore
    public let logs: LogStreamStore
    public let briefBuilder: TaskBriefBuilder

    public init(paths: PiTaskPaths = PiTaskPaths(), initializeStorage: Bool = true) throws {
        self.paths = paths
        if initializeStorage {
            try paths.ensureDirectories()
        }
        self.db = try SQLiteDatabase(url: paths.sqliteFile, writable: true)
        try PiTaskSchema.initialize(db)
        self.snapshots = SnapshotManager(paths: paths)
        self.projects = ProjectStore(paths: paths)
        self.secrets = EphemeralConfigStore(paths: paths)
        self.secretExecutor = SecretExecutor(store: secrets, paths: paths)
        self.tasks = TaskStore(db: db, paths: paths, snapshots: snapshots, secrets: secrets)
        self.todos = TodoStore(db: db, snapshots: snapshots)
        self.lists = ListStore(db: db, snapshots: snapshots)
        self.logs = LogStreamStore(db: db, paths: paths)
        self.briefBuilder = TaskBriefBuilder(
            paths: paths,
            projectStore: projects,
            taskStore: tasks,
            todoStore: todos,
            listStore: lists,
            secretStore: secrets
        )
    }

    /// Initializes the workspace directories, default `pitask.json`, SQLite schema, and initial snapshots.
    public func initializeWorkspace() throws -> PiTaskConfig {
        try paths.ensureDirectories()
        let config: PiTaskConfig
        if FileManager.default.fileExists(atPath: paths.configFile.path) {
            config = try PiTaskConfig.load(from: paths)
        } else {
            config = PiTaskConfig()
            try config.save(to: paths)
        }
        SandboxProfileBuilder.ensureDefaultRulesFile(paths: paths)
        try snapshots.exportAll(from: db)
        return config
    }
}

public struct DoctorReport: Codable, Sendable, Equatable {
    public var ok: Bool
    public var dataDir: String
    public var appSupportDir: String
    public var sqlitePath: String
    public var sqliteJournalMode: String
    public var sqliteUserVersion: Int32
    public var foreignKeyIssues: [String]
    public var snapshotsDirExists: Bool
    public var piBinaryConfigured: String
    public var piBinaryResolved: String?
    public var piVersion: String?
    public var sandboxAvailable: Bool
    public var sandboxChecks: [SandboxCheckResult]

    enum CodingKeys: String, CodingKey {
        case ok
        case dataDir = "data_dir"
        case appSupportDir = "app_support_dir"
        case sqlitePath = "sqlite_path"
        case sqliteJournalMode = "sqlite_journal_mode"
        case sqliteUserVersion = "sqlite_user_version"
        case foreignKeyIssues = "foreign_key_issues"
        case snapshotsDirExists = "snapshots_dir_exists"
        case piBinaryConfigured = "pi_binary_configured"
        case piBinaryResolved = "pi_binary_resolved"
        case piVersion = "pi_version"
        case sandboxAvailable = "sandbox_available"
        case sandboxChecks = "sandbox_checks"
    }
}

public enum PiTaskDoctor {
    public static func run(env: PiTaskEnvironment) throws -> DoctorReport {
        let config = (try? PiTaskConfig.load(from: env.paths)) ?? PiTaskConfig()
        let journalMode = try env.db.journalMode()
        let userVersion = try env.db.userVersion()
        let fkIssues = try env.db.foreignKeyCheck()
        let snapshotsExist = FileManager.default.fileExists(atPath: env.paths.snapshotsDir.path)

        let piResolved = resolveExecutable(config.piBinaryPath)
        let piVersion = piResolved.flatMap { runQuickCommand(executable: $0, args: ["--version"]) }
        let sandboxChecks = SandboxProfileBuilder.runSelfCheck(paths: env.paths)
        let sandboxOK = sandboxChecks.allSatisfy(\.passed)

        return DoctorReport(
            ok: fkIssues.isEmpty && journalMode.lowercased() == "wal" && userVersion == PiTaskSchema.currentVersion && sandboxOK,
            dataDir: env.paths.dataDir.path,
            appSupportDir: env.paths.appSupportDir.path,
            sqlitePath: env.paths.sqliteFile.path,
            sqliteJournalMode: journalMode,
            sqliteUserVersion: userVersion,
            foreignKeyIssues: fkIssues,
            snapshotsDirExists: snapshotsExist,
            piBinaryConfigured: config.piBinaryPath,
            piBinaryResolved: piResolved,
            piVersion: piVersion,
            sandboxAvailable: SandboxProfileBuilder.isAvailable,
            sandboxChecks: sandboxChecks
        )
    }

    private static func resolveExecutable(_ configured: String) -> String? {
        if configured.contains("/") {
            let expanded = (configured as NSString).expandingTildeInPath
            return FileManager.default.isExecutableFile(atPath: expanded) ? expanded : nil
        }
        return runQuickCommand(executable: "/usr/bin/which", args: [configured])
    }

    private static func runQuickCommand(executable: String, args: [String]) -> String? {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = args
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = Pipe()
        do {
            try process.run()
            process.waitUntilExit()
            guard process.terminationStatus == 0 else { return nil }
            let data = pipe.fileHandleForReading.readDataToEndOfFile()
            let text = String(data: data, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines)
            return (text?.isEmpty == false) ? text : nil
        } catch {
            return nil
        }
    }
}
