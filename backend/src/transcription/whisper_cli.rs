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
        let binary_path = self.config.binary_path.clone();
        let binary_available =
            tokio::task::spawn_blocking(move || which::which(binary_path).is_ok())
                .await
                .unwrap_or(false);
        if !binary_available {
            return Err(TranscriptionError::BinaryMissing);
        }
        if self.config.model_path.is_empty()
            || !tokio::fs::metadata(&self.config.model_path)
                .await
                .is_ok_and(|metadata| metadata.is_file())
        {
            return Err(TranscriptionError::ModelMissing);
        }

        let output_prefix = audio.temp_dir.path().join("transcript");
        let args = self.command_args(&audio.wav_path, &output_prefix, language);
        let mut child = Command::new(&self.config.binary_path)
            .args(args)
            .kill_on_drop(true)
            .stdin(Stdio::null())
            .stdout(Stdio::null())
            .stderr(Stdio::null())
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
        let output = tokio::fs::read_to_string(text_path)
            .await
            .map_err(|_| TranscriptionError::Failed)?;
        let raw_text = normalize_transcript(output)?;

        Ok(TranscriptionResult { raw_text })
    }

    fn model_name(&self) -> String {
        Path::new(&self.config.model_path).file_stem().map_or_else(
            || "whisper".to_string(),
            |name| name.to_string_lossy().into_owned(),
        )
    }
}

fn normalize_transcript(output: String) -> Result<String, TranscriptionError> {
    let raw_text = output.replace("\r\n", "\n").trim().to_string();
    if raw_text.is_empty() {
        Err(TranscriptionError::Failed)
    } else {
        Ok(raw_text)
    }
}

#[cfg(test)]
mod tests {
    use super::normalize_transcript;
    use crate::errors::TranscriptionError;

    #[test]
    fn rejects_blank_whisper_output() {
        assert!(matches!(
            normalize_transcript(" \r\n\t ".to_string()),
            Err(TranscriptionError::Failed)
        ));
    }

    #[test]
    fn trims_and_normalizes_whisper_output() {
        assert_eq!(
            normalize_transcript("  first line\r\nsecond line \n".to_string()).unwrap(),
            "first line\nsecond line"
        );
    }
}
