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

public enum OpenerMode: String, Codable, Sendable, CaseIterable {
    case gui
    case terminal
}

public struct OpenerDefinition: Codable, Sendable, Equatable, Identifiable {
    public var id: String
    public var name: String
    public var mode: OpenerMode
    public var command: String
    public var args: [String]

    public init(id: String, name: String, mode: OpenerMode = .gui, command: String, args: [String]) {
        self.id = id
        self.name = name
        self.mode = mode
        self.command = command
        self.args = args
    }

    enum CodingKeys: String, CodingKey {
        case id, name, mode, command, args
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        name = try c.decode(String.self, forKey: .name)
        mode = (try? c.decode(OpenerMode.self, forKey: .mode)) ?? .gui
        command = try c.decode(String.self, forKey: .command)
        args = (try? c.decode([String].self, forKey: .args)) ?? ["{{path}}"]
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
    public var quietHours: String
    public var autoWakeBudgetUsdPerDay: Double
    public var autoWakeBudgetUsdPerTaskPerDay: Double
    public var autoWakeMaxTurns: Int
    public var autoWakeRestrictedMode: Bool
    public var unattendedIdleMinutes: Int
    public var blockSecretDirectoryAccess: Bool
    public var sandboxEnabled: Bool
    public var sandboxDisabledProjects: [String]
    public var sandboxExtraWritablePaths: [String]
    public var sandboxProtectSsh: Bool
    public var defaultOpenerId: String
    public var openers: [OpenerDefinition]

    enum CodingKeys: String, CodingKey {
        case schemaVersion = "schema_version"
        case piBinaryPath = "pi_binary_path"
        case subtaskDispatchMode = "subtask_dispatch_mode"
        case defaultWakePolicy = "default_wake_policy"
        case wakeDebounceMs = "wake_debounce_ms"
        case maxAutoWakesPerHour = "max_auto_wakes_per_hour"
        case quietHours = "quiet_hours"
        case autoWakeBudgetUsdPerDay = "auto_wake_budget_usd_per_day"
        case autoWakeBudgetUsdPerTaskPerDay = "auto_wake_budget_usd_per_task_per_day"
        case autoWakeMaxTurns = "auto_wake_max_turns"
        case autoWakeRestrictedMode = "auto_wake_restricted_mode"
        case unattendedIdleMinutes = "unattended_idle_minutes"
        case blockSecretDirectoryAccess = "block_secret_directory_access"
        case sandboxEnabled = "sandbox_enabled"
        case sandboxDisabledProjects = "sandbox_disabled_projects"
        case sandboxExtraWritablePaths = "sandbox_extra_writable_paths"
        case sandboxProtectSsh = "sandbox_protect_ssh"
        case defaultOpenerId = "default_opener_id"
        case openers
    }

    public init(
        schemaVersion: Int = PiTaskConfig.currentSchemaVersion,
        piBinaryPath: String = "pi",
        subtaskDispatchMode: SubtaskDispatchMode = .confirm,
        defaultWakePolicy: WakePolicy = .onAttention,
        wakeDebounceMs: Int = 3000,
        maxAutoWakesPerHour: Int = 20,
        quietHours: String = "",
        autoWakeBudgetUsdPerDay: Double = 5.0,
        autoWakeBudgetUsdPerTaskPerDay: Double = 2.0,
        autoWakeMaxTurns: Int = 30,
        autoWakeRestrictedMode: Bool = true,
        unattendedIdleMinutes: Int = 10,
        blockSecretDirectoryAccess: Bool = true,
        sandboxEnabled: Bool = true,
        sandboxDisabledProjects: [String] = [],
        sandboxExtraWritablePaths: [String] = [],
        sandboxProtectSsh: Bool = true,
        defaultOpenerId: String = "zed",
        openers: [OpenerDefinition] = PiTaskConfig.defaultOpeners
    ) {
        self.schemaVersion = schemaVersion
        self.piBinaryPath = piBinaryPath
        self.subtaskDispatchMode = subtaskDispatchMode
        self.defaultWakePolicy = defaultWakePolicy
        self.wakeDebounceMs = wakeDebounceMs
        self.maxAutoWakesPerHour = maxAutoWakesPerHour
        self.quietHours = quietHours
        self.autoWakeBudgetUsdPerDay = autoWakeBudgetUsdPerDay
        self.autoWakeBudgetUsdPerTaskPerDay = autoWakeBudgetUsdPerTaskPerDay
        self.autoWakeMaxTurns = autoWakeMaxTurns
        self.autoWakeRestrictedMode = autoWakeRestrictedMode
        self.unattendedIdleMinutes = unattendedIdleMinutes
        self.blockSecretDirectoryAccess = blockSecretDirectoryAccess
        self.sandboxEnabled = sandboxEnabled
        self.sandboxDisabledProjects = sandboxDisabledProjects
        self.sandboxExtraWritablePaths = sandboxExtraWritablePaths
        self.sandboxProtectSsh = sandboxProtectSsh
        self.defaultOpenerId = defaultOpenerId
        self.openers = openers
    }

    public func resolveSandboxMode(projectId: String, restricted: Bool = false) -> SandboxMode {
        guard sandboxEnabled else { return .disabled }
        if !projectId.isEmpty, sandboxDisabledProjects.contains(projectId) {
            return .disabled
        }
        return restricted ? .restricted : .interactive
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        schemaVersion = (try? c.decode(Int.self, forKey: .schemaVersion)) ?? Self.currentSchemaVersion
        piBinaryPath = (try? c.decode(String.self, forKey: .piBinaryPath)) ?? "pi"
        subtaskDispatchMode = (try? c.decode(SubtaskDispatchMode.self, forKey: .subtaskDispatchMode)) ?? .confirm
        defaultWakePolicy = (try? c.decode(WakePolicy.self, forKey: .defaultWakePolicy)) ?? .onAttention
        wakeDebounceMs = (try? c.decode(Int.self, forKey: .wakeDebounceMs)) ?? 3000
        maxAutoWakesPerHour = (try? c.decode(Int.self, forKey: .maxAutoWakesPerHour)) ?? 20
        quietHours = (try? c.decode(String.self, forKey: .quietHours)) ?? ""
        autoWakeBudgetUsdPerDay = (try? c.decode(Double.self, forKey: .autoWakeBudgetUsdPerDay)) ?? 5.0
        autoWakeBudgetUsdPerTaskPerDay = (try? c.decode(Double.self, forKey: .autoWakeBudgetUsdPerTaskPerDay)) ?? 2.0
        autoWakeMaxTurns = (try? c.decode(Int.self, forKey: .autoWakeMaxTurns)) ?? 30
        autoWakeRestrictedMode = (try? c.decode(Bool.self, forKey: .autoWakeRestrictedMode)) ?? true
        unattendedIdleMinutes = (try? c.decode(Int.self, forKey: .unattendedIdleMinutes)) ?? 10
        blockSecretDirectoryAccess = (try? c.decode(Bool.self, forKey: .blockSecretDirectoryAccess)) ?? true
        sandboxEnabled = (try? c.decode(Bool.self, forKey: .sandboxEnabled)) ?? true
        sandboxDisabledProjects = (try? c.decode([String].self, forKey: .sandboxDisabledProjects)) ?? []
        sandboxExtraWritablePaths = (try? c.decode([String].self, forKey: .sandboxExtraWritablePaths)) ?? []
        sandboxProtectSsh = (try? c.decode(Bool.self, forKey: .sandboxProtectSsh)) ?? true
        defaultOpenerId = (try? c.decode(String.self, forKey: .defaultOpenerId)) ?? "zed"
        openers = (try? c.decode([OpenerDefinition].self, forKey: .openers)) ?? Self.defaultOpeners
    }

    public static let defaultOpeners: [OpenerDefinition] = [
        OpenerDefinition(id: "zed", name: "Zed", command: "zed", args: ["{{path}}"]),
        OpenerDefinition(id: "vscode", name: "VS Code", command: "code", args: ["{{path}}"]),
        OpenerDefinition(id: "cursor", name: "Cursor", command: "cursor", args: ["{{path}}"]),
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
