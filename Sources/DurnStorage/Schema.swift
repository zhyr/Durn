import Foundation

public enum SchemaMigrator {
    public static let currentVersion = 3

    public static func migrate(_ database: DurnDatabase) throws {
        try database.execute("""
        CREATE TABLE IF NOT EXISTS schema_migrations (
            version INTEGER PRIMARY KEY,
            applied_at TEXT NOT NULL
        );
        """)

        let existing = try database.userVersion()
        guard existing < currentVersion else { return }

        try database.transaction {
            try database.execute("""
            CREATE TABLE IF NOT EXISTS user_dictionary (
                id TEXT PRIMARY KEY,
                word TEXT NOT NULL,
                reading TEXT NOT NULL,
                abbreviation TEXT,
                category TEXT,
                frequency INTEGER NOT NULL DEFAULT 0,
                weight REAL NOT NULL DEFAULT 1.0,
                created_at TEXT NOT NULL,
                updated_at TEXT NOT NULL
            );
            CREATE INDEX IF NOT EXISTS idx_dictionary_reading ON user_dictionary(reading);
            CREATE INDEX IF NOT EXISTS idx_dictionary_abbreviation ON user_dictionary(abbreviation);

            CREATE TABLE IF NOT EXISTS phrases (
                id TEXT PRIMARY KEY,
                title TEXT NOT NULL,
                content TEXT NOT NULL,
                trigger_code TEXT,
                category TEXT,
                tags TEXT NOT NULL DEFAULT '[]',
                usage_count INTEGER NOT NULL DEFAULT 0,
                enabled INTEGER NOT NULL DEFAULT 1,
                updated_at TEXT NOT NULL
            );
            CREATE INDEX IF NOT EXISTS idx_phrases_trigger ON phrases(trigger_code);

            CREATE TABLE IF NOT EXISTS prompts (
                id TEXT PRIMARY KEY,
                name TEXT NOT NULL,
                description TEXT NOT NULL DEFAULT '',
                trigger_terms TEXT NOT NULL DEFAULT '[]',
                template TEXT NOT NULL,
                variables TEXT NOT NULL DEFAULT '{}',
                output_format TEXT,
                model_provider TEXT,
                enabled INTEGER NOT NULL DEFAULT 1,
                version INTEGER NOT NULL DEFAULT 1,
                updated_at TEXT NOT NULL
            );

            CREATE TABLE IF NOT EXISTS user_preferences (
                key TEXT PRIMARY KEY,
                value TEXT NOT NULL,
                updated_at TEXT NOT NULL
            );

            CREATE TABLE IF NOT EXISTS candidate_feedback (
                id TEXT PRIMARY KEY,
                session_id TEXT NOT NULL,
                candidate_id TEXT NOT NULL,
                action TEXT NOT NULL,
                created_at TEXT NOT NULL,
                note TEXT
            );
            CREATE INDEX IF NOT EXISTS idx_feedback_session ON candidate_feedback(session_id);

            CREATE TABLE IF NOT EXISTS deployment_versions (
                id TEXT PRIMARY KEY,
                kind TEXT NOT NULL,
                status TEXT NOT NULL,
                record_count INTEGER NOT NULL,
                created_at TEXT NOT NULL,
                activated_at TEXT,
                note TEXT
            );

            CREATE TABLE IF NOT EXISTS sync_metadata (
                key TEXT PRIMARY KEY,
                value TEXT NOT NULL,
                updated_at TEXT NOT NULL
            );

            CREATE TABLE IF NOT EXISTS ai_corpus (
                id INTEGER PRIMARY KEY AUTOINCREMENT,
                reading TEXT NOT NULL,
                word TEXT NOT NULL,
                confidence REAL DEFAULT 0,
                source TEXT DEFAULT 'ai.corpus',
                endpoint_host TEXT,
                hit_count INTEGER DEFAULT 0,
                status TEXT DEFAULT 'active',
                created_at INTEGER NOT NULL,
                last_hit INTEGER,
                last_prompt TEXT,
                UNIQUE(reading, word)
            );
            CREATE INDEX IF NOT EXISTS idx_ai_corpus_reading ON ai_corpus(reading);

            CREATE TABLE IF NOT EXISTS candidate_knowledge_versions (
                id TEXT PRIMARY KEY,
                created_at REAL NOT NULL,
                record_count INTEGER NOT NULL,
                source_trigger TEXT NOT NULL
            );
            CREATE TABLE IF NOT EXISTS candidate_knowledge_items (
                version_id TEXT NOT NULL,
                reading TEXT NOT NULL,
                candidate_text TEXT NOT NULL,
                candidate_type TEXT NOT NULL,
                confidence REAL NOT NULL,
                provenance TEXT NOT NULL,
                payload_json TEXT NOT NULL,
                hit_count INTEGER NOT NULL DEFAULT 0,
                created_at REAL NOT NULL,
                last_hit REAL,
                PRIMARY KEY(version_id, reading, candidate_text)
            );
            CREATE INDEX IF NOT EXISTS idx_candidate_knowledge_reading
                ON candidate_knowledge_items(version_id, reading);
            CREATE TABLE IF NOT EXISTS candidate_knowledge_meta (
                key TEXT PRIMARY KEY,
                value TEXT NOT NULL
            );

            CREATE VIRTUAL TABLE IF NOT EXISTS search_index USING fts5(
                doc_kind UNINDEXED,
                doc_id UNINDEXED,
                title,
                body,
                tokenize = 'unicode61'
            );
            """)
            try database.execute("PRAGMA user_version = \(currentVersion);")
            let statement = try database.statement("INSERT OR REPLACE INTO schema_migrations(version, applied_at) VALUES (?, ?);")
            statement.bind(1, currentVersion)
            statement.bind(2, DurnClock.now())
            _ = try statement.step()
        }
    }
}
