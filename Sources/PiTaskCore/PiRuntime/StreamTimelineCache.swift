import Foundation

/// Ignore events for unopened tasks. During the first read, hold live entries
/// separately from the frozen JSONL prefix until the two can be joined.
public struct StreamTimelineCache: Sendable {
    private var loaded: [String: [StreamTimelineEntry]] = [:]

    public struct Load: Sendable {
        fileprivate let id = UUID()
        fileprivate let taskId: String
        public let snapshot: StreamSegmentStore.TimelineSnapshot
    }

    private var loading: [String: Load] = [:]
    private var retries: [String: StreamSegmentStore.TimelineSnapshot] = [:]

    public init() {}

    public mutating func beginLoading(_ taskId: String, snapshot: () throws -> StreamSegmentStore.TimelineSnapshot) rethrows -> Load? {
        guard loading[taskId] == nil, loaded[taskId] == nil || retries[taskId] != nil else { return nil }
        let prefix = try retries.removeValue(forKey: taskId) ?? snapshot()
        let load = Load(taskId: taskId, snapshot: prefix)
        loading[taskId] = load
        if loaded[taskId] == nil { loaded[taskId] = [] }
        return load
    }

    @discardableResult
    public mutating func finishLoading(_ load: Load, history: [StreamTimelineEntry]?) -> Bool {
        let key = load.taskId
        guard loading[key]?.id == load.id else { return false }
        loading[key] = nil
        let live = loaded[key] ?? []
        guard let history else {
            // Retry the same prefix if local messages were buffered. Moving the
            // boundary to the new EOF could replay already buffered messages.
            if live.isEmpty { loaded[key] = nil } else { retries[key] = load.snapshot }
            return true
        }
        if live.isEmpty {
            loaded[key] = history
        } else {
            let liveIDs = Set(live.map(\.id))
            loaded[key] = history.filter { !liveIDs.contains($0.id) } + live
        }
        return true
    }


    public subscript(taskId: String) -> [StreamTimelineEntry]? { loaded[taskId] }

    public func isLoading(_ taskId: String) -> Bool {
        loading[taskId] != nil
    }

    public func isLoaded(_ taskId: String) -> Bool {
        loading[taskId] == nil && loaded[taskId] != nil
    }

    public mutating func loadIfNeeded(_ taskId: String, read: () throws -> [StreamTimelineEntry]) rethrows {
        guard loaded[taskId] == nil else { return }
        loaded[taskId] = try read()
    }

    private var pending: [String: [(id: String, text: String)]] = [:]

    public mutating func evict(_ id: String) {
        loading[id] = nil
        retries[id] = nil
        loaded.removeValue(forKey: id)
        clearEchoes(id)
    }

    public mutating func clearEchoes(_ task: String) { pending[task] = nil }

    public mutating func expectEcho(_ task: String, id: String, text: String) {
        guard loaded[task] != nil else { return }
        pending[task, default: []].append((id, text))
    }

    public mutating func cancelEcho(_ task: String, id: String) {
        pending[task]?.removeAll { $0.id == id }
    }

    // Steering can interrupt a queued follow-up. Match each local submission once,
    // not the last visible row, and never deduplicate unrelated history entries.
    // If an in-flight assistant turn finalized after the local steer bubble was inserted,
    // move the echoed user bubble to the tail so live order matches the persisted JSONL.
    public mutating func consumeEcho(_ task: String, text: String) -> Bool {
        guard let index = pending[task]?.firstIndex(where: { $0.text == text }) else { return false }
        let matched = pending[task]!.remove(at: index)
        if var entries = loaded[task],
           let entryIndex = entries.firstIndex(where: { $0.id == matched.id }),
           entryIndex < entries.count - 1
        {
            let entry = entries.remove(at: entryIndex)
            entries.append(entry)
            loaded[task] = entries
        }
        return true
    }

    public mutating func append(to taskId: String, _ entry: StreamTimelineEntry) {
        loaded[taskId]?.append(entry)
    }

    public mutating func updateTool(_ entry: StreamTimelineEntry, in taskId: String) {
        if let index = loaded[taskId]?.firstIndex(where: { $0.id == entry.id }) {
            loaded[taskId]?[index] = entry
        } else {
            append(to: taskId, entry)
        }
    }
}
