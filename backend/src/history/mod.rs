pub mod sqlite;

use async_trait::async_trait;
use chrono::{DateTime, Utc};
use serde::Serialize;
use uuid::Uuid;

use crate::errors::HistoryError;

pub use sqlite::SqliteHistoryRepository;

#[derive(Clone, Debug, Serialize)]
pub struct Timings {
    pub transcription_ms: u64,
    pub rewrite_ms: u64,
    pub total_ms: u64,
}

#[derive(Clone, Debug)]
pub struct DictationJob {
    pub id: Uuid,
    pub created_at: DateTime<Utc>,
    pub profile: String,
    pub language: String,
    pub raw_text: String,
    pub final_text: String,
    pub timings: Timings,
    pub client_name: Option<String>,
    pub client_platform: Option<String>,
}

#[derive(Clone, Debug)]
pub struct HistoryPage {
    pub limit: u32,
    pub offset: u32,
}

#[derive(Clone, Debug)]
pub struct HistoryResult {
    pub items: Vec<DictationJob>,
    pub total: u64,
}

#[async_trait]
pub trait HistoryRepository: Send + Sync {
    async fn insert(&self, job: &DictationJob) -> Result<(), HistoryError>;
    async fn list(&self, page: HistoryPage) -> Result<HistoryResult, HistoryError>;
    async fn get(&self, id: Uuid) -> Result<Option<DictationJob>, HistoryError>;
    async fn delete(&self, id: Uuid) -> Result<bool, HistoryError>;
    async fn health(&self) -> Result<(), HistoryError>;
}

pub struct DisabledHistoryRepository;

#[async_trait]
impl HistoryRepository for DisabledHistoryRepository {
    async fn insert(&self, _job: &DictationJob) -> Result<(), HistoryError> {
        Ok(())
    }

    async fn list(&self, _page: HistoryPage) -> Result<HistoryResult, HistoryError> {
        Err(HistoryError::Disabled)
    }

    async fn get(&self, _id: Uuid) -> Result<Option<DictationJob>, HistoryError> {
        Err(HistoryError::Disabled)
    }

    async fn delete(&self, _id: Uuid) -> Result<bool, HistoryError> {
        Err(HistoryError::Disabled)
    }

    async fn health(&self) -> Result<(), HistoryError> {
        Err(HistoryError::Disabled)
    }
}

pub fn preview_text(value: &str) -> String {
    let mut chars = value.chars();
    let preview: String = chars.by_ref().take(160).collect();
    if chars.next().is_some() {
        format!("{preview}…")
    } else {
        preview
    }
}
