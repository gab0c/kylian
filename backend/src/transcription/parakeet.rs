//! Parakeet speech recognition on the CPU, inside this process.
//!
//! The model stays loaded between requests and needs no other binaries, so the
//! same build works on Linux, macOS, and Windows.

use std::{
    io::Write,
    path::{Path, PathBuf},
    sync::Arc,
    time::Duration,
};

use async_trait::async_trait;
use sherpa_onnx::{
    OfflineNemoEncDecCtcModelConfig, OfflineRecognizer, OfflineRecognizerConfig,
    OfflineTransducerModelConfig,
};
use tokio::sync::Mutex;

use crate::{
    audio::{
        pcm::{self, SAMPLE_RATE},
        PreparedAudio,
    },
    config::TranscriptionConfig,
    errors::{AppError, TranscriptionError},
    transcription::{vocabulary::apply_vocabulary, TranscriptionEngine, TranscriptionResult},
};

/// Memory use grows with the piece length, which matters on small machines.
/// Below 20 seconds the model has too little context and makes more mistakes.
const MAX_PIECE_SAMPLES: usize = 20 * SAMPLE_RATE as usize;
const PAUSE_SEARCH_SAMPLES: usize = 8 * SAMPLE_RATE as usize;
/// By default the runtime keeps the most memory it ever needed, and a second,
/// rearranged copy of the weights. Without these, weights stored in their own
/// file (see `scripts/split-model-weights.py`) are read from disk as needed.
const RUNTIME_OPTIONS: &str = "EnableCpuMemArena=0
EnableMemPattern=0
SessionConfig.session.disable_prepacking=1
";
const MAX_AUTOMATIC_THREADS: usize = 4;

pub struct ParakeetTranscriptionEngine {
    recognizer: Arc<OfflineRecognizer>,
    /// Held by the decoding thread itself: decoding can't be interrupted, so a
    /// request that timed out must still finish before the next one starts.
    decoding: Arc<Mutex<()>>,
    model_name: String,
    timeout: Duration,
}

impl ParakeetTranscriptionEngine {
    /// Loads the model. This blocks for up to several seconds on slow machines.
    pub fn load(config: &TranscriptionConfig) -> Result<Self, AppError> {
        // Resolve links, so clients see the model's own name.
        let dir = std::fs::canonicalize(&config.model_dir)
            .unwrap_or_else(|_| PathBuf::from(&config.model_dir));
        let dir = dir.as_path();
        let mut settings = OfflineRecognizerConfig::default();
        settings.model_config.tokens = Some(required(dir, "tokens.txt")?);
        settings.model_config.num_threads = threads(config.num_threads);

        // The library only takes these options from a file, which it reads once.
        let options = runtime_options().map_err(|error| {
            AppError::SpeechModel(format!("could not write a temporary file: {error}"))
        })?;
        settings.model_config.provider = Some(format!("cpu:{}", options.path().display()));

        // The files present say which kind of Parakeet model this is.
        if dir.join("model.int8.onnx").is_file() {
            settings.model_config.nemo_ctc = OfflineNemoEncDecCtcModelConfig {
                model: Some(required(dir, "model.int8.onnx")?),
            };
        } else {
            settings.model_config.transducer = OfflineTransducerModelConfig {
                encoder: Some(required(dir, "encoder.int8.onnx")?),
                decoder: Some(required(dir, "decoder.int8.onnx")?),
                joiner: Some(required(dir, "joiner.int8.onnx")?),
            };
            settings.model_config.model_type = Some("nemo_transducer".to_string());
        }

        let recognizer = OfflineRecognizer::create(&settings).ok_or_else(|| {
            AppError::SpeechModel("the model files are damaged or unsupported".to_string())
        })?;
        Ok(Self {
            recognizer: Arc::new(recognizer),
            decoding: Arc::new(Mutex::new(())),
            model_name: dir.file_name().map_or_else(
                || "parakeet".to_string(),
                |name| name.to_string_lossy().into_owned(),
            ),
            timeout: Duration::from_secs(config.timeout_seconds),
        })
    }
}

#[async_trait]
impl TranscriptionEngine for ParakeetTranscriptionEngine {
    async fn transcribe(
        &self,
        audio: &PreparedAudio,
        language: &str,
        vocabulary: &[String],
    ) -> Result<TranscriptionResult, TranscriptionError> {
        let bytes = tokio::fs::read(&audio.wav_path)
            .await
            .map_err(|_| TranscriptionError::Failed)?;
        let samples = pcm::from_wav(&bytes).map_err(|_| TranscriptionError::Failed)?;
        let result = self.transcribe_samples(samples, language).await?;
        if result.raw_text.is_empty() {
            return Err(TranscriptionError::NoSpeechDetected);
        }
        Ok(TranscriptionResult {
            raw_text: apply_vocabulary(&result.raw_text, vocabulary),
        })
    }

    /// The language is not used: each Parakeet model either detects it or only
    /// knows one.
    async fn transcribe_samples(
        &self,
        samples: Vec<f32>,
        _language: &str,
    ) -> Result<TranscriptionResult, TranscriptionError> {
        let recognizer = Arc::clone(&self.recognizer);
        let decoding = Arc::clone(&self.decoding);
        let work = async move {
            let turn = decoding.lock_owned().await;
            tokio::task::spawn_blocking(move || {
                let _turn = turn;
                decode(&recognizer, &samples)
            })
            .await
            .map_err(|_| TranscriptionError::Failed)?
        };
        let raw_text = tokio::time::timeout(self.timeout, work)
            .await
            .map_err(|_| TranscriptionError::Timeout(self.timeout))??;
        Ok(TranscriptionResult { raw_text })
    }

    fn model_name(&self) -> String {
        self.model_name.clone()
    }
}

fn decode(recognizer: &OfflineRecognizer, samples: &[f32]) -> Result<String, TranscriptionError> {
    let mut text = String::new();
    for piece in pcm::split_at_pauses(samples, MAX_PIECE_SAMPLES, PAUSE_SEARCH_SAMPLES) {
        if pcm::is_silent(piece) {
            continue;
        }
        let stream = recognizer.create_stream();
        stream.accept_waveform(SAMPLE_RATE as i32, piece);
        recognizer.decode(&stream);
        let result = stream.get_result().ok_or(TranscriptionError::Failed)?;
        let piece_text = result.text.trim();
        if !text.is_empty() && !piece_text.is_empty() {
            text.push(' ');
        }
        text.push_str(piece_text);
    }
    Ok(text)
}

fn runtime_options() -> std::io::Result<tempfile::NamedTempFile> {
    let mut file = tempfile::NamedTempFile::new()?;
    file.write_all(RUNTIME_OPTIONS.as_bytes())?;
    Ok(file)
}

fn required(dir: &Path, name: &str) -> Result<String, AppError> {
    let path: PathBuf = dir.join(name);
    if path.is_file() {
        Ok(path.to_string_lossy().into_owned())
    } else {
        Err(AppError::SpeechModel(format!(
            "{name} is missing from transcription.model_dir"
        )))
    }
}

fn threads(configured: usize) -> i32 {
    let count = if configured == 0 {
        std::thread::available_parallelism()
            .map_or(1, |cores| cores.get().min(MAX_AUTOMATIC_THREADS))
    } else {
        configured
    };
    i32::try_from(count).unwrap_or(1)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn a_missing_model_is_an_error_instead_of_a_crash() {
        let dir = tempfile::tempdir().unwrap();
        let config = TranscriptionConfig {
            model_dir: dir.path().to_string_lossy().into_owned(),
            ..TranscriptionConfig::default()
        };
        let error = ParakeetTranscriptionEngine::load(&config).err().unwrap();
        assert!(error.to_string().contains("tokens.txt is missing"));
    }
}
