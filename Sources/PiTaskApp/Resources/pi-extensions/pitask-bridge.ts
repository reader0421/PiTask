import { execFile } from "node:child_process";
import { chmodSync, existsSync, mkdirSync, readFileSync, unlinkSync, writeFileSync } from "node:fs";
import { join, resolve } from "node:path";
import { promisify } from "node:util";

import {
  DISCOVERY_RULES, PITASK_RULES_TEXT, SESSION_RULES, formatProjects, formatBoundTaskProjects, promptData,
  formatIdentitySection, formatProgressSection, formatInboxSection, formatSecretsSection, formatHandoffSection,
} from "./lib/context.ts";
import { extractInspectSnapshot } from "./lib/prompt-inspect.ts";

const execFileAsync = promisify(execFile);

const PITASK_BIN = process.env.PITASK_BIN || "pitask";
const PITASK_TASK_ID = process.env.PITASK_TASK_ID || "";
const sessionId = process.env.PITASK_SESSION_ID || "";
const temporary = !PITASK_TASK_ID && /^S-[\w.-]+$/.test(sessionId);
const ownerId = temporary ? sessionId : PITASK_TASK_ID;
const PITASK_PROJECT_ID = process.env.PITASK_PROJECT_ID || "";
const PITASK_DATA_DIR = process.env.PITASK_DATA_DIR || "";
const PITASK_APP_SUPPORT_DIR = process.env.PITASK_APP_SUPPORT_DIR || "";

export interface GuardConfig {
  subtask_dispatch_mode: "confirm" | "auto";
  auto_wake_max_turns: number;
  auto_wake_restricted_mode: boolean;
  auto_wake_allowed_bash_prefixes: string[];
  block_secret_directory_access: boolean;
}

function loadGuardConfig(): GuardConfig {
  const defaults: GuardConfig = {
    subtask_dispatch_mode: "confirm",
    auto_wake_max_turns: 30,
    auto_wake_restricted_mode: true,
    auto_wake_allowed_bash_prefixes: [],
    block_secret_directory_access: true,
  };
  if (!PITASK_DATA_DIR) return defaults;
  try {
    const raw = readFileSync(join(PITASK_DATA_DIR, "pitask.json"), "utf8");
    const parsed = JSON.parse(raw);
    const prefixes = Array.isArray(parsed.auto_wake_allowed_bash_prefixes)
      ? parsed.auto_wake_allowed_bash_prefixes
          .filter((v: unknown) => typeof v === "string")
          .map((v: string) => v.trim())
          .filter(Boolean)
      : defaults.auto_wake_allowed_bash_prefixes;
    return {
      subtask_dispatch_mode: parsed.subtask_dispatch_mode === "auto" ? "auto" : "confirm",
      auto_wake_max_turns:
        typeof parsed.auto_wake_max_turns === "number" ? parsed.auto_wake_max_turns : defaults.auto_wake_max_turns,
      auto_wake_restricted_mode:
        typeof parsed.auto_wake_restricted_mode === "boolean"
          ? parsed.auto_wake_restricted_mode
          : defaults.auto_wake_restricted_mode,
      auto_wake_allowed_bash_prefixes: prefixes,
      block_secret_directory_access:
        typeof parsed.block_secret_directory_access === "boolean"
          ? parsed.block_secret_directory_access
          : defaults.block_secret_directory_access,
    };
  } catch {
    return defaults;
  }
}

interface RiskVerdict {
  hardBlock?: boolean; // Always block (never prompt), e.g. secret directory protection
  ruleId: string;
  summary: string;
}

// Heuristic second line for unattended auto-wake runs only (docs/06 supplementary checks).
// It asks for confirmation; it is not a sandbox and cannot catch arbitrary interpreter
// writes (e.g. `python -c`). Bound-repo writes via write/edit are path-checked above.
const DANGEROUS_BASH_PATTERNS: Array<{ id: string; regex: RegExp; label: string }> = [
  {
    id: "git_write",
    regex: /\bgit\s+(push|commit|reset|rebase|checkout|clean|merge|cherry-pick|revert|restore|switch|stash|am|apply|tag)\b|\bgit\s+branch\s+-[a-zA-Z]*[dDmM]/i,
    label: "git write/history mutation",
  },
  { id: "in_place_edit", regex: /\b(?:sed|perl)\b[^|;&]*\s-[a-zA-Z]*i/, label: "in-place file edit (sed/perl -i)" },
  {
    id: "package_publish",
    regex: /\b(?:npm|pnpm|yarn|cargo|gem|poetry)\s+publish\b|\btwine\s+upload\b|\bgh\s+(?:release\s+create|pr\s+merge)\b/i,
    label: "package publish / remote merge",
  },
  { id: "rm_rf", regex: /\brm\s+-[a-z]*r[a-z]*f|\brm\s+-[a-z]*f[a-z]*r/i, label: "recursive force delete (rm -rf)" },
  { id: "remote_exec", regex: /\b(ssh|scp|rsync)\b/i, label: "remote host access (ssh/scp/rsync)" },
  {
    id: "db_cli_write",
    regex: /\b(mysql|psql|redis-cli)\b.*\b(insert|update|delete|drop|alter|truncate|set|del|flush)\b/i,
    label: "database write command",
  },
  {
    id: "http_write",
    regex: /\b(curl|wget)\b.*(-X\s*(POST|PUT|DELETE|PATCH)|--request\s+(POST|PUT|DELETE|PATCH)|--data\b|\s-d\s|\s-F\s)/i,
    label: "HTTP mutating request",
  },
  { id: "secret_cli_write", regex: /\bpitask\s+secret\s+set\b/i, label: "pitask secret set" },
];

const READONLY_CLUSTER_SEGMENT_RE =
  /^\s*(?:docker\s+(?:ps|logs|inspect|stats|images|version|info|top|port)|kubectl\s+(?:get|describe|logs|top|explain|api-resources|version|cluster-info)|helm\s+(?:list|ls|status|get|history|show|search|version))\b/i;

function hasUnsafeShellSubstitutionOrRedirect(cmd: string): boolean {
  return /`|\$\(|<\(|>\(|[\r\n]|>/.test(cmd);
}

function matchesAllowedBashPrefixes(cmd: string, prefixes: string[]): boolean {
  if (!prefixes.length || !cmd.trim() || hasUnsafeShellSubstitutionOrRedirect(cmd)) return false;
  const segments = cmd.split(/&&|\|\||;|\|/).map(s => s.trim()).filter(Boolean);
  if (!segments.length) return false;
  return segments.every(seg =>
    prefixes.some(prefix => seg === prefix || seg.startsWith(prefix + " "))
  );
}

function hasMutatingClusterCommand(cmd: string): boolean {
  if (!/\b(kubectl|docker|helm)\b/i.test(cmd)) return false;
  if (hasUnsafeShellSubstitutionOrRedirect(cmd)) return true;
  const segments = cmd.split(/&&|\|\||;|\|/).map(s => s.trim()).filter(Boolean);
  for (const seg of segments) {
    if (!/\b(kubectl|docker|helm)\b/i.test(seg)) continue;
    if (!READONLY_CLUSTER_SEGMENT_RE.test(seg)) return true;
  }
  return false;
}

const AUTO_WAKE_BOOKKEEPING_TOOLS = new Set([
  "pitask_checkpoint",
  "pitask_milestone",
  "pitask_handoff",
  "pitask_inbox",
  "pitask_inbox_ack",
  "pitask_todo",
  "pitask_list",
]);

export function classifyToolRisk(
  toolName: string,
  input: any,
  opts: {
    autoWakeRun: boolean;
    boundRepoPaths: string[];
    ephemeralDir: string;
    config: GuardConfig;
  }
): RiskVerdict | null {
  const args = (input && typeof input === "object") ? input : {};

  // Rule Group 1 (§6.2): Ephemeral secret directory & direct CLI access protection (applies to ALL runs)
  if (opts.config.block_secret_directory_access) {
    const ephemeralNorm = opts.ephemeralDir ? resolve(opts.ephemeralDir) : "";
    if (["read", "grep", "find", "ls"].includes(toolName)) {
      const targetPath = String(args.path || args.file_path || args.directory || "").trim();
      if (targetPath) {
        const resolved = resolve(targetPath);
        if (
          resolved.includes("ephemeral-configs") ||
          (ephemeralNorm && (resolved === ephemeralNorm || resolved.startsWith(ephemeralNorm + "/")))
        ) {
          return {
            hardBlock: true,
            ruleId: "secret_dir_read",
            summary: `Direct inspection of ephemeral-configs (${targetPath}) is blocked. Use pitask_secret_exec instead.`,
          };
        }
      }
    }
    if (toolName === "bash") {
      const cmd = String(args.command || "");
      if (cmd.includes("ephemeral-configs") || /\bpitask\s+secret\s+set\b/i.test(cmd)) {
        return {
          hardBlock: true,
          ruleId: "secret_bash_access",
          summary: "Direct bash access to ephemeral-configs or `pitask secret set` is blocked.",
        };
      }
      if (/\bpitask\s+secret\s+exec\b/i.test(cmd)) {
        return {
          hardBlock: true,
          ruleId: "secret_exec_via_bash",
          summary: "Call the `pitask_secret_exec` tool directly instead of invoking `pitask secret exec` via bash.",
        };
      }
    }
  }

  // Rule Group 2 (§2.3): Restricted mode during Auto-Wake runs
  if (!opts.autoWakeRun || !opts.config.auto_wake_restricted_mode) {
    return null;
  }

  if (toolName === "write" || toolName === "edit") {
    const targetPath = String(args.path || args.file_path || "").trim();
    if (targetPath) {
      const resolved = resolve(targetPath);
      for (const repoPath of opts.boundRepoPaths) {
        const normRepo = resolve(repoPath);
        if (resolved === normRepo || resolved.startsWith(normRepo + "/")) {
          return {
            ruleId: "auto_wake_repo_write",
            summary: `${toolName} inside bound repository: ${resolved}`,
          };
        }
      }
    }
  }

  if (toolName === "bash") {
    const cmd = String(args.command || "");
    if (/(?:>|>>|\btee\b)/.test(cmd)) {
      for (const repoPath of opts.boundRepoPaths) {
        const normRepo = resolve(repoPath);
        if (normRepo && cmd.includes(normRepo)) {
          const preview = cmd.replace(/\s+/g, " ").trim().slice(0, 140);
          return {
            ruleId: "auto_wake_repo_write",
            summary: `Bash output redirection into bound repository (${normRepo}): ${preview}`,
          };
        }
      }
    }
    if (matchesAllowedBashPrefixes(cmd, opts.config.auto_wake_allowed_bash_prefixes)) {
      return null;
    }
    if (hasMutatingClusterCommand(cmd)) {
      const preview = cmd.replace(/\s+/g, " ").trim().slice(0, 140);
      return {
        ruleId: "auto_wake_cluster_ops",
        summary: `Bash (container/cluster mutation): ${preview}`,
      };
    }
    for (const pat of DANGEROUS_BASH_PATTERNS) {
      if (pat.regex.test(cmd)) {
        const preview = cmd.replace(/\s+/g, " ").trim().slice(0, 140);
        return {
          ruleId: `auto_wake_${pat.id}`,
          summary: `Bash (${pat.label}): ${preview}`,
        };
      }
    }
  }

  if (toolName === "pitask_subtask_spawn" && args.auto_start !== false) {
    return {
      ruleId: "auto_wake_subtask_autostart",
      summary: `Spawning auto-started subtask "${String(args.title || "")}" during auto-wake run`,
    };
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
          throw new Error(`${parsed.error.code || "pitask"}: ${parsed.error.message}`);
        }
      } catch (inner) {
        if (inner instanceof Error && inner.message !== err?.message && !inner.message.includes("JSON")) {
          throw inner;
        }
      }
    }
    // Node's execFile error includes the complete argv. Never forward raw
    // secret command arguments or transport diagnostics to the conversation.
    if (args[0] === "secret") throw new Error("PiTask secret command failed");
    throw err;
  }
}

function textResult(data: unknown) {
  return { content: [{ type: "text", text: JSON.stringify(data, null, 2) }] };
}

function registerDiscoveryTools(pi: any, trackPaths: (paths: string[]) => void) {
  pi.registerTool({
    name: "pitask_project",
    label: "PiTask Project Discovery",
    description:
      "Discover and resolve registered projects across 4 actions: 'list' (lightweight active catalog without paths), 'search' (find candidates by query; does not add references), 'context' (resolve exact ID/slug/name/alias, save reference, and return repositories & conventions; set external=true only for ops context), or 'path' (resolve registered project[/repository] path; never pass a raw filesystem path).",
    parameters: {
      type: "object",
      properties: {
        action: {
          type: "string",
          enum: ["list", "search", "context", "path"],
          description: "Discovery operation to execute",
        },
        query: {
          type: "string",
          description: "Search keywords (required when action='search')",
        },
        ref: {
          type: "string",
          description: "Exact project ID/slug/name/alias or project/repo (required when action='context' or 'path')",
        },
        external: {
          type: "boolean",
          description: "Include external_refs mappings when action='context' (default: false)",
        },
      },
      required: ["action"],
    },
    async execute(_id: string, params: any, signal?: AbortSignal) {
      const action = String(params?.action || "").trim();
      const commandMap: Record<string, { cmd: string; key: "" | "query" | "ref" }> = {
        list: { cmd: "index", key: "" },
        search: { cmd: "search", key: "query" },
        context: { cmd: "context", key: "ref" },
        path: { cmd: "path", key: "ref" },
      };
      const spec = commandMap[action];
      if (!spec) throw new Error(`Unsupported pitask_project action: ${action}`);

      const args = ["project", spec.cmd];
      if (spec.key) {
        const value = String(params?.[spec.key] ?? "").trim();
        if (!value || value.startsWith("-")) throw new Error(`Invalid ${spec.key}`);
        args.push(value);
      }

      const data = await runPiTask(args);
      if (spec.cmd === "index" || spec.cmd === "search") return textResult(data);

      const projectId = spec.cmd === "context" ? data.id : data.project_id;
      if (typeof projectId !== "string" || !projectId || projectId.startsWith("-")) {
        throw new Error("Missing resolved project ID");
      }
      if (spec.cmd === "context") {
        trackPaths((data.repositories || []).map((repo: any) => repo.path).filter(Boolean));
        if (!params?.external) delete data.external_refs;
        else if (!Object.keys(data.external_refs || {}).length) {
          data.external_status = "No explicit mapping; external context unavailable. Continue locally.";
        } else {
          data.external_status = "Mappings only. Use matching installed read-only skills; report missing clients and continue locally.";
        }
      } else if (data.path) {
        trackPaths([data.path]);
      }

      signal?.throwIfAborted();
      if (temporary || projectId !== PITASK_PROJECT_ID) {
        try {
          await runPiTask(["session", "reference", ownerId, "--project", projectId]);
        } catch {
          data.reference_warning = "Project resolved but reference not saved. Retry before promotion.";
        }
      }
      return textResult(data);
    },
  });

  if (temporary) {
    pi.registerTool({
      name: "pitask_session_promote",
      label: "PiTask Request Promotion",
      description: "Only on explicit user request, ask the app to open the promotion confirmation dialog. Does not create a task.",
      parameters: { type: "object", properties: {} },
      async execute() {
        await runPiTask(["session", "promote", ownerId]);
        return textResult({ session_id: ownerId, status: "confirmation_requested" });
      },
    });
  }
}

export default function piTaskBridge(pi: any) {
  if (!ownerId) return;

  let autoWakeRun = false;
  let autoWakeTurnCount = 0;
  let autoWakeLimitNotified = false;
  let autoWakeBookkeepingGraceCount = 0;
  // Keep discovered paths for risk checks across runs, never for prompt reuse.
  const guardedPaths = new Set<string>();
  const trackPaths = (paths: string[]) => paths.forEach(path => guardedPaths.add(path));
  const ephemeralDir = PITASK_APP_SUPPORT_DIR ? join(PITASK_APP_SUPPORT_DIR, "ephemeral-configs") : "";

  // 1) Strip empty text blocks from image-only user turns (rejected by some providers).
  // 2) Inject a transient remaining-turn clock notice on the last message copy when
  //    approaching the auto-wake turn limit (preserves cached system/history prefix).
  pi.on("context_with_system", (event: any) => {
    let changed = false;
    const messages = event.messages.map((message: any) => {
      const blocks = message.content;
      if (message.role !== "user" || !Array.isArray(blocks) || !blocks.some(b => b?.type === "image")) return message;
      const content = blocks.filter(b => b?.type !== "text" || (typeof b.text === "string" && b.text.trim() !== ""));
      if (content.length === blocks.length) return message;
      changed = true;
      return { ...message, content };
    });

    if (autoWakeRun && messages.length > 0) {
      const maxTurns = loadGuardConfig().auto_wake_max_turns;
      const remaining = maxTurns - autoWakeTurnCount;
      if (maxTurns > 0 && autoWakeTurnCount > 0 && remaining >= 0 && remaining <= 2) {
        const lastIdx = messages.length - 1;
        const last = messages[lastIdx];
        const notice = remaining === 0
          ? `[Auto-Wake Clock: 0 exploration turns remaining (${autoWakeTurnCount}/${maxTurns}). External tools are now closed; persist findings via pitask_checkpoint / pitask_inbox(action='ack') if needed and summarize.]`
          : `[Auto-Wake Clock: ${remaining} turn(s) remaining (${autoWakeTurnCount}/${maxTurns}). Wrap up exploration and reserve the final turn for pitask_checkpoint / pitask_inbox(action='ack').]`;
        if (typeof last?.content === "string") {
          messages[lastIdx] = { ...last, content: `${last.content}\n\n${notice}` };
          changed = true;
        } else if (Array.isArray(last?.content)) {
          messages[lastIdx] = { ...last, content: [...last.content, { type: "text", text: notice }] };
          changed = true;
        }
      }
    }

    if (changed) return { messages };
  });

  const wakePrompt = (text: unknown) => typeof text === "string" &&
    (text.startsWith("[PiTask Inbox Auto-Wake") || text.startsWith("[PiTask Auto-Wake"));
  const inboxEnvelopePrompt = (text: unknown) => typeof text === "string" &&
    (wakePrompt(text) || text.startsWith("[PiTask Task Dispatch]"));
  // A queued follow-up may join an existing run without before_agent_start.
  if (!temporary) pi.on("message_start", (event: any) => {
    if (event?.message?.role !== "user") return;
    const content = event.message.content;
    if (wakePrompt(content) || (Array.isArray(content) && content.some(block => wakePrompt(block?.text)))) {
      autoWakeRun = true;
    }
  });

  pi.on("before_agent_start", async (event: any) => {
    autoWakeRun = !temporary && wakePrompt(event?.prompt);
    autoWakeTurnCount = 0;
    autoWakeLimitNotified = false;
    autoWakeBookkeepingGraceCount = 0;

    // Fetch primary session/task brief and references first; avoid spawning
    // `project index` and dumping 50 unrelated projects when a formal task
    // already has a bound primary project and zero cross-project references.
    const [info, refs] = await Promise.all([
      runPiTask(temporary ? ["session", "show", ownerId] : ["task", "brief", ownerId]).catch(() => null),
      temporary ? Promise.resolve(null) : runPiTask(["session", "references", ownerId]).catch(() => null),
    ]);

    const primaryProjectId = !temporary ? String(info?.project?.id || PITASK_PROJECT_ID || "") : "";
    const hasResolvedPrimaryProject = !temporary && Boolean(info?.project?.id);
    const extraRefs = Array.isArray(refs)
      ? refs.filter((id: string) => id && id !== primaryProjectId)
      : null;

    const needsProjectIndex =
      temporary ||
      !hasResolvedPrimaryProject ||
      (Array.isArray(extraRefs) && extraRefs.length > 0);

    const index = needsProjectIndex
      ? await runPiTask(["project", "index"]).catch(() => null)
      : null;

    const projectsSection = (!temporary && hasResolvedPrimaryProject)
      ? formatBoundTaskProjects(index, extraRefs)
      : formatProjects(index, temporary ? info?.project_ids : refs);

    const sections: Record<string, string | null> = {
      pitask_rules: (temporary ? SESSION_RULES : PITASK_RULES_TEXT) + "\n" + DISCOVERY_RULES,
      pitask_identity: temporary
        ? `# PiTask Temporary Session ${ownerId} · ${promptData(info?.title || "")}\nSession Dir (cwd): ${process.cwd()}`
        : `# PiTask Task ${ownerId} (brief unavailable)`,
      pitask_projects: projectsSection,
    };

    if (!temporary && info?.task) {
      trackPaths((info.project?.repositories || []).map((r: any) => r.path).filter(Boolean));
      sections.pitask_identity = formatIdentitySection(info);
      sections.pitask_handoff = formatHandoffSection(info);
      sections.pitask_progress = formatProgressSection(info);
      const promptStr = String(event?.prompt || "");
      sections.pitask_inbox = formatInboxSection(info, inboxEnvelopePrompt(promptStr) ? promptStr : undefined);
      sections.pitask_secrets = formatSecretsSection(info);
    }

    if (autoWakeRun) {
      const cfg = loadGuardConfig();
      const budgetNote = cfg.auto_wake_max_turns > 0
        ? `max ${cfg.auto_wake_max_turns} turns`
        : "unlimited turns";
      const modeNote = cfg.auto_wake_restricted_mode
        ? "restricted mode (bound-repo writes and mutating shell commands require confirmation; read-only inspection and state bookkeeping are open)"
        : "standard mode";
      sections.pitask_wake_budget = `## Auto-Wake Resource Signal\n- Budget: ${budgetNote} | Mode: ${modeNote}\n- Reserve your final turn to record conclusions via pitask_checkpoint and acknowledge handled messages via pitask_inbox(action='ack').`;
    }

    // Named sections preserve Pi's cached prefix; older runtimes need text.
    if (event.systemPromptOptions?.sections) {
      Object.assign(event.systemPromptOptions.sections, sections);
      return {};
    }
    return { systemPrompt: [event.systemPrompt, ...Object.values(sections)].filter(Boolean).join("\n\n") };
  });

  pi.on("turn_end", async () => {
    if (autoWakeRun) {
      autoWakeTurnCount += 1;
    }
  });

  // On-demand debug prompt & provider payload inspector (off by default, ephemeral temp file only)
  pi.on("before_provider_request", (event: any, ctx: any) => {
    if (temporary || !PITASK_APP_SUPPORT_DIR) return;
    const tmpDir = join(PITASK_APP_SUPPORT_DIR, "tmp");
    const armPath = join(tmpDir, `prompt-inspect-${PITASK_TASK_ID}.arm`);
    if (!existsSync(armPath)) return;

    try {
      const mode = readFileSync(armPath, "utf8").trim().toLowerCase();
      const sysPrompt = typeof ctx?.getSystemPrompt === "function" ? String(ctx.getSystemPrompt() || "") : "";
      const modelId = String(ctx?.model?.id || "");
      const snapshot = extractInspectSnapshot(event?.payload, sysPrompt, modelId, PITASK_TASK_ID);

      mkdirSync(tmpDir, { recursive: true });
      const outPath = join(tmpDir, `prompt-inspect-${PITASK_TASK_ID}.json`);
      writeFileSync(outPath, JSON.stringify(snapshot), { encoding: "utf8", mode: 0o600 });
      try {
        chmodSync(outPath, 0o600);
      } catch {
        // ignore chmod errors
      }
      if (mode !== "continuous") {
        try {
          unlinkSync(armPath);
        } catch {
          // ignore
        }
      }
    } catch {
      // Never interfere with the actual provider request
    }
  });

  pi.on("tool_call", async (event: any, ctx: any) => {
    const config = loadGuardConfig();
    const toolName = String(event?.toolName || "");

    // §2.4 Auto-wake max turn guard (with graceful bookkeeping grace window)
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
            `自动唤醒轮已达最大步数上限 (${config.auto_wake_max_turns} 轮)，已关闭外部工具调用，等待人工检视。`,
          ]);
        } catch {
          // best-effort inbox alert
        }
      }
      if (AUTO_WAKE_BOOKKEEPING_TOOLS.has(toolName) && autoWakeBookkeepingGraceCount < 3) {
        autoWakeBookkeepingGraceCount += 1;
        return;
      }
      return {
        block: true,
        reason: `Auto-wake turn limit reached (${config.auto_wake_max_turns} turns). Persist final findings via pitask_checkpoint / pitask_inbox(action='ack') if not yet saved, summarize, and stop.`,
      };
    }

    const verdict = classifyToolRisk(toolName, event?.input, {
      autoWakeRun,
      boundRepoPaths: [...guardedPaths],
      ephemeralDir,
      config,
    });
    if (!verdict) return;

    if (verdict.hardBlock) {
      return { block: true, reason: verdict.summary };
    }

    // Require an explicit decision, never infer consent from device activity.
    if (ctx?.hasUI && ctx?.ui?.confirm) {
      const approved = await ctx.ui.confirm(
        "自动唤醒轮请求执行高风险操作",
        `${verdict.summary}\n\n允许继续执行吗？`
      );
      if (approved === true) return;
    }

    // No confirmation UI or rejected: block and queue a warning for review.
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
        `自动唤醒风控拦截 (${verdict.ruleId})：${verdict.summary}`,
      ]);
    } catch {
      // best-effort inbox alert
    }
    return {
      block: true,
      reason: `Auto-wake restricted mode blocked (${verdict.ruleId}): ${verdict.summary}. Queued for human review in Task Inbox.`,
    };
  });

  registerDiscoveryTools(pi, trackPaths);
  registerSecretRequest(pi);
  registerSecretExec(pi);
  if (temporary) return;
  registerJobTool(pi);
  registerStreamTools(pi);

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
    description:
      "Add single or batch deliverable milestones (via `milestones` array allowing intra-batch `depends_on`), update an existing milestone's title/status/note/`depends_on`, or delete a redundant milestone (`action='delete'`). Supports `skipped` status (satisfies downstream dependencies without marking work done) and optional inline `checkpoint_summary` + `ack_inbox_ids`.",
    parameters: {
      type: "object",
      properties: {
        action: { type: "string", enum: ["add", "update", "delete"] },
        id: { type: "string" },
        title: { type: "string" },
        status: { type: "string", enum: ["pending", "active", "blocked", "done", "skipped"] },
        note: { type: "string" },
        depends_on: { type: "array", items: { type: "string" } },
        milestones: {
          type: "array",
          description: "Batch-create multiple milestones (with optional intra-batch depends_on) when action='add'.",
          items: {
            type: "object",
            properties: {
              id: { type: "string" },
              title: { type: "string" },
              status: { type: "string", enum: ["pending", "active", "blocked", "done", "skipped"] },
              note: { type: "string" },
              depends_on: { type: "array", items: { type: "string" } },
            },
            required: ["title"],
          },
        },
        checkpoint_summary: {
          type: "string",
          description: "Optional checkpoint summary to record atomically alongside this milestone change",
        },
        checkpoint_pct: {
          type: "number",
          description: "Optional progress percentage (0..100) when checkpoint_summary is provided",
        },
        ack_inbox_ids: {
          type: "array",
          items: { type: "number" },
          description: "Optional unread inbox message IDs to acknowledge in the same call",
        },
      },
      required: ["action"],
    },
    async execute(_id: string, params: any) {
      let milestone: any;
      if (params.action === "add") {
        if (Array.isArray(params.milestones) && params.milestones.length > 0) {
          milestone = await runPiTask([
            "milestone", "add", PITASK_TASK_ID, "--batch-json", JSON.stringify(params.milestones),
          ]);
        } else {
          const args = ["milestone", "add", PITASK_TASK_ID, "--title", params.title];
          if (params.id) args.push("--id", params.id);
          if (params.status) args.push("--status", params.status);
          if (params.note) args.push("--note", params.note);
          for (const dep of params.depends_on || []) args.push("--depends-on", dep);
          milestone = await runPiTask(args);
        }
      } else if (params.action === "delete") {
        milestone = await runPiTask(["milestone", "delete", params.id, "--task", PITASK_TASK_ID]);
      } else {
        const args = ["milestone", "update", params.id, "--task", PITASK_TASK_ID];
        if (params.title) args.push("--title", params.title);
        if (params.status) args.push("--status", params.status);
        if (params.note) args.push("--note", params.note);
        if (Array.isArray(params.depends_on)) {
          args.push("--depends-on", params.depends_on.length > 0 ? params.depends_on.join(",") : "none");
        }
        milestone = await runPiTask(args);
      }

      const cpSummary = typeof params.checkpoint_summary === "string" ? params.checkpoint_summary.trim() : "";
      const ackIds: number[] = Array.isArray(params.ack_inbox_ids)
        ? params.ack_inbox_ids.filter((v: any) => typeof v === "number" && Number.isFinite(v))
        : [];
      if (!cpSummary && ackIds.length === 0) {
        return textResult(milestone);
      }

      const compound: Record<string, any> = { ...milestone };
      if (cpSummary) {
        const cpArgs = ["checkpoint", "add", PITASK_TASK_ID, "--summary", cpSummary];
        if (typeof params.checkpoint_pct === "number" && Number.isFinite(params.checkpoint_pct)) {
          cpArgs.push("--pct", String(Math.round(params.checkpoint_pct)));
        }
        compound.checkpoint = await runPiTask(cpArgs);
      }
      if (ackIds.length > 0) {
        compound.inbox_ack = await runPiTask(["inbox", "ack", "--ids", ackIds.join(",")]);
      }
      return textResult(compound);
    },
  });

  pi.registerTool({
    name: "pitask_checkpoint",
    label: "PiTask Checkpoint",
    description: "Record a structured execution/diagnostic checkpoint heartbeat on the current task. Optionally sync milestone status/note inline via milestone_id.",
    parameters: {
      type: "object",
      properties: {
        summary: { type: "string" },
        level: { type: "string", enum: ["ok", "warn", "error"] },
        pct: { type: "number" },
        milestone_id: { type: "string", description: "Optional milestone ID to update alongside this checkpoint" },
        milestone_status: { type: "string", enum: ["pending", "active", "blocked", "done"] },
        milestone_note: { type: "string" },
      },
      required: ["summary"],
    },
    async execute(_id: string, params: any) {
      const args = ["checkpoint", "add", PITASK_TASK_ID, "--summary", params.summary];
      if (params.level) args.push("--level", params.level);
      if (typeof params.pct === "number") args.push("--pct", String(Math.round(params.pct)));
      if (typeof params.milestone_id === "string" && params.milestone_id.trim()) {
        args.push("--milestone", params.milestone_id.trim());
        if (params.milestone_status) args.push("--milestone-status", params.milestone_status);
        if (typeof params.milestone_note === "string") args.push("--milestone-note", params.milestone_note);
      }
      return textResult(await runPiTask(args));
    },
  });

  pi.registerTool({
    name: "pitask_inbox",
    label: "PiTask Inbox",
    description:
      "Manage task Inbox notifications across 3 actions: 'list' (inspect unread/acked/all items; defaults to unread), 'send' (deliver a structured dispatch/receipt/milestone/alert to another task; internal peer messages auto-wake `on_attention` tasks unless `no_wake: true` is set), or 'ack' (batch-acknowledge handled items via `ids: [...]`, `id`, or `all: true`).",
    parameters: {
      type: "object",
      properties: {
        action: {
          type: "string",
          enum: ["list", "send", "ack"],
          description: "Inbox operation to perform",
        },
        state: {
          type: "string",
          enum: ["unread", "acked", "all"],
          description: "Filter for action='list' (default: unread)",
        },
        to_task_id: { type: "string", description: "Recipient task ID (required for action='send')" },
        summary: { type: "string", description: "Message summary (required for action='send')" },
        reply_to: { type: "integer", minimum: 1, description: "Reply to an inbox ID (ok reports with reply_to stay silent; milestone/warn/error still wake)" },
        checkpoint_id: { type: "integer", minimum: 1, description: "Attach one checkpoint summary from this task" },
        no_wake: { type: "boolean", description: "Pass true only for passive FYI notes that should not auto-wake the recipient" },
        kind: { type: "string", enum: ["milestone", "checkpoint", "report", "alert"] },
        level: { type: "string", enum: ["ok", "warn", "error"] },
        ref: { type: "string", description: "Optional idempotent deduplication key for action='send'" },
        cooldown_seconds: { type: "integer", minimum: 0, description: "Optional repeat cooldown for this ref after acknowledgement (0 disables; alerts default to the global setting)" },
        id: { type: "number", description: "Single inbox message ID for action='ack'" },
        ids: {
          type: "array",
          items: { type: "number" },
          description: "Batch inbox message IDs for action='ack'",
        },
        all: {
          type: "boolean",
          description: "Acknowledge all unread inbox messages for the current task (action='ack')",
        },
      },
      required: ["action"],
    },
    async execute(_id: string, params: any) {
      const action = String(params?.action || "").trim();
      if (action === "list") {
        const args = ["inbox", "list", "--task", PITASK_TASK_ID];
        const state = params?.state || "unread";
        if (state === "unread" || state === "acked") {
          args.push("--state", state);
        }
        return textResult(await runPiTask(args));
      }
      if (action === "send") {
        if (!params?.to_task_id || !params?.summary) {
          throw new Error("pitask_inbox(action='send') requires `to_task_id` and `summary`.");
        }
        const args = ["inbox", "send", "--to", params.to_task_id, "--from", PITASK_TASK_ID, "--summary", params.summary];
        if (params.reply_to != null) args.push("--reply-to", String(params.reply_to));
        if (params.checkpoint_id != null) args.push("--checkpoint", String(params.checkpoint_id));
        if (autoWakeRun || params.no_wake === true) args.push("--no-wake");
        if (params.kind) args.push("--kind", params.kind);
        if (params.level) args.push("--level", params.level);
        if (params.ref) args.push("--ref", params.ref);
        if (typeof params.cooldown_seconds === "number") args.push("--cooldown", String(Math.max(0, Math.round(params.cooldown_seconds))));
        return textResult(await runPiTask(args));
      }
      if (action === "ack") {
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
        throw new Error("pitask_inbox(action='ack') requires `id`, `ids`, or `all: true`.");
      }
      throw new Error(`Unsupported pitask_inbox action: ${action}`);
    },
  });

  pi.registerTool({
    name: "pitask_task_search",
    label: "PiTask Task Search",
    description: "Find formal tasks by ID, title, project, or kind ('standard' or 'steward') for context or inbox routing. Confirm ambiguous names. A mention is not permission to send.",
    parameters: {
      type: "object",
      properties: {
        query: { type: "string", description: "Optional keyword for task ID or title" },
        project: { type: "string", description: "Optional project slug or ID" },
        kind: { type: "string", enum: ["standard", "steward"], description: "Optional task kind filter" },
      },
    },
    async execute(_id: string, params: any) {
      const query = String(params?.query || "").trim().toLowerCase();
      const project = String(params?.project || "").trim();
      const kind = String(params?.kind || "").trim();
      if (!query && !project && !kind) throw new Error("Provide at least one of query, project, or kind");
      const args = ["task", "list"];
      if (project) args.push("--project", project);
      if (kind) args.push("--kind", kind);
      const tasks = await runPiTask(args);
      return textResult(
        tasks
          .filter((t: any) => t.status !== "archived" && (!query || `${t.id} ${t.title}`.toLowerCase().includes(query)))
          .slice(0, 30)
          .map(({ id, title, kind, status, project_id, secondary_project_ids }: any) => ({
            id,
            title,
            kind,
            status,
            project_id,
            ...(Array.isArray(secondary_project_ids) && secondary_project_ids.length > 0 ? { secondary_project_ids } : {}),
          }))
      );
    },
  });

  const launchFields = {
    provider: { type: "string", description: "Exact provider, required with model" },
    model: { type: "string", description: "Exact model ID, not a display name" },
    thinking_level: { type: "string", enum: ["off", "minimal", "low", "medium", "high", "xhigh"] },
  };
  function launchArgs(params: any, parent?: any): string[] {
    if (params.inherit_model && (params.provider || params.model)) throw new Error("Choose inheritance or an explicit model, not both");
    const provider = params.inherit_model ? parent?.provider : params.provider;
    const model = params.inherit_model ? parent?.id : params.model;
    if ((params.inherit_model || provider || model) && (!provider || !model)) throw new Error("Both provider and model are required");
    return [...(provider ? ["--provider", provider, "--model", model] : []), ...(params.thinking_level ? ["--thinking", params.thinking_level] : [])];
  }
  pi.registerTool({
    name: "pitask_task_create",
    label: "PiTask Create Task",
    description: "Create an independent todo only when explicitly requested. Does not start execution.",
    parameters: { type: "object", properties: { title: { type: "string" }, project: { type: "string" }, goal: { type: "string" }, ...launchFields }, required: ["title"] },
    async execute(_id: string, params: any) {
      const args = ["task", "create", params.title, "--status", "todo", ...launchArgs(params)];
      if (params.project) args.push("--project", params.project);
      if (params.goal) args.push("--goal", params.goal);
      return textResult(await runPiTask(args));
    },
  });

  pi.registerTool({
    name: "pitask_task_update",
    label: "PiTask Update Task",
    description: "Update the title, parent hierarchy, status, or wake policy of the current task (or a specified task_id). Marking done/archived pauses the task's active scheduled jobs unless transfer_jobs_to hands them to a live task.",
    parameters: {
      type: "object",
      properties: {
        task_id: { type: "string", description: "Target task ID (defaults to current task)" },
        title: { type: "string", description: "New task title" },
        parent_id: { type: "string", description: "New parent task ID, or 'none' to promote to root task" },
        status: { type: "string", enum: ["todo", "active", "done", "archived"] },
        wake_policy: { type: "string", enum: ["manual", "on_attention", "always"] },
        transfer_jobs_to: { type: "string", description: "With status done/archived: move active/paused jobs to this live task instead of pausing them" },
      },
    },
    async execute(_id: string, params: any) {
      const targetId = String(params.task_id || PITASK_TASK_ID).trim();
      const args = ["task", "update", targetId];
      if (typeof params.title === "string" && params.title.trim()) args.push("--title", params.title.trim());
      if (typeof params.parent_id === "string") args.push("--parent", params.parent_id.trim() || "none");
      if (typeof params.status === "string" && params.status.trim()) args.push("--status", params.status.trim());
      if (typeof params.wake_policy === "string" && params.wake_policy.trim()) args.push("--wake", params.wake_policy.trim());
      if (args.length === 3) throw new Error("Provide at least one field to update: title, parent_id, status, or wake_policy.");
      if (typeof params.transfer_jobs_to === "string" && params.transfer_jobs_to.trim()) args.push("--transfer-jobs-to", params.transfer_jobs_to.trim());
      return textResult(await runPiTask(args));
    },
  });

  pi.registerTool({
    name: "pitask_subtask_spawn",
    label: "PiTask Subtask Spawn",
    description: "Create and dispatch a persistent child task under the current task. Defaults to auto_start=true (starts immediately in background under 'auto' dispatch mode, or prompts the user with a confirmation card under 'confirm' mode). Pass auto_start=false only to create a parked todo subtask without running it.",
    parameters: {
      type: "object",
      properties: {
        title: { type: "string" },
        goal: { type: "string" },
        milestone_id: { type: "string", description: "Optional parent milestone ID (e.g. M-3) to link this subtask to in the parent's Milestones DAG." },
        milestones: { type: "array", items: { type: "string" } },
        ...launchFields,
        inherit_model: { type: "boolean", description: "Use the parent's live model instead of Pi default" },
        auto_start: { type: "boolean", description: "Default true. Set false only to park the subtask as todo without launching its agent stream." },
        prompt: { type: "string", description: "Initial kickoff instructions sent to the subtask agent when started (alias: initial_prompt)." },
        initial_prompt: { type: "string", description: "Alias of prompt: initial kickoff instructions for the subtask." },
      },
      required: ["title"],
    },
    async execute(_id: string, params: any, _signal: any, _onUpdate: any, ctx: any) {
      const launch = launchArgs(params, ctx?.model);
      const requested = params.auto_start !== false;
      const kickoffPrompt = params.prompt || params.initial_prompt || params.goal || "";
      let shouldStart = requested && loadGuardConfig().subtask_dispatch_mode === "auto";
      if (requested && !shouldStart && ctx?.hasUI !== false && typeof ctx?.ui?.confirm === "function") {
        const confirmed = await ctx.ui.confirm(
          `Start Subtask: ${params.title} (${launch.join(" ") || "Pi default"})`,
          kickoffPrompt || "Allow PiTask to start this subtask in the background?"
        );
        shouldStart = confirmed === true;
      }
      const args = ["task", "create", params.title, "--parent", PITASK_TASK_ID, "--status", shouldStart ? "active" : "todo", ...launch];
      if (params.milestone_id) args.push("--milestone", params.milestone_id);
      if (params.goal) args.push("--goal", params.goal);
      const task = await runPiTask(args);
      for (const m of params.milestones || []) {
        await runPiTask(["milestone", "add", task.id, "--title", m]);
      }
      return textResult({
        task,
        auto_start_approved: shouldStart,
        initial_prompt: kickoffPrompt,
      });
    },
  });

  pi.registerTool({
    name: "pitask_todo",
    label: "PiTask Todo",
    description:
      "List, add, update, complete, or dismiss todos. Supports batch arrays via `todos: [...]` for action='add' and action='update' (single atomic transaction). For action='add', use scope='project' (with project_id slug or ID) for project-level tech debt/follow-ups unrelated to the current closing task so task_id stays unset and source_task_id records origin; use scope='standalone' for global todos or scope='task' (default) for active task follow-ups. For action='update', pass task_id='none' to detach a todo into the project backlog while preserving source_task_id.",
    parameters: {
      type: "object",
      properties: {
        action: { type: "string", enum: ["list", "add", "update", "done", "dismiss"] },
        title: { type: "string", description: "Todo title (required for single add, optional for update)" },
        todo_id: { type: "string", description: "Todo ID (required for single update, done, or dismiss)" },
        todos: {
          type: "array",
          description: "Optional batch array for action='add' (objects with title, scope?, task_id?, project_id?, due?, note?) or action='update' (objects with todo_id, status?, title?, task_id?, project_id?, due?, note?).",
          items: { type: "object" },
        },
        scope: { type: "string", enum: ["task", "project", "standalone"], description: "Ownership scope for action=add (default 'task')" },
        task_id: { type: "string", description: "Target task ID, or 'none' to detach into project backlog" },
        project_id: { type: "string", description: "Project slug or ID, or 'none' to clear project on update" },
        status: { type: "string", enum: ["open", "done", "dismissed"], description: "Status filter for list or new status for update" },
        due: { type: "string", description: "Optional due date/time string for add/update" },
        note: { type: "string", description: "Optional note for add/update/done/dismiss" },
        all_tasks: { type: "boolean", description: "When action=list, list todos across all tasks instead of only the current task" },
        unassigned_only: { type: "boolean", description: "When action=list, return only project-backlog / standalone todos not bound to any task" },
      },
      required: ["action"],
    },
    async execute(_id: string, params: any) {
      if (params.action === "list") {
        const args = ["todo", "list"];
        if (params.unassigned_only) {
          args.push("--unassigned");
        } else if (params.task_id) {
          if (params.task_id !== "*" && String(params.task_id).toLowerCase() !== "all") {
            args.push("--task", params.task_id);
          }
        } else if (!params.all_tasks && !params.project_id) {
          args.push("--task", PITASK_TASK_ID);
        }
        if (params.project_id) args.push("--project", params.project_id);
        if (params.status) args.push("--status", params.status);
        return textResult(await runPiTask(args));
      }
      if (params.action === "add") {
        if (Array.isArray(params.todos)) {
          const batchArgs = ["todo", "add", "--batch-json", JSON.stringify(params.todos)];
          if (PITASK_TASK_ID) batchArgs.push("--task", PITASK_TASK_ID, "--source-task", PITASK_TASK_ID);
          if (PITASK_PROJECT_ID) batchArgs.push("--project", PITASK_PROJECT_ID);
          return textResult(await runPiTask(batchArgs));
        }
        const args = ["todo", "add", "--title", params.title];
        const scope = typeof params.scope === "string" ? params.scope.toLowerCase() : "task";
        const requestedTask = typeof params.task_id === "string" ? params.task_id.trim() : "";
        const isDetach = requestedTask.toLowerCase() === "none" || requestedTask.toLowerCase() === "null";
        if (scope === "project" || (scope === "task" && isDetach)) {
          args.push("--task", "none");
          const proj = params.project_id || PITASK_PROJECT_ID;
          if (proj) args.push("--project", proj);
          if (PITASK_TASK_ID) args.push("--source-task", PITASK_TASK_ID);
        } else if (scope === "standalone") {
          args.push("--task", "none");
          if (params.project_id) args.push("--project", params.project_id);
          if (PITASK_TASK_ID) args.push("--source-task", PITASK_TASK_ID);
        } else {
          const targetTask = requestedTask || PITASK_TASK_ID;
          if (targetTask) args.push("--task", targetTask);
          const proj = params.project_id || (targetTask === PITASK_TASK_ID ? PITASK_PROJECT_ID : "");
          if (proj) args.push("--project", proj);
          if (targetTask && PITASK_TASK_ID && targetTask !== PITASK_TASK_ID) {
            args.push("--source-task", PITASK_TASK_ID);
          }
        }
        if (params.due) args.push("--due", params.due);
        if (params.note) args.push("--note", params.note);
        return textResult(await runPiTask(args));
      }
      if (params.action === "update") {
        if (Array.isArray(params.todos)) {
          return textResult(await runPiTask(["todo", "update", "--batch-json", JSON.stringify(params.todos)]));
        }
        const args = ["todo", "update", params.todo_id];
        if (params.title !== undefined) args.push("--title", params.title);
        if (params.status !== undefined) args.push("--status", params.status);
        if (params.task_id !== undefined) args.push("--task", params.task_id);
        if (params.project_id !== undefined) args.push("--project", params.project_id);
        if (params.due !== undefined) args.push("--due", params.due);
        if (params.note !== undefined) args.push("--note", params.note);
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
      'Manage typed wide-table lists (create, show, items, upsert, stats, archive). For action="create", pass fields as a map of columnName -> { type: "text"|"number"|"select"|"date"|"link"|"bool", required?: boolean, options?: string[], description?: string }.',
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
        data: { type: "object", description: "Row values map for single action=upsert (keys match defined fields)" },
        items: {
          type: "array",
          description: "Optional batch array for action=upsert: [{ data: {...}, record_id?: number }]",
          items: {
            type: "object",
            properties: {
              record_id: { type: "number" },
              data: { type: "object" },
            },
            required: ["data"],
          },
        },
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
        if (Array.isArray(params.items)) {
          return textResult(await runPiTask(["list", "upsert", params.key, "--task", PITASK_TASK_ID, "--batch-json", JSON.stringify(params.items)]));
        }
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
}

function registerSecretRequest(pi: any) {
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
        scope: { type: "string", enum: temporary ? ["task"] : ["task", "project", "global"] },
        keys: { type: "array", items: { type: "string" } },
        ttl: { type: "string" },
        wait_for_fill: { type: "boolean" },
      },
      required: ["id", "title"],
    },
    async execute(_id: string, params: any, signal: AbortSignal) {
      const args = ["secret", "request", params.id, "--title", params.title, "--scope", temporary ? "task" : params.scope || "task", "--task", ownerId];
      if (params.kind) args.push("--kind", params.kind);
      if (params.ext) args.push("--ext", params.ext);
      if (!temporary && PITASK_PROJECT_ID) args.push("--project", PITASK_PROJECT_ID);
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
}

function registerJobTool(pi: any) {
  pi.registerTool({
    name: "pitask_job",
    label: "PiTask Scheduled Job",
    description:
      "Manage 0-Token deterministic shell scheduled jobs across 7 actions: 'list' (defaults to current task unless all_tasks=true), 'create' (use kind='once' + delay_seconds for delayed checks that auto-wake this task — defaults to inbox_trigger='always' & wake='always'; use kind='interval' + interval_seconds for recurring monitors), 'run_now', 'pause', 'resume', 'runs' (inspect recent executions), or 'reassign' (move job_id to target task_id).",
    parameters: {
      type: "object",
      properties: {
        action: {
          type: "string",
          enum: ["list", "create", "run_now", "pause", "resume", "runs", "reassign"],
          description: "Scheduled job operation to perform",
        },
        status: { type: "string", enum: ["active", "paused", "done", "cancelled"], description: "Filter for action='list'" },
        all_tasks: { type: "boolean", description: "List jobs across all tasks when action='list'" },
        title: { type: "string", description: "Job title (required for action='create')" },
        cmd: { type: "string", description: "Shell command (required for action='create')" },
        kind: { type: "string", enum: ["interval", "once"], description: "Schedule kind for action='create'" },
        delay_seconds: { type: "number", description: "Delay in seconds for kind='once' (equivalent to interval_seconds)" },
        interval_seconds: { type: "number", description: "Interval or delay in seconds (default: 300)" },
        inbox_trigger: {
          type: "string",
          enum: ["never", "on_failure", "on_non_empty_output", "always"],
          description: "When to deliver execution summary into Inbox (defaults: 'always' for kind='once', 'on_failure' for kind='interval')",
        },
        wake: { type: "string", enum: ["inherit", "manual", "always"], description: "Inbox wake override policy (defaults: 'always' for kind='once', 'inherit' for kind='interval')" },
        cwd: { type: "string", description: "Optional working directory for action='create'" },
        max_runs: { type: "number", description: "Optional max run count (0 = unlimited)" },
        task_id: { type: "string", description: "Target task ID for action='create' or 'reassign' (create defaults to current task)" },
        id: { type: "string", description: "Optional custom job ID for action='create'" },
        job_id: { type: "string", description: "Existing job ID (required for run_now/pause/resume/runs)" },
        limit: { type: "number", description: "Max runs to return when action='runs' (default: 20)" },
      },
      required: ["action"],
    },
    async execute(_id: string, params: any) {
      const action = String(params?.action || "").trim();
      if (action === "list") {
        const args = ["job", "list"];
        if (!params?.all_tasks) args.push("--task", PITASK_TASK_ID);
        if (params?.status) args.push("--status", params.status);
        return textResult(await runPiTask(args));
      }
      if (action === "create") {
        if (!params?.title || !params?.cmd) {
          throw new Error("pitask_job(action='create') requires `title` and `cmd`.");
        }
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
        const delayOrInterval = typeof params.delay_seconds === "number"
          ? params.delay_seconds
          : params.interval_seconds;
        if (typeof delayOrInterval === "number") {
          args.push("--interval", String(Math.max(1, Math.round(delayOrInterval))));
        }
        if (params.inbox_trigger) args.push("--inbox-trigger", params.inbox_trigger);
        if (params.wake) args.push("--wake", params.wake);
        if (params.cwd) args.push("--cwd", params.cwd);
        if (typeof params.max_runs === "number") {
          args.push("--max-runs", String(Math.max(0, Math.round(params.max_runs))));
        }
        return textResult(await runPiTask(args));
      }
      if (["run_now", "pause", "resume", "runs"].includes(action)) {
        const jobId = String(params?.job_id || params?.id || "").trim();
        if (!jobId) throw new Error(`pitask_job(action='${action}') requires \`job_id\`.`);
        const cliSub = action === "run_now" ? "run-now" : action;
        const args = ["job", cliSub, jobId];
        if (action === "runs" && typeof params.limit === "number") {
          args.push("--limit", String(Math.max(1, Math.round(params.limit))));
        }
        return textResult(await runPiTask(args));
      }
      if (action === "reassign") {
        const jobId = String(params?.job_id || "").trim();
        const target = String(params?.task_id || "").trim();
        if (!jobId || !target) throw new Error("pitask_job(action='reassign') requires `job_id` and `task_id`.");
        return textResult(await runPiTask(["job", "reassign", jobId, "--task", target]));
      }
      throw new Error(`Unsupported pitask_job action: ${action}`);
    },
  });
}

function registerSecretExec(pi: any) {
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
        stdin_format: {
          type: "string",
          enum: ["raw", "env", "json", "yaml"],
          description: "Pipe the slot content directly to child process stdin in this format (zero temp files on disk)",
        },
        extra_slots: {
          type: "array",
          items: { type: "string" },
          description: "Optional additional slots to inject in the same invocation: '<slot_id>' or '<slot_id>:<raw|file|env|json|yaml>=<ENV_VAR>'",
        },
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
      if (params.stdin_format) args.push("--stdin-format", String(params.stdin_format));
      if (Array.isArray(params.extra_slots)) {
        for (const spec of params.extra_slots) {
          args.push("--extra-slot", String(spec));
        }
      }
      args.push("--", ...params.command);
      return textResult(await runPiTask(args));
    },
  });
}

function registerStreamTools(pi: any) {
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
    name: "pitask_subscribe",
    label: "PiTask Subscription Channel",
    description:
      "Allocate and manage active subscription channels (oneshot or persistent) so external scripts, CI pipelines, or webhooks can push completion/progress events directly back into this task and wake it immediately without passive inbox budget caps. Call action='create' to get a channel ID and ready-to-use `emit_command` (`pitask sub emit <id> --summary ...`).",
    parameters: {
      type: "object",
      properties: {
        action: {
          type: "string",
          enum: ["create", "list", "cancel"],
          description: "Operation to perform on subscription channels",
        },
        title: { type: "string", description: "Human-readable channel title (required for action=create)" },
        subscription_id: { type: "string", description: "Subscription ID (required for action=cancel; optional custom ID for create)" },
        mode: {
          type: "string",
          enum: ["oneshot", "persistent"],
          description: "oneshot (default, auto-closes after first delivery) or persistent (allows multiple deliveries until --close, max_deliveries, or TTL expiry)",
        },
        ttl: { type: "string", description: "Time-to-live before expiry, e.g. '30m', '2h', '1d' (default: '2h')" },
        on_timeout: {
          type: "string",
          enum: ["notify", "silent"],
          description: "notify (default, wakes task once on expiry) or silent (expires quietly)",
        },
        resume_hint: { type: "string", description: "Optional note reminding what to do when this subscription fires" },
        match_ref: { type: "string", description: "Optional inbox ref (or prefix ending with '*') to also route matching inbox messages into this fast-path channel" },
        max_deliveries: { type: "number", description: "Optional max delivery cap for persistent mode (default: 30)" },
        status: {
          type: "string",
          enum: ["active", "fulfilled", "expired", "cancelled"],
          description: "Optional status filter for action=list",
        },
        all_tasks: { type: "boolean", description: "When action=list, list subscriptions across all tasks" },
      },
      required: ["action"],
    },
    async execute(_id: string, params: any) {
      if (params.action === "create") {
        const args = ["sub", "create", "--task", PITASK_TASK_ID, "--title", String(params.title || "")];
        if (params.subscription_id) args.push("--id", String(params.subscription_id));
        if (params.mode) args.push("--mode", String(params.mode));
        if (params.ttl) args.push("--ttl", String(params.ttl));
        if (params.on_timeout) args.push("--on-timeout", String(params.on_timeout));
        if (params.resume_hint) args.push("--resume-hint", String(params.resume_hint));
        if (params.match_ref) args.push("--match-ref", String(params.match_ref));
        if (typeof params.max_deliveries === "number" && Number.isFinite(params.max_deliveries)) {
          args.push("--max-deliveries", String(Math.round(params.max_deliveries)));
        }
        return textResult(await runPiTask(args));
      }
      if (params.action === "list") {
        const args = ["sub", "list"];
        if (!params.all_tasks) args.push("--task", PITASK_TASK_ID);
        if (params.status) args.push("--status", String(params.status));
        return textResult(await runPiTask(args));
      }
      if (params.action === "cancel") {
        return textResult(await runPiTask(["sub", "cancel", String(params.subscription_id || "")]));
      }
      throw new Error(`Unsupported pitask_subscribe action: ${params.action}`);
    },
  });

  pi.registerTool({
    name: "pitask_history",
    label: "PiTask Conversation History",
    description:
      "Search or read earlier conversation segments of this task (including content compacted or relayed away). Use action='search' (optionally pass `expand_top: 1..3` to inline full surrounding entries in a single call) or action='read' (`segment` + `entry_id`).",
    parameters: {
      type: "object",
      required: ["action"],
      properties: {
        action: {
          type: "string",
          enum: ["search", "read"],
          description: "History operation: 'search' across segments or 'read' around a specific entry",
        },
        query: {
          type: "string",
          description: "Space-separated search terms (required for action='search')",
        },
        roles: {
          type: "array",
          items: { type: "string", enum: ["user", "assistant", "tool_call", "tool_result"] },
          description: "Optional filter by entry role for action='search'",
        },
        segment: { type: "number", description: "Segment index (optional filter for search; required for read)" },
        since: { type: "string", description: "Optional ISO-8601 timestamp lower bound for action='search'" },
        limit: { type: "number", description: "Max hits to return for action='search' (default 10, max 30)" },
        offset: { type: "number", description: "Pagination offset for action='search' (default 0)" },
        expand_top: {
          type: "number",
          description: "Optional (0..5): automatically expand surrounding entries for the top N search hits in one call",
        },
        entry_id: { type: "string", description: "Target entry ID (required for action='read')" },
        before: { type: "number", description: "Preceding entries to include when expanding/reading (default 2, max 10)" },
        after: { type: "number", description: "Following entries to include when expanding/reading (default 2, max 10)" },
      },
    },
    async execute(_id: string, params: any) {
      const action = String(params?.action || "").trim();
      if (action === "search") {
        const query = String(params?.query || "").trim();
        if (!query) throw new Error("pitask_history(action='search') requires `query`.");
        const args = ["history", "search", PITASK_TASK_ID, "--query", query];
        if (Array.isArray(params?.roles)) {
          for (const role of params.roles) args.push("--role", String(role));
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
        const result = await runPiTask(args);
        const expandTop = typeof params?.expand_top === "number" && Number.isFinite(params.expand_top)
          ? Math.max(0, Math.min(5, Math.round(params.expand_top)))
          : 0;
        if (expandTop > 0 && Array.isArray(result?.hits) && result.hits.length > 0) {
          const before = typeof params?.before === "number" && Number.isFinite(params.before)
            ? Math.max(0, Math.min(10, Math.round(params.before)))
            : 1;
          const after = typeof params?.after === "number" && Number.isFinite(params.after)
            ? Math.max(0, Math.min(10, Math.round(params.after)))
            : 1;
          const topHits = result.hits.slice(0, expandTop);
          result.expanded = await Promise.all(
            topHits.map((hit: any) =>
              runPiTask([
                "history",
                "read",
                PITASK_TASK_ID,
                "--segment",
                String(hit.segment),
                "--entry",
                String(hit.entry_id),
                "--before",
                String(before),
                "--after",
                String(after),
              ]).catch(() => null)
            )
          ).then(rows => rows.filter(Boolean));
        }
        return textResult(result);
      }
      if (action === "read") {
        if (typeof params?.segment !== "number" || !Number.isFinite(params.segment) || !params?.entry_id) {
          throw new Error("pitask_history(action='read') requires `segment` and `entry_id`.");
        }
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
      }
      throw new Error(`Unsupported pitask_history action: ${action}`);
    },
  });
}
