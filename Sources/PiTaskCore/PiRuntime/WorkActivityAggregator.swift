import Foundation

public struct DailyWorkActivity: Codable, Sendable, Equatable, Identifiable {
    public var id: String { date }
    public var date: String          // Local YYYY-MM-DD
    public var turns: Int
    public var toolCalls: Int
    public var taskCount: Int

    public var actions: Int { turns + toolCalls }

    enum CodingKeys: String, CodingKey {
        case date, turns
        case toolCalls = "tool_calls"
        case taskCount = "task_count"
    }
}

public struct RuntimeWorkActivity: Codable, Sendable, Equatable, Identifiable {
    public var id: String { runtimeKind }
    public var runtimeKind: String
    public var displayName: String
    public var turns: Int
    public var toolCalls: Int
    public var taskCount: Int

    public var actions: Int { turns + toolCalls }

    enum CodingKeys: String, CodingKey {
        case runtimeKind = "runtime_kind"
        case displayName = "display_name"
        case turns
        case toolCalls = "tool_calls"
        case taskCount = "task_count"
    }
}

public struct ProjectWorkActivity: Codable, Sendable, Equatable, Identifiable {
    public var id: String { projectId }
    public var projectId: String     // "" = unassigned / temporary
    public var projectName: String
    public var turns: Int
    public var toolCalls: Int
    public var taskCount: Int

    public var actions: Int { turns + toolCalls }

    enum CodingKeys: String, CodingKey {
        case projectId = "project_id"
        case projectName = "project_name"
        case turns
        case toolCalls = "tool_calls"
        case taskCount = "task_count"
    }
}

public struct TaskWorkActivity: Codable, Sendable, Equatable, Identifiable {
    public var id: String { taskId }
    public var taskId: String
    public var projectId: String
    public var turns: Int
    public var toolCalls: Int
    public var runtimes: [String]

    public var actions: Int { turns + toolCalls }

    enum CodingKeys: String, CodingKey {
        case taskId = "task_id"
        case projectId = "project_id"
        case turns
        case toolCalls = "tool_calls"
        case runtimes
    }
}

public struct WorkActivityReport: Codable, Sendable, Equatable {
    public var totalTurns: Int
    public var totalToolCalls: Int
    public var activeTasks: Int
    public var activeDays: Int
    public var currentStreak: Int
    public var longestStreak: Int
    public var daily: [DailyWorkActivity]
    public var byRuntime: [RuntimeWorkActivity]
    public var byProject: [ProjectWorkActivity]
    public var byTask: [TaskWorkActivity]
    public var generatedAt: String

    enum CodingKeys: String, CodingKey {
        case totalTurns = "total_turns"
        case totalToolCalls = "total_tool_calls"
        case activeTasks = "active_tasks"
        case activeDays = "active_days"
        case currentStreak = "current_streak"
        case longestStreak = "longest_streak"
        case daily
        case byRuntime = "by_runtime"
        case byProject = "by_project"
        case byTask = "by_task"
        case generatedAt = "generated_at"
    }

    public static let empty = WorkActivityReport(
        totalTurns: 0,
        totalToolCalls: 0,
        activeTasks: 0,
        activeDays: 0,
        currentStreak: 0,
        longestStreak: 0,
        daily: [],
        byRuntime: [],
        byProject: [],
        byTask: [],
        generatedAt: ""
    )
}

/// Pure, local cross-engine work activity aggregator scanning PiTask stream segment JSONL files
/// across Pi (`message`), Antigravity (`pitask_acp_event`), and Codex (`pitask_codex_event`).
/// Counts user turns, tool calls, active days, and streaks uniformly across all runtimes.
public enum WorkActivityAggregator {
    private struct ActivityBucket {
        var turns: Int = 0
        var toolCalls: Int = 0
        var tasks: Set<String> = []
        var runtimes: Set<String> = []

        var actions: Int { turns + toolCalls }
    }

    public static func aggregate(
        paths: PiTaskPaths,
        taskProjectMap: [String: String] = [:],
        projectNames: [String: String] = [:],
        days: Int? = nil,
        calendar: Calendar = .current,
        now: Date = Date()
    ) -> WorkActivityReport {
        let streamsDir = paths.appSupportDir.appendingPathComponent("streams", isDirectory: true)
        return aggregate(
            streamsDirectory: streamsDir,
            taskProjectMap: taskProjectMap,
            projectNames: projectNames,
            days: days,
            calendar: calendar,
            now: now
        )
    }

    public static func aggregate(
        streamsDirectory: URL,
        taskProjectMap: [String: String] = [:],
        projectNames: [String: String] = [:],
        days: Int? = nil,
        calendar: Calendar = .current,
        now: Date = Date()
    ) -> WorkActivityReport {
        let fm = FileManager.default
        guard fm.fileExists(atPath: streamsDirectory.path) else {
            return WorkActivityReport(
                totalTurns: 0,
                totalToolCalls: 0,
                activeTasks: 0,
                activeDays: 0,
                currentStreak: 0,
                longestStreak: 0,
                daily: [],
                byRuntime: [],
                byProject: [],
                byTask: [],
                generatedAt: ISO8601Clock.nowString(date: now)
            )
        }

        let dayFormatter = DateFormatter()
        dayFormatter.calendar = calendar
        dayFormatter.locale = Locale(identifier: "en_US_POSIX")
        dayFormatter.timeZone = calendar.timeZone
        dayFormatter.dateFormat = "yyyy-MM-dd"

        let cutoffDateKey: String?
        if let days, days > 0, let start = calendar.date(byAdding: .day, value: -(days - 1), to: calendar.startOfDay(for: now)) {
            cutoffDateKey = dayFormatter.string(from: start)
        } else {
            cutoffDateKey = nil
        }

        var dailyMap: [String: ActivityBucket] = [:]
        var runtimeMap: [String: ActivityBucket] = [:]
        var taskMap: [String: ActivityBucket] = [:]
        var totalTurns = 0
        var totalToolCalls = 0
        var activeTaskIds = Set<String>()

        guard let enumerator = fm.enumerator(
            at: streamsDirectory,
            includingPropertiesForKeys: [.isRegularFileKey],
            options: [.skipsHiddenFiles]
        ) else {
            return .empty
        }

        for case let fileURL as URL in enumerator {
            let name = fileURL.lastPathComponent
            guard name.hasPrefix("segment-"), name.hasSuffix(".jsonl") else { continue }
            let taskId = fileURL.deletingLastPathComponent().lastPathComponent
            guard let data = try? Data(contentsOf: fileURL), !data.isEmpty else { continue }

            var pendingSidebandCounts: [String: Int] = [:]
            var pendingActivityCounts: [String: Int] = [:]
            var lastValidDayKey: String?

            let content = String(decoding: data, as: UTF8.self)
            content.enumerateLines { line, _ in
                guard !line.isEmpty,
                      let lineData = line.data(using: .utf8),
                      let obj = try? JSONSerialization.jsonObject(with: lineData) as? [String: Any],
                      let type = obj["type"] as? String
                else { return }

                let msg = obj["message"] as? [String: Any]
                if let explicitDay = extractLocalDay(obj: obj, msg: msg, formatter: dayFormatter) {
                    lastValidDayKey = explicitDay
                }
                let dayKey = lastValidDayKey

                var turnDelta = 0
                var toolDelta = 0
                var runtimeKind: String?

                if type == "pitask_acp_event" || type == "pitask_codex_event" {
                    guard let kind = obj["kind"] as? String else { return }
                    let segRuntime = type == "pitask_codex_event"
                        ? AgentRuntimeKind.codexAppServer.rawValue
                        : AgentRuntimeKind.agyACP.rawValue

                    switch kind {
                    case "user_message":
                        pendingSidebandCounts.removeAll()
                        pendingActivityCounts.removeAll()
                        turnDelta = 1
                        runtimeKind = segRuntime
                    case "assistant_message":
                        pendingSidebandCounts.removeAll()
                        pendingActivityCounts.removeAll()
                    case "mcp_tool_result":
                        let toolName = (obj["tool_name"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? "tool"
                        if let act = pendingActivityCounts[toolName], act > 0 {
                            pendingActivityCounts[toolName] = act - 1
                        } else {
                            toolDelta = 1
                            runtimeKind = segRuntime
                            pendingSidebandCounts[toolName, default: 0] += 1
                        }
                    case "tool_activity":
                        let toolName = (obj["tool_name"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? "tool"
                        let isPiTask = (obj["is_pitask_tool"] as? Bool) ?? toolName.hasPrefix("pitask_")
                        if isPiTask, let sb = pendingSidebandCounts[toolName], sb > 0 {
                            pendingSidebandCounts[toolName] = sb - 1
                        } else {
                            toolDelta = 1
                            runtimeKind = segRuntime
                            if isPiTask {
                                pendingActivityCounts[toolName, default: 0] += 1
                            }
                        }
                    default:
                        break
                    }
                } else if type == "message",
                          let msg,
                          let role = msg["role"] as? String
                {
                    if role == "user" {
                        turnDelta = 1
                        runtimeKind = AgentRuntimeKind.pi.rawValue
                    } else if role == "toolResult" {
                        toolDelta = 1
                        runtimeKind = AgentRuntimeKind.pi.rawValue
                    }
                }

                guard turnDelta > 0 || toolDelta > 0, let runtimeKind else { return }

                if let cutoffDateKey {
                    guard let dayKey, dayKey >= cutoffDateKey else { return }
                }

                totalTurns += turnDelta
                totalToolCalls += toolDelta
                activeTaskIds.insert(taskId)

                if let dayKey {
                    var db = dailyMap[dayKey] ?? ActivityBucket()
                    db.turns += turnDelta
                    db.toolCalls += toolDelta
                    db.tasks.insert(taskId)
                    dailyMap[dayKey] = db
                }

                var rb = runtimeMap[runtimeKind] ?? ActivityBucket()
                rb.turns += turnDelta
                rb.toolCalls += toolDelta
                rb.tasks.insert(taskId)
                runtimeMap[runtimeKind] = rb

                var tb = taskMap[taskId] ?? ActivityBucket()
                tb.turns += turnDelta
                tb.toolCalls += toolDelta
                tb.runtimes.insert(runtimeKind)
                taskMap[taskId] = tb
            }
        }

        let dailyList = dailyMap.keys.sorted().map { key -> DailyWorkActivity in
            let b = dailyMap[key]!
            return DailyWorkActivity(
                date: key,
                turns: b.turns,
                toolCalls: b.toolCalls,
                taskCount: b.tasks.count
            )
        }

        let runtimeList = runtimeMap
            .map { (kind, b) in
                RuntimeWorkActivity(
                    runtimeKind: kind,
                    displayName: AgentRuntimeKind(rawValue: kind)?.shortName ?? kind,
                    turns: b.turns,
                    toolCalls: b.toolCalls,
                    taskCount: b.tasks.count
                )
            }
            .sorted {
                if $0.actions != $1.actions { return $0.actions > $1.actions }
                if $0.turns != $1.turns { return $0.turns > $1.turns }
                return $0.runtimeKind < $1.runtimeKind
            }

        let taskList = taskMap
            .map { (tid, b) in
                TaskWorkActivity(
                    taskId: tid,
                    projectId: taskProjectMap[tid] ?? "",
                    turns: b.turns,
                    toolCalls: b.toolCalls,
                    runtimes: b.runtimes.sorted()
                )
            }
            .sorted {
                if $0.actions != $1.actions { return $0.actions > $1.actions }
                if $0.turns != $1.turns { return $0.turns > $1.turns }
                return $0.taskId < $1.taskId
            }

        var projectBuckets: [String: ActivityBucket] = [:]
        for t in taskList {
            let pid = t.projectId
            var entry = projectBuckets[pid] ?? ActivityBucket()
            entry.turns += t.turns
            entry.toolCalls += t.toolCalls
            entry.tasks.insert(t.taskId)
            projectBuckets[pid] = entry
        }
        let projectList = projectBuckets
            .map { (pid, b) in
                let resolvedName = pid.isEmpty ? "" : (projectNames[pid] ?? pid)
                return ProjectWorkActivity(
                    projectId: pid,
                    projectName: resolvedName,
                    turns: b.turns,
                    toolCalls: b.toolCalls,
                    taskCount: b.tasks.count
                )
            }
            .sorted {
                if $0.actions != $1.actions { return $0.actions > $1.actions }
                if $0.turns != $1.turns { return $0.turns > $1.turns }
                return $0.projectId < $1.projectId
            }

        let streaks = computeStreaks(activeDateKeys: Set(dailyMap.keys), formatter: dayFormatter, calendar: calendar, now: now)

        return WorkActivityReport(
            totalTurns: totalTurns,
            totalToolCalls: totalToolCalls,
            activeTasks: activeTaskIds.count,
            activeDays: dailyMap.count,
            currentStreak: streaks.current,
            longestStreak: streaks.longest,
            daily: dailyList,
            byRuntime: runtimeList,
            byProject: projectList,
            byTask: taskList,
            generatedAt: ISO8601Clock.nowString(date: now)
        )
    }

    private static func computeStreaks(
        activeDateKeys: Set<String>,
        formatter: DateFormatter,
        calendar: Calendar,
        now: Date
    ) -> (current: Int, longest: Int) {
        guard !activeDateKeys.isEmpty else { return (0, 0) }
        let sortedDates = activeDateKeys.compactMap { formatter.date(from: $0) }.sorted()
        guard !sortedDates.isEmpty else { return (0, 0) }

        var longest = 1
        var run = 1
        for i in 1..<sortedDates.count {
            let diff = calendar.dateComponents([.day], from: sortedDates[i - 1], to: sortedDates[i]).day ?? 0
            if diff == 1 {
                run += 1
                longest = max(longest, run)
            } else if diff > 1 {
                run = 1
            }
        }

        // Current streak counts backwards from today (or yesterday if today hasn't had activity yet)
        let today = calendar.startOfDay(for: now)
        let todayKey = formatter.string(from: today)
        let yesterday = calendar.date(byAdding: .day, value: -1, to: today) ?? today
        let yesterdayKey = formatter.string(from: yesterday)

        var anchor: Date?
        if activeDateKeys.contains(todayKey) {
            anchor = today
        } else if activeDateKeys.contains(yesterdayKey) {
            anchor = yesterday
        }

        var current = 0
        if var cursor = anchor {
            while activeDateKeys.contains(formatter.string(from: cursor)) {
                current += 1
                guard let prev = calendar.date(byAdding: .day, value: -1, to: cursor) else { break }
                cursor = prev
            }
        }
        return (current, longest)
    }

    private static func extractLocalDay(obj: [String: Any], msg: [String: Any]?, formatter: DateFormatter) -> String? {
        let raw = obj["timestamp"] ?? msg?["timestamp"]
        if let str = raw as? String {
            if let dt = ISO8601Clock.parse(str) {
                return formatter.string(from: dt)
            }
            if str.count >= 10 {
                return String(str.prefix(10))
            }
        } else if let num = raw as? NSNumber {
            let val = num.doubleValue
            let secs = val > 1e11 ? val / 1000.0 : val
            return formatter.string(from: Date(timeIntervalSince1970: secs))
        }
        return nil
    }
}
