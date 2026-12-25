import Foundation
import Testing
@testable import PiTaskCore

@Suite("Independent temporary sessions")
struct SessionStoreTests {
    private func workspace(_ body: (PiTaskEnvironment, URL) throws -> Void) throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let env = try PiTaskEnvironment(paths: PiTaskPaths(dataDir: root.appendingPathComponent("data"),
                                                          appSupportDir: root.appendingPathComponent("support")))
        _ = try env.initializeWorkspace()
        try body(env, root)
    }

    @Test func lifetime() throws {
        try workspace { env, _ in
            let s = try env.sessions.create()
            #expect(s.id.hasPrefix("S-"))
            #expect(s.path == "sessions/temporary/\(s.id)")
            #expect(try env.tasks.listTasks().isEmpty)
            #expect(throws: (any Error).self) { try env.tasks.createTask(id: s.id, title: "collision") }
            try env.sessions.touch(s.id, firstMessage: "  hello\nworld ")
            try env.sessions.touch(s.id, firstMessage: "second")
            let a = try env.projects.create(slug: "alpha", name: "Alpha").id
            let b = try env.projects.create(slug: "beta", name: "Beta").id
            try env.sessions.setProjects(s.id, projectIds: [a, a])
            try env.sessions.addProject(s.id, projectId: b)
            #expect(throws: (any Error).self) { try env.sessions.addProject(s.id, projectId: "missing") }
            let reopened = try PiTaskEnvironment(paths: env.paths)
            let current = try reopened.sessions.require(s.id)
            #expect(current.title == "hello world")
            #expect(current.projectIds == [a, b])
            let later = Date().addingTimeInterval(8 * 86_400)
            #expect(try reopened.sessions.expirationCandidates(now: later) == [current])
            #expect(try reopened.sessions.expirationCandidates(days: 0, now: later).isEmpty)
            try env.sessions.setPinned(s.id, pinned: true)
            #expect(try !reopened.sessions.discardIfExpired(s.id, days: 7, now: later))
            try env.sessions.setPinned(s.id, pinned: false)
            #expect(try reopened.sessions.discardIfExpired(s.id, days: 7, now: later))
            #expect(try env.sessions.list().isEmpty)
        }
    }

    @Test func promoteAndRetry() throws {
        try workspace { env, _ in
            let s = try env.sessions.create()
            let main = try env.projects.create(slug: "main", name: "Main").id
            let secondary = try env.projects.create(slug: "secondary", name: "Secondary").id
            let third = try env.projects.create(slug: "third", name: "Third").id
            try env.sessions.setProjects(s.id, projectIds: [main, secondary])
            let source = env.paths.resolveRelativeDataPath(s.path)
            let artifact = "artifacts/note.txt"
            try Data("test".utf8).write(to: source.appendingPathComponent(artifact))
            try Data("notes".utf8).write(to: source.appendingPathComponent("README.md"))
            let store = StreamSegmentStore(db: env.db, paths: env.paths)
            let first = try store.ensureActiveSegment(taskId: s.id)
            let jsonl = "{\"type\":\"session\",\"cwd\":\"\(source.path)\"}\n{\"text\":\"\(s.path)/\(artifact)\u{2028}\"}\n"
            try Data(jsonl.utf8).write(to: store.absoluteURL(for: first))
            try store.sealAndRotate(taskId: s.id, handoffNote: "remember", tokensBeforeRelay: 10)
            _ = try env.secrets.requestSlot(id: "private", title: "Private", taskId: s.id, purgeOnTaskDone: false)
            try env.db.executeScript("CREATE TRIGGER fail_copy BEFORE INSERT ON task_stream_segments BEGIN SELECT RAISE(ABORT,'fail'); END;")
            #expect(throws: (any Error).self) { try env.sessions.promote(s.id, title: "go", projectId: main, projectIds: [], useConfirmedReferences: true) }
            #expect(try env.tasks.listTasks().isEmpty)
            #expect(try FileManager.default.contentsOfDirectory(atPath: env.paths.tasksDir.path).isEmpty)
            #expect(try env.secrets.get(id: "private") != nil)
            #expect(try String(contentsOf: store.absoluteURL(for: first), encoding: .utf8) == jsonl)
            try env.db.execute("DROP TRIGGER fail_copy")
            let task = try env.sessions.promote(s.id, title: "go", projectId: main, projectIds: [main])
            #expect(try env.sessions.promote(s.id, title: "other", projectId: "", projectIds: []) == task)
            #expect(try env.tasks.listTasks().count == 1)
            #expect(try env.sessions.list().isEmpty)
            #expect(try env.secrets.get(id: "private") == nil)
            #expect(!FileManager.default.fileExists(atPath: source.path))
            let target = env.paths.resolveRelativeDataPath(task.path)
            #expect(try Data(contentsOf: target.appendingPathComponent(artifact)) == Data("test".utf8))
            #expect(try Data(contentsOf: target.appendingPathComponent("README.md")) == Data("notes".utf8))
            let migrated = try store.listSegments(taskId: task.id)
            try #require(migrated.count == 2)
            #expect(migrated[0].handoffNote == "remember")
            #expect(migrated[1].isActive)
            #expect(try String(contentsOf: store.absoluteURL(for: migrated[0]), encoding: .utf8) == jsonl.replacingOccurrences(of: s.path, with: task.path))
            #expect(try env.sessions.projectIds(for: task.id) == [secondary])
            try env.sessions.addProject(task.id, projectId: third)
            _ = try env.snapshots.rebuild(into: env.db)
            #expect(try env.sessions.projectIds(for: task.id) == [secondary, third])
            #expect(try env.sessions.promote(s.id, title: "again", projectId: "", projectIds: []).id == task.id)
            #expect(try env.db.foreignKeyCheck().isEmpty)
        }
    }

    @Test func postCommitExportFailureCanResume() throws {
        try workspace { env, root in
            let session = try env.sessions.create()
            let fm = FileManager.default
            let snapshots = env.paths.snapshotsDir
            let saved = root.appendingPathComponent("saved")
            try fm.moveItem(at: snapshots, to: saved)
            try Data([0]).write(to: snapshots)
            #expect(throws: (any Error).self) { try env.sessions.promote(session.id, title: "once", projectId: "", projectIds: []) }
            let source = env.paths.resolveRelativeDataPath(session.path)
            #expect(fm.fileExists(atPath: source.path))
            let committed = try #require(env.tasks.listTasks().first)
            try fm.removeItem(at: snapshots)
            try fm.moveItem(at: saved, to: snapshots)
            let reopened = try PiTaskEnvironment(paths: env.paths)
            try reopened.sessions.resumePendingCleanup()
            #expect(!fm.fileExists(atPath: source.path))
            try reopened.sessions.resumePendingCleanup()
            let retried = try reopened.sessions.promote(session.id, title: "twice", projectId: "", projectIds: [])
            #expect(retried == committed)
            #expect(try reopened.tasks.listTasks().count == 1)
            #expect(!fm.fileExists(atPath: source.path))
        }
    }

    @Test func linksCannotEscape() throws {
        try workspace { env, root in
            let fm = FileManager.default
            let s = try env.sessions.create()
            let dir = env.paths.resolveRelativeDataPath(s.path)
            let outside = root.appendingPathComponent("outside")
            try fm.createDirectory(at: outside, withIntermediateDirectories: false)
            let marker = outside.appendingPathComponent("keep")
            try Data([42]).write(to: marker)
            try fm.createSymbolicLink(at: dir.appendingPathComponent("README.md"), withDestinationURL: outside)
            #expect(throws: (any Error).self) { try env.sessions.promote(s.id, title: "go", projectId: "", projectIds: []) }
            let streams = StreamSegmentStore(db: env.db, paths: env.paths)
            let segment = try streams.ensureActiveSegment(taskId: s.id)
            try fm.createSymbolicLink(at: streams.absoluteURL(for: segment), withDestinationURL: marker)
            #expect(throws: (any Error).self) { try streams.ensureActiveSegment(taskId: s.id) }
            try env.sessions.discard(s.id)
            #expect(try streams.listSegments(taskId: s.id).isEmpty)
            #expect(try Data(contentsOf: marker) == Data([42]))

            // Toolchain/build symlinks inside subdirectories (e.g. `sdk/platform-tools`, `.venv`) promote verbatim without following or deleting targets
            let withSdkLink = try env.sessions.create()
            let sdkDir = env.paths.resolveRelativeDataPath(withSdkLink.path).appendingPathComponent("sdk", isDirectory: true)
            try fm.createDirectory(at: sdkDir, withIntermediateDirectories: true)
            try fm.createSymbolicLink(at: sdkDir.appendingPathComponent("platform-tools"), withDestinationURL: outside)
            let promoted = try env.sessions.promote(withSdkLink.id, title: "Promoted with SDK link", projectId: "", projectIds: [])
            let promotedLink = env.paths.resolveRelativeDataPath(promoted.path).appendingPathComponent("sdk/platform-tools")
            let destPath = try fm.destinationOfSymbolicLink(atPath: promotedLink.path)
            #expect(destPath == outside.path)
            #expect(try Data(contentsOf: marker) == Data([42]))

            let second = try env.sessions.create()
            let parent = env.paths.resolveRelativeDataPath("sessions/temporary")
            try fm.moveItem(at: parent, to: root.appendingPathComponent("moved"))
            try fm.createSymbolicLink(at: parent, withDestinationURL: outside)
            #expect(throws: (any Error).self) { try env.sessions.discard(second.id) }
            #expect(try env.sessions.contains(second.id))
            #expect(try Data(contentsOf: marker) == Data([42]))
        }
    }

    @Test func confirmedReferencesAndRegisteredDirectories() throws {
        try workspace { env, _ in
            let project = try env.projects.create(slug: "sample", name: "Sample")
            let s = try env.sessions.create()
            try env.sessions.addProject(s.id, projectId: project.id)
            let task = try env.sessions.promote(s.id, title: "go", projectId: "", projectIds: [], useConfirmedReferences: true)
            #expect(try env.sessions.projectIds(for: task.id).isEmpty)
            let other = try env.sessions.create()
            let dir = env.paths.resolveRelativeDataPath(other.path + "/artifacts")
            _ = try env.projects.addRepository(to: project.id, slug: "nested", path: dir.path)
            #expect(throws: (any Error).self) { try env.sessions.discard(other.id) }
            #expect(try env.sessions.contains(other.id))
            #expect(FileManager.default.fileExists(atPath: dir.path))
        }
    }

    @Test func composerReferencesMatchAtCursorAndStayInWorkspace() throws {
        try workspace { env, root in
            let text = "📝请看@报表 后续"
            let range = (text as NSString).range(of: "@报表")
            let match = try #require(ComposerReference.query(in: text, selection: NSRange(location: NSMaxRange(range), length: 0)))
            #expect(match.0 == range && match.1 == "报表")
            #expect(ComposerReference.query(in: "a@b", selection: NSRange(location: 3, length: 0)) == nil)
            let task = try env.tasks.createTask(title: "报表")
            let project = try env.projects.create(slug: "demo", name: "报表项目", aliases: ["charts"])
            let dir = env.paths.resolveRelativeDataPath(task.path)
            try Data().write(to: dir.appendingPathComponent("报表.md"))
            try Data().write(to: dir.appendingPathComponent(".secret"))
            try FileManager.default.createSymbolicLink(at: dir.appendingPathComponent("outside"), withDestinationURL: root)
            let files = ComposerReference.files(in: dir)
            #expect(files.contains("报表.md"))
            #expect(!files.contains { $0.contains("outside") || $0.contains(".secret") })
            let hits = ComposerReference.suggestions(query: "报表", projects: [project], recent: [], tasks: [task], files: files)
            try #require(hits.map(\.kind) == [.project, .task, .file])
            #expect(hits[1].token.contains(task.id) && hits[2].token.contains("./报表.md"))
            #expect(ComposerReference.suggestions(query: "项目charts", projects: [project], recent: [], tasks: [task], files: files).count == 1)
            let direct = ComposerReference.fileReference(name: "报表.md", relativePath: "artifacts/报表.md")
            #expect(direct.token == "@file[报表.md](./artifacts/报表.md) ")
            #expect(ComposerReference.appending(direct.token, to: "") == "@file[报表.md](./artifacts/报表.md) ")
            #expect(ComposerReference.appending(direct.token, to: "请看") == "请看 @file[报表.md](./artifacts/报表.md) ")
            #expect(ComposerReference.appending(direct.token, to: "请看\n") == "请看\n@file[报表.md](./artifacts/报表.md) ")
        }
    }

    @Test func legacyV5AndInitialModelSurviveRestore() throws {
        try workspace { env, _ in
            let original = try env.tasks.createTask(title: "old")
            try env.db.execute("ALTER TABLE tasks DROP COLUMN launch_json;")
            try env.db.execute("PRAGMA user_version = 5;")
            try PiTaskSchema.initialize(env.db)
            try PiTaskSchema.initialize(env.db)
            #expect(try env.db.userVersion() == PiTaskSchema.currentVersion)
            #expect(try env.tasks.requireTask(original.id).launch == nil)
            let options = TaskLaunchOptions(provider: "example", model: "test/model", thinking: "high")
            let sub = try env.tasks.createTask(title: "new", parentId: original.id, launch: options)
            #expect(throws: PiTaskError.self) { try env.tasks.createTask(title: "bad", launch: .init(model: "partial")) }
            _ = try env.snapshots.rebuild(into: env.db)
            #expect(try env.tasks.requireTask(sub.id).launch == options)
            let store = StreamSegmentStore(db: env.db, paths: env.paths)
            let segment = try store.ensureActiveSegment(taskId: sub.id)
            #expect(try store.startupArguments(for: segment) == ["--provider", "example", "--model", "test/model", "--thinking", "high"])
            try Data("{}\n".utf8).write(to: store.absoluteURL(for: segment))
            #expect(try store.startupArguments(for: segment).isEmpty)
        }
    }

    @Test func legacyV4KeepsTaskStreams() throws {
        try workspace { env, _ in
            let legacy = try env.tasks.createTask(id: "S-existing", title: "existing")
            let store = StreamSegmentStore(db: env.db, paths: env.paths)
            let before = try store.ensureActiveSegment(taskId: legacy.id)
            try env.db.executeScript("""
                DROP TRIGGER prevent_session_collision;
                DROP TABLE session_stream_segments;
                DROP TABLE temporary_sessions;
                DROP TABLE session_cleanup;
                DROP INDEX idx_tasks_source_session;
                ALTER TABLE tasks DROP COLUMN source_session_id;
                ALTER TABLE tasks DROP COLUMN project_ids_json;
                PRAGMA user_version = 4;
                """)
            try PiTaskSchema.initialize(env.db)
            #expect(try env.db.userVersion() == PiTaskSchema.currentVersion)
            #expect(try store.ensureActiveSegment(taskId: legacy.id) == before)
            let session = try env.sessions.create()
            try store.ensureActiveSegment(taskId: session.id)
            try env.sessions.discard(session.id)
            #expect(try store.activeSegment(taskId: legacy.id) == before)
            #expect(try env.db.foreignKeyCheck().isEmpty)
        }
    }
}
