import Foundation

/// Redacts sensitive plaintext values (and their URL-encoded / Base64 variants) from child process outputs.
public enum SecretRedactor {
    public struct Rule: Sendable, Equatable {
        public let needle: String
        public let replacement: String
    }

    public static func buildRules(from slot: EphemeralConfigSlot) -> [Rule] {
        var rules: [Rule] = []
        var seen = Set<Data>()

        func addVariants(key: String, rawValue: String) {
            guard !rawValue.isEmpty else { return }
            let token = "[REDACTED:\(key)]"

            let candidates: [String] = [
                rawValue,
                rawValue.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? "",
                Data(rawValue.utf8).base64EncodedString(),
            ]
            for candidate in candidates where !candidate.isEmpty {
                if seen.insert(Data(candidate.utf8)).inserted {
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
                for (k, v) in parsed {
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
        let stream = StreamingSecretRedactor(rules: rules)
        let start = stream.process(chunk: Data(text.utf8))
        let tail = stream.finish()
        return (start + tail.text, tail.redactedCount)
    }
}

/// Match original bytes only. A chunk, newline or output limit may fall inside a
/// credential. Hold any undecided prefix until it can be matched or rejected.
public final class StreamingSecretRedactor: @unchecked Sendable {
    private struct Pattern {
        let bytes: [UInt8]
        let replacement: [UInt8]
    }

    private let lock = NSLock()
    private let patterns: [UInt8: [Pattern]]
    private var pending: [UInt8] = []
    private var redactedCount = 0

    public init(rules: [SecretRedactor.Rule]) {
        let ordered = rules.filter { !$0.needle.isEmpty }
            .map { Pattern(bytes: Array($0.needle.utf8), replacement: Array($0.replacement.utf8)) }
            .sorted { $0.bytes.count > $1.bytes.count }
        patterns = Dictionary(grouping: ordered) { $0.bytes[0] }
    }

    public func process(chunk: Data) -> String {
        guard !chunk.isEmpty else { return "" }
        return lock.withLock {
            pending.append(contentsOf: chunk)
            if let lf = pending.lastIndex(of: 0x0A) {
                return drain(through: lf + 1, atEOF: false)
            }
            guard pending.count > 4096 else { return "" }
            // Keep an incomplete UTF-8 scalar for the next read.
            var end = pending.count - 3
            while end > 0, pending[end] & 0xC0 == 0x80 { end -= 1 }
            return drain(through: end, atEOF: false)
        }
    }

    public func finish() -> (text: String, redactedCount: Int) {
        lock.withLock { (drain(through: pending.count, atEOF: true), redactedCount) }
    }

    private func drain(through end: Int, atEOF: Bool) -> String {
        var output: [UInt8] = []
        var start = 0
        var index = 0
        scan: while index < end {
            if let candidates = patterns[pending[index]] {
                for pattern in candidates {
                    let suffix = pending[index...]
                    if suffix.count < pattern.bytes.count {
                        if !atEOF && pattern.bytes.starts(with: suffix) { break scan }
                    } else if suffix.starts(with: pattern.bytes) {
                        output.append(contentsOf: pending[start..<index])
                        output.append(contentsOf: pattern.replacement)
                        redactedCount += 1
                        index += pattern.bytes.count
                        start = index
                        continue scan
                    }
                }
            }
            index += 1
        }
        output.append(contentsOf: pending[start..<index])
        pending.removeFirst(index)
        return String(decoding: output, as: UTF8.self)
    }
}
