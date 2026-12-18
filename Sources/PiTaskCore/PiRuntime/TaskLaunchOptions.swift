import Foundation

/// Supported first-party structured stdio execution runtimes for a PiTask task or temporary session.
public enum AgentRuntimeKind: String, Codable, Sendable, CaseIterable, Equatable, Hashable {
    case pi = "pi"
    case agyACP = "agy_acp"
    case codexAppServer = "codex_app_server"

    public var displayName: String {
        switch self {
        case .pi: return "Pi"
        case .agyACP: return "Antigravity (ACP)"
        case .codexAppServer: return "Codex"
        }
    }

    public var shortName: String {
        switch self {
        case .pi: return "Pi"
        case .agyACP: return "Antigravity"
        case .codexAppServer: return "Codex"
        }
    }

    public var supportsMidTurnSteer: Bool {
        switch self {
        case .pi: return true
        case .agyACP: return false
        case .codexAppServer: return true
        }
    }

    public var supportsCompactionControls: Bool {
        switch self {
        case .pi: return true
        case .agyACP: return false
        case .codexAppServer: return true
        }
    }

    public var supportsSlashCommands: Bool {
        switch self {
        case .pi: return true
        case .agyACP: return false
        case .codexAppServer: return false
        }
    }

    public var usesExternalMCPServer: Bool {
        self == .agyACP || self == .codexAppServer
    }

    public var supportsPermissionModes: Bool {
        self == .agyACP || self == .codexAppServer
    }
}

/// A creation-time choice, not a permanent override of session history.
public struct TaskLaunchOptions: Codable, Sendable, Equatable {
    public let runtime: AgentRuntimeKind?
    public let provider: String?
    public let model: String?
    public let thinking: String?

    enum CodingKeys: String, CodingKey {
        case runtime = "runtime_kind"
        case legacyRuntime = "runtime"
        case provider
        case model
        case thinking
    }

    public init(
        runtime: AgentRuntimeKind? = nil,
        provider: String? = nil,
        model: String? = nil,
        thinking: String? = nil
    ) {
        self.runtime = runtime
        self.provider = provider
        self.model = model
        self.thinking = thinking
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        runtime = (try? c.decodeIfPresent(AgentRuntimeKind.self, forKey: .runtime))
            ?? (try? c.decodeIfPresent(AgentRuntimeKind.self, forKey: .legacyRuntime))
        provider = try c.decodeIfPresent(String.self, forKey: .provider)
        model = try c.decodeIfPresent(String.self, forKey: .model)
        thinking = try c.decodeIfPresent(String.self, forKey: .thinking)
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encodeIfPresent(runtime, forKey: .runtime)
        try c.encodeIfPresent(provider, forKey: .provider)
        try c.encodeIfPresent(model, forKey: .model)
        try c.encodeIfPresent(thinking, forKey: .thinking)
    }

    public var effectiveRuntime: AgentRuntimeKind {
        runtime ?? .pi
    }

    public func arguments() throws -> [String] {
        guard effectiveRuntime == .pi else { return [] }
        var result: [String] = []
        if provider != nil || model != nil {
            guard let provider, let model, [provider, model].allSatisfy({
                !$0.isEmpty && !$0.hasPrefix("-") && !$0.contains(where: { $0.isWhitespace || $0.isNewline }) && !$0.utf8.contains(0)
            }) else { throw PiTaskError.invalidInput("Choose both a provider and a model ID.") }
            result += ["--provider", provider, "--model", model]
        }
        if let thinking {
            guard ThinkingLevel(rawValue: thinking) != nil else { throw PiTaskError.invalidInput("Invalid thinking level") }
            result += ["--thinking", thinking]
        }
        return result
    }

    func encoded() throws -> SQLiteValue {
        if effectiveRuntime == .pi {
            return try arguments().isEmpty ? .null : .text(CanonicalJSON.encodeCompact(self))
        }
        return try .text(CanonicalJSON.encodeCompact(self))
    }

    static func decode(_ row: SQLiteRow) throws -> Self? {
        guard let raw = try row.optionalString("launch_json") else { return nil }
        return try JSONDecoder().decode(Self.self, from: Data(raw.utf8))
    }
}

extension StreamSegmentStore {
    func startupArguments(for segment: StreamSegmentRecord) throws -> [String] {
        guard segment.runtimeKind == .pi else { return [] }
        let url = absoluteURL(for: segment)
        if FileManager.default.fileExists(atPath: url.path), try url.resourceValues(forKeys: [.fileSizeKey]).fileSize != 0 { return [] }
        if segment.segmentIndex > 1 {
            guard !segment.provider.isEmpty && !segment.modelId.isEmpty else { return [] }
            return ["--provider", segment.provider, "--model", segment.modelId]
        }
        guard let row = try db.query("SELECT launch_json FROM tasks WHERE id = ?", bindings: [.text(segment.taskId)]).first else { return [] }
        return try TaskLaunchOptions.decode(row)?.arguments() ?? []
    }
}
