import Testing
@testable import PiTaskCore

struct StreamFollowPolicyTests {
    @Test func layoutGrowthDoesNotPauseFollow() {
        var state = StreamFollowPolicy()
        state.moved(by: -150, remaining: 800, hasOverflow: true)
        #expect(state.following)
        state.setInteracting(true)
        state.moved(by: 0, remaining: 400, hasOverflow: true)
        #expect(state.following)
        state.moved(by: -50, remaining: 450, hasOverflow: true)
        #expect(!state.following)
        state.setInteracting(false)
        state.moved(by: 450, remaining: 0, hasOverflow: true)
        #expect(!state.following)
    }

    @Test func browsingResumesOnlyOnReturnOrExplicitJump() {
        var state = StreamFollowPolicy()
        state.setInteracting(true)
        state.moved(by: -20, remaining: 20, hasOverflow: true)
        #expect(state.following)
        state.moved(by: -30, remaining: 50, hasOverflow: true)
        #expect(!state.following)
        state.moved(by: 20, remaining: 30, hasOverflow: true)
        #expect(!state.following)
        state.moved(by: 15, remaining: 15, hasOverflow: true)
        #expect(state.following)
        state.browseHistory()
        #expect(!state.following)
        state.jumpToLatest()
        #expect(state.following && !state.interacting)
    }
}
