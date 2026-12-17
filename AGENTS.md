# PiTask 开发规范与工程红线（AGENTS.md）

本文件约束所有在 `PiTask` 仓库中参与开发、重构与测试的编码 Agent 及贡献者。任何代码改动必须严格遵守以下边界，禁止自行脑补偏离架构的需求。

---

## 1. 先读再写（Mandatory Reading）

动手写任何一行 Swift 或 TypeScript 代码之前，**必须**按顺序阅读：
0. **[docs/00-工程哲学与核心理念.md](docs/00-工程哲学与核心理念.md)**（**最高指导原则**：所有 UI 交互取舍、代码窗定位与功能裁剪均以此哲学为准绳）
1. [README.md](README.md)
2. [docs/01-产品哲学与总体架构.md](docs/01-产品哲学与总体架构.md)
3. [docs/02-领域数据模型与存储规范.md](docs/02-领域数据模型与存储规范.md)
4. [docs/03-Pi-RPC运行时与单流接力协议.md](docs/03-Pi-RPC运行时与单流接力协议.md)
5. [docs/04-窗口交互与外部解耦通信协议.md](docs/04-窗口交互与外部解耦通信协议.md)
6. [docs/05-分阶段实施路线与开发指南.md](docs/05-分阶段实施路线与开发指南.md)

执行开发任务时，严格按照 `docs/05-分阶段实施路线与开发指南.md` 中的阶段顺序推进，每完成一个子阶段必须保证 `swift build` 与 `swift test` 零警告/零错误通过。

---

## 2. 不可逾越的十大架构红线

### 红线 1：纯原生 macOS Swift 6 + SwiftUI 应用外壳，按需隔离挂载离线 Monaco
- 目标平台为 `macOS 15+`，全面采用 Swift 6 Strict Concurrency（`Sendable`、`actor`、`@MainActor`、`@Observable`）与原生多窗口（`WindowGroup` / `Window` / `MenuBarExtra`）。
- **严禁使用 Electron 或 WebView 套壳主应用**：`TaskWorkspaceWindow`（任务主工作台）、`ProjectManagerWindow`、`EphemeralSecretWindow`、`SchedulerWindow` 必须保持纯原生 SwiftUI（零 `WKWebView` 实例），确保日常仅开任务窗时轻量常驻。
- **唯一指定 `WKWebView` 场景 —— 独立综合代码窗口的离线 Monaco 检视器**：`CodeWorkspaceWindow` 中的代码阅读与完整上下文 Diff 展示**采用本地离线打包的 Monaco Editor**（通过 `WebKit` + 自定义离线 `WKURLSchemeHandler` `pitask-monaco://` 加载 `PiTaskDesignSystem/Resources/Monaco` 静态包，零外网请求；关掉代码窗口即自动销毁 `WKWebView` WebContent 进程）。
- SQLite 直接链接系统内置 `libsqlite3`（`.linkedLibrary("sqlite3")`），保持零臃肿第三方 Swift Package 依赖。

### 红线 2：App 与 CLI 同源共享 `PiTaskCore`
- 所有存储、数据模型、项目注册、任务状态机、Pi RPC 协议管理、Git 只读检视、定时调度、Hooks 与 MCP 逻辑**必须放在 `PiTaskCore`**。
- `PiTaskApp`（GUI）与 `pitask`（CLI）只能作为 `PiTaskCore` 的薄视图层或命令解析层，**严禁在 UI 层和 CLI 层各写一套读写逻辑**。

### 红线 3：仅限官方第一方结构化 stdio 运行时，零配置继承原厂认证与沙箱
- 本项目**仅支持具备官方第一方结构化 stdio 协议的本地运行时**（当前为 `pi --mode rpc` 与 Google Antigravity `agy acp --stdio`，后续通过统一 `AgentStreamDriver` 抽象扩展 `codex app-server`），**严禁终端 ANSI 爬屏、伪终端抓取或 tmux 胶水**。
- **不重复造账号与密钥配置后台**：Pi 沿用用户本机 `pi` 及 `~/.pi/` 原生配置（登录态、API Key、全局 `AGENTS.md`、Skills、MCP）；Antigravity 沿用本机 `agy` 及 `~/.gemini/antigravity-cli`（`agy --login`）。PiTask 仅在会话工具栏通过各运行时结构化协议提供轻量的模型与思考深度切换。
- **充分复用各家官方内置安全沙箱与权限审批机制**（如 ACP `session/request_permission` 直接映射为 PiTask 原生内联确认卡片），不在官方运行时外叠床架屋自写脆弱的 Bash 正则拦截。

### 红线 4：Project-First（`0..N` 代码库，Git 可选）与运行时物理隔离
- **Project 是逻辑主轴，Git 不是前置条件**：一个 Project 可以绑定 `0` 个、`1` 个或多个位于磁盘任意路径的代码库/目录；任务也可以独立于 Git 存在。
- **严禁强制或默认创建 Git Worktree**。
- **运行时与代码库物理隔离**：`pi --mode rpc` 子进程的默认工作目录（`cwd`）**必须设为该 Task 自身的数据工作目录**（`<PiTaskData>/tasks/...`），通过内置 `pitask-bridge.ts` 将关联 Project 的代码库路径注入系统上下文；严禁往用户的业务 Git 仓库内写入 `SPEC.md`、任务草稿或会话记录文件。

### 红线 5：`One Task, One Stream`（单任务单连续流 + 先落盘再原地接力）
- **UI 层严禁在一个 Task 内设计“多会话列表”或“多 Session 标签栏”**：每个任务在界面上统一呈现**一条连续滚动的对话与执行时间线**。
- 底层采用分段 JSONL 存储（`segment-0001.jsonl`, `segment-0002.jsonl`...）。UI 无缝拼接展示所有段（段间仅展示轻量接力分隔条），而 `pi --mode rpc` 进程仅挂载最新活跃段，通过 **Flush-then-Relay（先落盘结构化任务状态，再开启新段注入 `TaskBrief` 硬锚点）** 解决上下文膨胀与压缩漂移。

### 红线 6：对话流零局部 Diff 噪音，代码检视归属独立多项目代码窗
- **严禁在任务中间对话流中渲染局部代码 Diff 片段或文件变更折叠框**。
- 代码查看统一集中在**「独立综合代码窗口（Multi-Project / Multi-Repo Code Window）」**中（包含项目 -> 代码库空间导航、完整目录树、带完整文件上下文的 Diff 检视、提交记录与外部编辑器 Opener）。
- `PiRuntime` 在每轮对话结束（`turn_end`）时发出轻量事件/Hook，若综合代码窗口处于打开状态，自动静默刷新对应仓库的 Git 变更状态。

### 红线 7：子任务即持久化子智能体（Subtask = Persistent Subagent）
- 父任务 AI 通过 `pitask_subtask_spawn` 工具派生子任务时，子任务真实落入左侧任务树并拥有独立的目录与单流。
- **不设人为硬编码并发上限**；仅提供全局配置项 `subtask_dispatch_mode`：
  - `confirm`（默认推荐）：通过原生确认卡片请用户点击同意后自动后台开跑；
  - `auto`：无需人工确认，创建后立即在后台拉起该子任务的 `pi --mode rpc` 流开跑。
- 子任务完成或受阻时向父任务 `Inbox` 投递结果，并按父任务的 `wake_policy`（`manual` / `on_attention` / `always`）决定是否自动唤醒父任务流（空闲发 `prompt`，忙碌发 `follow_up`）。

### 红线 8：不做应用内 UI 插件机制，坚持标准协议双向解耦
- **严禁设计任何 Swift 动态库插件或封闭的自定义 UI 插件 SDK**。
- 外部软件与自研工具一律通过四大开放标准接口与 PiTask 双向交互：
  1. `pitask` CLI（全量支持 `--json`）；
  2. `pitask mcp`（内置 stdio MCP Server）；
  3. 生命周期 `Hooks`（向外部脚本 `stdin` 推送标准 JSON 事件）；
  4. `pitask://` URL Scheme 与 Project/Task 级声明式 External Actions。

### 红线 9：开源国际化与零个人业务污染
- **磁盘目录与文件名一律使用干净英文**（如 `tasks/active/`、`subtasks/`、`snapshots/`、`projects/`），禁止硬编码中文磁盘路径。
- **UI 文案统一走 `Localizable.xcstrings`（支持 `zh-Hans` 与 `en`）**。
- 本仓库为纯粹的通用开源项目，**严禁混入任何个人私有运维业务代码、特定云厂商（如阿里云 SAE/SLS/SSL）、私有网关或个人真实工作数据**。

### 红线 10：严守 MVP 边界，未解禁的延后特性禁止提前开发
以下特性已明确列为 **Phase 2+ 延后项**（详见 `docs/05`），在用户未明确下令开启前，**禁止自行编写相关实现代码**：
- 副屏「全局任务仪表盘独立窗口（Mission Dashboard）」；
- 消耗模型额度的「AI 自动总结与知识提炼归档流水线」（MVP 仅保留基础归档状态切换与人工归档小结字段）；
- `pi` 原生配置（Provider API Key / Auth / 全局 Skills 安装管理）的图形化设置界面。

---

## 3. 工程细节参考源（只读借鉴，严禁耦合）

### 3.1 社区开源 SwiftUI + `pi --mode rpc` 客户端参考
实现 `PiRuntime` 子进程托管、JSONL 流式解析、流式 Markdown 与工具事件状态机时，可参考以下开源实现（详见 `docs/03-Pi-RPC运行时与单流接力协议.md` 第 1~2 节；注意**严禁照搬它们的对话列表式 UI 或多 Harness 兼容层**）：
- **官方协议规范**：`earendil-works/pi`（原 `badlogic/pi-mono`）中的 `packages/coding-agent/docs/rpc.md` 与 `docs/json.md`
- **[`hieunc229/Pie`](https://github.com/hieunc229/Pie)**（PiCode）：原生 macOS SwiftUI 驱动 `pi --mode rpc` 的子进程适配器（`Harness/Adapters`）与流式文本渲染实现
- **[`section9-lab/pi-work`](https://github.com/section9-lab/pi-work)**：轻量原生 SwiftUI 桌面端与 `pi` 工作区桥接实现
- **[`gterzian/uni03C0`](https://github.com/gterzian/uni03C0)** 与 **[`MRL-00/pi-mobile`](https://github.com/MRL-00/pi-mobile)**：macOS `pi --mode rpc` 子进程控制与 `steer` 状态同步参考

### 3.2 本机只读参考代码（通用存储、任务树、Git 与调度实现）
若在本机开发环境中需要参考已验证的 Swift 6 SQLite 封装、确定性 JSON 快照、任务树/宽表清单查询或原生 Git 命令解析实现，可**只读查阅**同级目录下的参考工程（注意只借鉴通用技术手法，绝对不要把私有云/部署/监控模块搬过来，也不要保留旧命名）：
- `/Users/reader/work/code/自研工具集/Workbench/Sources/WorkbenchCore/Storage`
- `/Users/reader/work/code/自研工具集/Workbench/Sources/WorkbenchCore/TaskDomain`
- `/Users/reader/work/code/自研工具集/Workbench/Sources/WorkbenchCore/GitDomain`
- `/Users/reader/work/code/自研工具集/Workbench/Sources/WorkbenchCore/SchedulerEngine`
- `/Users/reader/work/code/自研工具集/Workbench/Sources/WorkbenchCore/UtilitiesDomain/EphemeralConfigStore.swift`（及 `Sources/WorkbenchCLI/Commands/SecretCommands.swift`、`Sources/WorkbenchApp/Modules/UtilitiesModule/EphemeralConfigView.swift` —— 临时环境变量与配置注入槽的直接成熟实现参考）
- `/Users/reader/work/code/自研工具集/Workbench/Sources/WorkbenchDesignSystem/Monaco/MonacoEditorView.swift` 与 `/Users/reader/work/code/自研工具集/Workbench/Resources/monaco-host`（离线 `WKURLSchemeHandler` + Monaco 代码与全文 Diff 视图的直接成熟实现参考）
