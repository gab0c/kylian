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
        CleanupOutcome, ComposeOutcome, DeliveryOutcome, DeliveryStatus, DictationJob,
        DictationMode, DisabledHistoryRepository, HistoryListItem, HistoryPage, HistoryRepository,
        HistoryResult, Timings,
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
    assert_eq!(json["final_text"], "raw text");
    assert_eq!(json["profile"], "default");
    assert_eq!(json["cleanup_status"], "skipped");
    assert!(json["rewrite_error_code"].is_null());
    assert_eq!(json["delivery_status"], "pending");
    assert_eq!(rewrite.rewrite_calls.load(Ordering::SeqCst), 0);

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
            "compose_error_code",
            "compose_status",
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
    assert!(json["compose_status"].is_null());
    assert!(json["compose_error_code"].is_null());

    let inserted = history.inserted_jobs.lock().unwrap();
    assert_eq!(inserted.len(), 1);
    assert_eq!(inserted[0].cleanup, CleanupOutcome::Pending);
    assert_eq!(inserted[0].raw_text, "raw text");
    assert_eq!(inserted[0].final_text, "raw text");
    assert_eq!(inserted[0].delivery_status, DeliveryStatus::Pending);
    drop(inserted);

    let completed = history.jobs.lock().unwrap();
    assert_eq!(completed.len(), 1);
    assert_eq!(completed[0].cleanup, CleanupOutcome::Skipped);
    assert_eq!(completed[0].final_text, "raw text");
    drop(completed);

    assert_eq!(
        *events.lock().unwrap(),
        ["insert_pending", "update_processing"]
    );
}

#[tokio::test]
async fn very_casual_standard_dictation_lowercases_locally_without_ollama() {
    let history = Arc::new(MockHistory::default());
    let rewrite = Arc::new(MockRewrite::success(None));
    let app = build_router(test_state(
        history,
        true,
        rewrite.clone(),
        Arc::new(MockTranscription {
            fail: false,
            raw_text: "Hello WORLD!",
        }),
    ));

    let response = app
        .oneshot(dictate_request(&[("profile", "very_casual")]))
        .await
        .unwrap();

    assert_eq!(response.status(), StatusCode::OK);
    let json = response_json(response).await;
    assert_eq!(json["raw_text"], "Hello WORLD!");
    assert_eq!(json["final_text"], "hello world!");
    assert_eq!(json["cleanup_status"], "applied");
    assert_eq!(rewrite.rewrite_calls.load(Ordering::SeqCst), 0);
}

#[tokio::test]
async fn selected_model_is_forwarded_to_ai_compose() {
    let history = Arc::new(MockHistory::default());
    let rewrite = Arc::new(MockRewrite::success(None));
    let app = build_router(test_state(
        history,
        true,
        rewrite.clone(),
        Arc::new(MockTranscription::success()),
    ));

    let response = app
        .oneshot(dictate_request(&[
            ("mode", "ai_compose"),
            ("model", "qwen2.5:7b"),
        ]))
        .await
        .unwrap();

    assert_eq!(response.status(), StatusCode::OK);
    assert_eq!(
        rewrite.last_compose_model.lock().unwrap().as_deref(),
        Some("qwen2.5:7b")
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
    assert_eq!(rewrite.rewrite_calls.load(Ordering::SeqCst), 0);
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
    assert_eq!(rewrite.rewrite_calls.load(Ordering::SeqCst), 0);
    assert_eq!(
        history.jobs.lock().unwrap()[0].cleanup,
        CleanupOutcome::Skipped
    );
}

#[tokio::test]
async fn cleanup_failures_return_http_200_raw_fallback_and_safe_codes() {
    let history = Arc::new(MockHistory::default());
    let rewrite = Arc::new(MockRewrite::failure(RewriteFailure::Timeout));
    let app = build_router(test_state(
        history.clone(),
        true,
        rewrite.clone(),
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
    assert_eq!(json["cleanup_status"], "skipped");
    assert!(json["rewrite_error_code"].is_null());
    assert_eq!(rewrite.rewrite_calls.load(Ordering::SeqCst), 0);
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
    assert_eq!(
        profiles
            .iter()
            .map(|profile| profile["rewrites"].as_bool().unwrap())
            .collect::<Vec<_>>(),
        [false, false, true, false, false, false]
    );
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
    assert_eq!(json["cleanup_status"], "skipped");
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

#[tokio::test]
async fn ai_compose_success_returns_typed_outcome_and_persists_raw_request_first() {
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
        .oneshot(dictate_request(&[("mode", "ai_compose")]))
        .await
        .unwrap();

    assert_eq!(response.status(), StatusCode::OK);
    let json = response_json(response).await;
    assert_eq!(json["mode"], "ai_compose");
    assert_eq!(json["raw_text"], "raw text");
    assert_eq!(json["final_text"], "composed text");
    assert_eq!(json["profile"], "");
    assert_eq!(json["cleanup_status"], "skipped");
    assert!(json["rewrite_error_code"].is_null());
    assert_eq!(json["compose_status"], "applied");
    assert!(json["compose_error_code"].is_null());
    assert_eq!(json["delivery_status"], "pending");

    // The composition engine receives the complete raw transcript as the
    // request; the client never splits instruction from content.
    assert_eq!(rewrite.compose_calls.load(Ordering::SeqCst), 1);
    assert_eq!(rewrite.rewrite_calls.load(Ordering::SeqCst), 0);
    assert_eq!(
        rewrite.last_compose_request.lock().unwrap().as_deref(),
        Some("raw text")
    );

    {
        let inserted = history.inserted_jobs.lock().unwrap();
        assert_eq!(inserted.len(), 1);
        assert_eq!(inserted[0].mode, DictationMode::AiCompose);
        assert_eq!(inserted[0].compose, Some(ComposeOutcome::Pending));
        assert_eq!(inserted[0].raw_text, "raw text");
        assert_eq!(inserted[0].final_text, "");
        assert_eq!(inserted[0].revision_group_id, inserted[0].id);
        assert_eq!(inserted[0].parent_job_id, None);
        assert_eq!(inserted[0].version, 1);
    }

    assert_eq!(
        *events.lock().unwrap(),
        ["insert_pending", "compose", "update_processing"]
    );
}

#[tokio::test]
async fn ai_compose_failure_keeps_raw_request_absent_final_and_typed_outcome() {
    for (failure, expected_code) in [
        (RewriteFailure::OllamaUnavailable, "ollama_unavailable"),
        (
            RewriteFailure::ModelUnavailable,
            "compose_model_unavailable",
        ),
        (RewriteFailure::Timeout, "compose_timeout"),
        (RewriteFailure::Failed, "compose_failed"),
        (RewriteFailure::InvalidConfig, "compose_failed"),
    ] {
        let history = Arc::new(MockHistory::default());
        let rewrite = Arc::new(MockRewrite::compose_failure(failure));
        let app = build_router(test_state(
            history.clone(),
            true,
            rewrite,
            Arc::new(MockTranscription::success()),
        ));

        let response = app
            .clone()
            .oneshot(dictate_request(&[("mode", "ai_compose")]))
            .await
            .unwrap();

        assert_eq!(response.status(), StatusCode::OK);
        let json = response_json(response).await;
        assert_eq!(json["mode"], "ai_compose");
        assert_eq!(json["raw_text"], "raw text");
        assert_eq!(json["final_text"], "");
        assert_eq!(json["compose_status"], "failed");
        assert_eq!(json["compose_error_code"], expected_code);
        let id = json["id"].as_str().unwrap();

        {
            let jobs = history.jobs.lock().unwrap();
            assert_eq!(jobs.len(), 1);
            assert_eq!(jobs[0].raw_text, "raw text");
            assert_eq!(jobs[0].final_text, "");
            assert_eq!(jobs[0].compose.unwrap().status().as_str(), "failed");
            assert_eq!(
                jobs[0].compose.unwrap().error_code().unwrap().as_str(),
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
        assert_eq!(history_json["final_text"], "");
        assert_eq!(history_json["compose_status"], "failed");
        assert_eq!(history_json["compose_error_code"], expected_code);
    }
}

#[tokio::test]
async fn ai_compose_rejects_standard_only_fields_and_unknown_modes() {
    let history = Arc::new(MockHistory::default());
    let rewrite = Arc::new(MockRewrite::success(None));
    let app = build_router(test_state(
        history.clone(),
        true,
        rewrite.clone(),
        Arc::new(MockTranscription::success()),
    ));

    for fields in [
        vec![("mode", "ai_compose"), ("profile", "default")],
        vec![("mode", "ai_compose"), ("rewrite", "true")],
        vec![("mode", "ai_compose"), ("rewrite", "false")],
        vec![("model", "qwen2.5:7b")],
        vec![("mode", "compose")],
        vec![("mode", "ai_compose"), ("mode", "standard")],
    ] {
        let response = app.clone().oneshot(dictate_request(&fields)).await.unwrap();
        assert_eq!(
            response.status(),
            StatusCode::BAD_REQUEST,
            "fields: {fields:?}"
        );
        let json = response_json(response).await;
        assert_eq!(json["error"]["code"], "invalid_request");
    }

    assert_eq!(rewrite.compose_calls.load(Ordering::SeqCst), 0);
    assert_eq!(rewrite.rewrite_calls.load(Ordering::SeqCst), 0);
    assert!(history.jobs.lock().unwrap().is_empty());
}

#[tokio::test]
async fn ai_compose_requires_the_enabled_ai_engine() {
    let history = Arc::new(MockHistory::default());
    let rewrite = Arc::new(MockRewrite::success(None));
    let app = build_router(test_state(
        history.clone(),
        false,
        rewrite.clone(),
        Arc::new(MockTranscription::success()),
    ));

    let response = app
        .oneshot(dictate_request(&[("mode", "ai_compose")]))
        .await
        .unwrap();

    assert_eq!(response.status(), StatusCode::SERVICE_UNAVAILABLE);
    let json = response_json(response).await;
    assert_eq!(json["error"]["code"], "ai_engine_disabled");
    assert_eq!(rewrite.compose_calls.load(Ordering::SeqCst), 0);
    assert!(history.jobs.lock().unwrap().is_empty());
}

#[tokio::test]
async fn regenerate_standard_with_original_profile_creates_linked_version() {
    let history = Arc::new(MockHistory::default());
    let source = test_job("original raw");
    let source_id = source.id;
    history.insert(&source).await.unwrap();
    let rewrite = Arc::new(MockRewrite::success(None));
    let app = build_router(test_state(
        history.clone(),
        true,
        rewrite.clone(),
        Arc::new(MockTranscription::success()),
    ));

    let response = app
        .oneshot(json_request(
            Method::POST,
            &format!("/v1/history/{source_id}/regenerate"),
            r#"{"edited_text":null,"profile":null}"#,
        ))
        .await
        .unwrap();

    assert_eq!(response.status(), StatusCode::OK);
    let json = response_json(response).await;
    assert_eq!(json["mode"], "standard");
    assert_eq!(json["profile"], "default");
    assert_eq!(json["raw_text"], "original raw");
    assert_eq!(json["final_text"], "original raw");
    assert_eq!(json["cleanup_status"], "skipped");
    assert_eq!(json["version"], 2);
    assert_eq!(json["revision_group_id"], source_id.to_string());
    assert_eq!(json["parent_job_id"], source_id.to_string());
    assert!(json["compose_status"].is_null());

    let versions = json["versions"].as_array().unwrap();
    assert_eq!(versions.len(), 2);
    assert_eq!(versions[0]["id"], source_id.to_string());
    assert_eq!(versions[0]["version"], 1);
    assert_eq!(versions[1]["version"], 2);

    // Standard regeneration uses local profile behavior and never calls Ollama.
    assert_eq!(rewrite.rewrite_calls.load(Ordering::SeqCst), 0);
    assert_eq!(rewrite.compose_calls.load(Ordering::SeqCst), 0);

    // The original record is never mutated.
    let original = history.get(source_id).await.unwrap().unwrap();
    assert_eq!(original.raw_text, "original raw");
    assert_eq!(original.version, 1);
    assert_eq!(original.parent_job_id, None);
}

#[tokio::test]
async fn regenerate_standard_with_another_profile_uses_that_profile() {
    let history = Arc::new(MockHistory::default());
    let source = test_job("meeting notes raw");
    let source_id = source.id;
    history.insert(&source).await.unwrap();
    let rewrite = Arc::new(MockRewrite::success(None));
    let app = build_router(test_state(
        history.clone(),
        true,
        rewrite.clone(),
        Arc::new(MockTranscription::success()),
    ));

    let response = app
        .oneshot(json_request(
            Method::POST,
            &format!("/v1/history/{source_id}/regenerate"),
            r#"{"edited_text":null,"profile":"summary_notes"}"#,
        ))
        .await
        .unwrap();

    assert_eq!(response.status(), StatusCode::OK);
    let json = response_json(response).await;
    assert_eq!(json["profile"], "summary_notes");
    assert_eq!(json["final_text"], "meeting notes raw");
    assert_eq!(json["cleanup_status"], "skipped");
    assert_eq!(rewrite.rewrite_calls.load(Ordering::SeqCst), 0);
}

#[tokio::test]
async fn regenerate_standard_uses_local_profile_without_ai() {
    let history = Arc::new(MockHistory::default());
    let source = test_job("fragile raw");
    let source_id = source.id;
    history.insert(&source).await.unwrap();
    let rewrite = Arc::new(MockRewrite::failure(RewriteFailure::Timeout));
    let app = build_router(test_state(
        history.clone(),
        true,
        rewrite.clone(),
        Arc::new(MockTranscription::success()),
    ));

    let response = app
        .oneshot(json_request(
            Method::POST,
            &format!("/v1/history/{source_id}/regenerate"),
            r#"{"edited_text":null,"profile":"formal"}"#,
        ))
        .await
        .unwrap();

    assert_eq!(response.status(), StatusCode::OK);
    let json = response_json(response).await;
    assert_eq!(json["cleanup_status"], "skipped");
    assert!(json["rewrite_error_code"].is_null());
    assert_eq!(json["final_text"], "fragile raw");
    assert_eq!(json["raw_text"], "fragile raw");
    assert_eq!(json["version"], 2);
    assert_eq!(rewrite.rewrite_calls.load(Ordering::SeqCst), 0);
}

#[tokio::test]
async fn regenerate_ai_compose_success_ignores_profiles() {
    let history = Arc::new(MockHistory::default());
    let mut source = test_job("turn this into a list: milk, eggs");
    source.mode = DictationMode::AiCompose;
    source.profile = String::new();
    source.compose = Some(ComposeOutcome::Applied);
    let source_id = source.id;
    history.insert(&source).await.unwrap();
    let rewrite = Arc::new(MockRewrite::success(None));
    let app = build_router(test_state(
        history.clone(),
        true,
        rewrite.clone(),
        Arc::new(MockTranscription::success()),
    ));

    let response = app
        .oneshot(json_request(
            Method::POST,
            &format!("/v1/history/{source_id}/regenerate"),
            r#"{"edited_text":null,"profile":null}"#,
        ))
        .await
        .unwrap();

    assert_eq!(response.status(), StatusCode::OK);
    let json = response_json(response).await;
    assert_eq!(json["mode"], "ai_compose");
    assert_eq!(json["profile"], "");
    assert_eq!(json["compose_status"], "applied");
    assert_eq!(json["final_text"], "composed text");
    assert_eq!(json["cleanup_status"], "skipped");
    assert_eq!(json["version"], 2);
    assert_eq!(rewrite.compose_calls.load(Ordering::SeqCst), 1);
    assert_eq!(rewrite.rewrite_calls.load(Ordering::SeqCst), 0);
    assert_eq!(
        rewrite.last_compose_request.lock().unwrap().as_deref(),
        Some("turn this into a list: milk, eggs")
    );
}

#[tokio::test]
async fn regenerate_ai_compose_failure_preserves_failed_version_and_raw_request() {
    let history = Arc::new(MockHistory::default());
    let mut source = test_job("write an apology to sam");
    source.mode = DictationMode::AiCompose;
    source.profile = String::new();
    source.compose = Some(ComposeOutcome::Failed(
        local_dictation_backend::history::ComposeErrorCode::OllamaUnavailable,
    ));
    let source_id = source.id;
    history.insert(&source).await.unwrap();
    let rewrite = Arc::new(MockRewrite::compose_failure(
        RewriteFailure::OllamaUnavailable,
    ));
    let app = build_router(test_state(
        history.clone(),
        true,
        rewrite,
        Arc::new(MockTranscription::success()),
    ));

    let response = app
        .oneshot(json_request(
            Method::POST,
            &format!("/v1/history/{source_id}/regenerate"),
            r#"{"edited_text":null,"profile":null}"#,
        ))
        .await
        .unwrap();

    assert_eq!(response.status(), StatusCode::OK);
    let json = response_json(response).await;
    assert_eq!(json["compose_status"], "failed");
    assert_eq!(json["compose_error_code"], "ollama_unavailable");
    assert_eq!(json["final_text"], "");
    assert_eq!(json["raw_text"], "write an apology to sam");
    assert_eq!(json["version"], 2);
    assert_eq!(history.jobs.lock().unwrap().len(), 2);
}

#[tokio::test]
async fn regenerate_with_edited_text_stores_edit_only_on_the_new_version() {
    let history = Arc::new(MockHistory::default());
    let source = test_job("original raw");
    let source_id = source.id;
    history.insert(&source).await.unwrap();
    let rewrite = Arc::new(MockRewrite::success(None));
    let app = build_router(test_state(
        history.clone(),
        true,
        rewrite.clone(),
        Arc::new(MockTranscription::success()),
    ));

    let response = app
        .clone()
        .oneshot(json_request(
            Method::POST,
            &format!("/v1/history/{source_id}/regenerate"),
            r#"{"edited_text":"edited raw words","profile":"casual"}"#,
        ))
        .await
        .unwrap();

    assert_eq!(response.status(), StatusCode::OK);
    let json = response_json(response).await;
    assert_eq!(json["raw_text"], "edited raw words");
    assert_eq!(json["version"], 2);

    let original = app
        .oneshot(empty_request(
            Method::GET,
            &format!("/v1/history/{source_id}"),
        ))
        .await
        .unwrap();
    let original_json = response_json(original).await;
    assert_eq!(original_json["raw_text"], "original raw");
    assert_eq!(original_json["profile"], "default");
    assert_eq!(original_json["version"], 1);
    assert_eq!(original_json["versions"].as_array().unwrap().len(), 2);
}

#[tokio::test]
async fn regenerate_validates_source_mode_and_inputs() {
    let history = Arc::new(MockHistory::default());
    let standard = test_job("standard raw");
    let standard_id = standard.id;
    history.insert(&standard).await.unwrap();
    let mut compose = test_job("compose raw");
    compose.mode = DictationMode::AiCompose;
    compose.profile = String::new();
    compose.compose = Some(ComposeOutcome::Applied);
    let compose_id = compose.id;
    history.insert(&compose).await.unwrap();
    let app = build_router(default_test_state(history.clone(), true));

    let oversized = "x".repeat(16 * 1024 + 1);
    let cases: Vec<(String, String)> = vec![
        // Unknown fields.
        (
            format!("/v1/history/{standard_id}/regenerate"),
            r#"{"edited_text":null,"profile":null,"extra":true}"#.to_string(),
        ),
        // Empty and whitespace-only edits.
        (
            format!("/v1/history/{standard_id}/regenerate"),
            r#"{"edited_text":"","profile":null}"#.to_string(),
        ),
        (
            format!("/v1/history/{standard_id}/regenerate"),
            r#"{"edited_text":"   ","profile":null}"#.to_string(),
        ),
        // Oversized edits.
        (
            format!("/v1/history/{standard_id}/regenerate"),
            format!(r#"{{"edited_text":"{oversized}","profile":null}}"#),
        ),
        // Invalid profile for Standard Dictation.
        (
            format!("/v1/history/{standard_id}/regenerate"),
            r#"{"edited_text":null,"profile":"raw"}"#.to_string(),
        ),
        // A profile never applies to AI Compose.
        (
            format!("/v1/history/{compose_id}/regenerate"),
            r#"{"edited_text":null,"profile":"default"}"#.to_string(),
        ),
        // Malformed JSON.
        (
            format!("/v1/history/{standard_id}/regenerate"),
            "{".to_string(),
        ),
    ];

    for (uri, body) in cases {
        let response = app
            .clone()
            .oneshot(json_request(Method::POST, &uri, &body))
            .await
            .unwrap();
        assert_eq!(response.status(), StatusCode::BAD_REQUEST, "{uri} {body}");
        let code = response_json(response).await["error"]["code"]
            .as_str()
            .unwrap()
            .to_string();
        assert!(
            code == "invalid_request" || code == "invalid_profile",
            "unexpected code {code} for {body}"
        );
    }

    // Nothing was regenerated.
    assert_eq!(history.jobs.lock().unwrap().len(), 2);

    let missing = app
        .clone()
        .oneshot(json_request(
            Method::POST,
            &format!("/v1/history/{}/regenerate", Uuid::new_v4()),
            r#"{"edited_text":null,"profile":null}"#,
        ))
        .await
        .unwrap();
    assert_eq!(missing.status(), StatusCode::NOT_FOUND);
    assert_eq!(
        response_json(missing).await["error"]["code"],
        "history_not_found"
    );

    let invalid = app
        .oneshot(json_request(
            Method::POST,
            "/v1/history/not-a-uuid/regenerate",
            r#"{"edited_text":null,"profile":null}"#,
        ))
        .await
        .unwrap();
    assert_eq!(invalid.status(), StatusCode::BAD_REQUEST);
    assert_eq!(response_json(invalid).await["error"]["code"], "invalid_id");
}

#[tokio::test]
async fn regenerate_requires_the_enabled_ai_engine() {
    let history = Arc::new(MockHistory::default());
    let mut source = test_job("original raw");
    source.mode = DictationMode::AiCompose;
    source.profile = String::new();
    source.compose = Some(ComposeOutcome::Applied);
    let source_id = source.id;
    history.insert(&source).await.unwrap();
    let rewrite = Arc::new(MockRewrite::success(None));
    let app = build_router(test_state(
        history.clone(),
        false,
        rewrite.clone(),
        Arc::new(MockTranscription::success()),
    ));

    let response = app
        .oneshot(json_request(
            Method::POST,
            &format!("/v1/history/{source_id}/regenerate"),
            r#"{"edited_text":null,"profile":null}"#,
        ))
        .await
        .unwrap();

    assert_eq!(response.status(), StatusCode::SERVICE_UNAVAILABLE);
    let json = response_json(response).await;
    assert_eq!(json["error"]["code"], "ai_engine_disabled");
    assert_eq!(rewrite.rewrite_calls.load(Ordering::SeqCst), 0);
    assert_eq!(rewrite.compose_calls.load(Ordering::SeqCst), 0);
    assert_eq!(history.jobs.lock().unwrap().len(), 1);
}

#[tokio::test]
async fn history_detail_exposes_version_linkage() {
    let history = Arc::new(MockHistory::default());
    let job = test_job("linkage text");
    let id = job.id;
    history.insert(&job).await.unwrap();
    let app = build_router(default_test_state(history, false));

    let response = app
        .oneshot(empty_request(Method::GET, &format!("/v1/history/{id}")))
        .await
        .unwrap();
    assert_eq!(response.status(), StatusCode::OK);
    let json = response_json(response).await;
    assert_eq!(json["revision_group_id"], id.to_string());
    assert!(json["parent_job_id"].is_null());
    assert_eq!(json["version"], 1);
    assert!(json["compose_status"].is_null());
    assert!(json["compose_error_code"].is_null());
    let versions = json["versions"].as_array().unwrap();
    assert_eq!(versions.len(), 1);
    assert_eq!(versions[0]["id"], id.to_string());
    assert_eq!(versions[0]["version"], 1);
    assert!(versions[0]["created_at"].is_string());
}

#[tokio::test]
async fn history_list_summaries_expose_version_and_compose_metadata() {
    let history = Arc::new(MockHistory::default());
    let mut job = test_job("compose summary text");
    job.mode = DictationMode::AiCompose;
    job.profile = String::new();
    job.final_text = String::new();
    job.compose = Some(ComposeOutcome::Failed(
        local_dictation_backend::history::ComposeErrorCode::ComposeFailed,
    ));
    let id = job.id;
    history.insert(&job).await.unwrap();
    let app = build_router(default_test_state(history, false));

    let response = app
        .oneshot(empty_request(Method::GET, "/v1/history?limit=10&offset=0"))
        .await
        .unwrap();
    assert_eq!(response.status(), StatusCode::OK);
    let json = response_json(response).await;
    let item = &json["items"][0];
    assert_eq!(item["id"], id.to_string());
    assert_eq!(item["mode"], "ai_compose");
    // A failed compose has no final output, so the raw request is the preview.
    assert_eq!(item["text_preview"], "compose summary text");
    assert_eq!(item["compose_status"], "failed");
    assert_eq!(item["compose_error_code"], "compose_failed");
    assert_eq!(item["revision_group_id"], id.to_string());
    assert_eq!(item["version"], 1);
    assert_eq!(item["version_count"], 1);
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
        vocabulary: None,
        processing_permits: Arc::new(Semaphore::new(1)),
        started_at: std::time::Instant::now(),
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
        _vocabulary: &[String],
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
        _vocabulary: &[String],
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
    rewrite_failure: Option<RewriteFailure>,
    compose_failure: Option<RewriteFailure>,
    rewrite_calls: AtomicUsize,
    compose_calls: AtomicUsize,
    last_rewrite_profile: Mutex<Option<local_dictation_backend::profiles::Profile>>,
    last_compose_request: Mutex<Option<String>>,
    last_rewrite_model: Mutex<Option<String>>,
    last_compose_model: Mutex<Option<String>>,
    events: Option<Arc<Mutex<Vec<&'static str>>>>,
}

impl MockRewrite {
    fn success(events: Option<Arc<Mutex<Vec<&'static str>>>>) -> Self {
        Self {
            rewrite_failure: None,
            compose_failure: None,
            rewrite_calls: AtomicUsize::new(0),
            compose_calls: AtomicUsize::new(0),
            last_rewrite_profile: Mutex::new(None),
            last_compose_request: Mutex::new(None),
            last_rewrite_model: Mutex::new(None),
            last_compose_model: Mutex::new(None),
            events,
        }
    }

    fn failure(failure: RewriteFailure) -> Self {
        Self {
            rewrite_failure: Some(failure),
            ..Self::success(None)
        }
    }

    fn compose_failure(failure: RewriteFailure) -> Self {
        Self {
            compose_failure: Some(failure),
            ..Self::success(None)
        }
    }

    fn failure_result(failure: RewriteFailure) -> RewriteError {
        match failure {
            RewriteFailure::OllamaUnavailable => RewriteError::OllamaUnavailable,
            RewriteFailure::ModelUnavailable => RewriteError::ModelUnavailable,
            RewriteFailure::Timeout => RewriteError::Timeout(Duration::from_secs(1)),
            RewriteFailure::Failed => RewriteError::Failed,
            RewriteFailure::InvalidConfig => RewriteError::InvalidConfig,
        }
    }
}

#[async_trait]
impl RewriteEngine for MockRewrite {
    async fn rewrite(
        &self,
        _raw_text: &str,
        profile: local_dictation_backend::profiles::Profile,
    ) -> Result<String, RewriteError> {
        self.rewrite_calls.fetch_add(1, Ordering::SeqCst);
        *self.last_rewrite_profile.lock().unwrap() = Some(profile);
        if let Some(events) = &self.events {
            events.lock().unwrap().push("rewrite");
        }
        match self.rewrite_failure {
            None => Ok("final text".to_string()),
            Some(failure) => Err(Self::failure_result(failure)),
        }
    }

    async fn compose(&self, request: &str) -> Result<String, RewriteError> {
        self.compose_calls.fetch_add(1, Ordering::SeqCst);
        *self.last_compose_request.lock().unwrap() = Some(request.to_string());
        if let Some(events) = &self.events {
            events.lock().unwrap().push("compose");
        }
        match self.compose_failure {
            None => Ok("composed text".to_string()),
            Some(failure) => Err(Self::failure_result(failure)),
        }
    }

    async fn rewrite_with_model(
        &self,
        raw_text: &str,
        profile: local_dictation_backend::profiles::Profile,
        model: Option<&str>,
    ) -> Result<String, RewriteError> {
        *self.last_rewrite_model.lock().unwrap() = model.map(ToOwned::to_owned);
        self.rewrite(raw_text, profile).await
    }

    async fn compose_with_model(
        &self,
        request: &str,
        model: Option<&str>,
    ) -> Result<String, RewriteError> {
        *self.last_compose_model.lock().unwrap() = model.map(ToOwned::to_owned);
        self.compose(request).await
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
        let total = jobs
            .iter()
            .map(|job| job.revision_group_id)
            .collect::<std::collections::BTreeSet<_>>()
            .len() as u64;
        let items = jobs
            .into_iter()
            .map(|job| HistoryListItem {
                version_count: 1,
                job,
            })
            .collect();
        Ok(HistoryResult { items, total })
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

    async fn list_versions(
        &self,
        revision_group_id: Uuid,
    ) -> Result<Vec<DictationJob>, HistoryError> {
        let mut versions: Vec<DictationJob> = self
            .jobs
            .lock()
            .unwrap()
            .iter()
            .filter(|job| job.revision_group_id == revision_group_id)
            .cloned()
            .collect();
        versions.sort_by_key(|job| job.version);
        Ok(versions)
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
    let id = Uuid::new_v4();
    DictationJob {
        id,
        created_at: Utc::now(),
        mode: DictationMode::Standard,
        profile: "default".to_string(),
        language: "en".to_string(),
        raw_text: text.to_string(),
        final_text: text.to_string(),
        cleanup: CleanupOutcome::Applied,
        compose: None,
        delivery_status: DeliveryStatus::Pending,
        timings: Timings {
            transcription_ms: 1,
            rewrite_ms: 0,
            total_ms: 1,
        },
        client_name: None,
        client_platform: None,
        revision_group_id: id,
        parent_job_id: None,
        version: 1,
    }
}

#[derive(Default)]
struct CapturedTranscription(Mutex<Vec<Vec<String>>>);

#[async_trait]
impl TranscriptionEngine for CapturedTranscription {
    async fn transcribe(
        &self,
        _audio: &PreparedAudio,
        _language: &str,
        vocabulary: &[String],
    ) -> Result<TranscriptionResult, TranscriptionError> {
        self.0.lock().unwrap().push(vocabulary.to_vec());
        Ok(TranscriptionResult {
            raw_text: "spoken request".into(),
        })
    }
}

#[tokio::test]
async fn vocabulary_changes_reach_only_new_audio_and_never_the_ai_or_history() {
    let dir = tempfile::tempdir().unwrap();
    let mut config = AppConfig::default();
    config.history.database_path = dir.path().join("db").display().to_string();
    let mut state = AppState::production(config).await.unwrap();
    let transcriber = Arc::new(CapturedTranscription::default());
    let rewrite = Arc::new(MockRewrite::success(None));
    state.transcription = transcriber.clone();
    state.rewrite = rewrite.clone();
    state.audio = Arc::new(MockAudio);
    let app = build_router(state.clone());
    let repo = state.vocabulary().unwrap();
    let id = repo.add("private term").await.unwrap().item.id;
    for fields in [vec![], vec![("rewrite", "false")]] {
        let response = app.clone().oneshot(dictate_request(&fields)).await.unwrap();
        assert_eq!(response.status(), StatusCode::OK);
        assert_eq!(response_json(response).await["raw_text"], "spoken request");
    }
    assert_eq!(rewrite.rewrite_calls.load(Ordering::SeqCst), 0);
    assert_eq!(rewrite.compose_calls.load(Ordering::SeqCst), 0);
    repo.update(id, "other term").await.unwrap();
    let response = app
        .clone()
        .oneshot(dictate_request(&[("mode", "ai_compose")]))
        .await
        .unwrap();
    let result = response_json(response).await;
    assert_eq!(result["compose_status"], "applied");
    assert_eq!(
        rewrite
            .last_compose_request
            .lock()
            .unwrap()
            .take()
            .as_deref(),
        Some("spoken request")
    );
    let uri = format!("/v1/history/{}", result["id"].as_str().unwrap());
    let history = response_json(
        app.clone()
            .oneshot(empty_request(Method::GET, &uri))
            .await
            .unwrap(),
    )
    .await;
    assert_eq!(history["raw_text"], "spoken request");
    assert!(!history.to_string().contains("other term"));
    repo.add("new term").await.unwrap();
    let regenerated = app
        .clone()
        .oneshot(json_request(
            Method::POST,
            &format!("{uri}/regenerate"),
            "{}",
        ))
        .await
        .unwrap();
    assert_eq!(regenerated.status(), StatusCode::OK);
    assert_eq!(
        rewrite
            .last_compose_request
            .lock()
            .unwrap()
            .take()
            .as_deref(),
        Some("spoken request")
    );
    repo.clear().await.unwrap();
    let response = app.oneshot(dictate_request(&[])).await.unwrap();
    assert_eq!(response.status(), StatusCode::OK);
    assert_eq!(
        *transcriber.0.lock().unwrap(),
        vec![
            vec!["private term"],
            vec!["private term"],
            vec!["other term"],
            vec![]
        ]
    );
}

#[tokio::test]
async fn storage_open_or_read_failure_does_not_block_history_disabled_dictation() {
    let dir = tempfile::tempdir().unwrap();
    for open_failure in [true, false] {
        let mut config = AppConfig::default();
        config.history.enabled = false;
        config.rewrite.enabled = false;
        let path = if open_failure {
            dir.path().to_owned()
        } else {
            dir.path().join("db")
        };
        config.history.database_path = path.display().to_string();
        let mut state = AppState::production(config).await.unwrap();
        assert_eq!(state.vocabulary.is_none(), open_failure);
        if !open_failure {
            state
                .vocabulary()
                .unwrap()
                .add("private term")
                .await
                .unwrap();
            let pool = sqlx::SqlitePool::connect_with(
                sqlx::sqlite::SqliteConnectOptions::new().filename(path),
            )
            .await
            .unwrap();
            sqlx::query("DROP TABLE vocabulary")
                .execute(&pool)
                .await
                .unwrap();
        }
        let transcriber = Arc::new(CapturedTranscription::default());
        state.transcription = transcriber.clone();
        state.audio = Arc::new(MockAudio);
        let app = build_router(state);
        for request in [
            empty_request(Method::GET, "/v1/vocabulary"),
            json_request(Method::POST, "/v1/vocabulary", r#"{"term":"secret"}"#),
        ] {
            let response = app.clone().oneshot(request).await.unwrap();
            assert_eq!(response.status(), StatusCode::SERVICE_UNAVAILABLE);
            assert_eq!(
                response_json(response).await["error"]["code"],
                "vocabulary_unavailable"
            );
        }
        let health = response_json(
            app.clone()
                .oneshot(empty_request(Method::GET, "/health"))
                .await
                .unwrap(),
        )
        .await;
        assert_eq!(health["components"]["vocabulary"], "unavailable");
        let response = app.oneshot(dictate_request(&[])).await.unwrap();
        assert_eq!(response.status(), StatusCode::OK);
        assert_eq!(*transcriber.0.lock().unwrap(), [Vec::<String>::new()]);
    }
}

#[cfg(unix)]
#[tokio::test]
async fn unsupported_whisper_continues_and_reports_hint_capability() {
    use std::os::unix::fs::PermissionsExt;
    let dir = tempfile::tempdir().unwrap();
    let binary = dir.path().join("fake-cli");
    std::fs::write(
        &binary,
        r#"#!/bin/sh
if [ "$1" = "--help" ]; then echo '--carry-initial-prompt'; exit 0; fi
while [ "$#" -gt 0 ]; do
    case "$1" in
        --prompt) exit 1 ;;
        --output-file) shift; out="$1" ;;
    esac
    shift
done
echo 'Killian' > "$out.txt"
"#,
    )
    .unwrap();
    std::fs::set_permissions(&binary, std::fs::Permissions::from_mode(0o700)).unwrap();
    for engine in ["whisper_cpp", "parakeet"] {
        let mut config = AppConfig::default();
        config.history.database_path = dir.path().join(engine).display().to_string();
        config.rewrite.enabled = false;
        config.transcription.binary_path = binary.display().to_string();
        config.transcription.model_path = binary.display().to_string();
        config.transcription.engine = engine.into();
        let mut state = AppState::production(config).await.unwrap();
        state.audio = Arc::new(MockAudio);
        state.vocabulary().unwrap().add("Kylian").await.unwrap();
        let app = build_router(state);
        let health = response_json(
            app.clone()
                .oneshot(empty_request(Method::GET, "/health"))
                .await
                .unwrap(),
        )
        .await;
        assert_eq!(health["components"]["vocabulary"], "ready");
        let parakeet = engine == "parakeet";
        assert_eq!(
            health["components"]["vocabulary_hinting"],
            if parakeet { "ready" } else { "unavailable" }
        );
        let response = app.oneshot(dictate_request(&[])).await.unwrap();
        assert_eq!(response.status(), StatusCode::OK);
        assert_eq!(
            response_json(response).await["raw_text"],
            if parakeet { "Kylian" } else { "Killian" }
        );
    }
}
