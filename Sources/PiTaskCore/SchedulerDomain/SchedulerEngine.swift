import Darwin
import Foundation

/// 0-Token deterministic shell scheduler.
/// Strictly runs deterministic shell commands and optionally delivers results to Task Inbox
/// (reusing `InboxWakeCoordinator` when configured).
public actor SchedulerEngine {
    public nonisolated let env: PiTaskEnvironment
    private let wakeCoordinator: InboxWakeCoordinator?
    private let hookDispatcher: HookDispatcher?
    private var tickerTask: Task<Void, Never>?
    private var shuttingDown = false
    private var executions = [String: Task<ProcessTranscript, Error>]()

    public init(
        env: PiTaskEnvironment,
        wakeCoordinator: InboxWakeCoordinator? = nil,
        hookDispatcher: HookDispatcher? = nil
    ) {
        self.env = env
        self.wakeCoordinator = wakeCoordinator
        self.hookDispatcher = hookDispatcher
    }

    // MARK: - Job CRUD

    public nonisolated func listJobs(status: JobStatus? = nil, taskId: String? = nil) throws -> [JobRecord] {
        var clauses: [String] = []
        var bindings: [SQLiteValue] = []
        if let status {
            clauses.append("status = ?")
            bindings.append(.text(status.rawValue))
        }
        if let taskId {
            clauses.append("task_id = ?")
            bindings.append(.text(taskId))
        }
        let whereClause = clauses.isEmpty ? "" : " WHERE " + clauses.joined(separator: " AND ")
        let rows = try env.db.query("SELECT * FROM jobs\(whereClause) ORDER BY created_at DESC, id ASC;", bindings: bindings)
        return try rows.map(Self.decodeJob)
    }

    public nonisolated func getJob(_ id: String) throws -> JobRecord? {
        let rows = try env.db.query("SELECT * FROM jobs WHERE id = ?;", bindings: [.text(id)])
        return try rows.first.map(Self.decodeJob)
    }

    public nonisolated func requireJob(_ id: String) throws -> JobRecord {
        guard let job = try getJob(id) else {
            throw PiTaskError.notFound("Job not found: '\(id)'")
        }
        return job
    }

    @discardableResult
    public nonisolated func createJob(
        id customId: String? = nil,
        title: String,
        shellCommand: String,
        taskId: String? = nil,
        projectId: String = "",
        scheduleKind: JobScheduleKind = .interval,
        intervalSeconds: Int = 300,
        workingDirectory: String = "",
        inboxTrigger: JobInboxTrigger? = nil,
        wakeOverride: WakeOverride? = nil,
        maxRuns: Int = 0,
        actor: String = "cli",
        now: Date = Date()
    ) throws -> JobRecord {
        let cleanTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanCmd = shellCommand.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanTitle.isEmpty else { throw PiTaskError.invalidInput("Job title cannot be empty.") }
        guard !cleanCmd.isEmpty else { throw PiTaskError.invalidInput("Job shell_command cannot be empty.") }

        let resolvedInboxTrigger = inboxTrigger ?? (scheduleKind == .once ? .always : .onFailure)
        let resolvedWakeOverride = wakeOverride ?? (scheduleKind == .once ? .always : .inherit)

        let id = (customId?.trimmingCharacters(in: .whitespacesAndNewlines)).flatMap { $0.isEmpty ? nil : $0 }
            ?? "JOB-\(String(UUID().uuidString.prefix(8)).uppercased())"
        try Self.validateJobID(id)
        let clampedInterval = max(10, intervalSeconds)
        let nowStr = ISO8601Clock.nowString(date: now)
        let nextRunStr = ISO8601Clock.nowString(date: now.addingTimeInterval(TimeInterval(clampedInterval)))

        try env.snapshots.mutate(.jobs, in: env.db) {
            try env.snapshots.checkFirstJobWrite(env.db)
            try env.db.execute(
                """
                INSERT INTO jobs (id, task_id, project_id, title, schedule_kind, interval_seconds, next_run_at, until_at, max_runs, run_count, shell_command, working_directory, inbox_trigger, wake_override, status, last_run_at, last_status, last_summary, actor, created_at, updated_at)
                VALUES (?, ?, ?, ?, ?, ?, ?, '', ?, 0, ?, ?, ?, ?, 'active', '', '', '', ?, ?, ?);
                """,
                bindings: [
                    .text(id),
                    taskId.flatMap { $0.isEmpty ? nil : .text($0) } ?? .null,
                    .text(projectId),
                    .text(cleanTitle),
                    .text(scheduleKind.rawValue),
                    .integer(Int64(clampedInterval)),
                    .text(nextRunStr),
                    .integer(Int64(max(0, maxRuns))),
                    .text(cleanCmd),
                    .text(workingDirectory),
                    .text(resolvedInboxTrigger.rawValue),
                    .text(resolvedWakeOverride.rawValue),
                    .text(actor),
                    .text(nowStr),
                    .text(nowStr),
                ]
            )
        }
        return try requireJob(id)
    }

    @discardableResult
    public nonisolated func updateJobStatus(_ id: String, status: JobStatus, now: Date = Date()) throws -> JobRecord {
        let nowStr = ISO8601Clock.nowString(date: now)
        try env.snapshots.mutate(.jobs, in: env.db) {
            try env.db.execute(
                "UPDATE jobs SET status = ?, updated_at = ? WHERE id = ?;",
                bindings: [.text(status.rawValue), .text(nowStr), .text(id)]
            )
            guard try env.db.changes() > 0 else { throw PiTaskError.notFound("Job not found: '\(id)'") }
        }
        return try requireJob(id)
    }

    /// Rebinds a job to another live task so its inbox deliveries follow the new owner.
    @discardableResult
    public nonisolated func reassignJob(_ id: String, toTaskId: String, now: Date = Date()) throws -> JobRecord {
        let job = try requireJob(id)
        try env.tasks.requireLiveJobTarget(toTaskId, excluding: job.taskId)
        let nowStr = ISO8601Clock.nowString(date: now)
        try env.snapshots.mutate(.jobs, in: env.db) {
            try env.db.execute(
                "UPDATE jobs SET task_id = ?, updated_at = ? WHERE id = ?;",
                bindings: [.text(toTaskId), .text(nowStr), .text(id)]
            )
        }
        return try requireJob(id)
    }

    public nonisolated func listRuns(jobId: String, limit: Int = 30) throws -> [JobRunRecord] {
        _ = try requireJob(jobId)
        let rows = try env.db.query(
            "SELECT * FROM job_runs WHERE job_id = ? ORDER BY id DESC LIMIT ?;",
            bindings: [.text(jobId), .integer(Int64(max(1, limit)))]
        )
        return try rows.map(Self.decodeRun)
    }

    // MARK: - Ticker & Deterministic Execution

    public func startTicker(pollIntervalSeconds: Double = 15.0) {
        guard !shuttingDown, tickerTask == nil, pollIntervalSeconds.isFinite, pollIntervalSeconds > 0 else { return }
        tickerTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(pollIntervalSeconds))
                guard !Task.isCancelled else { break }
                await self?.tickOnce()
            }
        }
    }

    public func stopTicker() {
        tickerTask?.cancel()
        tickerTask = nil
    }

    public func shutdown() async {
        shuttingDown = true
        stopTicker()
        let active = Array(executions.values)
        for task in active { task.cancel() }
        for task in active { _ = await task.result }
    }

    public func tickOnce(now: Date = Date()) async {
        if let wakeCoordinator {
            await wakeCoordinator.releaseDeferredWakes(now: now)
        }
        guard let activeJobs = try? listJobs(status: .active) else { return }
        for job in activeJobs {
            guard !shuttingDown, !Task.isCancelled else { return }
            if let nextRun = ISO8601Clock.parse(job.nextRunAt), now >= nextRun {
                // Safety net for jobs whose owner was archived/finished outside the normal update path.
                if let ownerId = job.taskId, !ownerId.isEmpty,
                   let owner = try? env.tasks.requireTask(ownerId),
                   owner.status == .archived || owner.status == .done {
                    _ = try? env.tasks.pauseActiveJobs(
                        forTaskId: ownerId,
                        reason: "auto-paused: task \(ownerId) \(owner.status.rawValue)",
                        now: now
                    )
                    continue
                }
                _ = try? await run(jobId: job.id, timeoutSeconds: 120, now: now, scheduled: true)
            }
        }
    }

    @discardableResult
    public func runNow(jobId: String, timeoutSeconds: Double = 120.0, now: Date = Date()) async throws -> JobRunRecord {
        try await run(jobId: jobId, timeoutSeconds: timeoutSeconds, now: now, scheduled: false)
    }

    private static func validateJobID(_ id: String) throws {
        guard !id.contains("/"), !id.contains("\0"), id != ".", id != ".." else {
            throw PiTaskError.invalidInput("Invalid job ID.")
        }
    }

    private func run(jobId: String, timeoutSeconds: Double, now: Date, scheduled: Bool) async throws -> JobRunRecord {
        try Task.checkCancellation()
        guard !shuttingDown else { throw CancellationError() }
        try Self.validateJobID(jobId)
        // A job can also be started by another process via CLI or MCP. An OS lock
        // releases on exit/crash and leaves different jobs free to run concurrently.
        let lockURL = env.paths.jobLogsDir.appendingPathComponent(".\(jobId).lock")
        let fd = open(lockURL.path, O_RDWR | O_CREAT | O_CLOEXEC | O_NOFOLLOW, 0o600)
        guard fd >= 0 else { throw PiTaskError.ioError("Cannot open job lock.") }
        defer { close(fd) }
        guard flock(fd, LOCK_EX | LOCK_NB) == 0 else { throw PiTaskError.conflict("Job is already running.") }
        let job = try requireJob(jobId)
        if scheduled {
            guard job.status == .active, let due = ISO8601Clock.parse(job.nextRunAt), now >= due else {
                throw PiTaskError.conflict("Job is no longer due.")
            }
        }
        let startedAt = ISO8601Clock.nowString(date: now)
        let startMonotonic = ProcessInfo.processInfo.systemUptime

        let cwd = workingDirectory(for: job)

        let command = TimedProcess(executable: "/bin/zsh", arguments: ["-lc", job.shellCommand],
                                   workingDirectory: URL(fileURLWithPath: cwd, isDirectory: true),
                                   environment: ShellEnvironmentResolver.shared.childEnvironment(), timeout: timeoutSeconds)
        let execution = Task { try await command.runLogged() }
        executions[jobId] = execution
        defer { executions[jobId] = nil }
        let execResult: ProcessTranscript
        do {
            execResult = try await withTaskCancellationHandler {
                try await execution.value
            } onCancel: {
                execution.cancel()
            }
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            var failure = ProcessTranscript.Stream()
            failure.append(Data(error.localizedDescription.utf8), limit: 65536)
            execResult = ProcessTranscript(exitCode: -1, stdout: .init(), stderr: failure)
        }
        let durationMs = Int((ProcessInfo.processInfo.systemUptime - startMonotonic) * 1000)
        let statusStr = execResult.exitCode == 0 ? "ok" : "error"
        let combinedOutput = [execResult.stdout.summaryText, execResult.stderr.summaryText]
            .filter { !$0.isEmpty }
            .joined(separator: "\n")

        let summary: String
        if combinedOutput.isEmpty {
            summary = "exit=\(execResult.exitCode) (\(durationMs)ms)"
        } else {
            summary = String(combinedOutput.prefix(300))
        }

        // Write full log file under logs/jobs/
        try? FileManager.default.createDirectory(at: env.paths.jobLogsDir, withIntermediateDirectories: true)
        let safeTs = startedAt.replacingOccurrences(of: ":", with: "-")
        let logFile = env.paths.jobLogsDir.appendingPathComponent("\(job.id)-\(safeTs)-\(UUID().uuidString).log")
        let header = """
        # Job: \(job.id) (\(job.title))
        # Started: \(startedAt) | Exit: \(execResult.exitCode) | Duration: \(durationMs)ms
        # Command: \(job.shellCommand)

        --- STDOUT ---
        """
        let logFD = open(logFile.path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
        if logFD >= 0 {
            let file = FileHandle(fileDescriptor: logFD, closeOnDealloc: true)
            defer { try? file.close() }
            try? execResult.write(to: file, header: header + "\n", separator: "\n\n--- STDERR ---\n")
        }

        // Optional Inbox delivery based on `inbox_trigger`
        var deliveredInboxId: Int64?
        let shouldDeliverInbox: Bool
        switch job.inboxTrigger {
        case .never:
            shouldDeliverInbox = false
        case .onFailure:
            shouldDeliverInbox = execResult.exitCode != 0
        case .onNonEmptyOutput:
            shouldDeliverInbox = !combinedOutput.isEmpty
        case .always:
            shouldDeliverInbox = true
        }

        if shouldDeliverInbox, let targetTaskId = job.taskId, !targetTaskId.isEmpty {
            let inboxRes = try env.tasks.sendInbox(
                toTaskId: targetTaskId,
                fromTaskId: "scheduler:\(job.id)",
                kind: execResult.exitCode == 0 ? .report : .alert,
                summary: "[\(job.title)] \(summary)",
                ref: "job:\(job.id)",
                level: execResult.exitCode == 0 ? .ok : .error,
                actor: "scheduler"
            )
            deliveredInboxId = inboxRes.message.id
            if let wakeCoordinator {
                _ = try? await wakeCoordinator.handleInboxArrival(inboxRes, wakeOverride: job.wakeOverride)
            }
        }

        if execResult.exitCode != 0, let hookDispatcher {
            hookDispatcher.dispatch(
                event: "scheduler.job_failed",
                projectId: job.projectId,
                taskId: job.taskId ?? "",
                payload: [
                    "job_id": .string(job.id),
                    "title": .string(job.title),
                    "exit_code": .number(Double(execResult.exitCode)),
                    "summary": .string(summary),
                ]
            )
        }

        // Persist run & advance schedule
        let finishNow = Date()
        let finishStr = ISO8601Clock.nowString(date: finishNow)
        let nextRunAt = ISO8601Clock.nowString(date: finishNow.addingTimeInterval(TimeInterval(max(10, job.intervalSeconds))))

        let runId: Int64 = try env.snapshots.mutate(.jobs, in: env.db) {
            // A pause/cancel may have been committed while the process ran.
            let latest = try requireJob(job.id)
            let nextRunCount = latest.runCount + 1
            var nextStatus = latest.status
            if latest.status != .cancelled && (latest.scheduleKind == .once || (latest.maxRuns > 0 && nextRunCount >= latest.maxRuns)) {
                nextStatus = .done
            }
            try env.db.execute(
                """
                INSERT INTO job_runs (job_id, status, exit_code, duration_ms, summary, log_path, inbox_id, started_at, created_at)
                VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?);
                """,
                bindings: [
                    .text(job.id),
                    .text(statusStr),
                    .integer(Int64(execResult.exitCode)),
                    .integer(Int64(durationMs)),
                    .text(summary),
                    .text(logFile.path),
                    deliveredInboxId.map { .integer($0) } ?? .null,
                    .text(startedAt),
                    .text(finishStr),
                ]
            )
            let insertedId = try env.db.lastInsertRowID()
            try env.db.execute(
                """
                UPDATE jobs
                SET run_count = ?, next_run_at = ?, status = ?, last_run_at = ?, last_status = ?, last_summary = ?, updated_at = ?
                WHERE id = ?;
                """,
                bindings: [
                    .integer(Int64(nextRunCount)),
                    .text(nextRunAt),
                    .text(nextStatus.rawValue),
                    .text(finishStr),
                    .text(statusStr),
                    .text(summary),
                    .text(finishStr),
                    .text(job.id),
                ]
            )
            return insertedId
        }

        let rows = try env.db.query("SELECT * FROM job_runs WHERE id = ?;", bindings: [.integer(runId)])
        guard let first = rows.first else {
            throw PiTaskError.notFound("Job run #\(runId) not found.")
        }
        return try Self.decodeRun(first)
    }

    private static func decodeJob(_ row: SQLiteRow) throws -> JobRecord {
        JobRecord(
            id: try row.string("id"),
            taskId: try row.optionalString("task_id"),
            projectId: try row.string("project_id"),
            title: try row.string("title"),
            scheduleKind: JobScheduleKind(rawValue: try row.string("schedule_kind")) ?? .interval,
            intervalSeconds: try row.int("interval_seconds"),
            nextRunAt: try row.string("next_run_at"),
            untilAt: try row.string("until_at"),
            maxRuns: try row.int("max_runs"),
            runCount: try row.int("run_count"),
            shellCommand: try row.string("shell_command"),
            workingDirectory: try row.string("working_directory"),
            inboxTrigger: JobInboxTrigger(rawValue: try row.string("inbox_trigger")) ?? .onFailure,
            wakeOverride: WakeOverride(rawValue: try row.string("wake_override")) ?? .inherit,
            status: JobStatus(rawValue: try row.string("status")) ?? .active,
            lastRunAt: try row.string("last_run_at"),
            lastStatus: try row.string("last_status"),
            lastSummary: try row.string("last_summary"),
            actor: try row.string("actor"),
            createdAt: try row.string("created_at"),
            updatedAt: try row.string("updated_at")
        )
    }

    private static func decodeRun(_ row: SQLiteRow) throws -> JobRunRecord {
        JobRunRecord(
            id: try row.int64("id"),
            jobId: try row.string("job_id"),
            status: try row.string("status"),
            exitCode: try row.optionalInt64("exit_code").map { Int32($0) },
            durationMs: try row.int("duration_ms"),
            summary: try row.string("summary"),
            logPath: try row.string("log_path"),
            inboxId: try row.optionalInt64("inbox_id"),
            startedAt: try row.string("started_at"),
            createdAt: try row.string("created_at")
        )
    }
}
