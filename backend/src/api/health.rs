use axum::{extract::State, Json};
use serde::Serialize;

use crate::{
    audio::pcm::SAMPLE_RATE, config::PARAKEET_ENGINE, transcription::whisper_cli::supports_prompt,
    AppState,
};

#[derive(Debug, Serialize)]
pub struct HealthResponse {
    pub status: &'static str,
    /// Whether this node can transcribe right now, regardless of optional parts.
    pub ready: bool,
    pub model: String,
    pub sample_rate: u32,
    pub device: &'static str,
    pub auth_required: bool,
    pub uptime_seconds: f64,
    pub components: HealthComponents,
}

#[derive(Debug, Serialize)]
pub struct HealthComponents {
    pub ffmpeg: ComponentState,
    pub whisper: ComponentState,
    pub model: ComponentState,
    pub ollama: ComponentState,
    pub history: ComponentState,
    pub vocabulary: ComponentState,
    pub vocabulary_hinting: ComponentState,
}

#[derive(Clone, Copy, Debug, Eq, PartialEq, Serialize)]
#[serde(rename_all = "lowercase")]
pub enum ComponentState {
    Ready,
    Unavailable,
    Disabled,
}

pub async fn health(State(state): State<AppState>) -> Json<HealthResponse> {
    let audio_binary = state.config.audio.ffmpeg_binary_path.clone();
    let transcription_binary = state.config.transcription.binary_path.clone();
    let model_path = state.config.transcription.model_path.clone();
    let (ffmpeg, whisper, model) = tokio::task::spawn_blocking(move || {
        (
            component_for_available_binary(&audio_binary),
            component_for_available_binary(&transcription_binary),
            component_for_available_model(&model_path),
        )
    })
    .await
    .unwrap_or((
        ComponentState::Unavailable,
        ComponentState::Unavailable,
        ComponentState::Unavailable,
    ));
    // A model in this process is loaded before the server accepts requests, so
    // there is no binary or model file to look for.
    let in_process = state.config.transcription.runs_parakeet_in_process();
    let (whisper, model) = if in_process {
        (ComponentState::Disabled, ComponentState::Ready)
    } else {
        (whisper, model)
    };
    let ready = in_process || (whisper == ComponentState::Ready && model == ComponentState::Ready);
    let ollama = if state.config.rewrite.enabled {
        check_ollama(&state.config.rewrite.base_url).await
    } else {
        ComponentState::Disabled
    };
    let history = if state.config.history.enabled {
        match state.history.health().await {
            Ok(()) => ComponentState::Ready,
            Err(_) => ComponentState::Unavailable,
        }
    } else {
        ComponentState::Disabled
    };

    let vocabulary = match &state.vocabulary {
        Some(repo) if repo.snapshot().await.is_ok() => ComponentState::Ready,
        _ => ComponentState::Unavailable,
    };
    let config = &state.config.transcription;
    let vocabulary_hinting = if in_process
        || (whisper == ComponentState::Ready
            && (config.engine == PARAKEET_ENGINE || supports_prompt(&config.binary_path).await))
    {
        ComponentState::Ready
    } else {
        ComponentState::Unavailable
    };
    let components = HealthComponents {
        ffmpeg,
        whisper,
        model,
        ollama,
        history,
        vocabulary,
        vocabulary_hinting,
    };
    // Dictation works without a vocabulary, so it does not count as degraded.
    let status = if [ffmpeg, whisper, model, ollama, history]
        .into_iter()
        .all(|component| component != ComponentState::Unavailable)
    {
        "ok"
    } else {
        "degraded"
    };
    Json(HealthResponse {
        status,
        ready,
        model: state.transcription.model_name(),
        sample_rate: SAMPLE_RATE,
        device: std::env::consts::OS,
        auth_required: false,
        uptime_seconds: state.started_at.elapsed().as_secs_f64(),
        components,
    })
}

fn component_for_available_binary(binary: &str) -> ComponentState {
    if which::which(binary).is_ok() {
        ComponentState::Ready
    } else {
        ComponentState::Unavailable
    }
}

fn component_for_available_model(model_path: &str) -> ComponentState {
    if !model_path.is_empty() && std::path::Path::new(model_path).is_file() {
        ComponentState::Ready
    } else {
        ComponentState::Unavailable
    }
}

async fn check_ollama(base_url: &str) -> ComponentState {
    let client = match reqwest::Client::builder()
        .redirect(reqwest::redirect::Policy::none())
        .timeout(std::time::Duration::from_secs(2))
        .build()
    {
        Ok(client) => client,
        Err(_) => return ComponentState::Unavailable,
    };
    let url = format!("{}/api/tags", base_url.trim_end_matches('/'));
    match client.get(url).send().await {
        Ok(response) if response.status().is_success() => ComponentState::Ready,
        _ => ComponentState::Unavailable,
    }
}
