import Foundation

extension PiTaskEnvironment {
    public func recordRepositoryUsage(repoId: String, projectId: String, now: Date = Date()) throws {
        let nowStr = ISO8601Clock.nowString(date: now)
        try db.execute(
            """
            INSERT INTO repo_usage (repo_id, project_id, last_opened_at, open_count_24h)
            VALUES (?, ?, ?, 1)
            ON CONFLICT(repo_id) DO UPDATE SET
                last_opened_at = excluded.last_opened_at,
                open_count_24h = repo_usage.open_count_24h + 1;
            """,
            bindings: [.text(repoId), .text(projectId), .text(nowStr)]
        )
    }
}
