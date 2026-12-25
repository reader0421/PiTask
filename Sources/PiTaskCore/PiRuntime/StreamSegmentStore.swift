import Darwin
import Foundation

/// Manages `task_stream_segments` and `streams/<task-id>/segment-NNNN.jsonl` files
/// for the `One Task, One Stream` segmented continuity model.
public final class StreamSegmentStore: Sendable {
    public let db: SQLiteDatabase
    public let paths: PiTaskPaths

    public init(db: SQLiteDatabase, paths: PiTaskPaths) {
        self.db = db
        self.paths = paths
    }

    public func absoluteURL(for segment: StreamSegmentRecord) -> URL {
        paths.appSupportDir.appendingPathComponent(segment.jsonlPath, isDirectory: false).standardizedFileURL
    }

    private func table(_ id: String) throws -> String {
        if id.hasPrefix("S-"), try SessionStore.contains(id, db: db) { return "session_stream_segments" }
        return "task_stream_segments"
    }

    public func listSegments(taskId: String) throws -> [StreamSegmentRecord] {
        let rows = try db.query(
            "SELECT * FROM \(table(taskId)) WHERE task_id = ? ORDER BY segment_index ASC;",
            bindings: [.text(taskId)]
        )
        return try rows.map(decodeSegment)
    }

    public func activeSegment(taskId: String) throws -> StreamSegmentRecord? {
        let rows = try db.query(
            "SELECT * FROM \(table(taskId)) WHERE task_id = ? AND is_active = 1 ORDER BY segment_index DESC LIMIT 1;",
            bindings: [.text(taskId)]
        )
        return try rows.first.map(decodeSegment)
    }

    /// Resolves the runtime kind for a task or temporary session (defaults to `.pi`).
    public func runtimeKind(for taskId: String) -> AgentRuntimeKind {
        if let active = try? activeSegment(taskId: taskId) {
            return active.runtimeKind
        }
        if let row = try? db.query("SELECT launch_json FROM tasks WHERE id = ?", bindings: [.text(taskId)]).first,
           let launch = try? TaskLaunchOptions.decode(row)
        {
            return launch.effectiveRuntime
        }
        return .pi
    }

    /// Returns the active segment for `taskId`, creating `segment-0001.jsonl` if none exists yet.
    @discardableResult
    public func ensureActiveSegment(
        taskId: String,
        runtime: AgentRuntimeKind? = nil,
        now: Date = Date()
    ) throws -> StreamSegmentRecord {
        if let existing = try activeSegment(taskId: taskId) {
            try ensureSegmentParentDir(for: existing)
            return existing
        }

        let created = try db.inTransaction {
            // The first check may race a second App/CLI connection.
            if let existing = try activeSegment(taskId: taskId) { return existing }
            let tableName = try table(taskId)
            let row = try db.query("SELECT MAX(segment_index) AS last FROM \(tableName) WHERE task_id = ?",
                                   bindings: [.text(taskId)]).first
            let nextIndex = Int(try row?.optionalInt64("last") ?? 0) + 1
            let relPath = Self.relativePath(taskId: taskId, segmentIndex: nextIndex)
            let lastSegRuntime: AgentRuntimeKind? = {
                guard let lastRow = try? db.query(
                    "SELECT runtime_kind FROM \(tableName) WHERE task_id = ? ORDER BY segment_index DESC LIMIT 1",
                    bindings: [.text(taskId)]
                ).first else { return nil }
                return (try? lastRow.string("runtime_kind")).flatMap(AgentRuntimeKind.init(rawValue:))
            }()
            let resolvedRuntime = runtime ?? lastSegRuntime ?? runtimeKind(for: taskId)
            try db.execute(
                """
                INSERT INTO \(tableName)
                    (task_id, segment_index, jsonl_path, relay_reason, handoff_note, tokens_before_relay, provider, model_id, runtime_kind, external_session_id, is_active, created_at, sealed_at)
                VALUES (?, ?, ?, 'initial', '', 0, '', '', ?, '', 1, ?, NULL);
                """,
                bindings: [.text(taskId), .integer(Int64(nextIndex)), .text(relPath), .text(resolvedRuntime.rawValue), .text(ISO8601Clock.nowString(date: now))]
            )
            guard let inserted = try activeSegment(taskId: taskId) else {
                throw PiTaskError.sqliteError(code: -1, message: "Failed to create initial stream segment for \(taskId).")
            }
            return inserted
        }
        try ensureSegmentParentDir(for: created)
        return created
    }

    public func updateExternalSessionId(
        segmentId: Int64,
        taskId: String,
        externalSessionId: String
    ) throws {
        try db.execute(
            "UPDATE \(try table(taskId)) SET external_session_id = ? WHERE id = ? AND task_id = ?;",
            bindings: [.text(externalSessionId), .integer(segmentId), .text(taskId)]
        )
    }

    public func updateSegmentModel(
        segmentId: Int64,
        taskId: String,
        provider: String,
        modelId: String
    ) throws {
        try db.execute(
            "UPDATE \(try table(taskId)) SET provider = ?, model_id = ? WHERE id = ? AND task_id = ?;",
            bindings: [.text(provider), .text(modelId), .integer(segmentId), .text(taskId)]
        )
    }

    /// Appends a single `pitask_acp_event` / `pitask_codex_event` JSONL frame atomically using `O_APPEND`
    /// so structured runtime sessions and sideband `pitask mcp` subprocesses never clobber writes.
    public func appendACPEvent(
        to segment: StreamSegmentRecord,
        kind: String,
        id: String,
        payload: [String: JSONValue],
        timestamp: String = ISO8601Clock.nowString(),
        eventType: String = "pitask_acp_event"
    ) throws {
        try ensureSegmentParentDir(for: segment)
        var obj = payload
        obj["type"] = .string(eventType)
        obj["version"] = .number(1)
        obj["kind"] = .string(kind)
        obj["id"] = .string(id)
        obj["timestamp"] = .string(timestamp)
        let line = try CanonicalJSON.encodeCompact(JSONValue.object(obj)) + "\n"
        guard let data = line.data(using: .utf8) else { return }
        let url = absoluteURL(for: segment)
        let fd = open(url.path, O_WRONLY | O_CREAT | O_APPEND, 0o600)
        guard fd >= 0 else {
            throw PiTaskError.ioError("Failed to open ACP segment file for append: errno=\(errno)")
        }
        defer { close(fd) }
        try data.withUnsafeBytes { rawBuf in
            guard let base = rawBuf.baseAddress else { return }
            var written = 0
            while written < rawBuf.count {
                let n = Darwin.write(fd, base.advanced(by: written), rawBuf.count - written)
                if n < 0 && errno == EINTR { continue }
                guard n > 0 else {
                    throw PiTaskError.ioError("Failed to write ACP segment event: errno=\(errno)")
                }
                written += n
            }
        }
    }

    /// Persists a structured handoff payload onto the currently active segment before rotation.
    @discardableResult
    public func savePendingHandoff(
        taskId: String,
        handoff: StructuredHandoff,
        now: Date = Date()
    ) throws -> StreamSegmentRecord {
        _ = try ensureActiveSegment(taskId: taskId, now: now)
        let jsonStr = try CanonicalJSON.encodeCompact(handoff)
        let summary = handoff.summaryText
        return try db.inTransaction {
            try db.execute(
                """
                UPDATE \(table(taskId))
                SET handoff_note = ?, handoff_json = ?, handoff_source = 'structured'
                WHERE task_id = ? AND is_active = 1;
                """,
                bindings: [.text(summary), .text(jsonStr), .text(taskId)]
            )
            guard try db.changes() == 1, let updated = try activeSegment(taskId: taskId) else {
                throw PiTaskError.conflict("Expected one active stream segment for \(taskId).")
            }
            return updated
        }
    }

    /// Seals the current active segment with `handoffNote` and rotates to `segment-000(N+1).jsonl`.
    /// When `targetRuntime` differs from the current segment's runtime, provider/model are cleared on the new segment.
    @discardableResult
    public func sealAndRotate(
        taskId: String,
        relayReason: String = "manual_relay",
        handoffNote: String = "",
        handoffJson: String = "",
        handoffSource: String = "",
        tokensBeforeRelay: Int = 0,
        provider: String = "",
        modelId: String = "",
        targetRuntime: AgentRuntimeKind? = nil,
        now: Date = Date()
    ) throws -> StreamSegmentRecord {
        let expected = try ensureActiveSegment(taskId: taskId, now: now)
        let nextSeg = try db.inTransaction {
            guard let current = try activeSegment(taskId: taskId), current.id == expected.id else {
                throw PiTaskError.conflict("Active segment changed during relay.")
            }
            let nextIndex = current.segmentIndex + 1
            let nextRelPath = Self.relativePath(taskId: taskId, segmentIndex: nextIndex)
            let nowStr = ISO8601Clock.nowString(date: now)
            let nextRuntime = targetRuntime ?? current.runtimeKind
            let switchedRuntime = nextRuntime != current.runtimeKind
            let nextProvider = switchedRuntime ? "" : provider
            let nextModelId = switchedRuntime ? "" : modelId

            let resolvedJson = !handoffJson.isEmpty ? handoffJson : current.handoffJson
            let resolvedSource: String = {
                if !handoffSource.isEmpty { return handoffSource }
                if !resolvedJson.isEmpty { return current.handoffSource.isEmpty ? "structured" : current.handoffSource }
                return handoffNote.isEmpty ? "" : "fallback"
            }()
            let resolvedNote: String = {
                if !handoffNote.isEmpty { return handoffNote }
                if !current.handoffNote.isEmpty { return current.handoffNote }
                return current.parsedHandoff?.summaryText ?? ""
            }()

            try db.execute(
                """
                UPDATE \(table(taskId))
                SET is_active = 0, handoff_note = ?, handoff_json = ?, handoff_source = ?, tokens_before_relay = ?, provider = ?, model_id = ?, sealed_at = ?
                WHERE id = ? AND task_id = ?;
                """,
                bindings: [
                    .text(resolvedNote),
                    .text(resolvedJson),
                    .text(resolvedSource),
                    .integer(Int64(tokensBeforeRelay)),
                    .text(provider),
                    .text(modelId),
                    .text(nowStr),
                    .integer(current.id), .text(taskId),
                ]
            )
            try db.execute(
                """
                INSERT INTO \(table(taskId))
                    (task_id, segment_index, jsonl_path, relay_reason, handoff_note, handoff_json, handoff_source, tokens_before_relay, provider, model_id, runtime_kind, external_session_id, is_active, created_at, sealed_at)
                VALUES (?, ?, ?, ?, '', '', '', 0, ?, ?, ?, '', 1, ?, NULL);
                """,
                bindings: [
                    .text(taskId),
                    .integer(Int64(nextIndex)),
                    .text(nextRelPath),
                    .text(relayReason),
                    .text(nextProvider),
                    .text(nextModelId),
                    .text(nextRuntime.rawValue),
                    .text(nowStr),
                ]
            )
            guard let next = try activeSegment(taskId: taskId) else {
                throw PiTaskError.sqliteError(code: -1, message: "Failed to rotate stream segment for \(taskId).")
            }
            return next
        }
        try ensureSegmentParentDir(for: nextSeg)
        return nextSeg
    }

    public struct TimelineSnapshot: Sendable {
        fileprivate let parts: [(segment: StreamSegmentRecord, byteCount: Int)]

        public var isEmptyOnDisk: Bool {
            parts.count <= 1 && parts.allSatisfy { $0.byteCount == 0 }
        }
    }

    /// Freeze append-only file boundaries before accepting live events. Reading
    /// the historical prefix can then run off the main actor without tailing Pi.
    public func timelineSnapshot(taskId: String) throws -> TimelineSnapshot {
        let parts = try listSegments(taskId: taskId).map { segment in
            let url = absoluteURL(for: segment)
            do {
                let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
                guard let length = attributes[.size] as? NSNumber else {
                    throw PiTaskError.ioError("Missing stream file size.")
                }
                return (segment, length.intValue)
            } catch let error as CocoaError where error.code == .fileReadNoSuchFile || error.code == .fileNoSuchFile {
                return (segment, 0)
            }
        }
        return TimelineSnapshot(parts: parts)
    }

    public func loadSplicedTimeline(taskId: String) throws -> [StreamTimelineEntry] {
        try loadSplicedTimeline(snapshot: timelineSnapshot(taskId: taskId))
    }

    public func loadSplicedTimeline(snapshot: TimelineSnapshot) throws -> [StreamTimelineEntry] {
        var entries: [StreamTimelineEntry] = []

        for (idx, part) in snapshot.parts.enumerated() {
            try Task.checkCancellation()
            let seg = part.segment
            let start = entries.count
            var injectedPreview = ""
            if part.byteCount > 0 {
                var segmentEntries: [StreamTimelineEntry] = []
                var pendingSidebandCounts: [String: Int] = [:]
                var pendingToolActivityIndices: [String: [Int]] = [:]
                try forEachSessionLine(in: seg, byteLimit: part.byteCount) { lineNo, obj in
                    if idx > 0, lineNo < 12, injectedPreview.isEmpty {
                        injectedPreview = extractInitialInjectedContext(from: obj)
                    }
                    if let entry = parseSessionLine(obj, segmentIndex: seg.segmentIndex, lineNo: lineNo) {
                        if case let .string(evType) = obj["type"],
                           (evType == "pitask_acp_event" || evType == "pitask_codex_event"),
                           case let .string(kind) = obj["kind"]
                        {
                            if kind == "user_message" || kind == "assistant_message" {
                                pendingSidebandCounts.removeAll()
                                pendingToolActivityIndices.removeAll()
                            } else if kind == "mcp_tool_result",
                                      case let .toolActivity(_, _, toolName, _, true, _, _, _) = entry
                            {
                                if var indices = pendingToolActivityIndices[toolName], !indices.isEmpty {
                                    let prevIdx = indices.removeFirst()
                                    pendingToolActivityIndices[toolName] = indices
                                    segmentEntries[prevIdx] = entry
                                    return
                                }
                                segmentEntries.append(entry)
                                pendingSidebandCounts[toolName, default: 0] += 1
                                return
                            } else if kind == "tool_activity",
                                      case let .toolActivity(_, _, toolName, _, true, _, _, _) = entry
                            {
                                if let count = pendingSidebandCounts[toolName], count > 0 {
                                    pendingSidebandCounts[toolName] = count - 1
                                    return
                                }
                                pendingToolActivityIndices[toolName, default: []].append(segmentEntries.count)
                            }
                        }
                        segmentEntries.append(entry)
                    }
                }
                entries.append(contentsOf: segmentEntries)
            }
            if idx > 0 {
                let prev = snapshot.parts[idx - 1].segment
                entries.insert(.relayDivider(
                    id: "relay-\(seg.taskId)-\(seg.segmentIndex)",
                    segmentIndex: seg.segmentIndex,
                    relayReason: seg.relayReason,
                    handoffNote: prev.handoffNote,
                    handoff: prev.parsedHandoff,
                    handoffSource: prev.handoffSource,
                    injectedContextPreview: injectedPreview,
                    sealedAt: prev.sealedAt ?? seg.createdAt
                ), at: start)
            }
        }
        return entries
    }

    public func segmentHasConversationActivity(_ seg: StreamSegmentRecord) -> Bool {
        let fileURL = absoluteURL(for: seg)
        guard FileManager.default.fileExists(atPath: fileURL.path) else { return false }

        let decoder = JSONDecoder()
        var lineNo = 0
        var found = false
        try? ByteLineSplitter.forEachFrameUntilStop(in: fileURL) { frame in
            defer { lineNo += 1 }
            guard let obj = try? decoder.decode([String: JSONValue].self, from: frame),
                  let entry = parseSessionLine(obj, segmentIndex: seg.segmentIndex, lineNo: lineNo)
            else { return false }
            switch entry {
            case .message, .toolActivity, .compactionDivider:
                found = true
                return true
            case .relayDivider:
                return false
            }
        }
        return found
    }

    public func segmentHasInjectedContext(_ seg: StreamSegmentRecord) -> Bool {
        let fileURL = absoluteURL(for: seg)
        guard FileManager.default.fileExists(atPath: fileURL.path) else { return false }

        let decoder = JSONDecoder()
        var lineNo = 0
        var found = false
        try? ByteLineSplitter.forEachFrameUntilStop(in: fileURL) { frame in
            defer { lineNo += 1 }
            if lineNo >= 16 { return true }
            guard let obj = try? decoder.decode([String: JSONValue].self, from: frame) else { return false }
            if !extractInitialInjectedContext(from: obj).isEmpty {
                found = true
                return true
            }
            return false
        }
        return found
    }

    public func hasConversationActivity(taskId: String) -> Bool {
        let segments = (try? listSegments(taskId: taskId)) ?? []
        if segments.count > 1 {
            return true
        }
        guard let seg = segments.first else { return false }
        return segmentHasConversationActivity(seg)
    }

    @discardableResult
    public func switchUnstartedSegmentRuntime(
        taskId: String,
        to targetRuntime: AgentRuntimeKind
    ) throws -> StreamSegmentRecord {
        guard !hasConversationActivity(taskId: taskId) else {
            throw PiTaskError.conflict("Conversation already has messages; use Structured Relay to switch runtime.")
        }
        let seg = try ensureActiveSegment(taskId: taskId, runtime: targetRuntime)
        try? FileManager.default.removeItem(at: absoluteURL(for: seg))
        let tableName = try table(taskId)
        try db.execute(
            "UPDATE \(tableName) SET runtime_kind = ?, external_session_id = '', provider = '', model_id = '' WHERE id = ? AND task_id = ?;",
            bindings: [.text(targetRuntime.rawValue), .integer(seg.id), .text(taskId)]
        )
        return try ensureActiveSegment(taskId: taskId, runtime: targetRuntime)
    }

    /// Preserve JSONL frame numbers even when a partial or malformed record is skipped.
    func forEachSessionLine(in segment: StreamSegmentRecord, byteLimit: Int? = nil, _ visit: (Int, [String: JSONValue]) -> Void) throws {
        let decoder = JSONDecoder()
        var number = 0
        try ByteLineSplitter.forEachFrame(in: absoluteURL(for: segment), byteLimit: byteLimit) { frame in
            defer { number += 1 }
            guard let obj = try? decoder.decode([String: JSONValue].self, from: frame) else { return }
            visit(number, obj)
        }
    }

    private static func isPlaceholderToolSummary(_ summary: String) -> Bool {
        let t = summary.trimmingCharacters(in: .whitespacesAndNewlines)
        return t.isEmpty || t == "Done" || t == "Failed" || t == "Running…"
    }

    private func extractInitialInjectedContext(from obj: [String: JSONValue]) -> String {
        if case let .string(evType) = obj["type"],
           (evType == "pitask_acp_event" || evType == "pitask_codex_event"),
           case .string("injected_context") = obj["kind"],
           case let .string(text) = obj["text"]
        {
            return String(text.prefix(4000))
        }
        guard case .string("message") = obj["type"],
              case let .object(message) = obj["message"],
              case .string("system") = message["role"] else { return "" }
        let text = extractTextContent(from: message["content"])
        if let range = text.range(of: "<pitask_") ?? text.range(of: "# PiTask Structured Context") {
            return String(text[range.lowerBound...].prefix(4000))
        }
        return String(text.prefix(4000))
    }

    private func extractTextContent(from value: JSONValue?) -> String {
        guard let value else { return "" }
        if case let .string(plain) = value { return plain }
        if case let .array(blocks) = value {
            return blocks.compactMap { block -> String? in
                guard case let .object(b) = block,
                      case let .string(bType) = b["type"],
                      bType == "text",
                      case let .string(t) = b["text"]
                else { return nil }
                return t
            }.joined(separator: "\n")
        }
        return ""
    }

    private func parseSessionLine(_ obj: [String: JSONValue], segmentIndex: Int, lineNo: Int) -> StreamTimelineEntry? {
        guard case let .string(type) = obj["type"] else {
            return nil
        }

        if type == "compaction" || type == "auto_compaction" {
            let summary: String = {
                if case let .string(s) = obj["summary"], !s.isEmpty { return s }
                if case let .string(s) = obj["content"], !s.isEmpty { return s }
                if case let .object(msg) = obj["message"] {
                    let t = extractTextContent(from: msg["content"])
                    if !t.isEmpty { return t }
                }
                return ""
            }()
            let ts: String = {
                if case let .string(t) = obj["timestamp"] { return t }
                return ""
            }()
            let entryId: String = {
                if case let .string(id) = obj["id"], !id.isEmpty { return "seg\(segmentIndex)-compact-\(id)" }
                return "seg\(segmentIndex)-compact-line\(lineNo)"
            }()
            return .compactionDivider(
                id: entryId,
                segmentIndex: segmentIndex,
                summary: String(summary.prefix(8000)),
                timestamp: ts
            )
        }

        if type == "pitask_acp_event" || type == "pitask_codex_event" {
            guard case let .string(kind) = obj["kind"] else { return nil }
            let ts: String = {
                if case let .string(t) = obj["timestamp"] { return t }
                return ""
            }()
            let entryId: String = {
                if case let .string(id) = obj["id"], !id.isEmpty { return "seg\(segmentIndex)-\(id)" }
                return "seg\(segmentIndex)-acp-\(lineNo)"
            }()
            switch kind {
            case "user_message":
                let text = (obj["text"].flatMap { if case let .string(s) = $0 { return s }; return nil }) ?? ""
                let images = Self.decodeUserImages(obj["images"], idPrefix: "\(entryId)-img")
                guard !text.isEmpty || !images.isEmpty else { return nil }
                return .message(id: entryId, segmentIndex: segmentIndex, role: "user", text: text, thinking: "", images: images, timestamp: ts)
            case "assistant_message":
                let text: String = { if case let .string(s) = obj["text"] { return s }; return "" }()
                let thinking: String = { if case let .string(s) = obj["thinking"] { return s }; return "" }()
                guard !text.isEmpty || !thinking.isEmpty else { return nil }
                if thinking.isEmpty, let completionTitle = CodexDirectiveParser.parseStandaloneCompletion(text) {
                    return .toolActivity(
                        id: entryId,
                        segmentIndex: segmentIndex,
                        toolName: "Browser",
                        summary: completionTitle,
                        isPiTaskTool: false,
                        isError: false,
                        images: [],
                        timestamp: ts
                    )
                }
                return .message(id: entryId, segmentIndex: segmentIndex, role: "assistant", text: text, thinking: thinking, images: [], timestamp: ts)
            case "error":
                let text: String = { if case let .string(s) = obj["text"] { return s }; return "" }()
                guard !text.isEmpty else { return nil }
                return .message(id: entryId, segmentIndex: segmentIndex, role: "error", text: text, thinking: "", images: [], timestamp: ts)
            case "notice":
                let text: String = { if case let .string(s) = obj["text"] { return s }; return "" }()
                let level: String = { if case let .string(s) = obj["level"] { return s }; return "info" }()
                guard !text.isEmpty else { return nil }
                return .message(id: entryId, segmentIndex: segmentIndex, role: "notice", text: text, thinking: level, images: [], timestamp: ts)
            case "tool_activity", "mcp_tool_result":
                let toolName: String = { if case let .string(s) = obj["tool_name"], !s.isEmpty { return s }; return "tool" }()
                let rawSummary: String = { if case let .string(s) = obj["summary"] { return s }; return "" }()
                let summary = Self.unwrapMCPEnvelopeIfNeeded(rawSummary)
                let isPiTask: Bool = {
                    if kind == "mcp_tool_result" { return true }
                    if case let .bool(b) = obj["is_pitask_tool"] { return b }
                    return toolName.hasPrefix("pitask_")
                }()
                let isError: Bool = { if case let .bool(b) = obj["is_error"] { return b }; return false }()
                return .toolActivity(id: entryId, segmentIndex: segmentIndex, toolName: toolName, summary: String(summary.prefix(24_000)), isPiTaskTool: isPiTask, isError: isError, images: [], timestamp: ts)
            case "compaction_divider":
                let summary: String = { if case let .string(s) = obj["summary"] { return s }; return "" }()
                return .compactionDivider(id: entryId, segmentIndex: segmentIndex, summary: String(summary.prefix(8000)), timestamp: ts)
            default:
                return nil
            }
        }

        guard type == "message" else {
            return nil
        }
        guard case let .object(msg) = obj["message"],
              case let .string(role) = msg["role"]
        else {
            return nil
        }

        if role == "toolResult" {
            let toolName: String
            if case let .string(name) = msg["toolName"], !name.isEmpty {
                toolName = name
            } else {
                toolName = "tool"
            }
            let callId: String
            if case let .string(cid) = msg["toolCallId"], !cid.isEmpty {
                callId = cid
            } else {
                callId = "line\(lineNo)"
            }
            let isError: Bool
            if case let .bool(err) = msg["isError"] {
                isError = err
            } else {
                isError = false
            }

            var resultParts: [String] = []
            var toolImages: [PiImageContent] = []
            if case let .string(plain) = msg["content"] {
                resultParts.append(plain)
            } else if case let .array(blocks) = msg["content"] {
                for (bIdx, block) in blocks.enumerated() {
                    guard case let .object(b) = block,
                          case let .string(bType) = b["type"]
                    else { continue }
                    if bType == "text", case let .string(t) = b["text"] {
                        resultParts.append(t)
                    } else if bType == "image",
                              case let .string(imgData) = b["data"],
                              case let .string(mime) = b["mimeType"],
                              !imgData.isEmpty
                    {
                        toolImages.append(PiImageContent(
                            id: "seg\(segmentIndex)-tool-\(callId)-img\(bIdx)",
                            data: imgData,
                            mimeType: mime
                        ))
                    }
                }
            }
            let resultText = resultParts.joined(separator: "\n")
            let ts: String
            if case let .string(t) = obj["timestamp"] {
                ts = t
            } else {
                ts = ""
            }
            return .toolActivity(
                id: "seg\(segmentIndex)-tool-\(callId)",
                segmentIndex: segmentIndex,
                toolName: toolName,
                summary: String(resultText.prefix(24_000)),
                isPiTaskTool: toolName.hasPrefix("pitask_"),
                isError: isError,
                images: toolImages,
                timestamp: ts
            )
        }

        guard role == "user" || role == "assistant" else {
            return nil
        }

        var textParts: [String] = []
        var thinkingParts: [String] = []
        var images: [PiImageContent] = []

        if case let .string(plain) = msg["content"] {
            textParts.append(plain)
        } else if case let .array(blocks) = msg["content"] {
            for (bIdx, block) in blocks.enumerated() {
                guard case let .object(b) = block, case let .string(bType) = b["type"] else { continue }
                if bType == "text", case let .string(t) = b["text"] {
                    textParts.append(t)
                } else if bType == "thinking", case let .string(th) = b["thinking"] {
                    thinkingParts.append(th)
                } else if bType == "image",
                          case let .string(imgData) = b["data"],
                          case let .string(mime) = b["mimeType"],
                          !imgData.isEmpty
                {
                    images.append(PiImageContent(
                        id: "seg\(segmentIndex)-line\(lineNo)-img\(bIdx)",
                        data: imgData,
                        mimeType: mime
                    ))
                }
            }
        }

        let failure = role == "assistant" ? PiInvocationFailure.summary(msg) : nil
        let rawText = (textParts + [failure].compactMap { $0 }).joined(separator: failure == nil ? "" : "\n")
        let text: String = {
            guard role == "user", !images.isEmpty else { return rawText }
            let filtered = rawText.components(separatedBy: .newlines).filter { line in
                let t = line.trimmingCharacters(in: .whitespaces)
                return !(t.hasPrefix("[Image: original ") && t.hasSuffix("]"))
            }
            return filtered.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
        }()
        let thinking = thinkingParts.joined()
        guard !text.isEmpty || !thinking.isEmpty || !images.isEmpty else { return nil }

        let entryId: String
        if case let .string(id) = obj["id"] {
            entryId = "seg\(segmentIndex)-\(id)"
        } else {
            entryId = "seg\(segmentIndex)-line\(lineNo)"
        }
        let ts: String
        if case let .string(t) = obj["timestamp"] {
            ts = t
        } else {
            ts = ""
        }

        return .message(
            id: entryId,
            segmentIndex: segmentIndex,
            role: failure == nil ? role : "error",
            text: text,
            thinking: thinking,
            images: images,
            timestamp: ts
        )
    }

    private func ensureSegmentParentDir(for segment: StreamSegmentRecord) throws {
        let dir = absoluteURL(for: segment).deletingLastPathComponent()
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    }

    public static func relativePath(taskId: String, segmentIndex: Int) -> String {
        String(format: "streams/%@/segment-%04d.jsonl", taskId, segmentIndex)
    }

    private func decodeSegment(_ row: SQLiteRow) throws -> StreamSegmentRecord {
        let owner = try row.string("task_id")
        let index = try row.int("segment_index")
        guard try row.string("jsonl_path") == Self.relativePath(taskId: owner, segmentIndex: index) else {
            throw PiTaskError.validationError("Unexpected stream path.")
        }
        try SessionFiles(paths: paths).checkStream(owner, index: index)
        return StreamSegmentRecord(
            id: try row.int64("id"),
            taskId: try row.string("task_id"),
            segmentIndex: try row.int("segment_index"),
            jsonlPath: try row.string("jsonl_path"),
            relayReason: try row.string("relay_reason"),
            handoffNote: try row.string("handoff_note"),
            handoffJson: (try? row.string("handoff_json")) ?? "",
            handoffSource: (try? row.string("handoff_source")) ?? "",
            tokensBeforeRelay: try row.int("tokens_before_relay"),
            provider: try row.string("provider"),
            modelId: try row.string("model_id"),
            runtimeKind: (try? row.string("runtime_kind")).flatMap(AgentRuntimeKind.init(rawValue:)) ?? .pi,
            externalSessionId: (try? row.string("external_session_id")) ?? "",
            isActive: try row.bool("is_active"),
            createdAt: try row.string("created_at"),
            sealedAt: try row.optionalString("sealed_at")
        )
    }

    // MARK: - History Search & Read Across Segments

    private struct IndexedHistoryEntry {
        let segment: Int
        let entryId: String
        let timestamp: String
        let role: String        // user | assistant | tool_call | tool_result
        let tool: String?
        var visibleToModel: Bool
        let content: String
    }

    public func searchHistory(
        taskId: String,
        query: String,
        roles: Set<String>? = nil,
        segment: Int? = nil,
        since: String? = nil,
        limit: Int = 10,
        offset: Int = 0,
        expandTop: Int = 0,
        before: Int = 1,
        after: Int = 1,
        maxCharsPerEntry: Int = 4000
    ) throws -> HistorySearchResult {
        let terms = query
            .split(whereSeparator: \.isWhitespace)
            .map { $0.lowercased() }
            .filter { !$0.isEmpty }
        guard !terms.isEmpty else {
            throw PiTaskError.invalidInput("History search query cannot be empty.")
        }

        let clampedLimit = max(1, min(limit, 30))
        let clampedOffset = max(0, offset)
        let segments = try listSegments(taskId: taskId)
        let activeSegIdx = segments.last(where: \.isActive)?.segmentIndex ?? segments.last?.segmentIndex ?? 0
        let targetSegments = segment.map { target in segments.filter { $0.segmentIndex == target } } ?? segments

        // Newest first. Keep the match count, but materialize only this page.
        var page: [HistorySearchHit] = []
        var total = 0
        for seg in targetSegments.reversed() {
            let entries = loadSearchableEntries(for: seg, activeSegmentIndex: activeSegIdx)
            for item in entries.reversed() {
                if let roles, !roles.isEmpty, !roles.contains(item.role) { continue }
                if let since, !since.isEmpty, !item.timestamp.isEmpty, item.timestamp < since { continue }

                let hay = item.content.lowercased()
                guard terms.allSatisfy({ hay.contains($0) }) else { continue }

                total += 1
                guard total > clampedOffset, page.count < clampedLimit else { continue }
                page.append(HistorySearchHit(
                    segment: item.segment,
                    entryId: item.entryId,
                    timestamp: item.timestamp,
                    role: item.role,
                    tool: item.tool,
                    visibleToModel: item.visibleToModel,
                    snippet: makeSnippet(content: item.content, firstTerm: terms[0])
                ))
            }
        }

        let clampedExpand = max(0, min(expandTop, 5))
        var expandedWindows: [HistoryReadResult]?
        if clampedExpand > 0, !page.isEmpty {
            let items = page.prefix(clampedExpand).compactMap { hit in
                try? readHistoryAround(
                    taskId: taskId,
                    segment: hit.segment,
                    entryId: hit.entryId,
                    before: before,
                    after: after,
                    maxCharsPerEntry: maxCharsPerEntry
                )
            }
            if !items.isEmpty {
                expandedWindows = items
            }
        }

        return HistorySearchResult(totalHits: total, hits: page, expanded: expandedWindows)
    }

    public func readHistoryAround(
        taskId: String,
        segment segmentIndex: Int,
        entryId: String,
        before: Int = 2,
        after: Int = 2,
        maxCharsPerEntry: Int = 4000
    ) throws -> HistoryReadResult {
        guard maxCharsPerEntry >= 0 else {
            throw PiTaskError.invalidInput("max_chars must be nonnegative.")
        }
        let segments = try listSegments(taskId: taskId)
        guard let seg = segments.first(where: { $0.segmentIndex == segmentIndex }) else {
            throw PiTaskError.notFound("Segment #\(segmentIndex) not found for task '\(taskId)'.")
        }
        let activeSegIdx = segments.last(where: \.isActive)?.segmentIndex ?? segments.last?.segmentIndex ?? 0
        let entries = loadSearchableEntries(for: seg, activeSegmentIndex: activeSegIdx)

        let normalizedTarget = entryId.trimmingCharacters(in: .whitespacesAndNewlines)
        let prefix = "seg\(segmentIndex)-"
        let strippedTarget = normalizedTarget.hasPrefix(prefix) ? String(normalizedTarget.dropFirst(prefix.count)) : normalizedTarget

        guard let centerIdx = entries.firstIndex(where: {
            $0.entryId == normalizedTarget || $0.entryId == strippedTarget
        }) else {
            throw PiTaskError.notFound("Entry '\(entryId)' not found in segment #\(segmentIndex).")
        }

        let clampedBefore = max(0, min(before, 10))
        let clampedAfter = max(0, min(after, 10))
        let lo = max(0, centerIdx - clampedBefore)
        let hi = min(entries.count - 1, centerIdx + clampedAfter)

        let slice = entries[lo...hi].map { item -> HistoryReadEntry in
            let isTruncated = item.content.count > maxCharsPerEntry
            let body = isTruncated
                ? String(item.content.prefix(maxCharsPerEntry)) + "\n… [truncated]"
                : item.content
            return HistoryReadEntry(
                segment: item.segment,
                entryId: item.entryId,
                timestamp: item.timestamp,
                role: item.role,
                tool: item.tool,
                visibleToModel: item.visibleToModel,
                content: body,
                truncated: isTruncated
            )
        }
        return HistoryReadResult(
            segment: segmentIndex,
            targetEntryId: entries[centerIdx].entryId,
            entries: slice
        )
    }

    private func loadSearchableEntries(for seg: StreamSegmentRecord, activeSegmentIndex: Int) -> [IndexedHistoryEntry] {
        var results: [IndexedHistoryEntry] = []
        var visibleStart = 0
        try? forEachSessionLine(in: seg) { lineNo, obj in
            if case let .string(type) = obj["type"], type == "compaction" || type == "auto_compaction" {
                visibleStart = results.count
                return
            }
            if case let .string(evType) = obj["type"],
               (evType == "pitask_acp_event" || evType == "pitask_codex_event"),
               case let .string(kind) = obj["kind"]
            {
                let ts: String = { if case let .string(t) = obj["timestamp"] { return t }; return "" }()
                let baseId: String = {
                    if case let .string(id) = obj["id"], !id.isEmpty { return id }
                    return "acp-\(lineNo)"
                }()
                switch kind {
                case "user_message":
                    guard case let .string(rawText) = obj["text"] else { return }
                    let text = rawText.trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !text.isEmpty else { return }
                    if text.hasPrefix("[PiTask Structured Relay")
                        || text.hasPrefix("[PiTask Inbox Auto-Wake]")
                        || text.hasPrefix("[PiTask Task Dispatch]")
                        || text.hasPrefix("[PiTask Auto-Wake]")
                    {
                        return
                    }
                    results.append(IndexedHistoryEntry(
                        segment: seg.segmentIndex,
                        entryId: baseId,
                        timestamp: ts,
                        role: "user",
                        tool: nil,
                        visibleToModel: false,
                        content: text
                    ))
                case "assistant_message":
                    guard case let .string(rawText) = obj["text"] else { return }
                    let text = rawText.trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !text.isEmpty else { return }
                    results.append(IndexedHistoryEntry(
                        segment: seg.segmentIndex,
                        entryId: baseId,
                        timestamp: ts,
                        role: "assistant",
                        tool: nil,
                        visibleToModel: false,
                        content: text
                    ))
                case "mcp_tool_result", "tool_activity":
                    let toolName: String = { if case let .string(n) = obj["tool_name"], !n.isEmpty { return n }; return "tool" }()
                    let summary: String = { if case let .string(s) = obj["summary"] { return s.trimmingCharacters(in: .whitespacesAndNewlines) }; return "" }()
                    guard !summary.isEmpty else { return }
                    if kind == "tool_activity",
                       (obj["is_pitask_tool"] == .bool(true) || toolName.hasPrefix("pitask_")),
                       Self.isPlaceholderToolSummary(summary)
                    {
                        return
                    }
                    results.append(IndexedHistoryEntry(
                        segment: seg.segmentIndex,
                        entryId: baseId,
                        timestamp: ts,
                        role: "tool_result",
                        tool: toolName,
                        visibleToModel: false,
                        content: summary
                    ))
                default:
                    return
                }
                return
            }
            guard case let .string(type) = obj["type"], type == "message",
                  case let .object(msg) = obj["message"],
                  case let .string(role) = msg["role"]
            else { return }

            let ts: String = {
                if case let .string(t) = obj["timestamp"] { return t }
                return ""
            }()
            let baseId: String = {
                if case let .string(id) = obj["id"], !id.isEmpty { return id }
                return "line\(lineNo)"
            }()

            if role == "user" {
                let text = extractTextContent(from: msg["content"]).trimmingCharacters(in: .whitespacesAndNewlines)
                guard !text.isEmpty else { return }
                // Skip PiTask internal harness prompts
                if text.hasPrefix("[PiTask Structured Relay")
                    || text.hasPrefix("[PiTask Inbox Auto-Wake]")
                    || text.hasPrefix("[PiTask Task Dispatch]")
                    || text.hasPrefix("[PiTask Auto-Wake]")
                {
                    return
                }
                results.append(IndexedHistoryEntry(
                    segment: seg.segmentIndex,
                    entryId: baseId,
                    timestamp: ts,
                    role: "user",
                    tool: nil,
                    visibleToModel: false,
                    content: text
                ))
            } else if role == "assistant" {
                // Plain assistant text (skips thinking & images)
                let text = extractTextContent(from: msg["content"]).trimmingCharacters(in: .whitespacesAndNewlines)
                if !text.isEmpty {
                    results.append(IndexedHistoryEntry(
                        segment: seg.segmentIndex,
                        entryId: baseId,
                        timestamp: ts,
                        role: "assistant",
                        tool: nil,
                        visibleToModel: false,
                        content: text
                    ))
                }
                // Tool call invocations inside assistant content array
                if case let .array(blocks) = msg["content"] {
                    for (bIdx, block) in blocks.enumerated() {
                        guard case let .object(b) = block,
                              case let .string(bType) = b["type"],
                              bType == "toolCall" || bType == "tool_use"
                        else { continue }
                        let toolName: String = {
                            if case let .string(n) = b["name"] { return n }
                            return "tool"
                        }()
                        let callId: String = {
                            if case let .string(cid) = b["id"], !cid.isEmpty { return "call-\(cid)" }
                            return "\(baseId)-call\(bIdx)"
                        }()
                        let argsVal = b["arguments"] ?? b["input"]
                        let argsStr: String = {
                            guard let argsVal, let json = try? CanonicalJSON.encodeCompact(argsVal) else { return "" }
                            return json
                        }()
                        let body = argsStr.isEmpty ? toolName : "\(toolName) \(argsStr)"
                        results.append(IndexedHistoryEntry(
                            segment: seg.segmentIndex,
                            entryId: callId,
                            timestamp: ts,
                            role: "tool_call",
                            tool: toolName,
                            visibleToModel: false,
                            content: body
                        ))
                    }
                }
            } else if role == "toolResult" {
                let text = extractTextContent(from: msg["content"]).trimmingCharacters(in: .whitespacesAndNewlines)
                guard !text.isEmpty else { return }
                let toolName: String = {
                    if case let .string(n) = msg["toolName"], !n.isEmpty { return n }
                    return "tool"
                }()
                let callId: String = {
                    if case let .string(cid) = msg["toolCallId"], !cid.isEmpty { return "tool-\(cid)" }
                    return baseId
                }()
                results.append(IndexedHistoryEntry(
                    segment: seg.segmentIndex,
                    entryId: callId,
                    timestamp: ts,
                    role: "tool_result",
                    tool: toolName,
                    visibleToModel: false,
                    content: text
                ))
            }
        }
        if seg.segmentIndex == activeSegmentIndex {
            for i in visibleStart..<results.count { results[i].visibleToModel = true }
        }
        return results
    }

    private func makeSnippet(content: String, firstTerm: String) -> String {
        let singleLine = content.replacingOccurrences(of: "\r\n", with: " ")
            .replacingOccurrences(of: "\n", with: " ")
        let maxLen = 400
        guard singleLine.count > maxLen else { return singleLine }

        let lower = singleLine.lowercased()
        let centerIdx: String.Index
        if let range = lower.range(of: firstTerm) {
            // Map offset safely
            let offset = lower.distance(from: lower.startIndex, to: range.lowerBound)
            centerIdx = singleLine.index(singleLine.startIndex, offsetBy: min(offset, singleLine.count - 1))
        } else {
            centerIdx = singleLine.startIndex
        }

        let startOffset = max(0, singleLine.distance(from: singleLine.startIndex, to: centerIdx) - 150)
        let startIdx = singleLine.index(singleLine.startIndex, offsetBy: startOffset)
        let endOffset = min(singleLine.count, startOffset + maxLen)
        let endIdx = singleLine.index(singleLine.startIndex, offsetBy: endOffset)

        var snippet = String(singleLine[startIdx..<endIdx]).trimmingCharacters(in: .whitespaces)
        if startOffset > 0 { snippet = "…" + snippet }
        if endOffset < singleLine.count { snippet += "…" }
        return snippet
    }

    static func unwrapMCPEnvelopeIfNeeded(_ text: String) -> String {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.hasPrefix("{") else { return text }

        if let data = trimmed.data(using: .utf8),
           let dict = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        {
            if let content = dict["content"] as? [[String: Any]] {
                let texts = content.compactMap { entry -> String? in
                    guard let t = entry["text"] as? String, !t.isEmpty else { return nil }
                    return t
                }
                if !texts.isEmpty {
                    return texts.joined(separator: "\n")
                }
                let imageCount = content.filter { ($0["type"] as? String) == "image" }.count
                if imageCount > 0 {
                    return imageCount == 1 ? "Image" : "Image ×\(imageCount)"
                }
            }

            if let meta = dict["_meta"] as? [String: Any] {
                var stripped = dict
                stripped.removeValue(forKey: "_meta")
                if let content = stripped["content"] as? [[String: Any]], content.isEmpty {
                    stripped.removeValue(forKey: "content")
                }
                if !stripped.isEmpty,
                   let cleanData = try? JSONSerialization.data(withJSONObject: stripped, options: [.sortedKeys]),
                   let cleanStr = String(data: cleanData, encoding: .utf8),
                   cleanStr != "{}"
                {
                    return cleanStr
                }
                if let ms = meta["codex/nodeReplExecutionDurationMs"] as? NSNumber {
                    return "Done (\(ms.intValue)ms)"
                }
                return "Done"
            }

            return text
        }

        // Handle persisted MCP tool summaries truncated at 240 chars before closing JSON brace
        if trimmed.hasPrefix("{\"_meta\":") {
            let marker = "\"codex/nodeReplExecutionDurationMs\":"
            if let range = trimmed.range(of: marker) {
                let digits = trimmed[range.upperBound...].prefix(while: \.isNumber)
                if !digits.isEmpty {
                    return "Done (\(digits)ms)"
                }
            }
            return "Done"
        }

        return text
    }

    public static func encodeUserImages(_ images: [PiImageContent]) -> JSONValue {
        .array(images.map { img in
            var obj: [String: JSONValue] = [
                "id": .string(img.id),
                "mimeType": .string(img.mimeType),
            ]
            if let filePath = img.filePath, !filePath.isEmpty {
                obj["filePath"] = .string(filePath)
            } else if !img.data.isEmpty {
                obj["data"] = .string(img.data)
            }
            if let fileName = img.fileName, !fileName.isEmpty {
                obj["fileName"] = .string(fileName)
            }
            return .object(obj)
        })
    }

    public static func decodeUserImages(_ value: JSONValue?, idPrefix: String = "img") -> [PiImageContent] {
        guard case let .array(items) = value else { return [] }
        var decoded: [PiImageContent] = []
        for (idx, item) in items.enumerated() {
            guard case let .object(obj) = item else { continue }
            let filePath: String? = {
                if case let .string(s) = obj["filePath"], !s.isEmpty { return s }
                return nil
            }()
            let data: String = {
                if case let .string(s) = obj["data"] { return s }
                return ""
            }()
            guard filePath != nil || !data.isEmpty else { continue }
            let id: String = {
                if case let .string(s) = obj["id"], !s.isEmpty { return s }
                return "\(idPrefix)-\(idx)"
            }()
            let mimeType: String = {
                if case let .string(s) = obj["mimeType"], !s.isEmpty { return s }
                return "image/png"
            }()
            let fileName: String? = {
                if case let .string(s) = obj["fileName"], !s.isEmpty { return s }
                return nil
            }()
            decoded.append(PiImageContent(
                id: id,
                data: data,
                mimeType: mimeType,
                filePath: filePath,
                fileName: fileName
            ))
        }
        return decoded
    }
}
