# PiTask

**A Native macOS, Task-First, Long-Horizon Agent Harness Built on First-Party Structured Runtimes (`pi --mode rpc` & `agy acp`).**  
**基于官方第一方结构化运行时（`Pi RPC` 与 Google Antigravity `agy acp`）的原生 macOS（SwiftUI）结构化长任务 Agent 客户端与运行时。**

---

## Why PiTask?（核心定位与差异化）

当前主流的 AI Agent 客户端主要分为两类：**对话列表优先（Chat-First）** 的聊天套壳应用，以及 **单仓库/Worktree 优先（Repo/IDE-First）** 的重型 Electron 编辑器。当面对跨天/跨周、跨多个代码库（甚至无代码库）、多任务并行的真实复杂工程时，这两类范式都会迅速陷入上下文腐化与注意力碎片化。

**PiTask** 开辟第三种开源工程范式 —— **Project-Anchored · Task-Structured · One Task, One Stream**：

1. **Project-First, Repo-Optional（以项目为主轴，解绑单 Git 仓与 Worktree）**
   - 一个逻辑 `Project` 可挂载 `0..N` 个位于磁盘任意位置的独立代码库（后端、前端、客户端、脚本仓），也可完全不绑定 Git 仓库（架构规划、线上巡检、调研分析）。
   - **运行时与代码库物理隔离**：`pi` 默认运行在独立的 `Task` 工作目录中，大量临时的、高频试错的过程数据留在 Task 内管理，避免向干净的代码库倾倒草稿文件或制造多仓 Worktree 合并负担；只有经过过滤与验证的最终代码和可沉淀知识，才落入代码库。
2. **Task-Structured Memory & Progressive Disclosure（四层结构化任务记忆与渐进式上下文披露）**
   - 内置**父子任务树（Task Tree）**、**里程碑依赖图（Milestones DAG）**、**检查点心跳（Checkpoints）**、**异步收件箱（Inbox）**、**跨任务待办（Todos）** 与 **强类型宽表清单（Structured Lists）**，状态持久化于本地 SQLite（WAL）并原子导出为确定性 JSON 快照（`snapshots/`）。
   - **薄提示词与按需回溯（Unhobbled Harness）**：首轮仅注入精炼的结构化进度索引（`TaskBrief Index`），已绑定主项目的任务默认折叠无关项目目录；内置 `pitask-bridge.ts` 将工具按领域收敛为紧凑的多动作宽工具（支持 `pitask_history` 跨分段单跳检索展开 `expand_top`、`pitask_milestone` 原子复合记账），减少常驻 Schema 噪音与多轮往返。
3. **One Task, One Stream（单任务单连续流 + 原地结构化接力）**
   - 减少“多任务 × 多会话标签”带来的二维注意力碎片化：点开任何任务，界面统一呈现**一条连续滚动的对话与执行时间线**（左侧悬浮结构化锚点导航栏可一键定位任意交接段、里程碑、检查点或回执）。
   - 底层采用分段式会话存储（Segmented Stream）与 **Flush-then-Relay（先落盘结构化状态、再原地换血接力）** 机制（亦支持**跨引擎分段接力** `Pi <-> Antigravity (agy)`、限流兜底直切与一键生成外部 Agent MCP 接管提示词 `pitask task handoff-prompt`）。**结构化接力与 Pi 内置自动压缩（`/compact`）是并存关系**：分段内部仍由运行时处理常规上下文增长；跨分段时通过结构化接力把目标、里程碑与关键结论落盘后开启新分段，显著缓解长任务的目标漂移与细节丢失。
4. **Subtask as Persistent Subagent & Calibrated Auto-Wake（持久化子任务 + 透明资源信号自动唤醒）**
   - 摒弃黑盒、一次性、用完即毁的临时内存 Subagent；父任务 AI 派生的分支工作直接成为任务树中真实可见、可随时检视、可中途插话纠偏（`steer`）的**子任务（Subtask）**。
   - 配合 **Inbox 可选自动唤醒（Auto-Wake）**、**主动订阅快通道（`pitask_subscribe`）**、**持久化实时输出流（`pitask_log`）** 与 **0-Token 确定性定时调度（Scheduler）**，实现长周期后台闭环；自动唤醒轮向模型透明暴露时间与步数预算（支持受限模式只读白名单 `auto_wake_allowed_bash_prefixes` 与触顶后的结构化落盘宽限窗口）。
5. **Pure Native macOS Multi-Window & Zero-Plugin Open Interop（纯原生多窗口 + 降低泄露的临时凭据槽 + 标准协议互联）**
   - 纯 Swift 6 + SwiftUI 原生多窗口外壳（非 Electron 整壳应用），常驻内存轻量，专为多显示器并行工作流设计：任务主工作台窗保持纯原生零 WebView 开销；**独立综合代码窗口**按需挂载**本地离线 Monaco（`WKURLSchemeHandler`）**提供专业级全文语法高亮与完整上下文 Side-by-Side / Inline Diff 检视，关窗即释放进程。
   - **内置降低误泄露的「临时环境变量 / 凭据注入槽（`pitask secret`）」**：AI 按字段声明申请配置槽 -> 自动唤起原生 SwiftUI 掩码表单供人工填写（支持一键粘贴 `.env` / JSON / YAML，`0700`/`0600` 权限落盘，默认 24h TTL 到期自动销毁） -> AI 通过 `pitask secret exec <slot> -- <cmd>` 注入子进程执行并对输出做反向脱敏，**在正常使用路径下避免明文进入对话上下文、`.jsonl` 会话日志或代码仓**。
     - **威胁模型说明**：该机制旨在防范日常研发中的**误泄露**（如在聊天框粘贴密钥、脚本报错堆栈意外打印密钥），**不构成对抗性安全沙箱**——由于 `pi` 进程具备本机 `bash` 执行权限，它无法阻止模型主动越权读取本机文件。
   - 零配置直接复用本机原生认证与安全沙箱：Pi 沿用 `~/.pi`（Provider / Auth / Skills / MCP），Google Antigravity 沿用 `~/.gemini/antigravity-cli`（`agy --login`），权限请求直接映射为 PiTask 原生内联审批卡片。
   - 不设封闭 UI 插件沙盒：通过原生 `pitask` CLI（`--json`）、内置 `pitask mcp`、领域与运行时 `Hooks`、`pitask://` URL Scheme 与任何外部自研软件或脚本双向解耦协作。

---

## Architecture Overview（模块全景）

- **`PiTaskCore`（App 与 CLI 同源共享的唯一核心库）**
  - `Storage` — SQLite WAL 引擎、确定性 JSON 快照导出与 `pitask rebuild` 重建、磁盘路径规范、静态 Harness 结构债审计器（`HarnessAuditor`）
  - `ProjectDomain` — 项目与 `0..N` 代码库注册、按需项目发现（Index / Search / Context / Path）、外部编辑器 Opener 与 External Actions
  - `TaskDomain` — 任务树、里程碑 DAG、Checkpoint、Inbox（`ref` 幂等去重 + 唤醒策略）、Todo、强类型宽表清单、持久实时日志流（`LogStreamStore`）、主动事件订阅通道（`SubscriptionStore`）与外部 MCP 接力提示组装
  - `PiRuntime` — 统一 `AgentStreamDriver` 运行时抽象（`pi --mode rpc` 与 `agy acp --stdio`，后续可扩展 `codex app-server`）、严格字节级 JSONL 帧路由、Segmented Stream 跨引擎接力与联合历史检索、任务作用域 MCP 旁路胶囊回传、子任务派生调度、带透明时钟预算的自动唤醒协调器、本地 Token 用量统计聚合
  - `GitDomain` — 多项目/多代码库 Git 状态扫描、完整文件上下文 Diff、提交历史、文件树与检索
  - `SecretDomain` — 降低误泄露的临时环境变量与临时文件注入槽（TTL 自动过期销毁、零落盘 `stdin` 直注与多槽注入、`pitask secret exec` 流式反向脱敏）
  - `SchedulerDomain` — 0-Token 纯脚本定时执行引擎、运行流水与异常入箱投递
  - `InteropDomain` — 生命周期 `Hooks` 异步分发引擎、`pitask mcp` stdio 协议服务（36 个外部标准工具，含 `pitask_log` 托管日志流）、Unix Domain Socket 通知广播与受控远程回复桥接
- **`PiTaskDesignSystem`**：原生 SwiftUI 共享组件（配色与排版、流式 Markdown、原生结构化状态卡片）+ 仅供独立代码窗口按需加载的本地离线 Monaco 代码/Diff 检视组件（`pitask-monaco://`）
- **`PiTaskCLI`（`pitask`）**：统一原生命令行工具，供终端、外部软件、Hooks 以及内置 `pitask-bridge.ts` 扩展调用
- **`PiTaskApp`（`PiTask.app`）**：原生 macOS 多窗口客户端 + `MenuBarExtra` 轻量常驻入口（内置 `Localizable.xcstrings` 中英双语）

---

## Documentation Index（核心理念与设计文档索引）

> **建议从 `00` 号文档读起**：了解不同 AI 编程范式的适用边界——哪些场景更适合轻量的对话列表或单仓多 Worktree 工具，哪些跨项目、重状态、长周期的全生命周期生产工程更适合使用 PiTask。

0. **[00 · 工程哲学与适用边界（必读总纲）](docs/00-工程哲学与核心理念.md)** — **核心理念**：适用场景边界、注意力带宽保护、AI 时代自顶向下代码审阅机理、过程与沉淀分离、单流优先与开放互联生态观
1. [AGENTS.md](AGENTS.md) — **开发必读**：工程红线、范围护栏与 AI 开发执行准则
2. [01 · 产品哲学与总体架构](docs/01-产品哲学与总体架构.md) — 范式对比、三层存储边界、Swift Package 工程布局与国际化规范
3. [02 · 领域数据模型与存储规范](docs/02-领域数据模型与存储规范.md) — `<PiTaskData>` 目录规范、完整 SQLite Schema、JSON 快照与 Swift 核心模型契约
4. [03 · Pi RPC 运行时与单流接力协议](docs/03-Pi-RPC运行时与单流接力协议.md) — `pi --mode rpc` 字节帧规范、Segmented Stream 原地接力状态机、子任务派生、Inbox 自动唤醒与内置 `pitask-bridge.ts` 规范
5. [04 · 窗口交互与外部解耦通信协议](docs/04-窗口交互与外部解耦通信协议.md) — 原生多窗口交互边界（无内联局部 Diff 原则、独立多项目代码窗）、`pitask` CLI、`pitask mcp`、`Hooks` 与 `pitask://` 协议
6. [05 · 分阶段实施路线与开发指南](docs/05-分阶段实施路线与开发指南.md) — 面向逐步落地的里程碑拆分（M0 ~ M7）、验收标准与明确延后清单
7. [06 · 安全与权限设计](docs/06-安全与权限设计.md) — 面向本机开发环境的分层授权、高风险操作确认与降级原则
8. [07 · 通过 ACP 接入 Gemini 可行性与架构评估](docs/07-通过ACP接入Gemini可行性报告.md) — `AgentStreamDriver` 统一第一方结构化运行时抽象、`agy acp` 四大深度集成闭环与演进记录
9. [08 · 多节点协同与跨端中继设计](docs/08-多节点协同与跨端中继设计.md) — Phase 2+ 目标架构：常驻无头节点 `pitaskd`、零信任出站中继 `pitask-hub`、单写者游标同步与通用管道边界

---

## Quick Start（快速开始）

> **重要前置条件**：PiTask 直接基于本机 [`pi`](https://github.com/badlogic/pi-mono) 运行时（`pi --mode rpc`）并**零配置复用 `~/.pi` 下的认证信息、模型 Provider 与 Skills**。在首次使用 PiTask 发送任务前，请务必先在终端安装 `pi` 并完成登录认证。

### 1. 安装并登录 `pi`（必需）

```bash
# 1) 安装 pi CLI（Node.js 20+）
npm install -g @mariozechner/pi-coding-agent

# 2) 确认 pi 已在 PATH 中可用
pi --version

# 3) 启动 pi 并完成登录认证（或在 ~/.pi 中配置好你的模型 Provider / API Key）
pi
# 进入交互界面后执行 /login 按提示完成授权登录，确认可正常对话后输入 /quit 退出
```

### 2. 构建并安装 PiTask

```bash
git clone https://github.com/reader0421/PiTask.git
cd PiTask

# 编译 Release 版本，自动安装 CLI (~/.local/bin/pitask) 并打包 ~/Applications/PiTask.app
./scripts/build-and-install.sh
```

### 3. 检查运行环境并启动

```bash
# 校验工作区目录、SQLite 与 pi 运行时路径
pitask doctor

# 可选：静态审计所有绑定仓库 AGENTS.md、自定义 Skill 目录及请求快照中的提示词/工具结构债
pitask doctor --harness-audit [--path ~/.agents/skills]

# 启动 PiTask 原生 macOS 客户端
open ~/Applications/PiTask.app
```

> **提示**：如果你的 `pi` 安装在 `nvm` / `volta` / `fnm` 等自定义路径下导致应用内未自动找到，可在 PiTask **设置（`⌘,`）→ Pi 引擎与策略** 中填写 `which pi` 的绝对路径并点击「检测」。

---

## Temporary Sessions & Project Discovery（临时会话与项目发现）

按 **⌘⇧N** 直接提问，无需选项目或填写标题。会话有自己的工作目录，不计入任务；**⌘N** 仍新建正式任务。设置中可选启用全局 **⌃⌥⌘N**（需 PiTask 正在运行）。

- 直接提及已登记的项目名、别名或 slug。AI 先看到精简索引，再按需查询仓库和规范。额外引用不改变任务主项目，也不授予额外权限。
- 要持续跟进时按 **⌘⇧P**，确认标题、主项目和保留的项目引用。历史、附件及工作文件随会话转入任务。CLI 和 AI 只能请求确认。
- 关闭窗口不会删除会话。默认 7 天未使用后自动清理，可固定保留，或在设置中将天数设为 0 关闭。**临时不等于沙盒：丢弃不会撤销仓库修改或其他外部操作。**

其他工具也可直接使用 `pitask project index --json`、`pitask project search <query> --json`、`pitask project context <ref> --json` 和 `pitask project path <project>/<repo> --json`；内置 `pitask-bridge.ts` 统一通过合并后的 `pitask_project(action="list"|"search"|"context"|"path")` 按需调用，对外 `pitask mcp` 则保持 `pitask_project_list/search/context/path` 完整兼容。详见 [实施路线说明](docs/05-分阶段实施路线与开发指南.md)。

## Conversation & Collaboration（会话与协作）

- 在输入框键入 `@` 搜索项目、任务和当前工作目录文件。`@项目`、`@任务`、`@文件` 可限定类型，英文使用 `@project:`、`@task:`、`@file:`。用 ↑↓ 选择，Tab 或回车插入，Esc 关闭。引用只插入标题和 ID 或相对路径，不会自动发送跨任务消息或上传文件内容。
- 新建任务可选执行模型和推理等级，子任务可继承父任务当前模型。留空使用 Pi 默认值；已保存的会话继续使用自己的模型。压缩时可编辑草稿，完成后再发送。点击实时输出卡片打开右侧「输出」。
- 在任务详情 → 收件箱 → **发给其他任务**，按标题或 ID 搜索，可附带本任务检查点摘要。接收任务的策略决定是否自动唤醒。使用「回复」只投递，不触发回唤。

---

## References & Further Reading（设计参考与参考文献）

PiTask 在 **Harness 减负（薄提示词 + 厚确定性护栏 + 宽工具收敛）** 与 **四层渐进式任务记忆（分段原始 JSONL + 结构化状态 + 轻量索引 + 按需历史检索）** 上的工程实践，深受以下两篇 Agent Harness 与记忆架构研究启发：

1. **Lance Martin (Anthropic)**, *[Unhobbling agent harnesses](https://claude.dev/blog/unhobbling-agent-harnesses/)*, Claude Developer Blog (2026).  
   探讨前沿模型时代如何识别并拆除过时的 Harness 负资产（逐步审查、强制子代理委派、验证仪式、过窄工具、隐藏资源时钟与提示词大力丸），转向清晰的领域边界与静态 `harness-audit` 审计。
2. **Lance Martin (Anthropic Engineering)**, *[The components of agent memory](https://www.anthropic.com/engineering/the-components-of-agent-memory)*, Anthropic Engineering Blog (2026)（及配套上下文工程指南 *[The new rules of context engineering for Claude 5 generation models](https://claude.com/blog/the-new-rules-of-context-engineering-for-claude-5-generation-models)*）.  
   阐述智能体跨会话四层记忆层级（原始会话流 $\rightarrow$ 过程记录 $\rightarrow$ 结构化表征 $\rightarrow$ 渐进式注入上下文）以及“精简索引 + 按需底层检索”与离线记忆整理（Dreaming）的架构范式。

---

## Requirements & License

- **OS**: macOS 15.0+ (Sequoia)
- **Toolchain**: Swift 6.0+ / Xcode 16+
- **Agent Runtimes**:
  - [`pi`](https://github.com/badlogic/pi-mono) (`@mariozechner/pi-coding-agent` / `@earendil-works/pi-coding-agent` supporting `pi --mode rpc`) installed in `PATH` and authenticated (`pi` -> `/login` or `~/.pi`)
  - Optional: Google Antigravity CLI (`agy acp --stdio`) installed in `PATH` and authenticated via `agy --login` (`~/.gemini/antigravity-cli`)
- **License**: [MIT](LICENSE)
