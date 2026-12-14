import Foundation

public enum TemporarySessionAction: Sendable {
    case promote(title: String, projectId: String, projectIds: [String])
    case discard
    case expire(days: Int)
}

/// Sessions and tasks share a transcript and RPC process, not a task lifecycle.
public enum StreamOwner: Sendable {
    case task(TaskRecord)
    case temporary(TemporarySessionRecord)

    public var path: String {
        switch self {
        case .task(let task): task.path
        case .temporary(let session): session.path
        }
    }

    var primaryProject: String {
        if case .task(let task) = self { return task.projectId }
        return ""
    }

    var isTemporary: Bool {
        if case .temporary = self { return true }
        return false
    }
}

extension PiTaskEnvironment {
    public func streamOwner(_ id: String) throws -> StreamOwner {
        if let task = try tasks.getTask(id) { return .task(task) }
        return .temporary(try sessions.require(id))
    }

    /// The workspace reads a shared presentation model. Never insert this projection
    /// in the tasks table, use it for task commands, or expose it as a task brief.
    public func workspaceBrief(_ id: String) throws -> TaskBrief {
        switch try streamOwner(id) {
        case .task: return try briefBuilder.build(taskId: id)
        case .temporary(let session):
            let now = Date()
            let slots = try secrets.listVisibleForTask(taskId: id, projectId: nil, now: now)
            let presentation = TaskRecord(id: id, parentId: nil, projectId: "", title: session.title,
                status: .active, wakePolicy: .manual, path: session.path, archiveNote: "", sortOrder: 0,
                createdAt: session.createdAt, updatedAt: session.updatedAt)
            return TaskBrief(task: presentation, taskDir: paths.resolveRelativeDataPath(session.path).path,
                readmeExcerpt: "", project: nil, parent: nil, children: [], milestones: [], recentCheckpoints: [],
                unreadInbox: [], activeLists: [], openTodos: [], availableSecrets: slots.map { $0.aiSafeSummary(asOf: now) },
                activeSegmentIndex: 1, lastHandoffNote: nil, lastHandoff: nil, lastHandoffSource: nil)
        }
    }
}
