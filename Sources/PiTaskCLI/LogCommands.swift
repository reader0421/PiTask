import Foundation
import PiTaskCore

enum LogCommands {
    // MARK: - Live Log Streams

    static func handle(_ parsed: ParsedArgs, env: PiTaskEnvironment) throws {
        let sub = try parsed.requirePositional(1, label: "subcommand")

        switch sub {
        case "create", "open":
            let taskId = parsed.option("task") ?? ProcessInfo.processInfo.environment["PITASK_TASK_ID"] ?? ""
            guard !taskId.isEmpty else {
                throw PiTaskError.invalidInput("Missing required option --task <task-id>.")
            }
            let title = try parsed.option("title") ?? parsed.requirePositional(2, label: "title")
            let pid: Int32? = try parsed.option("pid").map { raw in
                guard let v = Int32(raw), v > 0 else {
                    throw PiTaskError.invalidInput("Invalid --pid '\(raw)'.")
                }
                return v
            }
            let record = try env.logs.create(
                taskId: taskId,
                title: title,
                command: parsed.option("command") ?? parsed.option("cmd") ?? "",
                pid: pid,
                customId: parsed.option("id"),
                note: parsed.option("note") ?? ""
            )
            UnixSocketIPCClient.notify(socketURL: env.paths.socketFile, event: "db_changed", taskId: taskId)
            if parsed.jsonOutput {
                try CLIOutput.printJSON(record)
            } else {
                print("Created log stream \(record.id): \(record.filePath)")
            }

        case "list":
            let taskId = parsed.option("task")
            let status = try parsed.option("status").map { raw -> LogStreamStatus in
                guard let s = LogStreamStatus(rawValue: raw) else {
                    throw PiTaskError.invalidInput("Invalid log status '\(raw)'. Expected active|finished|failed|archived.")
                }
                return s
            }
            let records = try env.logs.list(
                taskId: taskId,
                status: status,
                includeArchived: parsed.hasFlag("include-archived") || parsed.hasFlag("all")
            )
            if parsed.jsonOutput {
                try CLIOutput.printJSON(records)
            } else if records.isEmpty {
                print("No log streams found.")
            } else {
                for rec in records {
                    print("\(rec.id)\t[\(rec.status.rawValue)]\t\(rec.taskId)\t\(rec.title)\t\(rec.filePath)")
                }
            }

        case "tail":
            let id = try parsed.requirePositional(2, label: "log-id")
            let lines = parsed.option("lines").flatMap(Int.init) ?? 100
            let result = try env.logs.tail(id: id, lines: lines)
            if parsed.jsonOutput {
                try CLIOutput.printJSON(result)
            } else {
                print(result.content)
            }

        case "update":
            let id = try parsed.requirePositional(2, label: "log-id")
            let status = try parsed.option("status").map { raw -> LogStreamStatus in
                guard let s = LogStreamStatus(rawValue: raw) else {
                    throw PiTaskError.invalidInput("Invalid log status '\(raw)'. Expected active|finished|failed|archived.")
                }
                return s
            }
            let pid: Int32? = try parsed.option("pid").map { raw in
                guard let v = Int32(raw), v > 0 else {
                    throw PiTaskError.invalidInput("Invalid --pid '\(raw)'.")
                }
                return v
            }
            let updated = try env.logs.update(
                id: id,
                title: parsed.option("title"),
                status: status,
                pid: pid,
                note: parsed.option("note")
            )
            UnixSocketIPCClient.notify(socketURL: env.paths.socketFile, event: "db_changed", taskId: updated.taskId)
            if parsed.jsonOutput {
                try CLIOutput.printJSON(updated)
            } else {
                print("Updated log stream \(updated.id) [\(updated.status.rawValue)]")
            }

        case "delete":
            let id = try parsed.requirePositional(2, label: "log-id")
            let existing = try env.logs.require(id: id)
            try env.logs.delete(id: id, removeFile: true)
            UnixSocketIPCClient.notify(socketURL: env.paths.socketFile, event: "db_changed", taskId: existing.taskId)
            if parsed.jsonOutput {
                try CLIOutput.printJSON(["deleted": id])
            } else {
                print("Deleted log stream \(id)")
            }

        case "clean", "purge":
            let reconciled = (try? env.logs.reconcileExitedProcesses()) ?? 0
            let removed: Int
            if parsed.hasFlag("all-finished") || parsed.hasFlag("all") {
                removed = try env.logs.purgeFinished(taskId: parsed.option("task"))
            } else {
                let days = parsed.option("days").flatMap(Int.init) ?? 14
                removed = try env.logs.purgeExpired(olderThanDays: days)
            }
            UnixSocketIPCClient.notify(socketURL: env.paths.socketFile, event: "db_changed")
            struct LogCleanResult: Codable { let reconciled: Int; let removed: Int }
            if parsed.jsonOutput {
                try CLIOutput.printJSON(LogCleanResult(reconciled: reconciled, removed: removed))
            } else {
                print("Reconciled \(reconciled) exited stream(s), removed \(removed) finished log stream(s).")
            }

        default:
            throw PiTaskError.invalidInput("Unknown `log` subcommand '\(sub)'.")
        }
    }
}
