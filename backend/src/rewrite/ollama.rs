use std::time::Duration;

use async_trait::async_trait;
use reqwest::{redirect::Policy, StatusCode};
use serde::{Deserialize, Serialize};

use crate::{
    config::RewriteConfig,
    errors::RewriteError,
    profiles::Profile,
    rewrite::{prompts, RewriteEngine},
};

#[derive(Clone)]
pub struct OllamaRewriteEngine {
    config: RewriteConfig,
    client: reqwest::Client,
}

impl OllamaRewriteEngine {
    pub fn new(config: RewriteConfig) -> Result<Self, RewriteError> {
        let client = reqwest::Client::builder()
            .redirect(Policy::none())
            .timeout(Duration::from_secs(config.timeout_seconds))
            .build()
            .map_err(|_| RewriteError::InvalidConfig)?;
        Ok(Self { config, client })
    }

    pub async fn health(&self) -> Result<(), RewriteError> {
        let url = format!("{}/api/tags", self.config.base_url.trim_end_matches('/'));
        let response = self
            .client
            .get(url)
            .send()
            .await
            .map_err(|_| RewriteError::OllamaUnavailable)?;
        if response.status().is_success() {
            Ok(())
        } else {
            Err(RewriteError::OllamaUnavailable)
        }
    }
}

#[async_trait]
impl RewriteEngine for OllamaRewriteEngine {
    async fn rewrite(&self, raw_text: &str, profile: Profile) -> Result<String, RewriteError> {
        let url = format!(
            "{}/api/generate",
            self.config.base_url.trim_end_matches('/')
        );
        let request = GenerateRequest {
            model: &self.config.model,
            system: prompts::SYSTEM_PROMPT,
            prompt: prompts::build_prompt(raw_text, profile),
            stream: false,
            options: GenerateOptions {
                temperature: 0.0,
                top_p: 0.9,
            },
        };

        let response = self
            .client
            .post(url)
            .json(&request)
            .send()
            .await
            .map_err(|err| {
                if err.is_timeout() {
                    RewriteError::Timeout(Duration::from_secs(self.config.timeout_seconds))
                } else {
                    RewriteError::OllamaUnavailable
                }
            })?;

        if response.status() == StatusCode::NOT_FOUND {
            return Err(RewriteError::ModelUnavailable);
        }
        if !response.status().is_success() {
            return Err(RewriteError::Failed);
        }

        let body: GenerateResponse = response.json().await.map_err(|_| RewriteError::Failed)?;
        let text = body.response.trim().to_string();
        if text.is_empty() {
            return Err(RewriteError::Failed);
        }
        Ok(text)
    }
}

#[derive(Serialize)]
struct GenerateRequest<'a> {
    model: &'a str,
    system: &'a str,
    prompt: String,
    stream: bool,
    options: GenerateOptions,
}

#[derive(Serialize)]
struct GenerateOptions {
    temperature: f32,
    top_p: f32,
}

#[derive(Deserialize)]
struct GenerateResponse {
    response: String,
}
