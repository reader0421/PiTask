function sanitizeForPromptInspect(value: unknown, depth = 0): unknown {
  if (depth > 16) return "[MAX_DEPTH]";
  if (typeof value === "string") {
    // Trim huge base64 image blobs so the JSON viewer stays crisp and fast
    if (value.length > 4096 && /^[A-Za-z0-9+/=\s]+$/.test(value.slice(0, 256))) {
      return `[BASE64_OMITTED:${value.length} chars]`;
    }
    if (value.startsWith("data:image/") && value.length > 512) {
      return `[DATA_URL_IMAGE_OMITTED:${value.length} chars]`;
    }
    // Redact obvious inline bearer tokens / API keys
    return value
      .replace(/\bBearer\s+[A-Za-z0-9._~+\/=-]+/gi, "Bearer [REDACTED]")
      .replace(/\bsk-[A-Za-z0-9_\-]{16,}\b/g, "[REDACTED_KEY]");
  }
  if (Array.isArray(value)) {
    return value.map((item) => sanitizeForPromptInspect(item, depth + 1));
  }
  if (value && typeof value === "object") {
    const out: Record<string, unknown> = Object.create(null);
    for (const [k, v] of Object.entries(value as Record<string, unknown>)) {
      if (/^(api[_-]?key|authorization|x-api-key|secret|(?:access[_-]?|refresh[_-]?)?token|password|cookie|set-cookie)$/i.test(k)) {
        out[k] = "[REDACTED]";
      } else {
        out[k] = sanitizeForPromptInspect(v, depth + 1);
      }
    }
    return out;
  }
  return value;
}

function flattenContentToText(content: unknown): string {
  if (typeof content === "string") return content;
  if (Array.isArray(content)) {
    return content
      .map((part: any) => {
        if (typeof part === "string") return part;
        if (part && typeof part === "object") {
          if (typeof part.text === "string") return part.text;
          if (typeof part.thinking === "string") return `[thinking]\n${part.thinking}`;
          if (part.type === "tool_use" || part.type === "function_call") {
            return `[tool_call: ${part.name || "unknown"}]\n${JSON.stringify(part.input ?? part.arguments ?? {}, null, 2)}`;
          }
          if (part.type === "tool_result" || part.type === "function_call_output") {
            return `[tool_result]\n${flattenContentToText(part.content ?? part.output ?? "")}`;
          }
          return JSON.stringify(part, null, 2);
        }
        return String(part ?? "");
      })
      .join("\n");
  }
  if (content && typeof content === "object") {
    return JSON.stringify(content, null, 2);
  }
  return String(content ?? "");
}

export function extractInspectSnapshot(payload: any, systemPrompt: string, modelFallback: string, taskId: string) {
  const sanitized = sanitizeForPromptInspect(payload) as any;
  const rawJSON = JSON.stringify(sanitized ?? {}, null, 2);

  let providerFormat = "generic";
  let effectiveSystem = String(sanitizeForPromptInspect(systemPrompt || ""));
  const messages: Array<{ index: number; role: string; preview: string; content: string; char_count: number }> = [];

  const pushMsg = (role: string, contentText: string) => {
    const preview = contentText.replace(/\s+/g, " ").trim().slice(0, 120) || "(empty)";
    messages.push({
      index: messages.length,
      role,
      preview,
      content: contentText,
      char_count: contentText.length,
    });
  };

  if (sanitized && typeof sanitized === "object") {
    // OpenAI Responses API: `instructions` + `input`
    if (Array.isArray(sanitized.input)) {
      providerFormat = "openai-responses";
      if (!effectiveSystem && typeof sanitized.instructions === "string") {
        effectiveSystem = sanitized.instructions;
      }
      for (const item of sanitized.input) {
        const role = String(item?.role || item?.type || "item");
        const text = flattenContentToText(item?.content ?? item?.output ?? item);
        pushMsg(role, text);
      }
    } else if (Array.isArray(sanitized.messages)) {
      // Anthropic Messages API or OpenAI Chat Completions
      providerFormat = sanitized.system !== undefined ? "anthropic-messages" : "openai-chat";
      if (!effectiveSystem && sanitized.system !== undefined) {
        effectiveSystem = flattenContentToText(sanitized.system);
      }
      for (const m of sanitized.messages) {
        const role = String(m?.role || "message");
        const text = flattenContentToText(m?.content ?? m);
        pushMsg(role, text);
      }
    } else if (Array.isArray(sanitized.contents)) {
      // Google Gemini
      providerFormat = "google-gemini";
      if (!effectiveSystem && sanitized.systemInstruction) {
        effectiveSystem = flattenContentToText(sanitized.systemInstruction?.parts ?? sanitized.systemInstruction);
      }
      for (const c of sanitized.contents) {
        const role = String(c?.role || "content");
        const text = flattenContentToText(c?.parts ?? c);
        pushMsg(role, text);
      }
    }
  }

  return {
    captured_at: new Date().toISOString(),
    task_id: taskId,
    model: String(sanitized?.model || modelFallback || ""),
    provider_format: providerFormat,
    system_prompt: effectiveSystem,
    system_prompt_chars: effectiveSystem.length,
    message_count: messages.length,
    messages,
    raw_payload_json: rawJSON,
    raw_payload_bytes: Buffer.byteLength(rawJSON, "utf8"),
  };
}
