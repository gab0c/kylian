ALTER TABLE dictation_jobs
ADD COLUMN compose_status TEXT;

ALTER TABLE dictation_jobs
ADD COLUMN compose_error_code TEXT;

ALTER TABLE dictation_jobs
ADD COLUMN revision_group_id TEXT NOT NULL DEFAULT '';

ALTER TABLE dictation_jobs
ADD COLUMN parent_job_id TEXT;

ALTER TABLE dictation_jobs
ADD COLUMN version INTEGER NOT NULL DEFAULT 1;

UPDATE dictation_jobs
SET revision_group_id = id
WHERE revision_group_id = '';

CREATE UNIQUE INDEX IF NOT EXISTS idx_dictation_jobs_revision_group_version
ON dictation_jobs(revision_group_id, version);

CREATE INDEX IF NOT EXISTS idx_dictation_jobs_revision_group_id
ON dictation_jobs(revision_group_id);
