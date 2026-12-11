import Foundation

public enum JobScheduleKind: String, Codable, Sendable, CaseIterable {
    case interval
    case once
}

public enum JobInboxTrigger: String, Codable, Sendable, CaseIterable {
    case never
    case onFailure = "on_failure"
    case onNonEmptyOutput = "on_non_empty_output"
    case always
}

public enum JobStatus: String, Codable, Sendable, CaseIterable {
    case active
    case paused
    case done
    case cancelled
}

public struct JobRecord: Codable, Sendable, Equatable, Identifiable {
    public var id: String
    public var taskId: String?
    public var projectId: String
    public var title: String
    public var scheduleKind: JobScheduleKind
    public var intervalSeconds: Int
    public var nextRunAt: String
    public var untilAt: String
    public var maxRuns: Int
    public var runCount: Int
    public var shellCommand: String
    public var workingDirectory: String
    public var inboxTrigger: JobInboxTrigger
    public var wakeOverride: WakeOverride
    public var status: JobStatus
    public var lastRunAt: String
    public var lastStatus: String
    public var lastSummary: String
    public var actor: String
    public var createdAt: String
    public var updatedAt: String

    enum CodingKeys: String, CodingKey {
        case id
        case taskId = "task_id"
        case projectId = "project_id"
        case title
        case scheduleKind = "schedule_kind"
        case intervalSeconds = "interval_seconds"
        case nextRunAt = "next_run_at"
        case untilAt = "until_at"
        case maxRuns = "max_runs"
        case runCount = "run_count"
        case shellCommand = "shell_command"
        case workingDirectory = "working_directory"
        case inboxTrigger = "inbox_trigger"
        case wakeOverride = "wake_override"
        case status
        case lastRunAt = "last_run_at"
        case lastStatus = "last_status"
        case lastSummary = "last_summary"
        case actor
        case createdAt = "created_at"
        case updatedAt = "updated_at"
    }
}

public struct JobRunRecord: Codable, Sendable, Equatable, Identifiable {
    public var id: Int64
    public var jobId: String
    public var status: String
    public var exitCode: Int32?
    public var durationMs: Int
    public var summary: String
    public var logPath: String
    public var inboxId: Int64?
    public var startedAt: String
    public var createdAt: String

    enum CodingKeys: String, CodingKey {
        case id
        case jobId = "job_id"
        case status
        case exitCode = "exit_code"
        case durationMs = "duration_ms"
        case summary
        case logPath = "log_path"
        case inboxId = "inbox_id"
        case startedAt = "started_at"
        case createdAt = "created_at"
    }
}
