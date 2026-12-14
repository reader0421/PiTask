import Foundation
import PiTaskCore

enum SessionCommands {
    static let help = """
    pitask session — Temporary conversations and project references

      pitask session create [--json]
      pitask session list [--json]
      pitask session show <session-id> [--json]
      pitask session references <session-or-task-id> [--json]
      pitask session reference <session-or-task-id> --project <project-ref> [--json]
      pitask session promote <session-id> [--json]

    Promotion only requests a confirmation form in PiTask.app. It never creates a task directly.
    References do not change the primary project or grant repository access.
    """

    static func handle(_ args: ParsedArgs, env: PiTaskEnvironment) throws {
        func output(_ session: TemporarySessionRecord) {
            print("\(session.id)\t\(session.title)\t\(session.path)")
        }
        let sub = try args.requirePositional(1, label: "session-command")
        switch sub {
        case "create":
            let record = try env.sessions.create()
            UnixSocketIPCClient.notify(socketURL: env.paths.socketFile, event: "db_changed")
            if args.jsonOutput { try CLIOutput.printJSON(record) } else { output(record) }
        case "list":
            let records = try env.sessions.list()
            if args.jsonOutput { try CLIOutput.printJSON(records) } else { records.forEach(output) }
        case "show":
            let record = try env.sessions.require(args.requirePositional(2, label: "session-id"))
            if args.jsonOutput { try CLIOutput.printJSON(record) } else { output(record) }
        case "reference", "references":
            let id = try args.requirePositional(2, label: "session-or-task-id")
            _ = try env.streamOwner(id)
            if sub == "reference" {
                let project = try env.projects.resolveProject(args.requireOption("project"))
                guard !project.archived else { throw PiTaskError.invalidInput("Project is archived") }
                try env.sessions.addProject(id, projectId: project.id)
                UnixSocketIPCClient.notify(socketURL: env.paths.socketFile, event: "session_references", taskId: id)
            }
            let ids = try env.sessions.projectIds(for: id)
            if args.jsonOutput { try CLIOutput.printJSON(ids) } else { print(ids.joined(separator: "\n")) }
        case "promote":
            let session = try env.sessions.require(args.requirePositional(2, label: "session-id"))
            guard UnixSocketIPCClient.sendFrame(socketURL: env.paths.socketFile,
                frame: IPCNotificationFrame(event: "session_promote_requested", taskId: session.id)) else {
                throw PiTaskError.notReady("Open PiTask.app to confirm promotion")
            }
            if args.jsonOutput { try CLIOutput.printJSON(["session_id": session.id, "status": "confirmation_requested"]) }
            else { print("Requested confirmation in PiTask.app: \(session.id)") }
        default: throw PiTaskError.invalidInput(help)
        }
    }
}
