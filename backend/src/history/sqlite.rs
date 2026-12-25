use std::path::Path;

use async_trait::async_trait;
use chrono::{DateTime, Utc};
use sqlx::{migrate::Migrator, sqlite::SqliteConnectOptions, Row, SqlitePool};
use uuid::Uuid;

use crate::{
    errors::HistoryError,
    history::{
        CleanupOutcome, ComposeOutcome, DeliveryOutcome, DeliveryStatus, DictationJob,
        DictationMode, HistoryListItem, HistoryPage, HistoryRepository, HistoryResult, Timings,
    },
};

static MIGRATOR: Migrator = sqlx::migrate!("./migrations");

pub struct SqliteHistoryRepository {
    pool: SqlitePool,
}

impl SqliteHistoryRepository {
    pub(crate) fn pool(&self) -> SqlitePool {
        self.pool.clone()
    }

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
        let compose_status: Option<String> = row
            .try_get("compose_status")
            .map_err(|_| HistoryError::Failed)?;
        let compose_error_code: Option<String> = row
            .try_get("compose_error_code")
            .map_err(|_| HistoryError::Failed)?;
        let delivery_status: String = row
            .try_get("delivery_status")
            .map_err(|_| HistoryError::Failed)?;
        let revision_group_id: String = row
            .try_get("revision_group_id")
            .map_err(|_| HistoryError::Failed)?;
        let parent_job_id: Option<String> = row
            .try_get("parent_job_id")
            .map_err(|_| HistoryError::Failed)?;
        let version: i64 = row.try_get("version").map_err(|_| HistoryError::Failed)?;

        let compose = compose_status
            .map(|status| ComposeOutcome::from_storage(&status, compose_error_code.as_deref()))
            .transpose()?;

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
            compose,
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
            revision_group_id: Uuid::parse_str(&revision_group_id)
                .map_err(|_| HistoryError::Failed)?,
            parent_job_id: parent_job_id
                .map(|value| Uuid::parse_str(&value).map_err(|_| HistoryError::Failed))
                .transpose()?,
            version: version.try_into().map_err(|_| HistoryError::Failed)?,
        })
    }
}

const JOB_COLUMNS: &str = r#"id, created_at, mode, profile, language, raw_text, final_text,
       cleanup_status, rewrite_error_code, compose_status, compose_error_code,
       delivery_status, transcription_ms, rewrite_ms, total_ms,
       client_name, client_platform, revision_group_id, parent_job_id, version"#;

#[async_trait]
impl HistoryRepository for SqliteHistoryRepository {
    async fn insert(&self, job: &DictationJob) -> Result<(), HistoryError> {
        let rewrite_error_code = job.cleanup.error_code().map(|code| code.as_str());
        let compose_status = job.compose.map(|outcome| outcome.status().as_str());
        let compose_error_code = job
            .compose
            .and_then(|outcome| outcome.error_code())
            .map(|code| code.as_str());
        sqlx::query(
            r#"
            INSERT INTO dictation_jobs (
                id, created_at, mode, profile, language, raw_text, final_text,
                cleanup_status, rewrite_error_code, compose_status, compose_error_code,
                delivery_status, transcription_ms, rewrite_ms, total_ms,
                client_name, client_platform, revision_group_id, parent_job_id, version
            )
            VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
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
        .bind(compose_status)
        .bind(compose_error_code)
        .bind(job.delivery_status.as_str())
        .bind(timing_to_i64(job.timings.transcription_ms)?)
        .bind(timing_to_i64(job.timings.rewrite_ms)?)
        .bind(timing_to_i64(job.timings.total_ms)?)
        .bind(&job.client_name)
        .bind(&job.client_platform)
        .bind(job.revision_group_id.to_string())
        .bind(job.parent_job_id.map(|id| id.to_string()))
        .bind(i64::from(job.version))
        .execute(&self.pool)
        .await?;
        Ok(())
    }

    async fn update_processing(&self, job: &DictationJob) -> Result<bool, HistoryError> {
        let rewrite_error_code = job.cleanup.error_code().map(|code| code.as_str());
        let compose_status = job.compose.map(|outcome| outcome.status().as_str());
        let compose_error_code = job
            .compose
            .and_then(|outcome| outcome.error_code())
            .map(|code| code.as_str());
        let result = sqlx::query(
            r#"
            UPDATE dictation_jobs
            SET final_text = ?,
                cleanup_status = ?,
                rewrite_error_code = ?,
                compose_status = ?,
                compose_error_code = ?,
                transcription_ms = ?,
                rewrite_ms = ?,
                total_ms = ?
            WHERE id = ?
            "#,
        )
        .bind(&job.final_text)
        .bind(job.cleanup.status().as_str())
        .bind(rewrite_error_code)
        .bind(compose_status)
        .bind(compose_error_code)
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
        let query = format!(
            r#"
            SELECT {JOB_COLUMNS},
                   (SELECT COUNT(*) FROM dictation_jobs versions
                    WHERE versions.revision_group_id = dictation_jobs.revision_group_id)
                       AS version_count
            FROM dictation_jobs
            WHERE version = (
                SELECT MAX(version) FROM dictation_jobs versions
                WHERE versions.revision_group_id = dictation_jobs.revision_group_id
            )
            ORDER BY created_at DESC
            LIMIT ? OFFSET ?
            "#
        );
        let rows = sqlx::query(&query)
            .bind(page.limit as i64)
            .bind(page.offset as i64)
            .fetch_all(&self.pool)
            .await?;
        let total: i64 =
            sqlx::query_scalar("SELECT COUNT(DISTINCT revision_group_id) FROM dictation_jobs")
                .fetch_one(&self.pool)
                .await?;
        let items = rows
            .into_iter()
            .map(|row| {
                let version_count: i64 = row
                    .try_get("version_count")
                    .map_err(|_| HistoryError::Failed)?;
                Ok(HistoryListItem {
                    job: Self::row_to_job(row)?,
                    version_count: version_count.try_into().map_err(|_| HistoryError::Failed)?,
                })
            })
            .collect::<Result<Vec<_>, HistoryError>>()?;
        Ok(HistoryResult {
            items,
            total: total as u64,
        })
    }

    async fn get(&self, id: Uuid) -> Result<Option<DictationJob>, HistoryError> {
        let query = format!(
            r#"
            SELECT {JOB_COLUMNS}
            FROM dictation_jobs
            WHERE id = ?
            "#
        );
        let row = sqlx::query(&query)
            .bind(id.to_string())
            .fetch_optional(&self.pool)
            .await?;
        row.map(Self::row_to_job).transpose()
    }

    async fn list_versions(
        &self,
        revision_group_id: Uuid,
    ) -> Result<Vec<DictationJob>, HistoryError> {
        let query = format!(
            r#"
            SELECT {JOB_COLUMNS}
            FROM dictation_jobs
            WHERE revision_group_id = ?
            ORDER BY version ASC
            "#
        );
        let rows = sqlx::query(&query)
            .bind(revision_group_id.to_string())
            .fetch_all(&self.pool)
            .await?;
        rows.into_iter()
            .map(Self::row_to_job)
            .collect::<Result<Vec<_>, _>>()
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
