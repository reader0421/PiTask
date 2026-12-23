import Foundation
import PiTaskCore

enum HistoryCommands {
    static func handleUsage(_ parsed: ParsedArgs, env: PiTaskEnvironment) throws {
        let days = parsed.option("days").flatMap(Int.init)
        let tasks = (try? env.tasks.listTasks()) ?? []
        let projects = (try? env.projects.list(includeArchived: true)) ?? []
        let taskProjectMap = Dictionary(uniqueKeysWithValues: tasks.map { ($0.id, $0.projectId) })
        var projectNames: [String: String] = [:]
        for p in projects {
            projectNames[p.id] = p.name
            projectNames[p.slug] = p.name
        }
        let report = WorkActivityAggregator.aggregate(
            paths: env.paths,
            taskProjectMap: taskProjectMap,
            projectNames: projectNames,
            days: days
        )
        if parsed.jsonOutput {
            try CLIOutput.printJSON(report)
        } else {
            print("Work Activity: \(report.totalTurns) turns, \(report.totalToolCalls) tool calls across \(report.activeTasks) tasks (\(report.activeDays) active days, streak \(report.currentStreak)d / best \(report.longestStreak)d)")
            if !report.byRuntime.isEmpty {
                let runtimeSummary = report.byRuntime
                    .map { "\($0.displayName): \($0.turns) turns / \($0.toolCalls) tools" }
                    .joined(separator: " | ")
                print("  Runtimes: \(runtimeSummary)")
            }
            if !report.daily.isEmpty {
                print("\nDaily:")
                for d in report.daily.suffix(14) {
                    print("  \(d.date)  turns=\(d.turns)  tools=\(d.toolCalls)  tasks=\(d.taskCount)")
                }
            }
        }
    }

    // MARK: - Conversation History Search & Read

    static func handleHistory(_ parsed: ParsedArgs, env: PiTaskEnvironment) throws {
        let sub = try parsed.requirePositional(1, label: "subcommand")
        let segStore = StreamSegmentStore(db: env.db, paths: env.paths)

        switch sub {
        case "search":
            let taskId = try parsed.option("task") ?? parsed.requirePositional(2, label: "task-id")
            let query = try parsed.requireOption("query")
            let roleList = parsed.optionList("role").flatMap { raw in
                raw.split(separator: ",").map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
            }
            let roles: Set<String>? = roleList.isEmpty ? nil : Set(roleList)
            let segment = parsed.option("segment").flatMap(Int.init)
            let since = parsed.option("since")
            let limit = parsed.option("limit").flatMap(Int.init) ?? 10
            let offset = parsed.option("offset").flatMap(Int.init) ?? 0
            let expandTop = parsed.option("expand-top").flatMap(Int.init) ?? 0
            let before = parsed.option("before").flatMap(Int.init) ?? 1
            let after = parsed.option("after").flatMap(Int.init) ?? 1
            let maxChars = parsed.option("max-chars").flatMap(Int.init) ?? 4000

            let result = try segStore.searchHistory(
                taskId: taskId,
                query: query,
                roles: roles,
                segment: segment,
                since: since,
                limit: limit,
                offset: offset,
                expandTop: expandTop,
                before: before,
                after: after,
                maxCharsPerEntry: maxChars
            )
            if parsed.jsonOutput {
                try CLIOutput.printJSON(result)
            } else if result.hits.isEmpty {
                print("No history matches for '\(query)' in \(taskId).")
            } else {
                print("Total hits: \(result.totalHits)")
                for h in result.hits {
                    let vis = h.visibleToModel ? "visible" : "archived"
                    let toolTag = h.tool.map { "/\($0)" } ?? ""
                    print("[seg \(h.segment)#\(h.entryId)] (\(h.role)\(toolTag), \(vis)) \(h.snippet)")
                }
            }

        case "read":
            let taskId = try parsed.option("task") ?? parsed.requirePositional(2, label: "task-id")
            guard let segStr = parsed.option("segment"), let segment = Int(segStr) else {
                throw PiTaskError.invalidInput("Missing required integer --segment <n>.")
            }
            let entryId = try parsed.requireOption("entry")
            let before = parsed.option("before").flatMap(Int.init) ?? 2
            let after = parsed.option("after").flatMap(Int.init) ?? 2

            let result = try segStore.readHistoryAround(
                taskId: taskId,
                segment: segment,
                entryId: entryId,
                before: before,
                after: after
            )
            if parsed.jsonOutput {
                try CLIOutput.printJSON(result)
            } else {
                for e in result.entries {
                    let marker = e.entryId == result.targetEntryId ? ">>>" : "   "
                    print("\(marker) [seg \(e.segment)#\(e.entryId)] \(e.role): \(e.content)")
                }
            }

        default:
            throw PiTaskError.invalidInput("Unknown `history` subcommand '\(sub)'.")
        }
    }
}
