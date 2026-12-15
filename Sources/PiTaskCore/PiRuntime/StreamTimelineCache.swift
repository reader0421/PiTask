/// Only a successful history read can create a cache entry. Background RPC events
/// for unopened tasks are already persisted by Pi and replayed on first selection.
public struct StreamTimelineCache: Sendable {
    private var loaded: [String: [StreamTimelineEntry]] = [:]

    public init() {}

    public subscript(taskId: String) -> [StreamTimelineEntry]? { loaded[taskId] }

    public mutating func loadIfNeeded(_ taskId: String, read: () throws -> [StreamTimelineEntry]) rethrows {
        guard loaded[taskId] == nil else { return }
        loaded[taskId] = try read()
    }

    private var pending: [String: [(id: String, text: String)]] = [:]

    public mutating func evict(_ id: String) {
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
