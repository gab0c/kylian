//! Microphone capture through the PulseAudio protocol, which PipeWire also speaks.

use std::{
    future::Future,
    io::Cursor,
    os::unix::net::UnixStream,
    sync::{Arc, Mutex, PoisonError},
    time::Duration,
};

use pulseaudio::{protocol, Client, ClientError, RecordStream};
use thiserror::Error;
use tokio::sync::Notify;

const SAMPLE_RATE: u32 = 16_000;
const FRAGMENT_BYTES: u32 = SAMPLE_RATE * 2 / 50; // 20 ms
const COOKIE_BYTES: usize = 256;
const START_TIMEOUT: Duration = Duration::from_secs(5);
/// Audio still on its way from the device when recording stops. Without it the
/// end of the last word is cut off.
const TAIL: Duration = Duration::from_millis(100);

#[derive(Debug, Error)]
pub enum MicrophoneError {
    #[error("No microphone was found. Connect or enable one and try again.")]
    NotFound,
    #[error("The microphone could not be opened. Check your sound settings.")]
    Unavailable,
    #[error("The microphone was not ready yet. Speak once you see \"Listening…\".")]
    NotReady,
    #[error("The microphone did not deliver any sound. Check your sound settings.")]
    NoAudio,
}

/// 16 kHz mono s16le PCM bytes captured so far. A live stream reader follows
/// along while the full recording stays available for HTTP fallback.
#[derive(Clone, Default)]
pub struct PcmBuffer {
    inner: Arc<PcmBufferInner>,
}

#[derive(Default)]
struct PcmBufferInner {
    state: Mutex<PcmState>,
    changed: Notify,
}

#[derive(Default)]
struct PcmState {
    bytes: Vec<u8>,
    closed: bool,
}

impl PcmBuffer {
    pub fn push(&self, chunk: &[u8]) {
        if chunk.is_empty() {
            return;
        }
        let mut state = self
            .inner
            .state
            .lock()
            .unwrap_or_else(PoisonError::into_inner);
        if state.closed {
            return;
        }
        state.bytes.extend_from_slice(chunk);
        drop(state);
        self.inner.changed.notify_waiters();
    }

    pub fn close(&self) {
        let mut state = self
            .inner
            .state
            .lock()
            .unwrap_or_else(PoisonError::into_inner);
        state.closed = true;
        drop(state);
        self.inner.changed.notify_waiters();
    }

    /// Waits for new PCM bytes starting at `offset`, or returns `None` once the
    /// buffer is closed and completely drained.
    pub async fn read_next(&self, offset: &mut usize) -> Option<Vec<u8>> {
        loop {
            let notified = self.inner.changed.notified();
            {
                let state = self
                    .inner
                    .state
                    .lock()
                    .unwrap_or_else(PoisonError::into_inner);
                if state.bytes.len() > *offset {
                    let chunk = state.bytes[*offset..].to_vec();
                    *offset = state.bytes.len();
                    return Some(chunk);
                }
                if state.closed {
                    return None;
                }
            }
            notified.await;
        }
    }

    pub fn to_wav(&self) -> Result<Vec<u8>, MicrophoneError> {
        let state = self
            .inner
            .state
            .lock()
            .unwrap_or_else(PoisonError::into_inner);
        if state.bytes.is_empty() {
            return Err(MicrophoneError::NoAudio);
        }
        encode_wav(&state.bytes).map_err(|_| MicrophoneError::NoAudio)
    }
}

pub trait Microphone {
    type Recording: Recording;

    /// Resolves once sound is actually being captured.
    fn start(self) -> impl Future<Output = Result<Self::Recording, MicrophoneError>>;
}

/// An active recording. Dropping it releases the microphone and the audio.
pub trait Recording {
    /// Returns the shared PCM buffer receiving live audio while recording.
    fn buffer(&self) -> PcmBuffer;

    /// Stops recording, closes the buffer, and returns a WAV file.
    fn finish(self) -> impl Future<Output = Result<Vec<u8>, MicrophoneError>>;
}

/// The input device selected in the desktop's sound settings.
pub struct DefaultMicrophone;

pub struct PulseRecording {
    stream: Option<RecordStream>,
    // Dropping the client would end the stream.
    _client: Client,
    buffer: PcmBuffer,
}

impl Drop for PulseRecording {
    fn drop(&mut self) {
        self.buffer.close();
    }
}

impl Microphone for DefaultMicrophone {
    type Recording = PulseRecording;

    async fn start(self) -> Result<PulseRecording, MicrophoneError> {
        tokio::time::timeout(START_TIMEOUT, open())
            .await
            .map_err(|_| MicrophoneError::Unavailable)?
    }
}

fn connect() -> Result<Client, ClientError> {
    let path = pulseaudio::socket_path_from_env().ok_or(ClientError::ServerUnavailable)?;
    let socket = UnixStream::connect(path)?;
    // PipeWire ignores the cookie's content but rejects any other length, and
    // the file does not exist on every system.
    let cookie = pulseaudio::cookie_path_from_env()
        .and_then(|path| std::fs::read(path).ok())
        .unwrap_or_else(|| vec![0; COOKIE_BYTES]);
    Client::new_unix(c"Kylian", socket, Some(cookie))
}

async fn open() -> Result<PulseRecording, MicrophoneError> {
    // The handshake blocks, which must not hold up a cancelled dictation.
    let client = tokio::task::spawn_blocking(connect)
        .await
        .map_err(|_| MicrophoneError::Unavailable)?
        .map_err(|_| MicrophoneError::Unavailable)?;
    let source = client
        .source_info_by_name(protocol::DEFAULT_SOURCE.to_owned())
        .await
        .map_err(|error| match error {
            ClientError::ServerError(protocol::PulseError::NoEntity) => MicrophoneError::NotFound,
            _ => MicrophoneError::Unavailable,
        })?;
    // Without a microphone the default source is a speaker monitor, which would
    // record whatever the computer is playing.
    if source.monitor_of_sink_index.is_some() || source.monitor_of_sink_name.is_some() {
        return Err(MicrophoneError::NotFound);
    }

    let buffer = PcmBuffer::default();
    let sink = buffer.clone();
    let params = protocol::RecordStreamParams {
        source_index: Some(source.index),
        sample_spec: protocol::SampleSpec {
            format: protocol::SampleFormat::S16Le,
            channels: 1,
            sample_rate: SAMPLE_RATE,
        },
        channel_map: protocol::ChannelMap::mono(),
        buffer_attr: protocol::stream::BufferAttr {
            fragment_size: FRAGMENT_BYTES,
            ..Default::default()
        },
        flags: protocol::stream::StreamFlags {
            adjust_latency: true,
            ..Default::default()
        },
        ..Default::default()
    };
    let stream = client
        .create_record_stream(params, move |data: &[u8]| {
            sink.push(data);
        })
        .await
        .map_err(|_| MicrophoneError::Unavailable)?;
    stream
        .started()
        .await
        .map_err(|_| MicrophoneError::Unavailable)?;
    Ok(PulseRecording {
        stream: Some(stream),
        _client: client,
        buffer,
    })
}

impl Recording for PulseRecording {
    fn buffer(&self) -> PcmBuffer {
        self.buffer.clone()
    }

    async fn finish(mut self) -> Result<Vec<u8>, MicrophoneError> {
        tokio::time::sleep(TAIL).await;
        // The sound is already captured, so a failed goodbye does not matter.
        if let Some(stream) = self.stream.take() {
            let _ = tokio::time::timeout(TAIL, stream.delete()).await;
        }
        self.buffer.close();
        self.buffer.to_wav()
    }
}

fn encode_wav(pcm: &[u8]) -> Result<Vec<u8>, hound::Error> {
    let mut wav = Cursor::new(Vec::with_capacity(pcm.len() + 44));
    let mut writer = hound::WavWriter::new(
        &mut wav,
        hound::WavSpec {
            channels: 1,
            sample_rate: SAMPLE_RATE,
            bits_per_sample: 16,
            sample_format: hound::SampleFormat::Int,
        },
    )?;
    for sample in pcm.as_chunks().0 {
        writer.write_sample(i16::from_le_bytes(*sample))?;
    }
    writer.finalize()?;
    Ok(wav.into_inner())
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn wav_round_trips() {
        let pcm: Vec<u8> = [0i16, 1, -1, i16::MAX, i16::MIN]
            .iter()
            .flat_map(|sample| sample.to_le_bytes())
            .collect();
        let wav = encode_wav(&pcm).unwrap();
        let mut reader = hound::WavReader::new(Cursor::new(wav)).unwrap();
        assert_eq!(reader.spec().sample_rate, SAMPLE_RATE);
        assert_eq!(reader.spec().channels, 1);
        let samples: Vec<i16> = reader.samples().map(Result::unwrap).collect();
        assert_eq!(samples, [0, 1, -1, i16::MAX, i16::MIN]);
    }

    #[tokio::test]
    async fn pcm_buffer_streams_chunks_and_keeps_full_wav() {
        let buffer = PcmBuffer::default();
        let producer = buffer.clone();
        let handle = tokio::spawn(async move {
            producer.push(&[1, 0, 2, 0]);
            tokio::task::yield_now().await;
            producer.push(&[3, 0, 4, 0]);
            producer.close();
        });
        let mut offset = 0;
        let mut received = Vec::new();
        while let Some(chunk) = buffer.read_next(&mut offset).await {
            received.extend_from_slice(&chunk);
        }
        handle.await.unwrap();
        assert_eq!(received, [1, 0, 2, 0, 3, 0, 4, 0]);
        let wav = buffer.to_wav().unwrap();
        let mut reader = hound::WavReader::new(Cursor::new(wav)).unwrap();
        let samples: Vec<i16> = reader.samples().map(Result::unwrap).collect();
        assert_eq!(samples, [1, 2, 3, 4]);
    }
}
