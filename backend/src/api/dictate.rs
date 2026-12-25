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
    audio::{extension_for_content_type, is_supported_content_type, UploadedAudio, WavStream},
    config::{validate_language, validate_ollama_model},
    errors::{ApiError, AudioError, HistoryError, TranscriptionError},
    history::{
        CleanupOutcome, ComposeOutcome, DeliveryStatus, DictationJob, DictationMode, Timings,
    },
    profiles::Profile,
    transcription::{LiveTranscription, TranscriptionResult},
    AppState,
};

#[derive(Default)]
struct DictateForm {
    audio: Option<UploadedAudio>,
    live: Option<LiveTranscription>,
    mode: Option<String>,
    profile: Option<String>,
    language: Option<String>,
    rewrite: Option<bool>,
    model: Option<String>,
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
    // One snapshot for the whole request, so a change applies from the next dictation.
    let vocabulary = match &state.vocabulary {
        Some(repo) => repo.snapshot().await.unwrap_or_else(|_| {
            tracing::warn!("Vocabulary read failed, continuing without hints");
            Vec::new()
        }),
        None => Vec::new(),
    };
    let mut form = parse_multipart(multipart, &state, &vocabulary).await?;
    let mode = parse_mode(form.mode.as_deref())?;
    if let Some(model) = form.model.as_mut() {
        if !validate_ollama_model(model) {
            return Err(ApiError::InvalidRequest);
        }
        *model = model.trim().to_string();
    }
    if mode == DictationMode::AiCompose {
        // Profile selection and the rewrite toggle only make sense for
        // Standard Dictation. AI Compose never uses the active profile.
        if form.profile.is_some() || form.rewrite.is_some() {
            return Err(ApiError::InvalidRequest);
        }
        if !state.config.rewrite.enabled {
            return Err(ApiError::AiEngineDisabled);
        }
    } else if form.model.is_some() {
        return Err(ApiError::InvalidRequest);
    }
    let upload = form.audio.take().ok_or(ApiError::MissingAudio)?;
    let profile = match mode {
        DictationMode::Standard => {
            let profile_value = form.profile.as_deref().unwrap_or("default");
            Profile::parse(profile_value).map_err(|_| ApiError::InvalidProfile)?
        }
        DictationMode::AiCompose => Profile::Default,
    };
    let language = form
        .language
        .unwrap_or_else(|| state.config.transcription.default_language.clone());
    validate_language(&language).map_err(|_| ApiError::InvalidLanguage)?;
    if !state.transcription.supports_language(&language) {
        return Err(ApiError::InvalidLanguage);
    }

    let _permit = state
        .processing_permits
        .acquire()
        .await
        .map_err(|_| ApiError::Internal)?;

    let total_start = Instant::now();
    let transcription_start = Instant::now();
    let live = async {
        match form.live.take() {
            Some(live) => Ok(live.finish().await.ok()),
            None => Ok(None),
        }
    };
    // A recording that fails validation also stops its live transcription.
    let (prepared, live_text) = tokio::try_join!(state.audio.prepare(upload), live)?;
    let transcript = match live_text {
        Some(raw_text) => TranscriptionResult { raw_text },
        None => {
            state
                .transcription
                .transcribe(&prepared, &language, &vocabulary)
                .await?
        }
    };
    if transcript.raw_text.trim().is_empty() {
        return Err(TranscriptionError::Failed.into());
    }
    let transcription_ms = elapsed_ms(transcription_start);

    let id = Uuid::new_v4();
    let mut job = DictationJob {
        id,
        created_at: Utc::now(),
        mode,
        profile: match mode {
            DictationMode::Standard => profile.id().to_string(),
            DictationMode::AiCompose => String::new(),
        },
        language: language.clone(),
        raw_text: transcript.raw_text.clone(),
        final_text: match mode {
            DictationMode::Standard => transcript.raw_text,
            // AI Compose leaves the final output absent until the engine
            // returns a result. The raw request is never a fallback.
            DictationMode::AiCompose => String::new(),
        },
        cleanup: match mode {
            DictationMode::Standard => CleanupOutcome::Pending,
            DictationMode::AiCompose => CleanupOutcome::Skipped,
        },
        compose: match mode {
            DictationMode::Standard => None,
            DictationMode::AiCompose => Some(ComposeOutcome::Pending),
        },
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
        revision_group_id: id,
        parent_job_id: None,
        version: 1,
    };
    state.history.insert(&job).await?;

    let cleanup_start = Instant::now();
    match mode {
        DictationMode::Standard => {
            let local_text = if form.rewrite.unwrap_or(true) {
                profile.apply_local(&job.raw_text)
            } else {
                job.raw_text.clone()
            };
            if local_text == job.raw_text {
                job.cleanup = CleanupOutcome::Skipped;
            } else {
                job.final_text = local_text;
                job.cleanup = CleanupOutcome::Applied;
            }
            job.timings.rewrite_ms = elapsed_ms(cleanup_start);
        }
        DictationMode::AiCompose => {
            match state
                .rewrite
                .compose_with_model(&job.raw_text, form.model.as_deref())
                .await
            {
                Ok(composed) => {
                    job.final_text = composed;
                    job.compose = Some(ComposeOutcome::Applied);
                }
                Err(error) => {
                    job.compose = Some(ComposeOutcome::Failed((&error).into()));
                }
            }
            job.timings.rewrite_ms = elapsed_ms(cleanup_start);
        }
    }
    job.timings.total_ms = elapsed_ms(total_start);

    if !state.history.update_processing(&job).await? {
        return Err(HistoryError::NotFound.into());
    }

    Ok(Json(DictateResponse::from(job)))
}

fn parse_mode(value: Option<&str>) -> Result<DictationMode, ApiError> {
    match value {
        None | Some("standard") => Ok(DictationMode::Standard),
        Some("ai_compose") => Ok(DictationMode::AiCompose),
        Some(_) => Err(ApiError::InvalidRequest),
    }
}

async fn parse_multipart(
    mut multipart: Multipart,
    state: &AppState,
    vocabulary: &[String],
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
                let mut wav = Some(WavStream::default());
                let mut live_samples = 0_u64;
                let max_samples = state.config.server.max_audio_duration_seconds * 16_000;
                let mut size_bytes = 0_u64;
                while let Some(chunk) = field.chunk().await.map_err(|_| ApiError::InvalidRequest)? {
                    size_bytes += chunk.len() as u64;
                    if size_bytes > state.config.server.max_upload_bytes {
                        return Err(AudioError::UploadTooLarge.into());
                    }
                    file.write_all(&chunk)
                        .await
                        .map_err(|_| ApiError::Internal)?;
                    match wav.as_mut().map(|wav| wav.read(&chunk)) {
                        Some(Ok(samples)) if !samples.is_empty() => {
                            live_samples += samples.len() as u64;
                            // Too long to be accepted, so there is no point in going on.
                            if live_samples > max_samples {
                                form.live = None;
                                wav = None;
                                continue;
                            }
                            if form.live.is_none() {
                                form.live = state.transcription.start_live(vocabulary);
                            }
                            match &form.live {
                                Some(live) => live.push(samples),
                                None => wav = None,
                            }
                        }
                        Some(Err(_)) => wav = None,
                        _ => {}
                    }
                }
                // The rest can be transcribed while this request waits for its turn.
                if let Some(live) = form.live.as_mut() {
                    live.end_audio();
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
            "mode" => {
                if form.mode.is_some() {
                    return Err(ApiError::InvalidRequest);
                }
                form.mode = Some(read_text_field(field).await?);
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
            "model" => {
                if form.model.is_some() {
                    return Err(ApiError::InvalidRequest);
                }
                form.model = Some(read_text_field(field).await?);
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
