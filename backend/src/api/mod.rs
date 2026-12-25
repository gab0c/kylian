pub mod dictate;
pub mod dictate_stream;
pub mod health;
pub mod history;
pub mod models;
pub mod node;
pub mod profiles;
mod vocabulary;

use axum::{
    routing::{get, post, put},
    Router,
};

use crate::AppState;

pub fn routes() -> Router<AppState> {
    Router::new()
        .merge(vocabulary::routes())
        .route("/health", get(health::health))
        .route("/v1/dictate", post(dictate::dictate))
        .route("/v1/transcribe", post(node::transcribe))
        .route("/v1/stream", get(node::stream))
        .route("/v1/compose", post(node::compose))
        .route("/v1/dictate/stream", get(dictate_stream::dictate_stream))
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
