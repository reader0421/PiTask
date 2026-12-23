import Foundation
import Testing
@testable import PiTaskCore

@Suite("PiTask Stage M4 Scheduler & Interop Tests")
struct PiTaskM4InteropTests {
    private func makeTempEnv() throws -> (PiTaskEnvironment, URL) {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("pitask-m4-tests-\(UUID().uuidString.prefix(8).lowercased())", isDirectory: true)
        let dataDir = root.appendingPathComponent("data", isDirectory: true)
        let appSupportDir = root.appendingPathComponent("app-support", isDirectory: true)
        let paths = PiTaskPaths(dataDir: dataDir, appSupportDir: appSupportDir)
        let env = try PiTaskEnvironment(paths: paths, initializeStorage: true)
        _ = try env.initializeWorkspace()
        return (env, root)
    }

    @Test("Unbound descendants follow the nearest project, including after edits and filtered reads")
    func inheritedTaskProject() throws {
        let (env, root) = try makeTempEnv()
        defer { try? FileManager.default.removeItem(at: root) }
        let store = env.tasks
        let parent = try store.createTask(title: "Parent")
        let child = try store.createTask(title: "Child", parentId: parent.id)
        try store.updateTask(parent.id, projectId: "A")
        #expect(try store.updateTask(child.id, title: "Renamed").projectId == "A")
        let leaf = try store.createTask(title: "Leaf", parentId: child.id)
        #expect(leaf.projectId == "A")
        try store.updateTask(parent.id, projectId: "B")
        #expect(try store.listTasks(projectId: "B", parentId: child.id).map(\.id) == [leaf.id])
        #expect(try store.listTasks(projectId: "").isEmpty)
        try store.updateTask(child.id, projectId: "C")
        #expect(try store.requireTask(leaf.id).projectId == "C")
        try store.updateTask(child.id, projectId: "")
        #expect(try store.requireTask(leaf.id).projectId == "B")
        let scheduler = SchedulerEngine(env: env)
        let job = try scheduler.createJob(title: "Test", shellCommand: "true", taskId: leaf.id, intervalSeconds: 60)
        #expect(scheduler.location(for: job).ancestorTitle == parent.title)
    }

    @Test("Scheduler detail resolves literal scripts against the execution directory without running commands")
    func schedulerLocation() throws {
        let (env, root) = try makeTempEnv()
        defer { try? FileManager.default.removeItem(at: root) }
        let task = try env.tasks.createTask(id: "T-LOC", title: "Location")
        let scheduler = SchedulerEngine(env: env)
        var job = try scheduler.createJob(title: "Inspect", shellCommand: "python3 artifacts/watch.py", taskId: task.id, intervalSeconds: 60)
        let info = scheduler.location(for: job)
        #expect(info.taskTitle == task.title)
        #expect(info.script?.path == env.paths.resolveRelativeDataPath(task.path).appendingPathComponent("artifacts/watch.py").path)
        job.workingDirectory = root.path
        job.shellCommand = "/usr/bin/python3 -B 'a b.py' arg"
        #expect(scheduler.location(for: job).script?.path == root.appendingPathComponent("a b.py").path)
        #expect(SchedulerEngine.literalScript("bash /tmp/hello.sh", in: root)?.path == "/tmp/hello.sh")
        for command in ["cd elsewhere && python3 x.py", "python3 -c 'x.py'", "bash $HOME/test.sh", "echo script.py"] {
            #expect(SchedulerEngine.literalScript(command, in: root) == nil)
        }
    }

    @Test("Large simultaneous stdin, stdout and stderr do not deadlock, and timeout stops a child")
    func boundedProcessIO() async throws {
        let input = Data(repeating: 65, count: 262144)
        let result = try await TimedProcess(
            executable: "/bin/sh", arguments: ["-c", "/usr/bin/head -c 262144 /dev/zero >&2; /bin/cat"],
            input: input, timeout: 5
        ).run()
        #expect(result.exitCode == 0)
        #expect(result.stderr.count == input.count)
        #expect(result.stdout == input)
        let timeout = try await TimedProcess(executable: "/bin/sleep", arguments: ["3"], timeout: 0.1).run()
        #expect(timeout.exitCode == 124)
    }

    @Test("Bounded previews retain full log bytes and distinguish whitespace from empty output")
    func processTranscript() async throws {
        let (_, root) = try makeTempEnv()
        defer { try? FileManager.default.removeItem(at: root) }
        let url = root.appendingPathComponent("capture.log")
        try Data().write(to: url)
        let command = "printf '          ready'; /usr/bin/head -c 262144 /dev/zero >&2"
        let log = try await TimedProcess(executable: "/bin/sh", arguments: ["-c", command], timeout: 5)
            .runLogged(previewLimit: 10)
        #expect(log.exitCode == 0)
        #expect(log.stdout.summaryText == "ready")
        #expect(log.stdout.preview.count == 10 && log.stderr.preview.count == 10)
        let file = try FileHandle(forWritingTo: url)
        try log.write(to: file, header: "out=", separator: " err=")
        try file.close()
        let expected = Data("out=          ready err=".utf8) + Data(repeating: 0, count: 262144) + Data([10])
        #expect(try Data(contentsOf: url) == expected)
    }

    @Test("Shutting down the scheduler cancels running commands and prevents new launches")
    func schedulerShutdown() async throws {
        let (env, root) = try makeTempEnv()
        defer { try? FileManager.default.removeItem(at: root) }
        let scheduler = SchedulerEngine(env: env)
        let job = try scheduler.createJob(
            title: "Wait", shellCommand: recordShellPID + "\ntouch ready; exec /bin/sleep 6",
            workingDirectory: root.path
        )
        let running = Task { try await scheduler.runNow(jobId: job.id) }
        let marker = root.appendingPathComponent("ready")
        for _ in 0..<150 {
            if FileManager.default.fileExists(atPath: marker.path) { break }
            try? await Task.sleep(for: .milliseconds(20))
        }
        #expect(FileManager.default.fileExists(atPath: marker.path))
        await scheduler.shutdown()
        await #expect(throws: CancellationError.self) { try await running.value }
        await #expect(throws: CancellationError.self) { try await scheduler.runNow(jobId: job.id) }
        #expect(try scheduler.requireJob(job.id).runCount == 0)
    }

    @Test("Two independent schedulers cannot overlap a job or undo a user pause")
    func schedulerExclusionAndPause() async throws {
        let (env, root) = try makeTempEnv()
        defer { try? FileManager.default.removeItem(at: root) }
        let scheduler = SchedulerEngine(env: env)
        let other = SchedulerEngine(env: try PiTaskEnvironment(paths: env.paths))
        let job = try scheduler.createJob(
            title: "Wait for release",
            shellCommand: #"""
            \#(recordShellPID)
            touch started
            for i in {1..100}; do
                [ -f proceed ] && break
                /bin/sleep 0.05 || exit 1
            done
            test -f proceed
            """#,
            workingDirectory: root.path
        )
        async let running = scheduler.runNow(jobId: job.id, timeoutSeconds: 8)
        let marker = root.appendingPathComponent("started")
        for _ in 0..<250 {
            if FileManager.default.fileExists(atPath: marker.path) { break }
            try await Task.sleep(for: .milliseconds(20))
        }
        try #require(FileManager.default.fileExists(atPath: marker.path))
        await #expect(throws: PiTaskError.self) {
            try await other.runNow(jobId: job.id, timeoutSeconds: 0.1)
        }
        _ = try other.updateJobStatus(job.id, status: .paused)
        try Data().write(to: root.appendingPathComponent("proceed"))
        let run = try await running
        #expect(run.exitCode == 0)
        let latest = try scheduler.requireJob(job.id)
        #expect(latest.status == .paused)
        #expect(latest.runCount == 1)
        #expect(try other.listRuns(jobId: job.id).count == 1)
    }

    @Test("SchedulerEngine runs 0-Token shell job, logs output, and delivers failure alert to Task Inbox")
    func schedulerRunAndInboxDelivery() async throws {
        let (env, root) = try makeTempEnv()
        defer { try? FileManager.default.removeItem(at: root) }

        let task = try env.tasks.createTask(id: "T-MON", title: "Health Monitor")
        let scheduler = SchedulerEngine(env: env)

        let job = try scheduler.createJob(
            id: "JOB-HEALTH",
            title: "Health Check",
            shellCommand: "echo 'service unhealthy' >&2; exit 2",
            taskId: task.id,
            intervalSeconds: 60,
            inboxTrigger: .onFailure
        )

        let run = try await scheduler.runNow(jobId: job.id)
        #expect(run.status == "error")
        #expect(run.exitCode == 2)
        #expect(run.inboxId != nil)
        #expect(FileManager.default.fileExists(atPath: run.logPath))

        let inbox = try env.tasks.listInbox(taskId: task.id, state: .unread)
        #expect(inbox.count == 1)
        #expect(inbox.first?.fromTaskId == "scheduler:JOB-HEALTH")
        #expect(inbox.first?.level == .error)
        #expect(inbox.first?.summary.contains("service unhealthy") == true)
    }

    @Test("Remote notifications require opt-in even when locked or idle; automation stays independent")
    func remoteNotificationGate() async throws {
        let (env, root) = try makeTempEnv()
        defer { try? FileManager.default.removeItem(at: root) }
        let rules = HooksConfigFile(hooks: [
            HookRule(id: "push", events: ["*"], command: "/usr/bin/true", remoteNotification: true),
            HookRule(id: "disabled", events: ["*"], command: "/usr/bin/true", enabled: false, remoteNotification: true),
            HookRule(id: "automation", events: ["*"], command: "/usr/bin/true")
        ])
        try FileManager.default.createDirectory(at: env.paths.hooksDir, withIntermediateDirectories: true)
        try CanonicalJSON.atomicWrite(rules, to: env.paths.hooksFile)
        let dispatcher = HookDispatcher(paths: env.paths)
        #expect(!dispatcher.remoteNotificationsEnabled)
        for enabled in [false, true, false] {
            dispatcher.remoteNotificationsEnabled = enabled
            #expect(dispatcher.loadRules().map(\.id) == (enabled ? ["push", "automation"] : ["automation"]))
            let count = await dispatcher.dispatchAndWait(event: "pi.agent_ended", payload: ["unattended": .bool(true)])
            #expect(count == (enabled ? 2 : 1))
        }
    }

    @Test("HookDispatcher delivers JSON events over stdin to configured external scripts")
    func hookDispatcherStdinDelivery() async throws {
        let (env, root) = try makeTempEnv()
        defer { try? FileManager.default.removeItem(at: root) }

        let captureFile = root.appendingPathComponent("hook_captured.jsonl")
        let hookConfig = HooksConfigFile(hooks: [
            HookRule(
                id: "capture-test",
                events: ["milestone.completed", "pi.turn_ended"],
                command: "/bin/sh",
                args: ["-c", "cat >> \"\(captureFile.path)\""],
                timeoutSeconds: 5,
                enabled: true
            ),
        ])
        try CanonicalJSON.atomicWrite(hookConfig, to: env.paths.hooksFile)

        let dispatcher = HookDispatcher(paths: env.paths)
        let count1 = await dispatcher.dispatchAndWait(
            event: "milestone.completed",
            projectId: "proj-1",
            taskId: "T-1",
            payload: ["milestone_id": .string("M-1")]
        )
        let count2 = await dispatcher.dispatchAndWait(
            event: "pi.turn_ended",
            projectId: "proj-1",
            taskId: "T-1"
        )
        #expect(count1 == 1)
        #expect(count2 == 1)

        let captured = try String(contentsOf: captureFile, encoding: .utf8)
        let lines = captured.components(separatedBy: .newlines).filter { !$0.isEmpty }
        #expect(lines.count == 2)
        #expect(lines[0].contains("\"milestone.completed\""))
        #expect(lines[1].contains("\"pi.turn_ended\""))
    }

    @Test("MCPServer handles initialize, tools/list, and tools/call over JSON-RPC 2.0")
    func mcpServerProtocolAndTools() throws {
        let (env, root) = try makeTempEnv()
        defer { try? FileManager.default.removeItem(at: root) }

        _ = try env.projects.create(slug: "core", name: "Core")
        let server = MCPServer(env: env)

        // 1. initialize
        let initReq = Data(#"{"jsonrpc":"2.0","id":1,"method":"initialize","params":{}}"#.utf8)
        let initResp = try #require(server.handleRequestData(initReq))
        let initObj = try JSONDecoder().decode([String: JSONValue].self, from: initResp)
        #expect(initObj["error"] == nil)

        // 2. tools/list
        let listReq = Data(#"{"jsonrpc":"2.0","id":2,"method":"tools/list"}"#.utf8)
        let listResp = try #require(server.handleRequestData(listReq))
        let listText = String(data: listResp, encoding: .utf8) ?? ""
        #expect(listText.contains("pitask_task_brief"))
        #expect(listText.contains("pitask_send_inbox"))
        #expect(listText.contains("pitask_upsert_list_item"))

        // 3. tools/call -> pitask_create_task
        let createReq = Data(#"{"jsonrpc":"2.0","id":3,"method":"tools/call","params":{"name":"pitask_create_task","arguments":{"title":"MCP Created Task"}}}"#.utf8)
        let createResp = try #require(server.handleRequestData(createReq))
        let createText = String(data: createResp, encoding: .utf8) ?? ""
        #expect(createText.contains("MCP Created Task"))
        #expect(createText.contains("\"isError\":false"))

        let createdTasks = try env.tasks.listTasks()
        #expect(createdTasks.count == 1)

        // 4. tools/call -> pitask_task_brief
        let taskId = createdTasks[0].id
        let briefReq = Data("{\"jsonrpc\":\"2.0\",\"id\":4,\"method\":\"tools/call\",\"params\":{\"name\":\"pitask_task_brief\",\"arguments\":{\"task_id\":\"\(taskId)\"}}}".utf8)
        let briefResp = try #require(server.handleRequestData(briefReq))
        let briefText = String(data: briefResp, encoding: .utf8) ?? ""
        #expect(briefText.contains(taskId))
    }

    private func callMCP(
        _ server: MCPServer,
        name: String,
        arguments: [String: JSONValue] = [:],
        id: Int = 100
    ) throws -> (text: String, isError: Bool) {
        let req: [String: JSONValue] = [
            "jsonrpc": .string("2.0"),
            "id": .number(Double(id)),
            "method": .string("tools/call"),
            "params": .object([
                "name": .string(name),
                "arguments": .object(arguments),
            ]),
        ]
        let reqData = try JSONEncoder().encode(req)
        let respData = try #require(server.handleRequestData(reqData))
        let respObj = try JSONDecoder().decode([String: JSONValue].self, from: respData)
        guard case let .object(resultObj) = respObj["result"] else {
            throw PiTaskError.invalidInput("Missing result object in MCP response")
        }
        let isError: Bool
        if case let .bool(flag) = resultObj["isError"] {
            isError = flag
        } else {
            isError = false
        }
        var text = ""
        if case let .array(contentArr) = resultObj["content"],
           case let .object(first)? = contentArr.first,
           case let .string(t) = first["text"]
        {
            text = t
        }
        return (text, isError)
    }

    @Test("MCPServer exposes all 36 tools and strictly validates enum arguments")
    func mcpToolCatalogAndEnumValidation() throws {
        let (env, root) = try makeTempEnv()
        defer { try? FileManager.default.removeItem(at: root) }

        let task = try env.tasks.createTask(id: "T-ENUM", title: "Enum Test")
        let server = MCPServer(env: env)

        // 1. tools/list returns all 36 tools
        let listReq = Data(#"{"jsonrpc":"2.0","id":1,"method":"tools/list"}"#.utf8)
        let listResp = try #require(server.handleRequestData(listReq))
        let listObj = try JSONDecoder().decode([String: JSONValue].self, from: listResp)
        guard case let .object(resultObj) = listObj["result"],
              case let .array(toolsArr) = resultObj["tools"]
        else {
            Issue.record("Expected tools array in tools/list response")
            return
        }
        #expect(toolsArr.count == 36)
        let toolNames = Set(toolsArr.compactMap { item -> String? in
            guard case let .object(obj) = item, case let .string(name) = obj["name"] else { return nil }
            return name
        })
        for expected in [
            "pitask_task_search", "pitask_update_task",
            "pitask_add_milestone", "pitask_list_checkpoints",
            "pitask_list_inbox", "pitask_list_todos", "pitask_add_todo", "pitask_update_todo",
            "pitask_create_list", "pitask_list_stats",
            "pitask_history_search", "pitask_history_read",
            "pitask_list_jobs", "pitask_create_job", "pitask_manage_job",
            "pitask_secret_list", "pitask_secret_request", "pitask_secret_exec",
            "pitask_list_subscriptions", "pitask_manage_subscription",
            "pitask_log",
        ] {
            #expect(toolNames.contains(expected), "Missing tool: \(expected)")
        }

        // 2. Invalid enum values are rejected with isError: true and allowed values
        let badCheckpoint = try callMCP(server, name: "pitask_add_checkpoint", arguments: [
            "task_id": .string(task.id),
            "summary": .string("Invalid level"),
            "level": .string("info"),
        ])
        #expect(badCheckpoint.isError)
        #expect(badCheckpoint.text.contains("ok, warn, error"))

        let badInbox = try callMCP(server, name: "pitask_send_inbox", arguments: [
            "to_task_id": .string(task.id),
            "from_task_id": .string(task.id),
            "summary": .string("Invalid kind"),
            "kind": .string("note"),
        ])
        #expect(badInbox.isError)
        #expect(badInbox.text.contains("report"))
    }

    @Test("MCP rejects invalid input without partially applying a batch or truncating a number")
    func mcpRejectsInvalidParameters() throws {
        let (env, root) = try makeTempEnv()
        defer { try? FileManager.default.removeItem(at: root) }
        let task = try env.tasks.createTask(id: "T-ARGS", title: "Validation")
        let server = MCPServer(env: env)
        for pct in [1e100, 1.5, 9_007_199_254_740_992] {
            let result = try callMCP(server, name: "pitask_add_checkpoint", arguments: [
                "task_id": .string(task.id), "summary": .string("Invalid"), "pct": .number(pct)
            ])
            #expect(result.isError)
        }
        #expect(try env.tasks.listCheckpoints(taskId: task.id).isEmpty)
        let message = try env.tasks.sendInbox(toTaskId: task.id, summary: "Preserve me")
        let result = try callMCP(server, name: "pitask_ack_inbox", arguments: [
            "inbox_ids": .array([.number(Double(message.message.id)), .string("bad")])
        ])
        #expect(result.isError)
        #expect(try env.tasks.listInbox(taskId: task.id, state: .unread).count == 1)
        #expect(throws: PiTaskError.self) {
            try StreamSegmentStore(db: env.db, paths: env.paths).readHistoryAround(taskId: task.id, segment: 1, entryId: "a", maxCharsPerEntry: -1)
        }
    }

    @Test("MCPServer supports full task, milestone, checkpoint, inbox, todo, and list lifecycle")
    func mcpCoreWorkflowTools() throws {
        let (env, root) = try makeTempEnv()
        defer { try? FileManager.default.removeItem(at: root) }

        let proj = try env.projects.create(slug: "demo", name: "Demo")
        let server = MCPServer(env: env)

        // Create & search & update task
        let created = try callMCP(server, name: "pitask_create_task", arguments: [
            "title": .string("Alpha Feature"),
            "project_id": .string(proj.id),
            "goal": .string("Ship MCP parity"),
            "wake_policy": .string("always"),
        ])
        #expect(!created.isError)
        let tasks = try env.tasks.listTasks()
        let taskId = try #require(tasks.first?.id)

        let searched = try callMCP(server, name: "pitask_task_search", arguments: [
            "query": .string("alpha"),
            "project_id": .string(proj.id),
        ])
        #expect(!searched.isError)
        #expect(searched.text.contains(taskId))

        let updated = try callMCP(server, name: "pitask_update_task", arguments: [
            "task_id": .string(taskId),
            "title": .string("Alpha Feature v2"),
            "status": .string("todo"),
        ])
        #expect(!updated.isError)
        #expect(try env.tasks.requireTask(taskId).status == .todo)

        // Milestones (add with depends_on + update)
        let m1 = try callMCP(server, name: "pitask_add_milestone", arguments: [
            "task_id": .string(taskId),
            "title": .string("Design"),
        ])
        #expect(!m1.isError)
        let m2 = try callMCP(server, name: "pitask_add_milestone", arguments: [
            "task_id": .string(taskId),
            "title": .string("Implement"),
            "depends_on": .array([.string("M-1")]),
        ])
        #expect(!m2.isError)
        let m1Done = try callMCP(server, name: "pitask_update_milestone", arguments: [
            "task_id": .string(taskId),
            "milestone_id": .string("M-1"),
            "status": .string("done"),
        ])
        #expect(!m1Done.isError)

        // Checkpoints (add + list)
        let cp = try callMCP(server, name: "pitask_add_checkpoint", arguments: [
            "task_id": .string(taskId),
            "summary": .string("Design finalized"),
            "level": .string("ok"),
            "pct": .number(50),
        ])
        #expect(!cp.isError)
        let cpList = try callMCP(server, name: "pitask_list_checkpoints", arguments: [
            "task_id": .string(taskId),
            "limit": .number(10),
        ])
        #expect(!cpList.isError)
        #expect(cpList.text.contains("Design finalized"))

        // Inbox (send x2, list, ack_all)
        let msg1 = try callMCP(server, name: "pitask_send_inbox", arguments: [
            "to_task_id": .string(taskId),
            "from_task_id": .string(taskId),
            "summary": .string("Msg 1"),
            "kind": .string("report"),
            "level": .string("ok"),
        ])
        #expect(!msg1.isError)
        let msg2 = try callMCP(server, name: "pitask_send_inbox", arguments: [
            "to_task_id": .string(taskId),
            "from_task_id": .string(taskId),
            "summary": .string("Msg 2"),
            "kind": .string("alert"),
            "level": .string("warn"),
        ])
        #expect(!msg2.isError)
        let inboxUnread = try callMCP(server, name: "pitask_list_inbox", arguments: [
            "task_id": .string(taskId),
            "state": .string("unread"),
        ])
        #expect(!inboxUnread.isError)
        #expect(inboxUnread.text.contains("Msg 1") && inboxUnread.text.contains("Msg 2"))

        let ackAll = try callMCP(server, name: "pitask_ack_inbox", arguments: [
            "task_id": .string(taskId),
            "ack_all": .bool(true),
        ])
        #expect(!ackAll.isError)
        #expect(ackAll.text.contains("\"acked_count\":2"))
        #expect(try env.tasks.listInbox(taskId: taskId, state: .unread).isEmpty)

        // Todos (add, list, update)
        let todoAdded = try callMCP(server, name: "pitask_add_todo", arguments: [
            "task_id": .string(taskId),
            "title": .string("Write MCP tests"),
            "note": .string("High priority"),
        ])
        #expect(!todoAdded.isError)
        let todos = try env.todos.list(taskId: taskId)
        let todoId = try #require(todos.first?.id)
        let todoList = try callMCP(server, name: "pitask_list_todos", arguments: [
            "task_id": .string(taskId),
            "status": .string("open"),
        ])
        #expect(!todoList.isError)
        #expect(todoList.text.contains("Write MCP tests"))
        let todoUpdated = try callMCP(server, name: "pitask_update_todo", arguments: [
            "todo_id": .string(todoId),
            "status": .string("done"),
        ])
        #expect(!todoUpdated.isError)
        #expect(try env.todos.list(taskId: taskId, status: .done).count == 1)

        // Structured Lists (create, upsert, query, stats)
        let listCreated = try callMCP(server, name: "pitask_create_list", arguments: [
            "task_id": .string(taskId),
            "key": .string("endpoints"),
            "title": .string("API Endpoints"),
            "fields": .object([
                "status": .object(["type": .string("select"), "options": .array([.string("open"), .string("done")])]),
            ]),
        ])
        #expect(!listCreated.isError)
        let itemUpserted = try callMCP(server, name: "pitask_upsert_list_item", arguments: [
            "task_id": .string(taskId),
            "key": .string("endpoints"),
            "item_key": .string("/v1/health"),
            "title": .string("Health Endpoint"),
            "data": .object(["status": .string("done")]),
        ])
        #expect(!itemUpserted.isError)
        let listStats = try callMCP(server, name: "pitask_list_stats", arguments: [
            "task_id": .string(taskId),
            "key": .string("endpoints"),
            "group_by": .string("status"),
        ])
        #expect(!listStats.isError)
        #expect(listStats.text.contains("done"))
    }

    @Test("MCPServer supports history, scheduler, ephemeral secrets (redacted), and subscriptions")
    func mcpHistorySchedulerSecretsAndSubscriptions() throws {
        let (env, root) = try makeTempEnv()
        defer { try? FileManager.default.removeItem(at: root) }

        let task = try env.tasks.createTask(id: "T-OPS", title: "Ops Task")
        let server = MCPServer(env: env)

        // 1. History search & read
        let segmentStore = StreamSegmentStore(db: env.db, paths: env.paths)
        let seg = try segmentStore.ensureActiveSegment(taskId: task.id)
        let segURL = segmentStore.absoluteURL(for: seg)
        let sampleJSONL = """
        {"type":"message","id":"m1","timestamp":"2026-12-16T01:00:00Z","message":{"role":"user","content":[{"type":"text","text":"Check deployment canary token ALPHA-9981"}]}}
        {"type":"message","id":"m2","timestamp":"2026-12-16T01:00:05Z","message":{"role":"assistant","content":[{"type":"text","text":"Canary ALPHA-9981 verified healthy."}]}}
        """ + "\n"
        try sampleJSONL.write(to: segURL, atomically: true, encoding: .utf8)

        let histSearch = try callMCP(server, name: "pitask_history_search", arguments: [
            "task_id": .string(task.id),
            "query": .string("ALPHA-9981"),
        ])
        #expect(!histSearch.isError)
        #expect(histSearch.text.contains("ALPHA-9981"))

        let histRead = try callMCP(server, name: "pitask_history_read", arguments: [
            "task_id": .string(task.id),
            "segment": .number(Double(seg.segmentIndex)),
            "entry_id": .string("m1"),
            "before": .number(0),
            "after": .number(2),
        ])
        #expect(!histRead.isError)
        #expect(histRead.text.contains("verified healthy"))

        // 2. Scheduler jobs (create, list, pause, resume, run_now)
        let jobCreated = try callMCP(server, name: "pitask_create_job", arguments: [
            "title": .string("Echo Probe"),
            "shell_command": .string("echo probe-ok"),
            "task_id": .string(task.id),
            "interval_seconds": .number(120),
            "inbox_trigger": .string("always"),
        ])
        #expect(!jobCreated.isError)
        let scheduler = SchedulerEngine(env: env)
        let jobs = try scheduler.listJobs(taskId: task.id)
        let jobId = try #require(jobs.first?.id)

        let jobList = try callMCP(server, name: "pitask_list_jobs", arguments: ["task_id": .string(task.id)])
        #expect(!jobList.isError)
        #expect(jobList.text.contains(jobId))

        let paused = try callMCP(server, name: "pitask_manage_job", arguments: ["job_id": .string(jobId), "action": .string("pause")])
        #expect(!paused.isError)
        #expect(try scheduler.getJob(jobId)?.status == .paused)

        let resumed = try callMCP(server, name: "pitask_manage_job", arguments: ["job_id": .string(jobId), "action": .string("resume")])
        #expect(!resumed.isError)
        #expect(try scheduler.getJob(jobId)?.status == .active)

        let ran = try callMCP(server, name: "pitask_manage_job", arguments: ["job_id": .string(jobId), "action": .string("run_now")])
        #expect(!ran.isError)
        #expect(ran.text.contains("\"exit_code\":0"))

        // 3. Ephemeral Secrets (request, list without plaintext, exec with forced redaction)
        let secretReq = try callMCP(server, name: "pitask_secret_request", arguments: [
            "slot_id": .string("mcp-test-slot"),
            "title": .string("MCP Test Secret"),
            "kind": .string("env"),
            "scope": .string("task"),
            "task_id": .string(task.id),
            "fields": .array([.object(["key": .string("DEMO_TOKEN"), "label": .string("Demo Token"), "secret": .bool(true)])]),
        ])
        #expect(!secretReq.isError)

        let secretValue = "super-secret-value-xyz-98765"
        try env.secrets.saveHumanInput(id: "mcp-test-slot", values: ["DEMO_TOKEN": secretValue])

        let secretList = try callMCP(server, name: "pitask_secret_list", arguments: ["task_id": .string(task.id)])
        #expect(!secretList.isError)
        #expect(secretList.text.contains("mcp-test-slot"))
        #expect(!secretList.text.contains(secretValue))

        let secretExec = try callMCP(server, name: "pitask_secret_exec", arguments: [
            "slot_id": .string("mcp-test-slot"),
            "command": .array([.string("/bin/sh"), .string("-c"), .string("printf 'len=%d val=%s' ${#DEMO_TOKEN} \"$DEMO_TOKEN\"")]),
        ])
        #expect(!secretExec.isError)
        #expect(secretExec.text.contains("len=\(secretValue.count)"))
        #expect(!secretExec.text.contains(secretValue))

        // 4. Subscriptions (create, list, cancel)
        let subCreated = try callMCP(server, name: "pitask_manage_subscription", arguments: [
            "action": .string("create"),
            "task_id": .string(task.id),
            "title": .string("Wait for webhook"),
            "mode": .string("oneshot"),
            "expires_in_seconds": .number(600),
        ])
        #expect(!subCreated.isError)
        let subs = try env.subscriptions.list(taskId: task.id)
        let subId = try #require(subs.first?.id)

        let subList = try callMCP(server, name: "pitask_list_subscriptions", arguments: ["task_id": .string(task.id)])
        #expect(!subList.isError)
        #expect(subList.text.contains(subId))

        let subCancelled = try callMCP(server, name: "pitask_manage_subscription", arguments: [
            "action": .string("cancel"),
            "subscription_id": .string(subId),
        ])
        #expect(!subCancelled.isError)
        #expect(try env.subscriptions.get(id: subId)?.status == .cancelled)
    }

    @Test("ExternalHandoffPromptBuilder renders concise zh-Hans and en prompts with structured handoff and zero secret plaintext")
    func externalHandoffPromptRendering() throws {
        let (env, root) = try makeTempEnv()
        defer { try? FileManager.default.removeItem(at: root) }

        let repoDir = root.appendingPathComponent("demo-repo", isDirectory: true)
        try FileManager.default.createDirectory(at: repoDir, withIntermediateDirectories: true)
        let project = try env.projects.create(slug: "demo-app", name: "Demo App")
        _ = try env.projects.addRepository(to: project.id, slug: "backend", name: "Backend", path: repoDir.path)

        let task = try env.tasks.createTask(id: "T-HANDOFF", title: "Ship External Relay", projectId: project.id)
        _ = try env.tasks.addMilestone(taskId: task.id, title: "MCP Parity")
        _ = try env.tasks.addCheckpoint(taskId: task.id, summary: "Expanded MCP to 35 tools", level: .ok, pct: 80)

        let secretVal = "never-leak-this-token-9911"
        _ = try env.secrets.requestSlot(
            id: "deploy-key",
            title: "Deploy Key",
            kind: .env,
            scope: .task,
            taskId: task.id,
            fields: [EphemeralConfigField(key: "DEPLOY_TOKEN", label: "Deploy Token", sensitive: true, required: true)]
        )
        try env.secrets.saveHumanInput(id: "deploy-key", values: ["DEPLOY_TOKEN": secretVal])

        // Seal segment #1 with a structured handoff so TaskBrief picks it up on segment #2
        let segStore = StreamSegmentStore(db: env.db, paths: env.paths)
        _ = try segStore.ensureActiveSegment(taskId: task.id)
        let handoff = StructuredHandoff(
            currentState: "35 MCP tools built and verified",
            nextAction: "Wire external handoff menu and CLI command",
            blockers: ["Waiting for release build check"],
            openQuestions: ["Should CLI default to zh-Hans?"],
            keyRefs: ["Sources/PiTaskCore/InteropDomain/MCPServer.swift"]
        )
        let handoffJson = try CanonicalJSON.encodeCompact(handoff)
        _ = try segStore.sealAndRotate(
            taskId: task.id,
            relayReason: "external_relay",
            handoffNote: handoff.currentState,
            handoffJson: handoffJson,
            handoffSource: "structured",
            tokensBeforeRelay: 1200,
            provider: "openai",
            modelId: "gpt-5"
        )

        let brief = try env.briefBuilder.build(taskId: task.id)
        let zhPrompt = ExternalHandoffPromptBuilder.render(brief: brief, language: .zhHans)
        #expect(zhPrompt.contains("T-HANDOFF"))
        #expect(zhPrompt.contains("demo-app"))
        // ProjectStore standardizes /private/tmp and /tmp to one spelling.
        let registered = try #require(env.projects.require(project.id).repositories.first)
        #expect(URL(fileURLWithPath: registered.path).resolvingSymlinksInPath().path == repoDir.resolvingSymlinksInPath().path)
        #expect(zhPrompt.contains(registered.path))
        #expect(zhPrompt.contains("35 MCP tools built and verified"))
        #expect(zhPrompt.contains("Wire external handoff menu and CLI command"))
        #expect(zhPrompt.contains("pitask_task_brief"))
        #expect(zhPrompt.contains("pitask_project_context"))
        #expect(!zhPrompt.contains(secretVal))

        let enPrompt = ExternalHandoffPromptBuilder.render(brief: brief, language: .en)
        #expect(enPrompt.contains("## Task Identity"))
        #expect(enPrompt.contains("## Latest Handoff Summary"))
        #expect(enPrompt.contains("Wire external handoff menu and CLI command"))
        #expect(!enPrompt.contains(secretVal))
    }

    @Test("TodoStore.update persists edited title, note, and due date and rejects empty title")
    func todoStoreUpdateFields() throws {
        let (env, root) = try makeTempEnv()
        defer { try? FileManager.default.removeItem(at: root) }

        let task = try env.tasks.createTask(id: "T-TODO", title: "Todo Edit Test")
        let created = try env.todos.add(title: "Initial title", taskId: task.id, actor: "user")
        let updated = try env.todos.update(
            id: created.id,
            title: "Updated multi-line\ntodo title",
            note: "Extra context",
            dueAt: "2026-12-20"
        )
        #expect(updated.title == "Updated multi-line\ntodo title")
        #expect(updated.note == "Extra context")
        #expect(updated.dueAt == "2026-12-20")

        #expect(throws: Error.self) {
            _ = try env.todos.update(id: created.id, title: "   ")
        }
    }

    @Test("PiTaskConfig stores independent default editor and terminal openers and migrates legacy terminal default")
    func splitDefaultEditorAndTerminalOpeners() throws {
        let openers = [
            OpenerDefinition(id: "vscode", name: "VS Code", mode: .gui, command: "open", args: ["-a", "Visual Studio Code", "{{path}}"]),
            OpenerDefinition(id: "cursor", name: "Cursor", mode: .gui, command: "open", args: ["-a", "Cursor", "{{path}}"]),
            OpenerDefinition(id: "terminal", name: "Terminal", mode: .terminal, command: "open", args: ["-a", "Terminal", "{{path}}"]),
            OpenerDefinition(id: "iterm", name: "iTerm", mode: .terminal, command: "open", args: ["-a", "iTerm", "{{path}}"]),
        ]
        let cfg = PiTaskConfig(defaultOpenerId: "cursor", defaultTerminalOpenerId: "iterm", openers: openers)
        let encoded = try JSONEncoder().encode(cfg)
        let decoded = try JSONDecoder().decode(PiTaskConfig.self, from: encoded)
        #expect(decoded.defaultOpenerId == "cursor")
        #expect(decoded.defaultTerminalOpenerId == "iterm")

        // Legacy config where default_opener_id pointed at a terminal without default_terminal_opener_id
        let legacyJSON = """
        {
          "default_opener_id": "iterm",
          "openers": [
            {"id":"vscode","name":"VS Code","command":"open","args":["-a","Visual Studio Code","{{path}}"],"mode":"gui"},
            {"id":"iterm","name":"iTerm","command":"open","args":["-a","iTerm","{{path}}"],"mode":"terminal"}
          ]
        }
        """
        let migrated = try JSONDecoder().decode(PiTaskConfig.self, from: Data(legacyJSON.utf8))
        #expect(migrated.defaultOpenerId == "vscode")
        #expect(migrated.defaultTerminalOpenerId == "iterm")
    }

    @Test("ExternalHandoffPromptBuilder renders two-step human-reviewed repo distillation prompt")
    func repoDistillationPromptRendering() throws {
        let (env, root) = try makeTempEnv()
        defer { try? FileManager.default.removeItem(at: root) }

        let repoDir = root.appendingPathComponent("core-repo", isDirectory: true)
        try FileManager.default.createDirectory(at: repoDir, withIntermediateDirectories: true)
        let project = try env.projects.create(slug: "core", name: "Core")
        _ = try env.projects.addRepository(to: project.id, slug: "core", name: "Core", path: repoDir.path)
        let task = try env.tasks.createTask(id: "T-DISTILL", title: "Distill Architecture", projectId: project.id)
        let brief = try env.briefBuilder.build(taskId: task.id)

        let zh = ExternalHandoffPromptBuilder.renderRepoDistillationPrompt(brief: brief, language: .zhHans)
        #expect(zh.contains("T-DISTILL"))
        #expect(zh.contains(repoDir.path))
        #expect(zh.contains("暂勿写入代码库"))
        #expect(zh.contains("README.md"))

        let en = ExternalHandoffPromptBuilder.renderRepoDistillationPrompt(brief: brief, language: .en)
        #expect(en.contains("Wait for my approval"))
        #expect(en.contains(repoDir.path))
    }

    @Test("PiTaskURLRoute parses all pitask:// deep-link routes")
    func urlSchemeRouteParsing() throws {
        #expect(PiTaskURLRoute.parse(URL(string: "pitask://task/T-101?tab=milestones")!) == .task(taskId: "T-101", tab: "milestones"))
        #expect(PiTaskURLRoute.parse(URL(string: "pitask://project/pitask")!) == .project(slug: "pitask"))
        #expect(PiTaskURLRoute.parse(URL(string: "pitask://code?project=pitask&repo=core")!) == .code(projectSlug: "pitask", repoSlug: "core"))
        #expect(PiTaskURLRoute.parse(URL(string: "pitask://secret/stripe-test")!) == .secret(slotId: "stripe-test"))
        #expect(PiTaskURLRoute.parse(URL(string: "pitask://scheduler")!) == .scheduler)
        #expect(PiTaskURLRoute.parse(URL(string: "https://example.com")!) == nil)
    }

    @Test("Decoupled todos preserve structured source_task_id across moves, triage, MCP, and snapshot restore")
    func decoupledTodoOwnershipProvenanceTriageAndLegacySnapshot() throws {
        let (env, root) = try makeTempEnv()
        defer { try? FileManager.default.removeItem(at: root) }

        #expect(try env.db.userVersion() == PiTaskSchema.currentVersion)
        #expect(PiTaskSchema.currentVersion >= 12)

        let project = try env.projects.create(slug: "demo-app", name: "Demo App")
        let parent = try env.tasks.createTask(id: "T-PARENT", title: "Parent Program")
        let child = try env.tasks.createTask(id: "T-CHILD", title: "Release Bundle", parentId: parent.id, projectId: project.id)

        // 1. Move child -> parent -> detach to project backlog: source_task_id stays T-CHILD
        let created = try env.todos.add(title: "Refactor upload queue", taskId: child.id, projectId: project.id)
        #expect(created.sourceTaskId == nil)

        let movedToParent = try env.todos.update(id: created.id, taskId: .some(parent.id))
        #expect(movedToParent.taskId == parent.id)
        #expect(movedToParent.sourceTaskId == child.id)

        let detached = try env.todos.update(id: created.id, taskId: .some(nil))
        #expect(detached.taskId == nil)
        #expect(detached.projectId == project.id)
        #expect(detached.sourceTaskId == child.id)

        // 2. Batch triage affects only open todos, fills empty project_id, keeps existing project_id
        let openWithEmptyProj = try env.todos.add(title: "Fix retry backoff", taskId: child.id, projectId: "")
        let alreadyDone = try env.todos.add(title: "Already shipped note", taskId: child.id, projectId: project.id)
        try env.todos.updateStatus(id: alreadyDone.id, status: .done)

        let triaged = try env.todos.triageTaskTodos(
            fromTaskId: child.id,
            action: .moveToProject,
            targetProjectId: project.id
        )
        #expect(triaged.count == 1)
        #expect(triaged.first?.id == openWithEmptyProj.id)
        #expect(triaged.first?.taskId == nil)
        #expect(triaged.first?.projectId == project.id)
        #expect(triaged.first?.sourceTaskId == child.id)

        let stillOnChild = try env.todos.list(taskId: child.id)
        #expect(stillOnChild.map(\.id) == [alreadyDone.id])

        // 3. Move remaining open todo between tasks via triage
        let childOpen2 = try env.todos.add(title: "Verify migration metrics", taskId: child.id, projectId: project.id)
        let escalated = try env.todos.triageTaskTodos(
            fromTaskId: child.id,
            action: .moveToTask,
            targetTaskId: parent.id
        )
        #expect(escalated.map(\.id) == [childOpen2.id])
        #expect(escalated.first?.taskId == parent.id)
        #expect(escalated.first?.sourceTaskId == child.id)

        // 4. Scoped MCP: scope='project' sets task_id=nil, resolves slug, records source_task_id
        let scopedServer = MCPServer(env: env, scope: MCPServerScope(scopedTaskId: child.id))
        let addProjRes = try callMCP(scopedServer, name: "pitask_add_todo", arguments: [
            "title": .string("Clean legacy API"),
            "scope": .string("project"),
            "project_id": .string("demo-app"),
        ])
        #expect(!addProjRes.isError)
        #expect(addProjRes.text.contains("\"task_id\":null") || !addProjRes.text.contains("\"task_id\":\"T-CHILD\""))
        #expect(addProjRes.text.contains("\"source_task_id\":\"T-CHILD\""))
        #expect(addProjRes.text.contains("\"project_id\":\"\(project.id)\""))

        // Scoped MCP update without status detaches task_id='none' and preserves source_task_id
        let mcpTaskTodo = try env.todos.add(title: "Audit cache keys", taskId: child.id, projectId: project.id)
        let detachRes = try callMCP(scopedServer, name: "pitask_update_todo", arguments: [
            "todo_id": .string(mcpTaskTodo.id),
            "task_id": .string("none"),
        ])
        #expect(!detachRes.isError)
        #expect(detachRes.text.contains("\"source_task_id\":\"T-CHILD\""))
        #expect(detachRes.text.contains("\"status\":\"open\""))

        let unassignedRes = try callMCP(scopedServer, name: "pitask_list_todos", arguments: [
            "project_id": .string("demo-app"),
            "unassigned_only": .bool(true),
        ])
        #expect(!unassignedRes.isError)
        #expect(unassignedRes.text.contains("Clean legacy API"))
        #expect(unassignedRes.text.contains("Audit cache keys"))
        #expect(!unassignedRes.text.contains("Verify migration metrics"))

        // 5. Snapshot round-trip preserves source_task_id
        let report = try env.snapshots.rebuild(into: env.db)
        #expect(report.todos >= 5)
        let rebuiltDetached = try env.todos.list(unassignedTaskOnly: true).first(where: { $0.id == created.id })
        #expect(rebuiltDetached?.sourceTaskId == child.id)
        #expect(rebuiltDetached?.projectId == project.id)

        // 6. Legacy todos.json without source_task_id still decodes cleanly
        let legacyJSON = """
        {
          "schema_version": 1,
          "items": [
            {
              "id": "TD-LEGACY1",
              "title": "Legacy item",
              "task_id": null,
              "project_id": "\(project.id)",
              "due_at": "",
              "status": "open",
              "note": "",
              "actor": "cli",
              "created_at": "2026-12-01T00:00:00Z",
              "updated_at": "2026-12-01T00:00:00Z"
            }
          ]
        }
        """
        try legacyJSON.write(
            to: env.paths.snapshotsDir.appendingPathComponent("todos.json"),
            atomically: true,
            encoding: .utf8
        )
        _ = try env.snapshots.rebuild(into: env.db)
        let legacyLoaded = try env.todos.list().first(where: { $0.id == "TD-LEGACY1" })
        #expect(legacyLoaded?.title == "Legacy item")
        #expect(legacyLoaded?.sourceTaskId == nil)
    }

    @Test("One-shot delayed job defaults to always-wake, batch list/todo MCP mutations run atomically, and history_search supports expand_top")
    func oneShotJobSmartWakeAndBatchMCPTools() async throws {
        let (env, root) = try makeTempEnv()
        defer { try? FileManager.default.removeItem(at: root) }

        let project = try env.projects.create(slug: "ops-proj", name: "Ops Project")
        let task = try env.tasks.createTask(id: "T-BATCH", title: "Batch Ops", projectId: project.id)
        let scopedServer = MCPServer(env: env, scope: MCPServerScope(scopedTaskId: task.id))

        // 1. One-shot delayed job defaults to inbox_trigger=.always and wake_override=.always;
        //    interval job keeps .onFailure and .inherit.
        let onceRes = try callMCP(scopedServer, name: "pitask_create_job", arguments: [
            "title": .string("Delayed DB Check"),
            "shell_command": .string("echo checked-ok"),
            "schedule_kind": .string("once"),
            "delay_seconds": .number(45),
        ])
        #expect(!onceRes.isError)
        let scheduler = SchedulerEngine(env: env)
        let allJobs = try scheduler.listJobs(taskId: task.id)
        let onceJob = try #require(allJobs.first { $0.title == "Delayed DB Check" })
        #expect(onceJob.scheduleKind == .once)
        #expect(onceJob.intervalSeconds == 45)
        #expect(onceJob.inboxTrigger == .always)
        #expect(onceJob.wakeOverride == .always)

        let intervalRes = try callMCP(scopedServer, name: "pitask_create_job", arguments: [
            "title": .string("Periodic Watch"),
            "shell_command": .string("echo watching"),
            "schedule_kind": .string("interval"),
            "interval_seconds": .number(600),
        ])
        #expect(!intervalRes.isError)
        let intervalJob = try #require(try scheduler.listJobs(taskId: task.id).first { $0.title == "Periodic Watch" })
        #expect(intervalJob.inboxTrigger == .onFailure)
        #expect(intervalJob.wakeOverride == .inherit)

        // 2. Batch structured list upsert (3 inserts, then 2 updates + 1 insert)
        let createListRes = try callMCP(scopedServer, name: "pitask_create_list", arguments: [
            "task_id": .string(task.id),
            "key": .string("checks"),
            "title": .string("Checks"),
            "fields": .object([
                "name": .object(["type": .string("text"), "required": .bool(true)]),
                "status": .object(["type": .string("select"), "options": .array([.string("todo"), .string("done")])]),
            ]),
        ])
        #expect(!createListRes.isError)

        let batchInsertRes = try callMCP(scopedServer, name: "pitask_upsert_list_item", arguments: [
            "key": .string("checks"),
            "items": .array([
                .object(["data": .object(["name": .string("Item A"), "status": .string("todo")])]),
                .object(["data": .object(["name": .string("Item B"), "status": .string("todo")])]),
                .object(["data": .object(["name": .string("Item C"), "status": .string("done")])]),
            ]),
        ])
        #expect(!batchInsertRes.isError)
        let list = try env.lists.requireList(taskId: task.id, key: "checks")
        let inserted = try env.lists.listItems(listId: list.id)
        #expect(inserted.count == 3)

        let batchUpdateRes = try callMCP(scopedServer, name: "pitask_upsert_list_item", arguments: [
            "key": .string("checks"),
            "items": .array([
                .object(["record_id": .number(Double(inserted[0].id)), "data": .object(["name": .string("Item A"), "status": .string("done")])]),
                .object(["record_id": .number(Double(inserted[1].id)), "data": .object(["name": .string("Item B"), "status": .string("done")])]),
                .object(["data": .object(["name": .string("Item D"), "status": .string("todo")])]),
            ]),
        ])
        #expect(!batchUpdateRes.isError)
        let afterUpdate = try env.lists.listItems(listId: list.id)
        #expect(afterUpdate.count == 4)
        #expect(afterUpdate.filter { $0.data["status"]?.displayString == "done" }.count == 3)

        // 3. Batch todo add (task + project + standalone) & batch update (detach preserves source_task_id)
        let batchTodoAdd = try callMCP(scopedServer, name: "pitask_add_todo", arguments: [
            "todos": .array([
                .object(["title": .string("Task followup"), "scope": .string("task")]),
                .object(["title": .string("Project debt"), "scope": .string("project"), "project_id": .string(project.slug)]),
                .object(["title": .string("Global reminder"), "scope": .string("standalone")]),
            ]),
        ])
        #expect(!batchTodoAdd.isError)
        let addedTodos = try env.todos.list()
        #expect(addedTodos.count == 3)
        let taskTodo = try #require(addedTodos.first { $0.title == "Task followup" })
        let projTodo = try #require(addedTodos.first { $0.title == "Project debt" })
        let globalTodo = try #require(addedTodos.first { $0.title == "Global reminder" })
        #expect(taskTodo.taskId == task.id)
        #expect(projTodo.taskId == nil && projTodo.projectId == project.id && projTodo.sourceTaskId == task.id)
        #expect(globalTodo.taskId == nil && globalTodo.projectId == "" && globalTodo.sourceTaskId == task.id)

        let batchTodoUpdate = try callMCP(scopedServer, name: "pitask_update_todo", arguments: [
            "todos": .array([
                .object(["todo_id": .string(taskTodo.id), "task_id": .string("none"), "project_id": .string(project.slug)]),
                .object(["todo_id": .string(globalTodo.id), "status": .string("done")]),
            ]),
        ])
        #expect(!batchTodoUpdate.isError)
        let refreshedTodos = try env.todos.list()
        let detached = try #require(refreshedTodos.first { $0.id == taskTodo.id })
        let doneGlobal = try #require(refreshedTodos.first { $0.id == globalTodo.id })
        #expect(detached.taskId == nil && detached.projectId == project.id && detached.sourceTaskId == task.id)
        #expect(doneGlobal.status == .done)

        // 4. pitask_history_search with expand_top returns surrounding context in one call
        let segStore = StreamSegmentStore(db: env.db, paths: env.paths)
        let seg = try segStore.ensureActiveSegment(taskId: task.id)
        let segURL = segStore.absoluteURL(for: seg)
        try FileManager.default.createDirectory(at: segURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        let sampleJSONL = """
        {"type":"message","id":"m1","timestamp":"2026-12-23T01:00:00Z","message":{"role":"user","content":[{"type":"text","text":"Before context line"}]}}
        {"type":"message","id":"m2","timestamp":"2026-12-23T01:00:05Z","message":{"role":"assistant","content":[{"type":"text","text":"Target token ZETA-4421 matched."}]}}
        {"type":"message","id":"m3","timestamp":"2026-12-23T01:00:09Z","message":{"role":"assistant","content":[{"type":"text","text":"After context line"}]}}
        """ + "\n"
        try sampleJSONL.write(to: segURL, atomically: true, encoding: .utf8)

        let searchExpanded = try callMCP(scopedServer, name: "pitask_history_search", arguments: [
            "query": .string("ZETA-4421"),
            "expand_top": .number(1),
            "before": .number(1),
            "after": .number(1),
        ])
        #expect(!searchExpanded.isError)
        #expect(searchExpanded.text.contains("ZETA-4421"))
        #expect(searchExpanded.text.contains("Before context line"))
        #expect(searchExpanded.text.contains("After context line"))
        #expect(searchExpanded.text.contains("\"expanded\""))
    }
}
