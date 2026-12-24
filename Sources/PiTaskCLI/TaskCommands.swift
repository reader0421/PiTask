import Foundation
import PiTaskCore

enum TaskCommands {
    static func printJobLifecycle(paused: [String], transferred: [String]) {
        if !transferred.isEmpty { print("Transferred jobs: \(transferred.joined(separator: ", "))") }
        if !paused.isEmpty { print("Auto-paused jobs: \(paused.joined(separator: ", ")) (resume or `pitask job reassign <id> --task <task-id>`)") }
    }

    // MARK: - Task Commands

    static func handle(_ parsed: ParsedArgs, env: PiTaskEnvironment) throws {
        let sub = try parsed.requirePositional(1, label: "subcommand")

        switch sub {
        case "list":
            var projectId: String?
            if let projArg = parsed.option("project") {
                projectId = try env.projects.require(projArg).id
            }
            let status = try parsed.option("status").map { raw -> TaskStatus in
                guard let s = TaskStatus(rawValue: raw) else {
                    throw PiTaskError.invalidInput("Invalid task status '\(raw)'.")
                }
                return s
            }
            let kind = try parsed.option("kind").map { raw -> TaskKind in
                guard let k = TaskKind(rawValue: raw) else {
                    throw PiTaskError.invalidInput("Invalid task kind '\(raw)'. Expected standard or steward.")
                }
                return k
            }
            let tasks = try env.tasks.listTasks(projectId: projectId, status: status, kind: kind)
            if parsed.jsonOutput {
                try CLIOutput.printJSON(tasks)
            } else if tasks.isEmpty {
                print("No tasks found.")
            } else {
                for t in tasks {
                    let kindTag = t.kind == .steward ? " [steward]" : ""
                    print("\(t.id)\t[\(t.status.rawValue)]\(kindTag)\t\(t.title)")
                }
            }

        case "tree":
            var projectId: String?
            if let projArg = parsed.option("project") {
                projectId = try env.projects.require(projArg).id
            }
            let nodes = try env.tasks.buildTree(
                projectId: projectId,
                includeArchived: parsed.hasFlag("all") || parsed.hasFlag("include-archived")
            )
            if parsed.jsonOutput {
                try CLIOutput.printJSON(nodes)
            } else if nodes.isEmpty {
                print("No tasks found.")
            } else {
                func render(_ node: TaskTreeNode, indent: String) {
                    let kindTag = node.task.kind == .steward ? " [steward]" : ""
                    let ms = node.milestonesTotal > 0 ? " (\(node.milestonesDone)/\(node.milestonesTotal))" : ""
                    let inbox = node.unreadInboxCount > 0 ? " [inbox:\(node.unreadInboxCount)]" : ""
                    print("\(indent)- \(node.task.id) [\(node.task.status.rawValue)]\(kindTag) \(node.task.title)\(ms)\(inbox)")
                    for child in node.children {
                        render(child, indent: indent + "  ")
                    }
                }
                for root in nodes {
                    render(root, indent: "")
                }
            }

        case "show":
            let id = try parsed.requirePositional(2, label: "task-id")
            let task = try env.tasks.requireTask(id)
            if parsed.jsonOutput {
                try CLIOutput.printJSON(task)
            } else {
                print("\(task.id) · \(task.title)")
                print("  Kind:        \(task.kind.rawValue)")
                print("  Status:      \(task.status.rawValue)")
                print("  Wake Policy: \(task.wakePolicy.rawValue)")
                print("  Path:        \(env.paths.resolveRelativeDataPath(task.path).path)")
                if let parentId = task.parentId { print("  Parent:      \(parentId)") }
                if !task.projectId.isEmpty { print("  Project ID:  \(task.projectId)") }
                if !task.secondaryProjectIds.isEmpty {
                    print("  Secondary:   \(task.secondaryProjectIds.joined(separator: ", "))")
                }
            }

        case "brief":
            let id = try parsed.requirePositional(2, label: "task-id")
            let brief = try env.briefBuilder.build(taskId: id)
            if parsed.jsonOutput {
                try CLIOutput.printJSON(brief)
            } else {
                print("# Task Brief: \(brief.task.id) · \(brief.task.title)")
                print("Kind: \(brief.task.kind.rawValue) | Status: \(brief.task.status.rawValue) | Dir: \(brief.taskDir)")
                if let project = brief.project {
                    print("Project: \(project.name) (\(project.slug)) · Repos: \(project.repositories.count)")
                    for r in project.repositories {
                        print("  - \(r.slug): \(r.path)")
                    }
                } else {
                    print("Project: (none) · No bound repositories")
                }
                for sec in brief.secondaryProjects {
                    print("Secondary Project: \(sec.name) (\(sec.slug)) · Repos: \(sec.repositories.count)")
                    for r in sec.repositories {
                        print("  - \(r.slug): \(r.path)")
                    }
                }
                print("Milestones: \(brief.milestones.count) | Checkpoints: \(brief.recentCheckpoints.count) | Unread Inbox: \(brief.unreadInbox.count) | Secrets: \(brief.availableSecrets.count)")
            }

        case "handoff-prompt":
            let id = try parsed.requirePositional(2, label: "task-id")
            let brief = try env.briefBuilder.build(taskId: id)
            let langOpt = (parsed.option("lang") ?? "zh-Hans").lowercased()
            let lang: ExternalHandoffPromptBuilder.Language = langOpt.hasPrefix("en") ? .en : .zhHans
            let prompt = ExternalHandoffPromptBuilder.render(brief: brief, language: lang)
            if parsed.jsonOutput {
                try CLIOutput.printJSON([
                    "task_id": JSONValue.string(brief.task.id),
                    "language": JSONValue.string(lang.rawValue),
                    "prompt": JSONValue.string(prompt),
                ])
            } else {
                print(prompt)
            }

        case "create":
            let title = try parsed.option("title") ?? parsed.requirePositional(2, label: "title")
            var resolvedProjectId = ""
            var resolvedProjectSlug: String?
            if let projArg = parsed.option("project") {
                let proj = try env.projects.require(projArg)
                resolvedProjectId = proj.id
                resolvedProjectSlug = proj.slug
            }
            var resolvedSecondaryIds: [String] = []
            for secArg in parsed.optionList("secondary-project") {
                for token in secArg.split(separator: ",").map({ $0.trimmingCharacters(in: .whitespacesAndNewlines) }) where !token.isEmpty {
                    let secProj = try env.projects.require(token)
                    resolvedSecondaryIds.append(secProj.id)
                }
            }
            let kind: TaskKind
            if let rawKind = parsed.option("kind") {
                guard let k = TaskKind(rawValue: rawKind) else {
                    throw PiTaskError.invalidInput("Invalid kind '\(rawKind)'. Expected standard or steward.")
                }
                kind = k
            } else {
                kind = .standard
            }
            let status: TaskStatus
            if let rawStatus = parsed.option("status") {
                guard let s = TaskStatus(rawValue: rawStatus) else {
                    throw PiTaskError.invalidInput("Invalid status '\(rawStatus)'.")
                }
                status = s
            } else {
                status = .active
            }
            let wakePolicy: WakePolicy?
            if let rawWake = parsed.option("wake") {
                guard let w = WakePolicy(rawValue: rawWake) else {
                    throw PiTaskError.invalidInput("Invalid wake policy '\(rawWake)'.")
                }
                wakePolicy = w
            } else {
                wakePolicy = nil
            }
            let runtime: AgentRuntimeKind?
            if let rawRuntime = parsed.option("runtime") {
                guard let parsedRuntime = AgentRuntimeKind(rawValue: rawRuntime) else {
                    throw PiTaskError.invalidInput("Invalid runtime '\(rawRuntime)'. Allowed values: pi, agy_acp, codex_app_server.")
                }
                runtime = parsedRuntime
            } else {
                runtime = nil
            }
            let task = try env.tasks.createTask(
                id: parsed.option("id"),
                title: title,
                parentId: parsed.option("parent"),
                milestoneId: parsed.option("milestone"),
                projectId: resolvedProjectId,
                secondaryProjectIds: resolvedSecondaryIds,
                projectSlug: resolvedProjectSlug,
                kind: kind,
                status: status,
                wakePolicy: wakePolicy,
                goal: parsed.option("goal") ?? "",
                launch: TaskLaunchOptions(runtime: runtime, provider: parsed.option("provider"), model: parsed.option("model"), thinking: parsed.option("thinking"))
            )
            UnixSocketIPCClient.notify(socketURL: env.paths.socketFile, event: "db_changed", taskId: task.id)
            if parsed.jsonOutput {
                try CLIOutput.printJSON(task)
            } else {
                print("Created task \(task.id) [\(task.status.rawValue)] at \(task.path)")
            }

        case "update":
            let id = try parsed.requirePositional(2, label: "task-id")
            let status = try parsed.option("status").map { raw -> TaskStatus in
                guard let s = TaskStatus(rawValue: raw) else {
                    throw PiTaskError.invalidInput("Invalid status '\(raw)'.")
                }
                return s
            }
            let wakePolicy = try parsed.option("wake").map { raw -> WakePolicy in
                guard let w = WakePolicy(rawValue: raw) else {
                    throw PiTaskError.invalidInput("Invalid wake policy '\(raw)'.")
                }
                return w
            }
            let parentUpdate: String??
            if let rawParent = parsed.option("parent") {
                let trimmed = rawParent.trimmingCharacters(in: .whitespacesAndNewlines)
                let lowered = trimmed.lowercased()
                if trimmed.isEmpty || lowered == "none" || lowered == "root" {
                    parentUpdate = .some(nil)
                } else {
                    parentUpdate = .some(trimmed)
                }
            } else {
                parentUpdate = nil
            }
            let projectUpdate: String?
            if let rawProject = parsed.option("project") {
                let trimmed = rawProject.trimmingCharacters(in: .whitespacesAndNewlines)
                if trimmed.isEmpty || trimmed.lowercased() == "none" {
                    projectUpdate = ""
                } else {
                    projectUpdate = try env.projects.require(trimmed).id
                }
            } else {
                projectUpdate = nil
            }
            let kind = try parsed.option("kind").map { raw -> TaskKind in
                guard let k = TaskKind(rawValue: raw) else {
                    throw PiTaskError.invalidInput("Invalid kind '\(raw)'. Expected standard or steward.")
                }
                return k
            }
            let secondaryProjectUpdate: [String]?
            let rawSecondaryList = parsed.optionList("secondary-project")
            if !rawSecondaryList.isEmpty {
                var resolved: [String] = []
                for entry in rawSecondaryList {
                    let trimmed = entry.trimmingCharacters(in: .whitespacesAndNewlines)
                    if trimmed.isEmpty || trimmed.lowercased() == "none" {
                        continue
                    }
                    for token in trimmed.split(separator: ",").map({ $0.trimmingCharacters(in: .whitespacesAndNewlines) }) where !token.isEmpty {
                        if token.lowercased() == "none" { continue }
                        resolved.append(try env.projects.require(token).id)
                    }
                }
                secondaryProjectUpdate = resolved
            } else {
                secondaryProjectUpdate = nil
            }
            let milestoneUpdate: String??
            if let rawMilestone = parsed.option("milestone") {
                let trimmed = rawMilestone.trimmingCharacters(in: .whitespacesAndNewlines)
                if trimmed.isEmpty || trimmed.lowercased() == "none" {
                    milestoneUpdate = .some(nil)
                } else {
                    milestoneUpdate = .some(trimmed)
                }
            } else {
                milestoneUpdate = nil
            }
            let goingInactive = status == .archived || status == .done
            let transferred = try goingInactive
                ? parsed.option("transfer-jobs-to").map { try env.tasks.transferJobs(fromTaskId: id, toTaskId: $0) } ?? []
                : []
            let pausable = goingInactive ? try env.tasks.activeJobIds(forTaskId: id) : []
            let task = try env.tasks.updateTask(
                id,
                title: parsed.option("title"),
                parentId: parentUpdate,
                milestoneId: milestoneUpdate,
                projectId: projectUpdate,
                secondaryProjectIds: secondaryProjectUpdate,
                kind: kind,
                status: status,
                wakePolicy: wakePolicy,
                archiveNote: parsed.option("archive-note")
            )
            let paused = pausable.filter { (try? env.tasks.activeJobIds(forTaskId: id).contains($0)) == false }
            UnixSocketIPCClient.notify(socketURL: env.paths.socketFile, event: "db_changed", taskId: task.id)
            if parsed.jsonOutput {
                try CLIOutput.printJSON(TaskStatusChangeOutput(task: task, autoPausedJobs: paused, transferredJobs: transferred))
            } else {
                print("Updated task \(task.id) [\(task.status.rawValue)]")
                Self.printJobLifecycle(paused: paused, transferred: transferred)
            }

        case "archive":
            let id = try parsed.requirePositional(2, label: "task-id")
            let transferred = try parsed.option("transfer-jobs-to").map { try env.tasks.transferJobs(fromTaskId: id, toTaskId: $0) } ?? []
            let pausable = try env.tasks.activeJobIds(forTaskId: id)
            let task = try env.tasks.updateTask(
                id,
                status: .archived,
                archiveNote: parsed.option("note") ?? parsed.option("archive-note")
            )
            let paused = pausable.filter { (try? env.tasks.activeJobIds(forTaskId: id).contains($0)) == false }
            UnixSocketIPCClient.notify(socketURL: env.paths.socketFile, event: "db_changed", taskId: task.id)
            if parsed.jsonOutput {
                try CLIOutput.printJSON(TaskStatusChangeOutput(task: task, autoPausedJobs: paused, transferredJobs: transferred))
            } else {
                print("Archived task \(task.id) -> \(task.path)")
                Self.printJobLifecycle(paused: paused, transferred: transferred)
            }

        case "migrate-flat":
            let report = try TaskDirectoryMigrator.migrateIfNeeded(
                db: env.db,
                paths: env.paths,
                snapshots: env.snapshots
            )
            UnixSocketIPCClient.notify(socketURL: env.paths.socketFile, event: "db_changed")
            if parsed.jsonOutput {
                try CLIOutput.printJSON(report)
            } else {
                print("Migrated \(report.migratedTaskCount) task(s), updated \(report.updatedJobCount) job(s), created \(report.symlinksCreated) jump symlink(s), removed \(report.archivedSymlinksRemoved) archived symlink(s).")
                if let backup = report.backupPath {
                    print("Backup: \(backup)")
                }
            }

        case "handoff":
            let id = try parsed.requirePositional(2, label: "task-id")
            let handoff: StructuredHandoff
            if let payload = parsed.option("payload"), !payload.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                guard let data = payload.data(using: .utf8) else {
                    throw PiTaskError.invalidInput("Invalid UTF-8 in --payload.")
                }
                handoff = try JSONDecoder().decode(StructuredHandoff.self, from: data)
            } else {
                let currentState = try parsed.requireOption("current-state")
                let nextAction = try parsed.requireOption("next-action")
                handoff = StructuredHandoff(
                    currentState: currentState,
                    nextAction: nextAction,
                    blockers: parsed.optionList("blocker"),
                    openQuestions: parsed.optionList("open-question"),
                    keyRefs: parsed.optionList("key-ref")
                )
            }
            let segStore = StreamSegmentStore(db: env.db, paths: env.paths)
            let updated = try segStore.savePendingHandoff(taskId: id, handoff: handoff)
            UnixSocketIPCClient.notify(socketURL: env.paths.socketFile, event: "db_changed", taskId: id)
            if parsed.jsonOutput {
                try CLIOutput.printJSON([
                    "task_id": JSONValue.string(id),
                    "segment_index": JSONValue.number(Double(updated.segmentIndex)),
                    "handoff_source": JSONValue.string(updated.handoffSource),
                    "handoff_note": JSONValue.string(updated.handoffNote),
                ])
            } else {
                print("Saved structured handoff for \(id) (segment #\(updated.segmentIndex))")
            }

        case "send":
            let id = try parsed.requirePositional(2, label: "task-id")
            _ = try env.tasks.requireTask(id)
            let message = try parsed.requireOption("message")
            let mode = (parsed.option("mode") ?? "auto").lowercased()
            let delivered = UnixSocketIPCClient.sendFrame(
                socketURL: env.paths.socketFile,
                frame: IPCNotificationFrame(
                    event: "remote.task_send",
                    taskId: id,
                    message: message,
                    mode: mode
                )
            )
            guard delivered else {
                throw PiTaskError.notReady("PiTask.app is not running (cannot deliver remote message to \(id)).")
            }
            if parsed.jsonOutput {
                try CLIOutput.printJSON([
                    "delivered": JSONValue.bool(true),
                    "task_id": JSONValue.string(id),
                    "mode": JSONValue.string(mode),
                ])
            } else {
                print("Delivered message to \(id) (mode=\(mode))")
            }

        case "abort":
            let id = try parsed.requirePositional(2, label: "task-id")
            _ = try env.tasks.requireTask(id)
            let delivered = UnixSocketIPCClient.sendFrame(
                socketURL: env.paths.socketFile,
                frame: IPCNotificationFrame(event: "remote.task_abort", taskId: id)
            )
            guard delivered else {
                throw PiTaskError.notReady("PiTask.app is not running (cannot abort \(id)).")
            }
            if parsed.jsonOutput {
                try CLIOutput.printJSON(["delivered": JSONValue.bool(true), "task_id": JSONValue.string(id)])
            } else {
                print("Sent abort signal to \(id)")
            }

        case "ui-respond":
            let id = try parsed.requirePositional(2, label: "task-id")
            _ = try env.tasks.requireTask(id)
            let requestId = try parsed.requireOption("request-id")
            let approvedRaw = (parsed.option("approved") ?? "true").lowercased()
            let approved = approvedRaw == "true" || approvedRaw == "1" || approvedRaw == "yes"
            let value = parsed.option("value")
            let delivered = UnixSocketIPCClient.sendFrame(
                socketURL: env.paths.socketFile,
                frame: IPCNotificationFrame(
                    event: "remote.ui_respond",
                    taskId: id,
                    requestId: requestId,
                    approved: approved,
                    value: value
                )
            )
            guard delivered else {
                throw PiTaskError.notReady("PiTask.app is not running (cannot deliver UI response to \(id)).")
            }
            if parsed.jsonOutput {
                try CLIOutput.printJSON([
                    "delivered": JSONValue.bool(true),
                    "task_id": JSONValue.string(id),
                    "request_id": JSONValue.string(requestId),
                    "approved": JSONValue.bool(approved),
                ])
            } else {
                print("Delivered UI response to \(id) (request=\(requestId), approved=\(approved))")
            }

        default:
            throw PiTaskError.invalidInput("Unknown `task` subcommand '\(sub)'.")
        }
    }
}
