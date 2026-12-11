import Foundation

/// Deterministic JSON encoding, atomic file writing, and ISO-8601 UTC timestamp formatting.
public enum CanonicalJSON {
    public static func encodePretty<T: Encodable>(_ value: T) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        var data = try encoder.encode(value)
        data.append(0x0A)
        return data
    }

    public static func encodeCompact<T: Encodable>(_ value: T) throws -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        let data = try encoder.encode(value)
        guard let text = String(data: data, encoding: .utf8) else {
            throw PiTaskError.ioError("Failed to encode UTF-8 JSON string.")
        }
        return text
    }

    public static func decode<T: Decodable>(_ type: T.Type, from url: URL) throws -> T {
        let data: Data
        do {
            data = try Data(contentsOf: url)
        } catch {
            throw PiTaskError.ioError("Failed to read file at \(url.path): \(error.localizedDescription)")
        }
        do {
            return try JSONDecoder().decode(type, from: data)
        } catch {
            throw PiTaskError.validationError("Invalid JSON in \(url.path): \(error.localizedDescription)")
        }
    }

    public static func decodeData<T: Decodable>(_ type: T.Type, from data: Data, context: String = "JSON") throws -> T {
        do {
            return try JSONDecoder().decode(type, from: data)
        } catch {
            throw PiTaskError.validationError("Invalid \(context): \(error.localizedDescription)")
        }
    }

    public static func atomicWrite<T: Encodable>(_ value: T, to url: URL) throws {
        let data = try encodePretty(value)
        try atomicWriteData(data, to: url)
    }

    public static func atomicWriteData(_ data: Data, to url: URL) throws {
        let fm = FileManager.default
        let parent = url.deletingLastPathComponent()
        do {
            try fm.createDirectory(at: parent, withIntermediateDirectories: true)
        } catch {
            throw PiTaskError.ioError("Failed to create parent directory \(parent.path): \(error.localizedDescription)")
        }

        let pid = ProcessInfo.processInfo.processIdentifier
        let tmpURL = parent.appendingPathComponent(".\(url.lastPathComponent).tmp.\(pid).\(UUID().uuidString)")
        do {
            try data.write(to: tmpURL, options: .atomic)
            _ = try fm.replaceItemAt(url, withItemAt: tmpURL, backupItemName: nil, options: [])
        } catch {
            try? fm.removeItem(at: tmpURL)
            throw PiTaskError.ioError("Failed to atomically write \(url.path): \(error.localizedDescription)")
        }
    }
}

/// UTC ISO-8601 clock producing deterministic second-precision timestamps (`YYYY-MM-DDTHH:mm:ssZ`).
public enum ISO8601Clock {
    public static func nowString(date: Date = Date()) -> String {
        let formatter = ISO8601DateFormatter()
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.formatOptions = [.withInternetDateTime]
        return formatter.string(from: date)
    }

    public static func parse(_ value: String) -> Date? {
        let formatter = ISO8601DateFormatter()
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let date = formatter.date(from: value) {
            return date
        }
        formatter.formatOptions = [.withInternetDateTime]
        return formatter.date(from: value)
    }

    public static func formatLocal(_ value: String, includeSeconds: Bool = true) -> String {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "" }
        guard let date = parse(trimmed) else {
            return trimmed.replacingOccurrences(of: "T", with: " ").replacingOccurrences(of: "Z", with: "")
        }
        let df = DateFormatter()
        df.locale = Locale(identifier: "en_US_POSIX")
        df.timeZone = .current
        df.dateFormat = includeSeconds ? "yyyy-MM-dd HH:mm:ss" : "yyyy-MM-dd HH:mm"
        return df.string(from: date)
    }

    public static func formatLocalShort(_ value: String) -> String {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "" }
        guard let date = parse(trimmed) else {
            return trimmed.replacingOccurrences(of: "T", with: " ").replacingOccurrences(of: "Z", with: "")
        }
        let df = DateFormatter()
        df.locale = Locale(identifier: "en_US_POSIX")
        df.timeZone = .current
        df.dateFormat = "MM-dd HH:mm"
        return df.string(from: date)
    }
}
