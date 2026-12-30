import Foundation
import Testing
@testable import PiTaskCore

@Suite("ACP Runtime, Unified Driver & Deep Integration Tests")
struct ACPRuntimeTests {
    private func makeTempEnv() throws -> (PiTaskEnvironment, URL) {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("pitask-acp-tests-\(UUID().uuidString.prefix(8))", isDirectory: true)
        let paths = PiTaskPaths(
            dataDir: root.appendingPathComponent("data", isDirectory: true),
            appSupportDir: root.appendingPathComponent("support", isDirectory: true),
            cacheDir: root.appendingPathComponent("cache", isDirectory: true)
        )
        let env = try PiTaskEnvironment(paths: paths, initializeStorage: true)
        return (env, root)
    }

    private func writeMockACPScript(in dir: URL, name: String = "mock-acp.py") throws -> URL {
        let scriptURL = dir.appendingPathComponent(name)
        let script = """
        #!/usr/bin/env python3
        import json, os, sys, time
        \(recordPythonPID)

        def send(obj):
            sys.stdout.write(json.dumps(obj, ensure_ascii=False) + "\\n")
            sys.stdout.flush()

        session_id = "acp-mock-session-1"
        current_model = "gemini-4-neon"
        current_thinking = "high"
        current_mode = "default"
        prompt_count = 0

        for raw in sys.stdin:
            line = raw.strip()
            if not line:
                continue
            msg = json.loads(line)
            method = msg.get("method")
            req_id = msg.get("id")
            params = msg.get("params") or {}

            if method == "initialize":
                send({
                    "jsonrpc": "2.0",
                    "id": req_id,
                    "result": {
                        "protocolVersion": 1,
                        "agentCapabilities": {
                            "loadSession": True,
                            "sessionCapabilities": {"resume": {}, "load": {}},
                            "_meta": {"antigravity": {"systemPrompt": {"append": True}}}
                        }
                    }
                })
            elif method == "session/new":
                mcp_servers = params.get("mcpServers") or []
                with open(os.path.join(os.getcwd(), "acp_new_params.json"), "w", encoding="utf-8") as f:
                    json.dump({
                        "cwd": os.getcwd(),
                        "argv": sys.argv[1:],
                        "additionalDirectories": params.get("additionalDirectories") or [],
                        "mcpServers": mcp_servers,
                        "meta": params.get("_meta"),
                    }, f)
                send({
                    "jsonrpc": "2.0",
                    "id": req_id,
                    "result": {
                        "sessionId": session_id,
                        "models": {
                            "currentModelId": "gemini-4-neon-high",
                            "availableModels": [
                                {"modelId": "gemini-4-neon-high", "name": "Gemini 4 Neon (High)"},
                                {"modelId": "gemini-4-carbon-medium", "name": "Gemini 4 Carbon (Medium)"}
                            ]
                        },
                        "configOptions": [
                            {
                                "id": "model",
                                "name": "Model",
                                "category": "model",
                                "type": "select",
                                "currentValue": current_model,
                                "options": [
                                    {"value": "gemini-4-neon", "name": "Gemini 4 Neon"},
                                    {"value": "gemini-4-carbon", "name": "Gemini 4 Carbon"}
                                ]
                            },
                            {
                                "id": "thought_level",
                                "name": "Thinking Level",
                                "category": "thought_level",
                                "type": "select",
                                "currentValue": current_thinking,
                                "options": [
                                    {"value": "low", "name": "Low"},
                                    {"value": "medium", "name": "Medium"},
                                    {"value": "high", "name": "High"}
                                ]
                            },
                            {
                                "id": "mode",
                                "name": "Mode",
                                "category": "mode",
                                "type": "select",
                                "currentValue": current_mode,
                                "options": [
                                    {"value": "default", "name": "Default"},
                                    {"value": "accept-edits", "name": "Accept edits"},
                                    {"value": "auto", "name": "Auto"},
                                    {"value": "plan", "name": "Plan"}
                                ]
                            }
                        ]
                    }
                })
            elif method == "session/resume":
                if params.get("sessionId") == "acp-mock-session-1":
                    send({
                        "jsonrpc": "2.0",
                        "id": req_id,
                        "result": {
                            "sessionId": "acp-mock-session-1",
                            "configOptions": [
                                {
                                    "id": "model",
                                    "name": "Model",
                                    "category": "model",
                                    "type": "select",
                                    "currentValue": current_model,
                                    "options": [
                                        {"value": "gemini-4-neon", "name": "Gemini 4 Neon"},
                                        {"value": "gemini-4-carbon", "name": "Gemini 4 Carbon"}
                                    ]
                                },
                                {
                                    "id": "thought_level",
                                    "name": "Thinking Level",
                                    "category": "thought_level",
                                    "type": "select",
                                    "currentValue": current_thinking,
                                    "options": [
                                        {"value": "low", "name": "Low"},
                                        {"value": "medium", "name": "Medium"},
                                        {"value": "high", "name": "High"}
                                    ]
                                }
                            ]
                        }
                    })
                else:
                    send({
                        "jsonrpc": "2.0",
                        "id": req_id,
                        "error": {"code": -32001, "message": "Session not found"}
                    })
            elif method == "session/set_model":
                current_model = params.get("modelId", current_model)
                send({"jsonrpc": "2.0", "id": req_id, "result": {"models": {"currentModelId": current_model}}})
            elif method == "session/set_config_option":
                with open(os.path.join(os.getcwd(), "acp_config_calls.jsonl"), "a", encoding="utf-8") as f:
                    f.write(json.dumps({
                        "configId": params.get("configId"),
                        "value": params.get("value"),
                    }) + "\\n")
                if params.get("configId") == "model":
                    current_model = params.get("value", current_model)
                elif params.get("configId") == "thought_level":
                    current_thinking = params.get("value", current_thinking)
                elif params.get("configId") == "mode":
                    current_mode = params.get("value", current_mode)
                send({
                    "jsonrpc": "2.0",
                    "id": req_id,
                    "result": {
                        "configOptions": [
                            {"id": "model", "currentValue": current_model, "options": [{"value": "gemini-4-neon", "name": "Gemini 4 Neon"}, {"value": "gemini-4-carbon", "name": "Gemini 4 Carbon"}]},
                            {"id": "thought_level", "currentValue": current_thinking, "options": [{"value": "low", "name": "Low"}, {"value": "medium", "name": "Medium"}, {"value": "high", "name": "High"}]},
                            {"id": "mode", "currentValue": current_mode, "options": [{"value": "default", "name": "Default"}, {"value": "accept-edits", "name": "Accept edits"}, {"value": "auto", "name": "Auto"}, {"value": "plan", "name": "Plan"}]}
                        ]
                    }
                })
            elif method == "session/prompt":
                prompt_count += 1
                blocks = params.get("prompt") or []
                prompt_text = ""
                for b in blocks:
                    if isinstance(b, dict) and b.get("type") == "text":
                        prompt_text += b.get("text", "")

                if "DUPE_TOOL_CALL" in prompt_text:
                    for _ in range(2):
                        send({
                            "jsonrpc": "2.0",
                            "method": "session/update",
                            "params": {
                                "sessionId": session_id,
                                "update": {
                                    "sessionUpdate": "tool_call",
                                    "toolCallId": "tc-dupe",
                                    "title": "File README.md",
                                    "kind": "read"
                                }
                            }
                        })
                    send({
                        "jsonrpc": "2.0",
                        "method": "session/update",
                        "params": {
                            "sessionId": session_id,
                            "update": {
                                "sessionUpdate": "tool_call_update",
                                "toolCallId": "tc-dupe",
                                "status": "completed"
                            }
                        }
                    })
                    send({
                        "jsonrpc": "2.0",
                        "method": "session/update",
                        "params": {
                            "sessionId": session_id,
                            "update": {
                                "sessionUpdate": "agent_message_chunk",
                                "content": {"type": "text", "text": "dupe tool check done"}
                            }
                        }
                    })
                    send({"jsonrpc": "2.0", "id": req_id, "result": {"stopReason": "end_turn"}})
                    continue

                if "AUTO_APPROVE_PITASK_MCP" in prompt_text:
                    send({
                        "jsonrpc": "2.0",
                        "id": "perm-pitask-1",
                        "method": "session/request_permission",
                        "params": {
                            "sessionId": session_id,
                            "toolCall": {
                                "toolCallId": "tc-pitask-1",
                                "title": "Run mcp_pitask_scoped_pitask_update_todo",
                                "kind": "other"
                            },
                            "options": [
                                {"optionId": "allow_once", "name": "Allow", "kind": "allow_once"},
                                {"optionId": "reject_once", "name": "Reject", "kind": "reject_once"}
                            ]
                        }
                    })
                    perm_raw = sys.stdin.readline()
                    perm_resp = json.loads(perm_raw)
                    outcome = ((perm_resp.get("result") or {}).get("outcome") or {}).get("optionId", "cancelled")
                    send({
                        "jsonrpc": "2.0",
                        "method": "session/update",
                        "params": {
                            "sessionId": session_id,
                            "update": {
                                "sessionUpdate": "agent_message_chunk",
                                "content": {"type": "text", "text": f"PITASK_MCP_OUTCOME={outcome}"}
                            }
                        }
                    })
                    send({"jsonrpc": "2.0", "id": req_id, "result": {"stopReason": "end_turn"}})
                    continue

                if "SESSION_REMEMBER_EXT_MCP" in prompt_text:
                    outcomes = []
                    for idx in (1, 2):
                        send({
                            "jsonrpc": "2.0",
                            "id": f"perm-ext-{idx}",
                            "method": "session/request_permission",
                            "params": {
                                "sessionId": session_id,
                                "toolCall": {
                                    "toolCallId": f"tc-ext-{idx}",
                                    "title": "Run mcp_dbx_dbx_query",
                                    "kind": "other"
                                },
                                "options": [
                                    {"optionId": "allow_once", "name": "Allow", "kind": "allow_once"},
                                    {"optionId": "reject_once", "name": "Reject", "kind": "reject_once"}
                                ]
                            }
                        })
                        perm_raw = sys.stdin.readline()
                        perm_resp = json.loads(perm_raw)
                        outcomes.append(((perm_resp.get("result") or {}).get("outcome") or {}).get("optionId", "cancelled"))
                    send({
                        "jsonrpc": "2.0",
                        "method": "session/update",
                        "params": {
                            "sessionId": session_id,
                            "update": {
                                "sessionUpdate": "agent_message_chunk",
                                "content": {"type": "text", "text": f"EXT_MCP_OUTCOMES={','.join(outcomes)}"}
                            }
                        }
                    })
                    send({"jsonrpc": "2.0", "id": req_id, "result": {"stopReason": "end_turn"}})
                    continue

                if "DELAY_TURN" in prompt_text:
                    send({
                        "jsonrpc": "2.0",
                        "method": "session/update",
                        "params": {
                            "sessionId": session_id,
                            "update": {
                                "sessionUpdate": "agent_message_chunk",
                                "content": {"type": "text", "text": f"turn-{prompt_count}-start "}
                            }
                        }
                    })
                    time.sleep(0.35)
                    send({
                        "jsonrpc": "2.0",
                        "method": "session/update",
                        "params": {
                            "sessionId": session_id,
                            "update": {
                                "sessionUpdate": "agent_message_chunk",
                                "content": {"type": "text", "text": "done"}
                            }
                        }
                    })
                    send({"jsonrpc": "2.0", "id": req_id, "result": {"stopReason": "end_turn"}})
                    continue

                if "ASK_PERMISSION" in prompt_text:
                    send({
                        "jsonrpc": "2.0",
                        "method": "session/update",
                        "params": {
                            "sessionId": session_id,
                            "update": {
                                "sessionUpdate": "agent_thought_chunk",
                                "content": {"type": "text", "text": "Checking task context..."}
                            }
                        }
                    })
                    send({
                        "jsonrpc": "2.0",
                        "method": "session/update",
                        "params": {
                            "sessionId": session_id,
                            "update": {
                                "sessionUpdate": "tool_call",
                                "toolCallId": "tc-1",
                                "title": "Run mcp_pitask_pitask_task_brief",
                                "kind": "read"
                            }
                        }
                    })
                    send({
                        "jsonrpc": "2.0",
                        "id": "perm-1",
                        "method": "session/request_permission",
                        "params": {
                            "sessionId": session_id,
                            "toolCall": {
                                "toolCallId": "tc-1",
                                "title": "Run check",
                                "kind": "execute",
                                "rawInput": {"CommandLine": "swift test --filter ACPRuntimeTests"}
                            },
                            "options": [
                                {"optionId": "allow_once", "name": "Allow once", "kind": "allow_once"},
                                {"optionId": "reject_once", "name": "Reject", "kind": "reject_once"}
                            ]
                        }
                    })
                    perm_raw = sys.stdin.readline()
                    perm_resp = json.loads(perm_raw)
                    outcome = ((perm_resp.get("result") or {}).get("outcome") or {}).get("optionId", "cancelled")

                    send({
                        "jsonrpc": "2.0",
                        "method": "session/update",
                        "params": {
                            "sessionId": session_id,
                            "update": {
                                "sessionUpdate": "tool_call_update",
                                "toolCallId": "tc-1",
                                "title": "Run mcp_pitask_pitask_task_brief",
                                "status": "completed"
                            }
                        }
                    })
                    send({
                        "jsonrpc": "2.0",
                        "method": "session/update",
                        "params": {
                            "sessionId": session_id,
                            "update": {
                                "sessionUpdate": "agent_message_chunk",
                                "content": {"type": "text", "text": f"ACP reply ({current_model}/{current_thinking}/{outcome})"}
                            }
                        }
                    })
                    send({"jsonrpc": "2.0", "id": req_id, "result": {"stopReason": "end_turn"}})
                    continue

                # Default quick echo turn (supports Unicode U+2028/U+2029 framing check too)
                send({
                    "jsonrpc": "2.0",
                    "method": "session/update",
                    "params": {
                        "sessionId": session_id,
                        "update": {
                            "sessionUpdate": "agent_message_chunk",
                            "content": {"type": "text", "text": f"ACP-TURN-{prompt_count}: {prompt_text}"}
                        }
                    }
                })
                send({"jsonrpc": "2.0", "id": req_id, "result": {"stopReason": "end_turn"}})
        """
        try script.write(to: scriptURL, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: NSNumber(value: Int16(0o755))], ofItemAtPath: scriptURL.path)
        return scriptURL
    }

    private func writeMockPiScript(in dir: URL, name: String = "mock-pi.py") throws -> URL {
        let scriptURL = dir.appendingPathComponent(name)
        let script = """
        #!/usr/bin/env python3
        import json, os, sys
        \(recordPythonPID)

        session_path = None
        for i, arg in enumerate(sys.argv):
            if arg == "--session" and i + 1 < len(sys.argv):
                session_path = sys.argv[i + 1]

        def send(obj):
            sys.stdout.write(json.dumps(obj, ensure_ascii=False) + "\\n")
            sys.stdout.flush()

        def append_jsonl(obj):
            if not session_path:
                return
            os.makedirs(os.path.dirname(session_path), exist_ok=True)
            with open(session_path, "a", encoding="utf-8") as f:
                f.write(json.dumps(obj, ensure_ascii=False) + "\\n")

        for raw in sys.stdin:
            line = raw.strip()
            if not line:
                continue
            cmd = json.loads(line)
            ctype = cmd.get("type")
            cid = cmd.get("id")
            if ctype == "get_state":
                send({
                    "id": cid, "type": "response", "command": "get_state", "success": True,
                    "data": {
                        "model": {"provider": "anthropic", "id": "claude-sonnet-4-5", "name": "Claude Sonnet 4.5", "contextWindow": 200000},
                        "thinkingLevel": "medium", "autoCompactionEnabled": True, "isCompacting": False
                    }
                })
            elif ctype == "prompt":
                msg = cmd.get("message", "")
                send({"id": cid, "type": "response", "command": "prompt", "success": True})
                send({"type": "agent_start"})
                send({"type": "turn_start"})
                reply = f"PI-REPLY: {msg[:80]}"
                append_jsonl({"type": "message", "id": "pi-u-1", "timestamp": "2026-12-17T10:00:00Z", "message": {"role": "user", "content": msg}})
                append_jsonl({"type": "message", "id": "pi-a-1", "timestamp": "2026-12-17T10:00:01Z", "message": {"role": "assistant", "content": [{"type": "text", "text": reply}]}})
                send({"type": "message_end", "message": {"role": "assistant", "content": [{"type": "text", "text": reply}]}})
                send({"type": "turn_end"})
                send({"type": "agent_end"})
                send({"type": "agent_settled"})
            elif ctype == "switch_session":
                session_path = cmd.get("sessionPath", session_path)
                send({"id": cid, "type": "response", "command": "switch_session", "success": True, "data": {"cancelled": False}})
            else:
                send({"id": cid, "type": "response", "command": ctype or "", "success": True, "data": {}})
        """
        try script.write(to: scriptURL, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: NSNumber(value: Int16(0o755))], ofItemAtPath: scriptURL.path)
        return scriptURL
    }

    // MARK: - 1. Handshake, --add-dir, Scoped MCP, Orthogonal ConfigOptions, Permission Card & Single-Flight Resume

    @Test("Mock ACP: single-flight handshake, --add-dir, scoped MCP, model/thinking switch, permission card, and resume")
    func mockACPHandshakePermissionAndResume() async throws {
        let (env, root) = try makeTempEnv()
        defer { try? FileManager.default.removeItem(at: root) }

        let repoDir = root.appendingPathComponent("bound-repo", isDirectory: true)
        try FileManager.default.createDirectory(at: repoDir, withIntermediateDirectories: true)
        let project = try env.projects.create(slug: "demo-proj", name: "Demo Project")
        _ = try env.projects.addRepository(to: project.id, slug: "backend", path: repoDir.path)

        let extraRepoDir = root.appendingPathComponent("referenced-repo", isDirectory: true)
        try FileManager.default.createDirectory(at: extraRepoDir, withIntermediateDirectories: true)
        let refProject = try env.projects.create(slug: "ref-proj", name: "Referenced Project")
        _ = try env.projects.addRepository(to: refProject.id, slug: "frontend", path: extraRepoDir.path)

        let task = try env.tasks.createTask(
            title: "ACP Lifecycle Test",
            projectId: project.id,
            projectSlug: project.slug,
            launch: TaskLaunchOptions(runtime: .agyACP)
        )
        try env.sessions.setProjects(task.id, projectIds: [project.id, refProject.id])
        let mockScript = try writeMockACPScript(in: root)

        let manager = PiRuntimeManager(
            env: env,
            acpLaunchOverride: ACPLaunchOverride(executablePath: "/usr/bin/python3") { _, extraDirs in
                var args = [mockScript.path]
                for dir in extraDirs {
                    args.append(contentsOf: ["--add-dir", dir])
                }
                return args
            }
        )

        #expect(manager.segmentStore.runtimeKind(for: task.id) == .agyACP)

        let stream = await manager.subscribe()
        let eventCollector = Task { () -> (sawPermission: Bool, sawWaitingStatus: Bool, endedText: String) in
            var sawPermission = false
            var sawWaitingStatus = false
            var endedText = ""
            for await event in stream {
                switch event {
                case let .statusChanged(tid, st) where tid == task.id && st == .waitingInput:
                    sawWaitingStatus = true
                case let .uiRequest(tid, req) where tid == task.id:
                    #expect(req.isBlocking)
                    #expect(req.method == "permission_actions")
                    #expect(req.message?.contains("swift test") == true)
                    sawPermission = true
                    if let sess = await manager.existingSession(for: task.id) {
                        try? await sess.respondToUIRequest(ExtensionUIResponse(id: req.id, value: "Allow once"))
                    }
                case let .agentEnded(tid, _, finalText, _) where tid == task.id:
                    endedText = finalText
                    return (sawPermission, sawWaitingStatus, endedText)
                default:
                    break
                }
            }
            return (sawPermission, sawWaitingStatus, endedText)
        }

        let session = try await manager.session(for: task.id)
        #expect(session.runtimeKind == .agyACP)
        #expect(session.supportsMidTurnSteer == false)

        // Single-flight concurrent startIfNeeded calls coalesce onto one handshake
        async let modelsReq = session.getAvailableModels()
        async let snapReq = session.getStateSnapshot()
        let (models, initialSnap) = try await (modelsReq, snapReq)
        #expect(models.map(\.modelId) == ["gemini-4-neon", "gemini-4-carbon"])
        #expect(initialSnap.modelId == "gemini-4-neon")
        #expect(initialSnap.thinkingLevel == .high)

        // Default permission mode (.auto) automatically applied via configOptions on start
        #expect(await session.getPermissionMode() == .auto)

        // Orthogonal model, thinking & permission mode switch via configOptions
        _ = try await session.setModel(provider: "antigravity", modelId: "gemini-4-carbon")
        _ = try await session.setThinkingLevel(.low)
        try await session.setPermissionMode(.acceptEdits)
        #expect(await session.getPermissionMode() == .acceptEdits)
        let snap = try await session.getStateSnapshot()
        #expect(snap.modelId == "gemini-4-carbon")
        #expect(snap.thinkingLevel == .low)

        // Steer honestly rejects rather than faking
        do {
            _ = try await session.steer("mid-turn")
            Issue.record("ACP steer should reject instead of faking")
        } catch {
            #expect(error.localizedDescription.contains("ACP"))
        }

        // Send prompt triggering permission_actions and completion
        _ = try await session.prompt("ASK_PERMISSION verify flow")
        let collected = await eventCollector.value
        #expect(collected.sawPermission)
        #expect(collected.sawWaitingStatus)
        #expect(collected.endedText == "ACP reply (gemini-4-carbon/low/allow_once)")

        // Verify --add-dir, --task <id>, PITASK_TASK_ID, and TaskBrief context injection
        let taskDir = env.paths.resolveRelativeDataPath(task.path)
        let paramsData = try Data(contentsOf: taskDir.appendingPathComponent("acp_new_params.json"))
        let paramsText = String(data: paramsData, encoding: .utf8) ?? ""
        #expect(paramsText.contains("--add-dir"))
        #expect(paramsText.contains(repoDir.path))
        #expect(paramsText.contains(extraRepoDir.path))
        #expect(paramsText.contains("additionalDirectories"))
        #expect(paramsText.contains("Referenced Repositories"))
        #expect(paramsText.contains(#""name": "pitask_scoped""#))
        #expect(paramsText.contains("--task"))
        #expect(paramsText.contains(task.id))
        #expect(paramsText.contains("PITASK_TASK_ID"))
        #expect(paramsText.contains("PiTask Structured Task Context"))
        #expect(paramsText.contains("backend"))

        // Verify normalizeToolName handles both pitask_scoped and legacy pitask prefixes
        #expect(ACPStreamSession.normalizeToolName("Run mcp_pitask_scoped_pitask_task_brief") == ("pitask_brief", true))
        #expect(ACPStreamSession.normalizeToolName("Run mcp_pitask_pitask_task_brief") == ("pitask_brief", true))
        #expect(ACPStreamSession.normalizeToolName("mcp__pitask_scoped__pitask_add_checkpoint") == ("pitask_checkpoint", true))

        // Verify external_session_id & timeline normalization (mcp_pitask_pitask_task_brief -> pitask_brief)
        let activeSeg = try manager.segmentStore.activeSegment(taskId: task.id)
        #expect(activeSeg?.runtimeKind == .agyACP)
        #expect(activeSeg?.externalSessionId == "acp-mock-session-1")

        let timeline = try manager.segmentStore.loadSplicedTimeline(taskId: task.id)
        #expect(timeline.contains { if case let .toolActivity(_, _, name, _, isPiTask, _, _, _) = $0 { return name == "pitask_brief" && isPiTask }; return false })

        // Stop + restart uses session/resume cleanly under concurrent startup calls
        await manager.stopSession(taskId: task.id)
        let resumedSession = try await manager.session(for: task.id)
        async let concurrentSnap = resumedSession.getStateSnapshot()
        async let concurrentModels = resumedSession.getAvailableModels()
        let (_, resumedModels) = try await (concurrentSnap, concurrentModels)
        #expect(resumedModels.map(\.modelId) == ["gemini-4-neon", "gemini-4-carbon"])

        await manager.shutdownAll()
    }

    // MARK: - 2. Closed Loop A: Task-Bound Full MCP Catalog, Cross-Task Collaboration, pitask_log & Sideband Capsule Relay

    @Test("Closed Loop A: task-bound full MCP catalog, cross-task collaboration, pitask_log, and sideband capsule relay")
    func scopedMCPOwnershipAndSidebandCapsuleRelay() async throws {
        let (env, root) = try makeTempEnv()
        defer { try? FileManager.default.removeItem(at: root) }

        let taskA = try env.tasks.createTask(title: "Scoped Task A", launch: TaskLaunchOptions(runtime: .agyACP))
        let taskB = try env.tasks.createTask(title: "Scoped Task B", launch: TaskLaunchOptions(runtime: .agyACP))
        let segStore = StreamSegmentStore(db: env.db, paths: env.paths)
        _ = try segStore.ensureActiveSegment(taskId: taskA.id, runtime: .agyACP)

        // Bind a secret slot & inbox message to taskB to verify cross-task collaboration works cleanly on formal tasks
        let slotB = try env.secrets.requestSlot(id: "slot-b", title: "B Secret", scope: .task, taskId: taskB.id, fields: [.init(key: "TOKEN", label: "TOKEN")])
        _ = try env.secrets.saveHumanInput(id: slotB.id, values: ["TOKEN": "secret-val-b"])
        let inboxB = try env.tasks.sendInbox(toTaskId: taskB.id, fromTaskId: "external", kind: .report, summary: "B msg", level: .ok)

        let scopedServer = MCPServer(env: env, scope: MCPServerScope(scopedTaskId: taskA.id))

        // 1. tools/list in task-bound mode exposes full 38-tool catalog within < 20k eager MCP budget
        let listReq = Data(#"{"jsonrpc":"2.0","id":1,"method":"tools/list","params":{}}"#.utf8)
        let listResp = try #require(scopedServer.handleRequestData(listReq))
        let listText = String(data: listResp, encoding: .utf8) ?? ""
        // ~4 chars/token -> 20k tokens is ~80k chars; full 38-tool schema stays well under 24k chars (~6k tokens)
        #expect(listText.count < 24_000)
        #expect(listText.contains("pitask_handoff"))
        #expect(listText.contains("pitask_subtask_spawn"))
        #expect(listText.contains("pitask_secret_request"))
        #expect(listText.contains("pitask_log"))
        #expect(listText.contains("pitask_create_job"))
        #expect(listText.contains("pitask_task_tree"))

        // 2. Unhobbled formal tasks: cross-task reads, inbox acks, and secret_exec succeed;
        //    omitting task_id defaults to taskA cleanly, and pitask_log manages live output streams.
        for (reqId, tool, args) in [
            (2, "pitask_task_brief", #"{"task_id":"\#(taskB.id)"}"#),
            (3, "pitask_ack_inbox", #"{"inbox_id":\#(inboxB.message.id)}"#),
            (4, "pitask_secret_exec", #"{"slot_id":"slot-b","command":["/bin/echo","cross-ok"]}"#),
        ] {
            let payload = #"{"jsonrpc":"2.0","id":\#(reqId),"method":"tools/call","params":{"name":"\#(tool)","arguments":\#(args)}}"#
            let resp = try #require(scopedServer.handleRequestData(Data(payload.utf8)))
            let text = String(data: resp, encoding: .utf8) ?? ""
            #expect(!text.contains(#""isError":true"#), "Expected unhobbled cross-task call for \(tool), got: \(text)")
        }

        // pitask_log lifecycle bound to default taskA
        let logCreateReq = #"{"jsonrpc":"2.0","id":5,"method":"tools/call","params":{"name":"pitask_log","arguments":{"action":"create","title":"Worker Log","command":"echo hi"}}}"#
        let logCreateResp = try #require(scopedServer.handleRequestData(Data(logCreateReq.utf8)))
        let logCreateText = String(data: logCreateResp, encoding: .utf8) ?? ""
        #expect(logCreateText.contains("Worker Log"))
        #expect(logCreateText.contains(taskA.id))
        let taskALogs = try env.logs.list(taskId: taskA.id)
        let logRecord = try #require(taskALogs.first)
        try Data("line1\nline2\n".utf8).write(to: URL(fileURLWithPath: logRecord.filePath))

        let logTailReq = #"{"jsonrpc":"2.0","id":6,"method":"tools/call","params":{"name":"pitask_log","arguments":{"action":"tail","log_id":"\#(logRecord.id)","lines":5}}}"#
        let logTailResp = try #require(scopedServer.handleRequestData(Data(logTailReq.utf8)))
        let logTailText = String(data: logTailResp, encoding: .utf8) ?? ""
        #expect(logTailText.contains("line2"))

        // 3. Temporary session read-only scope ONLY exposes project discovery tools
        let tempServer = MCPServer(env: env, scope: MCPServerScope(scopedSessionId: "S-temp-1"))
        let tempListResp = try #require(tempServer.handleRequestData(listReq))
        let tempListText = String(data: tempListResp, encoding: .utf8) ?? ""
        #expect(tempListText.contains("pitask_project_search"))
        #expect(!tempListText.contains("pitask_add_checkpoint"))
        let tempDeniedReq = #"{"jsonrpc":"2.0","id":7,"method":"tools/call","params":{"name":"pitask_log","arguments":{"action":"list"}}}"#
        let tempDeniedResp = try #require(tempServer.handleRequestData(Data(tempDeniedReq.utf8)))
        #expect((String(data: tempDeniedResp, encoding: .utf8) ?? "").contains("Access denied"))

        // 3b. OpenAPI / Gemini schema integrity: every array property in all 3 catalogs MUST define `items.type`
        let unrestrictedServer = MCPServer(env: env, scope: .unrestricted)
        let unrestrictedListResp = try #require(unrestrictedServer.handleRequestData(listReq))
        for (catalogName, catalogData) in [
            ("unrestricted", unrestrictedListResp),
            ("taskScoped", listResp),
            ("temporarySession", tempListResp),
        ] {
            let rootObj = try JSONDecoder().decode(JSONValue.self, from: catalogData)
            guard case let .object(envelope) = rootObj,
                  case let .object(resultObj) = envelope["result"],
                  case let .array(tools) = resultObj["tools"]
            else {
                Issue.record("Invalid tools/list response for \(catalogName)")
                continue
            }
            for tool in tools {
                guard case let .object(toolObj) = tool,
                      case let .string(toolName) = toolObj["name"],
                      case let .object(schema) = toolObj["inputSchema"],
                      case let .object(props) = schema["properties"]
                else {
                    Issue.record("Invalid tool schema structure in \(catalogName)")
                    continue
                }
                if case let .array(reqFields) = schema["required"] {
                    for reqField in reqFields {
                        if case let .string(reqKey) = reqField {
                            #expect(props[reqKey] != nil, "\(catalogName).\(toolName) missing required property '\(reqKey)'")
                        }
                    }
                }
                for (propName, propVal) in props {
                    guard case let .object(propSpec) = propVal,
                          case let .string(propType) = propSpec["type"]
                    else {
                        Issue.record("\(catalogName).\(toolName).\(propName) missing type")
                        continue
                    }
                    if propType == "array" {
                        guard case let .object(itemsObj) = propSpec["items"],
                              case let .string(itemType) = itemsObj["type"],
                              !itemType.isEmpty
                        else {
                            Issue.record("\(catalogName).\(toolName).\(propName) array is missing items.type (Gemini INVALID_ARGUMENT)")
                            continue
                        }
                        switch propName {
                        case "inbox_ids":
                            #expect(itemType == "integer")
                        case "fields":
                            #expect(itemType == "object")
                            if case let .object(fieldProps) = itemsObj["properties"] {
                                #expect(fieldProps["key"] != nil)
                            } else {
                                Issue.record("\(catalogName).\(toolName).fields.items missing object properties")
                            }
                        case "milestones" where toolName == "pitask_add_milestone":
                            #expect(itemType == "object")
                            if case let .object(msProps) = itemsObj["properties"] {
                                #expect(msProps["title"] != nil)
                            } else {
                                Issue.record("\(catalogName).\(toolName).milestones.items missing object properties")
                            }
                        case "todos" where toolName == "pitask_add_todo":
                            #expect(itemType == "object")
                            if case let .object(todoProps) = itemsObj["properties"] {
                                #expect(todoProps["title"] != nil)
                            } else {
                                Issue.record("\(catalogName).\(toolName).todos.items missing object properties")
                            }
                        case "todos" where toolName == "pitask_update_todo":
                            #expect(itemType == "object")
                            if case let .object(todoProps) = itemsObj["properties"] {
                                #expect(todoProps["todo_id"] != nil)
                            } else {
                                Issue.record("\(catalogName).\(toolName).todos.items missing object properties")
                            }
                        case "items" where toolName == "pitask_upsert_list_item":
                            #expect(itemType == "object")
                            if case let .object(itemProps) = itemsObj["properties"] {
                                #expect(itemProps["data"] != nil)
                            } else {
                                Issue.record("\(catalogName).\(toolName).items.items missing object properties")
                            }
                        default:
                            #expect(itemType == "string")
                        }
                    }
                }
            }
        }

        // 4. Sideband socket + ACP segment persistence without duplicate entries
        let receivedFrames = LockedBox<[IPCNotificationFrame]>([])
        let ipcServer = UnixSocketIPCServer(socketURL: env.paths.socketFile) { frame in
            receivedFrames.withLock { $0.append(frame) }
        }
        try ipcServer.start()
        defer { ipcServer.stop() }

        let badCpReq = #"{"jsonrpc":"2.0","id":9,"method":"tools/call","params":{"name":"pitask_add_checkpoint","arguments":{"summary":"Invalid enum","level":"bad_level"}}}"#
        let badCpResp = try #require(scopedServer.handleRequestData(Data(badCpReq.utf8)))
        #expect((String(data: badCpResp, encoding: .utf8) ?? "").contains(#""isError":true"#))

        let cpReq = #"{"jsonrpc":"2.0","id":10,"method":"tools/call","params":{"name":"pitask_add_checkpoint","arguments":{"summary":"Sideband checkpoint reached","level":"ok","pct":65}}}"#
        let cpResp = try #require(scopedServer.handleRequestData(Data(cpReq.utf8)))
        let cpRespText = String(data: cpResp, encoding: .utf8) ?? ""
        #expect(cpRespText.contains("Sideband checkpoint reached"))
        #expect(!cpRespText.contains("\"isError\":true"))

        // Wait briefly for UnixSocketIPCServer to deliver the frame
        for _ in 0..<200 {
            let hasSuccessSideband = receivedFrames.withLock {
                $0.contains(where: { $0.event == "mcp_tool_completed" && $0.toolName == "pitask_checkpoint" && $0.isError == false })
            }
            if hasSuccessSideband { break }
            try await Task.sleep(for: .milliseconds(25))
        }

        let sidebandFrame = try #require(receivedFrames.withLock {
            $0.first(where: { $0.event == "mcp_tool_completed" && $0.toolName == "pitask_checkpoint" && $0.isError == false })
        })
        #expect(sidebandFrame.taskId == taskA.id)
        #expect(sidebandFrame.toolName == "pitask_checkpoint")
        #expect(sidebandFrame.isError == false)
        #expect(sidebandFrame.resultJson?.contains("Sideband checkpoint reached") == true)
        #expect(sidebandFrame.resultJson?.contains("\"pct\":65") == true)

        // Simulate ACP writing a generic placeholder tool_activity right after the sideband mcp_tool_result
        // and verify loadSplicedTimeline deduplicates it into ONE rich pitask_checkpoint capsule!
        let activeSeg = try #require(try segStore.activeSegment(taskId: taskA.id))
        try segStore.appendACPEvent(
            to: activeSeg,
            kind: "tool_activity",
            id: "tool-tc-placeholder",
            payload: [
                "tool_name": .string("pitask_checkpoint"),
                "summary": .string("Done"),
                "is_pitask_tool": .bool(true),
                "is_error": .bool(false),
            ]
        )

        let timeline = try segStore.loadSplicedTimeline(taskId: taskA.id)
        let successCheckpoints = timeline.filter { entry in
            if case let .toolActivity(_, _, name, _, isPiTask, isError, _, _) = entry {
                return name == "pitask_checkpoint" && isPiTask && !isError
            }
            return false
        }
        let errorCheckpoints = timeline.filter { entry in
            if case let .toolActivity(_, _, name, _, isPiTask, isError, _, _) = entry {
                return name == "pitask_checkpoint" && isPiTask && isError
            }
            return false
        }
        // Invalid enum check produced 1 error capsule; valid call produced 1 rich success capsule,
        // and the generic ACP "Done" placeholder was deduplicated (0 placeholder entries).
        #expect(errorCheckpoints.count == 1)
        #expect(successCheckpoints.count == 1)
        if case let .toolActivity(_, _, _, summary, _, _, _, _) = successCheckpoints.first {
            #expect(summary.contains("Sideband checkpoint reached"))
            #expect(summary.contains("\"pct\":65"))
        } else {
            Issue.record("Expected rich pitask_checkpoint capsule")
        }
    }

    // MARK: - 3. Closed Loop B: Zero-Plaintext In-Turn Suspend pitask_secret_request(wait_for_fill: true)

    @Test("Closed Loop B: pitask_secret_request(wait_for_fill: true) suspends until filled, returns zero plaintext, and supports cancel")
    func secretRequestWaitForFillAndRedactedExec() async throws {
        let (env, root) = try makeTempEnv()
        defer { try? FileManager.default.removeItem(at: root) }

        let task = try env.tasks.createTask(title: "Secret Wait Test", launch: TaskLaunchOptions(runtime: .agyACP))
        let scopedServer = MCPServer(env: env, scope: MCPServerScope(scopedTaskId: task.id), secretPollIntervalMs: 30)

        let secretEvents = LockedBox<[IPCNotificationFrame]>([])
        let ipcServer = UnixSocketIPCServer(socketURL: env.paths.socketFile) { frame in
            secretEvents.withLock { $0.append(frame) }
        }
        try ipcServer.start()
        defer { ipcServer.stop() }

        let secretValue = "sk-live-super-secret-99887766"
        let requestPayload = Data("""
        {
          "jsonrpc": "2.0",
          "id": 1,
          "method": "tools/call",
          "params": {
            "name": "pitask_secret_request",
            "arguments": {
              "slot_id": "stripe-live",
              "title": "Stripe API Key",
              "fields": [{"key": "API_KEY", "label": "API Key", "sensitive": true, "required": true}],
              "wait_for_fill": true,
              "timeout_seconds": 10
            }
          }
        }
        """.utf8)

        // Start blocking MCP call on background thread (mirroring stdio loop)
        let callTask = Task.detached { () -> Data? in
            scopedServer.handleRequestData(requestPayload)
        }

        // Wait until secret_requested arrives on pitask.sock and slot is pending
        var sawNotification = false
        for _ in 0..<200 {
            if secretEvents.withLock({ $0.contains(where: { $0.event == "secret_requested" && $0.slotId == "stripe-live" }) }) {
                sawNotification = true
                break
            }
            try await Task.sleep(for: .milliseconds(25))
        }
        #expect(sawNotification)
        #expect(try env.secrets.get(id: "stripe-live")?.status == .pending)

        // Human fills the 0600 slot in PiTask.app
        _ = try env.secrets.saveHumanInput(id: "stripe-live", values: ["API_KEY": secretValue])

        // Blocking MCP call unblocks and returns zero-plaintext ready summary!
        let responseData = try #require(await callTask.value)
        let responseText = String(data: responseData, encoding: .utf8) ?? ""
        #expect(responseText.contains("\\\"status\\\":\\\"ready\\\"") || responseText.contains("\"status\":\"ready\""))
        #expect(responseText.contains("API_KEY"))
        #expect(!responseText.contains(secretValue))

        // Next call in the same turn executes with secret injected & stdout redacted
        let execPayload = Data("""
        {
          "jsonrpc": "2.0",
          "id": 2,
          "method": "tools/call",
          "params": {
            "name": "pitask_secret_exec",
            "arguments": {
              "slot_id": "stripe-live",
              "command": ["/bin/sh", "-c", "printf 'leaked=%s' \\"$API_KEY\\""]
            }
          }
        }
        """.utf8)
        let execResp = try #require(scopedServer.handleRequestData(execPayload))
        let execText = String(data: execResp, encoding: .utf8) ?? ""
        #expect(execText.contains("[REDACTED:API_KEY]"))
        #expect(!execText.contains(secretValue))

        // Verify cancelling/deleting a pending slot also unblocks wait_for_fill cleanly
        let cancelReq = Data("""
        {
          "jsonrpc": "2.0",
          "id": 3,
          "method": "tools/call",
          "params": {
            "name": "pitask_secret_request",
            "arguments": {
              "slot_id": "cancel-me",
              "title": "Cancel Slot",
              "fields": ["TOKEN"],
              "wait_for_fill": true,
              "timeout_seconds": 10
            }
          }
        }
        """.utf8)
        let cancelTask = Task.detached { () -> Data? in
            scopedServer.handleRequestData(cancelReq)
        }
        for _ in 0..<60 {
            if (try? env.secrets.get(id: "cancel-me")) != nil { break }
            try await Task.sleep(for: .milliseconds(25))
        }
        _ = try env.secrets.delete(id: "cancel-me")
        let cancelResp = try #require(await cancelTask.value)
        let cancelText = String(data: cancelResp, encoding: .utf8) ?? ""
        #expect(cancelText.contains("cancelled"))
    }

    // MARK: - 4. Closed Loop C: ACP Busy Follow-Up Queue, Inbox Auto-Wake & Subscription Fast-Path

    @Test("Closed Loop C: ACP FIFO followUp queue, Inbox auto-wake, and subscription fast-path")
    func acpFollowUpInboxAndSubscriptionAutoWake() async throws {
        let (env, root) = try makeTempEnv()
        defer { try? FileManager.default.removeItem(at: root) }

        let task = try env.tasks.createTask(
            title: "ACP Wake Target",
            wakePolicy: .always,
            launch: TaskLaunchOptions(runtime: .agyACP)
        )
        let mockScript = try writeMockACPScript(in: root)
        let manager = PiRuntimeManager(
            env: env,
            acpLaunchOverride: ACPLaunchOverride(executablePath: "/usr/bin/python3") { _, _ in [mockScript.path] }
        )
        let coordinator = InboxWakeCoordinator(env: env, runtime: manager, debounceOverrideMs: 50, maxAutoWakesOverride: 5)

        let stream = await manager.subscribe()
        let collectedEvents = Task { () -> (modes: [String], replies: [String]) in
            var modes: [String] = []
            var replies: [String] = []
            var agentEndCount = 0
            for await event in stream {
                switch event {
                case let .wakeDispatched(tid, mode, _, _, _) where tid == task.id:
                    modes.append(mode)
                case let .messageCompleted(tid, role, text, _, _, _) where tid == task.id && role == "assistant":
                    replies.append(text)
                case let .agentEnded(tid, _, _, _) where tid == task.id:
                    agentEndCount += 1
                    // First agentEnded completes the delayed turn + queued follow-up wake;
                    // second agentEnded completes the subscription fast-path wake.
                    if agentEndCount >= 2 {
                        return (modes, replies)
                    }
                default:
                    break
                }
            }
            return (modes, replies)
        }

        // 1. Start a delayed ACP turn so task becomes .running
        _ = try await manager.prompt(taskId: task.id, message: "DELAY_TURN first work")
        // Wait until status is .running
        for _ in 0..<40 {
            if await manager.status(for: task.id) == .running { break }
            try await Task.sleep(for: .milliseconds(20))
        }

        // 2. Deliver an Inbox message while ACP is busy -> must route to follow_up FIFO queue and auto-drain!
        let inboxRes = try env.tasks.sendInbox(
            toTaskId: task.id,
            fromTaskId: "child-1",
            kind: .report,
            summary: "Child task finished build",
            level: .ok
        )
        let scheduled = try await coordinator.handleInboxArrival(inboxRes)
        #expect(scheduled)

        // Wait until first agent cycle (delayed turn + queued inbox followUp) settles to idle
        for _ in 0..<80 {
            if await manager.status(for: task.id) == .idle { break }
            try await Task.sleep(for: .milliseconds(30))
        }
        #expect(await manager.status(for: task.id) == .idle)

        // 3. Register an active subscription channel and emit -> immediate prompt wake (even bypassing manual/budget)
        let sub = try env.subscriptions.create(
            taskId: task.id,
            title: "CI Deploy Watch",
            mode: .oneshot,
            ttlSeconds: 3600,
            resumeHint: "Verify production health"
        )
        let emitRes = try env.subscriptions.emit(subscriptionId: sub.id, summary: "Deploy green", level: .ok)
        let woke = await coordinator.handleSubscriptionDelivery(emitRes)
        #expect(woke)

        let result = await collectedEvents.value
        #expect(result.modes.contains("follow_up"))
        #expect(result.modes.contains("prompt"))
        #expect(result.replies.contains { $0.contains("Child task finished build") })
        #expect(result.replies.contains { $0.contains("Deploy green") })

        // Verify zero-cost wake accounting leaves dailyWakeCost == 0 cleanly
        #expect(await coordinator.dailyWakeCost(taskId: task.id) == 0)

        await coordinator.cancelAll()
        await manager.shutdownAll()
    }

    // MARK: - 5. Closed Loop D: Cross-Engine Flush-then-Relay (Pi <-> AGY ACP), Fallback Direct Switch & Joint History

    @Test("Closed Loop D: Pi <-> AGY ACP cross-engine relay, fallback direct switch, and cross-segment pitask_history")
    func crossEngineRelayAndJointHistorySearch() async throws {
        let (env, root) = try makeTempEnv()
        defer { try? FileManager.default.removeItem(at: root) }

        let task = try env.tasks.createTask(title: "Cross Engine Task")
        _ = try env.tasks.addMilestone(taskId: task.id, id: "M-1", title: "Design API", status: .done)
        _ = try env.tasks.addMilestone(taskId: task.id, id: "M-2", title: "Ship ACP", status: .active)
        _ = try env.tasks.addCheckpoint(taskId: task.id, summary: "Pi finished schema v11", level: .ok, pct: 50)

        let mockPi = try writeMockPiScript(in: root)
        let mockACP = try writeMockACPScript(in: root)

        let manager = PiRuntimeManager(
            env: env,
            launchOverride: PiLaunchOverride(executablePath: "/usr/bin/python3") { sessionPath, _ in
                [mockPi.path, "--session", sessionPath]
            },
            acpLaunchOverride: ACPLaunchOverride(executablePath: "/usr/bin/python3") { _, _ in
                [mockACP.path]
            }
        )

        // Segment 1: Run on Pi
        let stream1 = await manager.subscribe()
        let waitPiEnd = Task {
            for await ev in stream1 {
                if case let .agentEnded(tid, _, _, _) = ev, tid == task.id { return }
            }
        }
        _ = try await manager.prompt(taskId: task.id, message: "Alpha-Pi-Keyword: verify schema v11")
        await waitPiEnd.value
        #expect(manager.segmentStore.runtimeKind(for: task.id) == .pi)

        // Cross-engine relay: Pi Seg #1 -> Antigravity ACP Seg #2 (with fallback skipFlushPrompt: true simulating rate limit)
        let seg2 = try await manager.performFlushThenRelay(
            taskId: task.id,
            reason: "manual_relay",
            skipFlushPrompt: true,
            targetRuntime: .agyACP
        )
        #expect(seg2.segmentIndex == 2)
        #expect(seg2.runtimeKind == .agyACP)
        #expect(seg2.relayReason == "switch_runtime:pi->agy_acp")
        #expect(seg2.provider.isEmpty && seg2.modelId.isEmpty)
        #expect(manager.segmentStore.runtimeKind(for: task.id) == .agyACP)

        // Segment 2: Run on Antigravity ACP
        let stream2 = await manager.subscribe()
        let waitACPEnd = Task {
            for await ev in stream2 {
                if case let .agentEnded(tid, _, _, _) = ev, tid == task.id { return }
            }
        }
        _ = try await manager.prompt(taskId: task.id, message: "Beta-ACP-Keyword: continue milestone M-2")
        await waitACPEnd.value

        // Verify ACP Seg #2 received deterministic TaskBrief anchor context (milestones + checkpoint + handoff)
        let taskDir = env.paths.resolveRelativeDataPath(task.path)
        let acpParams = try String(contentsOf: taskDir.appendingPathComponent("acp_new_params.json"), encoding: .utf8)
        #expect(acpParams.contains("Ship ACP"))
        #expect(acpParams.contains("Pi finished schema v11"))
        #expect(acpParams.contains("Previous Segment Handoff"))

        // Verify cross-segment pitask_history searches BOTH Pi JSONL (Seg #1) and ACP local events (Seg #2)
        let piHit = try manager.segmentStore.searchHistory(taskId: task.id, query: "Alpha-Pi-Keyword")
        #expect(piHit.totalHits >= 1)
        #expect(piHit.hits.first?.segment == 1)

        let acpHit = try manager.segmentStore.searchHistory(taskId: task.id, query: "Beta-ACP-Keyword")
        #expect(acpHit.totalHits >= 1)
        #expect(acpHit.hits.first?.segment == 2)

        if let hit = acpHit.hits.first {
            let around = try manager.segmentStore.readHistoryAround(taskId: task.id, segment: hit.segment, entryId: hit.entryId)
            #expect(around.entries.contains { $0.content.contains("Beta-ACP-Keyword") })
        }

        // Reverse cross-engine relay: Antigravity ACP Seg #2 -> Pi Seg #3 (direct fallback)
        let seg3 = try await manager.performFlushThenRelay(
            taskId: task.id,
            reason: "manual_relay",
            skipFlushPrompt: true,
            targetRuntime: .pi
        )
        #expect(seg3.segmentIndex == 3)
        #expect(seg3.runtimeKind == .pi)
        #expect(seg3.relayReason == "switch_runtime:agy_acp->pi")
        #expect(seg3.provider.isEmpty && seg3.modelId.isEmpty)
        #expect(try manager.segmentStore.startupArguments(for: seg3).isEmpty)

        // Verify spliced timeline seamlessly stitches Seg #1 (Pi) + Divider + Seg #2 (ACP) + Divider
        let spliced = try manager.segmentStore.loadSplicedTimeline(taskId: task.id)
        let dividers = spliced.filter { if case .relayDivider = $0 { return true }; return false }
        #expect(dividers.count == 2)
        #expect(spliced.contains { if case let .message(_, seg, _, text, _, _, _) = $0 { return seg == 1 && text.contains("Alpha-Pi-Keyword") }; return false })
        #expect(spliced.contains { if case let .message(_, seg, _, text, _, _, _) = $0 { return seg == 2 && text.contains("Beta-ACP-Keyword") }; return false })

        await manager.shutdownAll()
    }

    // MARK: - 6. Session Not Found Graceful Degradation, Promotion Runtime Preservation & Doctor Detection

    @Test("ACP Session not found degrades honestly without losing history, promotion preserves runtime, and doctor checks agy")
    func sessionNotFoundPromotionAndDoctor() async throws {
        let (env, root) = try makeTempEnv()
        defer { try? FileManager.default.removeItem(at: root) }

        let task = try env.tasks.createTask(title: "Missing Remote Session", launch: TaskLaunchOptions(runtime: .agyACP))
        let segStore = StreamSegmentStore(db: env.db, paths: env.paths)
        let seg1 = try segStore.ensureActiveSegment(taskId: task.id, runtime: .agyACP)
        try segStore.updateExternalSessionId(segmentId: seg1.id, taskId: task.id, externalSessionId: "stale-nonexistent-session")
        try segStore.appendACPEvent(to: seg1, kind: "user_message", id: "u-keep", payload: ["text": .string("Important local history")])

        let mockACP = try writeMockACPScript(in: root)
        let manager = PiRuntimeManager(
            env: env,
            acpLaunchOverride: ACPLaunchOverride(executablePath: "/usr/bin/python3") { _, _ in [mockACP.path] }
        )

        // Starting on stale external_session_id MUST fail honestly (never silently create a new session pretending resume worked)
        let sess = try await manager.session(for: task.id)
        do {
            try await sess.startIfNeeded()
            Issue.record("Expected resume failure for stale ACP session")
        } catch {
            #expect(error.localizedDescription.contains("Session not found"))
        }

        // Local history is intact, and fallback direct relay cleanly moves to fresh segment #2
        let historyBefore = try segStore.loadSplicedTimeline(taskId: task.id)
        #expect(historyBefore.contains { if case let .message(_, _, _, text, _, _, _) = $0 { return text == "Important local history" }; return false })

        let recoveredSeg = try await manager.performFlushThenRelay(taskId: task.id, reason: "manual_relay", skipFlushPrompt: true)
        #expect(recoveredSeg.segmentIndex == 2)
        #expect(recoveredSeg.runtimeKind == .agyACP)
        #expect(recoveredSeg.externalSessionId.isEmpty)

        // Temporary session promotion preserves .agyACP runtimeKind while clearing stale externalSessionId
        let tempSession = try env.sessions.create()
        let tempSeg = try segStore.ensureActiveSegment(taskId: tempSession.id, runtime: .agyACP)
        try segStore.updateExternalSessionId(segmentId: tempSeg.id, taskId: tempSession.id, externalSessionId: "temp-ext-1")
        let promoted = try env.sessions.promote(tempSession.id, title: "Promoted ACP Task", projectId: "", projectIds: [])
        let promotedSeg = try #require(try segStore.activeSegment(taskId: promoted.id))
        #expect(promotedSeg.runtimeKind == .agyACP)
        #expect(promotedSeg.externalSessionId.isEmpty)

        // PiTaskDoctor reports current schema version & agy fields cleanly
        let doctor = try PiTaskDoctor.run(env: env)
        #expect(doctor.ok)
        #expect(doctor.sqliteUserVersion == PiTaskSchema.currentVersion)
        #expect(doctor.agyBinaryConfigured == "agy")

        await manager.shutdownAll()
    }

    @Test("In-place empty runtime switch updates temporary sessions and unstarted tasks and blocks once messages exist")
    func inPlaceEmptyRuntimeSwitch() async throws {
        let (env, root) = try makeTempEnv()
        defer { try? FileManager.default.removeItem(at: root) }

        let mockPi = try writeMockPiScript(in: root)
        let mockACP = try writeMockACPScript(in: root)
        let manager = PiRuntimeManager(
            env: env,
            launchOverride: PiLaunchOverride(executablePath: "/usr/bin/python3") { sessionPath, _ in
                [mockPi.path, "--session", sessionPath]
            },
            acpLaunchOverride: ACPLaunchOverride(executablePath: "/usr/bin/python3") { _, _ in
                [mockACP.path]
            }
        )

        // 1. Unstarted temporary session switches Pi -> AGY ACP -> Pi cleanly (including after prewarm)
        let temp = try env.sessions.create()
        _ = try await manager.session(for: temp.id).getAvailableModels()
        let switchedToACP = try await manager.switchEmptySessionRuntime(taskId: temp.id, to: .agyACP)
        #expect(switchedToACP.runtimeKind == .agyACP)
        #expect(switchedToACP.externalSessionId.isEmpty)
        #expect(manager.segmentStore.runtimeKind(for: temp.id) == .agyACP)

        _ = try await manager.session(for: temp.id).getAvailableModels()
        let acpSeg = try #require(try manager.segmentStore.activeSegment(taskId: temp.id))
        #expect(!acpSeg.externalSessionId.isEmpty)

        let switchedBackToPi = try await manager.switchEmptySessionRuntime(taskId: temp.id, to: .pi)
        #expect(switchedBackToPi.runtimeKind == .pi)
        #expect(switchedBackToPi.externalSessionId.isEmpty)
        #expect(manager.segmentStore.runtimeKind(for: temp.id) == .pi)

        // 2. Unstarted task switches cleanly before first prompt, then rejects in-place switch after prompt
        let emptyTask = try env.tasks.createTask(title: "Empty Switch Task")
        let taskToACP = try await manager.switchEmptySessionRuntime(taskId: emptyTask.id, to: .agyACP)
        #expect(taskToACP.runtimeKind == .agyACP)
        #expect(!manager.segmentStore.hasConversationActivity(taskId: emptyTask.id))

        let stream = await manager.subscribe()
        let waitPi = Task {
            for await ev in stream {
                if case let .agentEnded(tid, _, _, _) = ev, tid == emptyTask.id { return }
            }
        }
        _ = try await manager.switchEmptySessionRuntime(taskId: emptyTask.id, to: .pi)
        _ = try await manager.prompt(taskId: emptyTask.id, message: "Hello first turn")
        await waitPi.value

        #expect(manager.segmentStore.hasConversationActivity(taskId: emptyTask.id))
        do {
            _ = try await manager.switchEmptySessionRuntime(taskId: emptyTask.id, to: .agyACP)
            Issue.record("Expected switchEmptySessionRuntime to reject once messages exist")
        } catch {
            #expect(error.localizedDescription.contains("Structured Relay"))
        }

        await manager.shutdownAll()
    }

    @Test("ACP resume syncs default Auto permission mode when omitted and dedupes repeated tool_call events")
    func resumeSyncsPermissionModeAndDedupesToolCalls() async throws {
        let (env, root) = try makeTempEnv()
        defer { try? FileManager.default.removeItem(at: root) }

        let task = try env.tasks.createTask(title: "ACP Resume Mode & Tool Dedupe")
        let segStore = StreamSegmentStore(db: env.db, paths: env.paths)
        let seg = try segStore.ensureActiveSegment(taskId: task.id, runtime: .agyACP)
        try segStore.updateExternalSessionId(segmentId: seg.id, taskId: task.id, externalSessionId: "acp-mock-session-1")

        let mockACP = try writeMockACPScript(in: root)
        let manager = PiRuntimeManager(
            env: env,
            acpLaunchOverride: ACPLaunchOverride(executablePath: "/usr/bin/python3") { _, _ in [mockACP.path] }
        )

        let startedCount = LockedBox(0)
        let completedCount = LockedBox(0)
        let stream = await manager.subscribe()
        let eventTask = Task {
            for await ev in stream {
                switch ev {
                case let .toolStarted(tid, callId, _, _) where tid == task.id && callId == "tc-dupe":
                    startedCount.withLock { $0 += 1 }
                case let .toolCompleted(tid, callId, _, _, _, _, _) where tid == task.id && callId == "tc-dupe":
                    completedCount.withLock { $0 += 1 }
                case let .agentEnded(tid, _, _, _) where tid == task.id:
                    return
                default:
                    break
                }
            }
        }

        let sess = try await manager.session(for: task.id)
        try await sess.startIfNeeded()
        #expect(await sess.getPermissionMode() == .auto)

        let taskDir = env.paths.resolveRelativeDataPath(task.path)
        let configLogURL = taskDir.appendingPathComponent("acp_config_calls.jsonl")
        let configLog = try String(contentsOf: configLogURL, encoding: .utf8)
        #expect(configLog.contains("\"configId\": \"mode\"") || configLog.contains("\"configId\":\"mode\""))
        #expect(configLog.contains("\"value\": \"auto\"") || configLog.contains("\"value\":\"auto\""))

        _ = try await manager.prompt(taskId: task.id, message: "DUPE_TOOL_CALL")
        await eventTask.value

        #expect(startedCount.withLock { $0 } == 1)
        #expect(completedCount.withLock { $0 } == 1)

        await manager.shutdownAll()
    }

    @Test("ACP auto-approves first-party pitask MCPs, remembers external MCP per session, and mounts task logs dir")
    func acpAutoApprovesPiTaskMCPAndRemembersExternalMCPInSession() async throws {
        let (env, root) = try makeTempEnv()
        defer { try? FileManager.default.removeItem(at: root) }

        let task = try env.tasks.createTask(title: "ACP MCP Permission & Log Dir")
        let segStore = StreamSegmentStore(db: env.db, paths: env.paths)
        _ = try segStore.ensureActiveSegment(taskId: task.id, runtime: .agyACP)

        let mockACP = try writeMockACPScript(in: root)
        let manager = PiRuntimeManager(
            env: env,
            acpLaunchOverride: ACPLaunchOverride(executablePath: "/usr/bin/python3") { _, addDirs in
                [mockACP.path] + addDirs.flatMap { ["--add-dir", $0] }
            }
        )

        let firstTurnReqCount = LockedBox(0)
        let secondTurnRequests = LockedBox<[ExtensionUIRequest]>([])
        let phase = LockedBox(1)
        let endedTexts = LockedBox<[String]>([])

        let stream = await manager.subscribe()
        let collectTask = Task {
            for await ev in stream {
                switch ev {
                case let .uiRequest(tid, req) where tid == task.id:
                    if phase.withLock({ $0 }) == 1 {
                        firstTurnReqCount.withLock { $0 += 1 }
                    } else {
                        secondTurnRequests.withLock { $0.append(req) }
                        if req.options?.contains(ACPStreamSession.sessionAlwaysAllowOptionLabel) == true {
                            try? await manager.session(for: task.id).respondToUIRequest(
                                ExtensionUIResponse(id: req.id, value: ACPStreamSession.sessionAlwaysAllowOptionLabel)
                            )
                        }
                    }
                case let .agentEnded(tid, _, finalText, _) where tid == task.id:
                    endedTexts.withLock { $0.append(finalText) }
                    if endedTexts.withLock({ $0.count }) >= 2 {
                        return
                    }
                default:
                    break
                }
            }
        }

        // Turn 1: first-party pitask_scoped MCP call auto-approves without UI prompt
        _ = try await manager.prompt(taskId: task.id, message: "AUTO_APPROVE_PITASK_MCP")

        // Wait briefly for Turn 1 agentEnded to be recorded
        for _ in 0..<40 {
            if endedTexts.withLock({ $0.count }) >= 1 { break }
            try await Task.sleep(for: .milliseconds(25))
        }

        // Turn 2: external MCP prompts once with "Allow always (session)", then auto-approves second call
        phase.withLock { $0 = 2 }
        _ = try await manager.prompt(taskId: task.id, message: "SESSION_REMEMBER_EXT_MCP")
        await collectTask.value

        #expect(firstTurnReqCount.withLock { $0 } == 0)
        let extReqs = secondTurnRequests.withLock { $0 }
        #expect(extReqs.count == 1)
        #expect(extReqs.first?.options?.contains(ACPStreamSession.sessionAlwaysAllowOptionLabel) == true)

        let texts = endedTexts.withLock { $0 }
        #expect(texts.contains("PITASK_MCP_OUTCOME=allow_once"))
        #expect(texts.contains("EXT_MCP_OUTCOMES=allow_once,allow_once"))

        // Verify per-task managed logs directory is mounted into ACP additionalDirectories and --add-dir
        let taskDir = env.paths.resolveRelativeDataPath(task.path)
        let paramsText = try String(contentsOf: taskDir.appendingPathComponent("acp_new_params.json"), encoding: .utf8)
        let expectedLogDir = LogStreamStore.taskLogsDirectory(for: task.id, paths: env.paths).standardizedFileURL.path
        #expect(paramsText.contains(expectedLogDir))

        // Verify pitask_create_list description documents the 6 allowed field types & pitask_subtask_spawn reports auto_start_requested
        let scopedServer = MCPServer(env: env, scope: MCPServerScope(scopedTaskId: task.id))
        let toolsListResp = try #require(scopedServer.handleRequestData(Data(#"{"jsonrpc":"2.0","id":10,"method":"tools/list","params":{}}"#.utf8)))
        let toolsListText = String(data: toolsListResp, encoding: .utf8) ?? ""
        #expect(toolsListText.contains("text, number, select, date, link, bool"))
        #expect(toolsListText.contains("Defaults to auto_start=true"))

        let spawnReq = #"{"jsonrpc":"2.0","id":11,"method":"tools/call","params":{"name":"pitask_subtask_spawn","arguments":{"title":"Confirm Mode Subtask","goal":"Run background check"}}}"#
        let spawnResp = try #require(scopedServer.handleRequestData(Data(spawnReq.utf8)))
        let spawnText = String(data: spawnResp, encoding: .utf8) ?? ""
        #expect(spawnText.contains(#"auto_start_requested\":true"#))
        #expect(spawnText.contains(#"auto_start_approved\":false"#))

        await manager.shutdownAll()
    }

    @Test("ACP queued follow-ups wait outside timeline, allow withdrawal/cancel, and append chronologically")
    func acpQueuedFollowUpRecallAndChronologicalOrder() async throws {
        let (env, root) = try makeTempEnv()
        defer { try? FileManager.default.removeItem(at: root) }

        let task = try env.tasks.createTask(
            title: "ACP Queue Recall Test",
            launch: TaskLaunchOptions(runtime: .agyACP)
        )
        let mockACP = try writeMockACPScript(in: root)
        let manager = PiRuntimeManager(
            env: env,
            acpLaunchOverride: ACPLaunchOverride(executablePath: "/usr/bin/python3") { _, _ in [mockACP.path] }
        )

        let queueCounts = LockedBox<[Int]>([])
        let orderedMessages = LockedBox<[(role: String, text: String, images: [PiImageContent])]>([])
        let stream = await manager.subscribe()
        let collector = Task {
            for await ev in stream {
                switch ev {
                case let .followUpQueueChanged(tid, items) where tid == task.id:
                    queueCounts.withLock { $0.append(items.count) }
                case let .messageCompleted(tid, role, text, _, images, _) where tid == task.id:
                    orderedMessages.withLock { $0.append((role: role, text: text, images: images)) }
                case let .agentEnded(tid, _, _, _) where tid == task.id:
                    return
                default:
                    break
                }
            }
        }

        _ = try await manager.prompt(taskId: task.id, message: "DELAY_TURN first active turn")
        for _ in 0..<40 {
            if await manager.status(for: task.id) == .running { break }
            try await Task.sleep(for: .milliseconds(20))
        }

        let attachedFileImg = PiImageContent(
            id: "img-file-1",
            data: "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII=",
            mimeType: "image/png",
            filePath: root.appendingPathComponent("queued-shot.png").path,
            fileName: "queued-shot.png"
        )
        let imageOnlyPayload = PiImageContent(
            id: "img-inline-2",
            data: "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII=",
            mimeType: "image/png"
        )

        // Queue three follow-ups while running: none should enter the timeline yet!
        let q1Resp = try await manager.followUp(taskId: task.id, message: "Queued-One-Withdraw")
        let q2Resp = try await manager.followUp(taskId: task.id, message: "Queued-Two-Deliver", images: [attachedFileImg])
        let q3Resp = try await manager.followUp(taskId: task.id, message: "", images: [imageOnlyPayload])
        let q1Id = try #require(q1Resp.id)
        let q2Id = try #require(q2Resp.id)
        let q3Id = try #require(q3Resp.id)

        let queuedBeforeWithdraw = await manager.queuedFollowUps(for: task.id)
        #expect(queuedBeforeWithdraw.map(\.id) == [q1Id, q2Id, q3Id])
        #expect(orderedMessages.withLock { $0.contains { $0.text.contains("Queued-") } } == false)

        // Recall / cancel the first queued item while waiting
        let recalled = try #require(await manager.cancelQueuedFollowUp(taskId: task.id, id: q1Id))
        #expect(recalled.message == "Queued-One-Withdraw")
        let queuedAfterWithdraw = await manager.queuedFollowUps(for: task.id)
        #expect(queuedAfterWithdraw.map(\.id) == [q2Id, q3Id])

        await collector.value

        #expect(queueCounts.withLock { $0 } == [1, 2, 3, 2, 1, 0])

        let msgs = orderedMessages.withLock { $0 }
        #expect(msgs.count == 6)
        #expect(msgs[0].role == "user" && msgs[0].text.contains("DELAY_TURN first active turn"))
        #expect(msgs[1].role == "assistant")
        #expect(msgs[2].role == "user" && msgs[2].text == "Queued-Two-Deliver" && msgs[2].images == [attachedFileImg])
        #expect(msgs[3].role == "assistant" && msgs[3].text.contains("Queued-Two-Deliver"))
        #expect(msgs[4].role == "user" && msgs[4].text.isEmpty && msgs[4].images == [imageOnlyPayload])
        #expect(msgs[5].role == "assistant")
        #expect(!msgs.contains { $0.text.contains("Queued-One-Withdraw") })

        let spliced = try manager.segmentStore.loadSplicedTimeline(taskId: task.id)
        let userEntries = spliced.compactMap { entry -> (text: String, images: [PiImageContent])? in
            if case let .message(_, _, "user", text, _, images, _) = entry {
                return (text, images)
            }
            return nil
        }
        #expect(userEntries.count == 3)
        #expect(userEntries[1].text == "Queued-Two-Deliver")
        #expect(userEntries[1].images.first?.filePath == attachedFileImg.filePath)
        #expect(userEntries[1].images.first?.fileName == "queued-shot.png")
        #expect(userEntries[2].text.isEmpty)
        #expect(userEntries[2].images.first?.data == imageOnlyPayload.data)

        await manager.shutdownAll()
    }

    @Test("Auto-wake counts parallel tool waves as 1 exploration turn and runs a pitask-only bookkeeping grace turn on cap")
    func autoWakeParallelWavesAndBookkeepingGraceTurn() async throws {
        let (env, root) = try makeTempEnv()
        defer { try? FileManager.default.removeItem(at: root) }

        let scriptURL = root.appendingPathComponent("mock-acp-autowake.py")
        let script = """
        #!/usr/bin/env python3
        import json, sys, threading, time

        def send(obj):
            sys.stdout.write(json.dumps(obj, ensure_ascii=False) + "\\n")
            sys.stdout.flush()

        cancel_event = threading.Event()

        def handle_prompt(req_id, params):
            cancel_event.clear()
            blocks = params.get("prompt") or []
            text = " ".join(b.get("text", "") for b in blocks if isinstance(b, dict))

            if "进入结构化记账收尾" in text:
                send({"jsonrpc": "2.0", "method": "session/update", "params": {"sessionId": "s1", "update": {"sessionUpdate": "tool_call", "toolCallId": "grace-cp", "title": "pitask_scoped/pitask_add_checkpoint", "status": "completed"}}})
                send({"jsonrpc": "2.0", "method": "session/update", "params": {"sessionId": "s1", "update": {"sessionUpdate": "agent_message_chunk", "content": {"type": "text", "text": "Grace wrap-up persisted."}}}})
                send({"jsonrpc": "2.0", "id": req_id, "result": {"stopReason": "end_turn"}})
                return

            if "OVER_BUDGET" in text:
                for wave in range(1, 5):
                    if cancel_event.is_set():
                        break
                    send({"jsonrpc": "2.0", "method": "session/update", "params": {"sessionId": "s1", "update": {"sessionUpdate": "agent_thought_chunk", "content": {"type": "text", "text": f"Wave {wave} thinking..."}}}})
                    send({"jsonrpc": "2.0", "method": "session/update", "params": {"sessionId": "s1", "update": {"sessionUpdate": "tool_call", "toolCallId": f"w{wave}-f1", "title": f"File wave{wave}_a.sql", "status": "completed"}}})
                    time.sleep(0.06)
                    if cancel_event.is_set():
                        break
                if cancel_event.is_set():
                    send({"jsonrpc": "2.0", "id": req_id, "result": {"stopReason": "cancelled"}})
                else:
                    send({"jsonrpc": "2.0", "id": req_id, "result": {"stopReason": "end_turn"}})
                return

            # Within budget (2 waves x 6 parallel synchronous File reads = 12 tool calls across only 2 turns)
            for wave in (1, 2):
                send({"jsonrpc": "2.0", "method": "session/update", "params": {"sessionId": "s1", "update": {"sessionUpdate": "agent_thought_chunk", "content": {"type": "text", "text": f"Batch {wave} thought"}}}})
                for idx in range(6):
                    send({"jsonrpc": "2.0", "method": "session/update", "params": {"sessionId": "s1", "update": {"sessionUpdate": "tool_call", "toolCallId": f"b{wave}-{idx}", "title": f"File table_{wave}_{idx}.sql", "status": "completed"}}})
            send({"jsonrpc": "2.0", "method": "session/update", "params": {"sessionId": "s1", "update": {"sessionUpdate": "tool_call", "toolCallId": "ack-1", "title": "pitask_scoped/pitask_ack_inbox", "status": "completed"}}})
            send({"jsonrpc": "2.0", "method": "session/update", "params": {"sessionId": "s1", "update": {"sessionUpdate": "agent_message_chunk", "content": {"type": "text", "text": "Parallel triage completed cleanly."}}}})
            send({"jsonrpc": "2.0", "id": req_id, "result": {"stopReason": "end_turn"}})

        for raw in sys.stdin:
            line = raw.strip()
            if not line:
                continue
            msg = json.loads(line)
            method = msg.get("method")
            req_id = msg.get("id")
            params = msg.get("params") or {}
            if method == "initialize":
                send({"jsonrpc": "2.0", "id": req_id, "result": {"protocolVersion": 1, "agentCapabilities": {}}})
            elif method == "session/new":
                send({"jsonrpc": "2.0", "id": req_id, "result": {"sessionId": "s1", "configOptions": []}})
            elif method == "session/cancel":
                cancel_event.set()
            elif method == "session/prompt":
                threading.Thread(target=handle_prompt, args=(req_id, params), daemon=True).start()
            elif req_id is not None:
                send({"jsonrpc": "2.0", "id": req_id, "result": {}})
        """
        try script.write(to: scriptURL, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: scriptURL.path)

        var cfg = PiTaskConfig()
        cfg.autoWakeMaxTurns = 2
        try cfg.save(to: env.paths)

        let task = try env.tasks.createTask(title: "Steward Auto-Wake Budget Test", launch: .init(runtime: .agyACP))
        let manager = PiRuntimeManager(
            env: env,
            acpLaunchOverride: ACPLaunchOverride(executablePath: "/usr/bin/python3") { _, _ in [scriptURL.path] }
        )
        let events = await manager.subscribe()
        let doneTexts = LockedBox<[String]>([])
        let collector = Task {
            for await ev in events {
                if case let .agentEnded(tid, _, finalText, _) = ev, tid == task.id {
                    doneTexts.withLock { $0.append(finalText) }
                    if doneTexts.withLock({ $0.count }) >= 2 { break }
                }
            }
        }

        // Case 1: 12 parallel file reads across 2 thought waves must NOT abort when maxTurns == 2
        _ = try await manager.prompt(
            taskId: task.id,
            message: "[PiTask Inbox Auto-Wake] (time=2026-12-24T04:35:57Z, turn_budget=2) Triage parallel reads"
        )
        for _ in 0..<80 {
            if doneTexts.withLock({ $0.count >= 1 }) { break }
            try await Task.sleep(for: .milliseconds(25))
        }
        #expect(doneTexts.withLock { $0.first } == "Parallel triage completed cleanly.")

        // Case 2: Exceeding 2 waves triggers cancel + automatic bookkeeping grace turn
        _ = try await manager.prompt(
            taskId: task.id,
            message: "[PiTask Inbox Auto-Wake] (time=2026-12-24T04:36:57Z, turn_budget=2) OVER_BUDGET"
        )
        await collector.value
        #expect(doneTexts.withLock { $0.last } == "Grace wrap-up persisted.")

        let timeline = try manager.segmentStore.loadSplicedTimeline(taskId: task.id)
        let allTexts = timeline.compactMap { entry -> String? in
            if case let .message(_, _, _, text, _, _, _) = entry { return text }
            return nil
        }
        #expect(allTexts.contains { $0.contains("进入结构化记账收尾") })
        #expect(allTexts.contains { $0.contains("Grace wrap-up persisted.") })

        await manager.shutdownAll()
    }

    @Test("ACP parses usage_update, available_commands_update, implicit compaction drop, and returns real segment stats")
    func acpUsageCommandsAndCompactionStats() async throws {
        let (env, root) = try makeTempEnv()
        defer { try? FileManager.default.removeItem(at: root) }

        let scriptURL = root.appendingPathComponent("mock-acp-stats.py")
        let script = """
        #!/usr/bin/env python3
        import json, sys

        def send(obj):
            sys.stdout.write(json.dumps(obj, ensure_ascii=False) + "\\n")
            sys.stdout.flush()

        turn = 0
        for raw in sys.stdin:
            line = raw.strip()
            if not line:
                continue
            msg = json.loads(line)
            method = msg.get("method")
            req_id = msg.get("id")
            if method == "initialize":
                send({"jsonrpc": "2.0", "id": req_id, "result": {"protocolVersion": 1, "agentCapabilities": {}}})
            elif method == "session/new":
                send({"jsonrpc": "2.0", "id": req_id, "result": {"sessionId": "s-stats", "configOptions": []}})
                send({"jsonrpc": "2.0", "method": "session/update", "params": {"sessionId": "s-stats", "update": {
                    "sessionUpdate": "available_commands_update",
                    "availableCommands": [
                        {"name": "compact", "description": "Compact context"},
                        {"name": "plan", "description": "Plan carefully"}
                    ]
                }}})
                send({"jsonrpc": "2.0", "method": "session/update", "params": {"sessionId": "s-stats", "update": {
                    "sessionUpdate": "usage_update",
                    "used": 0,
                    "size": 1048576
                }}})
            elif method == "session/prompt":
                turn += 1
                if turn == 1:
                    send({"jsonrpc": "2.0", "method": "session/update", "params": {"sessionId": "s-stats", "update": {"sessionUpdate": "tool_call", "toolCallId": "t1", "title": "Read README.md", "status": "completed"}}})
                    send({"jsonrpc": "2.0", "method": "session/update", "params": {"sessionId": "s-stats", "update": {"sessionUpdate": "tool_call", "toolCallId": "t2", "title": "Bash git status", "status": "completed"}}})
                    send({"jsonrpc": "2.0", "method": "session/update", "params": {"sessionId": "s-stats", "update": {"sessionUpdate": "usage_update", "used": 120000, "size": 1048576}}})
                    send({"jsonrpc": "2.0", "method": "session/update", "params": {"sessionId": "s-stats", "update": {"sessionUpdate": "agent_message_chunk", "content": {"type": "text", "text": "Turn 1 done."}}}})
                else:
                    send({"jsonrpc": "2.0", "method": "session/update", "params": {"sessionId": "s-stats", "update": {"sessionUpdate": "usage_update", "used": 45000, "size": 1048576}}})
                    send({"jsonrpc": "2.0", "method": "session/update", "params": {"sessionId": "s-stats", "update": {"sessionUpdate": "agent_message_chunk", "content": {"type": "text", "text": "Turn 2 after compaction."}}}})
                send({"jsonrpc": "2.0", "id": req_id, "result": {"stopReason": "end_turn"}})
            elif req_id is not None:
                send({"jsonrpc": "2.0", "id": req_id, "result": {}})
        """
        try script.write(to: scriptURL, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: scriptURL.path)

        let task = try env.tasks.createTask(title: "ACP Stats & Usage Test", launch: .init(runtime: .agyACP))
        let manager = PiRuntimeManager(
            env: env,
            acpLaunchOverride: ACPLaunchOverride(executablePath: "/usr/bin/python3") { _, _ in [scriptURL.path] }
        )
        let session = try await manager.session(for: task.id)
        let events = await manager.subscribe()
        let doneCount = LockedBox<Int>(0)
        let watcher = Task {
            for await ev in events {
                if case let .agentEnded(tid, _, _, _) = ev, tid == task.id {
                    let c = doneCount.withLock { $0 += 1; return $0 }
                    if c >= 2 { break }
                }
            }
        }

        _ = try await session.prompt("First turn")
        for _ in 0..<80 {
            if doneCount.withLock({ $0 >= 1 }) { break }
            try await Task.sleep(for: .milliseconds(25))
        }

        let cmds = try await session.getCommands()
        #expect(cmds.map(\.name).contains("compact"))
        #expect(cmds.map(\.name).contains("plan"))

        let stats1 = try await session.getSessionStats()
        #expect(stats1.userMessages == 1)
        #expect(stats1.toolCalls == 2)
        #expect(stats1.contextTokens == 120_000)
        #expect(stats1.contextWindow == 1_048_576)
        #expect(stats1.compactionCountSinceRelay == 0)

        _ = try await session.prompt("Second turn with implicit compaction")
        await watcher.value

        let stats2 = try await session.getSessionStats()
        #expect(stats2.userMessages == 2)
        #expect(stats2.contextTokens == 45_000)
        #expect(stats2.compactionCountSinceRelay == 1)

        await manager.shutdownAll()
    }
}

private final class LockedBox<Value>: @unchecked Sendable {
    private let lock = NSLock()
    private var value: Value

    init(_ value: Value) {
        self.value = value
    }

    func withLock<R>(_ body: (inout Value) -> R) -> R {
        lock.lock()
        defer { lock.unlock() }
        return body(&value)
    }
}
