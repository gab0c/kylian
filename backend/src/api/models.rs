use chrono::{DateTime, Utc};
use serde::{Deserialize, Serialize};
use uuid::Uuid;

use crate::{
    history::{
        preview_text, CleanupStatus, DeliveryOutcome, DeliveryStatus, DictationJob, DictationMode,
        RewriteErrorCode, Timings,
    },
    profiles::Profile,
};

#[derive(Clone, Debug, Deserialize, Serialize)]
pub struct ClientMetadata {
    pub name: Option<String>,
    pub platform: Option<String>,
}

impl ClientMetadata {
    pub fn validate(&self) -> bool {
        self.name
            .as_deref()
            .map(valid_metadata_value)
            .unwrap_or(true)
            && self
                .platform
                .as_deref()
                .map(valid_metadata_value)
                .unwrap_or(true)
    }
}

fn valid_metadata_value(value: &str) -> bool {
    !value.is_empty() && value.chars().count() <= 100
}

#[derive(Debug, Serialize)]
pub struct DictateResponse {
    pub id: Uuid,
    pub mode: DictationMode,
    pub raw_text: String,
    pub final_text: String,
    pub profile: String,
    pub language: String,
    pub cleanup_status: CleanupStatus,
    pub rewrite_error_code: Option<RewriteErrorCode>,
    pub delivery_status: DeliveryStatus,
    pub timings: Timings,
}

#[derive(Debug, Serialize)]
pub struct ProfilesResponse {
    pub default_profile: &'static str,
    pub profiles: Vec<ProfileResponse>,
}

#[derive(Debug, Serialize)]
pub struct ProfileResponse {
    pub id: &'static str,
    pub name: &'static str,
    pub description: &'static str,
    pub rewrites: bool,
}

impl From<Profile> for ProfileResponse {
    fn from(profile: Profile) -> Self {
        Self {
            id: profile.id(),
            name: profile.name(),
            description: profile.description(),
            rewrites: profile.rewrites(),
        }
    }
}

#[derive(Debug, Deserialize)]
pub struct HistoryQuery {
    pub limit: Option<u32>,
    pub offset: Option<u32>,
}

#[derive(Debug, Serialize)]
pub struct HistoryListResponse {
    pub items: Vec<HistorySummaryResponse>,
    pub limit: u32,
    pub offset: u32,
    pub total: u64,
}

#[derive(Debug, Serialize)]
pub struct HistorySummaryResponse {
    pub id: Uuid,
    pub created_at: DateTime<Utc>,
    pub mode: DictationMode,
    pub profile: String,
    pub language: String,
    pub text_preview: String,
    pub cleanup_status: CleanupStatus,
    pub rewrite_error_code: Option<RewriteErrorCode>,
    pub delivery_status: DeliveryStatus,
    pub timings: Timings,
    pub client_metadata: Option<ClientMetadata>,
}

#[derive(Debug, Serialize)]
pub struct HistoryDetailResponse {
    pub id: Uuid,
    pub created_at: DateTime<Utc>,
    pub mode: DictationMode,
    pub profile: String,
    pub language: String,
    pub raw_text: String,
    pub final_text: String,
    pub cleanup_status: CleanupStatus,
    pub rewrite_error_code: Option<RewriteErrorCode>,
    pub delivery_status: DeliveryStatus,
    pub timings: Timings,
    pub client_metadata: Option<ClientMetadata>,
}

#[derive(Debug, Deserialize)]
#[serde(deny_unknown_fields)]
pub struct DeliveryUpdateRequest {
    pub status: DeliveryOutcome,
}

#[derive(Debug, Serialize)]
pub struct DeliveryUpdateResponse {
    pub id: Uuid,
    pub delivery_status: DeliveryStatus,
}

pub fn client_metadata_from_job(job: &DictationJob) -> Option<ClientMetadata> {
    if job.client_name.is_none() && job.client_platform.is_none() {
        None
    } else {
        Some(ClientMetadata {
            name: job.client_name.clone(),
            platform: job.client_platform.clone(),
        })
    }
}

impl From<DictationJob> for HistorySummaryResponse {
    fn from(job: DictationJob) -> Self {
        let client_metadata = client_metadata_from_job(&job);
        Self {
            id: job.id,
            created_at: job.created_at,
            mode: job.mode,
            profile: job.profile,
            language: job.language,
            text_preview: preview_text(&job.final_text),
            cleanup_status: job.cleanup.status(),
            rewrite_error_code: job.cleanup.error_code(),
            delivery_status: job.delivery_status,
            timings: job.timings,
            client_metadata,
        }
    }
}

impl From<DictationJob> for HistoryDetailResponse {
    fn from(job: DictationJob) -> Self {
        let client_metadata = client_metadata_from_job(&job);
        Self {
            id: job.id,
            created_at: job.created_at,
            mode: job.mode,
            profile: job.profile,
            language: job.language,
            raw_text: job.raw_text,
            final_text: job.final_text,
            cleanup_status: job.cleanup.status(),
            rewrite_error_code: job.cleanup.error_code(),
            delivery_status: job.delivery_status,
            timings: job.timings,
            client_metadata,
        }
    }
}
