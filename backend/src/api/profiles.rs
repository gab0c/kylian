use axum::Json;

use crate::{
    api::models::{ProfileResponse, ProfilesResponse},
    profiles::Profile,
};

pub async fn list_profiles() -> Json<ProfilesResponse> {
    Json(ProfilesResponse {
        default_profile: "default",
        profiles: Profile::ALL
            .into_iter()
            .map(ProfileResponse::from)
            .collect(),
    })
}
