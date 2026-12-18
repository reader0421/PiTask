import Foundation

extension StreamSegmentStore {
    public func activeSegmentRelayMetrics(taskId: String) -> (compactionCount: Int, startedAt: String) {
        guard let segment = try? activeSegment(taskId: taskId) else { return (0, "") }
        let metrics = aggregate([segment])
        return (metrics.compactionCount, metrics.startedAt)
    }

    public func activeSegmentMetrics(taskId: String)
        -> (compactionCount: Int, startedAt: String, usage: TaskCumulativeUsageStats) {
        guard let segment = try? activeSegment(taskId: taskId) else {
            return (0, "", TaskCumulativeUsageStats())
        }
        let res = aggregate([segment])
        return (res.compactionCount, res.startedAt, res.total)
    }

    public func computeTaskCumulativeStats(taskId: String) -> TaskCumulativeUsageStats {
        sessionMetrics(taskId: taskId).total
    }

    public func sessionMetrics(taskId: String) -> (compactionCount: Int, startedAt: String, total: TaskCumulativeUsageStats) {
        aggregate((try? listSegments(taskId: taskId)) ?? [])
    }

    private func aggregate(_ segments: [StreamSegmentRecord])
        -> (compactionCount: Int, startedAt: String, total: TaskCumulativeUsageStats) {
        var total = TaskCumulativeUsageStats(segmentCount: segments.count)
        var activeCount = 0
        var startedAt = ""
        for segment in segments {
            let previousCount = total.compactionCount
            var pendingSidebandCounts: [String: Int] = [:]
            var pendingActivityCounts: [String: Int] = [:]
            try? forEachSessionLine(in: segment) { _, obj in
                guard case let .string(type) = obj["type"] else { return }
                if type == "compaction" || type == "auto_compaction" {
                    total.compactionCount += 1
                    return
                }
                if (type == "pitask_acp_event" || type == "pitask_codex_event"), case let .string(kind) = obj["kind"] {
                    if kind == "user_message" {
                        total.userMessages += 1
                        pendingSidebandCounts.removeAll()
                        pendingActivityCounts.removeAll()
                    } else if kind == "assistant_message" || kind == "usage_delta" {
                        if kind == "assistant_message" {
                            pendingSidebandCounts.removeAll()
                            pendingActivityCounts.removeAll()
                        }
                        if case let .object(usage) = obj["usage"] {
                            let inp = intVal(usage["input"])
                            let out = intVal(usage["output"])
                            let cr = intVal(usage["cacheRead"])
                            let cw = intVal(usage["cacheWrite"])
                            let tot = intVal(usage["totalTokens"])
                            total.inputTokens = sum(total.inputTokens, inp)
                            total.outputTokens = sum(total.outputTokens, out)
                            total.cacheReadTokens = sum(total.cacheReadTokens, cr)
                            total.cacheWriteTokens = sum(total.cacheWriteTokens, cw)
                            let tokens = tot > 0 ? tot : sum(sum(inp, out), sum(cr, cw))
                            total.totalTokens = sum(total.totalTokens, tokens)
                        }
                    } else if kind == "mcp_tool_result" {
                        let toolName = (obj["tool_name"].flatMap { if case let .string(s) = $0 { return s }; return nil }) ?? "tool"
                        if let act = pendingActivityCounts[toolName], act > 0 {
                            pendingActivityCounts[toolName] = act - 1
                        } else {
                            total.toolCalls += 1
                            pendingSidebandCounts[toolName, default: 0] += 1
                        }
                    } else if kind == "tool_activity" {
                        let toolName = (obj["tool_name"].flatMap { if case let .string(s) = $0 { return s }; return nil }) ?? "tool"
                        let isPiTask: Bool = {
                            if case let .bool(b) = obj["is_pitask_tool"] { return b }
                            return toolName.hasPrefix("pitask_")
                        }()
                        if isPiTask, let sb = pendingSidebandCounts[toolName], sb > 0 {
                            pendingSidebandCounts[toolName] = sb - 1
                        } else {
                            total.toolCalls += 1
                            if isPiTask {
                                pendingActivityCounts[toolName, default: 0] += 1
                            }
                        }
                    } else if kind == "compaction_divider" {
                        total.compactionCount += 1
                    }
                    return
                }
                guard type == "message",
                      case let .object(msg) = obj["message"],
                      case let .string(role) = msg["role"]
                else { return }
                if role == "user" {
                    total.userMessages += 1
                } else if role == "toolResult" {
                    total.toolCalls += 1
                } else if role == "assistant", case let .object(usage) = msg["usage"] {
                    let inp = intVal(usage["input"])
                    let out = intVal(usage["output"])
                    let cr = intVal(usage["cacheRead"])
                    let cw = intVal(usage["cacheWrite"])
                    let tot = intVal(usage["totalTokens"])
                    total.inputTokens = sum(total.inputTokens, inp)
                    total.outputTokens = sum(total.outputTokens, out)
                    total.cacheReadTokens = sum(total.cacheReadTokens, cr)
                    total.cacheWriteTokens = sum(total.cacheWriteTokens, cw)
                    let tokens = tot > 0 ? tot : sum(sum(inp, out), sum(cr, cw))
                    total.totalTokens = sum(total.totalTokens, tokens)
                    if case let .object(costObj) = usage["cost"], case let .number(c) = costObj["total"] {
                        total.cost += c
                    } else if case let .number(c) = usage["cost"] {
                        total.cost += c
                    }
                }
            }
            if segment.isActive {
                activeCount = total.compactionCount - previousCount
                startedAt = segment.createdAt
            }
        }
        return (activeCount, startedAt, total)
    }

    /// A malformed usage counter in a local JSONL must not crash the UI.
    private func sum(_ a: Int, _ b: Int) -> Int {
        let (value, overflow) = a.addingReportingOverflow(b)
        return overflow ? Int.max : value
    }

    private func intVal(_ value: JSONValue?) -> Int {
        guard case let .number(n) = value, let count = Int(exactly: n), count >= 0 else { return 0 }
        return count
    }
}
