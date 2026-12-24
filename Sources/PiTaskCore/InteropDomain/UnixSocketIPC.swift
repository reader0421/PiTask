import Darwin
import Foundation

public struct IPCNotificationFrame: Codable, Sendable, Equatable {
    static let maximumBytes = 65_536
    public var event: String
    public var taskId: String?
    public var slotId: String?
    public var timestamp: String
    public var message: String?
    public var mode: String?
    public var requestId: String?
    public var approved: Bool?
    public var value: String?
    public var toolName: String?
    public var isError: Bool?
    public var resultJson: String?

    enum CodingKeys: String, CodingKey {
        case event
        case taskId = "task_id"
        case slotId = "slot_id"
        case timestamp
        case message
        case mode
        case requestId = "request_id"
        case approved
        case value
        case toolName = "tool_name"
        case isError = "is_error"
        case resultJson = "result_json"
    }

    public init(
        event: String,
        taskId: String? = nil,
        slotId: String? = nil,
        timestamp: String = ISO8601Clock.nowString(),
        message: String? = nil,
        mode: String? = nil,
        requestId: String? = nil,
        approved: Bool? = nil,
        value: String? = nil,
        toolName: String? = nil,
        isError: Bool? = nil,
        resultJson: String? = nil
    ) {
        self.event = event
        self.taskId = taskId
        self.slotId = slotId
        self.timestamp = timestamp
        self.message = message
        self.mode = mode
        self.requestId = requestId
        self.approved = approved
        self.value = value
        self.toolName = toolName
        self.isError = isError
        self.resultJson = resultJson
    }
}

/// Lightweight best-effort Unix Domain Socket client for CLI -> GUI instant refresh and remote control frames.
public enum UnixSocketIPCClient {
    /// Sends a single newline-delimited JSON notification frame to `socketURL`.
    /// Silently no-ops if the GUI server is not running.
    public static func notify(
        socketURL: URL,
        event: String,
        taskId: String? = nil,
        slotId: String? = nil
    ) {
        _ = sendFrame(
            socketURL: socketURL,
            frame: IPCNotificationFrame(event: event, taskId: taskId, slotId: slotId)
        )
    }

    /// Sends an arbitrary `IPCNotificationFrame` to `PiTask.app` over `socketURL`.
    /// Returns `true` if delivered to a listening GUI process, `false` if GUI is offline.
    @discardableResult
    public static func sendFrame(
        socketURL: URL,
        frame: IPCNotificationFrame
    ) -> Bool {
        let path = socketURL.path
        guard FileManager.default.fileExists(atPath: path) else { return false }

        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { return false }
        defer { close(fd) }

        var suppressSignal: Int32 = 1
        guard setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &suppressSignal, socklen_t(MemoryLayout<Int32>.size)) == 0 else { return false }
        var timeout = timeval(tv_sec: 0, tv_usec: 250_000)
        setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))

        var addr = sockaddr_un()
        addr.sun_family = sa_family_t(AF_UNIX)
        let maxPathLen = MemoryLayout.size(ofValue: addr.sun_path)
        let pathBytes = Array(path.utf8)
        guard pathBytes.count < maxPathLen else { return false }
        withUnsafeMutableBytes(of: &addr.sun_path) { rawBuf in
            rawBuf.copyBytes(from: pathBytes)
            rawBuf[pathBytes.count] = 0
        }

        let addrLen = socklen_t(MemoryLayout<sockaddr_un>.size)
        var connectRes: Int32 = -1
        repeat {
            connectRes = withUnsafePointer(to: &addr) { ptr in
                ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sockPtr in
                    connect(fd, sockPtr, addrLen)
                }
            }
        } while connectRes < 0 && errno == EINTR
        guard connectRes == 0 else { return false }

        guard let line = try? CanonicalJSON.encodeCompact(frame) + "\n" else { return false }
        let bytes = Array(line.utf8)
        guard bytes.count <= IPCNotificationFrame.maximumBytes else { return false }
        return bytes.withUnsafeBytes { buf in
            guard let base = buf.baseAddress else { return false }
            var offset = 0
            while offset < buf.count {
                let n = send(fd, base.advanced(by: offset), buf.count - offset, 0)
                if n < 0 && errno == EINTR { continue }
                guard n > 0 else { return false }
                offset += n
            }
            return true
        }
    }
}

/// Background Unix Domain Socket listener running inside `PiTaskApp` to receive millisecond-level
/// mutation notifications from `pitask` CLI and `pitask-bridge.ts`.
public final class UnixSocketIPCServer: @unchecked Sendable {
    public let socketURL: URL
    private let onFrame: @Sendable (IPCNotificationFrame) -> Void

    private let lock = NSLock()
    private var serverFD: Int32 = -1
    private var generation = 0
    private var isRunning = false
    private var socketInode: ino_t?

    public init(socketURL: URL, onFrame: @escaping @Sendable (IPCNotificationFrame) -> Void) {
        self.socketURL = socketURL
        self.onFrame = onFrame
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
        do {
            try Self.removeStaleSocket(path: path, address: &addr)
        } catch {
            close(fd)
            throw error
        }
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

        var bound = stat()
        guard lstat(path, &bound) == 0, bound.st_mode & S_IFMT == S_IFSOCK,
              chmod(path, 0o600) == 0, listen(fd, 32) == 0 else {
            let err = errno
            close(fd)
            unlink(path)
            throw PiTaskError.ioError("Failed to listen on Unix socket \(path): errno=\(err)")
        }

        socketInode = bound.st_ino
        self.serverFD = fd
        self.isRunning = true

        generation &+= 1
        let activeGeneration = generation
        let acceptThread = Thread { [weak self] in
            self?.acceptLoop(fd: fd, generation: activeGeneration)
        }
        acceptThread.name = "pitask.ipc.socket.accept"
        acceptThread.qualityOfService = .userInitiated
        acceptThread.start()
    }

    /// A second App instance must not take the first instance offline.
    /// Only a refused connection identifies an abandoned filesystem socket.
    private static func removeStaleSocket(path: String, address: inout sockaddr_un) throws {
        var previous = stat()
        guard lstat(path, &previous) == 0 else {
            if errno == ENOENT { return }
            throw PiTaskError.ioError("Cannot inspect existing IPC path.")
        }
        guard previous.st_mode & S_IFMT == S_IFSOCK, previous.st_uid == geteuid() else {
            throw PiTaskError.conflict("IPC path is not an owned socket.")
        }
        let probe = socket(AF_UNIX, SOCK_STREAM, 0)
        guard probe >= 0 else { throw PiTaskError.ioError("Cannot probe IPC socket.") }
        defer { close(probe) }
        guard fcntl(probe, F_SETFL, O_NONBLOCK) == 0 else { throw PiTaskError.ioError("Cannot configure IPC probe.") }
        let refused = withUnsafePointer(to: &address) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                connect(probe, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) < 0 && errno == ECONNREFUSED
            }
        }
        var current = stat()
        guard refused, lstat(path, &current) == 0, previous.st_ino == current.st_ino,
              current.st_mode & S_IFMT == S_IFSOCK, current.st_uid == geteuid() else {
            throw PiTaskError.conflict("IPC socket is in use or has changed.")
        }
        guard unlink(path) == 0 else { throw PiTaskError.ioError("Cannot remove old IPC socket.") }
    }

    public func stop() {
        lock.lock()
        defer { lock.unlock() }
        guard serverFD >= 0 else { return }
        isRunning = false
        shutdown(serverFD, SHUT_RDWR)
        close(serverFD)
        serverFD = -1
        var current = stat()
        if lstat(socketURL.path, &current) == 0, current.st_mode & S_IFMT == S_IFSOCK, current.st_ino == socketInode {
            unlink(socketURL.path)
        }
        socketInode = nil
    }

    private func acceptLoop(fd: Int32, generation: Int) {
        while lock.withLock({ isRunning && self.generation == generation }) {
            let clientFD = accept(fd, nil, nil)
            if clientFD < 0 {
                let code = errno
                if code == EBADF || code == ENOTSOCK || code == EINVAL { break }
                // A persistent resource error (e.g. EMFILE) must not spin.
                if code != EINTR { Thread.sleep(forTimeInterval: 0.1) }
                continue
            }
            Self.receive(clientFD, onFrame: onFrame)
            close(clientFD)
        }
    }

    static func receive(_ clientFD: Int32, onFrame: (IPCNotificationFrame) -> Void) {
        // A stalled peer must not occupy the serial accept queue indefinitely.
        var timeout = timeval(tv_sec: 2, tv_usec: 0)
        guard setsockopt(clientFD, SOL_SOCKET, SO_RCVTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size)) == 0 else { return }
        let deadline = ContinuousClock.now + .seconds(5)
        var buffer = Data()
        var chunk = [UInt8](repeating: 0, count: 4096)
        while true {
            let n = read(clientFD, &chunk, chunk.count)
            if n < 0 && errno == EINTR {
                guard ContinuousClock.now < deadline else { return }
                continue
            }
            if n == 0 { break }
            guard n > 0, buffer.count + n <= IPCNotificationFrame.maximumBytes else { return }
            buffer.append(contentsOf: chunk[0..<n])
            guard ContinuousClock.now < deadline else { return }
        }
        for lineData in ByteLineSplitter.splitAll(buffer) {
            if let frame = try? JSONDecoder().decode(IPCNotificationFrame.self, from: lineData) {
                onFrame(frame)
            }
        }
    }
}
