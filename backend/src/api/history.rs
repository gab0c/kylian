use axum::{
    extract::{Path, Query, State},
    http::StatusCode,
    Json,
};
use uuid::Uuid;

use crate::{
    api::models::{
        HistoryDetailResponse, HistoryListResponse, HistoryQuery, HistorySummaryResponse,
    },
    errors::{ApiError, HistoryError},
    history::HistoryPage,
    AppState,
};

pub async fn list_history(
    State(state): State<AppState>,
    Query(query): Query<HistoryQuery>,
) -> Result<Json<HistoryListResponse>, ApiError> {
    let limit = query.limit.unwrap_or(50);
    let offset = query.offset.unwrap_or(0);
    if !(1..=100).contains(&limit) {
        return Err(ApiError::InvalidRequest);
    }
    let result = state.history.list(HistoryPage { limit, offset }).await?;
    Ok(Json(HistoryListResponse {
        items: result
            .items
            .into_iter()
            .map(HistorySummaryResponse::from)
            .collect(),
        limit,
        offset,
        total: result.total,
    }))
}

pub async fn get_history(
    State(state): State<AppState>,
    Path(id): Path<String>,
) -> Result<Json<HistoryDetailResponse>, ApiError> {
    let id = Uuid::parse_str(&id).map_err(|_| ApiError::InvalidId)?;
    let job = state.history.get(id).await?.ok_or(HistoryError::NotFound)?;
    Ok(Json(HistoryDetailResponse::from(job)))
}

pub async fn delete_history(
    State(state): State<AppState>,
    Path(id): Path<String>,
) -> Result<StatusCode, ApiError> {
    let id = Uuid::parse_str(&id).map_err(|_| ApiError::InvalidId)?;
    if state.history.delete(id).await? {
        Ok(StatusCode::NO_CONTENT)
    } else {
        Err(HistoryError::NotFound.into())
    }
}
