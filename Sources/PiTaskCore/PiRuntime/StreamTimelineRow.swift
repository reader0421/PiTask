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
        let trimmed = toolName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !trimmed.hasPrefix("pitask_") else { return nil }
        let lower = trimmed.lowercased()

        switch lower {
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

        if trimmed.contains("\n") || trimmed.contains(" && ") || trimmed.contains(" | ") || trimmed.contains(" ; ") {
            return "bash"
        }

        for prefix in ["file ", "read ", "view ", "list ", "search ", "grep ", "find "] where lower.hasPrefix(prefix) {
            return "read"
        }
        for prefix in ["edit ", "patch ", "replace "] where lower.hasPrefix(prefix) {
            return "edit"
        }
        for prefix in ["write ", "create file "] where lower.hasPrefix(prefix) {
            return "write"
        }
        for prefix in ["mcp tool ", "mcp_", "mcp__"] where lower.hasPrefix(prefix) {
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
        ] where lower.hasPrefix(prefix) {
            return "bash"
        }
        for prefix in ["run ", "web ", "fetch ", "subagent ", "browser "] where lower.hasPrefix(prefix) {
            return "step"
        }
        return nil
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
                        if current.running {
                            row.runningCount += 1
                            row.runningTool = tool
                            row.runningToolName = current.rawName
                        } else {
                            row.completedTools[tool, default: 0] += 1
                        }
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
