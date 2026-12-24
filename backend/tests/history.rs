use chrono::Utc;
use local_dictation_backend::history::{
    preview_text, CleanupOutcome, ComposeErrorCode, ComposeOutcome, DeliveryOutcome,
    DeliveryStatus, DictationJob, DictationMode, HistoryPage, HistoryRepository, RewriteErrorCode,
    SqliteHistoryRepository, Timings,
};
use sqlx::{migrate::Migrator, sqlite::SqliteConnectOptions, SqlitePool};
use uuid::Uuid;

#[tokio::test]
async fn fresh_database_applies_migrations_and_round_trips_full_lifecycle() {
    let dir = tempfile::tempdir().unwrap();
    let path = dir.path().join("history.sqlite3");
    let repo = SqliteHistoryRepository::connect(path.to_str().unwrap())
        .await
        .unwrap();
    let mut first = pending_job("older raw");
    repo.insert(&first).await.unwrap();

    let pending = repo.get(first.id).await.unwrap().unwrap();
    assert_eq!(pending.raw_text, "older raw");
    assert_eq!(pending.final_text, "older raw");
    assert_eq!(pending.cleanup, CleanupOutcome::Pending);
    assert_eq!(pending.delivery_status, DeliveryStatus::Pending);

    first.final_text = "older final".to_string();
    first.cleanup = CleanupOutcome::Applied;
    first.timings.rewrite_ms = 2;
    first.timings.total_ms = 3;
    assert!(repo.update_processing(&first).await.unwrap());
    assert!(repo
        .update_delivery(first.id, DeliveryOutcome::Inserted)
        .await
        .unwrap());

    let second = pending_job("newer raw");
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
    assert_eq!(fetched.mode, DictationMode::Standard);
    assert_eq!(fetched.raw_text, "older raw");
    assert_eq!(fetched.final_text, "older final");
    assert_eq!(fetched.cleanup, CleanupOutcome::Applied);
    assert_eq!(fetched.delivery_status, DeliveryStatus::Inserted);

    assert!(repo.delete(first.id).await.unwrap());
    assert!(repo.get(first.id).await.unwrap().is_none());
    assert!(!repo.update_processing(&first).await.unwrap());
    assert!(!repo
        .update_delivery(first.id, DeliveryOutcome::CopiedToClipboard)
        .await
        .unwrap());

    let pool = connect_existing(&path).await;
    let applied_migrations: i64 = sqlx::query_scalar("SELECT COUNT(*) FROM _sqlx_migrations")
        .fetch_one(&pool)
        .await
        .unwrap();
    assert_eq!(applied_migrations, 4);
    pool.close().await;
}

#[tokio::test]
async fn failed_cleanup_error_code_round_trips() {
    let dir = tempfile::tempdir().unwrap();
    let path = dir.path().join("history.sqlite3");
    let repo = SqliteHistoryRepository::connect(path.to_str().unwrap())
        .await
        .unwrap();
    let mut job = pending_job("recoverable raw text");
    repo.insert(&job).await.unwrap();
    job.cleanup = CleanupOutcome::Failed(RewriteErrorCode::RewriteTimeout);
    job.timings.rewrite_ms = 20;
    job.timings.total_ms = 30;

    assert!(repo.update_processing(&job).await.unwrap());
    let fetched = repo.get(job.id).await.unwrap().unwrap();
    assert_eq!(fetched.raw_text, "recoverable raw text");
    assert_eq!(fetched.final_text, "recoverable raw text");
    assert_eq!(
        fetched.cleanup,
        CleanupOutcome::Failed(RewriteErrorCode::RewriteTimeout)
    );
}

#[tokio::test]
async fn existing_0001_database_is_upgraded_without_losing_legacy_rows() {
    let dir = tempfile::tempdir().unwrap();
    let path = dir.path().join("history.sqlite3");
    let options = SqliteConnectOptions::new()
        .filename(&path)
        .create_if_missing(true)
        .foreign_keys(true);
    let pool = SqlitePool::connect_with(options).await.unwrap();
    let legacy_migrations = dir.path().join("legacy-migrations");
    std::fs::create_dir(&legacy_migrations).unwrap();
    std::fs::write(
        legacy_migrations.join("0001_create_dictation_jobs.sql"),
        include_str!("../migrations/0001_create_dictation_jobs.sql"),
    )
    .unwrap();
    Migrator::new(legacy_migrations.as_path())
        .await
        .unwrap()
        .run(&pool)
        .await
        .unwrap();

    let applied_before_upgrade: Vec<i64> =
        sqlx::query_scalar("SELECT version FROM _sqlx_migrations ORDER BY version")
            .fetch_all(&pool)
            .await
            .unwrap();
    assert_eq!(applied_before_upgrade, vec![1]);

    let raw_id = insert_legacy_job(&pool, "raw", "raw text", "raw text").await;
    let applied_id = insert_legacy_job(&pool, "default", "spoken words", "Cleaned words.").await;
    let ambiguous_id = insert_legacy_job(&pool, "default", "unchanged", "unchanged").await;
    pool.close().await;

    let repo = SqliteHistoryRepository::connect(path.to_str().unwrap())
        .await
        .unwrap();
    let raw = repo.get(raw_id).await.unwrap().unwrap();
    assert_eq!(raw.profile, "raw");
    assert_eq!(raw.cleanup, CleanupOutcome::Skipped);
    assert_eq!(raw.mode, DictationMode::Standard);
    assert_eq!(raw.delivery_status, DeliveryStatus::Pending);

    let applied = repo.get(applied_id).await.unwrap().unwrap();
    assert_eq!(applied.cleanup, CleanupOutcome::Applied);
    assert_eq!(applied.raw_text, "spoken words");
    assert_eq!(applied.final_text, "Cleaned words.");

    let ambiguous = repo.get(ambiguous_id).await.unwrap().unwrap();
    assert_eq!(ambiguous.cleanup, CleanupOutcome::Unknown);

    drop(repo);
    let pool = connect_existing(&path).await;
    let applied_after_upgrade: Vec<i64> =
        sqlx::query_scalar("SELECT version FROM _sqlx_migrations ORDER BY version")
            .fetch_all(&pool)
            .await
            .unwrap();
    assert_eq!(applied_after_upgrade, vec![1, 2, 3, 4]);
    pool.close().await;

    let reopened = SqliteHistoryRepository::connect(path.to_str().unwrap())
        .await
        .unwrap();
    let legacy = reopened.get(raw_id).await.unwrap().unwrap();
    assert_eq!(legacy.revision_group_id, raw_id);
    assert_eq!(legacy.parent_job_id, None);
    assert_eq!(legacy.version, 1);
    assert_eq!(legacy.compose, None);
    assert_eq!(legacy.cleanup, CleanupOutcome::Skipped);
}

async fn fresh_repo() -> (tempfile::TempDir, SqliteHistoryRepository) {
    let dir = tempfile::tempdir().unwrap();
    let path = dir.path().join("history.sqlite3");
    let repo = SqliteHistoryRepository::connect(path.to_str().unwrap())
        .await
        .unwrap();
    (dir, repo)
}

#[tokio::test]
async fn compose_outcome_round_trips_with_failure_code() {
    let (_dir, repo) = fresh_repo().await;
    let mut job = pending_job("turn this into a list: milk, eggs");
    job.mode = DictationMode::AiCompose;
    job.profile = String::new();
    job.final_text = String::new();
    job.cleanup = CleanupOutcome::Skipped;
    job.compose = Some(ComposeOutcome::Pending);
    repo.insert(&job).await.unwrap();

    let pending = repo.get(job.id).await.unwrap().unwrap();
    assert_eq!(pending.mode, DictationMode::AiCompose);
    assert_eq!(pending.compose, Some(ComposeOutcome::Pending));

    job.compose = Some(ComposeOutcome::Failed(ComposeErrorCode::ComposeTimeout));
    assert!(repo.update_processing(&job).await.unwrap());

    let fetched = repo.get(job.id).await.unwrap().unwrap();
    assert_eq!(fetched.raw_text, "turn this into a list: milk, eggs");
    assert_eq!(fetched.final_text, "");
    assert_eq!(
        fetched.compose,
        Some(ComposeOutcome::Failed(ComposeErrorCode::ComposeTimeout))
    );
}

#[tokio::test]
async fn linked_versions_list_in_order_and_original_survives_version_deletion() {
    let (_dir, repo) = fresh_repo().await;
    let original = pending_job("original raw");
    repo.insert(&original).await.unwrap();

    let mut second = pending_job("edited raw");
    second.revision_group_id = original.revision_group_id;
    second.parent_job_id = Some(original.id);
    second.version = 2;
    repo.insert(&second).await.unwrap();

    let mut third = pending_job("third raw");
    third.revision_group_id = original.revision_group_id;
    third.parent_job_id = Some(second.id);
    third.version = 3;
    repo.insert(&third).await.unwrap();

    let versions = repo
        .list_versions(original.revision_group_id)
        .await
        .unwrap();
    assert_eq!(
        versions.iter().map(|job| job.id).collect::<Vec<_>>(),
        [original.id, second.id, third.id]
    );
    assert_eq!(
        versions.iter().map(|job| job.version).collect::<Vec<_>>(),
        [1, 2, 3]
    );

    let page = repo
        .list(HistoryPage {
            limit: 10,
            offset: 0,
        })
        .await
        .unwrap();
    assert_eq!(page.total, 1);
    assert_eq!(page.items.len(), 1);
    assert_eq!(page.items[0].job.id, third.id);
    assert_eq!(page.items[0].version_count, 3);

    // Deleting a later version preserves the original and reorders the latest.
    assert!(repo.delete(third.id).await.unwrap());
    let versions = repo
        .list_versions(original.revision_group_id)
        .await
        .unwrap();
    assert_eq!(versions.len(), 2);
    let page = repo
        .list(HistoryPage {
            limit: 10,
            offset: 0,
        })
        .await
        .unwrap();
    assert_eq!(page.items[0].job.id, second.id);
    assert_eq!(page.items[0].version_count, 2);

    // Deleting the original keeps later versions valid in the same group.
    assert!(repo.delete(original.id).await.unwrap());
    let versions = repo
        .list_versions(original.revision_group_id)
        .await
        .unwrap();
    assert_eq!(versions.len(), 1);
    assert_eq!(versions[0].id, second.id);
    let page = repo
        .list(HistoryPage {
            limit: 10,
            offset: 0,
        })
        .await
        .unwrap();
    assert_eq!(page.total, 1);
    assert_eq!(page.items[0].job.id, second.id);
}

#[tokio::test]
async fn list_paginates_revision_groups_not_versions() {
    let (_dir, repo) = fresh_repo().await;
    let mut jobs = Vec::new();
    for index in 0..3 {
        let job = pending_job(&format!("group {index}"));
        repo.insert(&job).await.unwrap();
        jobs.push(job);
    }
    let mut regenerated = pending_job("group 0 edited");
    regenerated.revision_group_id = jobs[0].revision_group_id;
    regenerated.parent_job_id = Some(jobs[0].id);
    regenerated.version = 2;
    repo.insert(&regenerated).await.unwrap();

    let first_page = repo
        .list(HistoryPage {
            limit: 2,
            offset: 0,
        })
        .await
        .unwrap();
    assert_eq!(first_page.total, 3);
    assert_eq!(first_page.items.len(), 2);

    let second_page = repo
        .list(HistoryPage {
            limit: 2,
            offset: 2,
        })
        .await
        .unwrap();
    assert_eq!(second_page.items.len(), 1);

    let all: std::collections::BTreeSet<_> = first_page
        .items
        .iter()
        .chain(second_page.items.iter())
        .map(|item| item.job.id)
        .collect();
    assert_eq!(all.len(), 3);
    assert!(all.contains(&regenerated.id));
}

#[test]
fn preview_is_unicode_safe() {
    let value = "🦀".repeat(200);
    let preview = preview_text(&value);
    assert!(preview.ends_with('…'));
    assert!(preview.chars().count() == 161);
}

fn pending_job(text: &str) -> DictationJob {
    let id = Uuid::new_v4();
    DictationJob {
        id,
        created_at: Utc::now(),
        mode: DictationMode::Standard,
        profile: "default".to_string(),
        language: "en".to_string(),
        raw_text: text.to_string(),
        final_text: text.to_string(),
        cleanup: CleanupOutcome::Pending,
        compose: None,
        delivery_status: DeliveryStatus::Pending,
        timings: Timings {
            transcription_ms: 1,
            rewrite_ms: 0,
            total_ms: 1,
        },
        client_name: Some("test".to_string()),
        client_platform: Some("test-os".to_string()),
        revision_group_id: id,
        parent_job_id: None,
        version: 1,
    }
}

async fn connect_existing(path: &std::path::Path) -> SqlitePool {
    let options = SqliteConnectOptions::new()
        .filename(path)
        .create_if_missing(false)
        .foreign_keys(true);
    SqlitePool::connect_with(options).await.unwrap()
}

async fn insert_legacy_job(
    pool: &SqlitePool,
    profile: &str,
    raw_text: &str,
    final_text: &str,
) -> Uuid {
    let id = Uuid::new_v4();
    sqlx::query(
        r#"
        INSERT INTO dictation_jobs (
            id, created_at, profile, language, raw_text, final_text,
            transcription_ms, rewrite_ms, total_ms, client_name, client_platform
        )
        VALUES (?, ?, ?, 'en', ?, ?, 1, 2, 3, 'legacy-client', 'macos')
        "#,
    )
    .bind(id.to_string())
    .bind(Utc::now().to_rfc3339())
    .bind(profile)
    .bind(raw_text)
    .bind(final_text)
    .execute(pool)
    .await
    .unwrap();
    id
}
