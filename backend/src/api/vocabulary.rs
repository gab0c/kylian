use axum::{
    extract::{
        rejection::{JsonRejection, PathRejection},
        DefaultBodyLimit, Path, State,
    },
    http::StatusCode,
    routing::{get, post},
    Json, Router,
};
use serde::{Deserialize, Serialize};
use uuid::Uuid;

use crate::{
    errors::ApiError,
    vocabulary::{Entries, Problem, Single, Usage, VocabularyError},
    AppState,
};

pub fn routes() -> Router<AppState> {
    Router::new()
        .route("/v1/vocabulary", get(list).post(create).delete(clear))
        .route("/v1/vocabulary/batch", post(batch))
        .route("/v1/vocabulary/:id", get(one).put(update).delete(delete))
        // Enough for all 4,000 scalars even as JSON surrogate-pair escapes.
        .layer(DefaultBodyLimit::max(64 * 1024))
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct Term {
    term: String,
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct Batch {
    terms: Vec<BatchTerm>,
}

// Retain the array position even when a client submits a non-string value.
#[derive(Deserialize)]
#[serde(untagged)]
enum BatchTerm {
    Text(String),
    Invalid(serde::de::IgnoredAny),
}

#[derive(Serialize)]
struct Deleted {
    usage: Usage,
}

type Id = Result<Path<Uuid>, PathRejection>;
type Body<T> = Result<Json<T>, JsonRejection>;

fn parse<T>(payload: Body<T>) -> Result<T, ApiError> {
    payload.map(|Json(body)| body).map_err(|rejection| {
        if rejection.status() == StatusCode::PAYLOAD_TOO_LARGE {
            ApiError::VocabularyBodyTooLarge
        } else {
            ApiError::InvalidRequest
        }
    })
}

async fn list(State(state): State<AppState>) -> Result<Json<Entries>, ApiError> {
    Ok(Json(state.vocabulary()?.list().await?))
}

async fn one(State(state): State<AppState>, path: Id) -> Result<Json<Single>, ApiError> {
    let Path(id) = path.map_err(|_| ApiError::InvalidId)?;
    Ok(Json(state.vocabulary()?.get(id).await?))
}

async fn create(State(state): State<AppState>, body: Body<Term>) -> Result<Json<Single>, ApiError> {
    Ok(Json(state.vocabulary()?.add(&parse(body)?.term).await?))
}

async fn batch(
    State(state): State<AppState>,
    body: Body<Batch>,
) -> Result<Json<Entries>, ApiError> {
    let repo = state.vocabulary()?;
    let terms = parse(body)?
        .terms
        .into_iter()
        .enumerate()
        .map(|(i, term)| match term {
            BatchTerm::Text(term) => Ok(term),
            BatchTerm::Invalid(_) => Err(VocabularyError::Line(i + 1, Problem::NotString)),
        })
        .collect::<Result<Vec<_>, _>>()?;
    Ok(Json(repo.add_batch(&terms).await?))
}

async fn update(
    State(state): State<AppState>,
    path: Id,
    body: Body<Term>,
) -> Result<Json<Single>, ApiError> {
    let Path(id) = path.map_err(|_| ApiError::InvalidId)?;
    Ok(Json(
        state.vocabulary()?.update(id, &parse(body)?.term).await?,
    ))
}

async fn delete(State(state): State<AppState>, path: Id) -> Result<Json<Deleted>, ApiError> {
    let Path(id) = path.map_err(|_| ApiError::InvalidId)?;
    Ok(Json(Deleted {
        usage: state.vocabulary()?.delete(id).await?,
    }))
}

async fn clear(State(state): State<AppState>) -> Result<Json<Deleted>, ApiError> {
    Ok(Json(Deleted {
        usage: state.vocabulary()?.clear().await?,
    }))
}
