mod sqlite;

use async_trait::async_trait;
use caseless::Caseless;
use chrono::{DateTime, Utc};
use serde::Serialize;
use unicode_normalization::UnicodeNormalization;
use uuid::Uuid;

pub use sqlite::SqliteVocabularyRepository;

pub const ENTRY_LIMIT: usize = 200;
pub const CHARACTER_LIMIT: usize = 4000;
pub const TERM_LIMIT: usize = 100;

#[derive(Serialize, sqlx::FromRow)]
pub struct Entry {
    pub id: Uuid,
    pub term: String,
    #[serde(skip)]
    normalized_key: String,
    pub created_at: DateTime<Utc>,
    pub updated_at: DateTime<Utc>,
}

#[derive(Clone, Copy, Serialize)]
pub struct Usage {
    pub entries: usize,
    pub entry_limit: usize,
    pub characters: usize,
    pub character_limit: usize,
}

impl Usage {
    fn empty() -> Self {
        Self {
            entries: 0,
            entry_limit: ENTRY_LIMIT,
            characters: 0,
            character_limit: CHARACTER_LIMIT,
        }
    }

    fn include(&mut self, term: &str) -> Result<(), Problem> {
        if self.entries >= ENTRY_LIMIT {
            return Err(Problem::EntryLimit);
        }
        let characters = self.characters + term.chars().count();
        if characters > CHARACTER_LIMIT {
            return Err(Problem::CharacterLimit);
        }
        self.entries += 1;
        self.characters = characters;
        Ok(())
    }
}

#[derive(Serialize)]
pub struct Entries {
    pub items: Vec<Entry>,
    pub usage: Usage,
}

#[derive(Serialize)]
pub struct Single {
    pub item: Entry,
    pub usage: Usage,
}

#[derive(Debug, PartialEq, Eq)]
pub enum Problem {
    NotString,
    Empty,
    TooLong,
    Invalid,
    Duplicate,
    EntryLimit,
    CharacterLimit,
}

#[derive(Debug, PartialEq, Eq)]
pub enum VocabularyError {
    Invalid(Problem),
    Line(usize, Problem),
    NotFound,
    Unavailable,
}

impl From<sqlx::Error> for VocabularyError {
    fn from(_: sqlx::Error) -> Self {
        Self::Unavailable
    }
}

fn key(term: &str) -> Result<String, Problem> {
    if term.is_empty() {
        return Err(Problem::Empty);
    }
    if term.chars().count() > TERM_LIMIT {
        return Err(Problem::TooLong);
    }
    if term
        .chars()
        .any(|c| c.is_control() || matches!(c, '\u{2028}' | '\u{2029}'))
    {
        return Err(Problem::Invalid);
    }
    Ok(term.nfc().default_case_fold().nfc().collect())
}

#[async_trait]
pub trait VocabularyRepository: Send + Sync {
    async fn list(&self) -> Result<Entries, VocabularyError>;

    async fn get(&self, id: Uuid) -> Result<Single, VocabularyError> {
        let Entries { items, usage } = self.list().await?;
        let item = items
            .into_iter()
            .find(|e| e.id == id)
            .ok_or(VocabularyError::NotFound)?;
        Ok(Single { item, usage })
    }

    async fn add(&self, term: &str) -> Result<Single, VocabularyError>;
    async fn add_batch(&self, terms: &[String]) -> Result<Entries, VocabularyError>;
    async fn update(&self, id: Uuid, term: &str) -> Result<Single, VocabularyError>;
    async fn delete(&self, id: Uuid) -> Result<Usage, VocabularyError>;
    async fn clear(&self) -> Result<Usage, VocabularyError>;

    async fn snapshot(&self) -> Result<Vec<String>, VocabularyError> {
        Ok(self
            .list()
            .await?
            .items
            .into_iter()
            .map(|e| e.term)
            .collect())
    }
}
