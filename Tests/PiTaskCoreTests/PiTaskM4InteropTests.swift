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

    @Test("PiTaskURLRoute parses all pitask:// deep-link routes")
    func urlSchemeRouteParsing() throws {
        #expect(PiTaskURLRoute.parse(URL(string: "pitask://task/T-101?tab=milestones")!) == .task(taskId: "T-101", tab: "milestones"))
        #expect(PiTaskURLRoute.parse(URL(string: "pitask://project/pitask")!) == .project(slug: "pitask"))
        #expect(PiTaskURLRoute.parse(URL(string: "pitask://code?project=pitask&repo=core")!) == .code(projectSlug: "pitask", repoSlug: "core"))
        #expect(PiTaskURLRoute.parse(URL(string: "pitask://secret/stripe-test")!) == .secret(slotId: "stripe-test"))
        #expect(PiTaskURLRoute.parse(URL(string: "pitask://scheduler")!) == .scheduler)
        #expect(PiTaskURLRoute.parse(URL(string: "https://example.com")!) == nil)
    }
}
