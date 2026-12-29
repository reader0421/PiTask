import Foundation

/// Builds a concise, MCP-ready handoff prompt so an external agent (e.g. Antigravity `agy`,
/// Codex, Claude Code) can seamlessly take over a PiTask task and write progress back via `pitask mcp`.
public enum ExternalHandoffPromptBuilder {
    public enum Language: String, Sendable, CaseIterable {
        case zhHans = "zh-Hans"
        case en = "en"
    }

    public static func render(
        brief: TaskBrief,
        language: Language = .zhHans
    ) -> String {
        switch language {
        case .zhHans:
            return renderChinese(brief: brief)
        case .en:
            return renderEnglish(brief: brief)
        }
    }

    /// Generates an explicit, two-phase human-reviewed prompt asking the agent to inventory
    /// finalized task knowledge (architecture, design, specs, SOPs, ADRs) and propose what
    /// should be distilled back into bound repositories before writing any repository files.
    public static func renderRepoDistillationPrompt(
        brief: TaskBrief,
        language: Language = .zhHans
    ) -> String {
        let repos = brief.project?.repositories ?? []
        switch language {
        case .zhHans:
            var lines: [String] = [
                "[PiTask 知识沉淀审核 — 第 1/2 步：盘点与方案呈报（请先等我审核，暂勿写入代码库）]",
                "请梳理当前任务（`\(brief.task.id)` · \(brief.task.title)）的 `README.md`、里程碑、检查点与任务目录 `artifacts/`，筛选已定型、值得作为长期项目事实沉淀回代码库的非运行时知识（如架构设计、功能说明、协议规范、SOP、关键决策/ADR）。",
            ]
            if !repos.isEmpty {
                lines.append("")
                lines.append("当前绑定代码库：")
                for repo in repos {
                    let label = repo.name.isEmpty ? repo.slug : repo.name
                    lines.append("- \(label) -> `\(repo.path)`")
                }
            }
            lines.append("")
            lines.append("请严格按以下两步执行：")
            lines.append("1. **先盘点呈报（禁止直接修改代码库文件）**：按清单列出「建议写入/更新的代码库文件绝对路径、操作类型（新增/更新）、核心沉淀内容摘要、以及哪些过程草稿留在任务目录即可不进仓库」，同时给出任务 `README.md` 的同步更新摘要。")
            lines.append("2. **等待我审核确认**：在我明确回复确认（或删改清单）后，你再按确认范围写入代码库文档，并同步更新任务 `README.md` 与检查点（已晋升到代码库的文档不在任务目录保留重复副本）。")
            return lines.joined(separator: "\n")

        case .en:
            var lines: [String] = [
                "[PiTask Knowledge Distillation Review — Step 1/2: Proposal Only (Wait for my approval before editing any repository)]",
                "Please review the current task (`\(brief.task.id)` · \(brief.task.title)) including its `README.md`, milestones, checkpoints, and `artifacts/`, and identify finalized, long-lived non-runtime knowledge worth distilling back into the bound repositories (e.g. architecture/design docs, feature specs, protocols, SOPs, ADRs).",
            ]
            if !repos.isEmpty {
                lines.append("")
                lines.append("Bound repositories:")
                for repo in repos {
                    let label = repo.name.isEmpty ? repo.slug : repo.name
                    lines.append("- \(label) -> `\(repo.path)`")
                }
            }
            lines.append("")
            lines.append("Follow this two-step review workflow strictly:")
            lines.append("1. **Propose first (do NOT modify repository files yet)**: Present a structured list of target repository file paths (create/update), concise content summaries, what remains task-scoped in `artifacts/`, and proposed updates to the task `README.md`.")
            lines.append("2. **Wait for my confirmation**: Only after I approve or adjust the plan, write the approved docs to the repository, update task `README.md` and checkpoint, and avoid keeping duplicate copies of promoted docs in the Task Dir.")
            return lines.joined(separator: "\n")
        }
    }

    // MARK: - Chinese

    private static func renderChinese(brief: TaskBrief) -> String {
        var lines: [String] = []
        lines.append("请接管并继续推进以下 PiTask 持久化任务，使用已连接的 `pitask` MCP 作为唯一任务管理系统（不另建任务体系）。")
        lines.append("")
        lines.append("## 任务标识")
        lines.append("- Task ID：`\(brief.task.id)`")
        lines.append("- 标题：\(brief.task.title)")
        lines.append("- 状态：`\(brief.task.status.rawValue)`（当前第 \(brief.activeSegmentIndex) 段）")
        lines.append("- 任务目录：`\(brief.taskDir)`")
        if let parent = brief.parent {
            lines.append("- 父任务：`\(parent.id)` \(parent.title)")
        }
        if let project = brief.project {
            lines.append("- 关联项目：\(project.name)（slug: `\(project.slug)`）")
            for repo in project.repositories {
                let label = repo.name.isEmpty ? repo.slug : repo.name
                lines.append("  - 代码库：\(label) -> `\(repo.path)`")
            }
        }

        let summaryParts = progressSummaryParts(brief: brief, english: false)
        if !summaryParts.isEmpty {
            lines.append("- 当前概览：\(summaryParts.joined(separator: " · "))")
        }

        lines.append("")
        lines.append("## 最新交接摘要")
        if let handoff = brief.lastHandoff {
            if !handoff.currentState.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                lines.append("- 当前状态：\(handoff.currentState.trimmingCharacters(in: .whitespacesAndNewlines))")
            }
            if !handoff.nextAction.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                lines.append("- 下一步动作：\(handoff.nextAction.trimmingCharacters(in: .whitespacesAndNewlines))")
            }
            if !handoff.blockers.isEmpty {
                lines.append("- 阻塞项：")
                for item in handoff.blockers { lines.append("  - \(item)") }
            }
            if !handoff.openQuestions.isEmpty {
                lines.append("- 待决问题：")
                for item in handoff.openQuestions { lines.append("  - \(item)") }
            }
            if !handoff.keyRefs.isEmpty {
                lines.append("- 关键引用：")
                for item in handoff.keyRefs { lines.append("  - \(item)") }
            }
        } else if let note = brief.lastHandoffNote, !note.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            lines.append(note.trimmingCharacters(in: .whitespacesAndNewlines))
        } else if let latestCP = brief.recentCheckpoints.first {
            lines.append("- 最近检查点（#\(latestCP.id) / \(latestCP.level.rawValue)）：\(latestCP.summary)")
        } else {
            lines.append("- 暂无历史交接摘要，请通过下方 MCP 工具读取完整任务简报后推进。")
        }

        lines.append("")
        lines.append("## 第一步：恢复完整上下文")
        lines.append("1. 调用 MCP `pitask_task_brief`：`{\"task_id\": \"\(brief.task.id)\"}`，读取完整里程碑、检查点、未读收件箱、待办与结构化清单。")
        if let project = brief.project {
            lines.append("2. 调用 MCP `pitask_project_context`：`{\"ref\": \"\(project.slug)\"}`，获取项目配置与仓库规范（若存在 `AGENTS.md` 请先阅读）。")
            lines.append("3. 如需追溯先前对话细节，可调用 `pitask_history_search` / `pitask_history_read` 检索历史记录。")
        } else {
            lines.append("2. 如需追溯先前对话细节，可调用 `pitask_history_search` / `pitask_history_read` 检索历史记录。")
        }

        lines.append("")
        lines.append("## 协作与持久化规范")
        lines.append("- 延续原 Task ID（`\(brief.task.id)`），不重新创建主任务。")
        lines.append("- 文档与产物落位原则：值得保留或跨任务引用的任务产物（规格书、排查/验收报告、SQL/补丁草案、操作卡）放 `artifacts/`；一次性分析/探测脚本（`*.py`、`*.sh`）、原始大日志/数据导出与试跑临时文件一律放 `scratch/`（便于后续整目录安全清理，不混入 `artifacts/` 或任务根目录），且均不污染代码仓库；仅在内容已定稿且作为长期项目事实（架构/协议/SOP/ADR）时再写入代码目录，晋升后不在任务目录保留重复副本。")
        lines.append("- 阶段进展使用 `pitask_add_checkpoint`；里程碑使用 `pitask_add_milestone` / `pitask_update_milestone`；待办使用 `pitask_add_todo` / `pitask_update_todo`；结构化清单使用 `pitask_query_list` / `pitask_upsert_list_item`。")
        lines.append("- 如需使用敏感凭据，仅通过 `pitask_secret_request` 与 `pitask_secret_exec` 操作，不索取或输出明文。")
        lines.append("- 不直接操作 PiTask SQLite 数据库；不擅自启动子任务、推送代码或打标签。")
        lines.append("- 恢复上下文后，请先简要确认你的理解，再承接「下一步动作」继续推进。")
        return lines.joined(separator: "\n")
    }

    // MARK: - English

    private static func renderEnglish(brief: TaskBrief) -> String {
        var lines: [String] = []
        lines.append("Please take over and continue the following PiTask persistent task using the connected `pitask` MCP server as the single source of truth (do not create a separate task tracking system).")
        lines.append("")
        lines.append("## Task Identity")
        lines.append("- Task ID: `\(brief.task.id)`")
        lines.append("- Title: \(brief.task.title)")
        lines.append("- Status: `\(brief.task.status.rawValue)` (segment #\(brief.activeSegmentIndex))")
        lines.append("- Task Directory: `\(brief.taskDir)`")
        if let parent = brief.parent {
            lines.append("- Parent Task: `\(parent.id)` \(parent.title)")
        }
        if let project = brief.project {
            lines.append("- Project: \(project.name) (slug: `\(project.slug)`)")
            for repo in project.repositories {
                let label = repo.name.isEmpty ? repo.slug : repo.name
                lines.append("  - Repository: \(label) -> `\(repo.path)`")
            }
        }

        let summaryParts = progressSummaryParts(brief: brief, english: true)
        if !summaryParts.isEmpty {
            lines.append("- Snapshot: \(summaryParts.joined(separator: " · "))")
        }

        lines.append("")
        lines.append("## Latest Handoff Summary")
        if let handoff = brief.lastHandoff {
            if !handoff.currentState.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                lines.append("- Current State: \(handoff.currentState.trimmingCharacters(in: .whitespacesAndNewlines))")
            }
            if !handoff.nextAction.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                lines.append("- Next Action: \(handoff.nextAction.trimmingCharacters(in: .whitespacesAndNewlines))")
            }
            if !handoff.blockers.isEmpty {
                lines.append("- Blockers:")
                for item in handoff.blockers { lines.append("  - \(item)") }
            }
            if !handoff.openQuestions.isEmpty {
                lines.append("- Open Questions:")
                for item in handoff.openQuestions { lines.append("  - \(item)") }
            }
            if !handoff.keyRefs.isEmpty {
                lines.append("- Key References:")
                for item in handoff.keyRefs { lines.append("  - \(item)") }
            }
        } else if let note = brief.lastHandoffNote, !note.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            lines.append(note.trimmingCharacters(in: .whitespacesAndNewlines))
        } else if let latestCP = brief.recentCheckpoints.first {
            lines.append("- Latest Checkpoint (#\(latestCP.id) / \(latestCP.level.rawValue)): \(latestCP.summary)")
        } else {
            lines.append("- No prior handoff summary yet; load the full task brief via MCP below before proceeding.")
        }

        lines.append("")
        lines.append("## Step 1: Restore Full Context")
        lines.append("1. Call MCP `pitask_task_brief` with `{\"task_id\": \"\(brief.task.id)\"}` to load milestones, checkpoints, unread inbox, todos, and structured lists.")
        if let project = brief.project {
            lines.append("2. Call MCP `pitask_project_context` with `{\"ref\": \"\(project.slug)\"}` to load project metadata and repository guidelines (read `AGENTS.md` if present).")
            lines.append("3. If you need details from earlier turns, use `pitask_history_search` / `pitask_history_read`.")
        } else {
            lines.append("2. If you need details from earlier turns, use `pitask_history_search` / `pitask_history_read`.")
        }

        lines.append("")
        lines.append("## Collaboration & Persistence Rules")
        lines.append("- Continue under existing Task ID `\(brief.task.id)`; do not create a duplicate main task.")
        lines.append("- File placement rule: keep task deliverables worth retaining or referencing (specs, audit/verification reports, SQL/patch drafts, checklists) in `artifacts/`, and put one-off probe/analysis scripts (`*.py`, `*.sh`), raw log/data dumps, and disposable test stubs in `scratch/` (so `scratch/` can be safely wiped without touching `artifacts/`); only write to a bound repository (e.g. `docs/`, `AGENTS.md`, specs/ADRs) for finalized, long-lived project truths, without keeping duplicate copies in the Task Directory.")
        lines.append("- Record progress with `pitask_add_checkpoint`; update milestones via `pitask_add_milestone` / `pitask_update_milestone`; manage todos via `pitask_add_todo` / `pitask_update_todo`; manage structured lists via `pitask_query_list` / `pitask_upsert_list_item`.")
        lines.append("- For sensitive credentials, only use `pitask_secret_request` and `pitask_secret_exec`; never ask for or print plaintext secrets.")
        lines.append("- Do not access PiTask's SQLite database directly; do not spawn subtasks, push commits, or tag releases without approval.")
        lines.append("- After restoring context, briefly confirm your understanding and continue from the Next Action.")
        return lines.joined(separator: "\n")
    }

    private static func progressSummaryParts(brief: TaskBrief, english: Bool) -> [String] {
        var parts: [String] = []
        if !brief.milestones.isEmpty {
            let doneCount = brief.milestones.filter { $0.status == .done }.count
            parts.append(english ? "Milestones \(doneCount)/\(brief.milestones.count)" : "里程碑 \(doneCount)/\(brief.milestones.count)")
        }
        if !brief.unreadInbox.isEmpty {
            parts.append(english ? "Unread inbox \(brief.unreadInbox.count)" : "未读收件箱 \(brief.unreadInbox.count)")
        }
        if !brief.openTodos.isEmpty {
            parts.append(english ? "Open todos \(brief.openTodos.count)" : "未完成待办 \(brief.openTodos.count)")
        }
        if !brief.activeLists.isEmpty {
            parts.append(english ? "Lists \(brief.activeLists.count)" : "结构化清单 \(brief.activeLists.count)")
        }
        if !brief.availableSecrets.isEmpty {
            parts.append(english ? "Secret slots \(brief.availableSecrets.count)" : "临时凭据槽 \(brief.availableSecrets.count)")
        }
        return parts
    }
}
