ALTER TABLE dictation_jobs
ADD COLUMN mode TEXT NOT NULL DEFAULT 'standard';

ALTER TABLE dictation_jobs
ADD COLUMN cleanup_status TEXT NOT NULL DEFAULT 'unknown';

ALTER TABLE dictation_jobs
ADD COLUMN rewrite_error_code TEXT;

ALTER TABLE dictation_jobs
ADD COLUMN delivery_status TEXT NOT NULL DEFAULT 'pending';

UPDATE dictation_jobs
SET cleanup_status = CASE
    WHEN profile = 'raw' THEN 'skipped'
    WHEN raw_text <> final_text THEN 'applied'
    ELSE 'unknown'
END;
