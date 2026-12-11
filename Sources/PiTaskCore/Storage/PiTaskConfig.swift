import Foundation

public enum SubtaskDispatchMode: String, Codable, Sendable, CaseIterable {
    case confirm
    case auto
}

public enum WakePolicy: String, Codable, Sendable, CaseIterable {
    case manual
    case onAttention = "on_attention"
    case always
}

public struct OpenerDefinition: Codable, Sendable, Equatable, Identifiable {
    public var id: String
    public var name: String
    public var command: String
    public var args: [String]

    public init(id: String, name: String, command: String, args: [String]) {
        self.id = id
        self.name = name
        self.command = command
        self.args = args
    }
}

/// Global non-sensitive configuration stored at `<PiTaskData>/pitask.json`.
public struct PiTaskConfig: Codable, Sendable, Equatable {
    public static let currentSchemaVersion = 1

    public var schemaVersion: Int
    public var piBinaryPath: String
    public var subtaskDispatchMode: SubtaskDispatchMode
    public var defaultWakePolicy: WakePolicy
    public var wakeDebounceMs: Int
    public var maxAutoWakesPerHour: Int
    public var openers: [OpenerDefinition]

    enum CodingKeys: String, CodingKey {
        case schemaVersion = "schema_version"
        case piBinaryPath = "pi_binary_path"
        case subtaskDispatchMode = "subtask_dispatch_mode"
        case defaultWakePolicy = "default_wake_policy"
        case wakeDebounceMs = "wake_debounce_ms"
        case maxAutoWakesPerHour = "max_auto_wakes_per_hour"
        case openers
    }

    public init(
        schemaVersion: Int = PiTaskConfig.currentSchemaVersion,
        piBinaryPath: String = "pi",
        subtaskDispatchMode: SubtaskDispatchMode = .confirm,
        defaultWakePolicy: WakePolicy = .onAttention,
        wakeDebounceMs: Int = 3000,
        maxAutoWakesPerHour: Int = 20,
        openers: [OpenerDefinition] = PiTaskConfig.defaultOpeners
    ) {
        self.schemaVersion = schemaVersion
        self.piBinaryPath = piBinaryPath
        self.subtaskDispatchMode = subtaskDispatchMode
        self.defaultWakePolicy = defaultWakePolicy
        self.wakeDebounceMs = wakeDebounceMs
        self.maxAutoWakesPerHour = maxAutoWakesPerHour
        self.openers = openers
    }

    public static let defaultOpeners: [OpenerDefinition] = [
        OpenerDefinition(id: "zed", name: "Zed", command: "zed", args: ["{{path}}"]),
        OpenerDefinition(id: "vscode", name: "VS Code", command: "code", args: ["{{path}}"]),
        OpenerDefinition(id: "finder", name: "Finder", command: "open", args: ["{{path}}"]),
    ]

    public static func load(from paths: PiTaskPaths) throws -> PiTaskConfig {
        guard FileManager.default.fileExists(atPath: paths.configFile.path) else {
            return PiTaskConfig()
        }
        return try CanonicalJSON.decode(PiTaskConfig.self, from: paths.configFile)
    }

    public func save(to paths: PiTaskPaths) throws {
        try CanonicalJSON.atomicWrite(self, to: paths.configFile)
    }
}
