import Darwin
import Foundation
import Observation

/// `hooks/remote-reply.json` specifies a trusted executable (absolute path) and optional `args`.
/// The executable stays in the foreground. It must stop its workers when stdin closes or it receives SIGTERM.
/// Its private stdio uses UTF-8 JSON lines: stdout sends `{ "event": "ready" }` when connected,
/// then action requests with a correlation `id` (max 128 bytes). Each line is limited to 64 KiB.
/// Stdin returns `{ "id": ..., "status": ... }`.
/// `accepted` means queued in the app, not that the runtime completed the action. No public socket is involved.
public struct RemoteReplyBridgeConfiguration: Decodable, Sendable {
    public let executable: String
    public let args: [String]?
}

public enum RemoteReplyBridgeStatus: Equatable, Sendable {
    case disabled, unconfigured, starting, connected, stopping
    case invalidConfiguration, launchFailed, connectionFailed, exited(Int32)
}

public enum RemoteReplyAction: Equatable, Sendable {
    public enum SendMode: String, Sendable { case auto, prompt, steer, followUp = "follow_up" }
    case send(taskId: String, message: String, mode: SendMode)
    case abort(taskId: String)
    case respond(taskId: String, requestId: String, approved: Bool)

    /// The shared socket is a local notification bus, not a control channel.
    public static func isRemoteEvent(_ event: String) -> Bool { event.hasPrefix("remote.") }

    public static func permitsConfirmation(
        approvalsEnabled: Bool, requestId: String, pending: [ExtensionUIRequest]
    ) -> Bool {
        approvalsEnabled && pending.contains { $0.id == requestId && $0.method == "confirm" }
    }
}

public enum RemoteReplyResult: String, Codable, Sendable {
    case accepted, invalid, unavailable, forbidden
}

private struct RemoteReplyRequest: Decodable {
    let event: String
    let id: String?
    let taskId: String?
    let message: String?
    let mode: String?
    let requestId: String?
    let approved: Bool?
    let value: String?

    enum CodingKeys: String, CodingKey {
        case event, id, message, mode, approved, value
        case taskId = "task_id"
        case requestId = "request_id"
    }

    var action: RemoteReplyAction? {
        guard let taskId, !taskId.isEmpty else { return nil }
        switch event {
        case "remote.task_send":
            guard let message, !message.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                  let mode = RemoteReplyAction.SendMode(rawValue: mode ?? "auto") else { return nil }
            return .send(taskId: taskId, message: message, mode: mode)
        case "remote.task_abort":
            return .abort(taskId: taskId)
        case "remote.ui_respond":
            guard let requestId, !requestId.isEmpty, let approved, value == nil else { return nil }
            return .respond(taskId: taskId, requestId: requestId, approved: approved)
        default:
            return nil
        }
    }
}

@MainActor
@Observable
public final class RemoteReplyBridge {
    public private(set) var status: RemoteReplyBridgeStatus = .disabled
    public private(set) var enabled = false
    public private(set) var approvalsEnabled = false
    public let configurationURL: URL

    @ObservationIgnored private var process: Process?
    @ObservationIgnored private var channel: DispatchSourceRead?
    @ObservationIgnored private var channelFD: Int32 = -1
    @ObservationIgnored private var buffer = Data()
    @ObservationIgnored private var timeout: Task<Void, Never>?
    @ObservationIgnored private var forceStop: Task<Void, Never>?
    @ObservationIgnored private var nextStatus: RemoteReplyBridgeStatus?
    @ObservationIgnored private var restartAfterStop = false
    @ObservationIgnored private var shuttingDown = false
    @ObservationIgnored private let environmentOverrides: [String: String]
    @ObservationIgnored private let onAction: @MainActor (RemoteReplyAction) -> RemoteReplyResult

    public init(
        configurationURL: URL,
        environmentOverrides: [String: String] = [:],
        onAction: @escaping @MainActor (RemoteReplyAction) -> RemoteReplyResult
    ) {
        self.configurationURL = configurationURL
        self.environmentOverrides = environmentOverrides
        self.onAction = onAction
    }

    public func setEnabled(_ value: Bool) {
        guard enabled != value, !value || !shuttingDown else { return }
        enabled = value
        if value {
            reconnect()
        } else {
            restartAfterStop = false
            stop(then: .disabled)
        }
    }

    public func setApprovalsEnabled(_ value: Bool) { approvalsEnabled = value }

    public func reconnect() {
        guard enabled else { return }
        if process != nil {
            restartAfterStop = true
            stop(then: .connectionFailed)
        } else {
            launch()
        }
    }

    /// Called before replying to AppKit's deferred quit. Do not persist the temporary shutdown state.
    public func shutdown() async {
        shuttingDown = true
        setEnabled(false)
        let deadline = ContinuousClock.now + .seconds(2)
        while process != nil && !Task.isCancelled && ContinuousClock.now < deadline {
            try? await Task.sleep(for: .milliseconds(25))
        }
        if let process, process.isRunning {
            kill(process.processIdentifier, SIGKILL)
        }
    }

    private func launch() {
        let config: RemoteReplyBridgeConfiguration
        do {
            let data = try Data(contentsOf: configurationURL)
            config = try JSONDecoder().decode(RemoteReplyBridgeConfiguration.self, from: data)
            guard config.executable.hasPrefix("/"), !config.executable.utf8.contains(0),
                  FileManager.default.isExecutableFile(atPath: config.executable),
                  let info = try? FileManager.default.attributesOfItem(atPath: URL(fileURLWithPath: config.executable).resolvingSymlinksInPath().path),
                  info[.type] as? FileAttributeType == .typeRegular,
                  !(config.args ?? []).contains(where: { $0.utf8.contains(0) }) else {
                status = .invalidConfiguration
                return
            }
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile {
            status = .unconfigured
            return
        } catch {
            status = .invalidConfiguration
            return
        }

        // A socketpair is private to this launch; SO_NOSIGPIPE protects the app if the child exits
        // while it is receiving a reply. Both original descriptors are closed across exec.
        var pair = [Int32](repeating: -1, count: 2)
        guard socketpair(AF_UNIX, SOCK_STREAM, 0, &pair) == 0 else {
            status = .launchFailed
            return
        }
        let fd = pair[0]
        let child = FileHandle(fileDescriptor: pair[1], closeOnDealloc: true)
        var one: Int32 = 1
        guard fcntl(fd, F_SETFD, FD_CLOEXEC) == 0,
              fcntl(pair[1], F_SETFD, FD_CLOEXEC) == 0,
              fcntl(fd, F_SETFL, O_NONBLOCK) == 0,
              setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &one, socklen_t(MemoryLayout<Int32>.size)) == 0 else {
            close(fd)
            status = .launchFailed
            return
        }

        let process = Process()
        let executable = URL(fileURLWithPath: config.executable)
        process.executableURL = executable
        process.arguments = config.args ?? []
        process.currentDirectoryURL = configurationURL.deletingLastPathComponent()
        // Finder does not inherit the user's shell PATH. Child CLI wrappers may
        // use /usr/bin/env to locate the same interpreter as the bridge.
        process.environment = ShellEnvironmentResolver.shared.childEnvironment(
            overrides: environmentOverrides,
            additionalPathDirs: [executable.deletingLastPathComponent().path]
        )
        process.standardInput = child
        process.standardOutput = child
        process.standardError = FileHandle.nullDevice
        process.terminationHandler = { [weak self] process in
            Task { @MainActor in self?.didExit(process) }
        }
        do {
            try process.run()
        } catch {
            close(fd)
            status = .launchFailed
            return
        }
        try? child.close()
        self.process = process
        status = .starting
        channelFD = fd
        let source = DispatchSource.makeReadSource(fileDescriptor: fd, queue: .main)
        source.setEventHandler { [weak self] in
            MainActor.assumeIsolated { self?.receive(from: fd) }
        }
        source.setCancelHandler { close(fd) }
        channel = source
        source.resume()
        timeout = Task { [weak self] in
            try? await Task.sleep(for: .seconds(30))
            guard !Task.isCancelled, self?.status == .starting else { return }
            self?.stop(then: .connectionFailed)
        }
    }

    private func receive(from fd: Int32) {
        guard fd == channelFD, enabled, process?.isRunning == true else { return }
        var chunk = [UInt8](repeating: 0, count: 4096)
        let count = recv(fd, &chunk, chunk.count, 0)
        if count < 0, errno == EAGAIN || errno == EINTR { return }
        guard count > 0 else {
            // A normal exit can close stdio before the termination handler gets scheduled.
            closeChannel()
            status = .connectionFailed
            timeout = Task { [weak self] in
                try? await Task.sleep(for: .milliseconds(100))
                guard !Task.isCancelled else { return }
                self?.stop(then: .connectionFailed)
            }
            return
        }
        buffer.append(contentsOf: chunk.prefix(count))
        while let end = buffer.firstIndex(of: 0x0A) {
            let data = buffer.prefix(upTo: end)
            guard data.count <= 65_536 else {
                stop(then: .connectionFailed)
                return
            }
            buffer.removeSubrange(...end)
            guard let request = try? JSONDecoder().decode(RemoteReplyRequest.self, from: data) else { continue }
            if request.event == "ready", status == .starting, request.id == nil {
                timeout?.cancel()
                status = .connected
                continue
            }
            guard let id = request.id, !id.isEmpty, id.utf8.count <= 128 else { continue }
            let result: RemoteReplyResult
            if status != .connected {
                result = .unavailable
            } else if let action = request.action {
                if case .respond = action, !approvalsEnabled {
                    result = .forbidden
                } else {
                    result = onAction(action)
                }
            } else {
                result = .invalid
            }
            guard channelFD == fd else { return }
            struct Reply: Encodable { let id: String; let status: RemoteReplyResult }
            guard var reply = try? JSONEncoder().encode(Reply(id: id, status: result)) else { continue }
            reply.append(0x0A)
            let written = reply.withUnsafeBytes { send(fd, $0.baseAddress, $0.count, 0) }
            guard written == reply.count else {
                stop(then: .connectionFailed)
                return
            }
        }
        if buffer.count > 65_536 { stop(then: .connectionFailed) }
    }

    private func closeChannel() {
        timeout?.cancel()
        timeout = nil
        buffer.removeAll()
        if channelFD >= 0 { Darwin.shutdown(channelFD, SHUT_RDWR) }
        channelFD = -1
        channel?.cancel()
        channel = nil
    }

    private func stop(then finalStatus: RemoteReplyBridgeStatus) {
        guard let process else {
            status = finalStatus
            return
        }
        nextStatus = finalStatus
        guard status != .stopping else { return }
        status = .stopping
        closeChannel()
        if process.isRunning { process.terminate() }
        forceStop = Task {
            try? await Task.sleep(for: .milliseconds(1500))
            guard !Task.isCancelled, process.isRunning else { return }
            kill(process.processIdentifier, SIGKILL)
        }
    }

    private func didExit(_ process: Process) {
        guard self.process === process else { return }
        closeChannel()
        forceStop?.cancel()
        self.process = nil
        status = nextStatus ?? .exited(process.terminationStatus)
        nextStatus = nil
        if restartAfterStop && enabled {
            restartAfterStop = false
            launch()
        }
    }
}
