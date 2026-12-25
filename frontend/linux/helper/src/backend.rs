//! The parts of the backend's `/v1` API that a dictation needs.

use std::time::Duration;

use reqwest::{
    multipart::{Form, Part},
    redirect::Policy,
    Client, RequestBuilder, Response,
};
use serde::Deserialize;
use thiserror::Error;

const CONNECT_TIMEOUT: Duration = Duration::from_secs(5);
const QUICK_TIMEOUT: Duration = Duration::from_secs(10);
/// Longer than the backend's own default limits, so its error arrives first.
const DICTATE_TIMEOUT: Duration = Duration::from_secs(420);

#[derive(Debug, Error)]
pub enum BackendError {
    #[error("Kylian's backend is not reachable at {0}. Start it and try again.")]
    Unreachable(String),
    #[error("Kylian's backend took too long to answer.")]
    Timeout,
    #[error("The profile \"{0}\" does not exist. Choose another one in the Kylian settings.")]
    UnknownProfile(String),
    /// A message the backend wrote for the user.
    #[error("{0}")]
    Rejected(String),
    #[error("Kylian's backend sent an answer this version does not understand.")]
    InvalidResponse,
}

#[derive(Debug, Deserialize)]
pub struct Dictation {
    pub id: String,
    pub final_text: String,
}

#[derive(Deserialize)]
struct Profiles {
    profiles: Vec<Profile>,
}

#[derive(Deserialize)]
struct Profile {
    id: String,
}

#[derive(Deserialize)]
struct ErrorEnvelope {
    error: ErrorBody,
}

#[derive(Deserialize)]
struct ErrorBody {
    message: String,
}

pub struct Backend {
    client: Client,
    url: String,
    profile: String,
}

impl Backend {
    pub fn new(url: String, profile: String) -> Self {
        let client = Client::builder()
            .connect_timeout(CONNECT_TIMEOUT)
            .redirect(Policy::none())
            // Speech must only go to the configured address.
            .no_proxy()
            .build()
            .expect("the static client configuration is valid");
        Self {
            client,
            url: url.trim_end_matches('/').to_owned(),
            profile,
        }
    }

    /// Finds a stopped backend or a wrong profile while the user is still
    /// speaking, not after.
    pub async fn check(&self) -> Result<(), BackendError> {
        let request = self
            .client
            .get(format!("{}/v1/profiles", self.url))
            .timeout(QUICK_TIMEOUT);
        let available: Profiles = self.json(request).await?;
        if available.profiles.iter().any(|p| p.id == self.profile) {
            Ok(())
        } else {
            Err(BackendError::UnknownProfile(self.profile.clone()))
        }
    }

    pub async fn dictate(&self, wav: Vec<u8>) -> Result<Dictation, BackendError> {
        let audio = Part::bytes(wav)
            .file_name("dictation.wav")
            .mime_str("audio/wav")
            .expect("the static content type is valid");
        let form = Form::new()
            .part("audio", audio)
            .text("profile", self.profile.clone())
            .text(
                "client_metadata",
                r#"{"name":"Kylian Linux","platform":"linux"}"#,
            );
        let request = self
            .client
            .post(format!("{}/v1/dictate", self.url))
            .timeout(DICTATE_TIMEOUT)
            .multipart(form);
        self.json(request).await
    }

    pub async fn report_inserted(&self, id: &str) -> Result<(), BackendError> {
        let request = self
            .client
            .put(format!("{}/v1/history/{id}/delivery", self.url))
            .timeout(QUICK_TIMEOUT)
            .json(&serde_json::json!({ "status": "inserted" }));
        self.send(request).await.map(drop)
    }

    async fn json<T: serde::de::DeserializeOwned>(
        &self,
        request: RequestBuilder,
    ) -> Result<T, BackendError> {
        self.send(request).await?.json().await.map_err(|error| {
            if error.is_timeout() {
                BackendError::Timeout
            } else {
                BackendError::InvalidResponse
            }
        })
    }

    async fn send(&self, request: RequestBuilder) -> Result<Response, BackendError> {
        let response = request.send().await.map_err(|error| {
            if error.is_timeout() && !error.is_connect() {
                BackendError::Timeout
            } else {
                BackendError::Unreachable(self.url.clone())
            }
        })?;
        if response.status().is_success() {
            return Ok(response);
        }
        match response.json::<ErrorEnvelope>().await {
            Ok(envelope) => Err(BackendError::Rejected(envelope.error.message)),
            Err(_) => Err(BackendError::InvalidResponse),
        }
    }
}
