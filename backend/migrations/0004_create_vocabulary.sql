CREATE TABLE vocabulary (
    id BLOB PRIMARY KEY NOT NULL,
    term TEXT NOT NULL CHECK (length(term) BETWEEN 1 AND 100),
    normalized_key TEXT NOT NULL UNIQUE,
    created_at TEXT NOT NULL,
    updated_at TEXT NOT NULL
);
