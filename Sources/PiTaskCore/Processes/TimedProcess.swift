import Darwin
import Foundation
import Synchronization

/// Bounded lifetime for short-lived commands. Service all three pipes together
/// so a full stdout/stderr or a child ignoring stdin cannot block the deadline.
struct TimedProcess: Sendable {
    let executable: String
    let arguments: [String]
    var workingDirectory: URL?
    var environment: [String: String]?
    var input = Data()
    var timeout: TimeInterval

    func run() async throws -> ProcessOutput {
        try await runLogged(previewLimit: .max).preview
    }

    func runLogged(previewLimit: Int = 65536) async throws -> ProcessTranscript {
        let cancellation = Cancellation()
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                DispatchQueue.global(qos: .utility).async {
                    continuation.resume(with: Result { try runSynchronously(cancellation: cancellation, previewLimit: previewLimit) })
                }
            }
        } onCancel: {
            cancellation.requested.withLock { $0 = true }
        }
    }

    private final class Cancellation: Sendable {
        let requested = Mutex(false)
        var isCancelled: Bool { requested.withLock { $0 } }
    }

    func runSynchronously() throws -> ProcessOutput {
        try runSynchronously(cancellation: Cancellation(), previewLimit: .max).preview
    }

    private func runSynchronously(cancellation: Cancellation, previewLimit: Int) throws -> ProcessTranscript {
        guard previewLimit > 0 else { throw PiTaskError.invalidInput("Invalid process preview size.") }
        if cancellation.isCancelled { throw CancellationError() }
        guard timeout.isFinite, timeout > 0 else { throw PiTaskError.invalidInput("Invalid process timeout.") }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments
        process.currentDirectoryURL = workingDirectory
        process.environment = environment
        let stdout = Pipe(), stderr = Pipe(), stdin = Pipe()
        process.standardOutput = stdout
        process.standardError = stderr
        process.standardInput = stdin
        let handles = [stdout.fileHandleForReading, stderr.fileHandleForReading, stdin.fileHandleForWriting]
        var fds = handles.enumerated().map { index, handle in
            pollfd(fd: handle.fileDescriptor, events: Int16(index == 2 ? POLLOUT : POLLIN), revents: 0)
        }
        for item in fds {
            guard fcntl(item.fd, F_SETFL, O_NONBLOCK) == 0 else { throw PiTaskError.ioError("Cannot configure process pipe.") }
        }
        guard fcntl(fds[2].fd, F_SETNOSIGPIPE, 1) == 0 else { throw PiTaskError.ioError("Cannot configure process stdin.") }
        try process.run()
        // All error paths (including cancellation and poll failures) own
        // the same shutdown, even when the caller no longer awaits a result.
        defer {
            if process.isRunning {
                process.terminate()
                let grace = ContinuousClock.now + .milliseconds(250)
                while process.isRunning && ContinuousClock.now < grace {
                    Thread.sleep(forTimeInterval: 0.01)
                }
                if process.isRunning && kill(process.processIdentifier, SIGKILL) == 0 {
                    process.waitUntilExit()
                }
            }
        }
        let deadline = ProcessInfo.processInfo.systemUptime + timeout
        var sent = 0
        var streams = [ProcessTranscript.Stream(), ProcessTranscript.Stream()]
        var buffer = [UInt8](repeating: 0, count: 32_768)
        while true {
            if cancellation.isCancelled { throw CancellationError() }
            if sent == input.count && fds[2].fd >= 0 {
                try? handles[2].close()
                fds[2].fd = -1
            }
            let running = process.isRunning
            if ProcessInfo.processInfo.systemUptime >= deadline {
                guard running else { break }
                streams[1].append(Data("\nProcess timed out after \(timeout)s".utf8), limit: previewLimit)
                return ProcessTranscript(exitCode: 124, stdout: streams[0], stderr: streams[1])
            }
            let count = poll(&fds, 3, running ? 20 : 0)
            if count < 0 {
                if errno == EINTR { continue }
                throw PiTaskError.ioError("Process pipe polling failed.")
            }
            // After exit drain immediately available data, without waiting on
            // descriptors inherited by unrelated background descendants.
            if !running && count == 0 { break }
            for i in 0...1 where fds[i].revents != 0 {
                let n = read(fds[i].fd, &buffer, buffer.count)
                if n > 0 {
                    streams[i].append(Data(buffer.prefix(n)), limit: previewLimit)
                } else if n == 0 || (errno != EAGAIN && errno != EINTR) {
                    fds[i].fd = -1
                }
            }
            if fds[2].revents != 0 {
                let n = input.withUnsafeBytes { bytes in
                    write(fds[2].fd, bytes.baseAddress?.advanced(by: sent), bytes.count - sent)
                }
                if n > 0 { sent += n }
                else if errno != EAGAIN && errno != EINTR { sent = input.count }
            }
        }
        let code = process.terminationReason == .uncaughtSignal ? 128 + process.terminationStatus : process.terminationStatus
        return ProcessTranscript(exitCode: code, stdout: streams[0], stderr: streams[1])
    }
}
