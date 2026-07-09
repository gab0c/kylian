use chrono::Utc;
use local_dictation_backend::history::{
    preview_text, DictationJob, HistoryPage, HistoryRepository, SqliteHistoryRepository, Timings,
};
use uuid::Uuid;

#[tokio::test]
async fn sqlite_history_insert_list_get_delete() {
    let dir = tempfile::tempdir().unwrap();
    let path = dir.path().join("history.sqlite3");
    let repo = SqliteHistoryRepository::connect(path.to_str().unwrap())
        .await
        .unwrap();
    let first = job("older text");
    repo.insert(&first).await.unwrap();
    let second = job("newer text");
    repo.insert(&second).await.unwrap();

    let page = repo
        .list(HistoryPage {
            limit: 10,
            offset: 0,
        })
        .await
        .unwrap();
    assert_eq!(page.total, 2);
    assert_eq!(page.items.len(), 2);

    let fetched = repo.get(first.id).await.unwrap().unwrap();
    assert_eq!(fetched.final_text, "older text");

    assert!(repo.delete(first.id).await.unwrap());
    assert!(repo.get(first.id).await.unwrap().is_none());
}

#[test]
fn preview_is_unicode_safe() {
    let value = "🦀".repeat(200);
    let preview = preview_text(&value);
    assert!(preview.ends_with('…'));
    assert!(preview.chars().count() == 161);
}

fn job(text: &str) -> DictationJob {
    DictationJob {
        id: Uuid::new_v4(),
        created_at: Utc::now(),
        profile: "default".to_string(),
        language: "en".to_string(),
        raw_text: text.to_string(),
        final_text: text.to_string(),
        timings: Timings {
            transcription_ms: 1,
            rewrite_ms: 2,
            total_ms: 3,
        },
        client_name: Some("test".to_string()),
        client_platform: Some("test-os".to_string()),
    }
}
