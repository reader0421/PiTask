import Darwin
import Foundation

public struct SecretExecIPCRequest: Codable, Sendable, Equatable {
    public var slotId: String
    public var taskId: String?
    public var sandboxMode: String
    public var command: [String]
    public var workingDirectory: String?
    public var envFileVar: String?
    public var jsonFileVar: String?
    public var yamlFileVar: String?
    public var fileVar: String?
    public var redactOutput: Bool

    enum CodingKeys: String, CodingKey {
        case slotId = "slot_id"
        case taskId = "task_id"
        case sandboxMode = "sandbox_mode"
        case command
        case workingDirectory = "working_directory"
        case envFileVar = "env_file_var"
        case jsonFileVar = "json_file_var"
        case yamlFileVar = "yaml_file_var"
        case fileVar = "file_var"
        case redactOutput = "redact_output"
    }

    public init(
        slotId: String,
        taskId: String? = nil,
        sandboxMode: String = "interactive",
        command: [String],
        workingDirectory: String? = nil,
        envFileVar: String? = nil,
        jsonFileVar: String? = nil,
        yamlFileVar: String? = nil,
        fileVar: String? = nil,
        redactOutput: Bool = true
    ) {
        self.slotId = slotId
        self.taskId = taskId
        self.sandboxMode = sandboxMode
        self.command = command
        self.workingDirectory = workingDirectory
        self.envFileVar = envFileVar
        self.jsonFileVar = jsonFileVar
        self.yamlFileVar = yamlFileVar
        self.fileVar = fileVar
        self.redactOutput = redactOutput
    }
}

public struct SecretExecIPCResponse: Codable, Sendable, Equatable {
    public var ok: Bool
    public var result: SecretExecResult?
    public var error: String?

    public init(ok: Bool, result: SecretExecResult? = nil, error: String? = nil) {
        self.ok = ok
        self.result = result
        self.error = error
    }
}

public struct IPCNotificationFrame: Codable, Sendable, Equatable {
    public var event: String
    public var taskId: String?
    public var slotId: String?
    public var timestamp: String
    public var secretExec: SecretExecIPCRequest?

    enum CodingKeys: String, CodingKey {
        case event
        case taskId = "task_id"
        case slotId = "slot_id"
        case timestamp
        case secretExec = "secret_exec"
    }

    public init(
        event: String,
        taskId: String? = nil,
        slotId: String? = nil,
        timestamp: String = ISO8601Clock.nowString(),
        secretExec: SecretExecIPCRequest? = nil
    ) {
        self.event = event
        self.taskId = taskId
        self.slotId = slotId
        self.timestamp = timestamp
        self.secretExec = secretExec
    }
}

/// Lightweight best-effort Unix Domain Socket client for CLI -> GUI instant refresh notifications.
public enum UnixSocketIPCClient {
    /// Sends a single newline-delimited JSON notification frame to `socketURL`.
    /// Silently no-ops if the GUI server is not running.
    public static func notify(
        socketURL: URL,
        event: String,
        taskId: String? = nil,
        slotId: String? = nil
    ) {
        let path = socketURL.path
        guard FileManager.default.fileExists(atPath: path) else { return }

        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { return }
        defer { close(fd) }

        var timeout = timeval(tv_sec: 0, tv_usec: 150_000)
        setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))

        var addr = sockaddr_un()
        addr.sun_family = sa_family_t(AF_UNIX)
        let maxPathLen = MemoryLayout.size(ofValue: addr.sun_path)
        let pathBytes = Array(path.utf8)
        guard pathBytes.count < maxPathLen else { return }
        withUnsafeMutableBytes(of: &addr.sun_path) { rawBuf in
            rawBuf.copyBytes(from: pathBytes)
            rawBuf[pathBytes.count] = 0
        }

        let addrLen = socklen_t(MemoryLayout<sockaddr_un>.size)
        let connectRes = withUnsafePointer(to: &addr) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sockPtr in
                connect(fd, sockPtr, addrLen)
            }
        }
        guard connectRes == 0 else { return }

        let frame = IPCNotificationFrame(event: event, taskId: taskId, slotId: slotId)
        guard let line = try? CanonicalJSON.encodeCompact(frame) + "\n" else { return }
        let bytes = Array(line.utf8)
        _ = bytes.withUnsafeBytes { buf in
            send(fd, buf.baseAddress, buf.count, 0)
        }
    }

    /// Delegates a `secret exec` invocation from inside a sandboxed CLI process to the unsandboxed `PiTask.app`
    /// over `pitask.sock` and waits for the redacted result. Never falls back to reading secret files directly.
    public static func requestSecretExec(
        socketURL: URL,
        request: SecretExecIPCRequest,
        timeoutSeconds: Int = 120
    ) throws -> SecretExecResult {
        let path = socketURL.path
        guard FileManager.default.fileExists(atPath: path) else {
            throw PiTaskError.notReady("PiTask.app is not running (missing \(path)). Sandboxed `pitask secret exec` requires PiTask.app to broker secret execution.")
        }

        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else {
            throw PiTaskError.ioError("Failed to create Unix socket for secret exec: errno=\(errno)")
        }
        defer { close(fd) }

        var sndTimeout = timeval(tv_sec: 5, tv_usec: 0)
        setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &sndTimeout, socklen_t(MemoryLayout<timeval>.size))
        var rcvTimeout = timeval(tv_sec: timeoutSeconds, tv_usec: 0)
        setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &rcvTimeout, socklen_t(MemoryLayout<timeval>.size))

        var addr = sockaddr_un()
        addr.sun_family = sa_family_t(AF_UNIX)
        let maxPathLen = MemoryLayout.size(ofValue: addr.sun_path)
        let pathBytes = Array(path.utf8)
        guard pathBytes.count < maxPathLen else {
            throw PiTaskError.ioError("Unix socket path exceeds max length: \(path)")
        }
        withUnsafeMutableBytes(of: &addr.sun_path) { rawBuf in
            rawBuf.copyBytes(from: pathBytes)
            rawBuf[pathBytes.count] = 0
        }

        let addrLen = socklen_t(MemoryLayout<sockaddr_un>.size)
        let connectRes = withUnsafePointer(to: &addr) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sockPtr in
                connect(fd, sockPtr, addrLen)
            }
        }
        guard connectRes == 0 else {
            throw PiTaskError.notReady("Unable to connect to PiTask.app IPC socket (errno=\(errno)). Ensure PiTask.app is running.")
        }

        let frame = IPCNotificationFrame(
            event: "secret.exec_request",
            taskId: request.taskId,
            slotId: request.slotId,
            secretExec: request
        )
        let line = try CanonicalJSON.encodeCompact(frame) + "\n"
        let bytes = Array(line.utf8)
        let sent = bytes.withUnsafeBytes { buf in
            send(fd, buf.baseAddress, buf.count, 0)
        }
        guard sent == bytes.count else {
            throw PiTaskError.ioError("Failed to send secret exec request to PiTask.app.")
        }
        shutdown(fd, SHUT_WR)

        var responseData = Data()
        var chunk = [UInt8](repeating: 0, count: 8192)
        while true {
            let n = read(fd, &chunk, chunk.count)
            if n <= 0 { break }
            responseData.append(contentsOf: chunk[0..<n])
            if responseData.count > 16 * 1024 * 1024 { break }
        }
        guard !responseData.isEmpty else {
            throw PiTaskError.ioError("Empty response from PiTask.app secret exec broker.")
        }
        let resp = try JSONDecoder().decode(SecretExecIPCResponse.self, from: responseData)
        if resp.ok, let result = resp.result {
            return result
        }
        throw PiTaskError.notReady(resp.error ?? "Delegated secret exec failed.")
    }
}

/// Background Unix Domain Socket listener running inside `PiTaskApp` to receive millisecond-level
/// mutation notifications from `pitask` CLI and `pitask-bridge.ts`, as well as sandboxed `secret.exec_request` calls.
public final class UnixSocketIPCServer: @unchecked Sendable {
    public let socketURL: URL
    private let onFrame: @Sendable (IPCNotificationFrame) -> Void
    private let onSecretExec: (@Sendable (SecretExecIPCRequest) -> SecretExecIPCResponse)?

    private let lock = NSLock()
    private var serverFD: Int32 = -1
    private var acceptQueue: DispatchQueue?
    private let workerQueue = DispatchQueue(label: "pitask.ipc.socket.worker", qos: .userInitiated, attributes: .concurrent)
    private var isRunning = false

    public init(
        socketURL: URL,
        onFrame: @escaping @Sendable (IPCNotificationFrame) -> Void,
        onSecretExec: (@Sendable (SecretExecIPCRequest) -> SecretExecIPCResponse)? = nil
    ) {
        self.socketURL = socketURL
        self.onFrame = onFrame
        self.onSecretExec = onSecretExec
    }

    deinit {
        stop()
    }

    public func start() throws {
        lock.lock()
        defer { lock.unlock() }
        guard !isRunning else { return }

        let parent = socketURL.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: parent, withIntermediateDirectories: true)

        let path = socketURL.path
        unlink(path)

        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else {
            throw PiTaskError.ioError("Failed to create Unix socket: errno=\(errno)")
        }

        var addr = sockaddr_un()
        addr.sun_family = sa_family_t(AF_UNIX)
        let maxPathLen = MemoryLayout.size(ofValue: addr.sun_path)
        let pathBytes = Array(path.utf8)
        guard pathBytes.count < maxPathLen else {
            close(fd)
            throw PiTaskError.ioError("Unix socket path exceeds max length: \(path)")
        }
        withUnsafeMutableBytes(of: &addr.sun_path) { rawBuf in
            rawBuf.copyBytes(from: pathBytes)
            rawBuf[pathBytes.count] = 0
        }

        let addrLen = socklen_t(MemoryLayout<sockaddr_un>.size)
        let bindRes = withUnsafePointer(to: &addr) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sockPtr in
                bind(fd, sockPtr, addrLen)
            }
        }
        guard bindRes == 0 else {
            let err = errno
            close(fd)
            throw PiTaskError.ioError("Failed to bind Unix socket \(path): errno=\(err)")
        }

        guard listen(fd, 32) == 0 else {
            let err = errno
            close(fd)
            unlink(path)
            throw PiTaskError.ioError("Failed to listen on Unix socket \(path): errno=\(err)")
        }

        self.serverFD = fd
        self.isRunning = true

        let queue = DispatchQueue(label: "pitask.ipc.socket.accept", qos: .utility)
        self.acceptQueue = queue
        queue.async { [weak self] in
            self?.acceptLoop(fd: fd)
        }
    }

    public func stop() {
        lock.lock()
        let fd = serverFD
        serverFD = -1
        isRunning = false
        lock.unlock()

        if fd >= 0 {
            shutdown(fd, SHUT_RDWR)
            close(fd)
        }
        unlink(socketURL.path)
    }

    private func acceptLoop(fd: Int32) {
        while true {
            let clientFD = accept(fd, nil, nil)
            if clientFD < 0 {
                lock.lock()
                let running = isRunning
                lock.unlock()
                if !running { break }
                continue
            }
            workerQueue.async { [weak self] in
                self?.handleClient(clientFD)
                close(clientFD)
            }
        }
    }

    private func handleClient(_ clientFD: Int32) {
        var buffer = Data()
        var chunk = [UInt8](repeating: 0, count: 4096)
        while true {
            let n = read(clientFD, &chunk, chunk.count)
            if n <= 0 { break }
            buffer.append(contentsOf: chunk[0..<n])
            if buffer.count > 262_144 { break }
        }
        for lineData in ByteLineSplitter.splitAll(buffer) {
            guard let frame = try? JSONDecoder().decode(IPCNotificationFrame.self, from: lineData) else {
                continue
            }
            if frame.event == "secret.exec_request", let req = frame.secretExec {
                let response: SecretExecIPCResponse
                if let handler = onSecretExec {
                    response = handler(req)
                } else {
                    response = SecretExecIPCResponse(ok: false, error: "Secret exec broker not configured.")
                }
                if let encoded = try? CanonicalJSON.encodeCompact(response) + "\n" {
                    let outBytes = Array(encoded.utf8)
                    _ = outBytes.withUnsafeBytes { buf in
                        send(clientFD, buf.baseAddress, buf.count, 0)
                    }
                }
            } else {
                onFrame(frame)
            }
        }
    }
}
