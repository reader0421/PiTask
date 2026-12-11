import Foundation

/// 0-Token deterministic shell scheduler.
/// Strictly runs deterministic shell commands and optionally delivers results to Task Inbox
/// (reusing `InboxWakeCoordinator` when configured).
public actor SchedulerEngine {
    public nonisolated let env: PiTaskEnvironment
    private let wakeCoordinator: InboxWakeCoordinator?
    private let hookDispatcher: HookDispatcher?
    private var tickerTask: Task<Void, Never>?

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
        inboxTrigger: JobInboxTrigger = .onFailure,
        wakeOverride: WakeOverride = .inherit,
        maxRuns: Int = 0,
        actor: String = "cli",
        now: Date = Date()
    ) throws -> JobRecord {
        let cleanTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanCmd = shellCommand.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanTitle.isEmpty else { throw PiTaskError.invalidInput("Job title cannot be empty.") }
        guard !cleanCmd.isEmpty else { throw PiTaskError.invalidInput("Job shell_command cannot be empty.") }

        let id = (customId?.trimmingCharacters(in: .whitespacesAndNewlines)).flatMap { $0.isEmpty ? nil : $0 }
            ?? "JOB-\(String(UUID().uuidString.prefix(8)).uppercased())"
        let clampedInterval = max(10, intervalSeconds)
        let nowStr = ISO8601Clock.nowString(date: now)
        let nextRunStr = ISO8601Clock.nowString(date: now.addingTimeInterval(TimeInterval(clampedInterval)))

        try env.db.inTransaction {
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
                    .text(inboxTrigger.rawValue),
                    .text(wakeOverride.rawValue),
                    .text(actor),
                    .text(nowStr),
                    .text(nowStr),
                ]
            )
        }
        try env.snapshots.exportJobs(from: env.db)
        return try requireJob(id)
    }

    @discardableResult
    public nonisolated func updateJobStatus(_ id: String, status: JobStatus, now: Date = Date()) throws -> JobRecord {
        let nowStr = ISO8601Clock.nowString(date: now)
        let changed: Int32 = try env.db.inTransaction {
            try env.db.execute(
                "UPDATE jobs SET status = ?, updated_at = ? WHERE id = ?;",
                bindings: [.text(status.rawValue), .text(nowStr), .text(id)]
            )
            return try env.db.changes()
        }
        guard changed > 0 else { throw PiTaskError.notFound("Job not found: '\(id)'") }
        try env.snapshots.exportJobs(from: env.db)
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
        guard tickerTask == nil else { return }
        tickerTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: UInt64(pollIntervalSeconds * 1_000_000_000))
                guard !Task.isCancelled else { break }
                await self?.tickOnce()
            }
        }
    }

    public func stopTicker() {
        tickerTask?.cancel()
        tickerTask = nil
    }

    public func tickOnce(now: Date = Date()) async {
        guard let activeJobs = try? listJobs(status: .active) else { return }
        for job in activeJobs {
            if let nextRun = ISO8601Clock.parse(job.nextRunAt), now >= nextRun {
                _ = try? await runNow(jobId: job.id, now: now)
            }
        }
    }

    @discardableResult
    public func runNow(jobId: String, timeoutSeconds: Double = 120.0, now: Date = Date()) async throws -> JobRunRecord {
        let job = try requireJob(jobId)
        let startedAt = ISO8601Clock.nowString(date: now)
        let startMonotonic = Date()

        let cwd: String
        if !job.workingDirectory.isEmpty {
            cwd = (job.workingDirectory as NSString).expandingTildeInPath
        } else if let tid = job.taskId, let task = try? env.tasks.getTask(tid) {
            cwd = env.paths.resolveRelativeDataPath(task.path).path
        } else {
            cwd = env.paths.dataDir.path
        }

        let execResult = await executeShell(command: job.shellCommand, cwd: cwd, timeoutSeconds: timeoutSeconds)
        let durationMs = Int(Date().timeIntervalSince(startMonotonic) * 1000)
        let statusStr = execResult.exitCode == 0 ? "ok" : "error"
        let combinedOutput = [execResult.stdout, execResult.stderr]
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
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
        let logFile = env.paths.jobLogsDir.appendingPathComponent("\(job.id)-\(safeTs).log")
        let logBody = """
        # Job: \(job.id) (\(job.title))
        # Started: \(startedAt) | Exit: \(execResult.exitCode) | Duration: \(durationMs)ms
        # Command: \(job.shellCommand)

        --- STDOUT ---
        \(execResult.stdout)

        --- STDERR ---
        \(execResult.stderr)
        """
        try? logBody.write(to: logFile, atomically: true, encoding: .utf8)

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
        let nextRunCount = job.runCount + 1
        var nextStatus = job.status
        if job.scheduleKind == .once || (job.maxRuns > 0 && nextRunCount >= job.maxRuns) {
            nextStatus = .done
        }
        let nextRunAt = ISO8601Clock.nowString(date: finishNow.addingTimeInterval(TimeInterval(max(10, job.intervalSeconds))))

        let runId: Int64 = try env.db.inTransaction {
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
        try env.snapshots.exportJobs(from: env.db)

        let rows = try env.db.query("SELECT * FROM job_runs WHERE id = ?;", bindings: [.integer(runId)])
        guard let first = rows.first else {
            throw PiTaskError.notFound("Job run #\(runId) not found.")
        }
        return try Self.decodeRun(first)
    }

    private func executeShell(command: String, cwd: String, timeoutSeconds: Double) async -> (exitCode: Int32, stdout: String, stderr: String) {
        await Task.detached(priority: .utility) {
            let proc = Process()
            proc.executableURL = URL(fileURLWithPath: "/bin/zsh")
            proc.arguments = ["-lc", command]
            proc.currentDirectoryURL = URL(fileURLWithPath: cwd, isDirectory: true)
            proc.environment = ShellEnvironmentResolver.shared.childEnvironment()

            let outPipe = Pipe()
            let errPipe = Pipe()
            proc.standardOutput = outPipe
            proc.standardError = errPipe
            proc.standardInput = FileHandle.nullDevice

            do {
                try proc.run()
            } catch {
                return (-1, "", error.localizedDescription)
            }

            let deadline = Date().addingTimeInterval(timeoutSeconds)
            while proc.isRunning && Date() < deadline {
                try? await Task.sleep(nanoseconds: 50_000_000)
            }
            if proc.isRunning {
                proc.terminate()
                return (124, "", "Job timed out after \(Int(timeoutSeconds))s")
            }

            let outData = outPipe.fileHandleForReading.readDataToEndOfFile()
            let errData = errPipe.fileHandleForReading.readDataToEndOfFile()
            return (
                proc.terminationStatus,
                String(data: outData, encoding: .utf8) ?? "",
                String(data: errData, encoding: .utf8) ?? ""
            )
        }.value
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
