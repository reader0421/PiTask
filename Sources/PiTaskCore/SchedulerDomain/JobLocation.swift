import Foundation

public struct JobLocation: Sendable {
    public let directory: URL
    public let script: URL?
    public let taskTitle: String?
    public let projectName: String?
    public let ancestorTitle: String?
}

extension SchedulerEngine {
    nonisolated func workingDirectory(for job: JobRecord) -> String {
        if !job.workingDirectory.isEmpty { return (job.workingDirectory as NSString).expandingTildeInPath }
        if let id = job.taskId, let task = try? env.tasks.getTask(id) {
            return env.paths.resolveRelativeDataPath(task.path).path
        }
        return env.paths.dataDir.path
    }

    public nonisolated func location(for job: JobRecord) -> JobLocation {
        let directory = URL(fileURLWithPath: workingDirectory(for: job), isDirectory: true).absoluteURL
        let source = job.taskId.flatMap { try? env.tasks.taskWithProjectSource($0) }
        let task = source?.task
        let project = job.projectId.isEmpty ? task?.projectId ?? "" : job.projectId
        let ancestor = job.projectId.isEmpty ? source?.ancestor?.title : nil
        let name = project.isEmpty ? nil : ((try? env.projects.find(project))?.name ?? project)
        return JobLocation(directory: directory, script: Self.literalScript(job.shellCommand, in: directory),
                           taskTitle: task?.title, projectName: name, ancestorTitle: ancestor)
    }

    // Recognize only a literal script at the start of a command. Never evaluate shell expressions.
    nonisolated static func literalScript(_ command: String, in directory: URL) -> URL? {
        let prefix = #"^\h*(?:(?:/[\w./-]+/)?(?:python[0-9.]*|bash|sh|zsh|ruby|perl|node|swift)\h+(?:(?:-B|-u|--)\h+)?)?"#
        let token = #"('[^'\n]+'|"[^"$`\\\n]+"|[\w./+~-]+)(?=\s|$)"#
        guard let re = try? NSRegularExpression(pattern: prefix + token),
              let match = re.firstMatch(in: command, range: NSRange(command.startIndex..., in: command)),
              let range = Range(match.range(at: 1), in: command) else { return nil }
        var path = String(command[range])
        if path.first == "'" || path.first == "\"" { path = String(path.dropFirst().dropLast()) }
        else if path.hasPrefix("~/") { path = (path as NSString).expandingTildeInPath }
        guard ["py", "sh", "bash", "zsh", "rb", "pl", "js", "mjs", "swift"].contains((path as NSString).pathExtension) else { return nil }
        return URL(fileURLWithPath: path, isDirectory: false, relativeTo: directory).absoluteURL
    }
}
