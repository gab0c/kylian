use axum::{
    extract::{
        rejection::{JsonRejection, PathRejection, QueryRejection},
        Path, Query, State,
    },
    http::StatusCode,
    Json,
};
use uuid::Uuid;

use crate::{
    api::models::{
        DeliveryUpdateRequest, DeliveryUpdateResponse, HistoryDetailResponse, HistoryListResponse,
        HistoryQuery, HistorySummaryResponse,
    },
    errors::{ApiError, HistoryError},
    history::{DeliveryStatus, HistoryPage},
    AppState,
};

pub async fn list_history(
    State(state): State<AppState>,
    query: Result<Query<HistoryQuery>, QueryRejection>,
) -> Result<Json<HistoryListResponse>, ApiError> {
    let Query(query) = query.map_err(|_| ApiError::InvalidRequest)?;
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
    path: Result<Path<String>, PathRejection>,
) -> Result<Json<HistoryDetailResponse>, ApiError> {
    let id = parse_history_id(path)?;
    let job = state.history.get(id).await?.ok_or(HistoryError::NotFound)?;
    Ok(Json(HistoryDetailResponse::from(job)))
}

pub async fn delete_history(
    State(state): State<AppState>,
    path: Result<Path<String>, PathRejection>,
) -> Result<StatusCode, ApiError> {
    let id = parse_history_id(path)?;
    if state.history.delete(id).await? {
        Ok(StatusCode::NO_CONTENT)
    } else {
        Err(HistoryError::NotFound.into())
    }
}

pub async fn update_delivery(
    State(state): State<AppState>,
    path: Result<Path<String>, PathRejection>,
    payload: Result<Json<DeliveryUpdateRequest>, JsonRejection>,
) -> Result<Json<DeliveryUpdateResponse>, ApiError> {
    let id = parse_history_id(path)?;
    let Json(payload) = payload.map_err(|_| ApiError::InvalidRequest)?;
    if state.history.update_delivery(id, payload.status).await? {
        Ok(Json(DeliveryUpdateResponse {
            id,
            delivery_status: DeliveryStatus::from(payload.status),
        }))
    } else {
        Err(HistoryError::NotFound.into())
    }
}

fn parse_history_id(path: Result<Path<String>, PathRejection>) -> Result<Uuid, ApiError> {
    let Path(id) = path.map_err(|_| ApiError::InvalidId)?;
    Uuid::parse_str(&id).map_err(|_| ApiError::InvalidId)
}
