use std::path::Path;

use async_trait::async_trait;

use crate::{
    audio::PreparedAudio,
    config::{validate_language, TranscriptionConfig},
    errors::TranscriptionError,
    transcription::{cli, TranscriptionEngine, TranscriptionResult},
};

#[derive(Clone)]
pub struct WhisperCliTranscriptionEngine {
    config: TranscriptionConfig,
}

impl WhisperCliTranscriptionEngine {
    pub fn new(config: TranscriptionConfig) -> Self {
        Self { config }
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
        let output_prefix = audio.temp_dir.path().join("transcript");
        let args = self.command_args(&audio.wav_path, &output_prefix, language);
        let raw_text = cli::run(&self.config, args, &output_prefix).await?;
        Ok(TranscriptionResult { raw_text })
    }
}
