import Foundation

/// Manages machine-local ephemeral environment & file slots under
/// `~/Library/Application Support/PiTask/ephemeral-configs/` (`0700` dir / `0600` files).
/// Never exported to `snapshots/`, never exposed in plaintext to LLM contexts.
public final class EphemeralConfigStore: Sendable {
    public static let defaultTTLSeconds = 24 * 3600

    public let paths: PiTaskPaths

    public init(paths: PiTaskPaths) {
        self.paths = paths
    }

    public var directoryURL: URL {
        paths.ephemeralConfigsDir
    }

    private func ensureDirectory() throws {
        let fm = FileManager.default
        if !fm.fileExists(atPath: directoryURL.path) {
            try fm.createDirectory(at: directoryURL, withIntermediateDirectories: true)
        }
        try fm.setAttributes([.posixPermissions: NSNumber(value: Int16(0o700))], ofItemAtPath: directoryURL.path)
    }

    private func fileURL(for id: String) throws -> URL {
        let clean = try Self.validateID(id)
        return directoryURL.appendingPathComponent("\(clean).json", isDirectory: false)
    }

    public static func validateID(_ raw: String) throws -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed.count <= 80 else {
            throw PiTaskError.validationError("Secret slot ID must be 1..80 characters.")
        }
        let allowed = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789._-")
        guard trimmed.unicodeScalars.allSatisfy({ allowed.contains($0) }),
              !trimmed.hasPrefix("."),
              !trimmed.contains("..")
        else {
            throw PiTaskError.validationError("Invalid secret slot ID '\(trimmed)'. Allowed: letters, digits, '.', '_', '-'.")
        }
        return trimmed
    }

    public static func generateID(prefix: String = "slot") -> String {
        let df = DateFormatter()
        df.locale = Locale(identifier: "en_US_POSIX")
        df.timeZone = TimeZone(secondsFromGMT: 0)
        df.dateFormat = "MMdd-HHmm"
        let rand = String(UUID().uuidString.prefix(4)).lowercased()
        return "\(prefix)-\(df.string(from: Date()))-\(rand)"
    }

    /// Parses TTL strings like `30m`, `4h`, `24h`, `7d`, or plain seconds (clamped to `60s..30d`).
    public static func parseTTL(_ raw: String) throws -> Int {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !trimmed.isEmpty else { return defaultTTLSeconds }
        guard let value = DurationArgument.seconds(trimmed) else {
            throw PiTaskError.invalidInput("Invalid TTL '\(raw)'. Use formats like 30m, 4h, 24h, 7d, or seconds.")
        }
        return min(max(60, value), 30 * 86_400)
    }

    /// Parses `--key` specification:
    /// - `KEY` (sensitive, required)
    /// - `KEY:Label` (sensitive, required)
    /// - `KEY:Label:secret|plain[?][=default]`
    public static func parseKeySpec(_ raw: String) throws -> EphemeralConfigField {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            throw PiTaskError.invalidInput("Field specification cannot be empty.")
        }
        let parts = trimmed.split(separator: ":", maxSplits: 2, omittingEmptySubsequences: false).map(String.init)
        let key = parts[0].trimmingCharacters(in: .whitespacesAndNewlines)
        guard !key.isEmpty else {
            throw PiTaskError.invalidInput("Field key cannot be empty: '\(raw)'")
        }
        let label = parts.count >= 2 ? parts[1].trimmingCharacters(in: .whitespacesAndNewlines) : ""
        var sensitive = true
        var required = true
        var defaultValue = ""

        if parts.count >= 3 {
            var modeSpec = parts[2].trimmingCharacters(in: .whitespacesAndNewlines)
            if let eqIdx = modeSpec.firstIndex(of: "=") {
                defaultValue = String(modeSpec[modeSpec.index(after: eqIdx)...])
                modeSpec = String(modeSpec[..<eqIdx]).trimmingCharacters(in: .whitespacesAndNewlines)
            }
            if modeSpec.hasSuffix("?") {
                required = false
                modeSpec = String(modeSpec.dropLast()).trimmingCharacters(in: .whitespacesAndNewlines)
            }
            switch modeSpec.lowercased() {
            case "", "secret", "sensitive":
                sensitive = true
            case "plain", "public", "text":
                sensitive = false
            default:
                throw PiTaskError.invalidInput("Invalid field mode '\(modeSpec)'. Expected secret or plain.")
            }
        }
        return EphemeralConfigField(
            key: key,
            label: label,
            sensitive: sensitive,
            required: required,
            defaultValue: defaultValue
        )
    }

    /// Parses pasted `.env` content (`KEY=VALUE` lines, ignoring `#` comments) for one-click form filling.
    public static func parseDotEnv(_ text: String) -> [String: String] {
        var result: [String: String] = [:]
        for rawLine in text.components(separatedBy: .newlines) {
            var line = rawLine.trimmingCharacters(in: .whitespaces)
            if line.isEmpty || line.hasPrefix("#") { continue }
            if line.hasPrefix("export ") {
                line = String(line.dropFirst("export ".count)).trimmingCharacters(in: .whitespaces)
            }
            guard let eqIdx = line.firstIndex(of: "=") else { continue }
            let key = String(line[..<eqIdx]).trimmingCharacters(in: .whitespaces)
            guard !key.isEmpty else { continue }
            var val = String(line[line.index(after: eqIdx)...]).trimmingCharacters(in: .whitespaces)
            if (val.hasPrefix("\"") && val.hasSuffix("\"") && val.count >= 2)
                || (val.hasPrefix("'") && val.hasSuffix("'") && val.count >= 2)
            {
                val = String(val.dropFirst().dropLast())
                val = val
                    .replacingOccurrences(of: "\\n", with: "\n")
                    .replacingOccurrences(of: "\\\"", with: "\"")
                    .replacingOccurrences(of: "\\\\", with: "\\")
            }
            result[key] = val
        }
        return result
    }

    /// Parses a JSON object (`{"KEY": "value", "nested": {"k": "v"}}`) into a flat key-value map.
    public static func parseJSON(_ text: String) -> [String: String] {
        guard let data = text.trimmingCharacters(in: .whitespacesAndNewlines).data(using: .utf8),
              let raw = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        else { return [:] }
        var result: [String: String] = [:]
        func flatten(_ obj: [String: Any], prefix: String) {
            for (k, v) in obj {
                let fullKey = prefix.isEmpty ? k : "\(prefix)_\(k)"
                if let dict = v as? [String: Any] {
                    flatten(dict, prefix: fullKey)
                } else if let str = v as? String {
                    result[fullKey] = str
                } else if let num = v as? NSNumber {
                    if CFGetTypeID(num) == CFBooleanGetTypeID() {
                        result[fullKey] = num.boolValue ? "true" : "false"
                    } else {
                        result[fullKey] = num.stringValue
                    }
                } else if !(v is NSNull) {
                    result[fullKey] = String(describing: v)
                }
            }
        }
        flatten(raw, prefix: "")
        return result
    }

    /// Parses YAML key-value mappings (`key: value`, including simple 2-space nested blocks & comments).
    public static func parseYAML(_ text: String) -> [String: String] {
        var result: [String: String] = [:]
        var stack: [(indent: Int, key: String)] = []

        for rawLine in text.components(separatedBy: .newlines) {
            let trimmed = rawLine.trimmingCharacters(in: .whitespaces)
            if trimmed.isEmpty || trimmed.hasPrefix("#") || trimmed == "---" || trimmed == "..." {
                continue
            }
            let indent = rawLine.prefix(while: { $0 == " " || $0 == "\t" }).count
            guard let colonIdx = trimmed.firstIndex(of: ":") else { continue }
            let rawKey = String(trimmed[..<colonIdx]).trimmingCharacters(in: .whitespaces)
            let key = rawKey.trimmingCharacters(in: CharacterSet(charactersIn: "\"'"))
            guard !key.isEmpty else { continue }

            while let last = stack.last, last.indent >= indent {
                stack.removeLast()
            }

            var val = String(trimmed[trimmed.index(after: colonIdx)...]).trimmingCharacters(in: .whitespaces)
            if val.isEmpty {
                stack.append((indent: indent, key: key))
                continue
            }
            // Strip trailing inline comment when unquoted
            if !val.hasPrefix("\"") && !val.hasPrefix("'"), let hashRange = val.range(of: " #") {
                val = String(val[..<hashRange.lowerBound]).trimmingCharacters(in: .whitespaces)
            }
            if (val.hasPrefix("\"") && val.hasSuffix("\"") && val.count >= 2)
                || (val.hasPrefix("'") && val.hasSuffix("'") && val.count >= 2)
            {
                val = String(val.dropFirst().dropLast())
                val = val
                    .replacingOccurrences(of: "\\n", with: "\n")
                    .replacingOccurrences(of: "\\\"", with: "\"")
                    .replacingOccurrences(of: "\\\\", with: "\\")
            }

            let fullKey = (stack.map(\.key) + [key]).joined(separator: "_")
            result[fullKey] = val
        }
        return result
    }

    /// Auto-detects and parses JSON, YAML, or `.env` text equally.
    public static func parseStructuredConfig(_ text: String) -> (format: String, values: [String: String]) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return ("env", [:]) }
        if trimmed.hasPrefix("{") {
            let parsed = parseJSON(trimmed)
            if !parsed.isEmpty { return ("json", parsed) }
        }
        let envParsed = parseDotEnv(trimmed)
        let yamlParsed = parseYAML(trimmed)
        if yamlParsed.count > envParsed.count {
            return ("yaml", yamlParsed)
        }
        if !envParsed.isEmpty {
            return ("env", envParsed)
        }
        if !yamlParsed.isEmpty {
            return ("yaml", yamlParsed)
        }
        return ("env", [:])
    }

    @discardableResult
    public func purgeExpired(now: Date = Date()) -> Int {
        let fm = FileManager.default
        guard let urls = try? fm.contentsOfDirectory(at: directoryURL, includingPropertiesForKeys: nil) else {
            return 0
        }
        var removed = 0
        for url in urls where url.pathExtension == "json" {
            if let slot = try? CanonicalJSON.decode(EphemeralConfigSlot.self, from: url),
               slot.isExpired(asOf: now)
            {
                if (try? fm.removeItem(at: url)) != nil {
                    removed += 1
                }
            }
        }
        return removed
    }

    /// Immediately purges all `task`-scoped slots bound to `taskId` with `purgeOnTaskDone == true`.
    @discardableResult
    public func purgeForCompletedTask(taskId: String) -> Int {
        let fm = FileManager.default
        guard let urls = try? fm.contentsOfDirectory(at: directoryURL, includingPropertiesForKeys: nil) else {
            return 0
        }
        var removed = 0
        for url in urls where url.pathExtension == "json" {
            if let slot = try? CanonicalJSON.decode(EphemeralConfigSlot.self, from: url),
               slot.scope == .task,
               slot.taskId == taskId,
               slot.purgeOnTaskDone
            {
                if (try? fm.removeItem(at: url)) != nil {
                    removed += 1
                }
            }
        }
        return removed
    }

    public func list(
        scope: EphemeralConfigScope? = nil,
        taskId: String? = nil,
        projectId: String? = nil,
        now: Date = Date()
    ) throws -> [EphemeralConfigSlot] {
        purgeExpired(now: now)
        let fm = FileManager.default
        guard fm.fileExists(atPath: directoryURL.path),
              let urls = try? fm.contentsOfDirectory(at: directoryURL, includingPropertiesForKeys: nil)
        else { return [] }
        var slots: [EphemeralConfigSlot] = []
        for url in urls where url.pathExtension == "json" {
            if let slot = try? CanonicalJSON.decode(EphemeralConfigSlot.self, from: url),
               !slot.isExpired(asOf: now)
            {
                if let scope, slot.scope != scope { continue }
                if let taskId, slot.taskId != taskId { continue }
                if let projectId, slot.projectId != projectId { continue }
                slots.append(slot)
            }
        }
        return slots.sorted { lhs, rhs in
            if lhs.status != rhs.status {
                return lhs.status == .pending
            }
            return lhs.updatedAt > rhs.updatedAt
        }
    }

    /// Returns slots visible to a task: its own `task`-scoped slots + its project's `project`-scoped slots.
    public func listVisibleForTask(taskId: String, projectId: String?, secondaryProjectIds: [String] = [], now: Date = Date()) throws -> [EphemeralConfigSlot] {
        var allowedProjects = Set<String>()
        if let projectId, !projectId.isEmpty {
            allowedProjects.insert(projectId)
        }
        for pid in secondaryProjectIds where !pid.isEmpty {
            allowedProjects.insert(pid)
        }
        let all = try list(now: now)
        return all.filter { slot in
            switch slot.scope {
            case .task:
                return slot.taskId == taskId
            case .project:
                guard let sp = slot.projectId, !sp.isEmpty else { return false }
                return allowedProjects.contains(sp)
            case .global:
                return false
            }
        }
    }

    public func get(id: String, now: Date = Date()) throws -> EphemeralConfigSlot? {
        purgeExpired(now: now)
        let url = try fileURL(for: id)
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }
        let slot = try CanonicalJSON.decode(EphemeralConfigSlot.self, from: url)
        if slot.isExpired(asOf: now) {
            try? FileManager.default.removeItem(at: url)
            return nil
        }
        return slot
    }

    @discardableResult
    public func requestSlot(
        id: String?,
        title: String?,
        notes: String = "",
        kind: EphemeralConfigKind = .env,
        scope: EphemeralConfigScope = .task,
        taskId: String? = nil,
        projectId: String? = nil,
        purgeOnTaskDone: Bool = true,
        fileExtension: String? = nil,
        fields: [EphemeralConfigField] = [],
        ttlSeconds: Int = EphemeralConfigStore.defaultTTLSeconds,
        now: Date = Date()
    ) throws -> EphemeralConfigSlot {
        try ensureDirectory()
        purgeExpired(now: now)

        let resolvedID = try Self.validateID(id.flatMap { $0.isEmpty ? nil : $0 } ?? Self.generateID())
        let existing = try get(id: resolvedID, now: now)
        if let existing {
            guard existing.kind == kind, existing.scope == scope,
                  scope != .task || existing.taskId == taskId,
                  scope != .project || existing.projectId == projectId else {
                throw PiTaskError.conflict("Secret slot already belongs to a different owner or kind. Use another ID.")
            }
            let plainKeys = Set(existing.fields.filter { !$0.sensitive }.map(\.key))
            for field in fields where !field.sensitive && !plainKeys.contains(field.key) {
                guard existing.values[field.key] == nil else {
                    throw PiTaskError.conflict("Cannot change a saved secret to plaintext. Use another slot.")
                }
            }
        }

        let nowStr = ISO8601Clock.nowString(date: now)
        let clampedTTL = min(max(ttlSeconds, 60), 30 * 86_400)
        let expiresStr = ISO8601Clock.nowString(date: now.addingTimeInterval(TimeInterval(clampedTTL)))

        var preservedValues: [String: String] = existing?.values ?? [:]
        for field in fields where !field.defaultValue.isEmpty && (preservedValues[field.key]?.isEmpty ?? true) {
            preservedValues[field.key] = field.defaultValue
        }

        let resolvedTitle = (title?.trimmingCharacters(in: .whitespacesAndNewlines)).flatMap { $0.isEmpty ? nil : $0 }
            ?? existing?.title
            ?? resolvedID
        let resolvedExt = (fileExtension?.trimmingCharacters(in: .whitespacesAndNewlines)).flatMap { $0.isEmpty ? nil : $0 }
            ?? (kind == .env ? "env" : "txt")

        var slot = EphemeralConfigSlot(
            id: resolvedID,
            title: resolvedTitle,
            notes: notes.isEmpty ? (existing?.notes ?? "") : notes,
            kind: kind,
            scope: scope,
            taskId: taskId ?? existing?.taskId,
            projectId: projectId ?? existing?.projectId,
            purgeOnTaskDone: purgeOnTaskDone,
            fileExtension: resolvedExt,
            fields: fields.isEmpty ? (existing?.fields ?? []) : fields,
            values: preservedValues,
            fileContent: existing?.fileContent ?? "",
            status: .pending,
            ttlSeconds: clampedTTL,
            createdAt: existing?.createdAt ?? nowStr,
            updatedAt: nowStr,
            expiresAt: expiresStr
        )
        if slot.missingRequiredKeys.isEmpty && ((kind == .env && !slot.resolvedEnvMap.isEmpty) || (kind == .file && !slot.fileContent.isEmpty)) {
            slot.status = .ready
        }

        try persist(slot)
        return slot
    }

    @discardableResult
    public func saveHumanInput(
        id: String,
        title: String? = nil,
        values: [String: String]? = nil,
        fileContent: String? = nil,
        ttlSeconds: Int? = nil,
        now: Date = Date()
    ) throws -> EphemeralConfigSlot {
        guard var slot = try get(id: id, now: now) else {
            throw PiTaskError.notFound("Secret slot '\(id)' does not exist or has expired.")
        }
        if let title, !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            slot.title = title.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        if let values {
            slot.values = values
        }
        if let fileContent {
            slot.fileContent = fileContent
        }
        let nextTTL = min(max(ttlSeconds ?? slot.ttlSeconds, 60), 30 * 86_400)
        slot.ttlSeconds = nextTTL
        slot.updatedAt = ISO8601Clock.nowString(date: now)
        slot.expiresAt = ISO8601Clock.nowString(date: now.addingTimeInterval(TimeInterval(nextTTL)))
        slot.status = slot.missingRequiredKeys.isEmpty ? .ready : .pending
        try persist(slot)
        return slot
    }

    @discardableResult
    public func extendTTL(id: String, addSeconds: Int, now: Date = Date()) throws -> EphemeralConfigSlot {
        guard var slot = try get(id: id, now: now) else {
            throw PiTaskError.notFound("Secret slot '\(id)' does not exist or has expired.")
        }
        let baseDate = max(ISO8601Clock.parse(slot.expiresAt) ?? now, now)
        let newExpiry = baseDate.addingTimeInterval(TimeInterval(max(60, addSeconds)))
        slot.updatedAt = ISO8601Clock.nowString(date: now)
        slot.expiresAt = ISO8601Clock.nowString(date: newExpiry)
        try persist(slot)
        return slot
    }

    @discardableResult
    public func delete(id: String) throws -> Bool {
        let url = try fileURL(for: id)
        guard FileManager.default.fileExists(atPath: url.path) else { return false }
        try FileManager.default.removeItem(at: url)
        return true
    }

    @discardableResult
    public func deleteAll() -> Int {
        let fm = FileManager.default
        guard let urls = try? fm.contentsOfDirectory(at: directoryURL, includingPropertiesForKeys: nil) else {
            return 0
        }
        var count = 0
        for url in urls where url.pathExtension == "json" {
            if (try? fm.removeItem(at: url)) != nil {
                count += 1
            }
        }
        return count
    }

    private func persist(_ slot: EphemeralConfigSlot) throws {
        try ensureDirectory()
        let url = try fileURL(for: slot.id)
        try CanonicalJSON.atomicWrite(slot, to: url)
        try FileManager.default.setAttributes([.posixPermissions: NSNumber(value: Int16(0o600))], ofItemAtPath: url.path)
    }
}
