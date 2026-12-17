import Foundation

/// Standard Model Context Protocol (JSON-RPC 2.0 over stdio) server for `pitask mcp`.
public final class MCPServer: Sendable {
    public let env: PiTaskEnvironment

    public init(env: PiTaskEnvironment) {
        self.env = env
    }

    /// Runs the blocking stdio JSON-RPC 2.0 loop using strict `0x0A` byte framing.
    public func runStdioLoop() {
        let stdinHandle = FileHandle.standardInput
        let stdoutHandle = FileHandle.standardOutput
        var splitter = ByteLineSplitter()

        while true {
            let chunk = stdinHandle.availableData
            if chunk.isEmpty { break }
            let frames = splitter.append(chunk)
            for frame in frames {
                if let responseData = handleRequestData(frame) {
                    var out = responseData
                    out.append(0x0A)
                    stdoutHandle.write(out)
                }
            }
        }
        if let tail = splitter.finish(), let responseData = handleRequestData(tail) {
            var out = responseData
            out.append(0x0A)
            stdoutHandle.write(out)
        }
    }

    /// Processes a single JSON-RPC 2.0 request frame and returns a JSON-RPC 2.0 response payload
    /// (or `nil` for JSON-RPC notifications without an `id`).
    public func handleRequestData(_ data: Data) -> Data? {
        guard let req = try? JSONDecoder().decode([String: JSONValue].self, from: data) else {
            return encodeError(id: .null, code: -32700, message: "Parse error")
        }
        let id = req["id"]
        guard case let .string(method) = req["method"] else {
            return id.flatMap { encodeError(id: $0, code: -32600, message: "Invalid Request: missing method") }
        }

        // Notifications have no `id` and require no response
        guard let requestId = id else {
            return nil
        }

        switch method {
        case "initialize":
            return encodeResult(id: requestId, result: .object([
                "protocolVersion": .string("2024-11-05"),
                "capabilities": .object(["tools": .object([:])]),
                "serverInfo": .object([
                    "name": .string("pitask"),
                    "version": .string("0.5.0"),
                ]),
            ]))

        case "ping":
            return encodeResult(id: requestId, result: .object([:]))

        case "tools/list":
            return encodeResult(id: requestId, result: .object([
                "tools": .array(Self.toolDefinitions),
            ]))

        case "tools/call":
            guard case let .object(params) = req["params"],
                  case let .string(toolName) = params["name"]
            else {
                return encodeError(id: requestId, code: -32602, message: "Missing tool name")
            }
            let args: [String: JSONValue]
            if case let .object(a) = params["arguments"] {
                args = a
            } else {
                args = [:]
            }
            return handleToolCall(id: requestId, name: toolName, args: args)

        default:
            return encodeError(id: requestId, code: -32601, message: "Method not found: \(method)")
        }
    }

    private func handleToolCall(id: JSONValue, name: String, args: [String: JSONValue]) -> Data? {
        do {
            let jsonText: String
            switch name {
            // MARK: Project Discovery & Registry
            case "pitask_project_list":
                jsonText = try CanonicalJSON.encodeCompact(env.projects.projectIndex())
            case "pitask_project_search":
                jsonText = try CanonicalJSON.encodeCompact(env.projects.searchProjects(requireStringArg(args, "query")))
            case "pitask_project_context":
                jsonText = try CanonicalJSON.encodeCompact(env.projects.projectContext(requireStringArg(args, "ref")))
            case "pitask_project_path":
                jsonText = try CanonicalJSON.encodeCompact(env.projects.projectPath(requireStringArg(args, "ref")))

            case "pitask_list_projects":
                let includeArchived = boolArg(args, "include_archived") ?? false
                let items = try env.projects.list(includeArchived: includeArchived)
                jsonText = try CanonicalJSON.encodeCompact(items)

            case "pitask_get_project":
                let identifier = try requireStringArg(args, "project")
                let proj = try env.projects.resolveProject(identifier, includeArchived: true)
                jsonText = try CanonicalJSON.encodeCompact(proj)

            // MARK: Tasks
            case "pitask_task_tree":
                let projectId = stringArg(args, "project_id")
                let includeArchived = boolArg(args, "include_archived") ?? false
                let tree = try env.tasks.buildTree(projectId: projectId, includeArchived: includeArchived)
                jsonText = try CanonicalJSON.encodeCompact(tree)

            case "pitask_task_search":
                let query = (stringArg(args, "query") ?? "").trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                let projectId = stringArg(args, "project_id")
                let status = try optionalEnumArg(args, "status", TaskStatus.self)
                let includeArchived = boolArg(args, "include_archived") ?? false
                let limit = max(1, min(try intArg(args, "limit") ?? 30, 200))
                let all = try env.tasks.listTasks(projectId: projectId, status: status)
                let matched = all.filter { task in
                    if !includeArchived && status != .archived && task.status == .archived {
                        return false
                    }
                    guard !query.isEmpty else { return true }
                    return task.id.lowercased().contains(query) || task.title.lowercased().contains(query)
                }.prefix(limit)
                jsonText = try CanonicalJSON.encodeCompact(Array(matched))

            case "pitask_task_brief":
                let taskId = try requireStringArg(args, "task_id")
                let brief = try env.briefBuilder.build(taskId: taskId)
                jsonText = try CanonicalJSON.encodeCompact(brief)

            case "pitask_create_task":
                let title = try requireStringArg(args, "title")
                let parentId = stringArg(args, "parent_id")
                let projectId = stringArg(args, "project_id") ?? ""
                let goal = stringArg(args, "goal") ?? ""
                let status = try optionalEnumArg(args, "status", TaskStatus.self) ?? .active
                let wakePolicy = try optionalEnumArg(args, "wake_policy", WakePolicy.self)
                let task = try env.tasks.createTask(
                    title: title,
                    parentId: parentId,
                    projectId: projectId,
                    status: status,
                    wakePolicy: wakePolicy,
                    goal: goal,
                    launch: .init(provider: stringArg(args, "provider"), model: stringArg(args, "model"), thinking: stringArg(args, "thinking_level"))
                )
                UnixSocketIPCClient.notify(socketURL: env.paths.socketFile, event: "db_changed", taskId: task.id)
                jsonText = try CanonicalJSON.encodeCompact(task)

            case "pitask_update_task":
                let taskId = try requireStringArg(args, "task_id")
                let status = try optionalEnumArg(args, "status", TaskStatus.self)
                let wakePolicy = try optionalEnumArg(args, "wake_policy", WakePolicy.self)
                let updated = try env.tasks.updateTask(
                    taskId,
                    title: stringArg(args, "title"),
                    projectId: stringArg(args, "project_id"),
                    status: status,
                    wakePolicy: wakePolicy,
                    archiveNote: stringArg(args, "archive_note")
                )
                if updated.status == .done || updated.status == .archived {
                    _ = env.secrets.purgeForCompletedTask(taskId: taskId)
                }
                UnixSocketIPCClient.notify(socketURL: env.paths.socketFile, event: "db_changed", taskId: taskId)
                jsonText = try CanonicalJSON.encodeCompact(updated)

            // MARK: Milestones (DAG)
            case "pitask_add_milestone":
                let taskId = try requireStringArg(args, "task_id")
                let title = try requireStringArg(args, "title")
                let status = try optionalEnumArg(args, "status", MilestoneStatus.self) ?? .pending
                let deps = try stringArrayArg(args, "depends_on") ?? []
                let created = try env.tasks.addMilestone(
                    taskId: taskId,
                    id: stringArg(args, "milestone_id"),
                    title: title,
                    status: status,
                    note: stringArg(args, "note") ?? "",
                    dependsOn: deps
                )
                UnixSocketIPCClient.notify(socketURL: env.paths.socketFile, event: "db_changed", taskId: taskId)
                jsonText = try CanonicalJSON.encodeCompact(created)

            case "pitask_update_milestone":
                let taskId = try requireStringArg(args, "task_id")
                let msId = try requireStringArg(args, "milestone_id")
                let status = try optionalEnumArg(args, "status", MilestoneStatus.self)
                let updated = try env.tasks.updateMilestone(
                    taskId: taskId,
                    id: msId,
                    title: stringArg(args, "title"),
                    status: status,
                    note: stringArg(args, "note")
                )
                UnixSocketIPCClient.notify(socketURL: env.paths.socketFile, event: "db_changed", taskId: taskId)
                jsonText = try CanonicalJSON.encodeCompact(updated)

            // MARK: Checkpoints
            case "pitask_list_checkpoints":
                let taskId = try requireStringArg(args, "task_id")
                let limit = max(1, min(try intArg(args, "limit") ?? 50, 200))
                let items = try env.tasks.listCheckpoints(taskId: taskId, limit: limit)
                jsonText = try CanonicalJSON.encodeCompact(items)

            case "pitask_add_checkpoint":
                let taskId = try requireStringArg(args, "task_id")
                let summary = try requireStringArg(args, "summary")
                let level = try optionalEnumArg(args, "level", CheckpointLevel.self) ?? .ok
                let pct = try intArg(args, "pct")
                let cp = try env.tasks.addCheckpoint(taskId: taskId, summary: summary, level: level, pct: pct, actor: "mcp")
                UnixSocketIPCClient.notify(socketURL: env.paths.socketFile, event: "db_changed", taskId: taskId)
                jsonText = try CanonicalJSON.encodeCompact(cp)

            // MARK: Inbox
            case "pitask_list_inbox":
                let taskId = stringArg(args, "task_id")
                let state = try optionalEnumArg(args, "state", InboxState.self)
                let limit = max(1, min(try intArg(args, "limit") ?? 100, 500))
                let items: [InboxMessage]
                if let taskId, !taskId.isEmpty {
                    items = Array(try env.tasks.listInbox(taskId: taskId, state: state).prefix(limit))
                } else {
                    items = try env.tasks.listAllInbox(state: state, limit: limit)
                }
                jsonText = try CanonicalJSON.encodeCompact(items)

            case "pitask_send_inbox":
                let toTaskId = try requireStringArg(args, "to_task_id")
                let summary = try requireStringArg(args, "summary")
                let kind = try optionalEnumArg(args, "kind", InboxKind.self) ?? .report
                let level = try optionalEnumArg(args, "level", CheckpointLevel.self) ?? .ok
                let res = try env.tasks.sendInbox(
                    toTaskId: toTaskId,
                    fromTaskId: stringArg(args, "from_task_id") ?? "external:mcp",
                    kind: kind,
                    summary: summary,
                    replyTo: try intArg(args, "reply_to").map { Int64($0) },
                    checkpoint: try intArg(args, "checkpoint_id").map { Int64($0) },
                    ref: stringArg(args, "ref") ?? "",
                    level: level,
                    actor: "mcp"
                )
                _ = UnixSocketIPCClient.sendFrame(socketURL: env.paths.socketFile, frame: IPCNotificationFrame(
                    event: res.deduplicated ? "inbox_updated" : "inbox_received", taskId: toTaskId, requestId: String(res.message.id)))
                jsonText = try CanonicalJSON.encodeCompact(res)

            case "pitask_ack_inbox":
                if boolArg(args, "ack_all") == true {
                    let taskId = try requireStringArg(args, "task_id")
                    let res = try env.tasks.ackAllUnreadInbox(taskId: taskId)
                    UnixSocketIPCClient.notify(socketURL: env.paths.socketFile, event: "db_changed", taskId: taskId)
                    jsonText = try CanonicalJSON.encodeCompact(res)
                } else if let ids = try intArrayArg(args, "inbox_ids"), !ids.isEmpty {
                    let res = try env.tasks.ackInboxBatch(ids: ids.map(Int64.init))
                    UnixSocketIPCClient.notify(socketURL: env.paths.socketFile, event: "db_changed", taskId: stringArg(args, "task_id"))
                    jsonText = try CanonicalJSON.encodeCompact(res)
                } else if let inboxId = try intArg(args, "inbox_id") {
                    let acked = try env.tasks.ackInbox(id: Int64(inboxId))
                    UnixSocketIPCClient.notify(socketURL: env.paths.socketFile, event: "db_changed", taskId: acked.toTaskId)
                    jsonText = try CanonicalJSON.encodeCompact(acked)
                } else {
                    throw PiTaskError.invalidInput("Provide 'inbox_id', 'inbox_ids', or 'ack_all: true' with 'task_id'.")
                }

            // MARK: Todos
            case "pitask_list_todos":
                let taskId = stringArg(args, "task_id")
                let projectId = stringArg(args, "project_id")
                let status = try optionalEnumArg(args, "status", TodoStatus.self)
                let items = try env.todos.list(taskId: taskId, projectId: projectId, status: status)
                jsonText = try CanonicalJSON.encodeCompact(items)

            case "pitask_add_todo":
                let title = try requireStringArg(args, "title")
                let taskId = stringArg(args, "task_id")
                let projectId = stringArg(args, "project_id") ?? ""
                let dueAt = stringArg(args, "due_at") ?? ""
                let note = stringArg(args, "note") ?? ""
                let created = try env.todos.add(title: title, taskId: taskId, projectId: projectId, dueAt: dueAt, note: note, actor: "mcp")
                UnixSocketIPCClient.notify(socketURL: env.paths.socketFile, event: "db_changed", taskId: taskId)
                jsonText = try CanonicalJSON.encodeCompact(created)

            case "pitask_update_todo":
                let todoId = try requireStringArg(args, "todo_id")
                let status = try requireEnumArg(args, "status", TodoStatus.self)
                let updated = try env.todos.updateStatus(id: todoId, status: status, note: stringArg(args, "note"))
                UnixSocketIPCClient.notify(socketURL: env.paths.socketFile, event: "db_changed", taskId: updated.taskId)
                jsonText = try CanonicalJSON.encodeCompact(updated)

            // MARK: Structured Lists
            case "pitask_create_list":
                let taskId = try requireStringArg(args, "task_id")
                let key = try requireStringArg(args, "key")
                let title = try requireStringArg(args, "title")
                let description = stringArg(args, "description") ?? ""
                guard case let .object(rawFields) = args["fields"], !rawFields.isEmpty else {
                    throw PiTaskError.invalidInput("Missing required object 'fields' mapping field names to definitions.")
                }
                var fields: [String: ListFieldDefinition] = [:]
                for (fieldName, fieldVal) in rawFields {
                    guard case let .object(defObj) = fieldVal else {
                        throw PiTaskError.invalidInput("Field '\(fieldName)' definition must be an object.")
                    }
                    let fieldType = try requireEnumArg(defObj, "type", ListFieldType.self)
                    let isRequired = boolArg(defObj, "required") ?? false
                    let options = try stringArrayArg(defObj, "options")
                    let fieldDesc = stringArg(defObj, "description")
                    fields[fieldName] = ListFieldDefinition(type: fieldType, required: isRequired, options: options, description: fieldDesc)
                }
                let created = try env.lists.createList(taskId: taskId, key: key, title: title, description: description, fields: fields, actor: "mcp")
                UnixSocketIPCClient.notify(socketURL: env.paths.socketFile, event: "db_changed", taskId: taskId)
                jsonText = try CanonicalJSON.encodeCompact(created)

            case "pitask_query_list":
                let taskId = try requireStringArg(args, "task_id")
                let key = try requireStringArg(args, "key")
                let includeArchived = boolArg(args, "include_archived") ?? false
                let list = try env.lists.requireList(taskId: taskId, key: key)
                let items = try env.lists.listItems(listId: list.id, includeArchived: includeArchived)
                jsonText = try CanonicalJSON.encodeCompact(items)

            case "pitask_upsert_list_item":
                let taskId = try requireStringArg(args, "task_id")
                let key = try requireStringArg(args, "key")
                guard case let .object(rowData) = args["data"] else {
                    throw PiTaskError.invalidInput("Missing required object 'data'")
                }
                let list = try env.lists.requireList(taskId: taskId, key: key)
                let recordId = try intArg(args, "record_id").map(Int64.init)
                let item = try env.lists.upsertItem(listId: list.id, recordId: recordId, data: rowData, actor: "mcp")
                UnixSocketIPCClient.notify(socketURL: env.paths.socketFile, event: "db_changed", taskId: taskId)
                jsonText = try CanonicalJSON.encodeCompact(item)

            case "pitask_list_stats":
                let taskId = try requireStringArg(args, "task_id")
                let key = try requireStringArg(args, "key")
                let list = try env.lists.requireList(taskId: taskId, key: key)
                let stats = try env.lists.stats(listId: list.id, groupBy: stringArg(args, "group_by"))
                jsonText = try CanonicalJSON.encodeCompact(stats)

            // MARK: Conversation History Search & Read
            case "pitask_history_search":
                let taskId = try requireStringArg(args, "task_id")
                let query = try requireStringArg(args, "query")
                let roles = try stringArrayArg(args, "roles").map { Set($0) }
                let segment = try intArg(args, "segment")
                let since = stringArg(args, "since")
                let limit = try intArg(args, "limit") ?? 10
                let offset = try intArg(args, "offset") ?? 0
                let segStore = StreamSegmentStore(db: env.db, paths: env.paths)
                let res = try segStore.searchHistory(taskId: taskId, query: query, roles: roles, segment: segment, since: since, limit: limit, offset: offset)
                jsonText = try CanonicalJSON.encodeCompact(res)

            case "pitask_history_read":
                let taskId = try requireStringArg(args, "task_id")
                guard let segment = try intArg(args, "segment") else {
                    throw PiTaskError.invalidInput("Missing required integer 'segment'")
                }
                let entryId = try requireStringArg(args, "entry_id")
                let before = try intArg(args, "before") ?? 2
                let after = try intArg(args, "after") ?? 2
                let maxChars = try intArg(args, "max_chars") ?? 4000
                let segStore = StreamSegmentStore(db: env.db, paths: env.paths)
                let res = try segStore.readHistoryAround(taskId: taskId, segment: segment, entryId: entryId, before: before, after: after, maxCharsPerEntry: maxChars)
                jsonText = try CanonicalJSON.encodeCompact(res)

            // MARK: Scheduled Jobs (0-Token Shell)
            case "pitask_list_jobs":
                let status = try optionalEnumArg(args, "status", JobStatus.self)
                let taskId = stringArg(args, "task_id")
                let scheduler = SchedulerEngine(env: env)
                if let jobId = stringArg(args, "job_id"), !jobId.isEmpty {
                    let job = try scheduler.requireJob(jobId)
                    let runs = try scheduler.listRuns(jobId: jobId, limit: try intArg(args, "runs_limit") ?? 20)
                    struct JobDetailPayload: Codable {
                        let job: JobRecord
                        let runs: [JobRunRecord]
                    }
                    jsonText = try CanonicalJSON.encodeCompact(JobDetailPayload(job: job, runs: runs))
                } else {
                    let jobs = try scheduler.listJobs(status: status, taskId: taskId)
                    jsonText = try CanonicalJSON.encodeCompact(jobs)
                }

            case "pitask_create_job":
                let title = try requireStringArg(args, "title")
                let shellCommand = try requireStringArg(args, "shell_command")
                let taskId = stringArg(args, "task_id")
                let projectId = stringArg(args, "project_id") ?? ""
                let scheduleKind = try optionalEnumArg(args, "schedule_kind", JobScheduleKind.self) ?? .interval
                let intervalSeconds = try intArg(args, "interval_seconds") ?? 300
                let workingDir = stringArg(args, "working_directory") ?? ""
                let inboxTrigger = try optionalEnumArg(args, "inbox_trigger", JobInboxTrigger.self) ?? .onFailure
                let wakeOverride = try optionalEnumArg(args, "wake_override", WakeOverride.self) ?? .inherit
                let maxRuns = try intArg(args, "max_runs") ?? 0
                let scheduler = SchedulerEngine(env: env)
                let created = try scheduler.createJob(
                    title: title,
                    shellCommand: shellCommand,
                    taskId: taskId,
                    projectId: projectId,
                    scheduleKind: scheduleKind,
                    intervalSeconds: intervalSeconds,
                    workingDirectory: workingDir,
                    inboxTrigger: inboxTrigger,
                    wakeOverride: wakeOverride,
                    maxRuns: maxRuns,
                    actor: "mcp"
                )
                UnixSocketIPCClient.notify(socketURL: env.paths.socketFile, event: "db_changed", taskId: taskId)
                jsonText = try CanonicalJSON.encodeCompact(created)

            case "pitask_manage_job":
                let jobId = try requireStringArg(args, "job_id")
                let action = try requireStringArg(args, "action").lowercased()
                let scheduler = SchedulerEngine(env: env)
                switch action {
                case "pause":
                    let job = try scheduler.updateJobStatus(jobId, status: .paused)
                    UnixSocketIPCClient.notify(socketURL: env.paths.socketFile, event: "db_changed", taskId: job.taskId)
                    jsonText = try CanonicalJSON.encodeCompact(job)
                case "resume":
                    let job = try scheduler.updateJobStatus(jobId, status: .active)
                    UnixSocketIPCClient.notify(socketURL: env.paths.socketFile, event: "db_changed", taskId: job.taskId)
                    jsonText = try CanonicalJSON.encodeCompact(job)
                case "cancel":
                    let job = try scheduler.updateJobStatus(jobId, status: .cancelled)
                    UnixSocketIPCClient.notify(socketURL: env.paths.socketFile, event: "db_changed", taskId: job.taskId)
                    jsonText = try CanonicalJSON.encodeCompact(job)
                case "done":
                    let job = try scheduler.updateJobStatus(jobId, status: .done)
                    UnixSocketIPCClient.notify(socketURL: env.paths.socketFile, event: "db_changed", taskId: job.taskId)
                    jsonText = try CanonicalJSON.encodeCompact(job)
                case "run_now":
                    let run = try runBlockingAsync { try await scheduler.runNow(jobId: jobId) }
                    UnixSocketIPCClient.notify(socketURL: env.paths.socketFile, event: "db_changed", taskId: nil)
                    jsonText = try CanonicalJSON.encodeCompact(run)
                default:
                    throw PiTaskError.invalidInput("Invalid action '\(action)'. Expected one of: pause, resume, cancel, done, run_now.")
                }

            // MARK: Ephemeral Secrets (AI-Safe Zero-Leak Summaries & Redacted Exec)
            case "pitask_secret_list":
                let now = Date()
                let taskId = stringArg(args, "task_id")
                let projectId = stringArg(args, "project_id")
                let slots: [EphemeralConfigSlot]
                if let taskId, !taskId.isEmpty {
                    slots = try env.secrets.listVisibleForTask(taskId: taskId, projectId: projectId, now: now)
                } else {
                    let scope = try optionalEnumArg(args, "scope", EphemeralConfigScope.self)
                    slots = try env.secrets.list(scope: scope, taskId: taskId, projectId: projectId, now: now)
                }
                jsonText = try CanonicalJSON.encodeCompact(slots.map { $0.aiSafeSummary(asOf: now) })

            case "pitask_secret_request":
                let now = Date()
                let kind = try optionalEnumArg(args, "kind", EphemeralConfigKind.self) ?? .env
                let scope = try optionalEnumArg(args, "scope", EphemeralConfigScope.self) ?? .task
                let taskId = stringArg(args, "task_id")
                let projectId = stringArg(args, "project_id")
                let ttlSeconds = try intArg(args, "ttl_seconds") ?? EphemeralConfigStore.defaultTTLSeconds
                let purgeOnDone = boolArg(args, "purge_on_task_done") ?? true
                var fields: [EphemeralConfigField] = []
                if case let .array(rawFields) = args["fields"] {
                    for item in rawFields {
                        if case let .string(key) = item {
                            fields.append(EphemeralConfigField(key: key, label: key, sensitive: true, required: true))
                        } else if case let .object(obj) = item, case let .string(key) = obj["key"] {
                            let label: String = { if case let .string(l) = obj["label"], !l.isEmpty { return l }; return key }()
                            let sensitive: Bool = { if case let .bool(b) = obj["sensitive"] { return b }; return true }()
                            let required: Bool = { if case let .bool(b) = obj["required"] { return b }; return true }()
                            let defVal: String = { if case let .string(d) = obj["default_value"] { return d }; return "" }()
                            fields.append(EphemeralConfigField(key: key, label: label, sensitive: sensitive, required: required, defaultValue: defVal))
                        }
                    }
                }
                let slot = try env.secrets.requestSlot(
                    id: stringArg(args, "slot_id"),
                    title: stringArg(args, "title"),
                    notes: stringArg(args, "notes") ?? "",
                    kind: kind,
                    scope: scope,
                    taskId: taskId,
                    projectId: projectId,
                    purgeOnTaskDone: purgeOnDone,
                    fileExtension: stringArg(args, "file_extension"),
                    fields: fields,
                    ttlSeconds: ttlSeconds,
                    now: now
                )
                UnixSocketIPCClient.notify(socketURL: env.paths.socketFile, event: "secret_requested",
                                           taskId: slot.taskId, slotId: slot.id)
                jsonText = try CanonicalJSON.encodeCompact(slot.aiSafeSummary(asOf: now))

            case "pitask_secret_exec":
                let slotId = try requireStringArg(args, "slot_id")
                guard let command = try stringArrayArg(args, "command"), !command.isEmpty else {
                    throw PiTaskError.invalidInput("Missing required non-empty string array 'command'.")
                }
                let stdinFormat = try optionalEnumArg(args, "stdin_format", SecretStdinFormat.self)
                let executor = SecretExecutor(store: env.secrets, paths: env.paths)
                let result = try executor.execute(
                    slotId: slotId,
                    command: command,
                    workingDirectory: stringArg(args, "cwd"),
                    envFileVar: stringArg(args, "env_file_var"),
                    jsonFileVar: stringArg(args, "json_file_var"),
                    yamlFileVar: stringArg(args, "yaml_file_var"),
                    fileVar: stringArg(args, "file_var"),
                    stdinFormat: stdinFormat,
                    redactOutput: true
                )
                jsonText = try CanonicalJSON.encodeCompact(result)

            // MARK: Active Subscription Channels
            case "pitask_list_subscriptions":
                let taskId = stringArg(args, "task_id")
                let status = try optionalEnumArg(args, "status", SubscriptionStatus.self)
                let limit = max(1, min(try intArg(args, "limit") ?? 100, 200))
                let subs = try env.subscriptions.list(taskId: taskId, status: status, limit: limit)
                jsonText = try CanonicalJSON.encodeCompact(subs)

            case "pitask_manage_subscription":
                let action = try requireStringArg(args, "action").lowercased()
                switch action {
                case "create":
                    let taskId = try requireStringArg(args, "task_id")
                    let title = try requireStringArg(args, "title")
                    let mode = try optionalEnumArg(args, "mode", SubscriptionMode.self) ?? .oneshot
                    let ttlSeconds = try intArg(args, "ttl_seconds") ?? 7200
                    let onTimeout = try optionalEnumArg(args, "on_timeout", SubscriptionTimeoutBehavior.self) ?? .notify
                    let resumeHint = stringArg(args, "resume_hint") ?? ""
                    let matchRef = stringArg(args, "match_ref") ?? ""
                    let maxDeliveries = try intArg(args, "max_deliveries") ?? 30
                    let sub = try env.subscriptions.create(
                        taskId: taskId,
                        title: title,
                        mode: mode,
                        ttlSeconds: ttlSeconds,
                        onTimeout: onTimeout,
                        resumeHint: resumeHint,
                        matchRef: matchRef,
                        maxDeliveries: maxDeliveries
                    )
                    UnixSocketIPCClient.notify(socketURL: env.paths.socketFile, event: "db_changed", taskId: taskId)
                    jsonText = try CanonicalJSON.encodeCompact(sub)
                case "cancel", "close":
                    let subId = try requireStringArg(args, "subscription_id")
                    let cancelled = try env.subscriptions.cancel(id: subId)
                    UnixSocketIPCClient.notify(socketURL: env.paths.socketFile, event: "db_changed", taskId: cancelled.taskId)
                    jsonText = try CanonicalJSON.encodeCompact(cancelled)
                default:
                    throw PiTaskError.invalidInput("Invalid action '\(action)'. Expected 'create' or 'cancel'.")
                }

            default:
                return encodeError(id: id, code: -32601, message: "Unknown MCP tool '\(name)'")
            }

            return encodeResult(id: id, result: .object([
                "content": .array([
                    .object([
                        "type": .string("text"),
                        "text": .string(jsonText),
                    ]),
                ]),
                "isError": .bool(false),
            ]))
        } catch {
            let code = (error as? ProjectDiscoveryError)?.code ?? (error as? PiTaskError)?.code ?? "internal_error"
            return encodeResult(id: id, result: .object([
                "content": .array([
                    .object([
                        "type": .string("text"),
                        "text": .string("Error: [\(code)] \(error.localizedDescription)"),
                    ]),
                ]),
                "isError": .bool(true),
            ]))
        }
    }

    // MARK: - Helpers

    private func encodeResult(id: JSONValue, result: JSONValue) -> Data? {
        let obj: [String: JSONValue] = [
            "jsonrpc": .string("2.0"),
            "id": id,
            "result": result,
        ]
        return (try? CanonicalJSON.encodeCompact(obj)).map { Data($0.utf8) }
    }

    private func encodeError(id: JSONValue, code: Int, message: String) -> Data? {
        let obj: [String: JSONValue] = [
            "jsonrpc": .string("2.0"),
            "id": id,
            "error": .object([
                "code": .number(Double(code)),
                "message": .string(message),
            ]),
        ]
        return (try? CanonicalJSON.encodeCompact(obj)).map { Data($0.utf8) }
    }

    private func stringArg(_ args: [String: JSONValue], _ key: String) -> String? {
        if case let .string(s) = args[key] { return s }
        return nil
    }

    private func requireStringArg(_ args: [String: JSONValue], _ key: String) throws -> String {
        guard let s = stringArg(args, key), !s.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw PiTaskError.invalidInput("Missing required string argument '\(key)'")
        }
        return s
    }

    private func boolArg(_ args: [String: JSONValue], _ key: String) -> Bool? {
        if case let .bool(b) = args[key] { return b }
        return nil
    }

    private func integer(_ value: JSONValue, key: String) throws -> Int {
        // JSONValue represents numbers as Double. Reject integers that could
        // have rounded to a different ID before the database lookup.
        guard case let .number(n) = value, abs(n) <= 9_007_199_254_740_991,
              let exact = Int(exactly: n) else {
            throw PiTaskError.invalidInput("Expected a safe integer for '\(key)'.")
        }
        return exact
    }

    private func intArg(_ args: [String: JSONValue], _ key: String) throws -> Int? {
        try args[key].map { try integer($0, key: key) }
    }

    private func arrayArg(_ args: [String: JSONValue], _ key: String) throws -> [JSONValue]? {
        guard let raw = args[key] else { return nil }
        guard case let .array(items) = raw else {
            throw PiTaskError.invalidInput("Expected an array for '\(key)'.")
        }
        return items
    }

    private func stringArrayArg(_ args: [String: JSONValue], _ key: String) throws -> [String]? {
        try arrayArg(args, key)?.map {
            guard case let .string(value) = $0 else {
                throw PiTaskError.invalidInput("Expected strings in '\(key)'.")
            }
            return value
        }
    }

    private func intArrayArg(_ args: [String: JSONValue], _ key: String) throws -> [Int]? {
        try arrayArg(args, key)?.map { try integer($0, key: key) }
    }

    private func optionalEnumArg<T: RawRepresentable & CaseIterable>(
        _ args: [String: JSONValue],
        _ key: String,
        _ type: T.Type
    ) throws -> T? where T.RawValue == String {
        guard args[key] != nil else { return nil }
        let raw = try requireStringArg(args, key)
        guard let parsed = T(rawValue: raw) else {
            let allowed = T.allCases.map(\.rawValue).joined(separator: ", ")
            throw PiTaskError.invalidInput("Invalid '\(key)' value '\(raw)'. Allowed values: \(allowed).")
        }
        return parsed
    }

    private func requireEnumArg<T: RawRepresentable & CaseIterable>(
        _ args: [String: JSONValue],
        _ key: String,
        _ type: T.Type
    ) throws -> T where T.RawValue == String {
        guard let parsed = try optionalEnumArg(args, key, type) else {
            let allowed = T.allCases.map(\.rawValue).joined(separator: ", ")
            throw PiTaskError.invalidInput("Missing required '\(key)'. Allowed values: \(allowed).")
        }
        return parsed
    }

    private func runBlockingAsync<T: Sendable>(_ operation: @escaping @Sendable () async throws -> T) throws -> T {
        let box = MCPAsyncResultBox<T>()
        let sem = DispatchSemaphore(value: 0)
        Task.detached {
            do {
                box.result = .success(try await operation())
            } catch {
                box.result = .failure(error)
            }
            sem.signal()
        }
        sem.wait()
        guard let result = box.result else {
            throw PiTaskError.processError("Async MCP operation did not produce a result.")
        }
        return try result.get()
    }
}

private final class MCPAsyncResultBox<T: Sendable>: @unchecked Sendable {
    var result: Result<T, Error>?
}
