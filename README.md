# i-hate-typing

Local-first dictation backend for a Wispr Flow–style voice-to-text workflow.

This repository currently contains the backend MVP only. It exposes an HTTP API that accepts audio, normalizes it locally with FFmpeg, transcribes with a local `whisper.cpp` CLI binary, optionally rewrites the transcript through local Ollama, and stores completed jobs in SQLite.

## Current scope

Implemented:

- Axum/Tokio HTTP server.
- `GET /health`.
- `POST /v1/dictate` multipart endpoint.
- FFmpeg audio normalization for common client-native formats.
- whisper.cpp CLI subprocess integration.
- Optional Ollama rewrite through localhost.
- Built-in rewrite profiles.
- SQLite history endpoints.
- TOML configuration and environment overrides.
- Structured JSON error responses.

Deferred:

- WebSocket streaming.
- Native whisper bindings.
- Custom profiles.
- Timestamp and segment metadata.
- macOS app, global hotkey, clipboard paste, mobile clients, cloud sync, users, billing, and telemetry.

## Prerequisites

Install:

- Rust stable toolchain.
- FFmpeg available on `PATH`, or configured through `LOCAL_DICTATION_FFMPEG_BINARY`.
- For local ASR: `whisper.cpp` with `whisper-cli` built and a compatible `ggml-*.bin` model.
- Optional: Ollama running locally for rewrite support.

The repo includes automation for whisper.cpp so users do not need to manually wire binary/model paths.

## Recommended local setup

From the repo root:

```bash
scripts/bootstrap-whisper-cpp.sh --model base.en --write-config
```

This will:

- clone whisper.cpp into `~/.local/share/local-dictation/whisper.cpp`;
- build `whisper-cli`;
- download `ggml-base.en.bin`;
- optionally write `~/.config/local-dictation/config.toml`.

The bootstrap script requires `git`, `cmake`, and `curl`. FFmpeg is still required at runtime. On macOS with Homebrew:

```bash
brew install cmake ffmpeg
```

Then run:

```bash
cd backend
cargo run
```

Or use the wrapper:

```bash
scripts/run-local-backend.sh
```

If you want a different model:

```bash
scripts/bootstrap-whisper-cpp.sh --model small.en --write-config
LOCAL_DICTATION_WHISPER_MODEL_NAME=small.en scripts/run-local-backend.sh
```

Common whisper.cpp models include `tiny.en`, `base.en`, `small.en`, `medium.en`, and multilingual variants without `.en`.

## Docker setup

Docker is useful for reproducible local/server testing. It is not the ideal future Mac-app UX because it requires Docker to be installed and running.

Build and run the backend container:

```bash
docker compose up --build
```

The image includes:

- the Rust backend binary;
- FFmpeg;
- `whisper-cli`;
- the selected whisper.cpp model.

Defaults:

- model: `base.en`;
- rewrite: disabled;
- API exposed only on host loopback as `127.0.0.1:8787`;
- SQLite data stored in the `local-dictation-data` Docker volume.

Use another model:

```bash
WHISPER_MODEL=small.en docker compose up --build
```

Test:

```bash
curl http://127.0.0.1:8787/health
curl -F "audio=@sample.wav;type=audio/wav" -F rewrite=false http://127.0.0.1:8787/v1/dictate
```

Ollama rewrite is disabled in the Docker default because this backend intentionally restricts LLM calls to loopback URLs. Calling a host Ollama from inside Docker usually requires `host.docker.internal`, which is not loopback inside the container. For now, use Docker for ASR-only testing, or run the backend directly on the host when testing Ollama.

## Configuration

Default config path:

```text
~/.config/local-dictation/config.toml
```

You can also set:

```bash
export LOCAL_DICTATION_CONFIG=/path/to/config.toml
```

See [config.example.toml](config.example.toml).

Important environment overrides:

```bash
export LOCAL_DICTATION_PORT=8787
export LOCAL_DICTATION_HOST=127.0.0.1
export LOCAL_DICTATION_FFMPEG_BINARY=ffmpeg
export LOCAL_DICTATION_WHISPER_BINARY=/path/to/whisper-cli
export LOCAL_DICTATION_WHISPER_MODEL=/path/to/ggml-base.en.bin
export LOCAL_DICTATION_OLLAMA_URL=http://127.0.0.1:11434
export LOCAL_DICTATION_OLLAMA_MODEL=llama3.1:8b
```

The service binds to `127.0.0.1:8787` by default. Non-loopback Ollama URLs are rejected. Non-loopback server binding is allowed only by explicit configuration and logs a warning.

## Run

```bash
cd backend
cargo run
```

Health:

```bash
curl http://127.0.0.1:8787/health
```

Dictate:

```bash
curl -F "audio=@sample.wav;type=audio/wav" http://127.0.0.1:8787/v1/dictate
```

Raw/no rewrite:

```bash
curl \
  -F "audio=@sample.wav;type=audio/wav" \
  -F profile=raw \
  http://127.0.0.1:8787/v1/dictate
```

With metadata:

```bash
curl \
  -F "audio=@sample.webm;type=audio/webm" \
  -F profile=default \
  -F language=en \
  -F rewrite=true \
  -F 'client_metadata={"name":"macos-app","platform":"macos"}' \
  http://127.0.0.1:8787/v1/dictate
```

## macOS test frontend

A basic SwiftUI test client lives in `frontend/macos`. It is intended for local backend testing only: record audio or choose an audio file, select a profile, toggle rewrite, and submit to `/v1/dictate`.

Run the backend first, then in another terminal:

```bash
cd frontend/macos
swift run
```

The app defaults to `http://127.0.0.1:8787`.
If it does not appear in front, check the Dock for `LocalDictationTester`; terminal-launched macOS apps can briefly start behind the active terminal window.
The first use of `Record` should trigger macOS microphone permission. If access was denied, enable microphone access for the launched app or terminal in System Settings, then restart it.

## Supported audio uploads

Declared content types accepted:

- `audio/webm`
- `audio/mp4`
- `audio/x-m4a`
- `audio/wav`
- `audio/x-wav`
- `audio/vnd.wave`
- `audio/flac`
- `audio/x-flac`
- `audio/mpeg`
- `audio/mp3`

Uploads are written to a request-scoped temporary directory and converted with FFmpeg to mono 16 kHz signed 16-bit PCM WAV before transcription. Temporary files are removed when the request completes.

Audio is not stored in SQLite.

## API

### `GET /health`

Returns HTTP 200 while the server is running. Missing FFmpeg, whisper, model, Ollama, or history dependencies produce `degraded` health rather than preventing startup.

```json
{
  "status": "degraded",
  "components": {
    "ffmpeg": "ready",
    "whisper": "unavailable",
    "model": "unavailable",
    "ollama": "unavailable",
    "history": "ready"
  }
}
```

Component states are `ready`, `unavailable`, or `disabled`.

### `POST /v1/dictate`

Multipart fields:

- `audio`: required file; exactly one.
- `profile`: optional; one of `default`, `email`, `notes`, `code`, `casual`, `raw`.
- `language`: optional; `auto` or lowercase 2–3 letter code.
- `rewrite`: optional; literal `true` or `false`.
- `client_metadata`: optional JSON with `name` and/or `platform`.

Example success:

```json
{
  "id": "7f7b675b-79a6-47a8-a5ce-3c6a4a8a9ed3",
  "raw_text": "transcribed text",
  "final_text": "cleaned up text",
  "profile": "default",
  "language": "en",
  "timings": {
    "transcription_ms": 1234,
    "rewrite_ms": 456,
    "total_ms": 1690
  }
}
```

Rewrite behavior:

- `profile=raw` always skips rewrite.
- Explicit `rewrite=true|false` overrides the config default.
- Omitted `rewrite` uses `[rewrite].enabled`.
- If requested rewrite fails, the request fails and no completed history row is saved.

### `GET /v1/profiles`

Returns built-in profile metadata.

### `GET /v1/history`

Query parameters:

- `limit`: default 50, max 100.
- `offset`: default 0.

Returns newest-first summaries without full transcripts.

### `GET /v1/history/:id`

Returns the complete stored job.

### `DELETE /v1/history/:id`

Deletes a stored job and returns HTTP 204.

If history is disabled, history endpoints return `history_disabled`; dictation still returns a generated ID without persistence.

## Error contract

Every API error returns:

```json
{
  "error": {
    "code": "transcription_failed",
    "message": "Human-readable message"
  }
}
```

Important codes include:

- `missing_audio`
- `unsupported_audio_format`
- `invalid_audio`
- `upload_too_large`
- `audio_processing_failed`
- `audio_processing_timeout`
- `audio_too_long`
- `ffmpeg_binary_missing`
- `transcription_binary_missing`
- `model_file_missing`
- `transcription_failed`
- `transcription_timeout`
- `ollama_unavailable`
- `rewrite_model_unavailable`
- `rewrite_failed`
- `rewrite_timeout`
- `invalid_profile`
- `invalid_language`
- `invalid_request`
- `history_disabled`
- `history_not_found`
- `history_failed`
- `internal_error`

Error bodies do not expose subprocess stderr, SQL details, local paths, audio content, or transcript content.

## Development

After installing Rust:

```bash
cd backend
cargo fmt --all --check
cargo clippy --all-targets --all-features -- -D warnings
cargo test --all-targets
```

No automated test should require a real whisper model, FFmpeg process, or Ollama server.

## Troubleshooting degraded health

- `ffmpeg: unavailable`: install FFmpeg or set `LOCAL_DICTATION_FFMPEG_BINARY`.
- `whisper: unavailable`: build/install `whisper-cli` or set `LOCAL_DICTATION_WHISPER_BINARY`.
- `model: unavailable`: set `LOCAL_DICTATION_WHISPER_MODEL` to a readable model file.
- `ollama: unavailable`: start `ollama serve`, pull the configured model, or disable rewriting.
- `history: unavailable`: check the configured SQLite directory permissions.
- `Address already in use` or curl still shows old health: another backend is already listening on port 8787. Stop it or run with another port:

  ```bash
  lsof -nP -iTCP:8787 -sTCP:LISTEN
  LOCAL_DICTATION_PORT=8788 scripts/run-local-backend.sh
  ```

Fast fix for missing whisper/model:

```bash
scripts/bootstrap-whisper-cpp.sh --model base.en --write-config
```
