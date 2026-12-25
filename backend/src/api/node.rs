//! Transcription and AI Compose for clients that own their own history, such as
//! the iOS keyboard. Nothing sent here is stored.
//!
//! The wire format matches LocalWhisper's server, so its app works too.

use std::time::{Duration, Instant};

use axum::{
    extract::{
        multipart::MultipartRejection,
        rejection::JsonRejection,
        ws::{Message, WebSocket, WebSocketUpgrade},
        Multipart, State,
    },
    http::StatusCode,
    response::Response,
    Json,
};
use serde::{Deserialize, Serialize};

use crate::{
    audio::pcm::{self, BYTES_PER_SECOND, SAMPLE_RATE},
    cleanup::{clean, CleanupOptions, DictionaryEntry, Style},
    errors::{ApiError, AudioError, TranscriptionError},
    AppState,
};

const MAX_DICTIONARY_ENTRIES: usize = 500;
const MAX_DICTIONARY_TEXT_CHARS: usize = 500;
const MAX_FIELD_BYTES: usize = 256 * 1024;
const MAX_CONTEXT_CHARS: usize = 1_000;
const MAX_REQUEST_CHARS: usize = 20_000;
const MAX_MESSAGE_BYTES: usize = 1024 * 1024;
/// Recording clients send audio constantly, so silence means they are gone.
const STREAM_IDLE_TIMEOUT: Duration = Duration::from_secs(60);

#[derive(Debug, Serialize)]
pub struct TranscribeResponse {
    pub text: String,
    pub raw_text: String,
    pub duration_seconds: f64,
    pub inference_ms: f64,
    pub total_ms: f64,
    pub model: String,
    pub mode: &'static str,
}

#[derive(Debug, Deserialize)]
#[serde(deny_unknown_fields)]
pub struct ComposeRequest {
    text: String,
}

#[derive(Debug, Serialize)]
pub struct ComposeResponse {
    pub text: String,
    pub model: String,
    pub total_ms: f64,
}

#[derive(Debug, Deserialize)]
#[serde(tag = "type", rename_all = "snake_case")]
enum ClientEvent {
    Start(StreamSettings),
    Stop,
    Cancel,
    Ping,
}

#[derive(Debug, Deserialize)]
struct StreamSettings {
    #[serde(default)]
    mode: String,
    #[serde(default)]
    context: Option<String>,
    #[serde(default)]
    dictionary: Vec<DictionaryEntry>,
    #[serde(default = "enabled")]
    smart_spacing: bool,
    #[serde(default = "default_sample_rate")]
    sample_rate: u32,
}

#[derive(Debug, Serialize)]
#[serde(tag = "type", rename_all = "snake_case")]
enum ServerEvent {
    Ready { model: String },
    Pong,
    Cancelled,
    Final(TranscribeResponse),
    Error { code: &'static str, message: String },
}

fn enabled() -> bool {
    true
}

fn default_sample_rate() -> u32 {
    SAMPLE_RATE
}

/// `POST /v1/transcribe`: one 16 kHz mono 16-bit WAV in, cleaned text out.
pub async fn transcribe(
    State(state): State<AppState>,
    multipart: Result<Multipart, MultipartRejection>,
) -> Result<Json<TranscribeResponse>, ApiError> {
    let started = Instant::now();
    let mut multipart = multipart.map_err(|rejection| field_error(rejection.status()))?;
    let mut wav = None;
    let mut options = CleanupOptions {
        smart_spacing: true,
        ..CleanupOptions::default()
    };
    while let Some(field) = multipart
        .next_field()
        .await
        .map_err(|error| field_error(error.status()))?
    {
        let name = field.name().unwrap_or_default().to_string();
        let bytes = field
            .bytes()
            .await
            .map_err(|error| field_error(error.status()))?;
        if name == "file" {
            if bytes.len() as u64 > state.config.server.max_upload_bytes {
                return Err(AudioError::UploadTooLarge.into());
            }
            wav = Some(bytes);
            continue;
        }
        if bytes.len() > MAX_FIELD_BYTES {
            return Err(ApiError::InvalidRequest);
        }
        let value = std::str::from_utf8(&bytes).map_err(|_| ApiError::InvalidRequest)?;
        match name.as_str() {
            "mode" => options.style = Style::parse(value),
            "context" => options.context_before = Some(nearest_context(value)),
            "smart_spacing" => options.smart_spacing = value != "false",
            "dictionary" => {
                options.dictionary =
                    serde_json::from_str(value).map_err(|_| ApiError::InvalidRequest)?;
                validate_dictionary(&options.dictionary)?;
            }
            _ => return Err(ApiError::InvalidRequest),
        }
    }
    let samples = pcm::from_wav(&wav.ok_or(ApiError::MissingAudio)?)?;
    run(&state, samples, &options, started).await.map(Json)
}

/// `POST /v1/compose`: what the user asked for in, finished text out. Clients that
/// transcribe elsewhere, or on the device, use this for the writing alone.
pub async fn compose(
    State(state): State<AppState>,
    request: Result<Json<ComposeRequest>, JsonRejection>,
) -> Result<Json<ComposeResponse>, ApiError> {
    let started = Instant::now();
    let Json(request) = request.map_err(|_| ApiError::InvalidRequest)?;
    let text = request.text.trim();
    if text.is_empty() || text.chars().count() > MAX_REQUEST_CHARS {
        return Err(ApiError::InvalidRequest);
    }
    if !state.config.rewrite.enabled {
        return Err(ApiError::AiEngineDisabled);
    }
    let text = state.rewrite.compose(text).await?;
    let total_ms = milliseconds(started);
    tracing::info!(total_ms, "composed");
    Ok(Json(ComposeResponse {
        text,
        model: state.config.rewrite.model.clone(),
        total_ms,
    }))
}

/// `GET /v1/stream`: audio arrives over a WebSocket while the user is still
/// speaking, so there is nothing left to upload when they stop.
pub async fn stream(State(state): State<AppState>, upgrade: WebSocketUpgrade) -> Response {
    upgrade
        .max_message_size(MAX_MESSAGE_BYTES)
        .on_upgrade(move |socket| async move {
            let mut socket = socket;
            let last = match receive(&state, &mut socket).await {
                Ok(Some(event)) => event,
                Ok(None) => return,
                Err(error) => {
                    let (code, _, message) = error.code_status_message();
                    ServerEvent::Error {
                        code,
                        message: message.to_string(),
                    }
                }
            };
            if send(&mut socket, &last).await {
                let _ = socket.send(Message::Close(None)).await;
            }
        })
}

/// Runs one recording. Returns the last event to send, or nothing if the
/// client went away.
async fn receive(
    state: &AppState,
    socket: &mut WebSocket,
) -> Result<Option<ServerEvent>, ApiError> {
    let max_bytes = state
        .config
        .server
        .max_audio_duration_seconds
        .saturating_mul(BYTES_PER_SECOND);
    let mut audio: Vec<u8> = Vec::new();
    let mut options = None;

    loop {
        let message = match tokio::time::timeout(STREAM_IDLE_TIMEOUT, socket.recv()).await {
            Ok(Some(Ok(message))) => message,
            Ok(Some(Err(_)) | None) | Err(_) => return Ok(None),
        };
        let event = match message {
            Message::Binary(chunk) => {
                if options.is_none() {
                    return Err(ApiError::InvalidRequest);
                }
                if (audio.len() + chunk.len()) as u64 > max_bytes {
                    return Err(AudioError::AudioTooLong.into());
                }
                audio.extend_from_slice(&chunk);
                continue;
            }
            Message::Text(text) => {
                serde_json::from_str(&text).map_err(|_| ApiError::InvalidRequest)?
            }
            Message::Close(_) => return Ok(None),
            Message::Ping(_) | Message::Pong(_) => continue,
        };
        let reply = match event {
            ClientEvent::Start(settings) => {
                if settings.sample_rate != SAMPLE_RATE {
                    return Err(AudioError::UnsupportedFormat.into());
                }
                validate_dictionary(&settings.dictionary)?;
                audio.clear();
                options = Some(CleanupOptions {
                    style: Style::parse(&settings.mode),
                    dictionary: settings.dictionary,
                    context_before: settings.context.as_deref().map(nearest_context),
                    smart_spacing: settings.smart_spacing,
                });
                ServerEvent::Ready {
                    model: state.transcription.model_name(),
                }
            }
            ClientEvent::Ping => ServerEvent::Pong,
            ClientEvent::Cancel => return Ok(Some(ServerEvent::Cancelled)),
            ClientEvent::Stop => {
                let options = options.ok_or(ApiError::InvalidRequest)?;
                let samples = pcm::from_s16le(&audio);
                drop(audio);
                return run(state, samples, &options, Instant::now())
                    .await
                    .map(|response| Some(ServerEvent::Final(response)));
            }
        };
        if !send(socket, &reply).await {
            return Ok(None);
        }
    }
}

async fn send(socket: &mut WebSocket, event: &ServerEvent) -> bool {
    match serde_json::to_string(event) {
        Ok(text) => socket.send(Message::Text(text)).await.is_ok(),
        Err(_) => false,
    }
}

async fn run(
    state: &AppState,
    samples: Vec<f32>,
    options: &CleanupOptions,
    started: Instant,
) -> Result<TranscribeResponse, ApiError> {
    let duration_seconds = samples.len() as f64 / f64::from(SAMPLE_RATE);
    if duration_seconds > state.config.server.max_audio_duration_seconds as f64 {
        return Err(AudioError::AudioTooLong.into());
    }

    // Empty text, not an error: the keyboard simply has nothing to insert.
    let (raw_text, inference_ms) = if pcm::is_silent(&samples) {
        (String::new(), 0.0)
    } else {
        let _permit = state
            .processing_permits
            .acquire()
            .await
            .map_err(|_| ApiError::Internal)?;
        let inference = Instant::now();
        let raw_text = match state
            .transcription
            .transcribe_samples(samples, &state.config.transcription.default_language)
            .await
        {
            Ok(result) => result.raw_text,
            Err(TranscriptionError::NoSpeechDetected) => String::new(),
            Err(error) => return Err(error.into()),
        };
        (raw_text, milliseconds(inference))
    };
    let text = clean(&raw_text, options);
    let total_ms = milliseconds(started);
    tracing::info!(duration_seconds, inference_ms, total_ms, "transcribed");

    Ok(TranscribeResponse {
        text,
        raw_text,
        duration_seconds,
        inference_ms,
        total_ms,
        model: state.transcription.model_name(),
        mode: options.style.id(),
    })
}

fn validate_dictionary(entries: &[DictionaryEntry]) -> Result<(), ApiError> {
    let fits = |text: &str| text.chars().count() <= MAX_DICTIONARY_TEXT_CHARS;
    if entries.len() <= MAX_DICTIONARY_ENTRIES
        && entries
            .iter()
            .all(|entry| fits(&entry.spoken) && fits(&entry.replacement))
    {
        Ok(())
    } else {
        Err(ApiError::InvalidRequest)
    }
}

/// Only the text next to the cursor affects cleanup.
fn nearest_context(text: &str) -> String {
    let skip = text.chars().count().saturating_sub(MAX_CONTEXT_CHARS);
    text.chars().skip(skip).collect()
}

fn field_error(status: StatusCode) -> ApiError {
    if status == StatusCode::PAYLOAD_TOO_LARGE {
        AudioError::UploadTooLarge.into()
    } else {
        ApiError::InvalidRequest
    }
}

fn milliseconds(since: Instant) -> f64 {
    since.elapsed().as_secs_f64() * 1000.0
}
