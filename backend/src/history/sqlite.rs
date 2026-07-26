use std::path::Path;

use async_trait::async_trait;
use chrono::{DateTime, Utc};
use sqlx::{migrate::Migrator, sqlite::SqliteConnectOptions, Row, SqlitePool};
use uuid::Uuid;

use crate::{
    errors::HistoryError,
    history::{
        CleanupOutcome, DeliveryOutcome, DeliveryStatus, DictationJob, DictationMode, HistoryPage,
        HistoryRepository, HistoryResult, Timings,
    },
};

static MIGRATOR: Migrator = sqlx::migrate!("./migrations");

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
        MIGRATOR
            .run(&pool)
            .await
            .map_err(|_| HistoryError::Failed)?;
        Ok(Self { pool })
    }

    #[cfg(test)]
    pub async fn in_memory() -> Result<Self, HistoryError> {
        let options = SqliteConnectOptions::new()
            .filename(":memory:")
            .create_if_missing(true)
            .foreign_keys(true);
        let pool = SqlitePool::connect_with(options).await?;
        MIGRATOR
            .run(&pool)
            .await
            .map_err(|_| HistoryError::Failed)?;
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
        let mode: String = row.try_get("mode").map_err(|_| HistoryError::Failed)?;
        let cleanup_status: String = row
            .try_get("cleanup_status")
            .map_err(|_| HistoryError::Failed)?;
        let rewrite_error_code: Option<String> = row
            .try_get("rewrite_error_code")
            .map_err(|_| HistoryError::Failed)?;
        let delivery_status: String = row
            .try_get("delivery_status")
            .map_err(|_| HistoryError::Failed)?;

        Ok(DictationJob {
            id: Uuid::parse_str(&id).map_err(|_| HistoryError::Failed)?,
            created_at,
            mode: DictationMode::parse(&mode)?,
            profile: row.try_get("profile").map_err(|_| HistoryError::Failed)?,
            language: row.try_get("language").map_err(|_| HistoryError::Failed)?,
            raw_text: row.try_get("raw_text").map_err(|_| HistoryError::Failed)?,
            final_text: row
                .try_get("final_text")
                .map_err(|_| HistoryError::Failed)?,
            cleanup: CleanupOutcome::from_storage(&cleanup_status, rewrite_error_code.as_deref())?,
            delivery_status: DeliveryStatus::parse(&delivery_status)?,
            timings: Timings {
                transcription_ms: read_timing(&row, "transcription_ms")?,
                rewrite_ms: read_timing(&row, "rewrite_ms")?,
                total_ms: read_timing(&row, "total_ms")?,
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
        let rewrite_error_code = job.cleanup.error_code().map(|code| code.as_str());
        sqlx::query(
            r#"
            INSERT INTO dictation_jobs (
                id, created_at, mode, profile, language, raw_text, final_text,
                cleanup_status, rewrite_error_code, delivery_status,
                transcription_ms, rewrite_ms, total_ms, client_name, client_platform
            )
            VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
            "#,
        )
        .bind(job.id.to_string())
        .bind(job.created_at.to_rfc3339())
        .bind(job.mode.as_str())
        .bind(&job.profile)
        .bind(&job.language)
        .bind(&job.raw_text)
        .bind(&job.final_text)
        .bind(job.cleanup.status().as_str())
        .bind(rewrite_error_code)
        .bind(job.delivery_status.as_str())
        .bind(timing_to_i64(job.timings.transcription_ms)?)
        .bind(timing_to_i64(job.timings.rewrite_ms)?)
        .bind(timing_to_i64(job.timings.total_ms)?)
        .bind(&job.client_name)
        .bind(&job.client_platform)
        .execute(&self.pool)
        .await?;
        Ok(())
    }

    async fn update_processing(&self, job: &DictationJob) -> Result<bool, HistoryError> {
        let rewrite_error_code = job.cleanup.error_code().map(|code| code.as_str());
        let result = sqlx::query(
            r#"
            UPDATE dictation_jobs
            SET final_text = ?,
                cleanup_status = ?,
                rewrite_error_code = ?,
                transcription_ms = ?,
                rewrite_ms = ?,
                total_ms = ?
            WHERE id = ?
            "#,
        )
        .bind(&job.final_text)
        .bind(job.cleanup.status().as_str())
        .bind(rewrite_error_code)
        .bind(timing_to_i64(job.timings.transcription_ms)?)
        .bind(timing_to_i64(job.timings.rewrite_ms)?)
        .bind(timing_to_i64(job.timings.total_ms)?)
        .bind(job.id.to_string())
        .execute(&self.pool)
        .await?;
        Ok(result.rows_affected() > 0)
    }

    async fn update_delivery(
        &self,
        id: Uuid,
        outcome: DeliveryOutcome,
    ) -> Result<bool, HistoryError> {
        let result = sqlx::query(
            r#"
            UPDATE dictation_jobs
            SET delivery_status = ?
            WHERE id = ?
            "#,
        )
        .bind(outcome.as_str())
        .bind(id.to_string())
        .execute(&self.pool)
        .await?;
        Ok(result.rows_affected() > 0)
    }

    async fn list(&self, page: HistoryPage) -> Result<HistoryResult, HistoryError> {
        let rows = sqlx::query(
            r#"
            SELECT id, created_at, mode, profile, language, raw_text, final_text,
                   cleanup_status, rewrite_error_code, delivery_status,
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
            SELECT id, created_at, mode, profile, language, raw_text, final_text,
                   cleanup_status, rewrite_error_code, delivery_status,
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

fn read_timing(row: &sqlx::sqlite::SqliteRow, column: &str) -> Result<u64, HistoryError> {
    let value: i64 = row.try_get(column).map_err(|_| HistoryError::Failed)?;
    value.try_into().map_err(|_| HistoryError::Failed)
}

fn timing_to_i64(value: u64) -> Result<i64, HistoryError> {
    value.try_into().map_err(|_| HistoryError::Failed)
}
