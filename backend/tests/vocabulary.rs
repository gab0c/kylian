use axum::{body::Body, http::Request, Router};
use http_body_util::BodyExt;
use local_dictation_backend::{
    build_router,
    config::AppConfig,
    vocabulary::{Problem, VocabularyError},
    AppState,
};
use serde_json::{json, Value};
use sqlx::{migrate::Migrator, sqlite::SqliteConnectOptions, SqlitePool};
use tower::ServiceExt;
use uuid::Uuid;

async fn state(dir: &tempfile::TempDir) -> AppState {
    let mut config = AppConfig::default();
    config.history.enabled = false;
    config.history.database_path = dir.path().join("db").display().to_string();
    AppState::production(config).await.unwrap()
}

async fn request(app: &Router, method: &str, path: &str, body: Value, status: u16) -> Value {
    let request = Request::builder()
        .method(method)
        .uri(format!("/v1/vocabulary{path}"))
        .header("content-type", "application/json")
        .body(Body::from(body.to_string()))
        .unwrap();
    let response = app.clone().oneshot(request).await.unwrap();
    assert_eq!(response.status(), status);
    serde_json::from_slice(&response.into_body().collect().await.unwrap().to_bytes()).unwrap()
}

fn usage(entries: usize, characters: usize) -> Value {
    json!({"entries":entries,"entry_limit":200,"characters":characters,"character_limit":4000})
}

#[tokio::test]
async fn crud_is_ordered_and_persists_without_history() {
    let dir = tempfile::tempdir().unwrap();
    let app = build_router(state(&dir).await);
    let result = request(&app, "POST", "", json!({"term":"  pgvector  "}), 200).await;
    let item = &result["item"];
    assert_eq!(item.as_object().unwrap().len(), 4);
    assert_eq!(item["term"], "pgvector");
    assert_eq!(item["created_at"], item["updated_at"]);
    assert_eq!(result["usage"], usage(1, 8));
    let path = format!("/{}", item["id"].as_str().unwrap());
    assert_eq!(request(&app, "GET", &path, Value::Null, 200).await, result);
    let edit = request(&app, "PUT", &path, json!({"term":"PGVector"}), 200).await;
    assert_eq!(edit["item"]["created_at"], item["created_at"]);
    assert_eq!(edit["item"]["id"], item["id"]);
    assert_eq!(edit["item"]["term"], "PGVector");
    let result = request(
        &app,
        "POST",
        "/batch",
        json!({"terms":[" vector database ", " ", "OpenAI API","a, b"]}),
        200,
    )
    .await;
    assert_eq!(result["items"].as_array().unwrap().len(), 3);
    assert_eq!(result["usage"], usage(4, 37));
    drop(app);
    let reopened = state(&dir).await;
    let ordered = ["a, b", "OpenAI API", "PGVector", "vector database"];
    assert_eq!(
        reopened.vocabulary().unwrap().snapshot().await.unwrap(),
        ordered
    );
    let app = build_router(reopened);
    let list = request(&app, "GET", "", Value::Null, 200).await;
    assert_eq!(
        list["items"]
            .as_array()
            .unwrap()
            .iter()
            .map(|e| e["term"].as_str().unwrap())
            .collect::<Vec<_>>(),
        ordered
    );
    assert_eq!(list["usage"], usage(4, 37));
    assert_eq!(
        request(&app, "DELETE", &path, Value::Null, 200).await,
        json!({"usage":usage(3,29)})
    );
    for method in ["GET", "PUT", "DELETE"] {
        assert_eq!(
            request(&app, method, &path, json!({"term":"abc"}), 404).await["error"]["code"],
            "vocabulary_not_found"
        );
    }
    assert_eq!(
        request(&app, "DELETE", "", Value::Null, 200).await,
        json!({"usage":usage(0,0)})
    );
    assert_eq!(
        request(&app, "GET", "", Value::Null, 200).await,
        json!({"items":[],"usage":usage(0,0)})
    );
}

#[tokio::test]
async fn unicode_validation_and_batch_errors_are_atomic_and_private() {
    let dir = tempfile::tempdir().unwrap();
    let app = build_router(state(&dir).await);
    for (term, code) in [
        ("", "vocabulary_term_empty"),
        ("   ", "vocabulary_term_empty"),
        ("a\nb", "vocabulary_term_invalid"),
        ("a\rb", "vocabulary_term_invalid"),
        ("a\u{2028}b", "vocabulary_term_invalid"),
        ("a\0b", "vocabulary_term_invalid"),
        ("a\tb", "vocabulary_term_invalid"),
        (&"é".repeat(101), "vocabulary_term_too_long"),
    ] {
        assert_eq!(
            request(&app, "POST", "", json!({"term":term}), 400).await["error"]["code"],
            code
        );
    }
    let added = request(
        &app,
        "POST",
        "/batch",
        json!({"terms":["Sofía","Sofia","Straße","é".repeat(100)]}),
        200,
    )
    .await;
    assert_eq!(added["usage"], usage(4, 116));
    let path = format!("/{}", added["items"][0]["id"].as_str().unwrap());
    let original = request(&app, "GET", "", Value::Null, 200).await;
    for duplicate in ["SOFI\u{301}A", "STRASSE"] {
        assert_eq!(
            request(&app, "POST", "", json!({"term":duplicate}), 409).await["error"]["code"],
            "vocabulary_duplicate"
        );
    }
    assert_eq!(
        request(&app, "PUT", &path, json!({"term":"Sofia"}), 409).await["error"]["code"],
        "vocabulary_duplicate"
    );
    for last in ["STRASSE", "SECRET"] {
        let error = request(
            &app,
            "POST",
            "/batch",
            json!({"terms":["secret","","  ",last]}),
            409,
        )
        .await;
        assert_eq!(
            error,
            json!({"error":{"code":"vocabulary_duplicate","message":"Line 4: This term already exists"}})
        );
    }
    assert_eq!(
        request(&app, "POST", "/batch", json!({"terms":["new","x\ny"]}), 400).await["error"]
            ["message"],
        "Line 2: Remove line breaks and control characters"
    );
    assert_eq!(
        request(&app, "POST", "/batch", json!({"terms":["alpha",null]}), 400).await["error"],
        json!({"code":"invalid_request","message":"Line 2: Each term must be a string"})
    );
    for terms in [json!([]), json!(["", "  "])] {
        assert_eq!(
            request(&app, "POST", "/batch", json!({"terms":terms}), 400).await["error"]["code"],
            "vocabulary_term_empty"
        );
    }
    assert_eq!(
        request(&app, "POST", "/batch", json!({"terms":1}), 400).await["error"]["code"],
        "invalid_request"
    );
    assert_eq!(
        request(&app, "POST", "", json!({"term":"a".repeat(65536)}), 413).await["error"]["code"],
        "invalid_request"
    );
    assert_eq!(
        request(&app, "GET", "/bad", Value::Null, 400).await["error"]["code"],
        "invalid_id"
    );
    assert_eq!(request(&app, "GET", "", Value::Null, 200).await, original);
}

#[tokio::test]
async fn concurrent_writers_cannot_exceed_limits_and_edits_account_for_the_old_term() {
    let dir = tempfile::tempdir().unwrap();
    let state = state(&dir).await;
    let repo = state.vocabulary().unwrap();
    let terms: Vec<_> = (0..199).map(|i| format!("word{i}")).collect();
    repo.add_batch(&terms).await.unwrap();
    let (a, b) = tokio::join!(repo.add("one"), repo.add("two"));
    assert!(matches!(
        (a, b),
        (Ok(_), Err(VocabularyError::Invalid(Problem::EntryLimit)))
            | (Err(VocabularyError::Invalid(Problem::EntryLimit)), Ok(_))
    ));
    assert_eq!(repo.list().await.unwrap().usage.entries, 200);
    repo.clear().await.unwrap();
    let app = build_router(state);
    let terms: Vec<_> = (0..201).map(|i| format!("word{i}")).collect();
    assert_eq!(
        request(&app, "POST", "/batch", json!({"terms":terms}), 409).await["error"]["code"],
        "vocabulary_entry_limit"
    );
    let terms: Vec<_> = (0..40)
        .map(|i| format!("{i:02}{}", "Ñ".repeat(98)))
        .collect();
    let result = request(&app, "POST", "/batch", json!({"terms":terms}), 200).await;
    assert_eq!(result["usage"], usage(40, 4000));
    let path = format!("/{}", result["items"][0]["id"].as_str().unwrap());
    request(&app, "PUT", &path, json!({"term":"X"}), 200).await;
    request(&app, "POST", "", json!({"term":"Y".repeat(99)}), 200).await;
    for (method, url) in [("PUT", path.as_str()), ("POST", "")] {
        assert_eq!(
            request(&app, method, url, json!({"term":"XX"}), 409).await["error"]["code"],
            "vocabulary_character_limit"
        );
    }
    assert_eq!(
        request(&app, "GET", &path, Value::Null, 200).await["item"]["term"],
        "X"
    );
}

#[tokio::test]
async fn upgrade_preserves_history_and_deletion_is_independent() {
    let dir = tempfile::tempdir().unwrap();
    let path = dir.path().join("db");
    let pool = SqlitePool::connect_with(
        SqliteConnectOptions::new()
            .filename(&path)
            .create_if_missing(true),
    )
    .await
    .unwrap();
    let legacy = dir.path().join("migrations");
    std::fs::create_dir(&legacy).unwrap();
    for file in std::fs::read_dir("migrations").unwrap() {
        let file = file.unwrap();
        if ["0001", "0002", "0003"]
            .iter()
            .any(|prefix| file.file_name().to_string_lossy().starts_with(prefix))
        {
            std::fs::copy(file.path(), legacy.join(file.file_name())).unwrap();
        }
    }
    Migrator::new(legacy.as_path())
        .await
        .unwrap()
        .run(&pool)
        .await
        .unwrap();
    let id = Uuid::new_v4();
    sqlx::query("INSERT INTO dictation_jobs(id,created_at,profile,language,raw_text,final_text,transcription_ms,rewrite_ms,total_ms,revision_group_id) VALUES (?,?,'default','en','old','old',0,0,0,?)")
        .bind(id.to_string()).bind(chrono::Utc::now()).bind(id.to_string()).execute(&pool).await.unwrap();
    let mut config = AppConfig::default();
    config.history.enabled = true;
    config.history.database_path = path.display().to_string();
    let state = AppState::production(config).await.unwrap();
    let repo = state.vocabulary().unwrap();
    let item = repo.add("Kylian").await.unwrap().item;
    repo.update(item.id, "Kylian API").await.unwrap();
    repo.clear().await.unwrap();
    assert_eq!(
        state.history.get(id).await.unwrap().unwrap().raw_text,
        "old"
    );
    repo.add("Kylian").await.unwrap();
    assert!(state.history.delete(id).await.unwrap());
    assert_eq!(repo.snapshot().await.unwrap(), ["Kylian"]);
    sqlx::query("UPDATE vocabulary SET normalized_key = 'broken'")
        .execute(&pool)
        .await
        .unwrap();
    assert_eq!(
        repo.snapshot().await.unwrap_err(),
        VocabularyError::Unavailable
    );
}
