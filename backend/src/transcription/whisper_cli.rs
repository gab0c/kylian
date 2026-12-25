use std::{path::Path, process::Stdio, time::Duration};

use async_trait::async_trait;
use tokio::process::Command;

use crate::{
    audio::PreparedAudio,
    config::{validate_language, TranscriptionConfig},
    errors::TranscriptionError,
    transcription::{cli, TranscriptionEngine, TranscriptionResult},
    vocabulary::{CHARACTER_LIMIT, ENTRY_LIMIT, TERM_LIMIT},
};

#[derive(Clone)]
pub struct WhisperCliTranscriptionEngine {
    config: TranscriptionConfig,
}

impl WhisperCliTranscriptionEngine {
    pub fn new(config: TranscriptionConfig) -> Self {
        Self { config }
    }

    /// Leaves out `--no-timestamps`, which does more than its name says. Whisper works in windows of
    /// 30 seconds, and without timestamps it can't tell where in the window its text ended, so it
    /// loses whatever follows. The text file never contains timestamps.
    pub fn command_args<'a>(
        &self,
        wav_path: &'a Path,
        output_prefix: &'a Path,
        language: &str,
        vocabulary: &[String],
    ) -> Vec<String> {
        let mut args = vec![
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
        ];
        if !vocabulary.is_empty()
            && vocabulary.len() <= ENTRY_LIMIT
            && vocabulary.iter().all(|term| {
                !term.is_empty()
                    && !term.contains(char::is_control)
                    && term.chars().count() <= TERM_LIMIT
            })
        {
            let prompt = vocabulary.join(", ");
            if prompt.chars().count() <= CHARACTER_LIMIT + 2 * (vocabulary.len() - 1) {
                args.extend(["--prompt".to_owned(), prompt]);
            }
        }
        args
    }
}

#[async_trait]
impl TranscriptionEngine for WhisperCliTranscriptionEngine {
    async fn transcribe(
        &self,
        audio: &PreparedAudio,
        language: &str,
        vocabulary: &[String],
    ) -> Result<TranscriptionResult, TranscriptionError> {
        validate_language(language).map_err(|_| TranscriptionError::InvalidLanguage)?;
        let output_prefix = audio.temp_dir.path().join("transcript");
        let terms = if vocabulary.is_empty() || supports_prompt(&self.config.binary_path).await {
            vocabulary
        } else {
            &[]
        };
        let args = self.command_args(&audio.wav_path, &output_prefix, language, terms);
        let raw_text = cli::run(&self.config, args, &output_prefix).await?;
        Ok(TranscriptionResult { raw_text })
    }

    fn model_name(&self) -> String {
        cli::model_name(&self.config)
    }
}

// whisper.cpp prints help to stderr. Some builds use stdout instead.
pub(crate) async fn supports_prompt(binary: &str) -> bool {
    let mut command = Command::new(binary);
    command
        .arg("--help")
        .stdin(Stdio::null())
        .kill_on_drop(true);
    let Ok(Ok(output)) = tokio::time::timeout(Duration::from_secs(2), command.output()).await
    else {
        return false;
    };
    [output.stdout, output.stderr].iter().any(|stream| {
        stream
            .split(u8::is_ascii_whitespace)
            .any(|arg| arg == b"--prompt")
    })
}
