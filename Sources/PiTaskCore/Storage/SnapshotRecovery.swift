import Foundation

extension SnapshotManager {
    enum Domain: String {
        case tasks, milestones, checkpoints, inbox, todos, jobs, lists
    }

    // Keep pending exports local to the destination that made the write.
    // Persist only the key. A second commit can reuse it without retaining
    // an older copy of the data or overwriting a later export.
    private var workspace: SQLiteValue { .text(paths.dataDir.path) }

    func mutate<T>(_ domain: Domain, listID: Int64 = 0, in db: SQLiteDatabase, _ body: () throws -> T) throws -> T {
        let result = try db.inTransaction {
            let result = try body()
            try markPending(domain, listID: listID, in: db)
            return result
        }
        try publish(domain, listID: listID, from: db, onlyIfPending: true)
        return result
    }

    /// For writes with additional file rollback handling or an ID allocated
    /// inside the transaction. The caller must publish only after COMMIT.
    func markPending(_ domain: Domain, listID: Int64 = 0, in db: SQLiteDatabase) throws {
        try db.execute("""
            INSERT INTO pending_snapshot_exports(workspace, domain, list_id)
            VALUES (?, ?, ?) ON CONFLICT DO NOTHING
            """, bindings: [workspace, .text(domain.rawValue), .integer(listID)])
    }

    func isPending(_ domain: Domain, listID: Int64, in db: SQLiteDatabase) throws -> Bool {
        try !db.query("""
            SELECT 1 FROM pending_snapshot_exports WHERE workspace = ? AND domain = ? AND list_id = ?
            """, bindings: [workspace, .text(domain.rawValue), .integer(listID)]).isEmpty
    }

    func clearPending(_ domain: Domain? = nil, listID: Int64 = 0, from db: SQLiteDatabase) throws {
        var sql = "DELETE FROM pending_snapshot_exports WHERE workspace = ?"
        var values = [workspace]
        if let domain {
            sql += " AND domain = ?"
            values.append(.text(domain.rawValue))
            if listID != 0 {
                sql += " AND list_id = ?"
                values.append(.integer(listID))
            }
        }
        try db.execute(sql, bindings: values)
    }

    /// Each file gets a separate transaction. A bad destination cannot prevent
    /// recovery of other files, and successful entries do not need another pass.
    func retryPendingExports(from db: SQLiteDatabase) throws {
        let rows = try db.query("""
            SELECT domain, list_id FROM pending_snapshot_exports WHERE workspace = ? ORDER BY domain, list_id
            """, bindings: [workspace])
        var firstFailure: Error?
        for row in rows {
            do {
                guard let domain = Domain(rawValue: try row.string("domain")) else {
                    throw PiTaskError.validationError("Unknown pending snapshot domain.")
                }
                try publish(domain, listID: row.int64("list_id"), from: db, onlyIfPending: true)
            } catch {
                if firstFailure == nil { firstFailure = error }
            }
        }
        if let firstFailure { throw firstFailure }
    }
}
