# External Interop, Event Subscriptions & Automation

PiTask intentionally avoids closed in-app UI plugin SDKs. Instead, it exposes **four open, composable interfaces** so external scripts, CI/CD pipelines, monitoring systems, and other AI agents can collaborate with PiTask bidirectionally.

---

## 1. The Four Open Interfaces

| Interface | Direction | Purpose |
| :--- | :--- | :--- |
| **`pitask` CLI (`--json`)** | Inbound / Outbound | Full programmatic control over projects, tasks, milestones, checkpoints, inbox, todos, lists, logs, secrets, subscriptions, and jobs. |
| **`pitask mcp`** | Bidirectional | Built-in stdio MCP server exposing **36 structured tools**, allowing external agents (Claude Desktop, Cursor, Codex, etc.) to read/write the exact same task state. |
| **Lifecycle `Hooks`** | Outbound | Dispatches standard JSON event payloads over `stdin` to user-configured external scripts on events like `pi.turn_ended`, `pi.agent_ended`, `pi.waiting_input`, `inbox.received`, `secret.requested`, and `pi.relay_completed`. |
| **`pitask://` URL Scheme** | Inbound | Deep-links directly into specific windows or tasks (`pitask://task/T-1`, `pitask://code`, `pitask://secret`, `pitask://scheduler`). |

---

## 2. Bidirectional Event-Driven Wakeups (Zero Polling Tokens)

Waiting for slow external processes (CI builds, cloud deployments, batch jobs) by having an LLM loop `sleep` + poll burns tokens and blocks your workflow. PiTask solves this with **two event-driven wake channels**:

### A. Active Subscription Fast-Path (`pitask_subscribe` / `pitask sub emit`)
- **How it works**: The agent registers a named subscription channel on its task before going idle. When the external system finishes, a webhook or wrapper script calls `pitask sub emit <channel-id> --summary "..."`.
- **Why it matters**: Immediately wakes the exact subscribed task with the callback payload (bypassing passive inbox throttling), costing **zero tokens while waiting**.
- **Classic Scenario — CI/CD & Cloud Deployment**:
  1. Agent pushes a release branch and triggers a 15-minute CI/deploy pipeline.
  2. Agent calls `pitask_subscribe` for the pipeline run ID and ends its turn.
  3. When CI finishes (pass or fail), your webhook/CI hook runs `pitask sub emit <sub-id> --level ok --summary "Deploy v2.4 succeeded on canary"`.
  4. PiTask immediately wakes the task to run smoke checks or initiate a rollback.

### B. Inbox Auto-Wake (`pitask inbox send`)
- **How it works**: Subtasks, 0-Token scheduled jobs, or external scripts deliver structured messages to any task's Inbox (`pitask inbox send --to T-1 --level warn --summary "..."`).
- **Smart Delivery**: Depending on the task's `wake_policy` (`manual`, `on_attention`, `always`), PiTask wakes an idle task with a fresh `prompt`, or queues a `follow_up` if the task is currently busy.
- **Guardrails**: Auto-wake turns expose transparent time/step/cost budgets to the model and support an optional read-only bash command prefix whitelist (`auto_wake_allowed_bash_prefixes`) plus a daily USD circuit breaker.
- **Classic Scenario — External Alert Triage**:
  A monitoring script detects dead-letter queue spikes, sends an alert via `pitask inbox send --to T-1 --level error ...`, and PiTask wakes the owning task to diagnose logs and draft a fix.

---

## 3. Persistent Aggregated Live Output (`pitask_log`)

Long-running migrations, test suites, or multi-repo builds produce thousands of lines of output that quickly clutter a chat timeline.

- **How it works**: The agent allocates a managed log port via `pitask_log` (`pitask log create --task T-1 --title "..." --json`) and redirects command `stdout`/`stderr` to the returned file path.
- **Process Independence**: Output is written directly to disk under `logs/`, so **even if you quit PiTask, the background script keeps running uninterrupted**.
- **Aggregated Live Output Window**: View all active and finished streams across tasks in one place, filter by `All` / `WARN+` / `ERR`, search lines, pause scrolling to copy IDs, or jump straight back to the owning task.

---

## 4. 0-Token Deterministic Scheduler (`pitask job`)

For recurring checks (queue depth, endpoint health, nightly drift checks), PiTask runs pure local shell commands on an interval or cron schedule at **zero LLM token cost**. Only when a run fails (or matches your configured notification rule) does it post a summary to the bound task's Inbox and optionally wake the agent.
