use std::collections::HashSet;

use async_trait::async_trait;
use chrono::Utc;
use sqlx::{SqliteConnection, SqlitePool};
use uuid::Uuid;

use super::{
    key, Entries, Entry, Problem, Single, Usage, VocabularyError, VocabularyRepository, ENTRY_LIMIT,
};

pub struct SqliteVocabularyRepository {
    pool: SqlitePool,
}

impl SqliteVocabularyRepository {
    pub fn new(pool: SqlitePool) -> Self {
        Self { pool }
    }

    // A single bounded read gives both the ordered snapshot and consistent totals.
    // A damaged row invalidates the whole snapshot, never just part of a prompt.
    async fn read(conn: &mut SqliteConnection) -> Result<Entries, VocabularyError> {
        let items = sqlx::query_as::<_, Entry>(
            "SELECT id, term, normalized_key, created_at, updated_at
             FROM vocabulary ORDER BY normalized_key LIMIT ?",
        )
        .bind((ENTRY_LIMIT + 1) as i64)
        .fetch_all(conn)
        .await?;
        let mut usage = Usage::empty();
        for item in &items {
            if item.term.trim() != item.term || key(&item.term).as_ref() != Ok(&item.normalized_key)
            {
                return Err(VocabularyError::Unavailable);
            }
            usage
                .include(&item.term)
                .map_err(|_| VocabularyError::Unavailable)?;
        }
        Ok(Entries { items, usage })
    }

    async fn save(
        &self,
        id: Option<Uuid>,
        terms: &[String],
        batch: bool,
    ) -> Result<Entries, VocabularyError> {
        // Reserve the writer before reading limits, including across backend processes.
        let mut tx = self.pool.begin_with("BEGIN IMMEDIATE").await?;
        let Entries {
            mut items,
            mut usage,
        } = Self::read(&mut tx).await?;
        let now = Utc::now();
        let mut created_at = now;
        if let Some(id) = id {
            let index = items
                .iter()
                .position(|e| e.id == id)
                .ok_or(VocabularyError::NotFound)?;
            let old = items.swap_remove(index);
            usage.entries -= 1;
            usage.characters -= old.term.chars().count();
            created_at = old.created_at;
        }
        let mut keys: HashSet<_> = items.into_iter().map(|e| e.normalized_key).collect();
        let mut added = Vec::new();
        for (i, input) in terms.iter().enumerate() {
            let term = input.trim();
            if batch && term.is_empty() {
                continue;
            }
            let invalid = |problem| {
                if batch {
                    VocabularyError::Line(i + 1, problem)
                } else {
                    VocabularyError::Invalid(problem)
                }
            };
            let normalized_key = key(term).map_err(invalid)?;
            if !keys.insert(normalized_key.clone()) {
                return Err(invalid(Problem::Duplicate));
            }
            usage.include(term).map_err(invalid)?;
            added.push(Entry {
                id: id.unwrap_or_else(Uuid::new_v4),
                term: term.to_owned(),
                normalized_key,
                created_at,
                updated_at: now,
            });
        }
        if added.is_empty() {
            return Err(VocabularyError::Invalid(Problem::Empty));
        }
        for item in &added {
            sqlx::query(
                "INSERT INTO vocabulary (id, term, normalized_key, created_at, updated_at)
                 VALUES (?, ?, ?, ?, ?)
                 ON CONFLICT(id) DO UPDATE SET term = excluded.term,
                    normalized_key = excluded.normalized_key, updated_at = excluded.updated_at",
            )
            .bind(item.id)
            .bind(&item.term)
            .bind(&item.normalized_key)
            .bind(item.created_at)
            .bind(item.updated_at)
            .execute(&mut *tx)
            .await?;
        }
        tx.commit().await?;
        Ok(Entries {
            items: added,
            usage,
        })
    }

    async fn save_one(&self, id: Option<Uuid>, term: &str) -> Result<Single, VocabularyError> {
        let Entries { mut items, usage } = self.save(id, &[term.to_owned()], false).await?;
        let item = items.pop().ok_or(VocabularyError::Unavailable)?;
        Ok(Single { item, usage })
    }
}

#[async_trait]
impl VocabularyRepository for SqliteVocabularyRepository {
    async fn list(&self) -> Result<Entries, VocabularyError> {
        Self::read(&mut *self.pool.acquire().await?).await
    }

    async fn add(&self, term: &str) -> Result<Single, VocabularyError> {
        self.save_one(None, term).await
    }

    async fn add_batch(&self, terms: &[String]) -> Result<Entries, VocabularyError> {
        self.save(None, terms, true).await
    }

    async fn update(&self, id: Uuid, term: &str) -> Result<Single, VocabularyError> {
        self.save_one(Some(id), term).await
    }

    async fn delete(&self, id: Uuid) -> Result<Usage, VocabularyError> {
        let mut tx = self.pool.begin_with("BEGIN IMMEDIATE").await?;
        let result = sqlx::query("DELETE FROM vocabulary WHERE id = ?")
            .bind(id)
            .execute(&mut *tx)
            .await?;
        if result.rows_affected() == 0 {
            return Err(VocabularyError::NotFound);
        }
        let usage = Self::read(&mut tx).await?.usage;
        tx.commit().await?;
        Ok(usage)
    }

    async fn clear(&self) -> Result<Usage, VocabularyError> {
        sqlx::query("DELETE FROM vocabulary")
            .execute(&self.pool)
            .await?;
        Ok(Usage::empty())
    }
}
