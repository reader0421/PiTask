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

/// Redacts sensitive plaintext values (and their URL-encoded / Base64 variants) from child process outputs.
public enum SecretRedactor {
    public struct Rule: Sendable, Equatable {
        public let needle: String
        public let replacement: String
    }

    public static func buildRules(from slot: EphemeralConfigSlot) -> [Rule] {
        var rules: [Rule] = []
        var seen = Set<String>()

        func addVariants(key: String, rawValue: String) {
            guard !rawValue.isEmpty else { return }
            let token = "[REDACTED:\(key)]"

            let candidates: [String] = [
                rawValue,
                rawValue.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? "",
                Data(rawValue.utf8).base64EncodedString(),
            ]
            for candidate in candidates where candidate.count >= 4 {
                if seen.insert(candidate).inserted {
                    rules.append(Rule(needle: candidate, replacement: token))
                }
            }
        }

        switch slot.kind {
        case .env:
            let sensitiveKeys = Set(slot.fields.filter(\.sensitive).map(\.key))
            let explicitPlainKeys = Set(slot.fields.filter { !$0.sensitive }.map(\.key))
            let envMap = slot.resolvedEnvMap
            for (key, value) in envMap {
                // Redact declared sensitive fields, as well as any undeclared values (fail-safe default).
                let isSensitive = sensitiveKeys.contains(key) || !explicitPlainKeys.contains(key)
                if isSensitive {
                    addVariants(key: key, rawValue: value)
                }
            }
        case .file:
            let trimmed = slot.fileContent.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty {
                addVariants(key: "FILE_CONTENT", rawValue: trimmed)
                // Also extract individual key-value secrets when the file is JSON, YAML, or .env
                let parsed = EphemeralConfigStore.parseStructuredConfig(trimmed).values
                for (k, v) in parsed where v.count >= 4 {
                    addVariants(key: k, rawValue: v)
                }
                for line in trimmed.components(separatedBy: .newlines) {
                    let cleanLine = line.trimmingCharacters(in: .whitespacesAndNewlines)
                    if cleanLine.count >= 8 {
                        addVariants(key: "FILE_CONTENT", rawValue: cleanLine)
                    }
                }
            }
        }

        // Longest needle first so substrings never shadow longer secrets
        return rules.sorted { $0.needle.count > $1.needle.count }
    }

    public static func redact(_ text: String, using rules: [Rule]) -> (text: String, count: Int) {
        guard !text.isEmpty, !rules.isEmpty else { return (text, 0) }
        var output = text
        var totalReplacements = 0
        for rule in rules {
            if output.contains(rule.needle) {
                let parts = output.components(separatedBy: rule.needle)
                totalReplacements += max(0, parts.count - 1)
                output = parts.joined(separator: rule.replacement)
            }
        }
        return (output, totalReplacements)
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
        now: Date = Date()
    ) throws -> SecretExecResult {
        guard !command.isEmpty else {
            throw PiTaskError.invalidInput("Command to execute cannot be empty.")
        }
        guard let slot = try store.get(id: slotId, now: now) else {
            throw PiTaskError.notFound("Secret slot '\(slotId)' does not exist or has expired.")
        }
        guard slot.status == .ready, slot.missingRequiredKeys.isEmpty else {
            let missing = slot.missingRequiredKeys.joined(separator: ", ")
            throw PiTaskError.notReady("Secret slot '\(slotId)' is pending human input (missing: \(missing)).")
        }

        var env = ProcessInfo.processInfo.environment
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
            process.standardInput = pipe
            stdinPipe = pipe
        }

        let stdoutPipe = Pipe()
        let stderrPipe = Pipe()
        process.standardOutput = stdoutPipe
        process.standardError = stderrPipe

        let stdoutBox = DataAccumulator()
        let stderrBox = DataAccumulator()

        stdoutPipe.fileHandleForReading.readabilityHandler = { handle in
            let chunk = handle.availableData
            if !chunk.isEmpty {
                stdoutBox.append(chunk)
            }
        }
        stderrPipe.fileHandleForReading.readabilityHandler = { handle in
            let chunk = handle.availableData
            if !chunk.isEmpty {
                stderrBox.append(chunk)
            }
        }

        do {
            try process.run()
        } catch {
            stdoutPipe.fileHandleForReading.readabilityHandler = nil
            stderrPipe.fileHandleForReading.readabilityHandler = nil
            try? stdinPipe?.fileHandleForWriting.close()
            throw PiTaskError.processError("Failed to launch command '\(command.joined(separator: " "))': \(error.localizedDescription)")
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
        stdoutPipe.fileHandleForReading.readabilityHandler = nil
        stderrPipe.fileHandleForReading.readabilityHandler = nil

        let trailingOut = stdoutPipe.fileHandleForReading.readDataToEndOfFile()
        if !trailingOut.isEmpty { stdoutBox.append(trailingOut) }
        let trailingErr = stderrPipe.fileHandleForReading.readDataToEndOfFile()
        if !trailingErr.isEmpty { stderrBox.append(trailingErr) }

        var stdoutText = String(data: stdoutBox.snapshot(), encoding: .utf8) ?? ""
        var stderrText = String(data: stderrBox.snapshot(), encoding: .utf8) ?? ""
        var redactedCount = 0

        if redactOutput {
            let rules = allInjectedSlots
                .flatMap { SecretRedactor.buildRules(from: $0) }
                .sorted { $0.needle.count > $1.needle.count }
            let outRes = SecretRedactor.redact(stdoutText, using: rules)
            let errRes = SecretRedactor.redact(stderrText, using: rules)
            stdoutText = outRes.text
            stderrText = errRes.text
            redactedCount = outRes.count + errRes.count
        }

        return SecretExecResult(
            exitCode: process.terminationStatus,
            stdout: stdoutText,
            stderr: stderrText,
            redactedCount: redactedCount
        )
    }

    private func writeEphemeralTempFile(content: String, ext: String) throws -> URL {
        let fm = FileManager.default
        try fm.createDirectory(at: paths.tmpDir, withIntermediateDirectories: true)
        try? fm.setAttributes([.posixPermissions: NSNumber(value: Int16(0o700))], ofItemAtPath: paths.tmpDir.path)
        let cleanExt = ext.trimmingCharacters(in: CharacterSet(charactersIn: ". "))
        let filename = "pitask-secret-\(UUID().uuidString.lowercased()).\(cleanExt.isEmpty ? "tmp" : cleanExt)"
        let url = paths.tmpDir.appendingPathComponent(filename, isDirectory: false)
        try Data(content.utf8).write(to: url, options: .atomic)
        try fm.setAttributes([.posixPermissions: NSNumber(value: Int16(0o600))], ofItemAtPath: url.path)
        return url
    }
}

private final class DataAccumulator: @unchecked Sendable {
    private let lock = NSLock()
    private var data = Data()

    func append(_ chunk: Data) {
        lock.lock()
        data.append(chunk)
        lock.unlock()
    }

    func snapshot() -> Data {
        lock.lock()
        defer { lock.unlock() }
        return data
    }
}
