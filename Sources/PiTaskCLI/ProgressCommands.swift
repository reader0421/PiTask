import Foundation
import PiTaskCore

enum ProgressCommands {
    // MARK: - Milestone Commands

    static func handleMilestone(_ parsed: ParsedArgs, env: PiTaskEnvironment) throws {
        let sub = try parsed.requirePositional(1, label: "subcommand")

        switch sub {
        case "list":
            let taskId = try parsed.option("task") ?? parsed.requirePositional(2, label: "task-id")
            let milestones = try env.tasks.listMilestones(taskId: taskId)
            if parsed.jsonOutput {
                try CLIOutput.printJSON(milestones)
            } else if milestones.isEmpty {
                print("No milestones on \(taskId).")
            } else {
                for m in milestones {
                    let readyTag = m.ready ? " [ready]" : (m.blockedBy.isEmpty ? "" : " [blocked:\(m.blockedBy.joined(separator: ","))]")
                    print("\(m.id)\t[\(m.status.rawValue)]\(readyTag)\t\(m.title)")
                }
            }

        case "add":
            let taskId = try parsed.option("task") ?? parsed.requirePositional(2, label: "task-id")
            let title = try parsed.requireOption("title")
            let deps = parsed.optionList("depends-on").flatMap { $0.split(separator: ",").map { String($0).trimmingCharacters(in: .whitespaces) } }.filter { !$0.isEmpty }
            let milestone = try env.tasks.addMilestone(
                taskId: taskId,
                id: parsed.option("id"),
                title: title,
                note: parsed.option("note") ?? "",
                dependsOn: deps
            )
            UnixSocketIPCClient.notify(socketURL: env.paths.socketFile, event: "db_changed", taskId: taskId)
            if parsed.jsonOutput {
                try CLIOutput.printJSON(milestone)
            } else {
                print("Added milestone \(milestone.id) to \(taskId)")
            }

        case "update":
            let taskId = try parsed.requireOption("task")
            let id = try parsed.option("id") ?? parsed.requirePositional(2, label: "milestone-id")
            let status = try parsed.option("status").map { raw -> MilestoneStatus in
                guard let s = MilestoneStatus(rawValue: raw) else {
                    throw PiTaskError.invalidInput("Invalid milestone status '\(raw)'.")
                }
                return s
            }
            let milestone = try env.tasks.updateMilestone(
                taskId: taskId,
                id: id,
                title: parsed.option("title"),
                status: status,
                note: parsed.option("note")
            )
            UnixSocketIPCClient.notify(socketURL: env.paths.socketFile, event: "db_changed", taskId: taskId)
            if parsed.jsonOutput {
                try CLIOutput.printJSON(milestone)
            } else {
                print("Updated milestone \(milestone.id) [\(milestone.status.rawValue)]")
            }

        case "dep-add":
            let taskId = try parsed.requireOption("task")
            let id = try parsed.option("id") ?? parsed.requirePositional(2, label: "milestone-id")
            let dependsOn = try parsed.requireOption("depends-on")
            let milestone = try env.tasks.addMilestoneDependency(taskId: taskId, milestoneId: id, dependsOnId: dependsOn)
            if parsed.jsonOutput {
                try CLIOutput.printJSON(milestone)
            } else {
                print("Added dependency \(id) -> \(dependsOn)")
            }

        case "dep-remove":
            let taskId = try parsed.requireOption("task")
            let id = try parsed.option("id") ?? parsed.requirePositional(2, label: "milestone-id")
            let dependsOn = try parsed.requireOption("depends-on")
            let milestone = try env.tasks.removeMilestoneDependency(taskId: taskId, milestoneId: id, dependsOnId: dependsOn)
            if parsed.jsonOutput {
                try CLIOutput.printJSON(milestone)
            } else {
                print("Removed dependency \(id) -> \(dependsOn)")
            }

        default:
            throw PiTaskError.invalidInput("Unknown `milestone` subcommand '\(sub)'.")
        }
    }

    // MARK: - Checkpoint Commands

    static func handleCheckpoint(_ parsed: ParsedArgs, env: PiTaskEnvironment) throws {
        let sub = try parsed.requirePositional(1, label: "subcommand")

        switch sub {
        case "list":
            let taskId = try parsed.option("task") ?? parsed.requirePositional(2, label: "task-id")
            let limit = parsed.option("limit").flatMap(Int.init) ?? 20
            let items = try env.tasks.listCheckpoints(taskId: taskId, limit: limit)
            if parsed.jsonOutput {
                try CLIOutput.printJSON(items)
            } else if items.isEmpty {
                print("No checkpoints on \(taskId).")
            } else {
                for cp in items {
                    let pct = cp.pct.map { " (\($0)%)" } ?? ""
                    print("#\(cp.id)\t[\(cp.level.rawValue)]\(pct)\t\(cp.createdAt)\t\(cp.summary)")
                }
            }

        case "add":
            let taskId = try parsed.option("task") ?? parsed.requirePositional(2, label: "task-id")
            let summary = try parsed.requireOption("summary")
            let level = try parsed.option("level").map { raw -> CheckpointLevel in
                guard let l = CheckpointLevel(rawValue: raw) else {
                    throw PiTaskError.invalidInput("Invalid level '\(raw)'.")
                }
                return l
            } ?? .ok
            let pct = parsed.option("pct").flatMap(Int.init)
            let cp = try env.tasks.addCheckpoint(
                taskId: taskId,
                summary: summary,
                level: level,
                pct: pct,
                actor: parsed.option("actor") ?? ProcessInfo.processInfo.environment["PITASK_ACTOR"] ?? "cli"
            )
            UnixSocketIPCClient.notify(socketURL: env.paths.socketFile, event: "db_changed", taskId: taskId)
            if parsed.jsonOutput {
                try CLIOutput.printJSON(cp)
            } else {
                print("Added checkpoint #\(cp.id) on \(taskId)")
            }

        default:
            throw PiTaskError.invalidInput("Unknown `checkpoint` subcommand '\(sub)'.")
        }
    }
}
