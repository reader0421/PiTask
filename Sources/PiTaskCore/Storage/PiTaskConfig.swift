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

    /// Returns whether this opener's target macOS app bundle or CLI binary is actually installed on disk.
    public func isAvailableOnCurrentMac() -> Bool {
        if command == "open" || command == "/usr/bin/open" {
            if let aIdx = args.firstIndex(of: "-a"), aIdx + 1 < args.count {
                let appName = args[aIdx + 1]
                return Self.appBundleExists(named: appName)
            }
            return true
        }
        return ShellEnvironmentResolver.shared.resolveExecutable(command) != nil
    }

    public static func appBundleExists(named appName: String) -> Bool {
        let fm = FileManager.default
        let bundleName = appName.hasSuffix(".app") ? appName : "\(appName).app"
        let home = fm.homeDirectoryForCurrentUser.path
        let candidates = [
            "/Applications/\(bundleName)",
            "\(home)/Applications/\(bundleName)",
            "/System/Applications/\(bundleName)",
            "/System/Applications/Utilities/\(bundleName)",
        ]
        return candidates.contains { fm.fileExists(atPath: $0) }
    }
}

/// Official permission modes exposed by Antigravity `agy acp` via `configOptions` (`id: "mode"`).
public enum ACPPermissionMode: String, Codable, CaseIterable, Sendable {
    case auto = "auto"
    case acceptEdits = "accept-edits"
    case defaultAsk = "default"
    case plan = "plan"

    public var shortTitleZh: String {
        switch self {
        case .auto: return "智能自动"
        case .acceptEdits: return "自动改码"
        case .defaultAsk: return "逐步询问"
        case .plan: return "仅规划"
        }
    }

    public var shortTitleEn: String {
        switch self {
        case .auto: return "Auto"
        case .acceptEdits: return "Accept Edits"
        case .defaultAsk: return "Ask"
        case .plan: return "Plan"
        }
    }

    public var descriptionZh: String {
        switch self {
        case .auto: return "智能自动 (Auto · 放行工作区编辑与安全命令，仅高危确认)"
        case .acceptEdits: return "自动改码 (Accept Edits · 自动放行文件修改，命令仍确认)"
        case .defaultAsk: return "逐步询问 (Default · 按官方规则每次编辑/命令均询问)"
        case .plan: return "仅规划 (Plan · 只读调研并制定计划，不执行修改)"
        }
    }

    public var descriptionEn: String {
        switch self {
        case .auto: return "Auto (Approve edits and safe commands; ask on risky actions)"
        case .acceptEdits: return "Accept Edits (Approve edits in workspace; ask on commands)"
        case .defaultAsk: return "Default (Ask before edits and commands)"
        case .plan: return "Plan (Plan carefully without executing edits)"
        }
    }
}

/// Global non-sensitive configuration stored at `<PiTaskData>/pitask.json`.
public struct PiTaskConfig: Codable, Sendable, Equatable {
    public static let currentSchemaVersion = 1

    public var schemaVersion: Int
    public var piBinaryPath: String
    public var agyBinaryPath: String
    public var agyAutoApprovePermissions: Bool
    public var agyDefaultMode: ACPPermissionMode
    public var codexBinaryPath: String
    public var codexAutoApprovePermissions: Bool
    public var codexDefaultMode: ACPPermissionMode
    /// User-configured command prefixes auto-approved in `ACPPermissionMode.auto` across Codex & ACP.
    public var autoApproveCommandPrefixes: [String]
    public var subtaskDispatchMode: SubtaskDispatchMode
    public var defaultWakePolicy: WakePolicy
    public var wakeDebounceMs: Int
    public var maxAutoWakesPerHour: Int
    /// Cooldown for repeated alert/scheduler inbox refs after acknowledgement (0 disables).
    public var inboxRefCooldownSeconds: Int
    public var quietHours: String
    public var autoWakeBudgetUsdPerDay: Double
    public var autoWakeBudgetUsdPerTaskPerDay: Double
    public var autoWakeMaxTurns: Int
    public var autoWakeRestrictedMode: Bool
    public var autoWakeAllowedBashPrefixes: [String]
    public var blockSecretDirectoryAccess: Bool
    public var systemNotificationsEnabled: Bool
    public var defaultOpenerId: String
    public var defaultTerminalOpenerId: String
    public var openers: [OpenerDefinition]

    enum CodingKeys: String, CodingKey {
        case schemaVersion = "schema_version"
        case piBinaryPath = "pi_binary_path"
        case agyBinaryPath = "agy_binary_path"
        case agyAutoApprovePermissions = "agy_auto_approve_permissions"
        case agyDefaultMode = "agy_default_mode"
        case codexBinaryPath = "codex_binary_path"
        case codexAutoApprovePermissions = "codex_auto_approve_permissions"
        case codexDefaultMode = "codex_default_mode"
        case autoApproveCommandPrefixes = "auto_approve_command_prefixes"
        case subtaskDispatchMode = "subtask_dispatch_mode"
        case defaultWakePolicy = "default_wake_policy"
        case wakeDebounceMs = "wake_debounce_ms"
        case maxAutoWakesPerHour = "max_auto_wakes_per_hour"
        case inboxRefCooldownSeconds = "inbox_ref_cooldown_seconds"
        case quietHours = "quiet_hours"
        case autoWakeBudgetUsdPerDay = "auto_wake_budget_usd_per_day"
        case autoWakeBudgetUsdPerTaskPerDay = "auto_wake_budget_usd_per_task_per_day"
        case autoWakeMaxTurns = "auto_wake_max_turns"
        case autoWakeRestrictedMode = "auto_wake_restricted_mode"
        case autoWakeAllowedBashPrefixes = "auto_wake_allowed_bash_prefixes"
        case blockSecretDirectoryAccess = "block_secret_directory_access"
        case systemNotificationsEnabled = "system_notifications_enabled"
        case defaultOpenerId = "default_opener_id"
        case defaultTerminalOpenerId = "default_terminal_opener_id"
        case openers
    }

    public init(
        schemaVersion: Int = PiTaskConfig.currentSchemaVersion,
        piBinaryPath: String = "pi",
        agyBinaryPath: String = "agy",
        agyAutoApprovePermissions: Bool = false,
        agyDefaultMode: ACPPermissionMode = .auto,
        codexBinaryPath: String = "codex",
        codexAutoApprovePermissions: Bool = false,
        codexDefaultMode: ACPPermissionMode = .auto,
        autoApproveCommandPrefixes: [String] = [],
        subtaskDispatchMode: SubtaskDispatchMode = .confirm,
        defaultWakePolicy: WakePolicy = .onAttention,
        wakeDebounceMs: Int = 3000,
        maxAutoWakesPerHour: Int = 20,
        inboxRefCooldownSeconds: Int = 3600,
        quietHours: String = "",
        autoWakeBudgetUsdPerDay: Double = 5.0,
        autoWakeBudgetUsdPerTaskPerDay: Double = 2.0,
        autoWakeMaxTurns: Int = 30,
        autoWakeRestrictedMode: Bool = true,
        autoWakeAllowedBashPrefixes: [String] = [],
        blockSecretDirectoryAccess: Bool = true,
        systemNotificationsEnabled: Bool = true,
        defaultOpenerId: String? = nil,
        defaultTerminalOpenerId: String? = nil,
        openers: [OpenerDefinition]? = nil
    ) {
        let resolvedOpeners = openers ?? Self.detectInstalledOpeners()
        self.schemaVersion = schemaVersion
        self.piBinaryPath = piBinaryPath
        self.agyBinaryPath = agyBinaryPath
        self.agyAutoApprovePermissions = agyAutoApprovePermissions
        self.agyDefaultMode = agyDefaultMode
        self.codexBinaryPath = codexBinaryPath
        self.codexAutoApprovePermissions = codexAutoApprovePermissions
        self.codexDefaultMode = codexDefaultMode
        self.autoApproveCommandPrefixes = CommandWhitelistApprovalPolicy.normalizePrefixes(autoApproveCommandPrefixes)
        self.subtaskDispatchMode = subtaskDispatchMode
        self.defaultWakePolicy = defaultWakePolicy
        self.wakeDebounceMs = wakeDebounceMs
        self.maxAutoWakesPerHour = maxAutoWakesPerHour
        self.inboxRefCooldownSeconds = max(0, inboxRefCooldownSeconds)
        self.quietHours = quietHours
        self.autoWakeBudgetUsdPerDay = autoWakeBudgetUsdPerDay
        self.autoWakeBudgetUsdPerTaskPerDay = autoWakeBudgetUsdPerTaskPerDay
        self.autoWakeMaxTurns = autoWakeMaxTurns
        self.autoWakeRestrictedMode = autoWakeRestrictedMode
        self.autoWakeAllowedBashPrefixes = autoWakeAllowedBashPrefixes
        self.blockSecretDirectoryAccess = blockSecretDirectoryAccess
        self.systemNotificationsEnabled = systemNotificationsEnabled
        self.openers = resolvedOpeners
        self.defaultOpenerId = defaultOpenerId
            ?? resolvedOpeners.first(where: { $0.mode == .gui })?.id
            ?? resolvedOpeners.first?.id
            ?? "finder"
        self.defaultTerminalOpenerId = defaultTerminalOpenerId
            ?? resolvedOpeners.first(where: { $0.mode == .terminal })?.id
            ?? "terminal"
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        schemaVersion = (try? c.decode(Int.self, forKey: .schemaVersion)) ?? Self.currentSchemaVersion
        piBinaryPath = (try? c.decode(String.self, forKey: .piBinaryPath)) ?? "pi"
        agyBinaryPath = (try? c.decode(String.self, forKey: .agyBinaryPath)) ?? "agy"
        agyAutoApprovePermissions = (try? c.decode(Bool.self, forKey: .agyAutoApprovePermissions)) ?? false
        agyDefaultMode = (try? c.decode(ACPPermissionMode.self, forKey: .agyDefaultMode)) ?? .auto
        codexBinaryPath = (try? c.decode(String.self, forKey: .codexBinaryPath)) ?? "codex"
        codexAutoApprovePermissions = (try? c.decode(Bool.self, forKey: .codexAutoApprovePermissions)) ?? false
        codexDefaultMode = (try? c.decode(ACPPermissionMode.self, forKey: .codexDefaultMode)) ?? .auto
        autoApproveCommandPrefixes = CommandWhitelistApprovalPolicy.normalizePrefixes(
            (try? c.decode([String].self, forKey: .autoApproveCommandPrefixes)) ?? []
        )
        subtaskDispatchMode = (try? c.decode(SubtaskDispatchMode.self, forKey: .subtaskDispatchMode)) ?? .confirm
        defaultWakePolicy = (try? c.decode(WakePolicy.self, forKey: .defaultWakePolicy)) ?? .onAttention
        wakeDebounceMs = (try? c.decode(Int.self, forKey: .wakeDebounceMs)) ?? 3000
        maxAutoWakesPerHour = (try? c.decode(Int.self, forKey: .maxAutoWakesPerHour)) ?? 20
        inboxRefCooldownSeconds = max(0, (try? c.decode(Int.self, forKey: .inboxRefCooldownSeconds)) ?? 3600)
        quietHours = (try? c.decode(String.self, forKey: .quietHours)) ?? ""
        autoWakeBudgetUsdPerDay = (try? c.decode(Double.self, forKey: .autoWakeBudgetUsdPerDay)) ?? 5.0
        autoWakeBudgetUsdPerTaskPerDay = (try? c.decode(Double.self, forKey: .autoWakeBudgetUsdPerTaskPerDay)) ?? 2.0
        autoWakeMaxTurns = (try? c.decode(Int.self, forKey: .autoWakeMaxTurns)) ?? 30
        autoWakeRestrictedMode = (try? c.decode(Bool.self, forKey: .autoWakeRestrictedMode)) ?? true
        autoWakeAllowedBashPrefixes = (try? c.decode([String].self, forKey: .autoWakeAllowedBashPrefixes)) ?? []
        blockSecretDirectoryAccess = (try? c.decode(Bool.self, forKey: .blockSecretDirectoryAccess)) ?? true
        systemNotificationsEnabled = (try? c.decode(Bool.self, forKey: .systemNotificationsEnabled)) ?? true
        let decodedOpeners = (try? c.decode([OpenerDefinition].self, forKey: .openers)) ?? Self.detectInstalledOpeners()
        openers = decodedOpeners
        let rawDefault = (try? c.decode(String.self, forKey: .defaultOpenerId))
        let rawTerminal = (try? c.decode(String.self, forKey: .defaultTerminalOpenerId))
        if let rawDefault, let matched = decodedOpeners.first(where: { $0.id == rawDefault }), matched.mode == .terminal, rawTerminal == nil {
            defaultTerminalOpenerId = rawDefault
            defaultOpenerId = decodedOpeners.first(where: { $0.mode == .gui })?.id ?? rawDefault
        } else {
            defaultOpenerId = rawDefault
                ?? decodedOpeners.first(where: { $0.mode == .gui })?.id
                ?? decodedOpeners.first?.id
                ?? "finder"
            defaultTerminalOpenerId = rawTerminal
                ?? decodedOpeners.first(where: { $0.mode == .terminal })?.id
                ?? "terminal"
        }
    }

    /// Known macOS editors & terminals launched via `open -a <App>` so CLI shims
    /// (e.g. Cursor overriding `/usr/local/bin/code`) never open the wrong app.
    private static let knownMacOpeners: [(id: String, name: String, appName: String, mode: OpenerMode)] = [
        ("vscode", "VS Code", "Visual Studio Code", .gui),
        ("cursor", "Cursor", "Cursor", .gui),
        ("zed", "Zed", "Zed", .gui),
        ("windsurf", "Windsurf", "Windsurf", .gui),
        ("trae", "Trae", "Trae", .gui),
        ("antigravity", "Antigravity", "Antigravity", .gui),
        ("phpstorm", "PhpStorm", "PhpStorm", .gui),
        ("webstorm", "WebStorm", "WebStorm", .gui),
        ("idea", "IntelliJ IDEA", "IntelliJ IDEA", .gui),
        ("pycharm", "PyCharm", "PyCharm", .gui),
        ("goland", "GoLand", "GoLand", .gui),
        ("xcode", "Xcode", "Xcode", .gui),
        ("sublime", "Sublime Text", "Sublime Text", .gui),
        ("iterm", "iTerm2", "iTerm", .terminal),
        ("ghostty", "Ghostty", "Ghostty", .terminal),
        ("terminal", "Terminal", "Terminal", .terminal),
    ]

    private static let builtInIds: Set<String> = Set(knownMacOpeners.map(\.id)).union(["finder"])

    /// Probes `/Applications` and `~/Applications` and returns only openers actually installed on this Mac.
    public static func detectInstalledOpeners() -> [OpenerDefinition] {
        var found: [OpenerDefinition] = []
        for spec in knownMacOpeners where OpenerDefinition.appBundleExists(named: spec.appName) {
            found.append(OpenerDefinition(
                id: spec.id,
                name: spec.name,
                mode: spec.mode,
                command: "open",
                args: ["-a", spec.appName, "{{path}}"]
            ))
        }
        found.append(OpenerDefinition(id: "finder", name: "Finder", mode: .gui, command: "open", args: ["{{path}}"]))
        return found
    }

    public static var defaultOpeners: [OpenerDefinition] {
        detectInstalledOpeners()
    }

    /// Reconciles configured openers against actually installed apps on this Mac:
    /// - Fixes legacy CLI-shim entries (`vscode -> code`, `cursor -> cursor`, `zed -> zed`) to `open -a <App>`
    /// - Drops uninstalled built-in entries (e.g. `zed` when Zed.app is not installed)
    /// - Adds newly detected installed editors while preserving any user-defined custom openers
    public mutating func reconcileInstalledOpeners() {
        let detected = Self.detectInstalledOpeners()
        let detectedById = Dictionary(uniqueKeysWithValues: detected.map { ($0.id, $0) })
        let customOpeners = openers.filter { !Self.builtInIds.contains($0.id) }

        var merged: [OpenerDefinition] = []
        var seen = Set<String>()

        // Keep existing order for installed built-ins, upgrading legacy CLI shims to `open -a`
        for item in openers {
            if let fresh = detectedById[item.id] {
                let isLegacyShim = (item.id == "vscode" && item.command == "code")
                    || (item.id == "cursor" && item.command == "cursor")
                    || (item.id == "zed" && item.command == "zed")
                merged.append(isLegacyShim ? fresh : item)
                seen.insert(item.id)
            } else if !Self.builtInIds.contains(item.id) {
                merged.append(item)
                seen.insert(item.id)
            }
        }
        for fresh in detected where !seen.contains(fresh.id) {
            merged.append(fresh)
            seen.insert(fresh.id)
        }
        for custom in customOpeners where !seen.contains(custom.id) {
            merged.append(custom)
            seen.insert(custom.id)
        }

        openers = merged
        if !openers.contains(where: { $0.id == defaultOpenerId && $0.mode == .gui && $0.isAvailableOnCurrentMac() }) {
            defaultOpenerId = openers.first(where: { $0.mode == .gui && $0.isAvailableOnCurrentMac() })?.id
                ?? openers.first(where: { $0.isAvailableOnCurrentMac() })?.id
                ?? "finder"
        }
        if !openers.contains(where: { $0.id == defaultTerminalOpenerId && $0.mode == .terminal && $0.isAvailableOnCurrentMac() }) {
            defaultTerminalOpenerId = openers.first(where: { $0.mode == .terminal && $0.isAvailableOnCurrentMac() })?.id
                ?? "terminal"
        }
    }

    public static func load(from paths: PiTaskPaths) throws -> PiTaskConfig {
        guard FileManager.default.fileExists(atPath: paths.configFile.path) else {
            return PiTaskConfig()
        }
        return try CanonicalJSON.decode(PiTaskConfig.self, from: paths.configFile)
    }

    public func save(to paths: PiTaskPaths) throws {
        try CanonicalJSON.atomicWrite(self, to: paths.configFile)
    }

    @discardableResult
    public static func appendAutoApproveCommandPrefix(_ prefix: String, in paths: PiTaskPaths) throws -> PiTaskConfig {
        var config = (try? load(from: paths)) ?? PiTaskConfig()
        config.autoApproveCommandPrefixes = CommandWhitelistApprovalPolicy.normalizePrefixes(
            config.autoApproveCommandPrefixes + [prefix]
        )
        try config.save(to: paths)
        return config
    }
}
