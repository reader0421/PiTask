/// A presentation-only index into the original timeline. Never rewrite the session or its anchors.
public struct StreamTimelineRow: Identifiable, Sendable {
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
