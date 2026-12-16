import Darwin
import Foundation

/// Result of a subprocess invocation.
public struct ProcessOutput: Sendable, Equatable {
    public let exitCode: Int32
    public let stdout: Data
    public let stderr: Data

    public init(exitCode: Int32, stdout: Data, stderr: Data) {
        self.exitCode = exitCode
        self.stdout = stdout
        self.stderr = stderr
    }

    public var stdoutString: String {
        String(data: stdout, encoding: .utf8) ?? ""
    }

    public var stderrString: String {
        String(data: stderr, encoding: .utf8) ?? ""
    }
}

/// Injectable subprocess runner protocol so tests can mock external binaries (`git`, `pi`, shells).
public protocol ProcessRunning: Sendable {
    func run(
        executableURL: URL,
        arguments: [String],
        currentDirectoryURL: URL?,
        environment: [String: String]?
    ) async throws -> ProcessOutput
}

public extension ProcessRunning {
    func run(
        executableURL: URL,
        arguments: [String],
        currentDirectoryURL: URL? = nil,
        environment: [String: String]? = nil
    ) async throws -> ProcessOutput {
        try await run(
            executableURL: executableURL,
            arguments: arguments,
            currentDirectoryURL: currentDirectoryURL,
            environment: environment
        )
    }
}

/// Injectable subprocess runner protocol with optional stdin pipe support.
public protocol ProcessInputRunning: ProcessRunning {
    func run(
        executableURL: URL,
        arguments: [String],
        currentDirectoryURL: URL?,
        environment: [String: String]?,
        standardInput: Data?
    ) async throws -> ProcessOutput
}

/// Concurrency-safe `Foundation.Process` runner.
public struct SystemProcessRunner: ProcessInputRunning {
    public init() {}

    public func run(
        executableURL: URL,
        arguments: [String],
        currentDirectoryURL: URL?,
        environment: [String: String]?
    ) async throws -> ProcessOutput {
        try await run(
            executableURL: executableURL,
            arguments: arguments,
            currentDirectoryURL: currentDirectoryURL,
            environment: environment,
            standardInput: nil
        )
    }

    public func run(
        executableURL: URL,
        arguments: [String],
        currentDirectoryURL: URL?,
        environment: [String: String]?,
        standardInput: Data?
    ) async throws -> ProcessOutput {
        try await withCheckedThrowingContinuation { continuation in
            let process = Process()
            process.executableURL = executableURL
            process.arguments = arguments
            if let currentDirectoryURL {
                process.currentDirectoryURL = currentDirectoryURL
            }
            if let environment {
                process.environment = environment
            }

            let stdoutPipe = Pipe()
            let stderrPipe = Pipe()
            process.standardOutput = stdoutPipe
            process.standardError = stderrPipe
            var stdinPipe: Pipe?
            if standardInput != nil {
                let pipe = Pipe()
                guard fcntl(pipe.fileHandleForWriting.fileDescriptor, F_SETNOSIGPIPE, 1) == 0 else {
                    continuation.resume(throwing: PiTaskError.ioError("Cannot configure process stdin."))
                    return
                }
                process.standardInput = pipe
                stdinPipe = pipe
            }

            let readGroup = DispatchGroup()
            let stdoutBox = DataBox()
            let stderrBox = DataBox()

            readGroup.enter()
            DispatchQueue.global(qos: .userInitiated).async {
                stdoutBox.set(stdoutPipe.fileHandleForReading.readDataToEndOfFile())
                readGroup.leave()
            }

            readGroup.enter()
            DispatchQueue.global(qos: .userInitiated).async {
                stderrBox.set(stderrPipe.fileHandleForReading.readDataToEndOfFile())
                readGroup.leave()
            }

            process.terminationHandler = { terminated in
                readGroup.notify(queue: .global(qos: .userInitiated)) {
                    continuation.resume(returning: ProcessOutput(
                        exitCode: terminated.terminationStatus,
                        stdout: stdoutBox.get(),
                        stderr: stderrBox.get()
                    ))
                }
            }

            do {
                try process.run()
                if let standardInput, let stdinPipe {
                    try? stdinPipe.fileHandleForWriting.write(contentsOf: standardInput)
                    try? stdinPipe.fileHandleForWriting.close()
                }
            } catch {
                try? stdinPipe?.fileHandleForWriting.close()
                try? stdoutPipe.fileHandleForWriting.close()
                try? stderrPipe.fileHandleForWriting.close()
                continuation.resume(throwing: error)
            }
        }
    }
}

private final class DataBox: @unchecked Sendable {
    private let lock = NSLock()
    private var data = Data()

    func set(_ newData: Data) {
        lock.lock()
        data = newData
        lock.unlock()
    }

    func get() -> Data {
        lock.lock()
        defer { lock.unlock() }
        return data
    }
}
