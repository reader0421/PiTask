import Darwin
import Foundation

public struct IPCNotificationFrame: Codable, Sendable, Equatable {
    public var event: String
    public var taskId: String?
    public var slotId: String?
    public var timestamp: String
    public var message: String?
    public var mode: String?
    public var requestId: String?
    public var approved: Bool?
    public var value: String?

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
        value: String? = nil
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
        let connectRes = withUnsafePointer(to: &addr) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sockPtr in
                connect(fd, sockPtr, addrLen)
            }
        }
        guard connectRes == 0 else { return false }

        guard let line = try? CanonicalJSON.encodeCompact(frame) + "\n" else { return false }
        let bytes = Array(line.utf8)
        let sent = bytes.withUnsafeBytes { buf in
            send(fd, buf.baseAddress, buf.count, 0)
        }
        return sent == bytes.count
    }
}

/// Background Unix Domain Socket listener running inside `PiTaskApp` to receive millisecond-level
/// mutation notifications from `pitask` CLI and `pitask-bridge.ts`.
public final class UnixSocketIPCServer: @unchecked Sendable {
    public let socketURL: URL
    private let onFrame: @Sendable (IPCNotificationFrame) -> Void

    private let lock = NSLock()
    private var serverFD: Int32 = -1
    private var acceptQueue: DispatchQueue?
    private var isRunning = false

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
            handleClient(clientFD)
            close(clientFD)
        }
    }

    private func handleClient(_ clientFD: Int32) {
        var buffer = Data()
        var chunk = [UInt8](repeating: 0, count: 4096)
        while true {
            let n = read(clientFD, &chunk, chunk.count)
            if n <= 0 { break }
            buffer.append(contentsOf: chunk[0..<n])
            if buffer.count > 65_536 { break }
        }
        for lineData in ByteLineSplitter.splitAll(buffer) {
            if let frame = try? JSONDecoder().decode(IPCNotificationFrame.self, from: lineData) {
                onFrame(frame)
            }
        }
    }
}
