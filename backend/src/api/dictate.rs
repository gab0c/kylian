use std::{sync::Arc, time::Instant};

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
        CleanupOutcome, ComposeErrorCode, ComposeOutcome, DeliveryStatus, DictationJob,
        DictationMode, HistoryRepository, Timings,
    },
    profiles::Profile,
    transcription::{LiveTranscription, TranscriptionResult},
    AppState,
};

#[derive(Default)]
struct DictateForm {
    audio: Option<UploadedAudio>,
    live: Option<LiveTranscription>,
    params: DictationParams,
}

#[derive(Default)]
pub(crate) struct DictationParams {
    pub mode: Option<String>,
    pub profile: Option<String>,
    pub language: Option<String>,
    pub rewrite: Option<bool>,
    pub model: Option<String>,
    pub client_metadata: Option<ClientMetadata>,
}

pub(crate) struct ValidatedDictation {
    pub mode: DictationMode,
    pub profile: Profile,
    pub language: String,
    pub rewrite: Option<bool>,
    pub model: Option<String>,
    pub client_metadata: Option<ClientMetadata>,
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
    let vocabulary = snapshot_vocabulary(&state).await;
    let mut form = parse_multipart(multipart, &state, &vocabulary).await?;
    let validated = validate_params(&state, form.params)?;
    let upload = form.audio.take().ok_or(ApiError::MissingAudio)?;
    let response = finalize_dictation(
        &state,
        Uuid::new_v4(),
        validated,
        upload,
        form.live.take(),
        &vocabulary,
    )
    .await?;
    Ok(Json(response))
}

/// Marks an AI Compose job as failed if its request is dropped while the text is still being
/// composed, which is what happens when the client goes away. Without this it would stay pending
/// forever. The transcript is kept, so the job can be regenerated.
struct FailIfAbandoned {
    history: Arc<dyn HistoryRepository>,
    job: Option<DictationJob>,
}

impl FailIfAbandoned {
    fn new(history: Arc<dyn HistoryRepository>, mut job: DictationJob) -> Self {
        job.compose = Some(ComposeOutcome::Failed(ComposeErrorCode::ComposeFailed));
        Self {
            history,
            job: Some(job),
        }
    }

    fn finished(mut self) {
        self.job = None;
    }
}

impl Drop for FailIfAbandoned {
    fn drop(&mut self) {
        let Some(job) = self.job.take() else {
            return;
        };
        let history = Arc::clone(&self.history);
        if let Ok(runtime) = tokio::runtime::Handle::try_current() {
            runtime.spawn(async move {
                if history.update_processing(&job).await.is_err() {
                    tracing::warn!("An abandoned AI Compose job is still marked as pending");
                }
            });
        }
    }
}

pub(crate) async fn snapshot_vocabulary(state: &AppState) -> Vec<String> {
    match &state.vocabulary {
        Some(repo) => repo.snapshot().await.unwrap_or_else(|_| {
            tracing::warn!("Vocabulary read failed, continuing without hints");
            Vec::new()
        }),
        None => Vec::new(),
    }
}

pub(crate) fn validate_params(
    state: &AppState,
    mut params: DictationParams,
) -> Result<ValidatedDictation, ApiError> {
    if let Some(metadata) = &params.client_metadata {
        if !metadata.validate() {
            return Err(ApiError::InvalidRequest);
        }
    }
    let mode = parse_mode(params.mode.as_deref())?;
    if let Some(model) = params.model.as_mut() {
        if !validate_ollama_model(model) {
            return Err(ApiError::InvalidRequest);
        }
        *model = model.trim().to_string();
    }
    if mode == DictationMode::AiCompose {
        // Profile selection and the rewrite toggle only make sense for
        // Standard Dictation. AI Compose never uses the active profile.
        if params.profile.is_some() || params.rewrite.is_some() {
            return Err(ApiError::InvalidRequest);
        }
        if !state.config.rewrite.enabled {
            return Err(ApiError::AiEngineDisabled);
        }
    } else if params.model.is_some() {
        return Err(ApiError::InvalidRequest);
    }
    let profile = match mode {
        DictationMode::Standard => {
            let profile_value = params.profile.as_deref().unwrap_or("default");
            Profile::parse(profile_value).map_err(|_| ApiError::InvalidProfile)?
        }
        DictationMode::AiCompose => Profile::Default,
    };
    let language = params
        .language
        .unwrap_or_else(|| state.config.transcription.default_language.clone());
    validate_language(&language).map_err(|_| ApiError::InvalidLanguage)?;
    if !state.transcription.supports_language(&language) {
        return Err(ApiError::InvalidLanguage);
    }
    Ok(ValidatedDictation {
        mode,
        profile,
        language,
        rewrite: params.rewrite,
        model: params.model,
        client_metadata: params.client_metadata,
    })
}

/// Transcribes and processes one recording. `id` is the new job's, which a caller that gives up on
/// this needs to remove the job from history.
pub(crate) async fn finalize_dictation(
    state: &AppState,
    id: Uuid,
    validated: ValidatedDictation,
    upload: UploadedAudio,
    live: Option<LiveTranscription>,
    vocabulary: &[String],
) -> Result<DictateResponse, ApiError> {
    let _permit = state
        .processing_permits
        .acquire()
        .await
        .map_err(|_| ApiError::Internal)?;

    let total_start = Instant::now();
    let transcription_start = Instant::now();
    let live = async {
        match live {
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
                .transcribe(&prepared, &validated.language, vocabulary)
                .await?
        }
    };
    if transcript.raw_text.trim().is_empty() {
        return Err(TranscriptionError::Failed.into());
    }
    let transcription_ms = elapsed_ms(transcription_start);

    let mut job = DictationJob {
        id,
        created_at: Utc::now(),
        mode: validated.mode,
        profile: match validated.mode {
            DictationMode::Standard => validated.profile.id().to_string(),
            DictationMode::AiCompose => String::new(),
        },
        language: validated.language,
        raw_text: transcript.raw_text.clone(),
        final_text: match validated.mode {
            DictationMode::Standard => transcript.raw_text,
            // AI Compose leaves the final output absent until the engine
            // returns a result. The raw request is never a fallback.
            DictationMode::AiCompose => String::new(),
        },
        cleanup: match validated.mode {
            DictationMode::Standard => CleanupOutcome::Pending,
            DictationMode::AiCompose => CleanupOutcome::Skipped,
        },
        compose: match validated.mode {
            DictationMode::Standard => None,
            DictationMode::AiCompose => Some(ComposeOutcome::Pending),
        },
        delivery_status: DeliveryStatus::Pending,
        timings: Timings {
            transcription_ms,
            rewrite_ms: 0,
            total_ms: elapsed_ms(total_start),
        },
        client_name: validated
            .client_metadata
            .as_ref()
            .and_then(|metadata| metadata.name.clone()),
        client_platform: validated
            .client_metadata
            .as_ref()
            .and_then(|metadata| metadata.platform.clone()),
        revision_group_id: id,
        parent_job_id: None,
        version: 1,
    };
    state.history.insert(&job).await?;

    let cleanup_start = Instant::now();
    match validated.mode {
        DictationMode::Standard => {
            let local_text = if validated.rewrite.unwrap_or(true) {
                validated.profile.apply_local(&job.raw_text)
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
            let unfinished = FailIfAbandoned::new(state.history.clone(), job.clone());
            let composed = state
                .rewrite
                .compose_with_model(&job.raw_text, validated.model.as_deref())
                .await;
            unfinished.finished();
            match composed {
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

    Ok(DictateResponse::from(job))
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
                if form.params.mode.is_some() {
                    return Err(ApiError::InvalidRequest);
                }
                form.params.mode = Some(read_text_field(field).await?);
            }
            "profile" => {
                if form.params.profile.is_some() {
                    return Err(ApiError::InvalidRequest);
                }
                form.params.profile = Some(read_text_field(field).await?);
            }
            "language" => {
                if form.params.language.is_some() {
                    return Err(ApiError::InvalidRequest);
                }
                form.params.language = Some(read_text_field(field).await?);
            }
            "rewrite" => {
                if form.params.rewrite.is_some() {
                    return Err(ApiError::InvalidRequest);
                }
                let value = read_text_field(field).await?;
                form.params.rewrite = Some(match value.as_str() {
                    "true" => true,
                    "false" => false,
                    _ => return Err(ApiError::InvalidRequest),
                });
            }
            "model" => {
                if form.params.model.is_some() {
                    return Err(ApiError::InvalidRequest);
                }
                form.params.model = Some(read_text_field(field).await?);
            }
            "client_metadata" => {
                if form.params.client_metadata.is_some() {
                    return Err(ApiError::InvalidRequest);
                }
                let value = read_text_field(field).await?;
                let metadata: ClientMetadata =
                    serde_json::from_str(&value).map_err(|_| ApiError::InvalidRequest)?;
                if !metadata.validate() {
                    return Err(ApiError::InvalidRequest);
                }
                form.params.client_metadata = Some(metadata);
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
