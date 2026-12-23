import Foundation
import Testing
@testable import PiTaskCore

@Suite("Workspace integrity")
struct SnapshotIntegrityTests {
    private func workspace(_ run: (PiTaskEnvironment, URL) throws -> Void) throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let env = try PiTaskEnvironment(paths: .init(dataDir: root.appendingPathComponent("data"),
                                                    appSupportDir: root.appendingPathComponent("runtime")))
        _ = try env.initializeWorkspace()
        try run(env, root)
    }

    @Test func startupLeavesImportedSnapshotsUntouched() throws {
        try workspace { env, root in
            let task = try env.tasks.createTask(title: "Original")
            let list = try env.lists.createList(taskId: task.id, key: "a", title: "A", fields: ["x": .init(type: .text)])
            _ = try SchedulerEngine(env: env).createJob(title: "Original", shellCommand: "true")
            _ = try env.todos.add(title: "Remember")
            let other = try PiTaskEnvironment(paths: .init(dataDir: env.paths.dataDir,
                                                           appSupportDir: root.appendingPathComponent("new")))
            _ = try other.initializeWorkspace()
            #expect(try other.tasks.listTasks().isEmpty)
            #expect(throws: PiTaskError.self) { try other.tasks.createTask(title: "Too soon") }
            #expect(throws: PiTaskError.self) {
                try SchedulerEngine(env: other).createJob(title: "Too soon", shellCommand: "true")
            }
            #expect(throws: PiTaskError.self) { try other.todos.add(title: "Too soon") }
            let report = try other.snapshots.rebuild(into: other.db)
            #expect(report.tasks == 1 && report.lists == 1 && report.jobs == 1)
            #expect(try other.lists.getList(id: list.id) == list)
            #expect(try other.todos.list().map(\.title) == ["Remember"])
        }
    }

    @Test func restoreKeepsLocalRecordsAndReplacesBusinessState() throws {
        try workspace { env, _ in
            let parent = try env.tasks.createTask(title: "Parent")
            let task = try env.tasks.createTask(title: "Child", parentId: parent.id)
            let segments = StreamSegmentStore(db: env.db, paths: env.paths)
            let next = try segments.sealAndRotate(taskId: task.id, handoffNote: "handoff")
            let job = try SchedulerEngine(env: env).createJob(title: "Job", shellCommand: "true", taskId: task.id)
            try env.db.execute("INSERT INTO job_runs(job_id, status, summary, started_at, created_at) VALUES (?, 'ok', '', '', '')",
                               bindings: [.text(job.id)])
            try env.db.execute("UPDATE tasks SET title = 'changed', needs_review = 1 WHERE id = ?", bindings: [.text(task.id)])
            try env.db.execute("UPDATE jobs SET title = 'changed'")
            for _ in 0..<2 {
                _ = try env.snapshots.rebuild(into: env.db)
                #expect(try env.tasks.requireTask(task.id).title == task.title)
                #expect(try env.tasks.requireTask(task.id).needsReview)
                #expect(try segments.activeSegment(taskId: task.id)?.id == next.id)
                #expect(try segments.listSegments(taskId: task.id).first?.handoffNote == "handoff")
                #expect(try env.db.query("SELECT * FROM job_runs").count == 1)
                #expect(try SchedulerEngine(env: env).requireJob(job.id).title == job.title)
                #expect(try env.db.foreignKeyCheck().isEmpty)
            }
        }
    }

    @Test func malformedAndMissingSnapshotsFailWithoutLosingRows() throws {
        try workspace { env, _ in
            let task = try env.tasks.createTask(title: "Keep")
            let url = env.paths.snapshotsDir.appendingPathComponent("tasks.json")
            var file = try CanonicalJSON.decode(SnapshotEnvelope<TaskSnapshotItem>.self, from: url)
            try FileManager.default.removeItem(at: url)
            #expect(throws: PiTaskError.self) { try env.snapshots.rebuild(into: env.db) }
            file.items += file.items
            try CanonicalJSON.atomicWrite(file, to: url)
            #expect(throws: PiTaskError.self) { try env.snapshots.rebuild(into: env.db) }
            file.items.removeLast()
            file.schemaVersion = 99
            try CanonicalJSON.atomicWrite(file, to: url)
            #expect(throws: PiTaskError.self) { try env.snapshots.rebuild(into: env.db) }
            file.schemaVersion = 1
            file.items[0].path = "tasks/active/../outside"
            try CanonicalJSON.atomicWrite(file, to: url)
            #expect(throws: PiTaskError.self) { try env.snapshots.rebuild(into: env.db) }
            #expect(try env.tasks.requireTask(task.id) == task)
        }
    }

    @Test func changesOnlyPublishOneListAndBriefCountsActiveRecords() throws {
        try workspace { env, _ in
            let task = try env.tasks.createTask(title: "Lists")
            let a = try env.lists.createList(taskId: task.id, key: "a", title: "A", fields: ["x": .init(type: .text)])
            let b = try env.lists.createList(taskId: task.id, key: "b", title: "B", fields: ["x": .init(type: .text)])
            let url = env.paths.listSnapshotsDir.appendingPathComponent("\(b.id).json")
            let stamp = Date(timeIntervalSince1970: 1_700_000_000)
            try FileManager.default.setAttributes([.modificationDate: stamp], ofItemAtPath: url.path)
            let original = try FileManager.default.attributesOfItem(atPath: url.path)[.modificationDate] as? Date
            #expect(original == stamp)
            let row = try env.lists.upsertItem(listId: a.id, data: ["x": .string("value")])
            #expect(try env.briefBuilder.build(taskId: task.id).activeLists.map(\.activeRecordCount) == [1, 0])
            try env.lists.archiveItem(listId: a.id, recordId: row.id)
            #expect(try env.briefBuilder.build(taskId: task.id).activeLists.map(\.activeRecordCount) == [0, 0])
            #expect(try FileManager.default.attributesOfItem(atPath: url.path)[.modificationDate] as? Date == original)
            #expect(try env.snapshots.rebuild(into: env.db).listRecords == 1)
        }
    }

    @Test func failedScaffoldOrCommitDoesNotLeaveAChangedTask() throws {
        try workspace { env, _ in
            let fm = FileManager.default
            let path = env.paths.resolveRelativeDataPath("tasks/T-NEW")
            try Data("existing".utf8).write(to: path)
            #expect(throws: PiTaskError.self) { try env.tasks.createTask(id: "T-NEW", title: "Blocked") }
            #expect(try env.tasks.getTask("T-NEW") == nil)
            #expect(try Data(contentsOf: path) == Data("existing".utf8))

            let task = try env.tasks.createTask(title: "迁移_%")
            let child = try env.tasks.createTask(title: "Nested", parentId: task.id)
            let source = env.paths.resolveRelativeDataPath(child.path)
            // Fail only when COMMIT checks deferred foreign keys, after the rename.
            try env.db.executeScript("""
                CREATE TABLE reject_commit (
                    id TEXT REFERENCES tasks(id) DEFERRABLE INITIALLY DEFERRED
                );
                CREATE TRIGGER force_rollback AFTER UPDATE OF status ON tasks
                BEGIN INSERT INTO reject_commit VALUES ('missing-task'); END;
                """)
            #expect(throws: PiTaskError.self) { try env.tasks.updateTask(task.id, status: .done) }
            #expect(try env.tasks.requireTask(task.id) == task)
            #expect(try env.db.query("SELECT * FROM pending_snapshot_exports").isEmpty)
            #expect(try env.tasks.requireTask(child.id) == child)
            #expect(fm.fileExists(atPath: source.path))
            try env.db.execute("DROP TRIGGER force_rollback")
            let done = try env.tasks.updateTask(task.id, status: .done)
            let nested = try env.tasks.requireTask(child.id)
            #expect(done.path == "tasks/\(task.id)")
            #expect(nested.path == "tasks/\(child.id)")
            #expect(fm.fileExists(atPath: env.paths.resolveRelativeDataPath(nested.path).path))
        }
    }

    @Test func startupRetriesOnlyUnpublishedFilesAndProtectsCommittedRows() throws {
        try workspace { env, _ in
            let fm = FileManager.default
            let task = try env.tasks.createTask(title: "Old")
            let list = try env.lists.createList(taskId: task.id, key: "a", title: "A", fields: ["x": .init(type: .text)])
            let tasks = env.paths.snapshotsDir.appendingPathComponent("tasks.json")
            let rows = env.paths.listSnapshotsDir.appendingPathComponent("\(list.id).json")
            let previous = try Data(contentsOf: tasks)
            // Directories occupying the two filenames force rename failures
            // even under privileged test runners.
            for url in [tasks, rows] {
                try fm.removeItem(at: url)
                try fm.createDirectory(at: url, withIntermediateDirectories: false)
            }
            for title in ["New", "Latest"] {
                #expect(throws: PiTaskError.self) { try env.tasks.updateTask(task.id, title: title) }
            }
            #expect(throws: PiTaskError.self) { try env.lists.upsertItem(listId: list.id, data: ["x": .string("Saved")]) }
            #expect(try env.db.query("SELECT * FROM pending_snapshot_exports").count == 2)
            try fm.removeItem(at: tasks)
            try previous.write(to: tasks)
            #expect(throws: PiTaskError.self) { try env.snapshots.rebuild(into: env.db) }
            let reopened = try PiTaskEnvironment(paths: env.paths)
            #expect(throws: PiTaskError.self) { try reopened.initializeWorkspace() }
            let restored = try CanonicalJSON.decode(SnapshotEnvelope<TaskSnapshotItem>.self, from: tasks)
            #expect(restored.items.first?.title == "Latest")
            #expect(try reopened.db.query("SELECT * FROM pending_snapshot_exports").count == 1)
            try fm.removeItem(at: rows)
            _ = try reopened.initializeWorkspace()
            #expect(try reopened.db.query("SELECT * FROM pending_snapshot_exports").isEmpty)
            #expect(try reopened.snapshots.rebuild(into: reopened.db).listRecords == 1)
            #expect(try reopened.tasks.requireTask(task.id).title == "Latest")
        }
    }

    @Test func recoveryDoesNotPublishIntoADifferentWorkspace() throws {
        try workspace { env, root in
            let task = try env.tasks.createTask(title: "Before")
            // Simulate a process exiting between the business COMMIT and export.
            try env.db.inTransaction {
                try env.db.execute("UPDATE tasks SET title = 'After'")
                try env.snapshots.markPending(.tasks, in: env.db)
            }
            let otherDir = root.appendingPathComponent("independent")
            let unrelated = try PiTaskEnvironment(paths: .init(dataDir: otherDir, appSupportDir: root.appendingPathComponent("other")))
            _ = try unrelated.initializeWorkspace()
            let otherURL = unrelated.paths.snapshotsDir.appendingPathComponent("tasks.json")
            let original = try Data(contentsOf: otherURL)
            let alternate = try PiTaskEnvironment(paths: .init(dataDir: otherDir, appSupportDir: env.paths.appSupportDir))
            _ = try alternate.initializeWorkspace()
            #expect(try Data(contentsOf: otherURL) == original)
            let writer = try PiTaskEnvironment(paths: env.paths)
            _ = try writer.initializeWorkspace()
            #expect(try writer.db.query("SELECT * FROM pending_snapshot_exports").isEmpty)
            _ = try writer.snapshots.rebuild(into: writer.db)
            #expect(try writer.tasks.requireTask(task.id).title == "After")
        }
    }

    @Test func sqlitePreservesEmbeddedNulAndEmptyBlob() throws {
        try workspace { env, _ in
            let value = "foo\0世界"
            let row = try #require(env.db.query("SELECT ? AS text, ? AS bytes", bindings: [.text(value), .blob(Data())]).first)
            #expect(try row.string("text") == value)
            #expect(row.value("bytes") == .blob(Data()))
        }
    }
}
