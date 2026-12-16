import Darwin
import Foundation

public struct SecretExecResult: Codable, Sendable, Equatable {
    public var exitCode: Int32
    public var stdout: String
    public var stderr: String
    public var redactedCount: Int

    enum CodingKeys: String, CodingKey {
        case exitCode = "exit_code"
        case stdout
        case stderr
        case redactedCount = "redacted_count"
    }
}

public enum SecretStdinFormat: String, Codable, Sendable, CaseIterable {
    case raw
    case env
    case json
    case yaml
}

public struct ExtraSecretBinding: Codable, Sendable, Equatable {
    public var slotId: String
    public var format: SecretStdinFormat?
    public var envVar: String?

    enum CodingKeys: String, CodingKey {
        case slotId = "slot_id"
        case format
        case envVar = "env_var"
    }

    public init(slotId: String, format: SecretStdinFormat? = nil, envVar: String? = nil) {
        self.slotId = slotId
        self.format = format
        self.envVar = envVar
    }

    /// Parses `<slot_id>` (injects env vars for `.env` slot) or `<slot_id>:<raw|env|json|yaml|file>=<ENV_VAR>`.
    public static func parse(_ spec: String) throws -> ExtraSecretBinding {
        let trimmed = spec.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            throw PiTaskError.invalidInput("Extra secret binding cannot be empty.")
        }
        guard let colon = trimmed.firstIndex(of: ":") else {
            return ExtraSecretBinding(slotId: trimmed)
        }
        let slotId = String(trimmed[..<colon]).trimmingCharacters(in: .whitespacesAndNewlines)
        let rhs = String(trimmed[trimmed.index(after: colon)...]).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !slotId.isEmpty, let eq = rhs.firstIndex(of: "=") else {
            throw PiTaskError.invalidInput("Invalid --extra-slot '\(spec)'. Expected <slot_id> or <slot_id>:<raw|env|json|yaml|file>=<ENV_VAR>.")
        }
        let fmtRaw = String(rhs[..<eq]).trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let envVar = String(rhs[rhs.index(after: eq)...]).trimmingCharacters(in: .whitespacesAndNewlines)
        let normalizedFmt = fmtRaw == "file" ? "raw" : fmtRaw
        guard !envVar.isEmpty, let format = SecretStdinFormat(rawValue: normalizedFmt) else {
            throw PiTaskError.invalidInput("Invalid --extra-slot format '\(fmtRaw)' in '\(spec)'. Expected raw|file|env|json|yaml.")
        }
        return ExtraSecretBinding(slotId: slotId, format: format, envVar: envVar)
    }
}

/// Runs a child command with secrets injected from an `EphemeralConfigSlot`,
/// single-invocation `0600` temp file cleanup, optional zero-disk stdin piping, and automatic output redaction (`[REDACTED:<KEY>]`).
public final class SecretExecutor: Sendable {
    public let store: EphemeralConfigStore
    public let paths: PiTaskPaths

    public init(store: EphemeralConfigStore, paths: PiTaskPaths) {
        self.store = store
        self.paths = paths
    }

    private func renderContent(for slot: EphemeralConfigSlot, format: SecretStdinFormat) -> (content: String, ext: String) {
        switch format {
        case .raw:
            return (slot.kind == .file ? slot.fileContent : slot.renderDotEnv(), slot.fileExtension)
        case .env:
            return (slot.kind == .env ? slot.renderDotEnv() : slot.fileContent, "env")
        case .json:
            return (slot.renderJSON(), "json")
        case .yaml:
            return (slot.renderYAML(), "yaml")
        }
    }

    /// Prevent accidental cross-owner injection through a PiTask runtime. A
    /// standalone operator CLI has no runtime identity. Environment variables
    /// describe context, not an OS-level security boundary.
    static func validateOwner(_ slot: EphemeralConfigSlot, environment: [String: String]) throws {
        let session = environment["PITASK_SESSION_ID"] ?? ""
        let task = environment["PITASK_TASK_ID"] ?? ""
        guard !session.isEmpty || !task.isEmpty else { return }
        if !session.isEmpty {
            guard task.isEmpty, slot.scope == .task, slot.taskId == session else {
                throw PiTaskError.conflict("Secret slot is not owned by this temporary session.")
            }
            return
        }
        switch slot.scope {
        case .task where slot.taskId == task, .global:
            return
        case .project:
            if let project = environment["PITASK_PROJECT_ID"], !project.isEmpty, slot.projectId == project { return }
        default:
            break
        }
        throw PiTaskError.conflict("Secret slot is not available to this task.")
    }

    public func execute(
        slotId: String,
        command: [String],
        workingDirectory: String? = nil,
        envFileVar: String? = nil,
        jsonFileVar: String? = nil,
        yamlFileVar: String? = nil,
        fileVar: String? = nil,
        stdinFormat: SecretStdinFormat? = nil,
        extraSlots: [ExtraSecretBinding] = [],
        redactOutput: Bool = true,
        onStdout: (@Sendable (String) -> Void)? = nil,
        onStderr: (@Sendable (String) -> Void)? = nil,
        forwardSignals: Bool = false,
        now: Date = Date()
    ) throws -> SecretExecResult {
        guard !command.isEmpty else {
            throw PiTaskError.invalidInput("Command to execute cannot be empty.")
        }
        guard let slot = try store.get(id: slotId, now: now) else {
            throw PiTaskError.notFound("Secret slot '\(slotId)' does not exist or has expired.")
        }
        let context = ProcessInfo.processInfo.environment
        try Self.validateOwner(slot, environment: context)
        guard slot.status == .ready, slot.missingRequiredKeys.isEmpty else {
            let missing = slot.missingRequiredKeys.joined(separator: ", ")
            throw PiTaskError.notReady("Secret slot '\(slotId)' is pending human input (missing: \(missing)).")
        }

        var env = context
        var tempFilesToClean: [URL] = []
        var allInjectedSlots: [EphemeralConfigSlot] = [slot]
        defer {
            for url in tempFilesToClean {
                try? FileManager.default.removeItem(at: url)
            }
        }

        if slot.kind == .env {
            for (k, v) in slot.resolvedEnvMap {
                env[k] = v
            }
        }
        if let envFileVar, !envFileVar.isEmpty {
            let rendered = renderContent(for: slot, format: .env)
            let tmpURL = try writeEphemeralTempFile(content: rendered.content, ext: rendered.ext)
            tempFilesToClean.append(tmpURL)
            env[envFileVar] = tmpURL.path
        }
        if let jsonFileVar, !jsonFileVar.isEmpty {
            let rendered = renderContent(for: slot, format: .json)
            let tmpURL = try writeEphemeralTempFile(content: rendered.content, ext: rendered.ext)
            tempFilesToClean.append(tmpURL)
            env[jsonFileVar] = tmpURL.path
        }
        if let yamlFileVar, !yamlFileVar.isEmpty {
            let rendered = renderContent(for: slot, format: .yaml)
            let tmpURL = try writeEphemeralTempFile(content: rendered.content, ext: rendered.ext)
            tempFilesToClean.append(tmpURL)
            env[yamlFileVar] = tmpURL.path
        }
        if let fileVar, !fileVar.isEmpty {
            let rendered = renderContent(for: slot, format: .raw)
            let tmpURL = try writeEphemeralTempFile(content: rendered.content, ext: rendered.ext)
            tempFilesToClean.append(tmpURL)
            env[fileVar] = tmpURL.path
        }

        for extra in extraSlots {
            guard let extraSlot = try store.get(id: extra.slotId, now: now) else {
                throw PiTaskError.notFound("Extra secret slot '\(extra.slotId)' does not exist or has expired.")
            }
            try Self.validateOwner(extraSlot, environment: context)
            guard extraSlot.status == .ready, extraSlot.missingRequiredKeys.isEmpty else {
                let missing = extraSlot.missingRequiredKeys.joined(separator: ", ")
                throw PiTaskError.notReady("Extra secret slot '\(extra.slotId)' is pending human input (missing: \(missing)).")
            }
            allInjectedSlots.append(extraSlot)
            if let format = extra.format, let targetVar = extra.envVar, !targetVar.isEmpty {
                let rendered = renderContent(for: extraSlot, format: format)
                let tmpURL = try writeEphemeralTempFile(content: rendered.content, ext: rendered.ext)
                tempFilesToClean.append(tmpURL)
                env[targetVar] = tmpURL.path
            } else if extraSlot.kind == .env {
                for (k, v) in extraSlot.resolvedEnvMap {
                    env[k] = v
                }
            }
        }

        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/env")
        process.arguments = command
        process.environment = env
        if let workingDirectory, !workingDirectory.isEmpty {
            process.currentDirectoryURL = URL(fileURLWithPath: workingDirectory, isDirectory: true)
        }

        let stdinData: Data? = stdinFormat.map { Data(renderContent(for: slot, format: $0).content.utf8) }
        var stdinPipe: Pipe?
        if stdinData != nil {
            let pipe = Pipe()
            guard fcntl(pipe.fileHandleForWriting.fileDescriptor, F_SETNOSIGPIPE, 1) == 0 else {
                throw PiTaskError.ioError("Cannot configure secret input pipe.")
            }
            process.standardInput = pipe
            stdinPipe = pipe
        } else if !forwardSignals {
            // In particular, never let a subprocess consume MCP's JSON-RPC input.
            process.standardInput = FileHandle.nullDevice
        }

        let stdoutPipe = Pipe()
        let stderrPipe = Pipe()
        process.standardOutput = stdoutPipe
        process.standardError = stderrPipe

        let combinedRules: [SecretRedactor.Rule] = redactOutput
            ? allInjectedSlots
                .flatMap { SecretRedactor.buildRules(from: $0) }
                .sorted { $0.needle.count > $1.needle.count }
            : []

        let stdoutRedactor = StreamingSecretRedactor(rules: combinedRules)
        let stderrRedactor = StreamingSecretRedactor(rules: combinedRules)
        let stdoutCollector = StringAccumulator()
        let stderrCollector = StringAccumulator()

        do {
            try process.run()
        } catch {
            try? stdinPipe?.fileHandleForWriting.close()
            throw PiTaskError.processError("Failed to launch command: \(error.localizedDescription)")
        }

        // A single reader owns each pipe through EOF. Never race a readability
        // callback with a final read or flush a partial credential out of order.
        let readers = DispatchGroup()
        func drain(_ pipe: Pipe, through filter: StreamingSecretRedactor, into collector: StringAccumulator,
                   callback: (@Sendable (String) -> Void)?) {
            DispatchQueue.global(qos: .userInitiated).async(group: readers) {
                while true {
                    let bytes = pipe.fileHandleForReading.availableData
                    guard !bytes.isEmpty else { break }
                    let text = filter.process(chunk: bytes)
                    if !text.isEmpty {
                        collector.append(text)
                        callback?(text)
                    }
                }
            }
        }
        drain(stdoutPipe, through: stdoutRedactor, into: stdoutCollector, callback: onStdout)
        drain(stderrPipe, through: stderrRedactor, into: stderrCollector, callback: onStderr)

        var signalSources: [DispatchSourceSignal] = []
        if forwardSignals {
            let childPid = process.processIdentifier
            for sig in [SIGINT, SIGTERM] {
                Darwin.signal(sig, SIG_IGN)
                let src = DispatchSource.makeSignalSource(signal: sig, queue: DispatchQueue.global(qos: .userInitiated))
                src.setEventHandler {
                    _ = Darwin.kill(childPid, sig)
                }
                src.resume()
                signalSources.append(src)
            }
        }
        defer {
            for src in signalSources {
                src.cancel()
            }
            if forwardSignals {
                Darwin.signal(SIGINT, SIG_DFL)
                Darwin.signal(SIGTERM, SIG_DFL)
            }
        }

        if let stdinData, let writeHandle = stdinPipe?.fileHandleForWriting {
            DispatchQueue.global(qos: .userInitiated).async {
                if !stdinData.isEmpty {
                    try? writeHandle.write(contentsOf: stdinData)
                }
                try? writeHandle.close()
            }
        }

        process.waitUntilExit()
        readers.wait()
        let finalOut = stdoutRedactor.finish()
        if !finalOut.text.isEmpty {
            stdoutCollector.append(finalOut.text)
            onStdout?(finalOut.text)
        }

        let finalErr = stderrRedactor.finish()
        if !finalErr.text.isEmpty {
            stderrCollector.append(finalErr.text)
            onStderr?(finalErr.text)
        }

        let exitCode: Int32 = process.terminationReason == .uncaughtSignal
            ? 128 + process.terminationStatus
            : process.terminationStatus

        return SecretExecResult(
            exitCode: exitCode,
            stdout: stdoutCollector.snapshot(),
            stderr: stderrCollector.snapshot(),
            redactedCount: finalOut.redactedCount + finalErr.redactedCount
        )
    }

    private func writeEphemeralTempFile(content: String, ext: String) throws -> URL {
        let fm = FileManager.default
        try fm.createDirectory(at: paths.tmpDir, withIntermediateDirectories: true)
        try fm.setAttributes([.posixPermissions: NSNumber(value: Int16(0o700))], ofItemAtPath: paths.tmpDir.path)
        let cleanExt = ext.trimmingCharacters(in: CharacterSet(charactersIn: ". "))
        guard !cleanExt.contains("/"), !cleanExt.contains("\0") else {
            throw PiTaskError.invalidInput("Invalid temporary file extension.")
        }
        let filename = "pitask-secret-\(UUID().uuidString.lowercased()).\(cleanExt.isEmpty ? "tmp" : cleanExt)"
        let url = paths.tmpDir.appendingPathComponent(filename, isDirectory: false)
        guard fm.createFile(atPath: url.path, contents: Data(content.utf8), attributes: [.posixPermissions: 0o600]) else {
            try? fm.removeItem(at: url)
            throw PiTaskError.ioError("Cannot create temporary configuration file.")
        }
        return url
    }
}

private final class StringAccumulator: @unchecked Sendable {
    private let lock = NSLock()
    private var buffer = ""

    func append(_ chunk: String) {
        lock.lock()
        buffer.append(chunk)
        lock.unlock()
    }

    func snapshot() -> String {
        lock.lock()
        defer { lock.unlock() }
        return buffer
    }
}
