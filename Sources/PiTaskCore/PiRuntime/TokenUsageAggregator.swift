import Foundation

public struct DailyTokenUsage: Codable, Sendable, Equatable, Identifiable {
    public var id: String { date }
    public var date: String          // Local YYYY-MM-DD
    public var input: Int64
    public var output: Int64
    public var cacheRead: Int64
    public var cacheWrite: Int64
    public var total: Int64
    public var turns: Int

    enum CodingKeys: String, CodingKey {
        case date, input, output
        case cacheRead = "cache_read"
        case cacheWrite = "cache_write"
        case total, turns
    }
}

public struct ModelTokenUsage: Codable, Sendable, Equatable, Identifiable {
    public var id: String { modelKey }
    public var modelKey: String      // provider/model
    public var provider: String
    public var model: String
    public var input: Int64
    public var output: Int64
    public var cacheRead: Int64
    public var cacheWrite: Int64
    public var total: Int64
    public var turns: Int

    enum CodingKeys: String, CodingKey {
        case modelKey = "model_key"
        case provider, model, input, output
        case cacheRead = "cache_read"
        case cacheWrite = "cache_write"
        case total, turns
    }
}

public struct TaskTokenUsage: Codable, Sendable, Equatable, Identifiable {
    public var id: String { taskId }
    public var taskId: String
    public var projectId: String
    public var input: Int64
    public var output: Int64
    public var cacheRead: Int64
    public var cacheWrite: Int64
    public var total: Int64
    public var turns: Int

    enum CodingKeys: String, CodingKey {
        case taskId = "task_id"
        case projectId = "project_id"
        case input, output
        case cacheRead = "cache_read"
        case cacheWrite = "cache_write"
        case total, turns
    }
}

public struct ProjectTokenUsage: Codable, Sendable, Equatable, Identifiable {
    public var id: String { projectId }
    public var projectId: String     // "" = unassigned / temporary
    public var projectName: String
    public var input: Int64
    public var output: Int64
    public var cacheRead: Int64
    public var cacheWrite: Int64
    public var total: Int64
    public var turns: Int
    public var taskCount: Int

    enum CodingKeys: String, CodingKey {
        case projectId = "project_id"
        case projectName = "project_name"
        case input, output
        case cacheRead = "cache_read"
        case cacheWrite = "cache_write"
        case total, turns
        case taskCount = "task_count"
    }
}

public struct TokenUsageReport: Codable, Sendable, Equatable {
    public var totalInput: Int64
    public var totalOutput: Int64
    public var totalCacheRead: Int64
    public var totalCacheWrite: Int64
    public var totalTokens: Int64
    public var totalTurns: Int
    public var activeDays: Int
    public var currentStreak: Int
    public var longestStreak: Int
    public var daily: [DailyTokenUsage]
    public var byModel: [ModelTokenUsage]
    public var byProject: [ProjectTokenUsage]
    public var byTask: [TaskTokenUsage]
    public var generatedAt: String

    enum CodingKeys: String, CodingKey {
        case totalInput = "total_input"
        case totalOutput = "total_output"
        case totalCacheRead = "total_cache_read"
        case totalCacheWrite = "total_cache_write"
        case totalTokens = "total_tokens"
        case totalTurns = "total_turns"
        case activeDays = "active_days"
        case currentStreak = "current_streak"
        case longestStreak = "longest_streak"
        case daily
        case byModel = "by_model"
        case byProject = "by_project"
        case byTask = "by_task"
        case generatedAt = "generated_at"
    }

    public var cacheHitRate: Double {
        let denom = totalInput + totalCacheRead
        guard denom > 0 else { return 0 }
        return Double(totalCacheRead) / Double(denom)
    }

    public static let empty = TokenUsageReport(
        totalInput: 0,
        totalOutput: 0,
        totalCacheRead: 0,
        totalCacheWrite: 0,
        totalTokens: 0,
        totalTurns: 0,
        activeDays: 0,
        currentStreak: 0,
        longestStreak: 0,
        daily: [],
        byModel: [],
        byProject: [],
        byTask: [],
        generatedAt: ""
    )
}

/// Pure, local token usage aggregator scanning PiTask stream segment JSONL files (`streams/<id>/segment-*.jsonl`).
/// Reports token counts only (no billing/pricing estimates).
public enum TokenUsageAggregator {
    private struct MutableBucket {
        var input: Int64 = 0
        var output: Int64 = 0
        var cacheRead: Int64 = 0
        var cacheWrite: Int64 = 0
        var total: Int64 = 0
        var turns: Int = 0

        mutating func add(input: Int64, output: Int64, cacheRead: Int64, cacheWrite: Int64, total: Int64) {
            self.input += input
            self.output += output
            self.cacheRead += cacheRead
            self.cacheWrite += cacheWrite
            self.total += total
            self.turns += 1
        }
    }

    public static func aggregate(
        paths: PiTaskPaths,
        taskProjectMap: [String: String] = [:],
        projectNames: [String: String] = [:],
        days: Int? = nil,
        calendar: Calendar = .current,
        now: Date = Date()
    ) -> TokenUsageReport {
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
    ) -> TokenUsageReport {
        let fm = FileManager.default
        guard fm.fileExists(atPath: streamsDirectory.path) else {
            return TokenUsageReport(
                totalInput: 0, totalOutput: 0, totalCacheRead: 0, totalCacheWrite: 0,
                totalTokens: 0, totalTurns: 0, activeDays: 0, currentStreak: 0, longestStreak: 0,
                daily: [], byModel: [], byProject: [], byTask: [], generatedAt: ISO8601Clock.nowString(date: now)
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

        var dailyMap: [String: MutableBucket] = [:]
        var modelMap: [String: (provider: String, model: String, bucket: MutableBucket)] = [:]
        var taskMap: [String: MutableBucket] = [:]
        var grand = MutableBucket()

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

            // Fast line-by-line scan skipping lines without `"usage"`
            let content = String(decoding: data, as: UTF8.self)
            content.enumerateLines { line, _ in
                guard line.contains("\"usage\""),
                      let lineData = line.data(using: .utf8),
                      let obj = try? JSONSerialization.jsonObject(with: lineData) as? [String: Any],
                      let msg = obj["message"] as? [String: Any],
                      (msg["role"] as? String) == "assistant",
                      let usage = msg["usage"] as? [String: Any]
                else { return }

                let inp = int64Val(usage["input"])
                let out = int64Val(usage["output"])
                let cr = int64Val(usage["cacheRead"])
                let cw = int64Val(usage["cacheWrite"])
                let rawTotal = int64Val(usage["totalTokens"])
                let tot = rawTotal > 0 ? rawTotal : (inp + out + cr + cw)
                guard tot > 0 else { return }

                let dayKey = extractLocalDay(obj: obj, msg: msg, formatter: dayFormatter) ?? "unknown"
                if let cutoffDateKey, dayKey != "unknown", dayKey < cutoffDateKey {
                    return
                }

                grand.add(input: inp, output: out, cacheRead: cr, cacheWrite: cw, total: tot)
                if dayKey != "unknown" {
                    dailyMap[dayKey, default: MutableBucket()].add(input: inp, output: out, cacheRead: cr, cacheWrite: cw, total: tot)
                }

                let provider = (msg["provider"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? "unknown"
                let model = (msg["model"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? "unknown"
                let modelKey = "\(provider)/\(model)"
                var entry = modelMap[modelKey] ?? (provider, model, MutableBucket())
                entry.bucket.add(input: inp, output: out, cacheRead: cr, cacheWrite: cw, total: tot)
                modelMap[modelKey] = entry

                taskMap[taskId, default: MutableBucket()].add(input: inp, output: out, cacheRead: cr, cacheWrite: cw, total: tot)
            }
        }

        let dailyList = dailyMap.keys.sorted().map { key -> DailyTokenUsage in
            let b = dailyMap[key]!
            return DailyTokenUsage(
                date: key,
                input: b.input,
                output: b.output,
                cacheRead: b.cacheRead,
                cacheWrite: b.cacheWrite,
                total: b.total,
                turns: b.turns
            )
        }

        let modelList = modelMap.values
            .map { item in
                ModelTokenUsage(
                    modelKey: "\(item.provider)/\(item.model)",
                    provider: item.provider,
                    model: item.model,
                    input: item.bucket.input,
                    output: item.bucket.output,
                    cacheRead: item.bucket.cacheRead,
                    cacheWrite: item.bucket.cacheWrite,
                    total: item.bucket.total,
                    turns: item.bucket.turns
                )
            }
            .sorted { $0.total > $1.total }

        let taskList = taskMap
            .map { (tid, b) in
                TaskTokenUsage(
                    taskId: tid,
                    projectId: taskProjectMap[tid] ?? "",
                    input: b.input,
                    output: b.output,
                    cacheRead: b.cacheRead,
                    cacheWrite: b.cacheWrite,
                    total: b.total,
                    turns: b.turns
                )
            }
            .sorted { $0.total > $1.total }

        var projectBuckets: [String: (bucket: MutableBucket, tasks: Set<String>)] = [:]
        for t in taskList {
            let pid = t.projectId
            var entry = projectBuckets[pid] ?? (MutableBucket(), [])
            entry.bucket.input += t.input
            entry.bucket.output += t.output
            entry.bucket.cacheRead += t.cacheRead
            entry.bucket.cacheWrite += t.cacheWrite
            entry.bucket.total += t.total
            entry.bucket.turns += t.turns
            entry.tasks.insert(t.taskId)
            projectBuckets[pid] = entry
        }
        let projectList = projectBuckets
            .map { (pid, entry) in
                let resolvedName: String
                if pid.isEmpty {
                    resolvedName = ""
                } else {
                    resolvedName = projectNames[pid] ?? pid
                }
                return ProjectTokenUsage(
                    projectId: pid,
                    projectName: resolvedName,
                    input: entry.bucket.input,
                    output: entry.bucket.output,
                    cacheRead: entry.bucket.cacheRead,
                    cacheWrite: entry.bucket.cacheWrite,
                    total: entry.bucket.total,
                    turns: entry.bucket.turns,
                    taskCount: entry.tasks.count
                )
            }
            .sorted { $0.total > $1.total }

        let streaks = computeStreaks(activeDateKeys: Set(dailyMap.keys), formatter: dayFormatter, calendar: calendar, now: now)

        return TokenUsageReport(
            totalInput: grand.input,
            totalOutput: grand.output,
            totalCacheRead: grand.cacheRead,
            totalCacheWrite: grand.cacheWrite,
            totalTokens: grand.total,
            totalTurns: grand.turns,
            activeDays: dailyMap.count,
            currentStreak: streaks.current,
            longestStreak: streaks.longest,
            daily: dailyList,
            byModel: modelList,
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

    private static func extractLocalDay(obj: [String: Any], msg: [String: Any], formatter: DateFormatter) -> String? {
        let raw = obj["timestamp"] ?? msg["timestamp"]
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

    private static func int64Val(_ raw: Any?) -> Int64 {
        if let n = raw as? Int64 { return n }
        if let n = raw as? Int { return Int64(n) }
        if let n = raw as? Double { return Int64(n) }
        if let n = raw as? NSNumber { return n.int64Value }
        return 0
    }
}
