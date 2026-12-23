import Foundation
import PiTaskCore

enum ListCommands {
    static func handle(_ parsed: ParsedArgs, env: PiTaskEnvironment) throws {
        let sub = try parsed.requirePositional(1, label: "subcommand")

        switch sub {
        case "create":
            let taskId = try parsed.requireOption("task")
            let key = try parsed.requireOption("key")
            let title = parsed.option("title") ?? key
            let fieldsRaw = try parsed.requireOption("fields")
            let fields = try CanonicalJSON.decodeData([String: ListFieldDefinition].self, from: Data(fieldsRaw.utf8), context: "--fields JSON")
            let created = try env.lists.createList(
                taskId: taskId,
                key: key,
                title: title,
                description: parsed.option("description") ?? "",
                fields: fields,
                actor: parsed.option("actor") ?? "cli"
            )
            UnixSocketIPCClient.notify(socketURL: env.paths.socketFile, event: "db_changed", taskId: taskId)
            if parsed.jsonOutput {
                try CLIOutput.printJSON(created)
            } else {
                print("Created list #\(created.id) '\(created.key)' on \(taskId)")
            }

        case "show":
            let list = try resolveList(parsed, env: env)
            if parsed.jsonOutput {
                try CLIOutput.printJSON(list)
            } else {
                print("List #\(list.id): \(list.title) (\(list.key)) [\(list.state.rawValue)]")
                for (name, def) in list.fields.sorted(by: { $0.key < $1.key }) {
                    let req = def.required ? "*" : ""
                    print("  - \(name)\(req): \(def.type.rawValue)")
                }
            }

        case "items":
            let list = try resolveList(parsed, env: env)
            let items = try env.lists.listItems(listId: list.id, includeArchived: parsed.hasFlag("all"))
            if parsed.jsonOutput {
                try CLIOutput.printJSON(items)
            } else if items.isEmpty {
                print("No items in list '\(list.key)'.")
            } else {
                for item in items {
                    let summary = item.data.sorted { $0.key < $1.key }.map { "\($0.key)=\($0.value.displayString)" }.joined(separator: ", ")
                    print("#\(item.id)\t\(summary)")
                }
            }

        case "upsert":
            let list = try resolveList(parsed, env: env)
            if let batchRaw = parsed.option("batch-json") {
                let specs = try CanonicalJSON.decodeData([ListUpsertItemSpec].self, from: Data(batchRaw.utf8), context: "--batch-json JSON")
                let items = try env.lists.upsertItemsBatch(
                    listId: list.id,
                    items: specs,
                    actor: parsed.option("actor") ?? "cli"
                )
                UnixSocketIPCClient.notify(socketURL: env.paths.socketFile, event: "db_changed", taskId: list.taskId)
                if parsed.jsonOutput {
                    try CLIOutput.printJSON(items)
                } else {
                    print("Upserted \(items.count) record(s) in list '\(list.key)'")
                }
            } else {
                let dataRaw = try parsed.requireOption("data")
                let data = try CanonicalJSON.decodeData([String: JSONValue].self, from: Data(dataRaw.utf8), context: "--data JSON")
                let recordId = parsed.option("record-id").flatMap(Int64.init)
                let item = try env.lists.upsertItem(
                    listId: list.id,
                    recordId: recordId,
                    data: data,
                    actor: parsed.option("actor") ?? "cli"
                )
                UnixSocketIPCClient.notify(socketURL: env.paths.socketFile, event: "db_changed", taskId: list.taskId)
                if parsed.jsonOutput {
                    try CLIOutput.printJSON(item)
                } else {
                    print("Upserted record #\(item.id) in list '\(list.key)'")
                }
            }

        case "archive":
            let list = try resolveList(parsed, env: env)
            let archived = try env.lists.archiveList(listId: list.id, actor: parsed.option("actor") ?? "cli")
            UnixSocketIPCClient.notify(socketURL: env.paths.socketFile, event: "db_changed", taskId: list.taskId)
            if parsed.jsonOutput {
                try CLIOutput.printJSON(archived)
            } else {
                print("Archived list #\(archived.id) '\(archived.key)'")
            }

        case "stats":
            let list = try resolveList(parsed, env: env)
            let stats = try env.lists.stats(listId: list.id, groupBy: parsed.option("group-by"))
            if parsed.jsonOutput {
                try CLIOutput.printJSON(stats)
            } else {
                print("List '\(stats.key)': \(stats.totalActive) active records")
                for (k, count) in stats.counts.sorted(by: { $0.key < $1.key }) {
                    print("  \(k): \(count)")
                }
            }

        default:
            throw PiTaskError.invalidInput("Unknown `list` subcommand '\(sub)'.")
        }
    }

    private static func resolveList(_ parsed: ParsedArgs, env: PiTaskEnvironment) throws -> StructuredList {
        if let idStr = parsed.option("list-id"), let id = Int64(idStr) {
            guard let list = try env.lists.getList(id: id) else {
                throw PiTaskError.notFound("Structured list #\(id) not found.")
            }
            return list
        }
        let taskId = try parsed.requireOption("task")
        let key = try parsed.option("key") ?? parsed.requirePositional(2, label: "list-key")
        return try env.lists.requireList(taskId: taskId, key: key)
    }
}

enum SecretCommands {
    static func handle(_ parsed: ParsedArgs, env: PiTaskEnvironment) throws {
        let sub = try parsed.requirePositional(1, label: "subcommand")

        switch sub {
        case "request":
            let kind = try parsed.option("kind").map { raw -> EphemeralConfigKind in
                guard let k = EphemeralConfigKind(rawValue: raw) else {
                    throw PiTaskError.invalidInput("Invalid secret kind '\(raw)'. Expected env or file.")
                }
                return k
            } ?? .env
            let scope = try parsed.option("scope").map { raw -> EphemeralConfigScope in
                guard let s = EphemeralConfigScope(rawValue: raw) else {
                    throw PiTaskError.invalidInput("Invalid secret scope '\(raw)'. Expected task, project, or global.")
                }
                return s
            } ?? .task
            let ttl = try parsed.option("ttl").map(EphemeralConfigStore.parseTTL) ?? EphemeralConfigStore.defaultTTLSeconds
            let fields = try parsed.optionList("key").map(EphemeralConfigStore.parseKeySpec)
            let purgeOnDone = !parsed.hasFlag("keep-on-done")

            let slot = try env.secrets.requestSlot(
                id: parsed.option("id") ?? (parsed.positionals.count >= 3 ? parsed.positionals[2] : nil),
                title: parsed.option("title"),
                notes: parsed.option("notes") ?? "",
                kind: kind,
                scope: scope,
                taskId: parsed.option("task"),
                projectId: parsed.option("project"),
                purgeOnTaskDone: purgeOnDone,
                fileExtension: parsed.option("ext"),
                fields: fields,
                ttlSeconds: ttl
            )
            let summary = slot.aiSafeSummary()
            UnixSocketIPCClient.notify(socketURL: env.paths.socketFile, event: "secret_requested", taskId: slot.taskId, slotId: slot.id)
            if parsed.jsonOutput {
                try CLIOutput.printJSON(summary)
            } else {
                print("Secret slot '\(summary.id)' [\(summary.status.rawValue)] scope=\(summary.scope.rawValue) ttl=\(summary.remainingSeconds)s")
                if !summary.missingRequiredKeys.isEmpty {
                    print("  Missing required keys: \(summary.missingRequiredKeys.joined(separator: ", "))")
                }
            }

        case "status":
            let id = try parsed.requirePositional(2, label: "slot-id")
            guard let slot = try env.secrets.get(id: id) else {
                throw PiTaskError.notFound("Secret slot '\(id)' not found or expired.")
            }
            let summary = slot.aiSafeSummary()
            UnixSocketIPCClient.notify(socketURL: env.paths.socketFile, event: "secret_requested", taskId: slot.taskId, slotId: slot.id)
            if parsed.jsonOutput {
                try CLIOutput.printJSON(summary)
            } else {
                print("\(summary.id)\t[\(summary.status.rawValue)]\tscope=\(summary.scope.rawValue)\tremaining=\(summary.remainingSeconds)s\tfilled=\(summary.filledKeys.joined(separator: ","))")
            }

        case "list":
            let scope = try parsed.option("scope").map { raw -> EphemeralConfigScope in
                guard let s = EphemeralConfigScope(rawValue: raw) else {
                    throw PiTaskError.invalidInput("Invalid scope '\(raw)'.")
                }
                return s
            }
            let summaries = try env.secrets.list(
                scope: scope,
                taskId: parsed.option("task"),
                projectId: parsed.option("project")
            ).map { $0.aiSafeSummary() }
            if parsed.jsonOutput {
                try CLIOutput.printJSON(summaries)
            } else if summaries.isEmpty {
                print("No active secret slots.")
            } else {
                for s in summaries {
                    print("\(s.id)\t[\(s.status.rawValue)]\t\(s.scope.rawValue)\tremaining=\(s.remainingSeconds)s\t\(s.title)")
                }
            }

        case "set":
            let id = try parsed.requirePositional(2, label: "slot-id")
            var values: [String: String]?
            var fileContent: String?
            if let dotenvPath = parsed.option("from-dotenv") {
                let raw = try String(contentsOfFile: dotenvPath, encoding: .utf8)
                values = EphemeralConfigStore.parseDotEnv(raw)
            } else if let jsonPath = parsed.option("from-json") {
                let raw = try String(contentsOfFile: jsonPath, encoding: .utf8)
                values = EphemeralConfigStore.parseJSON(raw)
                fileContent = raw
            } else if let yamlPath = parsed.option("from-yaml") {
                let raw = try String(contentsOfFile: yamlPath, encoding: .utf8)
                values = EphemeralConfigStore.parseYAML(raw)
                fileContent = raw
            } else if let filePath = parsed.option("from-file") {
                fileContent = try String(contentsOfFile: filePath, encoding: .utf8)
            } else {
                let pairs = parsed.optionList("kv")
                if !pairs.isEmpty {
                    var map: [String: String] = [:]
                    for pair in pairs {
                        guard let idx = pair.firstIndex(of: "=") else {
                            throw PiTaskError.invalidInput("Expected KEY=VALUE for --kv, got '\(pair)'.")
                        }
                        map[String(pair[..<idx])] = String(pair[pair.index(after: idx)...])
                    }
                    values = map
                }
            }
            let ttl = try parsed.option("ttl").map(EphemeralConfigStore.parseTTL)
            let slot = try env.secrets.saveHumanInput(
                id: id,
                title: parsed.option("title"),
                values: values,
                fileContent: fileContent,
                ttlSeconds: ttl
            )
            UnixSocketIPCClient.notify(socketURL: env.paths.socketFile, event: "secret_updated", taskId: slot.taskId, slotId: slot.id)
            let summary = slot.aiSafeSummary()
            UnixSocketIPCClient.notify(socketURL: env.paths.socketFile, event: "secret_requested", taskId: slot.taskId, slotId: slot.id)
            if parsed.jsonOutput {
                try CLIOutput.printJSON(summary)
            } else {
                print("Saved secret slot '\(summary.id)' [\(summary.status.rawValue)]")
            }

        case "exec":
            let id = try parsed.requirePositional(2, label: "slot-id")
            guard !parsed.passthrough.isEmpty else {
                throw PiTaskError.invalidInput("Missing command after `--`. Example: pitask secret exec <slot-id> -- env")
            }
            let redact = !parsed.hasFlag("no-redact")
            let stdinFormat: SecretStdinFormat? = try parsed.option("stdin-format").map { raw in
                let clean = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                let normalized = clean == "file" ? "raw" : clean
                guard let fmt = SecretStdinFormat(rawValue: normalized) else {
                    throw PiTaskError.invalidInput("Invalid --stdin-format '\(raw)'. Expected raw|env|json|yaml.")
                }
                return fmt
            } ?? (parsed.hasFlag("pipe-stdin") ? .raw : nil)
            let extraSlots = try parsed.optionList("extra-slot").map(ExtraSecretBinding.parse)
            let streamLive = !parsed.jsonOutput
            var stdoutHandler: (@Sendable (String) -> Void)?
            var stderrHandler: (@Sendable (String) -> Void)?
            if streamLive {
                stdoutHandler = { chunk in
                    FileHandle.standardOutput.write(Data(chunk.utf8))
                }
                stderrHandler = { chunk in
                    FileHandle.standardError.write(Data(chunk.utf8))
                }
            }
            let result = try env.secretExecutor.execute(
                slotId: id,
                command: parsed.passthrough,
                workingDirectory: parsed.option("cwd"),
                envFileVar: parsed.option("env-file-var"),
                jsonFileVar: parsed.option("json-file-var"),
                yamlFileVar: parsed.option("yaml-file-var"),
                fileVar: parsed.option("file-var"),
                stdinFormat: stdinFormat,
                extraSlots: extraSlots,
                redactOutput: redact,
                onStdout: stdoutHandler,
                onStderr: stderrHandler,
                forwardSignals: true
            )
            if parsed.jsonOutput {
                try CLIOutput.printJSON(result)
            }
            if result.exitCode != 0 {
                Foundation.exit(result.exitCode)
            }

        case "extend":
            let id = try parsed.requirePositional(2, label: "slot-id")
            let addSeconds = try parsed.option("ttl").map(EphemeralConfigStore.parseTTL) ?? EphemeralConfigStore.defaultTTLSeconds
            let slot = try env.secrets.extendTTL(id: id, addSeconds: addSeconds)
            let summary = slot.aiSafeSummary()
            UnixSocketIPCClient.notify(socketURL: env.paths.socketFile, event: "secret_requested", taskId: slot.taskId, slotId: slot.id)
            if parsed.jsonOutput {
                try CLIOutput.printJSON(summary)
            } else {
                print("Extended secret slot '\(summary.id)' -> expires \(summary.expiresAt)")
            }

        case "delete":
            let id = try parsed.requirePositional(2, label: "slot-id")
            let deleted = try env.secrets.delete(id: id)
            struct DeleteResult: Codable { let id: String; let deleted: Bool }
            if parsed.jsonOutput {
                try CLIOutput.printJSON(DeleteResult(id: id, deleted: deleted))
            } else {
                print(deleted ? "Deleted secret slot '\(id)'" : "Secret slot '\(id)' not found.")
            }

        case "clean":
            let removed = parsed.hasFlag("all") ? env.secrets.deleteAll() : env.secrets.purgeExpired()
            struct CleanResult: Codable { let removed: Int }
            if parsed.jsonOutput {
                try CLIOutput.printJSON(CleanResult(removed: removed))
            } else {
                print("Removed \(removed) secret slot(s).")
            }

        default:
            throw PiTaskError.invalidInput("Unknown `secret` subcommand '\(sub)'.")
        }
    }
}
