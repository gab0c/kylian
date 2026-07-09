CREATE TABLE IF NOT EXISTS dictation_jobs (
    id TEXT PRIMARY KEY NOT NULL,
    created_at TEXT NOT NULL,
    profile TEXT NOT NULL,
    language TEXT NOT NULL,
    raw_text TEXT NOT NULL,
    final_text TEXT NOT NULL,
    transcription_ms INTEGER NOT NULL,
    rewrite_ms INTEGER NOT NULL,
    total_ms INTEGER NOT NULL,
    client_name TEXT,
    client_platform TEXT
);

CREATE INDEX IF NOT EXISTS idx_dictation_jobs_created_at
ON dictation_jobs(created_at DESC);
