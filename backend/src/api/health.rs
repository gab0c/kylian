use std::path::Path;

use axum::{extract::State, Json};
use serde::Serialize;

use crate::AppState;

#[derive(Debug, Serialize)]
pub struct HealthResponse {
    pub status: &'static str,
    pub components: HealthComponents,
}

#[derive(Debug, Serialize)]
pub struct HealthComponents {
    pub ffmpeg: ComponentState,
    pub whisper: ComponentState,
    pub model: ComponentState,
    pub ollama: ComponentState,
    pub history: ComponentState,
}

#[derive(Clone, Copy, Debug, Eq, PartialEq, Serialize)]
#[serde(rename_all = "lowercase")]
pub enum ComponentState {
    Ready,
    Unavailable,
    Disabled,
}

pub async fn health(State(state): State<AppState>) -> Json<HealthResponse> {
    let ffmpeg = if which::which(&state.config.audio.ffmpeg_binary_path).is_ok() {
        ComponentState::Ready
    } else {
        ComponentState::Unavailable
    };
    let whisper = if which::which(&state.config.transcription.binary_path).is_ok() {
        ComponentState::Ready
    } else {
        ComponentState::Unavailable
    };
    let model = if !state.config.transcription.model_path.is_empty()
        && Path::new(&state.config.transcription.model_path).is_file()
    {
        ComponentState::Ready
    } else {
        ComponentState::Unavailable
    };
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

    let components = HealthComponents {
        ffmpeg,
        whisper,
        model,
        ollama,
        history,
    };
    let status = if [ffmpeg, whisper, model, ollama, history]
        .into_iter()
        .all(|component| component != ComponentState::Unavailable)
    {
        "ok"
    } else {
        "degraded"
    };
    Json(HealthResponse { status, components })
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
