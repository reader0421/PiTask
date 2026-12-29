import Foundation
import Testing
@testable import PiTaskCore

@Suite("Subscription Channel & Fast-Path Wake Tests")
struct SubscriptionTests {
    private func makeTempEnv() throws -> (PiTaskEnvironment, URL) {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("pitask-sub-tests-\(UUID().uuidString.prefix(8))", isDirectory: true)
        let paths = PiTaskPaths(
            dataDir: root.appendingPathComponent("data", isDirectory: true),
            appSupportDir: root.appendingPathComponent("support", isDirectory: true),
            cacheDir: root.appendingPathComponent("cache", isDirectory: true)
        )
        let env = try PiTaskEnvironment(paths: paths)
        _ = try env.initializeWorkspace()
        return (env, root)
    }

    @Test("Oneshot channel fulfills atomically once; persistent supports multiple deliveries, close, and max cap")
    func oneshotAndPersistentLifecycle() throws {
        let (env, root) = try makeTempEnv()
        defer { try? FileManager.default.removeItem(at: root) }

        let task = try env.tasks.createTask(title: "CI Pipeline Task")

        // 1. Oneshot
        let once = try env.subscriptions.create(
            taskId: task.id,
            title: "Wait for build #101",
            mode: .oneshot,
            ttlSeconds: 3600,
            resumeHint: "Verify staging health"
        )
        #expect(once.status == .active)
        #expect(once.emitCommand.contains("pitask sub emit \(once.id)"))

        let r1 = try env.subscriptions.emit(subscriptionId: once.id, summary: "Build passed", level: .ok)
        #expect(r1.channelClosed == true)
        #expect(r1.subscription.status == .fulfilled)
        #expect(r1.subscription.deliveryCount == 1)
        #expect(r1.delivery.sequence == 1)

        // Second emit on closed oneshot must fail
        #expect(throws: PiTaskError.self) {
            _ = try env.subscriptions.emit(subscriptionId: once.id, summary: "Duplicate", level: .ok)
        }

        // 2. Persistent with explicit close & max_deliveries
        let multi = try env.subscriptions.create(
            taskId: task.id,
            title: "Batch migration progress",
            mode: .persistent,
            ttlSeconds: 3600,
            maxDeliveries: 3
        )
        let p1 = try env.subscriptions.emit(subscriptionId: multi.id, summary: "33% done", level: .ok)
        #expect(p1.channelClosed == false)
        #expect(p1.subscription.status == .active)

        let p2 = try env.subscriptions.emit(subscriptionId: multi.id, summary: "66% done", level: .ok)
        #expect(p2.channelClosed == false)
        #expect(p2.subscription.deliveryCount == 2)

        let p3 = try env.subscriptions.emit(subscriptionId: multi.id, summary: "100% done", level: .ok)
        #expect(p3.channelClosed == true)
        #expect(p3.subscription.status == .fulfilled)
        #expect(try env.subscriptions.listDeliveries(subscriptionId: multi.id).count == 3)

        // Persistent explicit --close before max
        let explicit = try env.subscriptions.create(taskId: task.id, title: "Explicit close", mode: .persistent, maxDeliveries: 10)
        let ec = try env.subscriptions.emit(subscriptionId: explicit.id, summary: "Done early", closeChannel: true)
        #expect(ec.channelClosed == true)
        #expect(ec.subscription.status == .fulfilled)
    }

    @Test("Expiry sweep transitions due channels and task completion cancels active channels")
    func expiryAndTaskCompletionCleanup() throws {
        let (env, root) = try makeTempEnv()
        defer { try? FileManager.default.removeItem(at: root) }

        let task = try env.tasks.createTask(title: "Deploy Task")
        let t0 = Date(timeIntervalSince1970: 1_760_000_000)

        let shortSub = try env.subscriptions.create(
            taskId: task.id,
            title: "Short wait",
            mode: .oneshot,
            ttlSeconds: 60,
            onTimeout: .notify,
            now: t0
        )
        let longSub = try env.subscriptions.create(
            taskId: task.id,
            title: "Long wait",
            mode: .persistent,
            ttlSeconds: 7200,
            onTimeout: .silent,
            now: t0
        )

        let expired = try env.subscriptions.sweepExpired(now: t0.addingTimeInterval(120))
        #expect(expired.map(\.id) == [shortSub.id])
        #expect(try env.subscriptions.get(id: shortSub.id)?.status == .expired)
        #expect(try env.subscriptions.get(id: longSub.id)?.status == .active)

        // Marking task done automatically cancels remaining active subscriptions
        _ = try env.tasks.updateTask(task.id, status: .done, now: t0.addingTimeInterval(180))
        #expect(try env.subscriptions.get(id: longSub.id)?.status == .cancelled)
    }

    @Test("Subscription wakes are excluded from passive daily budget and match_ref routes to fast path")
    func budgetIsolationAndMatchRef() async throws {
        let (env, root) = try makeTempEnv()
        defer { try? FileManager.default.removeItem(at: root) }

        let task = try env.tasks.createTask(title: "Budget Isolation Task")
        let runtime = PiRuntimeManager(env: env)
        let coordinator = InboxWakeCoordinator(env: env, runtime: runtime)

        let nowStr = ISO8601Clock.nowString()
        // Seed a passive wake event with $3.50, a subscription wake event with $12.00, and an internal task_collab event with $8.00
        try env.db.execute(
            "INSERT INTO task_wake_events (task_id, trigger_source, occurred_at, cost_usd, wake_source_kind) VALUES (?, 'inbox:seed-passive', ?, 3.5, 'passive_inbox');",
            bindings: [.text(task.id), .text(nowStr)]
        )
        try env.db.execute(
            "INSERT INTO task_wake_events (task_id, trigger_source, occurred_at, cost_usd, wake_source_kind) VALUES (?, 'sub:SUB-1:1', ?, 12.0, 'subscription');",
            bindings: [.text(task.id), .text(nowStr)]
        )
        try env.db.execute(
            "INSERT INTO task_wake_events (task_id, trigger_source, occurred_at, cost_usd, wake_source_kind) VALUES (?, 'inbox:seed-collab', ?, 8.0, 'task_collab');",
            bindings: [.text(task.id), .text(nowStr)]
        )

        // Passive daily wake cost must ONLY count passive_inbox ($3.50), never subscription ($12.00) or task_collab ($8.00)
        let taskCost = await coordinator.dailyWakeCost(taskId: task.id)
        let globalCost = await coordinator.dailyWakeCost(taskId: nil)
        #expect(abs(taskCost - 3.5) < 0.0001)
        #expect(abs(globalCost - 3.5) < 0.0001)

        // match_ref prefix matching
        let sub = try env.subscriptions.create(
            taskId: task.id,
            title: "Wait for env proposal",
            mode: .oneshot,
            matchRef: "env-proposal:*"
        )
        let matched = try env.subscriptions.matchAndEmitByRef(
            taskId: task.id,
            ref: "env-proposal:EP-77",
            summary: "Approved",
            level: .ok
        )
        #expect(matched?.subscription.id == sub.id)
        #expect(matched?.subscription.status == .fulfilled)

        // Even when daily USD budget ($1.00) is exceeded, quiet hours cover 00:00-23:59, and passive_inbox hourly cap (1) is full:
        // - External/scheduled inbox delivery (`scheduler:JOB-1`) is suppressed by external gates;
        // - Internal peer-task dispatch (`fromTaskId: peerTask.id`) still wakes via `[PiTask Task Dispatch]` without turn_budget!
        var strictCfg = PiTaskConfig()
        strictCfg.autoWakeBudgetUsdPerDay = 1.0
        strictCfg.autoWakeBudgetUsdPerTaskPerDay = 1.0
        strictCfg.maxAutoWakesPerHour = 1
        strictCfg.quietHours = "00:00-23:59"
        try strictCfg.save(to: env.paths)

        let peerInitiative = try env.tasks.createTask(title: "Cloud Storage Initiative")
        let mockPi = root.appendingPathComponent("mock-dispatch-pi.py")
        let mockScript = """
        #!/usr/bin/env python3
        import json, os, sys
        \(recordPythonPID)
        for raw in sys.stdin:
            line = raw.strip()
            if not line: continue
            cmd = json.loads(line)
            cid = cmd.get("id")
            ctype = cmd.get("type")
            if ctype == "prompt":
                with open(os.path.join(os.getcwd(), "received_prompt.txt"), "w", encoding="utf-8") as f:
                    f.write(cmd.get("message", ""))
                sys.stdout.write(json.dumps({"id": cid, "type": "response", "command": "prompt", "success": True}) + "\\n")
                sys.stdout.write(json.dumps({"type": "agent_start"}) + "\\n")
                sys.stdout.write(json.dumps({"type": "agent_end"}) + "\\n")
                sys.stdout.write(json.dumps({"type": "agent_settled"}) + "\\n")
                sys.stdout.flush()
            else:
                sys.stdout.write(json.dumps({"id": cid, "type": "response", "command": ctype or "", "success": True, "data": {}}) + "\\n")
                sys.stdout.flush()
        """
        try mockScript.write(to: mockPi, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: NSNumber(value: Int16(0o755))], ofItemAtPath: mockPi.path)

        let liveRuntime = PiRuntimeManager(
            env: env,
            launchOverride: PiLaunchOverride(executablePath: "/usr/bin/python3") { _, _ in [mockPi.path] }
        )
        let liveCoordinator = InboxWakeCoordinator(env: env, runtime: liveRuntime, debounceOverrideMs: 25)

        // 1. External scheduler alert -> blocked by quiet hours / budget
        let extArrival = try env.tasks.sendInbox(
            toTaskId: task.id,
            fromTaskId: "scheduler:JOB-99",
            kind: .alert,
            summary: "Cron noise",
            level: .warn
        )
        _ = try await liveCoordinator.handleInboxArrival(extArrival)
        try await Task.sleep(for: .milliseconds(90))
        let taskDir = env.paths.resolveRelativeDataPath(task.path)
        let promptFile = taskDir.appendingPathComponent("received_prompt.txt")
        #expect(!FileManager.default.fileExists(atPath: promptFile.path))

        // 2. Internal task-to-task dispatch -> bypasses external budget & quiet hours, uses [PiTask Task Dispatch] without turn_budget
        let peerArrival = try env.tasks.sendInbox(
            toTaskId: task.id,
            fromTaskId: peerInitiative.id,
            kind: .milestone,
            summary: "[合批追加] 请在原单追加并实施本地开发与沙箱验证",
            level: .ok
        )
        #expect(try await liveCoordinator.handleInboxArrival(peerArrival) == true)
        for _ in 0..<200 {
            if FileManager.default.fileExists(atPath: promptFile.path) { break }
            try await Task.sleep(for: .milliseconds(25))
        }
        let promptReceived = try String(contentsOf: promptFile, encoding: .utf8)
        #expect(promptReceived.hasPrefix("[PiTask Task Dispatch]"))
        #expect(!promptReceived.contains("turn_budget="))
        #expect(!promptReceived.contains("not authority"))
        #expect(promptReceived.contains(peerInitiative.id))
        #expect(!promptReceived.contains("Cron noise"))

        let collabRows = try env.db.query(
            "SELECT wake_source_kind FROM task_wake_events WHERE task_id = ? AND trigger_source LIKE ?;",
            bindings: [.text(task.id), .text("%inbox:\(peerArrival.message.id)%")]
        )
        #expect(try collabRows.first?.string("wake_source_kind") == "task_collab")

        await liveCoordinator.cancelAll()
        await liveRuntime.shutdownAll()
    }

    @Test("needs_review persists across tasks and temporary sessions and clears on task completion")
    func needsReviewPersistence() throws {
        let (env, root) = try makeTempEnv()
        defer { try? FileManager.default.removeItem(at: root) }

        let task = try env.tasks.createTask(title: "Review Persistence Task")
        #expect(try env.tasks.requireTask(task.id).needsReview == false)

        try env.tasks.setNeedsReview(taskId: task.id, needsReview: true)
        #expect(try env.tasks.requireTask(task.id).needsReview == true)

        // Marking task done automatically clears needs_review
        _ = try env.tasks.updateTask(task.id, status: .done)
        #expect(try env.tasks.requireTask(task.id).needsReview == false)

        // Temporary session also persists needs_review
        let session = try env.sessions.create()
        #expect(try env.sessions.require(session.id).needsReview == false)
        try env.sessions.setNeedsReview(session.id, needsReview: true)
        #expect(try env.sessions.require(session.id).needsReview == true)
        try env.sessions.setNeedsReview(session.id, needsReview: false)
        #expect(try env.sessions.require(session.id).needsReview == false)
    }

    @Test("SecretExecutor pipes stdin directly without temp files and injects extra slots with combined redaction")
    func secretExecStdinAndExtraSlots() throws {
        let (env, root) = try makeTempEnv()
        defer { try? FileManager.default.removeItem(at: root) }

        _ = try env.secrets.requestSlot(
            id: "slot-primary",
            title: "Primary Env",
            kind: .env,
            fields: [.init(key: "DB_PASS", sensitive: true, required: true)]
        )
        _ = try env.secrets.saveHumanInput(id: "slot-primary", values: ["DB_PASS": "SuperSecretPass999"], fileContent: nil, ttlSeconds: 3600)

        _ = try env.secrets.requestSlot(id: "slot-cert", title: "Extra File", kind: .file, fileExtension: "txt")
        _ = try env.secrets.saveHumanInput(id: "slot-cert", values: nil, fileContent: "CERT_BODY_XYZ789", ttlSeconds: 3600)

        // 1. Direct JSON stdin piping (and output redaction)
        let stdinRes = try env.secretExecutor.execute(
            slotId: "slot-primary",
            command: ["/bin/cat"],
            stdinFormat: .json
        )
        #expect(stdinRes.exitCode == 0)
        #expect(stdinRes.stdout.contains("DB_PASS"))
        #expect(!stdinRes.stdout.contains("SuperSecretPass999"))
        #expect(stdinRes.redactedCount >= 1)

        // 2. Multi-slot injection with extra_slots + combined redaction
        let extra = try ExtraSecretBinding.parse("slot-cert:file=MY_CERT")
        let multiRes = try env.secretExecutor.execute(
            slotId: "slot-primary",
            command: ["/bin/sh", "-c", "printf '%s|%s' \"$DB_PASS\" \"$(cat \"$MY_CERT\")\""],
            extraSlots: [extra]
        )
        #expect(multiRes.exitCode == 0)
        #expect(!multiRes.stdout.contains("SuperSecretPass999"))
        #expect(!multiRes.stdout.contains("CERT_BODY_XYZ789"))
        #expect(multiRes.redactedCount >= 2)
    }

    @Test("StreamingSecretRedactor streams redacted lines while child is alive without leaking split secrets or UTF-8")
    func streamingSecretRedactionLiveAndCrossChunk() throws {
        let (env, root) = try makeTempEnv()
        defer { try? FileManager.default.removeItem(at: root) }

        // 1. Unit test cross-chunk secret split & split multi-byte UTF-8
        let rule = SecretRedactor.Rule(needle: "TOP_SECRET_VALUE_9876", replacement: "[REDACTED:TOKEN]")
        let redactor = StreamingSecretRedactor(rules: [rule])
        let fullBytes = Array("进度：TOP_SECRET_VALUE_9876 完成\n".utf8)
        // Split right inside a 3-byte Chinese UTF-8 char and inside the secret
        let p1 = redactor.process(chunk: Data(fullBytes[0..<4]))
        let p2 = redactor.process(chunk: Data(fullBytes[4..<18]))
        let p3 = redactor.process(chunk: Data(fullBytes[18...]))
        let tail = redactor.finish()
        let combined = p1 + p2 + p3 + tail.text
        #expect(p1.isEmpty && p2.isEmpty)
        #expect(combined == "进度：[REDACTED:TOKEN] 完成\n")
        #expect(!combined.contains("TOP_SECRET_VALUE_9876"))
        #expect(tail.redactedCount == 1)

        // 2. End-to-end live streaming with interleaved stdout/stderr while child is alive + non-zero exit code
        _ = try env.secrets.requestSlot(id: "slot-stream", title: "Stream Slot", kind: .file, fileExtension: "json")
        _ = try env.secrets.saveHumanInput(
            id: "slot-stream",
            values: nil,
            fileContent: "{\"admin_token\":\"LIVE_STREAM_SECRET_555\"}",
            ttlSeconds: 3600
        )

        final class EventTimestamps: @unchecked Sendable {
            let lock = NSLock()
            var items: [(stream: String, elapsed: TimeInterval, text: String)] = []
            func record(_ stream: String, _ elapsed: TimeInterval, _ text: String) {
                lock.lock()
                items.append((stream, elapsed, text))
                lock.unlock()
            }
        }
        let log = EventTimestamps()
        let start = Date()
        let res = try env.secretExecutor.execute(
            slotId: "slot-stream",
            command: [
                "/bin/bash", "-c",
                "echo 'tick1 LIVE_STREAM_SECRET_555'; echo 'err1 LIVE_STREAM_SECRET_555' >&2; sleep 0.35; echo 'tick2 ok'; exit 7",
            ],
            jsonFileVar: "DUMMY_CFG_JSON",
            onStdout: { chunk in log.record("out", Date().timeIntervalSince(start), chunk) },
            onStderr: { chunk in log.record("err", Date().timeIntervalSince(start), chunk) }
        )
        let totalElapsed = Date().timeIntervalSince(start)
        #expect(res.exitCode == 7)
        #expect(!res.stdout.contains("LIVE_STREAM_SECRET_555"))
        #expect(!res.stderr.contains("LIVE_STREAM_SECRET_555"))
        #expect(res.redactedCount >= 2)
        // Verify tick1 arrived BEFORE the 0.35s sleep finished (i.e. while child was still alive)
        let tick1 = log.items.first { $0.text.contains("tick1") }
        let tick2 = log.items.first { $0.text.contains("tick2") }
        #expect(tick1 != nil && tick2 != nil)
        if let t1 = tick1, let t2 = tick2 {
            #expect(t2.elapsed - t1.elapsed >= 0.2)
            #expect(t1.elapsed < totalElapsed - 0.15)
        }
    }

    @Test("LogStreamStore reconciles exited PIDs, finishes streams on task done, and purges expired/finished files")
    func logStreamLifecycleAndCleanup() throws {
        let (env, root) = try makeTempEnv()
        defer { try? FileManager.default.removeItem(at: root) }

        let task = try env.tasks.createTask(title: "Log Cleanup Task")
        let t0 = Date(timeIntervalSince1970: 1_760_000_000)

        // 1. Exited PID stream reconciles to finished
        let deadPid: Int32 = 999_991
        let s1 = try env.logs.create(taskId: task.id, title: "Dead PID Stream", pid: deadPid, now: t0)
        try Data("hello\n".utf8).write(to: URL(fileURLWithPath: s1.filePath))
        let reconciled = try env.logs.reconcileExitedProcesses(now: t0.addingTimeInterval(60))
        #expect(reconciled == 1)
        #expect(try env.logs.get(id: s1.id)?.status == .finished)

        // 2. Expired finished stream is purged along with its disk file
        let purged = try env.logs.purgeExpired(olderThanDays: 7, now: t0.addingTimeInterval(8 * 86_400))
        #expect(purged == 1)
        #expect(try env.logs.get(id: s1.id) == nil)
        #expect(!FileManager.default.fileExists(atPath: s1.filePath))

        // 3. Task completion finishes remaining active stream without live PID, then purgeFinished removes it
        let s2 = try env.logs.create(taskId: task.id, title: "Task Bound Stream", now: t0)
        _ = try env.tasks.updateTask(task.id, status: .done, now: t0.addingTimeInterval(120))
        #expect(try env.logs.get(id: s2.id)?.status == .finished)

        let cleaned = try env.logs.purgeFinished(taskId: task.id)
        #expect(cleaned == 1)
        #expect(try env.logs.list(taskId: task.id, includeArchived: true).isEmpty)
        #expect(!FileManager.default.fileExists(atPath: s2.filePath))
    }

    @Test("WorkActivityAggregator aggregates daily, runtime, project, and task activity across Pi, AGY, and Codex")
    func workActivityAggregation() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("pitask-activity-tests-\(UUID().uuidString.prefix(8))", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let t1Dir = root.appendingPathComponent("T-1", isDirectory: true)
        let t2Dir = root.appendingPathComponent("T-2", isDirectory: true)
        let t3Dir = root.appendingPathComponent("T-3", isDirectory: true)
        try FileManager.default.createDirectory(at: t1Dir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: t2Dir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: t3Dir, withIntermediateDirectories: true)

        // Task 1 (Pi): 1 user turn + 2 toolResult
        let piSeg = """
        {"type":"message","timestamp":"2026-12-14T10:00:00Z","message":{"role":"user","content":"Check Pi"}}
        {"type":"message","timestamp":"2026-12-14T10:00:05Z","message":{"role":"toolResult","toolCallId":"c1","toolName":"read","content":"ok"}}
        {"type":"message","timestamp":"2026-12-14T10:00:08Z","message":{"role":"toolResult","toolCallId":"c2","toolName":"bash","content":"ok"}}
        """
        try piSeg.write(to: t1Dir.appendingPathComponent("segment-0001.jsonl"), atomically: true, encoding: .utf8)

        // Task 2 (AGY ACP + Codex multi-segment): 1 AGY user turn + 1 deduped pitask tool + 1 raw ACP tool; plus 1 Codex user turn + 2 tools (one inheriting day timestamp)
        let agySeg = """
        {"type":"pitask_acp_event","kind":"user_message","id":"u1","timestamp":"2026-12-15T09:00:00Z","text":"Check AGY"}
        {"type":"pitask_acp_event","kind":"mcp_tool_result","id":"sb1","timestamp":"2026-12-15T09:00:02Z","tool_name":"pitask_brief","summary":"{}","is_pitask_tool":true,"is_error":false}
        {"type":"pitask_acp_event","kind":"tool_activity","id":"ta1","timestamp":"2026-12-15T09:00:03Z","tool_name":"pitask_brief","summary":"{}","is_pitask_tool":true,"is_error":false}
        {"type":"pitask_acp_event","kind":"tool_activity","id":"ta2","timestamp":"2026-12-15T09:00:04Z","tool_name":"Read README.md","summary":"Done","is_pitask_tool":false,"is_error":false}
        """
        let codexSeg = """
        {"type":"pitask_codex_event","kind":"user_message","id":"u2","timestamp":"2026-12-15T11:00:00Z","text":"Check Codex"}
        {"type":"pitask_codex_event","kind":"tool_activity","id":"cx1","tool_name":"bash","summary":"ok","is_pitask_tool":false,"is_error":false}
        {"type":"pitask_codex_event","kind":"tool_activity","id":"cx2","timestamp":"2026-12-15T11:00:10Z","tool_name":"Browser","summary":"Done","is_pitask_tool":false,"is_error":false}
        """
        try agySeg.write(to: t2Dir.appendingPathComponent("segment-0001.jsonl"), atomically: true, encoding: .utf8)
        try codexSeg.write(to: t2Dir.appendingPathComponent("segment-0002.jsonl"), atomically: true, encoding: .utf8)

        // Task 3 (old Pi activity outside 3-day window)
        let oldSeg = """
        {"type":"message","timestamp":"2026-11-01T10:00:00Z","message":{"role":"user","content":"Old task"}}
        """
        try oldSeg.write(to: t3Dir.appendingPathComponent("segment-0001.jsonl"), atomically: true, encoding: .utf8)

        var utcCal = Calendar(identifier: .gregorian)
        utcCal.timeZone = TimeZone(secondsFromGMT: 0)!
        let now = ISO8601Clock.parse("2026-12-15T12:00:00Z")!

        let report = WorkActivityAggregator.aggregate(
            streamsDirectory: root,
            taskProjectMap: ["T-1": "proj-a", "T-2": "proj-a", "T-3": "proj-b"],
            projectNames: ["proj-a": "Alpha", "proj-b": "Beta"],
            calendar: utcCal,
            now: now
        )
        #expect(report.totalTurns == 4)
        #expect(report.totalToolCalls == 6)
        #expect(report.activeTasks == 3)
        #expect(report.activeDays == 3)
        #expect(report.currentStreak == 2)
        #expect(report.longestStreak == 2)
        #expect(report.byRuntime.count == 3)
        #expect(report.byRuntime.map(\.displayName).sorted() == ["Antigravity", "Codex", "Pi"])
        #expect(report.byProject.count == 2)
        let alpha = try #require(report.byProject.first { $0.projectId == "proj-a" })
        #expect(alpha.projectName == "Alpha")
        #expect(alpha.turns == 3)
        #expect(alpha.toolCalls == 6)
        #expect(alpha.taskCount == 2)
        let task2 = try #require(report.byTask.first { $0.taskId == "T-2" })
        #expect(task2.turns == 2)
        #expect(task2.toolCalls == 4)
        #expect(task2.runtimes == ["agy_acp", "codex_app_server"])

        let recentReport = WorkActivityAggregator.aggregate(
            streamsDirectory: root,
            taskProjectMap: ["T-1": "proj-a", "T-2": "proj-a", "T-3": "proj-b"],
            projectNames: ["proj-a": "Alpha", "proj-b": "Beta"],
            days: 3,
            calendar: utcCal,
            now: now
        )
        #expect(recentReport.totalTurns == 3)
        #expect(recentReport.totalToolCalls == 6)
        #expect(recentReport.activeTasks == 2)
        #expect(recentReport.activeDays == 2)
    }

    @Test("StreamDiagnosticsLogger writes structured JSONL and rotates when maxBytes is exceeded")
    func streamDiagnosticsLoggingAndRotation() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("pitask-diag-tests-\(UUID().uuidString.prefix(8))", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let logURL = root.appendingPathComponent("logs/stream-diag.jsonl", isDirectory: false)
        let prevURL = root.appendingPathComponent("logs/stream-diag.prev.jsonl", isDirectory: false)
        let logger = StreamDiagnosticsLogger(logFileURL: logURL, maxBytes: 1024)

        for i in 0..<25 {
            logger.record(event: "scroll_anomaly", taskId: "T-DIAG-1", fields: [
                "seq": .number(Double(i)),
                "padding": .string(String(repeating: "x", count: 80)),
            ])
        }
        logger.flushSync()

        #expect(FileManager.default.fileExists(atPath: logURL.path))
        #expect(FileManager.default.fileExists(atPath: prevURL.path))

        let latestText = try String(contentsOf: logURL, encoding: .utf8)
        let lines = latestText.split(separator: "\n", omittingEmptySubsequences: true)
        #expect(!lines.isEmpty)
        let firstData = Data(String(lines[0]).utf8)
        let obj = try #require(try JSONSerialization.jsonObject(with: firstData) as? [String: Any])
        #expect((obj["event"] as? String) == "scroll_anomaly")
        #expect((obj["task_id"] as? String) == "T-DIAG-1")
        #expect((obj["ts"] as? String)?.isEmpty == false)
    }

    @Test("LogStreamStore.readIncremental caps burst reads, aligns mid-file newline, and defers incomplete trailing UTF-8 bytes")
    func logStreamIncrementalReadUTF8AndBurstBounds() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("pitask-log-bounds-\(UUID().uuidString.prefix(8))", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)

        // 1. Incomplete trailing 3-byte UTF-8 character ("测" = E6 B5 8B)
        let utf8File = root.appendingPathComponent("utf8.log")
        let prefixBytes = Data("ok\n".utf8)
        let ceBytes: [UInt8] = [0xE6, 0xB5, 0x8B] // "测"
        var partial = prefixBytes
        partial.append(contentsOf: ceBytes.prefix(2))
        try partial.write(to: utf8File)

        let chunk1 = LogStreamStore.readIncremental(filePath: utf8File.path, fromOffset: 0)
        #expect(chunk1.appendedText == "ok\n")
        #expect(!chunk1.appendedText.contains("\u{FFFD}"))
        #expect(chunk1.newOffset == 3)
        #expect(chunk1.resetBuffer == false)

        // Complete the character + append another Chinese character and newline
        var full = partial
        full.append(ceBytes[2])
        full.append(contentsOf: "试\n".utf8)
        try full.write(to: utf8File)

        let chunk2 = LogStreamStore.readIncremental(filePath: utf8File.path, fromOffset: chunk1.newOffset)
        #expect(chunk2.appendedText == "测试\n")
        #expect(!chunk2.appendedText.contains("\u{FFFD}"))
        #expect(chunk2.newOffset == UInt64(full.count))
        #expect(chunk2.resetBuffer == false)

        // Also confirm 1-byte lead truncation at EOF ("测" first byte only)
        var oneByteLead = prefixBytes
        oneByteLead.append(ceBytes[0])
        try oneByteLead.write(to: utf8File)
        let chunkLead = LogStreamStore.readIncremental(filePath: utf8File.path, fromOffset: 0)
        #expect(chunkLead.appendedText == "ok\n")
        #expect(chunkLead.newOffset == 3)

        // 2. Mid-file initial tail load aligns on newline boundary with zero leading replacement chars
        let largeFile = root.appendingPathComponent("large.log")
        var largeContent = ""
        for i in 0..<1500 {
            largeContent.append("2026-12-23T10:00:00Z [INFO] 第\(i)行 测试日志输出内容 payload-abcdef123456\n")
        }
        let largeData = Data(largeContent.utf8)
        try largeData.write(to: largeFile)

        let tailChunk = LogStreamStore.readIncremental(filePath: largeFile.path, fromOffset: nil, initialTailBytes: 4096)
        #expect(tailChunk.resetBuffer == true)
        #expect(tailChunk.appendedText.utf8.count <= 4096)
        #expect(!tailChunk.appendedText.contains("\u{FFFD}"))
        #expect(tailChunk.appendedText.hasPrefix("2026-12-23T10:00:00Z"))
        #expect(tailChunk.newOffset == UInt64(largeData.count))

        // 3. Burst overflow caps read to maxDeltaBytes and sets resetBuffer = true
        let burstChunk = LogStreamStore.readIncremental(
            filePath: largeFile.path,
            fromOffset: 0,
            initialTailBytes: 4096,
            maxDeltaBytes: 2048
        )
        #expect(burstChunk.resetBuffer == true)
        #expect(burstChunk.appendedText.utf8.count <= 2048)
        #expect(!burstChunk.appendedText.contains("\u{FFFD}"))
        #expect(burstChunk.appendedText.hasPrefix("2026-12-23T10:00:00Z"))
        #expect(burstChunk.newOffset == UInt64(largeData.count))

        // 4. Unchanged offset returns empty delta cheaply
        let idleChunk = LogStreamStore.readIncremental(filePath: largeFile.path, fromOffset: burstChunk.newOffset)
        #expect(idleChunk.resetBuffer == false)
        #expect(idleChunk.appendedText.isEmpty)
        #expect(idleChunk.newOffset == burstChunk.newOffset)
        #expect(idleChunk.fileSize == UInt64(largeData.count))
    }

    @Test("A -> B -> A collaboration wakes requester on peer receipts, honors no_wake, and suppresses background worker needs_review unless blocked")
    func collaborationRoundTripWakeAndSilentWorkerReview() async throws {
        let (env, root) = try makeTempEnv()
        defer { try? FileManager.default.removeItem(at: root) }

        let taskA = try env.tasks.createTask(title: "Initiative A", wakePolicy: .onAttention)
        let stewardB = try env.tasks.createTask(title: "Steward B", kind: .steward, wakePolicy: .onAttention)
        let runtime = PiRuntimeManager(env: env)
        let coordinator = InboxWakeCoordinator(env: env, runtime: runtime, debounceOverrideMs: 600_000)
        defer { Task { await coordinator.cancelAll() } }

        // 1. Even a default `report/ok` receipt from an internal peer task B wakes `on_attention` requester A
        //    (while external `report/ok` messages continue to stay silent under `on_attention`).
        let externalReport = try env.tasks.sendInbox(
            toTaskId: taskA.id,
            fromTaskId: "scheduler:JOB-1",
            kind: .report,
            summary: "Routine probe ok",
            level: .ok
        )
        #expect(try await coordinator.handleInboxArrival(externalReport) == false)

        let peerReportReceipt = try env.tasks.sendInbox(
            toTaskId: taskA.id,
            fromTaskId: stewardB.id,
            kind: .report,
            summary: "[回执] 已完成构建与测试",
            level: .ok
        )
        #expect(try await coordinator.handleInboxArrival(peerReportReceipt) == true)

        // 2. Explicit `suppressWake: true` (`no_wake: true`) stays silent even between internal peers.
        let silentFYI = try env.tasks.sendInbox(
            toTaskId: taskA.id,
            fromTaskId: stewardB.id,
            kind: .report,
            summary: "FYI note only",
            suppressWake: true,
            level: .ok
        )
        #expect(silentFYI.message.suppressesWake == true)
        #expect(try await coordinator.handleInboxArrival(silentFYI) == false)

        // 3. `replyTo` keeps plain `report/ok` courtesy replies silent, but milestone/warn receipts still wake A.
        let dispatch1 = try env.tasks.sendInbox(
            toTaskId: stewardB.id,
            fromTaskId: taskA.id,
            kind: .milestone,
            summary: "Dispatch #1",
            level: .ok
        )
        let milestoneReply = try env.tasks.sendInbox(
            toTaskId: taskA.id,
            fromTaskId: stewardB.id,
            kind: .milestone,
            summary: "Milestone receipt with reply_to",
            replyTo: dispatch1.message.id,
            level: .ok
        )
        #expect(milestoneReply.message.suppressesWake == false)
        #expect(try await coordinator.handleInboxArrival(milestoneReply) == true)

        // 4. Background worker B `TaskCollabWakeBaseline` suppresses `needs_review` on clean handoff,
        //    but surfaces `needs_review` if blocked (unacked inbox, warn checkpoint, UI block) or on terminal task A.
        let dispatch2 = try env.tasks.sendInbox(
            toTaskId: stewardB.id,
            fromTaskId: taskA.id,
            kind: .milestone,
            summary: "Dispatch #2",
            level: .ok
        )
        let baselineB = TaskCollabWakeBaseline.capture(db: env.db, taskId: stewardB.id)

        // Still has unread inbox & no outbound receipt yet -> do NOT suppress
        #expect(baselineB.shouldSuppressCompletionReview(db: env.db, taskId: stewardB.id, hasPendingBlock: false) == false)

        // B acks all unread items and sends completion receipt back to A, logging an `ok` checkpoint -> SUPPRESS review on B!
        _ = try env.tasks.ackAllUnreadInbox(taskId: stewardB.id)
        _ = try env.tasks.addCheckpoint(taskId: stewardB.id, summary: "Delivered cleanly", level: .ok)
        let receiptToA = try env.tasks.sendInbox(
            toTaskId: taskA.id,
            fromTaskId: stewardB.id,
            kind: .milestone,
            summary: "Delivered #2",
            replyTo: dispatch2.message.id,
            level: .ok
        )
        #expect(baselineB.shouldSuppressCompletionReview(db: env.db, taskId: stewardB.id, hasPendingBlock: false) == true)
        // Pending permission/secret block overrides suppression
        #expect(baselineB.shouldSuppressCompletionReview(db: env.db, taskId: stewardB.id, hasPendingBlock: true) == false)

        // If B recorded a `warn` checkpoint (conflict / ambiguity needing user attention in B), do NOT suppress
        _ = try env.tasks.addCheckpoint(taskId: stewardB.id, summary: "Conflict on dev branch needs human decision", level: .warn)
        #expect(baselineB.shouldSuppressCompletionReview(db: env.db, taskId: stewardB.id, hasPendingBlock: false) == false)

        // Terminal requester A wakes up from B's receipt, acks all unread inbox, finishes work without sending further outbound inbox -> do NOT suppress A!
        let baselineA = TaskCollabWakeBaseline.capture(db: env.db, taskId: taskA.id)
        _ = try env.tasks.ackAllUnreadInbox(taskId: taskA.id)
        _ = receiptToA
        #expect(baselineA.shouldSuppressCompletionReview(db: env.db, taskId: taskA.id, hasPendingBlock: false) == false)

        // 5. SystemPromptEnvelope parser cleanly separates slimmed wake header from inbox payload body
        let dispatchPrompt = "[PiTask Task Dispatch] (time=2026-12-29T03:12:25Z) Internal task message(s) below.\n- #794 [ok/milestone] from T-111: [双后台本地完成]"
        let parsedDispatch = try #require(ParsedSystemPromptEnvelope.parse(dispatchPrompt))
        #expect(parsedDispatch.kind == .taskDispatch)
        #expect(parsedDispatch.headerLine.hasPrefix("[PiTask Task Dispatch]"))
        #expect(parsedDispatch.payloadBody == "- #794 [ok/milestone] from T-111: [双后台本地完成]")

        let manualFeed = "Please process these 2 unread inbox items and acknowledge them:\n- #1 [ok/report] Done\n- #2 [warn/alert] Check"
        let parsedManual = try #require(ParsedSystemPromptEnvelope.parse(manualFeed))
        #expect(parsedManual.kind == .manualInboxFeed)
        #expect(parsedManual.payloadBody.hasPrefix("- #1 [ok/report] Done"))

        #expect(ParsedSystemPromptEnvelope.parse("普通用户消息，不应该被识别为系统唤醒信封") == nil)
        #expect(ParsedSystemPromptEnvelope.parse("Please check README.md") == nil)
    }
}
