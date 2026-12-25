import Foundation

extension SessionStore {
    /// The runtime must be quiescent. BEGIN IMMEDIATE serializes competing upgrades,
    /// task ID allocation and expiry across both App and CLI connections.
    public func promote(_ id: String, title: String, projectId: String, projectIds: [String],
                        useConfirmedReferences: Bool = false) throws -> TaskRecord {
        try SessionFiles.validate(id)
        var created: [URL] = []
        let result: TaskRecord
        do {
            result = try db.inTransaction {
                if let existing = try db.query("SELECT id FROM tasks WHERE source_session_id = ?", bindings: [.text(id)]).first {
                    return try tasks.requireTask(existing.string("id"))
                }
                let session = try require(id)
                let retained = useConfirmedReferences ? projectIds : projectIds + session.projectIds
                try validateProjects(retained + [projectId])
                try files.checkRemoval(id)
                let task = try tasks.insertTask(title: title, projectId: projectId)
                let refs = try Self.encoded(retained, excluding: projectId)
                try db.execute("UPDATE tasks SET source_session_id = ?, project_ids_json = ? WHERE id = ?",
                               bindings: [.text(id), .text(refs), .text(task.id)])
                try files.copy(session, to: task, created: &created)
                try transferSegments(session, to: task)
                try retire(id)
                try tasks.snapshots.markPending(.tasks, in: db)
                return try tasks.requireTask(task.id)
            }
        } catch {
            files.rollback(created)
            throw error
        }
        // Post-commit failures must never trigger destination rollback. A retry
        // resolves the same task and resumes snapshot export and source cleanup.
        try exportTasks()
        try clean(id)
        return result
    }

    /// Resume only committed retirements, never select live sessions for deletion.
    public func resumePendingCleanup() throws {
        let pending = try db.query("SELECT id FROM session_cleanup").map { try $0.string("id") }
        guard !pending.isEmpty else { return }
        // Deleting a temporary session alone must not publish an empty
        // task table over transferred snapshots. Keep legacy promotion retries.
        if try !db.query("""
            SELECT 1 FROM tasks JOIN session_cleanup ON tasks.source_session_id = session_cleanup.id LIMIT 1
            """).isEmpty {
            try exportTasks()
        }
        var failure: Error?
        for id in pending {
            do { try clean(id) } catch { failure = error }
        }
        if let failure { throw failure }
    }

    private func transferSegments(_ session: TemporarySessionRecord, to task: TaskRecord) throws {
        let streams = StreamSegmentStore(db: db, paths: tasks.paths)
        let segments = try streams.listSegments(taskId: session.id)
        for segment in segments {
            let path = StreamSegmentStore.relativePath(taskId: task.id, segmentIndex: segment.segmentIndex)
            let target = tasks.paths.appSupportDir.appendingPathComponent(path)
            // Pi creates the JSONL lazily on first use, not on index allocation.
            if FileManager.default.fileExists(atPath: target.path) {
                try rebase(target, from: session.path, to: task.path, oldID: session.id, newID: task.id)
            }
            try db.execute("""
                INSERT INTO task_stream_segments
                    (task_id, segment_index, jsonl_path, relay_reason, handoff_note, handoff_json, handoff_source,
                     tokens_before_relay, provider, model_id, runtime_kind, external_session_id, is_active, created_at, sealed_at)
                SELECT ?, segment_index, ?, relay_reason, replace(handoff_note, ?, ?), replace(handoff_json, ?, ?), handoff_source,
                       tokens_before_relay, provider, model_id, runtime_kind, '', is_active, created_at, sealed_at
                FROM session_stream_segments WHERE id = ? AND task_id = ?
                """, bindings: [.text(task.id), .text(path), .text(session.path), .text(task.path),
                                .text(session.path), .text(task.path), .integer(segment.id), .text(session.id)])
        }
        guard try streams.listSegments(taskId: task.id).count == segments.count else {
            throw PiTaskError.ioError("Incomplete session transfer.")
        }
        if let activeSeg = segments.last(where: \.isActive) ?? segments.last,
           activeSeg.runtimeKind != .pi || !activeSeg.modelId.isEmpty
        {
            let launch = TaskLaunchOptions(
                runtime: activeSeg.runtimeKind,
                provider: activeSeg.provider.isEmpty ? nil : activeSeg.provider,
                model: activeSeg.modelId.isEmpty ? nil : activeSeg.modelId
            )
            if let launchJSON = try? CanonicalJSON.encodeCompact(launch) {
                try db.execute(
                    "UPDATE tasks SET launch_json = ? WHERE id = ?;",
                    bindings: [.text(launchJSON), .text(task.id)]
                )
            }
        }
    }

    // Preserve Pi entry IDs, unknown fields, number precision and exact LF framing.
    // Relative paths under artifacts/ already work because the tree is copied intact.
    private func rebase(_ url: URL, from old: String, to new: String, oldID: String, newID: String) throws {
        let original = try String(contentsOf: url, encoding: .utf8)
        var text = original
        for (source, destination) in [(old, new), ("streams/\(oldID)", "streams/\(newID)")] {
            text = text.replacingOccurrences(of: source, with: destination)
            text = text.replacingOccurrences(of: source.replacingOccurrences(of: "/", with: "\\/"),
                                             with: destination.replacingOccurrences(of: "/", with: "\\/"))
        }
        if text != original { try text.write(to: url, atomically: true, encoding: .utf8) }
    }
}
