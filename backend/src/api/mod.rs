pub mod dictate;
pub mod health;
pub mod history;
pub mod models;
pub mod node;
pub mod profiles;

use axum::{
    routing::{get, post, put},
    Router,
};

use crate::AppState;

pub fn routes() -> Router<AppState> {
    Router::new()
        .route("/health", get(health::health))
        .route("/v1/dictate", post(dictate::dictate))
        .route("/v1/transcribe", post(node::transcribe))
        .route("/v1/stream", get(node::stream))
        .route("/v1/profiles", get(profiles::list_profiles))
        .route("/v1/history", get(history::list_history))
        .route(
            "/v1/history/:id",
            get(history::get_history).delete(history::delete_history),
        )
        .route("/v1/history/:id/delivery", put(history::update_delivery))
        .route(
            "/v1/history/:id/regenerate",
            post(history::regenerate_history),
        )
}
