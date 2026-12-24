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
    public let sessions: SessionStore
    public let todos: TodoStore
    public let lists: ListStore
    public let logs: LogStreamStore
    public let subscriptions: SubscriptionStore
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
        self.sessions = SessionStore(tasks: tasks)
        self.todos = TodoStore(db: db, snapshots: snapshots)
        self.lists = ListStore(db: db, snapshots: snapshots)
        self.logs = LogStreamStore(db: db, paths: paths)
        self.subscriptions = SubscriptionStore(db: db)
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
    public func initializeWorkspace(onSnapshotError: ((Error) -> Void)? = nil) throws -> PiTaskConfig {
        try paths.ensureDirectories()
        let config: PiTaskConfig
        if FileManager.default.fileExists(atPath: paths.configFile.path) {
            config = try PiTaskConfig.load(from: paths)
        } else {
            config = PiTaskConfig()
            try config.save(to: paths)
        }
        do {
            try snapshots.initializeIfNeeded(from: db)
            _ = try TaskDirectoryMigrator.migrateIfNeeded(db: db, paths: paths, snapshots: snapshots)
        } catch {
            guard let onSnapshotError else { throw error }
            onSnapshotError(error)
        }
        return config
    }

    /// Resolves project context enriched with any active/todo resident steward tasks managing this project.
    public func projectContext(_ ref: String) throws -> ProjectContext {
        var context = try projects.projectContext(ref)
        let stewards = (try? tasks.findStewards(forProjectId: context.id)) ?? []
        context.stewardTasks = stewards.map {
            ProjectContext.StewardTask(
                id: $0.id,
                title: $0.title,
                status: $0.status,
                isPrimaryProject: $0.projectId == context.id
            )
        }
        return context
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
    public var agyBinaryConfigured: String
    public var agyBinaryResolved: String?
    public var agyVersion: String?
    public var codexBinaryConfigured: String
    public var codexBinaryResolved: String?
    public var codexVersion: String?
    public var harnessAudit: HarnessAuditReport?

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
        case agyBinaryConfigured = "agy_binary_configured"
        case agyBinaryResolved = "agy_binary_resolved"
        case agyVersion = "agy_version"
        case codexBinaryConfigured = "codex_binary_configured"
        case codexBinaryResolved = "codex_binary_resolved"
        case codexVersion = "codex_version"
        case harnessAudit = "harness_audit"
    }
}

public enum PiTaskDoctor {
    public static func run(
        env: PiTaskEnvironment,
        includeHarnessAudit: Bool = false,
        auditPaths: [String] = []
    ) throws -> DoctorReport {
        let config = (try? PiTaskConfig.load(from: env.paths)) ?? PiTaskConfig()
        let journalMode = try env.db.journalMode()
        let userVersion = try env.db.userVersion()
        let fkIssues = try env.db.foreignKeyCheck()
        let snapshotsExist = FileManager.default.fileExists(atPath: env.paths.snapshotsDir.path)

        let piResolved = resolveExecutable(config.piBinaryPath)
        let piVersion = piResolved.flatMap { runQuickCommand(executable: $0, args: ["--version"]) }
        let agyResolved = resolveExecutable(config.agyBinaryPath)
        let agyVersion = agyResolved.flatMap { runQuickCommand(executable: $0, args: ["--version"]) }
        let codexResolved = resolveExecutable(config.codexBinaryPath)
        let codexVersion = codexResolved.flatMap { runQuickCommand(executable: $0, args: ["--version"]) }
        let audit = includeHarnessAudit ? HarnessAuditor.run(env: env, extraPaths: auditPaths) : nil

        return DoctorReport(
            ok: fkIssues.isEmpty && journalMode.lowercased() == "wal" && userVersion == PiTaskSchema.currentVersion,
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
            agyBinaryConfigured: config.agyBinaryPath,
            agyBinaryResolved: agyResolved,
            agyVersion: agyVersion,
            codexBinaryConfigured: config.codexBinaryPath,
            codexBinaryResolved: codexResolved,
            codexVersion: codexVersion,
            harnessAudit: audit
        )
    }

    private static func resolveExecutable(_ configured: String) -> String? {
        if configured.contains("/") {
            let expanded = (configured as NSString).expandingTildeInPath
            return FileManager.default.isExecutableFile(atPath: expanded) ? expanded : nil
        }
        if let found = runQuickCommand(executable: "/usr/bin/which", args: [configured]) {
            return found
        }
        let homeLocal = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".local/bin", isDirectory: true)
            .appendingPathComponent(configured, isDirectory: false).path
        if FileManager.default.isExecutableFile(atPath: homeLocal) {
            return homeLocal
        }
        return ShellEnvironmentResolver.shared.resolveExecutable(configured)
    }

    private static func runQuickCommand(executable: String, args: [String]) -> String? {
        let command = TimedProcess(executable: executable, arguments: args, timeout: 5)
        guard let result = try? command.runSynchronously(), result.exitCode == 0 else { return nil }
        let text = result.stdoutString.trimmingCharacters(in: .whitespacesAndNewlines)
        return text.isEmpty ? nil : text
    }
}
