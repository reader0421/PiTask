import Foundation

/// Pi RPC's set_model is session-only. Share the native global preference with Pi's /model picker.
public struct PiDefaultModelStore: Sendable {
    private let file: URL

    public init(settingsFile: URL? = nil) {
        let override = ProcessInfo.processInfo.environment["PI_CODING_AGENT_DIR"] ?? ""
        let directory = override.isEmpty ? "~/.pi/agent" : override
        file = settingsFile ?? URL(fileURLWithPath: (directory as NSString).expandingTildeInPath)
            .appendingPathComponent("settings.json")
    }

    private func settings() throws -> [String: Any] {
        let data: Data
        do { data = try Data(contentsOf: file) }
        catch let e as CocoaError where e.code == .fileReadNoSuchFile { return [:] }
        guard let values = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw CocoaError(.fileReadCorruptFile)
        }
        return values
    }

    public func defaultID() throws -> String? {
        let values = try settings()
        guard let provider = values["defaultProvider"] as? String, let model = values["defaultModel"] as? String else { return nil }
        return "\(provider)/\(model)"
    }

    public func setDefault(_ model: PiModelInfo) throws {
        let fm = FileManager.default
        try fm.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        // Match Pi's proper-lockfile directory convention. Never remove another writer's lock.
        let lock = file.appendingPathExtension("lock")
        try fm.createDirectory(at: lock, withIntermediateDirectories: false)
        defer { try? fm.removeItem(at: lock) }
        var values = try settings()
        values["defaultProvider"] = model.provider
        values["defaultModel"] = model.modelId
        let data = try JSONSerialization.data(withJSONObject: values, options: [.prettyPrinted, .withoutEscapingSlashes])
        let target = file.resolvingSymlinksInPath()
        let temp = target.deletingLastPathComponent().appendingPathComponent(".settings-\(UUID().uuidString).tmp")
        guard fm.createFile(atPath: temp.path, contents: nil, attributes: [.posixPermissions: 0o600]) else {
            throw CocoaError(.fileWriteNoPermission)
        }
        defer { try? fm.removeItem(at: temp) }
        try (data + Data([10])).write(to: temp)
        if rename(temp.path, target.path) != 0 { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
    }
}
