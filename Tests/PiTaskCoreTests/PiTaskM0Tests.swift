import Foundation
import Testing
@testable import PiTaskCore

@Suite("PiTask Stage M0 Core Tests")
struct PiTaskM0Tests {
    private func makeTempEnv() throws -> (PiTaskEnvironment, URL) {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("pitask-tests-\(UUID().uuidString.lowercased())", isDirectory: true)
        let dataDir = root.appendingPathComponent("data", isDirectory: true)
        let appSupportDir = root.appendingPathComponent("app-support", isDirectory: true)
        let paths = PiTaskPaths(dataDir: dataDir, appSupportDir: appSupportDir)
        let env = try PiTaskEnvironment(paths: paths, initializeStorage: true)
        _ = try env.initializeWorkspace()
        return (env, root)
    }

    @Test("Project supports 0..N repositories without requiring Git")
    func projectZeroToManyRepos() throws {
        let (env, root) = try makeTempEnv()
        defer { try? FileManager.default.removeItem(at: root) }

        let noRepoProj = try env.projects.create(slug: "research-ops", name: "Research Ops")
        #expect(noRepoProj.repositories.isEmpty)

        let multiRepoProj = try env.projects.create(slug: "commerce", name: "Commerce Platform")
        let plainDir = root.appendingPathComponent("plain-folder", isDirectory: true)
        try FileManager.default.createDirectory(at: plainDir, withIntermediateDirectories: true)

        let updated = try env.projects.addRepository(to: multiRepoProj.slug, slug: "api", name: "API Server", path: plainDir.path)
        let updated2 = try env.projects.addRepository(to: updated.slug, slug: "web", name: "Web Client", path: root.path)
        #expect(updated2.repositories.count == 2)
        #expect(try env.projects.require("commerce").repositories.map(\.slug) == ["api", "web"])
    }

    @Test("Task & subtask English directory scaffolding and status relocation")
    func taskDirectoryScaffoldingAndRelocation() throws {
        let (env, root) = try makeTempEnv()
        defer { try? FileManager.default.removeItem(at: root) }

        let parent = try env.tasks.createTask(id: "T-100", title: "Refactor Auth / API", status: .active, goal: "Clean up auth flow")
        #expect(parent.path == "tasks/active/T-100-Refactor-Auth-API")
        let parentDir = env.paths.resolveRelativeDataPath(parent.path)
        #expect(FileManager.default.fileExists(atPath: parentDir.appendingPathComponent("README.md").path))
        #expect(FileManager.default.fileExists(atPath: parentDir.appendingPathComponent("artifacts").path))

        let child = try env.tasks.createTask(title: "Token Refresh", parentId: parent.id, status: .todo)
        #expect(child.id == "T-100.1")
        #expect(child.path == "tasks/active/T-100-Refactor-Auth-API/subtasks/T-100.1-Token-Refresh")
        let childDir = env.paths.resolveRelativeDataPath(child.path)
        #expect(FileManager.default.fileExists(atPath: childDir.appendingPathComponent("README.md").path))

        // Transition parent to archived -> root directory moves & child relative path updates
        let archived = try env.tasks.updateTask(parent.id, status: .archived, archiveNote: "Shipped v2")
        #expect(archived.path == "tasks/archived/T-100-Refactor-Auth-API")
        #expect(FileManager.default.fileExists(atPath: env.paths.resolveRelativeDataPath(archived.path).path))
        let updatedChild = try env.tasks.requireTask(child.id)
        #expect(updatedChild.path == "tasks/archived/T-100-Refactor-Auth-API/subtasks/T-100.1-Token-Refresh")
        #expect(FileManager.default.fileExists(atPath: env.paths.resolveRelativeDataPath(updatedChild.path).path))
    }

    @Test("Milestone DAG cycle detection and ready/blockedBy computation")
    func milestoneDAGCycleAndReady() throws {
        let (env, root) = try makeTempEnv()
        defer { try? FileManager.default.removeItem(at: root) }

        let task = try env.tasks.createTask(id: "T-DAG", title: "DAG Task")
        let m1 = try env.tasks.addMilestone(taskId: task.id, id: "M-1", title: "Foundation")
        let m2 = try env.tasks.addMilestone(taskId: task.id, id: "M-2", title: "Core", dependsOn: ["M-1"])
        let m3 = try env.tasks.addMilestone(taskId: task.id, id: "M-3", title: "Polish", dependsOn: ["M-2"])

        #expect(m1.ready == true)
        #expect(m2.ready == false)
        #expect(m2.blockedBy == ["M-1"])
        #expect(m3.blockedBy == ["M-2"])

        // Cycle M-1 -> M-3 must be rejected
        #expect(throws: PiTaskError.self) {
            try env.tasks.addMilestoneDependency(taskId: task.id, milestoneId: "M-1", dependsOnId: "M-3")
        }

        // Completing M-1 makes M-2 ready while M-3 stays blocked by M-2
        _ = try env.tasks.updateMilestone(taskId: task.id, id: "M-1", status: .done)
        let list = try env.tasks.listMilestones(taskId: task.id)
        let byId = Dictionary(uniqueKeysWithValues: list.map { ($0.id, $0) })
        #expect(byId["M-2"]?.ready == true)
        #expect(byId["M-2"]?.blockedBy.isEmpty == true)
        #expect(byId["M-3"]?.ready == false)
        #expect(byId["M-3"]?.blockedBy == ["M-2"])
    }

    @Test("Inbox ref idempotent deduplication")
    func inboxRefDeduplication() throws {
        let (env, root) = try makeTempEnv()
        defer { try? FileManager.default.removeItem(at: root) }

        let task = try env.tasks.createTask(id: "T-INBOX", title: "Monitor")
        let first = try env.tasks.sendInbox(toTaskId: task.id, kind: .alert, summary: "CPU 91%", ref: "alert:cpu", level: .warn)
        #expect(first.deduplicated == false)

        let second = try env.tasks.sendInbox(toTaskId: task.id, kind: .alert, summary: "CPU 96%", ref: "alert:cpu", level: .error)
        #expect(second.deduplicated == true)
        #expect(second.message.id == first.message.id)
        #expect(second.message.summary == "CPU 96%")
        #expect(second.message.level == .error)
        #expect(try env.tasks.listInbox(taskId: task.id, state: .unread).count == 1)

        // After acking, same ref creates a fresh unread record
        _ = try env.tasks.ackInbox(id: first.message.id)
        let third = try env.tasks.sendInbox(toTaskId: task.id, kind: .alert, summary: "CPU 93% again", ref: "alert:cpu", level: .warn)
        #expect(third.deduplicated == false)
        #expect(third.message.id != first.message.id)
    }

    @Test("Inbox batch ack and ack-all unread")
    func inboxBatchAckAndAckAll() throws {
        let (env, root) = try makeTempEnv()
        defer { try? FileManager.default.removeItem(at: root) }

        let task = try env.tasks.createTask(id: "T-BATCH", title: "Batch Inbox Test")
        let m1 = try env.tasks.sendInbox(toTaskId: task.id, kind: .report, summary: "Report 1").message
        let m2 = try env.tasks.sendInbox(toTaskId: task.id, kind: .report, summary: "Report 2").message
        let m3 = try env.tasks.sendInbox(toTaskId: task.id, kind: .alert, summary: "Alert 3", level: .warn).message
        let m4 = try env.tasks.sendInbox(toTaskId: task.id, kind: .milestone, summary: "Milestone 4").message

        // Batch ack m1 and m2 (with duplicate ID to verify deduplication)
        let batchRes = try env.tasks.ackInboxBatch(ids: [m1.id, m2.id, m1.id])
        #expect(batchRes.ackedCount == 2)
        #expect(batchRes.ackedIds == [m1.id, m2.id])
        #expect(batchRes.messages.allSatisfy { $0.state == .acked })

        // m3 and m4 remain unread
        let remainingUnread = try env.tasks.listInbox(taskId: task.id, state: .unread)
        #expect(remainingUnread.count == 2)

        // Ack all remaining unread in one call
        let allRes = try env.tasks.ackAllUnreadInbox(taskId: task.id)
        #expect(allRes.ackedCount == 2)
        #expect(Set(allRes.ackedIds) == Set([m3.id, m4.id]))
        #expect(try env.tasks.listInbox(taskId: task.id, state: .unread).isEmpty)

        // Idempotent when called again with no unread items
        let emptyRes = try env.tasks.ackAllUnreadInbox(taskId: task.id)
        #expect(emptyRes.ackedCount == 0)
        #expect(emptyRes.ackedIds.isEmpty)
    }

    @Test("Structured list field type validation and group-by stats")
    func structuredListValidationAndStats() throws {
        let (env, root) = try makeTempEnv()
        defer { try? FileManager.default.removeItem(at: root) }

        let task = try env.tasks.createTask(id: "T-LIST", title: "API Migration")
        let list = try env.lists.createList(
            taskId: task.id,
            key: "endpoints",
            title: "Endpoints",
            fields: [
                "path": ListFieldDefinition(type: .text, required: true),
                "status": ListFieldDefinition(type: .select, required: true, options: ["todo", "done"]),
                "latency_ms": ListFieldDefinition(type: .number),
                "verified": ListFieldDefinition(type: .bool),
                "due": ListFieldDefinition(type: .date),
                "doc": ListFieldDefinition(type: .link),
            ]
        )

        // Valid insert
        _ = try env.lists.upsertItem(listId: list.id, data: [
            "path": .string("/v1/orders"),
            "status": .string("done"),
            "latency_ms": .number(42),
            "verified": .bool(true),
            "due": .string("2026-12-31"),
            "doc": .string("https://example.com/orders"),
        ])
        _ = try env.lists.upsertItem(listId: list.id, data: [
            "path": .string("/v1/users"),
            "status": .string("todo"),
        ])

        // Invalid select option
        #expect(throws: PiTaskError.self) {
            try env.lists.upsertItem(listId: list.id, data: [
                "path": .string("/v1/bad"),
                "status": .string("invalid_opt"),
            ])
        }
        // Invalid number type
        #expect(throws: PiTaskError.self) {
            try env.lists.upsertItem(listId: list.id, data: [
                "path": .string("/v1/bad2"),
                "status": .string("todo"),
                "latency_ms": .string("not-a-number"),
            ])
        }
        // Unknown field
        #expect(throws: PiTaskError.self) {
            try env.lists.upsertItem(listId: list.id, data: [
                "path": .string("/v1/bad3"),
                "status": .string("todo"),
                "extra": .string("nope"),
            ])
        }

        let stats = try env.lists.stats(listId: list.id, groupBy: "status")
        #expect(stats.totalActive == 2)
        #expect(stats.counts["done"] == 1)
        #expect(stats.counts["todo"] == 1)
    }

    @Test("Snapshot export and SQLite rebuild round-trip consistency")
    func snapshotRebuildRoundTrip() throws {
        let (env, root) = try makeTempEnv()
        defer { try? FileManager.default.removeItem(at: root) }

        let parent = try env.tasks.createTask(id: "T-R1", title: "Parent")
        let child = try env.tasks.createTask(id: "T-R1.1", title: "Child", parentId: parent.id)
        _ = try env.tasks.addMilestone(taskId: parent.id, id: "M-1", title: "Step 1")
        _ = try env.tasks.addMilestone(taskId: parent.id, id: "M-2", title: "Step 2", dependsOn: ["M-1"])
        _ = try env.tasks.addCheckpoint(taskId: parent.id, summary: "Halfway", level: .ok, pct: 50)
        _ = try env.tasks.sendInbox(toTaskId: parent.id, fromTaskId: child.id, kind: .report, summary: "Child ready", ref: "r1")
        _ = try env.todos.add(title: "Review PR", taskId: parent.id)
        let list = try env.lists.createList(
            taskId: parent.id,
            key: "items",
            title: "Items",
            fields: ["name": ListFieldDefinition(type: .text, required: true)]
        )
        _ = try env.lists.upsertItem(listId: list.id, data: ["name": .string("Alpha")])

        // Destroy SQLite file completely and rebuild from snapshots/
        env.db.close()
        try FileManager.default.removeItem(at: env.paths.sqliteFile)
        try? FileManager.default.removeItem(atPath: env.paths.sqliteFile.path + "-wal")
        try? FileManager.default.removeItem(atPath: env.paths.sqliteFile.path + "-shm")

        let rebuiltEnv = try PiTaskEnvironment(paths: env.paths, initializeStorage: false)
        let report = try rebuiltEnv.snapshots.rebuild(into: rebuiltEnv.db)
        #expect(report.tasks == 2)
        #expect(report.milestones == 2)
        #expect(report.checkpoints == 1)
        #expect(report.inbox == 1)
        #expect(report.todos == 1)
        #expect(report.lists == 1)
        #expect(report.listRecords == 1)

        let rebuiltMilestones = try rebuiltEnv.tasks.listMilestones(taskId: parent.id)
        #expect(rebuiltMilestones.first(where: { $0.id == "M-2" })?.dependsOn == ["M-1"])
        let rebuiltItems = try rebuiltEnv.lists.listItems(listId: list.id)
        #expect(rebuiltItems.count == 1)
        #expect(rebuiltItems.first?.data["name"] == .string("Alpha"))
    }

    @Test("Secret TTL expiration, purgeOnTaskDone, AI-safe summary, and exec output redaction")
    func secretLifecycleAndRedaction() throws {
        let (env, root) = try makeTempEnv()
        defer { try? FileManager.default.removeItem(at: root) }

        let proj = try env.projects.create(slug: "pay", name: "Payments")
        let task = try env.tasks.createTask(id: "T-SEC", title: "Verify Stripe", projectId: proj.id)

        let baseTime = Date(timeIntervalSince1970: 1_760_000_000)
        let slot = try env.secrets.requestSlot(
            id: "stripe-test",
            title: "Stripe Test Key",
            kind: .env,
            scope: .task,
            taskId: task.id,
            projectId: proj.id,
            purgeOnTaskDone: true,
            fields: [
                EphemeralConfigField(key: "STRIPE_SECRET_KEY", label: "Secret", sensitive: true, required: true),
                EphemeralConfigField(key: "PUBLIC_MODE", label: "Mode", sensitive: false, required: false, defaultValue: "sandbox"),
            ],
            ttlSeconds: 120,
            now: baseTime
        )
        #expect(slot.status == .pending)

        let secretVal = "sk_test_998877665544332211_secret"
        let readySlot = try env.secrets.saveHumanInput(
            id: "stripe-test",
            values: ["STRIPE_SECRET_KEY": secretVal, "PUBLIC_MODE": "sandbox"],
            now: baseTime
        )
        #expect(readySlot.status == .ready)

        // Verify AI-safe summary NEVER contains plaintext value
        let summaryData = try CanonicalJSON.encodePretty(readySlot.aiSafeSummary(asOf: baseTime))
        let summaryText = String(data: summaryData, encoding: .utf8) ?? ""
        #expect(!summaryText.contains(secretVal))

        // Verify TaskBrief includes secret summary without plaintext
        let brief = try env.briefBuilder.build(taskId: task.id, now: baseTime)
        #expect(brief.availableSecrets.count == 1)
        let briefJson = String(data: try CanonicalJSON.encodePretty(brief), encoding: .utf8) ?? ""
        #expect(!briefJson.contains(secretVal))

        // Verify SecretExecutor injects env, creates & cleans --env-file-var, and redacts raw + base64 leaks
        let b64 = Data(secretVal.utf8).base64EncodedString()
        let execResult = try env.secretExecutor.execute(
            slotId: "stripe-test",
            command: [
                "/bin/sh", "-c",
                "echo RAW=$STRIPE_SECRET_KEY MODE=$PUBLIC_MODE B64=\(b64) ENVFILE=$MY_ENV_FILE; test -f \"$MY_ENV_FILE\"",
            ],
            envFileVar: "MY_ENV_FILE",
            redactOutput: true,
            now: baseTime
        )
        #expect(execResult.exitCode == 0)
        #expect(!execResult.stdout.contains(secretVal))
        #expect(!execResult.stdout.contains(b64))
        #expect(execResult.stdout.contains("RAW=[REDACTED:STRIPE_SECRET_KEY]"))
        #expect(execResult.stdout.contains("B64=[REDACTED:STRIPE_SECRET_KEY]"))
        #expect(execResult.stdout.contains("MODE=sandbox"))
        #expect(execResult.redactedCount >= 2)

        // Verify temp env file was deleted on exit
        let tmpContents = (try? FileManager.default.contentsOfDirectory(atPath: env.paths.tmpDir.path)) ?? []
        #expect(tmpContents.isEmpty)

        // Verify TTL expiration purges the slot when queried past expiresAt
        let expiredCheck = try env.secrets.get(id: "stripe-test", now: baseTime.addingTimeInterval(180))
        #expect(expiredCheck == nil)

        // Verify purgeOnTaskDone destroys slot immediately when task completes
        _ = try env.secrets.requestSlot(
            id: "task-burn",
            title: "Burn on done",
            scope: .task,
            taskId: task.id,
            purgeOnTaskDone: true,
            fields: [EphemeralConfigField(key: "TOKEN")],
            ttlSeconds: 3600
        )
        #expect(try env.secrets.get(id: "task-burn") != nil)
        _ = try env.tasks.updateTask(task.id, status: .done)
        #expect(try env.secrets.get(id: "task-burn") == nil)
    }

    @Test("Managed live log stream creation, incremental tail, and cleanup")
    func managedLiveLogStreams() throws {
        let (env, root) = try makeTempEnv()
        defer { try? FileManager.default.removeItem(at: root) }

        let task = try env.tasks.createTask(id: "T-MIG", title: "Data Migration")
        let stream = try env.logs.create(
            taskId: task.id,
            title: "Batch Backfill",
            command: "php artisan migrate:backfill"
        )
        #expect(stream.status == .active)
        #expect(FileManager.default.fileExists(atPath: stream.filePath))
        #expect(stream.filePath.hasPrefix(env.paths.logsDir.path))

        // Simulate script appending lines over time
        let url = URL(fileURLWithPath: stream.filePath)
        try "line 1: id=1001 ok\nline 2: id=1002 ok\n".write(to: url, atomically: false, encoding: .utf8)

        let firstRead = LogStreamStore.readIncremental(filePath: stream.filePath, fromOffset: nil)
        #expect(firstRead.resetBuffer == true)
        #expect(firstRead.appendedText.contains("id=1001"))
        #expect(firstRead.newOffset > 0)

        // Append more output and verify incremental delta only
        let handle = try FileHandle(forWritingTo: url)
        try handle.seekToEnd()
        handle.write(Data("line 3: id=1003 ok\n".utf8))
        try handle.close()

        let delta = LogStreamStore.readIncremental(filePath: stream.filePath, fromOffset: firstRead.newOffset)
        #expect(delta.resetBuffer == false)
        #expect(delta.appendedText == "line 3: id=1003 ok\n")

        // Tail last 2 lines
        let tail = try env.logs.tail(id: stream.id, lines: 2)
        #expect(tail.lineCount == 2)
        #expect(!tail.content.contains("id=1001"))
        #expect(tail.content.contains("id=1003"))

        // Update status and delete cleans up physical log file
        let withLivePid = try env.logs.update(id: stream.id, pid: getpid())
        #expect(withLivePid.processAlive == true)
        #expect((withLivePid.fileSizeBytes ?? 0) > 0)

        let finished = try env.logs.update(id: stream.id, status: .finished)
        #expect(finished.status == .finished)
        #expect(finished.finishedAt != nil)

        try env.logs.delete(id: stream.id, removeFile: true)
        #expect(try env.logs.get(id: stream.id) == nil)
        #expect(!FileManager.default.fileExists(atPath: stream.filePath))
    }

    @Test("Schema migration from v1 database to v2 adds log_streams idempotently")
    func schemaV1ToV2Migration() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("pitask-v1-migrate-\(UUID().uuidString.prefix(8))", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let paths = PiTaskPaths(
            dataDir: root.appendingPathComponent("data", isDirectory: true),
            appSupportDir: root.appendingPathComponent("support", isDirectory: true)
        )
        try paths.ensureDirectories()

        // Simulate a legacy v1 SQLite database without `log_streams`
        do {
            let legacyDB = try SQLiteDatabase(url: paths.sqliteFile, writable: true)
            try legacyDB.inTransaction {
                try legacyDB.executeScript(PiTaskSchema.schemaV1)
                try legacyDB.execute("PRAGMA user_version = 1;")
            }
            #expect(try legacyDB.userVersion() == 1)
        }

        // Opening via PiTaskEnvironment must automatically migrate v1 -> v2
        let env = try PiTaskEnvironment(paths: paths, initializeStorage: true)
        #expect(try env.db.userVersion() == PiTaskSchema.currentVersion)

        let task = try env.tasks.createTask(id: "T-LEGACY", title: "Upgraded Task")
        let stream = try env.logs.create(taskId: task.id, title: "Post-Upgrade Log")
        #expect(try env.logs.list(taskId: task.id).count == 1)
        #expect(stream.taskId == task.id)
    }

    @Test("Task sibling drag-and-drop reorder persists sort_order")
    func taskSiblingReorder() throws {
        let (env, root) = try makeTempEnv()
        defer { try? FileManager.default.removeItem(at: root) }

        let t1 = try env.tasks.createTask(id: "T-ORD-1", title: "First")
        let t2 = try env.tasks.createTask(id: "T-ORD-2", title: "Second")
        let t3 = try env.tasks.createTask(id: "T-ORD-3", title: "Third")

        // Move Third before First -> [Third, First, Second]
        try env.tasks.reorderTask(taskId: t3.id, relativeTo: t1.id, insertAfter: false)
        var ordered = try env.tasks.listTasks().map(\.id)
        #expect(ordered == [t3.id, t1.id, t2.id])

        // Move Third after Second -> [First, Second, Third]
        try env.tasks.reorderTask(taskId: t3.id, relativeTo: t2.id, insertAfter: true)
        ordered = try env.tasks.listTasks().map(\.id)
        #expect(ordered == [t1.id, t2.id, t3.id])
    }

    @Test("Schema v2->v3 migration, structured handoff relay, compaction divider, and sentence-boundary fallback")
    func schemaV2ToV3AndStructuredHandoff() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("pitask-v2-migrate-\(UUID().uuidString.prefix(8))", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let paths = PiTaskPaths(
            dataDir: root.appendingPathComponent("data", isDirectory: true),
            appSupportDir: root.appendingPathComponent("support", isDirectory: true)
        )
        try paths.ensureDirectories()

        // Simulate a v2 database without `handoff_json` / `handoff_source` columns
        do {
            let v2DB = try SQLiteDatabase(url: paths.sqliteFile, writable: true)
            try v2DB.inTransaction {
                try v2DB.executeScript(PiTaskSchema.schemaV1)
                try v2DB.executeScript(PiTaskSchema.schemaV2)
                try v2DB.execute("PRAGMA user_version = 2;")
            }
            #expect(try v2DB.userVersion() == 2)
        }

        // Opening via PiTaskEnvironment must upgrade v2 -> v3 idempotently
        let env = try PiTaskEnvironment(paths: paths, initializeStorage: true)
        #expect(try env.db.userVersion() == PiTaskSchema.currentVersion)

        let task = try env.tasks.createTask(id: "T-HANDOFF", title: "Relay Test")
        let segStore = StreamSegmentStore(db: env.db, paths: paths)
        let seg1 = try segStore.ensureActiveSegment(taskId: task.id)

        // Write a compaction event into segment 1 and verify timeline parses compactionDivider
        let seg1URL = segStore.absoluteURL(for: seg1)
        let seg1Content = """
        {"type":"message","id":"m1","timestamp":"2026-12-13T00:00:01Z","message":{"role":"user","content":"Hello"}}
        {"type":"compaction","id":"c1","timestamp":"2026-12-13T00:01:00Z","summary":"Compacted older turns cleanly."}
        """
        try seg1Content.write(to: seg1URL, atomically: true, encoding: .utf8)

        // Save structured handoff and rotate to segment 2
        let handoff = StructuredHandoff(
            currentState: "Completed schema migration and CLI wiring",
            nextAction: "Verify UI relay divider rendering",
            blockers: ["Waiting for staging credentials"],
            openQuestions: ["Keep legacy fallback?"],
            keyRefs: ["Sources/PiTaskCore/Storage/PiTaskSchema.swift", "#645"]
        )
        _ = try segStore.savePendingHandoff(taskId: task.id, handoff: handoff)
        let seg2 = try segStore.sealAndRotate(taskId: task.id, relayReason: "manual_relay")
        #expect(seg2.segmentIndex == 2)

        // Verify TaskBrief carries structured handoff and source
        let brief = try env.briefBuilder.build(taskId: task.id)
        #expect(brief.activeSegmentIndex == 2)
        #expect(brief.lastHandoff == handoff)
        #expect(brief.lastHandoffSource == "structured")

        // Verify spliced timeline includes both compactionDivider and relayDivider with structured handoff
        let timeline = try segStore.loadSplicedTimeline(taskId: task.id)
        let hasCompaction = timeline.contains {
            if case let .compactionDivider(_, _, summary, _) = $0 {
                return summary.contains("Compacted older turns")
            }
            return false
        }
        let hasRelay = timeline.contains {
            if case let .relayDivider(_, segIdx, _, _, parsedHandoff, source, _, _) = $0 {
                return segIdx == 2 && parsedHandoff == handoff && source == "structured"
            }
            return false
        }
        #expect(hasCompaction)
        #expect(hasRelay)

        // Verify sentence-boundary fallback truncation does not cut mid-sentence
        let longText = "第一句话总结了数据库升级已经全部完成并且验证通过。第二句话说明接下来要继续验证前端分隔条的展开效果，而且这段话故意写得非常非常长用来测试按句号边界截断的逻辑是否正常工作不会切在半句话中间。"
        let truncated = PiTaskStreamSession.truncateAtSentenceBoundary(longText, maxLength: 60)
        #expect(truncated.hasSuffix("。"))
        #expect(truncated.count <= 60)
    }

    @Test("Conversation history search and around-read across segments and compaction boundaries")
    func conversationHistorySearchAndRead() throws {
        let (env, root) = try makeTempEnv()
        defer { try? FileManager.default.removeItem(at: root) }

        let task = try env.tasks.createTask(id: "T-HIST", title: "History Search Test")
        let segStore = StreamSegmentStore(db: env.db, paths: env.paths)
        let seg1 = try segStore.ensureActiveSegment(taskId: task.id)

        let seg1Content = """
        {"type":"message","id":"u1","timestamp":"2026-12-13T01:00:00Z","message":{"role":"user","content":"请排查一下订单表死锁报错"}}
        {"type":"message","id":"u_internal","timestamp":"2026-12-13T01:00:05Z","message":{"role":"user","content":"[PiTask Structured Relay — Step 1/3: Flush] 死锁"}}
        {"type":"message","id":"a1","timestamp":"2026-12-13T01:00:10Z","message":{"role":"assistant","content":[{"type":"thinking","thinking":"隐藏思考里的死锁关键词不应被搜到"},{"type":"text","text":"我先查一下最近的日志。"},{"type":"toolCall","id":"tc1","name":"bash","arguments":{"command":"grep Deadlock mysql.log"}}]}}
        {"type":"message","id":"tr1","timestamp":"2026-12-13T01:00:15Z","message":{"role":"toolResult","toolCallId":"tc1","toolName":"bash","content":"ERROR 1213 (40001): Deadlock found when trying to get lock; 订单死锁"}}
        """
        try seg1Content.write(to: segStore.absoluteURL(for: seg1), atomically: true, encoding: .utf8)

        let seg2 = try segStore.sealAndRotate(taskId: task.id, relayReason: "manual_relay")
        let seg2Content = """
        {"type":"message","id":"u2","timestamp":"2026-12-13T02:00:00Z","message":{"role":"user","content":"压缩前的问题：死锁重试参数"}}
        {"type":"compaction","id":"cmp1","timestamp":"2026-12-13T02:05:00Z","summary":"Compacted"}
        {"type":"message","id":"u3","timestamp":"2026-12-13T02:10:00Z","message":{"role":"user","content":"压缩后的新消息：死锁已修复"}}
        """
        try seg2Content.write(to: segStore.absoluteURL(for: seg2), atomically: true, encoding: .utf8)

        // Multi-term Chinese + English AND search
        let errHits = try segStore.searchHistory(taskId: task.id, query: "Deadlock 1213")
        #expect(errHits.totalHits == 1)
        #expect(errHits.hits.first?.segment == 1)
        #expect(errHits.hits.first?.role == "tool_result")
        #expect(errHits.hits.first?.tool == "bash")
        #expect(errHits.hits.first?.visibleToModel == false)

        // Thinking and PiTask internal relay prompt must be skipped; compaction boundary controls visible_to_model
        let cnHits = try segStore.searchHistory(taskId: task.id, query: "死锁")
        #expect(cnHits.totalHits == 4) // u3 (seg2 visible), u2 (seg2 compacted), tr1 (seg1), u1 (seg1)
        let byId = Dictionary(uniqueKeysWithValues: cnHits.hits.map { ($0.entryId, $0) })
        #expect(byId["u3"]?.visibleToModel == true)
        #expect(byId["u2"]?.visibleToModel == false)
        #expect(byId["u1"]?.visibleToModel == false)
        #expect(byId["u_internal"] == nil)
        #expect(byId["a1"] == nil)

        // Read surrounding context around tool result in segment 1
        let expanded = try segStore.readHistoryAround(taskId: task.id, segment: 1, entryId: "tool-tc1", before: 2, after: 1)
        #expect(expanded.targetEntryId == "tool-tc1")
        #expect(expanded.entries.count == 3) // a1, call-tc1, tool-tc1
        #expect(expanded.entries.contains(where: { $0.role == "tool_call" && $0.content.contains("Deadlock") }))
    }

    @Test("Schema v3->v4 migration, quiet hours schedule, and daily USD budget circuit breaker")
    func quietHoursAndBudgetGuard() async throws {
        // 1. Quiet hours schedule parsing (same-day and midnight-spanning)
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(secondsFromGMT: 0)!
        let h0200 = cal.date(from: DateComponents(year: 2026, month: 12, day: 13, hour: 2, minute: 0))!
        let h1000 = cal.date(from: DateComponents(year: 2026, month: 12, day: 13, hour: 10, minute: 0))!
        let h2330 = cal.date(from: DateComponents(year: 2026, month: 12, day: 13, hour: 23, minute: 30))!

        #expect(QuietHoursSchedule.isInQuietHours("00:00-08:00", at: h0200, calendar: cal) == true)
        #expect(QuietHoursSchedule.isInQuietHours("00:00-08:00", at: h1000, calendar: cal) == false)
        #expect(QuietHoursSchedule.isInQuietHours("23:00-07:00", at: h2330, calendar: cal) == true)
        #expect(QuietHoursSchedule.isInQuietHours("23:00-07:00", at: h0200, calendar: cal) == true)
        #expect(QuietHoursSchedule.isInQuietHours("23:00-07:00", at: h1000, calendar: cal) == false)
        #expect(QuietHoursSchedule.isInQuietHours("", at: h0200, calendar: cal) == false)

        // 2. Schema v3 -> v4 migration adds `cost_usd` on `task_wake_events`
        let (env, root) = try makeTempEnv()
        defer { try? FileManager.default.removeItem(at: root) }
        #expect(try env.db.userVersion() == PiTaskSchema.currentVersion)

        let task = try env.tasks.createTask(id: "T-BUDGET", title: "Budget Guard Task", wakePolicy: .always)
        let runtime = PiRuntimeManager(env: env)
        let coordinator = InboxWakeCoordinator(
            env: env,
            runtime: runtime,
            debounceOverrideMs: 20
        )

        // Set daily budget to $1.00 and seed a wake event that already spent $1.25 today
        var cfg = PiTaskConfig()
        cfg.autoWakeBudgetUsdPerDay = 1.0
        cfg.autoWakeBudgetUsdPerTaskPerDay = 1.0
        try cfg.save(to: env.paths)

        let nowStr = ISO8601Clock.nowString()
        try env.db.execute(
            "INSERT INTO task_wake_events (task_id, trigger_source, occurred_at, cost_usd) VALUES (?, 'seed', ?, 1.25);",
            bindings: [.text(task.id), .text(nowStr)]
        )
        #expect(await coordinator.dailyWakeCost(taskId: task.id) >= 1.25)

        // Trigger inbox arrival — budget guard must suppress wake and post a warn alert
        let arrival = try env.tasks.sendInbox(toTaskId: task.id, kind: .alert, summary: "Trigger check", level: .warn)
        let scheduled = try await coordinator.handleInboxArrival(arrival)
        #expect(scheduled == true)
        try await Task.sleep(for: .milliseconds(120))

        let unread = try env.tasks.listInbox(taskId: task.id, state: .unread)
        #expect(unread.contains(where: { $0.ref.hasPrefix("budget:global:") && $0.level == .warn }))
    }

    @Test("Seatbelt sandbox self-check matrix and delegated secret.exec over UnixSocketIPC")
    func seatbeltSandboxAndSecretBroker() throws {
        let (env, root) = try makeTempEnv()
        defer { try? FileManager.default.removeItem(at: root) }

        // 1. Real macOS Seatbelt self-check matrix (interactive vs restricted; skips nested sandbox_apply when already sandboxed)
        let checks = SandboxProfileBuilder.runSelfCheck(paths: env.paths)
        if SandboxProfileBuilder.isNestedInSandbox {
            #expect(checks.count == 1 && checks[0].passed)
        } else {
            #expect(checks.count == 6)
            for c in checks {
                #expect(c.passed, "Sandbox check failed: \(c.mode) / \(c.check) -> \(c.detail)")
            }
        }

        // 2. Default Layer-2 rule table file is generated on workspace init
        let rulesURL = env.paths.appSupportDir.appendingPathComponent("sandbox-rules.json")
        #expect(FileManager.default.fileExists(atPath: rulesURL.path))

        // 3. Delegated secret.exec over UnixSocketIPC (broker executes in sandbox when not nested, redacts output, writes audit)
        let slot = try env.secrets.requestSlot(
            id: "broker-test",
            title: "Broker Test",
            kind: .env,
            scope: .global,
            fields: [EphemeralConfigField(key: "API_KEY", label: "API Key", sensitive: true, required: true)]
        )
        _ = try env.secrets.saveHumanInput(id: slot.id, values: ["API_KEY": "SUPER_SECRET_99999"])

        let shortSock = FileManager.default.temporaryDirectory.appendingPathComponent("pt-broker-\(UUID().uuidString.prefix(6)).sock")
        defer { try? FileManager.default.removeItem(at: shortSock) }

        let server = UnixSocketIPCServer(
            socketURL: shortSock,
            onFrame: { _ in },
            onSecretExec: { req in
                do {
                    var profilePath: String? = nil
                    if !SandboxProfileBuilder.isNestedInSandbox {
                        let profile = try SandboxProfileBuilder.writeProfile(
                            taskId: "T-BROKER",
                            mode: .interactive,
                            taskDir: env.paths.dataDir.path,
                            paths: env.paths,
                            boundRepoPaths: []
                        )
                        profilePath = profile.path
                    }
                    let res = try env.secretExecutor.execute(
                        slotId: req.slotId,
                        command: req.command,
                        workingDirectory: req.workingDirectory,
                        redactOutput: req.redactOutput,
                        sandboxProfilePath: profilePath,
                        auditTaskId: "T-BROKER",
                        auditSandboxMode: "broker:interactive"
                    )
                    return SecretExecIPCResponse(ok: true, result: res)
                } catch {
                    return SecretExecIPCResponse(ok: false, error: error.localizedDescription)
                }
            }
        )
        try server.start()
        defer { server.stop() }

        let delegated = try UnixSocketIPCClient.requestSecretExec(
            socketURL: shortSock,
            request: SecretExecIPCRequest(
                slotId: "broker-test",
                taskId: "T-BROKER",
                sandboxMode: "interactive",
                command: ["/bin/sh", "-c", "echo key=$API_KEY"],
                workingDirectory: env.paths.dataDir.path,
                redactOutput: true
            )
        )
        #expect(delegated.exitCode == 0)
        #expect(!delegated.stdout.contains("SUPER_SECRET_99999"))
        #expect(delegated.stdout.contains("[REDACTED:API_KEY]"))
        #expect(delegated.redactedCount >= 1)

        // Audit log written
        let auditURL = env.paths.appSupportDir.appendingPathComponent("secret-exec-audit.jsonl")
        let auditContent = try String(contentsOf: auditURL, encoding: .utf8)
        #expect(auditContent.contains("broker-test"))
        #expect(auditContent.contains("broker:interactive"))

        // 4. Regression: `ensureDirectories()` and `briefBuilder.build()` succeed even when ephemeral-configs is denied
        let task = try env.tasks.createTask(id: "T-SB-CP", title: "Sandbox Checkpoint Test")
        if !SandboxProfileBuilder.isNestedInSandbox {
            let taskDir = env.paths.resolveRelativeDataPath(task.path).path
            let profile = try SandboxProfileBuilder.writeProfile(
                taskId: task.id,
                mode: .interactive,
                taskDir: taskDir,
                paths: env.paths,
                boundRepoPaths: []
            )
            let (rcSecret, _) = SandboxProfileBuilder.runInSandbox(
                profilePath: profile.path,
                shellCommand: "ls \"\(SandboxProfileBuilder.canonicalPath(env.paths.ephemeralConfigsDir.path))\""
            )
            #expect(rcSecret != 0)
        }
        try env.paths.ensureDirectories()
        let brief = try env.briefBuilder.build(taskId: task.id)
        #expect(brief.task.id == task.id)
    }
}
