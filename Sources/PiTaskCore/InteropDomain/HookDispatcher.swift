import Darwin
import Foundation
import Synchronization

public struct HookRule: Codable, Sendable, Equatable, Identifiable {
    public var id: String
    public var events: [String]
    public var command: String
    public var args: [String]
    public var timeoutSeconds: Int
    public var enabled: Bool
    public var remoteNotification: Bool?

    enum CodingKeys: String, CodingKey {
        case id
        case events
        case command
        case args
        case timeoutSeconds = "timeout_seconds"
        case enabled
        case remoteNotification = "remote_notification"
    }

    public init(
        id: String,
        events: [String],
        command: String,
        args: [String] = [],
        timeoutSeconds: Int = 10,
        enabled: Bool = true,
        remoteNotification: Bool? = nil
    ) {
        self.id = id
        self.events = events
        self.command = command
        self.args = args
        self.timeoutSeconds = timeoutSeconds
        self.enabled = enabled
        self.remoteNotification = remoteNotification
    }
}

public struct HooksConfigFile: Codable, Sendable, Equatable {
    public var hooks: [HookRule]

    public init(hooks: [HookRule] = []) {
        self.hooks = hooks
    }
}

public struct HookEventPayload: Codable, Sendable, Equatable {
    public var event: String
    public var timestamp: String
    public var projectId: String
    public var taskId: String
    public var payload: [String: JSONValue]

    enum CodingKeys: String, CodingKey {
        case event
        case timestamp
        case projectId = "project_id"
        case taskId = "task_id"
        case payload
    }
}

/// Non-blocking lifecycle Hook dispatcher reading `<PiTaskData>/hooks/hooks.json`.
public final class HookDispatcher: Sendable {
    public let paths: PiTaskPaths

    private struct RunningHooks: Sendable {
        var closed = false
        var tasks = [UUID: Task<Void, Never>]()
    }

    private let running = Mutex(RunningHooks())
    private let notificationGate: Mutex<Bool>
    public var remoteNotificationsEnabled: Bool {
        get { notificationGate.withLock { $0 } }
        set { notificationGate.withLock { $0 = newValue } }
    }

    public init(paths: PiTaskPaths, remoteNotificationsEnabled: Bool = false) {
        self.paths = paths
        self.notificationGate = Mutex(remoteNotificationsEnabled)
    }

    public func loadRules() -> [HookRule] {
        guard FileManager.default.fileExists(atPath: paths.hooksFile.path),
              let cfg = try? CanonicalJSON.decode(HooksConfigFile.self, from: paths.hooksFile)
        else {
            return []
        }
        return cfg.hooks.filter { $0.enabled && ($0.remoteNotification != true || remoteNotificationsEnabled) }
    }

    private func notificationPayload(_ payload: [String: JSONValue]) -> [String: JSONValue] {
        var result = payload
        result["remote_notifications_enabled"] = .bool(remoteNotificationsEnabled)
        return result
    }

    /// Asynchronously dispatches matching hooks without blocking the caller.
    public func dispatch(
        event: String,
        projectId: String = "",
        taskId: String = "",
        payload: [String: JSONValue] = [:]
    ) {
        let matching = loadRules().filter { $0.events.contains(event) || $0.events.contains("*") }
        guard !matching.isEmpty else { return }

        let envelope = HookEventPayload(
            event: event,
            timestamp: ISO8601Clock.nowString(),
            projectId: projectId,
            taskId: taskId,
            payload: notificationPayload(payload)
        )
        guard let line = try? CanonicalJSON.encodeCompact(envelope) + "\n" else { return }
        let stdinData = Data(line.utf8)

        for rule in matching {
            let logDir = paths.hookLogsDir
            let id = UUID()
            running.withLock { state in
                guard !state.closed else { return }
                state.tasks[id] = Task.detached(priority: .utility) { [self] in
                    defer { running.withLock { $0.tasks[id] = nil } }
                    guard !Task.isCancelled, rule.remoteNotification != true || remoteNotificationsEnabled else { return }
                    await Self.runHook(rule: rule, stdinData: stdinData, logDir: logDir)
                }
            }
        }
    }

    public func shutdown() async {
        let tasks = running.withLock { state in
            state.closed = true
            return Array(state.tasks.values)
        }
        for task in tasks { task.cancel() }
        for task in tasks { await task.value }
    }

    /// Synchronous helper for deterministic testing.
    public func dispatchAndWait(
        event: String,
        projectId: String = "",
        taskId: String = "",
        payload: [String: JSONValue] = [:]
    ) async -> Int {
        let matching = loadRules().filter { $0.events.contains(event) || $0.events.contains("*") }
        guard !matching.isEmpty else { return 0 }

        let envelope = HookEventPayload(
            event: event,
            timestamp: ISO8601Clock.nowString(),
            projectId: projectId,
            taskId: taskId,
            payload: notificationPayload(payload)
        )
        guard let line = try? CanonicalJSON.encodeCompact(envelope) + "\n" else { return 0 }
        let stdinData = Data(line.utf8)
        let logDir = paths.hookLogsDir

        await withTaskGroup(of: Void.self) { group in
            for rule in matching {
                group.addTask {
                    await Self.runHook(rule: rule, stdinData: stdinData, logDir: logDir)
                }
            }
        }
        return matching.count
    }

    private static let logWrites = Mutex(())

    private static func runHook(rule: HookRule, stdinData: Data, logDir: URL) async {
        guard let bin = ShellEnvironmentResolver.shared.resolveExecutable(rule.command) else { return }
        let process = TimedProcess(executable: bin, arguments: rule.args,
                                   environment: ShellEnvironmentResolver.shared.childEnvironment(),
                                   input: stdinData, timeout: TimeInterval(max(1, rule.timeoutSeconds)))
        guard let result = try? await process.runLogged(),
              !result.stdout.preview.isEmpty || !result.stderr.preview.isEmpty || result.exitCode != 0,
              !rule.id.isEmpty, !rule.id.contains("/"), !rule.id.contains("\0") else { return }
        try? FileManager.default.createDirectory(at: logDir, withIntermediateDirectories: true)
        let url = logDir.appendingPathComponent("\(rule.id).log")
        let fd = open(url.path, O_WRONLY | O_APPEND | O_CREAT | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK, 0o600)
        guard fd >= 0 else { return }
        let file = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        defer { try? file.close() }
        let header = "[\(ISO8601Clock.nowString())] exit=\(result.exitCode) out="
        logWrites.withLock { _ in
            try? result.write(to: file, header: header, separator: " err=")
        }
    }
}
