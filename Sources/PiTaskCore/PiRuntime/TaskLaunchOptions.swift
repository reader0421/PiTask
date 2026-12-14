import Foundation

/// A creation-time choice, not a permanent override of Pi's session history.
public struct TaskLaunchOptions: Codable, Sendable, Equatable {
    public let provider: String?
    public let model: String?
    public let thinking: String?

    public init(provider: String? = nil, model: String? = nil, thinking: String? = nil) {
        self.provider = provider
        self.model = model
        self.thinking = thinking
    }

    public func arguments() throws -> [String] {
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
        try arguments().isEmpty ? .null : .text(CanonicalJSON.encodeCompact(self))
    }

    static func decode(_ row: SQLiteRow) throws -> Self? {
        guard let raw = try row.optionalString("launch_json") else { return nil }
        return try JSONDecoder().decode(Self.self, from: Data(raw.utf8))
    }
}

extension StreamSegmentStore {
    func startupArguments(for segment: StreamSegmentRecord) throws -> [String] {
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
