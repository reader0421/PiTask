import Foundation
import PiTaskCore

enum JobCommands {
    static func handle(_ parsed: ParsedArgs, env: PiTaskEnvironment) async throws {
        let sub = try parsed.requirePositional(1, label: "subcommand")
        let scheduler = SchedulerEngine(env: env, hookDispatcher: HookDispatcher(paths: env.paths))

        switch sub {
        case "list":
            let status = try parsed.option("status").map { raw -> JobStatus in
                guard let s = JobStatus(rawValue: raw) else {
                    throw PiTaskError.invalidInput("Invalid job status '\(raw)'.")
                }
                return s
            }
            let jobs = try scheduler.listJobs(status: status, taskId: parsed.option("task"))
            if parsed.jsonOutput {
                try CLIOutput.printJSON(jobs)
            } else if jobs.isEmpty {
                print("No scheduled jobs.")
            } else {
                for j in jobs {
                    print("\(j.id)\t[\(j.status.rawValue)]\tevery \(j.intervalSeconds)s\t\(j.title)")
                }
            }

        case "add":
            let title = try parsed.option("title") ?? parsed.requirePositional(2, label: "title")
            let cmd = try parsed.requireOption("cmd")
            let kind = parsed.option("kind").flatMap(JobScheduleKind.init(rawValue:)) ?? .interval
            let interval = parsed.option("delay").flatMap(Int.init) ?? parsed.option("interval").flatMap(Int.init) ?? 300
            let trigger = try parsed.option("inbox-trigger").map { raw -> JobInboxTrigger in
                guard let t = JobInboxTrigger(rawValue: raw) else {
                    throw PiTaskError.invalidInput("Invalid --inbox-trigger '\(raw)'.")
                }
                return t
            }
            let wake = try parsed.option("wake").map { raw -> WakeOverride in
                guard let w = WakeOverride(rawValue: raw) else {
                    throw PiTaskError.invalidInput("Invalid --wake '\(raw)'.")
                }
                return w
            }
            let job = try scheduler.createJob(
                id: parsed.option("id"),
                title: title,
                shellCommand: cmd,
                taskId: parsed.option("task"),
                projectId: parsed.option("project") ?? "",
                scheduleKind: kind,
                intervalSeconds: interval,
                workingDirectory: parsed.option("cwd") ?? "",
                inboxTrigger: trigger,
                wakeOverride: wake,
                maxRuns: parsed.option("max-runs").flatMap(Int.init) ?? 0
            )
            UnixSocketIPCClient.notify(socketURL: env.paths.socketFile, event: "db_changed", taskId: job.taskId)
            if parsed.jsonOutput {
                try CLIOutput.printJSON(job)
            } else {
                print("Created job \(job.id): \(job.title)")
            }

        case "run-now":
            let id = try parsed.requirePositional(2, label: "job-id")
            let run = try await scheduler.runNow(jobId: id)
            UnixSocketIPCClient.notify(socketURL: env.paths.socketFile, event: "db_changed")
            if parsed.jsonOutput {
                try CLIOutput.printJSON(run)
            } else {
                print("Run #\(run.id) [\(run.status)] exit=\(run.exitCode ?? -1) (\(run.durationMs)ms): \(run.summary)")
            }

        case "pause":
            let id = try parsed.requirePositional(2, label: "job-id")
            let job = try scheduler.updateJobStatus(id, status: .paused)
            UnixSocketIPCClient.notify(socketURL: env.paths.socketFile, event: "db_changed")
            if parsed.jsonOutput {
                try CLIOutput.printJSON(job)
            } else {
                print("Paused job \(job.id)")
            }

        case "resume":
            let id = try parsed.requirePositional(2, label: "job-id")
            let job = try scheduler.updateJobStatus(id, status: .active)
            UnixSocketIPCClient.notify(socketURL: env.paths.socketFile, event: "db_changed")
            if parsed.jsonOutput {
                try CLIOutput.printJSON(job)
            } else {
                print("Resumed job \(job.id)")
            }

        case "runs":
            let id = try parsed.requirePositional(2, label: "job-id")
            let limit = parsed.option("limit").flatMap(Int.init) ?? 20
            let runs = try scheduler.listRuns(jobId: id, limit: limit)
            if parsed.jsonOutput {
                try CLIOutput.printJSON(runs)
            } else if runs.isEmpty {
                print("No runs recorded for job \(id).")
            } else {
                for r in runs {
                    print("#\(r.id)\t[\(r.status)]\t\(r.startedAt)\t\(r.durationMs)ms\t\(r.summary)")
                }
            }

        case "reassign", "update":
            let id = try parsed.requirePositional(2, label: "job-id")
            guard let target = parsed.option("task"), !target.isEmpty else {
                throw PiTaskError.invalidInput("`job \(sub)` requires --task <task-id>.")
            }
            let job = try scheduler.reassignJob(id, toTaskId: target)
            UnixSocketIPCClient.notify(socketURL: env.paths.socketFile, event: "db_changed", taskId: target)
            if parsed.jsonOutput {
                try CLIOutput.printJSON(job)
            } else {
                print("Reassigned job \(job.id) -> \(target) [\(job.status.rawValue)]")
            }

        default:
            throw PiTaskError.invalidInput("Unknown `job` subcommand '\(sub)'.")
        }
    }
}

enum OpenCommands {
    static func handle(_ parsed: ParsedArgs) throws {
        let target = try parsed.requirePositional(1, label: "task|project|code|secret|scheduler")
        let urlString: String
        switch target.lowercased() {
        case "task":
            let id = try parsed.requirePositional(2, label: "task-id")
            let tabSuffix = parsed.option("tab").map { "?tab=\($0)" } ?? ""
            urlString = "pitask://task/\(id)\(tabSuffix)"
        case "project":
            let slug = try parsed.requirePositional(2, label: "project-slug")
            urlString = "pitask://project/\(slug)"
        case "code":
            let repo = parsed.positionals.count >= 3 ? parsed.positionals[2] : (parsed.option("repo") ?? "")
            let proj = parsed.option("project") ?? ""
            var comps: [String] = []
            if !proj.isEmpty { comps.append("project=\(proj)") }
            if !repo.isEmpty { comps.append("repo=\(repo)") }
            urlString = "pitask://code" + (comps.isEmpty ? "" : "?" + comps.joined(separator: "&"))
        case "secret":
            let slotId = try parsed.requirePositional(2, label: "slot-id")
            urlString = "pitask://secret/\(slotId)"
        case "scheduler":
            urlString = "pitask://scheduler"
        default:
            throw PiTaskError.invalidInput("Unknown open target '\(target)'. Expected task, project, code, secret, or scheduler.")
        }

        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/usr/bin/open")
        proc.arguments = [urlString]
        try proc.run()
        proc.waitUntilExit()
        if parsed.jsonOutput {
            try CLIOutput.printJSON(["url": urlString])
        } else {
            print("Opened \(urlString)")
        }
    }
}
