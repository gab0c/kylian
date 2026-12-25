//! The parts of the backend's `/v1` API that a dictation needs.

use std::{future::pending, time::Duration};

use futures_util::{SinkExt, StreamExt};
use reqwest::{
    multipart::{Form, Part},
    redirect::Policy,
    Client, RequestBuilder, Response,
};
use serde::{Deserialize, Serialize};
use thiserror::Error;
use tokio::{net::TcpStream, sync::mpsc};
use tokio_tungstenite::{
    connect_async,
    tungstenite::{Error as WsError, Message},
    MaybeTlsStream, WebSocketStream,
};

use crate::microphone::PcmBuffer;

const CONNECT_TIMEOUT: Duration = Duration::from_secs(5);
const QUICK_TIMEOUT: Duration = Duration::from_secs(10);
/// Longer than the backend's own default limits, so its error arrives first.
const DICTATE_TIMEOUT: Duration = Duration::from_secs(420);
const STREAM_CHUNK_BYTES: usize = 16 * 1024;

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
    #[serde(default)]
    code: String,
    message: String,
}

#[derive(Serialize)]
struct StreamStart<'a> {
    #[serde(rename = "type")]
    kind: &'static str,
    profile: &'a str,
    client_metadata: ClientMetadata<'static>,
    sample_rate: u32,
    channels: u16,
}

#[derive(Serialize)]
struct ClientMetadata<'a> {
    name: &'a str,
    platform: &'a str,
}

#[derive(Deserialize)]
#[serde(tag = "type", rename_all = "snake_case")]
enum StreamEvent {
    Ready {
        #[allow(dead_code)]
        live_preview: bool,
    },
    Partial {
        text: String,
    },
    Final {
        dictation: Dictation,
    },
    Error {
        error: ErrorBody,
    },
}

pub enum StreamOpen {
    Ready(Box<LiveStream>),
    /// The backend accepted the connection and rejected the request (e.g. bad profile).
    Rejected(BackendError),
    /// The backend does not expose `/v1/dictate/stream`; fall back to HTTP.
    Unsupported,
    /// Could not connect; check via HTTP to report the exact error.
    Unreachable,
}

pub enum StreamOutcome {
    Done(Dictation),
    /// Backend returned a semantic error; do not retry over HTTP.
    Rejected(BackendError),
    /// Connection dropped mid-stream; caller can fall back to `POST /v1/dictate`.
    Dropped,
}

pub struct LiveStream {
    socket: WebSocketStream<MaybeTlsStream<TcpStream>>,
    profile: String,
}

impl LiveStream {
    /// Streams PCM from `buffer` until closed, forwards live partials to
    /// `previews`, then waits for the final dictation response.
    pub async fn run(
        mut self,
        buffer: PcmBuffer,
        previews: mpsc::UnboundedSender<String>,
    ) -> StreamOutcome {
        let mut offset = 0_usize;
        let mut audio_done = false;
        let mut final_deadline: Option<tokio::time::Instant> = None;

        loop {
            let timeout_fut = async {
                match final_deadline {
                    Some(deadline) => tokio::time::sleep_until(deadline).await,
                    None => pending().await,
                }
            };
            tokio::select! {
                chunk = buffer.read_next(&mut offset), if !audio_done => match chunk {
                    Some(bytes) => {
                        for slice in bytes.chunks(STREAM_CHUNK_BYTES) {
                            if self.socket.send(Message::Binary(slice.to_vec())).await.is_err() {
                                return StreamOutcome::Dropped;
                            }
                        }
                    }
                    None => {
                        audio_done = true;
                        if offset == 0 {
                            return StreamOutcome::Dropped;
                        }
                        if self
                            .socket
                            .send(Message::Text(r#"{"type":"stop"}"#.to_owned()))
                            .await
                            .is_err()
                        {
                            return StreamOutcome::Dropped;
                        }
                        final_deadline = Some(tokio::time::Instant::now() + DICTATE_TIMEOUT);
                    }
                },
                frame = self.socket.next() => match frame {
                    Some(Ok(Message::Text(text))) => {
                        match serde_json::from_str::<StreamEvent>(&text) {
                            Ok(StreamEvent::Partial { text }) => {
                                let _ = previews.send(text);
                            }
                            Ok(StreamEvent::Final { dictation }) => {
                                return StreamOutcome::Done(dictation);
                            }
                            Ok(StreamEvent::Error { error }) => {
                                return StreamOutcome::Rejected(map_error(&self.profile, error));
                            }
                            Ok(StreamEvent::Ready { .. }) => {}
                            Err(_) => return StreamOutcome::Dropped,
                        }
                    }
                    Some(Ok(Message::Ping(payload))) => {
                        let _ = self.socket.send(Message::Pong(payload)).await;
                    }
                    Some(Ok(Message::Pong(_))) => {}
                    Some(Ok(Message::Close(_) | Message::Binary(_) | Message::Frame(_)))
                    | Some(Err(_))
                    | None => return StreamOutcome::Dropped,
                },
                () = timeout_fut => {
                    return StreamOutcome::Rejected(BackendError::Timeout);
                }
            }
        }
    }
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

    /// Tries to open a live streaming WebSocket to `/v1/dictate/stream`.
    pub async fn open_stream(&self) -> StreamOpen {
        let Some(ws_url) = self.stream_url() else {
            return StreamOpen::Unreachable;
        };
        let connected = tokio::time::timeout(CONNECT_TIMEOUT, connect_async(&ws_url)).await;
        let mut socket = match connected {
            Ok(Ok((socket, _))) => socket,
            Ok(Err(WsError::Http(_))) => return StreamOpen::Unsupported,
            Ok(Err(_)) | Err(_) => return StreamOpen::Unreachable,
        };
        let start = StreamStart {
            kind: "start",
            profile: &self.profile,
            client_metadata: ClientMetadata {
                name: "Kylian Linux",
                platform: "linux",
            },
            sample_rate: 16_000,
            channels: 1,
        };
        let Ok(payload) = serde_json::to_string(&start) else {
            return StreamOpen::Unsupported;
        };
        if socket.send(Message::Text(payload)).await.is_err() {
            return StreamOpen::Unsupported;
        }
        let deadline = tokio::time::Instant::now() + QUICK_TIMEOUT;
        loop {
            let remaining = deadline.saturating_duration_since(tokio::time::Instant::now());
            if remaining.is_zero() {
                return StreamOpen::Unsupported;
            }
            match tokio::time::timeout(remaining, socket.next()).await {
                Ok(Some(Ok(Message::Text(text)))) => {
                    return match serde_json::from_str::<StreamEvent>(&text) {
                        Ok(StreamEvent::Ready { .. }) => StreamOpen::Ready(Box::new(LiveStream {
                            socket,
                            profile: self.profile.clone(),
                        })),
                        Ok(StreamEvent::Error { error }) => {
                            StreamOpen::Rejected(map_error(&self.profile, error))
                        }
                        _ => StreamOpen::Unsupported,
                    };
                }
                Ok(Some(Ok(Message::Ping(payload)))) => {
                    let _ = socket.send(Message::Pong(payload)).await;
                }
                Ok(Some(Ok(Message::Pong(_)))) => {}
                _ => return StreamOpen::Unsupported,
            }
        }
    }

    fn stream_url(&self) -> Option<String> {
        let rest = if let Some(rest) = self.url.strip_prefix("http://") {
            format!("ws://{rest}")
        } else {
            let rest = self.url.strip_prefix("https://")?;
            format!("wss://{rest}")
        };
        Some(format!("{rest}/v1/dictate/stream"))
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

fn map_error(profile: &str, error: ErrorBody) -> BackendError {
    if error.code == "invalid_profile" {
        BackendError::UnknownProfile(profile.to_owned())
    } else {
        BackendError::Rejected(error.message)
    }
}
