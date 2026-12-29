import Foundation

/// Host-enforced scope for `pitask mcp` when injected into a task or temporary session
/// (e.g., `pitask mcp --task <task-id>` or `pitask mcp --session <session-id>`).
public struct MCPServerScope: Sendable, Equatable {
    public let scopedTaskId: String?
    public let scopedSessionId: String?
    public let readOnlyTemporary: Bool

    public init(
        scopedTaskId: String? = nil,
        scopedSessionId: String? = nil,
        readOnlyTemporary: Bool = false
    ) {
        self.scopedTaskId = scopedTaskId?.isEmpty == true ? nil : scopedTaskId
        self.scopedSessionId = scopedSessionId?.isEmpty == true ? nil : scopedSessionId
        self.readOnlyTemporary = readOnlyTemporary
    }

    public static let unrestricted = MCPServerScope()

    public var isTaskScoped: Bool { scopedTaskId != nil }
    public var isTemporaryScoped: Bool { readOnlyTemporary || scopedSessionId != nil }
    public var effectiveOwnerId: String? { scopedTaskId ?? scopedSessionId }
}

/// Standard Model Context Protocol (JSON-RPC 2.0 over stdio) server for `pitask mcp`.
public final class MCPServer: Sendable {
    public let env: PiTaskEnvironment
    public let scope: MCPServerScope
    public let secretPollIntervalMs: Int

    public init(
        env: PiTaskEnvironment,
        scope: MCPServerScope = .unrestricted,
        secretPollIntervalMs: Int = 500
    ) {
        self.env = env
        self.scope = scope
        self.secretPollIntervalMs = max(10, secretPollIntervalMs)
    }

    private var visibleToolDefinitions: [JSONValue] {
        if scope.isTemporaryScoped {
            return Self.temporarySessionToolDefinitions
        }
        if scope.isTaskScoped {
            return Self.taskScopedToolDefinitions
        }
        return Self.toolDefinitions
    }

    private var actorName: String {
        if let ownerId = scope.scopedTaskId ?? scope.scopedSessionId {
            if let envRuntime = ProcessInfo.processInfo.environment["PITASK_RUNTIME"]?
                .trimmingCharacters(in: .whitespacesAndNewlines)
                .lowercased(),
               !envRuntime.isEmpty
            {
                return "\(envRuntime):\(ownerId)"
            }
            let segStore = StreamSegmentStore(db: env.db, paths: env.paths)
            let prefix: String
            switch segStore.runtimeKind(for: ownerId) {
            case .codexAppServer: prefix = "codex"
            case .agyACP: prefix = "acp"
            case .pi: prefix = "pi"
            }
            return "\(prefix):\(ownerId)"
        }
        return "mcp"
    }

    private func resolveOptionalProjectId(_ raw: String?) -> String? {
        guard let raw else { return nil }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        if let project = try? env.projects.resolveProject(trimmed, includeArchived: true) {
            return project.id
        }
        return trimmed
    }

    private func resolveTaskId(_ requested: String?, fieldName: String = "task_id") throws -> String {
        if let requested {
            let trimmed = requested.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty {
                return trimmed
            }
        }
        if let scoped = scope.scopedTaskId {
            return scoped
        }
        throw PiTaskError.invalidInput("Missing required string argument '\(fieldName)'")
    }

    private func optionalScopedTaskId(_ requested: String?) -> String? {
        if let requested {
            let trimmed = requested.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty {
                if trimmed == "*" || trimmed.lowercased() == "all" {
                    return nil
                }
                return trimmed
            }
        }
        return scope.scopedTaskId
    }

    private func scopedTaskProjectId() -> String? {
        guard let scoped = scope.scopedTaskId,
              let task = try? env.tasks.getTask(scoped),
              !task.projectId.isEmpty
        else { return nil }
        return task.projectId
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
                    "version": .string("0.7.0"),
                ]),
            ]))

        case "ping":
            return encodeResult(id: requestId, result: .object([:]))

        case "tools/list":
            return encodeResult(id: requestId, result: .object([
                "tools": .array(visibleToolDefinitions),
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
            if scope.isTemporaryScoped && !Self.temporaryAllowedTools.contains(name) {
                throw PiTaskError.invalidInput("Access denied: tool '\(name)' is unavailable in temporary session scope.")
            }
            let jsonText: String
            switch name {
            // MARK: Project Discovery & Registry
            case "pitask_project_list":
                jsonText = try CanonicalJSON.encodeCompact(env.projects.projectIndex())
            case "pitask_project_search":
                jsonText = try CanonicalJSON.encodeCompact(env.projects.searchProjects(requireStringArg(args, "query")))
            case "pitask_project_context":
                jsonText = try CanonicalJSON.encodeCompact(env.projectContext(requireStringArg(args, "ref")))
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
                let projectId = resolveOptionalProjectId(stringArg(args, "project_id"))
                let includeArchived = boolArg(args, "include_archived") ?? false
                let tree = try env.tasks.buildTree(projectId: projectId, includeArchived: includeArchived)
                jsonText = try CanonicalJSON.encodeCompact(tree)

            case "pitask_task_search":
                let query = (stringArg(args, "query") ?? "").trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                let projectId = resolveOptionalProjectId(stringArg(args, "project_id"))
                let kind = try optionalEnumArg(args, "kind", TaskKind.self)
                let status = try optionalEnumArg(args, "status", TaskStatus.self)
                let includeArchived = boolArg(args, "include_archived") ?? false
                let limit = max(1, min(try intArg(args, "limit") ?? 30, 200))
                let all = try env.tasks.listTasks(projectId: projectId, status: status, kind: kind)
                let matched = all.filter { task in
                    if !includeArchived && status != .archived && task.status == .archived {
                        return false
                    }
                    guard !query.isEmpty else { return true }
                    return task.id.lowercased().contains(query) || task.title.lowercased().contains(query)
                }.prefix(limit)
                jsonText = try CanonicalJSON.encodeCompact(Array(matched))

            case "pitask_task_brief":
                let taskId = try resolveTaskId(stringArg(args, "task_id"))
                let brief = try env.briefBuilder.build(taskId: taskId)
                jsonText = try CanonicalJSON.encodeCompact(brief)

            case "pitask_create_task":
                let title = try requireStringArg(args, "title")
                let parentId = stringArg(args, "parent_id")
                let projectId = resolveOptionalProjectId(stringArg(args, "project_id")) ?? scopedTaskProjectId() ?? ""
                let projectSlug = projectId.isEmpty ? nil : (try? env.projects.find(projectId))?.slug
                let rawSecRefs = try stringArrayArg(args, "secondary_project_ids") ?? []
                let secondaryIds = try rawSecRefs.compactMap { ref -> String? in
                    let trimmed = ref.trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !trimmed.isEmpty else { return nil }
                    return try env.projects.resolveProject(trimmed).id
                }
                let kind = try optionalEnumArg(args, "kind", TaskKind.self) ?? .standard
                let goal = stringArg(args, "goal") ?? ""
                let status = try optionalEnumArg(args, "status", TaskStatus.self) ?? .active
                let wakePolicy = try optionalEnumArg(args, "wake_policy", WakePolicy.self)
                let runtime = try optionalEnumArg(args, "runtime", AgentRuntimeKind.self)
                let task = try env.tasks.createTask(
                    title: title,
                    parentId: parentId,
                    projectId: projectId,
                    secondaryProjectIds: secondaryIds,
                    projectSlug: projectSlug,
                    kind: kind,
                    status: status,
                    wakePolicy: wakePolicy,
                    goal: goal,
                    launch: .init(runtime: runtime, provider: stringArg(args, "provider"), model: stringArg(args, "model"), thinking: stringArg(args, "thinking_level"))
                )
                UnixSocketIPCClient.notify(socketURL: env.paths.socketFile, event: "db_changed", taskId: task.id)
                jsonText = try CanonicalJSON.encodeCompact(task)

            case "pitask_subtask_spawn":
                let parentId = try resolveTaskId(stringArg(args, "parent_id"), fieldName: "parent_id")
                let title = try requireStringArg(args, "title")
                let goal = stringArg(args, "goal") ?? ""
                let milestones = try stringArrayArg(args, "milestones") ?? []
                let autoStart = boolArg(args, "auto_start") ?? true
                let initialPrompt = stringArg(args, "initial_prompt") ?? stringArg(args, "prompt") ?? ""
                let requestedRuntime = try optionalEnumArg(args, "runtime", AgentRuntimeKind.self)

                let parent = try env.tasks.requireTask(parentId)
                let projectSlug = parent.projectId.isEmpty ? nil : (try? env.projects.find(parent.projectId))?.slug
                let segStore = StreamSegmentStore(db: env.db, paths: env.paths)
                let effectiveRuntime = requestedRuntime ?? segStore.runtimeKind(for: parentId)
                let config = (try? PiTaskConfig.load(from: env.paths)) ?? PiTaskConfig()
                let autoStartApproved = autoStart && config.subtaskDispatchMode == .auto

                let subtask = try env.tasks.createTask(
                    title: title,
                    parentId: parent.id,
                    milestoneId: stringArg(args, "milestone_id"),
                    projectId: parent.projectId,
                    projectSlug: projectSlug,
                    status: autoStartApproved ? .active : .todo,
                    goal: goal,
                    launch: TaskLaunchOptions(
                        runtime: effectiveRuntime,
                        provider: stringArg(args, "provider"),
                        model: stringArg(args, "model"),
                        thinking: stringArg(args, "thinking_level")
                    )
                )
                var createdMilestones: [MilestoneRecord] = []
                for msTitle in milestones where !msTitle.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    let ms = try env.tasks.addMilestone(taskId: subtask.id, title: msTitle)
                    createdMilestones.append(ms)
                }
                UnixSocketIPCClient.notify(socketURL: env.paths.socketFile, event: "db_changed", taskId: subtask.id)
                struct SubtaskSpawnPayload: Codable {
                    let task: TaskRecord
                    let milestones: [MilestoneRecord]
                    let autoStartRequested: Bool
                    let autoStartApproved: Bool
                    let initialPrompt: String
                    let runtimeKind: String
                    enum CodingKeys: String, CodingKey {
                        case task, milestones
                        case autoStartRequested = "auto_start_requested"
                        case autoStartApproved = "auto_start_approved"
                        case initialPrompt = "initial_prompt"
                        case runtimeKind = "runtime_kind"
                    }
                }
                jsonText = try CanonicalJSON.encodeCompact(SubtaskSpawnPayload(
                    task: subtask,
                    milestones: createdMilestones,
                    autoStartRequested: autoStart,
                    autoStartApproved: autoStartApproved,
                    initialPrompt: initialPrompt,
                    runtimeKind: effectiveRuntime.rawValue
                ))

            case "pitask_handoff":
                let taskId = try resolveTaskId(stringArg(args, "task_id"))
                let currentState = try requireStringArg(args, "current_state")
                let nextAction = try requireStringArg(args, "next_action")
                let blockers = try stringArrayArg(args, "blockers") ?? []
                let openQuestions = try stringArrayArg(args, "open_questions") ?? []
                let keyRefs = try stringArrayArg(args, "key_refs") ?? []
                let handoff = StructuredHandoff(
                    currentState: currentState,
                    nextAction: nextAction,
                    blockers: blockers,
                    openQuestions: openQuestions,
                    keyRefs: keyRefs
                )
                let segStore = StreamSegmentStore(db: env.db, paths: env.paths)
                let updatedSeg = try segStore.savePendingHandoff(taskId: taskId, handoff: handoff)
                UnixSocketIPCClient.notify(socketURL: env.paths.socketFile, event: "db_changed", taskId: taskId)
                jsonText = try CanonicalJSON.encodeCompact(updatedSeg)

            case "pitask_update_task":
                let taskId = try resolveTaskId(stringArg(args, "task_id"))
                let kind = try optionalEnumArg(args, "kind", TaskKind.self)
                let status = try optionalEnumArg(args, "status", TaskStatus.self)
                let wakePolicy = try optionalEnumArg(args, "wake_policy", WakePolicy.self)
                let secondaryUpdate: [String]?
                if let rawArr = try stringArrayArg(args, "secondary_project_ids") {
                    secondaryUpdate = try rawArr.compactMap { ref -> String? in
                        let trimmed = ref.trimmingCharacters(in: .whitespacesAndNewlines)
                        guard !trimmed.isEmpty, trimmed.lowercased() != "none" else { return nil }
                        return try env.projects.resolveProject(trimmed).id
                    }
                } else {
                    secondaryUpdate = nil
                }
                let parentUpdate: String??
                if args["parent_id"] != nil {
                    let raw = (stringArg(args, "parent_id") ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                    let lowered = raw.lowercased()
                    if raw.isEmpty || lowered == "none" || lowered == "root" {
                        parentUpdate = .some(nil)
                    } else {
                        parentUpdate = .some(raw)
                    }
                } else {
                    parentUpdate = nil
                }
                let milestoneUpdate: String??
                if args["milestone_id"] != nil {
                    let raw = (stringArg(args, "milestone_id") ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                    milestoneUpdate = (raw.isEmpty || raw.lowercased() == "none") ? .some(nil) : .some(raw)
                } else {
                    milestoneUpdate = nil
                }
                let goingInactive = status == .done || status == .archived
                let transferred = try goingInactive
                    ? stringArg(args, "transfer_jobs_to").map { try env.tasks.transferJobs(fromTaskId: taskId, toTaskId: $0) } ?? []
                    : []
                let pausable = goingInactive ? try env.tasks.activeJobIds(forTaskId: taskId) : []
                let updated = try env.tasks.updateTask(
                    taskId,
                    title: stringArg(args, "title"),
                    parentId: parentUpdate,
                    milestoneId: milestoneUpdate,
                    projectId: resolveOptionalProjectId(stringArg(args, "project_id")),
                    secondaryProjectIds: secondaryUpdate,
                    kind: kind,
                    status: status,
                    wakePolicy: wakePolicy,
                    archiveNote: stringArg(args, "archive_note")
                )
                if updated.status == .done || updated.status == .archived {
                    _ = env.secrets.purgeForCompletedTask(taskId: taskId)
                }
                let stillActive = Set((try? env.tasks.activeJobIds(forTaskId: taskId)) ?? [])
                let paused = pausable.filter { !stillActive.contains($0) }
                UnixSocketIPCClient.notify(socketURL: env.paths.socketFile, event: "db_changed", taskId: taskId)
                jsonText = try CanonicalJSON.encodeCompact(TaskStatusChangeOutput(task: updated, autoPausedJobs: paused, transferredJobs: transferred))

            // MARK: Milestones (DAG)
            case "pitask_add_milestone":
                let taskId = try resolveTaskId(stringArg(args, "task_id"))
                if let batchVal = args["milestones"], case .array = batchVal {
                    let encoded = try CanonicalJSON.encodeCompact(batchVal)
                    let specs = try JSONDecoder().decode([MilestoneCreateSpec].self, from: Data(encoded.utf8))
                    let created = try env.tasks.addMilestonesBatch(taskId: taskId, specs: specs)
                    UnixSocketIPCClient.notify(socketURL: env.paths.socketFile, event: "db_changed", taskId: taskId)
                    struct BatchPayload: Codable {
                        let createdCount: Int
                        let milestones: [MilestoneRecord]
                        enum CodingKeys: String, CodingKey {
                            case createdCount = "created_count"
                            case milestones
                        }
                    }
                    jsonText = try CanonicalJSON.encodeCompact(BatchPayload(createdCount: created.count, milestones: created))
                } else {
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
                }

            case "pitask_update_milestone":
                let taskId = try resolveTaskId(stringArg(args, "task_id"))
                let msId = try requireStringArg(args, "milestone_id")
                let status = try optionalEnumArg(args, "status", MilestoneStatus.self)
                let dependsOnUpdate: [String]? = (args["depends_on"] != nil) ? (try stringArrayArg(args, "depends_on") ?? []) : nil
                let updated = try env.tasks.updateMilestone(
                    taskId: taskId,
                    id: msId,
                    title: stringArg(args, "title"),
                    status: status,
                    note: stringArg(args, "note"),
                    dependsOn: dependsOnUpdate
                )
                let cpSummary = (stringArg(args, "checkpoint_summary") ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                var compoundCheckpoint: CheckpointRecord?
                if !cpSummary.isEmpty {
                    let cpLevel = try optionalEnumArg(args, "checkpoint_level", CheckpointLevel.self) ?? .ok
                    let cpPct = try intArg(args, "checkpoint_pct")
                    compoundCheckpoint = try env.tasks.addCheckpoint(
                        taskId: taskId,
                        summary: cpSummary,
                        level: cpLevel,
                        pct: cpPct,
                        actor: actorName
                    )
                }
                UnixSocketIPCClient.notify(socketURL: env.paths.socketFile, event: "db_changed", taskId: taskId)
                if let compoundCheckpoint {
                    var obj = try JSONSerialization.jsonObject(with: JSONEncoder().encode(updated)) as? [String: Any] ?? [:]
                    if let cpObj = try JSONSerialization.jsonObject(with: JSONEncoder().encode(compoundCheckpoint)) as? [String: Any] {
                        obj["checkpoint"] = cpObj
                    }
                    let data = try JSONSerialization.data(withJSONObject: obj, options: [.sortedKeys])
                    jsonText = String(decoding: data, as: UTF8.self)
                } else {
                    jsonText = try CanonicalJSON.encodeCompact(updated)
                }

            case "pitask_delete_milestone":
                let taskId = try resolveTaskId(stringArg(args, "task_id"))
                let msId = try requireStringArg(args, "milestone_id")
                try env.tasks.deleteMilestone(taskId: taskId, id: msId)
                UnixSocketIPCClient.notify(socketURL: env.paths.socketFile, event: "db_changed", taskId: taskId)
                jsonText = try CanonicalJSON.encodeCompact(["deleted": true, "task_id": taskId, "milestone_id": msId].mapValues { JSONValue.string("\($0)") })

            // MARK: Checkpoints
            case "pitask_list_checkpoints":
                let taskId = try resolveTaskId(stringArg(args, "task_id"))
                let limit = max(1, min(try intArg(args, "limit") ?? 50, 200))
                let items = try env.tasks.listCheckpoints(taskId: taskId, limit: limit)
                jsonText = try CanonicalJSON.encodeCompact(items)

            case "pitask_add_checkpoint":
                let taskId = try resolveTaskId(stringArg(args, "task_id"))
                let summary = try requireStringArg(args, "summary")
                let level = try optionalEnumArg(args, "level", CheckpointLevel.self) ?? .ok
                let pct = try intArg(args, "pct")
                let cp = try env.tasks.addCheckpoint(taskId: taskId, summary: summary, level: level, pct: pct, actor: actorName)
                var updatedMilestone: MilestoneRecord?
                if let mid = stringArg(args, "milestone_id")?.trimmingCharacters(in: .whitespacesAndNewlines), !mid.isEmpty {
                    let msStatus = try optionalEnumArg(args, "milestone_status", MilestoneStatus.self)
                    updatedMilestone = try env.tasks.updateMilestone(
                        taskId: taskId,
                        id: mid,
                        status: msStatus,
                        note: stringArg(args, "milestone_note")
                    )
                }
                let syncHint = env.tasks.milestoneSyncHint(taskId: taskId)
                UnixSocketIPCClient.notify(socketURL: env.paths.socketFile, event: "db_changed", taskId: taskId)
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
                    let data = try JSONSerialization.data(withJSONObject: obj, options: [.sortedKeys])
                    jsonText = String(decoding: data, as: UTF8.self)
                } else {
                    jsonText = try CanonicalJSON.encodeCompact(cp)
                }

            // MARK: Inbox
            case "pitask_list_inbox":
                let taskId = optionalScopedTaskId(stringArg(args, "task_id"))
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
                let senderId = stringArg(args, "from_task_id") ?? scope.scopedTaskId ?? "external:mcp"
                let res = try env.tasks.sendInbox(
                    toTaskId: toTaskId,
                    fromTaskId: senderId,
                    kind: kind,
                    summary: summary,
                    replyTo: try intArg(args, "reply_to").map { Int64($0) },
                    checkpoint: try intArg(args, "checkpoint_id").map { Int64($0) },
                    suppressWake: boolArg(args, "no_wake") ?? false,
                    ref: stringArg(args, "ref") ?? "",
                    level: level,
                    actor: actorName,
                    cooldownSeconds: try intArg(args, "cooldown_seconds").map { max(0, $0) }
                )
                _ = UnixSocketIPCClient.sendFrame(socketURL: env.paths.socketFile, frame: IPCNotificationFrame(
                    event: res.deduplicated && !res.escalated ? "inbox_updated" : "inbox_received", taskId: toTaskId, requestId: String(res.message.id)))
                jsonText = try CanonicalJSON.encodeCompact(res)

            case "pitask_ack_inbox":
                if boolArg(args, "ack_all") == true {
                    let taskId = try resolveTaskId(stringArg(args, "task_id"))
                    let res = try env.tasks.ackAllUnreadInbox(taskId: taskId)
                    UnixSocketIPCClient.notify(socketURL: env.paths.socketFile, event: "db_changed", taskId: taskId)
                    jsonText = try CanonicalJSON.encodeCompact(res)
                } else if let ids = try intArrayArg(args, "inbox_ids"), !ids.isEmpty {
                    let res = try env.tasks.ackInboxBatch(ids: ids.map(Int64.init))
                    UnixSocketIPCClient.notify(socketURL: env.paths.socketFile, event: "db_changed", taskId: stringArg(args, "task_id") ?? scope.scopedTaskId)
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
                let unassignedOnly = boolArg(args, "unassigned_only") ?? false
                let taskId = unassignedOnly ? nil : optionalScopedTaskId(stringArg(args, "task_id"))
                let projectId = resolveOptionalProjectId(stringArg(args, "project_id"))
                let status = try optionalEnumArg(args, "status", TodoStatus.self)
                let items = try env.todos.list(
                    taskId: taskId,
                    projectId: projectId,
                    status: status,
                    unassignedTaskOnly: unassignedOnly
                )
                jsonText = try CanonicalJSON.encodeCompact(items)

            case "pitask_add_todo":
                func buildTodoAddSpec(_ obj: [String: JSONValue]) throws -> TodoAddSpec {
                    let title = try requireStringArg(obj, "title")
                    let rawScope = stringArg(obj, "scope")?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                    if let rawScope, !rawScope.isEmpty, !["task", "project", "standalone"].contains(rawScope) {
                        throw PiTaskError.invalidInput("Invalid scope '\(rawScope)'. Expected 'task', 'project', or 'standalone'.")
                    }
                    let rawTaskId = stringArg(obj, "task_id")
                    let trimmedTaskId = rawTaskId?.trimmingCharacters(in: .whitespacesAndNewlines)
                    let isDetachSentinel = trimmedTaskId?.lowercased() == "none" || trimmedTaskId?.lowercased() == "null"

                    let taskId: String?
                    let projectId: String
                    let sourceTaskId: String?
                    if rawScope == "project" || (rawScope == nil && isDetachSentinel) {
                        taskId = nil
                        projectId = resolveOptionalProjectId(stringArg(obj, "project_id")) ?? scopedTaskProjectId() ?? ""
                        sourceTaskId = stringArg(obj, "source_task_id") ?? scope.scopedTaskId
                    } else if rawScope == "standalone" {
                        taskId = nil
                        projectId = resolveOptionalProjectId(stringArg(obj, "project_id")) ?? ""
                        sourceTaskId = stringArg(obj, "source_task_id") ?? scope.scopedTaskId
                    } else {
                        taskId = isDetachSentinel ? nil : optionalScopedTaskId(rawTaskId)
                        let targetTaskProject = taskId.flatMap { (try? env.tasks.getTask($0))?.projectId }.flatMap { $0.isEmpty ? nil : $0 }
                        projectId = resolveOptionalProjectId(stringArg(obj, "project_id")) ?? targetTaskProject ?? scopedTaskProjectId() ?? ""
                        let inferredSource = (taskId != nil && scope.scopedTaskId != nil && taskId != scope.scopedTaskId) ? scope.scopedTaskId : nil
                        sourceTaskId = stringArg(obj, "source_task_id") ?? inferredSource
                    }
                    let dueAt = stringArg(obj, "due_at") ?? ""
                    let note = stringArg(obj, "note") ?? ""
                    return TodoAddSpec(
                        title: title,
                        taskId: taskId,
                        sourceTaskId: sourceTaskId,
                        projectId: projectId,
                        dueAt: dueAt,
                        note: note
                    )
                }

                if case let .array(rawTodos) = args["todos"] {
                    let specs = try rawTodos.map { val -> TodoAddSpec in
                        guard case let .object(obj) = val else {
                            throw PiTaskError.invalidInput("Each element in 'todos' must be an object.")
                        }
                        return try buildTodoAddSpec(obj)
                    }
                    let created = try env.todos.addBatch(specs, actor: actorName)
                    let touchedTasks = Set(created.compactMap(\.taskId))
                    if touchedTasks.isEmpty {
                        UnixSocketIPCClient.notify(socketURL: env.paths.socketFile, event: "db_changed")
                    } else {
                        for tid in touchedTasks {
                            UnixSocketIPCClient.notify(socketURL: env.paths.socketFile, event: "db_changed", taskId: tid)
                        }
                    }
                    jsonText = try CanonicalJSON.encodeCompact(created)
                } else {
                    let spec = try buildTodoAddSpec(args)
                    let created = try env.todos.add(
                        title: spec.title,
                        taskId: spec.taskId,
                        sourceTaskId: spec.sourceTaskId,
                        projectId: spec.projectId,
                        dueAt: spec.dueAt,
                        note: spec.note,
                        actor: actorName
                    )
                    UnixSocketIPCClient.notify(socketURL: env.paths.socketFile, event: "db_changed", taskId: spec.taskId)
                    jsonText = try CanonicalJSON.encodeCompact(created)
                }

            case "pitask_update_todo":
                func buildTodoUpdateSpec(_ obj: [String: JSONValue]) throws -> TodoUpdateSpec {
                    let todoId = try requireStringArg(obj, "todo_id")
                    let status = try optionalEnumArg(obj, "status", TodoStatus.self)
                    let titleUpdate = stringArg(obj, "title")
                    let noteUpdate = stringArg(obj, "note")
                    let dueAtUpdate: String? = {
                        guard let val = obj["due_at"] else { return nil }
                        if case .null = val { return "" }
                        if case let .string(raw) = val {
                            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
                            return (trimmed.lowercased() == "none" || trimmed.lowercased() == "null") ? "" : trimmed
                        }
                        return nil
                    }()
                    let taskIdUpdate: String?? = {
                        guard let val = obj["task_id"] else { return nil }
                        if case .null = val { return .some(nil) }
                        if case let .string(raw) = val {
                            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
                            if trimmed.isEmpty || trimmed.lowercased() == "none" || trimmed.lowercased() == "null" {
                                return .some(nil)
                            }
                            return .some(trimmed)
                        }
                        return nil
                    }()
                    let projectIdUpdate: String? = {
                        guard let val = obj["project_id"] else { return nil }
                        if case .null = val { return "" }
                        if case let .string(raw) = val {
                            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
                            if trimmed.isEmpty || trimmed.lowercased() == "none" || trimmed.lowercased() == "null" {
                                return ""
                            }
                            return resolveOptionalProjectId(trimmed) ?? trimmed
                        }
                        return nil
                    }()
                    return TodoUpdateSpec(
                        id: todoId,
                        title: titleUpdate,
                        note: noteUpdate,
                        dueAt: dueAtUpdate,
                        status: status,
                        taskId: taskIdUpdate,
                        projectId: projectIdUpdate
                    )
                }

                if case let .array(rawTodos) = args["todos"] {
                    let specs = try rawTodos.map { val -> TodoUpdateSpec in
                        guard case let .object(obj) = val else {
                            throw PiTaskError.invalidInput("Each element in 'todos' must be an object.")
                        }
                        return try buildTodoUpdateSpec(obj)
                    }
                    let updated = try env.todos.updateBatch(specs)
                    let touchedTasks = Set(updated.compactMap(\.taskId))
                    if touchedTasks.isEmpty {
                        UnixSocketIPCClient.notify(socketURL: env.paths.socketFile, event: "db_changed")
                    } else {
                        for tid in touchedTasks {
                            UnixSocketIPCClient.notify(socketURL: env.paths.socketFile, event: "db_changed", taskId: tid)
                        }
                    }
                    jsonText = try CanonicalJSON.encodeCompact(updated)
                } else {
                    let spec = try buildTodoUpdateSpec(args)
                    let updated = try env.todos.update(
                        id: spec.id,
                        title: spec.title,
                        note: spec.note,
                        dueAt: spec.dueAt,
                        status: spec.status,
                        taskId: spec.taskId,
                        projectId: spec.projectId
                    )
                    UnixSocketIPCClient.notify(socketURL: env.paths.socketFile, event: "db_changed", taskId: updated.taskId)
                    jsonText = try CanonicalJSON.encodeCompact(updated)
                }

            // MARK: Structured Lists
            case "pitask_create_list":
                let taskId = try resolveTaskId(stringArg(args, "task_id"))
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
                let created = try env.lists.createList(taskId: taskId, key: key, title: title, description: description, fields: fields, actor: actorName)
                UnixSocketIPCClient.notify(socketURL: env.paths.socketFile, event: "db_changed", taskId: taskId)
                jsonText = try CanonicalJSON.encodeCompact(created)

            case "pitask_query_list":
                let taskId = try resolveTaskId(stringArg(args, "task_id"))
                let key = try requireStringArg(args, "key")
                let includeArchived = boolArg(args, "include_archived") ?? false
                let list = try env.lists.requireList(taskId: taskId, key: key)
                let items = try env.lists.listItems(listId: list.id, includeArchived: includeArchived)
                jsonText = try CanonicalJSON.encodeCompact(items)

            case "pitask_upsert_list_item":
                let taskId = try resolveTaskId(stringArg(args, "task_id"))
                let key = try requireStringArg(args, "key")
                let list = try env.lists.requireList(taskId: taskId, key: key)
                if case let .array(rawItems) = args["items"] {
                    let specs: [ListUpsertItemSpec] = try rawItems.map { val in
                        guard case let .object(itemObj) = val else {
                            throw PiTaskError.invalidInput("Each element in 'items' must be an object.")
                        }
                        guard case let .object(rowData) = itemObj["data"] else {
                            throw PiTaskError.invalidInput("Each item in 'items' requires an object 'data'.")
                        }
                        let rid = try intArg(itemObj, "record_id").map(Int64.init)
                        return ListUpsertItemSpec(recordId: rid, data: rowData)
                    }
                    let items = try env.lists.upsertItemsBatch(listId: list.id, items: specs, actor: actorName)
                    UnixSocketIPCClient.notify(socketURL: env.paths.socketFile, event: "db_changed", taskId: taskId)
                    jsonText = try CanonicalJSON.encodeCompact(items)
                } else {
                    guard case let .object(rowData) = args["data"] else {
                        throw PiTaskError.invalidInput("Missing required object 'data' (or array 'items').")
                    }
                    let recordId = try intArg(args, "record_id").map(Int64.init)
                    let item = try env.lists.upsertItem(listId: list.id, recordId: recordId, data: rowData, actor: actorName)
                    UnixSocketIPCClient.notify(socketURL: env.paths.socketFile, event: "db_changed", taskId: taskId)
                    jsonText = try CanonicalJSON.encodeCompact(item)
                }

            case "pitask_list_stats":
                let taskId = try resolveTaskId(stringArg(args, "task_id"))
                let key = try requireStringArg(args, "key")
                let list = try env.lists.requireList(taskId: taskId, key: key)
                let stats = try env.lists.stats(listId: list.id, groupBy: stringArg(args, "group_by"))
                jsonText = try CanonicalJSON.encodeCompact(stats)

            // MARK: Conversation History Search & Read
            case "pitask_history_search":
                let taskId = try resolveTaskId(stringArg(args, "task_id"))
                let query = try requireStringArg(args, "query")
                let roles = try stringArrayArg(args, "roles").map { Set($0) }
                let segment = try intArg(args, "segment")
                let since = stringArg(args, "since")
                let limit = try intArg(args, "limit") ?? 10
                let offset = try intArg(args, "offset") ?? 0
                let expandTop = try intArg(args, "expand_top") ?? 0
                let before = try intArg(args, "before") ?? 1
                let after = try intArg(args, "after") ?? 1
                let maxChars = try intArg(args, "max_chars") ?? 4000
                let segStore = StreamSegmentStore(db: env.db, paths: env.paths)
                let res = try segStore.searchHistory(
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
                jsonText = try CanonicalJSON.encodeCompact(res)

            case "pitask_history_read":
                let taskId = try resolveTaskId(stringArg(args, "task_id"))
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
                let taskId = optionalScopedTaskId(stringArg(args, "task_id"))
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
                let taskId = optionalScopedTaskId(stringArg(args, "task_id"))
                let projectId = resolveOptionalProjectId(stringArg(args, "project_id")) ?? scopedTaskProjectId() ?? ""
                let scheduleKind = try optionalEnumArg(args, "schedule_kind", JobScheduleKind.self) ?? .interval
                let intervalSeconds = try intArg(args, "delay_seconds") ?? intArg(args, "interval_seconds") ?? 300
                let workingDir = stringArg(args, "working_directory") ?? ""
                let inboxTrigger = try optionalEnumArg(args, "inbox_trigger", JobInboxTrigger.self)
                let wakeOverride = try optionalEnumArg(args, "wake_override", WakeOverride.self)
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
                    actor: actorName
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
                case "reassign":
                    let target = try requireStringArg(args, "target_task_id")
                    let job = try scheduler.reassignJob(jobId, toTaskId: target)
                    UnixSocketIPCClient.notify(socketURL: env.paths.socketFile, event: "db_changed", taskId: target)
                    jsonText = try CanonicalJSON.encodeCompact(job)
                default:
                    throw PiTaskError.invalidInput("Invalid action '\(action)'. Expected one of: pause, resume, cancel, done, run_now, reassign.")
                }

            // MARK: Ephemeral Secrets (AI-Safe Zero-Leak Summaries, Wait-For-Fill, & Redacted Exec)
            case "pitask_secret_list":
                let now = Date()
                let taskId = optionalScopedTaskId(stringArg(args, "task_id"))
                let projectId = resolveOptionalProjectId(stringArg(args, "project_id")) ?? scopedTaskProjectId()
                let slots: [EphemeralConfigSlot]
                if let taskId, !taskId.isEmpty {
                    slots = try env.secrets.listVisibleForTask(taskId: taskId, projectId: projectId, now: now)
                } else {
                    let scopeVal = try optionalEnumArg(args, "scope", EphemeralConfigScope.self)
                    slots = try env.secrets.list(scope: scopeVal, taskId: taskId, projectId: projectId, now: now)
                }
                jsonText = try CanonicalJSON.encodeCompact(slots.map { $0.aiSafeSummary(asOf: now) })

            case "pitask_secret_request":
                let now = Date()
                let kind = try optionalEnumArg(args, "kind", EphemeralConfigKind.self) ?? .env
                let slotScope = try optionalEnumArg(args, "scope", EphemeralConfigScope.self) ?? .task
                let taskId = optionalScopedTaskId(stringArg(args, "task_id"))
                let projectId = resolveOptionalProjectId(stringArg(args, "project_id")) ?? scopedTaskProjectId()
                let ttlSeconds = try intArg(args, "ttl_seconds") ?? EphemeralConfigStore.defaultTTLSeconds
                let purgeOnDone = boolArg(args, "purge_on_task_done") ?? true
                let waitForFill = boolArg(args, "wait_for_fill") ?? (scope.isTaskScoped || scope.isTemporaryScoped)
                let timeoutSeconds = max(1, min(try intArg(args, "timeout_seconds") ?? 600, 600))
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
                    scope: slotScope,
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

                if waitForFill && slot.status == .pending {
                    let deadline = Date().addingTimeInterval(TimeInterval(timeoutSeconds))
                    let pollInterval = TimeInterval(secretPollIntervalMs) / 1000.0
                    var finalSummaryJSON: String?
                    while Date() < deadline {
                        Thread.sleep(forTimeInterval: pollInterval)
                        let checkNow = Date()
                        guard let latest = try env.secrets.get(id: slot.id, now: checkNow) else {
                            let cancelledPayload: [String: JSONValue] = [
                                "id": .string(slot.id),
                                "title": .string(slot.title),
                                "status": .string("cancelled"),
                                "cancelled": .bool(true),
                                "message": .string("Secret slot was cancelled or deleted by user."),
                            ]
                            finalSummaryJSON = try CanonicalJSON.encodeCompact(JSONValue.object(cancelledPayload))
                            break
                        }
                        if latest.status == .ready {
                            finalSummaryJSON = try CanonicalJSON.encodeCompact(latest.aiSafeSummary(asOf: checkNow))
                            break
                        }
                    }
                    if let resolved = finalSummaryJSON {
                        jsonText = resolved
                    } else {
                        let latest = try env.secrets.get(id: slot.id, now: Date()) ?? slot
                        jsonText = try CanonicalJSON.encodeCompact(latest.aiSafeSummary(asOf: Date()))
                    }
                } else {
                    jsonText = try CanonicalJSON.encodeCompact(slot.aiSafeSummary(asOf: now))
                }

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
                let taskId = optionalScopedTaskId(stringArg(args, "task_id"))
                let status = try optionalEnumArg(args, "status", SubscriptionStatus.self)
                let limit = max(1, min(try intArg(args, "limit") ?? 100, 200))
                let subs = try env.subscriptions.list(taskId: taskId, status: status, limit: limit)
                jsonText = try CanonicalJSON.encodeCompact(subs)

            case "pitask_manage_subscription":
                let action = try requireStringArg(args, "action").lowercased()
                switch action {
                case "create":
                    let taskId = try resolveTaskId(stringArg(args, "task_id"))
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

            // MARK: Managed Live Log Streams
            case "pitask_log":
                let action = try requireStringArg(args, "action").lowercased()
                switch action {
                case "create", "open":
                    let taskId = try resolveTaskId(stringArg(args, "task_id"))
                    let title = try requireStringArg(args, "title")
                    let pidVal: Int32? = try intArg(args, "pid").map { raw in
                        guard raw > 0, let p = Int32(exactly: raw) else {
                            throw PiTaskError.invalidInput("Invalid 'pid' \(raw). Must be a positive integer.")
                        }
                        return p
                    }
                    let record = try env.logs.create(
                        taskId: taskId,
                        title: title,
                        command: stringArg(args, "command") ?? "",
                        pid: pidVal,
                        customId: stringArg(args, "log_id"),
                        note: stringArg(args, "note") ?? ""
                    )
                    UnixSocketIPCClient.notify(socketURL: env.paths.socketFile, event: "db_changed", taskId: taskId)
                    jsonText = try CanonicalJSON.encodeCompact(record)
                case "list":
                    let allTasks = boolArg(args, "all_tasks") ?? false
                    let taskId = allTasks ? nil : optionalScopedTaskId(stringArg(args, "task_id"))
                    let status = try optionalEnumArg(args, "status", LogStreamStatus.self)
                    let includeArchived = boolArg(args, "include_archived") ?? false
                    let records = try env.logs.list(taskId: taskId, status: status, includeArchived: includeArchived)
                    jsonText = try CanonicalJSON.encodeCompact(records)
                case "tail":
                    let logId = try requireStringArg(args, "log_id")
                    let lines = max(1, min(try intArg(args, "lines") ?? 100, 2000))
                    let result = try env.logs.tail(id: logId, lines: lines)
                    jsonText = try CanonicalJSON.encodeCompact(result)
                case "update":
                    let logId = try requireStringArg(args, "log_id")
                    let status = try optionalEnumArg(args, "status", LogStreamStatus.self)
                    let pidVal: Int32? = try intArg(args, "pid").map { raw in
                        guard raw > 0, let p = Int32(exactly: raw) else {
                            throw PiTaskError.invalidInput("Invalid 'pid' \(raw). Must be a positive integer.")
                        }
                        return p
                    }
                    let updated = try env.logs.update(
                        id: logId,
                        title: stringArg(args, "title"),
                        status: status,
                        pid: pidVal,
                        note: stringArg(args, "note")
                    )
                    UnixSocketIPCClient.notify(socketURL: env.paths.socketFile, event: "db_changed", taskId: updated.taskId)
                    jsonText = try CanonicalJSON.encodeCompact(updated)
                case "delete":
                    let logId = try requireStringArg(args, "log_id")
                    let existing = try env.logs.require(id: logId)
                    try env.logs.delete(id: logId, removeFile: true)
                    UnixSocketIPCClient.notify(socketURL: env.paths.socketFile, event: "db_changed", taskId: existing.taskId)
                    jsonText = try CanonicalJSON.encodeCompact(["deleted": logId])
                default:
                    throw PiTaskError.invalidInput("Invalid action '\(action)'. Expected one of: create, list, tail, update, delete.")
                }

            default:
                return encodeError(id: id, code: -32601, message: "Unknown MCP tool '\(name)'")
            }

            emitScopedToolSideband(rawToolName: name, isError: false, compactResultJSON: jsonText)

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
            let errText = "Error: [\(code)] \(error.localizedDescription)"
            emitScopedToolSideband(rawToolName: name, isError: true, compactResultJSON: errText)
            return encodeResult(id: id, result: .object([
                "content": .array([
                    .object([
                        "type": .string("text"),
                        "text": .string(errText),
                    ]),
                ]),
                "isError": .bool(true),
            ]))
        }
    }

    /// Sideband capsule relay (Closed Loop A):
    /// Persists rich `pitask_*` tool JSON into the active ACP segment JSONL and broadcasts
    /// `mcp_tool_completed` over `pitask.sock` so `ACPStreamSession` and `PiTaskAppState`
    /// render identical `PiTaskToolCapsuleView` cards and left rail anchors without duplicates.
    private func emitScopedToolSideband(rawToolName: String, isError: Bool, compactResultJSON: String) {
        guard let ownerId = scope.effectiveOwnerId else { return }
        let canonicalName = ACPStreamSession.canonicalCapsuleToolName(for: rawToolName)
        let sidebandId = "mcp-\(UUID().uuidString.prefix(8))"
        let boundedSummary = Self.boundedUTF8String(compactResultJSON, maxBytes: 24_000)

        let segStore = StreamSegmentStore(db: env.db, paths: env.paths)
        if let activeSeg = try? segStore.activeSegment(taskId: ownerId), activeSeg.runtimeKind.usesExternalMCPServer {
            let eventType = activeSeg.runtimeKind == .codexAppServer ? "pitask_codex_event" : "pitask_acp_event"
            try? segStore.appendACPEvent(
                to: activeSeg,
                kind: "mcp_tool_result",
                id: sidebandId,
                payload: [
                    "tool_name": .string(canonicalName),
                    "raw_tool_name": .string(rawToolName),
                    "summary": .string(boundedSummary),
                    "is_pitask_tool": .bool(true),
                    "is_error": .bool(isError),
                ],
                eventType: eventType
            )
        }

        let frame = IPCNotificationFrame(
            event: "mcp_tool_completed",
            taskId: ownerId,
            requestId: sidebandId,
            value: rawToolName,
            toolName: canonicalName,
            isError: isError,
            resultJson: boundedSummary
        )
        _ = UnixSocketIPCClient.sendFrame(socketURL: env.paths.socketFile, frame: frame)
    }

    private static func boundedUTF8String(_ text: String, maxBytes: Int) -> String {
        guard text.utf8.count > maxBytes else { return text }
        var end = text.startIndex
        var bytes = 0
        for ch in text {
            let len = ch.utf8.count
            if bytes + len > maxBytes { break }
            bytes += len
            end = text.index(after: end)
        }
        return String(text[..<end])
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
