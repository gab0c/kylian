use std::path::Path;

use async_trait::async_trait;
use chrono::{DateTime, Utc};
use sqlx::{sqlite::SqliteConnectOptions, Row, SqlitePool};
use uuid::Uuid;

use crate::{
    errors::HistoryError,
    history::{DictationJob, HistoryPage, HistoryRepository, HistoryResult, Timings},
};

pub struct SqliteHistoryRepository {
    pool: SqlitePool,
}

impl SqliteHistoryRepository {
    pub async fn connect(database_path: &str) -> Result<Self, HistoryError> {
        if let Some(parent) = Path::new(database_path)
            .parent()
            .filter(|path| !path.as_os_str().is_empty())
        {
            tokio::fs::create_dir_all(parent)
                .await
                .map_err(|_| HistoryError::Failed)?;
        }

        let options = SqliteConnectOptions::new()
            .filename(database_path)
            .create_if_missing(true)
            .foreign_keys(true)
            .journal_mode(sqlx::sqlite::SqliteJournalMode::Wal)
            .busy_timeout(std::time::Duration::from_secs(5));

        let pool = SqlitePool::connect_with(options).await?;
        sqlx::raw_sql(include_str!(
            "../../migrations/0001_create_dictation_jobs.sql"
        ))
        .execute(&pool)
        .await?;
        Ok(Self { pool })
    }

    #[cfg(test)]
    pub async fn in_memory() -> Result<Self, HistoryError> {
        let options = SqliteConnectOptions::new()
            .filename(":memory:")
            .create_if_missing(true)
            .foreign_keys(true);
        let pool = SqlitePool::connect_with(options).await?;
        sqlx::raw_sql(include_str!(
            "../../migrations/0001_create_dictation_jobs.sql"
        ))
        .execute(&pool)
        .await?;
        Ok(Self { pool })
    }

    fn row_to_job(row: sqlx::sqlite::SqliteRow) -> Result<DictationJob, HistoryError> {
        let created_at: String = row
            .try_get("created_at")
            .map_err(|_| HistoryError::Failed)?;
        let created_at = DateTime::parse_from_rfc3339(&created_at)
            .map_err(|_| HistoryError::Failed)?
            .with_timezone(&Utc);
        let id: String = row.try_get("id").map_err(|_| HistoryError::Failed)?;

        Ok(DictationJob {
            id: Uuid::parse_str(&id).map_err(|_| HistoryError::Failed)?,
            created_at,
            profile: row.try_get("profile").map_err(|_| HistoryError::Failed)?,
            language: row.try_get("language").map_err(|_| HistoryError::Failed)?,
            raw_text: row.try_get("raw_text").map_err(|_| HistoryError::Failed)?,
            final_text: row
                .try_get("final_text")
                .map_err(|_| HistoryError::Failed)?,
            timings: Timings {
                transcription_ms: row
                    .try_get::<i64, _>("transcription_ms")
                    .map_err(|_| HistoryError::Failed)? as u64,
                rewrite_ms: row
                    .try_get::<i64, _>("rewrite_ms")
                    .map_err(|_| HistoryError::Failed)? as u64,
                total_ms: row
                    .try_get::<i64, _>("total_ms")
                    .map_err(|_| HistoryError::Failed)? as u64,
            },
            client_name: row
                .try_get("client_name")
                .map_err(|_| HistoryError::Failed)?,
            client_platform: row
                .try_get("client_platform")
                .map_err(|_| HistoryError::Failed)?,
        })
    }
}

#[async_trait]
impl HistoryRepository for SqliteHistoryRepository {
    async fn insert(&self, job: &DictationJob) -> Result<(), HistoryError> {
        sqlx::query(
            r#"
            INSERT INTO dictation_jobs (
                id, created_at, profile, language, raw_text, final_text,
                transcription_ms, rewrite_ms, total_ms, client_name, client_platform
            )
            VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
            "#,
        )
        .bind(job.id.to_string())
        .bind(job.created_at.to_rfc3339())
        .bind(&job.profile)
        .bind(&job.language)
        .bind(&job.raw_text)
        .bind(&job.final_text)
        .bind(job.timings.transcription_ms as i64)
        .bind(job.timings.rewrite_ms as i64)
        .bind(job.timings.total_ms as i64)
        .bind(&job.client_name)
        .bind(&job.client_platform)
        .execute(&self.pool)
        .await?;
        Ok(())
    }

    async fn list(&self, page: HistoryPage) -> Result<HistoryResult, HistoryError> {
        let rows = sqlx::query(
            r#"
            SELECT id, created_at, profile, language, raw_text, final_text,
                   transcription_ms, rewrite_ms, total_ms, client_name, client_platform
            FROM dictation_jobs
            ORDER BY created_at DESC
            LIMIT ? OFFSET ?
            "#,
        )
        .bind(page.limit as i64)
        .bind(page.offset as i64)
        .fetch_all(&self.pool)
        .await?;
        let total: i64 = sqlx::query_scalar("SELECT COUNT(*) FROM dictation_jobs")
            .fetch_one(&self.pool)
            .await?;
        let items = rows
            .into_iter()
            .map(Self::row_to_job)
            .collect::<Result<Vec<_>, _>>()?;
        Ok(HistoryResult {
            items,
            total: total as u64,
        })
    }

    async fn get(&self, id: Uuid) -> Result<Option<DictationJob>, HistoryError> {
        let row = sqlx::query(
            r#"
            SELECT id, created_at, profile, language, raw_text, final_text,
                   transcription_ms, rewrite_ms, total_ms, client_name, client_platform
            FROM dictation_jobs
            WHERE id = ?
            "#,
        )
        .bind(id.to_string())
        .fetch_optional(&self.pool)
        .await?;
        row.map(Self::row_to_job).transpose()
    }

    async fn delete(&self, id: Uuid) -> Result<bool, HistoryError> {
        let result = sqlx::query("DELETE FROM dictation_jobs WHERE id = ?")
            .bind(id.to_string())
            .execute(&self.pool)
            .await?;
        Ok(result.rows_affected() > 0)
    }

    async fn health(&self) -> Result<(), HistoryError> {
        let _: i64 = sqlx::query_scalar("SELECT 1").fetch_one(&self.pool).await?;
        Ok(())
    }
}
