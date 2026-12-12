import Foundation

public enum EphemeralConfigKind: String, Codable, Sendable, CaseIterable {
    case env
    case file
}

public enum EphemeralConfigScope: String, Codable, Sendable, CaseIterable {
    case task
    case project
    case global
}

public enum EphemeralConfigStatus: String, Codable, Sendable, CaseIterable {
    case pending
    case ready
}

public struct EphemeralConfigField: Codable, Sendable, Equatable, Identifiable {
    public var key: String
    public var label: String
    public var sensitive: Bool
    public var required: Bool
    public var defaultValue: String

    public var id: String { key }

    enum CodingKeys: String, CodingKey {
        case key
        case label
        case sensitive
        case required
        case defaultValue = "default_value"
    }

    public init(
        key: String,
        label: String = "",
        sensitive: Bool = true,
        required: Bool = true,
        defaultValue: String = ""
    ) {
        self.key = key
        self.label = label
        self.sensitive = sensitive
        self.required = required
        self.defaultValue = defaultValue
    }
}

public struct EphemeralConfigSlot: Codable, Sendable, Equatable, Identifiable {
    public var id: String
    public var title: String
    public var notes: String
    public var kind: EphemeralConfigKind
    public var scope: EphemeralConfigScope
    public var taskId: String?
    public var projectId: String?
    public var purgeOnTaskDone: Bool
    public var fileExtension: String
    public var fields: [EphemeralConfigField]
    public var values: [String: String]
    public var fileContent: String
    public var status: EphemeralConfigStatus
    public var ttlSeconds: Int
    public var createdAt: String
    public var updatedAt: String
    public var expiresAt: String

    enum CodingKeys: String, CodingKey {
        case id
        case title
        case notes
        case kind
        case scope
        case taskId = "task_id"
        case projectId = "project_id"
        case purgeOnTaskDone = "purge_on_task_done"
        case fileExtension = "file_extension"
        case fields
        case values
        case fileContent = "file_content"
        case status
        case ttlSeconds = "ttl_seconds"
        case createdAt = "created_at"
        case updatedAt = "updated_at"
        case expiresAt = "expires_at"
    }

    public init(
        id: String,
        title: String,
        notes: String = "",
        kind: EphemeralConfigKind = .env,
        scope: EphemeralConfigScope = .task,
        taskId: String? = nil,
        projectId: String? = nil,
        purgeOnTaskDone: Bool = true,
        fileExtension: String = "env",
        fields: [EphemeralConfigField] = [],
        values: [String: String] = [:],
        fileContent: String = "",
        status: EphemeralConfigStatus = .pending,
        ttlSeconds: Int = EphemeralConfigStore.defaultTTLSeconds,
        createdAt: String = ISO8601Clock.nowString(),
        updatedAt: String = ISO8601Clock.nowString(),
        expiresAt: String
    ) {
        self.id = id
        self.title = title
        self.notes = notes
        self.kind = kind
        self.scope = scope
        self.taskId = taskId
        self.projectId = projectId
        self.purgeOnTaskDone = purgeOnTaskDone
        self.fileExtension = fileExtension
        self.fields = fields
        self.values = values
        self.fileContent = fileContent
        self.status = status
        self.ttlSeconds = ttlSeconds
        self.createdAt = createdAt
        self.updatedAt = updatedAt
        self.expiresAt = expiresAt
    }

    public func isExpired(asOf now: Date = Date()) -> Bool {
        guard let exp = ISO8601Clock.parse(expiresAt) else { return false }
        return now >= exp
    }

    public func remainingSeconds(asOf now: Date = Date()) -> Int {
        guard let exp = ISO8601Clock.parse(expiresAt) else { return 0 }
        return max(0, Int(exp.timeIntervalSince(now)))
    }

    public var missingRequiredKeys: [String] {
        switch kind {
        case .env:
            return fields.compactMap { field in
                guard field.required else { return nil }
                let val = values[field.key] ?? field.defaultValue
                return val.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? field.key : nil
            }
        case .file:
            return fileContent.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? ["file_content"] : []
        }
    }

    public var resolvedEnvMap: [String: String] {
        var result: [String: String] = [:]
        for field in fields where !field.defaultValue.isEmpty {
            result[field.key] = field.defaultValue
        }
        for (k, v) in values {
            result[k] = v
        }
        return result
    }

    public func renderDotEnv() -> String {
        let map = resolvedEnvMap
        var orderedKeys: [String] = []
        var seen = Set<String>()
        for field in fields where map[field.key] != nil {
            orderedKeys.append(field.key)
            seen.insert(field.key)
        }
        for key in map.keys.sorted() where !seen.contains(key) {
            orderedKeys.append(key)
        }
        return orderedKeys.map { key in
            "\(key)=\(Self.escapeDotEnvValue(map[key] ?? ""))"
        }.joined(separator: "\n") + (orderedKeys.isEmpty ? "" : "\n")
    }

    public func renderJSON() -> String {
        if kind == .file, fileExtension.lowercased() == "json", !fileContent.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return fileContent
        }
        let map = kind == .env ? resolvedEnvMap : EphemeralConfigStore.parseStructuredConfig(fileContent).values
        if let data = try? JSONSerialization.data(withJSONObject: map, options: [.prettyPrinted, .sortedKeys]),
           let text = String(data: data, encoding: .utf8)
        {
            return text + "\n"
        }
        return "{}\n"
    }

    public func renderYAML() -> String {
        if kind == .file, (fileExtension.lowercased() == "yaml" || fileExtension.lowercased() == "yml"),
           !fileContent.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        {
            return fileContent
        }
        let map = kind == .env ? resolvedEnvMap : EphemeralConfigStore.parseStructuredConfig(fileContent).values
        var orderedKeys: [String] = []
        var seen = Set<String>()
        for field in fields where map[field.key] != nil {
            orderedKeys.append(field.key)
            seen.insert(field.key)
        }
        for key in map.keys.sorted() where !seen.contains(key) {
            orderedKeys.append(key)
        }
        return orderedKeys.map { key in
            "\(key): \(Self.escapeYAMLValue(map[key] ?? ""))"
        }.joined(separator: "\n") + (orderedKeys.isEmpty ? "" : "\n")
    }

    private static func escapeYAMLValue(_ value: String) -> String {
        let lower = value.lowercased()
        let needsQuotes = value.isEmpty
            || lower == "true" || lower == "false" || lower == "null" || lower == "~"
            || value.contains(":")
            || value.contains("#")
            || value.contains("\n")
            || value.contains("\"")
            || value.contains("'")
            || value.hasPrefix(" ") || value.hasSuffix(" ")
            || value.hasPrefix("-") || value.hasPrefix("[") || value.hasPrefix("{")
        guard needsQuotes else { return value }
        let escaped = value
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")
            .replacingOccurrences(of: "\n", with: "\\n")
        return "\"\(escaped)\""
    }

    private static func escapeDotEnvValue(_ value: String) -> String {
        let needsQuotes = value.isEmpty
            || value.contains(" ")
            || value.contains("\t")
            || value.contains("\n")
            || value.contains("\"")
            || value.contains("'")
            || value.contains("#")
            || value.contains("$")
        guard needsQuotes else { return value }
        let escaped = value
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")
            .replacingOccurrences(of: "\n", with: "\\n")
        return "\"\(escaped)\""
    }

    /// AI-safe projection: strictly omits `values` and `fileContent`.
    public func aiSafeSummary(asOf now: Date = Date()) -> EphemeralConfigSummary {
        let filledKeys: [String]
        switch kind {
        case .env:
            let map = resolvedEnvMap
            filledKeys = map.keys.filter { !(map[$0] ?? "").isEmpty }.sorted()
        case .file:
            filledKeys = fileContent.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? [] : ["content"]
        }
        return EphemeralConfigSummary(
            id: id,
            title: title,
            notes: notes,
            kind: kind,
            scope: scope,
            taskId: taskId,
            projectId: projectId,
            purgeOnTaskDone: purgeOnTaskDone,
            fileExtension: fileExtension,
            status: status,
            fieldKeys: fields.map(\.key),
            filledKeys: filledKeys,
            missingRequiredKeys: missingRequiredKeys,
            ttlSeconds: ttlSeconds,
            remainingSeconds: remainingSeconds(asOf: now),
            createdAt: createdAt,
            updatedAt: updatedAt,
            expiresAt: expiresAt
        )
    }
}

/// AI-safe projection of an ephemeral config slot: NEVER exposes plaintext `values` or `fileContent`.
public struct EphemeralConfigSummary: Codable, Sendable, Equatable, Identifiable {
    public var id: String
    public var title: String
    public var notes: String
    public var kind: EphemeralConfigKind
    public var scope: EphemeralConfigScope
    public var taskId: String?
    public var projectId: String?
    public var purgeOnTaskDone: Bool
    public var fileExtension: String
    public var status: EphemeralConfigStatus
    public var fieldKeys: [String]
    public var filledKeys: [String]
    public var missingRequiredKeys: [String]
    public var ttlSeconds: Int
    public var remainingSeconds: Int
    public var createdAt: String
    public var updatedAt: String
    public var expiresAt: String

    enum CodingKeys: String, CodingKey {
        case id
        case title
        case notes
        case kind
        case scope
        case taskId = "task_id"
        case projectId = "project_id"
        case purgeOnTaskDone = "purge_on_task_done"
        case fileExtension = "file_extension"
        case status
        case fieldKeys = "field_keys"
        case filledKeys = "filled_keys"
        case missingRequiredKeys = "missing_required_keys"
        case ttlSeconds = "ttl_seconds"
        case remainingSeconds = "remaining_seconds"
        case createdAt = "created_at"
        case updatedAt = "updated_at"
        case expiresAt = "expires_at"
    }
}
