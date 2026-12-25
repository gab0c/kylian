//! The endpoints the iOS keyboard uses, over a real socket.

use std::{io::Cursor, sync::Arc, time::Duration};

use async_trait::async_trait;
use futures_util::{SinkExt, StreamExt};
use local_dictation_backend::{
    audio::{FfmpegAudioProcessor, PreparedAudio},
    build_router,
    config::AppConfig,
    errors::{RewriteError, TranscriptionError},
    history::DisabledHistoryRepository,
    profiles::Profile,
    rewrite::RewriteEngine,
    transcription::{TranscriptionEngine, TranscriptionResult},
    AppState,
};
use serde_json::{json, Value};
use tokio::sync::Semaphore;
use tokio_tungstenite::tungstenite::Message;

/// Reads the temporary WAV, so this also covers engines that only take files.
struct FakeEngine;

#[async_trait]
impl TranscriptionEngine for FakeEngine {
    async fn transcribe(
        &self,
        audio: &PreparedAudio,
        _language: &str,
        vocabulary: &[String],
    ) -> Result<TranscriptionResult, TranscriptionError> {
        let reader = hound::WavReader::open(&audio.wav_path).unwrap();
        assert_eq!(reader.spec().sample_rate, 16_000);
        // These clients bring their own dictionary.
        assert!(vocabulary.is_empty());
        if reader.duration() == 8_000 {
            return Err(TranscriptionError::NoSpeechDetected);
        }
        assert_eq!(reader.duration(), 16_000);
        Ok(TranscriptionResult {
            raw_text: "Um, testing tail scale.".to_string(),
        })
    }

    fn model_name(&self) -> String {
        "fake".to_string()
    }
}

/// Repeats the request, or is out of reach when asked to be.
struct FakeWriter;

#[async_trait]
impl RewriteEngine for FakeWriter {
    async fn rewrite(&self, _raw_text: &str, _profile: Profile) -> Result<String, RewriteError> {
        unreachable!("these endpoints only compose")
    }

    async fn compose(&self, request: &str) -> Result<String, RewriteError> {
        if request == "offline" {
            return Err(RewriteError::OllamaUnavailable);
        }
        Ok(format!("Written: {request}"))
    }
}

async fn serve() -> String {
    let mut config = AppConfig::default();
    config.rewrite.enabled = false;
    serve_with(config).await
}

async fn serve_with(mut config: AppConfig) -> String {
    config.history.enabled = false;
    config.server.max_audio_duration_seconds = 2;
    let state = AppState {
        audio: Arc::new(FfmpegAudioProcessor::new(
            config.audio.clone(),
            config.server.clone(),
        )),
        transcription: Arc::new(FakeEngine),
        rewrite: Arc::new(FakeWriter),
        vocabulary: None,
        history: Arc::new(DisabledHistoryRepository),
        processing_permits: Arc::new(Semaphore::new(1)),
        started_at: std::time::Instant::now(),
        config: Arc::new(config),
    };
    let listener = tokio::net::TcpListener::bind("127.0.0.1:0").await.unwrap();
    let address = listener.local_addr().unwrap();
    tokio::spawn(async move { axum::serve(listener, build_router(state)).await });
    address.to_string()
}

fn speech(samples: usize) -> Vec<u8> {
    (0..samples)
        .flat_map(|i| (if i % 40 < 20 { 8_000_i16 } else { -8_000 }).to_le_bytes())
        .collect()
}

/// Sends the frames in order, then returns every event until the server closes.
async fn stream(frames: Vec<Message>) -> Vec<Value> {
    let url = format!("ws://{}/v1/stream", serve().await);
    let (mut socket, _) = tokio_tungstenite::connect_async(url).await.unwrap();
    for frame in frames {
        // The server may already have refused and closed.
        if socket.send(frame).await.is_err() {
            break;
        }
    }
    let mut events = Vec::new();
    let collect = async {
        while let Some(Ok(message)) = socket.next().await {
            if let Message::Text(text) = message {
                events.push(serde_json::from_str(&text).unwrap());
            }
        }
    };
    tokio::time::timeout(Duration::from_secs(5), collect)
        .await
        .expect("the server should close the stream");
    events
}

fn control(value: Value) -> Message {
    Message::Text(value.to_string())
}

#[tokio::test]
async fn streamed_speech_returns_cleaned_text() {
    let mut frames = vec![control(json!({
        "type": "start",
        "sample_rate": 16_000,
        "mode": "casual",
        "smart_spacing": true,
        "context": "I am",
        "dictionary": [
            {"spoken": "tail scale", "replacement": "Tailscale", "case_sensitive": false}
        ],
    }))];
    frames.extend(
        speech(16_000)
            .chunks(4_096)
            .map(|chunk| Message::Binary(chunk.to_vec())),
    );
    frames.push(control(json!({"type": "ping"})));
    frames.push(control(json!({"type": "stop"})));

    let events = stream(frames).await;
    let types: Vec<_> = events.iter().map(|e| e["type"].as_str().unwrap()).collect();
    assert_eq!(types, ["ready", "pong", "final"]);
    let last = &events[2];
    assert_eq!(last["text"], " testing Tailscale");
    assert_eq!(last["raw_text"], "Um, testing tail scale.");
    assert_eq!(last["model"], "fake");
    assert_eq!(last["mode"], "casual");
    assert_eq!(last["duration_seconds"], 1.0);
    assert!(last["inference_ms"].is_number() && last["total_ms"].is_number());
}

#[tokio::test]
async fn silence_is_empty_text_and_never_reaches_the_model() {
    let events = stream(vec![
        control(json!({"type": "start"})),
        Message::Binary(vec![0; 48_000]),
        control(json!({"type": "stop"})),
    ])
    .await;
    assert_eq!(events[1]["type"], "final");
    assert_eq!(events[1]["text"], "");
}

#[tokio::test]
async fn sound_without_words_is_empty_text_too() {
    let events = stream(vec![
        control(json!({"type": "start"})),
        Message::Binary(speech(8_000)),
        control(json!({"type": "stop"})),
    ])
    .await;
    assert_eq!(events[1]["type"], "final");
    assert_eq!(events[1]["text"], "");
}

#[tokio::test]
async fn cancelling_and_misuse_end_the_stream() {
    let start = || control(json!({"type": "start"}));
    let cancelled = stream(vec![start(), control(json!({"type": "cancel"}))]).await;
    assert_eq!(cancelled[1]["type"], "cancelled");

    let too_early = stream(vec![Message::Binary(vec![0; 32])]).await;
    assert_eq!(too_early[0]["code"], "invalid_request");

    let too_long = stream(vec![start(), Message::Binary(speech(40_000))]).await;
    assert_eq!(too_long[1]["code"], "audio_too_long");
}

#[tokio::test]
async fn uploaded_wav_returns_cleaned_text() {
    let mut wav = Cursor::new(Vec::new());
    let spec = hound::WavSpec {
        channels: 1,
        sample_rate: 16_000,
        bits_per_sample: 16,
        sample_format: hound::SampleFormat::Int,
    };
    let mut writer = hound::WavWriter::new(&mut wav, spec).unwrap();
    for pair in speech(16_000).chunks_exact(2) {
        writer
            .write_sample(i16::from_le_bytes([pair[0], pair[1]]))
            .unwrap();
    }
    writer.finalize().unwrap();

    let mut body = Vec::new();
    for (name, value) in [
        ("mode", "formal"),
        ("smart_spacing", "false"),
        (
            "dictionary",
            r#"[{"id":"1","spoken":"tail scale","replacement":"Tailscale","case_sensitive":false}]"#,
        ),
    ] {
        body.extend(
            format!("--b\r\nContent-Disposition: form-data; name=\"{name}\"\r\n\r\n{value}\r\n")
                .into_bytes(),
        );
    }
    body.extend(
        b"--b\r\nContent-Disposition: form-data; name=\"file\"; filename=\"a.wav\"\r\nContent-Type: audio/wav\r\n\r\n",
    );
    body.extend(wav.into_inner());
    body.extend(b"\r\n--b--\r\n");

    let response = reqwest::Client::new()
        .post(format!("http://{}/v1/transcribe", serve().await))
        .header("Content-Type", "multipart/form-data; boundary=b")
        .body(body)
        .send()
        .await
        .unwrap();
    assert_eq!(response.status(), 200);
    let json: Value = response.json().await.unwrap();
    assert_eq!(json["text"], "Testing Tailscale.");
}

#[tokio::test]
async fn health_has_what_clients_need_to_pick_a_node() {
    let json: Value = reqwest::get(format!("http://{}/health", serve().await))
        .await
        .unwrap()
        .json()
        .await
        .unwrap();
    // The engine is configured as whisper.cpp here, but has no model file.
    assert_eq!(json["ready"], false);
    assert_eq!(json["model"], "fake");
    assert_eq!(json["sample_rate"], 16_000);
    assert_eq!(json["auth_required"], false);
    assert!(json["uptime_seconds"].is_number() && json["device"].is_string());
    assert_eq!(json["components"]["history"], "disabled");
}

#[tokio::test]
async fn health_needs_no_binary_for_a_model_in_this_process() {
    let mut config = AppConfig::default();
    config.transcription.engine = "parakeet".to_string();
    config.transcription.model_dir = "/models/small".to_string();
    config.rewrite.enabled = false;
    let json: Value = reqwest::get(format!("http://{}/health", serve_with(config).await))
        .await
        .unwrap()
        .json()
        .await
        .unwrap();
    assert_eq!(json["ready"], true);
    assert_eq!(json["components"]["whisper"], "disabled");
    assert_eq!(json["components"]["model"], "ready");
    assert_eq!(json["components"]["vocabulary_hinting"], "ready");
}

async fn compose(address: &str, body: Value) -> (u16, Value) {
    let response = reqwest::Client::new()
        .post(format!("http://{address}/v1/compose"))
        .json(&body)
        .send()
        .await
        .unwrap();
    (response.status().as_u16(), response.json().await.unwrap())
}

#[tokio::test]
async fn composing_returns_the_finished_text() {
    let mut config = AppConfig::default();
    config.rewrite.enabled = true;
    config.rewrite.model = "writer".to_string();
    let address = serve_with(config).await;

    let (status, json) = compose(&address, json!({"text": "  tell Sam I'm late "})).await;
    assert_eq!(status, 200);
    assert_eq!(json["text"], "Written: tell Sam I'm late");
    assert_eq!(json["model"], "writer");
    assert!(json["total_ms"].is_number());

    let (status, json) = compose(&address, json!({"text": "offline"})).await;
    assert_eq!(status, 503);
    assert_eq!(json["error"]["code"], "ollama_unavailable");

    for body in [
        json!({"text": " "}),
        json!({"text": "a".repeat(20_001)}),
        json!({"text": "hi", "profile": "formal"}),
        json!({}),
    ] {
        let (status, json) = compose(&address, body).await;
        assert_eq!(status, 400);
        assert_eq!(json["error"]["code"], "invalid_request");
    }
}

#[tokio::test]
async fn composing_needs_the_ai_engine() {
    let (status, json) = compose(&serve().await, json!({"text": "hello"})).await;
    assert_eq!(status, 503);
    assert_eq!(json["error"]["code"], "ai_engine_disabled");
}
