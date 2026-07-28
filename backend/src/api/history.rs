use std::time::Instant;

use axum::{
    extract::{
        rejection::{JsonRejection, PathRejection, QueryRejection},
        Path, Query, State,
    },
    http::StatusCode,
    Json,
};
use chrono::Utc;
use uuid::Uuid;

use crate::{
    api::models::{
        DeliveryUpdateRequest, DeliveryUpdateResponse, HistoryDetailResponse, HistoryListResponse,
        HistoryQuery, HistorySummaryResponse, RegenerateRequest,
    },
    config::validate_ollama_model,
    errors::{ApiError, HistoryError},
    history::{
        CleanupOutcome, ComposeOutcome, DeliveryStatus, DictationJob, DictationMode, HistoryPage,
        Timings,
    },
    profiles::Profile,
    AppState,
};

/// Matches the multipart text-field limit so a saved raw transcript or spoken
/// request can always be edited and resubmitted.
const MAX_REGENERATION_TEXT_CHARS: usize = 16 * 1024;

pub async fn list_history(
    State(state): State<AppState>,
    query: Result<Query<HistoryQuery>, QueryRejection>,
) -> Result<Json<HistoryListResponse>, ApiError> {
    let Query(query) = query.map_err(|_| ApiError::InvalidRequest)?;
    let limit = query.limit.unwrap_or(50);
    let offset = query.offset.unwrap_or(0);
    if !(1..=100).contains(&limit) {
        return Err(ApiError::InvalidRequest);
    }
    let result = state.history.list(HistoryPage { limit, offset }).await?;
    Ok(Json(HistoryListResponse {
        items: result
            .items
            .into_iter()
            .map(HistorySummaryResponse::from)
            .collect(),
        limit,
        offset,
        total: result.total,
    }))
}

pub async fn get_history(
    State(state): State<AppState>,
    path: Result<Path<String>, PathRejection>,
) -> Result<Json<HistoryDetailResponse>, ApiError> {
    let id = parse_history_id(path)?;
    let job = state.history.get(id).await?.ok_or(HistoryError::NotFound)?;
    let versions = state.history.list_versions(job.revision_group_id).await?;
    Ok(Json(HistoryDetailResponse::from_job(job, versions)))
}

pub async fn regenerate_history(
    State(state): State<AppState>,
    path: Result<Path<String>, PathRejection>,
    payload: Result<Json<RegenerateRequest>, JsonRejection>,
) -> Result<Json<HistoryDetailResponse>, ApiError> {
    let id = parse_history_id(path)?;
    let Json(payload) = payload.map_err(|_| ApiError::InvalidRequest)?;
    let source = state.history.get(id).await?.ok_or(HistoryError::NotFound)?;

    if source.mode == DictationMode::AiCompose && !state.config.rewrite.enabled {
        return Err(ApiError::AiEngineDisabled);
    }
    if source.mode == DictationMode::Standard && payload.model.is_some() {
        return Err(ApiError::InvalidRequest);
    }

    let model = match payload.model.as_deref() {
        Some(model) if validate_ollama_model(model) => Some(model.trim()),
        Some(_) => return Err(ApiError::InvalidRequest),
        None => None,
    };

    let raw_text = match payload.edited_text {
        Some(text) => {
            if text.trim().is_empty() || text.chars().count() > MAX_REGENERATION_TEXT_CHARS {
                return Err(ApiError::InvalidRequest);
            }
            text
        }
        None => source.raw_text.clone(),
    };
    let profile = match source.mode {
        DictationMode::Standard => {
            let value = payload.profile.as_deref().unwrap_or(&source.profile);
            Some(Profile::parse(value).map_err(|_| ApiError::InvalidProfile)?)
        }
        DictationMode::AiCompose => {
            if payload.profile.is_some() {
                return Err(ApiError::InvalidRequest);
            }
            None
        }
    };

    let _permit = state
        .processing_permits
        .acquire()
        .await
        .map_err(|_| ApiError::Internal)?;

    let total_start = Instant::now();
    let versions = state
        .history
        .list_versions(source.revision_group_id)
        .await?;
    let next_version = versions
        .iter()
        .map(|version| version.version)
        .max()
        .unwrap_or(0)
        .saturating_add(1);

    let id = Uuid::new_v4();
    let initial_final_text = match source.mode {
        // Standard regeneration starts from raw text before local processing.
        DictationMode::Standard => raw_text.clone(),
        // AI Compose leaves the final output absent until the engine
        // returns a result. The raw request is never a fallback.
        DictationMode::AiCompose => String::new(),
    };
    let mut job = DictationJob {
        id,
        created_at: Utc::now(),
        mode: source.mode,
        profile: profile
            .map(|profile| profile.id().to_string())
            .unwrap_or_default(),
        language: source.language.clone(),
        raw_text,
        final_text: initial_final_text,
        cleanup: match source.mode {
            DictationMode::Standard => CleanupOutcome::Pending,
            DictationMode::AiCompose => CleanupOutcome::Skipped,
        },
        compose: match source.mode {
            DictationMode::Standard => None,
            DictationMode::AiCompose => Some(ComposeOutcome::Pending),
        },
        delivery_status: DeliveryStatus::Pending,
        timings: Timings {
            transcription_ms: 0,
            rewrite_ms: 0,
            total_ms: 0,
        },
        client_name: source.client_name.clone(),
        client_platform: source.client_platform.clone(),
        revision_group_id: source.revision_group_id,
        parent_job_id: Some(source.id),
        version: next_version,
    };
    state.history.insert(&job).await?;

    // A regeneration failure is a typed outcome, not a lost job: the new
    // version persists with its usable raw text and a typed status.
    let cleanup_start = Instant::now();
    match source.mode {
        DictationMode::Standard => {
            let profile = profile.ok_or(ApiError::Internal)?;
            let local_text = profile.apply_local(&job.raw_text);
            if local_text == job.raw_text {
                job.cleanup = CleanupOutcome::Skipped;
            } else {
                job.final_text = local_text;
                job.cleanup = CleanupOutcome::Applied;
            }
        }
        DictationMode::AiCompose => {
            match state.rewrite.compose_with_model(&job.raw_text, model).await {
                Ok(composed) => {
                    job.final_text = composed;
                    job.compose = Some(ComposeOutcome::Applied);
                }
                Err(error) => {
                    job.compose = Some(ComposeOutcome::Failed((&error).into()));
                }
            }
        }
    }
    job.timings.rewrite_ms = elapsed_ms(cleanup_start);
    job.timings.total_ms = elapsed_ms(total_start);

    if !state.history.update_processing(&job).await? {
        return Err(HistoryError::NotFound.into());
    }

    let versions = state.history.list_versions(job.revision_group_id).await?;
    Ok(Json(HistoryDetailResponse::from_job(job, versions)))
}

fn elapsed_ms(start: Instant) -> u64 {
    start.elapsed().as_millis().try_into().unwrap_or(u64::MAX)
}

pub async fn delete_history(
    State(state): State<AppState>,
    path: Result<Path<String>, PathRejection>,
) -> Result<StatusCode, ApiError> {
    let id = parse_history_id(path)?;
    if state.history.delete(id).await? {
        Ok(StatusCode::NO_CONTENT)
    } else {
        Err(HistoryError::NotFound.into())
    }
}

pub async fn update_delivery(
    State(state): State<AppState>,
    path: Result<Path<String>, PathRejection>,
    payload: Result<Json<DeliveryUpdateRequest>, JsonRejection>,
) -> Result<Json<DeliveryUpdateResponse>, ApiError> {
    let id = parse_history_id(path)?;
    let Json(payload) = payload.map_err(|_| ApiError::InvalidRequest)?;
    if state.history.update_delivery(id, payload.status).await? {
        Ok(Json(DeliveryUpdateResponse {
            id,
            delivery_status: DeliveryStatus::from(payload.status),
        }))
    } else {
        Err(HistoryError::NotFound.into())
    }
}

fn parse_history_id(path: Result<Path<String>, PathRejection>) -> Result<Uuid, ApiError> {
    let Path(id) = path.map_err(|_| ApiError::InvalidId)?;
    Uuid::parse_str(&id).map_err(|_| ApiError::InvalidId)
}
