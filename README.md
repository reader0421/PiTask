# PiTask

**A Native macOS, Task-First Workspace for Long-Horizon AI Engineering — Built on First-Party Structured Runtimes (`pi --mode rpc`, `agy acp`, `codex app-server`).**

[English](README.md) · [简体中文](README.zh-CN.md)

[![macOS 15+](https://img.shields.io/badge/macOS-15%2B-blue)](#requirements--license)
[![Swift 6](https://img.shields.io/badge/Swift-6.0-orange)](#requirements--license)
[![License: MITNC-1.0](https://img.shields.io/badge/License-MITNC--1.0-green)](LICENSE)

PiTask is a pure native macOS (Swift 6 + SwiftUI) client and task harness designed for engineers who run **multi-day, multi-repository, and stateful workflows** with coding agents. Instead of organizing work around ephemeral chat threads or single-repo Git worktrees, PiTask anchors every agent session to a **Project (`0..N` repos)** and a **persistent Task** with structured memory, a single continuous timeline, and a dedicated multi-repo code window.

![PiTask Main Task Workspace](docs/assets/01-task-workspace.png)

---

## Who Is PiTask For?

Different AI coding tools excel at different workflows:
- If you primarily build single-repo prototypes, run quick one-off chats, or rely on an embedded browser DOM picker for visual frontend iteration, lightweight chat clients or IDE-centric worktree tools are often faster and simpler.
- **PiTask is built for engineers whose work spans multiple repositories, multiple days, and stateful operations**, including:
  - **Full-stack, backend, and systems engineers** maintaining coordinated repositories (API services, admin consoles, mobile clients, infrastructure scripts).
  - **Heavy [`pi`](https://github.com/earendil-works/pi) users** who want a lightweight native macOS GUI, multi-window code review, and persistent task tracking while reusing their existing `~/.pi` setup with zero reconfiguration.
  - **Tech leads and solo builders** juggling parallel initiatives who want AI work to leave behind auditable milestones, checkpoints, and structured verification tables instead of buried chat logs.

---

## 5 Real-World Scenarios Where PiTask Stands Out

### 1. Cross-Repository Feature Delivery Without Worktree Friction
**Scenario**: Rolling out a payment or auth change across `checkout-api`, `merchant-console`, and `infra-deploy` simultaneously.

- **How PiTask handles it**: Group `0..N` local repositories under a single logical **Project**. Each agent runs inside an isolated task workspace directory—so scratch notes, migration logs, and test outputs stay out of your Git working trees—while referencing all bound repositories cleanly.
- **Dedicated Multi-Repo Code Window**: Review full-context files, commit graphs, branch comparisons, and side-by-side diffs across all repositories in one native window powered by an offline local Monaco bundle (unloaded automatically when the window closes).

![PiTask Multi-Project Code Workspace](docs/assets/02-code-workspace.png)

### 2. Multi-Day Migrations & Production Cutovers Without Context Rot
**Scenario**: Executing a multi-day database migration or release cutover with dozens of sequential checks, where a single LLM context window inevitably fills up.

- **One Task, One Stream**: Every task renders as a single continuous timeline instead of splitting into duplicate chat tabs (`Migration (1)`, `Migration (2)`).
- **Flush-then-Relay**: Alongside built-in runtime compaction (`/compact`), PiTask lets you flush structured progress (goals, milestones, checkpoints, blockers, next actions) to local SQLite + JSON snapshots and start a fresh segment inline—even **across runtimes** (`Pi <-> Antigravity ACP <-> Codex`). Older segments remain searchable via `pitask_history` without bloating the active prompt.

### 3. Observable, Persistent Subtasks Instead of Black-Box Subagents
**Scenario**: Splitting a large migration into parallel tracks (e.g., schema migration + dead-letter queue backfill) while keeping visibility and control.

- **Subtask = Persistent Subagent**: When a parent agent spawns a subtask (`pitask_subtask_spawn`), it appears as a real child node in the task tree with its own workspace, timeline, and optional approval gate (`confirm` or `auto` dispatch).
- **Inspect & Steer Anytime**: Click into any running subtask to inspect its progress or send mid-turn guidance (`steer`). When finished, it delivers a structured report to the parent task's **Inbox**, optionally auto-waking the parent stream under transparent time/step/budget caps.

### 4. Structured Verification Matrices & Repo-Optional Planning
**Scenario**: Tracking rollout checklists across staging/canary/production environments, or writing architecture RFCs and incident runbooks with no Git repository attached.

- **Repo-Optional Projects**: Projects do not require a Git repository. You can organize RFCs, investigations, and ops runbooks alongside code projects.
- **Four-Layer Structured Memory**: Track progress with **Milestones (DAG dependencies)**, **Checkpoints**, **Cross-Task Todos**, and **Typed Structured Lists**—wide tables with schema validation (`text`, `number`, `select`, `date`, `link`, `bool`), search, and group-by statistics.

![PiTask Typed Structured Lists](docs/assets/03-structured-lists.png)

### 5. Safe Credential Injection & 0-Token Background Monitoring
**Scenario**: Running staging verification scripts that need API keys or DB URLs, and monitoring a queue or health endpoint every 15 minutes without burning LLM tokens.

- **Ephemeral Secret Slots (`pitask secret`)**: The agent requests named fields; PiTask opens a native masked form (supporting one-click `.env` / JSON / YAML paste, `0600` local-only storage, and automatic TTL expiration). The agent runs commands via `pitask secret exec <slot> -- <cmd>` with streaming output redaction, keeping credentials out of chat prompts, session JSONL logs, and Git repos in normal usage.
  *(Note: Ephemeral Secrets are designed to prevent accidental leakage in daily workflows, not as an adversarial sandbox against an agent with host shell access.)*
- **0-Token Deterministic Scheduler**: Run recurring shell health checks locally at zero token cost. Results only enter a task's Inbox (and wake the agent if configured) when a failure or configured condition triggers.

| Ephemeral Secret Slots (`0600` + TTL) | 0-Token Deterministic Shell Scheduler |
| :---: | :---: |
| ![Ephemeral Secrets](docs/assets/04-ephemeral-secrets.png) | ![0-Token Scheduler](docs/assets/05-scheduler.png) |

---

## Key Features at a Glance

- **Pure Native macOS Multi-Window App**: Built with Swift 6 + SwiftUI (`macOS 15+`) and system `libsqlite3`. Lightweight memory footprint for daily task work; offline Monaco (`WKURLSchemeHandler`) is loaded only inside the Code Workspace window.
- **First-Party Structured Runtimes Only**: Directly integrates `pi --mode rpc`, Google Antigravity `agy acp --stdio`, and `codex app-server` over structured stdio JSON protocols—no terminal ANSI scraping or tmux wrappers.
- **Zero-Config Native Auth Reuse**: Inherits your existing `~/.pi` (providers, auth, global `AGENTS.md`, skills, MCP), `~/.gemini/antigravity-cli`, and `~/.codex` configurations out of the box.
- **Quick Temporary Sessions (`⌘⇧N`)**: Start an ad-hoc session without picking a project, reference registered projects on demand (`@project:`, `@task:`, `@file:`), and promote to a full persistent task (`⌘⇧P`) whenever the work grows.
- **Open Interop, Zero Closed UI Plugins**: Share a single `PiTaskCore` engine across GUI and CLI, and integrate with any external tool via:
  - `pitask` CLI (full `--json` output across all commands)
  - `pitask mcp` (built-in stdio MCP server with 36 tools)
  - Lifecycle Event `Hooks` (JSON event delivery over `stdin`)
  - `pitask://` URL Scheme & declarative External Actions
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

### Build & Install PiTask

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

## Architecture Overview

PiTask is organized as a single Swift 6 package where GUI and CLI share one source of truth:

- **`PiTaskCore`** — Shared core library (`Storage`, `ProjectDomain`, `TaskDomain`, `PiRuntime`, `GitDomain`, `SecretDomain`, `SchedulerDomain`, `InteropDomain`)
- **`PiTaskDesignSystem`** — Native SwiftUI design system, streaming Markdown renderer, structured status cards, and offline Monaco code/diff host (`pitask-monaco://`)
- **`PiTaskCLI` (`pitask`)** — Native CLI for terminal workflows, scripts, hooks, and the bundled `pitask-bridge.ts` Pi extension
- **`PiTaskApp` (`PiTask.app`)** — Native macOS multi-window desktop client + lightweight `MenuBarExtra`

---

## Documentation

Deep-dive technical and architectural specifications (currently in Chinese):

0. [00 · Engineering Philosophy & Scope Boundaries](docs/00-工程哲学与核心理念.md)
1. [AGENTS.md](AGENTS.md) — Engineering guidelines and architectural guardrails
2. [01 · Product Architecture & Module Layout](docs/01-产品哲学与总体架构.md)
3. [02 · Domain Data Model & SQLite/Snapshot Storage](docs/02-领域数据模型与存储规范.md)
4. [03 · Pi RPC Runtime & Segmented Stream Relay Protocol](docs/03-Pi-RPC运行时与单流接力协议.md)
5. [04 · Multi-Window UX & External Interop Protocols](docs/04-窗口交互与外部解耦通信协议.md)
6. [05 · Phased Implementation Roadmap](docs/05-分阶段实施路线与开发指南.md)
7. [06 · Security & Permission Design](docs/06-安全与权限设计.md)
8. [07 · Multi-Runtime Integration via ACP](docs/07-通过ACP接入Gemini可行性报告.md)

---

## Requirements & License

- **OS**: macOS 15.0+ (Sequoia)
- **Toolchain**: Swift 6.0+ / Xcode 16+
- **Runtimes**: [`pi`](https://github.com/earendil-works/pi) (`pi --mode rpc`), with optional support for `agy acp --stdio` and `codex app-server`
- **License**: [MITNC-1.0 (MIT + No Claude)](LICENSE)
