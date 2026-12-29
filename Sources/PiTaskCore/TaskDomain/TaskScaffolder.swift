import Foundation

/// Manages the clean English directory scaffold under `<PiTaskData>/tasks/`.
public enum TaskScaffolder {
    static func validateID(_ id: String) throws {
        guard !id.isEmpty, !id.contains("/"), !id.contains("\0"), id != ".", id != ".." else {
            throw PiTaskError.invalidInput("Invalid task ID.")
        }
    }

    /// Produces a safe, deterministic folder name segment from a task title.
    public static func sanitizeTitle(_ raw: String) -> String {
        let forbidden = CharacterSet(charactersIn: "/\\:*?\"<>|\r\n\t\0")
        let filteredScalars = raw.unicodeScalars.map { scalar -> Character in
            if forbidden.contains(scalar) || CharacterSet.controlCharacters.contains(scalar) {
                return "-"
            }
            return Character(scalar)
        }
        var cleaned = String(filteredScalars)
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: " ", with: "-")
        while cleaned.contains("--") {
            cleaned = cleaned.replacingOccurrences(of: "--", with: "-")
        }
        cleaned = cleaned.trimmingCharacters(in: CharacterSet(charactersIn: ".-"))
        if cleaned.count > 64 {
            cleaned = String(cleaned.prefix(64)).trimmingCharacters(in: CharacterSet(charactersIn: ".-"))
        }
        return cleaned.isEmpty ? "task" : cleaned
    }

    public static func folderName(id: String, title: String) -> String {
        "\(id)-\(sanitizeTitle(title))"
    }

    /// Immutable flat relative path under `<PiTaskData>`: `tasks/<task-id>`.
    public static func flatRelativePath(id: String) -> String {
        "tasks/\(id)"
    }

    /// Computes relative path under `<PiTaskData>`.
    /// All newly created tasks and subtasks use the immutable flat path `tasks/<task-id>`.
    public static func relativePath(
        id: String,
        title: String,
        status: TaskStatus,
        parentRelativePath: String?
    ) -> String {
        flatRelativePath(id: id)
    }

    /// Creates `<taskDir>/`, `<taskDir>/artifacts/`, `<taskDir>/scratch/`, and `<taskDir>/README.md`.
    @discardableResult
    public static func scaffoldDirectory(
        paths: PiTaskPaths,
        relativePath: String,
        taskId: String,
        title: String,
        goal: String = "",
        projectSlug: String? = nil
    ) throws -> URL {
        let fm = FileManager.default
        let dirURL = paths.resolveRelativeDataPath(relativePath)
        let artifactsURL = dirURL.appendingPathComponent("artifacts", isDirectory: true)
        let scratchURL = dirURL.appendingPathComponent("scratch", isDirectory: true)
        do {
            try fm.createDirectory(at: artifactsURL, withIntermediateDirectories: true)
            try fm.createDirectory(at: scratchURL, withIntermediateDirectories: true)
        } catch {
            throw PiTaskError.ioError("Failed to scaffold task directory \(dirURL.path): \(error.localizedDescription)")
        }

        let readmeURL = dirURL.appendingPathComponent("README.md", isDirectory: false)
        if !fm.fileExists(atPath: readmeURL.path) {
            var lines: [String] = [
                "# \(title)",
                "",
                "- **Task ID**: `\(taskId)`",
            ]
            if let projectSlug, !projectSlug.isEmpty {
                lines.append("- **Project**: `\(projectSlug)`")
            }
            lines.append("")
            lines.append("## Goal")
            lines.append("")
            lines.append(goal.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "_Describe the task goal, constraints, and acceptance criteria here._" : goal)
            lines.append("")
            let content = lines.joined(separator: "\n")
            do {
                try content.write(to: readmeURL, atomically: true, encoding: .utf8)
            } catch {
                throw PiTaskError.ioError("Failed to write task README.md at \(readmeURL.path): \(error.localizedDescription)")
            }
        }
        return dirURL
    }

    /// Moves a root task directory when its status changes (`todo` <-> `active` <-> `done` <-> `archived`).
    @discardableResult
    public static func moveRootTaskDirectoryIfNeeded(
        paths: PiTaskPaths,
        fromRelativePath oldRelative: String,
        toRelativePath newRelative: String
    ) throws -> Bool {
        guard oldRelative != newRelative else { return false }
        let fm = FileManager.default
        let srcURL = paths.resolveRelativeDataPath(oldRelative)
        let dstURL = paths.resolveRelativeDataPath(newRelative)
        guard fm.fileExists(atPath: srcURL.path) else { return false }
        guard !fm.fileExists(atPath: dstURL.path) else {
            throw PiTaskError.conflict("Target task directory already exists: \(dstURL.path)")
        }
        do {
            try fm.createDirectory(at: dstURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            try fm.moveItem(at: srcURL, to: dstURL)
            return true
        } catch {
            throw PiTaskError.ioError("Failed to move task directory from \(srcURL.path) to \(dstURL.path): \(error.localizedDescription)")
        }
    }
}
