use std::{path::Path, process::Stdio, time::Duration};

use async_trait::async_trait;
use tokio::process::Command;

use crate::{
    audio::PreparedAudio,
    config::{validate_language, TranscriptionConfig},
    errors::TranscriptionError,
    transcription::{TranscriptionEngine, TranscriptionResult},
};

#[derive(Clone)]
pub struct WhisperCliTranscriptionEngine {
    config: TranscriptionConfig,
}

impl WhisperCliTranscriptionEngine {
    pub fn new(config: TranscriptionConfig) -> Self {
        Self { config }
    }

    pub fn binary_available(&self) -> bool {
        which::which(&self.config.binary_path).is_ok()
    }

    pub fn model_available(&self) -> bool {
        !self.config.model_path.is_empty() && Path::new(&self.config.model_path).is_file()
    }

    pub fn command_args<'a>(
        &self,
        wav_path: &'a Path,
        output_prefix: &'a Path,
        language: &str,
    ) -> Vec<String> {
        vec![
            "--model".to_string(),
            self.config.model_path.clone(),
            "--file".to_string(),
            wav_path.to_string_lossy().into_owned(),
            "--language".to_string(),
            language.to_string(),
            "--output-txt".to_string(),
            "--output-file".to_string(),
            output_prefix.to_string_lossy().into_owned(),
            "--no-prints".to_string(),
            "--no-timestamps".to_string(),
        ]
    }
}

#[async_trait]
impl TranscriptionEngine for WhisperCliTranscriptionEngine {
    async fn transcribe(
        &self,
        audio: &PreparedAudio,
        language: &str,
    ) -> Result<TranscriptionResult, TranscriptionError> {
        validate_language(language).map_err(|_| TranscriptionError::InvalidLanguage)?;
        if !self.binary_available() {
            return Err(TranscriptionError::BinaryMissing);
        }
        if !self.model_available() {
            return Err(TranscriptionError::ModelMissing);
        }

        let output_prefix = audio.temp_dir.path().join("transcript");
        let args = self.command_args(&audio.wav_path, &output_prefix, language);
        let mut child = Command::new(&self.config.binary_path)
            .args(args)
            .kill_on_drop(true)
            .stdin(Stdio::null())
            .stdout(Stdio::null())
            .stderr(Stdio::piped())
            .spawn()
            .map_err(|_| TranscriptionError::BinaryMissing)?;

        let timeout = Duration::from_secs(self.config.timeout_seconds);
        let status = tokio::time::timeout(timeout, child.wait())
            .await
            .map_err(|_| TranscriptionError::Timeout(timeout))?
            .map_err(|_| TranscriptionError::Failed)?;

        if !status.success() {
            return Err(TranscriptionError::Failed);
        }

        let text_path = output_prefix.with_extension("txt");
        let raw_text = tokio::fs::read_to_string(text_path)
            .await
            .map_err(|_| TranscriptionError::Failed)?
            .replace("\r\n", "\n")
            .trim()
            .to_string();

        Ok(TranscriptionResult { raw_text })
    }
}
