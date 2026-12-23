# First-Party Structured Runtimes & Segmented Relay

PiTask only integrates **official first-party structured stdio protocols**—never terminal ANSI screen-scraping, PTY hacks, or tmux wrappers.

---

## 1. Supported Runtimes (`AgentStreamDriver`)

| Runtime | Protocol | Auth & Config Reused | Key Capabilities |
| :--- | :--- | :--- | :--- |
| **`pi`** (`@mariozechner/pi-coding-agent` / `@earendil-works/pi-coding-agent`) | `pi --mode rpc` (JSONL over stdio) | `~/.pi` (providers, auth, `AGENTS.md`, skills, MCP) | Streaming text/thinking, mid-turn `steer`, `follow_up`, `/compact`, native `pitask-bridge.ts` extension |
| **Google Antigravity (`agy`)** | `agy acp --stdio` (Agent Client Protocol) | `~/.gemini/antigravity-cli` (`agy --login`) | Live model/thinking negotiation, native inline permission approval cards, scoped `pitask mcp` |
| **OpenAI Codex (`codex`)** | `codex app-server --stdio` | `~/.codex` | Native `turn/steer`, FIFO follow-ups, `thread/compact`, inline command/file/MCP approvals |

PiTask never duplicates provider API key management or auth dashboards—sign in once with each runtime's native CLI and PiTask inherits everything automatically.

---

## 2. One Task, One Stream + Flush-then-Relay

Long-horizon tasks inevitably outgrow a single context window. Traditional chat UIs force you to open duplicate sessions (`Migration (1)`, `Migration (2)`), fragmenting history and causing goal drift.

PiTask uses **Segmented Streams**:
- **UI**: Always displays one continuous, scrollable timeline per task, with lightweight **Structured Relay** dividers between segments.
- **Storage**: Each segment is an independent `segment-NNNN.jsonl` file. Only the latest active segment is mounted by the running agent process.
- **Coexistence with `/compact`**: Within a segment, the runtime's built-in compaction (`/compact`) handles routine context growth. When you want a clean slate—or need to switch engines—**Flush-then-Relay** flushes the task's structured handoff (`currentState`, `nextAction`, `blockers`, `openQuestions`, milestones, checkpoints) to SQLite + JSON snapshots, seals the old segment, and starts a fresh segment seeded with the structured brief.
- **Cross-Engine Relay**: Because the handoff state lives in PiTask's structured store rather than a single vendor's session format, you can seamlessly relay mid-task across **`Pi <-> Antigravity ACP <-> Codex`**, or copy a self-contained handoff prompt (`pitask task handoff-prompt <id>`) for any external MCP-capable agent.
- **On-Demand History Recall**: Sealed segments remain searchable from the active segment via `pitask_history` (`expand_top`) without inflating the active prompt.
