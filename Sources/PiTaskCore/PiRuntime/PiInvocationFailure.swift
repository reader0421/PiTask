import Foundation

/// Provider errors may include credentials or request bodies. Only display known diagnostics.
public enum PiInvocationFailure {
    static func summary(_ message: [String: JSONValue]) -> String? {
        guard case .string("error") = message["stopReason"] else { return nil }
        var model = "Pi"
        if case let .string(name) = message["model"], !name.isEmpty { model = String(name.prefix(100)) }
        var reason = ""
        if case let .string(value) = message["errorMessage"] { reason = value }
        return model + " · " + diagnostic(reason)
    }

    public static func diagnostic(_ raw: String, fallback: String = "Pi request failed") -> String {
        let s = raw.lowercased()
        if s.contains("missing text in content of type text") { return "400 Missing text in content of type text." }
        let code = s.firstMatch(of: /\b[45][0-9]{2}\b/).map { String($0.output) }
        switch code {
        case "429": return "429 Too Many Requests"
        case "401": return "401 Unauthorized"
        case "403": return "403 Forbidden"
        case "400": return "400 Bad Request"
        case "503": return "503 Service Unavailable"
        default: break
        }
        if s.contains("rate limit") || s.contains("rate_limit") { return "Rate limit" }
        if s.contains("timeout") || s.contains("timed out") { return "Timeout" }
        if s.contains("context length") || s.contains("context window") { return "Context limit" }
        if s.contains("overloaded") { return "Provider overloaded" }
        return code.map { "HTTP \($0)" } ?? fallback
    }

    public static func userFacingMessage(for error: Error, runtime: AgentRuntimeKind) -> String {
        let fallback: String
        switch runtime {
        case .codexAppServer: fallback = "Codex request failed"
        case .agyACP: fallback = "Antigravity request failed"
        case .pi: fallback = "Pi request failed"
        }
        if let pt = error as? PiTaskError {
            let redacted = redactTokens(in: pt.localizedDescription).trimmingCharacters(in: .whitespacesAndNewlines)
            if !redacted.isEmpty {
                return redacted.count > 400 ? String(redacted.prefix(400)) + "…" : redacted
            }
        }
        return diagnostic(error.localizedDescription, fallback: fallback)
    }

    private static func redactTokens(in text: String) -> String {
        text
            .replacing(/(?:Bearer\s+)[A-Za-z0-9._\-]{12,}/, with: "Bearer [REDACTED]")
            .replacing(/\bsk-[A-Za-z0-9_\-]{12,}\b/, with: "sk-[REDACTED]")
            .replacing(/\bAIza[A-Za-z0-9_\-]{20,}\b/, with: "AIza[REDACTED]")
    }
}
