use std::{path::Path, process::Stdio, time::Duration};

use async_trait::async_trait;
use tokio::process::Command;

use crate::{
    audio::{AudioProcessor, PreparedAudio, UploadedAudio},
    config::{AudioConfig, ServerConfig},
    errors::AudioError,
};

// This is intentionally only a near-digital-silence guard, not a speech
// classifier. A 20 ms window above roughly -66 dBFS is enough to pass so quiet
// or very short legitimate speech is still sent to the transcription engine.
const SIGNAL_WINDOW_MILLISECONDS: u32 = 20;
const MIN_SIGNAL_RMS: f64 = 0.000_5;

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
            self.server
                .max_audio_duration_seconds
                .saturating_add(1)
                .to_string(),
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
}

#[async_trait]
impl AudioProcessor for FfmpegAudioProcessor {
    async fn prepare(&self, upload: UploadedAudio) -> Result<PreparedAudio, AudioError> {
        if upload.size_bytes == 0 {
            return Err(AudioError::InvalidAudio);
        }
        let output_path = upload.temp_dir.path().join("prepared.wav");
        let args = self.command_args(&upload.input_path, &output_path);
        let mut child = Command::new(&self.audio.ffmpeg_binary_path)
            .args(args)
            .kill_on_drop(true)
            .stdin(Stdio::null())
            .stdout(Stdio::null())
            .stderr(Stdio::null())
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

        let max_audio_duration_seconds = self.server.max_audio_duration_seconds;
        let prepared = PreparedAudio {
            temp_dir: upload.temp_dir,
            wav_path: output_path,
        };
        tokio::task::spawn_blocking(move || {
            validate_wav_audio(&prepared.wav_path, max_audio_duration_seconds)?;
            Ok(prepared)
        })
        .await
        .map_err(|_| AudioError::ProcessingFailed)?
    }
}

fn validate_wav_audio(path: &Path, max_seconds: u64) -> Result<(), AudioError> {
    let mut reader = hound::WavReader::open(path).map_err(|_| AudioError::InvalidAudio)?;
    let spec = reader.spec();
    if spec.sample_rate != 16_000
        || spec.channels != 1
        || spec.bits_per_sample != 16
        || spec.sample_format != hound::SampleFormat::Int
    {
        return Err(AudioError::InvalidAudio);
    }
    let seconds = reader.duration() as f64 / spec.sample_rate as f64;
    if seconds > max_seconds as f64 {
        return Err(AudioError::AudioTooLong);
    }

    let samples_per_window =
        (spec.sample_rate * SIGNAL_WINDOW_MILLISECONDS / 1_000).max(1) as usize;
    let minimum_mean_square = MIN_SIGNAL_RMS * MIN_SIGNAL_RMS;
    let mut window_square_sum = 0.0;
    let mut window_samples = 0_usize;

    for sample in reader.samples::<i16>() {
        let sample = sample.map_err(|_| AudioError::InvalidAudio)?;
        let normalized = f64::from(sample) / 32_768.0;
        window_square_sum += normalized * normalized;
        window_samples += 1;

        if window_samples == samples_per_window {
            if window_square_sum / window_samples as f64 >= minimum_mean_square {
                return Ok(());
            }
            window_square_sum = 0.0;
            window_samples = 0;
        }
    }

    if window_samples > 0 && window_square_sum / window_samples as f64 >= minimum_mean_square {
        return Ok(());
    }

    Err(AudioError::NoSpeechDetected)
}

#[cfg(test)]
mod tests {
    use std::path::PathBuf;

    use super::validate_wav_audio;
    use crate::errors::AudioError;

    #[test]
    fn rejects_digital_silence_before_transcription() {
        let (_temp_dir, path) = write_wav(&vec![0; 16_000]);

        assert!(matches!(
            validate_wav_audio(&path, 600),
            Err(AudioError::NoSpeechDetected)
        ));
    }

    #[test]
    fn rejects_near_digital_silence_before_transcription() {
        let (_temp_dir, path) = write_wav(&vec![8; 16_000]);

        assert!(matches!(
            validate_wav_audio(&path, 600),
            Err(AudioError::NoSpeechDetected)
        ));
    }

    #[test]
    fn accepts_a_brief_quiet_signal_in_an_otherwise_silent_recording() {
        let mut samples = vec![0; 48_000];
        for (index, sample) in samples[16_000..16_320].iter_mut().enumerate() {
            *sample = if index.is_multiple_of(2) { 24 } else { -24 };
        }
        let (_temp_dir, path) = write_wav(&samples);

        assert!(validate_wav_audio(&path, 600).is_ok());
    }

    fn write_wav(samples: &[i16]) -> (tempfile::TempDir, PathBuf) {
        let temp_dir = tempfile::tempdir().expect("create test temp directory");
        let path = temp_dir.path().join("sample.wav");
        let spec = hound::WavSpec {
            channels: 1,
            sample_rate: 16_000,
            bits_per_sample: 16,
            sample_format: hound::SampleFormat::Int,
        };
        let mut writer = hound::WavWriter::create(&path, spec).expect("create test wav");
        write_samples(&mut writer, samples);
        writer.finalize().expect("finalize test wav");
        (temp_dir, path)
    }

    fn write_samples(
        writer: &mut hound::WavWriter<std::io::BufWriter<std::fs::File>>,
        samples: &[i16],
    ) {
        for sample in samples {
            writer.write_sample(*sample).expect("write test sample");
        }
    }
}
