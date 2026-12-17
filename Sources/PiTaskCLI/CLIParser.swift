import Foundation
import PiTaskCore

struct ParsedArgs {
    let positionals: [String]
    let options: [String: [String]]
    let flags: Set<String>
    let passthrough: [String]

    var jsonOutput: Bool {
        flags.contains("json")
    }

    func option(_ name: String) -> String? {
        options[name]?.last
    }

    func optionList(_ name: String) -> [String] {
        options[name] ?? []
    }

    func hasFlag(_ name: String) -> Bool {
        flags.contains(name)
    }

    func requireOption(_ name: String) throws -> String {
        guard let val = option(name), !val.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw PiTaskError.invalidInput("Missing required option --\(name)")
        }
        return val
    }

    func requirePositional(_ index: Int, label: String) throws -> String {
        guard index < positionals.count else {
            throw PiTaskError.invalidInput("Missing required argument <\(label)>")
        }
        return positionals[index]
    }
}

enum CLIParser {
    private static let knownBooleanFlags: Set<String> = [
        "json", "human", "help", "h", "all", "include-archived", "archived",
        "no-redact", "redact", "no-wake", "purge-on-done", "keep-on-done", "yes", "force",
        "harness-audit",
    ]

    static func parse(_ rawArgs: [String]) -> ParsedArgs {
        var positionals: [String] = []
        var options: [String: [String]] = [:]
        var flags: Set<String> = []
        var passthrough: [String] = []

        var i = 0
        while i < rawArgs.count {
            let arg = rawArgs[i]
            if arg == "--" {
                passthrough = Array(rawArgs[(i + 1)...])
                break
            }
            if arg == "-h" || arg == "--help" {
                flags.insert("help")
                i += 1
                continue
            }
            if arg.hasPrefix("--") {
                let body = String(arg.dropFirst(2))
                if let eqIdx = body.firstIndex(of: "=") {
                    let key = String(body[..<eqIdx])
                    let val = String(body[body.index(after: eqIdx)...])
                    options[key, default: []].append(val)
                    i += 1
                    continue
                }
                if knownBooleanFlags.contains(body) {
                    flags.insert(body)
                    i += 1
                    continue
                }
                if i + 1 < rawArgs.count, !rawArgs[i + 1].hasPrefix("--") {
                    options[body, default: []].append(rawArgs[i + 1])
                    i += 2
                } else {
                    flags.insert(body)
                    i += 1
                }
            } else {
                positionals.append(arg)
                i += 1
            }
        }

        return ParsedArgs(positionals: positionals, options: options, flags: flags, passthrough: passthrough)
    }
}

// MARK: - Standard CLI Output Envelopes

struct CLIEnvelope<DataPayload: Encodable>: Encodable {
    let ok: Bool
    let data: DataPayload
}

struct CLIErrorDetail: Encodable {
    let code: String
    let message: String
}

struct CLIErrorEnvelope: Encodable {
    let ok: Bool
    let error: CLIErrorDetail
}

enum CLIOutput {
    static func printJSON<T: Encodable>(_ payload: T) throws {
        let data = try CanonicalJSON.encodePretty(CLIEnvelope(ok: true, data: payload))
        if let text = String(data: data, encoding: .utf8) {
            FileHandle.standardOutput.write(Data(text.utf8))
        }
    }

    static func printError(_ error: Error, json: Bool) {
        let code: String
        let message: String
        if let discovery = error as? ProjectDiscoveryError {
            code = discovery.code
            message = discovery.localizedDescription
        } else if let pt = error as? PiTaskError {
            code = pt.code
            message = pt.localizedDescription
        } else {
            code = "internal_error"
            message = error.localizedDescription
        }

        if json {
            let envelope = CLIErrorEnvelope(ok: false, error: CLIErrorDetail(code: code, message: message))
            if let data = try? CanonicalJSON.encodePretty(envelope) {
                FileHandle.standardOutput.write(data)
                return
            }
        }
        FileHandle.standardError.write(Data("Error [\(code)]: \(message)\n".utf8))
    }
}
