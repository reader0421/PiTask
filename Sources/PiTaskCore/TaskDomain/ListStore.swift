import Foundation

public struct GlobalListSummary: Sendable, Equatable, Identifiable {
    public var list: StructuredList
    public var activeRecords: Int

    public var id: Int64 { list.id }

    public init(list: StructuredList, activeRecords: Int) {
        self.list = list
        self.activeRecords = activeRecords
    }
}

public struct ListUpsertItemSpec: Codable, Sendable, Equatable {
    public var recordId: Int64?
    public var data: [String: JSONValue]

    enum CodingKeys: String, CodingKey {
        case recordId = "record_id"
        case data
    }

    public init(recordId: Int64? = nil, data: [String: JSONValue]) {
        self.recordId = recordId
        self.data = data
    }
}

/// Store for strongly-typed structured wide-table lists (`lists`, `list_records`, `list_revisions`).
public final class ListStore: Sendable {
    public let db: SQLiteDatabase
    public let snapshots: SnapshotManager

    public init(db: SQLiteDatabase, snapshots: SnapshotManager) {
        self.db = db
        self.snapshots = snapshots
    }

    public func listForTask(_ taskId: String, includeArchived: Bool = false) throws -> [StructuredList] {
        var sql = "SELECT * FROM lists WHERE task_id = ?"
        if !includeArchived {
            sql += " AND state = 'active'"
        }
        sql += " ORDER BY id ASC;"
        let rows = try db.query(sql, bindings: [.text(taskId)])
        return try rows.map(decodeList)
    }

    func activeCounts(taskId: String) throws -> [Int64: Int] {
        let rows = try db.query(
            """
            SELECT r.list_id, COUNT(*) AS cnt
            FROM list_records r JOIN lists l ON l.id = r.list_id
            WHERE l.task_id = ? AND l.state = 'active' AND r.state = 'active'
            GROUP BY r.list_id
            """, bindings: [.text(taskId)]
        )
        var counts: [Int64: Int] = [:]
        for row in rows {
            counts[try row.int64("list_id")] = try row.int("cnt")
        }
        return counts
    }

    public func listAll(includeArchived: Bool = true) throws -> [GlobalListSummary] {
        let sql = includeArchived
            ? "SELECT * FROM lists WHERE state != 'deleted' ORDER BY updated_at DESC, id DESC;"
            : "SELECT * FROM lists WHERE state = 'active' ORDER BY updated_at DESC, id DESC;"
        let lists = try db.query(sql).map(decodeList)
        let countRows = try db.query("SELECT list_id, COUNT(*) AS cnt FROM list_records WHERE state = 'active' GROUP BY list_id;")
        var counts: [Int64: Int] = [:]
        for row in countRows {
            counts[try row.int64("list_id")] = try row.int("cnt")
        }
        return lists.map { GlobalListSummary(list: $0, activeRecords: counts[$0.id] ?? 0) }
    }

    public func getList(taskId: String, key: String) throws -> StructuredList? {
        let rows = try db.query("SELECT * FROM lists WHERE task_id = ? AND key = ?;", bindings: [.text(taskId), .text(key)])
        return try rows.first.map(decodeList)
    }

    public func getList(id: Int64) throws -> StructuredList? {
        let rows = try db.query("SELECT * FROM lists WHERE id = ?;", bindings: [.integer(id)])
        return try rows.first.map(decodeList)
    }

    public func requireList(taskId: String, key: String) throws -> StructuredList {
        guard let list = try getList(taskId: taskId, key: key) else {
            throw PiTaskError.notFound("Structured list '\(key)' not found on task '\(taskId)'.")
        }
        return list
    }

    @discardableResult
    public func createList(
        taskId: String,
        key rawKey: String,
        title: String,
        description: String = "",
        fields: [String: ListFieldDefinition],
        actor: String = "cli",
        now: Date = Date()
    ) throws -> StructuredList {
        let key = try ProjectStore.validateSlug(rawKey)
        let cleanTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanTitle.isEmpty else {
            throw PiTaskError.invalidInput("List title cannot be empty.")
        }
        guard !fields.isEmpty else {
            throw PiTaskError.validationError("Structured list must define at least one field.")
        }
        for (fieldName, def) in fields {
            if def.type == .select, (def.options ?? []).isEmpty {
                throw PiTaskError.validationError("Select field '\(fieldName)' must declare non-empty 'options'.")
            }
        }

        let fieldsJson = try CanonicalJSON.encodeCompact(fields)
        let nowStr = ISO8601Clock.nowString(date: now)

        let listId: Int64 = try db.inTransaction {
            try db.execute(
                """
                INSERT INTO lists (task_id, key, title, description, fields_json, state, revision, created_at, updated_at)
                VALUES (?, ?, ?, ?, ?, 'active', 1, ?, ?);
                """,
                bindings: [
                    .text(taskId),
                    .text(key),
                    .text(cleanTitle),
                    .text(description),
                    .text(fieldsJson),
                    .text(nowStr),
                    .text(nowStr),
                ]
            )
            let insertedId = try db.lastInsertRowID()
            try db.execute(
                """
                INSERT INTO list_revisions (list_id, record_id, revision, action, actor, occurred_at, changes_json)
                VALUES (?, NULL, 1, 'create_list', ?, ?, ?);
                """,
                bindings: [.integer(insertedId), .text(actor), .text(nowStr), .text(fieldsJson)]
            )
            try snapshots.markPending(.lists, listID: insertedId, in: db)
            return insertedId
        }

        try snapshots.publish(.lists, listID: listId, from: db)
        guard let created = try getList(id: listId) else {
            throw PiTaskError.notFound("Structured list #\(listId) not found after insert.")
        }
        return created
    }

    public func listItems(listId: Int64, includeArchived: Bool = false) throws -> [ListRecordItem] {
        var sql = "SELECT * FROM list_records WHERE list_id = ?"
        if !includeArchived {
            sql += " AND state = 'active'"
        }
        sql += " ORDER BY id ASC;"
        let rows = try db.query(sql, bindings: [.integer(listId)])
        return try rows.map(decodeRecord)
    }

    @discardableResult
    public func upsertItem(
        listId: Int64,
        recordId: Int64? = nil,
        data: [String: JSONValue],
        actor: String = "cli",
        now: Date = Date()
    ) throws -> ListRecordItem {
        try upsertItemsBatch(
            listId: listId,
            items: [ListUpsertItemSpec(recordId: recordId, data: data)],
            actor: actor,
            now: now
        )[0]
    }

    @discardableResult
    public func upsertItemsBatch(
        listId: Int64,
        items: [ListUpsertItemSpec],
        actor: String = "cli",
        now: Date = Date()
    ) throws -> [ListRecordItem] {
        guard !items.isEmpty else {
            throw PiTaskError.invalidInput("Batch items array cannot be empty.")
        }
        guard let list = try getList(id: listId) else {
            throw PiTaskError.notFound("Structured list #\(listId) not found.")
        }
        let prepared: [(recordId: Int64?, dataJson: String)] = try items.map { item in
            let validated = try validateRecordData(item.data, schema: list.fields)
            let dataJson = try CanonicalJSON.encodeCompact(validated)
            return (item.recordId, dataJson)
        }
        let nowStr = ISO8601Clock.nowString(date: now)

        var resolvedIds: [Int64] = []
        resolvedIds.reserveCapacity(prepared.count)
        try snapshots.mutate(.lists, listID: listId, in: db) {
            for entry in prepared {
                if let recordId = entry.recordId {
                    let existingRows = try db.query(
                        "SELECT revision FROM list_records WHERE id = ? AND list_id = ?;",
                        bindings: [.integer(recordId), .integer(listId)]
                    )
                    guard let existing = existingRows.first else {
                        throw PiTaskError.notFound("List record #\(recordId) not found in list #\(listId).")
                    }
                    let nextRev = try existing.int("revision") + 1
                    try db.execute(
                        """
                        UPDATE list_records
                        SET data_json = ?, revision = ?, updated_at = ?
                        WHERE id = ? AND list_id = ?;
                        """,
                        bindings: [.text(entry.dataJson), .integer(Int64(nextRev)), .text(nowStr), .integer(recordId), .integer(listId)]
                    )
                    try db.execute(
                        """
                        INSERT INTO list_revisions (list_id, record_id, revision, action, actor, occurred_at, changes_json)
                        VALUES (?, ?, ?, 'update_record', ?, ?, ?);
                        """,
                        bindings: [.integer(listId), .integer(recordId), .integer(Int64(nextRev)), .text(actor), .text(nowStr), .text(entry.dataJson)]
                    )
                    resolvedIds.append(recordId)
                } else {
                    try db.execute(
                        """
                        INSERT INTO list_records (list_id, data_json, state, revision, created_at, updated_at)
                        VALUES (?, ?, 'active', 1, ?, ?);
                        """,
                        bindings: [.integer(listId), .text(entry.dataJson), .text(nowStr), .text(nowStr)]
                    )
                    let newId = try db.lastInsertRowID()
                    try db.execute(
                        """
                        INSERT INTO list_revisions (list_id, record_id, revision, action, actor, occurred_at, changes_json)
                        VALUES (?, ?, 1, 'insert_record', ?, ?, ?);
                        """,
                        bindings: [.integer(listId), .integer(newId), .text(actor), .text(nowStr), .text(entry.dataJson)]
                    )
                    resolvedIds.append(newId)
                }
            }
        }

        return try resolvedIds.map { rid in
            let rows = try db.query("SELECT * FROM list_records WHERE id = ?;", bindings: [.integer(rid)])
            guard let first = rows.first else {
                throw PiTaskError.notFound("List record #\(rid) not found after upsert.")
            }
            return try decodeRecord(first)
        }
    }

    @discardableResult
    public func archiveList(listId: Int64, actor: String = "cli", now: Date = Date()) throws -> StructuredList {
        let nowStr = ISO8601Clock.nowString(date: now)
        try snapshots.mutate(.lists, listID: listId, in: db) {
            guard let list = try getList(id: listId) else {
                throw PiTaskError.notFound("Structured list #\(listId) not found.")
            }
            let nextRev = list.revision + 1
            try db.execute(
                "UPDATE lists SET state = 'archived', revision = ?, updated_at = ? WHERE id = ?;",
                bindings: [.integer(Int64(nextRev)), .text(nowStr), .integer(listId)]
            )
            try db.execute(
                """
                INSERT INTO list_revisions (list_id, record_id, revision, action, actor, occurred_at, changes_json)
                VALUES (?, NULL, ?, 'archive_list', ?, ?, '{"state":"archived"}');
                """,
                bindings: [.integer(listId), .integer(Int64(nextRev)), .text(actor), .text(nowStr)]
            )
        }
        guard let archived = try getList(id: listId) else {
            throw PiTaskError.notFound("Structured list #\(listId) not found after archive.")
        }
        return archived
    }

    public func archiveItem(listId: Int64, recordId: Int64, actor: String = "ui", now: Date = Date()) throws {
        let nowStr = ISO8601Clock.nowString(date: now)
        try snapshots.mutate(.lists, listID: listId, in: db) {
            let existingRows = try db.query(
                "SELECT revision FROM list_records WHERE id = ? AND list_id = ?;",
                bindings: [.integer(recordId), .integer(listId)]
            )
            guard let existing = existingRows.first else {
                throw PiTaskError.notFound("List record #\(recordId) not found in list #\(listId).")
            }
            let nextRev = try existing.int("revision") + 1
            try db.execute(
                """
                UPDATE list_records
                SET state = 'archived', revision = ?, updated_at = ?
                WHERE id = ? AND list_id = ?;
                """,
                bindings: [.integer(Int64(nextRev)), .text(nowStr), .integer(recordId), .integer(listId)]
            )
            try db.execute(
                """
                INSERT INTO list_revisions (list_id, record_id, revision, action, actor, occurred_at, changes_json)
                VALUES (?, ?, ?, 'archive_record', ?, ?, '{"state":"archived"}');
                """,
                bindings: [.integer(listId), .integer(recordId), .integer(Int64(nextRev)), .text(actor), .text(nowStr)]
            )
        }
    }

    public func listRevisions(listId: Int64, limit: Int = 150) throws -> [ListRevisionRecord] {
        let rows = try db.query(
            """
            SELECT * FROM list_revisions
            WHERE list_id = ?
            ORDER BY id DESC
            LIMIT ?;
            """,
            bindings: [.integer(listId), .integer(Int64(max(1, limit)))]
        )
        return try rows.map { row in
            ListRevisionRecord(
                id: try row.int64("id"),
                listId: try row.int64("list_id"),
                recordId: try row.optionalInt64("record_id"),
                revision: try row.int("revision"),
                action: try row.string("action"),
                actor: try row.string("actor"),
                occurredAt: try row.string("occurred_at"),
                changesJson: try row.string("changes_json")
            )
        }
    }

    public func stats(listId: Int64, groupBy fieldName: String? = nil) throws -> ListStats {
        guard let list = try getList(id: listId) else {
            throw PiTaskError.notFound("Structured list #\(listId) not found.")
        }
        let items = try listItems(listId: listId, includeArchived: false)
        return try Self.stats(list: list, items: items, groupBy: fieldName)
    }

    public static func stats(list: StructuredList, items: [ListRecordItem], groupBy fieldName: String?) throws -> ListStats {
        var counts: [String: Int] = [:]
        if let fieldName, !fieldName.isEmpty {
            guard list.fields[fieldName] != nil else {
                throw PiTaskError.validationError("Field '\(fieldName)' is not defined on list '\(list.key)'.")
            }
            for item in items {
                let key = item.data[fieldName]?.displayString ?? "(empty)"
                counts[key, default: 0] += 1
            }
        }
        return ListStats(
            listId: list.id,
            key: list.key,
            title: list.title,
            totalActive: items.count,
            groupByField: fieldName,
            counts: counts
        )
    }

    // MARK: - Validation

    public func validateRecordData(
        _ data: [String: JSONValue],
        schema: [String: ListFieldDefinition]
    ) throws -> [String: JSONValue] {
        for key in data.keys where schema[key] == nil {
            throw PiTaskError.validationError("Unknown field '\(key)' not declared in list schema.")
        }

        for (fieldName, def) in schema {
            let value = data[fieldName]
            if value == nil || value == .null {
                if def.required {
                    throw PiTaskError.validationError("Missing required field '\(fieldName)'.")
                }
                continue
            }
            guard let value else { continue }

            switch def.type {
            case .text:
                guard case .string = value else {
                    throw PiTaskError.validationError("Field '\(fieldName)' expects a string (text).")
                }
            case .number:
                guard case .number = value else {
                    throw PiTaskError.validationError("Field '\(fieldName)' expects a number.")
                }
            case .bool:
                guard case .bool = value else {
                    throw PiTaskError.validationError("Field '\(fieldName)' expects a boolean.")
                }
            case .select:
                guard case let .string(str) = value else {
                    throw PiTaskError.validationError("Field '\(fieldName)' expects a string matching select options.")
                }
                if let options = def.options, !options.contains(str) {
                    throw PiTaskError.validationError("Field '\(fieldName)' value '\(str)' is not in allowed options: \(options.joined(separator: ", ")).")
                }
            case .date:
                guard case let .string(str) = value, Self.isValidDateString(str) else {
                    throw PiTaskError.validationError("Field '\(fieldName)' expects an ISO date (YYYY-MM-DD or ISO-8601 timestamp).")
                }
            case .link:
                guard case let .string(str) = value,
                      let url = URL(string: str),
                      let scheme = url.scheme,
                      !scheme.isEmpty
                else {
                    throw PiTaskError.validationError("Field '\(fieldName)' expects a valid URL with scheme (e.g. https://...).")
                }
            }
        }
        return data
    }

    private static func isValidDateString(_ value: String) -> Bool {
        if ISO8601Clock.parse(value) != nil { return true }
        let df = DateFormatter()
        df.locale = Locale(identifier: "en_US_POSIX")
        df.dateFormat = "yyyy-MM-dd"
        return df.date(from: value) != nil
    }

    private func decodeList(_ row: SQLiteRow) throws -> StructuredList {
        let fieldsJson = try row.string("fields_json")
        let fields = try CanonicalJSON.decodeData([String: ListFieldDefinition].self, from: Data(fieldsJson.utf8), context: "list fields_json")
        return StructuredList(
            id: try row.int64("id"),
            taskId: try row.string("task_id"),
            key: try row.string("key"),
            title: try row.string("title"),
            description: try row.string("description"),
            fields: fields,
            state: ListState(rawValue: try row.string("state")) ?? .active,
            revision: try row.int("revision"),
            createdAt: try row.string("created_at"),
            updatedAt: try row.string("updated_at")
        )
    }

    private func decodeRecord(_ row: SQLiteRow) throws -> ListRecordItem {
        let dataJson = try row.string("data_json")
        let data = try CanonicalJSON.decodeData([String: JSONValue].self, from: Data(dataJson.utf8), context: "list record data_json")
        return ListRecordItem(
            id: try row.int64("id"),
            listId: try row.int64("list_id"),
            data: data,
            state: ListState(rawValue: try row.string("state")) ?? .active,
            revision: try row.int("revision"),
            createdAt: try row.string("created_at"),
            updatedAt: try row.string("updated_at")
        )
    }
}
