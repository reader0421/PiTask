import Foundation
import Testing
@testable import PiTaskCore

@Suite("Archived task job lifecycle & inbox repeat cooldown")
struct LifecycleAndRepeatTests {
    private func makeTempEnv() throws -> (PiTaskEnvironment, URL) {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("pitask-lifecycle-tests-\(UUID().uuidString.prefix(8))", isDirectory: true)
        let paths = PiTaskPaths(
            dataDir: root.appendingPathComponent("data", isDirectory: true),
            appSupportDir: root.appendingPathComponent("support", isDirectory: true),
            cacheDir: root.appendingPathComponent("cache", isDirectory: true)
        )
        let env = try PiTaskEnvironment(paths: paths)
        _ = try env.initializeWorkspace()
        return (env, root)
    }

    @Test("Archiving pauses active jobs, transfer hands them to a live task, scheduler skips inactive owners")
    func archivePausesAndTransfersJobs() async throws {
        let (env, root) = try makeTempEnv()
        defer { try? FileManager.default.removeItem(at: root) }
        let scheduler = SchedulerEngine(env: env)

        let old = try env.tasks.createTask(id: "T-OLD", title: "Retired release")
        let steward = try env.tasks.createTask(id: "T-STEWARD", title: "Steward")
        let monitor = try scheduler.createJob(id: "JOB-MON", title: "Monitor", shellCommand: "echo hi", taskId: old.id)
        let paused = try scheduler.createJob(id: "JOB-IDLE", title: "Idle", shellCommand: "echo idle", taskId: old.id)
        _ = try scheduler.updateJobStatus(paused.id, status: .paused)

        // Transfer moves active + paused jobs; archiving then has nothing left to pause.
        let moved = try env.tasks.transferJobs(fromTaskId: old.id, toTaskId: steward.id)
        #expect(Set(moved) == [monitor.id, paused.id])
        #expect(try scheduler.requireJob(monitor.id).taskId == steward.id)
        #expect(throws: PiTaskError.self) { try env.tasks.transferJobs(fromTaskId: steward.id, toTaskId: steward.id) }

        // Archiving the steward pauses (not cancels) its remaining active job.
        _ = try env.tasks.updateTask(steward.id, status: .archived)
        let afterArchive = try scheduler.requireJob(monitor.id)
        #expect(afterArchive.status == .paused)
        #expect(afterArchive.lastSummary.contains("auto-paused"))
        #expect(throws: PiTaskError.self) { try scheduler.reassignJob(monitor.id, toTaskId: steward.id) }

        // Reassign to a live task, then simulate an owner archived outside updateTask: tick pauses instead of running.
        let live = try env.tasks.createTask(id: "T-LIVE", title: "Live")
        _ = try scheduler.reassignJob(monitor.id, toTaskId: live.id)
        _ = try scheduler.updateJobStatus(monitor.id, status: .active)
        try env.db.execute("UPDATE tasks SET status = 'archived' WHERE id = ?;", bindings: [.text(live.id)])
        await scheduler.tickOnce(now: Date().addingTimeInterval(3600))
        let skipped = try scheduler.requireJob(monitor.id)
        #expect(skipped.status == .paused)
        #expect(skipped.runCount == 0)

        // Messages to inactive tasks are kept but flagged.
        let sent = try env.tasks.sendInbox(toTaskId: live.id, summary: "late report")
        #expect(sent.targetInactive == true)
    }

    @Test("Acked alert refs repeat into a cooldown (visible, counted, no wake); escalation and expiry wake")
    func repeatCooldownDefersButNeverSilences() async throws {
        let (env, root) = try makeTempEnv()
        defer { try? FileManager.default.removeItem(at: root) }
        let task = try env.tasks.createTask(id: "T-OPS", title: "Ops", wakePolicy: .always)
        let runtime = PiRuntimeManager(env: env)
        let wake = InboxWakeCoordinator(env: env, runtime: runtime, debounceOverrideMs: 600_000)
        defer { Task { await wake.cancelAll() } }

        let t0 = Date()
        let first = try env.tasks.sendInbox(toTaskId: task.id, kind: .alert, summary: "503 storm", ref: "wb:503", level: .warn, now: t0)
        #expect(first.cooldownUntil == nil)
        #expect(try await wake.handleInboxArrival(first) == true)
        _ = try env.tasks.ackInbox(id: first.message.id, now: t0.addingTimeInterval(10))

        // Same signal 5 minutes later: stored as unread, counted, but deferred.
        let repeat1 = try env.tasks.sendInbox(toTaskId: task.id, kind: .alert, summary: "503 storm again", ref: "wb:503", level: .warn, now: t0.addingTimeInterval(300))
        #expect(repeat1.deduplicated == false)
        #expect(repeat1.cooldownUntil != nil)
        #expect(repeat1.message.repeatCount == 2)
        #expect(try await wake.handleInboxArrival(repeat1) == false)

        // Further repeats fold into the same unread message.
        let repeat2 = try env.tasks.sendInbox(toTaskId: task.id, kind: .alert, summary: "503 storm x3", ref: "wb:503", level: .warn, now: t0.addingTimeInterval(600))
        #expect(repeat2.deduplicated == true)
        #expect(repeat2.message.id == repeat1.message.id)
        #expect(repeat2.message.repeatCount == 3)
        #expect(repeat2.message.summary == "503 storm x3")
        #expect(try await wake.handleInboxArrival(repeat2) == false)

        // Not yet due before the cooldown expires.
        #expect(try env.tasks.dueDeferredInboxIds(now: t0.addingTimeInterval(1200)).isEmpty)
        // After expiry the persistent signal becomes due and wakes once.
        #expect(try env.tasks.dueDeferredInboxIds(now: t0.addingTimeInterval(3700)) == [repeat1.message.id])
        let released = try #require(try env.tasks.releaseDeferredWake(id: repeat1.message.id))
        #expect(released.wakeAfter.isEmpty)
        #expect(released.repeatCount == 3)
        #expect(try await wake.handleInboxArrival(InboxSendResult(message: released, deduplicated: false)) == true)

        // Escalation (warn -> error) during cooldown wakes immediately.
        _ = try env.tasks.ackInbox(id: released.id, now: t0.addingTimeInterval(3800))
        let deferred = try env.tasks.sendInbox(toTaskId: task.id, kind: .alert, summary: "still 503", ref: "wb:503", level: .warn, now: t0.addingTimeInterval(3900))
        #expect(deferred.cooldownUntil != nil)
        let escalated = try env.tasks.sendInbox(toTaskId: task.id, kind: .alert, summary: "now 500s", ref: "wb:503", level: .error, now: t0.addingTimeInterval(3960))
        #expect(escalated.escalated == true)
        #expect(escalated.message.wakeAfter.isEmpty)
        #expect(try await wake.handleInboxArrival(escalated) == true)

        // Task-to-task messages and explicit cooldown 0 keep the old re-wake behaviour.
        let peer = try env.tasks.createTask(id: "T-PEER", title: "Peer")
        let spec = try env.tasks.sendInbox(toTaskId: task.id, fromTaskId: peer.id, kind: .milestone, summary: "spec v1", ref: "init:x", now: t0)
        _ = try env.tasks.ackInbox(id: spec.message.id, now: t0.addingTimeInterval(5))
        let addendum = try env.tasks.sendInbox(toTaskId: task.id, fromTaskId: peer.id, kind: .milestone, summary: "spec v2", ref: "init:x", now: t0.addingTimeInterval(60))
        #expect(addendum.cooldownUntil == nil)
        let optOut = try env.tasks.sendInbox(toTaskId: task.id, kind: .alert, summary: "raw", ref: "wb:503", level: .error, cooldownSeconds: 0, now: t0.addingTimeInterval(4000))
        #expect(optOut.cooldownUntil == nil)
    }
}
