use std::time::Instant;

use axum::{
    extract::{multipart::MultipartRejection, Multipart, State},
    http::StatusCode,
    Json,
};
use chrono::Utc;
use tokio::io::AsyncWriteExt;
use uuid::Uuid;

use crate::{
    api::models::{ClientMetadata, DictateResponse},
    audio::{extension_for_content_type, is_supported_content_type, UploadedAudio},
    config::validate_language,
    errors::{ApiError, AudioError, HistoryError, TranscriptionError},
    history::{
        CleanupOutcome, DeliveryStatus, DictationJob, DictationMode, RewriteErrorCode, Timings,
    },
    profiles::Profile,
    AppState,
};

#[derive(Default)]
struct DictateForm {
    audio: Option<UploadedAudio>,
    profile: Option<String>,
    language: Option<String>,
    rewrite: Option<bool>,
    client_metadata: Option<ClientMetadata>,
}

pub async fn dictate(
    State(state): State<AppState>,
    multipart: Result<Multipart, MultipartRejection>,
) -> Result<Json<DictateResponse>, ApiError> {
    let multipart = multipart.map_err(|rejection| {
        if rejection.status() == StatusCode::PAYLOAD_TOO_LARGE {
            ApiError::Audio(AudioError::UploadTooLarge)
        } else {
            ApiError::InvalidRequest
        }
    })?;
    let mut form = parse_multipart(multipart, state.config.server.max_upload_bytes).await?;
    let upload = form.audio.take().ok_or(ApiError::MissingAudio)?;
    let profile_value = form.profile.as_deref().unwrap_or("default");
    let profile = Profile::parse(profile_value).map_err(|_| ApiError::InvalidProfile)?;
    let language = form
        .language
        .unwrap_or_else(|| state.config.transcription.default_language.clone());
    validate_language(&language).map_err(|_| ApiError::InvalidLanguage)?;

    let _permit = state
        .processing_permits
        .acquire()
        .await
        .map_err(|_| ApiError::Internal)?;

    let total_start = Instant::now();
    let transcription_start = Instant::now();
    let prepared = state.audio.prepare(upload).await?;
    let transcript = state.transcription.transcribe(&prepared, &language).await?;
    if transcript.raw_text.trim().is_empty() {
        return Err(TranscriptionError::Failed.into());
    }
    let transcription_ms = elapsed_ms(transcription_start);

    let id = Uuid::new_v4();
    let mut job = DictationJob {
        id,
        created_at: Utc::now(),
        mode: DictationMode::Standard,
        profile: profile.id().to_string(),
        language: language.clone(),
        raw_text: transcript.raw_text.clone(),
        final_text: transcript.raw_text,
        cleanup: CleanupOutcome::Pending,
        delivery_status: DeliveryStatus::Pending,
        timings: Timings {
            transcription_ms,
            rewrite_ms: 0,
            total_ms: elapsed_ms(total_start),
        },
        client_name: form
            .client_metadata
            .as_ref()
            .and_then(|metadata| metadata.name.clone()),
        client_platform: form
            .client_metadata
            .as_ref()
            .and_then(|metadata| metadata.platform.clone()),
    };
    state.history.insert(&job).await?;

    let should_rewrite = state.config.rewrite.enabled && form.rewrite.unwrap_or(true);
    let rewrite_start = Instant::now();
    if should_rewrite {
        match state.rewrite.rewrite(&job.raw_text, profile).await {
            Ok(final_text) => {
                job.final_text = final_text;
                job.cleanup = CleanupOutcome::Applied;
            }
            Err(error) => {
                job.final_text.clone_from(&job.raw_text);
                job.cleanup = CleanupOutcome::Failed(RewriteErrorCode::from(&error));
            }
        }
        job.timings.rewrite_ms = elapsed_ms(rewrite_start);
    } else {
        job.cleanup = CleanupOutcome::Skipped;
    }
    job.timings.total_ms = elapsed_ms(total_start);

    if !state.history.update_processing(&job).await? {
        return Err(HistoryError::NotFound.into());
    }

    let timings = Timings {
        transcription_ms,
        rewrite_ms: job.timings.rewrite_ms,
        total_ms: job.timings.total_ms,
    };

    Ok(Json(DictateResponse {
        id,
        mode: job.mode,
        raw_text: job.raw_text,
        final_text: job.final_text,
        profile: job.profile,
        language,
        cleanup_status: job.cleanup.status(),
        rewrite_error_code: job.cleanup.error_code(),
        delivery_status: job.delivery_status,
        timings,
    }))
}

async fn parse_multipart(
    mut multipart: Multipart,
    max_upload_bytes: u64,
) -> Result<DictateForm, ApiError> {
    let mut form = DictateForm::default();
    while let Some(mut field) = multipart
        .next_field()
        .await
        .map_err(|_| ApiError::InvalidRequest)?
    {
        let Some(name) = field.name().map(ToOwned::to_owned) else {
            return Err(ApiError::InvalidRequest);
        };
        match name.as_str() {
            "audio" => {
                if form.audio.is_some() {
                    return Err(ApiError::InvalidRequest);
                }
                let content_type = field.content_type().unwrap_or("").to_string();
                if !is_supported_content_type(&content_type) {
                    return Err(AudioError::UnsupportedFormat.into());
                }
                let temp_dir = tokio::task::spawn_blocking(tempfile::tempdir)
                    .await
                    .map_err(|_| ApiError::Internal)?
                    .map_err(|_| ApiError::Internal)?;
                let input_path = temp_dir.path().join(format!(
                    "upload.{}",
                    extension_for_content_type(&content_type)
                ));
                let mut file = tokio::fs::File::create(&input_path)
                    .await
                    .map_err(|_| ApiError::Internal)?;
                let mut size_bytes = 0_u64;
                while let Some(chunk) = field.chunk().await.map_err(|_| ApiError::InvalidRequest)? {
                    size_bytes += chunk.len() as u64;
                    if size_bytes > max_upload_bytes {
                        return Err(AudioError::UploadTooLarge.into());
                    }
                    file.write_all(&chunk)
                        .await
                        .map_err(|_| ApiError::Internal)?;
                }
                file.flush().await.map_err(|_| ApiError::Internal)?;
                if size_bytes == 0 {
                    return Err(AudioError::InvalidAudio.into());
                }
                form.audio = Some(UploadedAudio {
                    temp_dir,
                    input_path,
                    content_type,
                    size_bytes,
                });
            }
            "profile" => {
                if form.profile.is_some() {
                    return Err(ApiError::InvalidRequest);
                }
                form.profile = Some(read_text_field(field).await?);
            }
            "language" => {
                if form.language.is_some() {
                    return Err(ApiError::InvalidRequest);
                }
                form.language = Some(read_text_field(field).await?);
            }
            "rewrite" => {
                if form.rewrite.is_some() {
                    return Err(ApiError::InvalidRequest);
                }
                let value = read_text_field(field).await?;
                form.rewrite = Some(match value.as_str() {
                    "true" => true,
                    "false" => false,
                    _ => return Err(ApiError::InvalidRequest),
                });
            }
            "client_metadata" => {
                if form.client_metadata.is_some() {
                    return Err(ApiError::InvalidRequest);
                }
                let value = read_text_field(field).await?;
                let metadata: ClientMetadata =
                    serde_json::from_str(&value).map_err(|_| ApiError::InvalidRequest)?;
                if !metadata.validate() {
                    return Err(ApiError::InvalidRequest);
                }
                form.client_metadata = Some(metadata);
            }
            _ => return Err(ApiError::InvalidRequest),
        }
    }
    Ok(form)
}

async fn read_text_field(field: axum::extract::multipart::Field<'_>) -> Result<String, ApiError> {
    let value = field.text().await.map_err(|_| ApiError::InvalidRequest)?;
    if value.chars().count() > 16 * 1024 {
        return Err(ApiError::InvalidRequest);
    }
    Ok(value)
}

fn elapsed_ms(start: Instant) -> u64 {
    start.elapsed().as_millis().try_into().unwrap_or(u64::MAX)
}
