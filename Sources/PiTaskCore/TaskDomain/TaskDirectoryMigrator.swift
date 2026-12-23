import Foundation

public struct TaskDirectoryMigrationReport: Codable, Sendable, Equatable {
    public var migratedTaskCount: Int
    public var updatedJobCount: Int
    public var symlinksCreated: Int
    public var archivedSymlinksRemoved: Int
    public var backupPath: String?

    enum CodingKeys: String, CodingKey {
        case migratedTaskCount = "migrated_task_count"
        case updatedJobCount = "updated_job_count"
        case symlinksCreated = "symlinks_created"
        case archivedSymlinksRemoved = "archived_symlinks_removed"
        case backupPath = "backup_path"
    }

    public init(
        migratedTaskCount: Int = 0,
        updatedJobCount: Int = 0,
        symlinksCreated: Int = 0,
        archivedSymlinksRemoved: Int = 0,
        backupPath: String? = nil
    ) {
        self.migratedTaskCount = migratedTaskCount
        self.updatedJobCount = updatedJobCount
        self.symlinksCreated = symlinksCreated
        self.archivedSymlinksRemoved = archivedSymlinksRemoved
        self.backupPath = backupPath
    }
}

/// Migrates legacy hierarchical/status-bucketed task directories
/// (`tasks/{active,todo,done,archived}/<id>-<title>/subtasks/...`) into
/// immutable flat `tasks/<task-id>` directories, leaving relative POSIX
/// symlink bridges for non-archived trees and tearing them down once archived.
public enum TaskDirectoryMigrator {
    private struct TaskRow {
        let id: String
        let parentId: String?
        let title: String
        let status: TaskStatus
        let path: String
    }

    private struct SymlinkSpec {
        let linkURL: URL
        let relativeDestination: String
    }

    @discardableResult
    public static func migrateIfNeeded(
        db: SQLiteDatabase,
        paths: PiTaskPaths,
        snapshots: SnapshotManager,
        now: Date = Date()
    ) throws -> TaskDirectoryMigrationReport {
        let legacyRows = try db.query(
            "SELECT id, parent_id, title, status, path FROM tasks WHERE path != ('tasks/' || id);"
        ).map(decodeRow)

        guard !legacyRows.isEmpty else {
            let removed = cleanupArchivedJumpSymlinks(db: db, paths: paths)
            return TaskDirectoryMigrationReport(archivedSymlinksRemoved: removed)
        }

        let allRows = try db.query(
            "SELECT id, parent_id, title, status, path FROM tasks;"
        ).map(decodeRow)

        let fm = FileManager.default
        try fm.createDirectory(at: paths.tasksDir, withIntermediateDirectories: true)

        // 1. Validate IDs and check for destination conflicts before moving anything.
        var seenIds = Set<String>()
        for row in legacyRows {
            try TaskScaffolder.validateID(row.id)
            guard seenIds.insert(row.id).inserted else {
                throw PiTaskError.conflict("Duplicate task ID during migration: '\(row.id)'.")
            }
            let newRel = TaskScaffolder.flatRelativePath(id: row.id)
            let srcURL = paths.resolveRelativeDataPath(row.path)
            let dstURL = paths.resolveRelativeDataPath(newRel)
            if entryExists(at: srcURL.path), entryExists(at: dstURL.path), srcURL.standardizedFileURL != dstURL.standardizedFileURL {
                throw PiTaskError.conflict(
                    "Cannot migrate task '\(row.id)': destination already exists at \(dstURL.path)."
                )
            }
        }

        // 2. Back up SQLite and snapshots before mutating the workspace.
        let backupDir = try createBackup(db: db, paths: paths, now: now)

        // 3. Sort bottom-up (deepest path first) so nested subtasks move out before parents.
        let sortedLegacy = legacyRows.sorted { lhs, rhs in
            let lDepth = lhs.path.split(separator: "/").count
            let rDepth = rhs.path.split(separator: "/").count
            if lDepth != rDepth { return lDepth > rDepth }
            if lhs.path.count != rhs.path.count { return lhs.path.count > rhs.path.count }
            return lhs.path > rhs.path
        }

        var movedDirs: [(from: URL, to: URL)] = []
        var scaffoldedDirs: [URL] = []
        var createdSymlinks: [URL] = []

        func rollbackFilesystem() {
            for link in createdSymlinks.reversed() {
                if isSymbolicLink(at: link.path) {
                    try? fm.removeItem(at: link)
                }
            }
            for dir in scaffoldedDirs.reversed() {
                try? fm.removeItem(at: dir)
            }
            for move in movedDirs.reversed() {
                try? fm.createDirectory(at: move.from.deletingLastPathComponent(), withIntermediateDirectories: true)
                try? fm.moveItem(at: move.to, to: move.from)
            }
        }

        do {
            // Move directories bottom-up.
            for row in sortedLegacy {
                let newRel = TaskScaffolder.flatRelativePath(id: row.id)
                let srcURL = paths.resolveRelativeDataPath(row.path)
                let dstURL = paths.resolveRelativeDataPath(newRel)

                if entryExists(at: srcURL.path) {
                    removeEmptyDirectoryIfPossible(srcURL.appendingPathComponent("subtasks", isDirectory: true))
                    try fm.moveItem(at: srcURL, to: dstURL)
                    movedDirs.append((from: srcURL, to: dstURL))
                } else if !entryExists(at: dstURL.path) {
                    try TaskScaffolder.scaffoldDirectory(
                        paths: paths,
                        relativePath: newRel,
                        taskId: row.id,
                        title: row.title
                    )
                    scaffoldedDirs.append(dstURL)
                }
            }

            // Build lookup maps from pre-migration rows for symlink decision & placement.
            let byOldPath = Dictionary(uniqueKeysWithValues: allRows.map { ($0.path, $0) })
            let statusById = Dictionary(uniqueKeysWithValues: allRows.map { ($0.id, $0.status) })
            var childrenByParent: [String: [String]] = [:]
            for row in allRows {
                if let pid = row.parentId, !pid.isEmpty {
                    childrenByParent[pid, default: []].append(row.id)
                }
            }

            func isTreeFullyArchived(_ taskId: String, visiting: inout Set<String>) -> Bool {
                if !visiting.insert(taskId).inserted { return true }
                defer { visiting.remove(taskId) }
                if let st = statusById[taskId], st != .archived {
                    return false
                }
                for childId in childrenByParent[taskId] ?? [] {
                    if !isTreeFullyArchived(childId, visiting: &visiting) {
                        return false
                    }
                }
                return true
            }

            func isArchivedTree(_ taskId: String) -> Bool {
                var visiting = Set<String>()
                return isTreeFullyArchived(taskId, visiting: &visiting)
            }

            // 4. Create relative POSIX symlink bridges for trees that are not yet fully archived.
            var symlinksToCreate: [SymlinkSpec] = []
            for row in sortedLegacy {
                if let range = row.path.range(of: "/subtasks/", options: .backwards) {
                    let enclosingOldRel = String(row.path[..<range.lowerBound])
                    let leaf = String(row.path[range.upperBound...])
                    let holderId = byOldPath[enclosingOldRel]?.id ?? row.parentId
                    guard let holderId, !holderId.isEmpty else { continue }
                    let holderArchived = (statusById[holderId] == nil || statusById[holderId] == .archived)
                    if holderArchived && isArchivedTree(row.id) {
                        continue
                    }
                    let linkURL = paths.tasksDir
                        .appendingPathComponent(holderId, isDirectory: true)
                        .appendingPathComponent("subtasks", isDirectory: true)
                        .appendingPathComponent(leaf, isDirectory: false)
                    symlinksToCreate.append(SymlinkSpec(linkURL: linkURL, relativeDestination: "../../\(row.id)"))
                } else {
                    if isArchivedTree(row.id) {
                        continue
                    }
                    let linkURL = paths.resolveRelativeDataPath(row.path)
                    symlinksToCreate.append(SymlinkSpec(linkURL: linkURL, relativeDestination: "../\(row.id)"))
                }
            }

            for spec in symlinksToCreate {
                guard !entryExists(at: spec.linkURL.path) else { continue }
                try fm.createDirectory(at: spec.linkURL.deletingLastPathComponent(), withIntermediateDirectories: true)
                try fm.createSymbolicLink(atPath: spec.linkURL.path, withDestinationPath: spec.relativeDestination)
                createdSymlinks.append(spec.linkURL)
            }

            // 5. Commit SQLite updates atomically.
            let replacements = legacyRows
                .flatMap { row -> [(old: String, new: String)] in
                    let newRel = TaskScaffolder.flatRelativePath(id: row.id)
                    let oldAbs = paths.resolveRelativeDataPath(row.path).path
                    let newAbs = paths.resolveRelativeDataPath(newRel).path
                    return [(oldAbs, newAbs), (row.path, newRel)]
                }
                .sorted { $0.old.count > $1.old.count }

            let updatedJobCount = try db.inTransaction {
                for row in legacyRows {
                    let newRel = TaskScaffolder.flatRelativePath(id: row.id)
                    try db.execute(
                        "UPDATE tasks SET path = ? WHERE id = ?;",
                        bindings: [.text(newRel), .text(row.id)]
                    )
                }
                try snapshots.markPending(.tasks, in: db)

                var jobsChanged = 0
                let jobRows = try db.query("SELECT id, working_directory FROM jobs WHERE working_directory != '';")
                for job in jobRows {
                    let jobId = try job.string("id")
                    let rawDir = try job.string("working_directory")
                    if let updated = rewriteWorkingDirectory(rawDir, replacements: replacements) {
                        try db.execute(
                            "UPDATE jobs SET working_directory = ? WHERE id = ?;",
                            bindings: [.text(updated), .text(jobId)]
                        )
                        jobsChanged += 1
                    }
                }
                if jobsChanged > 0 {
                    try snapshots.markPending(.jobs, in: db)
                }
                return jobsChanged
            }

            // 6. Publish pending snapshots.
            try snapshots.retryPendingExports(from: db)

            // 7. Remove any already-archived jump symlinks and empty legacy directories.
            let removed = cleanupArchivedJumpSymlinks(db: db, paths: paths)

            return TaskDirectoryMigrationReport(
                migratedTaskCount: legacyRows.count,
                updatedJobCount: updatedJobCount,
                symlinksCreated: createdSymlinks.count,
                archivedSymlinksRemoved: removed,
                backupPath: backupDir.path
            )
        } catch {
            rollbackFilesystem()
            throw error
        }
    }

    /// Removes legacy relative symlink bridges whose owning and target task trees
    /// are completely archived, then prunes any now-empty `subtasks/` or legacy status folders.
    /// Safety invariant: ONLY entries with `.typeSymbolicLink` are unlinked.
    @discardableResult
    public static func cleanupArchivedJumpSymlinks(
        db: SQLiteDatabase,
        paths: PiTaskPaths
    ) -> Int {
        let fm = FileManager.default
        guard isRealDirectory(at: paths.tasksDir.path) else { return 0 }

        guard let topEntries = try? fm.contentsOfDirectory(
            at: paths.tasksDir,
            includingPropertiesForKeys: nil,
            options: [.skipsHiddenFiles]
        ) else {
            return 0
        }

        let legacyStatusDirs: [URL] = [
            paths.activeTasksDir,
            paths.todoTasksDir,
            paths.doneTasksDir,
            paths.archivedTasksDir,
        ]
        let hasLegacyStatusDir = legacyStatusDirs.contains { isRealDirectory(at: $0.path) }
        let subtaskHolders: [(holderId: String, subtasksDir: URL)] = topEntries.compactMap { entry in
            guard isRealDirectory(at: entry.path) else { return nil }
            let name = entry.lastPathComponent
            if name == "active" || name == "todo" || name == "done" || name == "archived" { return nil }
            let sub = entry.appendingPathComponent("subtasks", isDirectory: true)
            return isRealDirectory(at: sub.path) ? (name, sub) : nil
        }

        guard hasLegacyStatusDir || !subtaskHolders.isEmpty else {
            return 0
        }

        let rows = (try? db.query("SELECT id, parent_id, status FROM tasks;")) ?? []
        var statusById: [String: TaskStatus] = [:]
        var childrenByParent: [String: [String]] = [:]
        for row in rows {
            guard let id = try? row.string("id"),
                  let rawStatus = try? row.string("status"),
                  let status = TaskStatus(rawValue: rawStatus)
            else { continue }
            statusById[id] = status
            if let pid = try? row.optionalString("parent_id"), !pid.isEmpty {
                childrenByParent[pid, default: []].append(id)
            }
        }

        // Pre-index symlink targets inside tasks/<holderId>/subtasks/*
        let tasksPrefix = paths.tasksDir.standardizedFileURL.path + "/"
        var symlinkTargetsByHolder: [String: [String]] = [:]
        for holder in subtaskHolders {
            guard let items = try? fm.contentsOfDirectory(at: holder.subtasksDir, includingPropertiesForKeys: nil) else {
                continue
            }
            for item in items where isSymbolicLink(at: item.path) {
                if let targetId = resolveTaskTargetId(ofSymlink: item, tasksPrefix: tasksPrefix, fm: fm) {
                    symlinkTargetsByHolder[holder.holderId, default: []].append(targetId)
                }
            }
        }

        func isFullyArchived(_ taskId: String, visiting: inout Set<String>) -> Bool {
            if !visiting.insert(taskId).inserted { return true }
            defer { visiting.remove(taskId) }
            if let status = statusById[taskId], status != .archived {
                return false
            }
            for childId in childrenByParent[taskId] ?? [] {
                if !isFullyArchived(childId, visiting: &visiting) {
                    return false
                }
            }
            for targetId in symlinkTargetsByHolder[taskId] ?? [] {
                if !isFullyArchived(targetId, visiting: &visiting) {
                    return false
                }
            }
            return true
        }

        func checkFullyArchived(_ taskId: String) -> Bool {
            var visiting = Set<String>()
            return isFullyArchived(taskId, visiting: &visiting)
        }

        var removedCount = 0

        // Pass 1: Inner `tasks/<holderId>/subtasks/*`
        for holder in subtaskHolders {
            let holderArchived = (statusById[holder.holderId] == nil || statusById[holder.holderId] == .archived)
            if holderArchived,
               let items = try? fm.contentsOfDirectory(at: holder.subtasksDir, includingPropertiesForKeys: nil)
            {
                for item in items {
                    guard isSymbolicLink(at: item.path),
                          let targetId = resolveTaskTargetId(ofSymlink: item, tasksPrefix: tasksPrefix, fm: fm),
                          checkFullyArchived(targetId)
                    else { continue }
                    if (try? fm.removeItem(at: item)) != nil {
                        removedCount += 1
                    }
                }
            }
            removeEmptyDirectoryIfPossible(holder.subtasksDir)
        }

        // Pass 2: Outer `tasks/{active,todo,done,archived}/*`
        for statusDir in legacyStatusDirs where isRealDirectory(at: statusDir.path) {
            if let items = try? fm.contentsOfDirectory(at: statusDir, includingPropertiesForKeys: nil) {
                for item in items {
                    guard isSymbolicLink(at: item.path),
                          let targetId = resolveTaskTargetId(ofSymlink: item, tasksPrefix: tasksPrefix, fm: fm),
                          checkFullyArchived(targetId)
                    else { continue }
                    if (try? fm.removeItem(at: item)) != nil {
                        removedCount += 1
                    }
                }
            }
            removeEmptyDirectoryIfPossible(statusDir)
        }

        return removedCount
    }

    // MARK: - Helpers

    private static func decodeRow(_ row: SQLiteRow) throws -> TaskRow {
        TaskRow(
            id: try row.string("id"),
            parentId: try row.optionalString("parent_id"),
            title: try row.string("title"),
            status: TaskStatus(rawValue: try row.string("status")) ?? .active,
            path: try row.string("path")
        )
    }

    private static func createBackup(db: SQLiteDatabase, paths: PiTaskPaths, now: Date) throws -> URL {
        let fm = FileManager.default
        let df = DateFormatter()
        df.locale = Locale(identifier: "en_US_POSIX")
        df.timeZone = TimeZone(secondsFromGMT: 0)
        df.dateFormat = "yyyyMMdd-HHmmss"
        let backupRoot = paths.appSupportDir
            .appendingPathComponent("backups", isDirectory: true)
            .appendingPathComponent("pre-flat-migration-\(df.string(from: now))", isDirectory: true)
        var target = backupRoot
        var suffix = 1
        while fm.fileExists(atPath: target.path) {
            target = paths.appSupportDir
                .appendingPathComponent("backups", isDirectory: true)
                .appendingPathComponent("pre-flat-migration-\(df.string(from: now))-\(suffix)", isDirectory: true)
            suffix += 1
        }
        try fm.createDirectory(at: target, withIntermediateDirectories: true)

        _ = try? db.execute("PRAGMA wal_checkpoint(PASSIVE);")
        for ext in ["", "-wal", "-shm"] {
            let src = URL(fileURLWithPath: paths.sqliteFile.path + ext)
            if fm.fileExists(atPath: src.path) {
                let dst = target.appendingPathComponent(src.lastPathComponent)
                try fm.copyItem(at: src, to: dst)
            }
        }
        if fm.fileExists(atPath: paths.snapshotsDir.path) {
            try fm.copyItem(at: paths.snapshotsDir, to: target.appendingPathComponent("snapshots", isDirectory: true))
        }
        return target
    }

    private static func rewriteWorkingDirectory(
        _ raw: String,
        replacements: [(old: String, new: String)]
    ) -> String? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        for pair in replacements {
            if raw == pair.old {
                return pair.new
            }
            if raw.hasPrefix(pair.old + "/") {
                return pair.new + String(raw.dropFirst(pair.old.count))
            }
        }
        if trimmed.hasPrefix("~") {
            let expanded = (trimmed as NSString).expandingTildeInPath
            for pair in replacements {
                if expanded == pair.old {
                    return pair.new
                }
                if expanded.hasPrefix(pair.old + "/") {
                    return pair.new + String(expanded.dropFirst(pair.old.count))
                }
            }
        }
        return nil
    }

    private static func resolveTaskTargetId(
        ofSymlink linkURL: URL,
        tasksPrefix: String,
        fm: FileManager
    ) -> String? {
        guard let dest = try? fm.destinationOfSymbolicLink(atPath: linkURL.path) else { return nil }
        let resolved: URL
        if dest.hasPrefix("/") {
            resolved = URL(fileURLWithPath: dest).standardizedFileURL
        } else {
            resolved = linkURL.deletingLastPathComponent().appendingPathComponent(dest).standardizedFileURL
        }
        let path = resolved.path
        guard path.hasPrefix(tasksPrefix) else { return nil }
        let remainder = path.dropFirst(tasksPrefix.count)
        guard !remainder.isEmpty, !remainder.contains("/") else { return nil }
        return String(remainder)
    }

    private static func entryExists(at path: String) -> Bool {
        (try? FileManager.default.attributesOfItem(atPath: path)) != nil
    }

    private static func isSymbolicLink(at path: String) -> Bool {
        guard let attrs = try? FileManager.default.attributesOfItem(atPath: path),
              let type = attrs[.type] as? FileAttributeType
        else { return false }
        return type == .typeSymbolicLink
    }

    private static func isRealDirectory(at path: String) -> Bool {
        guard let attrs = try? FileManager.default.attributesOfItem(atPath: path),
              let type = attrs[.type] as? FileAttributeType
        else { return false }
        return type == .typeDirectory
    }

    private static func removeEmptyDirectoryIfPossible(_ dirURL: URL) {
        guard isRealDirectory(at: dirURL.path) else { return }
        let fm = FileManager.default
        guard let items = try? fm.contentsOfDirectory(atPath: dirURL.path) else { return }
        let meaningful = items.filter { $0 != ".DS_Store" }
        guard meaningful.isEmpty else { return }
        if items.contains(".DS_Store") {
            try? fm.removeItem(at: dirURL.appendingPathComponent(".DS_Store"))
        }
        try? fm.removeItem(at: dirURL)
    }
}
