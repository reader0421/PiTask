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
}
