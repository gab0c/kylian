pub mod ollama;
pub mod prompts;

use async_trait::async_trait;

use crate::{errors::RewriteError, profiles::Profile};

pub use ollama::OllamaRewriteEngine;

#[async_trait]
pub trait RewriteEngine: Send + Sync {
    async fn rewrite(&self, raw_text: &str, profile: Profile) -> Result<String, RewriteError>;
}
