use std::{path::PathBuf, time::Duration};

use axum::{
    http::StatusCode,
    response::{IntoResponse, Response},
    Json,
};
use serde::Serialize;
use thiserror::Error;

use crate::vocabulary::{Problem, VocabularyError};

#[derive(Debug, Error)]
pub enum ConfigError {
    #[error("configuration file does not exist: {0}")]
    FileMissing(PathBuf),
    #[error("failed to read configuration file {path}: {source}")]
    ReadFile {
        path: PathBuf,
        source: std::io::Error,
    },
    #[error("failed to parse configuration file {path}: {source}")]
    ParseFile {
        path: PathBuf,
        source: toml::de::Error,
    },
    #[error("failed to parse environment variable {name}={value}: {message}")]
    EnvParse {
        name: &'static str,
        value: String,
        message: String,
    },
    #[error("invalid configuration: {0}")]
    InvalidValue(String),
}

#[derive(Debug, Error)]
pub enum AppError {
    #[error(transparent)]
    Config(#[from] ConfigError),
    #[error(transparent)]
    History(#[from] HistoryError),
    #[error(transparent)]
    Rewrite(#[from] RewriteError),
    #[error("could not load the speech model: {0}")]
    SpeechModel(String),
}

#[derive(Debug, Error)]
pub enum AudioError {
    #[error("missing audio")]
    MissingAudio,
    #[error("unsupported audio format")]
    UnsupportedFormat,
    #[error("invalid audio")]
    InvalidAudio,
    #[error("no speech detected")]
    NoSpeechDetected,
    #[error("upload too large")]
    UploadTooLarge,
    #[error("ffmpeg binary missing")]
    FfmpegBinaryMissing,
    #[error("audio processing timed out after {0:?}")]
    Timeout(Duration),
    #[error("audio is too long")]
    AudioTooLong,
    #[error("audio processing failed")]
    ProcessingFailed,
    #[error("internal audio error")]
    Internal,
}

#[derive(Debug, Error)]
pub enum TranscriptionError {
    #[error("transcription binary missing")]
    BinaryMissing,
    #[error("model file missing")]
    ModelMissing,
    #[error("transcription timed out after {0:?}")]
    Timeout(Duration),
    #[error("no speech detected")]
    NoSpeechDetected,
    #[error("transcription failed")]
    Failed,
    #[error("invalid language")]
    InvalidLanguage,
}

#[derive(Debug, Error)]
pub enum RewriteError {
    #[error("ollama unavailable")]
    OllamaUnavailable,
    #[error("rewrite model unavailable")]
    ModelUnavailable,
    #[error("rewrite timed out after {0:?}")]
    Timeout(Duration),
    #[error("rewrite failed")]
    Failed,
    #[error("invalid rewrite configuration")]
    InvalidConfig,
}

#[derive(Debug, Error)]
pub enum HistoryError {
    #[error("history disabled")]
    Disabled,
    #[error("history not found")]
    NotFound,
    #[error("history failed")]
    Failed,
}

#[derive(Debug, Error)]
pub enum ApiError {
    #[error("vocabulary error")]
    Vocabulary(VocabularyError),
    #[error("vocabulary request too large")]
    VocabularyBodyTooLarge,
    #[error(transparent)]
    Audio(#[from] AudioError),
    #[error(transparent)]
    Transcription(#[from] TranscriptionError),
    #[error(transparent)]
    Rewrite(#[from] RewriteError),
    #[error(transparent)]
    History(#[from] HistoryError),
    #[error("missing audio")]
    MissingAudio,
    #[error("invalid profile")]
    InvalidProfile,
    #[error("invalid language")]
    InvalidLanguage,
    #[error("invalid id")]
    InvalidId,
    #[error("invalid request")]
    InvalidRequest,
    #[error("ai engine disabled")]
    AiEngineDisabled,
    #[error("internal error")]
    Internal,
}

#[derive(Debug, Serialize)]
pub struct ErrorEnvelope {
    pub error: ErrorBody,
}

#[derive(Debug, Serialize)]
pub struct ErrorBody {
    pub code: &'static str,
    pub message: String,
}

impl From<VocabularyError> for ApiError {
    fn from(value: VocabularyError) -> Self {
        Self::Vocabulary(value)
    }
}

impl ApiError {
    pub fn code_status_message(&self) -> (&'static str, StatusCode, &'static str) {
        match self {
            Self::VocabularyBodyTooLarge => (
                "invalid_request",
                StatusCode::PAYLOAD_TOO_LARGE,
                "Vocabulary request exceeds 64 KiB",
            ),
            Self::Vocabulary(VocabularyError::Unavailable) => (
                "vocabulary_unavailable",
                StatusCode::SERVICE_UNAVAILABLE,
                "Vocabulary storage is unavailable",
            ),
            Self::Vocabulary(VocabularyError::NotFound) => (
                "vocabulary_not_found",
                StatusCode::NOT_FOUND,
                "Vocabulary entry was not found",
            ),
            Self::Vocabulary(
                VocabularyError::Invalid(problem) | VocabularyError::Line(_, problem),
            ) => match problem {
                Problem::NotString => (
                    "invalid_request",
                    StatusCode::BAD_REQUEST,
                    "Each term must be a string",
                ),
                Problem::Empty => (
                    "vocabulary_term_empty",
                    StatusCode::BAD_REQUEST,
                    "Enter a vocabulary term",
                ),
                Problem::TooLong => (
                    "vocabulary_term_too_long",
                    StatusCode::BAD_REQUEST,
                    "A term can contain at most 100 characters",
                ),
                Problem::Invalid => (
                    "vocabulary_term_invalid",
                    StatusCode::BAD_REQUEST,
                    "Remove line breaks and control characters",
                ),
                Problem::Duplicate => (
                    "vocabulary_duplicate",
                    StatusCode::CONFLICT,
                    "This term already exists",
                ),
                Problem::EntryLimit => (
                    "vocabulary_entry_limit",
                    StatusCode::CONFLICT,
                    "Vocabulary can contain at most 200 entries",
                ),
                Problem::CharacterLimit => (
                    "vocabulary_character_limit",
                    StatusCode::CONFLICT,
                    "Vocabulary can contain at most 4000 characters",
                ),
            },
            Self::MissingAudio | Self::Audio(AudioError::MissingAudio) => (
                "missing_audio",
                StatusCode::BAD_REQUEST,
                "Missing audio upload",
            ),
            Self::Audio(AudioError::UnsupportedFormat) => (
                "unsupported_audio_format",
                StatusCode::BAD_REQUEST,
                "Unsupported audio format",
            ),
            Self::Audio(AudioError::InvalidAudio) => (
                "invalid_audio",
                StatusCode::BAD_REQUEST,
                "Invalid audio upload",
            ),
            Self::Audio(AudioError::NoSpeechDetected)
            | Self::Transcription(TranscriptionError::NoSpeechDetected) => (
                "no_speech_detected",
                StatusCode::UNPROCESSABLE_ENTITY,
                "No speech was detected. Check the selected microphone and try again.",
            ),
            Self::Audio(AudioError::UploadTooLarge) => (
                "upload_too_large",
                StatusCode::PAYLOAD_TOO_LARGE,
                "Upload is too large",
            ),
            Self::Audio(AudioError::FfmpegBinaryMissing) => (
                "ffmpeg_binary_missing",
                StatusCode::SERVICE_UNAVAILABLE,
                "FFmpeg binary is not available",
            ),
            Self::Audio(AudioError::Timeout(_)) => (
                "audio_processing_timeout",
                StatusCode::GATEWAY_TIMEOUT,
                "Audio processing timed out",
            ),
            Self::Audio(AudioError::AudioTooLong) => (
                "audio_too_long",
                StatusCode::UNPROCESSABLE_ENTITY,
                "Audio exceeds the configured duration limit",
            ),
            Self::Audio(AudioError::ProcessingFailed) => (
                "audio_processing_failed",
                StatusCode::UNPROCESSABLE_ENTITY,
                "Audio processing failed",
            ),
            Self::Transcription(TranscriptionError::BinaryMissing) => (
                "transcription_binary_missing",
                StatusCode::SERVICE_UNAVAILABLE,
                "Transcription binary is not available",
            ),
            Self::Transcription(TranscriptionError::ModelMissing) => (
                "model_file_missing",
                StatusCode::SERVICE_UNAVAILABLE,
                "Transcription model file is not available",
            ),
            Self::Transcription(TranscriptionError::Timeout(_)) => (
                "transcription_timeout",
                StatusCode::GATEWAY_TIMEOUT,
                "Transcription timed out",
            ),
            Self::Transcription(TranscriptionError::InvalidLanguage) | Self::InvalidLanguage => (
                "invalid_language",
                StatusCode::BAD_REQUEST,
                "Invalid language",
            ),
            Self::Transcription(TranscriptionError::Failed) => (
                "transcription_failed",
                StatusCode::INTERNAL_SERVER_ERROR,
                "Transcription failed",
            ),
            Self::Rewrite(RewriteError::OllamaUnavailable) => (
                "ollama_unavailable",
                StatusCode::SERVICE_UNAVAILABLE,
                "Ollama is unavailable",
            ),
            Self::Rewrite(RewriteError::ModelUnavailable) => (
                "rewrite_model_unavailable",
                StatusCode::SERVICE_UNAVAILABLE,
                "Rewrite model is unavailable",
            ),
            Self::Rewrite(RewriteError::Timeout(_)) => (
                "rewrite_timeout",
                StatusCode::GATEWAY_TIMEOUT,
                "Rewrite timed out",
            ),
            Self::Rewrite(RewriteError::Failed) => (
                "rewrite_failed",
                StatusCode::INTERNAL_SERVER_ERROR,
                "Rewrite failed",
            ),
            Self::Rewrite(RewriteError::InvalidConfig) => (
                "internal_error",
                StatusCode::INTERNAL_SERVER_ERROR,
                "Invalid rewrite configuration",
            ),
            Self::History(HistoryError::Disabled) => (
                "history_disabled",
                StatusCode::SERVICE_UNAVAILABLE,
                "History is disabled",
            ),
            Self::History(HistoryError::NotFound) => (
                "history_not_found",
                StatusCode::NOT_FOUND,
                "History job was not found",
            ),
            Self::History(HistoryError::Failed) => (
                "history_failed",
                StatusCode::INTERNAL_SERVER_ERROR,
                "History operation failed",
            ),
            Self::InvalidProfile => (
                "invalid_profile",
                StatusCode::BAD_REQUEST,
                "Invalid profile",
            ),
            Self::InvalidId => ("invalid_id", StatusCode::BAD_REQUEST, "Invalid id"),
            Self::InvalidRequest => (
                "invalid_request",
                StatusCode::BAD_REQUEST,
                "Invalid request",
            ),
            Self::AiEngineDisabled => (
                "ai_engine_disabled",
                StatusCode::SERVICE_UNAVAILABLE,
                "The local AI engine is disabled. Enable AI cleanup to use this feature.",
            ),
            Self::Audio(AudioError::Internal) | Self::Internal => (
                "internal_error",
                StatusCode::INTERNAL_SERVER_ERROR,
                "Internal error",
            ),
        }
    }
    pub fn error_body(&self) -> (StatusCode, ErrorBody) {
        let (code, status, message) = self.code_status_message();
        let message = match self {
            Self::Vocabulary(VocabularyError::Line(line, _)) => format!("Line {line}: {message}"),
            _ => message.to_string(),
        };
        (status, ErrorBody { code, message })
    }
}

impl IntoResponse for ApiError {
    fn into_response(self) -> Response {
        let (status, error) = self.error_body();
        (status, Json(ErrorEnvelope { error })).into_response()
    }
}

impl From<sqlx::Error> for HistoryError {
    fn from(_: sqlx::Error) -> Self {
        Self::Failed
    }
}

impl From<std::io::Error> for AudioError {
    fn from(_: std::io::Error) -> Self {
        Self::Internal
    }
}
