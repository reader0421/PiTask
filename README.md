# PiTask

**A Native macOS, Task-First Workspace for Long-Horizon AI Engineering — Built on First-Party Structured Runtimes (`pi --mode rpc`, `agy acp`, `codex app-server`).**

[English](README.md) · [简体中文](README.zh-CN.md)

[![macOS 15+](https://img.shields.io/badge/macOS-15%2B-blue)](#requirements--license)
[![Swift 6](https://img.shields.io/badge/Swift-6.0-orange)](#requirements--license)
[![License: MITNC-1.0](https://img.shields.io/badge/License-MITNC--1.0-green)](LICENSE)

PiTask is a pure native macOS (Swift 6 + SwiftUI) client and task harness designed for engineers who run **multi-day, multi-repository, and stateful workflows** with coding agents. Instead of organizing work around ephemeral chat threads or single-repo Git worktrees, PiTask anchors every agent session to a **Project (`0..N` repos)** and a **persistent Task** with structured memory, a single continuous timeline, and a dedicated multi-repo code window.

![PiTask Main Task Workspace](docs/assets/01-task-workspace.png)

---

## Who Is PiTask For? (And the Pain Points It Solves)

Different AI coding tools excel at different workflows: if you mainly build single-repo prototypes, run quick one-off chats, or rely on an embedded browser DOM picker for visual frontend tweaking, lightweight chat clients or IDE worktree tools are often faster and simpler.

**PiTask is built for engineers hitting real friction on multi-repo, multi-day, stateful engineering work:**

- **Full-Stack, Backend & Systems Engineers**
  - *The pain*: One feature touches 3–4 repos (API, admin UI, mobile, infra). Single-repo tools force you to open 4–5 heavy IDE windows, constantly `⌘Tab` across desktop clutter, manage messy Git worktrees, or watch agents dump scratch scripts and migration logs into clean repos.
  - *With PiTask*: Manage all projects (`0..N` repos each) and parallel tasks from **one unified Task Workspace window**, keep agent scratch files isolated from Git trees, and review every repo's diff inside one on-demand Code window.
- **Heavy [`pi`](https://github.com/earendil-works/pi) Users**
  - *The pain*: You love `pi`'s minimal CLI and `~/.pi` setup, but once a task spans multiple days, terminal scrollback overflows, long-running build/migration logs drown out the conversation, and parallel terminal tabs make it hard to see what is done, blocked, or waiting for input.
  - *With PiTask*: Reuse `~/.pi` (auth, providers, skills, MCP, `AGENTS.md`) with zero reconfiguration inside a lightweight native macOS GUI with structured progress, aggregated live output, and instant attention badges.
- **Tech Leads & Solo Builders Running Parallel Initiatives**
  - *The pain*: Juggling 4–5 live products and cross-cutting initiatives causes agents to collide on shared repos and staging servers, splits long tracks into duplicate chat tabs (`Migration (1)`, `Migration (2)`), rots context after compaction, hides subagents behind black boxes, and forces polling loops or manual babysitting while waiting on CI/CD.
  - *With PiTask*: Coordinate work with **Project Stewards × Cross-Project Initiatives** to prevent repo/staging collisions, keep one continuous timeline per task with Flush-then-Relay, inspect and steer persistent subtasks, track Milestones DAG, and wake tasks via zero-polling event subscriptions.

---

## 6 Real-World Scenarios Where PiTask Stands Out

### 1. Cross-Repository Feature Delivery Without Worktree Friction
**Scenario**: Rolling out a payment or auth change across `checkout-api`, `merchant-console`, and `infra-deploy` simultaneously.

- **Project-First (`0..N` Repos, Git Optional)**: Group multiple local repositories under one logical **Project** (or attach zero repos for RFCs and incident runbooks). Agents execute in an isolated per-task directory so scratch notes and test logs never pollute your Git trees.
- **Dedicated Multi-Repo Code Window**: Browse files, commit graphs, branch comparisons, and full-context side-by-side diffs across all repositories in one native window powered by an offline local Monaco bundle (unloaded automatically when the window closes).

![PiTask Multi-Project Code Workspace](docs/assets/02-code-workspace.png)

### 2. Multi-Day Migrations with Milestones DAG, Flush-then-Relay & Typed Matrices
**Scenario**: Executing a multi-day database migration or production cutover with parallel prerequisites, strict ordering, and dozens of verification items—where a single LLM context window inevitably fills up.

- **Milestones DAG (Dependency-Aware Stages)**: Model sequential and parallel prerequisites with automatic cycle detection and live `Ready` / `Blocked/Wait` status computation—so neither you nor the agent skips an upstream dependency.
- **One Task, One Stream + Flush-then-Relay**: Alongside built-in `/compact`, flush structured progress (goals, milestones, checkpoints, blockers, next actions) to local SQLite + JSON snapshots and start a fresh segment inline—even **across runtimes** (`Pi <-> Antigravity ACP <-> Codex`). Older segments stay searchable via `pitask_history` without bloating the active prompt.
- **Typed Structured Lists**: Track cross-environment rollout checklists in schema-validated wide tables (`text`, `number`, `select`, `date`, `link`, `bool`) with search and group-by statistics.

| Milestones DAG (Parallel & Sequential Dependencies) | Typed Structured Lists (Cutover Matrix) |
| :---: | :---: |
| ![Milestones DAG](docs/assets/06-milestones-dag.png) | ![Typed Structured Lists](docs/assets/03-structured-lists.png) |

### 3. Project Stewards × Cross-Project Initiatives (Single-Writer Coordination)
**Scenario**: Maintaining 4–5 live products while simultaneously rolling out a cross-cutting initiative (storage migration, observability upgrade, or auth hardening)—where letting multiple initiative agents freely edit the same repository or deploy to the same staging server causes branch and environment collisions.

- **Vertical Single-Writer Gatekeeper (Project Steward)**: Assign a long-lived **Steward task** to each active product (supporting primary + secondary co-managed projects). The Steward owns code edits, staging serialization, and release batching via its Milestones DAG, and periodically refreshes its context with `Flush-then-Relay` after each release cycle.
- **Horizontal Global Coordination (Cross-Project Initiative)**: Cross-project initiatives own unified specs, read-only audits (queried directly without interrupting Stewards), and global progress matrices. When code changes or releases are needed, the initiative resolves the target Steward deterministically via `pitask_project_context`, writes the lossless spec to disk, and dispatches a concise `Inbox` envelope (auto-waking the Steward to execute and report back on completion).
- **Pragmatic Boundary**: Single-stream execution still comes first—Steward × Initiative separation is used when multi-track collision prevention or multi-project coordination genuinely outweighs cross-task handoff overhead.

### 4. Bidirectional External Interop: Event Subscriptions & Inbox Auto-Wake
**Scenario**: Waiting for a 15-minute CI/CD deployment pipeline, or triaging a production alert triggered by an external monitoring script—without wasting tokens on polling loops.

- **Active Subscription Fast-Path (`pitask_subscribe` / `pitask sub emit`)**: When the agent triggers a slow external job (CI build, cloud deploy, batch pipeline), it registers a subscription channel and goes idle (**zero polling tokens**). When the external webhook finishes, one `pitask sub emit <channel-id> --summary "..."` immediately wakes that exact task to run smoke tests or roll back.
- **Inbox Auto-Wake (`pitask inbox send`)**: External scripts, 0-Token scheduled jobs, or child subtasks deliver structured reports to any task's Inbox. Depending on `wake_policy` (`manual` / `on_attention` / `always`), PiTask wakes an idle task with a `prompt` or queues a `follow_up` if busy—protected by transparent time/step budgets, optional bash command whitelists, and daily USD circuit breakers.
- **0-Token Deterministic Scheduler**: Run recurring local shell health probes at zero token cost; results only enter the task's Inbox (and wake the agent) when a failure or configured condition triggers.
- **Open Standards Everywhere**: Integrate any external tool or agent via `pitask` CLI (`--json`), built-in `pitask mcp` (36 tools), lifecycle Event `Hooks`, and `pitask://` URLs.

![0-Token Deterministic Shell Scheduler](docs/assets/05-scheduler.png)

### 5. Observable, Persistent Subtasks Instead of Black-Box Subagents
**Scenario**: Splitting a migration into parallel tracks (e.g., schema migration + 72h dead-letter queue backfill) while keeping full visibility and control.

- **Subtask = Persistent Subagent**: Spawned subtasks (`pitask_subtask_spawn`) appear as real child nodes in the left task tree with their own directory, timeline, and optional approval gate (`confirm` or `auto` dispatch).
- **Inspect & Steer Anytime**: Click into any running subtask to watch its progress or send mid-turn guidance (`steer`). When done, it reports back to the parent task's **Inbox** and can auto-wake the parent stream.

### 6. Aggregated Live Output (`pitask_log`) & Ephemeral Secret Slots (`pitask secret`)
**Scenario**: Running long-lived migration or soak-test scripts that emit thousands of log lines, while safely injecting staging API keys or DB credentials without pasting secrets into chat.

- **Aggregated Live Output (`pitask_log`)**: Agents allocate managed stdout ports and redirect long-running script output there—keeping the main conversation clean. View all active and finished streams across tasks in one **Live Output** window with real-time follow, `All / WARN+ / ERR` filtering, line search, and pause-to-copy. Because logs stream directly to disk, **background scripts keep running even if you close PiTask**.
- **Ephemeral Secret Slots (`pitask secret`)**: The agent requests named keys; PiTask opens a native masked form (`0600` local-only storage, one-click `.env` / JSON / YAML paste, automatic TTL expiration). The agent runs commands via `pitask secret exec <slot> -- <cmd>` with streaming output redaction, keeping credentials out of chat prompts, `.jsonl` logs, and Git repos in normal usage.
  *(Note: Ephemeral Secrets prevent accidental leakage in daily workflows; they are not an adversarial sandbox against a process with host shell access.)*

| Aggregated Live Output (`pitask_log`) | Ephemeral Secret Slots (`0600` + TTL) |
| :---: | :---: |
| ![Aggregated Live Output](docs/assets/07-live-output.png) | ![Ephemeral Secrets](docs/assets/04-ephemeral-secrets.png) |

---

## Key Features at a Glance

- **Single Main Workspace + Purpose-Built Singleton Windows**: Built with Swift 6 + SwiftUI (`macOS 15+`) and system `libsqlite3`. Instead of spawning a heavy IDE window for every repository or worktree, **one unified Task Workspace window** coordinates all projects and parallel tasks, while lightweight singleton utility windows (Code Workspace, Live Output, Structured Lists, Ephemeral Secrets, Scheduler) open on demand for multi-monitor setups (with optional pop-out for individual repos, task details, or long Markdown docs). Offline Monaco (`WKURLSchemeHandler`) loads only inside the Code window and unloads when closed.
- **First-Party Structured Runtimes Only**: Integrates `pi --mode rpc`, Google Antigravity `agy acp --stdio`, and `codex app-server` over structured stdio JSON protocols—zero terminal ANSI scraping or tmux glue—with deep capability parity (`agy acp` includes live `usage_update` context telemetry, `/compact` & implicit compaction detection, and `available_commands_update` slash commands).
- **Focused, Low-Clutter Stream UI**: A single-row stream header combines task identity, inline project references, and one unified Context & Relay popover, while the composer merges **Engine · Model · Thinking Level** into a single compact control.
- **Auto Mode · Generic Command Prefix Whitelist**: User-configurable command prefix whitelist for Codex & ACP Auto mode—automatically unwraps `/bin/zsh -lc`, blocks chained injections and command substitutions, and lets you click **Always Allow Prefix** on approval cards to persist clean reusable prefixes with immediate effect.
- **Zero-Config Native Auth Reuse**: Inherits `~/.pi`, `~/.gemini/antigravity-cli`, and `~/.codex` directly.
- **Quick Temporary Sessions (`⌘⇧N`)**: Ask ad-hoc questions without picking a project, reference registered projects/tasks/files on demand (`@project:`, `@task:`, `@file:`), and promote to a full persistent task (`⌘⇧P`) whenever the work grows.
- **Bilingual UI**: Built-in English and Simplified Chinese (`en` / `zh-Hans`), following macOS language settings or overridable in Settings.

---

## Quick Start

### Prerequisites

PiTask uses your local [`pi`](https://github.com/earendil-works/pi) installation (`pi --mode rpc`) and reuses `~/.pi` directly.

```bash
# 1. Install pi CLI (Node.js 20+)
npm install -g @mariozechner/pi-coding-agent

# 2. Verify pi is available in PATH
pi --version

# 3. Sign in or configure your provider in ~/.pi
pi
# Inside pi, run /login (or configure API keys), verify a reply, then /quit
```

*(Optional)* You can also use `agy` (`agy --login`) or `codex` if installed in your `PATH`.

### Option A: Download Prebuilt Release (macOS 15+ Apple Silicon)

Download the latest `PiTask-v0.8.0-macos-arm64.zip` from [GitHub Releases](https://github.com/reader0421/PiTask/releases), unzip it, move `PiTask.app` to `/Applications` (or `~/Applications`), and place `pitask` in `~/.local/bin/pitask`.

### Option B: Build from Source

```bash
git clone https://github.com/reader0421/PiTask.git
cd PiTask

# Builds Release binaries, installs CLI (~/.local/bin/pitask), and bundles ~/Applications/PiTask.app
./scripts/build-and-install.sh
```

### Verify & Launch

```bash
# Verify workspace directories, SQLite, and detected agent runtimes
pitask doctor

# Optional: statically audit AGENTS.md / skill prompts for harness bloat
pitask doctor --harness-audit

# Launch the native macOS app
open ~/Applications/PiTask.app
```

> **Tip**: If `pi` is installed via `nvm`, `fnm`, or `volta` and not auto-detected, paste the output of `which pi` into **Settings (`⌘,`) → Engine & Policy** and click **Verify**.

---

## Documentation

### Core English Guides (`docs/en/`)
- [Architecture & Four-Layer Task Memory](docs/en/architecture.md) — Shared `PiTaskCore` layout, three-tier storage isolation, and structured memory
- [External Interop, Event Subscriptions & Automation](docs/en/interop-and-automation.md) — `pitask` CLI, `pitask mcp` (36 tools), Hooks, `pitask_subscribe`, Inbox Auto-Wake, `pitask_log`, and 0-Token Scheduler
- [First-Party Runtimes & Segmented Relay](docs/en/runtimes-and-relay.md) — `pi --mode rpc`, `agy acp`, `codex app-server`, and Flush-then-Relay cross-engine handoff
- [Security, Permissions & Ephemeral Secrets](docs/en/security-and-secrets.md) — Native approval cards, auto-wake guardrails, and `pitask secret` threat model
- [Contributing Guide](CONTRIBUTING.md) & [Engineering Guardrails (`AGENTS.md`)](AGENTS.md)

### Detailed Design Specs (Chinese, `docs/`)
Full internal specifications (`00`–`08`) are also available in Chinese under [`docs/`](docs/) (see [README.zh-CN.md](README.zh-CN.md#设计文档索引)).

---

## Requirements & License

- **OS**: macOS 15.0+ (Sequoia)
- **Toolchain**: Swift 6.0+ / Xcode 16+
- **Runtimes**: [`pi`](https://github.com/earendil-works/pi) (`pi --mode rpc`), with optional support for `agy acp --stdio` and `codex app-server`
- **License**: [MITNC-1.0 (MIT + No Claude)](LICENSE)
