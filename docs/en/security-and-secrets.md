# Security, Permissions & Ephemeral Secrets

PiTask is designed for **local developer workstations** where agents operate with real repository and shell access. Rather than inventing fragile regex-based bash wrappers, PiTask layers clear native guardrails on top of each runtime's official permission model.

---

## 1. Native Permission Mapping

- **First-Party Approval Cards**: When `agy acp` or `codex app-server` requests permission to edit files, run shell commands, or invoke external MCP tools, PiTask renders native inline approval cards directly in the task timeline (supporting `Auto`, `Accept Edits`, `Ask`, and `Plan` modes).
- **Subtask Dispatch Gate**: By default (`subtask_dispatch_mode = confirm`), when a parent agent calls `pitask_subtask_spawn`, PiTask prompts for your explicit approval before starting the child runtime (switchable to `auto` in Settings).
- **Auto-Wake Safety Guardrails**:
  - Configurable daily USD spending caps (global and per-task) that automatically downgrade auto-wake to `manual` if reached.
  - Optional `auto_wake_allowed_bash_prefixes` whitelist to restrict automated wake turns to read-only inspection commands.
  - Transparent remaining time and step budgets injected into auto-wake turns so the agent flushes state cleanly instead of getting abruptly cut off.

---

## 2. Ephemeral Secret Slots (`pitask secret`)

Daily engineering frequently requires passing temporary staging API keys, DB connection strings, or tokens to test scripts. Pasting secrets into chat prompts leaks them into LLM context, session `.jsonl` logs, and potentially Git repositories.

### How It Works
1. **Request**: The agent calls `pitask_secret_request` declaring only the required key names (e.g., `STRIPE_SECRET_KEY`, `STAGING_DB_URL`).
2. **Masked Local Input**: PiTask opens the native **Ephemeral Secrets** window (`0700` directory / `0600` files under `Application Support/PiTask/ephemeral-configs/`). You paste `.env` / JSON / YAML or enter values in masked fields with a default **24h TTL** (auto-purged on expiry or task completion, or immediately via **Burn**).
3. **Redacted Execution**: The agent runs `pitask secret exec <slot> -- <command>`, which injects the variables directly into the child process environment (or zero-disk `stdin`) and **redacts secret values from streaming `stdout`/`stderr`** before returning output to the model.

### Threat Model & Honest Boundaries
- **What it prevents**: Accidental leakage in normal developer workflows—pasting keys into chat, printing env vars in stack traces, or committing `.env` drafts into Git repositories.
- **What it is NOT**: It is **not** an adversarial security sandbox. If an agent runtime has unrestricted host `bash` permissions under your macOS user account, a malicious or compromised process could still read local files accessible to your user. For adversarial isolation, run agents inside a VM or container.
