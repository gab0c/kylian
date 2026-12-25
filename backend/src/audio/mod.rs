pub mod ffmpeg;
pub mod pcm;
pub mod wav_stream;

use std::path::PathBuf;

use async_trait::async_trait;
use tempfile::TempDir;

use crate::errors::AudioError;

pub use ffmpeg::FfmpegAudioProcessor;
pub use wav_stream::WavStream;

pub struct UploadedAudio {
    pub temp_dir: TempDir,
    pub input_path: PathBuf,
    pub content_type: String,
    pub size_bytes: u64,
}

pub struct PreparedAudio {
    pub temp_dir: TempDir,
    pub wav_path: PathBuf,
}

#[async_trait]
pub trait AudioProcessor: Send + Sync {
    async fn prepare(&self, upload: UploadedAudio) -> Result<PreparedAudio, AudioError>;
}

pub fn is_supported_content_type(content_type: &str) -> bool {
    let base = content_type
        .split(';')
        .next()
        .unwrap_or(content_type)
        .trim()
        .to_ascii_lowercase();
    matches!(
        base.as_str(),
        "audio/webm"
            | "audio/mp4"
            | "audio/x-m4a"
            | "audio/wav"
            | "audio/x-wav"
            | "audio/vnd.wave"
            | "audio/flac"
            | "audio/x-flac"
            | "audio/mpeg"
            | "audio/mp3"
    )
}

pub fn extension_for_content_type(content_type: &str) -> &'static str {
    let base = content_type
        .split(';')
        .next()
        .unwrap_or(content_type)
        .trim()
        .to_ascii_lowercase();
    match base.as_str() {
        "audio/webm" => "webm",
        "audio/mp4" | "audio/x-m4a" => "m4a",
        "audio/wav" | "audio/x-wav" | "audio/vnd.wave" => "wav",
        "audio/flac" | "audio/x-flac" => "flac",
        "audio/mpeg" | "audio/mp3" => "mp3",
        _ => "audio",
    }
}
