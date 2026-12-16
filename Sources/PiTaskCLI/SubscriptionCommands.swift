import Foundation
import PiTaskCore

enum SubscriptionCommands {
    // MARK: - Subscription Channels (`pitask sub ...`)

    private struct SubscriptionCreateOutput: Codable {
        let subscription: TaskSubscriptionRecord
        let emitCommand: String

        enum CodingKeys: String, CodingKey {
            case subscription
            case emitCommand = "emit_command"
        }
    }

    static func handle(_ parsed: ParsedArgs, env: PiTaskEnvironment) throws {
        let sub = try parsed.requirePositional(1, label: "subcommand")

        switch sub {
        case "create", "open":
            let taskId = parsed.option("task") ?? ProcessInfo.processInfo.environment["PITASK_TASK_ID"] ?? ""
            guard !taskId.isEmpty else {
                throw PiTaskError.invalidInput("Missing required option --task <task-id>.")
            }
            let title = try parsed.option("title") ?? parsed.requirePositional(2, label: "title")
            let modeRaw = parsed.option("mode") ?? "oneshot"
            guard let mode = SubscriptionMode(rawValue: modeRaw) else {
                throw PiTaskError.invalidInput("Invalid --mode '\(modeRaw)'. Expected oneshot|persistent.")
            }
            let ttlSeconds: Int
            if let ttlRaw = parsed.option("ttl") {
                guard let parsedTTL = DurationArgument.seconds(ttlRaw) else {
                    throw PiTaskError.invalidInput("Invalid --ttl '\(ttlRaw)'. Expected seconds or 10m/2h/1d.")
                }
                ttlSeconds = parsedTTL
            } else {
                ttlSeconds = 7200
            }
            let timeoutRaw = parsed.option("on-timeout") ?? "notify"
            guard let onTimeout = SubscriptionTimeoutBehavior(rawValue: timeoutRaw) else {
                throw PiTaskError.invalidInput("Invalid --on-timeout '\(timeoutRaw)'. Expected notify|silent.")
            }
            let maxDeliveries = parsed.option("max-deliveries").flatMap(Int.init) ?? 30
            let record = try env.subscriptions.create(
                taskId: taskId,
                title: title,
                mode: mode,
                ttlSeconds: ttlSeconds,
                onTimeout: onTimeout,
                resumeHint: parsed.option("resume-hint") ?? "",
                matchRef: parsed.option("match-ref") ?? "",
                maxDeliveries: maxDeliveries,
                customId: parsed.option("id")
            )
            UnixSocketIPCClient.notify(socketURL: env.paths.socketFile, event: "db_changed", taskId: taskId)
            if parsed.jsonOutput {
                try CLIOutput.printJSON(SubscriptionCreateOutput(subscription: record, emitCommand: record.emitCommand))
            } else {
                print("Created subscription channel \(record.id) [\(record.mode.rawValue)] (expires \(record.expiresAt))")
                print("Emit command: \(record.emitCommand)")
            }

        case "emit", "push", "deliver":
            let subId = try parsed.requirePositional(2, label: "subscription-id")
            let summary = try parsed.option("summary") ?? parsed.requirePositional(3, label: "summary")
            let levelRaw = parsed.option("level") ?? "ok"
            guard let level = CheckpointLevel(rawValue: levelRaw) else {
                throw PiTaskError.invalidInput("Invalid --level '\(levelRaw)'. Expected ok|warn|error.")
            }
            var payload = parsed.option("payload") ?? ""
            if parsed.hasFlag("stdin") {
                let data = FileHandle.standardInput.readDataToEndOfFile()
                if let stdinText = String(data: data, encoding: .utf8), !stdinText.isEmpty {
                    payload = stdinText
                }
            }
            let result = try env.subscriptions.emit(
                subscriptionId: subId,
                summary: summary,
                level: level,
                payloadJson: payload,
                closeChannel: parsed.hasFlag("close"),
                actor: parsed.option("actor") ?? "external"
            )
            _ = UnixSocketIPCClient.sendFrame(
                socketURL: env.paths.socketFile,
                frame: IPCNotificationFrame(
                    event: "subscription_emitted",
                    taskId: result.subscription.taskId,
                    slotId: result.subscription.id,
                    value: String(result.delivery.id)
                )
            )
            if parsed.jsonOutput {
                try CLIOutput.printJSON(result)
            } else {
                let stateNote = result.channelClosed ? "closed" : "open"
                print("Delivered #\(result.delivery.sequence) to \(result.subscription.id) (\(stateNote))")
            }

        case "list":
            let taskId = parsed.option("task")
            let status = try parsed.option("status").map { raw -> SubscriptionStatus in
                guard let s = SubscriptionStatus(rawValue: raw) else {
                    throw PiTaskError.invalidInput("Invalid --status '\(raw)'. Expected active|fulfilled|expired|cancelled.")
                }
                return s
            }
            let records = try env.subscriptions.list(taskId: taskId, status: status)
            if parsed.jsonOutput {
                try CLIOutput.printJSON(records)
            } else if records.isEmpty {
                print("No subscription channels found.")
            } else {
                for rec in records {
                    print("\(rec.id)\t[\(rec.status.rawValue)/\(rec.mode.rawValue)]\t\(rec.taskId)\t\(rec.deliveryCount)/\(rec.maxDeliveries)\t\(rec.title)")
                }
            }

        case "deliveries":
            let subId = try parsed.requirePositional(2, label: "subscription-id")
            let limit = parsed.option("limit").flatMap(Int.init) ?? 50
            let items = try env.subscriptions.listDeliveries(subscriptionId: subId, limit: limit)
            if parsed.jsonOutput {
                try CLIOutput.printJSON(items)
            } else if items.isEmpty {
                print("No deliveries for \(subId).")
            } else {
                for item in items {
                    print("#\(item.sequence)\t[\(item.level.rawValue)]\t\(item.deliveredAt)\t\(item.summary)")
                }
            }

        case "cancel", "close":
            let subId = try parsed.requirePositional(2, label: "subscription-id")
            let updated = try env.subscriptions.cancel(id: subId)
            UnixSocketIPCClient.notify(socketURL: env.paths.socketFile, event: "db_changed", taskId: updated.taskId)
            if parsed.jsonOutput {
                try CLIOutput.printJSON(updated)
            } else {
                print("Cancelled subscription \(updated.id)")
            }

        default:
            throw PiTaskError.invalidInput("Unknown `sub` subcommand '\(sub)'. Expected create|emit|list|deliveries|cancel.")
        }
    }
}
