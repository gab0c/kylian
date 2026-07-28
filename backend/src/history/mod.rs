pub mod sqlite;

use async_trait::async_trait;
use chrono::{DateTime, Utc};
use serde::Serialize;
use uuid::Uuid;

use crate::errors::{HistoryError, RewriteError};

pub use sqlite::SqliteHistoryRepository;

#[derive(Clone, Copy, Debug, Eq, PartialEq, Serialize)]
#[serde(rename_all = "snake_case")]
pub enum DictationMode {
    Standard,
    AiCompose,
}

impl DictationMode {
    pub fn as_str(self) -> &'static str {
        match self {
            Self::Standard => "standard",
            Self::AiCompose => "ai_compose",
        }
    }

    fn parse(value: &str) -> Result<Self, HistoryError> {
        match value {
            "standard" => Ok(Self::Standard),
            "ai_compose" => Ok(Self::AiCompose),
            _ => Err(HistoryError::Failed),
        }
    }
}

#[derive(Clone, Copy, Debug, Eq, PartialEq, Serialize)]
#[serde(rename_all = "snake_case")]
pub enum CleanupStatus {
    Pending,
    Applied,
    Skipped,
    Failed,
    Unknown,
}

impl CleanupStatus {
    pub fn as_str(self) -> &'static str {
        match self {
            Self::Pending => "pending",
            Self::Applied => "applied",
            Self::Skipped => "skipped",
            Self::Failed => "failed",
            Self::Unknown => "unknown",
        }
    }

    fn parse(value: &str) -> Result<Self, HistoryError> {
        match value {
            "pending" => Ok(Self::Pending),
            "applied" => Ok(Self::Applied),
            "skipped" => Ok(Self::Skipped),
            "failed" => Ok(Self::Failed),
            "unknown" => Ok(Self::Unknown),
            _ => Err(HistoryError::Failed),
        }
    }
}

#[derive(Clone, Copy, Debug, Eq, PartialEq, Serialize)]
pub enum RewriteErrorCode {
    #[serde(rename = "ollama_unavailable")]
    OllamaUnavailable,
    #[serde(rename = "rewrite_model_unavailable")]
    RewriteModelUnavailable,
    #[serde(rename = "rewrite_timeout")]
    RewriteTimeout,
    #[serde(rename = "rewrite_failed")]
    RewriteFailed,
}

impl RewriteErrorCode {
    pub fn as_str(self) -> &'static str {
        match self {
            Self::OllamaUnavailable => "ollama_unavailable",
            Self::RewriteModelUnavailable => "rewrite_model_unavailable",
            Self::RewriteTimeout => "rewrite_timeout",
            Self::RewriteFailed => "rewrite_failed",
        }
    }

    fn parse(value: &str) -> Result<Self, HistoryError> {
        match value {
            "ollama_unavailable" => Ok(Self::OllamaUnavailable),
            "rewrite_model_unavailable" => Ok(Self::RewriteModelUnavailable),
            "rewrite_timeout" => Ok(Self::RewriteTimeout),
            "rewrite_failed" => Ok(Self::RewriteFailed),
            _ => Err(HistoryError::Failed),
        }
    }
}

impl From<&RewriteError> for RewriteErrorCode {
    fn from(error: &RewriteError) -> Self {
        match error {
            RewriteError::OllamaUnavailable => Self::OllamaUnavailable,
            RewriteError::ModelUnavailable => Self::RewriteModelUnavailable,
            RewriteError::Timeout(_) => Self::RewriteTimeout,
            RewriteError::Failed | RewriteError::InvalidConfig => Self::RewriteFailed,
        }
    }
}

#[derive(Clone, Copy, Debug, Eq, PartialEq, Serialize)]
#[serde(rename_all = "snake_case")]
pub enum ComposeStatus {
    Pending,
    Applied,
    Failed,
}

impl ComposeStatus {
    pub fn as_str(self) -> &'static str {
        match self {
            Self::Pending => "pending",
            Self::Applied => "applied",
            Self::Failed => "failed",
        }
    }

    fn parse(value: &str) -> Result<Self, HistoryError> {
        match value {
            "pending" => Ok(Self::Pending),
            "applied" => Ok(Self::Applied),
            "failed" => Ok(Self::Failed),
            _ => Err(HistoryError::Failed),
        }
    }
}

#[derive(Clone, Copy, Debug, Eq, PartialEq, Serialize)]
pub enum ComposeErrorCode {
    #[serde(rename = "ollama_unavailable")]
    OllamaUnavailable,
    #[serde(rename = "compose_model_unavailable")]
    ComposeModelUnavailable,
    #[serde(rename = "compose_timeout")]
    ComposeTimeout,
    #[serde(rename = "compose_failed")]
    ComposeFailed,
}

impl ComposeErrorCode {
    pub fn as_str(self) -> &'static str {
        match self {
            Self::OllamaUnavailable => "ollama_unavailable",
            Self::ComposeModelUnavailable => "compose_model_unavailable",
            Self::ComposeTimeout => "compose_timeout",
            Self::ComposeFailed => "compose_failed",
        }
    }

    fn parse(value: &str) -> Result<Self, HistoryError> {
        match value {
            "ollama_unavailable" => Ok(Self::OllamaUnavailable),
            "compose_model_unavailable" => Ok(Self::ComposeModelUnavailable),
            "compose_timeout" => Ok(Self::ComposeTimeout),
            "compose_failed" => Ok(Self::ComposeFailed),
            _ => Err(HistoryError::Failed),
        }
    }
}

impl From<&RewriteError> for ComposeErrorCode {
    fn from(error: &RewriteError) -> Self {
        match error {
            RewriteError::OllamaUnavailable => Self::OllamaUnavailable,
            RewriteError::ModelUnavailable => Self::ComposeModelUnavailable,
            RewriteError::Timeout(_) => Self::ComposeTimeout,
            RewriteError::Failed | RewriteError::InvalidConfig => Self::ComposeFailed,
        }
    }
}

#[derive(Clone, Copy, Debug, Eq, PartialEq)]
pub enum ComposeOutcome {
    Pending,
    Applied,
    Failed(ComposeErrorCode),
}

impl ComposeOutcome {
    pub fn status(self) -> ComposeStatus {
        match self {
            Self::Pending => ComposeStatus::Pending,
            Self::Applied => ComposeStatus::Applied,
            Self::Failed(_) => ComposeStatus::Failed,
        }
    }

    pub fn error_code(self) -> Option<ComposeErrorCode> {
        match self {
            Self::Failed(code) => Some(code),
            Self::Pending | Self::Applied => None,
        }
    }

    pub(crate) fn from_storage(
        status: &str,
        error_code: Option<&str>,
    ) -> Result<Self, HistoryError> {
        let status = ComposeStatus::parse(status)?;
        let error_code = error_code.map(ComposeErrorCode::parse).transpose()?;
        match (status, error_code) {
            (ComposeStatus::Pending, None) => Ok(Self::Pending),
            (ComposeStatus::Applied, None) => Ok(Self::Applied),
            (ComposeStatus::Failed, Some(code)) => Ok(Self::Failed(code)),
            _ => Err(HistoryError::Failed),
        }
    }
}

#[derive(Clone, Copy, Debug, Eq, PartialEq)]
pub enum CleanupOutcome {
    Pending,
    Applied,
    Skipped,
    Failed(RewriteErrorCode),
    Unknown,
}

impl CleanupOutcome {
    pub fn status(self) -> CleanupStatus {
        match self {
            Self::Pending => CleanupStatus::Pending,
            Self::Applied => CleanupStatus::Applied,
            Self::Skipped => CleanupStatus::Skipped,
            Self::Failed(_) => CleanupStatus::Failed,
            Self::Unknown => CleanupStatus::Unknown,
        }
    }

    pub fn error_code(self) -> Option<RewriteErrorCode> {
        match self {
            Self::Failed(code) => Some(code),
            Self::Pending | Self::Applied | Self::Skipped | Self::Unknown => None,
        }
    }

    pub(crate) fn from_storage(
        status: &str,
        error_code: Option<&str>,
    ) -> Result<Self, HistoryError> {
        let status = CleanupStatus::parse(status)?;
        let error_code = error_code.map(RewriteErrorCode::parse).transpose()?;
        match (status, error_code) {
            (CleanupStatus::Pending, None) => Ok(Self::Pending),
            (CleanupStatus::Applied, None) => Ok(Self::Applied),
            (CleanupStatus::Skipped, None) => Ok(Self::Skipped),
            (CleanupStatus::Failed, Some(code)) => Ok(Self::Failed(code)),
            (CleanupStatus::Unknown, None) => Ok(Self::Unknown),
            _ => Err(HistoryError::Failed),
        }
    }
}

#[derive(Clone, Copy, Debug, Eq, PartialEq, Serialize)]
#[serde(rename_all = "snake_case")]
pub enum DeliveryStatus {
    Pending,
    Inserted,
    CopiedToClipboard,
}

impl DeliveryStatus {
    pub fn as_str(self) -> &'static str {
        match self {
            Self::Pending => "pending",
            Self::Inserted => "inserted",
            Self::CopiedToClipboard => "copied_to_clipboard",
        }
    }

    pub(crate) fn parse(value: &str) -> Result<Self, HistoryError> {
        match value {
            "pending" => Ok(Self::Pending),
            "inserted" => Ok(Self::Inserted),
            "copied_to_clipboard" => Ok(Self::CopiedToClipboard),
            _ => Err(HistoryError::Failed),
        }
    }
}

#[derive(Clone, Copy, Debug, Eq, PartialEq, serde::Deserialize, Serialize)]
#[serde(rename_all = "snake_case")]
pub enum DeliveryOutcome {
    Inserted,
    CopiedToClipboard,
}

impl DeliveryOutcome {
    pub fn as_str(self) -> &'static str {
        match self {
            Self::Inserted => "inserted",
            Self::CopiedToClipboard => "copied_to_clipboard",
        }
    }
}

impl From<DeliveryOutcome> for DeliveryStatus {
    fn from(outcome: DeliveryOutcome) -> Self {
        match outcome {
            DeliveryOutcome::Inserted => Self::Inserted,
            DeliveryOutcome::CopiedToClipboard => Self::CopiedToClipboard,
        }
    }
}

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
    pub mode: DictationMode,
    pub profile: String,
    pub language: String,
    pub raw_text: String,
    pub final_text: String,
    pub cleanup: CleanupOutcome,
    pub compose: Option<ComposeOutcome>,
    pub delivery_status: DeliveryStatus,
    pub timings: Timings,
    pub client_name: Option<String>,
    pub client_platform: Option<String>,
    pub revision_group_id: Uuid,
    pub parent_job_id: Option<Uuid>,
    pub version: u32,
}

impl DictationJob {
    /// The most useful preview basis: the final result when one exists,
    /// otherwise the raw transcript or spoken request.
    pub fn preview_basis(&self) -> &str {
        if self.final_text.trim().is_empty() {
            &self.raw_text
        } else {
            &self.final_text
        }
    }
}

#[derive(Clone, Debug)]
pub struct HistoryPage {
    pub limit: u32,
    pub offset: u32,
}

#[derive(Clone, Debug)]
pub struct HistoryListItem {
    pub job: DictationJob,
    pub version_count: u32,
}

#[derive(Clone, Debug)]
pub struct HistoryResult {
    pub items: Vec<HistoryListItem>,
    pub total: u64,
}

#[async_trait]
pub trait HistoryRepository: Send + Sync {
    async fn insert(&self, job: &DictationJob) -> Result<(), HistoryError>;
    async fn update_processing(&self, job: &DictationJob) -> Result<bool, HistoryError>;
    async fn update_delivery(
        &self,
        id: Uuid,
        outcome: DeliveryOutcome,
    ) -> Result<bool, HistoryError>;
    async fn list(&self, page: HistoryPage) -> Result<HistoryResult, HistoryError>;
    async fn get(&self, id: Uuid) -> Result<Option<DictationJob>, HistoryError>;
    async fn list_versions(
        &self,
        revision_group_id: Uuid,
    ) -> Result<Vec<DictationJob>, HistoryError>;
    async fn delete(&self, id: Uuid) -> Result<bool, HistoryError>;
    async fn health(&self) -> Result<(), HistoryError>;
}

pub struct DisabledHistoryRepository;

#[async_trait]
impl HistoryRepository for DisabledHistoryRepository {
    async fn insert(&self, _job: &DictationJob) -> Result<(), HistoryError> {
        Ok(())
    }

    async fn update_processing(&self, _job: &DictationJob) -> Result<bool, HistoryError> {
        Ok(true)
    }

    async fn update_delivery(
        &self,
        _id: Uuid,
        _outcome: DeliveryOutcome,
    ) -> Result<bool, HistoryError> {
        Err(HistoryError::Disabled)
    }

    async fn list(&self, _page: HistoryPage) -> Result<HistoryResult, HistoryError> {
        Err(HistoryError::Disabled)
    }

    async fn get(&self, _id: Uuid) -> Result<Option<DictationJob>, HistoryError> {
        Err(HistoryError::Disabled)
    }

    async fn list_versions(
        &self,
        _revision_group_id: Uuid,
    ) -> Result<Vec<DictationJob>, HistoryError> {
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
