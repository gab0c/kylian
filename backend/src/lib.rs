pub mod api;
pub mod audio;
pub mod cleanup;
pub mod config;
pub mod errors;
pub mod history;
pub mod profiles;
pub mod rewrite;
pub mod transcription;
pub mod vocabulary;

use std::{sync::Arc, time::Instant};

use api::routes;
use audio::{AudioProcessor, FfmpegAudioProcessor};
use axum::Router;
use config::{AppConfig, MULTIPART_BODY_OVERHEAD_BYTES, PARAKEET_ENGINE};
use history::{HistoryRepository, SqliteHistoryRepository};
use rewrite::{OllamaRewriteEngine, RewriteEngine};
use tokio::sync::Semaphore;
use tower_http::trace::TraceLayer;
use transcription::{
    ParakeetCliTranscriptionEngine, ParakeetTranscriptionEngine, TranscriptionEngine,
    WhisperCliTranscriptionEngine,
};
use vocabulary::{SqliteVocabularyRepository, VocabularyError, VocabularyRepository};

#[derive(Clone)]
pub struct AppState {
    pub config: Arc<AppConfig>,
    pub audio: Arc<dyn AudioProcessor>,
    pub transcription: Arc<dyn TranscriptionEngine>,
    pub rewrite: Arc<dyn RewriteEngine>,
    pub vocabulary: Option<Arc<dyn VocabularyRepository>>,
    pub history: Arc<dyn HistoryRepository>,
    pub processing_permits: Arc<Semaphore>,
    pub started_at: Instant,
}

impl AppState {
    pub fn vocabulary(&self) -> Result<&dyn VocabularyRepository, VocabularyError> {
        self.vocabulary
            .as_deref()
            .ok_or(VocabularyError::Unavailable)
    }

    pub async fn production(mut config: AppConfig) -> Result<Self, errors::AppError> {
        config.validate()?;
        let config = Arc::new(config);
        let storage = match SqliteHistoryRepository::connect(&config.history.database_path).await {
            Ok(db) => Some(db),
            Err(err) if config.history.enabled => return Err(err.into()),
            Err(_) => {
                tracing::warn!("Vocabulary storage is unavailable");
                None
            }
        };
        let vocabulary = storage.as_ref().map(|db| {
            Arc::new(SqliteVocabularyRepository::new(db.pool())) as Arc<dyn VocabularyRepository>
        });
        let history: Arc<dyn HistoryRepository> = match storage {
            Some(db) if config.history.enabled => Arc::new(db),
            _ => Arc::new(history::DisabledHistoryRepository),
        };

        let settings = config.transcription.clone();
        let transcription: Arc<dyn TranscriptionEngine> = if settings.runs_parakeet_in_process() {
            let engine =
                tokio::task::spawn_blocking(move || ParakeetTranscriptionEngine::load(&settings))
                    .await
                    .map_err(|_| errors::AppError::SpeechModel("loading stopped".into()))??;
            Arc::new(engine)
        } else if settings.engine == PARAKEET_ENGINE {
            Arc::new(ParakeetCliTranscriptionEngine::new(settings))
        } else {
            Arc::new(WhisperCliTranscriptionEngine::new(settings))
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
            started_at: Instant::now(),
            vocabulary,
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
