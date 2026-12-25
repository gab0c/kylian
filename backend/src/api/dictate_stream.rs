use std::{future::pending, io::SeekFrom, time::Duration};

use axum::{
    extract::{
        ws::{Message, WebSocket, WebSocketUpgrade},
        State,
    },
    http::{header, HeaderMap, StatusCode},
    response::Response,
};
use serde::{Deserialize, Serialize};
use tokio::io::{AsyncSeekExt, AsyncWriteExt};
use url::Url;
use uuid::Uuid;

use crate::{
    api::{
        dictate::{finalize_dictation, snapshot_vocabulary, validate_params, DictationParams},
        models::{ClientMetadata, DictateResponse},
    },
    audio::{pcm::SAMPLE_RATE, UploadedAudio},
    errors::{ApiError, AudioError, ErrorBody, HistoryError},
    transcription::LiveTranscription,
    AppState,
};

const CHANNELS: u16 = 1;
const WAV_HEADER_BYTES: usize = 44;
const MAX_WS_MESSAGE_BYTES: usize = 256 * 1024;
const START_TIMEOUT: Duration = Duration::from_secs(10);
const STREAM_IDLE_TIMEOUT: Duration = Duration::from_secs(15);

#[derive(Deserialize)]
#[serde(tag = "type", rename_all = "snake_case", deny_unknown_fields)]
enum ClientMessage {
    Start {
        mode: Option<String>,
        profile: Option<String>,
        language: Option<String>,
        rewrite: Option<bool>,
        model: Option<String>,
        client_metadata: Option<ClientMetadata>,
        sample_rate: Option<u32>,
        channels: Option<u16>,
    },
    Stop,
    Cancel,
}

#[derive(Serialize)]
#[serde(tag = "type", rename_all = "snake_case")]
enum ServerMessage {
    Ready { live_preview: bool },
    Partial { text: String },
    Final { dictation: DictateResponse },
    Error { error: ErrorBody },
}

pub async fn dictate_stream(
    State(state): State<AppState>,
    headers: HeaderMap,
    ws: WebSocketUpgrade,
) -> Result<Response, StatusCode> {
    if !origin_allowed(&headers) {
        return Err(StatusCode::FORBIDDEN);
    }
    Ok(ws
        .max_message_size(MAX_WS_MESSAGE_BYTES)
        .max_frame_size(MAX_WS_MESSAGE_BYTES)
        .on_upgrade(move |socket| handle_socket(socket, state)))
}

/// Prevents cross-site browser tabs from opening a WebSocket to a loopback backend.
/// Native clients omit `Origin` and are always permitted.
fn origin_allowed(headers: &HeaderMap) -> bool {
    let Some(origin_header) = headers.get(header::ORIGIN) else {
        return true;
    };
    let Ok(origin_str) = origin_header.to_str() else {
        return false;
    };
    let Ok(origin) = Url::parse(origin_str) else {
        return false;
    };
    if !matches!(origin.scheme(), "http" | "https") {
        return false;
    }
    let Some(origin_host) = origin.host_str() else {
        return false;
    };
    let Some(host_str) = headers.get(header::HOST).and_then(|v| v.to_str().ok()) else {
        return false;
    };
    let Ok(host_url) = Url::parse(&format!("{}://{host_str}", origin.scheme())) else {
        return false;
    };
    let Some(expected_host) = host_url.host_str() else {
        return false;
    };
    origin_host.eq_ignore_ascii_case(expected_host)
        && origin.port_or_known_default() == host_url.port_or_known_default()
}

async fn handle_socket(mut socket: WebSocket, state: AppState) {
    let start = match read_start(&mut socket).await {
        Ok(Some(start)) => start,
        Ok(None) => return,
        Err(error) => {
            let _ = send_error(&mut socket, &error).await;
            return;
        }
    };

    let validated = match validate_start(&state, start) {
        Ok(validated) => validated,
        Err(error) => {
            let _ = send_error(&mut socket, &error).await;
            return;
        }
    };

    let vocabulary = snapshot_vocabulary(&state).await;
    let temp_dir = match tokio::task::spawn_blocking(tempfile::tempdir).await {
        Ok(Ok(dir)) => dir,
        _ => {
            let _ = send_error(&mut socket, &ApiError::Internal).await;
            return;
        }
    };
    let input_path = temp_dir.path().join("upload.wav");
    let mut file = match tokio::fs::File::create(&input_path).await {
        Ok(file) => file,
        Err(_) => {
            let _ = send_error(&mut socket, &ApiError::Internal).await;
            return;
        }
    };
    if file.write_all(&[0_u8; WAV_HEADER_BYTES]).await.is_err() {
        let _ = send_error(&mut socket, &ApiError::Internal).await;
        return;
    }

    let mut live = state.transcription.start_live(&vocabulary);
    let mut previews = live.as_ref().map(LiveTranscription::previews);

    if send_json(
        &mut socket,
        &ServerMessage::Ready {
            live_preview: live.is_some(),
        },
    )
    .await
    .is_err()
    {
        return;
    }

    let max_samples = state.config.server.max_audio_duration_seconds * u64::from(SAMPLE_RATE);
    let max_upload_bytes = state.config.server.max_upload_bytes;
    let mut pcm_bytes = 0_u64;
    let mut odd_byte: Option<u8> = None;

    loop {
        tokio::select! {
            changed = async {
                match previews.as_mut() {
                    Some(rx) => rx.changed().await,
                    None => pending().await,
                }
            } => {
                if changed.is_ok() {
                    let text = previews
                        .as_mut()
                        .map(|rx| rx.borrow_and_update().clone())
                        .unwrap_or_default();
                    if !text.is_empty()
                        && send_json(&mut socket, &ServerMessage::Partial { text }).await.is_err()
                    {
                        return;
                    }
                } else {
                    previews = None;
                }
            }
            incoming = tokio::time::timeout(STREAM_IDLE_TIMEOUT, socket.recv()) => {
                let message = match incoming {
                    Ok(Some(Ok(message))) => message,
                    Ok(None) | Ok(Some(Err(_))) => return,
                    Err(_) => {
                        let _ = send_error(
                            &mut socket,
                            &ApiError::Audio(AudioError::Timeout(STREAM_IDLE_TIMEOUT)),
                        ).await;
                        return;
                    }
                };
                match message {
                    Message::Binary(bytes) => {
                        let next_bytes = pcm_bytes.saturating_add(bytes.len() as u64);
                        if next_bytes.saturating_add(WAV_HEADER_BYTES as u64) > max_upload_bytes {
                            let _ = send_error(&mut socket, &ApiError::Audio(AudioError::UploadTooLarge)).await;
                            return;
                        }
                        if next_bytes / 2 > max_samples {
                            let _ = send_error(&mut socket, &ApiError::Audio(AudioError::AudioTooLong)).await;
                            return;
                        }
                        if file.write_all(&bytes).await.is_err() {
                            let _ = send_error(&mut socket, &ApiError::Internal).await;
                            return;
                        }
                        pcm_bytes = next_bytes;
                        if let Some(live_session) = live.as_ref() {
                            let samples = decode_s16le(&bytes, &mut odd_byte);
                            if !samples.is_empty() {
                                live_session.push(samples);
                            }
                        }
                    }
                    Message::Text(text) => match serde_json::from_str::<ClientMessage>(&text) {
                        Ok(ClientMessage::Stop) => break,
                        Ok(ClientMessage::Cancel) => return,
                        Ok(ClientMessage::Start { .. }) | Err(_) => {
                            let _ = send_error(&mut socket, &ApiError::InvalidRequest).await;
                            return;
                        }
                    },
                    Message::Ping(_) | Message::Pong(_) => {}
                    Message::Close(_) => return,
                }
            }
        }
    }

    let data_bytes = pcm_bytes & !1;
    if data_bytes == 0 {
        let _ = send_error(&mut socket, &ApiError::Audio(AudioError::InvalidAudio)).await;
        return;
    }

    if let Some(live_session) = live.as_mut() {
        live_session.end_audio();
    }

    let Ok(data_len_u32) = u32::try_from(data_bytes) else {
        let _ = send_error(&mut socket, &ApiError::Audio(AudioError::UploadTooLarge)).await;
        return;
    };
    let Some(riff_len) = data_len_u32.checked_add(36) else {
        let _ = send_error(&mut socket, &ApiError::Audio(AudioError::UploadTooLarge)).await;
        return;
    };

    if file
        .set_len(WAV_HEADER_BYTES as u64 + data_bytes)
        .await
        .is_err()
        || file.seek(SeekFrom::Start(0)).await.is_err()
        || file
            .write_all(&wav_header(riff_len, data_len_u32))
            .await
            .is_err()
        || file.flush().await.is_err()
    {
        let _ = send_error(&mut socket, &ApiError::Internal).await;
        return;
    }
    drop(file);

    let upload = UploadedAudio {
        temp_dir,
        input_path,
        content_type: "audio/wav".to_string(),
        size_bytes: WAV_HEADER_BYTES as u64 + data_bytes,
    };

    let id = Uuid::new_v4();
    let mut finalize = Box::pin(finalize_dictation(
        &state,
        id,
        validated,
        upload,
        live,
        &vocabulary,
    ));

    let result = loop {
        tokio::select! {
            result = finalize.as_mut() => break Some(result),
            changed = async {
                match previews.as_mut() {
                    Some(rx) => rx.changed().await,
                    None => pending().await,
                }
            } => {
                if changed.is_ok() {
                    let text = previews
                        .as_mut()
                        .map(|rx| rx.borrow_and_update().clone())
                        .unwrap_or_default();
                    if !text.is_empty()
                        && send_json(&mut socket, &ServerMessage::Partial { text }).await.is_err()
                    {
                        break None;
                    }
                } else {
                    previews = None;
                }
            }
            incoming = socket.recv() => match incoming {
                // Audio sent before the client stopped can still arrive after it said so.
                Some(Ok(Message::Binary(_) | Message::Ping(_) | Message::Pong(_))) => {}
                Some(Ok(Message::Text(text))) => {
                    if matches!(serde_json::from_str::<ClientMessage>(&text), Ok(ClientMessage::Cancel)) {
                        break None;
                    }
                }
                _ => break None,
            }
        }
    };

    drop(finalize);
    let Some(result) = result else {
        // The transcript may already be in history, where a cancelled dictation does not belong.
        match state.history.delete(id).await {
            Ok(_) | Err(HistoryError::Disabled) => {}
            Err(_) => tracing::warn!("A cancelled dictation could not be removed from history"),
        }
        return;
    };

    match result {
        Ok(dictation) => {
            let _ = send_json(&mut socket, &ServerMessage::Final { dictation }).await;
        }
        Err(error) => {
            let _ = send_error(&mut socket, &error).await;
        }
    }
    let _ = socket.close().await;
}

async fn read_start(socket: &mut WebSocket) -> Result<Option<ClientMessage>, ApiError> {
    let deadline = tokio::time::Instant::now() + START_TIMEOUT;
    loop {
        let remaining = deadline.saturating_duration_since(tokio::time::Instant::now());
        if remaining.is_zero() {
            return Err(ApiError::InvalidRequest);
        }
        let message = match tokio::time::timeout(remaining, socket.recv()).await {
            Ok(Some(Ok(message))) => message,
            Ok(None) | Ok(Some(Err(_))) => return Ok(None),
            Err(_) => return Err(ApiError::InvalidRequest),
        };
        match message {
            Message::Text(text) => {
                let parsed: ClientMessage =
                    serde_json::from_str(&text).map_err(|_| ApiError::InvalidRequest)?;
                return match parsed {
                    ClientMessage::Start { .. } => Ok(Some(parsed)),
                    ClientMessage::Cancel => Ok(None),
                    ClientMessage::Stop => Err(ApiError::InvalidRequest),
                };
            }
            Message::Ping(_) | Message::Pong(_) => {}
            Message::Close(_) => return Ok(None),
            Message::Binary(_) => return Err(ApiError::InvalidRequest),
        }
    }
}

fn validate_start(
    state: &AppState,
    message: ClientMessage,
) -> Result<crate::api::dictate::ValidatedDictation, ApiError> {
    let ClientMessage::Start {
        mode,
        profile,
        language,
        rewrite,
        model,
        client_metadata,
        sample_rate,
        channels,
    } = message
    else {
        return Err(ApiError::InvalidRequest);
    };
    if sample_rate.unwrap_or(SAMPLE_RATE) != SAMPLE_RATE || channels.unwrap_or(CHANNELS) != CHANNELS
    {
        return Err(AudioError::UnsupportedFormat.into());
    }
    validate_params(
        state,
        DictationParams {
            mode,
            profile,
            language,
            rewrite,
            model,
            client_metadata,
        },
    )
}

fn decode_s16le(bytes: &[u8], odd_byte: &mut Option<u8>) -> Vec<i16> {
    let mut iter = odd_byte.take().into_iter().chain(bytes.iter().copied());
    let mut samples = Vec::with_capacity(bytes.len().div_ceil(2));
    while let Some(low) = iter.next() {
        match iter.next() {
            Some(high) => samples.push(i16::from_le_bytes([low, high])),
            None => *odd_byte = Some(low),
        }
    }
    samples
}

fn wav_header(riff_len: u32, data_len: u32) -> [u8; WAV_HEADER_BYTES] {
    let mut header = [0_u8; WAV_HEADER_BYTES];
    header[0..4].copy_from_slice(b"RIFF");
    header[4..8].copy_from_slice(&riff_len.to_le_bytes());
    header[8..16].copy_from_slice(b"WAVEfmt ");
    header[16..20].copy_from_slice(&16_u32.to_le_bytes());
    header[20..22].copy_from_slice(&1_u16.to_le_bytes());
    header[22..24].copy_from_slice(&CHANNELS.to_le_bytes());
    header[24..28].copy_from_slice(&SAMPLE_RATE.to_le_bytes());
    header[28..32].copy_from_slice(&(SAMPLE_RATE * u32::from(CHANNELS) * 2).to_le_bytes());
    header[32..34].copy_from_slice(&(CHANNELS * 2).to_le_bytes());
    header[34..36].copy_from_slice(&16_u16.to_le_bytes());
    header[36..40].copy_from_slice(b"data");
    header[40..44].copy_from_slice(&data_len.to_le_bytes());
    header
}

async fn send_json(socket: &mut WebSocket, message: &ServerMessage) -> Result<(), axum::Error> {
    let payload = serde_json::to_string(message).expect("server message serializes cleanly");
    socket.send(Message::Text(payload)).await
}

async fn send_error(socket: &mut WebSocket, error: &ApiError) -> Result<(), axum::Error> {
    let (_, body) = error.error_body();
    let result = send_json(socket, &ServerMessage::Error { error: body }).await;
    let _ = socket.send(Message::Close(None)).await;
    result
}
