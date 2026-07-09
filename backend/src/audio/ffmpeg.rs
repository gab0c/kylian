use std::{path::Path, process::Stdio, time::Duration};

use async_trait::async_trait;
use tokio::process::Command;

use crate::{
    audio::{AudioProcessor, PreparedAudio, UploadedAudio},
    config::{AudioConfig, ServerConfig},
    errors::AudioError,
};

#[derive(Clone)]
pub struct FfmpegAudioProcessor {
    audio: AudioConfig,
    server: ServerConfig,
}

impl FfmpegAudioProcessor {
    pub fn new(audio: AudioConfig, server: ServerConfig) -> Self {
        Self { audio, server }
    }

    pub fn command_args<'a>(&self, input: &'a Path, output: &'a Path) -> Vec<String> {
        vec![
            "-nostdin".to_string(),
            "-hide_banner".to_string(),
            "-loglevel".to_string(),
            "error".to_string(),
            "-i".to_string(),
            input.to_string_lossy().into_owned(),
            "-map".to_string(),
            "0:a:0".to_string(),
            "-vn".to_string(),
            "-sn".to_string(),
            "-dn".to_string(),
            "-t".to_string(),
            (self.server.max_audio_duration_seconds + 1).to_string(),
            "-ac".to_string(),
            "1".to_string(),
            "-ar".to_string(),
            "16000".to_string(),
            "-c:a".to_string(),
            "pcm_s16le".to_string(),
            "-f".to_string(),
            "wav".to_string(),
            output.to_string_lossy().into_owned(),
        ]
    }

    pub fn binary_available(&self) -> bool {
        which::which(&self.audio.ffmpeg_binary_path).is_ok()
    }
}

#[async_trait]
impl AudioProcessor for FfmpegAudioProcessor {
    async fn prepare(&self, upload: UploadedAudio) -> Result<PreparedAudio, AudioError> {
        if upload.size_bytes == 0 {
            return Err(AudioError::InvalidAudio);
        }
        if !self.binary_available() {
            return Err(AudioError::FfmpegBinaryMissing);
        }

        let output_path = upload.temp_dir.path().join("prepared.wav");
        let args = self.command_args(&upload.input_path, &output_path);
        let mut child = Command::new(&self.audio.ffmpeg_binary_path)
            .args(args)
            .kill_on_drop(true)
            .stdin(Stdio::null())
            .stdout(Stdio::null())
            .stderr(Stdio::piped())
            .spawn()
            .map_err(|_| AudioError::FfmpegBinaryMissing)?;

        let timeout = Duration::from_secs(self.audio.processing_timeout_seconds);
        let status = tokio::time::timeout(timeout, child.wait())
            .await
            .map_err(|_| AudioError::Timeout(timeout))?
            .map_err(|_| AudioError::ProcessingFailed)?;

        if !status.success() {
            return Err(AudioError::ProcessingFailed);
        }

        validate_wav_duration(&output_path, self.server.max_audio_duration_seconds)?;
        Ok(PreparedAudio {
            temp_dir: upload.temp_dir,
            wav_path: output_path,
        })
    }
}

fn validate_wav_duration(path: &Path, max_seconds: u64) -> Result<(), AudioError> {
    let reader = hound::WavReader::open(path).map_err(|_| AudioError::InvalidAudio)?;
    let spec = reader.spec();
    if spec.sample_rate != 16_000 || spec.channels != 1 || spec.bits_per_sample != 16 {
        return Err(AudioError::InvalidAudio);
    }
    let seconds = reader.duration() as f64 / spec.sample_rate as f64;
    if seconds > max_seconds as f64 {
        return Err(AudioError::AudioTooLong);
    }
    Ok(())
}
