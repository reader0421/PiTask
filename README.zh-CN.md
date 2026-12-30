# PiTask

**基于官方第一方结构化运行时（`pi --mode rpc`、`agy acp`、`codex app-server`）的原生 macOS 结构化长任务 Agent 工作台。**

[English](README.md) · [简体中文](README.zh-CN.md)

[![macOS 15+](https://img.shields.io/badge/macOS-15%2B-blue)](#环境要求与协议)
[![Swift 6](https://img.shields.io/badge/Swift-6.0-orange)](#环境要求与协议)
[![License: MITNC-1.0](https://img.shields.io/badge/License-MITNC--1.0-green)](LICENSE)

PiTask 是一款纯原生 macOS（Swift 6 + SwiftUI）桌面端与任务运行时，专为**跨天/跨周、多代码库协作、有状态推进**的工程研发与运维场景设计。它以**逻辑项目（`0..N` 个代码库）**与**持久化任务**为组织主轴，为每个任务提供结构化记忆、单条连续时间线以及独立的多仓代码审阅窗口。

![PiTask 主任务工作台](docs/assets/01-task-workspace.png)

---

## 适合谁使用？（以及它解决的真实痛点）

不同形态的 AI 编程工具各有擅长：如果你的工作主要是单仓库原型搭建、轻量一次性问答，或重度依赖内置浏览器 DOM 拾取来做视觉前端微调，轻量的对话式客户端或 IDE 内置 Worktree 工具通常会更直接轻便。

**PiTask 专为在多仓、长周期、有状态工程中踩过以下痛点的开发者设计：**

- **全栈 / 后端 / 系统工程师**
  - **痛点**：一个需求经常横跨后端 API、管理后台、客户端与部署脚本 3~4 个仓库；传统单仓工具逼着你开出 4~5 个重型 IDE 窗口反复 `⌘Tab` 找窗口、维护一堆清理不完的 Git Worktree，AI 生成的临时脚本和迁移日志还会把干净的代码仓弄脏。
  - **PiTask 解法**：**一个统一主工作台窗口**统筹所有项目（每项目 `0..N` 个仓库）与并行任务，Agent 运行在隔离的任务目录中，所有仓库的代码与 Diff 集中在按需呼出的独立代码窗口一站式审阅。
- **[`pi`](https://github.com/earendil-works/pi) 重度用户**
  - **痛点**：喜欢 `pi` 的极简哲学和 `~/.pi` 生态，但任务一旦跨天、多终端并行，终端回滚刷屏看不清进度，长耗时迁移/构建日志直接淹没对话，也很难一眼看出哪个任务跑完了、哪个卡在等确认。
  - **PiTask 解法**：零配置直接复用 `~/.pi`（模型、登录态、Skills、MCP、`AGENTS.md`），提供轻量原生 macOS 界面、结构化进度面板、聚合实时输出窗与全局待处理提醒。
- **多任务并行的 Tech Lead 与独立开发者**
  - **痛点**：同时维护多个线上项目、并行推进 4~5 条线时，横向专项与日常迭代很容易在同一个项目上撞车抢测试服；长任务裂变成一堆重名聊天标签；上下文压缩后容易忘掉前置约束；黑盒 Subagent 跑偏了没法中途纠偏；等 CI/CD 或线上核验要么写循环轮询白烧 Token，要么人工死盯。
  - **PiTask 解法**：**项目常驻主控（Steward）× 跨项目专项（Initiative）**防撞车协作、单任务单连续流 + Flush-then-Relay 原地接力、可观测可纠偏的子任务、里程碑 DAG 依赖图，以及 0 轮询 Token 的事件驱动外部唤醒。

---

## 6 个核心差异化场景

### 1. 跨多代码库联动交付，无需维护多份 Git Worktree
**典型场景**：一次支付或鉴权改造同时涉及 `checkout-api`、`merchant-console` 与 `infra-deploy` 三个独立仓库。

- **Project-First（`0..N` 仓库，Git 可选）**：在一个逻辑 `Project` 下挂载磁盘任意位置的多个代码库（也可不挂仓库，用于架构 RFC 与故障演练手册）。Agent 默认运行在独立的任务数据目录，过程草稿与日志绝不污染业务仓库。
- **独立多项目代码窗口**：所有关联仓库的目录树、提交图谱、分支对比和完整上下文 Diff 集中在一个独立代码窗内检视（内置本地离线 Monaco 编辑器，关窗即释放 WebView 进程），对话流保持清爽无局部 Diff 噪音。

![PiTask 独立多项目代码窗口](docs/assets/02-code-workspace.png)

### 2. 跨天长任务：里程碑 DAG + 原地接力 + 强类型核验宽表
**典型场景**：持续数天的数据库平滑迁移或大版本上线割接，包含并行前置依赖、严格先后次序与数十项跨环境核验，单次上下文窗口不可避免地会撑满。

- **里程碑 DAG（带前置依赖的阶段图）**：不只是平面清单，支持并行分支与汇聚依赖、自动防成环校验、实时计算 `Ready` 与 `Blocked/Wait` 状态，确保人机双方都不会漏掉前置环节。
- **单任务单连续流 + Flush-then-Relay**：与运行时内置 `/compact` 并存；需要换血时先把目标、里程碑、检查点、阻塞项和下一步动作结构化落盘，原地开启新分段继续推进，并支持**跨引擎接力**（`Pi <-> Antigravity ACP <-> Codex`）。旧分段可通过 `pitask_history` 按需检索，不拖累活跃上下文。
- **强类型结构化清单**：内置带字段校验（`text`、`number`、`select`、`date`、`link`、`bool`）的宽表清单，支持搜索与分组统计，替代散落在聊天里的零碎表格。

| 里程碑 DAG（并行与顺序依赖） | 强类型结构化清单（上线核验矩阵） |
| :---: | :---: |
| ![里程碑 DAG](docs/assets/06-milestones-dag.png) | ![强类型结构化清单](docs/assets/03-structured-lists.png) |

### 3. 项目常驻主控（Project Steward）× 跨项目专项（Initiative）
**典型场景**：同时维护 4~5 个长期在线项目，日常业务迭代正在推进，与此同时还要横向推进“全站存储架构升级”或“统一监控与鉴权治理”等跨项目专项——如果各专项 Agent 各自去改同一个项目的代码、各自推测试服，必然互相踩踏。

- **纵向单写者守门（Project Steward）**：为每个长期项目设立一个**常驻主控任务**（支持主项目 + 关联次项目合管），作为该项目的唯一代码写入与发布协调入口，通过里程碑 DAG 编排日常迭代与外部专项的先后依赖、测试服互斥排期与顺风车合批发布；每完成一轮发版后执行 `Flush-then-Relay` 轻装换血，长期保持清醒。
- **横向全局统筹（Cross-Project Initiative）**：跨项目专项聚焦统一技术规格、纯只读摸底（直查不打扰主控）与全局进度宽表；当需要改动某项目业务代码或安排发版时，通过 `pitask_project_context` 确定性寻址对应主控，将完整规格落盘为文件，并通过 `Inbox` 投递轻量工单（默认继承授权自动唤醒闭环，完成后单向回执唤醒专项继续）。
- **克制的适用边界**：依然坚持“单流能闭环优先”——仅在存在多线并发防撞车或跨多项目统一推进时启用主控 × 专项协作，避免无意义的跨节点沟通税。

### 4. 外部双向交互：主动订阅快通道 + 收件箱自动唤醒（0 轮询 Token）
**典型场景**：触发 15 分钟的 CI/CD 云端发布流水线并等待结果，或由外部监控脚本发现线上告警后自动通知对应任务排查。

- **主动订阅快通道（`pitask_subscribe` / `pitask sub emit`）**：AI 触发外部耗时流程后，调用 `pitask_subscribe` 登记订阅通道即可进入休眠（**等待期间 0 Token 消耗**）；15 分钟后流水线回调脚本执行一条 `pitask sub emit <channel-id> --summary "..."`，立刻精准唤醒原任务继续做冒烟验证或自动回滚。
- **收件箱自动唤醒（Inbox Auto-Wake）**：子任务回执、0-Token 巡检脚本或外部系统调用 `pitask inbox send` 投递消息后，按任务 `wake_policy`（`manual` / `on_attention` / `always`），空闲任务自动 `prompt` 唤醒、忙碌任务自动排队 `follow_up`；全程受时间/步数预算、只读命令白名单与每日费用熔断保护。
- **0-Token 确定性脚本调度器**：在本地按周期执行纯 Shell 健康检查（零 Token 消耗），只在触发报错或设定条件时向任务 `Inbox` 投递告警并按策略唤醒 AI。
- **开放标准双向互联**：不设封闭 UI 插件沙盒，提供 `pitask` CLI（全量 `--json`）、内置 `pitask mcp`（36 个工具）、生命周期 `Hooks` 与 `pitask://` URL Scheme。

![0-Token 确定性脚本调度器](docs/assets/05-scheduler.png)

### 5. 可观测、可纠偏的持久化子任务（而非黑盒 Subagent）
**典型场景**：把主迁移任务拆出“数据库表结构变更”和“历史死信队列回补”两个子方向并行推进，同时需要随时查看细节与中途干预。

- **子任务即持久化子智能体**：父任务通过 `pitask_subtask_spawn` 派生的分支工作直接落入左侧任务树，拥有独立工作目录与时间线，支持 `confirm`（人工确认后开跑）或 `auto`（自动后台开跑）。
- **随时检视与中途插话（Steer）**：可随时点进子任务查看进度或发送纠偏指令；完成后自动向父任务 `Inbox` 投递结构化回执并按策略唤醒父流。

### 6. 聚合实时输出流（`pitask_log`）+ 临时凭据注入槽（`pitask secret`）
**典型场景**：运行数千行输出的数据迁移/灰度压测脚本不想刷爆对话流，同时联调脚本需要安全注入临时 API Key / 数据库连接串。

- **聚合实时输出（`pitask_log`）**：AI 执行长耗时脚本时通过 `pitask_log` 申请持久化输出端口并将 `stdout`/`stderr` 重定向过去。在全局 **Live Output（聚合输出）** 窗口中可跨任务集中查看所有活跃/已结束日志，支持实时跟随、按 `All / WARN+ / ERR` 过滤、关键词搜索与暂停复制；由于直接写盘，**即使关闭 PiTask 应用，后台脚本也不会中断**。
- **临时环境变量 / 凭据注入槽（`pitask secret`）**：AI 按字段名申请槽位，PiTask 弹出原生掩码表单（`0600` 权限仅存本机，支持一键粘贴 `.env` / JSON / YAML，TTL 到期自动销毁）；AI 通过 `pitask secret exec <slot> -- <cmd>` 注入执行并对输出做流式反向脱敏，在正常路径下避免明文进入对话上下文、会话日志或代码库。
  *（安全边界说明：该能力旨在防范日常研发中的误泄露，不构成对抗性安全沙箱——在 Agent 具备本机 Shell 权限的前提下无法阻止主动越权读取。）*

| 聚合实时输出流（`pitask_log`） | 临时凭据注入槽（`0600` + TTL） |
| :---: | :---: |
| ![聚合实时输出流](docs/assets/07-live-output.png) | ![临时凭据注入槽](docs/assets/04-ephemeral-secrets.png) |

---

## 核心特性一览

- **单主窗统筹 + 按职能单例独立窗**：基于 Swift 6 + SwiftUI（`macOS 15+`）与系统内置 `libsqlite3`，彻底告别“一个仓库开一个重型窗口、桌面堆满十几个重复窗口”的窗口爆炸。**一个统一主工作台窗口**统筹所有项目与并行任务；综合代码窗、聚合实时输出、结构化清单、临时凭据、定时调度采用按职能划分的轻量单例窗口（天然适配多显示器分工，且支持单仓库/任务详情/长 Markdown 文档按需 pop-out 独立查看）；离线 Monaco 仅在代码窗口按需加载，关窗即释放进程。
- **仅接入官方第一方结构化运行时**：通过标准 stdio JSON 协议接入 `pi --mode rpc`、`agy acp --stdio` 与 `codex app-server`，告别终端 ANSI 爬屏与脆弱胶水脚本；三引擎原生能力深度对齐（`agy acp` 同样支持实时 `usage_update` 上下文占用、`/compact` 压缩与隐式压缩感知、以及 `/ 命令` 面板）。
- **极简专注的对话工作台**：单层轻顶栏整合任务身份、内联项目引用与「上下文与分段」二级面板（收纳上下文明细、压缩与结构化接力）；底栏将「引擎 · 模型 · 思考深度」合为单一紧凑入口，减少视觉干扰。
- **智能自动 · 通用命令前缀白名单**：在 Codex / ACP 的「智能自动 (`auto`)」模式下支持用户自定义命令前缀白名单，自动剥离 `/bin/zsh -lc` 壳包装并严格拦截链式注入与命令替换；审批卡片点击「永久允许此类命令」可直接提取干净前缀写入配置并即时生效。
- **零配置复用原厂认证与生态**：无缝沿用 `~/.pi`、`~/.gemini/antigravity-cli` 与 `~/.codex`。
- **轻量临时会话（`⌘⇧N`）**：随时发起临时提问，通过 `@project:` / `@task:` / `@file:`（或 `@项目` / `@任务` / `@文件`）按需引用上下文；需要长期跟进时按 `⌘⇧P` 一键晋升为正式任务。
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

### 方式一：直接下载预编译安装包（macOS 15+ Apple Silicon）

前往 [GitHub Releases](https://github.com/reader0421/PiTask/releases) 下载 `PiTask-v0.8.0-macos-arm64.zip`，解压后将 `PiTask.app` 拖入 `/Applications`（或 `~/Applications`），将 `pitask` 放到 `~/.local/bin/pitask`。

### 方式二：源码编译安装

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

## 设计文档索引

英文精炼核心指南见 [`docs/en/`](docs/en/)；完整中文架构与规格文档如下：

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
