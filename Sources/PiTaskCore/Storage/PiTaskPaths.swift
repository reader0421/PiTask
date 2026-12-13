import Foundation

/// Resolves the three-tier filesystem boundaries for PiTask:
/// 1. User Data Workspace (`<PiTaskData>`, default `~/PiTask`, overridable via `PITASK_DATA_DIR`)
/// 2. Machine-Local Runtime (`~/Library/Application Support/PiTask`, overridable via `PITASK_APP_SUPPORT_DIR`)
/// 3. Machine-Local Caches (`~/Library/Caches/PiTask`)
public struct PiTaskPaths: Sendable, Equatable {
    public let dataDir: URL
    public let appSupportDir: URL
    public let cacheDir: URL

    public init(
        dataDir: URL? = nil,
        appSupportDir: URL? = nil,
        cacheDir: URL? = nil,
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) {
        let home = FileManager.default.homeDirectoryForCurrentUser

        if let dataDir {
            self.dataDir = dataDir.standardizedFileURL
        } else if let envData = environment["PITASK_DATA_DIR"]?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !envData.isEmpty
        {
            self.dataDir = URL(fileURLWithPath: (envData as NSString).expandingTildeInPath, isDirectory: true).standardizedFileURL
        } else {
            self.dataDir = home.appendingPathComponent("PiTask", isDirectory: true).standardizedFileURL
        }

        if let appSupportDir {
            self.appSupportDir = appSupportDir.standardizedFileURL
        } else if let envSupport = environment["PITASK_APP_SUPPORT_DIR"]?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !envSupport.isEmpty
        {
            self.appSupportDir = URL(fileURLWithPath: (envSupport as NSString).expandingTildeInPath, isDirectory: true).standardizedFileURL
        } else {
            self.appSupportDir = home
                .appendingPathComponent("Library", isDirectory: true)
                .appendingPathComponent("Application Support", isDirectory: true)
                .appendingPathComponent("PiTask", isDirectory: true)
                .standardizedFileURL
        }

        if let cacheDir {
            self.cacheDir = cacheDir.standardizedFileURL
        } else {
            self.cacheDir = home
                .appendingPathComponent("Library", isDirectory: true)
                .appendingPathComponent("Caches", isDirectory: true)
                .appendingPathComponent("PiTask", isDirectory: true)
                .standardizedFileURL
        }
    }

    // MARK: - User Data Workspace (<PiTaskData>)

    public var configFile: URL {
        dataDir.appendingPathComponent("pitask.json", isDirectory: false)
    }

    public var projectsDir: URL {
        dataDir.appendingPathComponent("projects", isDirectory: true)
    }

    public var hooksDir: URL {
        dataDir.appendingPathComponent("hooks", isDirectory: true)
    }

    public var hooksFile: URL {
        hooksDir.appendingPathComponent("hooks.json", isDirectory: false)
    }

    public var tasksDir: URL {
        dataDir.appendingPathComponent("tasks", isDirectory: true)
    }

    public var activeTasksDir: URL {
        tasksDir.appendingPathComponent("active", isDirectory: true)
    }

    public var todoTasksDir: URL {
        tasksDir.appendingPathComponent("todo", isDirectory: true)
    }

    public var doneTasksDir: URL {
        tasksDir.appendingPathComponent("done", isDirectory: true)
    }

    public var archivedTasksDir: URL {
        tasksDir.appendingPathComponent("archived", isDirectory: true)
    }

    public var snapshotsDir: URL {
        dataDir.appendingPathComponent("snapshots", isDirectory: true)
    }

    public var listSnapshotsDir: URL {
        snapshotsDir.appendingPathComponent("lists", isDirectory: true)
    }

    // MARK: - Machine-Local Runtime (~/Library/Application Support/PiTask)

    public var sqliteFile: URL {
        appSupportDir.appendingPathComponent("pitask.sqlite", isDirectory: false)
    }

    public var streamsDir: URL {
        appSupportDir.appendingPathComponent("streams", isDirectory: true)
    }

    public var ephemeralConfigsDir: URL {
        appSupportDir.appendingPathComponent("ephemeral-configs", isDirectory: true)
    }

    public var tmpDir: URL {
        appSupportDir.appendingPathComponent("tmp", isDirectory: true)
    }

    public var logsDir: URL {
        appSupportDir.appendingPathComponent("logs", isDirectory: true)
    }

    public var jobLogsDir: URL {
        logsDir.appendingPathComponent("jobs", isDirectory: true)
    }

    public var hookLogsDir: URL {
        logsDir.appendingPathComponent("hooks", isDirectory: true)
    }

    public var socketFile: URL {
        appSupportDir.appendingPathComponent("pitask.sock", isDirectory: false)
    }

    /// Creates the full workspace and runtime directory scaffold.
    public func ensureDirectories() throws {
        let fm = FileManager.default
        let dirs: [URL] = [
            dataDir,
            projectsDir,
            hooksDir,
            activeTasksDir,
            todoTasksDir,
            doneTasksDir,
            archivedTasksDir,
            snapshotsDir,
            listSnapshotsDir,
            appSupportDir,
            streamsDir,
            tmpDir,
            jobLogsDir,
            hookLogsDir,
        ]
        for dir in dirs {
            do {
                try fm.createDirectory(at: dir, withIntermediateDirectories: true)
            } catch {
                throw PiTaskError.ioError("Failed to create directory \(dir.path): \(error.localizedDescription)")
            }
        }
        // `ephemeralConfigsDir` is intentionally denied inside Seatbelt sandboxes; create best-effort.
        try? fm.createDirectory(at: ephemeralConfigsDir, withIntermediateDirectories: true)
        try? fm.setAttributes([.posixPermissions: NSNumber(value: Int16(0o700))], ofItemAtPath: ephemeralConfigsDir.path)
        try? fm.setAttributes([.posixPermissions: NSNumber(value: Int16(0o700))], ofItemAtPath: tmpDir.path)
    }

    public func taskStatusDirectory(for status: TaskStatus) -> URL {
        switch status {
        case .active: return activeTasksDir
        case .todo: return todoTasksDir
        case .done: return doneTasksDir
        case .archived: return archivedTasksDir
        }
    }

    public func resolveRelativeDataPath(_ relativePath: String) -> URL {
        dataDir.appendingPathComponent(relativePath, isDirectory: true).standardizedFileURL
    }

    public static func normalizePath(_ raw: String) -> URL {
        let expanded = (raw.trimmingCharacters(in: .whitespacesAndNewlines) as NSString).expandingTildeInPath
        return URL(fileURLWithPath: expanded).standardizedFileURL
    }
}
