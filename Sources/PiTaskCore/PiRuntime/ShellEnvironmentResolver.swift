import Foundation

/// Resolves the user's real login shell `PATH` so GUI `.app` launches (Finder/Dock/Spotlight)
/// can locate `pi`, `node`, `bun`, `git`, `rg`, and `pitask` identically to Terminal.
public final class ShellEnvironmentResolver: @unchecked Sendable {
    public static let shared = ShellEnvironmentResolver()

    private let lock = NSLock()
    private var cachedPATH: String?

    public init() {}

    /// Extracts login shell `PATH` once via `/bin/zsh -lic` and appends standard fallback directories.
    public func resolvedPATH(additionalDirs: [String] = [], forceRefresh: Bool = false) -> String {
        lock.lock()
        let cached = cachedPATH
        lock.unlock()

        let basePATH: String
        if !forceRefresh, let cached {
            basePATH = cached
        } else {
            let extracted = Self.extractLoginShellPATH() ?? ProcessInfo.processInfo.environment["PATH"] ?? "/usr/bin:/bin:/usr/sbin:/sbin"
            lock.lock()
            cachedPATH = extracted
            lock.unlock()
            basePATH = extracted
        }

        let home = FileManager.default.homeDirectoryForCurrentUser.path
        let fallbacks: [String] = [
            "\(home)/.local/bin",
            "/opt/homebrew/bin",
            "/opt/homebrew/sbin",
            "/usr/local/bin",
            "\(home)/.bun/bin",
            "\(home)/.cargo/bin",
            "/usr/bin",
            "/bin",
            "/usr/sbin",
            "/sbin",
        ]

        var ordered: [String] = []
        var seen = Set<String>()
        for entry in additionalDirs + basePATH.split(separator: ":").map(String.init) + fallbacks {
            let clean = entry.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !clean.isEmpty, seen.insert(clean).inserted else { continue }
            ordered.append(clean)
        }
        return ordered.joined(separator: ":")
    }

    /// Builds a complete child process environment with the resolved login `PATH` and optional overrides.
    public func childEnvironment(
        overrides: [String: String] = [:],
        additionalPathDirs: [String] = []
    ) -> [String: String] {
        var env = ProcessInfo.processInfo.environment
        env["PATH"] = resolvedPATH(additionalDirs: additionalPathDirs)
        for (k, v) in overrides {
            env[k] = v
        }
        return env
    }

    /// Resolves an executable name (e.g. `pi` or `pitask`) using the login shell `PATH`.
    public func resolveExecutable(_ binary: String, additionalPathDirs: [String] = []) -> String? {
        let trimmed = binary.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        if trimmed.contains("/") {
            let expanded = (trimmed as NSString).expandingTildeInPath
            return FileManager.default.isExecutableFile(atPath: expanded) ? expanded : nil
        }
        let pathStr = resolvedPATH(additionalDirs: additionalPathDirs)
        for dir in pathStr.split(separator: ":").map(String.init) {
            let candidate = URL(fileURLWithPath: dir, isDirectory: true)
                .appendingPathComponent(trimmed, isDirectory: false).path
            if FileManager.default.isExecutableFile(atPath: candidate) {
                return candidate
            }
        }
        return nil
    }

    private static func extractLoginShellPATH() -> String? {
        let startMarker = "__PITASK_PATH_START__"
        let endMarker = "__PITASK_PATH_END__"

        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/zsh")
        process.arguments = ["-lic", "printf '\(startMarker)%s\(endMarker)' \"$PATH\""]

        let outPipe = Pipe()
        process.standardOutput = outPipe
        process.standardError = Pipe()
        process.standardInput = FileHandle.nullDevice

        do {
            try process.run()
        } catch {
            return nil
        }

        // Guard against misbehaving interactive shell profiles hanging indefinitely
        let deadline = Date().addingTimeInterval(3.0)
        while process.isRunning && Date() < deadline {
            Thread.sleep(forTimeInterval: 0.02)
        }
        if process.isRunning {
            process.terminate()
            return nil
        }

        let data = outPipe.fileHandleForReading.readDataToEndOfFile()
        guard let output = String(data: data, encoding: .utf8),
              let startRange = output.range(of: startMarker),
              let endRange = output.range(of: endMarker, range: startRange.upperBound..<output.endIndex)
        else {
            return nil
        }
        let extracted = String(output[startRange.upperBound..<endRange.lowerBound])
        return extracted.isEmpty ? nil : extracted
    }
}
