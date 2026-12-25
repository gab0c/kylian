use std::path::Path;

use async_trait::async_trait;

use crate::{
    audio::PreparedAudio,
    config::TranscriptionConfig,
    errors::TranscriptionError,
    transcription::{cli, TranscriptionEngine, TranscriptionResult},
};

/// The languages Parakeet TDT 0.6B v3 was trained on. The model detects which one is spoken and
/// has no way to be told, so a request for any other language must fail instead of returning noise.
const LANGUAGES: [&str; 25] = [
    "bg", "cs", "da", "de", "el", "en", "es", "et", "fi", "fr", "hr", "hu", "it", "lt", "lv", "mt",
    "nl", "pl", "pt", "ro", "ru", "sk", "sl", "sv", "uk",
];

pub fn supports_language(language: &str) -> bool {
    language == "auto" || LANGUAGES.contains(&language)
}

/// Runs whisper.cpp's `parakeet-cli`. Unlike Whisper, which always processes a 30-second window,
/// Parakeet's work scales with the length of the recording, so short dictations return much sooner.
#[derive(Clone)]
pub struct ParakeetCliTranscriptionEngine {
    config: TranscriptionConfig,
}

impl ParakeetCliTranscriptionEngine {
    pub fn new(config: TranscriptionConfig) -> Self {
        Self { config }
    }

    pub fn command_args(&self, wav_path: &Path, output_prefix: &Path) -> Vec<String> {
        vec![
            "--model".to_string(),
            self.config.model_path.clone(),
            "--file".to_string(),
            wav_path.to_string_lossy().into_owned(),
            "--output-txt".to_string(),
            "--output-file".to_string(),
            output_prefix.to_string_lossy().into_owned(),
            "--no-prints".to_string(),
        ]
    }
}

#[async_trait]
impl TranscriptionEngine for ParakeetCliTranscriptionEngine {
    async fn transcribe(
        &self,
        audio: &PreparedAudio,
        language: &str,
        vocabulary: &[String],
    ) -> Result<TranscriptionResult, TranscriptionError> {
        if !supports_language(language) {
            return Err(TranscriptionError::InvalidLanguage);
        }
        let output_prefix = audio.temp_dir.path().join("transcript");
        let args = self.command_args(&audio.wav_path, &output_prefix);
        let raw_text = cli::run(&self.config, args, &output_prefix).await?;
        let raw_text = super::vocabulary::apply_vocabulary(&raw_text, vocabulary);
        Ok(TranscriptionResult { raw_text })
    }
}

#[cfg(test)]
mod tests {
    use super::ParakeetCliTranscriptionEngine;
    use crate::{
        audio::PreparedAudio, config::TranscriptionConfig, errors::TranscriptionError,
        transcription::TranscriptionEngine,
    };

    #[tokio::test]
    async fn refuses_languages_the_model_does_not_know() {
        let temp_dir = tempfile::tempdir().unwrap();
        let audio = PreparedAudio {
            wav_path: temp_dir.path().join("prepared.wav"),
            temp_dir,
        };
        let engine = ParakeetCliTranscriptionEngine::new(TranscriptionConfig::default());
        assert!(matches!(
            engine.transcribe(&audio, "ja", &[]).await,
            Err(TranscriptionError::InvalidLanguage)
        ));
    }
}
