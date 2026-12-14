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
}
