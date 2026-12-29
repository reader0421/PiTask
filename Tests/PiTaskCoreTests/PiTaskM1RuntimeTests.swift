import Foundation
import Testing
@testable import PiTaskCore

@Suite("PiTask Stage M1 PiRuntime Integration Tests")
struct PiTaskM1RuntimeTests {
    private func makeTempEnv() throws -> (PiTaskEnvironment, URL) {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("pitask-m1-tests-\(UUID().uuidString.lowercased())", isDirectory: true)
        let dataDir = root.appendingPathComponent("data", isDirectory: true)
        let appSupportDir = root.appendingPathComponent("app-support", isDirectory: true)
        let paths = PiTaskPaths(dataDir: dataDir, appSupportDir: appSupportDir)
        let env = try PiTaskEnvironment(paths: paths, initializeStorage: true)
        _ = try env.initializeWorkspace()
        return (env, root)
    }

    private func writeMockPiScript(in root: URL) throws -> URL {
        let scriptURL = root.appendingPathComponent("mock_pi_rpc.py")
        let script = #"""
\#(recordPythonPID)
import json, sys, time

session_path = None
args = sys.argv[1:]
for i, a in enumerate(args):
    if a == "--session" and i + 1 < len(args):
        session_path = args[i + 1]

def emit(obj):
    sys.stdout.write(json.dumps(obj, ensure_ascii=False) + "\n")
    sys.stdout.flush()

def append_session(role, text, message=None):
    if not session_path:
        return
    os.makedirs(os.path.dirname(session_path), exist_ok=True)
    with open(session_path, "a", encoding="utf-8") as f:
        f.write(json.dumps({
            "type": "message",
            "id": f"m-{int(time.time()*1000000)}",
            "timestamp": "2026-12-11T10:00:00Z",
            "message": message or {"role": role, "content": [{"type": "text", "text": text}]}
        }, ensure_ascii=False) + "\n")

model = {"provider": "mock", "id": "mock-model-1"}
while True:
    raw_line = sys.stdin.readline()
    if not raw_line:
        break
    line = raw_line.strip()
    if not line:
        continue
    cmd = json.loads(line)
    ctype = cmd.get("type")
    cid = cmd.get("id")

    if ctype == "get_state":
        emit({
            "id": cid,
            "type": "response",
            "command": "get_state",
            "success": True,
            "data": {
                "cwd": os.getcwd(),
                "task_id": os.environ.get("PITASK_TASK_ID", ""),
                "session_id": os.environ.get("PITASK_SESSION_ID", ""),
                "session_path": session_path,
                "model": model
            }
        })

    elif ctype == "compact":
        emit({"type": "compaction_start", "reason": "manual"})
        emit({"type": "compaction_end", "reason": "manual", "aborted": False})
        emit({"id": cid, "type": "response", "command": ctype, "success": True})
    elif ctype == "set_model":
        model = {"provider": cmd["provider"], "id": cmd["modelId"]}
        emit({"id": cid, "type": "response", "command": ctype, "success": True, "data": model})
    elif ctype == "switch_session":
        if model["id"] == "restart-model":
            emit({"id": cid, "type": "response", "command": ctype, "success": True, "data": {"cancelled": True}})
            continue
        model = {"provider": "mock", "id": "mock-model-1"}
        session_path = cmd.get("sessionPath", session_path)
        emit({"id": cid, "type": "response", "command": "switch_session", "success": True, "data": {"sessionPath": session_path}})

    elif ctype == "follow_up":
        emit({"id": cid, "type": "response", "command": "follow_up", "success": True, "data": {"queued": cmd.get("message", "")}})

    elif ctype == "prompt":
        msg = cmd.get("message", "")
        emit({"id": cid, "type": "response", "command": "prompt", "success": True})
        append_session("user", msg)
        emit({"type": "agent_start"})
        if "Structured Relay" in msg and model["id"] == "abort-flush":
            emit({"type":"agent_end"})
            emit({"type":"agent_settled", "aborted":True})
            continue
        if "Structured Relay" in msg and model["id"] == "error-flush":
            msg = "EMPTY_ERROR"
        if msg == "RETRY_SUCCESS":
            emit({"type":"message_end", "message":{"role":"assistant", "content":[], "stopReason":"error", "errorMessage":"429 Too Many Requests"}})
            emit({"type":"agent_end", "willRetry":True})
            emit({"type":"auto_retry_start", "attempt":1, "maxAttempts":3})
            emit({"type":"agent_start"})
        if msg == "EMPTY_ERROR":
            failure = {"role":"assistant", "model":"mock", "content":[], "stopReason":"error", "errorMessage":"400 Missing text in content of type text."}
            append_session("assistant", "", failure)
            emit({"type":"message_end", "message":failure})
            emit({"type":"agent_end"})
            emit({"type":"agent_settled", "aborted":False})
            continue
        emit({"type": "turn_start"})

        if "ASK_CONFIRM" in msg:
            emit({
                "type": "extension_ui_request",
                "id": "ui-confirm-1",
                "method": "confirm",
                "title": "Approve action?",
                "message": "Proceed with mock action"
            })
            # Block until extension_ui_response arrives on stdin
            resp_line = sys.stdin.readline()
            resp = json.loads(resp_line)
            confirmed = resp.get("confirmed", False)
            reply = f"confirmed={str(confirmed).lower()}"
        elif "STAY_BUSY" in msg:
            # Stay busy briefly so follow_up arrives while running
            next_line = sys.stdin.readline()
            if next_line:
                follow = json.loads(next_line)
                emit({"id": follow.get("id"), "type": "response", "command": follow.get("type", ""), "success": True})
            reply = "busy_handled"
        elif "Structured Relay" in msg:
            reply = "Handoff: M1 core ready, proceed to verification."
        else:
            reply = f"Echo with separators:\u2028line2\u2029para2 | {msg}"

        emit({"type": "message_start", "message": {"role": "assistant"}})
        for ch in [reply[:len(reply)//2], reply[len(reply)//2:]]:
            emit({"type": "message_update", "assistantMessageEvent": {"type": "text_delta", "delta": ch}})
        emit({
            "type": "message_end",
            "message": {
                "role": "assistant",
                "content": [{"type": "text", "text": reply}],
                "usage": {"input": 100, "output": 25, "totalTokens": 125}
            }
        })
        append_session("assistant", reply)
        emit({"type": "turn_end"})
        emit({"type": "agent_end"})
        emit({"type": "agent_settled", "aborted":False})
"""#
        try script.write(to: scriptURL, atomically: true, encoding: .utf8)
        return scriptURL
    }

    @Test("ByteLineSplitter splits strictly on 0x0A and preserves U+2028 / U+2029")
    func byteLineSplitterPreservesUnicodeSeparators() throws {
        let json1 = "{\"text\":\"before\u{2028}middle\u{2029}after\"}"
        let json2 = "{\"ok\":true}"
        let raw = Data((json1 + "\r\n" + json2 + "\n").utf8)

        var splitter = ByteLineSplitter()
        // Feed in small fragmented chunks to simulate partial pipe reads
        var frames: [Data] = []
        var idx = raw.startIndex
        while idx < raw.endIndex {
            let end = raw.index(idx, offsetBy: min(7, raw.distance(from: idx, to: raw.endIndex)))
            frames.append(contentsOf: splitter.append(raw[idx..<end]))
            idx = end
        }
        if let tail = splitter.finish() {
            frames.append(tail)
        }

        #expect(frames.count == 2)
        let decoded1 = try JSONDecoder().decode([String: String].self, from: frames[0])
        #expect(decoded1["text"] == "before\u{2028}middle\u{2029}after")
        let decoded2 = try JSONDecoder().decode([String: Bool].self, from: frames[1])
        #expect(decoded2["ok"] == true)
    }

    @Test("DeltaCoalescer merges rapid deltas and flushes immediately on boundary")
    func deltaCoalescerBatchesRapidUpdates() async throws {
        let collector = BatchCollector()
        let coalescer = DeltaCoalescer(intervalMilliseconds: 40) { batch in
            await collector.append(batch)
        }

        for i in 0..<20 {
            await coalescer.appendText("t\(i)-")
            await coalescer.appendThinking("k\(i)-")
        }
        await coalescer.flushNow()

        let batches = await collector.all()
        #expect(batches.count == 1)
        #expect(batches[0].textDelta.hasPrefix("t0-t1-"))
        #expect(batches[0].textDelta.hasSuffix("t19-"))
        #expect(batches[0].thinkingDelta.hasPrefix("k0-k1-"))
    }

    @Test("Temporary RPC owner uses isolated identity and promotes in place without a relay")
    func temporaryOwnerLifecycle() async throws {
        let (env, root) = try makeTempEnv()
        defer { try? FileManager.default.removeItem(at: root) }
        let script = try writeMockPiScript(in: root)
        let override = PiLaunchOverride(executablePath: "/usr/bin/python3") { path, _ in ["-u", script.path, "--session", path] }
        let runtime = PiRuntimeManager(env: env, launchOverride: override)
        let record = try env.sessions.create()
        let workspace = try env.workspaceBrief(record.id)
        #expect(try env.tasks.listTasks().isEmpty)
        #expect(workspace.task.id == record.id && workspace.milestones.isEmpty)
        let session = try await runtime.session(for: record.id)
        guard case let .object(state) = try await session.getState().data else { throw PiTaskError.notReady("mock") }
        #expect(state["task_id"] == .string(""))
        #expect(state["session_id"] == .string(record.id))
        guard case let .string(cwd) = state["cwd"] else { throw PiTaskError.notReady("mock cwd") }
        #expect(URL(fileURLWithPath: cwd).resolvingSymlinksInPath().path == URL(fileURLWithPath: workspace.taskDir).resolvingSymlinksInPath().path)
        try await session.prompt("ASK_CONFIRM")
        try await waitUntil { await session.status == .waitingInput }
        do {
            _ = try await runtime.closeTemporarySession(record.id, action: .discard)
            Issue.record("Discarded a session awaiting input")
        } catch { #expect(try env.sessions.contains(record.id)) }
        let request = await session.pendingUIRequests.keys.first
        try await session.respondToUIRequest(.init(id: try #require(request), confirmed: true))
        try await waitUntil { await session.status == .idle }
        let task = try await runtime.closeTemporarySession(record.id, action: .promote(title: "Recovered", projectId: "", projectIds: []))
        let id = try #require(task?.id)
        #expect(try env.tasks.listTasks().count == 1)
        #expect(try !env.sessions.contains(record.id))
        let history = try runtime.segmentStore.loadSplicedTimeline(taskId: id)
        #expect(history.count == 2)
        let promoted = try await runtime.session(for: id)
        guard case let .object(next) = try await promoted.getState().data else { throw PiTaskError.notReady("mock") }
        #expect(next["task_id"] == .string(id))
        #expect(next["session_id"] == .string(""))
        try await promoted.prompt("Continue")
        try await waitUntil {
            let status = await promoted.status
            let text = await promoted.lastAssistantText
            return status == .idle && text.contains("Continue")
        }
        #expect(try runtime.segmentStore.loadSplicedTimeline(taskId: id).count == 4)
        await runtime.shutdownAll()
    }

    @Test("RPC timeout, late response and cancelled compaction leave the next request intact")
    func requestLifecycle() async throws {
        let (env, root) = try makeTempEnv()
        defer { try? FileManager.default.removeItem(at: root) }
        let task = try env.tasks.createTask(title: "Request lifecycle")
        let cwd = env.paths.resolveRelativeDataPath(task.path)
        let script = #"""
        \#(recordPythonPID)
        import sys, json
        first = True
        delayed = None
        for line in sys.stdin:
            cmd = json.loads(line)
            if first or cmd["type"] == "compact":
                first = False
                delayed = cmd
                if cmd["type"] == "compact":
                    open("compacting", "w").close()
                continue
            if delayed:
                print(json.dumps(dict(type="response", command=delayed["type"], id=delayed["id"], success=False)))
                delayed = None
            print(json.dumps(dict(type="response", command=cmd["type"], id=cmd["id"], success=True)))
        """#
        let session = PiTaskStreamSession(
            taskId: task.id, projectId: "", taskWorkingDirectory: cwd, paths: env.paths,
            segmentStore: StreamSegmentStore(db: env.db, paths: env.paths),
            launchOverride: .init(executablePath: "/usr/bin/python3") { _, _ in ["-u", "-c", script] },
            commandTimeout: .milliseconds(750)
        ) { _ in }
        do {
            await #expect(throws: PiTaskError.processError("Pi RPC 'get_state' timed out.")) {
                try await session.getState()
            }
            #expect(try await session.getState().success)
            let compact = Task { try await session.compact() }
            try await waitUntil { FileManager.default.fileExists(atPath: cwd.appendingPathComponent("compacting").path) }
            compact.cancel()
            await #expect(throws: CancellationError.self) { try await compact.value }
            #expect(try await session.getState().success)
        } catch {
            await session.stop()
            throw error
        }
        await session.stop()
    }

    @Test("A full RPC pipe cannot block shutdown or restart a retired session")
    func stopWhilePipeFull() async throws {
        let (env, root) = try makeTempEnv()
        defer { try? FileManager.default.removeItem(at: root) }
        let task = try env.tasks.createTask(title: "Slow reader")
        let runtime = PiRuntimeManager(env: env, launchOverride: .init(executablePath: "/bin/sh") { _, _ in
            ["-c", recordShellPID + "\nexec /bin/sleep 6"]
        })
        let session = try await runtime.session(for: task.id)
        try await session.startIfNeeded()
        let prompt = Task { try await session.prompt(String(repeating: "a", count: 524288)) }
        try? await Task.sleep(for: .milliseconds(100))
        let start = ContinuousClock.now
        await runtime.shutdownAll()
        #expect(ContinuousClock.now - start < .seconds(3))
        await #expect(throws: PiTaskError.self) { try await prompt.value }
        await #expect(throws: PiTaskError.self) { try await session.getState() }
        await #expect(throws: PiTaskError.self) { try await runtime.session(for: task.id) }
    }

    @Test("Failed or aborted flush never seals a segment")
    func failedFlushKeepsActiveSegment() async throws {
        let (env, root) = try makeTempEnv()
        defer { try? FileManager.default.removeItem(at: root) }
        let script = try writeMockPiScript(in: root)
        let task = try env.tasks.createTask(title: "Flush")
        let runtime = PiRuntimeManager(env: env, launchOverride: .init(executablePath: "/usr/bin/python3") { path, _ in
            ["-u", script.path, "--session", path]
        })
        let session = try await runtime.session(for: task.id)
        for model in ["abort-flush", "error-flush"] {
            try await session.setModel(provider: "mock", modelId: model)
            await #expect(throws: (any Error).self) { try await session.performFlushThenRelay() }
            #expect(try runtime.segmentStore.listSegments(taskId: task.id).count == 1)
            #expect(try runtime.segmentStore.activeSegment(taskId: task.id)?.segmentIndex == 1)
            #expect(await session.status == .idle)
        }
        await runtime.shutdownAll()
    }

    @Test("Metrics stream across chunk, CRLF, segment and EOF boundaries")
    func streamingMetrics() throws {
        let (env, root) = try makeTempEnv()
        defer { try? FileManager.default.removeItem(at: root) }
        let store = StreamSegmentStore(db: env.db, paths: env.paths)
        let task = try env.tasks.createTask(title: "Metrics")
        let first = try store.ensureActiveSegment(taskId: task.id)
        let second = try store.sealAndRotate(taskId: task.id)
        let long = String(repeating: "文", count: 32_000)
        let firstData = "{\"type\":\"compaction\"}\r\n{\"type\":\"message\",\"message\":{\"role\":\"user\",\"content\":\"\(long)\"}}\n"
        try Data(firstData.utf8).write(to: store.absoluteURL(for: first))
        let secondData = "{\"type\":\"auto_compaction\"}\n{\"type\":\"message\",\"message\":{\"role\":\"assistant\",\"usage\":{\"input\":3,\"output\":5}}}"
        try Data(secondData.utf8).write(to: store.absoluteURL(for: second))
        let metrics = store.sessionMetrics(taskId: task.id)
        #expect(metrics.total.compactionCount == 2 && metrics.compactionCount == 1)
        #expect(metrics.total.totalTokens == 8 && metrics.total.userMessages == 1)
        #expect(metrics.startedAt == second.createdAt)
    }

    @Test("A frozen history read cannot replay a later append or resurrect an evicted task")
    func frozenHistory() throws {
        let (env, root) = try makeTempEnv()
        defer { try? FileManager.default.removeItem(at: root) }
        let store = StreamSegmentStore(db: env.db, paths: env.paths)
        let id = try env.tasks.createTask(title: "History").id
        let url = store.absoluteURL(for: try store.ensureActiveSegment(taskId: id))
        let old = #"{"type":"message","id":"old","message":{"role":"user","content":"repeat"}}"#
        let new = #"{"type":"message","id":"new","message":{"role":"user","content":"repeat"}}"#
        try Data((old + "\n").utf8).write(to: url)
        var cache = StreamTimelineCache()
        let load = try #require(try cache.beginLoading(id) { try store.timelineSnapshot(taskId: id) })
        let live = StreamTimelineEntry.message(id: "local", segmentIndex: 1, role: "user", text: "repeat",
                                               thinking: "", images: [], timestamp: "")
        cache.append(to: id, live)
        cache.expectEcho(id, id: "local", text: "repeat")
        try Data((old + "\n" + new + "\n").utf8).write(to: url)
        let failed = cache.finishLoading(load, history: nil)
        #expect(failed)
        let retry = try #require(try cache.beginLoading(id) { try store.timelineSnapshot(taskId: id) })
        let prefix = try store.loadSplicedTimeline(snapshot: retry.snapshot)
        #expect(prefix.count == 1)
        let retried = cache.finishLoading(retry, history: prefix)
        #expect(retried)
        #expect(cache[id] == prefix + [live])
        let consumed = cache.consumeEcho(id, text: "repeat")
        #expect(consumed)
        cache.evict(id)
        let stale = try #require(try cache.beginLoading(id) { try store.timelineSnapshot(taskId: id) })
        cache.evict(id)
        let current = try #require(try cache.beginLoading(id) { try store.timelineSnapshot(taskId: id) })
        let ignored = !cache.finishLoading(stale, history: prefix)
        #expect(ignored)
        let full = try store.loadSplicedTimeline(snapshot: current.snapshot)
        let loaded = cache.finishLoading(current, history: full)
        #expect(loaded)
        #expect(cache[id]?.count == 2)
    }

    @Test("Streaming history preserves ordering, paging, visibility and relay context")
    func streamingHistory() throws {
        let (env, root) = try makeTempEnv()
        defer { try? FileManager.default.removeItem(at: root) }
        let store = StreamSegmentStore(db: env.db, paths: env.paths)
        let id = try env.tasks.createTask(title: "History").id
        let first = try store.ensureActiveSegment(taskId: id)
        let second = try store.sealAndRotate(taskId: id)
        let older = #"{"type":"message","id":"old","message":{"role":"user","content":"Find older"}}"#
        let newer = """
        {"type":"message","message":{"role":"system","content":"Prefix <pitask_context>"}}
        {"type":"message","id":"before","message":{"role":"user","content":"Find earlier"}}
        {"type":"auto_compaction"}
        malformed
        {"type":"message","message":{"role":"assistant","content":"Find latest","usage":{"input":5e18,"output":5e18}}}
        """
        try Data(older.utf8).write(to: store.absoluteURL(for: first))
        try Data(newer.utf8).write(to: store.absoluteURL(for: second))
        let page = try store.searchHistory(taskId: id, query: "find", limit: 2)
        #expect(page.totalHits == 3)
        #expect(page.hits.map(\.entryId) == ["line4", "before"])
        #expect(page.hits.map(\.visibleToModel) == [true, false])
        let tail = try store.searchHistory(taskId: id, query: "find", offset: 2)
        #expect(tail.hits.first?.entryId == "old" && tail.hits.first?.visibleToModel == false)
        #expect(store.sessionMetrics(taskId: id).total.totalTokens == Int.max)
        let timeline = try store.loadSplicedTimeline(taskId: id)
        let previews = timeline.compactMap { entry -> String? in
            if case let .relayDivider(_, _, _, _, _, _, preview, _) = entry { return preview }
            return nil
        }
        #expect(previews == ["<pitask_context>"])
    }

    @Test("Mock Pi RPC: cwd isolation, U+2028 streaming, extension_ui blocking, and Flush-then-Relay")
    func mockPiRPCFullLifecycleAndRelay() async throws {
        let (env, root) = try makeTempEnv()
        defer { try? FileManager.default.removeItem(at: root) }
        let scriptURL = try writeMockPiScript(in: root)

        let task = try env.tasks.createTask(id: "T-M1-1", title: "RPC Flow")
        let override = PiLaunchOverride(executablePath: "/usr/bin/python3") { sessionPath, _ in
            ["-u", scriptURL.path, "--session", sessionPath]
        }
        let runtime = PiRuntimeManager(env: env, launchOverride: override)
        let events = await runtime.subscribe()
        let recorder = EventRecorder()
        let listener = Task {
            for await ev in events {
                await recorder.record(ev)
                if case let .uiRequest(tid, req) = ev, req.isBlocking {
                    if let sess = await runtime.existingSession(for: tid) {
                        try? await sess.respondToUIRequest(ExtensionUIResponse(id: req.id, confirmed: true))
                    }
                }
            }
        }

        // 1. Verify get_state & cwd isolation to TaskDir
        let session = try await runtime.session(for: task.id)
        let stateResp = try await session.getState()
        #expect(stateResp.success == true)
        if case let .object(data) = stateResp.data, case let .string(cwd) = data["cwd"] {
            let expectedDir = env.paths.resolveRelativeDataPath(task.path).standardizedFileURL.path
            #expect(URL(fileURLWithPath: cwd).resolvingSymlinksInPath().path == URL(fileURLWithPath: expectedDir).resolvingSymlinksInPath().path)
        } else {
            Issue.record("Missing cwd in mock get_state response")
        }

        _ = try await session.compact()
        for expected in [true, false] {
            try await waitUntil {
                await recorder.contains { event in
                    if case let .compactionChanged(id, active) = event { return id == task.id && active == expected }
                    return false
                }
            }
        }

        // 2. Prompt with U+2028/U+2029 response
        _ = try await session.prompt("hello world")
        try await waitUntil {
            let st = await session.status
            let txt = await session.lastAssistantText
            return st == .idle && !txt.isEmpty
        }
        let echoed = await session.lastAssistantText
        #expect(echoed.contains("\u{2028}"))
        #expect(echoed.contains("\u{2029}"))

        _ = try await session.prompt("EMPTY_ERROR")
        try await waitUntil {
            await recorder.contains { event in
                if case let .agentEnded(_, _, text, failure) = event {
                    return text.isEmpty && failure?.contains("400 Missing text") == true
                }
                return false
            }
        }
        #expect(await session.lastAssistantText == "")
        let history = try runtime.segmentStore.loadSplicedTimeline(taskId: task.id)
        #expect(history.contains { entry in
            if case let .message(_, _, "error", text, _, _, _) = entry { return text.contains("400 Missing text") }
            return false
        })
        #expect(PiInvocationFailure.diagnostic("429 secret payload") == "429 Too Many Requests")

        _ = try await session.prompt("RETRY_SUCCESS")
        try await waitUntil {
            await recorder.contains { event in
                if case let .agentEnded(_, _, text, nil) = event { return text.contains("RETRY_SUCCESS") }
                return false
            }
        }
        let falseAlarm = await recorder.contains { event in
            if case let .agentEnded(_, _, _, failure) = event { return failure?.contains("429") == true }
            return false
        }
        #expect(!falseAlarm)

        // 3. Blocking extension_ui_request -> auto-answered by listener -> resumes and finishes
        _ = try await session.prompt("ASK_CONFIRM")
        try await waitUntil {
            let txt = await session.lastAssistantText
            let st = await session.status
            return txt == "confirmed=true" && st == .idle
        }
        #expect(await session.lastAssistantText == "confirmed=true")

        // 4. Flush-then-Relay rotates segment-0001 -> segment-0002 with handoff note
        try await session.setModel(provider: "alternate", modelId: "model-2")
        let seg2 = try await runtime.performFlushThenRelay(taskId: task.id, reason: "manual_relay")
        let actual = try await session.getStateSnapshot()
        #expect(actual.provider == "alternate" && actual.modelId == "model-2")
        #expect(seg2.provider == actual.provider && seg2.modelId == actual.modelId)
        #expect(seg2.segmentIndex == 2)
        #expect(seg2.isActive == true)

        let brief = try env.briefBuilder.build(taskId: task.id)
        #expect(brief.activeSegmentIndex == 2)
        #expect(brief.lastHandoffNote?.contains("Handoff:") == true)

        try await session.setModel(provider: "alternate", modelId: "restart-model")
        let next = try await runtime.performFlushThenRelay(taskId: task.id, skipFlushPrompt: true)
        let restarted = try await session.getStateSnapshot()
        #expect(next.segmentIndex == 3)
        #expect(restarted.provider == "alternate" && restarted.modelId == "restart-model")

        // Verify spliced timeline contains messages + relay divider
        let timeline = try runtime.segmentStore.loadSplicedTimeline(taskId: task.id)
        let hasDivider = timeline.contains {
            if case .relayDivider = $0 { return true }
            return false
        }
        #expect(hasDivider == true)

        await runtime.shutdownAll()
        listener.cancel()
    }

    @Test("Subtask dispatch (confirm vs auto) and Inbox Auto-Wake (prompt, follow_up, circuit breaker)")
    func subtaskDispatchAndInboxAutoWake() async throws {
        let (env, root) = try makeTempEnv()
        defer { try? FileManager.default.removeItem(at: root) }
        let scriptURL = try writeMockPiScript(in: root)

        let parent = try env.tasks.createTask(id: "T-PARENT", title: "Parent Task", wakePolicy: .always)
        let override = PiLaunchOverride(executablePath: "/usr/bin/python3") { sessionPath, _ in
            ["-u", scriptURL.path, "--session", sessionPath]
        }
        let runtime = PiRuntimeManager(env: env, launchOverride: override)
        let events = await runtime.subscribe()
        let recorder = EventRecorder()
        let listener = Task {
            for await ev in events {
                await recorder.record(ev)
            }
        }

        // 1. Subtask confirm mode denied -> created as todo, not started
        let denied = try await runtime.spawnSubtask(
            SubtaskSpawnRequest(parentTaskId: parent.id, title: "Denied Subtask", autoStart: true),
            dispatchModeOverride: .confirm,
            confirmHandler: { _ in false }
        )
        #expect(denied.confirmationRequired == true)
        #expect(denied.started == false)
        #expect(denied.task.status == .todo)

        // 2. Subtask auto mode -> created as active and started automatically
        let autoSub = try await runtime.spawnSubtask(
            SubtaskSpawnRequest(parentTaskId: parent.id, title: "Auto Subtask", milestones: ["M1"], autoStart: true, initialPrompt: "go"),
            dispatchModeOverride: .auto
        )
        #expect(autoSub.started == true)
        #expect(autoSub.task.status == .active)

        // 3. Inbox Auto-Wake: idle parent -> dispatches via `prompt`
        let wake = InboxWakeCoordinator(env: env, runtime: runtime, debounceOverrideMs: 40, maxAutoWakesOverride: 2)
        let msg1 = try env.tasks.sendInbox(toTaskId: parent.id, fromTaskId: autoSub.task.id, kind: .milestone, summary: "Child done", ref: "c1")
        let scheduled1 = try await wake.handleInboxArrival(msg1)
        #expect(scheduled1 == true)
        #expect(try await wake.handleInboxArrival(msg1) == false)

        // Deduplicated ref must NOT schedule wake
        let dup = try env.tasks.sendInbox(toTaskId: parent.id, fromTaskId: autoSub.task.id, kind: .milestone, summary: "Child done v2", ref: "c1")
        #expect(try await wake.handleInboxArrival(dup) == false)

        try await waitUntil {
            await recorder.contains {
                if case .wakeDispatched(let tid, let mode, _, _, _) = $0 { return tid == parent.id && mode == "prompt" }
                return false
            }
        }

        // Wait for parent turn to finish
        let parentSession = try await runtime.session(for: parent.id)
        try await waitUntil { await parentSession.status == .idle }

        let replay = InboxWakeCoordinator(env: env, runtime: runtime)
        #expect(try await replay.handleInboxArrival(msg1) == false)

        // 4. Busy parent -> Inbox Auto-Wake routes to `follow_up`
        _ = try await parentSession.prompt("STAY_BUSY")
        try await waitUntil { await parentSession.status == .running }

        let msg2 = try env.tasks.sendInbox(toTaskId: parent.id, fromTaskId: autoSub.task.id, kind: .report, summary: "Urgent follow-up", ref: "c2")
        _ = try await wake.handleInboxArrival(msg2)
        try await waitUntil {
            await recorder.contains {
                if case .wakeDispatched(let tid, let mode, let count, _, _) = $0 { return tid == parent.id && mode == "follow_up" && count == 1 }
                return false
            }
        }

        // 5. Third wake within 1 hour exceeds limit=2 -> trips circuit breaker
        let msg3 = try env.tasks.sendInbox(toTaskId: parent.id, fromTaskId: autoSub.task.id, kind: .alert, summary: "Too frequent", ref: "c3", level: .error)
        _ = try await wake.handleInboxArrival(msg3)
        try await waitUntil {
            await recorder.contains {
                if case .wakeCircuitBreakerTripped(let tid, _, let limit) = $0 { return tid == parent.id && limit == 2 }
                return false
            }
        }

        await wake.cancelAll()
        await runtime.shutdownAll()
        listener.cancel()
    }
}

private actor BatchCollector {
    private var items: [CoalescedDeltaBatch] = []
    func append(_ batch: CoalescedDeltaBatch) { items.append(batch) }
    func all() -> [CoalescedDeltaBatch] { items }
}

private actor EventRecorder {
    private var events: [PiRuntimeEvent] = []
    func record(_ ev: PiRuntimeEvent) { events.append(ev) }
    func contains(_ predicate: (PiRuntimeEvent) -> Bool) -> Bool { events.contains(where: predicate) }
}

private func waitUntil(timeoutSeconds: Double = 5.0, condition: @escaping () async -> Bool) async throws {
    let deadline = Date().addingTimeInterval(timeoutSeconds)
    while Date() < deadline {
        if await condition() { return }
        try await Task.sleep(nanoseconds: 25_000_000)
    }
    throw PiTaskError.processError("Timed out waiting for async test condition.")
}
