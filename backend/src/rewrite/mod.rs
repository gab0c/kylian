pub mod ollama;
pub mod prompts;

use async_trait::async_trait;

use crate::{errors::RewriteError, profiles::Profile};

pub use ollama::OllamaRewriteEngine;

/// Standard profile cleanup and AI Compose are distinct domain operations,
/// even though both currently call the same local Ollama engine. Tests mock
/// each operation independently.
#[async_trait]
pub trait RewriteEngine: Send + Sync {
    async fn rewrite(&self, raw_text: &str, profile: Profile) -> Result<String, RewriteError>;
    async fn compose(&self, request: &str) -> Result<String, RewriteError>;

    async fn rewrite_with_model(
        &self,
        raw_text: &str,
        profile: Profile,
        _model: Option<&str>,
    ) -> Result<String, RewriteError> {
        self.rewrite(raw_text, profile).await
    }

    async fn compose_with_model(
        &self,
        request: &str,
        _model: Option<&str>,
    ) -> Result<String, RewriteError> {
        self.compose(request).await
    }
}
