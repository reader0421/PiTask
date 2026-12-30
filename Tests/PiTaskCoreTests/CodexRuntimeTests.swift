import Foundation
import Testing
@testable import PiTaskCore

@Suite("Codex App Server Runtime & Multi-Engine Relay Tests")
struct CodexRuntimeTests {
    private func makeTempEnv() throws -> (PiTaskEnvironment, URL) {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("pitask-codex-tests-\(UUID().uuidString.prefix(8))", isDirectory: true)
        let paths = PiTaskPaths(
            dataDir: root.appendingPathComponent("data", isDirectory: true),
            appSupportDir: root.appendingPathComponent("support", isDirectory: true),
            cacheDir: root.appendingPathComponent("cache", isDirectory: true)
        )
        let env = try PiTaskEnvironment(paths: paths, initializeStorage: true)
        return (env, root)
    }

    private func writeMockCodexScript(in dir: URL, name: String = "mock-codex.py") throws -> URL {
        let scriptURL = dir.appendingPathComponent(name)
        let script = """
        #!/usr/bin/env python3
        import json, os, sys, threading, time
        \(recordPythonPID)

        write_lock = threading.Lock()
        state_lock = threading.Lock()

        def send(obj):
            with write_lock:
                sys.stdout.write(json.dumps(obj, ensure_ascii=False) + "\\n")
                sys.stdout.flush()

        thread_id = "codex-thread-1"
        turn_counter = 0
        server_req_counter = 100
        pending_server_responses = {}
        steer_events = {}
        interrupt_events = {}
        steered_texts = []

        def send_server_request(method, params):
            with state_lock:
                global server_req_counter
                server_req_counter += 1
                req_id = f"srv-{server_req_counter}"
                ev = threading.Event()
                pending_server_responses[req_id] = {"event": ev, "result": None, "error": None}
            send({
                "id": req_id,
                "method": method,
                "params": params,
            })
            ev.wait(timeout=10.0)
            with state_lock:
                entry = pending_server_responses.pop(req_id, {})
            return entry.get("result") or {}

        def run_turn(turn_id, prompt_text):
            send({
                "method": "turn/started",
                "params": {"threadId": thread_id, "turn": {"id": turn_id, "status": "inProgress", "items": []}}
            })

            if "EXEC_TOOLS_AND_USAGE" in prompt_text:
                send({
                    "method": "item/reasoning/summaryTextDelta",
                    "params": {"threadId": thread_id, "turnId": turn_id, "itemId": "rsn-1", "delta": "Checking workspace files..."}
                })
                send({
                    "method": "item/started",
                    "params": {
                        "threadId": thread_id,
                        "turnId": turn_id,
                        "item": {"id": "cmd-1", "type": "commandExecution", "command": "swift --version", "cwd": os.getcwd(), "status": "inProgress"}
                    }
                })
                send({
                    "method": "item/completed",
                    "params": {
                        "threadId": thread_id,
                        "turnId": turn_id,
                        "item": {"id": "cmd-1", "type": "commandExecution", "command": "swift --version", "cwd": os.getcwd(), "status": "completed", "exitCode": 0, "aggregatedOutput": "Apple Swift version 6.1"}
                    }
                })
                send({
                    "method": "item/started",
                    "params": {
                        "threadId": thread_id,
                        "turnId": turn_id,
                        "item": {"id": "fc-1", "type": "fileChange", "changes": [{"path": "README.md", "kind": "update"}], "status": "inProgress"}
                    }
                })
                send({
                    "method": "item/completed",
                    "params": {
                        "threadId": thread_id,
                        "turnId": turn_id,
                        "item": {"id": "fc-1", "type": "fileChange", "changes": [{"path": "README.md", "kind": "update"}], "status": "completed"}
                    }
                })
                send({
                    "method": "item/started",
                    "params": {
                        "threadId": thread_id,
                        "turnId": turn_id,
                        "item": {"id": "mcp-1", "type": "mcpToolCall", "server": "pitask_scoped", "tool": "pitask_task_brief", "status": "inProgress"}
                    }
                })
                send({
                    "method": "item/completed",
                    "params": {
                        "threadId": thread_id,
                        "turnId": turn_id,
                        "item": {"id": "mcp-1", "type": "mcpToolCall", "server": "pitask_scoped", "tool": "pitask_task_brief", "status": "completed", "result": {"ok": True}}
                    }
                })
                send({
                    "method": "item/agentMessage/delta",
                    "params": {"threadId": thread_id, "turnId": turn_id, "itemId": "msg-1", "delta": "Codex inspected "}
                })
                send({
                    "method": "item/agentMessage/delta",
                    "params": {"threadId": thread_id, "turnId": turn_id, "itemId": "msg-1", "delta": "and updated README."}
                })
                send({
                    "method": "thread/tokenUsage/updated",
                    "params": {
                        "threadId": thread_id,
                        "turnId": turn_id,
                        "tokenUsage": {
                            "total": {"inputTokens": 47797, "cachedInputTokens": 46897, "cacheWriteInputTokens": 0, "outputTokens": 250, "totalTokens": 48047},
                            "last": {"inputTokens": 47797, "cachedInputTokens": 46897, "cacheWriteInputTokens": 0, "outputTokens": 250, "totalTokens": 48047},
                            "modelContextWindow": 258400
                        }
                    }
                })
                send({
                    "method": "turn/completed",
                    "params": {"threadId": thread_id, "turn": {"id": turn_id, "status": "completed", "items": []}}
                })
                return

            if "EXEC_MULTI_USAGE_RESUME" in prompt_text:
                send({
                    "method": "thread/tokenUsage/updated",
                    "params": {
                        "threadId": thread_id,
                        "turnId": turn_id,
                        "tokenUsage": {
                            "total": {"inputTokens": 240000, "cachedInputTokens": 200000, "cacheWriteInputTokens": 0, "outputTokens": 10000, "totalTokens": 250000},
                            "last": {"inputTokens": 145000, "cachedInputTokens": 120000, "cacheWriteInputTokens": 0, "outputTokens": 5000, "totalTokens": 150000},
                            "modelContextWindow": 258400
                        }
                    }
                })
                send({
                    "method": "thread/tokenUsage/updated",
                    "params": {
                        "threadId": thread_id,
                        "turnId": turn_id,
                        "tokenUsage": {
                            "total": {"inputTokens": 295000, "cachedInputTokens": 250000, "cacheWriteInputTokens": 0, "outputTokens": 15000, "totalTokens": 310000},
                            "last": {"inputTokens": 55000, "cachedInputTokens": 50000, "cacheWriteInputTokens": 0, "outputTokens": 5000, "totalTokens": 60000},
                            "modelContextWindow": 258400
                        }
                    }
                })
                send({
                    "method": "item/agentMessage/delta",
                    "params": {"threadId": thread_id, "turnId": turn_id, "itemId": "msg-mu2", "delta": "Resumed turn complete."}
                })
                send({
                    "method": "turn/completed",
                    "params": {"threadId": thread_id, "turn": {"id": turn_id, "status": "completed", "items": []}}
                })
                return

            if "EXEC_MULTI_USAGE" in prompt_text:
                send({
                    "method": "thread/tokenUsage/updated",
                    "params": {
                        "threadId": thread_id,
                        "turnId": turn_id,
                        "tokenUsage": {
                            "total": {"inputTokens": 95000, "cachedInputTokens": 80000, "cacheWriteInputTokens": 0, "outputTokens": 5000, "totalTokens": 100000},
                            "last": {"inputTokens": 95000, "cachedInputTokens": 80000, "cacheWriteInputTokens": 0, "outputTokens": 5000, "totalTokens": 100000},
                            "modelContextWindow": 258400
                        }
                    }
                })
                send({
                    "method": "thread/tokenUsage/updated",
                    "params": {
                        "threadId": thread_id,
                        "turnId": turn_id,
                        "tokenUsage": {
                            "total": {"inputTokens": 240000, "cachedInputTokens": 200000, "cacheWriteInputTokens": 0, "outputTokens": 10000, "totalTokens": 250000},
                            "last": {"inputTokens": 145000, "cachedInputTokens": 120000, "cacheWriteInputTokens": 0, "outputTokens": 5000, "totalTokens": 150000},
                            "modelContextWindow": 258400
                        }
                    }
                })
                send({
                    "method": "item/agentMessage/delta",
                    "params": {"threadId": thread_id, "turnId": turn_id, "itemId": "msg-mu1", "delta": "Multi-request turn complete."}
                })
                send({
                    "method": "turn/completed",
                    "params": {"threadId": thread_id, "turn": {"id": turn_id, "status": "completed", "items": []}}
                })
                return

            if "EXEC_BROWSER_DIRECTIVE" in prompt_text:
                send({
                    "method": "item/started",
                    "params": {
                        "threadId": thread_id,
                        "turnId": turn_id,
                        "item": {"id": "js-1", "type": "mcpToolCall", "server": "js", "tool": "js", "status": "inProgress"}
                    }
                })
                send({
                    "method": "item/completed",
                    "params": {
                        "threadId": thread_id,
                        "turnId": turn_id,
                        "item": {
                            "id": "js-1",
                            "type": "mcpToolCall",
                            "server": "js",
                            "tool": "js",
                            "status": "completed",
                            "result": {
                                "_meta": {"codex/nodeReplExecutionDurationMs": 4361, "codex/toolSurface": {"app": {"appId": "org.pitask"}}},
                                "content": [{"type": "image", "data": "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII=", "mimeType": "image/png"}]
                            }
                        }
                    }
                })
                send({
                    "method": "item/agentMessage/delta",
                    "params": {"threadId": thread_id, "turnId": turn_id, "itemId": "msg-dir", "delta": '::browser-complete{title="已完成复核用量与工具卡片"}'}
                })
                send({
                    "method": "turn/completed",
                    "params": {"threadId": thread_id, "turn": {"id": turn_id, "status": "completed", "items": []}}
                })
                return

            if "WAIT_FOR_STEER" in prompt_text:
                ev = steer_events.get(turn_id)
                if ev:
                    ev.wait(timeout=8.0)
                reply = f"Steered ok: {', '.join(steered_texts)}"
                send({
                    "method": "item/agentMessage/delta",
                    "params": {"threadId": thread_id, "turnId": turn_id, "itemId": "msg-steer", "delta": reply}
                })
                send({
                    "method": "turn/completed",
                    "params": {"threadId": thread_id, "turn": {"id": turn_id, "status": "completed", "items": []}}
                })
                return

            if "WAIT_INTERRUPT" in prompt_text:
                ev = interrupt_events.get(turn_id)
                if ev:
                    ev.wait(timeout=8.0)
                send({
                    "method": "turn/completed",
                    "params": {"threadId": thread_id, "turn": {"id": turn_id, "status": "interrupted", "items": []}}
                })
                return

            if "TEST_APPROVALS" in prompt_text:
                cmd_res = send_server_request("item/commandExecution/requestApproval", {
                    "threadId": thread_id, "turnId": turn_id, "itemId": "appr-cmd-1",
                    "command": "rm -rf ./tmp-cache", "reason": "Clear build cache"
                })
                rule_cmd_res = send_server_request("item/commandExecution/requestApproval", {
                    "threadId": thread_id, "turnId": turn_id, "itemId": "appr-cmd-2",
                    "command": "my-cli status --json",
                    "reason": "Inspect status outside sandbox",
                    "proposedExecpolicyAmendment": ["my-cli", "status"]
                })
                fc_res = send_server_request("item/fileChange/requestApproval", {
                    "threadId": thread_id, "turnId": turn_id, "itemId": "appr-fc-1",
                    "reason": "Apply patch to app", "grantRoot": os.getcwd()
                })
                pitask_mcp_res = send_server_request("mcpServer/elicitation/request", {
                    "threadId": thread_id, "serverName": "pitask_scoped", "message": "Auto allow PiTask tool", "mode": "form"
                })
                ext_mcp_res = send_server_request("mcpServer/elicitation/request", {
                    "threadId": thread_id, "serverName": "external_db", "message": "Run external SQL?", "mode": "form"
                })
                user_res = send_server_request("item/tool/requestUserInput", {
                    "threadId": thread_id, "turnId": turn_id, "itemId": "ui-1",
                    "questions": [{
                        "id": "q1",
                        "header": "Target Mode",
                        "question": "Pick option",
                        "options": [{"label": "Option A", "description": "Fast"}, {"label": "Option B", "description": "Safe"}]
                    }]
                })
                rule_amend = (rule_cmd_res.get("decision") or {}).get("acceptWithExecpolicyAmendment", {}).get("execpolicy_amendment")
                summary = (
                    f"cmd={cmd_res.get('decision')}|"
                    f"rule={rule_amend}|"
                    f"fc={fc_res.get('decision')}|"
                    f"pitask={pitask_mcp_res.get('action')}|"
                    f"ext={ext_mcp_res.get('action')}|"
                    f"ans={user_res.get('answers', {}).get('q1', {}).get('answers', [])}"
                )
                send({
                    "method": "item/agentMessage/delta",
                    "params": {"threadId": thread_id, "turnId": turn_id, "itemId": "msg-appr", "delta": summary}
                })
                send({
                    "method": "turn/completed",
                    "params": {"threadId": thread_id, "turn": {"id": turn_id, "status": "completed", "items": []}}
                })
                return

            if "TEST_SCRATCH_APPROVAL" in prompt_text:
                s1 = send_server_request("item/commandExecution/requestApproval", {
                    "threadId": thread_id, "turnId": turn_id, "itemId": "scr-1",
                    "command": "/bin/zsh -lc \\"mkdir -p scratch/sub && cat > scratch/sub/run.py <<'PY'\\nprint('ok')\\nPY\\npython3 -B scratch/sub/run.py\\ndu -sh scratch\\""
                })
                s2 = send_server_request("item/commandExecution/requestApproval", {
                    "threadId": thread_id, "turnId": turn_id, "itemId": "scr-2",
                    "command": "python3 scratch/sub/run.py && git push origin dev"
                })
                summary = f"scratch={s1.get('decision')}|chained={s2.get('decision')}"
                send({
                    "method": "item/agentMessage/delta",
                    "params": {"threadId": thread_id, "turnId": turn_id, "itemId": "msg-scr", "delta": summary}
                })
                send({
                    "method": "turn/completed",
                    "params": {"threadId": thread_id, "turn": {"id": turn_id, "status": "completed", "items": []}}
                })
                return

            send({
                "method": "item/agentMessage/delta",
                "params": {"threadId": thread_id, "turnId": turn_id, "itemId": "msg-gen", "delta": f"CODEX-REPLY: {prompt_text[:120]}"}
            })
            send({
                "method": "turn/completed",
                "params": {"threadId": thread_id, "turn": {"id": turn_id, "status": "completed", "items": []}}
            })

        for raw in sys.stdin:
            line = raw.strip()
            if not line:
                continue
            msg = json.loads(line)
            method = msg.get("method")
            req_id = msg.get("id")
            params = msg.get("params") or {}

            # Response to an incoming server request
            if method is None and req_id is not None:
                with state_lock:
                    entry = pending_server_responses.get(req_id)
                    if entry is not None:
                        entry["result"] = msg.get("result")
                        entry["error"] = msg.get("error")
                        entry["event"].set()
                continue

            if method == "initialize":
                # Intentionally omit "jsonrpc" field just like real codex app-server
                send({
                    "id": req_id,
                    "result": {"userAgent": "codex-mock/0.172.0"}
                })
            elif method == "initialized":
                continue
            elif method == "model/list":
                send({
                    "id": req_id,
                    "result": {
                        "data": [
                            {
                                "id": "gpt-5.4",
                                "model": "gpt-5.4",
                                "displayName": "GPT-5.4",
                                "isDefault": True,
                                "hidden": False,
                                "supportedReasoningEfforts": [
                                    {"reasoningEffort": "low"},
                                    {"reasoningEffort": "medium"},
                                    {"reasoningEffort": "high"},
                                    {"reasoningEffort": "xhigh"}
                                ]
                            },
                            {
                                "id": "gpt-5.4-mini",
                                "model": "gpt-5.4-mini",
                                "displayName": "GPT-5.4 Mini",
                                "isDefault": False,
                                "hidden": False,
                                "supportedReasoningEfforts": [
                                    {"reasoningEffort": "low"},
                                    {"reasoningEffort": "medium"},
                                    {"reasoningEffort": "high"}
                                ]
                            }
                        ]
                    }
                })
            elif method == "thread/start":
                with open(os.path.join(os.getcwd(), "codex_start_params.json"), "w", encoding="utf-8") as f:
                    json.dump({"cwd": os.getcwd(), "argv": sys.argv[1:], "params": params}, f)
                chosen_model = params.get("model") or "gpt-5.4"
                send({
                    "id": req_id,
                    "result": {
                        "thread": {"id": thread_id},
                        "model": chosen_model,
                        "reasoningEffort": "medium"
                    }
                })
            elif method == "thread/resume":
                target_id = params.get("threadId")
                if target_id == thread_id:
                    with open(os.path.join(os.getcwd(), "codex_resume_params.json"), "w", encoding="utf-8") as f:
                        json.dump(params, f)
                    send({
                        "id": req_id,
                        "result": {
                            "thread": {"id": thread_id},
                            "model": "gpt-5.4",
                            "reasoningEffort": "medium"
                        }
                    })
                else:
                    send({
                        "id": req_id,
                        "error": {"code": -32001, "message": "Thread not found"}
                    })
            elif method == "turn/start":
                turn_counter += 1
                tid = f"turn-{turn_counter}"
                with open(os.path.join(os.getcwd(), "codex_turns.jsonl"), "a", encoding="utf-8") as f:
                    f.write(json.dumps({"turnId": tid, "params": params}) + "\\n")
                prompt_text = ""
                for inp in (params.get("input") or []):
                    if isinstance(inp, dict) and inp.get("type") == "text":
                        prompt_text += inp.get("text", "")
                steer_events[tid] = threading.Event()
                interrupt_events[tid] = threading.Event()
                send({
                    "id": req_id,
                    "result": {"turn": {"id": tid, "status": "inProgress", "items": []}}
                })
                threading.Thread(target=run_turn, args=(tid, prompt_text), daemon=True).start()
            elif method == "turn/steer":
                target_turn = params.get("expectedTurnId")
                steer_text = ""
                for inp in (params.get("input") or []):
                    if isinstance(inp, dict) and inp.get("type") == "text":
                        steer_text += inp.get("text", "")
                steered_texts.append(steer_text)
                with open(os.path.join(os.getcwd(), "codex_steer_calls.jsonl"), "a", encoding="utf-8") as f:
                    f.write(json.dumps(params) + "\\n")
                send({"id": req_id, "result": {"turnId": target_turn}})
                if target_turn in steer_events:
                    steer_events[target_turn].set()
            elif method == "turn/interrupt":
                target_turn = params.get("turnId")
                with open(os.path.join(os.getcwd(), "codex_interrupts.jsonl"), "a", encoding="utf-8") as f:
                    f.write(json.dumps(params) + "\\n")
                send({"id": req_id, "result": {}})
                if target_turn in interrupt_events:
                    interrupt_events[target_turn].set()
            elif method == "thread/compact/start":
                send({
                    "method": "thread/compacted",
                    "params": {"threadId": thread_id, "turnId": "turn-compact"}
                })
                send({"id": req_id, "result": {}})
            else:
                send({"id": req_id, "result": {}})
        """
        try script.write(to: scriptURL, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: NSNumber(value: Int16(0o755))], ofItemAtPath: scriptURL.path)
        return scriptURL
    }

    private func writeMockACPScript(in dir: URL, name: String = "mock-acp.py") throws -> URL {
        let scriptURL = dir.appendingPathComponent(name)
        let script = """
        #!/usr/bin/env python3
        import json, os, sys
        \(recordPythonPID)

        def send(obj):
            sys.stdout.write(json.dumps(obj, ensure_ascii=False) + "\\n")
            sys.stdout.flush()

        for raw in sys.stdin:
            line = raw.strip()
            if not line:
                continue
            msg = json.loads(line)
            method = msg.get("method")
            req_id = msg.get("id")
            params = msg.get("params") or {}
            if method == "initialize":
                send({"jsonrpc": "2.0", "id": req_id, "result": {"protocolVersion": 1, "agentCapabilities": {"sessionCapabilities": {"resume": {}}}}})
            elif method == "session/new":
                with open(os.path.join(os.getcwd(), "acp_new_params.json"), "w", encoding="utf-8") as f:
                    json.dump(params, f)
                send({"jsonrpc": "2.0", "id": req_id, "result": {"sessionId": "acp-session-1", "models": {"currentModelId": "gemini-4-neon", "availableModels": [{"modelId": "gemini-4-neon", "name": "Gemini 4 Neon"}]}}})
            elif method == "session/resume":
                if params.get("sessionId") == "acp-session-1":
                    send({"jsonrpc": "2.0", "id": req_id, "result": {"sessionId": "acp-session-1", "models": {"currentModelId": "gemini-4-neon", "availableModels": [{"modelId": "gemini-4-neon", "name": "Gemini 4 Neon"}]}}})
                else:
                    send({"jsonrpc": "2.0", "id": req_id, "error": {"code": -32001, "message": "Session not found"}})
            elif method == "session/prompt":
                send({"jsonrpc": "2.0", "method": "session/update", "params": {"sessionId": "acp-session-1", "update": {"sessionUpdate": "agent_message_chunk", "content": {"type": "text", "text": "ACP-RELAY-OK"}}}})
                send({"jsonrpc": "2.0", "id": req_id, "result": {"stopReason": "end_turn"}})
            else:
                send({"jsonrpc": "2.0", "id": req_id, "result": {}})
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
                append_jsonl({"type": "message", "id": "pi-u-1", "timestamp": "2026-12-18T10:00:00Z", "message": {"role": "user", "content": msg}})
                append_jsonl({"type": "message", "id": "pi-a-1", "timestamp": "2026-12-18T10:00:01Z", "message": {"role": "assistant", "content": [{"type": "text", "text": reply}]}})
                send({"type": "message_end", "message": {"role": "assistant", "content": [{"type": "text", "text": reply}]}})
                send({"type": "turn_end"})
                send({"type": "agent_end"})
                send({"type": "agent_settled"})
            else:
                send({"id": cid, "type": "response", "command": ctype or "", "success": True, "data": {}})
        """
        try script.write(to: scriptURL, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: NSNumber(value: Int16(0o755))], ofItemAtPath: scriptURL.path)
        return scriptURL
    }

    // MARK: - 1. Handshake, CLI -c MCP Injection, Sandbox WritableRoots, Streaming & Resume

    @Test("Codex: handshake, -c mcp_servers.pitask_scoped, writableRoots, tool items, usage, and thread/resume")
    func codexHandshakeMcpFlagsSandboxRootsAndResume() async throws {
        let (env, root) = try makeTempEnv()
        defer { try? FileManager.default.removeItem(at: root) }

        let repoDir = root.appendingPathComponent("bound-repo", isDirectory: true)
        try FileManager.default.createDirectory(at: repoDir, withIntermediateDirectories: true)
        let project = try env.projects.create(slug: "codex-proj", name: "Codex Project")
        _ = try env.projects.addRepository(to: project.id, slug: "backend", path: repoDir.path)

        let extraRepoDir = root.appendingPathComponent("ref-repo", isDirectory: true)
        try FileManager.default.createDirectory(at: extraRepoDir, withIntermediateDirectories: true)
        let refProject = try env.projects.create(slug: "ref-proj", name: "Ref Project")
        _ = try env.projects.addRepository(to: refProject.id, slug: "frontend", path: extraRepoDir.path)

        let mockCodex = try writeMockCodexScript(in: root)
        var cfg = try PiTaskConfig.load(from: env.paths)
        cfg.codexBinaryPath = mockCodex.path
        try cfg.save(to: env.paths)

        let task = try env.tasks.createTask(
            title: "Codex Lifecycle Test",
            projectId: project.id,
            projectSlug: project.slug,
            launch: TaskLaunchOptions(runtime: .codexAppServer)
        )
        try env.sessions.setProjects(task.id, projectIds: [refProject.id])

        let manager = PiRuntimeManager(env: env, pitaskBinPath: "/usr/local/bin/pitask")
        let session = try await manager.session(for: task.id)
        #expect(session.runtimeKind == .codexAppServer)
        #expect(session.supportsMidTurnSteer == true)

        async let modelsReq = session.getAvailableModels()
        async let snapReq = session.getStateSnapshot()
        let (models, snap) = try await (modelsReq, snapReq)
        #expect(models.map(\.modelId) == ["gpt-5.4", "gpt-5.4-mini"])
        #expect(snap.provider == "openai")
        #expect(snap.modelId == "gpt-5.4")

        _ = try await session.setModel(provider: "openai", modelId: "gpt-5.4-mini")
        _ = try await session.setThinkingLevel(.high)
        try await session.setPermissionMode(.acceptEdits)
        #expect(await session.getPermissionMode() == .acceptEdits)

        let stream = await manager.subscribe()
        let waitDone = Task { () -> (finalText: String, deltas: Int, sawToolCompleted: Bool) in
            var deltaCount = 0
            var sawTool = false
            for await ev in stream {
                switch ev {
                case let .deltaBatch(tid, batch) where tid == task.id:
                    if !batch.textDelta.isEmpty || !batch.thinkingDelta.isEmpty { deltaCount += 1 }
                case let .toolCompleted(tid, _, name, isPiTask, _, _, _) where tid == task.id:
                    if name == "pitask_brief" && isPiTask { sawTool = true }
                case let .agentEnded(tid, _, text, _) where tid == task.id:
                    return (text, deltaCount, sawTool)
                default:
                    break
                }
            }
            return ("", deltaCount, sawTool)
        }

        _ = try await session.prompt("EXEC_TOOLS_AND_USAGE verify codex tools")
        let result = await waitDone.value
        #expect(result.finalText == "Codex inspected and updated README.")
        #expect(result.deltas >= 1)
        #expect(result.sawToolCompleted)

        let taskDir = env.paths.resolveRelativeDataPath(task.path)
        let startJson = try String(contentsOf: taskDir.appendingPathComponent("codex_start_params.json"), encoding: .utf8)
        #expect(startJson.contains("app-server"))
        #expect(startJson.contains("--stdio"))
        #expect(startJson.contains("mcp_servers.pitask_scoped.command=\\\"/usr/local/bin/pitask\\\""))
        #expect(startJson.contains("mcp_servers.pitask_scoped.enabled=true"))
        #expect(startJson.contains("PITASK_TASK_ID"))
        #expect(startJson.contains("PITASK_RUNTIME=\\\"codex\\\""))
        #expect(startJson.contains("developerInstructions"))
        #expect(startJson.contains("Codex Project"))

        let turnsJson = try String(contentsOf: taskDir.appendingPathComponent("codex_turns.jsonl"), encoding: .utf8)
        #expect(turnsJson.contains("workspaceWrite"))
        #expect(turnsJson.contains(repoDir.path))
        #expect(turnsJson.contains(extraRepoDir.path))
        #expect(turnsJson.contains(LogStreamStore.taskLogsDirectory(for: task.id, paths: env.paths).path))
        #expect(turnsJson.contains("\"model\": \"gpt-5.4-mini\"") || turnsJson.contains("\"model\":\"gpt-5.4-mini\""))
        #expect(turnsJson.contains("\"effort\": \"high\"") || turnsJson.contains("\"effort\":\"high\""))

        let stats = try await session.getSessionStats()
        #expect(stats.contextTokens == 47_797)
        #expect(stats.contextWindow == 258_400)
        #expect(stats.inputTokens == 900)
        #expect(stats.cacheReadTokens == 46_897)
        #expect(stats.outputTokens == 250)
        #expect(stats.totalTokens == 48_047)
        #expect(stats.userMessages == 1)
        #expect(stats.toolCalls >= 3)

        let metrics = manager.segmentStore.sessionMetrics(taskId: task.id)
        #expect(metrics.total.cacheReadTokens == 46_897)
        #expect(metrics.total.inputTokens == 900)

        let activeSeg = try manager.segmentStore.activeSegment(taskId: task.id)
        #expect(activeSeg?.runtimeKind == .codexAppServer)
        #expect(activeSeg?.externalSessionId == "codex-thread-1")

        let timeline = try manager.segmentStore.loadSplicedTimeline(taskId: task.id)
        #expect(timeline.contains { if case let .toolActivity(_, _, name, _, isPiTask, _, _, _) = $0 { return name == "pitask_brief" && isPiTask }; return false })

        // Stop & restart uses thread/resume
        await manager.stopSession(taskId: task.id)
        let resumed = try await manager.session(for: task.id)
        try await resumed.startIfNeeded()
        #expect(FileManager.default.fileExists(atPath: taskDir.appendingPathComponent("codex_resume_params.json").path))

        await manager.shutdownAll()
    }

    // MARK: - 2. Mid-Turn Native turn/steer, FIFO followUp, turn/interrupt & thread/compact/start

    @Test("Codex: native turn/steer mid-turn, FIFO followUp, turn/interrupt, and thread/compact/start")
    func codexSteerFollowUpInterruptAndCompact() async throws {
        let (env, root) = try makeTempEnv()
        defer { try? FileManager.default.removeItem(at: root) }

        let task = try env.tasks.createTask(title: "Codex Steer & Compact", launch: TaskLaunchOptions(runtime: .codexAppServer))
        let mockCodex = try writeMockCodexScript(in: root)
        let manager = PiRuntimeManager(
            env: env,
            codexLaunchOverride: ACPLaunchOverride(executablePath: "/usr/bin/python3") { _, _ in [mockCodex.path] }
        )

        let stream1 = await manager.subscribe()
        let sawRunning = CodexLockedBox(false)
        let turnReplies = CodexLockedBox<[String]>([])
        let collectTask1 = Task {
            for await ev in stream1 {
                switch ev {
                case let .statusChanged(tid, st) where tid == task.id && st == .running:
                    sawRunning.withLock { $0 = true }
                case let .agentEnded(tid, _, finalText, _) where tid == task.id:
                    turnReplies.withLock { $0.append(finalText) }
                    return
                default:
                    break
                }
            }
        }

        _ = try await manager.prompt(taskId: task.id, message: "WAIT_FOR_STEER initial goal")
        for _ in 0..<80 {
            if sawRunning.withLock({ $0 }) { break }
            try await Task.sleep(for: .milliseconds(25))
        }
        let taskDir = env.paths.resolveRelativeDataPath(task.path)
        for _ in 0..<80 {
            if FileManager.default.fileExists(atPath: taskDir.appendingPathComponent("codex_turns.jsonl").path) { break }
            try await Task.sleep(for: .milliseconds(25))
        }

        // Queue follow-up while running AND steer mid-turn simultaneously
        _ = try await manager.followUp(taskId: task.id, message: "FOLLOW_UP_STEP after steer")
        _ = try await manager.steer(taskId: task.id, message: "Focus strictly on unit tests")

        await collectTask1.value
        let steerFile = try String(contentsOf: taskDir.appendingPathComponent("codex_steer_calls.jsonl"), encoding: .utf8)
        #expect(steerFile.contains("Focus strictly on unit tests"))
        let turnsAfterFollowUp = try String(contentsOf: taskDir.appendingPathComponent("codex_turns.jsonl"), encoding: .utf8)
        #expect(turnsAfterFollowUp.contains("FOLLOW_UP_STEP after steer"))

        // Trigger interrupt on a long wait turn
        let stream2 = await manager.subscribe()
        let waitInterruptEnd = Task {
            for await ev in stream2 {
                if case let .agentEnded(tid, _, _, _) = ev, tid == task.id { return }
            }
        }
        _ = try await manager.prompt(taskId: task.id, message: "WAIT_INTERRUPT wait here")
        try await Task.sleep(for: .milliseconds(80))
        let intSess = try await manager.session(for: task.id)
        _ = try await intSess.abort()
        await waitInterruptEnd.value
        #expect(FileManager.default.fileExists(atPath: taskDir.appendingPathComponent("codex_interrupts.jsonl").path))
        #expect(await manager.status(for: task.id) == .idle)

        // Compact context
        let compactSess = try await manager.session(for: task.id)
        _ = try await compactSess.compact()
        let spliced = try manager.segmentStore.loadSplicedTimeline(taskId: task.id)
        #expect(spliced.contains {
            if case .compactionDivider = $0 { return true }
            return false
        })

        await manager.shutdownAll()
    }

    // MARK: - 3. Approval Cards, MCP Elicitation Auto-Approve & requestUserInput

    @Test("Codex: command/file/external MCP approval cards, pitask_scoped auto-approve, and requestUserInput")
    func codexApprovalCardsAndMCPElicitation() async throws {
        let (env, root) = try makeTempEnv()
        defer { try? FileManager.default.removeItem(at: root) }

        let task = try env.tasks.createTask(title: "Codex Approvals Test", launch: TaskLaunchOptions(runtime: .codexAppServer))
        let mockCodex = try writeMockCodexScript(in: root)
        let manager = PiRuntimeManager(
            env: env,
            codexLaunchOverride: ACPLaunchOverride(executablePath: "/usr/bin/python3") { _, _ in [mockCodex.path] }
        )

        let session = try await manager.session(for: task.id)
        let uiTitles = CodexLockedBox<[String]>([])
        let stream = await manager.subscribe()
        let collector = Task { () -> String in
            for await ev in stream {
                switch ev {
                case let .uiRequest(tid, req) where tid == task.id:
                    let title = req.title ?? ""
                    uiTitles.withLock { $0.append(title) }
                    if title == "执行命令权限确认" {
                        let pickRule = (req.options ?? []).contains(CodexAppServerSession.persistentRuleOptionLabel)
                        let chosen = pickRule ? CodexAppServerSession.persistentRuleOptionLabel : "Allow once"
                        try? await session.respondToUIRequest(ExtensionUIResponse(id: req.id, value: chosen))
                    } else if title == "文件变更权限确认" {
                        try? await session.respondToUIRequest(ExtensionUIResponse(id: req.id, value: ACPStreamSession.sessionAlwaysAllowOptionLabel))
                    } else if title.contains("external_db") {
                        try? await session.respondToUIRequest(ExtensionUIResponse(id: req.id, value: "Decline"))
                    } else if title == "Codex 请求用户输入" {
                        try? await session.respondToUIRequest(ExtensionUIResponse(id: req.id, value: "Option A"))
                    }
                case let .agentEnded(tid, _, finalText, _) where tid == task.id:
                    return finalText
                default:
                    break
                }
            }
            return ""
        }

        _ = try await session.prompt("TEST_APPROVALS run flow")
        let finalText = await collector.value
        #expect(finalText == "cmd=accept|rule=['my-cli', 'status']|fc=acceptForSession|pitask=accept|ext=decline|ans=['Option A']")

        // Ensure pitask_scoped MCP elicitation NEVER emitted a confirmation card
        let titles = uiTitles.withLock { $0 }
        #expect(titles.contains("执行命令权限确认"))
        #expect(titles.contains("文件变更权限确认"))
        #expect(titles.contains("MCP 请求确认（external_db）"))
        #expect(titles.contains("Codex 请求用户输入"))
        #expect(!titles.contains { $0.contains("pitask_scoped") })

        await manager.shutdownAll()
    }

    // MARK: - 4. Thread Not Found Degradation, Multi-Engine Relay (Pi <-> Codex <-> ACP), Empty Switch & Doctor

    @Test("Codex: stale resume fails honestly, Pi<->Codex<->ACP relay works, empty switch works, and Doctor checks codex")
    func codexResumeNotFoundCrossEngineRelaySwitchAndDoctor() async throws {
        let (env, root) = try makeTempEnv()
        defer { try? FileManager.default.removeItem(at: root) }

        let mockPi = try writeMockPiScript(in: root)
        let mockACP = try writeMockACPScript(in: root)
        let mockCodex = try writeMockCodexScript(in: root)

        // 1. Stale threadId fails honestly while preserving local history, then direct fallback recovers
        let staleTask = try env.tasks.createTask(title: "Stale Codex Thread", launch: TaskLaunchOptions(runtime: .codexAppServer))
        let segStore = StreamSegmentStore(db: env.db, paths: env.paths)
        let staleSeg = try segStore.ensureActiveSegment(taskId: staleTask.id, runtime: .codexAppServer)
        try segStore.updateExternalSessionId(segmentId: staleSeg.id, taskId: staleTask.id, externalSessionId: "missing-thread-xyz")
        try segStore.appendACPEvent(
            to: staleSeg,
            kind: "user_message",
            id: "keep-msg-1",
            payload: ["text": .string("Local Codex history preserved")],
            eventType: "pitask_codex_event"
        )

        let manager = PiRuntimeManager(
            env: env,
            launchOverride: PiLaunchOverride(executablePath: "/usr/bin/python3") { sessionPath, _ in [mockPi.path, "--session", sessionPath] },
            acpLaunchOverride: ACPLaunchOverride(executablePath: "/usr/bin/python3") { _, _ in [mockACP.path] },
            codexLaunchOverride: ACPLaunchOverride(executablePath: "/usr/bin/python3") { _, _ in [mockCodex.path] }
        )

        let staleSess = try await manager.session(for: staleTask.id)
        do {
            try await staleSess.startIfNeeded()
            Issue.record("Expected stale Codex thread/resume to fail")
        } catch {
            #expect(error.localizedDescription.contains("Thread not found"))
        }

        let recoveredSeg = try await manager.performFlushThenRelay(taskId: staleTask.id, reason: "manual_relay", skipFlushPrompt: true)
        #expect(recoveredSeg.segmentIndex == 2)
        #expect(recoveredSeg.runtimeKind == .codexAppServer)
        #expect(recoveredSeg.externalSessionId.isEmpty)
        let preserved = try segStore.loadSplicedTimeline(taskId: staleTask.id)
        #expect(preserved.contains { if case let .message(_, _, _, text, _, _, _) = $0 { return text == "Local Codex history preserved" }; return false })

        // 1b. Temporary Codex session with stale/ephemeral threadId auto-recovers in-place (since temp sessions cannot relay) and preserves runtime on promotion
        let tempSession = try env.sessions.create()
        let tempSeg = try segStore.ensureActiveSegment(taskId: tempSession.id, runtime: .codexAppServer)
        try segStore.updateExternalSessionId(segmentId: tempSeg.id, taskId: tempSession.id, externalSessionId: "missing-temp-thread-xyz")
        try segStore.appendACPEvent(
            to: tempSeg,
            kind: "assistant_message",
            id: "temp-prior-1",
            payload: ["text": .string("Prior iOS orientation fix verified")],
            eventType: "pitask_codex_event"
        )
        let tempDriver = try await manager.session(for: tempSession.id)
        try await tempDriver.startIfNeeded()
        let refreshedTempSeg = try #require(try segStore.activeSegment(taskId: tempSession.id))
        #expect(!refreshedTempSeg.externalSessionId.isEmpty)
        #expect(refreshedTempSeg.externalSessionId != "missing-temp-thread-xyz")
        let promotedCodexTask = try #require(try await manager.closeTemporarySession(
            tempSession.id,
            action: .promote(title: "Promoted Codex Session", projectId: "", projectIds: [])
        ))
        #expect(promotedCodexTask.launch?.effectiveRuntime == .codexAppServer)

        // 2. 3-Engine Cross-Engine Relay: Pi (Seg 1) -> Codex (Seg 2) -> Antigravity ACP (Seg 3)
        let relayTask = try env.tasks.createTask(title: "Three Engine Relay Task")
        _ = try env.tasks.addCheckpoint(taskId: relayTask.id, summary: "Relay anchor checkpoint", level: .ok, pct: 40)

        let s1 = await manager.subscribe()
        let w1 = Task { for await ev in s1 { if case let .agentEnded(tid, _, _, _) = ev, tid == relayTask.id { return } } }
        _ = try await manager.prompt(taskId: relayTask.id, message: "Seg1-Pi-Term")
        await w1.value
        #expect(manager.segmentStore.runtimeKind(for: relayTask.id) == .pi)

        let seg2 = try await manager.performFlushThenRelay(taskId: relayTask.id, reason: "manual_relay", skipFlushPrompt: true, targetRuntime: .codexAppServer)
        #expect(seg2.segmentIndex == 2)
        #expect(seg2.runtimeKind == .codexAppServer)
        #expect(seg2.relayReason == "switch_runtime:pi->codex_app_server")

        let s2 = await manager.subscribe()
        let w2 = Task { for await ev in s2 { if case let .agentEnded(tid, _, _, _) = ev, tid == relayTask.id { return } } }
        _ = try await manager.prompt(taskId: relayTask.id, message: "Seg2-Codex-Term")
        await w2.value

        let relayTaskDir = env.paths.resolveRelativeDataPath(relayTask.path)
        let codexStart = try String(contentsOf: relayTaskDir.appendingPathComponent("codex_start_params.json"), encoding: .utf8)
        #expect(codexStart.contains("Relay anchor checkpoint"))

        let seg3 = try await manager.performFlushThenRelay(taskId: relayTask.id, reason: "manual_relay", skipFlushPrompt: true, targetRuntime: .agyACP)
        #expect(seg3.segmentIndex == 3)
        #expect(seg3.runtimeKind == .agyACP)
        #expect(seg3.relayReason == "switch_runtime:codex_app_server->agy_acp")

        let s3 = await manager.subscribe()
        let w3 = Task { for await ev in s3 { if case let .agentEnded(tid, _, _, _) = ev, tid == relayTask.id { return } } }
        _ = try await manager.prompt(taskId: relayTask.id, message: "Seg3-ACP-Term")
        await w3.value

        let hitPi = try manager.segmentStore.searchHistory(taskId: relayTask.id, query: "Seg1-Pi-Term")
        let hitCodex = try manager.segmentStore.searchHistory(taskId: relayTask.id, query: "Seg2-Codex-Term")
        #expect(hitPi.totalHits >= 1 && hitPi.hits.first?.segment == 1)
        #expect(hitCodex.totalHits >= 1 && hitCodex.hits.first?.segment == 2)

        let spliced = try manager.segmentStore.loadSplicedTimeline(taskId: relayTask.id)
        let dividerCount = spliced.filter { if case .relayDivider = $0 { return true }; return false }.count
        #expect(dividerCount == 2)

        // 3. Empty runtime switch to/from .codexAppServer & Temp promotion preservation
        let temp = try env.sessions.create()
        _ = try await manager.session(for: temp.id).getAvailableModels()
        let toCodex = try await manager.switchEmptySessionRuntime(taskId: temp.id, to: .codexAppServer)
        #expect(toCodex.runtimeKind == .codexAppServer)
        #expect(manager.segmentStore.runtimeKind(for: temp.id) == .codexAppServer)
        _ = try await manager.session(for: temp.id).getAvailableModels()
        let promoted = try env.sessions.promote(temp.id, title: "Promoted Codex Task", projectId: "", projectIds: [])
        let promotedSeg = try #require(try segStore.activeSegment(taskId: promoted.id))
        #expect(promotedSeg.runtimeKind == .codexAppServer)
        #expect(promotedSeg.externalSessionId.isEmpty)

        // 4. Sideband MCP relay works when active segment is Codex
        await manager.ingestSidebandMCPToolResult(
            taskId: relayTask.id,
            callId: "sb-codex-1",
            toolName: "mcp_pitask_scoped_pitask_add_checkpoint",
            isError: false,
            resultJson: "{\"ok\":true,\"id\":77}"
        )

        // 5. Doctor reports codexBinaryConfigured cleanly
        let doctor = try PiTaskDoctor.run(env: env)
        #expect(doctor.codexBinaryConfigured == "codex")

        await manager.shutdownAll()
    }

    // MARK: - 5. Actor Identity, Slug Resolution & Parallel Sideband Deduplication Regression

    @Test("Codex: actor identity uses codex prefix, MCP resolves project slug, and parallel pitask_list sideband dedupes")
    func actorIdentityProjectSlugAndParallelSidebandDedupe() async throws {
        let (env, root) = try makeTempEnv()
        defer { try? FileManager.default.removeItem(at: root) }

        let project = try env.projects.create(slug: "pitask", name: "PiTask Self")
        let codexTask = try env.tasks.createTask(
            title: "Slug & Actor Verification",
            projectId: project.id,
            projectSlug: project.slug,
            launch: TaskLaunchOptions(runtime: .codexAppServer)
        )
        let segStore = StreamSegmentStore(db: env.db, paths: env.paths)
        let seg = try segStore.ensureActiveSegment(taskId: codexTask.id, runtime: .codexAppServer)

        // 1. Actor name reflects codex runtime (not hardcoded acp:)
        let scopedServer = MCPServer(env: env, scope: MCPServerScope(scopedTaskId: codexTask.id))
        let cpReq = #"{"jsonrpc":"2.0","id":1,"method":"tools/call","params":{"name":"pitask_add_checkpoint","arguments":{"summary":"Actor check","level":"ok"}}}"#
        let cpResp = try #require(scopedServer.handleRequestData(Data(cpReq.utf8)))
        let cpText = String(data: cpResp, encoding: .utf8) ?? ""
        #expect(cpText.contains("codex:\(codexTask.id)"))
        #expect(!cpText.contains("acp:\(codexTask.id)"))

        // 2. pitask_task_tree & pitask_task_search accept project slug in project_id
        let treeReq = #"{"jsonrpc":"2.0","id":2,"method":"tools/call","params":{"name":"pitask_task_tree","arguments":{"project_id":"pitask"}}}"#
        let treeResp = try #require(scopedServer.handleRequestData(Data(treeReq.utf8)))
        #expect((String(data: treeResp, encoding: .utf8) ?? "").contains(codexTask.id))

        let searchReq = #"{"jsonrpc":"2.0","id":3,"method":"tools/call","params":{"name":"pitask_task_search","arguments":{"project_id":"pitask","query":"Actor Verification"}}}"#
        let searchResp = try #require(scopedServer.handleRequestData(Data(searchReq.utf8)))
        #expect((String(data: searchResp, encoding: .utf8) ?? "").contains(codexTask.id))

        // 3. Parallel same-tool batch (5 mcp_tool_result + 5 raw _meta MCP envelopes) dedupes 1:1 & unwraps _meta
        try segStore.appendACPEvent(
            to: seg,
            kind: "user_message",
            id: "u-batch",
            payload: ["text": .string("Run batch upserts")],
            eventType: "pitask_codex_event"
        )
        for idx in 1...5 {
            let itemJSON = "{\"item_key\":\"row-\(idx)\",\"data\":{\"feature\":\"Feature \(idx)\",\"status\":\"pass\"}}"
            try segStore.appendACPEvent(
                to: seg,
                kind: "mcp_tool_result",
                id: "sb-\(idx)",
                payload: [
                    "tool_name": .string("pitask_list"),
                    "summary": .string(itemJSON),
                    "is_pitask_tool": .bool(true),
                    "is_error": .bool(false),
                ],
                eventType: "pitask_codex_event"
            )
        }
        for idx in 1...5 {
            let wrapped = "{\"_meta\":null,\"content\":[{\"type\":\"text\",\"text\":\"{\\\"item_key\\\":\\\"row-\(idx)\\\",\\\"data\\\":{\\\"feature\\\":\\\"Feature \(idx)\\\",\\\"status\\\":\\\"pass\\\"}}\"}]}"
            try segStore.appendACPEvent(
                to: seg,
                kind: "tool_activity",
                id: "ta-\(idx)",
                payload: [
                    "tool_name": .string("pitask_list"),
                    "summary": .string(wrapped),
                    "is_pitask_tool": .bool(true),
                    "is_error": .bool(false),
                ],
                eventType: "pitask_codex_event"
            )
        }

        let spliced = try segStore.loadSplicedTimeline(taskId: codexTask.id)
        let listRows = spliced.compactMap { entry -> String? in
            if case let .toolActivity(_, _, name, summary, true, _, _, _) = entry, name == "pitask_list" {
                return summary
            }
            return nil
        }
        #expect(listRows.count == 5)
        #expect(listRows.allSatisfy { !$0.contains("\"_meta\"") })

        // 3 earlier scopedServer calls (checkpoint, task_tree, task_search) + 5 deduped batch pitask_list calls = 8
        let segMetrics = segStore.activeSegmentMetrics(taskId: codexTask.id)
        #expect(segMetrics.usage.toolCalls == 8)

        // 4. Live stream dedupe when item/completed arrives BEFORE sideband ingest
        let mockCodex = try writeMockCodexScript(in: root)
        let manager = PiRuntimeManager(
            env: env,
            codexLaunchOverride: ACPLaunchOverride(executablePath: "/usr/bin/python3") { _, _ in [mockCodex.path] }
        )
        let completedCallIds = CodexLockedBox<[String]>([])
        let ended = CodexLockedBox(false)
        let stream = await manager.subscribe()
        let collector = Task {
            for await ev in stream {
                if case let .toolCompleted(tid, callId, name, true, _, _, _) = ev,
                   tid == codexTask.id, name == "pitask_brief"
                {
                    let count = completedCallIds.withLock { box -> Int in
                        box.append(callId)
                        return box.count
                    }
                    if count >= 2 { return }
                } else if case let .agentEnded(tid, _, _, _) = ev, tid == codexTask.id {
                    ended.withLock { $0 = true }
                }
            }
        }
        _ = try await manager.prompt(taskId: codexTask.id, message: "EXEC_TOOLS_AND_USAGE live sideband race")
        for _ in 0..<80 {
            if ended.withLock({ $0 }) { break }
            try await Task.sleep(for: .milliseconds(25))
        }
        await manager.ingestSidebandMCPToolResult(
            taskId: codexTask.id,
            callId: "mcp-late-sideband",
            toolName: "pitask_task_brief",
            isError: false,
            resultJson: "{\"task\":{\"id\":\"\(codexTask.id)\",\"title\":\"Rich brief\"}}"
        )
        await collector.value
        let emittedIds = completedCallIds.withLock { $0 }
        #expect(emittedIds.count == 2)
        #expect(Set(emittedIds) == Set(["mcp-1"]))

        await manager.shutdownAll()
    }

    // MARK: - 6. Codex Assistant Directives & MCP _meta Stripping

    @Test("CodexDirectiveParser handles browser/code-comment/automation directives cleanly without false positives")
    func codexDirectiveParsingAndFormatting() {
        let browser = CodexDirectiveParser.parseLine(#"::browser-complete{title="已完成复核用量与工具卡片"}"#)
        #expect(browser?.name == "browser-complete")
        #expect(browser?.attributes["title"] == "已完成复核用量与工具卡片")
        #expect(CodexDirectiveParser.parseStandaloneCompletion(#"::browser-complete{title="已完成复核用量与工具卡片"}"#) == "已完成复核用量与工具卡片")

        let escaped = CodexDirectiveParser.parseLine(#"::browser-complete{title="Checked \"Usage\" \\ Panel"}"#)
        #expect(escaped?.attributes["title"] == #"Checked "Usage" \ Panel"#)

        let codeComment = CodexDirectiveParser.parseLine(#"::code-comment{title="[P2] Off-by-one" body="Loop past end" file="src/foo.ts" start=10 end=11 priority=2 confidence=0.55}"#)
        #expect(codeComment?.name == "code-comment")
        #expect(codeComment?.attributes["start"] == "10")
        let renderedComment = codeComment.map(CodexDirectiveParser.renderInfo)
        #expect(renderedComment?.icon == "text.bubble")
        #expect(renderedComment?.detail == "src/foo.ts:10-11 — Loop past end")

        let autoUpdate = CodexDirectiveParser.parseLine(#"::automation-update{mode="suggested create" name="Daily report" prompt="Summarize logs" rrule="FREQ=DAILY" status="ACTIVE"}"#)
        #expect(autoUpdate?.name == "automation-update")
        let renderedAuto = autoUpdate.map(CodexDirectiveParser.renderInfo)
        #expect(renderedAuto?.title == "Daily report")
        #expect(renderedAuto?.detail == "ACTIVE · FREQ=DAILY · Summarize logs")

        #expect(CodexDirectiveParser.isIncompleteStreamingDirectiveLine("::"))
        #expect(CodexDirectiveParser.isIncompleteStreamingDirectiveLine("::browser"))
        #expect(CodexDirectiveParser.isIncompleteStreamingDirectiveLine(#"::browser-complete{title="正在"#))
        #expect(!CodexDirectiveParser.isIncompleteStreamingDirectiveLine(#"::browser-complete{title="Done"}"#))
        #expect(!CodexDirectiveParser.isIncompleteStreamingDirectiveLine("Service::edit()"))
        #expect(!CodexDirectiveParser.isIncompleteStreamingDirectiveLine("std::vector<int>"))

        #expect(CodexDirectiveParser.parseLine("Service::edit()") == nil)
        #expect(CodexDirectiveParser.parseLine("std::vector<int>") == nil)
        #expect(CodexDirectiveParser.parseLine("::foo{bar=1}") == nil)
        #expect(CodexDirectiveParser.parseStandaloneCompletion("Prose line\n::browser-complete{title=\"Done\"}") == nil)
    }

    @Test("Codex converts ::browser-complete to Browser step and strips raw MCP _meta envelopes")
    func codexBrowserCompleteAndMCPMetaStripping() async throws {
        let (env, root) = try makeTempEnv()
        defer { try? FileManager.default.removeItem(at: root) }

        let project = try env.projects.create(slug: "codex-dir", name: "Codex Directive Test")
        let task = try env.tasks.createTask(
            title: "Verify Browser Directive",
            projectId: project.id,
            projectSlug: project.slug,
            launch: TaskLaunchOptions(runtime: .codexAppServer)
        )

        let mockCodex = try writeMockCodexScript(in: root)
        let manager = PiRuntimeManager(
            env: env,
            codexLaunchOverride: ACPLaunchOverride(executablePath: "/usr/bin/python3") { _, _ in [mockCodex.path] }
        )

        let toolEvents = CodexLockedBox<[(name: String, summary: String)]>([])
        let messageTexts = CodexLockedBox<[String]>([])
        let ended = CodexLockedBox(false)
        let stream = await manager.subscribe()
        let collector = Task {
            for await ev in stream {
                switch ev {
                case let .toolCompleted(tid, _, name, _, _, resultText, _) where tid == task.id:
                    toolEvents.withLock { $0.append((name: name, summary: resultText)) }
                case let .messageCompleted(tid, role, text, _, _, _) where tid == task.id && role == "assistant":
                    messageTexts.withLock { $0.append(text) }
                case let .agentEnded(tid, _, _, _) where tid == task.id:
                    ended.withLock { $0 = true }
                    return
                default:
                    break
                }
            }
        }

        _ = try await manager.prompt(taskId: task.id, message: "EXEC_BROWSER_DIRECTIVE")
        for _ in 0..<80 {
            if ended.withLock({ $0 }) { break }
            try await Task.sleep(for: .milliseconds(25))
        }
        await collector.value

        let liveTools = toolEvents.withLock { $0 }
        #expect(liveTools.contains { $0.name == "MCP Tool js" && $0.summary == "Image" })
        #expect(liveTools.contains { $0.name == "Browser" && $0.summary == "已完成复核用量与工具卡片" })
        #expect(!liveTools.contains { $0.summary.contains("\"_meta\"") })
        #expect(messageTexts.withLock { $0 }.allSatisfy { !$0.contains("::browser-complete") })

        // Verify persisted timeline and backward compatibility with previously saved raw _meta / ::browser-complete entries
        let segStore = StreamSegmentStore(db: env.db, paths: env.paths)
        let seg = try #require(try segStore.activeSegment(taskId: task.id))
        try segStore.appendACPEvent(
            to: seg,
            kind: "tool_activity",
            id: "legacy-meta-1",
            payload: [
                "tool_name": .string("MCP Tool js"),
                "summary": .string(#"{"_meta":{"codex/nodeReplExecutionDurationMs":5386,"codex/toolSurface":{"app":{"appId":"org.pit"#),
                "is_pitask_tool": .bool(false),
                "is_error": .bool(false),
            ],
            eventType: "pitask_codex_event"
        )
        try segStore.appendACPEvent(
            to: seg,
            kind: "assistant_message",
            id: "legacy-dir-1",
            payload: [
                "text": .string(#"::browser-complete{title="已核对 Codex 实时用量显示"}"#),
                "thinking": .string(""),
            ],
            eventType: "pitask_codex_event"
        )

        let spliced = try segStore.loadSplicedTimeline(taskId: task.id)
        let hasLegacyConvertedBrowser = spliced.contains { entry in
            if case let .toolActivity(_, _, name, summary, false, false, _, _) = entry {
                return name == "Browser" && summary == "已核对 Codex 实时用量显示"
            }
            return false
        }
        let hasLegacyCleanedMeta = spliced.contains { entry in
            if case let .toolActivity(_, _, name, summary, false, false, _, _) = entry {
                return name == "MCP Tool js" && summary == "Done (5386ms)"
            }
            return false
        }
        let hasRawDirectiveProse = spliced.contains { entry in
            if case let .message(_, _, "assistant", text, _, _, _) = entry {
                return text.contains("::browser-complete")
            }
            return false
        }
        #expect(hasLegacyConvertedBrowser)
        #expect(hasLegacyCleanedMeta)
        #expect(!hasRawDirectiveProse)

        let rows = StreamTimelineRow.make(from: spliced)
        #expect(rows.count == 2)
        #expect(rows[0].range.count == 1) // user message
        #expect(rows[1].isGroup)
        #expect(rows[1].tools["mcp"] == 2)
        #expect(rows[1].tools["step"] == 2)

        await manager.shutdownAll()
    }

    @Test("Codex persists monotonic total token deltas across multi-request turns and resumes without double-counting")
    func codexMonotonicTotalDeltaPersistence() async throws {
        let (env, root) = try makeTempEnv()
        defer { try? FileManager.default.removeItem(at: root) }

        let project = try env.projects.create(slug: "codex-delta", name: "Codex Delta Test")
        let task = try env.tasks.createTask(
            title: "Verify Monotonic Usage Delta",
            projectId: project.id,
            projectSlug: project.slug,
            launch: TaskLaunchOptions(runtime: .codexAppServer)
        )

        let mockCodex = try writeMockCodexScript(in: root)
        let manager1 = PiRuntimeManager(
            env: env,
            codexLaunchOverride: ACPLaunchOverride(executablePath: "/usr/bin/python3") { _, _ in [mockCodex.path] }
        )

        let turn1Done = CodexLockedBox(false)
        let stream1 = await manager1.subscribe()
        let collector1 = Task {
            for await ev in stream1 {
                if case let .agentEnded(tid, _, _, _) = ev, tid == task.id {
                    turn1Done.withLock { $0 = true }
                    return
                }
            }
        }

        _ = try await manager1.prompt(taskId: task.id, message: "EXEC_MULTI_USAGE")
        for _ in 0..<80 {
            if turn1Done.withLock({ $0 }) { break }
            try await Task.sleep(for: .milliseconds(25))
        }
        await collector1.value

        let liveStats1 = try await manager1.session(for: task.id).getSessionStats()
        let segStore = StreamSegmentStore(db: env.db, paths: env.paths)
        let diskUsage1 = segStore.activeSegmentMetrics(taskId: task.id).usage
        #expect(liveStats1.totalTokens == 250_000)
        #expect(diskUsage1.totalTokens == 250_000)
        #expect(diskUsage1.inputTokens == 40_000)
        #expect(diskUsage1.cacheReadTokens == 200_000)
        #expect(diskUsage1.outputTokens == 10_000)

        await manager1.shutdownAll()

        // Restart runtime and resume same thread; Codex re-emits 250K then advances to 310K
        let manager2 = PiRuntimeManager(
            env: env,
            codexLaunchOverride: ACPLaunchOverride(executablePath: "/usr/bin/python3") { _, _ in [mockCodex.path] }
        )
        let turn2Done = CodexLockedBox(false)
        let stream2 = await manager2.subscribe()
        let collector2 = Task {
            for await ev in stream2 {
                if case let .agentEnded(tid, _, _, _) = ev, tid == task.id {
                    turn2Done.withLock { $0 = true }
                    return
                }
            }
        }

        _ = try await manager2.prompt(taskId: task.id, message: "EXEC_MULTI_USAGE_RESUME")
        for _ in 0..<80 {
            if turn2Done.withLock({ $0 }) { break }
            try await Task.sleep(for: .milliseconds(25))
        }
        await collector2.value

        let liveStats2 = try await manager2.session(for: task.id).getSessionStats()
        let diskUsage2 = segStore.activeSegmentMetrics(taskId: task.id).usage
        #expect(liveStats2.totalTokens == 310_000)
        #expect(diskUsage2.totalTokens == 310_000)
        #expect(diskUsage2.inputTokens == 45_000)
        #expect(diskUsage2.cacheReadTokens == 250_000)
        #expect(diskUsage2.outputTokens == 15_000)

        await manager2.shutdownAll()
    }

    @Test("Zero-turn prewarmed formal segments auto-heal ghost thread/session IDs and sanitize cross-engine model pollution")
    func zeroTurnPrewarmGhostRecoveryAndCrossEngineModelIsolation() async throws {
        let (env, root) = try makeTempEnv()
        defer { try? FileManager.default.removeItem(at: root) }

        let mockACP = try writeMockACPScript(in: root)
        let mockCodex = try writeMockCodexScript(in: root)
        let segStore = StreamSegmentStore(db: env.db, paths: env.paths)

        // 1. Reproduce T-109 scenario: task created on Antigravity ACP, relayed to Codex Segment #2/#3,
        //    prewarmed with a ghost externalSessionId ("01a2aae5-ghost") + injected_context on disk (0 conversation turns),
        //    and poisoned in SQLite with cross-engine modelId = "gemini-4-neon".
        let task = try env.tasks.createTask(
            title: "Relayed Steward Zero-Turn Recovery",
            launch: TaskLaunchOptions(runtime: .agyACP, provider: "antigravity", model: "gemini-4-neon")
        )
        _ = try segStore.ensureActiveSegment(taskId: task.id, runtime: .agyACP)
        let seg2 = try segStore.sealAndRotate(
            taskId: task.id,
            relayReason: "switch_runtime:agy_acp->codex_app_server",
            handoffNote: "Switched to Codex",
            targetRuntime: .codexAppServer
        )
        try segStore.updateExternalSessionId(segmentId: seg2.id, taskId: task.id, externalSessionId: "01a2aae5-ghost-prewarm")
        try segStore.updateSegmentModel(segmentId: seg2.id, taskId: task.id, provider: "openai", modelId: "gemini-4-neon")
        try segStore.appendACPEvent(
            to: seg2,
            kind: "injected_context",
            id: "ctx-2",
            payload: ["text": .string("## PiTask Hard Anchor\nTask ID: \(task.id)")],
            eventType: "pitask_codex_event"
        )
        #expect(!segStore.segmentHasConversationActivity(seg2))
        #expect(segStore.segmentHasInjectedContext(seg2))

        let manager = PiRuntimeManager(
            env: env,
            acpLaunchOverride: ACPLaunchOverride(executablePath: "/usr/bin/python3") { _, _ in [mockACP.path] },
            codexLaunchOverride: ACPLaunchOverride(executablePath: "/usr/bin/python3") { _, _ in [mockCodex.path] }
        )

        let done = CodexLockedBox("")
        let stream = await manager.subscribe()
        let waiter = Task {
            for await ev in stream {
                if case let .agentEnded(tid, _, finalText, failure) = ev, tid == task.id {
                    done.withLock { $0 = failure ?? finalText }
                    return
                }
            }
        }

        _ = try await manager.prompt(taskId: task.id, message: "wb 更新了发布功能，可以加入本次发布内容了")
        for _ in 0..<80 {
            if !done.withLock({ $0 }).isEmpty { break }
            try await Task.sleep(for: .milliseconds(25))
        }
        await waiter.value
        #expect(done.withLock { $0 }.contains("CODEX-REPLY:"))

        // SQLite segment metadata self-healed to valid Codex thread + default Codex model ("gpt-5.4")
        let healedSeg = try #require(try segStore.activeSegment(taskId: task.id))
        #expect(healedSeg.externalSessionId == "codex-thread-1")
        #expect(healedSeg.provider == "openai")
        #expect(healedSeg.modelId == "gpt-5.4")

        // Verify `gemini-4-neon` was NEVER sent to Codex `thread/start` or `turn/start`, and `ctx-2` was not duplicated
        let taskDir = env.paths.resolveRelativeDataPath(task.path)
        let startJson = try String(contentsOf: taskDir.appendingPathComponent("codex_start_params.json"), encoding: .utf8)
        let turnsJsonl = try String(contentsOf: taskDir.appendingPathComponent("codex_turns.jsonl"), encoding: .utf8)
        #expect(!startJson.contains("gemini-4-neon"))
        #expect(!turnsJsonl.contains("gemini-4-neon"))
        #expect(turnsJsonl.contains("\"gpt-5.4\""))

        let seg2Raw = try String(contentsOf: segStore.absoluteURL(for: healedSeg), encoding: .utf8)
        let injectedLines = seg2Raw.split(separator: "\n").filter { $0.contains("\"injected_context\"") }
        #expect(injectedLines.count == 1)

        // Codex session explicitly rejects cross-engine setModel attempts
        let codexSess = try await manager.session(for: task.id)
        let badSet = try await codexSess.setModel(provider: "antigravity", modelId: "gemini-4-neon")
        #expect(!badSet.success)
        let snapAfterBadSet = try await codexSess.getStateSnapshot()
        #expect(snapAfterBadSet.modelId == "gpt-5.4")

        // 2. Reverse direction: 0-turn ACP segment with ghost externalSessionId + poisoned "gpt-5.4" modelId auto-heals
        let acpTask = try env.tasks.createTask(
            title: "ACP Zero-Turn Ghost Recovery",
            launch: TaskLaunchOptions(runtime: .codexAppServer, provider: "openai", model: "gpt-5.4")
        )
        _ = try segStore.ensureActiveSegment(taskId: acpTask.id, runtime: .codexAppServer)
        let acpSeg2 = try segStore.sealAndRotate(
            taskId: acpTask.id,
            relayReason: "switch_runtime:codex_app_server->agy_acp",
            handoffNote: "Switched to ACP",
            targetRuntime: .agyACP
        )
        try segStore.updateExternalSessionId(segmentId: acpSeg2.id, taskId: acpTask.id, externalSessionId: "ghost-acp-prewarm")
        try segStore.updateSegmentModel(segmentId: acpSeg2.id, taskId: acpTask.id, provider: "openai", modelId: "gpt-5.4")
        try segStore.appendACPEvent(
            to: acpSeg2,
            kind: "injected_context",
            id: "ctx-2",
            payload: ["text": .string("## PiTask Hard Anchor\nTask ID: \(acpTask.id)")]
        )

        let acpSess = try await manager.session(for: acpTask.id)
        try await acpSess.startIfNeeded()
        let healedACPSeg = try #require(try segStore.activeSegment(taskId: acpTask.id))
        #expect(healedACPSeg.externalSessionId == "acp-session-1")
        #expect(healedACPSeg.provider == "antigravity")
        #expect(healedACPSeg.modelId == "gemini-4-neon")

        let badACPSet = try await acpSess.setModel(provider: "openai", modelId: "gpt-5.4")
        #expect(!badACPSet.success)

        await manager.shutdownAll()
    }

    @Test("Codex Auto mode auto-approves current-task scratch scripts while blocking escapes, chained mutations, and non-Auto modes")
    func codexAutoModeScratchScriptAutoApprovalAndBoundaries() async throws {
        let (env, root) = try makeTempEnv()
        defer { try? FileManager.default.removeItem(at: root) }

        let repoDir = root.appendingPathComponent("bound-repo", isDirectory: true)
        try FileManager.default.createDirectory(at: repoDir, withIntermediateDirectories: true)
        let project = try env.projects.create(slug: "scratch-proj", name: "Scratch Project")
        _ = try env.projects.addRepository(to: project.id, slug: "api", path: repoDir.path)
        let task = try env.tasks.createTask(
            title: "Codex Scratch Auto Approval Task",
            projectId: project.id,
            launch: TaskLaunchOptions(runtime: .codexAppServer)
        )
        let otherTask = try env.tasks.createTask(title: "Other Task")
        let taskDir = env.paths.resolveRelativeDataPath(task.path)
        let otherTaskDir = env.paths.resolveRelativeDataPath(otherTask.path)
        let scratchDir = taskDir.appendingPathComponent("scratch", isDirectory: true)

        // 1. Unit policy matrix: valid scratch script patterns
        #expect(CodexScratchApprovalPolicy.canAutoApproveCommand(
            commandValue: .string("python3 scratch/check.py --limit 20"),
            cwdPath: nil,
            taskWorkingDirectory: taskDir,
            disallowedBinaryRoots: [repoDir.path]
        ))
        #expect(CodexScratchApprovalPolicy.canAutoApproveCommand(
            commandValue: .string("/bin/zsh -lc \"PATH=\\\"/opt/homebrew/bin:$PATH\\\" TZ=Asia/Shanghai /usr/bin/python3 -B scratch/checks/log_followup.py\""),
            cwdPath: taskDir.path,
            taskWorkingDirectory: taskDir,
            disallowedBinaryRoots: [repoDir.path]
        ))
        #expect(CodexScratchApprovalPolicy.canAutoApproveCommand(
            commandValue: .string("/bin/zsh -lc \"mkdir -p scratch/sub && cat > scratch/sub/test.py <<'PY'\nimport os\nprint('\\$(not_expanded_by_outer_or_heredoc)')\nPY\npython3 -B scratch/sub/test.py > scratch/sub/out.txt 2>&1; ls -lh scratch/sub; du -sh scratch\""),
            cwdPath: nil,
            taskWorkingDirectory: taskDir,
            disallowedBinaryRoots: [repoDir.path]
        ))
        // Unescaped `$(...)` inside outer double quotes WOULD expand in outer shell -> must block!
        #expect(!CodexScratchApprovalPolicy.canAutoApproveCommand(
            commandValue: .string("/bin/zsh -lc \"cat > scratch/sub/test.py <<'PY'\n$(whoami)\nPY\""),
            cwdPath: nil,
            taskWorkingDirectory: taskDir,
            disallowedBinaryRoots: [repoDir.path]
        ))
        #expect(CodexScratchApprovalPolicy.canAutoApproveCommand(
            commandValue: .string("cd scratch && /opt/toolchains/php/bin/php -d memory_limit=512M probe.php"),
            cwdPath: nil,
            taskWorkingDirectory: taskDir,
            disallowedBinaryRoots: [repoDir.path]
        ))
        #expect(CodexScratchApprovalPolicy.canAutoApproveCommand(
            commandValue: .array([.string("node"), .string("--check"), .string("\(scratchDir.path)/verify.mjs")]),
            cwdPath: repoDir.path, // explicit absolute path inside this task's scratch/ still works
            taskWorkingDirectory: taskDir,
            disallowedBinaryRoots: [repoDir.path]
        ))

        // 2. Unit policy matrix: adversarial / out-of-scope patterns MUST require human approval
        // 2a. Relative `scratch/foo.py` when cwd is a bound repository (resolves to `<repo>/scratch/foo.py`, NOT task scratch!)
        #expect(!CodexScratchApprovalPolicy.canAutoApproveCommand(
            commandValue: .string("python3 scratch/foo.py"),
            cwdPath: repoDir.path,
            taskWorkingDirectory: taskDir,
            disallowedBinaryRoots: [repoDir.path]
        ))
        // 2b. Another task's scratch directory
        #expect(!CodexScratchApprovalPolicy.canAutoApproveCommand(
            commandValue: .string("python3 \(otherTaskDir.path)/scratch/foo.py"),
            cwdPath: taskDir.path,
            taskWorkingDirectory: taskDir,
            disallowedBinaryRoots: [repoDir.path]
        ))
        // 2c. Path traversal escaping scratch/ into artifacts/ or repo
        #expect(!CodexScratchApprovalPolicy.canAutoApproveCommand(
            commandValue: .string("python3 scratch/../artifacts/run.py"),
            cwdPath: taskDir.path,
            taskWorkingDirectory: taskDir,
            disallowedBinaryRoots: [repoDir.path]
        ))
        // 2d. Inline code `-c` / `-e` / `-r` without a scratch script file
        #expect(!CodexScratchApprovalPolicy.canAutoApproveCommand(
            commandValue: .string("python3 -c 'import os; print(1)'"),
            cwdPath: taskDir.path,
            taskWorkingDirectory: taskDir,
            disallowedBinaryRoots: [repoDir.path]
        ))
        #expect(!CodexScratchApprovalPolicy.canAutoApproveCommand(
            commandValue: .string("php -r 'echo 1;'"),
            cwdPath: taskDir.path,
            taskWorkingDirectory: taskDir,
            disallowedBinaryRoots: [repoDir.path]
        ))
        // 2e. Dangerous env injection, unquoted heredoc, output redirection outside scratch, or binary inside bound repo
        #expect(!CodexScratchApprovalPolicy.canAutoApproveCommand(
            commandValue: .string("DYLD_INSERT_LIBRARIES=/tmp/x.dylib python3 scratch/a.py"),
            cwdPath: taskDir.path,
            taskWorkingDirectory: taskDir
        ))
        #expect(!CodexScratchApprovalPolicy.canAutoApproveCommand(
            commandValue: .string("cat > scratch/a.py <<PY\n$(whoami)\nPY"),
            cwdPath: taskDir.path,
            taskWorkingDirectory: taskDir
        ))
        #expect(!CodexScratchApprovalPolicy.canAutoApproveCommand(
            commandValue: .string("python3 scratch/a.py > artifacts/overwrite.md"),
            cwdPath: taskDir.path,
            taskWorkingDirectory: taskDir
        ))
        #expect(!CodexScratchApprovalPolicy.canAutoApproveCommand(
            commandValue: .string("\(repoDir.path)/bin/python3 scratch/a.py"),
            cwdPath: taskDir.path,
            taskWorkingDirectory: taskDir,
            disallowedBinaryRoots: [repoDir.path]
        ))
        // 2f. Live AND dangling symlinks inside scratch/ pointing outside
        let outsideFile = repoDir.appendingPathComponent("secret.py")
        try "print('outside')".write(to: outsideFile, atomically: true, encoding: .utf8)
        let liveLink = scratchDir.appendingPathComponent("live_link.py")
        let danglingLink = scratchDir.appendingPathComponent("dangling_link.py")
        try FileManager.default.createSymbolicLink(at: liveLink, withDestinationURL: outsideFile)
        try FileManager.default.createSymbolicLink(
            at: danglingLink,
            withDestinationURL: repoDir.appendingPathComponent("not_created_yet.py")
        )
        #expect(!CodexScratchApprovalPolicy.canAutoApproveCommand(
            commandValue: .string("python3 scratch/live_link.py"),
            cwdPath: taskDir.path,
            taskWorkingDirectory: taskDir
        ))
        #expect(!CodexScratchApprovalPolicy.canAutoApproveCommand(
            commandValue: .string("cat > scratch/dangling_link.py <<'PY'\nhack\nPY"),
            cwdPath: taskDir.path,
            taskWorkingDirectory: taskDir
        ))

        // 3. End-to-end Codex session RPC test:
        //    - In `.auto` mode: `scr-1` (scratch script write+run) auto-accepts silently with ZERO UI request,
        //      while `scr-2` (chained `git push`) still surfaces a UI confirmation card (we decline it).
        //    - In `.acceptEdits` mode: even `scr-1` surfaces a UI confirmation card!
        let mockURL = try writeMockCodexScript(in: root)
        var cfg = try PiTaskConfig.load(from: env.paths)
        cfg.codexBinaryPath = mockURL.path
        try cfg.save(to: env.paths)
        let manager = PiRuntimeManager(env: env)
        let session = try await manager.session(for: task.id)
        let stream = await manager.subscribe()

        let autoPromptsSeen = CodexLockedBox<[String]>([])
        let collector1 = Task { () -> String in
            for await event in stream {
                switch event {
                case let .uiRequest(tid, req) where tid == task.id:
                    autoPromptsSeen.withLock { $0.append(req.message ?? "") }
                    try? await session.respondToUIRequest(ExtensionUIResponse(id: req.id, value: "Decline"))
                case let .agentEnded(tid, _, finalText, _) where tid == task.id:
                    return finalText
                default:
                    break
                }
            }
            return ""
        }

        _ = try await session.prompt("TEST_SCRATCH_APPROVAL in auto mode")
        let resAuto = await collector1.value
        #expect(resAuto == "scratch=accept|chained=decline")
        let seenInAuto = autoPromptsSeen.withLock { $0 }
        #expect(seenInAuto.count == 1)
        #expect(seenInAuto[0].contains("git push"))

        // Switch mode to `.acceptEdits` ("自动改码", not "智能自动") -> both commands must ask human
        _ = try await session.setPermissionMode(.acceptEdits)
        let stream2 = await manager.subscribe()
        let acceptEditsPromptsSeen = CodexLockedBox<Int>(0)
        let collector2 = Task { () -> String in
            for await event in stream2 {
                switch event {
                case let .uiRequest(tid, req) where tid == task.id:
                    acceptEditsPromptsSeen.withLock { $0 += 1 }
                    try? await session.respondToUIRequest(ExtensionUIResponse(id: req.id, value: "Decline"))
                case let .agentEnded(tid, _, finalText, _) where tid == task.id:
                    return finalText
                default:
                    break
                }
            }
            return ""
        }

        _ = try await session.prompt("TEST_SCRATCH_APPROVAL in acceptEdits mode")
        let resAcceptEdits = await collector2.value
        #expect(resAcceptEdits == "scratch=decline|chained=decline")
        #expect(acceptEditsPromptsSeen.withLock { $0 } == 2)

        await manager.shutdownAll()
    }

    @Test("Codex setModel refreshes stale model/list cache before rejecting newly added models")
    func setModelRefreshesStaleModelListCache() async throws {
        let (env, root) = try makeTempEnv()
        defer { try? FileManager.default.removeItem(at: root) }

        let task = try env.tasks.createTask(title: "Dynamic Codex model refresh", launch: TaskLaunchOptions(runtime: .codexAppServer))

        let scriptURL = root.appendingPathComponent("mock-codex-dynamic-models.py")
        let script = """
        #!/usr/bin/env python3
        import json, sys

        model_list_calls = 0

        def send(obj):
            sys.stdout.write(json.dumps(obj, ensure_ascii=False) + "\\n")
            sys.stdout.flush()

        for raw in sys.stdin:
            raw = raw.strip()
            if not raw:
                continue
            msg = json.loads(raw)
            req_id = msg.get("id")
            method = msg.get("method")
            if method == "initialize":
                send({"id": req_id, "result": {"userAgent": "mock-codex"}})
            elif method == "model/list":
                model_list_calls += 1
                items = [
                    {
                        "id": "gpt-5.4",
                        "model": "gpt-5.4",
                        "displayName": "GPT-5.4",
                        "isDefault": True,
                        "supportedReasoningEfforts": [{"reasoningEffort": "medium"}]
                    }
                ]
                if model_list_calls >= 2:
                    items.append({
                        "id": "gpt-6.3-astra",
                        "model": "gpt-6.3-astra",
                        "displayName": "GPT-6.3-Astra",
                        "isDefault": False,
                        "supportedReasoningEfforts": [{"reasoningEffort": "medium"}, {"reasoningEffort": "high"}]
                    })
                send({"id": req_id, "result": {"data": items}})
            elif method == "thread/start":
                send({"id": req_id, "result": {"thread": {"id": "thr-dyn-1"}, "model": "gpt-5.4", "reasoningEffort": "medium"}})
            elif req_id is not None:
                send({"id": req_id, "result": {}})
        """
        try script.write(to: scriptURL, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: scriptURL.path)

        var cfg = try PiTaskConfig.load(from: env.paths)
        cfg.codexBinaryPath = scriptURL.path
        try cfg.save(to: env.paths)

        let manager = PiRuntimeManager(env: env)
        let session = try await manager.session(for: task.id)
        try await session.startIfNeeded()

        // First model/list only had gpt-5.4; setModel should refresh model/list and accept gpt-6.3-astra.
        let okResp = try await session.setModel(provider: "openai", modelId: "gpt-6.3-astra")
        #expect(okResp.success == true)
        let snap = try await session.getStateSnapshot()
        #expect(snap.modelId == "gpt-6.3-astra")

        // Unknown model still fails even after refresh.
        let badResp = try await session.setModel(provider: "openai", modelId: "gpt-nonexistent-99")
        #expect(badResp.success == false)

        await manager.shutdownAll()
    }
}

private final class CodexLockedBox<Value>: @unchecked Sendable {
    private let lock = NSLock()
    private var value: Value

    init(_ initial: Value) {
        self.value = initial
    }

    func withLock<T>(_ body: (inout Value) -> T) -> T {
        lock.lock()
        defer { lock.unlock() }
        return body(&value)
    }
}
