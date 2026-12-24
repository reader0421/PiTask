import Foundation

/// Full SQLite schema definition and migration runner for `pitask.sqlite`.
public enum PiTaskSchema {
    public static let currentVersion: Int32 = 15

    public static func initialize(_ db: SQLiteDatabase) throws {
        var current = try db.userVersion()
        if current < 1 {
            try db.inTransaction {
                guard try db.userVersion() < 1 else { return }
                try db.executeScript(schemaV1)
                try db.execute("PRAGMA user_version = 1;")
            }
            current = 1
        }
        if current < 2 {
            try db.inTransaction {
                guard try db.userVersion() < 2 else { return }
                try db.executeScript(schemaV2)
                try db.execute("PRAGMA user_version = 2;")
            }
            current = 2
        }
        if current < 3 {
            try db.inTransaction {
                guard try db.userVersion() < 3 else { return }
                let cols = try db.query("PRAGMA table_info(task_stream_segments);")
                let existingNames = Set(cols.compactMap { try? $0.string("name") })
                if !existingNames.contains("handoff_json") {
                    try db.execute("ALTER TABLE task_stream_segments ADD COLUMN handoff_json TEXT NOT NULL DEFAULT '';")
                }
                if !existingNames.contains("handoff_source") {
                    try db.execute("ALTER TABLE task_stream_segments ADD COLUMN handoff_source TEXT NOT NULL DEFAULT '';")
                }
                try db.execute("PRAGMA user_version = 3;")
            }
            current = 3
        }
        if current < 4 {
            try db.inTransaction {
                guard try db.userVersion() < 4 else { return }
                let cols = try db.query("PRAGMA table_info(task_wake_events);")
                let existingNames = Set(cols.compactMap { try? $0.string("name") })
                if !existingNames.contains("cost_usd") {
                    try db.execute("ALTER TABLE task_wake_events ADD COLUMN cost_usd REAL NOT NULL DEFAULT 0;")
                }
                try db.execute("PRAGMA user_version = 4;")
            }
            current = 4
        }

        if current < 5 {
            try db.inTransaction {
                guard try db.userVersion() < 5 else { return }
                let columns = try db.query("PRAGMA table_info(tasks)").map { try $0.string("name") }
                if !columns.contains("source_session_id") {
                    try db.execute("ALTER TABLE tasks ADD COLUMN source_session_id TEXT;")
                }
                if !columns.contains("project_ids_json") {
                    try db.execute("ALTER TABLE tasks ADD COLUMN project_ids_json TEXT NOT NULL DEFAULT '[]';")
                }
                try db.executeScript(schemaV5)
                try db.execute("PRAGMA user_version = 5;")
            }
        }
        if current < 6 {
            try db.inTransaction {
                guard try db.userVersion() < 6 else { return }
                let columns = try db.query("PRAGMA table_info(tasks)").map { try $0.string("name") }
                if !columns.contains("launch_json") {
                    try db.execute("ALTER TABLE tasks ADD COLUMN launch_json TEXT;")
                }
                try db.execute("PRAGMA user_version = 6;")
            }
            current = 6
        }
        if current < 7 {
            try db.inTransaction {
                guard try db.userVersion() < 7 else { return }
                let wakeCols = try db.query("PRAGMA table_info(task_wake_events)").map { try $0.string("name") }
                if !wakeCols.contains("wake_source_kind") {
                    try db.execute("ALTER TABLE task_wake_events ADD COLUMN wake_source_kind TEXT NOT NULL DEFAULT 'passive_inbox';")
                }
                try db.executeScript(schemaV7)
                try db.execute("PRAGMA user_version = 7;")
            }
            current = 7
        }
        if current < 8 {
            try db.inTransaction {
                guard try db.userVersion() < 8 else { return }
                let taskCols = try db.query("PRAGMA table_info(tasks)").map { try $0.string("name") }
                if !taskCols.contains("needs_review") {
                    try db.execute("ALTER TABLE tasks ADD COLUMN needs_review INTEGER NOT NULL DEFAULT 0;")
                }
                let sessCols = try db.query("PRAGMA table_info(temporary_sessions)").map { try $0.string("name") }
                if !sessCols.contains("needs_review") {
                    try db.execute("ALTER TABLE temporary_sessions ADD COLUMN needs_review INTEGER NOT NULL DEFAULT 0;")
                }
                try db.execute("PRAGMA user_version = 8;")
            }
        }
        if current < 9 {
            try db.inTransaction {
                guard try db.userVersion() < 9 else { return }
                try db.executeScript("""
                    CREATE INDEX IF NOT EXISTS idx_records_list ON list_records(list_id, id);
                    CREATE INDEX IF NOT EXISTS idx_revisions_list ON list_revisions(list_id, id);
                    PRAGMA user_version = 9;
                    """)
            }
        }
        if current < 10 {
            try db.inTransaction {
                guard try db.userVersion() < 10 else { return }
                try db.executeScript("""
                    CREATE TABLE IF NOT EXISTS pending_snapshot_exports (
                        workspace TEXT NOT NULL,
                        domain TEXT NOT NULL,
                        list_id INTEGER NOT NULL DEFAULT 0,
                        PRIMARY KEY(workspace, domain, list_id)
                    ) WITHOUT ROWID;
                    PRAGMA user_version = 10;
                    """)
            }
            current = 10
        }
        if current < 11 {
            try db.inTransaction {
                guard try db.userVersion() < 11 else { return }
                let taskSegCols = try db.query("PRAGMA table_info(task_stream_segments)").map { try $0.string("name") }
                if !taskSegCols.contains("runtime_kind") {
                    try db.execute("ALTER TABLE task_stream_segments ADD COLUMN runtime_kind TEXT NOT NULL DEFAULT 'pi';")
                }
                if !taskSegCols.contains("external_session_id") {
                    try db.execute("ALTER TABLE task_stream_segments ADD COLUMN external_session_id TEXT NOT NULL DEFAULT '';")
                }
                let sessSegCols = try db.query("PRAGMA table_info(session_stream_segments)").map { try $0.string("name") }
                if !sessSegCols.contains("runtime_kind") {
                    try db.execute("ALTER TABLE session_stream_segments ADD COLUMN runtime_kind TEXT NOT NULL DEFAULT 'pi';")
                }
                if !sessSegCols.contains("external_session_id") {
                    try db.execute("ALTER TABLE session_stream_segments ADD COLUMN external_session_id TEXT NOT NULL DEFAULT '';")
                }
                try db.execute("PRAGMA user_version = 11;")
            }
            current = 11
        }
        if current < 12 {
            try db.inTransaction {
                guard try db.userVersion() < 12 else { return }
                let todoCols = try db.query("PRAGMA table_info(todos)").map { try $0.string("name") }
                if !todoCols.contains("source_task_id") {
                    try db.execute("ALTER TABLE todos ADD COLUMN source_task_id TEXT REFERENCES tasks(id) ON DELETE SET NULL;")
                }
                try db.execute("PRAGMA user_version = 12;")
            }
            current = 12
        }
        if current < 13 {
            try db.inTransaction {
                guard try db.userVersion() < 13 else { return }
                try db.executeScript("""
                    CREATE TABLE IF NOT EXISTS id_sequences (
                        name TEXT PRIMARY KEY,
                        last_value INTEGER NOT NULL
                    );
                    PRAGMA user_version = 13;
                    """)
            }
            current = 13
        }
        if current < 14 {
            try db.execute("PRAGMA foreign_keys = OFF;")
            do {
                try db.inTransaction {
                    guard try db.userVersion() < 14 else { return }
                    let taskCols = try db.query("PRAGMA table_info(tasks)").map { try $0.string("name") }
                    if !taskCols.contains("milestone_id") {
                        try db.execute("ALTER TABLE tasks ADD COLUMN milestone_id TEXT;")
                    }
                    try db.execute("CREATE INDEX IF NOT EXISTS idx_tasks_parent_milestone ON tasks(parent_id, milestone_id);")

                    // Rebuild milestones table to allow 'skipped' status while preserving all rows & deps.
                    try db.executeScript("""
                        CREATE TABLE milestones_v14 (
                            id TEXT NOT NULL,
                            task_id TEXT NOT NULL REFERENCES tasks(id) ON DELETE CASCADE,
                            title TEXT NOT NULL,
                            status TEXT NOT NULL CHECK (status IN ('pending', 'active', 'blocked', 'done', 'skipped')),
                            note TEXT NOT NULL DEFAULT '',
                            sort_order INTEGER NOT NULL DEFAULT 0,
                            created_at TEXT NOT NULL,
                            updated_at TEXT NOT NULL,
                            PRIMARY KEY (task_id, id)
                        );
                        INSERT INTO milestones_v14 (id, task_id, title, status, note, sort_order, created_at, updated_at)
                        SELECT id, task_id, title, status, note, sort_order, created_at, updated_at FROM milestones;
                        DROP TABLE milestones;
                        ALTER TABLE milestones_v14 RENAME TO milestones;
                        PRAGMA user_version = 14;
                        """)
                }
                try db.execute("PRAGMA foreign_keys = ON;")
            } catch {
                try? db.execute("PRAGMA foreign_keys = ON;")
                throw error
            }
            current = 14
        }
        if current < 15 {
            try db.inTransaction {
                guard try db.userVersion() < 15 else { return }
                let taskCols = try db.query("PRAGMA table_info(tasks)").map { try $0.string("name") }
                if !taskCols.contains("kind") {
                    try db.execute("ALTER TABLE tasks ADD COLUMN kind TEXT NOT NULL DEFAULT 'standard' CHECK (kind IN ('standard', 'steward'));")
                }
                try db.execute("CREATE INDEX IF NOT EXISTS idx_tasks_kind_status ON tasks(kind, status);")
                try db.execute("PRAGMA user_version = 15;")
            }
            current = 15
        }
    }

    private static let schemaV7 = """
    CREATE TABLE IF NOT EXISTS task_subscriptions (
        id TEXT PRIMARY KEY,
        task_id TEXT NOT NULL REFERENCES tasks(id) ON DELETE CASCADE,
        title TEXT NOT NULL,
        mode TEXT NOT NULL DEFAULT 'oneshot',
        status TEXT NOT NULL DEFAULT 'active',
        match_ref TEXT NOT NULL DEFAULT '',
        resume_hint TEXT NOT NULL DEFAULT '',
        max_deliveries INTEGER NOT NULL DEFAULT 30,
        delivery_count INTEGER NOT NULL DEFAULT 0,
        expires_at TEXT NOT NULL,
        on_timeout TEXT NOT NULL DEFAULT 'notify',
        fulfilled_at TEXT,
        last_delivery_at TEXT,
        last_summary TEXT NOT NULL DEFAULT '',
        created_at TEXT NOT NULL,
        updated_at TEXT NOT NULL
    );
    CREATE INDEX IF NOT EXISTS idx_task_subscriptions_status_task ON task_subscriptions(status, task_id);
    CREATE INDEX IF NOT EXISTS idx_task_subscriptions_expires ON task_subscriptions(status, expires_at);

    CREATE TABLE IF NOT EXISTS task_subscription_deliveries (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        subscription_id TEXT NOT NULL REFERENCES task_subscriptions(id) ON DELETE CASCADE,
        task_id TEXT NOT NULL,
        sequence INTEGER NOT NULL,
        level TEXT NOT NULL DEFAULT 'ok',
        summary TEXT NOT NULL,
        payload_json TEXT NOT NULL DEFAULT '',
        actor TEXT NOT NULL DEFAULT 'external',
        delivered_at TEXT NOT NULL
    );
    CREATE INDEX IF NOT EXISTS idx_task_sub_deliveries_sub ON task_subscription_deliveries(subscription_id, id DESC);
    """

    // Separate runtime FK: existing task rows, stream IDs and delete cascades stay untouched.
    private static let schemaV5 = """
    CREATE UNIQUE INDEX IF NOT EXISTS idx_tasks_source_session ON tasks(source_session_id);
    CREATE TABLE IF NOT EXISTS temporary_sessions (
        id TEXT PRIMARY KEY, title TEXT NOT NULL DEFAULT '', project_ids_json TEXT NOT NULL DEFAULT '[]',
        pinned INTEGER NOT NULL DEFAULT 0, created_at TEXT NOT NULL, updated_at TEXT NOT NULL
    );
    CREATE TABLE IF NOT EXISTS session_cleanup (id TEXT PRIMARY KEY);
    CREATE TRIGGER IF NOT EXISTS prevent_session_collision BEFORE INSERT ON tasks
    WHEN EXISTS (SELECT 1 FROM temporary_sessions WHERE id = NEW.id)
      OR EXISTS (SELECT 1 FROM session_cleanup WHERE id = NEW.id)
    BEGIN SELECT RAISE(ABORT, 'ID belongs to a temporary session'); END;
    CREATE TABLE IF NOT EXISTS session_stream_segments (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        task_id TEXT NOT NULL REFERENCES temporary_sessions(id) ON DELETE CASCADE,
        segment_index INTEGER NOT NULL, jsonl_path TEXT NOT NULL,
        relay_reason TEXT NOT NULL DEFAULT '', handoff_note TEXT NOT NULL DEFAULT '',
        tokens_before_relay INTEGER NOT NULL DEFAULT 0, provider TEXT NOT NULL DEFAULT '',
        model_id TEXT NOT NULL DEFAULT '', is_active INTEGER NOT NULL DEFAULT 1,
        created_at TEXT NOT NULL, sealed_at TEXT, handoff_json TEXT NOT NULL DEFAULT '',
        handoff_source TEXT NOT NULL DEFAULT '', UNIQUE(task_id, segment_index)
    );
    """

    public static let schemaV1 = """
    -- =========================================================================
    -- 1. Long-lived business tables (deterministically snapshotted & rebuildable)
    -- =========================================================================

    CREATE TABLE IF NOT EXISTS tasks (
        id TEXT PRIMARY KEY,
        parent_id TEXT REFERENCES tasks(id) ON DELETE RESTRICT,
        milestone_id TEXT,
        project_id TEXT NOT NULL DEFAULT '',
        kind TEXT NOT NULL DEFAULT 'standard' CHECK (kind IN ('standard', 'steward')),
        title TEXT NOT NULL,
        status TEXT NOT NULL CHECK (status IN ('todo', 'active', 'done', 'archived')),
        wake_policy TEXT NOT NULL DEFAULT 'on_attention' CHECK (wake_policy IN ('manual', 'on_attention', 'always')),
        path TEXT NOT NULL,
        archive_note TEXT NOT NULL DEFAULT '',
        sort_order INTEGER NOT NULL DEFAULT 0,
        created_at TEXT NOT NULL,
        updated_at TEXT NOT NULL
    );
    CREATE INDEX IF NOT EXISTS idx_tasks_parent ON tasks(parent_id);
    CREATE INDEX IF NOT EXISTS idx_tasks_parent_milestone ON tasks(parent_id, milestone_id);
    CREATE INDEX IF NOT EXISTS idx_tasks_project_status ON tasks(project_id, status);
    CREATE INDEX IF NOT EXISTS idx_tasks_kind_status ON tasks(kind, status);

    CREATE TABLE IF NOT EXISTS milestones (
        id TEXT NOT NULL,
        task_id TEXT NOT NULL REFERENCES tasks(id) ON DELETE CASCADE,
        title TEXT NOT NULL,
        status TEXT NOT NULL CHECK (status IN ('pending', 'active', 'blocked', 'done', 'skipped')),
        note TEXT NOT NULL DEFAULT '',
        sort_order INTEGER NOT NULL DEFAULT 0,
        created_at TEXT NOT NULL,
        updated_at TEXT NOT NULL,
        PRIMARY KEY (task_id, id)
    );

    CREATE TABLE IF NOT EXISTS milestone_deps (
        task_id TEXT NOT NULL,
        milestone_id TEXT NOT NULL,
        depends_on_id TEXT NOT NULL,
        PRIMARY KEY (task_id, milestone_id, depends_on_id),
        FOREIGN KEY (task_id, milestone_id) REFERENCES milestones(task_id, id) ON DELETE CASCADE,
        FOREIGN KEY (task_id, depends_on_id) REFERENCES milestones(task_id, id) ON DELETE CASCADE
    );

    CREATE TABLE IF NOT EXISTS checkpoints (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        task_id TEXT NOT NULL REFERENCES tasks(id) ON DELETE CASCADE,
        summary TEXT NOT NULL,
        level TEXT NOT NULL CHECK (level IN ('ok', 'warn', 'error')),
        meta_json TEXT NOT NULL DEFAULT '{}',
        actor TEXT NOT NULL,
        created_at TEXT NOT NULL
    );
    CREATE INDEX IF NOT EXISTS idx_checkpoints_task ON checkpoints(task_id, id DESC);

    CREATE TABLE IF NOT EXISTS inbox (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        to_task_id TEXT NOT NULL REFERENCES tasks(id) ON DELETE CASCADE,
        from_task_id TEXT NOT NULL DEFAULT '',
        kind TEXT NOT NULL CHECK (kind IN ('milestone', 'checkpoint', 'report', 'alert')),
        summary TEXT NOT NULL,
        payload_json TEXT NOT NULL DEFAULT '{}',
        ref TEXT NOT NULL DEFAULT '',
        level TEXT NOT NULL CHECK (level IN ('ok', 'warn', 'error')),
        state TEXT NOT NULL CHECK (state IN ('unread', 'acked')),
        actor TEXT NOT NULL,
        created_at TEXT NOT NULL,
        acked_at TEXT
    );
    CREATE INDEX IF NOT EXISTS idx_inbox_to_state ON inbox(to_task_id, state);
    CREATE INDEX IF NOT EXISTS idx_inbox_dedup ON inbox(to_task_id, ref, state);

    CREATE TABLE IF NOT EXISTS todos (
        id TEXT PRIMARY KEY,
        title TEXT NOT NULL,
        task_id TEXT REFERENCES tasks(id) ON DELETE SET NULL,
        source_task_id TEXT REFERENCES tasks(id) ON DELETE SET NULL,
        project_id TEXT NOT NULL DEFAULT '',
        due_at TEXT NOT NULL DEFAULT '',
        status TEXT NOT NULL CHECK (status IN ('open', 'done', 'dismissed')),
        note TEXT NOT NULL DEFAULT '',
        actor TEXT NOT NULL,
        created_at TEXT NOT NULL,
        updated_at TEXT NOT NULL
    );

    CREATE TABLE IF NOT EXISTS lists (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        task_id TEXT NOT NULL REFERENCES tasks(id) ON DELETE CASCADE,
        key TEXT NOT NULL,
        title TEXT NOT NULL,
        description TEXT NOT NULL DEFAULT '',
        fields_json TEXT NOT NULL,
        state TEXT NOT NULL CHECK (state IN ('active', 'archived', 'deleted')),
        revision INTEGER NOT NULL DEFAULT 1,
        created_at TEXT NOT NULL,
        updated_at TEXT NOT NULL,
        UNIQUE (task_id, key)
    );

    CREATE TABLE IF NOT EXISTS list_records (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        list_id INTEGER NOT NULL REFERENCES lists(id) ON DELETE CASCADE,
        data_json TEXT NOT NULL,
        state TEXT NOT NULL CHECK (state IN ('active', 'archived', 'deleted')),
        revision INTEGER NOT NULL DEFAULT 1,
        created_at TEXT NOT NULL,
        updated_at TEXT NOT NULL
    );

    CREATE TABLE IF NOT EXISTS list_revisions (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        list_id INTEGER NOT NULL REFERENCES lists(id) ON DELETE CASCADE,
        record_id INTEGER,
        revision INTEGER NOT NULL,
        action TEXT NOT NULL,
        actor TEXT NOT NULL,
        occurred_at TEXT NOT NULL,
        changes_json TEXT NOT NULL
    );

    CREATE TABLE IF NOT EXISTS jobs (
        id TEXT PRIMARY KEY,
        task_id TEXT REFERENCES tasks(id) ON DELETE SET NULL,
        project_id TEXT NOT NULL DEFAULT '',
        title TEXT NOT NULL,
        schedule_kind TEXT NOT NULL CHECK (schedule_kind IN ('interval', 'once')),
        interval_seconds INTEGER NOT NULL DEFAULT 300,
        next_run_at TEXT NOT NULL,
        until_at TEXT NOT NULL DEFAULT '',
        max_runs INTEGER NOT NULL DEFAULT 0,
        run_count INTEGER NOT NULL DEFAULT 0,
        shell_command TEXT NOT NULL,
        working_directory TEXT NOT NULL DEFAULT '',
        inbox_trigger TEXT NOT NULL DEFAULT 'on_failure' CHECK (inbox_trigger IN ('never', 'on_failure', 'on_non_empty_output', 'always')),
        wake_override TEXT NOT NULL DEFAULT 'inherit' CHECK (wake_override IN ('inherit', 'manual', 'always')),
        status TEXT NOT NULL CHECK (status IN ('active', 'paused', 'done', 'cancelled')),
        last_run_at TEXT NOT NULL DEFAULT '',
        last_status TEXT NOT NULL DEFAULT '',
        last_summary TEXT NOT NULL DEFAULT '',
        actor TEXT NOT NULL,
        created_at TEXT NOT NULL,
        updated_at TEXT NOT NULL
    );

    -- =========================================================================
    -- 2. Machine-local runtime tables (not exported to snapshots/)
    -- =========================================================================

    CREATE TABLE IF NOT EXISTS task_stream_segments (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        task_id TEXT NOT NULL REFERENCES tasks(id) ON DELETE CASCADE,
        segment_index INTEGER NOT NULL,
        jsonl_path TEXT NOT NULL,
        relay_reason TEXT NOT NULL DEFAULT '',
        handoff_note TEXT NOT NULL DEFAULT '',
        tokens_before_relay INTEGER NOT NULL DEFAULT 0,
        provider TEXT NOT NULL DEFAULT '',
        model_id TEXT NOT NULL DEFAULT '',
        is_active INTEGER NOT NULL DEFAULT 1,
        created_at TEXT NOT NULL,
        sealed_at TEXT,
        UNIQUE (task_id, segment_index)
    );
    CREATE INDEX IF NOT EXISTS idx_segments_task_active ON task_stream_segments(task_id, is_active);

    CREATE TABLE IF NOT EXISTS task_wake_events (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        task_id TEXT NOT NULL REFERENCES tasks(id) ON DELETE CASCADE,
        trigger_source TEXT NOT NULL,
        occurred_at TEXT NOT NULL
    );
    CREATE INDEX IF NOT EXISTS idx_wake_events_task_time ON task_wake_events(task_id, occurred_at);

    CREATE TABLE IF NOT EXISTS job_runs (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        job_id TEXT NOT NULL REFERENCES jobs(id) ON DELETE CASCADE,
        status TEXT NOT NULL CHECK (status IN ('ok', 'error', 'skipped')),
        exit_code INTEGER,
        duration_ms INTEGER NOT NULL DEFAULT 0,
        summary TEXT NOT NULL,
        log_path TEXT NOT NULL DEFAULT '',
        inbox_id INTEGER,
        started_at TEXT NOT NULL,
        created_at TEXT NOT NULL
    );

    CREATE TABLE IF NOT EXISTS repo_usage (
        repo_id TEXT PRIMARY KEY,
        project_id TEXT NOT NULL,
        last_opened_at TEXT NOT NULL,
        open_count_24h INTEGER NOT NULL DEFAULT 1
    );

    CREATE TABLE IF NOT EXISTS id_sequences (
        name TEXT PRIMARY KEY,
        last_value INTEGER NOT NULL
    );
    """

    public static let schemaV2 = """
    CREATE TABLE IF NOT EXISTS log_streams (
        id TEXT PRIMARY KEY,
        task_id TEXT NOT NULL REFERENCES tasks(id) ON DELETE CASCADE,
        title TEXT NOT NULL,
        command TEXT NOT NULL DEFAULT '',
        file_path TEXT NOT NULL,
        status TEXT NOT NULL DEFAULT 'active' CHECK (status IN ('active', 'finished', 'failed', 'archived')),
        pid INTEGER,
        note TEXT NOT NULL DEFAULT '',
        created_at TEXT NOT NULL,
        updated_at TEXT NOT NULL,
        finished_at TEXT
    );
    CREATE INDEX IF NOT EXISTS idx_log_streams_task ON log_streams(task_id, updated_at DESC);
    """
}
