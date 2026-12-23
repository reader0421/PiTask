# PiTask Architecture & Core Model

PiTask is a pure native macOS (Swift 6 + SwiftUI) task-first workspace and harness built around a single shared core library (`PiTaskCore`). Both the desktop app (`PiTask.app`) and the native CLI (`pitask`) read and write through the exact same domain layer—there is no duplicated business logic between UI and CLI.

---

## 1. Module Layout

```text
Sources/
├── PiTaskCore/           # Shared domain engine (SQLite WAL, Snapshots, Projects, Tasks, Runtimes, Git, Secrets, Scheduler, MCP, Hooks)
├── PiTaskDesignSystem/   # Native SwiftUI components, streaming Markdown, and offline Monaco host (pitask-monaco://)
├── PiTaskCLI/            # Native `pitask` CLI (full `--json` output, `pitask mcp`, `pitask doctor`)
└── PiTaskApp/            # Native macOS multi-window SwiftUI app + MenuBarExtra
```

### Single Main Workspace + Purpose-Built Singleton Windows
- Instead of opening one heavy IDE window per repository or worktree (which quickly causes window sprawl and high RAM usage), PiTask uses **one unified singleton `TaskWorkspaceWindow`** to manage all projects and parallel tasks.
- Companion workspaces (`CodeWorkspaceWindow`, `GlobalLogsWindow`, `GlobalListsWindow`, `EphemeralSecretWindow`, `SchedulerWindow`, `ProjectManagerWindow`) are **purpose-built singleton windows** designed for multi-monitor workflows—open only when needed, with optional pop-out windows for individual repositories (`code-repo`), task details (`task-detail`), or long Markdown documents (`markdown-reader`).
- All task and management windows are **100% native SwiftUI** (zero `WKWebView` overhead during daily task execution). **Only `CodeWorkspaceWindow`** mounts a local offline Monaco bundle via a custom `WKURLSchemeHandler` (`pitask-monaco://`, zero external network requests). Closing the Code window terminates its WebContent process automatically.

---

## 2. Three-Tier Storage & Physical Isolation

PiTask keeps runtime artifacts cleanly separated from your business Git repositories:

1. **User Data Workspace (`<PiTaskData>`, default `~/PiTask`, override `PITASK_DATA_DIR`)**
   - `pitask.json` — Global config, runtime preferences, and external editor openers.
   - `projects/` — Project definitions (`0..N` local repository bindings).
   - `tasks/<task-id>/` — Isolated per-task working directory (`README.md`, scratch files, `artifacts/`). Agents execute with `cwd` set here rather than polluting your Git repositories.
   - `snapshots/` — Deterministic canonical JSON snapshots exported atomically from SQLite so the entire workspace can be rebuilt cleanly via `pitask rebuild`.
2. **Machine-Local Runtime (`~/Library/Application Support/PiTask`, override `PITASK_APP_SUPPORT_DIR`)**
   - `pitask.sqlite` — Primary SQLite WAL database (`libsqlite3`).
   - `streams/<task-id>/segment-NNNN.jsonl` — Segmented raw session logs.
   - `ephemeral-configs/` — Local-only `0700`/`0600` ephemeral secret slots.
   - `logs/` — Persistent managed stdout streams (`pitask_log`).
   - `pitask.sock` — Local Unix Domain Socket for instant CLI/MCP → GUI updates.
3. **Machine-Local Caches (`~/Library/Caches/PiTask`)**

---

## 3. Four-Layer Structured Task Memory

Instead of relying solely on a raw linear chat log, every task maintains four complementary memory layers:

1. **Raw Segmented Streams (`segment-NNNN.jsonl`)**: Full verbatim conversation & tool history across segments, searchable on demand via `pitask_history` (`expand_top`).
2. **Process Artifacts (`tasks/<id>/artifacts/` & `pitask_log`)**: Scratch scripts, analysis drafts, and persistent live stdout logs stay inside the task workspace; only vetted code and permanent docs enter your Git repos.
3. **Structured State (SQLite + JSON Snapshots)**:
   - **Task Tree**: Persistent parent/child subtasks.
   - **Milestones DAG**: Dependency-aware stages with cycle detection and automatic `Ready` / `Blocked/Wait` status computation.
   - **Checkpoints**: Chronological progress heartbeats (`ok` / `warn` / `error` + percentage).
   - **Inbox & Subscriptions**: Async delivery from subtasks, scheduled jobs, and external webhooks.
   - **Todos & Typed Structured Lists**: Cross-task action items and schema-validated wide tables (`text`, `number`, `select`, `date`, `link`, `bool`).
4. **Progressive Context Injection (`TaskBrief`)**: On turn 1 (or after a segment relay), PiTask injects only a compact structured index rather than dumping every log or unrelated project into the system prompt.
