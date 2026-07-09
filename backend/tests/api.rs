use std::sync::{Arc, Mutex};

use async_trait::async_trait;
use axum::{
    body::Body,
    http::{Method, Request, StatusCode},
};
use chrono::Utc;
use http_body_util::BodyExt;
use local_dictation_backend::{
    audio::{AudioProcessor, PreparedAudio, UploadedAudio},
    build_router,
    config::AppConfig,
    errors::{AudioError, HistoryError, RewriteError, TranscriptionError},
    history::{DictationJob, HistoryPage, HistoryRepository, HistoryResult},
    rewrite::RewriteEngine,
    transcription::{TranscriptionEngine, TranscriptionResult},
    AppState,
};
use serde_json::Value;
use tokio::sync::Semaphore;
use tower::ServiceExt;
use uuid::Uuid;

#[tokio::test]
async fn dictate_success_with_rewrite_persists_history() {
    let history = Arc::new(MockHistory::default());
    let app = build_router(test_state(history.clone(), true));
    let response = app
        .oneshot(multipart_request(
            r#"--X
Content-Disposition: form-data; name="audio"; filename="sample.webm"
Content-Type: audio/webm

audio-bytes
--X
Content-Disposition: form-data; name="profile"

default
--X
Content-Disposition: form-data; name="client_metadata"

{"name":"test-client","platform":"macos"}
--X--
"#,
        ))
        .await
        .unwrap();

    assert_eq!(response.status(), StatusCode::OK);
    let body = response.into_body().collect().await.unwrap().to_bytes();
    let json: Value = serde_json::from_slice(&body).unwrap();
    assert_eq!(json["raw_text"], "raw text");
    assert_eq!(json["final_text"], "final text");
    assert_eq!(history.jobs.lock().unwrap().len(), 1);
}

#[tokio::test]
async fn dictate_raw_profile_skips_rewrite() {
    let history = Arc::new(MockHistory::default());
    let app = build_router(test_state(history, true));
    let response = app
        .oneshot(multipart_request(
            r#"--X
Content-Disposition: form-data; name="audio"; filename="sample.wav"
Content-Type: audio/wav

audio-bytes
--X
Content-Disposition: form-data; name="profile"

raw
--X--
"#,
        ))
        .await
        .unwrap();
    let body = response.into_body().collect().await.unwrap().to_bytes();
    let json: Value = serde_json::from_slice(&body).unwrap();
    assert_eq!(json["final_text"], "raw text");
    assert_eq!(json["timings"]["rewrite_ms"], 0);
}

#[tokio::test]
async fn rewrite_failure_does_not_persist_history() {
    let history = Arc::new(MockHistory::default());
    let app = build_router(test_state_with_rewrite(
        history.clone(),
        true,
        Arc::new(MockRewrite { fail: true }),
    ));
    let response = app
        .oneshot(multipart_request(
            r#"--X
Content-Disposition: form-data; name="audio"; filename="sample.wav"
Content-Type: audio/wav

audio-bytes
--X--
"#,
        ))
        .await
        .unwrap();

    assert_eq!(response.status(), StatusCode::INTERNAL_SERVER_ERROR);
    assert_eq!(history.jobs.lock().unwrap().len(), 0);
}

#[tokio::test]
async fn missing_audio_returns_structured_error() {
    let app = build_router(test_state(Arc::new(MockHistory::default()), true));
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
    let body = response.into_body().collect().await.unwrap().to_bytes();
    let json: Value = serde_json::from_slice(&body).unwrap();
    assert_eq!(json["error"]["code"], "missing_audio");
}

#[tokio::test]
async fn health_returns_degraded_shape_with_missing_dependencies() {
    let app = build_router(test_state(Arc::new(MockHistory::default()), false));
    let response = app
        .oneshot(empty_request(Method::GET, "/health"))
        .await
        .unwrap();
    assert_eq!(response.status(), StatusCode::OK);
    let body = response.into_body().collect().await.unwrap().to_bytes();
    let json: Value = serde_json::from_slice(&body).unwrap();
    assert!(json["status"] == "ok" || json["status"] == "degraded");
    assert!(json["components"]["ffmpeg"].is_string());
    assert_eq!(json["components"]["ollama"], "disabled");
}

#[tokio::test]
async fn history_list_get_delete_routes_work() {
    let history = Arc::new(MockHistory::default());
    let job = test_job("history text");
    let id = job.id;
    history.insert(&job).await.unwrap();
    let app = build_router(test_state(history, false));

    let list = app
        .clone()
        .oneshot(empty_request(Method::GET, "/v1/history?limit=10&offset=0"))
        .await
        .unwrap();
    assert_eq!(list.status(), StatusCode::OK);
    let body = list.into_body().collect().await.unwrap().to_bytes();
    let json: Value = serde_json::from_slice(&body).unwrap();
    assert_eq!(json["total"], 1);
    assert_eq!(json["items"][0]["text_preview"], "history text");

    let get = app
        .clone()
        .oneshot(empty_request(Method::GET, &format!("/v1/history/{id}")))
        .await
        .unwrap();
    assert_eq!(get.status(), StatusCode::OK);

    let delete = app
        .oneshot(empty_request(Method::DELETE, &format!("/v1/history/{id}")))
        .await
        .unwrap();
    assert_eq!(delete.status(), StatusCode::NO_CONTENT);
}

fn multipart_request(body: &str) -> Request<Body> {
    Request::builder()
        .method("POST")
        .uri("/v1/dictate")
        .header("content-type", "multipart/form-data; boundary=X")
        .body(Body::from(body.replace('\n', "\r\n")))
        .unwrap()
}

fn empty_request(method: Method, uri: &str) -> Request<Body> {
    Request::builder()
        .method(method)
        .uri(uri)
        .body(Body::empty())
        .unwrap()
}

fn test_state(history: Arc<MockHistory>, rewrite_enabled: bool) -> AppState {
    test_state_with_rewrite(
        history,
        rewrite_enabled,
        Arc::new(MockRewrite { fail: false }),
    )
}

fn test_state_with_rewrite(
    history: Arc<MockHistory>,
    rewrite_enabled: bool,
    rewrite: Arc<dyn RewriteEngine>,
) -> AppState {
    let mut config = AppConfig::default();
    config.rewrite.enabled = rewrite_enabled;
    AppState {
        config: Arc::new(config),
        audio: Arc::new(MockAudio),
        transcription: Arc::new(MockTranscription),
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

struct MockTranscription;

#[async_trait]
impl TranscriptionEngine for MockTranscription {
    async fn transcribe(
        &self,
        _audio: &PreparedAudio,
        _language: &str,
    ) -> Result<TranscriptionResult, TranscriptionError> {
        Ok(TranscriptionResult {
            raw_text: "raw text".to_string(),
        })
    }
}

struct MockRewrite {
    fail: bool,
}

#[async_trait]
impl RewriteEngine for MockRewrite {
    async fn rewrite(
        &self,
        _raw_text: &str,
        _profile: local_dictation_backend::profiles::Profile,
    ) -> Result<String, RewriteError> {
        if self.fail {
            Err(RewriteError::Failed)
        } else {
            Ok("final text".to_string())
        }
    }
}

#[derive(Default)]
struct MockHistory {
    jobs: Mutex<Vec<DictationJob>>,
}

#[async_trait]
impl HistoryRepository for MockHistory {
    async fn insert(&self, job: &DictationJob) -> Result<(), HistoryError> {
        self.jobs.lock().unwrap().push(job.clone());
        Ok(())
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
        profile: "default".to_string(),
        language: "en".to_string(),
        raw_text: text.to_string(),
        final_text: text.to_string(),
        timings: local_dictation_backend::history::Timings {
            transcription_ms: 1,
            rewrite_ms: 0,
            total_ms: 1,
        },
        client_name: None,
        client_platform: None,
    }
}
