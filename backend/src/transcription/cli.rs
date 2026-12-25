//! Shared runner for the whisper.cpp family of command-line transcribers.

use std::{path::Path, process::Stdio, time::Duration};

use tokio::process::Command;

use crate::{config::TranscriptionConfig, errors::TranscriptionError};

/// Runs the configured binary with fixed `args` and returns the text it writes to
/// `<output_prefix>.txt`. Transcripts never pass through stdout, stderr, or logs.
pub(super) async fn run(
    config: &TranscriptionConfig,
    args: Vec<String>,
    output_prefix: &Path,
) -> Result<String, TranscriptionError> {
    let binary_path = config.binary_path.clone();
    let binary_available = tokio::task::spawn_blocking(move || which::which(binary_path).is_ok())
        .await
        .unwrap_or(false);
    if !binary_available {
        return Err(TranscriptionError::BinaryMissing);
    }
    if config.model_path.is_empty()
        || !tokio::fs::metadata(&config.model_path)
            .await
            .is_ok_and(|metadata| metadata.is_file())
    {
        return Err(TranscriptionError::ModelMissing);
    }

    let mut child = command(config)
        .args(args)
        .stdin(Stdio::null())
        .stdout(Stdio::null())
        .stderr(Stdio::null())
        .spawn()
        .map_err(|_| TranscriptionError::BinaryMissing)?;

    let timeout = Duration::from_secs(config.timeout_seconds);
    let status = tokio::time::timeout(timeout, child.wait())
        .await
        .map_err(|_| TranscriptionError::Timeout(timeout))?
        .map_err(|_| TranscriptionError::Failed)?;

    if !status.success() {
        return Err(TranscriptionError::Failed);
    }

    let output = tokio::fs::read_to_string(output_prefix.with_extension("txt"))
        .await
        .map_err(|_| TranscriptionError::Failed)?;
    normalize_transcript(&output)
}

/// The model's file name without its extension, to show in clients.
pub(super) fn model_name(config: &TranscriptionConfig) -> String {
    Path::new(&config.model_path).file_stem().map_or_else(
        || config.engine.clone(),
        |name| name.to_string_lossy().into_owned(),
    )
}

pub(super) fn command(config: &TranscriptionConfig) -> Command {
    let mut command = Command::new(&config.binary_path);
    command
        .kill_on_drop(true)
        // By default waiting OpenMP threads spin. As soon as other programs need the CPU, they spend
        // their time slices on that, and a one-second transcription can take more than ten.
        .env("OMP_WAIT_POLICY", "passive");
    command
}

/// whisper.cpp writes one line per segment, which can end in the middle of a sentence. The next one
/// starts with a space if the language uses them, so joining the lines gives the text as spoken. A
/// segment without speech has the marker `[BLANK_AUDIO]`. Parakeet writes nothing. Neither is
/// something the user said.
fn normalize_transcript(output: &str) -> Result<String, TranscriptionError> {
    let text = output
        .lines()
        .filter(|line| line.trim() != "[BLANK_AUDIO]")
        .collect::<String>()
        .trim()
        .to_string();
    if text.is_empty() {
        Err(TranscriptionError::NoSpeechDetected)
    } else {
        Ok(text)
    }
}

#[cfg(test)]
mod tests {
    use super::normalize_transcript;
    use crate::errors::TranscriptionError;

    #[test]
    fn reports_output_without_words_as_no_speech() {
        for output in [
            " \r\n\t ",
            " [BLANK_AUDIO]\n",
            "[BLANK_AUDIO]\n [BLANK_AUDIO]\n",
        ] {
            assert!(matches!(
                normalize_transcript(output),
                Err(TranscriptionError::NoSpeechDetected)
            ));
        }
    }

    #[test]
    fn joins_segments_into_running_text() {
        assert_eq!(
            normalize_transcript(" Before you send\r\n it, check\r\n the invoice. \r\n").unwrap(),
            "Before you send it, check the invoice."
        );
        assert_eq!(
            normalize_transcript("今日は\n晴れです\n").unwrap(),
            "今日は晴れです"
        );
        assert_eq!(
            normalize_transcript(" Hello.\n [BLANK_AUDIO]\n").unwrap(),
            "Hello."
        );
    }
}
