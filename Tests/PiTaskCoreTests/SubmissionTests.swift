import Testing
@testable import PiTaskCore

@Test func delayedSteerEchoesAreConsumedExactlyOnce() {
    var cache = StreamTimelineCache()
    cache.loadIfNeeded("a") { [] }
    cache.expectEcho("a", id: "1", text: "later")
    cache.expectEcho("a", id: "2", text: "now")
    cache.expectEcho("a", id: "3", text: "now")
    cache.append(to: "a", .toolActivity(id: "tool", segmentIndex: 1, toolName: "read", summary: "OK", isPiTaskTool: false, isError: false, images: [], timestamp: ""))
    let matches = ["b", "a", "a", "a"].map { cache.consumeEcho($0, text: "now") }
    #expect(matches == [false, true, true, false])
    cache.cancelEcho("a", id: "1")
    let cancelled = cache.consumeEcho("a", text: "later")
    #expect(!cancelled)
}
