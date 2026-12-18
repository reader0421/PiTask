import Foundation
import Testing
@testable import PiTaskCore

struct StreamTimelineCacheTests {
    private func message(_ id: String) -> StreamTimelineEntry {
        .message(id: id, segmentIndex: 1, role: "user", text: id, thinking: "", images: [], timestamp: "")
    }

    @Test func remoteSendBeforeSelectionKeepsPriorHistory() {
        var cache = StreamTimelineCache()
        cache.loadIfNeeded("a") { [message("old")] }
        cache.append(to: "a", message("remote"))
        cache.loadIfNeeded("a") { Issue.record("Unexpected second load"); return [] }
        #expect(cache["a"]?.map(\.id) == ["old", "remote"])
    }

    @Test func backgroundEventsCannotCreatePartialCache() {
        var cache = StreamTimelineCache()
        cache.append(to: "b", message("new"))
        cache.updateTool(.toolActivity(id: "tool", segmentIndex: 1, toolName: "read", summary: "ok", isPiTaskTool: false, isError: false, images: [], timestamp: ""), in: "b")
        #expect(cache["b"] == nil)
        enum Failure: Error { case unavailable }
        do {
            try cache.loadIfNeeded("b") { throw Failure.unavailable }
        } catch {}
        #expect(cache["b"] == nil)
        cache.loadIfNeeded("b") { [message("old"), message("new")] }
        #expect(cache["b"]?.map(\.id) == ["old", "new"])
    }

    @Test func consumeEchoReordersSteerBubbleAfterFinalizedAssistantTurn() {
        var cache = StreamTimelineCache()
        cache.loadIfNeeded("t") { [message("u1")] }

        // User submits a steer message while the previous assistant turn is still streaming
        cache.expectEcho("t", id: "u2-local", text: "proceed")
        cache.append(to: "t", .message(id: "u2-local", segmentIndex: 1, role: "user", text: "proceed", thinking: "", images: [], timestamp: ""))

        // In-flight assistant turn completes and appends after the optimistic user bubble
        cache.append(to: "t", .message(id: "a1", segmentIndex: 1, role: "assistant", text: "confirm?", thinking: "", images: [], timestamp: ""))
        #expect(cache["t"]?.map(\.id) == ["u1", "u2-local", "a1"])

        // Pi now processes the steer turn and echoes the user message; cache reorders it to the tail
        #expect(cache.consumeEcho("t", text: "proceed") == true)
        #expect(cache["t"]?.map(\.id) == ["u1", "a1", "u2-local"])
    }

    @Test func tracksLoadingAndLoadedStatesAcrossBeginFinishAndEvict() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("pitask-cache-load-\(UUID().uuidString.prefix(8))", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let paths = PiTaskPaths(
            dataDir: root.appendingPathComponent("data", isDirectory: true),
            appSupportDir: root.appendingPathComponent("support", isDirectory: true),
            cacheDir: root.appendingPathComponent("cache", isDirectory: true)
        )
        let env = try PiTaskEnvironment(paths: paths, initializeStorage: true)
        let task = try env.tasks.createTask(title: "Loading State Task")
        let segStore = StreamSegmentStore(db: env.db, paths: env.paths)

        var cache = StreamTimelineCache()
        #expect(!cache.isLoading(task.id))
        #expect(!cache.isLoaded(task.id))

        let load = try #require(try cache.beginLoading(task.id) {
            try segStore.timelineSnapshot(taskId: task.id)
        })
        #expect(load.snapshot.isEmptyOnDisk == true)
        #expect(cache.isLoading(task.id) == true)
        #expect(cache.isLoaded(task.id) == false)

        #expect(cache.finishLoading(load, history: [message("m1")]) == true)
        #expect(cache.isLoading(task.id) == false)
        #expect(cache.isLoaded(task.id) == true)
        #expect(cache[task.id]?.map(\.id) == ["m1"])

        cache.evict(task.id)
        #expect(cache.isLoading(task.id) == false)
        #expect(cache.isLoaded(task.id) == false)
    }
}
