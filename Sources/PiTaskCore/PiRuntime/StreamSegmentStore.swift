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

    /// Returns the active segment for `taskId`, creating `segment-0001.jsonl` if none exists yet.
    @discardableResult
    public func ensureActiveSegment(taskId: String, now: Date = Date()) throws -> StreamSegmentRecord {
        if let existing = try activeSegment(taskId: taskId) {
            try ensureSegmentParentDir(for: existing)
            return existing
        }

        let existingAll = try listSegments(taskId: taskId)
        let nextIndex = (existingAll.last?.segmentIndex ?? 0) + 1
        let relPath = Self.relativePath(taskId: taskId, segmentIndex: nextIndex)
        let nowStr = ISO8601Clock.nowString(date: now)

        try db.inTransaction {
            try db.execute(
                """
                INSERT INTO \(table(taskId))
                    (task_id, segment_index, jsonl_path, relay_reason, handoff_note, tokens_before_relay, provider, model_id, is_active, created_at, sealed_at)
                VALUES (?, ?, ?, 'initial', '', 0, '', '', 1, ?, NULL);
                """,
                bindings: [.text(taskId), .integer(Int64(nextIndex)), .text(relPath), .text(nowStr)]
            )
        }

        guard let created = try activeSegment(taskId: taskId) else {
            throw PiTaskError.sqliteError(code: -1, message: "Failed to create initial stream segment for \(taskId).")
        }
        try ensureSegmentParentDir(for: created)
        return created
    }

    /// Persists a structured handoff payload onto the currently active segment before rotation.
    @discardableResult
    public func savePendingHandoff(
        taskId: String,
        handoff: StructuredHandoff,
        now: Date = Date()
    ) throws -> StreamSegmentRecord {
        let current = try ensureActiveSegment(taskId: taskId, now: now)
        let jsonStr = try CanonicalJSON.encodeCompact(handoff)
        let summary = handoff.summaryText
        try db.inTransaction {
            try db.execute(
                """
                UPDATE \(table(taskId))
                SET handoff_note = ?, handoff_json = ?, handoff_source = 'structured'
                WHERE id = ? AND task_id = ?;
                """,
                bindings: [.text(summary), .text(jsonStr), .integer(current.id), .text(taskId)]
            )
        }
        guard let updated = try activeSegment(taskId: taskId) else {
            throw PiTaskError.notFound("Active stream segment not found for \(taskId).")
        }
        return updated
    }

    /// Seals the current active segment with `handoffNote` and rotates to `segment-000(N+1).jsonl`.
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
        now: Date = Date()
    ) throws -> StreamSegmentRecord {
        let current = try ensureActiveSegment(taskId: taskId, now: now)
        let nextIndex = current.segmentIndex + 1
        let nextRelPath = Self.relativePath(taskId: taskId, segmentIndex: nextIndex)
        let nowStr = ISO8601Clock.nowString(date: now)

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

        try db.inTransaction {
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
                    (task_id, segment_index, jsonl_path, relay_reason, handoff_note, handoff_json, handoff_source, tokens_before_relay, provider, model_id, is_active, created_at, sealed_at)
                VALUES (?, ?, ?, ?, '', '', '', 0, ?, ?, 1, ?, NULL);
                """,
                bindings: [
                    .text(taskId),
                    .integer(Int64(nextIndex)),
                    .text(nextRelPath),
                    .text(relayReason),
                    .text(provider),
                    .text(modelId),
                    .text(nowStr),
                ]
            )
        }

        guard let nextSeg = try activeSegment(taskId: taskId) else {
            throw PiTaskError.sqliteError(code: -1, message: "Failed to rotate stream segment for \(taskId).")
        }
        try ensureSegmentParentDir(for: nextSeg)
        return nextSeg
    }

    /// Counts compaction events recorded in the currently active segment file (since the last Structured Relay).
    public func activeSegmentRelayMetrics(taskId: String) -> (compactionCount: Int, startedAt: String) {
        guard let seg = try? activeSegment(taskId: taskId) else {
            return (0, "")
        }
        let fileURL = absoluteURL(for: seg)
        guard let data = try? Data(contentsOf: fileURL), !data.isEmpty else {
            return (0, seg.createdAt)
        }
        let frames = ByteLineSplitter.splitAll(data)
        var compactions = 0
        for frame in frames {
            guard let obj = try? JSONDecoder().decode([String: JSONValue].self, from: frame),
                  case let .string(type) = obj["type"]
            else { continue }
            if type == "compaction" || type == "auto_compaction" {
                compactions += 1
            }
        }
        return (compactions, seg.createdAt)
    }

    /// Aggregates cumulative Token, Cost, Turn, Tool, and Compaction metrics across ALL segments (1..N) since task start.
    public func computeTaskCumulativeStats(taskId: String) -> TaskCumulativeUsageStats {
        guard let segments = try? listSegments(taskId: taskId), !segments.isEmpty else {
            return TaskCumulativeUsageStats()
        }
        var total = TaskCumulativeUsageStats(segmentCount: segments.count)
        for seg in segments {
            let fileURL = absoluteURL(for: seg)
            guard let data = try? Data(contentsOf: fileURL), !data.isEmpty else { continue }
            for frame in ByteLineSplitter.splitAll(data) {
                guard let obj = try? JSONDecoder().decode([String: JSONValue].self, from: frame),
                      case let .string(type) = obj["type"]
                else { continue }
                if type == "compaction" || type == "auto_compaction" {
                    total.compactionCount += 1
                    continue
                }
                guard type == "message",
                      case let .object(msg) = obj["message"],
                      case let .string(role) = msg["role"]
                else { continue }
                if role == "user" {
                    total.userMessages += 1
                } else if role == "toolResult" {
                    total.toolCalls += 1
                } else if role == "assistant", case let .object(usage) = msg["usage"] {
                    let inp = intVal(usage["input"])
                    let out = intVal(usage["output"])
                    let cr = intVal(usage["cacheRead"])
                    let cw = intVal(usage["cacheWrite"])
                    let tot = intVal(usage["totalTokens"])
                    total.inputTokens += inp
                    total.outputTokens += out
                    total.cacheReadTokens += cr
                    total.cacheWriteTokens += cw
                    total.totalTokens += tot > 0 ? tot : (inp + out + cr + cw)
                    if case let .object(costObj) = usage["cost"], case let .number(c) = costObj["total"] {
                        total.cost += c
                    } else if case let .number(c) = usage["cost"] {
                        total.cost += c
                    }
                }
            }
        }
        return total
    }

    private func intVal(_ value: JSONValue?) -> Int {
        if case let .number(n) = value { return Int(n) }
        return 0
    }

    /// Loads and splices all segments (`1..N`) into a single continuous timeline with relay dividers.
    public func loadSplicedTimeline(taskId: String) throws -> [StreamTimelineEntry] {
        let segments = try listSegments(taskId: taskId)
        var entries: [StreamTimelineEntry] = []

        for (idx, seg) in segments.enumerated() {
            let fileURL = absoluteURL(for: seg)
            let segData: Data
            do {
                segData = try Data(contentsOf: fileURL)
            } catch let error as CocoaError where error.code == .fileReadNoSuchFile {
                // A segment may not have been written yet. Still display other segments.
                segData = Data()
            }
            let frames = ByteLineSplitter.splitAll(segData)

            if idx > 0 {
                let prev = segments[idx - 1]
                let injectedPreview = extractInitialInjectedContext(from: frames)
                entries.append(.relayDivider(
                    id: "relay-\(seg.taskId)-\(seg.segmentIndex)",
                    segmentIndex: seg.segmentIndex,
                    relayReason: seg.relayReason,
                    handoffNote: prev.handoffNote,
                    handoff: prev.parsedHandoff,
                    handoffSource: prev.handoffSource,
                    injectedContextPreview: injectedPreview,
                    sealedAt: prev.sealedAt ?? seg.createdAt
                ))
            }

            guard !frames.isEmpty else { continue }
            for (lineNo, frame) in frames.enumerated() {
                guard let obj = try? JSONDecoder().decode([String: JSONValue].self, from: frame) else { continue }
                if let entry = parseSessionLine(obj, segmentIndex: seg.segmentIndex, lineNo: lineNo) {
                    entries.append(entry)
                }
            }
        }
        return entries
    }

    /// Extracts PiTask-injected prompt sections from the first system/context entry of a new segment
    /// so humans can inspect what the model actually received after a Structured Relay.
    private func extractInitialInjectedContext(from frames: [Data]) -> String {
        for frame in frames.prefix(12) {
            guard let obj = try? JSONDecoder().decode([String: JSONValue].self, from: frame),
                  case let .string(type) = obj["type"]
            else { continue }
            if type == "message",
               case let .object(msg) = obj["message"],
               case let .string(role) = msg["role"],
               role == "system"
            {
                let text = extractTextContent(from: msg["content"])
                if !text.isEmpty {
                    // Prefer showing PiTask's own injected sections if present
                    if let range = text.range(of: "<pitask_") ?? text.range(of: "# PiTask Structured Context") {
                        return String(text[range.lowerBound...].prefix(4000))
                    }
                    return String(text.prefix(4000))
                }
            }
        }
        return ""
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
        let visibleToModel: Bool
        let content: String
    }

    public func searchHistory(
        taskId: String,
        query: String,
        roles: Set<String>? = nil,
        segment: Int? = nil,
        since: String? = nil,
        limit: Int = 10,
        offset: Int = 0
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

        var allHits: [HistorySearchHit] = []
        for seg in targetSegments {
            let entries = loadSearchableEntries(for: seg, activeSegmentIndex: activeSegIdx)
            for item in entries {
                if let roles, !roles.isEmpty, !roles.contains(item.role) { continue }
                if let since, !since.isEmpty, !item.timestamp.isEmpty, item.timestamp < since { continue }

                let hay = item.content.lowercased()
                guard terms.allSatisfy({ hay.contains($0) }) else { continue }

                allHits.append(HistorySearchHit(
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

        // Most recent hits first
        allHits.reverse()
        let total = allHits.count
        let page: [HistorySearchHit]
        if clampedOffset < total {
            let end = min(total, clampedOffset + clampedLimit)
            page = Array(allHits[clampedOffset..<end])
        } else {
            page = []
        }
        return HistorySearchResult(totalHits: total, hits: page)
    }

    public func readHistoryAround(
        taskId: String,
        segment segmentIndex: Int,
        entryId: String,
        before: Int = 2,
        after: Int = 2,
        maxCharsPerEntry: Int = 4000
    ) throws -> HistoryReadResult {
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
        let fileURL = absoluteURL(for: seg)
        guard let data = try? Data(contentsOf: fileURL), !data.isEmpty else { return [] }
        let frames = ByteLineSplitter.splitAll(data)

        // Locate the last compaction line inside this segment (only matters when seg is active)
        var lastCompactionLine = -1
        var decodedFrames: [(lineNo: Int, obj: [String: JSONValue])] = []
        decodedFrames.reserveCapacity(frames.count)
        for (lineNo, frame) in frames.enumerated() {
            guard let obj = try? JSONDecoder().decode([String: JSONValue].self, from: frame) else { continue }
            if case let .string(type) = obj["type"], type == "compaction" || type == "auto_compaction" {
                lastCompactionLine = lineNo
            }
            decodedFrames.append((lineNo, obj))
        }

        let isCurrentSegment = (seg.segmentIndex == activeSegmentIndex)
        var results: [IndexedHistoryEntry] = []

        for (lineNo, obj) in decodedFrames {
            guard case let .string(type) = obj["type"], type == "message",
                  case let .object(msg) = obj["message"],
                  case let .string(role) = msg["role"]
            else { continue }

            let ts: String = {
                if case let .string(t) = obj["timestamp"] { return t }
                return ""
            }()
            let baseId: String = {
                if case let .string(id) = obj["id"], !id.isEmpty { return id }
                return "line\(lineNo)"
            }()
            let visible = isCurrentSegment && lineNo > lastCompactionLine

            if role == "user" {
                let text = extractTextContent(from: msg["content"]).trimmingCharacters(in: .whitespacesAndNewlines)
                guard !text.isEmpty else { continue }
                // Skip PiTask internal harness prompts
                if text.hasPrefix("[PiTask Structured Relay")
                    || text.hasPrefix("[PiTask Inbox Auto-Wake]")
                    || text.hasPrefix("[PiTask Auto-Wake]")
                {
                    continue
                }
                results.append(IndexedHistoryEntry(
                    segment: seg.segmentIndex,
                    entryId: baseId,
                    timestamp: ts,
                    role: "user",
                    tool: nil,
                    visibleToModel: visible,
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
                        visibleToModel: visible,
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
                            visibleToModel: visible,
                            content: body
                        ))
                    }
                }
            } else if role == "toolResult" {
                let text = extractTextContent(from: msg["content"]).trimmingCharacters(in: .whitespacesAndNewlines)
                guard !text.isEmpty else { continue }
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
                    visibleToModel: visible,
                    content: text
                ))
            }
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
}
