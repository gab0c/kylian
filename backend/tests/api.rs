use std::{
    collections::BTreeSet,
    path::PathBuf,
    sync::{
        atomic::{AtomicUsize, Ordering},
        Arc, Mutex,
    },
    time::Duration,
};

use async_trait::async_trait;
use axum::{
    body::Body,
    http::{Method, Request, Response, StatusCode},
};
use chrono::Utc;
use http_body_util::BodyExt;
use local_dictation_backend::{
    audio::{AudioProcessor, PreparedAudio, UploadedAudio},
    build_router,
    config::AppConfig,
    errors::{AudioError, HistoryError, RewriteError, TranscriptionError},
    history::{
        CleanupOutcome, DeliveryOutcome, DeliveryStatus, DictationJob, DictationMode,
        DisabledHistoryRepository, HistoryPage, HistoryRepository, HistoryResult, Timings,
    },
    rewrite::RewriteEngine,
    transcription::{TranscriptionEngine, TranscriptionResult},
    AppState,
};
use serde_json::Value;
use tokio::sync::{oneshot, Semaphore};
use tower::ServiceExt;
use uuid::Uuid;

#[tokio::test]
async fn dictate_success_persists_pending_before_cleanup_and_returns_additive_shape() {
    let events = Arc::new(Mutex::new(Vec::new()));
    let history = Arc::new(MockHistory::with_events(events.clone()));
    let rewrite = Arc::new(MockRewrite::success(Some(events.clone())));
    let app = build_router(test_state(
        history.clone(),
        true,
        rewrite.clone(),
        Arc::new(MockTranscription::success()),
    ));

    let response = app
        .oneshot(dictate_request(&[
            ("profile", "default"),
            (
                "client_metadata",
                r#"{"name":"test-client","platform":"macos"}"#,
            ),
        ]))
        .await
        .unwrap();

    assert_eq!(response.status(), StatusCode::OK);
    let json = response_json(response).await;
    assert_eq!(json["mode"], "standard");
    assert_eq!(json["raw_text"], "raw text");
    assert_eq!(json["final_text"], "final text");
    assert_eq!(json["profile"], "default");
    assert_eq!(json["cleanup_status"], "applied");
    assert!(json["rewrite_error_code"].is_null());
    assert_eq!(json["delivery_status"], "pending");
    assert_eq!(rewrite.calls.load(Ordering::SeqCst), 1);

    let keys: BTreeSet<&str> = json
        .as_object()
        .unwrap()
        .keys()
        .map(String::as_str)
        .collect();
    assert_eq!(
        keys,
        BTreeSet::from([
            "cleanup_status",
            "delivery_status",
            "final_text",
            "id",
            "language",
            "mode",
            "profile",
            "raw_text",
            "rewrite_error_code",
            "timings",
        ])
    );

    let inserted = history.inserted_jobs.lock().unwrap();
    assert_eq!(inserted.len(), 1);
    assert_eq!(inserted[0].cleanup, CleanupOutcome::Pending);
    assert_eq!(inserted[0].raw_text, "raw text");
    assert_eq!(inserted[0].final_text, "raw text");
    assert_eq!(inserted[0].delivery_status, DeliveryStatus::Pending);
    drop(inserted);

    let completed = history.jobs.lock().unwrap();
    assert_eq!(completed.len(), 1);
    assert_eq!(completed[0].cleanup, CleanupOutcome::Applied);
    assert_eq!(completed[0].final_text, "final text");
    drop(completed);

    assert_eq!(
        *events.lock().unwrap(),
        ["insert_pending", "rewrite", "update_processing"]
    );
}

#[tokio::test]
async fn request_disabled_cleanup_skips_rewrite_and_keeps_selected_profile() {
    let history = Arc::new(MockHistory::default());
    let rewrite = Arc::new(MockRewrite::success(None));
    let app = build_router(test_state(
        history.clone(),
        true,
        rewrite.clone(),
        Arc::new(MockTranscription::success()),
    ));

    let response = app
        .oneshot(dictate_request(&[
            ("profile", "formal"),
            ("rewrite", "false"),
        ]))
        .await
        .unwrap();

    assert_eq!(response.status(), StatusCode::OK);
    let json = response_json(response).await;
    assert_eq!(json["final_text"], "raw text");
    assert_eq!(json["profile"], "formal");
    assert_eq!(json["cleanup_status"], "skipped");
    assert!(json["rewrite_error_code"].is_null());
    assert_eq!(json["timings"]["rewrite_ms"], 0);
    assert_eq!(rewrite.calls.load(Ordering::SeqCst), 0);
    assert_eq!(
        history.jobs.lock().unwrap()[0].cleanup,
        CleanupOutcome::Skipped
    );
}

#[tokio::test]
async fn globally_disabled_cleanup_is_a_hard_gate() {
    let history = Arc::new(MockHistory::default());
    let rewrite = Arc::new(MockRewrite::success(None));
    let app = build_router(test_state(
        history.clone(),
        false,
        rewrite.clone(),
        Arc::new(MockTranscription::success()),
    ));

    let response = app
        .oneshot(dictate_request(&[
            ("profile", "happy"),
            ("rewrite", "true"),
        ]))
        .await
        .unwrap();

    assert_eq!(response.status(), StatusCode::OK);
    let json = response_json(response).await;
    assert_eq!(json["profile"], "happy");
    assert_eq!(json["final_text"], "raw text");
    assert_eq!(json["cleanup_status"], "skipped");
    assert_eq!(rewrite.calls.load(Ordering::SeqCst), 0);
    assert_eq!(
        history.jobs.lock().unwrap()[0].cleanup,
        CleanupOutcome::Skipped
    );
}

#[tokio::test]
async fn cleanup_failures_return_http_200_raw_fallback_and_safe_codes() {
    for (failure, expected_code) in [
        (RewriteFailure::OllamaUnavailable, "ollama_unavailable"),
        (
            RewriteFailure::ModelUnavailable,
            "rewrite_model_unavailable",
        ),
        (RewriteFailure::Timeout, "rewrite_timeout"),
        (RewriteFailure::Failed, "rewrite_failed"),
        (RewriteFailure::InvalidConfig, "rewrite_failed"),
    ] {
        let history = Arc::new(MockHistory::default());
        let rewrite = Arc::new(MockRewrite::failure(failure));
        let app = build_router(test_state(
            history.clone(),
            true,
            rewrite,
            Arc::new(MockTranscription::success()),
        ));

        let response = app
            .clone()
            .oneshot(dictate_request(&[("profile", "summary_notes")]))
            .await
            .unwrap();

        assert_eq!(response.status(), StatusCode::OK);
        let json = response_json(response).await;
        assert_eq!(json["raw_text"], "raw text");
        assert_eq!(json["final_text"], "raw text");
        assert_eq!(json["profile"], "summary_notes");
        assert_eq!(json["cleanup_status"], "failed");
        assert_eq!(json["rewrite_error_code"], expected_code);
        assert_eq!(json["delivery_status"], "pending");
        let id = json["id"].as_str().unwrap();

        {
            let jobs = history.jobs.lock().unwrap();
            assert_eq!(jobs.len(), 1);
            assert_eq!(jobs[0].raw_text, "raw text");
            assert_eq!(jobs[0].final_text, "raw text");
            assert_eq!(jobs[0].cleanup.status().as_str(), "failed");
            assert_eq!(
                jobs[0].cleanup.error_code().unwrap().as_str(),
                expected_code
            );
        }

        let history_response = app
            .oneshot(empty_request(Method::GET, &format!("/v1/history/{id}")))
            .await
            .unwrap();
        assert_eq!(history_response.status(), StatusCode::OK);
        let history_json = response_json(history_response).await;
        assert_eq!(history_json["raw_text"], "raw text");
        assert_eq!(history_json["final_text"], "raw text");
        assert_eq!(history_json["cleanup_status"], "failed");
        assert_eq!(history_json["rewrite_error_code"], expected_code);
    }
}

#[tokio::test]
async fn raw_is_not_a_selectable_profile() {
    let history = Arc::new(MockHistory::default());
    let app = build_router(default_test_state(history.clone(), true));
    let response = app
        .oneshot(dictate_request(&[("profile", "raw")]))
        .await
        .unwrap();

    assert_eq!(response.status(), StatusCode::BAD_REQUEST);
    let json = response_json(response).await;
    assert_eq!(json["error"]["code"], "invalid_profile");
    assert!(history.jobs.lock().unwrap().is_empty());
}

#[tokio::test]
async fn fatal_transcription_failure_keeps_structured_error_and_creates_no_history() {
    let history = Arc::new(MockHistory::default());
    let app = build_router(test_state(
        history.clone(),
        true,
        Arc::new(MockRewrite::success(None)),
        Arc::new(MockTranscription::failure()),
    ));
    let response = app.oneshot(dictate_request(&[])).await.unwrap();

    assert_eq!(response.status(), StatusCode::INTERNAL_SERVER_ERROR);
    let json = response_json(response).await;
    assert_eq!(json["error"]["code"], "transcription_failed");
    assert!(history.inserted_jobs.lock().unwrap().is_empty());
    assert!(history.jobs.lock().unwrap().is_empty());
}

#[tokio::test]
async fn blank_transcription_is_a_structured_fatal_error_and_creates_no_history() {
    let history = Arc::new(MockHistory::default());
    let app = build_router(test_state(
        history.clone(),
        true,
        Arc::new(MockRewrite::success(None)),
        Arc::new(MockTranscription::blank()),
    ));
    let response = app.oneshot(dictate_request(&[])).await.unwrap();

    assert_eq!(response.status(), StatusCode::INTERNAL_SERVER_ERROR);
    let json = response_json(response).await;
    assert_eq!(json["error"]["code"], "transcription_failed");
    assert!(history.inserted_jobs.lock().unwrap().is_empty());
    assert!(history.jobs.lock().unwrap().is_empty());
}

#[tokio::test]
async fn no_speech_returns_actionable_error_and_creates_no_history() {
    let history = Arc::new(MockHistory::default());
    let observed_temp_dir = Arc::new(Mutex::new(None));
    let mut state = default_test_state(history.clone(), true);
    state.audio = Arc::new(TrackingAudio::failure(observed_temp_dir.clone()));
    let app = build_router(state);

    let response = app.oneshot(dictate_request(&[])).await.unwrap();

    assert_eq!(response.status(), StatusCode::UNPROCESSABLE_ENTITY);
    let json = response_json(response).await;
    assert_eq!(json["error"]["code"], "no_speech_detected");
    assert_eq!(
        json["error"]["message"],
        "No speech was detected. Check the selected microphone and try again."
    );
    assert!(history.inserted_jobs.lock().unwrap().is_empty());
    assert!(history.jobs.lock().unwrap().is_empty());
    let temp_dir = observed_temp_dir.lock().unwrap().clone().unwrap();
    assert!(!temp_dir.exists());
}

#[tokio::test]
async fn successful_dictation_removes_request_scoped_audio() {
    let observed_temp_dir = Arc::new(Mutex::new(None));
    let mut state = default_test_state(Arc::new(MockHistory::default()), false);
    state.audio = Arc::new(TrackingAudio::success(observed_temp_dir.clone()));
    let app = build_router(state);

    let response = app.oneshot(dictate_request(&[])).await.unwrap();

    assert_eq!(response.status(), StatusCode::OK);
    let temp_dir = observed_temp_dir.lock().unwrap().clone().unwrap();
    assert!(!temp_dir.exists());
}

#[tokio::test]
async fn transcription_failure_removes_request_scoped_audio() {
    let observed_temp_dir = Arc::new(Mutex::new(None));
    let mut state = default_test_state(Arc::new(MockHistory::default()), false);
    state.audio = Arc::new(TrackingAudio::success(observed_temp_dir.clone()));
    state.transcription = Arc::new(MockTranscription::failure());
    let app = build_router(state);

    let response = app.oneshot(dictate_request(&[])).await.unwrap();

    assert_eq!(response.status(), StatusCode::INTERNAL_SERVER_ERROR);
    let temp_dir = observed_temp_dir.lock().unwrap().clone().unwrap();
    assert!(!temp_dir.exists());
}

#[tokio::test]
async fn cancellation_during_preparation_removes_request_scoped_audio() {
    let (path_sender, path_receiver) = oneshot::channel();
    let mut state = default_test_state(Arc::new(MockHistory::default()), false);
    state.audio = Arc::new(PendingAudio {
        path_sender: Mutex::new(Some(path_sender)),
    });
    let app = build_router(state);
    let request = tokio::spawn(async move { app.oneshot(dictate_request(&[])).await });
    let temp_dir = tokio::time::timeout(Duration::from_secs(1), path_receiver)
        .await
        .expect("audio processor should receive the request")
        .expect("audio processor should report its temporary directory");
    assert!(temp_dir.exists());

    request.abort();
    let _ = request.await;
    tokio::task::yield_now().await;

    assert!(!temp_dir.exists());
}

#[tokio::test]
async fn cancellation_during_transcription_removes_request_scoped_audio() {
    let (path_sender, path_receiver) = oneshot::channel();
    let mut state = default_test_state(Arc::new(MockHistory::default()), false);
    state.transcription = Arc::new(PendingTranscription {
        path_sender: Mutex::new(Some(path_sender)),
    });
    let app = build_router(state);
    let request = tokio::spawn(async move { app.oneshot(dictate_request(&[])).await });
    let temp_dir = tokio::time::timeout(Duration::from_secs(1), path_receiver)
        .await
        .expect("transcription engine should receive the request")
        .expect("transcription engine should report its temporary directory");
    assert!(temp_dir.exists());

    request.abort();
    let _ = request.await;
    tokio::task::yield_now().await;

    assert!(!temp_dir.exists());
}

#[tokio::test]
async fn missing_audio_returns_structured_error() {
    let app = build_router(default_test_state(Arc::new(MockHistory::default()), true));
    let response = app
        .oneshot(multipart_request(
            r#"--X
Content-Disposition: form-data; name="profile"

default
--X--
"#,
        ))
        .await
        .unwrap();

    assert_eq!(response.status(), StatusCode::BAD_REQUEST);
    let json = response_json(response).await;
    assert_eq!(json["error"]["code"], "missing_audio");
}

#[tokio::test]
async fn profiles_endpoint_exposes_exact_backend_owned_metadata() {
    let app = build_router(default_test_state(Arc::new(MockHistory::default()), true));
    let response = app
        .oneshot(empty_request(Method::GET, "/v1/profiles"))
        .await
        .unwrap();

    assert_eq!(response.status(), StatusCode::OK);
    let json = response_json(response).await;
    assert_eq!(json["default_profile"], "default");
    let profiles = json["profiles"].as_array().unwrap();
    let ids: Vec<&str> = profiles
        .iter()
        .map(|profile| profile["id"].as_str().unwrap())
        .collect();
    assert_eq!(
        ids,
        [
            "default",
            "casual",
            "very_casual",
            "formal",
            "happy",
            "summary_notes",
        ]
    );
    assert_eq!(profiles[2]["name"], "Very Casual");
    assert_eq!(profiles[5]["name"], "Summary/Notes");
    assert!(profiles.iter().all(|profile| profile["rewrites"] == true));
    assert!(profiles.iter().all(|profile| profile["description"]
        .as_str()
        .is_some_and(|value| !value.is_empty())));
}

#[tokio::test]
async fn history_list_get_delete_exposes_processing_and_delivery_state() {
    let history = Arc::new(MockHistory::default());
    let job = test_job("history text");
    let id = job.id;
    history.insert(&job).await.unwrap();
    let app = build_router(default_test_state(history, false));

    let list = app
        .clone()
        .oneshot(empty_request(Method::GET, "/v1/history?limit=10&offset=0"))
        .await
        .unwrap();
    assert_eq!(list.status(), StatusCode::OK);
    let json = response_json(list).await;
    assert_eq!(json["total"], 1);
    assert_eq!(json["items"][0]["text_preview"], "history text");
    assert_eq!(json["items"][0]["mode"], "standard");
    assert_eq!(json["items"][0]["cleanup_status"], "applied");
    assert!(json["items"][0]["rewrite_error_code"].is_null());
    assert_eq!(json["items"][0]["delivery_status"], "pending");

    let get = app
        .clone()
        .oneshot(empty_request(Method::GET, &format!("/v1/history/{id}")))
        .await
        .unwrap();
    assert_eq!(get.status(), StatusCode::OK);
    let json = response_json(get).await;
    assert_eq!(json["raw_text"], "history text");
    assert_eq!(json["final_text"], "history text");
    assert_eq!(json["cleanup_status"], "applied");

    let delete = app
        .oneshot(empty_request(Method::DELETE, &format!("/v1/history/{id}")))
        .await
        .unwrap();
    assert_eq!(delete.status(), StatusCode::NO_CONTENT);
}

#[tokio::test]
async fn malformed_history_query_uses_structured_error_envelope() {
    let app = build_router(default_test_state(Arc::new(MockHistory::default()), false));
    let response = app
        .oneshot(empty_request(Method::GET, "/v1/history?limit=nope"))
        .await
        .unwrap();

    assert_eq!(response.status(), StatusCode::BAD_REQUEST);
    let json = response_json(response).await;
    assert_eq!(json["error"]["code"], "invalid_request");
    assert_eq!(json["error"]["message"], "Invalid request");
}

#[tokio::test]
async fn delivery_update_accepts_only_terminal_outcomes_and_is_idempotent() {
    let history = Arc::new(MockHistory::default());
    let job = test_job("delivery text");
    let id = job.id;
    history.insert(&job).await.unwrap();
    let app = build_router(default_test_state(history.clone(), false));

    for status in ["inserted", "inserted", "copied_to_clipboard"] {
        let response = app
            .clone()
            .oneshot(delivery_request(id, &format!(r#"{{"status":"{status}"}}"#)))
            .await
            .unwrap();
        assert_eq!(response.status(), StatusCode::OK);
        let json = response_json(response).await;
        assert_eq!(json["id"], id.to_string());
        assert_eq!(json["delivery_status"], status);
    }

    assert_eq!(
        history.jobs.lock().unwrap()[0].delivery_status,
        DeliveryStatus::CopiedToClipboard
    );
}

#[tokio::test]
async fn delivery_update_validation_uses_structured_errors() {
    let history = Arc::new(MockHistory::default());
    let job = test_job("delivery text");
    let id = job.id;
    history.insert(&job).await.unwrap();
    let app = build_router(default_test_state(history, false));

    for body in [
        r#"{"status":"pending"}"#,
        r#"{"status":"unknown"}"#,
        r#"{"status":42}"#,
        r#"{"wrong_field":"inserted"}"#,
        r#"{"status":"inserted","unexpected":true}"#,
        "{",
    ] {
        let response = app
            .clone()
            .oneshot(delivery_request(id, body))
            .await
            .unwrap();
        assert_eq!(response.status(), StatusCode::BAD_REQUEST);
        let json = response_json(response).await;
        assert_eq!(json["error"]["code"], "invalid_request");
    }
}

#[tokio::test]
async fn delivery_update_reports_invalid_and_missing_ids() {
    let app = build_router(default_test_state(Arc::new(MockHistory::default()), false));

    let invalid = app
        .clone()
        .oneshot(json_request(
            Method::PUT,
            "/v1/history/not-a-uuid/delivery",
            r#"{"status":"inserted"}"#,
        ))
        .await
        .unwrap();
    assert_eq!(invalid.status(), StatusCode::BAD_REQUEST);
    assert_eq!(response_json(invalid).await["error"]["code"], "invalid_id");

    let missing_id = Uuid::new_v4();
    let missing = app
        .oneshot(delivery_request(missing_id, r#"{"status":"inserted"}"#))
        .await
        .unwrap();
    assert_eq!(missing.status(), StatusCode::NOT_FOUND);
    assert_eq!(
        response_json(missing).await["error"]["code"],
        "history_not_found"
    );
}

#[tokio::test]
async fn malformed_history_path_uses_structured_error_envelope() {
    let app = build_router(default_test_state(Arc::new(MockHistory::default()), false));
    let response = app
        .oneshot(empty_request(Method::GET, "/v1/history/%FF"))
        .await
        .unwrap();

    assert_eq!(response.status(), StatusCode::BAD_REQUEST);
    let json = response_json(response).await;
    assert_eq!(json["error"]["code"], "invalid_id");
    assert_eq!(json["error"]["message"], "Invalid id");
}

#[tokio::test]
async fn history_disabled_dictation_succeeds_and_delivery_report_is_nonfatal_api_error() {
    let history: Arc<dyn HistoryRepository> = Arc::new(DisabledHistoryRepository);
    let app = build_router(default_test_state(history, true));
    let response = app.clone().oneshot(dictate_request(&[])).await.unwrap();

    assert_eq!(response.status(), StatusCode::OK);
    let json = response_json(response).await;
    assert_eq!(json["cleanup_status"], "applied");
    let id = Uuid::parse_str(json["id"].as_str().unwrap()).unwrap();

    let delivery = app
        .oneshot(delivery_request(id, r#"{"status":"inserted"}"#))
        .await
        .unwrap();
    assert_eq!(delivery.status(), StatusCode::SERVICE_UNAVAILABLE);
    assert_eq!(
        response_json(delivery).await["error"]["code"],
        "history_disabled"
    );
}

#[tokio::test]
async fn health_returns_degraded_shape_with_missing_dependencies() {
    let app = build_router(default_test_state(Arc::new(MockHistory::default()), false));
    let response = app
        .oneshot(empty_request(Method::GET, "/health"))
        .await
        .unwrap();

    assert_eq!(response.status(), StatusCode::OK);
    let json = response_json(response).await;
    assert!(json["status"] == "ok" || json["status"] == "degraded");
    assert!(json["components"]["ffmpeg"].is_string());
    assert_eq!(json["components"]["ollama"], "disabled");
}

fn dictate_request(fields: &[(&str, &str)]) -> Request<Body> {
    let mut body = String::new();
    for (name, value) in fields {
        body.push_str("--X\nContent-Disposition: form-data; name=\"");
        body.push_str(name);
        body.push_str("\"\n\n");
        body.push_str(value);
        body.push('\n');
    }
    body.push_str(
        r#"--X
Content-Disposition: form-data; name="audio"; filename="sample.wav"
Content-Type: audio/wav

audio-bytes
--X--
"#,
    );
    multipart_request(&body)
}

fn multipart_request(body: &str) -> Request<Body> {
    Request::builder()
        .method(Method::POST)
        .uri("/v1/dictate")
        .header("content-type", "multipart/form-data; boundary=X")
        .body(Body::from(body.replace('\n', "\r\n")))
        .unwrap()
}

fn delivery_request(id: Uuid, body: &str) -> Request<Body> {
    json_request(Method::PUT, &format!("/v1/history/{id}/delivery"), body)
}

fn json_request(method: Method, uri: &str, body: &str) -> Request<Body> {
    Request::builder()
        .method(method)
        .uri(uri)
        .header("content-type", "application/json")
        .body(Body::from(body.to_string()))
        .unwrap()
}

fn empty_request(method: Method, uri: &str) -> Request<Body> {
    Request::builder()
        .method(method)
        .uri(uri)
        .body(Body::empty())
        .unwrap()
}

async fn response_json(response: Response<Body>) -> Value {
    let body = response.into_body().collect().await.unwrap().to_bytes();
    serde_json::from_slice(&body).unwrap()
}

fn default_test_state(history: Arc<dyn HistoryRepository>, rewrite_enabled: bool) -> AppState {
    test_state(
        history,
        rewrite_enabled,
        Arc::new(MockRewrite::success(None)),
        Arc::new(MockTranscription::success()),
    )
}

fn test_state(
    history: Arc<dyn HistoryRepository>,
    rewrite_enabled: bool,
    rewrite: Arc<dyn RewriteEngine>,
    transcription: Arc<dyn TranscriptionEngine>,
) -> AppState {
    let mut config = AppConfig::default();
    config.rewrite.enabled = rewrite_enabled;
    AppState {
        config: Arc::new(config),
        audio: Arc::new(MockAudio),
        transcription,
        rewrite,
        history,
        processing_permits: Arc::new(Semaphore::new(1)),
    }
}

struct MockAudio;

#[async_trait]
impl AudioProcessor for MockAudio {
    async fn prepare(&self, upload: UploadedAudio) -> Result<PreparedAudio, AudioError> {
        Ok(PreparedAudio {
            wav_path: upload.input_path.clone(),
            temp_dir: upload.temp_dir,
        })
    }
}

struct TrackingAudio {
    observed_temp_dir: Arc<Mutex<Option<PathBuf>>>,
    fails: bool,
}

impl TrackingAudio {
    fn success(observed_temp_dir: Arc<Mutex<Option<PathBuf>>>) -> Self {
        Self {
            observed_temp_dir,
            fails: false,
        }
    }

    fn failure(observed_temp_dir: Arc<Mutex<Option<PathBuf>>>) -> Self {
        Self {
            observed_temp_dir,
            fails: true,
        }
    }
}

#[async_trait]
impl AudioProcessor for TrackingAudio {
    async fn prepare(&self, upload: UploadedAudio) -> Result<PreparedAudio, AudioError> {
        *self.observed_temp_dir.lock().unwrap() = Some(upload.temp_dir.path().to_path_buf());
        if self.fails {
            Err(AudioError::NoSpeechDetected)
        } else {
            Ok(PreparedAudio {
                wav_path: upload.input_path.clone(),
                temp_dir: upload.temp_dir,
            })
        }
    }
}

struct PendingAudio {
    path_sender: Mutex<Option<oneshot::Sender<PathBuf>>>,
}

#[async_trait]
impl AudioProcessor for PendingAudio {
    async fn prepare(&self, upload: UploadedAudio) -> Result<PreparedAudio, AudioError> {
        if let Some(sender) = self.path_sender.lock().unwrap().take() {
            let _ = sender.send(upload.temp_dir.path().to_path_buf());
        }
        let _keep_upload_alive = upload;
        std::future::pending().await
    }
}

struct MockTranscription {
    fail: bool,
    raw_text: &'static str,
}

impl MockTranscription {
    fn success() -> Self {
        Self {
            fail: false,
            raw_text: "raw text",
        }
    }

    fn failure() -> Self {
        Self {
            fail: true,
            raw_text: "",
        }
    }

    fn blank() -> Self {
        Self {
            fail: false,
            raw_text: " \n\t ",
        }
    }
}

#[async_trait]
impl TranscriptionEngine for MockTranscription {
    async fn transcribe(
        &self,
        _audio: &PreparedAudio,
        _language: &str,
    ) -> Result<TranscriptionResult, TranscriptionError> {
        if self.fail {
            Err(TranscriptionError::Failed)
        } else {
            Ok(TranscriptionResult {
                raw_text: self.raw_text.to_string(),
            })
        }
    }
}

struct PendingTranscription {
    path_sender: Mutex<Option<oneshot::Sender<PathBuf>>>,
}

#[async_trait]
impl TranscriptionEngine for PendingTranscription {
    async fn transcribe(
        &self,
        audio: &PreparedAudio,
        _language: &str,
    ) -> Result<TranscriptionResult, TranscriptionError> {
        if let Some(sender) = self.path_sender.lock().unwrap().take() {
            let _ = sender.send(audio.temp_dir.path().to_path_buf());
        }
        std::future::pending().await
    }
}

#[derive(Clone, Copy)]
enum RewriteFailure {
    OllamaUnavailable,
    ModelUnavailable,
    Timeout,
    Failed,
    InvalidConfig,
}

struct MockRewrite {
    failure: Option<RewriteFailure>,
    calls: AtomicUsize,
    events: Option<Arc<Mutex<Vec<&'static str>>>>,
}

impl MockRewrite {
    fn success(events: Option<Arc<Mutex<Vec<&'static str>>>>) -> Self {
        Self {
            failure: None,
            calls: AtomicUsize::new(0),
            events,
        }
    }

    fn failure(failure: RewriteFailure) -> Self {
        Self {
            failure: Some(failure),
            calls: AtomicUsize::new(0),
            events: None,
        }
    }
}

#[async_trait]
impl RewriteEngine for MockRewrite {
    async fn rewrite(
        &self,
        _raw_text: &str,
        _profile: local_dictation_backend::profiles::Profile,
    ) -> Result<String, RewriteError> {
        self.calls.fetch_add(1, Ordering::SeqCst);
        if let Some(events) = &self.events {
            events.lock().unwrap().push("rewrite");
        }
        match self.failure {
            None => Ok("final text".to_string()),
            Some(RewriteFailure::OllamaUnavailable) => Err(RewriteError::OllamaUnavailable),
            Some(RewriteFailure::ModelUnavailable) => Err(RewriteError::ModelUnavailable),
            Some(RewriteFailure::Timeout) => Err(RewriteError::Timeout(Duration::from_secs(1))),
            Some(RewriteFailure::Failed) => Err(RewriteError::Failed),
            Some(RewriteFailure::InvalidConfig) => Err(RewriteError::InvalidConfig),
        }
    }
}

#[derive(Default)]
struct MockHistory {
    jobs: Mutex<Vec<DictationJob>>,
    inserted_jobs: Mutex<Vec<DictationJob>>,
    events: Option<Arc<Mutex<Vec<&'static str>>>>,
}

impl MockHistory {
    fn with_events(events: Arc<Mutex<Vec<&'static str>>>) -> Self {
        Self {
            jobs: Mutex::new(Vec::new()),
            inserted_jobs: Mutex::new(Vec::new()),
            events: Some(events),
        }
    }
}

#[async_trait]
impl HistoryRepository for MockHistory {
    async fn insert(&self, job: &DictationJob) -> Result<(), HistoryError> {
        if let Some(events) = &self.events {
            events.lock().unwrap().push("insert_pending");
        }
        self.inserted_jobs.lock().unwrap().push(job.clone());
        self.jobs.lock().unwrap().push(job.clone());
        Ok(())
    }

    async fn update_processing(&self, job: &DictationJob) -> Result<bool, HistoryError> {
        if let Some(events) = &self.events {
            events.lock().unwrap().push("update_processing");
        }
        let mut jobs = self.jobs.lock().unwrap();
        let Some(stored) = jobs.iter_mut().find(|stored| stored.id == job.id) else {
            return Ok(false);
        };
        let delivery_status = stored.delivery_status;
        *stored = job.clone();
        stored.delivery_status = delivery_status;
        Ok(true)
    }

    async fn update_delivery(
        &self,
        id: Uuid,
        outcome: DeliveryOutcome,
    ) -> Result<bool, HistoryError> {
        let mut jobs = self.jobs.lock().unwrap();
        let Some(stored) = jobs.iter_mut().find(|job| job.id == id) else {
            return Ok(false);
        };
        stored.delivery_status = DeliveryStatus::from(outcome);
        Ok(true)
    }

    async fn list(&self, _page: HistoryPage) -> Result<HistoryResult, HistoryError> {
        let jobs = self.jobs.lock().unwrap().clone();
        Ok(HistoryResult {
            total: jobs.len() as u64,
            items: jobs,
        })
    }

    async fn get(&self, id: Uuid) -> Result<Option<DictationJob>, HistoryError> {
        Ok(self
            .jobs
            .lock()
            .unwrap()
            .iter()
            .find(|job| job.id == id)
            .cloned())
    }

    async fn delete(&self, id: Uuid) -> Result<bool, HistoryError> {
        let mut jobs = self.jobs.lock().unwrap();
        let before = jobs.len();
        jobs.retain(|job| job.id != id);
        Ok(jobs.len() != before)
    }

    async fn health(&self) -> Result<(), HistoryError> {
        Ok(())
    }
}

fn test_job(text: &str) -> DictationJob {
    DictationJob {
        id: Uuid::new_v4(),
        created_at: Utc::now(),
        mode: DictationMode::Standard,
        profile: "default".to_string(),
        language: "en".to_string(),
        raw_text: text.to_string(),
        final_text: text.to_string(),
        cleanup: CleanupOutcome::Applied,
        delivery_status: DeliveryStatus::Pending,
        timings: Timings {
            transcription_ms: 1,
            rewrite_ms: 0,
            total_ms: 1,
        },
        client_name: None,
        client_platform: None,
    }
}
