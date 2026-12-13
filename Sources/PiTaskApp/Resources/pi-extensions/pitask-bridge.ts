import { execFile } from "node:child_process";
import { existsSync, readFileSync } from "node:fs";
import { join, resolve } from "node:path";
import { promisify } from "node:util";

const execFileAsync = promisify(execFile);

const PITASK_BIN = process.env.PITASK_BIN || "pitask";
const PITASK_TASK_ID = process.env.PITASK_TASK_ID || "";
const PITASK_PROJECT_ID = process.env.PITASK_PROJECT_ID || "";
const PITASK_DATA_DIR = process.env.PITASK_DATA_DIR || "";
const PITASK_APP_SUPPORT_DIR = process.env.PITASK_APP_SUPPORT_DIR || "";
const PITASK_SANDBOX_MODE = (process.env.PITASK_SANDBOX_MODE || "interactive").toLowerCase();

interface GuardConfig {
  auto_wake_max_turns: number;
  auto_wake_restricted_mode: boolean;
  block_secret_directory_access: boolean;
}

interface SandboxRuleEntry {
  id: string;
  tools: string[];
  pattern?: string;
  check?: string;
  when_auto_start?: boolean;
  interactive: "allow" | "confirm" | "block" | "block_once";
  restricted: "allow" | "confirm" | "block" | "block_once";
  reason?: string;
}

const DEFAULT_SANDBOX_RULES: SandboxRuleEntry[] = [
  {
    id: "git-remote-write",
    tools: ["bash"],
    pattern: "\\bgit\\s+(push|reset\\s+--hard|rebase|filter-branch)\\b",
    interactive: "confirm",
    restricted: "block",
    reason: "Git push or history-rewriting command requires confirmation.",
  },
  {
    id: "remote-shell",
    tools: ["bash"],
    pattern: "\\b(ssh|scp|rsync)\\b",
    interactive: "confirm",
    restricted: "block",
    reason: "Remote host access (ssh/scp/rsync) requires confirmation.",
  },
  {
    id: "infra",
    tools: ["bash"],
    pattern: "\\b(kubectl|helm|terraform|aliyun|docker\\s+(push|rm|rmi))\\b",
    interactive: "confirm",
    restricted: "block",
    reason: "Infrastructure / container mutation command requires confirmation.",
  },
  {
    id: "db-write",
    tools: ["bash"],
    pattern: "\\b(mysql|psql|redis-cli|mongosh)\\b.*\\b(insert|update|delete|drop|alter|truncate|set|del|flush)\\b",
    interactive: "confirm",
    restricted: "block",
    reason: "Database mutating CLI command requires confirmation.",
  },
  {
    id: "http-write",
    tools: ["bash"],
    pattern: "\\b(curl|wget)\\b.*(-X\\s*(POST|PUT|DELETE|PATCH)|--request\\s+(POST|PUT|DELETE|PATCH)|--data\\b|\\s-d\\s|\\s-F\\s)",
    interactive: "confirm",
    restricted: "block",
    reason: "HTTP mutating request requires confirmation.",
  },
  {
    id: "destructive",
    tools: ["bash"],
    pattern: "\\brm\\s+-[a-z]*r[a-z]*f|\\brm\\s+-[a-z]*f[a-z]*r|\\bsudo\\b|chmod\\s+-R\\s+777",
    interactive: "confirm",
    restricted: "block",
    reason: "Destructive filesystem or privileged command requires confirmation.",
  },
  {
    id: "secret-bypass-bash",
    tools: ["bash"],
    pattern: "ephemeral-configs|\\bpitask\\s+secret\\s+(set|exec)\\b",
    interactive: "block",
    restricted: "block",
    reason: "Direct access to ephemeral-configs or `pitask secret set/exec` via bash is blocked. Use `pitask_secret_exec` tool instead.",
  },
  {
    id: "secret-bypass-fs",
    tools: ["read", "grep", "find", "ls"],
    check: "secret_dir_path",
    interactive: "block",
    restricted: "block",
    reason: "Direct inspection of ephemeral-configs is blocked. Use `pitask_secret_exec` tool instead.",
  },
  {
    id: "subtask-autostart",
    tools: ["pitask_subtask_spawn"],
    when_auto_start: true,
    interactive: "allow",
    restricted: "block",
    reason: "Spawning auto-started subtasks is blocked in restricted mode.",
  },
  {
    id: "repo-agents-first",
    tools: ["write", "edit"],
    check: "repo_agents_md_read",
    interactive: "block_once",
    restricted: "block_once",
    reason: "Read the repository's AGENTS.md before editing files in this bound repository.",
  },
];

function loadSandboxRules(): SandboxRuleEntry[] {
  if (!PITASK_APP_SUPPORT_DIR) return DEFAULT_SANDBOX_RULES;
  try {
    const raw = readFileSync(join(PITASK_APP_SUPPORT_DIR, "sandbox-rules.json"), "utf8");
    const parsed = JSON.parse(raw);
    if (Array.isArray(parsed) && parsed.length > 0) {
      return parsed;
    }
  } catch {
    // fall back to built-in defaults
  }
  return DEFAULT_SANDBOX_RULES;
}

function loadGuardConfig(): GuardConfig {
  const defaults: GuardConfig = {
    auto_wake_max_turns: 30,
    auto_wake_restricted_mode: true,
    block_secret_directory_access: true,
  };
  if (!PITASK_DATA_DIR) return defaults;
  try {
    const raw = readFileSync(join(PITASK_DATA_DIR, "pitask.json"), "utf8");
    const parsed = JSON.parse(raw);
    return {
      auto_wake_max_turns:
        typeof parsed.auto_wake_max_turns === "number" ? parsed.auto_wake_max_turns : defaults.auto_wake_max_turns,
      auto_wake_restricted_mode:
        typeof parsed.auto_wake_restricted_mode === "boolean"
          ? parsed.auto_wake_restricted_mode
          : defaults.auto_wake_restricted_mode,
      block_secret_directory_access:
        typeof parsed.block_secret_directory_access === "boolean"
          ? parsed.block_secret_directory_access
          : defaults.block_secret_directory_access,
    };
  } catch {
    return defaults;
  }
}

function isUserUnattended(hasUI: boolean): boolean {
  if (!hasUI) return true;
  if (!PITASK_APP_SUPPORT_DIR) return false;
  try {
    const raw = readFileSync(join(PITASK_APP_SUPPORT_DIR, "presence.json"), "utf8");
    const parsed = JSON.parse(raw);
    return Boolean(parsed.unattended || parsed.screen_locked);
  } catch {
    return false;
  }
}

interface RuleEvaluation {
  ruleId: string;
  action: "allow" | "confirm" | "block" | "block_once";
  summary: string;
  blockOnceKey?: string;
}

function evaluateSandboxRules(
  toolName: string,
  input: any,
  opts: {
    effectiveRestricted: boolean;
    boundRepoPaths: string[];
    readRepoAgentsSet: Set<string>;
    ephemeralDir: string;
    config: GuardConfig;
    rules: SandboxRuleEntry[];
  }
): RuleEvaluation | null {
  const args = (input && typeof input === "object") ? input : {};
  const ephemeralNorm = opts.ephemeralDir ? resolve(opts.ephemeralDir) : "";

  for (const rule of opts.rules) {
    if (!Array.isArray(rule.tools) || !rule.tools.includes(toolName)) continue;

    // Respect legacy toggle for secret directory rules
    if ((rule.id === "secret-bypass-bash" || rule.id === "secret-bypass-fs") && !opts.config.block_secret_directory_access) {
      continue;
    }

    const action = opts.effectiveRestricted ? rule.restricted : rule.interactive;
    if (!action || action === "allow") continue;

    if (rule.check === "secret_dir_path") {
      const targetPath = String(args.path || args.file_path || args.directory || "").trim();
      if (!targetPath) continue;
      const resolved = resolve(targetPath);
      if (
        resolved.includes("ephemeral-configs") ||
        (ephemeralNorm && (resolved === ephemeralNorm || resolved.startsWith(ephemeralNorm + "/")))
      ) {
        return {
          ruleId: rule.id,
          action,
          summary: rule.reason || `Direct inspection of ephemeral-configs (${targetPath}) is blocked.`,
        };
      }
      continue;
    }

    if (rule.check === "repo_agents_md_read") {
      const targetPath = String(args.path || args.file_path || "").trim();
      if (!targetPath) continue;
      const resolved = resolve(targetPath);
      for (const repoPath of opts.boundRepoPaths) {
        const normRepo = resolve(repoPath);
        if (resolved === normRepo || resolved.startsWith(normRepo + "/")) {
          const agentsPath = join(normRepo, "AGENTS.md");
          if (existsSync(agentsPath) && !opts.readRepoAgentsSet.has(normRepo)) {
            return {
              ruleId: rule.id,
              action,
              summary: `Please read ${agentsPath} before modifying files in ${normRepo}.`,
              blockOnceKey: `repo_agents:${normRepo}`,
            };
          }
        }
      }
      continue;
    }

    if (rule.when_auto_start === true) {
      if (Boolean(args.auto_start)) {
        return {
          ruleId: rule.id,
          action,
          summary: rule.reason || `Spawning auto-started subtask "${String(args.title || "")}" is restricted.`,
        };
      }
      continue;
    }

    if (rule.pattern) {
      const cmd = String(args.command || "");
      try {
        const re = new RegExp(rule.pattern, "i");
        if (re.test(cmd)) {
          const preview = cmd.replace(/\s+/g, " ").trim().slice(0, 140);
          return {
            ruleId: rule.id,
            action,
            summary: `${rule.reason || rule.id}: ${preview}`,
          };
        }
      } catch {
        // ignore invalid user regex
      }
    }
  }

  // In restricted mode, also block direct write/edit to bound repositories at Layer-2 for clear error messaging
  if (opts.effectiveRestricted && (toolName === "write" || toolName === "edit")) {
    const targetPath = String(args.path || args.file_path || "").trim();
    if (targetPath) {
      const resolved = resolve(targetPath);
      for (const repoPath of opts.boundRepoPaths) {
        const normRepo = resolve(repoPath);
        if (resolved === normRepo || resolved.startsWith(normRepo + "/")) {
          return {
            ruleId: "restricted-repo-write",
            action: "block",
            summary: `Write/edit inside bound repository (${resolved}) is blocked in restricted mode.`,
          };
        }
      }
    }
  }

  return null;
}

async function runPiTask(args: string[]): Promise<any> {
  const sepIdx = args.indexOf("--");
  const finalArgs =
    sepIdx >= 0
      ? [...args.slice(0, sepIdx), "--json", ...args.slice(sepIdx)]
      : [...args, "--json"];
  try {
    const { stdout } = await execFileAsync(PITASK_BIN, finalArgs, {
      env: process.env,
      maxBuffer: 10 * 1024 * 1024,
    });
    const parsed = JSON.parse(stdout.trim());
    if (!parsed.ok) {
      throw new Error(parsed.error?.message || "pitask command failed");
    }
    return parsed.data;
  } catch (err: any) {
    const rawOut = typeof err?.stdout === "string" ? err.stdout.trim() : "";
    if (rawOut.startsWith("{")) {
      try {
        const parsed = JSON.parse(rawOut);
        if (parsed.ok && parsed.data !== undefined) {
          return parsed.data;
        }
        if (parsed.error?.message) {
          throw new Error(parsed.error.message);
        }
      } catch (inner) {
        if (inner instanceof Error && inner.message !== err?.message && !inner.message.includes("JSON")) {
          throw inner;
        }
      }
    }
    throw err;
  }
}

function textResult(data: unknown) {
  return { content: [{ type: "text", text: JSON.stringify(data, null, 2) }] };
}

const PITASK_RULES_TEXT = [
  "## PiTask Operating Rules",
  "1. Keep scratch files, investigation scripts, and temporary outputs inside the current Task Dir (cwd); NEVER pollute bound business repositories with task drafts.",
  "2. Persist key progress using pitask_milestone, pitask_checkpoint, pitask_todo, and pitask_list.",
  "3. For parallel or deep side-investigations, spawn a real subtask via pitask_subtask_spawn.",
  "4. For recurring or one-shot background checks, create and manage 0-Token shell scheduled jobs via pitask_job_create, pitask_job_list, and pitask_job_manage.",
  "5. For long-running scripts/migrations whose progress the user should watch live, allocate a managed stdout port via pitask_log(action='create') and redirect script output (`> \"<file_path>\" 2>&1`) to it.",
  "6. Before modifying code or running commands inside a bound repository that lists an AGENTS.md file, read that repository's AGENTS.md once per segment.",
  "7. When starting a fresh segment or needing older details, use the Index in pitask_progress to query pitask_brief / pitask_list / pitask_todo on demand.",
  "8. If you are unsure about an earlier detail (command output, error, decision) from a previous segment or before compaction, search with pitask_history_search and expand with pitask_history_read instead of guessing.",
  "9. When running SwiftPM commands inside PiTask's macOS Seatbelt sandbox, pass `--disable-sandbox` (e.g. `swift build --disable-sandbox`, `swift test --disable-sandbox`) to avoid nested sandbox conflicts.",
].join("\n");

function formatIdentitySection(brief: any): string {
  const repos = (brief.project?.repositories || [])
    .map((r: any) => {
      const agentsPath = r.path ? join(r.path, "AGENTS.md") : "";
      const agentsHint = agentsPath && existsSync(agentsPath) ? ` · conventions: ${agentsPath}` : "";
      return `- ${r.slug} (${r.name}): ${r.path}${agentsHint}`;
    })
    .join("\n") || "- No bound repositories";

  return [
    `# PiTask Structured Context (${brief.task.id}: ${brief.task.title})`,
    `- Task Dir (cwd): ${brief.task_dir}`,
    `- Status: ${brief.task.status} | Parent: ${brief.parent?.id || "none"}`,
    `- Project: ${brief.project ? `${brief.project.name} (${brief.project.slug})` : "none"}`,
    `## Bound Repositories\n${repos}`,
  ].join("\n");
}

function formatProgressSection(brief: any): string {
  const milestones = (brief.milestones || [])
    .map((m: any) => `- ${m.id} [${m.status}${m.ready ? ", ready" : ""}]: ${m.title}`)
    .join("\n") || "- (none)";

  const indexLines: string[] = [];
  const checkpoints = Array.isArray(brief.recent_checkpoints) ? brief.recent_checkpoints : [];
  if (checkpoints.length > 0) {
    const latest = checkpoints[0];
    const cleanSummary = String(latest.summary || "").replace(/\s+/g, " ").trim();
    const truncated = cleanSummary.length > 160 ? `${cleanSummary.slice(0, 160)}…` : cleanSummary;
    indexLines.push(`- Checkpoints: latest #${latest.id} [${latest.level || "ok"}]: ${truncated}`);
  }
  const activeLists = Array.isArray(brief.active_lists) ? brief.active_lists : [];
  if (activeLists.length > 0) {
    const listSummary = activeLists
      .map((l: any) => `${l.key} (${l.active_record_count ?? 0} rows)`)
      .join(" · ");
    indexLines.push(`- Lists: ${listSummary}`);
  }
  const openTodos = Array.isArray(brief.open_todos) ? brief.open_todos : [];
  if (openTodos.length > 0) {
    indexLines.push(`- Open todos: ${openTodos.length}`);
  }

  const indexBlock = indexLines.length > 0
    ? `\n## Index (query on demand)\n${indexLines.join("\n")}`
    : "";

  return `## Milestones\n${milestones}${indexBlock}`;
}

function formatInboxSection(brief: any): string | null {
  const unread = Array.isArray(brief.unread_inbox) ? brief.unread_inbox : [];
  if (unread.length === 0) return null;
  const lines = unread
    .map((m: any) => `- #${m.id} [${m.level}/${m.kind}] ${m.summary}`)
    .join("\n");
  return `## Unread Inbox\n${lines}`;
}

function formatSecretsSection(brief: any): string | null {
  const secrets = Array.isArray(brief.available_secrets) ? brief.available_secrets : [];
  if (secrets.length === 0) return null;
  const lines = secrets
    .map((s: any) => `- ${s.id} [${s.status}] keys=[${(s.field_keys || []).join(",")}]`)
    .join("\n");
  return `## Available Ephemeral Secret Slots (use pitask_secret_exec; never ask user to paste secrets in chat)\n${lines}`;
}

function formatHandoffSection(brief: any): string | null {
  const h = brief.last_handoff;
  if (h && typeof h === "object") {
    const lines: string[] = [];
    if (h.current_state) lines.push(`- Current state: ${String(h.current_state).trim()}`);
    if (h.next_action) lines.push(`- Next action: ${String(h.next_action).trim()}`);
    if (Array.isArray(h.blockers) && h.blockers.length > 0) {
      lines.push(`- Blockers: ${h.blockers.join("; ")}`);
    }
    if (Array.isArray(h.open_questions) && h.open_questions.length > 0) {
      lines.push(`- Open questions: ${h.open_questions.join("; ")}`);
    }
    if (Array.isArray(h.key_refs) && h.key_refs.length > 0) {
      lines.push(`- Key refs: ${h.key_refs.join(", ")}`);
    }
    if (lines.length > 0) {
      return `## Previous Segment Handoff\n${lines.join("\n")}`;
    }
  }
  const note = typeof brief.last_handoff_note === "string" ? brief.last_handoff_note.trim() : "";
  if (!note) return null;
  const suffix = brief.last_handoff_source === "fallback" ? " (fallback excerpt)" : "";
  return `## Previous Segment Handoff${suffix}\n${note}`;
}

export default function piTaskBridge(pi: any) {
  if (!PITASK_TASK_ID) return;

  let autoWakeRun = false;
  let autoWakeTurnCount = 0;
  let autoWakeLimitNotified = false;
  let boundRepoPaths: string[] = [];
  const readRepoAgentsSet = new Set<string>();
  const blockedOnceKeys = new Set<string>();
  const ephemeralDir = PITASK_APP_SUPPORT_DIR ? join(PITASK_APP_SUPPORT_DIR, "ephemeral-configs") : "";

  pi.on("before_agent_start", async (event: any) => {
    const promptText = typeof event?.prompt === "string" ? event.prompt : "";
    autoWakeRun =
      event?.messageType === "user" &&
      (promptText.startsWith("[PiTask Inbox Auto-Wake]") || promptText.startsWith("[PiTask Auto-Wake]"));
    autoWakeTurnCount = 0;
    autoWakeLimitNotified = false;

    try {
      const brief = await runPiTask(["task", "brief", PITASK_TASK_ID]);
      boundRepoPaths = (brief.project?.repositories || [])
        .map((r: any) => String(r.path || "").trim())
        .filter(Boolean);

      const identity = formatIdentitySection(brief);
      const handoff = formatHandoffSection(brief);
      const progress = formatProgressSection(brief);
      const inbox = formatInboxSection(brief);
      const secrets = formatSecretsSection(brief);

      // Prefer named prompt sections so Pi diffs changed sections and preserves prompt cache prefix
      if (event?.systemPromptOptions?.sections && typeof event.systemPromptOptions.sections === "object") {
        const sections = event.systemPromptOptions.sections;
        sections["pitask_rules"] = PITASK_RULES_TEXT;
        sections["pitask_identity"] = identity;
        sections["pitask_handoff"] = handoff;
        sections["pitask_progress"] = progress;
        sections["pitask_inbox"] = inbox;
        sections["pitask_secrets"] = secrets;
        return {};
      }

      // Fallback for older Pi runtimes without systemPromptOptions.sections
      const fallbackText = [identity, progress, inbox, secrets, handoff, PITASK_RULES_TEXT]
        .filter(Boolean)
        .join("\n\n");
      return { systemPrompt: (event.systemPrompt || "") + "\n" + fallbackText };
    } catch {
      return {};
    }
  });

  pi.on("turn_end", async () => {
    if (autoWakeRun) {
      autoWakeTurnCount += 1;
    }
  });

  pi.on("tool_call", async (event: any, ctx: any) => {
    const toolName = String(event?.toolName || "");
    const input = event?.input || {};

    // Track when model reads a bound repository's AGENTS.md so `repo-agents-first` passes afterwards
    if (toolName === "read") {
      const readPath = String(input.path || input.file_path || "").trim();
      if (readPath) {
        const resolved = resolve(readPath);
        for (const repoPath of boundRepoPaths) {
          const normRepo = resolve(repoPath);
          if (resolved === join(normRepo, "AGENTS.md")) {
            readRepoAgentsSet.add(normRepo);
          }
        }
      }
    }

    const config = loadGuardConfig();

    // §2.4 Auto-wake max turn guard
    if (autoWakeRun && config.auto_wake_max_turns > 0 && autoWakeTurnCount >= config.auto_wake_max_turns) {
      if (!autoWakeLimitNotified) {
        autoWakeLimitNotified = true;
        try {
          await runPiTask([
            "inbox",
            "send",
            "--to",
            PITASK_TASK_ID,
            "--from",
            "pitask:guard",
            "--kind",
            "alert",
            "--level",
            "warn",
            "--ref",
            `autowake:maxturns:${PITASK_TASK_ID}`,
            "--summary",
            `自动唤醒轮已达最大步数上限 (${config.auto_wake_max_turns} 轮)，已中止后续工具调用，等待人工检视。`,
          ]);
        } catch {
          // best-effort inbox alert
        }
      }
      return {
        block: true,
        reason: `Auto-wake turn limit reached (${config.auto_wake_max_turns} turns). Summarize current findings and stop.`,
      };
    }

    const effectiveRestricted =
      PITASK_SANDBOX_MODE === "restricted" || (autoWakeRun && config.auto_wake_restricted_mode);
    const rules = loadSandboxRules();
    const verdict = evaluateSandboxRules(toolName, input, {
      effectiveRestricted,
      boundRepoPaths,
      readRepoAgentsSet,
      ephemeralDir,
      config,
      rules,
    });
    if (!verdict) return;

    if (verdict.action === "block_once") {
      const key = verdict.blockOnceKey || verdict.ruleId;
      if (blockedOnceKeys.has(key)) return;
      blockedOnceKeys.add(key);
      return { block: true, reason: verdict.summary };
    }

    if (verdict.action === "confirm") {
      if (ctx?.hasUI && ctx?.ui?.confirm && !isUserUnattended(Boolean(ctx.hasUI))) {
        const approved = await ctx.ui.confirm(
          "PiTask 安全护栏：高风险操作确认",
          `${verdict.summary}\n\n允许继续执行吗？`
        );
        if (approved) return;
      }
    }

    // Block (or confirm rejected / unattended): queue warn inbox item in restricted mode
    if (effectiveRestricted) {
      const callId = String(event?.toolCallId || Date.now());
      try {
        await runPiTask([
          "inbox",
          "send",
          "--to",
          PITASK_TASK_ID,
          "--from",
          "pitask:guard",
          "--kind",
          "alert",
          "--level",
          "warn",
          "--ref",
          `blocked:${callId}`,
          "--summary",
          `沙箱规则拦截 (${verdict.ruleId})：${verdict.summary}`,
        ]);
      } catch {
        // best-effort inbox alert
      }
    }
    return {
      block: true,
      reason: `Blocked by PiTask guard (${verdict.ruleId}): ${verdict.summary}`,
    };
  });

  // §15.1 Observability: append clear sandbox hint when a tool hits OS-level EPERM
  pi.on("tool_result", async (event: any) => {
    if (PITASK_SANDBOX_MODE === "disabled") return;
    const content = Array.isArray(event?.content) ? event.content : [];
    const hasEperm = content.some(
      (c: any) => c?.type === "text" && typeof c.text === "string" && c.text.includes("Operation not permitted")
    );
    if (!hasEperm) return;
    return {
      content: [
        ...content,
        {
          type: "text",
          text: `\n[PiTask Sandbox (${PITASK_SANDBOX_MODE})] Operation blocked by macOS Seatbelt sandbox. Do not retry with workarounds; ask the user or adjust sandbox settings if write access is required.`,
        },
      ],
    };
  });

  pi.registerTool({
    name: "pitask_brief",
    label: "PiTask Brief",
    description: "Fetch the latest structured task brief (milestones, checkpoints, unread inbox, repos, secret summaries).",
    parameters: { type: "object", properties: {} },
    async execute() {
      return textResult(await runPiTask(["task", "brief", PITASK_TASK_ID]));
    },
  });

  pi.registerTool({
    name: "pitask_milestone",
    label: "PiTask Milestone",
    description: "Add or update a milestone on the current task.",
    parameters: {
      type: "object",
      properties: {
        action: { type: "string", enum: ["add", "update"] },
        id: { type: "string" },
        title: { type: "string" },
        status: { type: "string", enum: ["pending", "active", "blocked", "done"] },
        note: { type: "string" },
        depends_on: { type: "array", items: { type: "string" } },
      },
      required: ["action"],
    },
    async execute(_id: string, params: any) {
      if (params.action === "add") {
        const args = ["milestone", "add", PITASK_TASK_ID, "--title", params.title];
        if (params.id) args.push("--id", params.id);
        if (params.note) args.push("--note", params.note);
        for (const dep of params.depends_on || []) args.push("--depends-on", dep);
        return textResult(await runPiTask(args));
      }
      const args = ["milestone", "update", params.id, "--task", PITASK_TASK_ID];
      if (params.title) args.push("--title", params.title);
      if (params.status) args.push("--status", params.status);
      if (params.note) args.push("--note", params.note);
      return textResult(await runPiTask(args));
    },
  });

  pi.registerTool({
    name: "pitask_checkpoint",
    label: "PiTask Checkpoint",
    description: "Record a structured progress checkpoint heartbeat on the current task.",
    parameters: {
      type: "object",
      properties: {
        summary: { type: "string" },
        level: { type: "string", enum: ["ok", "warn", "error"] },
        pct: { type: "number" },
      },
      required: ["summary"],
    },
    async execute(_id: string, params: any) {
      const args = ["checkpoint", "add", PITASK_TASK_ID, "--summary", params.summary];
      if (params.level) args.push("--level", params.level);
      if (typeof params.pct === "number") args.push("--pct", String(Math.round(params.pct)));
      return textResult(await runPiTask(args));
    },
  });

  pi.registerTool({
    name: "pitask_inbox_list",
    label: "PiTask Inbox List",
    description: "List inbox messages for the current task (defaults to unread only). Much lighter than pitask_brief when you only need to inspect inbox notifications.",
    parameters: {
      type: "object",
      properties: {
        state: {
          type: "string",
          enum: ["unread", "acked", "all"],
          description: "Filter by inbox state (default: unread)",
        },
      },
    },
    async execute(_id: string, params: any) {
      const args = ["inbox", "list", "--task", PITASK_TASK_ID];
      const state = params?.state || "unread";
      if (state === "unread" || state === "acked") {
        args.push("--state", state);
      }
      return textResult(await runPiTask(args));
    },
  });

  pi.registerTool({
    name: "pitask_inbox_send",
    label: "PiTask Inbox Send",
    description: "Send a structured report, milestone notice, or alert to another task (e.g., parent task).",
    parameters: {
      type: "object",
      properties: {
        to_task_id: { type: "string" },
        summary: { type: "string" },
        kind: { type: "string", enum: ["milestone", "checkpoint", "report", "alert"] },
        level: { type: "string", enum: ["ok", "warn", "error"] },
        ref: { type: "string" },
      },
      required: ["to_task_id", "summary"],
    },
    async execute(_id: string, params: any) {
      const args = ["inbox", "send", "--to", params.to_task_id, "--from", PITASK_TASK_ID, "--summary", params.summary];
      if (params.kind) args.push("--kind", params.kind);
      if (params.level) args.push("--level", params.level);
      if (params.ref) args.push("--ref", params.ref);
      return textResult(await runPiTask(args));
    },
  });

  pi.registerTool({
    name: "pitask_inbox_ack",
    label: "PiTask Inbox Ack",
    description: "Acknowledge one or more handled inbox messages in a single call. Prefer `ids: [141, 142, ...]` or `all: true` when acknowledging multiple unread items to save tool calls and tokens.",
    parameters: {
      type: "object",
      properties: {
        id: { type: "number", description: "Single inbox message ID to acknowledge" },
        ids: {
          type: "array",
          items: { type: "number" },
          description: "Batch list of inbox message IDs to acknowledge in one call",
        },
        all: {
          type: "boolean",
          description: "Set true to acknowledge all unread inbox messages for the current task in one call",
        },
      },
    },
    async execute(_id: string, params: any) {
      if (params?.all) {
        return textResult(await runPiTask(["inbox", "ack", "--all", "--task", PITASK_TASK_ID]));
      }
      const ids: number[] = Array.isArray(params?.ids)
        ? params.ids.filter((v: any) => typeof v === "number" && Number.isFinite(v))
        : [];
      if (ids.length > 0) {
        return textResult(await runPiTask(["inbox", "ack", "--ids", ids.join(",")]));
      }
      if (typeof params?.id === "number" && Number.isFinite(params.id)) {
        return textResult(await runPiTask(["inbox", "ack", String(params.id)]));
      }
      throw new Error("pitask_inbox_ack requires `id`, `ids`, or `all: true`.");
    },
  });

  pi.registerTool({
    name: "pitask_subtask_spawn",
    label: "PiTask Subtask Spawn",
    description: "Create a persistent child task under the current task and optionally request background execution.",
    parameters: {
      type: "object",
      properties: {
        title: { type: "string" },
        goal: { type: "string" },
        milestones: { type: "array", items: { type: "string" } },
        auto_start: { type: "boolean" },
        prompt: { type: "string" },
      },
      required: ["title"],
    },
    async execute(_id: string, params: any, _signal: any, _onUpdate: any, ctx: any) {
      let shouldStart = Boolean(params.auto_start);
      if (shouldStart && ctx?.ui?.confirm) {
        shouldStart = await ctx.ui.confirm(
          `Start Subtask: ${params.title}`,
          params.goal || params.prompt || "Allow PiTask to start this subtask in the background?"
        );
      }
      const args = ["task", "create", params.title, "--parent", PITASK_TASK_ID, "--status", shouldStart ? "active" : "todo"];
      if (params.goal) args.push("--goal", params.goal);
      const task = await runPiTask(args);
      for (const m of params.milestones || []) {
        await runPiTask(["milestone", "add", task.id, "--title", m]);
      }
      return textResult({
        task,
        auto_start_approved: shouldStart,
        initial_prompt: params.prompt || params.goal || "",
      });
    },
  });

  pi.registerTool({
    name: "pitask_todo",
    label: "PiTask Todo",
    description: "List, add, complete, or dismiss todos bound to the current task (or across all tasks when all_tasks=true).",
    parameters: {
      type: "object",
      properties: {
        action: { type: "string", enum: ["list", "add", "done", "dismiss"] },
        title: { type: "string", description: "Todo title (required when action=add)" },
        todo_id: { type: "string", description: "Todo ID (required when action=done or dismiss)" },
        status: { type: "string", enum: ["open", "done", "dismissed"], description: "Optional status filter for action=list" },
        due: { type: "string", description: "Optional due date/time string for action=add" },
        note: { type: "string", description: "Optional note for add/done/dismiss" },
        all_tasks: { type: "boolean", description: "When action=list, list todos across all tasks instead of only the current task" },
      },
      required: ["action"],
    },
    async execute(_id: string, params: any) {
      if (params.action === "list") {
        const args = ["todo", "list"];
        if (!params.all_tasks) args.push("--task", PITASK_TASK_ID);
        if (params.status) args.push("--status", params.status);
        return textResult(await runPiTask(args));
      }
      if (params.action === "add") {
        const args = ["todo", "add", "--title", params.title, "--task", PITASK_TASK_ID];
        if (PITASK_PROJECT_ID) args.push("--project", PITASK_PROJECT_ID);
        if (params.due) args.push("--due", params.due);
        if (params.note) args.push("--note", params.note);
        return textResult(await runPiTask(args));
      }
      const args = ["todo", params.action, params.todo_id];
      if (params.note) args.push("--note", params.note);
      return textResult(await runPiTask(args));
    },
  });

  pi.registerTool({
    name: "pitask_list",
    label: "PiTask Structured List",
    description:
      'Manage typed wide-table lists (create, show, items, upsert, stats, archive). For action="create", pass fields as a map of columnName -> { type: "text"|"number"|"select"|"date"|"link"|"bool", required?: boolean, options?: string[], description?: string }. Example fields: {"item": {"type": "text", "required": true}, "status": {"type": "select", "options": ["todo", "doing", "done"]}}.',
    parameters: {
      type: "object",
      properties: {
        action: { type: "string", enum: ["create", "show", "items", "upsert", "stats", "archive"] },
        key: { type: "string", description: "Unique list key within the task (e.g. 'checklist')" },
        title: { type: "string", description: "Human-readable list title (for action=create)" },
        description: { type: "string", description: "Optional list description (for action=create)" },
        fields: {
          type: "object",
          description:
            'Column definitions map for action=create. Each value is { type: "text"|"number"|"select"|"date"|"link"|"bool", required?: boolean, options?: string[], description?: string }.',
          additionalProperties: {
            type: "object",
            properties: {
              type: { type: "string", enum: ["text", "number", "select", "date", "link", "bool"] },
              required: { type: "boolean" },
              options: { type: "array", items: { type: "string" } },
              description: { type: "string" },
            },
            required: ["type"],
          },
        },
        record_id: { type: "number", description: "Optional existing record ID to update when action=upsert" },
        data: { type: "object", description: "Row values map for action=upsert (keys match defined fields)" },
        group_by: { type: "string", description: "Field name to group counts by when action=stats" },
      },
      required: ["action", "key"],
    },
    async execute(_id: string, params: any) {
      if (params.action === "create") {
        const args = [
          "list",
          "create",
          "--task",
          PITASK_TASK_ID,
          "--key",
          params.key,
          "--title",
          params.title || params.key,
          "--fields",
          JSON.stringify(params.fields || {}),
        ];
        if (params.description) args.push("--description", params.description);
        return textResult(await runPiTask(args));
      }
      if (params.action === "show") {
        return textResult(await runPiTask(["list", "show", params.key, "--task", PITASK_TASK_ID]));
      }
      if (params.action === "items") {
        return textResult(await runPiTask(["list", "items", params.key, "--task", PITASK_TASK_ID]));
      }
      if (params.action === "upsert") {
        const args = ["list", "upsert", params.key, "--task", PITASK_TASK_ID, "--data", JSON.stringify(params.data || {})];
        if (params.record_id) args.push("--record-id", String(params.record_id));
        return textResult(await runPiTask(args));
      }
      if (params.action === "archive") {
        return textResult(await runPiTask(["list", "archive", params.key, "--task", PITASK_TASK_ID]));
      }
      const args = ["list", "stats", params.key, "--task", PITASK_TASK_ID];
      if (params.group_by) args.push("--group-by", params.group_by);
      return textResult(await runPiTask(args));
    },
  });

  pi.registerTool({
    name: "pitask_secret_request",
    label: "PiTask Secret Request",
    description: "Request a leak-reduced ephemeral secret slot (.env, JSON, or YAML) for human input (keeps plaintext out of chat history and session logs under normal usage).",
    parameters: {
      type: "object",
      properties: {
        id: { type: "string" },
        title: { type: "string" },
        kind: { type: "string", enum: ["env", "file"], description: "Slot kind: env (key-value) or file (json/yaml/custom)" },
        ext: { type: "string", description: "File extension when kind=file: json, yaml, env, txt, etc." },
        scope: { type: "string", enum: ["task", "project", "global"] },
        keys: { type: "array", items: { type: "string" } },
        ttl: { type: "string" },
        wait_for_fill: { type: "boolean" },
      },
      required: ["id", "title"],
    },
    async execute(_id: string, params: any, signal: AbortSignal) {
      const args = ["secret", "request", params.id, "--title", params.title, "--scope", params.scope || "task", "--task", PITASK_TASK_ID];
      if (params.kind) args.push("--kind", params.kind);
      if (params.ext) args.push("--ext", params.ext);
      if (PITASK_PROJECT_ID) args.push("--project", PITASK_PROJECT_ID);
      if (params.ttl) args.push("--ttl", params.ttl);
      for (const k of params.keys || []) args.push("--key", k);
      let summary = await runPiTask(args);
      if (params.wait_for_fill && summary.status === "pending") {
        const deadline = Date.now() + 10 * 60 * 1000;
        while (summary.status === "pending" && Date.now() < deadline && !signal?.aborted) {
          await new Promise((r) => setTimeout(r, 1000));
          summary = await runPiTask(["secret", "status", summary.id]);
        }
      }
      return textResult(summary);
    },
  });

  pi.registerTool({
    name: "pitask_job_list",
    label: "PiTask Job List",
    description: "List scheduled 0-Token shell jobs (defaults to the current task; pass all_tasks=true to list all jobs).",
    parameters: {
      type: "object",
      properties: {
        status: { type: "string", enum: ["active", "paused", "done", "cancelled"] },
        all_tasks: { type: "boolean" },
      },
    },
    async execute(_id: string, params: any) {
      const args = ["job", "list"];
      if (!params?.all_tasks) args.push("--task", PITASK_TASK_ID);
      if (params?.status) args.push("--status", params.status);
      return textResult(await runPiTask(args));
    },
  });

  pi.registerTool({
    name: "pitask_job_create",
    label: "PiTask Job Create",
    description: "Create a 0-Token deterministic shell scheduled job (interval or one-shot) that delivers results to a task's Inbox.",
    parameters: {
      type: "object",
      properties: {
        title: { type: "string", description: "Human-readable job title" },
        cmd: { type: "string", description: "Shell command executed by the scheduler" },
        kind: { type: "string", enum: ["interval", "once"], description: "Schedule kind: interval (repeating) or once (one-shot)" },
        interval_seconds: { type: "number", description: "Interval or delay in seconds (default: 300)" },
        inbox_trigger: {
          type: "string",
          enum: ["never", "on_failure", "on_non_empty_output", "always"],
          description: "When to deliver execution summary into the target task's Inbox (default: on_failure)",
        },
        wake: {
          type: "string",
          enum: ["inherit", "manual", "always"],
          description: "Inbox wake override policy (default: inherit)",
        },
        cwd: { type: "string", description: "Optional working directory (defaults to current task dir)" },
        max_runs: { type: "number", description: "Optional max run count (0 = unlimited)" },
        task_id: { type: "string", description: "Target task ID (defaults to current task)" },
        id: { type: "string", description: "Optional custom job ID" },
      },
      required: ["title", "cmd"],
    },
    async execute(_id: string, params: any) {
      const args = [
        "job",
        "add",
        "--title",
        params.title,
        "--cmd",
        params.cmd,
        "--task",
        params.task_id || PITASK_TASK_ID,
      ];
      if (PITASK_PROJECT_ID) args.push("--project", PITASK_PROJECT_ID);
      if (params.id) args.push("--id", params.id);
      if (params.kind) args.push("--kind", params.kind);
      if (typeof params.interval_seconds === "number") {
        args.push("--interval", String(Math.max(1, Math.round(params.interval_seconds))));
      }
      if (params.inbox_trigger) args.push("--inbox-trigger", params.inbox_trigger);
      if (params.wake) args.push("--wake", params.wake);
      if (params.cwd) args.push("--cwd", params.cwd);
      if (typeof params.max_runs === "number") {
        args.push("--max-runs", String(Math.max(0, Math.round(params.max_runs))));
      }
      return textResult(await runPiTask(args));
    },
  });

  pi.registerTool({
    name: "pitask_job_manage",
    label: "PiTask Job Manage",
    description: "Run a scheduled job immediately, pause/resume it, or inspect its recent run history.",
    parameters: {
      type: "object",
      properties: {
        action: { type: "string", enum: ["run_now", "pause", "resume", "runs"] },
        job_id: { type: "string" },
        limit: { type: "number", description: "Max runs to return when action=runs (default: 20)" },
      },
      required: ["action", "job_id"],
    },
    async execute(_id: string, params: any) {
      const cliSub = params.action === "run_now" ? "run-now" : params.action;
      const args = ["job", cliSub, params.job_id];
      if (params.action === "runs" && typeof params.limit === "number") {
        args.push("--limit", String(Math.max(1, Math.round(params.limit))));
      }
      return textResult(await runPiTask(args));
    },
  });

  pi.registerTool({
    name: "pitask_secret_exec",
    label: "PiTask Secret Exec",
    description: "Execute a command with an ephemeral secret slot injected (.env, JSON, or YAML); sensitive values are auto-redacted from output.",
    parameters: {
      type: "object",
      properties: {
        slot_id: { type: "string" },
        command: { type: "array", items: { type: "string" } },
        cwd: { type: "string" },
        env_file_var: { type: "string", description: "Inject temp .env file path into this env var" },
        json_file_var: { type: "string", description: "Inject temp .json file path into this env var" },
        yaml_file_var: { type: "string", description: "Inject temp .yaml file path into this env var" },
        file_var: { type: "string", description: "Inject raw slot file path into this env var" },
      },
      required: ["slot_id", "command"],
    },
    async execute(_id: string, params: any) {
      const args = ["secret", "exec", params.slot_id];
      if (params.cwd) args.push("--cwd", params.cwd);
      if (params.env_file_var) args.push("--env-file-var", params.env_file_var);
      if (params.json_file_var) args.push("--json-file-var", params.json_file_var);
      if (params.yaml_file_var) args.push("--yaml-file-var", params.yaml_file_var);
      if (params.file_var) args.push("--file-var", params.file_var);
      args.push("--", ...params.command);
      return textResult(await runPiTask(args));
    },
  });

  pi.registerTool({
    name: "pitask_handoff",
    label: "PiTask Structured Handoff",
    description:
      "Submit a structured handoff payload before a context relay. Call exactly once during Flush so the next segment inherits accurate state without truncation.",
    parameters: {
      type: "object",
      required: ["current_state", "next_action"],
      properties: {
        current_state: {
          type: "string",
          maxLength: 400,
          description: "Concise summary of where the task stands right now",
        },
        next_action: {
          type: "string",
          maxLength: 300,
          description: "The immediate next step for the new segment",
        },
        blockers: {
          type: "array",
          items: { type: "string" },
          maxItems: 5,
          description: "Optional active blockers",
        },
        open_questions: {
          type: "array",
          items: { type: "string" },
          maxItems: 5,
          description: "Optional open questions awaiting decisions",
        },
        key_refs: {
          type: "array",
          items: { type: "string" },
          maxItems: 10,
          description: "Key file paths, checkpoint IDs, list keys, or history refs like `segment:2#<entry_id>` to inspect next",
        },
      },
    },
    async execute(_id: string, params: any) {
      const payload = {
        current_state: String(params?.current_state || "").trim(),
        next_action: String(params?.next_action || "").trim(),
        blockers: Array.isArray(params?.blockers) ? params.blockers.map(String) : [],
        open_questions: Array.isArray(params?.open_questions) ? params.open_questions.map(String) : [],
        key_refs: Array.isArray(params?.key_refs) ? params.key_refs.map(String) : [],
      };
      return textResult(await runPiTask(["task", "handoff", PITASK_TASK_ID, "--payload", JSON.stringify(payload)]));
    },
  });

  pi.registerTool({
    name: "pitask_log",
    label: "PiTask Live Log",
    description:
      "Allocate and manage persistent live log streams (Docker-like stdout ports) for long-running scripts, migrations, or batch jobs. Call action='create' to receive a managed `file_path`; redirect your script's stdout/stderr (`cmd > \"<file_path>\" 2>&1 &`) so the user can live-tail, pause, filter, and copy IDs inside PiTask even across app restarts.",
    parameters: {
      type: "object",
      properties: {
        action: {
          type: "string",
          enum: ["create", "list", "tail", "update", "delete"],
          description: "Operation to perform on managed live log streams",
        },
        title: { type: "string", description: "Human-readable stream title (required for action=create)" },
        log_id: { type: "string", description: "Log stream ID (required for tail/update/delete; optional custom ID for create)" },
        command: { type: "string", description: "Optional command string recorded for display when action=create" },
        pid: { type: "number", description: "Optional background process PID so PiTask can show live running status" },
        status: {
          type: "string",
          enum: ["active", "finished", "failed", "archived"],
          description: "Stream status (for action=update or filter for action=list)",
        },
        note: { type: "string", description: "Optional summary/note for create or update" },
        lines: { type: "number", description: "Number of tail lines to read when action=tail (default: 100)" },
        all_tasks: { type: "boolean", description: "When action=list, list log streams across all tasks" },
      },
      required: ["action"],
    },
    async execute(_id: string, params: any) {
      if (params.action === "create") {
        const args = ["log", "create", "--task", PITASK_TASK_ID, "--title", params.title];
        if (params.log_id) args.push("--id", params.log_id);
        if (params.command) args.push("--command", params.command);
        if (typeof params.pid === "number" && Number.isFinite(params.pid)) {
          args.push("--pid", String(Math.round(params.pid)));
        }
        if (params.note) args.push("--note", params.note);
        return textResult(await runPiTask(args));
      }
      if (params.action === "list") {
        const args = ["log", "list"];
        if (!params.all_tasks) args.push("--task", PITASK_TASK_ID);
        if (params.status) args.push("--status", params.status);
        return textResult(await runPiTask(args));
      }
      if (params.action === "tail") {
        const args = ["log", "tail", params.log_id];
        if (typeof params.lines === "number" && Number.isFinite(params.lines)) {
          args.push("--lines", String(Math.max(1, Math.round(params.lines))));
        }
        return textResult(await runPiTask(args));
      }
      if (params.action === "update") {
        const args = ["log", "update", params.log_id];
        if (params.title) args.push("--title", params.title);
        if (params.status) args.push("--status", params.status);
        if (typeof params.pid === "number" && Number.isFinite(params.pid)) {
          args.push("--pid", String(Math.round(params.pid)));
        }
        if (params.note) args.push("--note", params.note);
        return textResult(await runPiTask(args));
      }
      if (params.action === "delete") {
        return textResult(await runPiTask(["log", "delete", params.log_id]));
      }
      throw new Error(`Unsupported pitask_log action: ${params.action}`);
    },
  });

  pi.registerTool({
    name: "pitask_history_search",
    label: "PiTask History Search",
    description:
      "Search this task's earlier conversation segments (including content compacted or relayed away). Use when you need exact details from earlier work instead of guessing.",
    parameters: {
      type: "object",
      required: ["query"],
      properties: {
        query: {
          type: "string",
          description: "Space-separated search terms matched with case-insensitive AND substring matching",
        },
        roles: {
          type: "array",
          items: { type: "string", enum: ["user", "assistant", "tool_call", "tool_result"] },
          description: "Optional filter by entry role",
        },
        segment: { type: "number", description: "Optional segment index to restrict search" },
        since: { type: "string", description: "Optional ISO-8601 timestamp lower bound" },
        limit: { type: "number", description: "Max hits to return (default 10, max 30)" },
        offset: { type: "number", description: "Pagination offset (default 0)" },
      },
    },
    async execute(_id: string, params: any) {
      const args = ["history", "search", PITASK_TASK_ID, "--query", String(params?.query || "")];
      if (Array.isArray(params?.roles)) {
        for (const role of params.roles) {
          args.push("--role", String(role));
        }
      }
      if (typeof params?.segment === "number" && Number.isFinite(params.segment)) {
        args.push("--segment", String(Math.round(params.segment)));
      }
      if (params?.since) args.push("--since", String(params.since));
      if (typeof params?.limit === "number" && Number.isFinite(params.limit)) {
        args.push("--limit", String(Math.max(1, Math.min(30, Math.round(params.limit)))));
      }
      if (typeof params?.offset === "number" && Number.isFinite(params.offset)) {
        args.push("--offset", String(Math.max(0, Math.round(params.offset))));
      }
      return textResult(await runPiTask(args));
    },
  });

  pi.registerTool({
    name: "pitask_history_read",
    label: "PiTask History Read",
    description:
      "Expand a hit returned by pitask_history_search: read the entry and its surrounding entries in full (bounded).",
    parameters: {
      type: "object",
      required: ["segment", "entry_id"],
      properties: {
        segment: { type: "number", description: "Segment index containing the entry" },
        entry_id: { type: "string", description: "Entry ID from pitask_history_search" },
        before: { type: "number", description: "Number of preceding entries to include (default 2, max 10)" },
        after: { type: "number", description: "Number of following entries to include (default 2, max 10)" },
      },
    },
    async execute(_id: string, params: any) {
      const args = [
        "history",
        "read",
        PITASK_TASK_ID,
        "--segment",
        String(Math.round(params.segment)),
        "--entry",
        String(params.entry_id),
      ];
      if (typeof params?.before === "number" && Number.isFinite(params.before)) {
        args.push("--before", String(Math.max(0, Math.min(10, Math.round(params.before)))));
      }
      if (typeof params?.after === "number" && Number.isFinite(params.after)) {
        args.push("--after", String(Math.max(0, Math.min(10, Math.round(params.after)))));
      }
      return textResult(await runPiTask(args));
    },
  });
}
