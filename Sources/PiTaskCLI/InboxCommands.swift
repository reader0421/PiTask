import Foundation
import PiTaskCore

enum InboxCommands {
    // MARK: - Inbox Commands

    static func handleInbox(_ parsed: ParsedArgs, env: PiTaskEnvironment) throws {
        let sub = try parsed.requirePositional(1, label: "subcommand")

        switch sub {
        case "list":
            let taskId = try parsed.option("task") ?? parsed.option("to") ?? parsed.requirePositional(2, label: "task-id")
            let state = try parsed.option("state").map { raw -> InboxState in
                guard let s = InboxState(rawValue: raw) else {
                    throw PiTaskError.invalidInput("Invalid inbox state '\(raw)'.")
                }
                return s
            }
            let msgs = try env.tasks.listInbox(taskId: taskId, state: state)
            if parsed.jsonOutput {
                try CLIOutput.printJSON(msgs)
            } else if msgs.isEmpty {
                print("Inbox is empty for \(taskId).")
            } else {
                for m in msgs {
                    print("#\(m.id)\t[\(m.state.rawValue)/\(m.level.rawValue)/\(m.kind.rawValue)]\t\(m.summary)")
                }
            }

        case "send":
            let toTask = try parsed.requireOption("to")
            let summary = try parsed.requireOption("summary")
            let kind = try parsed.option("kind").map { raw -> InboxKind in
                guard let k = InboxKind(rawValue: raw) else {
                    throw PiTaskError.invalidInput("Invalid inbox kind '\(raw)'.")
                }
                return k
            } ?? .report
            let level = try parsed.option("level").map { raw -> CheckpointLevel in
                guard let l = CheckpointLevel(rawValue: raw) else {
                    throw PiTaskError.invalidInput("Invalid level '\(raw)'.")
                }
                return l
            } ?? .ok
            func linkedID(_ key: String) throws -> Int64? {
                guard parsed.option(key) != nil || parsed.hasFlag(key) else { return nil }
                guard let id = Int64(try parsed.requireOption(key)), id > 0 else { throw PiTaskError.invalidInput("Invalid --\(key)") }
                return id
            }
            let result = try env.tasks.sendInbox(
                toTaskId: toTask,
                fromTaskId: parsed.option("from") ?? "",
                kind: kind,
                summary: summary,
                payloadJson: parsed.option("payload") ?? "{}",
                replyTo: try linkedID("reply-to"), checkpoint: try linkedID("checkpoint"), suppressWake: parsed.hasFlag("no-wake"),
                ref: parsed.option("ref") ?? "",
                level: level,
                actor: parsed.option("actor") ?? ProcessInfo.processInfo.environment["PITASK_ACTOR"] ?? "cli"
            )
            _ = UnixSocketIPCClient.sendFrame(socketURL: env.paths.socketFile, frame: IPCNotificationFrame(
                event: result.deduplicated ? "inbox_updated" : "inbox_received", taskId: toTask,
                requestId: String(result.message.id)))
            if parsed.jsonOutput {
                try CLIOutput.printJSON(result)
            } else {
                let tag = result.deduplicated ? " (deduplicated)" : ""
                print("Sent inbox #\(result.message.id) to \(toTask)\(tag)")
            }

        case "ack":
            if parsed.hasFlag("all") {
                let taskId = parsed.option("task") ?? parsed.option("to") ?? ProcessInfo.processInfo.environment["PITASK_TASK_ID"] ?? ""
                guard !taskId.isEmpty else {
                    throw PiTaskError.invalidInput("Missing required option --task <task-id> when using --all.")
                }
                let result = try env.tasks.ackAllUnreadInbox(taskId: taskId)
                UnixSocketIPCClient.notify(socketURL: env.paths.socketFile, event: "db_changed", taskId: taskId)
                if parsed.jsonOutput {
                    try CLIOutput.printJSON(result)
                } else {
                    print("Acked \(result.ackedCount) unread inbox message(s) for \(taskId)")
                }
                break
            }

            let rawIdTokens: [String] = {
                var tokens: [String] = []
                for opt in parsed.optionList("ids") {
                    tokens.append(contentsOf: opt.split(separator: ",").map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty })
                }
                if parsed.positionals.count > 2 {
                    for pos in parsed.positionals.dropFirst(2) {
                        tokens.append(contentsOf: pos.split(separator: ",").map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty })
                    }
                }
                return tokens
            }()

            guard !rawIdTokens.isEmpty else {
                throw PiTaskError.invalidInput("Missing required inbox ID(s). Use `<id...>`, `--ids <id1,id2,...>`, or `--all --task <task-id>`.")
            }

            let parsedIds: [Int64] = try rawIdTokens.map { token in
                guard let id = Int64(token) else {
                    throw PiTaskError.invalidInput("Invalid inbox ID '\(token)'.")
                }
                return id
            }

            if parsedIds.count == 1 && parsed.optionList("ids").isEmpty {
                let msg = try env.tasks.ackInbox(id: parsedIds[0])
                UnixSocketIPCClient.notify(socketURL: env.paths.socketFile, event: "db_changed", taskId: msg.toTaskId)
                if parsed.jsonOutput {
                    try CLIOutput.printJSON(msg)
                } else {
                    print("Acked inbox #\(msg.id)")
                }
            } else {
                let result = try env.tasks.ackInboxBatch(ids: parsedIds)
                let taskIds = Set(result.messages.map(\.toTaskId))
                for tid in taskIds {
                    UnixSocketIPCClient.notify(socketURL: env.paths.socketFile, event: "db_changed", taskId: tid)
                }
                if parsed.jsonOutput {
                    try CLIOutput.printJSON(result)
                } else {
                    let idList = result.ackedIds.map { "#\($0)" }.joined(separator: ", ")
                    print("Acked \(result.ackedCount) inbox message(s): \(idList)")
                }
            }

        default:
            throw PiTaskError.invalidInput("Unknown `inbox` subcommand '\(sub)'.")
        }
    }

    // MARK: - Todo Commands

    static func handleTodo(_ parsed: ParsedArgs, env: PiTaskEnvironment) throws {
        let sub = try parsed.requirePositional(1, label: "subcommand")

        func resolveProjectId(_ raw: String?) -> String? {
            guard let raw else { return nil }
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { return nil }
            if trimmed.lowercased() == "none" || trimmed.lowercased() == "null" {
                return ""
            }
            if let project = try? env.projects.resolveProject(trimmed, includeArchived: true) {
                return project.id
            }
            return trimmed
        }

        func normalizeTaskArg(_ raw: String?) -> String? {
            guard let raw else { return nil }
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { return nil }
            if trimmed.lowercased() == "none" || trimmed.lowercased() == "null" {
                return nil
            }
            return trimmed
        }

        switch sub {
        case "list":
            let status = try parsed.option("status").map { raw -> TodoStatus in
                guard let s = TodoStatus(rawValue: raw) else {
                    throw PiTaskError.invalidInput("Invalid todo status '\(raw)'.")
                }
                return s
            }
            let unassignedOnly = parsed.hasFlag("unassigned")
            let projectOpt = resolveProjectId(parsed.option("project"))
            let todos = try env.todos.list(
                taskId: unassignedOnly ? nil : normalizeTaskArg(parsed.option("task")),
                projectId: projectOpt,
                status: status,
                unassignedTaskOnly: unassignedOnly
            )
            if parsed.jsonOutput {
                try CLIOutput.printJSON(todos)
            } else if todos.isEmpty {
                print("No todos found.")
            } else {
                for td in todos {
                    print("\(td.id)\t[\(td.status.rawValue)]\t\(td.title)")
                }
            }

        case "add":
            let title = try parsed.option("title") ?? parsed.requirePositional(2, label: "title")
            let taskId = normalizeTaskArg(parsed.option("task"))
            let projectId = resolveProjectId(parsed.option("project")) ?? ""
            let sourceTaskId = normalizeTaskArg(parsed.option("source-task"))
            let todo = try env.todos.add(
                title: title,
                taskId: taskId,
                sourceTaskId: sourceTaskId,
                projectId: projectId,
                dueAt: parsed.option("due") ?? "",
                note: parsed.option("note") ?? "",
                actor: parsed.option("actor") ?? "cli"
            )
            UnixSocketIPCClient.notify(socketURL: env.paths.socketFile, event: "db_changed", taskId: todo.taskId)
            if parsed.jsonOutput {
                try CLIOutput.printJSON(todo)
            } else {
                print("Added todo \(todo.id): \(todo.title)")
            }

        case "update":
            let id = try parsed.requirePositional(2, label: "todo-id")
            let status = try parsed.option("status").map { raw -> TodoStatus in
                guard let s = TodoStatus(rawValue: raw) else {
                    throw PiTaskError.invalidInput("Invalid todo status '\(raw)'.")
                }
                return s
            }
            let taskUpdate: String?? = parsed.option("task").map { raw in
                let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
                if trimmed.isEmpty || trimmed.lowercased() == "none" || trimmed.lowercased() == "null" {
                    return nil
                }
                return trimmed
            }
            let projectUpdate: String? = resolveProjectId(parsed.option("project"))
            let dueUpdate: String? = parsed.option("due").map { raw in
                let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
                return (trimmed.lowercased() == "none" || trimmed.lowercased() == "null") ? "" : trimmed
            }
            let todo = try env.todos.update(
                id: id,
                title: parsed.option("title"),
                note: parsed.option("note"),
                dueAt: dueUpdate,
                status: status,
                taskId: taskUpdate,
                projectId: projectUpdate
            )
            UnixSocketIPCClient.notify(socketURL: env.paths.socketFile, event: "db_changed", taskId: todo.taskId)
            if parsed.jsonOutput {
                try CLIOutput.printJSON(todo)
            } else {
                print("Updated todo \(todo.id): \(todo.title)")
            }

        case "done":
            let id = try parsed.requirePositional(2, label: "todo-id")
            let todo = try env.todos.updateStatus(id: id, status: .done, note: parsed.option("note"))
            UnixSocketIPCClient.notify(socketURL: env.paths.socketFile, event: "db_changed", taskId: todo.taskId)
            if parsed.jsonOutput {
                try CLIOutput.printJSON(todo)
            } else {
                print("Completed todo \(todo.id)")
            }

        case "dismiss":
            let id = try parsed.requirePositional(2, label: "todo-id")
            let todo = try env.todos.updateStatus(id: id, status: .dismissed, note: parsed.option("note"))
            UnixSocketIPCClient.notify(socketURL: env.paths.socketFile, event: "db_changed", taskId: todo.taskId)
            if parsed.jsonOutput {
                try CLIOutput.printJSON(todo)
            } else {
                print("Dismissed todo \(todo.id)")
            }

        default:
            throw PiTaskError.invalidInput("Unknown `todo` subcommand '\(sub)'.")
        }
    }
}
