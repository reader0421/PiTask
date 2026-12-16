/// A presentation-only index into the original timeline. Never rewrite the session or its anchors.
public struct StreamTimelineRow: Identifiable, Sendable, Equatable {
    public let id: String
    public private(set) var range: Range<Int>
    public private(set) var thoughts = 0
    public private(set) var tools: [String: Int] = [:]
    public private(set) var runningTool: String?
    public var isGroup: Bool { range.count > 1 }

    private static func step(_ entry: StreamTimelineEntry) -> (segment: Int, tool: String?, running: Bool)? {
        switch entry {
        case let .message(_, segment, "assistant", text, thinking, images, _)
            where images.isEmpty && !thinking.isEmpty && text.allSatisfy(\.isWhitespace):
            return (segment, nil, false)
        case let .toolActivity(_, segment, name, summary, false, false, images, _) where images.isEmpty:
            switch name {
            case "read", "write", "edit", "bash": return (segment, name, summary == "Running…")
            default: return nil
            }
        default: return nil
        }
    }

    public static func make(from entries: [StreamTimelineEntry]) -> [Self] {
        var rows: [Self] = []
        var i = 0
        while i < entries.count {
            let start = i
            var row = Self(id: entries[i].id, range: i..<(i + 1))
            if let first = step(entries[i]) {
                while i < entries.count, let current = step(entries[i]), current.segment == first.segment {
                    if let tool = current.tool {
                        row.tools[tool, default: 0] += 1
                        if current.running { row.runningTool = tool }
                    } else {
                        row.thoughts += 1
                    }
                    i += 1
                }
                row.range = start..<i
            } else {
                i += 1
            }
            rows.append(row)
        }
        return rows
    }
}

/// Windowed pagination helper for long conversation timelines so opening or switching
/// long-horizon tasks renders only the latest rows first and expands older rows on demand.
public enum StreamTimelineWindow: Sendable {
    public static let defaultInitialCount = 60
    public static let loadMoreStep = 60

    public static func visibleRange(totalCount: Int, visibleLimit: Int) -> Range<Int> {
        guard totalCount > 0 else { return 0..<0 }
        let clampedLimit = max(1, min(totalCount, visibleLimit))
        return (totalCount - clampedLimit)..<totalCount
    }

    public static func hiddenCount(totalCount: Int, visibleLimit: Int) -> Int {
        visibleRange(totalCount: totalCount, visibleLimit: visibleLimit).lowerBound
    }

    public static func expandedLimit(
        totalCount: Int,
        currentLimit: Int,
        step: Int = loadMoreStep
    ) -> Int {
        guard totalCount > 0 else { return defaultInitialCount }
        let base = max(defaultInitialCount, currentLimit)
        return min(totalCount, base + max(1, step))
    }

    public static func limitToInclude(
        rowIndex: Int,
        totalCount: Int,
        currentLimit: Int,
        margin: Int = 10
    ) -> Int {
        guard totalCount > 0 else { return defaultInitialCount }
        let clampedIndex = max(0, min(totalCount - 1, rowIndex))
        let required = min(totalCount, (totalCount - clampedIndex) + max(0, margin))
        return max(currentLimit, required)
    }
}
