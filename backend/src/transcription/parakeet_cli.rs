use std::{
    collections::VecDeque,
    path::Path,
    process::Stdio,
    sync::{Arc, Mutex, MutexGuard, PoisonError},
    time::Duration,
};

use async_trait::async_trait;
use tokio::{
    io::{AsyncReadExt, AsyncWriteExt},
    process::Child,
    sync::{OwnedSemaphorePermit, Semaphore},
};

use crate::{
    audio::PreparedAudio,
    config::TranscriptionConfig,
    errors::TranscriptionError,
    transcription::{
        cli,
        live::{SpeechDecoder, Token},
        vocabulary::apply_vocabulary,
        LiveTranscription, TranscriptionEngine, TranscriptionResult,
    },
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
    live_slot: Arc<Semaphore>,
}

impl ParakeetCliTranscriptionEngine {
    pub fn new(config: TranscriptionConfig) -> Self {
        Self {
            config,
            live_slot: Arc::new(Semaphore::new(1)),
        }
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
        if !self.supports_language(language) {
            return Err(TranscriptionError::InvalidLanguage);
        }
        let output_prefix = audio.temp_dir.path().join("transcript");
        let args = self.command_args(&audio.wav_path, &output_prefix);
        let raw_text = cli::run(&self.config, args, &output_prefix).await?;
        let raw_text = apply_vocabulary(&raw_text, vocabulary);
        Ok(TranscriptionResult { raw_text })
    }

    fn supports_language(&self, language: &str) -> bool {
        supports_language(language)
    }

    fn model_name(&self) -> String {
        cli::model_name(&self.config)
    }

    fn start_live(&self, vocabulary: &[String]) -> Option<LiveTranscription> {
        let slot = self.live_slot.clone().try_acquire_owned().ok()?;
        let decoder = WarmParakeet {
            config: self.config.clone(),
            standby: Mutex::default(),
            _slot: slot,
        };
        let vocabulary = vocabulary.to_vec();
        Some(LiveTranscription::start(Arc::new(decoder), move |text| {
            apply_vocabulary(&text, &vocabulary)
        }))
    }
}

/// Stops an unneeded process and collects its exit status right away. `kill_on_drop` alone can leave
/// it as a zombie until the server next starts a process.
struct Decoder(Option<Child>);

impl Drop for Decoder {
    fn drop(&mut self) {
        let Some(mut child) = self.0.take().filter(|child| child.id().is_some()) else {
            return;
        };
        let _ = child.start_kill();
        if let Ok(runtime) = tokio::runtime::Handle::try_current() {
            runtime.spawn(async move { child.wait().await });
        }
    }
}

/// Runs one `parakeet-cli` process per pass. The process loads the model first and then reads the
/// audio from its input, so one that was started early has only the audio left to work on.
struct WarmParakeet {
    config: TranscriptionConfig,
    standby: Mutex<VecDeque<Decoder>>,
    _slot: OwnedSemaphorePermit,
}

impl WarmParakeet {
    fn spawn(&self) -> Result<Decoder, TranscriptionError> {
        cli::command(&self.config)
            .args(["--model", &self.config.model_path])
            .args(["--file", "-", "--print-segments", "--no-prints"])
            .stdin(Stdio::piped())
            .stdout(Stdio::null())
            .stderr(Stdio::piped())
            .spawn()
            .map(|child| Decoder(Some(child)))
            .map_err(|_| TranscriptionError::BinaryMissing)
    }

    fn standby(&self) -> MutexGuard<'_, VecDeque<Decoder>> {
        self.standby.lock().unwrap_or_else(PoisonError::into_inner)
    }

    async fn run(mut decoder: Decoder, wav: Vec<u8>) -> Result<Vec<Token>, TranscriptionError> {
        let child = decoder.0.as_mut().ok_or(TranscriptionError::Failed)?;
        let failed = |_| TranscriptionError::Failed;
        let mut input = child.stdin.take().ok_or(TranscriptionError::Failed)?;
        let mut output = child.stderr.take().ok_or(TranscriptionError::Failed)?;
        let mut report = Vec::new();
        let send = async {
            input.write_all(&wav).await?;
            drop(input);
            Ok(())
        };
        tokio::try_join!(send, output.read_to_end(&mut report)).map_err(failed)?;
        if !child.wait().await.map_err(failed)?.success() {
            return Err(TranscriptionError::Failed);
        }
        parse_report(&String::from_utf8_lossy(&report)).ok_or(TranscriptionError::Failed)
    }
}

#[async_trait]
impl SpeechDecoder for WarmParakeet {
    fn warm_up(&self, count: usize) {
        let mut standby = self.standby();
        let missing = count.saturating_sub(standby.len());
        standby.extend((0..missing).filter_map(|_| self.spawn().ok()));
    }

    async fn decode(&self, samples: Vec<i16>) -> Result<Vec<Token>, TranscriptionError> {
        let ready = self.standby().pop_front();
        let decoder = match ready {
            Some(decoder) => decoder,
            None => self.spawn()?,
        };
        let timeout = Duration::from_secs(self.config.timeout_seconds);
        tokio::time::timeout(timeout, Self::run(decoder, wav(&samples)))
            .await
            .map_err(|_| TranscriptionError::Timeout(timeout))?
    }
}

/// Reads the tokens `--print-segments` lists, one per line:
/// `  [ 0] id= 1976 frame=  3 … t0=  24 t1=  56 word_start=true "▁And"`
///
/// Returns `None` if the output is not such a report, which must not be mistaken for silence.
fn parse_report(report: &str) -> Option<Vec<Token>> {
    let (_, report) = report.split_once("\nSegments (")?;
    let (segments, report) = report.split_once("):")?;
    let mut missing_segments: usize = segments.parse().ok()?;
    let mut announced = 0;
    let mut tokens = Vec::new();
    for line in report.lines() {
        if let Some(count) = line.strip_prefix("Tokens [") {
            missing_segments = missing_segments.checked_sub(1)?;
            announced += count.split_once(']')?.0.parse::<usize>().ok()?;
        } else if line.trim_start().starts_with('[') {
            tokens.push(parse_token(line)?);
        }
    }
    (missing_segments == 0 && tokens.len() == announced).then_some(tokens)
}

fn parse_token(line: &str) -> Option<Token> {
    let number = |name: &str| {
        let (_, value) = line.split_once(name)?;
        value.split_whitespace().next()
    };
    let (_, flag_and_text) = line.split_once(" word_start=")?;
    let (_, text) = flag_and_text.split_once('"')?;
    Some(Token {
        text: text.strip_suffix('"')?.replace('▁', " "),
        start_cs: number(" t0=")?.parse().ok()?,
        end_cs: number(" t1=")?.parse().ok()?,
        probability: number(" p=")?.parse().ok()?,
    })
}

/// A complete 16 kHz mono 16-bit WAV file.
fn wav(samples: &[i16]) -> Vec<u8> {
    let size = samples.len() as u32 * 2;
    let mut wav = Vec::with_capacity(44 + samples.len() * 2);
    wav.extend(b"RIFF");
    wav.extend((36 + size).to_le_bytes());
    wav.extend(b"WAVEfmt \x10\0\0\0\x01\0\x01\0");
    wav.extend(16_000_u32.to_le_bytes());
    wav.extend(32_000_u32.to_le_bytes());
    wav.extend(b"\x02\0\x10\0data");
    wav.extend(size.to_le_bytes());
    wav.extend(samples.iter().flat_map(|sample| sample.to_le_bytes()));
    wav
}

#[cfg(test)]
mod tests {
    use super::{parse_report, ParakeetCliTranscriptionEngine};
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

    #[test]
    fn reads_the_text_and_times_from_a_report() {
        let report = concat!(
            "read_audio_data: read 153912 bytes from stdin\n\nSegments (1):\n",
            "Segment 0: [0 -> 481] \"¿Qué \"tal\"?\"\nTokens [2]:\n",
            "  [ 0] id= 5058 frame=  1 p=0.7769 t0=   8 t1=  16 word_start=true \"▁¿Qué\"\n",
            "  [ 1] id=    7 frame=  4 p=0.9999 t0=  32 t1=  40 word_start=false \"\"\"\n",
        );
        let tokens = parse_report(report).unwrap();
        assert_eq!(tokens.len(), 2);
        assert_eq!(
            (
                tokens[0].text.as_str(),
                tokens[0].start_cs,
                tokens[0].end_cs,
                tokens[0].probability
            ),
            (" ¿Qué", 8, 16, 0.7769)
        );
        assert_eq!(tokens[1].text, "\"");
        // Silence is an empty report. Anything unexpected is a failure, not silence.
        assert_eq!(parse_report("\nSegments (0):\n").unwrap(), []);
        assert!(parse_report("error: failed to load Parakeet model\n").is_none());
        assert!(parse_report(&report.replace("t1=", "end=")).is_none());
        assert!(parse_report(&report.replace("Tokens [2]", "Tokens [3]")).is_none());
        assert!(parse_report(report.split("Tokens").next().unwrap()).is_none());
        assert!(parse_report("\nSegments (1):\nTokens [0").is_none());
    }
}
