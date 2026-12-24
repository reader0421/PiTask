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
            try ProjectCommands.handle(parsed, env: makeEnvironment(parsed))
        case "session":
            try SessionCommands.handle(parsed, env: makeEnvironment(parsed))
        case "task":
            try TaskCommands.handle(parsed, env: makeEnvironment(parsed))
        case "milestone":
            try ProgressCommands.handleMilestone(parsed, env: makeEnvironment(parsed))
        case "checkpoint":
            try ProgressCommands.handleCheckpoint(parsed, env: makeEnvironment(parsed))
        case "inbox":
            try InboxCommands.handleInbox(parsed, env: makeEnvironment(parsed))
        case "todo":
            try InboxCommands.handleTodo(parsed, env: makeEnvironment(parsed))
        case "list":
            try ListCommands.handle(parsed, env: makeEnvironment(parsed))
        case "log":
            try LogCommands.handle(parsed, env: makeEnvironment(parsed))
        case "sub", "subscribe":
            try SubscriptionCommands.handle(parsed, env: makeEnvironment(parsed))
        case "usage", "activity":
            try HistoryCommands.handleUsage(parsed, env: makeEnvironment(parsed, initializeStorage: false))
        case "history":
            try HistoryCommands.handleHistory(parsed, env: makeEnvironment(parsed))
        case "secret":
            try SecretCommands.handle(parsed, env: makeEnvironment(parsed))
        case "job":
            let env = try makeEnvironment(parsed)
            try await JobCommands.handle(parsed, env: env)
        case "mcp":
            let env = try makeEnvironment(parsed)
            let procEnv = ProcessInfo.processInfo.environment
            let scopedTask = parsed.option("task")
                ?? parsed.option("scoped-task")
                ?? procEnv["PITASK_TASK_ID"]
                ?? procEnv["PITASK_MCP_SCOPED_TASK_ID"]
            let scopedSession = parsed.option("session")
                ?? procEnv["PITASK_SESSION_ID"]
            let tempReadOnly = parsed.hasFlag("temporary-readonly")
                || procEnv["PITASK_MCP_TEMPORARY_READONLY"] == "1"
            let scope = MCPServerScope(
                scopedTaskId: scopedTask?.isEmpty == true ? nil : scopedTask,
                scopedSessionId: scopedSession?.isEmpty == true ? nil : scopedSession,
                readOnlyTemporary: tempReadOnly
            )
            MCPServer(env: env, scope: scope).runStdioLoop()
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
        let extraAuditPaths = parsed.optionList("path")
        let runAudit = parsed.hasFlag("harness-audit") || !extraAuditPaths.isEmpty
        let report = try PiTaskDoctor.run(
            env: env,
            includeHarnessAudit: runAudit,
            auditPaths: extraAuditPaths
        )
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
            print("  Agy Binary:   \(report.agyBinaryResolved ?? "not found (configured: \(report.agyBinaryConfigured))")")
            if let agyVer = report.agyVersion {
                print("  Agy Version:  \(agyVer)")
            }
            print("  Codex Binary: \(report.codexBinaryResolved ?? "not found (configured: \(report.codexBinaryConfigured))")")
            if let codexVer = report.codexVersion {
                print("  Codex Version: \(codexVer)")
            }
            if let audit = report.harnessAudit {
                print("\nHarness Audit:")
                print("  Rule/Skill Files Scanned: \(audit.scannedRuleFiles.count)")
                for f in audit.scannedRuleFiles {
                    let proj = f.projectSlug.map { " [\($0)]" } ?? ""
                    print("    - \(f.path)\(proj): ~\(f.estimatedTokens) tok (\(f.charCount) chars, boosters=\(f.boosterCount), rituals=\(f.ritualMatches))")
                }
                if !audit.inspectSnapshots.isEmpty {
                    print("  Live Prompt Snapshots:    \(audit.inspectSnapshots.count)")
                    for s in audit.inspectSnapshots {
                        print("    - task=\(s.taskId) model=\(s.model): sys=~\(s.estimatedSystemTokens) tok, tools=\(s.toolCount) (~\(s.estimatedToolSchemaTokens) tok)")
                    }
                }
                if audit.findings.isEmpty {
                    print("  Findings:                 0 (clean)")
                } else {
                    print("  Findings (\(audit.findings.count)):")
                    for finding in audit.findings {
                        print("    [\(finding.severity.uppercased())/\(finding.category)] \(finding.target)")
                        print("      \(finding.summary)")
                    }
                }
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
              pitask job reassign <job-id> --task <task-id> [--json]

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
              pitask task update <task-id> [--title "..."] [--parent <task-id|none>] [--status active|todo|done|archived] [--project <slug|none>] [--wake manual|on_attention|always] [--transfer-jobs-to <task-id>] [--json]
              pitask task archive <task-id> [--transfer-jobs-to <task-id>] [--json]
                (archive/done pauses the task's active jobs unless transferred)
              pitask task migrate-flat [--json]
            """)
        case ("inbox", _):
            print("""
            pitask inbox — Task Inbox messaging

            Subcommands:
              pitask inbox list <task-id> [--state unread|acked] [--json]
              pitask inbox send --to <task-id> --summary "..." [--from <task-id>] [--reply-to <id>] [--checkpoint <id>] [--no-wake] [--kind milestone|checkpoint|report|alert] [--level ok|warn|error] [--ref <key>] [--cooldown <seconds>] [--json]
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
              pitask milestone add <task-id> --title "..." [--id M-1] [--status pending|active|blocked|done] [--note "..."] [--depends-on M-0] [--json]
              pitask milestone add <task-id> --batch-json '[{"id":"M-1","title":"...","status":"active","depends_on":[]}]' [--json]
              pitask milestone update <milestone-id> --task <task-id> [--title "..."] [--status pending|active|blocked|done] [--note "..."] [--depends-on M-1,M-2|none] [--json]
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
              pitask todo add [--title <title> | <title>] [--task <task-id|none>] [--project <slug|id|none>] [--source-task <task-id>] [--due <iso>] [--note <text>] [--json]
            """)
        case ("todo", "list"):
            print("""
            pitask todo list — List todo items

            Usage:
              pitask todo list [--task <task-id>] [--project <slug|id>] [--status open|done|dismissed] [--unassigned] [--json]
            """)
        case ("todo", "update"):
            print("""
            pitask todo update — Update todo fields or reassign task/project ownership

            Usage:
              pitask todo update <todo-id> [--title <title>] [--status open|done|dismissed] [--task <task-id|none>] [--project <slug|id|none>] [--due <iso|none>] [--note <text>] [--json]
            """)
        case ("todo", "done"), ("todo", "dismiss"):
            print("""
            pitask todo \(subcommand ?? "") — Update todo status

            Usage:
              pitask todo \(subcommand ?? "") <todo-id> [--note <text>] [--json]
            """)
        case ("todo", _):
            print("""
            pitask todo — Manage task, project-backlog & standalone todos

            Subcommands:
              pitask todo list [--task <task-id>] [--project <slug|id>] [--status open|done|dismissed] [--unassigned] [--json]
              pitask todo add [--title <title> | <title>] [--task <task-id|none>] [--project <slug|id|none>] [--source-task <task-id>] [--due <iso>] [--note <text>] [--json]
              pitask todo update <todo-id> [--title <title>] [--status open|done|dismissed] [--task <task-id|none>] [--project <slug|id|none>] [--due <iso|none>] [--note <text>] [--json]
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
              pitask list create --task T-105 --key checklist --title "核对清单" \\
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
          pitask todo list|add|update|done|dismiss [--json]
          pitask list create|show|items|upsert|archive|stats [--json]
          pitask secret request|status|list|set|exec|extend|delete|clean [--json]
          pitask job list|add|run-now|pause|resume|runs|reassign [--json]
          pitask open task|project|code|secret|scheduler [target]
          pitask mcp

        Run `pitask <command> --help` or `pitask <command> <subcommand> --help` for detailed usage.
        """)
    }
}
