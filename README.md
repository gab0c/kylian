# Kylian

Kylian is a fast, private, local-first dictation product. The repository contains:

- a platform-neutral Rust backend in `backend/`;
- a native macOS client in `frontend/macos/`.

The backend normalizes audio with FFmpeg, transcribes locally with `whisper.cpp`, optionally cleans the transcript with local Ollama, and stores structured history in SQLite. Audio is never saved. The macOS client owns recording, the global shortcut, the floating status pill, text insertion, clipboard fallback, permissions, preferences, and menu-bar behavior.

The active product scope is [Milestone 1: Standard Dictation](docs/milestones/01-standard-dictation.md): hold Control + Option + Space, speak, release, and Kylian inserts the result at the original cursor using the active profile. The shortcut, microphone input, and active preferences are editable and persistent.

Escape cancels an active recording, accidental presses shorter than about 200 milliseconds are ignored, and production UI does not expose a Record button. If direct insertion or paste fails, Kylian leaves the result on the clipboard as a recoverable delivery outcome.

## Current scope

Implemented for Standard Dictation:

- Axum/Tokio local HTTP service with versioned `/v1` APIs.
- FFmpeg audio validation and normalization.
- Local `whisper.cpp` CLI transcription.
- Optional, recoverable Ollama cleanup.
- Six backend-owned built-in profiles.
- SQLite processing and delivery history.
- Native macOS shortcut, selectable microphone input, recording, overlay, insertion, clipboard fallback, menu bar, preferences, profiles, and history UI.
- Structured fatal errors and typed cleanup/delivery outcomes.
- A repository-root development launcher for the backend and macOS app.

Explicitly deferred:

- AI Compose and AI Edit Selection.
- Profile-specific shortcuts, custom profiles, and vocabulary.
- History regeneration, version chains, and the final history redesign.
- Streaming or partial transcription and native whisper bindings.
- Production backend bundling, automatic backend lifecycle management, model downloads, and full onboarding.
- Windows, Linux, mobile, and browser clients.
- Cloud services, accounts, sync, billing, and telemetry.
- Audio persistence.

## Prerequisites

For the complete macOS workflow:

- macOS 14 or later.
- A Swift 6.2 toolchain and Xcode Command Line Tools, including `swift` and `codesign`.
- Rust stable with `cargo`.
- FFmpeg on `PATH`, or `LOCAL_DICTATION_FFMPEG_BINARY` pointing to it.
- `whisper-cli` and a compatible `ggml-*.bin` model.
- `git`, CMake, and `curl` for the included whisper.cpp bootstrap.
- Optional: Ollama running locally with the configured model for AI cleanup.

For example, after installing Xcode Command Line Tools and Rust:

```bash
brew install cmake ffmpeg
```

Kylian does not install, start, stop, or otherwise manage Ollama.

## One-time local setup

From the repository root:

```bash
scripts/bootstrap-whisper-cpp.sh --model base.en --write-config
```

This clones whisper.cpp under `~/.local/share/local-dictation`, builds `whisper-cli`, downloads `ggml-base.en.bin`, and creates the local backend config. Choose another model, such as `small.en`, on the initial command if preferred.

The generated config disables AI cleanup so transcription works without Ollama. Enable `[rewrite].enabled` manually after starting Ollama and pulling the configured model.

The bootstrap preserves an existing config and exits instead of overwriting it. `--force-config` is available only for an intentional replacement. Without `--write-config`, the script prints the environment variables needed to use the built binary and model.

The config path is:

```text
${XDG_CONFIG_HOME}/local-dictation/config.toml
```

when `XDG_CONFIG_HOME` is an absolute path, otherwise:

```text
~/.config/local-dictation/config.toml
```

## Primary development workflow

After the one-time setup, run this from the repository root:

```bash
scripts/dev.sh
```

The script:

1. validates the required macOS development commands;
2. starts the Rust backend through `scripts/run-local-backend.sh`;
3. waits for `/health` and explains degraded components;
4. builds the `Kylian` Swift package;
5. creates and ad-hoc signs a development-only app bundle;
6. launches the signed app through macOS LaunchServices and supervises the app and backend;
7. stops the backend when Kylian or the script exits.

The generated wrapper is:

```text
frontend/macos/.build/kylian-development/Kylian.app
```

It uses the stable development bundle ID `com.kylian.dictation.development`, supplies the microphone usage metadata that a bare Swift Package executable does not, and launches through LaunchServices so macOS attributes Microphone and Accessibility permissions to Kylian rather than the terminal. Do not run the executable inside the bundle directly when testing permissions. This wrapper is for local development only; it is not production packaging or backend bundling.

macOS may request Microphone and Accessibility permission on first use. Grant them to `Kylian (Development)` in System Settings if needed. `scripts/dev.sh` does not modify an existing config or manage Ollama.

Kylian Settings includes an Input Device picker. “System Default” follows the current macOS default whenever a recording begins; choosing a named microphone stores that device for later launches. If an explicitly selected microphone is disconnected, Kylian keeps the choice and asks you to reconnect it or select another device instead of silently recording from a different source.

The client defaults to `http://127.0.0.1:8787`. `scripts/dev.sh` automatically passes the backend's resolved loopback origin to the client. When launching the Swift executable independently against another port, set `KYLIAN_BACKEND_URL` to the same origin.

To run only the backend:

```bash
scripts/run-local-backend.sh
```

The wrapper respects a readable config and `LOCAL_DICTATION_*` overrides. Without a config, it uses the paths produced by the bootstrap and disables cleanup. Direct backend development also remains available:

```bash
cd backend
cargo run
```

## Docker backend-only workflow

Docker remains useful for reproducible backend-only testing. It does not build or run the native macOS client.

```bash
docker compose up --build
```

The image includes the Rust backend, FFmpeg, `whisper-cli`, and the selected whisper.cpp model. Defaults:

- model: `base.en`;
- AI cleanup: disabled;
- API exposed on host loopback at `127.0.0.1:8787`;
- SQLite data stored in the `local-dictation-data` volume.

Use another model:

```bash
WHISPER_MODEL=small.en docker compose up --build
```

Test the backend:

```bash
curl http://127.0.0.1:8787/health
curl -F "audio=@sample.wav;type=audio/wav" -F rewrite=false http://127.0.0.1:8787/v1/dictate
```

Ollama is disabled in the Docker default because Kylian restricts LLM calls to loopback URLs. A host Ollama reached through `host.docker.internal` is not loopback inside the container. Use Docker for ASR-only testing, or run the backend directly on the host when testing Ollama.

## Configuration

See [config.example.toml](config.example.toml). Environment variables override file values where supported:

```bash
export LOCAL_DICTATION_CONFIG=/path/to/config.toml
export LOCAL_DICTATION_HOST=127.0.0.1
export LOCAL_DICTATION_PORT=8787
export LOCAL_DICTATION_FFMPEG_BINARY=ffmpeg
export LOCAL_DICTATION_WHISPER_BINARY=/path/to/whisper-cli
export LOCAL_DICTATION_WHISPER_MODEL=/path/to/ggml-base.en.bin
export LOCAL_DICTATION_OLLAMA_URL=http://127.0.0.1:11434
export LOCAL_DICTATION_OLLAMA_MODEL=llama3.1:8b
export LOCAL_DICTATION_REWRITE_ENABLED=true
export LOCAL_DICTATION_HISTORY_ENABLED=true
```

The service binds to `127.0.0.1:8787` by default. Non-loopback Ollama URLs are rejected. A non-loopback server bind requires explicit configuration and produces a warning.

Startup also enforces resource-safety caps: `max_upload_bytes` may not exceed
100 MiB, `max_audio_duration_seconds` may not exceed 3600, and
`max_concurrent_jobs` may not exceed 32. The defaults remain 25 MiB, 600 seconds,
and one job.

AI cleanup has two gates:

- backend cleanup must be enabled through `[rewrite].enabled` or `LOCAL_DICTATION_REWRITE_ENABLED=true`;
- the dictation request must omit `rewrite` or send `rewrite=true`.

If either gate is disabled, Ollama is skipped and `cleanup_status` is `skipped`. A request cannot override a disabled backend cleanup configuration.

## Profiles and Raw mode

`GET /v1/profiles` is the source of truth for profile IDs, display names, descriptions, and rewrite behavior. The built-ins are returned in this order:

| ID | Name |
| --- | --- |
| `default` | Default |
| `casual` | Casual |
| `very_casual` | Very Casual |
| `formal` | Formal |
| `happy` | Happy |
| `summary_notes` | Summary/Notes |

All six profiles use shared safety rules: preserve meaning and intent, add no facts, return only transformed text, and never discuss the prompt or transformation.

Raw is a processing mode, not a profile. To use Raw mode, retain the selected profile and send `rewrite=false`. The backend skips Ollama, returns the transcription unchanged, and records `cleanup_status: "skipped"`. `profile=raw` is invalid.

## Supported audio uploads

Accepted declared content types:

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

Uploads use a request-scoped temporary directory and are converted to mono 16 kHz signed 16-bit PCM WAV. Temporary files are removed after success, cancellation, timeout, or failure. Neither uploaded nor normalized audio is stored in SQLite.

## API

### `GET /health`

Returns HTTP 200 while the service is running. Missing dependencies produce `degraded` health rather than hiding component state:

```json
{
  "status": "degraded",
  "components": {
    "ffmpeg": "ready",
    "whisper": "ready",
    "model": "ready",
    "ollama": "unavailable",
    "history": "ready"
  }
}
```

Component states are `ready`, `unavailable`, or `disabled`. An unavailable Ollama component does not prevent transcription; requested cleanup uses raw fallback.

### `GET /v1/profiles`

Returns `default_profile` and the ordered built-in profiles. Each profile contains `id`, `name`, `description`, and `rewrites`.

### `POST /v1/dictate`

Multipart fields:

- `audio`: required file; exactly one.
- `profile`: optional; defaults to `default` and accepts one of the six IDs above.
- `language`: optional; `auto` or a lowercase 2–3 letter code.
- `rewrite`: optional literal `true` or `false`; omitted means cleanup is requested.
- `client_metadata`: optional JSON with `name` and/or `platform`.

Example:

```bash
curl \
  -F "audio=@sample.wav;type=audio/wav" \
  -F profile=default \
  -F language=en \
  -F rewrite=true \
  -F 'client_metadata={"name":"kylian","platform":"macos"}' \
  http://127.0.0.1:8787/v1/dictate
```

Full success response:

```json
{
  "id": "7f7b675b-79a6-47a8-a5ce-3c6a4a8a9ed3",
  "mode": "standard",
  "raw_text": "this is the original transcription",
  "final_text": "This is the cleaned transcription.",
  "profile": "default",
  "language": "en",
  "cleanup_status": "applied",
  "rewrite_error_code": null,
  "delivery_status": "pending",
  "timings": {
    "transcription_ms": 1234,
    "rewrite_ms": 456,
    "total_ms": 1690
  }
}
```

Cleanup outcomes:

- `applied`: Ollama returned the final text.
- `skipped`: cleanup was disabled by either gate; `final_text` equals `raw_text`.
- `failed`: Ollama or its model was unavailable, timed out, or failed; `final_text` still equals `raw_text`.

A cleanup failure after successful transcription returns HTTP 200. `rewrite_error_code` contains one of `ollama_unavailable`, `rewrite_model_unavailable`, `rewrite_timeout`, or `rewrite_failed`. When history is enabled, the raw transcript is persisted before cleanup begins, and the selected profile is preserved.

`pending` may appear in history while processing is in progress. `unknown` is reserved for ambiguous records migrated from the pre-Milestone-1 schema.

### `GET /v1/history`

Accepts `limit` (default 50, maximum 100) and `offset` (default 0). Results are newest-first summaries without full transcript bodies.

Each summary includes `mode`, `profile`, `language`, `text_preview`, `cleanup_status`, nullable `rewrite_error_code`, `delivery_status`, timings, timestamp, and optional client metadata.

### `GET /v1/history/:id`

Returns the same structured processing and delivery outcome plus `raw_text` and `final_text`.

### `PUT /v1/history/:id/delivery`

The originating client reports its final delivery outcome after insertion is attempted:

```bash
curl \
  -X PUT \
  -H "Content-Type: application/json" \
  -d '{"status":"inserted"}' \
  http://127.0.0.1:8787/v1/history/7f7b675b-79a6-47a8-a5ce-3c6a4a8a9ed3/delivery
```

Only `inserted` and `copied_to_clipboard` are accepted:

```json
{
  "id": "7f7b675b-79a6-47a8-a5ce-3c6a4a8a9ed3",
  "delivery_status": "inserted"
}
```

The operation is idempotent. Clients cannot report `pending`. Invalid state values return the structured `invalid_request` error.

### `DELETE /v1/history/:id`

Deletes a stored job and returns HTTP 204.

When history is disabled, dictation still succeeds without persistence. History reads, deletion, and delivery reporting return `history_disabled`; delivery reporting failure must not invalidate text already inserted or copied by the client.

## Fatal error contract

Fatal request, audio, transcription, and history failures use:

```json
{
  "error": {
    "code": "transcription_failed",
    "message": "Human-readable message"
  }
}
```

Stable fatal codes include `missing_audio`, `unsupported_audio_format`, `invalid_audio`, `upload_too_large`, `audio_processing_failed`, `audio_processing_timeout`, `audio_too_long`, `ffmpeg_binary_missing`, `transcription_binary_missing`, `model_file_missing`, `no_speech_detected`, `transcription_failed`, `transcription_timeout`, `invalid_profile`, `invalid_language`, `invalid_request`, `invalid_id`, `history_disabled`, `history_not_found`, `history_failed`, and `internal_error`.

Cleanup failure codes are response/history metadata after a successful transcription, not fatal `POST /v1/dictate` errors. Error bodies and diagnostics do not expose subprocess stderr, SQL details, local paths, audio, prompts, or transcript contents.

## Validation

Backend:

```bash
cd backend
cargo fmt --check
cargo clippy --all-targets --all-features -- -D warnings
cargo test
```

macOS:

```bash
swift build --package-path frontend/macos
swift test --package-path frontend/macos
```

If `xcode-select` points at a Command Line Tools SDK without the Swift Testing runtime, select full Xcode or prefix the test command with `DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer`.

Shell:

```bash
bash -n scripts/bootstrap-whisper-cpp.sh
bash -n scripts/run-local-backend.sh
bash -n scripts/dev.sh
```

Run `shellcheck` on the scripts when it is installed. Automated tests use fakes and do not type into the active application or require a live whisper model, FFmpeg process, or Ollama service.

## Troubleshooting

- `ffmpeg: unavailable`: install FFmpeg or set `LOCAL_DICTATION_FFMPEG_BINARY`.
- `whisper: unavailable`: run the bootstrap or set `LOCAL_DICTATION_WHISPER_BINARY`.
- `model: unavailable`: run the bootstrap or set `LOCAL_DICTATION_WHISPER_MODEL`.
- `ollama: unavailable`: start Ollama and ensure the configured model is present, or keep cleanup disabled. Dictation falls back to raw text.
- `history: unavailable`: check the configured SQLite path and directory permissions.
- Microphone or Accessibility denied: enable `Kylian (Development)` under Privacy & Security, then relaunch `scripts/dev.sh`.
- `No speech was detected`: choose a working Input Device in Kylian Settings. If a Bluetooth microphone is switching routes, reconnect it or select the built-in or USB microphone and retry.
- Port 8787 already in use:

  ```bash
  lsof -nP -iTCP:8787 -sTCP:LISTEN
  LOCAL_DICTATION_PORT=8788 scripts/dev.sh
  ```
