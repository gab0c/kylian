pub mod whisper_cli;

use async_trait::async_trait;

use crate::{audio::PreparedAudio, errors::TranscriptionError};

pub use whisper_cli::WhisperCliTranscriptionEngine;

#[derive(Clone, Debug)]
pub struct TranscriptionResult {
    pub raw_text: String,
}

#[async_trait]
pub trait TranscriptionEngine: Send + Sync {
    async fn transcribe(
        &self,
        audio: &PreparedAudio,
        language: &str,
    ) -> Result<TranscriptionResult, TranscriptionError>;
}
