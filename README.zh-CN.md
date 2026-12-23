# PiTask

**基于官方第一方结构化运行时（`pi --mode rpc`、`agy acp`、`codex app-server`）的原生 macOS 结构化长任务 Agent 工作台。**

[English](README.md) · [简体中文](README.zh-CN.md)

[![macOS 15+](https://img.shields.io/badge/macOS-15%2B-blue)](#环境要求与协议)
[![Swift 6](https://img.shields.io/badge/Swift-6.0-orange)](#环境要求与协议)
[![License: MITNC-1.0](https://img.shields.io/badge/License-MITNC--1.0-green)](LICENSE)

PiTask 是一款纯原生 macOS（Swift 6 + SwiftUI）桌面端与任务运行时，专为**跨天/跨周、多代码库协作、有状态推进**的工程研发与运维场景设计。它以**逻辑项目（`0..N` 个代码库）**与**持久化任务**为组织主轴，为每个任务提供结构化记忆、单条连续时间线以及独立的多仓代码审阅窗口。

![PiTask 主任务工作台](docs/assets/01-task-workspace.png)

---

## 适合谁使用？

不同形态的 AI 编程工具各有擅长：
- 如果你的工作主要是单仓库原型搭建、轻量一次性问答，或重度依赖内置浏览器 DOM 拾取来做视觉前端微调，轻量的对话式客户端或 IDE 内置 Worktree 工具通常会更直接轻便。
- **PiTask 更适合面对多仓库、长周期、重状态核验的工程团队与个人开发者**：
  - **全栈 / 后端 / 系统工程师**：日常同时维护后端 API、管理后台、客户端、基础设施脚本等多个关联仓库。
  - **[`pi`](https://github.com/earendil-works/pi) 重度用户**：希望在零配置复用本机 `~/.pi`（模型、登录态、Skills、MCP）的前提下，获得轻量原生 macOS GUI、多窗口代码检视与长任务进度沉淀。
  - **Tech Lead 与独立开发者**：多任务并行推进，希望 AI 协作产出可追溯的里程碑、检查点与结构化核验表，而不是淹没在海量聊天记录里。

---

## 5 个核心差异化场景

### 1. 跨多代码库联动交付，无需维护多份 Git Worktree
**典型场景**：一次支付或鉴权改造同时涉及 `checkout-api`、`merchant-console` 与 `infra-deploy` 三个独立仓库。

- **Project-First（0..N 仓库）**：在一个逻辑 `Project` 下挂载磁盘任意位置的多个代码库，Agent 运行在独立的任务数据目录中，过程草稿与测试日志不污染业务仓库，无需为每个任务创建和清理多份 Worktree。
- **独立多项目代码窗口**：所有关联仓库的目录树、提交图谱、分支对比和完整上下文 Diff 集中在一个独立代码窗内检视（内置本地离线 Monaco 编辑器，关窗即释放 WebView 进程），对话流保持清爽无局部 Diff 噪音。

![PiTask 独立多项目代码窗口](docs/assets/02-code-workspace.png)

### 2. 跨天/跨周长任务与大版本割接，防止上下文腐化
**典型场景**：持续数天的数据库平滑迁移或大版本上线割接，包含数十个前后依赖的核验步骤，单次上下文窗口不可避免地会撑满。

- **单任务单连续流（One Task, One Stream）**：点开任何任务都只呈现一条连续滚动的时间线，避免同一个任务裂变出多个重名会话标签。
- **先落盘再原地接力（Flush-then-Relay）**：与运行时内置压缩（`/compact`）并存；需要换血时先把目标、里程碑、检查点、阻塞项和下一步动作结构化落盘，原地开启新分段继续执行，并支持**跨引擎接力**（`Pi <-> Antigravity ACP <-> Codex`）。历史分段可通过 `pitask_history` 按需检索，不拖累活跃上下文。

### 3. 可观测、可纠偏的持久化子任务（而非黑盒 Subagent）
**典型场景**：把主迁移任务拆出“数据库表结构变更”和“历史死信队列回补”两个子方向并行推进，同时需要随时查看细节与中途干预。

- **子任务即持久化子智能体**：父任务通过 `pitask_subtask_spawn` 派生的分支工作直接落入左侧任务树，拥有独立工作目录与时间线，支持 `confirm`（人工确认后开跑）或 `auto`（自动后台开跑）策略。
- **随时检视与中途插话（Steer）**：可随时点进子任务查看进度或发送纠偏指令；子任务完成后自动向父任务 `Inbox` 投递结构化回执，并按预算与策略自动唤醒父流。

### 4. 结构化核验宽表与无代码库任务
**典型场景**：上线前跨环境（staging / canary / production）逐项核对服务状态，或进行架构 RFC 评审、故障演练手册编写等不绑定 Git 仓库的工作。

- **Git 可选（Repo-Optional）**：不绑定任何代码库也能创建项目和任务，统一管理架构调研、排障文档与研发任务。
- **四层结构化任务记忆**：内置**里程碑依赖图（Milestones DAG）**、**检查点（Checkpoints）**、**跨任务待办（Todos）**与**强类型宽表清单（Structured Lists）**，支持字段校验（`text`、`number`、`select`、`date`、`link`、`bool`）、全文搜索与分组统计。

![PiTask 强类型结构化清单](docs/assets/03-structured-lists.png)

### 5. 降低误泄露的临时凭据槽 + 0-Token 定时巡检
**典型场景**：联调测试脚本需要临时传入 API Key / 数据库连接串，或每隔 15 分钟巡检一次死信队列深度而不想白白消耗模型 Token。

- **临时环境变量 / 凭据注入槽（`pitask secret`）**：AI 按字段名申请槽位，PiTask 弹出原生掩码表单供人工填写（支持一键粘贴 `.env` / JSON / YAML，`0600` 权限仅存本机，TTL 到期自动销毁）；AI 通过 `pitask secret exec <slot> -- <cmd>` 注入执行并对输出做流式反向脱敏，在正常路径下避免明文进入对话上下文、会话日志或代码库。
  *（安全边界说明：该能力旨在防范日常研发中的误泄露，不构成对抗性安全沙箱——在 Agent 具备本机 Shell 权限的前提下无法阻止主动越权读取。）*
- **0-Token 确定性脚本调度器**：在本地按周期执行纯 Shell 巡检脚本，零 Token 消耗；仅在触发报错或设定条件时向任务 `Inbox` 投递告警并按策略唤醒 AI。

| 临时凭据注入槽（`0600` + TTL） | 0-Token 确定性脚本调度器 |
| :---: | :---: |
| ![临时凭据注入槽](docs/assets/04-ephemeral-secrets.png) | ![0-Token 定时调度器](docs/assets/05-scheduler.png) |

---

## 核心特性一览

- **纯原生 macOS 多窗口体验**：Swift 6 + SwiftUI（`macOS 15+`）+ 系统内置 `libsqlite3`，日常常驻内存轻量；仅在打开独立代码窗口时按需加载本地离线 Monaco（`WKURLSchemeHandler`）。
- **仅接入官方第一方结构化运行时**：通过标准 stdio JSON 协议接入 `pi --mode rpc`、`agy acp --stdio` 与 `codex app-server`，告别终端 ANSI 爬屏与脆弱胶水脚本。
- **零配置复用原厂认证与生态**：无缝沿用 `~/.pi`（Provider、登录态、全局 `AGENTS.md`、Skills、MCP）、`~/.gemini/antigravity-cli` 与 `~/.codex`。
- **轻量临时会话（`⌘⇧N`）**：随时发起临时提问，通过 `@project:` / `@task:` / `@file:`（或 `@项目` / `@任务` / `@文件`）按需引用上下文；需要长期跟进时按 `⌘⇧P` 一键晋升为正式任务。
- **开放标准互联，无封闭 UI 插件**：GUI 与 CLI 共享同一 `PiTaskCore` 核心库，通过 `pitask` CLI（全量 `--json`）、内置 `pitask mcp`（36 个标准工具）、生命周期 `Hooks` 与 `pitask://` URL Scheme 与外部脚本和工具双向协作。
- **中英双语界面**：完整支持英文与简体中文，默认跟随系统语言，亦可在设置中手动切换。

---

## 快速开始

### 前置条件

PiTask 直接调用本机 [`pi`](https://github.com/earendil-works/pi) 运行时（`pi --mode rpc`）并复用 `~/.pi` 配置。

```bash
# 1. 安装 pi CLI（需 Node.js 20+）
npm install -g @mariozechner/pi-coding-agent

# 2. 确认 pi 已在 PATH 中可用
pi --version

# 3. 启动 pi 并完成登录认证（或在 ~/.pi 中配置好模型 Provider / API Key）
pi
# 进入交互界面后执行 /login 完成授权，确认可正常对话后输入 /quit 退出
```

*（可选）* 如本机已安装并登录 `agy`（`agy --login`）或 `codex`，PiTask 会自动探测并支持一键切换与跨引擎接力。

### 构建并安装

```bash
git clone https://github.com/reader0421/PiTask.git
cd PiTask

# 编译 Release 版本，自动安装 CLI (~/.local/bin/pitask) 并打包 ~/Applications/PiTask.app
./scripts/build-and-install.sh
```

### 检查环境并启动

```bash
# 校验工作区目录、SQLite 与运行时路径
pitask doctor

# 可选：静态审计绑定仓库 AGENTS.md 与自定义 Skill 的提示词/工具结构债
pitask doctor --harness-audit

# 启动 PiTask 原生 macOS 客户端
open ~/Applications/PiTask.app
```

> **提示**：如果 `pi` 安装在 `nvm` / `fnm` / `volta` 等自定义路径下未被自动发现，可在 **设置（`⌘,`）→ 引擎与策略** 中填入 `which pi` 的绝对路径并点击「检测」。

---

## 模块架构

- **`PiTaskCore`**：App 与 CLI 共享的唯一核心库（`Storage`、`ProjectDomain`、`TaskDomain`、`PiRuntime`、`GitDomain`、`SecretDomain`、`SchedulerDomain`、`InteropDomain`）
- **`PiTaskDesignSystem`**：原生 SwiftUI 组件库、流式 Markdown 渲染、状态卡片以及仅供代码窗口按需加载的离线 Monaco 检视组件（`pitask-monaco://`）
- **`PiTaskCLI`（`pitask`）**：统一命令行工具，供终端、外部脚本、Hooks 及内置 `pitask-bridge.ts` 扩展调用
- **`PiTaskApp`（`PiTask.app`）**：原生 macOS 多窗口桌面客户端 + `MenuBarExtra` 轻量常驻入口

---

## 设计文档索引

0. [00 · 工程哲学与适用边界](docs/00-工程哲学与核心理念.md)
1. [AGENTS.md](AGENTS.md) — 开发规范与工程红线
2. [01 · 产品哲学与总体架构](docs/01-产品哲学与总体架构.md)
3. [02 · 领域数据模型与存储规范](docs/02-领域数据模型与存储规范.md)
4. [03 · Pi RPC 运行时与单流接力协议](docs/03-Pi-RPC运行时与单流接力协议.md)
5. [04 · 窗口交互与外部解耦通信协议](docs/04-窗口交互与外部解耦通信协议.md)
6. [05 · 分阶段实施路线与开发指南](docs/05-分阶段实施路线与开发指南.md)
7. [06 · 安全与权限设计](docs/06-安全与权限设计.md)
8. [07 · 通过 ACP 接入 Gemini 可行性与架构评估](docs/07-通过ACP接入Gemini可行性报告.md)
9. [08 · 多节点协同与跨端中继设计](docs/08-多节点协同与跨端中继设计.md)

---

## 环境要求与协议

- **系统**：macOS 15.0+ (Sequoia)
- **编译环境**：Swift 6.0+ / Xcode 16+
- **运行时**：[`pi`](https://github.com/earendil-works/pi)（`pi --mode rpc`），可选支持 `agy acp --stdio` 与 `codex app-server`
- **许可协议**：[MITNC-1.0 (MIT + No Claude)](LICENSE)
