mod cli;
pub mod live;
pub mod parakeet_cli;
pub mod vocabulary;
pub mod whisper_cli;

use async_trait::async_trait;

use crate::{audio::PreparedAudio, errors::TranscriptionError};

pub use live::LiveTranscription;
pub use parakeet_cli::ParakeetCliTranscriptionEngine;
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
        vocabulary: &[String],
    ) -> Result<TranscriptionResult, TranscriptionError>;

    fn supports_language(&self, _language: &str) -> bool {
        true
    }

    /// Starts transcribing audio that is still being recorded, if the engine can and is free. This
    /// only saves time: when it is not available or fails, `transcribe` does the whole job.
    fn start_live(&self, _vocabulary: &[String]) -> Option<LiveTranscription> {
        None
    }
}
