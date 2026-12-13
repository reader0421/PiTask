/// Content growth is not a request to leave the live end of the conversation.
public struct StreamFollowPolicy: Equatable, Sendable {
    public private(set) var following = true
    public private(set) var interacting = false

    public init() {}

    public mutating func jumpToLatest() { self = Self() }
    public mutating func browseHistory() { following = false }
    public mutating func setInteracting(_ value: Bool) { interacting = value }

    public mutating func moved(by delta: Double, remaining: Double, hasOverflow: Bool) {
        if !hasOverflow { following = true; return }
        guard interacting else { return }
        if delta < 0 && remaining > 36 { following = false }
        if delta > 0 && remaining <= 18 { following = true }
    }
}
