import Darwin
import Foundation

/// Never use a path from a session row, JSONL frame or project definition as a
/// deletion target. Check each component below the two configured storage roots.
struct SessionFiles {
    let paths: PiTaskPaths
    private let fm = FileManager.default

    static func validate(_ id: String) throws {
        guard id.hasPrefix("S-"), let uuid = UUID(uuidString: String(id.dropFirst(2))), id == "S-" + uuid.uuidString else {
            throw PiTaskError.invalidInput("Invalid temporary session ID.")
        }
    }

    private func kind(_ url: URL) throws -> mode_t? {
        var info = stat()
        guard lstat(url.path, &info) == 0 else {
            if errno == ENOENT { return nil }
            throw PiTaskError.ioError("Cannot inspect \(url.path)")
        }
        return info.st_mode & S_IFMT
    }

    @discardableResult
    private func directory(_ url: URL, optional: Bool = false) throws -> Bool {
        let type = try kind(url)
        if optional && type == nil { return false }
        guard type == S_IFDIR else { throw PiTaskError.ioError("Missing or unsafe directory: \(url.path)") }
        return true
    }

    private func make(_ url: URL) throws {
        guard try kind(url) == nil else { throw PiTaskError.conflict("Destination exists: \(url.path)") }
        try fm.createDirectory(at: url, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
    }

    private func workspace(_ id: String) -> URL { paths.resolveRelativeDataPath("sessions/temporary/\(id)") }
    func stream(_ id: String) -> URL { paths.streamsDir.appendingPathComponent(id, isDirectory: true) }

    private func parents(create: Bool = false) throws {
        for name in ["sessions", "sessions/temporary"] {
            let url = paths.resolveRelativeDataPath(name)
            if try !directory(url, optional: true), create { try make(url) }
        }
        try directory(paths.streamsDir)
    }

    func create(_ id: String, created: inout [URL]) throws {
        try Self.validate(id)
        try parents(create: true)
        let root = workspace(id)
        try make(root)
        created.append(root)
        try make(root.appendingPathComponent("artifacts"))
        try make(root.appendingPathComponent("scratch"))
        try make(stream(id))
        created.append(stream(id))
    }

    func checkWorkspace(_ id: String) throws {
        try Self.validate(id)
        try parents()
        try directory(workspace(id))
        try directory(workspace(id).appendingPathComponent("artifacts"), optional: true)
        try directory(workspace(id).appendingPathComponent("scratch"), optional: true)
        try directory(stream(id), optional: true)
    }

    func checkStream(_ id: String, index: Int) throws {
        guard !id.isEmpty, id != ".", id != "..", !id.contains("/"), !id.contains("\0") else {
            throw PiTaskError.invalidInput("Invalid stream owner.")
        }
        try directory(paths.streamsDir)
        try directory(stream(id), optional: true)
        let path = StreamSegmentStore.relativePath(taskId: id, segmentIndex: index)
        let url = paths.appSupportDir.appendingPathComponent(path)
        if let type = try kind(url), type != S_IFREG { throw PiTaskError.ioError("Unsafe stream file: \(path)") }
    }

    func checkRemoval(_ id: String) throws {
        try Self.validate(id)
        try parents()
        try directory(workspace(id), optional: true)
        try directory(stream(id), optional: true)
        try directory(paths.ephemeralConfigsDir, optional: true)
        // A user can register an arbitrary directory as a repository, including
        // a descendant of a managed workspace. Refuse rather than erase one.
        let roots = [workspace(id), stream(id)].map { $0.resolvingSymlinksInPath().path.lowercased() }
        for project in try ProjectStore(paths: paths).list(includeArchived: true) {
            for repo in project.repositories {
                let path = PiTaskPaths.normalizePath(repo.path).resolvingSymlinksInPath().path.lowercased()
                if roots.contains(where: { path == $0 || path.hasPrefix($0 + "/") }) {
                    throw PiTaskError.conflict("A registered repository is inside the temporary session.")
                }
            }
        }
    }

    func remove(_ id: String) throws {
        try checkRemoval(id)
        // removeItem unlinks nested symlinks rather than following them.
        for url in [workspace(id), stream(id)] where try kind(url) != nil { try fm.removeItem(at: url) }
    }

    // EphemeralConfigStore.list also purges unrelated expired slots. Restrict
    // cleanup to verified regular files belonging to this exact task scope.
    func removeSlots(_ id: String, store: EphemeralConfigStore) throws {
        guard try directory(store.directoryURL, optional: true) else { return }
        for url in try fm.contentsOfDirectory(at: store.directoryURL, includingPropertiesForKeys: nil) {
            guard url.pathExtension == "json", try kind(url) == S_IFREG,
                  let slot = try? CanonicalJSON.decode(EphemeralConfigSlot.self, from: url),
                  slot.scope == .task, slot.taskId == id, slot.id + ".json" == url.lastPathComponent else { continue }
            _ = try store.delete(id: slot.id)
        }
    }

    func rollback(_ created: [URL]) {
        for url in created.reversed() { try? fm.removeItem(at: url) }
    }

    func copy(_ session: TemporarySessionRecord, to task: TaskRecord, created: inout [URL]) throws {
        try checkWorkspace(session.id)
        try directory(paths.tasksDir)
        let destination = paths.resolveRelativeDataPath(task.path)
        try make(destination)
        created.append(destination)
        try copyContents(workspace(session.id), to: destination, allowWorkspaceSymlinks: true, isWorkspaceRoot: true)
        try make(stream(task.id))
        created.append(stream(task.id))
        if try directory(stream(session.id), optional: true) {
            try copyContents(stream(session.id), to: stream(task.id), allowWorkspaceSymlinks: false, isWorkspaceRoot: false)
        }
        try TaskScaffolder.scaffoldDirectory(paths: paths, relativePath: task.path, taskId: task.id, title: task.title)
    }

    private func copyContents(
        _ source: URL,
        to target: URL,
        allowWorkspaceSymlinks: Bool,
        isWorkspaceRoot: Bool
    ) throws {
        for file in try fm.contentsOfDirectory(at: source, includingPropertiesForKeys: nil) {
            let name = file.lastPathComponent
            let output = target.appendingPathComponent(name)
            var srcStat = stat()
            guard lstat(file.path, &srcStat) == 0 else {
                throw PiTaskError.ioError("Cannot inspect \(file.path)")
            }
            switch srcStat.st_mode & S_IFMT {
            case S_IFDIR:
                try make(output)
                try copyContents(file, to: output, allowWorkspaceSymlinks: allowWorkspaceSymlinks, isWorkspaceRoot: false)
            case S_IFREG:
                // Prefer instant APFS Copy-on-Write clone (O(1), zero data block copy even for multi-GB build caches);
                // fall back to FileManager copy on filesystems without clonefile support.
                if clonefile(file.path, output.path, UInt32(CLONE_NOFOLLOW)) != 0 {
                    try fm.copyItem(at: file, to: output)
                }
                var dstStat = stat()
                guard lstat(output.path, &dstStat) == 0,
                      (dstStat.st_mode & S_IFMT) == S_IFREG,
                      dstStat.st_size == srcStat.st_size
                else {
                    throw PiTaskError.ioError("Failed to verify \(name)")
                }
            case S_IFLNK:
                // Never allow symlinks in stream logs or on host-read root paths (`README.md`, `artifacts`, `scratch`).
                // Preserve build/toolchain symlinks (e.g. `.venv`, `node_modules`, `sdk`) verbatim without following.
                guard allowWorkspaceSymlinks, !(isWorkspaceRoot && (name == "README.md" || name == "artifacts" || name == "scratch")) else {
                    throw PiTaskError.ioError("Cannot promote a link on reserved path: \(name)")
                }
                let linkTarget = try readSymbolicLinkTarget(atPath: file.path)
                guard symlink(linkTarget, output.path) == 0 else {
                    throw PiTaskError.ioError("Failed to copy symbolic link \(name)")
                }
            default:
                throw PiTaskError.ioError("Cannot promote special file: \(name)")
            }
        }
    }

    private func readSymbolicLinkTarget(atPath path: String) throws -> String {
        var buffer = [CChar](repeating: 0, count: Int(PATH_MAX) + 1)
        let len = readlink(path, &buffer, Int(PATH_MAX))
        guard len >= 0 else {
            throw PiTaskError.ioError("Cannot read symbolic link: \(path)")
        }
        let bytes = buffer.prefix(len).map { UInt8(bitPattern: $0) }
        return String(decoding: bytes, as: UTF8.self)
    }
}
