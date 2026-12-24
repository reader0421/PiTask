/// A presentation-only index into the original timeline. Never rewrite the session or its anchors.
public struct StreamTimelineRow: Identifiable, Sendable, Equatable {
    public let id: String
    public private(set) var range: Range<Int>
    public private(set) var thoughts = 0
    public private(set) var tools: [String: Int] = [:]
    public private(set) var completedTools: [String: Int] = [:]
    public private(set) var runningTool: String?
    public private(set) var runningToolName: String?
    public private(set) var runningCount = 0
    public var completedStepCount: Int { max(0, range.count - runningCount) }
    public var isGroup: Bool { range.count > 1 }

    public static func classifyActivityBucket(_ toolName: String) -> String? {
        let utf8 = toolName.utf8
        guard let start = utf8.firstIndex(where: { !isASCIIWhitespace($0) }) else { return nil }
        var end = utf8.endIndex
        while end > start {
            let prev = utf8.index(before: end)
            if isASCIIWhitespace(utf8[prev]) {
                end = prev
            } else {
                break
            }
        }

        // Fall back to Unicode whitespace trimming only if the outer edge is non-ASCII.
        if utf8[start] >= 0x80 || utf8[utf8.index(before: end)] >= 0x80 {
            let trimmed = toolName.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { return nil }
            return classifyTrimmedUTF8(trimmed.utf8)
        }
        return classifyTrimmedUTF8(utf8[start..<end])
    }

    @inline(__always)
    private static func isASCIIWhitespace(_ byte: UInt8) -> Bool {
        byte == 0x20 || byte == 0x09 || byte == 0x0A || byte == 0x0D
    }

    private static func classifyTrimmedUTF8<C: BidirectionalCollection>(_ slice: C) -> String? where C.Element == UInt8 {
        guard !slice.isEmpty else { return nil }

        // Only the leading bytes are needed for exact tool names (<= 26 bytes) and command prefixes (<= 12 bytes).
        // Avoids allocating/lowercasing multi-KB shell scripts in Codex/ACP tool names.
        var headBytes: [UInt8] = []
        headBytes.reserveCapacity(min(slice.count, 32))
        var isShort = true
        for byte in slice {
            if headBytes.count == 32 {
                isShort = false
                break
            }
            headBytes.append((byte >= 0x41 && byte <= 0x5A) ? (byte + 32) : byte)
        }
        let headLower = String(decoding: headBytes, as: UTF8.self)
        if headLower.hasPrefix("pitask_") { return nil }

        if isShort {
            switch headLower {
            case "read", "read_file", "view_file", "view_file_outline", "view_code_item",
                 "list_dir", "find_by_name", "grep_search", "search":
                return "read"
            case "edit", "edit_file", "replace_file_content", "multi_replace_file_content":
                return "edit"
            case "write", "write_file", "write_to_file", "create_file":
                return "write"
            case "bash", "run_command", "command_status", "send_command_input", "kill_command":
                return "bash"
            case "call_mcp_tool", "list_resources", "read_resource":
                return "mcp"
            case "update_steps", "update_focus", "search_web", "read_url_content",
                 "invoke_subagent", "manage_subagents", "manage_task", "send_message",
                 "schedule", "run_workflow", "browser":
                return "step"
            default:
                break
            }
        }

        if containsShellMultilineOrChain(slice) {
            return "bash"
        }

        for prefix in ["file ", "read ", "view ", "list ", "search ", "grep ", "find "] where headLower.hasPrefix(prefix) {
            return "read"
        }
        for prefix in ["edit ", "patch ", "replace "] where headLower.hasPrefix(prefix) {
            return "edit"
        }
        for prefix in ["write ", "create file "] where headLower.hasPrefix(prefix) {
            return "write"
        }
        for prefix in ["mcp tool ", "mcp_", "mcp__"] where headLower.hasPrefix(prefix) {
            return "mcp"
        }
        for prefix in [
            "terminal ", "command ", "execute ", "shell ",
            "git ", "for ", "while ", "if ", "cd ", "ls ", "cat ", "head ", "tail ",
            "rg ", "sed ", "awk ", "python", "node ", "npm ", "npx ", "pnpm ", "yarn ",
            "swift ", "xcodebuild ", "cargo ", "go ", "php ", "composer ",
            "curl ", "wget ", "echo ", "printf ", "mkdir ", "rm ", "cp ", "mv ", "chmod ",
            "sh ", "bash ", "zsh ", "docker ", "kubectl ", "make ", "cmake ",
            "mysql ", "psql ", "sqlite3 ", "redis-cli ", "wc ", "sort ", "uniq ", "cut ",
            "tr ", "xargs ", "stat ", "du ", "df ", "ps ", "lsof ", "pgrep ", "pkill ",
            "kill ", "open ", "which ", "env ", "jq ", "tar ", "zip ", "unzip ",
            "export ", "test ", "wb ", "pitask ", "/bin/", "/usr/", "./", "~/",
        ] where headLower.hasPrefix(prefix) {
            return "bash"
        }
        for prefix in ["run ", "web ", "fetch ", "subagent ", "browser "] where headLower.hasPrefix(prefix) {
            return "step"
        }
        return nil
    }

    /// Single-pass UTF-8 scan for `\n`, `" && "`, `" | "`, or `" ; "` without Foundation Unicode overhead.
    private static func containsShellMultilineOrChain<C: Collection>(_ bytes: C) -> Bool where C.Element == UInt8 {
        var state: UInt8 = 0 // 0=init, 1=saw ' ', 2=saw ' &', 3=saw ' &&', 4=saw ' |' or ' ;'
        for byte in bytes {
            if byte == 0x0A { return true } // '\n'
            switch state {
            case 0:
                if byte == 0x20 { state = 1 }
            case 1:
                if byte == 0x26 { state = 2 }       // '&'
                else if byte == 0x7C || byte == 0x3B { state = 4 } // '|' or ';'
                else if byte != 0x20 { state = 0 }
            case 2:
                if byte == 0x26 { state = 3 }       // " &&"
                else if byte == 0x20 { state = 1 }
                else { state = 0 }
            case 3, 4:
                if byte == 0x20 { return true }     // " && " / " | " / " ; "
                state = 0
            default:
                state = 0
            }
        }
        return false
    }

    private static func step(_ entry: StreamTimelineEntry) -> (segment: Int, tool: String?, rawName: String?, running: Bool)? {
        switch entry {
        case let .message(_, segment, "assistant", text, thinking, images, _)
            where images.isEmpty && !thinking.isEmpty && text.allSatisfy(\.isWhitespace):
            return (segment, nil, nil, false)
        case let .toolActivity(_, segment, name, summary, false, false, images, _) where images.isEmpty:
            guard let bucket = classifyActivityBucket(name) else { return nil }
            return (segment, bucket, name, summary == "Running…")
        default: return nil
        }
    }

    public static func singleLineActivityTitle(_ raw: String, maxLength: Int = 240) -> String {
        let collapsed = raw
            .replacingOccurrences(of: "\r\n", with: " ")
            .replacingOccurrences(of: "\n", with: " ")
            .replacingOccurrences(of: "\t", with: " ")
            .split(whereSeparator: \.isWhitespace)
            .joined(separator: " ")
        guard collapsed.count > maxLength else { return collapsed }
        return String(collapsed.prefix(maxLength - 1)) + "…"
    }

    private mutating func recordStep(_ current: (segment: Int, tool: String?, rawName: String?, running: Bool)) {
        if let tool = current.tool {
            tools[tool, default: 0] += 1
            if current.running {
                runningCount += 1
                runningTool = tool
                runningToolName = current.rawName
            } else {
                completedTools[tool, default: 0] += 1
            }
        } else {
            thoughts += 1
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
                    row.recordStep(current)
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

    /// O(1) incremental update matching `make(from:)` when one entry is appended to `entries`.
    public static func append(
        _ entry: StreamTimelineEntry,
        at index: Int,
        entries: [StreamTimelineEntry],
        to rows: inout [Self]
    ) {
        if let current = step(entry),
           let lastIdx = rows.indices.last,
           rows[lastIdx].range.upperBound == index,
           rows[lastIdx].range.lowerBound < entries.count,
           let prev = step(entries[rows[lastIdx].range.lowerBound]),
           prev.segment == current.segment
        {
            rows[lastIdx].recordStep(current)
            rows[lastIdx].range = rows[lastIdx].range.lowerBound..<(index + 1)
            return
        }
        var row = Self(id: entry.id, range: index..<(index + 1))
        if let current = step(entry) {
            row.recordStep(current)
        }
        rows.append(row)
    }
}

/// Windowed pagination helper for long conversation timelines so opening or switching
/// long-horizon tasks renders only the latest rows first and expands older rows on demand.
public enum StreamTimelineWindow: Sendable {
    public static let defaultInitialCount = 60
    public static let loadMoreStep = 60
    /// Soft ceiling for automatic in-session growth so newly appended rows keep the
    /// current top visible row anchored instead of evicting older rows and shrinking
    /// scroll content height while the user is actively viewing a task.
    public static let sessionGrowthSoftCap = 180

    public static func visibleRange(totalCount: Int, visibleLimit: Int) -> Range<Int> {
        guard totalCount > 0 else { return 0..<0 }
        let clampedLimit = max(1, min(totalCount, visibleLimit))
        return (totalCount - clampedLimit)..<totalCount
    }

    /// Resolves the visible row range using an optional top-row anchor captured when
    /// the task's timeline first rendered (or was last expanded).
    /// Preserves the top visible row as new rows append, up to `max(softCap, visibleLimit)` rows.
    public static func anchoredVisibleRange(
        totalCount: Int,
        visibleLimit: Int,
        anchoredStart: Int?,
        softCap: Int = sessionGrowthSoftCap
    ) -> Range<Int> {
        guard totalCount > 0 else { return 0..<0 }
        let tailRange = visibleRange(totalCount: totalCount, visibleLimit: visibleLimit)
        guard let anchoredStart else { return tailRange }
        let clampedAnchor = max(0, min(anchoredStart, tailRange.lowerBound))
        let maxAllowedVisible = max(softCap, max(defaultInitialCount, visibleLimit))
        let minAllowedStart = max(0, totalCount - maxAllowedVisible)
        return max(clampedAnchor, minAllowedStart)..<totalCount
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
