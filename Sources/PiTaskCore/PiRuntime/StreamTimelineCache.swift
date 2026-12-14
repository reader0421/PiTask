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

    public mutating func evict(_ id: String) { loaded.removeValue(forKey: id) }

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
