//! One dictation, from key press to inserted text.
//!
//! The addon sends lines:
//! - `stop`: the key was released, transcribe the recording.
//! - `inserted`: the text reached the application.
//! - Closing the stream cancels the dictation, whatever stage it is in.
//!
//! The helper answers with NUL-terminated messages:
//! - `listening`: the microphone is recording.
//! - `text:…` or `error:…`: the result. Exactly one of them is sent.

use std::{future::pending, io, time::Duration};

use thiserror::Error;
use tokio::{
    io::{AsyncBufRead, AsyncWrite, AsyncWriteExt, Lines},
    time::sleep,
};

use crate::{
    backend::{Backend, BackendError, Dictation},
    microphone::{Microphone, MicrophoneError, Recording},
};

/// Just under the backend's default limit of ten minutes, so that a very long
/// dictation is transcribed instead of rejected.
const MAX_RECORDING: Duration = Duration::from_secs(595);

#[derive(Debug, Error)]
enum DictationError {
    #[error(transparent)]
    Microphone(#[from] MicrophoneError),
    #[error(transparent)]
    Backend(#[from] BackendError),
}

/// What the addon asked for so far.
struct Commands<R> {
    lines: Lines<R>,
    stopped: bool,
}

impl<R: AsyncBufRead + Unpin> Commands<R> {
    /// Resolves when the user cancels.
    async fn cancelled(&mut self) {
        while let Some(line) = self.next().await {
            self.stopped |= line == "stop";
        }
    }

    /// Resolves with `true` when the key is released, `false` when cancelled.
    async fn released(&mut self) -> bool {
        while !self.stopped {
            match self.next().await {
                Some(line) => self.stopped = line == "stop",
                None => return false,
            }
        }
        true
    }

    async fn next(&mut self) -> Option<String> {
        self.lines.next_line().await.ok().flatten()
    }
}

pub async fn run<M, R, W>(
    microphone: M,
    backend: &Backend,
    commands: R,
    mut events: W,
) -> io::Result<()>
where
    M: Microphone,
    R: AsyncBufRead + Unpin,
    W: AsyncWrite + Unpin,
{
    use tokio::io::AsyncBufReadExt;
    let mut commands = Commands {
        lines: commands.lines(),
        stopped: false,
    };
    match dictate(microphone, backend, &mut commands, &mut events).await {
        Ok(None) => Ok(()),
        Ok(Some(dictation)) => {
            let text = single_line(&dictation.final_text);
            send(&mut events, &format!("text:{text}")).await?;
            while let Some(line) = commands.next().await {
                if line == "inserted" {
                    // The text is already in place, so this only affects history.
                    return backend
                        .report_inserted(&dictation.id)
                        .await
                        .map_err(io::Error::other);
                }
            }
            Ok(())
        }
        Err(error) => send(&mut events, &format!("error:{error}")).await,
    }
}

/// Returns `None` when the user cancelled.
async fn dictate<M, R, W>(
    microphone: M,
    backend: &Backend,
    commands: &mut Commands<R>,
    events: &mut W,
) -> Result<Option<Dictation>, DictationError>
where
    M: Microphone,
    R: AsyncBufRead + Unpin,
    W: AsyncWrite + Unpin,
{
    let recording = tokio::select! {
        recording = microphone.start() => recording?,
        // Never open the microphone after the user has let go.
        released = commands.released() => return if released {
            Err(MicrophoneError::NotReady.into())
        } else {
            Ok(None)
        },
    };
    // If the addon is gone, its closed stream cancels the dictation below.
    let _ = send(events, "listening").await;

    let backend_problem = async {
        match backend.check().await {
            Ok(()) => pending().await,
            Err(error) => error,
        }
    };
    tokio::select! {
        biased;
        released = commands.released() => if !released { return Ok(None) },
        error = backend_problem => return Err(error.into()),
        () = sleep(MAX_RECORDING) => {}
    }

    let transcription = async {
        let wav = recording.finish().await?;
        Ok(Some(backend.dictate(wav).await?))
    };
    tokio::select! {
        dictation = transcription => dictation,
        () = commands.cancelled() => Ok(None),
    }
}

async fn send(events: &mut (impl AsyncWrite + Unpin), message: &str) -> io::Result<()> {
    events.write_all(message.as_bytes()).await?;
    events.write_all(&[0]).await?;
    events.flush().await
}

/// A line break would press Enter in a terminal or send a half-finished chat
/// message, so inserted text never contains control characters.
fn single_line(text: &str) -> String {
    text.split(|c: char| c.is_control())
        .map(str::trim)
        .filter(|part| !part.is_empty())
        .collect::<Vec<_>>()
        .join(" ")
}

#[cfg(test)]
mod tests {
    use std::sync::{Arc, Mutex};

    use axum::{
        extract::{Multipart, Path, State},
        http::StatusCode,
        routing::{get, post, put},
        Json, Router,
    };
    use serde_json::{json, Value};
    use tokio::{
        io::{duplex, split, AsyncReadExt, BufReader, DuplexStream},
        net::TcpListener,
        task::JoinHandle,
    };

    use super::*;

    /// Requests the fake backend received, in order.
    type Log = Arc<Mutex<Vec<String>>>;

    /// Never gets ready when the error is `NotReady`.
    struct FakeMicrophone(Result<(), MicrophoneError>);
    struct FakeRecording;

    impl Microphone for FakeMicrophone {
        type Recording = FakeRecording;
        async fn start(self) -> Result<FakeRecording, MicrophoneError> {
            if let Err(MicrophoneError::NotReady) = self.0 {
                pending::<()>().await;
            }
            self.0.map(|()| FakeRecording)
        }
    }

    impl Recording for FakeRecording {
        async fn finish(self) -> Result<Vec<u8>, MicrophoneError> {
            Ok(b"fake wav".to_vec())
        }
    }

    async fn dictate(State(log): State<Log>, mut form: Multipart) -> (StatusCode, Json<Value>) {
        let mut fields = Vec::new();
        while let Some(field) = form.next_field().await.unwrap() {
            let name = field.name().unwrap().to_owned();
            let content_type = field.content_type().unwrap_or("-").to_owned();
            fields.push(format!(
                "{name}[{content_type}]={}",
                field.text().await.unwrap()
            ));
        }
        let formal = fields.iter().any(|field| field.ends_with("=formal"));
        log.lock()
            .unwrap()
            .push(format!("dictate {}", fields.join(" ")));
        if formal {
            let error = json!({"error": {"code": "no_speech_detected", "message": "No speech."}});
            (StatusCode::UNPROCESSABLE_ENTITY, Json(error))
        } else {
            let answer = json!({"id": "42", "final_text": " Hello\nworld é🎉\n", "extra": 1});
            (StatusCode::OK, Json(answer))
        }
    }

    async fn delivery(State(log): State<Log>, Path(id): Path<String>, Json(body): Json<Value>) {
        log.lock().unwrap().push(format!("delivery {id} {body}"));
    }

    async fn fake_backend() -> (String, Log) {
        let log = Log::default();
        let profiles =
            || async { Json(json!({"profiles": [{"id": "default"}, {"id": "formal"}]})) };
        let app = Router::new()
            .route("/v1/profiles", get(profiles))
            .route("/v1/dictate", post(dictate))
            .route("/v1/history/:id/delivery", put(delivery))
            .with_state(log.clone());
        let listener = TcpListener::bind("127.0.0.1:0").await.unwrap();
        let url = format!("http://{}/", listener.local_addr().unwrap());
        tokio::spawn(async move { axum::serve(listener, app).await.unwrap() });
        (url, log)
    }

    /// Plays the addon's side of one session.
    struct Addon {
        stream: DuplexStream,
        session: JoinHandle<io::Result<()>>,
    }

    impl Addon {
        fn start(url: &str, profile: &str, microphone: FakeMicrophone) -> Self {
            let (stream, helper) = duplex(1024);
            let backend = Backend::new(url.to_owned(), profile.to_owned());
            let session = async move {
                let (commands, events) = split(helper);
                run(microphone, &backend, BufReader::new(commands), events).await
            };
            Self {
                stream,
                session: tokio::task::spawn_local(session),
            }
        }

        async fn say(&mut self, command: &str) {
            self.stream.write_all(command.as_bytes()).await.unwrap();
        }

        async fn hear(&mut self) -> String {
            let mut message = Vec::new();
            loop {
                match self.stream.read_u8().await.unwrap() {
                    0 => return String::from_utf8(message).unwrap(),
                    byte => message.push(byte),
                }
            }
        }

        async fn close(self) -> io::Result<()> {
            drop(self.stream);
            self.session.await.unwrap()
        }
    }

    async fn local<T>(test: impl std::future::Future<Output = T>) -> T {
        tokio::task::LocalSet::new().run_until(test).await
    }

    #[tokio::test]
    async fn returns_text_and_reports_insertion() {
        local(async {
            let (url, log) = fake_backend().await;
            let mut addon = Addon::start(&url, "default", FakeMicrophone(Ok(())));
            assert_eq!(addon.hear().await, "listening");
            addon.say("stop\n").await;
            assert_eq!(addon.hear().await, "text:Hello world é🎉");
            addon.say("inserted\n").await;
            addon.session.await.unwrap().unwrap();
            assert_eq!(
                *log.lock().unwrap(),
                [
                    "dictate audio[audio/wav]=fake wav profile[-]=default \
                     client_metadata[-]={\"name\":\"Kylian Linux\",\"platform\":\"linux\"}",
                    "delivery 42 {\"status\":\"inserted\"}",
                ]
            );
        })
        .await;
    }

    #[tokio::test]
    async fn text_that_was_not_inserted_is_not_reported() {
        local(async {
            let (url, log) = fake_backend().await;
            let mut addon = Addon::start(&url, "default", FakeMicrophone(Ok(())));
            addon.hear().await;
            addon.say("stop\n").await;
            addon.hear().await;
            addon.close().await.unwrap();
            assert_eq!(log.lock().unwrap().len(), 1);
        })
        .await;
    }

    #[tokio::test]
    async fn closing_while_recording_never_uploads() {
        local(async {
            let (url, log) = fake_backend().await;
            let mut addon = Addon::start(&url, "default", FakeMicrophone(Ok(())));
            addon.hear().await;
            addon.close().await.unwrap();
            assert!(log.lock().unwrap().is_empty());
        })
        .await;
    }

    #[tokio::test]
    async fn reports_an_unreachable_backend_while_still_recording() {
        local(async {
            let listener = TcpListener::bind("127.0.0.1:0").await.unwrap();
            let url = format!("http://{}", listener.local_addr().unwrap());
            drop(listener);
            let mut addon = Addon::start(&url, "default", FakeMicrophone(Ok(())));
            addon.hear().await;
            let message = addon.hear().await;
            assert!(
                message.starts_with("error:Kylian's backend is not reachable"),
                "{message}"
            );
        })
        .await;
    }

    #[tokio::test]
    async fn reports_an_unknown_profile_while_still_recording() {
        local(async {
            let (url, _) = fake_backend().await;
            let mut addon = Addon::start(&url, "poetry", FakeMicrophone(Ok(())));
            addon.hear().await;
            assert!(addon.hear().await.contains("\"poetry\" does not exist"));
        })
        .await;
    }

    #[tokio::test]
    async fn passes_on_the_backends_error_message() {
        local(async {
            let (url, _) = fake_backend().await;
            let mut addon = Addon::start(&url, "formal", FakeMicrophone(Ok(())));
            addon.hear().await;
            addon.say("stop\n").await;
            assert_eq!(addon.hear().await, "error:No speech.");
        })
        .await;
    }

    #[tokio::test]
    async fn releasing_before_the_microphone_is_ready_records_nothing() {
        local(async {
            let (url, log) = fake_backend().await;
            let microphone = FakeMicrophone(Err(MicrophoneError::NotReady));
            let mut addon = Addon::start(&url, "default", microphone);
            addon.say("stop\n").await;
            assert!(addon.hear().await.contains("not ready yet"));
            addon.close().await.unwrap();
            assert!(log.lock().unwrap().is_empty());
        })
        .await;
    }

    #[tokio::test]
    async fn reports_a_missing_microphone() {
        local(async {
            let (url, _) = fake_backend().await;
            let microphone = FakeMicrophone(Err(MicrophoneError::NotFound));
            let mut addon = Addon::start(&url, "default", microphone);
            assert!(addon.hear().await.starts_with("error:No microphone"));
        })
        .await;
    }

    #[test]
    fn control_characters_never_reach_the_application() {
        assert_eq!(
            single_line("\n one \r\n\ntwo\tthree\u{1b}\0 \n"),
            "one two three"
        );
        assert_eq!(single_line("\n \n"), "");
    }
}
