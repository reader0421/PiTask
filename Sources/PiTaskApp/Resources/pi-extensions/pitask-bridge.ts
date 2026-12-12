import { execFile } from "node:child_process";
import { promisify } from "node:util";

const execFileAsync = promisify(execFile);

const PITASK_BIN = process.env.PITASK_BIN || "pitask";
const PITASK_TASK_ID = process.env.PITASK_TASK_ID || "";
const PITASK_PROJECT_ID = process.env.PITASK_PROJECT_ID || "";

async function runPiTask(args: string[]): Promise<any> {
  const { stdout } = await execFileAsync(PITASK_BIN, [...args, "--json"], {
    env: process.env,
    maxBuffer: 10 * 1024 * 1024,
  });
  const parsed = JSON.parse(stdout.trim());
  if (!parsed.ok) {
    throw new Error(parsed.error?.message || "pitask command failed");
  }
  return parsed.data;
}

function textResult(data: unknown) {
  return { content: [{ type: "text", text: JSON.stringify(data, null, 2) }] };
}

function formatBriefPrompt(brief: any): string {
  const repos = (brief.project?.repositories || [])
    .map((r: any) => `- ${r.slug} (${r.name}): ${r.path}`)
    .join("\n") || "- No bound repositories";
  const milestones = (brief.milestones || [])
    .map((m: any) => `- ${m.id} [${m.status}${m.ready ? ", ready" : ""}]: ${m.title}`)
    .join("\n") || "- (none)";
  const unread = (brief.unread_inbox || [])
    .map((m: any) => `- #${m.id} [${m.level}/${m.kind}] ${m.summary}`)
    .join("\n") || "- (none)";
  const secrets = (brief.available_secrets || [])
    .map((s: any) => `- ${s.id} [${s.status}] keys=[${(s.field_keys || []).join(",")}]`)
    .join("\n") || "- (none)";
  const handoff = brief.last_handoff_note ? `\n## Previous Segment Handoff\n${brief.last_handoff_note}\n` : "";

  return [
    `\n# PiTask Structured Context (${brief.task.id}: ${brief.task.title})`,
    `- Task Dir (cwd): ${brief.task_dir}`,
    `- Status: ${brief.task.status} | Parent: ${brief.parent?.id || "none"}`,
    `- Project: ${brief.project ? `${brief.project.name} (${brief.project.slug})` : "none"}`,
    `## Bound Repositories\n${repos}`,
    `## Milestones\n${milestones}`,
    `## Unread Inbox\n${unread}`,
    `## Available Ephemeral Secret Slots (use pitask_secret_exec; never ask user to paste secrets in chat)\n${secrets}`,
    handoff,
    "## PiTask Operating Rules",
    "1. Keep scratch files, investigation scripts, and temporary outputs inside the current Task Dir (cwd); NEVER pollute bound business repositories with task drafts.",
    "2. Persist key progress using pitask_milestone, pitask_checkpoint, and pitask_list.",
    "3. For parallel or deep side-investigations, spawn a real subtask via pitask_subtask_spawn.",
  ].join("\n");
}

export default function piTaskBridge(pi: any) {
  if (!PITASK_TASK_ID) return;

  pi.on("before_agent_start", async (event: any) => {
    try {
      const brief = await runPiTask(["task", "brief", PITASK_TASK_ID]);
      return { systemPrompt: (event.systemPrompt || "") + formatBriefPrompt(brief) };
    } catch {
      return {};
    }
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
    description: "Acknowledge a handled inbox message by ID.",
    parameters: { type: "object", properties: { id: { type: "number" } }, required: ["id"] },
    async execute(_id: string, params: any) {
      return textResult(await runPiTask(["inbox", "ack", String(params.id)]));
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
    name: "pitask_list",
    label: "PiTask Structured List",
    description: "Create a typed wide-table list, upsert a record, or compute grouped stats.",
    parameters: {
      type: "object",
      properties: {
        action: { type: "string", enum: ["create", "upsert", "stats"] },
        key: { type: "string" },
        title: { type: "string" },
        fields: { type: "object" },
        record_id: { type: "number" },
        data: { type: "object" },
        group_by: { type: "string" },
      },
      required: ["action", "key"],
    },
    async execute(_id: string, params: any) {
      if (params.action === "create") {
        return textResult(await runPiTask(["list", "create", "--task", PITASK_TASK_ID, "--key", params.key, "--title", params.title || params.key, "--fields", JSON.stringify(params.fields || {})]));
      }
      if (params.action === "upsert") {
        const args = ["list", "upsert", params.key, "--task", PITASK_TASK_ID, "--data", JSON.stringify(params.data || {})];
        if (params.record_id) args.push("--record-id", String(params.record_id));
        return textResult(await runPiTask(args));
      }
      const args = ["list", "stats", params.key, "--task", PITASK_TASK_ID];
      if (params.group_by) args.push("--group-by", params.group_by);
      return textResult(await runPiTask(args));
    },
  });

  pi.registerTool({
    name: "pitask_secret_request",
    label: "PiTask Secret Request",
    description: "Request a zero-leak ephemeral secret slot for human input (never passes plaintext into LLM context).",
    parameters: {
      type: "object",
      properties: {
        id: { type: "string" },
        title: { type: "string" },
        scope: { type: "string", enum: ["task", "project", "global"] },
        keys: { type: "array", items: { type: "string" } },
        ttl: { type: "string" },
        wait_for_fill: { type: "boolean" },
      },
      required: ["id", "title"],
    },
    async execute(_id: string, params: any, signal: AbortSignal) {
      const args = ["secret", "request", params.id, "--title", params.title, "--scope", params.scope || "task", "--task", PITASK_TASK_ID];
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
    name: "pitask_secret_exec",
    label: "PiTask Secret Exec",
    description: "Execute a command with an ephemeral secret slot injected; sensitive values are auto-redacted from output.",
    parameters: {
      type: "object",
      properties: {
        slot_id: { type: "string" },
        command: { type: "array", items: { type: "string" } },
        cwd: { type: "string" },
        env_file_var: { type: "string" },
        file_var: { type: "string" },
      },
      required: ["slot_id", "command"],
    },
    async execute(_id: string, params: any) {
      const args = ["secret", "exec", params.slot_id];
      if (params.cwd) args.push("--cwd", params.cwd);
      if (params.env_file_var) args.push("--env-file-var", params.env_file_var);
      if (params.file_var) args.push("--file-var", params.file_var);
      args.push("--", ...params.command);
      return textResult(await runPiTask(args));
    },
  });
}
