# 03 · Pi RPC 运行时与单流接力协议

> 本文档定义 `PiTaskCore/PiRuntime` 与内置桥接扩展 `pitask-bridge.ts` 的精确工程规范。实现前请同时参考末尾列出的开源 SwiftUI + `pi --mode rpc` 参考项目与防坑准则。

---

## 1. 社区开源参考基线（SwiftUI + `pi --mode rpc` 工程参考）

实现 `PiRuntime` 与 SwiftUI 流式对话组件时，可参考以下开源项目的底层工程细节（注意：**仅借鉴其 macOS 子进程管理、JSONL 解析与 SwiftUI 流式渲染技巧，切勿照搬其“聊天列表式”或“多 Harness 混杂”的产品结构**）：

1. **官方协议权威文档**：
   - `earendil-works/pi`（原 `badlogic/pi-mono`）仓库中的 `packages/coding-agent/docs/rpc.md` 与 `packages/coding-agent/docs/json.md`（权威 JSONL 命令、事件与 `extension_ui` 字段定义）。
2. **开源原生 macOS / SwiftUI `pi --mode rpc` 客户端参考**：
   - **[`hieunc229/Pie`](https://github.com/hieunc229/Pie)**（又名 PiCode）：原生 macOS SwiftUI 客户端，重点可参考其子进程启动封装、RPC JSONL 流适配器（`Harness/Adapters`）、流式 Markdown 渲染以及工具调用分组状态管理。
   - **[`section9-lab/pi-work`](https://github.com/section9-lab/pi-work)**：轻量原生 SwiftUI 桌面端与 `pi` 本地目录工作流桥接参考。
   - **[`gterzian/uni03C0`](https://github.com/gterzian/uni03C0)**：在 macOS 子进程中托管 `pi --mode rpc` 并映射为原生 UI 控件的极简框架参考。
   - **[`MRL-00/pi-mobile`](https://github.com/MRL-00/pi-mobile)**：其中的 Mac Companion 服务驱动 `pi --mode rpc` 的会话状态同步与远程 `steer` 控制逻辑。

---

## 2. macOS SwiftUI 托管 `pi --mode rpc` 的四大必防工程陷阱

任何编写 `PiRuntime` 的开发者/Agent **必须**在代码中落实以下 4 条防坑措施：

### 陷阱 1：macOS `.app` 图形进程的 `PATH` 环境变量缺失
- 从 Finder / Dock / Spotlight 启动 `PiTask.app` 时，系统默认 `PATH` 仅有 `/usr/bin:/bin:/usr/sbin:/sbin`，会导致找不到通过 Homebrew、`nvm`、`fnm`、`mise`、`volta`、`bun` 安装的 `pi`、`node`、`rg` 及 `~/.local/bin/pitask`。
- **强制解法**：`PiRuntime` 初始化时通过 `/bin/zsh -lic 'printf "__PITASK_PATH_START__%s__PITASK_PATH_END__" "$PATH"'` 提取用户真实登录 Shell `PATH`（并兜底追加 `/opt/homebrew/bin`、`~/.local/bin`、`~/.bun/bin` 及当前 App 内置或相邻的 `pitask` CLI 路径），注入给所有 `pi` 与 `Scheduler` 子进程。

### 陷阱 2：严禁使用 `FileHandle.bytes.lines` 解析 JSONL（Unicode 分行符截断 Bug）
- Swift 标准库的 `AsyncLineSequence`（`bytes.lines`）以及 `CharacterSet.newlines` 会将 Unicode `U+2028`（Line Separator）和 `U+2029`（Paragraph Separator）视为换行符！而这两个字符在合法 JSON 字符串内部允许不转义直接出现，一旦模型输出或工具读取的文件包含它们，JSON 行会被直接腰斩导致解析崩溃。
- **强制解法**：在 `stdoutPipe` 读取循环中使用原始字节缓冲区（`Data` / `[UInt8]`），**严格且仅按单字节 `0x0A`（`\n`）切分帧**（切出后若末尾带 `0x0D` `\r` 再剥离），随后喂给 `JSONDecoder`。

### 陷阱 3：高频流式 Delta 冲垮 SwiftUI 主线程（`@MainActor` 节流）
- `pi --mode rpc` 在流式生成时会以极高频率吐出 `message_update`（`text_delta` / `thinking_delta`）和 `tool_execution_update`。若每收到一行 JSON 就触发一次 `@MainActor` 状态更新，会导致 SwiftUI `ScrollView` 剧烈掉帧与 CPU 飙高。
- **强制解法**：在 `PiTaskStreamActor` 内部设置 **30fps（约 `33ms`）的增量合并缓冲区（Delta Coalescer）**，将同一时间窗内的连续 `text_delta` / `thinking_delta` / `partialResult` 拼接后批量推送到 `@MainActor` ViewModel；遇到 `message_end`、`tool_execution_start`、`tool_execution_end`、`extension_ui_request`、`turn_end` 等边界事件时立即冲刷缓冲区。

### 陷阱 4：孤儿进程泄漏与优雅退出
- 当任务归档、切换分段或 `PiTask.app` 退出时，必须向所有存活的 `pi` 子进程关闭 `stdin` 并发送 `SIGTERM`，等待最多 `1.5s` 后若未退出再兜底 `SIGKILL`，严禁在系统后台残留僵尸 `node`/`pi` 进程。

---

## 3. 子进程启动契约与物理隔离

当某个 `Task` 需要启动或恢复对话流时，`PiRuntime` 按以下契约拉起长生命周期子进程：

- **工作目录（`cwd`）**：**固定设为该 Task 的专属数据目录绝对路径**（例如 `~/PiTask/tasks/active/T-101-auth-refactor/`），确保临时产物与业务代码库物理隔离。
- **启动参数**：
  ```bash
  pi --mode rpc \
     --session <AppSupport>/streams/<task-id>/segment-000N.jsonl \
     -e <AppBundleOrResourcePath>/pi-extensions/pitask-bridge.ts
  ```
- **注入环境变量**：
  - `PITASK_BIN`: `pitask` CLI 绝对路径
  - `PITASK_DATA_DIR`: 当前用户数据目录绝对路径
  - `PITASK_TASK_ID`: 当前任务 ID（如 `T-101`）
  - `PITASK_PROJECT_ID`: 关联项目 ID（若有）
  - `PITASK_ACTOR`: `pi:<task-id>:seg-<N>`

---

## 4. `pi --mode rpc` 核心通信协议映射

### 4.1 客户端发送至 `stdin` 的命令（每条以 `\n` 结尾）

| 场景 | JSONL Payload 示例 |
| :--- | :--- |
| **发送用户消息 / 自动唤醒投递** | `{"id":"req-1","type":"prompt","message":"请开始推进里程碑 M1"}` |
| **运行中插话实时纠偏（Steer）** | `{"id":"req-2","type":"steer","message":"先跳过性能压测，直接验证接口兼容性"}` |
| **忙碌时追加下一轮消息（Follow-up）** | `{"id":"req-3","type":"follow_up","message":"[Inbox 自动唤醒] 子任务 T-101.2 已完成..."}` |
| **中断当前执行** | `{"id":"req-4","type":"abort"}` |
| **读取当前模型/会话状态** | `{"id":"req-5","type":"get_state"}` |
| **同会话无缝热切模型** | `{"id":"req-6","type":"set_model","provider":"anthropic","modelId":"claude-sonnet-4-5"}` |
| **切换思考深度** | `{"id":"req-7","type":"set_thinking_level","level":"medium"}` |
| **分段接力切换新会话文件** | `{"id":"req-8","type":"switch_session","sessionPath":".../segment-0002.jsonl"}`（或优雅重启子进程指向新段） |
| **回传原生交互卡片结果** | `{"type":"extension_ui_response","id":"<原请求id>","value":"确认"}`（或 `confirmed: true/false`、`cancelled: true`） |

### 4.2 从 `stdout` 消费的核心事件流

1. **命令响应**：`{"id":"req-1","type":"response","command":"prompt","success":true,"data":{...}}`
2. **轮次生命周期**：
   - `agent_start` 清空上一轮回复并进入运行态；`agent_end` 仅结束一次底层运行，Pi 1.9 的 `agent_settled` 才结束自动重试及排队处理。只有本轮成功且有新文本时才发回复通知；
   - `message_end` 的 `stopReason: error` 即使正文为空，也在实时对话和历史回放中显示安全错误摘要；`auto_retry_start` 显示重试进度，取消不报成功；
   - `turn_start` / `turn_end`：**每次 `turn_end` 触发内部总线通知**，驱动已打开的「独立综合代码窗口」自动刷新对应项目代码库的 Git 状态，并触发外部 `pi.turn_ended` Hook。
3. **流式消息增量（`message_start` / `message_update` / `message_end`）**：
   - 解析 `assistantMessageEvent` 中的 `text_delta`（正文流）、`thinking_delta`（可折叠思考过程流）以及 `usage`（实时上下文 Token 水位，用于提示用户何时适合点“原地接力”）。
4. **工具执行流（`tool_execution_start` / `tool_execution_update` / `tool_execution_end`）**：
   - **差异化渲染规则**：
     - 若 `toolName` 为内置桥接工具（`pitask_milestone`、`pitask_checkpoint`、`pitask_inbox`、`pitask_subtask_spawn`、`pitask_list`、`pitask_handoff`、`pitask_log`、`pitask_subscribe`、`pitask_history`、`pitask_job`、`pitask_project` 等，同时向下兼容历史分段中的旧窄工具名），在对话流中直接渲染为**紧凑的原生 SwiftUI 结构化状态变更胶囊**，并立即刷新右侧任务详情栏！
     - 若 `toolName` 为常规工具（`bash`、`read`、`edit`、`write` 等），仅展示极简的**单行工具活动状态条**（如 `⚡ bash: swift test (1.2s)`，点击可展开原始输出），**严禁在对话流中渲染局部代码 Diff 视图**。
5. **原生交互请求（`extension_ui_request`）**：
   - 阻塞型方法（`confirm`、`select`、`input`、`editor`）：将任务状态标为 `waiting_input`（触发 MenuBar 提醒与 `pi.waiting_input` Hook），在对话流底部内联弹出原生 SwiftUI 交互卡片，用户提交后写回同 `id` 的 `extension_ui_response`。
   - 非阻塞型方法（`notify`、`setStatus`）：映射为轻量 Toast 或状态栏文本。

---

## 5. `One Task, One Stream` 与 `Flush-then-Relay`（先落盘、再原地接力）状态机

这是 PiTask 缓解长任务上下文腐化、同时保持“单任务统一呈现一条连续对话流”的核心机制。

### 5.1 统一时间线拼接（Segmented Timeline）
- 每个 Task 对应 `streams/<task-id>/segment-0001.jsonl` ... `segment-000N.jsonl` 以及 `task_stream_segments` 表记录。
- 当用户在左侧任务树点击某个 Task 时：
  1. 历史已封存段（`1 .. N-1`）按需懒加载解析为只读消息块；
  2. 段与段之间插入原生接力分隔组件：`── ⚡ 结构化接力 #2 · 上下文已重置并锚定最新任务状态 ──`（悬停或点击可查看当时的 `handoff_note`）；
  3. 最底部衔接当前活跃段 `segment-000N.jsonl` 的实时流。

### 5.2 原地接力三步状态机（Flush-then-Relay）
当用户点击对话顶栏的 **「结构化接力（Relay）」** 按钮时（仅在 `idle` 状态可触发）：

1. **Step 1 — 状态落盘检查（Flush）**：
   - 向当前活跃段发送一条受控的收尾指令：要求 `pi` 检查本段对话中是否有尚未写入 `pitask_checkpoint`、`pitask_milestone`、`pitask_list` 或任务 `README.md` 的重要事实/结论，立即调用对应工具落盘，并输出一段不超过 200 字的 `handoff_note`（当前卡点或下一步紧接动作）。
2. **Step 2 — 封存旧段与创建新段（Seal & Rotate）**：
   - 在 SQLite `task_stream_segments` 中将当前段标记为 `is_active = 0` 并记录 `sealed_at`、`handoff_note`、`tokens_before_relay`；
   - 创建 `segment-000(N+1).jsonl` 并登记为新的 `is_active = 1` 段。
3. **Step 3 — 硬锚点重挂载（Re-anchor）**：
   - 将该任务的 `pi --mode rpc` 切换至新段文件；
   - `pitask-bridge.ts` 在新段首轮自动将最新生成的确定性 `TaskBrief`（含刚落盘的里程碑、Checkpoint、清单摘要、多代码库路径及 `handoff_note`）注入系统上下文。
   - 用户无需切换任何标签页，继续在同一个输入框往下对话即可。

---

## 6. 子任务自动派生与 Inbox 自动唤醒编排

### 6.1 AI 派生子任务流程（`pitask_subtask_spawn`）
1. 父任务 AI 调用 `pitask_subtask_spawn(title, goal, milestones[], auto_start, prompt)`。
2. 桥接扩展读取全局配置 `subtask_dispatch_mode`：
   - 若 `auto_start == true` 且全局模式为 `"confirm"`：通过 `ctx.ui.confirm(...)` 触发 `extension_ui_request`，在父任务对话流弹出原生确认卡片（展示子任务标题、目标与初始指令）；用户点拒绝则仅创建 `todo` 子任务或不启动，点同意则继续。
   - 若全局模式为 `"auto"`：免确认直接放行。
3. 执行 `pitask task create --parent <parent-id> ...` 创建子任务目录与结构化记录；若允许开跑，通知 `PiRuntime` 在后台直接拉起该子任务的独立 `pi --mode rpc` 进程并发送初始 `prompt`！

### 6.2 Inbox 投递与自动唤醒状态机
当任意来源（子任务调用 `pitask_inbox_send`、`Scheduler` 定时脚本触发、外部 CLI 执行 `pitask inbox send`）写入一条消息到目标任务 `T` 的 `Inbox` 时：

1. **幂等去重**：若 `ref` 非空，且任务 `T` 下已存在 `state = 'unread'` 且相同 `ref` 的记录，仅更新其 `summary`/`created_at`，**不重复触发唤醒**。
2. **唤醒策略判定**（检查任务 `T.wake_policy` 或投递覆盖参数）：
   - `manual`：仅写入未读收件箱 + 更新左侧任务树未读角标 + 发送 macOS 系统通知，不自动唤醒 `pi`。
   - `on_attention`：仅当消息 `level IN ('warn', 'error')` 或 `kind == 'milestone'` 时进入自动唤醒队列。
   - `always`：所有新入箱消息均进入自动唤醒队列。
3. **防抖合并、静默时段与费用/频率熔断护栏**：
   - **静默时段（Quiet Hours）** 与 **每日费用上限（`auto_wake_budget_usd_per_day` / `auto_wake_budget_usd_per_task_per_day`）**：命中静默时段或超出每日被动唤醒预算时自动降级为手动未读提醒，主动注册的订阅快通道（`pitask_subscribe`）不受被动预算限制。
   - **合并防抖（Debounce）**：等待 `wake_debounce_ms`（默认 `3s`），若期间有多个子任务相继汇报，合并为单次批量唤醒消息。
   - **频率熔断（Circuit Breaker）**：统计 `task_wake_events` 中该任务过去 1 小时内的自动唤醒次数；若超过 `max_auto_wakes_per_hour`（默认 `20` 次），中止自动唤醒并发送警告通知，防止父子任务异常死循环。
4. **投递到 `PiRuntime` 与透明时钟预算**：
   - 唤醒消息头显式携带当前时间戳与 `turn_budget`（无需先调 `inbox list` 重复核验），处理完毕后通过 `pitask_inbox(action="ack", ids=[...])` 批量确认；
   - 若任务 `T` 的 `pi` 进程未启动或处于 `idle`：拉起进程（若未启动）并发送 `prompt`；若正处于 `running`：调用 Pi RPC 的 **`follow_up`** 将唤醒消息排入下一轮队列；
   - 自动唤醒轮受限模式下拦截绑定代码库写入（含 Shell 重定向写入）与变更型命令，放行纯只读容器/集群检视与 `auto_wake_allowed_bash_prefixes` 只读白名单命令；临近 `auto_wake_max_turns`（剩余 `≤ 2` 轮）时向请求副本注入轻量倒计时提醒，触顶关闭外部工具后保留最多 3 次结构化记账宽限调用。

---

## 7. 内置桥接扩展 `pitask-bridge.ts` 规范

随 App 打包在 `Resources/pi-extensions/pitask-bridge.ts`（配合 `lib/context.ts` 与 `lib/prompt-inspect.ts`），遵循 **薄提示词、渐进式披露、宽工具收敛** 原则：

1. **动态上下文渐进注入（`before_agent_start` / 命名分段缓存友好）**：
   - 调用 `$PITASK_BIN task brief $PITASK_TASK_ID --json` 组装 `pitask_identity`、`pitask_handoff`、`pitask_progress`（仅注入里程碑与最新 1 条 Checkpoint / 清单行数索引，按需查询明细）、`pitask_inbox`、`pitask_secrets`；
   - **按需折叠跨项目目录**：当正式任务已绑定主项目且无额外跨项目引用时，不启动 `pitask project index` 子进程、也不注入无关项目目录，仅在跨项目引用或临时会话中展开项目索引；
   - **按需请求快照探针（`before_provider_request`）**：默认零开销关闭；仅在调试开启 `.arm` 标记时将脱敏后的真实模型请求写入 `tmp/prompt-inspect-<task-id>.json`（`0600`），供 UI 检视或 `pitask doctor --harness-audit` 审计。
2. **注册收敛后的多动作原生工具（`pi.registerTool`）**：
   - `pitask_project`: 项目按需发现（`action: "list" | "search" | "context" | "path"`，支持 `external=true` 显式读取非敏感外部映射）；
   - `pitask_brief`: 重新读取最新任务简报快照；
   - `pitask_milestone`: 新增或更新里程碑（支持内联 `checkpoint_summary` 与 `ack_inbox_ids` 单次原子记账）；
   - `pitask_checkpoint`: 记录进度心跳（`summary`, `level`, `pct`）；
   - `pitask_inbox`: 任务收件箱管理（`action: "list" | "send" | "ack"`，支持 `ids: [...]` 或 `all: true` 批量确认，自动唤醒轮发信强制带 `--no-wake` 防回环）；
   - `pitask_task_search` / `pitask_task_create` / `pitask_subtask_spawn`: 检索关联任务、创建独立待办任务或派生持久化子任务（遵循 `confirm` / `auto` 策略与模型继承）；
   - `pitask_todo` / `pitask_list`: 待办事项与强类型宽表清单管理；
   - `pitask_job`: 0-Token 确定性 Shell 定时任务（`action: "list" | "create" | "run_now" | "pause" | "resume" | "runs"`）；
   - `pitask_handoff` / `pitask_log` / `pitask_subscribe`: 结构化交接载荷提交、持久化实时输出流端口与外部事件主动订阅快通道；
   - `pitask_history`: 跨分段与压缩前历史对话检索与展开（`action: "search" | "read"`，`search` 支持 `expand_top: 1..5` 单跳内联上下文）；
   - `pitask_secret_request` / `pitask_secret_exec`: **深度集成的临时环境变量申请与受控执行工具（降低误泄露）**（详见下节）。

---

## 8. 临时环境变量小工具与 `Pi RPC` 的四大深度集成机制

相比传统 CLI 工具只能“创建配置槽 -> 中断对话 -> 等人填完再手动回聊天框喊一句继续”，PiTask 利用对 `Pi RPC` 和原生 UI 的双端掌控，实现**降低误泄露、不断流、自动输出脱敏**的闭环：

### 8.1 原轮挂起与内联原生表单（In-Turn Suspend & Inline Secure Card）
1. 当 `pi` 执行任务需要临时 Token、数据库测试串、Cookie 或临时配置文件时，直接调用 `pitask_secret_request(id, title, scope, fields[], ttl, purge_on_task_done, wait_for_fill: true)`。
2. **绝不通过 `extension_ui_response` 传递机密明文**（因为标准 `extension_ui_response` 会把用户填写的字符串发进 `pi` 的 `stdin` 并永久写入 `.jsonl` 会话文件与云端模型上下文！）：
   - `pitask_secret_request` 在本地创建 `0600` 临时槽后，通过 `pitask.sock` 通知 `PiTask.app`（并在本地阻塞等待该槽状态变为 `ready` 或用户点击取消）；
   - `PiTask.app` **直接在当前任务对话流底部内联弹出原生 SwiftUI 安全填写卡片**（`SecureField` 掩码输入、支持一键粘贴整段 `.env` 自动拆解填充、TTL 选择器；同时也可在独立的「临时环境变量窗口」中集中查看/修改）；
   - 用户填好点击 **「保存并继续执行」**：明文直接由 Swift 原生写入 `ephemeral-configs/<slot-id>.json`（`0600`），随后唤醒挂起中的 `pitask_secret_request` 工具调用；
   - 工具仅向大模型返回脱敏摘要：`{"id": "stripe-test", "status": "ready", "filled_keys": ["STRIPE_SECRET_KEY"]}`，**`pi` 在同一轮对话内无缝往下执行后续验证脚本，全程无需人工二次发消息唤醒，且大模型与 `.jsonl` 日志零明文接触！**

### 8.2 `pitask_secret_exec` 受控注入与「输出流反向自动脱敏」
当 `pi` 调用 `pitask_secret_exec(slot_id, command, args, cwd, env_file_var?, file_var?)`（底层对应 `pitask secret exec`）时：
1. 原生进程直接从 `0600` 槽中读取键值注入目标子进程 `environment`（或生成单次命令生命周期的 `0600` 临时文件并在进程退出 `defer` 块中立即擦除）；
2. **输出流反向脱敏护栏（Output Auto-Redaction）**：在将子进程的 `stdout` / `stderr` 返回给 `pi` 工具结果之前，`SecretDomain` 在本机内存中自动扫描所有 `sensitive == true` 字段的非空明文值（及其常见 URL-encoded / Base64 变体），一旦子进程报错堆栈或调试日志意外打印了密钥，**原地替换为 `[REDACTED:<KEY>]` 后再回传给 `pi`**，大幅降低“脚本报错把密钥打进大模型上下文”的误泄露风险。
   - **威胁模型边界**：本机制防护的是**正常使用路径下的误泄露**（避免人工在聊天框粘贴明文或脚本报错打印密钥），而非对抗性进程隔离；由于 `pi` 拥有本机 `bash` 权限，仍无法阻止模型主动读取本机文件。

### 8.3 任务与项目级生命周期联动（Task / Project Scoped Lifecycle）
- **`task` 作用域 + 完结即焚（`purge_on_task_done = true`）**：当任务状态切为 `done` 或 `archived` 时，`TaskDomain` 自动触发关联 `task` 级临时槽的物理删除，无需苦等 24h TTL。
- **`project` 作用域 + 父子任务免重填共享**：父任务申请 `scope: "project"` 的临时环境槽并由人工填妥后，父任务自动派生出的所有子任务在 `TaskBrief` 中都能看到该槽已 `ready`，可直接调用 `pitask_secret_exec` 共享测试环境，无需重复打扰用户填表。

### 8.4 与 0-Token 定时调度（`Scheduler`）无缝结合
- `jobs` 定时巡检任务可选绑定一个 `project` 或 `global` 级的临时配置槽 ID（若槽位在有效期内则自动注入环境变量运行巡检脚本；若槽位已过期则跳过并向目标 Task 的 `Inbox` 投递一条 `warn` 续期提醒）。

---

## 9. 统一运行时驱动（`AgentStreamDriver`）与 Google Antigravity `agy acp` 深度接入

为在不破坏 `One Task, One Stream`、任务工作目录隔离、原生状态胶囊与自动唤醒闭环的前提下支持多个官方第一方结构化 stdio 运行时（当前为 `pi --mode rpc` 与 `agy acp --stdio`，下一阶段可扩展 `codex app-server`），`PiTaskCore/PiRuntime` 抽象了统一的 `AgentStreamDriver` Actor 协议：

### 9.1 统一驱动契约与能力门控
- 所有驱动共同遵循 `AgentStreamDriver`，统一暴露 `startIfNeeded`、`prompt`、`followUp`、`steer`、`abort`、`respondToUIRequest`、`setModel`、`setThinkingLevel`、`performFlushThenRelay`、`stop`、`retire` 与统一 `PiRuntimeEvent` 事件流。
- **能力门控（Capability Gating）**：驱动通过 `supportsMidTurnSteer`、`supportsCompactionControls`、`supportsSlashCommands` 如实声明能力；对不支持轮中插话的运行时（如 `agy acp`），`steer` 诚实报错，UI 与远程回复桥接优雅降级为 `followUp`（ACP 驱动内部维护 Actor FIFO 队列并在当前轮结束后自动顺序续跑）。

### 9.2 `agy acp --stdio` 协议映射与四大深度集成闭环
1. **启动与权限审批**：`cwd` 固定为 Task 工作目录，绑定仓库通过 `--add-dir` 传入；登录态零配置沿用 `~/.gemini/antigravity-cli`（`agy --login`）；`session/request_permission` 直接映射为阻塞式 `permission_actions` 原生内联确认卡片；`configOptions` 优先使用正交的 `model` 与 `thought_level`；并发 `startIfNeeded` 由 single-flight 任务合并，重启优先走 `session/resume`（若遇 `Session not found` 则诚实保留本地历史并提示结构化接力，绝不静默伪造恢复）。
2. **闭环 A — 任务绑定 `pitask_scoped` MCP 与旁路胶囊回传**：ACP 正式任务注入独立的 `pitask mcp --task <task-id>`（命名为 `pitask_scoped`，避免与全局 `pitask` MCP 重名冲突；临时会话注入只读 `--session <session-id>`）。对正式任务放开全量 38 个工具（含 `pitask_log`、`pitask_handoff` 与 `pitask_subtask_spawn`，总 Schema 约 6k tokens）并支持显式 `task_id` 跨任务协作，仅把 `--task` 用作缺省任务身份绑定、UI 胶囊路由与 `wait_for_fill` 默认开关；每次 `pitask_*` 工具执行完毕后，写入当前 ACP 分段本地事件记录（`mcp_tool_result`）并通过 `pitask.sock` 旁路通知 `ACPStreamSession` 原地丰富时间线胶囊与左侧 `StreamAnchorRailView` 进度锚点（与 ACP `tool_call_update` 去重对齐，零重复条目）。
3. **闭环 B — 零明文原轮挂起 `pitask_secret_request(wait_for_fill: true)`**：任务/会话作用域下默认开启原轮挂起，创建 `0600` 槽并广播 `secret_requested` 后轮询等待用户通过内联掩码卡片保存（或删除取消，最长 10 分钟），再返回零明文的 `aiSafeSummary`（`status: "ready"`），使 `agy acp` 同轮无缝衔接带流式脱敏的 `pitask_secret_exec`。
4. **闭环 C — Inbox 自动唤醒、订阅快通道与子任务派发**：`InboxWakeCoordinator`、`pitask_subscribe` 快通道与 `handleAutoStartSubtaskIfApproved` 对 `.pi` 与 `.agyACP` 完全一视同仁（空闲调 `prompt`，忙碌进 ACP FIFO `followUp` 队列；无 USD 明细时优雅记 `0` 费用并保留小时次数与步数熔断）。
5. **闭环 D — 跨引擎分段接力与联合历史检索**：运行时为 SQLite v11 分段级属性（`runtime_kind`、`external_session_id`），支持在顶栏「⚡ 结构化接力」菜单一键切换 `Pi <-> Antigravity (agy)` 及限流/报错兜底直切（`skipFlushPrompt: true`，基于确定性 `TaskBrief` 重建锚点上下文），且 `pitask_history` 支持跨 Pi 原生 JSONL 与 ACP 本地 `pitask_acp_event` 分段联合检索与上下文展开。
