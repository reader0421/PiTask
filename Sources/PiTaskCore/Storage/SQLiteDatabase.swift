import Foundation
import SQLite3

private let SQLITE_TRANSIENT_DESTRUCTOR = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

public enum SQLiteValue: Sendable, Equatable {
    case null
    case integer(Int64)
    case double(Double)
    case text(String)
    case blob(Data)
}

public struct SQLiteRow: Sendable, Equatable {
    private let values: [String: SQLiteValue]

    public init(values: [String: SQLiteValue]) {
        self.values = values
    }

    public func value(_ column: String) -> SQLiteValue? {
        values[column]
    }

    public func string(_ column: String) throws -> String {
        guard let val = values[column] else {
            throw PiTaskError.sqliteError(code: -1, message: "Missing column '\(column)'")
        }
        switch val {
        case let .text(text):
            return text
        case let .integer(num):
            return String(num)
        case let .double(num):
            return String(num)
        default:
            throw PiTaskError.sqliteError(code: -1, message: "Column '\(column)' is not text")
        }
    }

    public func optionalString(_ column: String) throws -> String? {
        guard let val = values[column] else {
            throw PiTaskError.sqliteError(code: -1, message: "Missing column '\(column)'")
        }
        switch val {
        case .null:
            return nil
        case let .text(text):
            return text
        default:
            throw PiTaskError.sqliteError(code: -1, message: "Column '\(column)' is not optional text")
        }
    }

    public func int(_ column: String) throws -> Int {
        Int(try int64(column))
    }

    public func int64(_ column: String) throws -> Int64 {
        guard let val = values[column] else {
            throw PiTaskError.sqliteError(code: -1, message: "Missing column '\(column)'")
        }
        switch val {
        case let .integer(num):
            return num
        default:
            throw PiTaskError.sqliteError(code: -1, message: "Column '\(column)' is not integer")
        }
    }

    public func optionalInt64(_ column: String) throws -> Int64? {
        guard let val = values[column] else {
            throw PiTaskError.sqliteError(code: -1, message: "Missing column '\(column)'")
        }
        switch val {
        case .null:
            return nil
        case let .integer(num):
            return num
        default:
            throw PiTaskError.sqliteError(code: -1, message: "Column '\(column)' is not optional integer")
        }
    }

    public func bool(_ column: String) throws -> Bool {
        try int64(column) != 0
    }
}

/// Thread-safe native SQLite3 wrapper configured with WAL mode, foreign keys, and busy timeout.
public final class SQLiteDatabase: @unchecked Sendable {
    public let url: URL
    public let writable: Bool
    private var handle: OpaquePointer?
    private let lock = NSRecursiveLock()

    public init(url: URL, writable: Bool = true) throws {
        self.url = url.standardizedFileURL
        self.writable = writable

        if writable {
            let parent = self.url.deletingLastPathComponent()
            do {
                try FileManager.default.createDirectory(at: parent, withIntermediateDirectories: true)
            } catch {
                throw PiTaskError.ioError("Failed to create database parent directory \(parent.path): \(error.localizedDescription)")
            }
        } else if !FileManager.default.fileExists(atPath: self.url.path) {
            throw PiTaskError.notFound("SQLite database does not exist at \(self.url.path)")
        }

        let flags: Int32 = writable
            ? (SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE | SQLITE_OPEN_FULLMUTEX)
            : (SQLITE_OPEN_READONLY | SQLITE_OPEN_FULLMUTEX)

        var dbPtr: OpaquePointer?
        let rc = sqlite3_open_v2(self.url.path, &dbPtr, flags, nil)
        guard rc == SQLITE_OK, let opened = dbPtr else {
            let message = dbPtr.flatMap { String(cString: sqlite3_errmsg($0)) } ?? "sqlite3_open_v2 failed"
            if let dbPtr {
                sqlite3_close(dbPtr)
            }
            throw PiTaskError.sqliteError(code: rc, message: message)
        }
        self.handle = opened

        do {
            try configureConnection()
        } catch {
            close()
            throw error
        }
    }

    deinit {
        close()
    }

    public func close() {
        lock.lock()
        defer { lock.unlock() }
        if let handle {
            sqlite3_close_v2(handle)
            self.handle = nil
        }
    }

    private func configureConnection() throws {
        try execute("PRAGMA foreign_keys = ON;")
        try execute("PRAGMA busy_timeout = 5000;")
        if writable {
            _ = try query("PRAGMA journal_mode = WAL;")
        }
    }

    private func requireHandle() throws -> OpaquePointer {
        guard let handle else {
            throw PiTaskError.sqliteError(code: SQLITE_MISUSE, message: "Database connection is closed.")
        }
        return handle
    }

    public func execute(_ sql: String, bindings: [SQLiteValue] = []) throws {
        lock.lock()
        defer { lock.unlock() }
        let db = try requireHandle()
        var stmt: OpaquePointer?
        let prepRC = sqlite3_prepare_v2(db, sql, -1, &stmt, nil)
        guard prepRC == SQLITE_OK, let statement = stmt else {
            throw PiTaskError.sqliteError(code: prepRC, message: lastErrorMessage(db))
        }
        defer { sqlite3_finalize(statement) }

        try bind(bindings, to: statement, db: db)

        let stepRC = sqlite3_step(statement)
        guard stepRC == SQLITE_DONE || stepRC == SQLITE_ROW else {
            throw PiTaskError.sqliteError(code: stepRC, message: lastErrorMessage(db))
        }
    }

    public func executeScript(_ sql: String) throws {
        lock.lock()
        defer { lock.unlock() }
        let db = try requireHandle()
        var errPtr: UnsafeMutablePointer<CChar>?
        let rc = sqlite3_exec(db, sql, nil, nil, &errPtr)
        if rc != SQLITE_OK {
            let msg = errPtr.map { String(cString: $0) } ?? lastErrorMessage(db)
            if let errPtr {
                sqlite3_free(errPtr)
            }
            throw PiTaskError.sqliteError(code: rc, message: msg)
        }
    }

    public func query(_ sql: String, bindings: [SQLiteValue] = []) throws -> [SQLiteRow] {
        lock.lock()
        defer { lock.unlock() }
        let db = try requireHandle()
        var stmt: OpaquePointer?
        let prepRC = sqlite3_prepare_v2(db, sql, -1, &stmt, nil)
        guard prepRC == SQLITE_OK, let statement = stmt else {
            throw PiTaskError.sqliteError(code: prepRC, message: lastErrorMessage(db))
        }
        defer { sqlite3_finalize(statement) }

        try bind(bindings, to: statement, db: db)

        // sqlite3_step can automatically reprepare a v2 statement when another
        // connection migrated the schema. Read metadata only after that first step.
        var columnCount: Int32 = 0
        var columnNames: [String] = []

        var rows: [SQLiteRow] = []
        while true {
            let stepRC = sqlite3_step(statement)
            if stepRC == SQLITE_ROW {
                if columnNames.isEmpty {
                    columnCount = sqlite3_column_count(statement)
                    columnNames = (0..<columnCount).map { String(cString: sqlite3_column_name(statement, $0)) }
                }
                var rowDict: [String: SQLiteValue] = [:]
                rowDict.reserveCapacity(Int(columnCount))
                for i in 0..<columnCount {
                    let colName = columnNames[Int(i)]
                    let colType = sqlite3_column_type(statement, i)
                    let value: SQLiteValue
                    switch colType {
                    case SQLITE_NULL:
                        value = .null
                    case SQLITE_INTEGER:
                        value = .integer(sqlite3_column_int64(statement, i))
                    case SQLITE_FLOAT:
                        value = .double(sqlite3_column_double(statement, i))
                    case SQLITE_TEXT:
                        if let cText = sqlite3_column_text(statement, i) {
                            let count = Int(sqlite3_column_bytes(statement, i))
                            value = .text(String(decoding: UnsafeBufferPointer(start: cText, count: count), as: UTF8.self))
                        } else {
                            value = .text("")
                        }
                    case SQLITE_BLOB:
                        let bytes = sqlite3_column_bytes(statement, i)
                        if bytes > 0, let ptr = sqlite3_column_blob(statement, i) {
                            value = .blob(Data(bytes: ptr, count: Int(bytes)))
                        } else {
                            value = .blob(Data())
                        }
                    default:
                        value = .null
                    }
                    rowDict[colName] = value
                }
                rows.append(SQLiteRow(values: rowDict))
            } else if stepRC == SQLITE_DONE {
                break
            } else {
                throw PiTaskError.sqliteError(code: stepRC, message: lastErrorMessage(db))
            }
        }
        return rows
    }

    public func inTransaction<T>(_ body: () throws -> T) throws -> T {
        lock.lock()
        defer { lock.unlock() }
        try execute("BEGIN IMMEDIATE;")
        do {
            let result = try body()
            try execute("COMMIT;")
            return result
        } catch {
            try? execute("ROLLBACK;")
            throw error
        }
    }

    public func lastInsertRowID() throws -> Int64 {
        lock.lock()
        defer { lock.unlock() }
        let db = try requireHandle()
        return sqlite3_last_insert_rowid(db)
    }

    public func changes() throws -> Int32 {
        lock.lock()
        defer { lock.unlock() }
        let db = try requireHandle()
        return sqlite3_changes(db)
    }

    public func userVersion() throws -> Int32 {
        let rows = try query("PRAGMA user_version;")
        guard let first = rows.first else { return 0 }
        return Int32(try first.int64("user_version"))
    }

    public func journalMode() throws -> String {
        let rows = try query("PRAGMA journal_mode;")
        guard let first = rows.first else { return "" }
        return try first.string("journal_mode")
    }

    public func foreignKeyCheck() throws -> [String] {
        let rows = try query("PRAGMA foreign_key_check;")
        return try rows.map { row in
            let table = try row.string("table")
            let rowid = try row.int64("rowid")
            let parent = try row.string("parent")
            return "\(table)#\(rowid) -> \(parent)"
        }
    }

    private func bind(_ bindings: [SQLiteValue], to statement: OpaquePointer, db: OpaquePointer) throws {
        for (idx, value) in bindings.enumerated() {
            let paramIndex = Int32(idx + 1)
            let rc: Int32
            switch value {
            case .null:
                rc = sqlite3_bind_null(statement, paramIndex)
            case let .integer(num):
                rc = sqlite3_bind_int64(statement, paramIndex, num)
            case let .double(num):
                rc = sqlite3_bind_double(statement, paramIndex, num)
            case let .text(str):
                rc = str.withCString { ptr in
                    sqlite3_bind_text64(statement, paramIndex, ptr, UInt64(str.utf8.count),
                                        SQLITE_TRANSIENT_DESTRUCTOR, UInt8(SQLITE_UTF8))
                }
            case let .blob(data):
                if data.isEmpty {
                    rc = sqlite3_bind_zeroblob(statement, paramIndex, 0)
                } else {
                    rc = data.withUnsafeBytes { rawBuf in
                        sqlite3_bind_blob64(statement, paramIndex, rawBuf.baseAddress, UInt64(data.count), SQLITE_TRANSIENT_DESTRUCTOR)
                    }
                }
            }
            guard rc == SQLITE_OK else {
                throw PiTaskError.sqliteError(code: rc, message: lastErrorMessage(db))
            }
        }
    }

    private func lastErrorMessage(_ db: OpaquePointer) -> String {
        if let ptr = sqlite3_errmsg(db) {
            return String(cString: ptr)
        }
        return "Unknown SQLite error"
    }
}
