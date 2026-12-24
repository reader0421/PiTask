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
            if let batchJSON = parsed.option("batch-json"), !batchJSON.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                guard let data = batchJSON.data(using: .utf8) else {
                    throw PiTaskError.invalidInput("Invalid UTF-8 in --batch-json.")
                }
                let specs = try JSONDecoder().decode([MilestoneCreateSpec].self, from: data)
                let created = try env.tasks.addMilestonesBatch(taskId: taskId, specs: specs)
                UnixSocketIPCClient.notify(socketURL: env.paths.socketFile, event: "db_changed", taskId: taskId)
                if parsed.jsonOutput {
                    struct BatchMilestonePayload: Codable {
                        let createdCount: Int
                        let milestones: [MilestoneRecord]
                        enum CodingKeys: String, CodingKey {
                            case createdCount = "created_count"
                            case milestones
                        }
                    }
                    try CLIOutput.printJSON(BatchMilestonePayload(createdCount: created.count, milestones: created))
                } else {
                    print("Added \(created.count) milestone(s) to \(taskId):")
                    for m in created {
                        print("  \(m.id) [\(m.status.rawValue)] \(m.title)")
                    }
                }
                return
            }
            let title = try parsed.requireOption("title")
            let status = try parsed.option("status").map { raw -> MilestoneStatus in
                guard let s = MilestoneStatus(rawValue: raw) else {
                    throw PiTaskError.invalidInput("Invalid milestone status '\(raw)'.")
                }
                return s
            } ?? .pending
            let deps = parsed.optionList("depends-on").flatMap { $0.split(separator: ",").map { String($0).trimmingCharacters(in: .whitespaces) } }.filter { !$0.isEmpty }
            let milestone = try env.tasks.addMilestone(
                taskId: taskId,
                id: parsed.option("id"),
                title: title,
                status: status,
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
            let rawDepList = parsed.optionList("depends-on")
            let dependsOnUpdate: [String]?
            if !rawDepList.isEmpty {
                let parsedDeps = rawDepList
                    .flatMap { $0.split(separator: ",").map { String($0).trimmingCharacters(in: .whitespaces) } }
                    .filter { !$0.isEmpty && $0.lowercased() != "none" }
                dependsOnUpdate = parsedDeps
            } else {
                dependsOnUpdate = nil
            }
            let milestone = try env.tasks.updateMilestone(
                taskId: taskId,
                id: id,
                title: parsed.option("title"),
                status: status,
                note: parsed.option("note"),
                dependsOn: dependsOnUpdate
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
            UnixSocketIPCClient.notify(socketURL: env.paths.socketFile, event: "db_changed", taskId: taskId)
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
            UnixSocketIPCClient.notify(socketURL: env.paths.socketFile, event: "db_changed", taskId: taskId)
            if parsed.jsonOutput {
                try CLIOutput.printJSON(milestone)
            } else {
                print("Removed dependency \(id) -> \(dependsOn)")
            }

        case "delete":
            let taskId = try parsed.requireOption("task")
            let id = try parsed.option("id") ?? parsed.requirePositional(2, label: "milestone-id")
            try env.tasks.deleteMilestone(taskId: taskId, id: id)
            UnixSocketIPCClient.notify(socketURL: env.paths.socketFile, event: "db_changed", taskId: taskId)
            if parsed.jsonOutput {
                struct DeletedMilestonePayload: Codable {
                    let deleted: Bool
                    let taskId: String
                    let milestoneId: String
                    enum CodingKeys: String, CodingKey {
                        case deleted
                        case taskId = "task_id"
                        case milestoneId = "milestone_id"
                    }
                }
                try CLIOutput.printJSON(DeletedMilestonePayload(deleted: true, taskId: taskId, milestoneId: id))
            } else {
                print("Deleted milestone \(id) from task \(taskId)")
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
            var updatedMilestone: MilestoneRecord?
            if let mid = parsed.option("milestone")?.trimmingCharacters(in: .whitespacesAndNewlines), !mid.isEmpty {
                let msStatus = try parsed.option("milestone-status").map { raw -> MilestoneStatus in
                    guard let s = MilestoneStatus(rawValue: raw) else {
                        throw PiTaskError.invalidInput("Invalid milestone status '\(raw)'.")
                    }
                    return s
                }
                updatedMilestone = try env.tasks.updateMilestone(
                    taskId: taskId,
                    id: mid,
                    status: msStatus,
                    note: parsed.option("milestone-note")
                )
            }
            let syncHint = env.tasks.milestoneSyncHint(taskId: taskId)
            UnixSocketIPCClient.notify(socketURL: env.paths.socketFile, event: "db_changed", taskId: taskId)
            if parsed.jsonOutput {
                if updatedMilestone != nil || syncHint != nil {
                    var obj = try JSONSerialization.jsonObject(with: JSONEncoder().encode(cp)) as? [String: Any] ?? [:]
                    if let updatedMilestone,
                       let msObj = try JSONSerialization.jsonObject(with: JSONEncoder().encode(updatedMilestone)) as? [String: Any]
                    {
                        obj["milestone"] = msObj
                    }
                    if let syncHint {
                        obj["milestone_hint"] = syncHint
                    }
                    let data = try JSONSerialization.data(withJSONObject: ["ok": true, "data": obj], options: [.prettyPrinted, .sortedKeys])
                    print(String(decoding: data, as: UTF8.self))
                } else {
                    try CLIOutput.printJSON(cp)
                }
            } else {
                print("Added checkpoint #\(cp.id) on \(taskId)")
                if let updatedMilestone {
                    print("Updated milestone \(updatedMilestone.id) [\(updatedMilestone.status.rawValue)]")
                }
                if let syncHint {
                    print("Hint: \(syncHint)")
                }
            }

        default:
            throw PiTaskError.invalidInput("Unknown `checkpoint` subcommand '\(sub)'.")
        }
    }
}
