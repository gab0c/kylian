pub mod api;
pub mod audio;
pub mod config;
pub mod errors;
pub mod history;
pub mod profiles;
pub mod rewrite;
pub mod transcription;

use std::sync::Arc;

use api::routes;
use audio::{AudioProcessor, FfmpegAudioProcessor};
use axum::Router;
use config::{AppConfig, MULTIPART_BODY_OVERHEAD_BYTES};
use history::{HistoryRepository, SqliteHistoryRepository};
use rewrite::{OllamaRewriteEngine, RewriteEngine};
use tokio::sync::Semaphore;
use tower_http::trace::TraceLayer;
use transcription::{
    ParakeetCliTranscriptionEngine, TranscriptionEngine, WhisperCliTranscriptionEngine,
};

#[derive(Clone)]
pub struct AppState {
    pub config: Arc<AppConfig>,
    pub audio: Arc<dyn AudioProcessor>,
    pub transcription: Arc<dyn TranscriptionEngine>,
    pub rewrite: Arc<dyn RewriteEngine>,
    pub history: Arc<dyn HistoryRepository>,
    pub processing_permits: Arc<Semaphore>,
}

impl AppState {
    pub async fn production(mut config: AppConfig) -> Result<Self, errors::AppError> {
        config.validate()?;
        let config = Arc::new(config);
        let history: Arc<dyn HistoryRepository> = if config.history.enabled {
            Arc::new(SqliteHistoryRepository::connect(&config.history.database_path).await?)
        } else {
            Arc::new(history::DisabledHistoryRepository)
        };

        let transcription: Arc<dyn TranscriptionEngine> = match config.transcription.engine.as_str()
        {
            "parakeet" => Arc::new(ParakeetCliTranscriptionEngine::new(
                config.transcription.clone(),
            )),
            _ => Arc::new(WhisperCliTranscriptionEngine::new(
                config.transcription.clone(),
            )),
        };

        Ok(Self {
            audio: Arc::new(FfmpegAudioProcessor::new(
                config.audio.clone(),
                config.server.clone(),
            )),
            transcription,
            rewrite: Arc::new(OllamaRewriteEngine::new(config.rewrite.clone())?),
            processing_permits: Arc::new(Semaphore::new(config.server.max_concurrent_jobs)),
            config,
            history,
        })
    }
}

pub fn build_router(state: AppState) -> Router {
    let max_body = state
        .config
        .server
        .max_upload_bytes
        .saturating_add(MULTIPART_BODY_OVERHEAD_BYTES);
    let max_body = usize::try_from(max_body).unwrap_or(usize::MAX);
    routes()
        .layer(axum::extract::DefaultBodyLimit::max(max_body))
        .layer(TraceLayer::new_for_http())
        .with_state(state)
}
