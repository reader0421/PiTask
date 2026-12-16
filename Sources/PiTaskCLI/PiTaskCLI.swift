import Foundation
import PiTaskCore

@main
struct PiTaskCLI {
    static func main() async {
        let rawArgs = Array(CommandLine.arguments.dropFirst())
        let parsed = CLIParser.parse(rawArgs)

        do {
            try await dispatch(parsed)
        } catch {
            CLIOutput.printError(error, json: parsed.jsonOutput)
            Foundation.exit(1)
        }
    }

    private static func makeEnvironment(_ parsed: ParsedArgs, initializeStorage: Bool = true) throws -> PiTaskEnvironment {
        let dataDirURL = parsed.option("data-dir").map {
            URL(fileURLWithPath: ($0 as NSString).expandingTildeInPath, isDirectory: true)
        }
        let appSupportURL = parsed.option("app-support-dir").map {
            URL(fileURLWithPath: ($0 as NSString).expandingTildeInPath, isDirectory: true)
        }
        let paths = PiTaskPaths(dataDir: dataDirURL, appSupportDir: appSupportURL)
        return try PiTaskEnvironment(paths: paths, initializeStorage: initializeStorage)
    }

    private static func dispatch(_ parsed: ParsedArgs) async throws {
        guard let command = parsed.positionals.first else {
            printUsage()
            return
        }
        if parsed.hasFlag("help") {
            let sub = parsed.positionals.count > 1 ? parsed.positionals[1] : nil
            printSubcommandHelp(command: command, subcommand: sub)
            return
        }

        switch command {
        case "init":
            try handleInit(parsed)
        case "workspace":
            try handleWorkspace(parsed)
        case "doctor":
            try handleDoctor(parsed)
        case "rebuild":
            try handleRebuild(parsed)
        case "project":
            try handleProject(parsed)
        case "session":
            try SessionCommands.handle(parsed, env: makeEnvironment(parsed))
        case "task":
            try handleTask(parsed)
        case "milestone":
            try handleMilestone(parsed)
        case "checkpoint":
            try handleCheckpoint(parsed)
        case "inbox":
            try handleInbox(parsed)
        case "todo":
            try handleTodo(parsed)
        case "list":
            try handleList(parsed)
        case "log":
            try handleLog(parsed)
        case "sub", "subscribe":
            try handleSubscription(parsed)
        case "usage":
            try handleUsage(parsed)
        case "history":
            try handleHistory(parsed)
        case "secret":
            try handleSecret(parsed)
        case "job":
            let env = try makeEnvironment(parsed)
            try await JobCommands.handle(parsed, env: env)
        case "mcp":
            let env = try makeEnvironment(parsed)
            MCPServer(env: env).runStdioLoop()
        case "open":
            try OpenCommands.handle(parsed)
        default:
            throw PiTaskError.invalidInput("Unknown command '\(command)'. Run `pitask --help` for usage.")
        }
    }

    // MARK: - Workspace Commands

    private static func handleInit(_ parsed: ParsedArgs) throws {
        let env = try makeEnvironment(parsed, initializeStorage: true)
        let config = try env.initializeWorkspace()
        struct InitResult: Codable {
            let dataDir: String
            let appSupportDir: String
            let sqlitePath: String
            let config: PiTaskConfig
            enum CodingKeys: String, CodingKey {
                case dataDir = "data_dir"
                case appSupportDir = "app_support_dir"
                case sqlitePath = "sqlite_path"
                case config
            }
        }
        let result = InitResult(
            dataDir: env.paths.dataDir.path,
            appSupportDir: env.paths.appSupportDir.path,
            sqlitePath: env.paths.sqliteFile.path,
            config: config
        )
        if parsed.jsonOutput {
            try CLIOutput.printJSON(result)
        } else {
            print("Initialized PiTask workspace:")
            print("  Data Dir:    \(result.dataDir)")
            print("  App Support: \(result.appSupportDir)")
            print("  SQLite:      \(result.sqlitePath)")
        }
    }

    private static func handleWorkspace(_ parsed: ParsedArgs) throws {
        let sub = parsed.positionals.count > 1 ? parsed.positionals[1] : "info"
        guard sub == "info" else {
            throw PiTaskError.invalidInput("Unknown `workspace` subcommand '\(sub)'. Expected info.")
        }
        let env = try makeEnvironment(parsed, initializeStorage: false)
        let info = WorkspaceInfo(paths: env.paths)
        if parsed.jsonOutput {
            try CLIOutput.printJSON(info)
        } else {
            print("Data Dir:       \(info.dataDir)")
            print("Projects Dir:   \(info.projectsDir)")
            print("App Support:    \(info.appSupportDir)")
            print("SQLite:         \(info.sqlitePath)")
            print("Socket:         \(info.socketPath)")
            print("Schema Version: v\(info.schemaVersion)")
        }
    }

    private static func handleDoctor(_ parsed: ParsedArgs) throws {
        let env = try makeEnvironment(parsed, initializeStorage: true)
        let report = try PiTaskDoctor.run(env: env)
        if parsed.jsonOutput {
            try CLIOutput.printJSON(report)
        } else {
            print("PiTask Doctor: \(report.ok ? "OK" : "ISSUES DETECTED")")
            print("  Data Dir:     \(report.dataDir)")
            print("  SQLite:       \(report.sqlitePath) (mode=\(report.sqliteJournalMode), v\(report.sqliteUserVersion))")
            print("  Snapshots:    \(report.snapshotsDirExists ? "present" : "missing")")
            print("  FK Issues:    \(report.foreignKeyIssues.count)")
            print("  Pi Binary:    \(report.piBinaryResolved ?? "not found (configured: \(report.piBinaryConfigured))")")
            if let version = report.piVersion {
                print("  Pi Version:   \(version)")
            }
        }
    }

    private static func handleRebuild(_ parsed: ParsedArgs) throws {
        let env = try makeEnvironment(parsed, initializeStorage: true)
        let report = try env.snapshots.rebuild(into: env.db)
        if parsed.jsonOutput {
            try CLIOutput.printJSON(report)
        } else {
            print("Rebuilt SQLite from snapshots:")
            print("  tasks=\(report.tasks), milestones=\(report.milestones), checkpoints=\(report.checkpoints), inbox=\(report.inbox), todos=\(report.todos), lists=\(report.lists) (\(report.listRecords) records), jobs=\(report.jobs)")
        }
    }

    // MARK: - Project Commands

    private static func handleProject(_ parsed: ParsedArgs) throws {
        let sub = try parsed.requirePositional(1, label: "subcommand")
        let env = try makeEnvironment(parsed)

        switch sub {
        case "list":
            let projects = try env.projects.list(includeArchived: parsed.hasFlag("all") || parsed.hasFlag("include-archived"))
            if parsed.jsonOutput {
                try CLIOutput.printJSON(projects)
            } else if projects.isEmpty {
                print("No projects registered.")
            } else {
                for p in projects {
                    let archivedTag = p.archived ? " [archived]" : ""
                    print("\(p.slug)\t\(p.name)\t(\(p.repositories.count) repos)\(archivedTag)")
                }
            }

        case "repos":
            let repos = try env.projects.listRepositories(
                projectRef: parsed.option("project"),
                includeArchived: parsed.hasFlag("all") || parsed.hasFlag("include-archived")
            )
            if parsed.jsonOutput {
                try CLIOutput.printJSON(repos)
            } else if repos.isEmpty {
                print("No repositories registered.")
            } else {
                for r in repos {
                    let statusTag = r.exists ? "" : " [missing]"
                    print("\(r.projectSlug)/\(r.slug)\t\(r.projectId)\t\(r.repoId)\t\(r.path)\(statusTag)")
                }
            }

        case "index", "search":
            let items = try sub == "index" ? env.projects.projectIndex()
                : env.projects.searchProjects(parsed.requirePositional(2, label: "query"))
            if parsed.jsonOutput { return try CLIOutput.printJSON(items) }
            for item in items {
                let aliases = item.aliases.joined(separator: ", ")
                print("\(item.slug)\t\(item.name)\t\(item.repositoryCount) repos\t\(aliases)\t\(item.matchReason ?? "")")
            }

        case "context":
            let context = try env.projects.projectContext(parsed.requirePositional(2, label: "ref"))
            if parsed.jsonOutput { return try CLIOutput.printJSON(context) }
            print("# \(context.name) (`\(context.slug)`)\n\n\(context.description)")
            if !context.aliases.isEmpty { print("Aliases: \(context.aliases.joined(separator: ", "))") }
            print("\n## Repositories (\(context.repositories.count))")
            for repo in context.repositories {
                print("- \(repo.name) (`\(repo.slug)`): `\(repo.path)`\(repo.exists ? "" : " **unavailable**")")
                if let guide = repo.agentsPath { print("  - Read `\(guide)` before working here.") }
            }
            if !context.externalRefs.isEmpty { print("\n## External references") }
            for (key, value) in context.externalRefs.sorted(by: { $0.key < $1.key }) {
                print("- \(key): `\(value)`")
            }

        case "path":
            let result = try env.projects.projectPath(parsed.requirePositional(2, label: "project[/repository]"))
            if parsed.jsonOutput { return try CLIOutput.printJSON(result) }
            print(result.path)

        case "show":
            let id = try parsed.requirePositional(2, label: "ref")
            let project = try env.projects.resolveProject(id, includeArchived: true)
            if parsed.jsonOutput {
                try CLIOutput.printJSON(project)
            } else {
                print("Project: \(project.name) (\(project.slug)) [\(project.id)]")
                if !project.description.isEmpty { print("  Description: \(project.description)") }
                if let ws = project.workspacePath { print("  Workspace:   \(ws)") }
                print("  Repositories (\(project.repositories.count)):")
                for repo in project.repositories {
                    print("    - \(repo.slug) (\(repo.name)): \(repo.path)")
                }
            }

        case "add":
            let slug = try parsed.requirePositional(2, label: "slug")
            let name = parsed.option("name") ?? slug
            let description = parsed.option("description") ?? ""
            let workspace = parsed.option("workspace")
            let tags = parsed.optionList("tag")
            let project = try env.projects.create(
                slug: slug,
                name: name,
                description: description,
                workspacePath: workspace,
                tags: tags,
                aliases: parsed.options["alias"],
                externalRefs: try parsed.options["external-ref"].map(ProjectStore.parseExternalRefs)
            )
            notifyProjectChanged(env: env, action: "created", project: project)
            if parsed.jsonOutput {
                try CLIOutput.printJSON(project)
            } else {
                print("Created project '\(project.slug)' (\(project.id))")
            }

        case "update":
            let id = try parsed.requirePositional(2, label: "project-slug-or-id")
            let project = try env.projects.update(
                id,
                name: parsed.option("name"),
                description: parsed.option("description"),
                workspacePath: parsed.option("workspace").map { Optional($0) },
                tags: parsed.optionList("tag").isEmpty ? nil : parsed.optionList("tag"),
                aliases: parsed.options["alias"],
                externalRefs: try parsed.options["external-ref"].map(ProjectStore.parseExternalRefs)
            )
            notifyProjectChanged(env: env, action: "updated", project: project)
            if parsed.jsonOutput {
                try CLIOutput.printJSON(project)
            } else {
                print("Updated project '\(project.slug)'")
            }

        case "archive":
            let id = try parsed.requirePositional(2, label: "project-slug-or-id")
            let project = try env.projects.update(id, archived: true)
            notifyProjectChanged(env: env, action: "archived", project: project)
            if parsed.jsonOutput {
                try CLIOutput.printJSON(project)
            } else {
                print("Archived project '\(project.slug)'")
            }

        case "repo":
            let action = try parsed.requirePositional(2, label: "add|remove")
            let projectId = try parsed.requirePositional(3, label: "project-slug")
            switch action {
            case "add":
                let repoSlug = try parsed.requireOption("slug")
                let repoPath = try parsed.requireOption("path")
                let project = try env.projects.addRepository(
                    to: projectId,
                    slug: repoSlug,
                    name: parsed.option("name"),
                    path: repoPath,
                    defaultOpenerId: parsed.option("opener")
                )
                notifyProjectChanged(env: env, action: "repo_added", project: project)
                if parsed.jsonOutput {
                    try CLIOutput.printJSON(project)
                } else {
                    print("Added repository '\(repoSlug)' to project '\(project.slug)'")
                }
            case "remove":
                let repoSlug = try parsed.requirePositional(4, label: "repo-slug")
                let project = try env.projects.removeRepository(from: projectId, repoIdentifier: repoSlug)
                notifyProjectChanged(env: env, action: "repo_removed", project: project)
                if parsed.jsonOutput {
                    try CLIOutput.printJSON(project)
                } else {
                    print("Removed repository '\(repoSlug)' from project '\(project.slug)'")
                }
            default:
                throw PiTaskError.invalidInput("Unknown `project repo` action '\(action)'. Expected add or remove.")
            }

        default:
            throw PiTaskError.invalidInput("Unknown `project` subcommand '\(sub)'.")
        }
    }

    private static func notifyProjectChanged(env: PiTaskEnvironment, action: String, project: ProjectDefinition) {
        UnixSocketIPCClient.notify(socketURL: env.paths.socketFile, event: "project_updated")
        let dispatcher = HookDispatcher(paths: env.paths)
        dispatcher.dispatch(
            event: "project.updated",
            projectId: project.id,
            payload: [
                "action": .string(action),
                "project_id": .string(project.id),
                "project_slug": .string(project.slug),
                "project_name": .string(project.name),
                "archived": .bool(project.archived),
                "repository_count": .number(Double(project.repositories.count)),
            ]
        )
    }

    // MARK: - Task Commands

    private static func handleTask(_ parsed: ParsedArgs) throws {
        let sub = try parsed.requirePositional(1, label: "subcommand")
        let env = try makeEnvironment(parsed)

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
            let tasks = try env.tasks.listTasks(projectId: projectId, status: status)
            if parsed.jsonOutput {
                try CLIOutput.printJSON(tasks)
            } else if tasks.isEmpty {
                print("No tasks found.")
            } else {
                for t in tasks {
                    print("\(t.id)\t[\(t.status.rawValue)]\t\(t.title)")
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
                    let ms = node.milestonesTotal > 0 ? " (\(node.milestonesDone)/\(node.milestonesTotal))" : ""
                    let inbox = node.unreadInboxCount > 0 ? " [inbox:\(node.unreadInboxCount)]" : ""
                    print("\(indent)- \(node.task.id) [\(node.task.status.rawValue)] \(node.task.title)\(ms)\(inbox)")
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
                print("  Status:      \(task.status.rawValue)")
                print("  Wake Policy: \(task.wakePolicy.rawValue)")
                print("  Path:        \(env.paths.resolveRelativeDataPath(task.path).path)")
                if let parentId = task.parentId { print("  Parent:      \(parentId)") }
                if !task.projectId.isEmpty { print("  Project ID:  \(task.projectId)") }
            }

        case "brief":
            let id = try parsed.requirePositional(2, label: "task-id")
            let brief = try env.briefBuilder.build(taskId: id)
            if parsed.jsonOutput {
                try CLIOutput.printJSON(brief)
            } else {
                print("# Task Brief: \(brief.task.id) · \(brief.task.title)")
                print("Status: \(brief.task.status.rawValue) | Dir: \(brief.taskDir)")
                if let project = brief.project {
                    print("Project: \(project.name) (\(project.slug)) · Repos: \(project.repositories.count)")
                    for r in project.repositories {
                        print("  - \(r.slug): \(r.path)")
                    }
                } else {
                    print("Project: (none) · No bound repositories")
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
            let task = try env.tasks.createTask(
                id: parsed.option("id"),
                title: title,
                parentId: parsed.option("parent"),
                projectId: resolvedProjectId,
                projectSlug: resolvedProjectSlug,
                status: status,
                wakePolicy: wakePolicy,
                goal: parsed.option("goal") ?? "",
                launch: TaskLaunchOptions(provider: parsed.option("provider"), model: parsed.option("model"), thinking: parsed.option("thinking"))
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
            let task = try env.tasks.updateTask(
                id,
                title: parsed.option("title"),
                status: status,
                wakePolicy: wakePolicy,
                archiveNote: parsed.option("archive-note")
            )
            if parsed.jsonOutput {
                try CLIOutput.printJSON(task)
            } else {
                print("Updated task \(task.id) [\(task.status.rawValue)]")
            }

        case "archive":
            let id = try parsed.requirePositional(2, label: "task-id")
            let task = try env.tasks.updateTask(
                id,
                status: .archived,
                archiveNote: parsed.option("note") ?? parsed.option("archive-note")
            )
            if parsed.jsonOutput {
                try CLIOutput.printJSON(task)
            } else {
                print("Archived task \(task.id) -> \(task.path)")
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

    // MARK: - Milestone Commands

    private static func handleMilestone(_ parsed: ParsedArgs) throws {
        let sub = try parsed.requirePositional(1, label: "subcommand")
        let env = try makeEnvironment(parsed)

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

    private static func handleCheckpoint(_ parsed: ParsedArgs) throws {
        let sub = try parsed.requirePositional(1, label: "subcommand")
        let env = try makeEnvironment(parsed)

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

    // MARK: - Inbox Commands

    private static func handleInbox(_ parsed: ParsedArgs) throws {
        let sub = try parsed.requirePositional(1, label: "subcommand")
        let env = try makeEnvironment(parsed)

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

    private static func handleTodo(_ parsed: ParsedArgs) throws {
        let sub = try parsed.requirePositional(1, label: "subcommand")
        let env = try makeEnvironment(parsed)

        switch sub {
        case "list":
            let status = try parsed.option("status").map { raw -> TodoStatus in
                guard let s = TodoStatus(rawValue: raw) else {
                    throw PiTaskError.invalidInput("Invalid todo status '\(raw)'.")
                }
                return s
            }
            let todos = try env.todos.list(
                taskId: parsed.option("task"),
                projectId: parsed.option("project"),
                status: status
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
            let todo = try env.todos.add(
                title: title,
                taskId: parsed.option("task"),
                projectId: parsed.option("project") ?? "",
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

    // MARK: - Live Log Streams

    private static func handleLog(_ parsed: ParsedArgs) throws {
        let sub = try parsed.requirePositional(1, label: "subcommand")
        let env = try makeEnvironment(parsed)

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

    // MARK: - Subscription Channels (`pitask sub ...`)

    private static func parseDurationSeconds(_ raw: String) -> Int? {
        let s = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !s.isEmpty else { return nil }
        if let direct = Int(s) { return direct }
        if s.hasSuffix("s"), let n = Int(s.dropLast()) { return n }
        if s.hasSuffix("m"), let n = Int(s.dropLast()) { return n * 60 }
        if s.hasSuffix("h"), let n = Int(s.dropLast()) { return n * 3600 }
        if s.hasSuffix("d"), let n = Int(s.dropLast()) { return n * 86400 }
        return nil
    }

    private struct SubscriptionCreateOutput: Codable {
        let subscription: TaskSubscriptionRecord
        let emitCommand: String

        enum CodingKeys: String, CodingKey {
            case subscription
            case emitCommand = "emit_command"
        }
    }

    private static func handleSubscription(_ parsed: ParsedArgs) throws {
        let sub = try parsed.requirePositional(1, label: "subcommand")
        let env = try makeEnvironment(parsed)

        switch sub {
        case "create", "open":
            let taskId = parsed.option("task") ?? ProcessInfo.processInfo.environment["PITASK_TASK_ID"] ?? ""
            guard !taskId.isEmpty else {
                throw PiTaskError.invalidInput("Missing required option --task <task-id>.")
            }
            let title = try parsed.option("title") ?? parsed.requirePositional(2, label: "title")
            let modeRaw = parsed.option("mode") ?? "oneshot"
            guard let mode = SubscriptionMode(rawValue: modeRaw) else {
                throw PiTaskError.invalidInput("Invalid --mode '\(modeRaw)'. Expected oneshot|persistent.")
            }
            let ttlSeconds: Int
            if let ttlRaw = parsed.option("ttl") {
                guard let parsedTTL = parseDurationSeconds(ttlRaw), parsedTTL > 0 else {
                    throw PiTaskError.invalidInput("Invalid --ttl '\(ttlRaw)'. Expected seconds or 10m/2h/1d.")
                }
                ttlSeconds = parsedTTL
            } else {
                ttlSeconds = 7200
            }
            let timeoutRaw = parsed.option("on-timeout") ?? "notify"
            guard let onTimeout = SubscriptionTimeoutBehavior(rawValue: timeoutRaw) else {
                throw PiTaskError.invalidInput("Invalid --on-timeout '\(timeoutRaw)'. Expected notify|silent.")
            }
            let maxDeliveries = parsed.option("max-deliveries").flatMap(Int.init) ?? 30
            let record = try env.subscriptions.create(
                taskId: taskId,
                title: title,
                mode: mode,
                ttlSeconds: ttlSeconds,
                onTimeout: onTimeout,
                resumeHint: parsed.option("resume-hint") ?? "",
                matchRef: parsed.option("match-ref") ?? "",
                maxDeliveries: maxDeliveries,
                customId: parsed.option("id")
            )
            UnixSocketIPCClient.notify(socketURL: env.paths.socketFile, event: "db_changed", taskId: taskId)
            if parsed.jsonOutput {
                try CLIOutput.printJSON(SubscriptionCreateOutput(subscription: record, emitCommand: record.emitCommand))
            } else {
                print("Created subscription channel \(record.id) [\(record.mode.rawValue)] (expires \(record.expiresAt))")
                print("Emit command: \(record.emitCommand)")
            }

        case "emit", "push", "deliver":
            let subId = try parsed.requirePositional(2, label: "subscription-id")
            let summary = try parsed.option("summary") ?? parsed.requirePositional(3, label: "summary")
            let levelRaw = parsed.option("level") ?? "ok"
            guard let level = CheckpointLevel(rawValue: levelRaw) else {
                throw PiTaskError.invalidInput("Invalid --level '\(levelRaw)'. Expected ok|warn|error.")
            }
            var payload = parsed.option("payload") ?? ""
            if parsed.hasFlag("stdin") {
                let data = FileHandle.standardInput.readDataToEndOfFile()
                if let stdinText = String(data: data, encoding: .utf8), !stdinText.isEmpty {
                    payload = stdinText
                }
            }
            let result = try env.subscriptions.emit(
                subscriptionId: subId,
                summary: summary,
                level: level,
                payloadJson: payload,
                closeChannel: parsed.hasFlag("close"),
                actor: parsed.option("actor") ?? "external"
            )
            _ = UnixSocketIPCClient.sendFrame(
                socketURL: env.paths.socketFile,
                frame: IPCNotificationFrame(
                    event: "subscription_emitted",
                    taskId: result.subscription.taskId,
                    slotId: result.subscription.id,
                    value: String(result.delivery.id)
                )
            )
            if parsed.jsonOutput {
                try CLIOutput.printJSON(result)
            } else {
                let stateNote = result.channelClosed ? "closed" : "open"
                print("Delivered #\(result.delivery.sequence) to \(result.subscription.id) (\(stateNote))")
            }

        case "list":
            let taskId = parsed.option("task")
            let status = try parsed.option("status").map { raw -> SubscriptionStatus in
                guard let s = SubscriptionStatus(rawValue: raw) else {
                    throw PiTaskError.invalidInput("Invalid --status '\(raw)'. Expected active|fulfilled|expired|cancelled.")
                }
                return s
            }
            let records = try env.subscriptions.list(taskId: taskId, status: status)
            if parsed.jsonOutput {
                try CLIOutput.printJSON(records)
            } else if records.isEmpty {
                print("No subscription channels found.")
            } else {
                for rec in records {
                    print("\(rec.id)\t[\(rec.status.rawValue)/\(rec.mode.rawValue)]\t\(rec.taskId)\t\(rec.deliveryCount)/\(rec.maxDeliveries)\t\(rec.title)")
                }
            }

        case "deliveries":
            let subId = try parsed.requirePositional(2, label: "subscription-id")
            let limit = parsed.option("limit").flatMap(Int.init) ?? 50
            let items = try env.subscriptions.listDeliveries(subscriptionId: subId, limit: limit)
            if parsed.jsonOutput {
                try CLIOutput.printJSON(items)
            } else if items.isEmpty {
                print("No deliveries for \(subId).")
            } else {
                for item in items {
                    print("#\(item.sequence)\t[\(item.level.rawValue)]\t\(item.deliveredAt)\t\(item.summary)")
                }
            }

        case "cancel", "close":
            let subId = try parsed.requirePositional(2, label: "subscription-id")
            let updated = try env.subscriptions.cancel(id: subId)
            UnixSocketIPCClient.notify(socketURL: env.paths.socketFile, event: "db_changed", taskId: updated.taskId)
            if parsed.jsonOutput {
                try CLIOutput.printJSON(updated)
            } else {
                print("Cancelled subscription \(updated.id)")
            }

        default:
            throw PiTaskError.invalidInput("Unknown `sub` subcommand '\(sub)'. Expected create|emit|list|deliveries|cancel.")
        }
    }

    private static func handleUsage(_ parsed: ParsedArgs) throws {
        let env = try makeEnvironment(parsed, initializeStorage: false)
        let days = parsed.option("days").flatMap(Int.init)
        let tasks = (try? env.tasks.listTasks()) ?? []
        let projects = (try? env.projects.list(includeArchived: true)) ?? []
        let taskProjectMap = Dictionary(uniqueKeysWithValues: tasks.map { ($0.id, $0.projectId) })
        var projectNames: [String: String] = [:]
        for p in projects {
            projectNames[p.id] = p.name
            projectNames[p.slug] = p.name
        }
        let report = TokenUsageAggregator.aggregate(
            paths: env.paths,
            taskProjectMap: taskProjectMap,
            projectNames: projectNames,
            days: days
        )
        if parsed.jsonOutput {
            try CLIOutput.printJSON(report)
        } else {
            print("Total Tokens: \(report.totalTokens) (\(report.totalTurns) turns, \(report.activeDays) active days, streak \(report.currentStreak)d)")
            print("  Input: \(report.totalInput) | Cache Read: \(report.totalCacheRead) | Cache Write: \(report.totalCacheWrite) | Output: \(report.totalOutput)")
            if !report.daily.isEmpty {
                print("\nDaily:")
                for d in report.daily.suffix(14) {
                    print("  \(d.date)  total=\(d.total)  in=\(d.input)  cache_read=\(d.cacheRead)  out=\(d.output)  turns=\(d.turns)")
                }
            }
        }
    }

    // MARK: - Conversation History Search & Read

    private static func handleHistory(_ parsed: ParsedArgs) throws {
        let sub = try parsed.requirePositional(1, label: "subcommand")
        let env = try makeEnvironment(parsed)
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

            let result = try segStore.searchHistory(
                taskId: taskId,
                query: query,
                roles: roles,
                segment: segment,
                since: since,
                limit: limit,
                offset: offset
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

    // MARK: - List & Secret Delegations

    private static func handleList(_ parsed: ParsedArgs) throws {
        let env = try makeEnvironment(parsed)
        try ListCommands.handle(parsed, env: env)
    }

    private static func handleSecret(_ parsed: ParsedArgs) throws {
        let env = try makeEnvironment(parsed)
        try SecretCommands.handle(parsed, env: env)
    }

    private static func printSubcommandHelp(command: String, subcommand: String?) {
        switch (command, subcommand) {
        case ("session", _):
            print(SessionCommands.help)
        case ("job", "add"):
            print("""
            pitask job add — Create a 0-Token deterministic shell scheduled job

            Usage:
              pitask job add [--title <title> | <title>] --cmd "<shell-command>" [options] [--json]

            Options:
              --title <text>              Job title (or pass as positional argument)
              --cmd <shell>               Required. Shell command executed by the scheduler
              --task <task-id>            Target task ID for Inbox delivery
              --project <project-id>      Optional project ID
              --kind <interval|once>      Schedule kind (default: interval)
              --interval <seconds>        Repeat interval or one-shot delay in seconds (default: 300)
              --inbox-trigger <mode>      never | on_failure | on_non_empty_output | always (default: on_failure)
              --wake <mode>               inherit | manual | always (default: inherit)
              --cwd <path>                Working directory for the shell command
              --max-runs <n>              Maximum executions (0 = unlimited, default: 0)
              --id <custom-id>            Optional custom job ID
              --json                      Output structured JSON
            """)
        case ("job", "list"):
            print("""
            pitask job list — List scheduled jobs

            Usage:
              pitask job list [--task <task-id>] [--status active|paused|done|cancelled] [--json]
            """)
        case ("job", "run-now"), ("job", "pause"), ("job", "resume"):
            print("""
            pitask job \(subcommand ?? "") — Manage a scheduled job

            Usage:
              pitask job \(subcommand ?? "") <job-id> [--json]
            """)
        case ("job", "runs"):
            print("""
            pitask job runs — Inspect recent executions of a scheduled job

            Usage:
              pitask job runs <job-id> [--limit <n>] [--json]
            """)
        case ("job", _):
            print("""
            pitask job — Manage 0-Token deterministic shell scheduled jobs

            Subcommands:
              pitask job list [--task <task-id>] [--status active|paused|done|cancelled] [--json]
              pitask job add [--title <title> | <title>] --cmd "<shell>" [--task <task-id>]
                             [--kind interval|once] [--interval <seconds>]
                             [--inbox-trigger never|on_failure|on_non_empty_output|always]
                             [--wake inherit|manual|always] [--cwd <path>] [--max-runs <n>] [--json]
              pitask job run-now <job-id> [--json]
              pitask job pause <job-id> [--json]
              pitask job resume <job-id> [--json]
              pitask job runs <job-id> [--limit <n>] [--json]

            Run `pitask job <subcommand> --help` for detailed flags.
            """)
        case ("task", _):
            print("""
            pitask task — Manage tasks and subtasks

            Subcommands:
              pitask task list [--status active|todo|done|archived] [--project <slug>] [--json]
              pitask task tree [--project <slug>] [--json]
              pitask task show <task-id> [--json]
              pitask task brief <task-id> [--json]
              pitask task create <title> [--project <slug>] [--parent <task-id>] [--status active|todo] [--goal "..."] [--provider <provider> --model <id>] [--thinking off|minimal|low|medium|high|xhigh] [--json]
              pitask task update <task-id> [--title "..."] [--status active|todo|done|archived] [--project <slug>] [--json]
              pitask task archive <task-id> [--json]
            """)
        case ("inbox", _):
            print("""
            pitask inbox — Task Inbox messaging

            Subcommands:
              pitask inbox list <task-id> [--state unread|acked] [--json]
              pitask inbox send --to <task-id> --summary "..." [--from <task-id>] [--reply-to <id>] [--checkpoint <id>] [--no-wake] [--kind milestone|checkpoint|report|alert] [--level ok|warn|error] [--ref <key>] [--json]
              pitask inbox ack <inbox-id...> [--json]
              pitask inbox ack --ids <id1,id2,...> [--json]
              pitask inbox ack --all --task <task-id> [--json]
            """)
        case ("log", _):
            print("""
            pitask log — Managed persistent live log streams (stdout ports)

            Subcommands:
              pitask log create --task <task-id> --title "..." [--id <id>] [--command "..."] [--pid <n>] [--note "..."] [--json]
              pitask log list [--task <task-id>] [--status active|finished|failed|archived] [--all] [--json]
              pitask log tail <log-id> [--lines <n>] [--json]
              pitask log update <log-id> [--status active|finished|failed|archived] [--pid <n>] [--title "..."] [--note "..."] [--json]
              pitask log delete <log-id> [--json]
            """)
        case ("history", _):
            print("""
            pitask history — Search & read earlier task conversation segments

            Subcommands:
              pitask history search <task-id> --query "..." [--role user|assistant|tool_call|tool_result] [--segment <n>] [--since <iso>] [--limit <n>] [--offset <n>] [--json]
              pitask history read <task-id> --segment <n> --entry <entry-id> [--before <n>] [--after <n>] [--json]
            """)
        case ("milestone", _):
            print("""
            pitask milestone — Task milestones & DAG dependencies

            Subcommands:
              pitask milestone list <task-id> [--json]
              pitask milestone add <task-id> --title "..." [--id M-1] [--note "..."] [--depends-on M-0] [--json]
              pitask milestone update <milestone-id> --task <task-id> [--title "..."] [--status pending|active|blocked|done] [--note "..."] [--json]
              pitask milestone dep-add <milestone-id> --task <task-id> --on <dep-id> [--json]
              pitask milestone dep-remove <milestone-id> --task <task-id> --on <dep-id> [--json]
            """)
        case ("checkpoint", _):
            print("""
            pitask checkpoint — Task progress heartbeats

            Subcommands:
              pitask checkpoint list <task-id> [--limit <n>] [--json]
              pitask checkpoint add <task-id> --summary "..." [--level ok|warn|error] [--pct 0..100] [--json]
            """)
        case ("todo", "add"):
            print("""
            pitask todo add — Add a todo item

            Usage:
              pitask todo add [--title <title> | <title>] [--task <task-id>] [--project <project-id>] [--due <iso>] [--note <text>] [--json]
            """)
        case ("todo", "list"):
            print("""
            pitask todo list — List todo items

            Usage:
              pitask todo list [--task <task-id>] [--project <project-id>] [--status open|done|dismissed] [--json]
            """)
        case ("todo", "done"), ("todo", "dismiss"):
            print("""
            pitask todo \(subcommand ?? "") — Update todo status

            Usage:
              pitask todo \(subcommand ?? "") <todo-id> [--note <text>] [--json]
            """)
        case ("todo", _):
            print("""
            pitask todo — Manage task & global todos

            Subcommands:
              pitask todo list [--task <task-id>] [--project <project-id>] [--status open|done|dismissed] [--json]
              pitask todo add [--title <title> | <title>] [--task <task-id>] [--project <project-id>] [--due <iso>] [--note <text>] [--json]
              pitask todo done <todo-id> [--note <text>] [--json]
              pitask todo dismiss <todo-id> [--note <text>] [--json]
            """)
        case ("list", _):
            print("""
            pitask list — Manage structured typed wide-table lists

            Subcommands:
              pitask list create --task <task-id> --key <key> --title <title> --fields '<json>' [--description "..."] [--json]
              pitask list show <key> --task <task-id> [--json]
              pitask list items <key> --task <task-id> [--all] [--json]
              pitask list upsert <key> --task <task-id> --data '<json>' [--record-id <id>] [--json]
              pitask list stats <key> --task <task-id> [--group-by <field>] [--json]
              pitask list archive <key> --task <task-id> [--json]

            Field types: text | number | select | date | link | bool
            Example:
              pitask list create --task T-20261211-01 --key checklist --title "核对清单" \\
                --fields '{"item":{"type":"text","required":true},"status":{"type":"select","options":["todo","done"]}}' --json
            """)
        case ("secret", _):
            print("""
            pitask secret — Zero-leak local ephemeral secret slots (.env / JSON / YAML)

            Subcommands:
              pitask secret request [id] --title <title> [--kind env|file] [--ext env|json|yaml] [--scope task|project|global] [--task <task-id>] [--key <K>] [--ttl 24h] [--json]
              pitask secret list [--scope task|project|global] [--task <task-id>] [--json]
              pitask secret status <slot-id> [--json]
              pitask secret set <slot-id> [--kv K=V | --from-dotenv <path> | --from-json <path> | --from-yaml <path> | --from-file <path>] [--ttl 24h] [--json]
              pitask secret exec <slot-id> [--cwd <dir>] [--env-file-var <VAR>] [--json-file-var <VAR>] [--yaml-file-var <VAR>] [--file-var <VAR>] [--json] -- <cmd...>
              pitask secret extend <slot-id> [--ttl 4h] [--json]
              pitask secret delete <slot-id> [--json]
              pitask secret clean [--all] [--json]
            """)
        case ("project", _):
            print("""
            pitask project — Manage logical projects and bound repositories

            Subcommands:
              pitask project list [--include-archived] [--json]
              pitask project index [--json]
              pitask project search <query> [--json]
              pitask project show|context <ref> [--json]
              pitask project path <project>[/<repo>] [--json]
              pitask project add <slug> [--name "..."] [--description "..."] [--alias ...] [--external-ref provider=id] [--json]
              pitask project update <slug-or-id> [--name "..."] [--description "..."] [--alias ...] [--external-ref provider=id] [--json]
                Repeat --alias or --external-ref to replace that list; use --alias= or --external-ref= to clear.
                Use non-secret external project identifiers only. Ref: ID, slug, exact name or alias.
              pitask project archive <slug-or-id> [--json]
              pitask project repo add <project-slug> --slug <repo-slug> --path <dir> [--name <name>] [--json]
              pitask project repo remove <project-slug> <repo-slug-or-id> [--json]
            """)
        case ("open", _):
            print("""
            pitask open — Open PiTask desktop windows via pitask:// URL scheme

            Usage:
              pitask open task <task-id> [--tab overview|files|milestones|checkpoints|inbox|todos|lists]
              pitask open project <project-slug>
              pitask open code [repo-slug] [--project <project-slug>]
              pitask open secret <slot-id>
              pitask open scheduler
            """)
        default:
            printUsage()
        }
    }

    private static func printUsage() {
        print("""
        pitask — Native macOS Task-First Agent Harness CLI

        Usage:
          pitask init [--data-dir <path>] [--json]
          pitask doctor [--json]
          pitask rebuild [--json]

          pitask project list|index|search|show|context|path|add|update|archive [--json]
          pitask project repo add|remove <project-slug> ... [--json]

          pitask session list|create|show|references|reference|promote [--json]
          pitask task list|tree|show|brief|create|update|archive [--json]
          pitask milestone list|add|update|dep-add|dep-remove [--json]
          pitask checkpoint list|add <task-id> --summary "..." [--level ok|warn|error] [--pct 0..100] [--json]
          pitask inbox list|send|ack [--json]
          pitask todo list|add|done|dismiss [--json]
          pitask list create|show|items|upsert|archive|stats [--json]
          pitask secret request|status|list|set|exec|extend|delete|clean [--json]
          pitask job list|add|run-now|pause|resume|runs [--json]
          pitask open task|project|code|secret|scheduler [target]
          pitask mcp

        Run `pitask <command> --help` or `pitask <command> <subcommand> --help` for detailed usage.
        """)
    }
}
