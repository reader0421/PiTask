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
        // Seed a passive wake event with $3.50 and a subscription wake event with $12.00
        try env.db.execute(
            "INSERT INTO task_wake_events (task_id, trigger_source, occurred_at, cost_usd, wake_source_kind) VALUES (?, 'inbox:1', ?, 3.5, 'passive_inbox');",
            bindings: [.text(task.id), .text(nowStr)]
        )
        try env.db.execute(
            "INSERT INTO task_wake_events (task_id, trigger_source, occurred_at, cost_usd, wake_source_kind) VALUES (?, 'sub:SUB-1:1', ?, 12.0, 'subscription');",
            bindings: [.text(task.id), .text(nowStr)]
        )

        // Passive daily wake cost must ONLY count passive_inbox ($3.50), never subscription ($12.00)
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
}
