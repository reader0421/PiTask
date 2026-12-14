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
            Task.detached(priority: .utility) { [self] in
                guard rule.remoteNotification != true || remoteNotificationsEnabled else { return }
                Self.runHook(rule: rule, stdinData: stdinData, logDir: logDir)
            }
        }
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
                    Self.runHook(rule: rule, stdinData: stdinData, logDir: logDir)
                }
            }
        }
        return matching.count
    }

    private static func runHook(rule: HookRule, stdinData: Data, logDir: URL) {
        guard let bin = ShellEnvironmentResolver.shared.resolveExecutable(rule.command) else {
            return
        }
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: bin)
        proc.arguments = rule.args
        proc.environment = ShellEnvironmentResolver.shared.childEnvironment()

        let inPipe = Pipe()
        let outPipe = Pipe()
        let errPipe = Pipe()
        proc.standardInput = inPipe
        proc.standardOutput = outPipe
        proc.standardError = errPipe

        do {
            try proc.run()
            try? inPipe.fileHandleForWriting.write(contentsOf: stdinData)
            try? inPipe.fileHandleForWriting.close()
        } catch {
            return
        }

        let timeout = TimeInterval(max(1, rule.timeoutSeconds))
        let deadline = Date().addingTimeInterval(timeout)
        while proc.isRunning && Date() < deadline {
            Thread.sleep(forTimeInterval: 0.02)
        }
        if proc.isRunning {
            proc.terminate()
        }

        let outData = outPipe.fileHandleForReading.readDataToEndOfFile()
        let errData = errPipe.fileHandleForReading.readDataToEndOfFile()
        if !outData.isEmpty || !errData.isEmpty || proc.terminationStatus != 0 {
            try? FileManager.default.createDirectory(at: logDir, withIntermediateDirectories: true)
            let logFile = logDir.appendingPathComponent("\(rule.id).log")
            let entry = "[\(ISO8601Clock.nowString())] exit=\(proc.terminationStatus) out=\(String(data: outData, encoding: .utf8) ?? "") err=\(String(data: errData, encoding: .utf8) ?? "")\n"
            if let existing = try? Data(contentsOf: logFile) {
                var merged = existing
                merged.append(Data(entry.utf8))
                try? merged.write(to: logFile, options: .atomic)
            } else {
                try? Data(entry.utf8).write(to: logFile, options: .atomic)
            }
        }
    }
}
