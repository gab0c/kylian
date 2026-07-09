AGENTS.md

Project

Build a locally hosted dictation backend for a Wispr Flow–style voice-to-text workflow.

For now, focus only on the backend. The first frontend will be macOS, but the backend should be platform-neutral so other clients can be built later.

Goal

Create a local HTTP/WebSocket service that can:

1. Accept audio from a client.
2. Transcribe it locally.
3. Optionally rewrite/clean up the transcription with a local LLM.
4. Return raw and final text.
5. Support future clients across macOS, Windows, Linux, mobile, and browser extensions.

Preferred Stack

Use Rust unless there is a strong reason not to.

Suggested stack:

* Rust
* Tokio
* Axum
* Serde
* SQLite
* whisper.cpp integration
* Ollama integration for text cleanup
* HTTP API first
* WebSocket streaming later

Architecture

Keep the backend modular.

backend/
  src/
    main.rs
    api/
    config/
    audio/
    transcription/
    rewrite/
    profiles/
    history/
    errors/

Core responsibilities:

API layer:
- HTTP routes
- request validation
- response serialization
Audio layer:
- accept uploaded audio
- validate format
- normalize/convert when needed
- prepare input for transcription
Transcription layer:
- call whisper.cpp or compatible local ASR engine
- return raw transcript
- include timing metadata when available
Rewrite layer:
- call Ollama or compatible local LLM
- apply cleanup/profile prompts
- return final polished text
Profiles layer:
- manage rewrite modes such as default, email, notes, code, casual
History layer:
- persist completed dictation jobs locally
- store metadata, raw text, final text, timestamps
- do not store audio by default unless explicitly configured
Config layer:
- load config from file and environment variables
- support model paths, Ollama URL, default profile, history settings

API Design

Start with this endpoint:

POST /v1/dictate

Input:

* multipart audio file
* optional profile
* optional language
* optional rewrite boolean
* optional client metadata

Output:

{
  "id": "uuid",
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

Also implement:

GET /health
GET /v1/profiles
GET /v1/history
GET /v1/history/:id
DELETE /v1/history/:id

Add later, not in the first pass:

WebSocket /v1/stream

Local-First Requirements

The backend should work fully locally.

Do not require cloud services.

Default assumptions:

* ASR runs through local whisper.cpp.
* Rewriting runs through local Ollama.
* Data is stored locally in SQLite.
* Audio is not stored by default.
* No telemetry.
* No external network calls except localhost services such as Ollama.

Transcription

Prefer a simple integration first.

Acceptable first implementation:

* Save uploaded audio to a temp file.
* Invoke whisper.cpp CLI as a subprocess.
* Parse the output.
* Return plain text.

Do not over-engineer bindings at the start.

Config should support:

[transcription]
engine = "whisper_cpp"
binary_path = "/path/to/whisper-cli"
model_path = "/path/to/model.gguf"
default_language = "en"

Rewrite / Cleanup

Use Ollama over localhost.

Config:

[rewrite]
enabled = true
provider = "ollama"
base_url = "http://localhost:11434"
model = "llama3.1:8b"

Default cleanup behavior:

* Fix punctuation.
* Remove filler words.
* Preserve meaning.
* Preserve the speaker’s intent.
* Do not add facts.
* Do not make the text overly formal unless the selected profile asks for it.

Example profiles:

default: clean dictation, natural wording
email: professional, concise email-ready text
notes: structured bullets when appropriate
code: preserve technical terms and code-like phrases
casual: friendly conversational tone
raw: no rewrite

Error Handling

Use structured errors.

Every API error should return JSON:

{
  "error": {
    "code": "transcription_failed",
    "message": "Human-readable message"
  }
}

Important error cases:

* missing audio
* unsupported audio format
* transcription binary missing
* model file missing
* transcription timeout
* Ollama unavailable
* rewrite model unavailable
* invalid profile
* internal error

Security

This is a local backend, but still treat clients as untrusted.

Requirements:

* Bind to 127.0.0.1 by default.
* Do not expose externally unless explicitly configured.
* Limit upload size.
* Validate file types.
* Use temp files safely.
* Avoid shell injection when invoking subprocesses.
* Do not log full transcripts by default unless debug mode is enabled.
* Do not store audio unless explicitly enabled.

Configuration

Support a config file plus environment overrides.

Suggested config path:

~/.config/local-dictation/config.toml

Environment variables should override config where practical.

Examples:

LOCAL_DICTATION_PORT
LOCAL_DICTATION_HOST
LOCAL_DICTATION_WHISPER_BINARY
LOCAL_DICTATION_WHISPER_MODEL
LOCAL_DICTATION_OLLAMA_URL
LOCAL_DICTATION_OLLAMA_MODEL

Database

Use SQLite.

Tables:

dictation_jobs:
- id
- created_at
- profile
- language
- raw_text
- final_text
- transcription_ms
- rewrite_ms
- total_ms
- client_name
- client_platform

Audio should not be stored in the database.

Testing

Add tests for:

* config loading
* profile prompt generation
* API request validation
* API response shape
* history persistence
* rewrite disabled path
* transcription subprocess command construction

For external dependencies, use traits/interfaces so tests can mock:

* transcription engine
* rewrite engine
* history repository

Development Commands

Provide these once the project exists:

cargo run
cargo test
cargo fmt
cargo clippy

Coding Standards

* Prefer clear, boring Rust.
* Keep modules small.
* Use typed errors.
* Avoid global mutable state.
* Use dependency injection through traits where useful.
* Avoid premature optimization.
* Make the first version easy to run locally.

First Milestone

Build a working backend MVP:

1. Axum server
2. /health endpoint
3. /v1/dictate multipart endpoint
4. whisper.cpp CLI subprocess integration
5. optional Ollama rewrite
6. SQLite history
7. config file support
8. basic tests

Success criteria:

curl -F audio=@sample.wav http://127.0.0.1:8787/v1/dictate

returns:

{
  "id": "...",
  "raw_text": "...",
  "final_text": "...",
  "profile": "default",
  "timings": {
    "transcription_ms": 0,
    "rewrite_ms": 0,
    "total_ms": 0
  }
}

Non-Goals For Now

Do not build these yet:

* macOS app
* global hotkey
* clipboard paste
* mobile clients
* cloud sync
* user accounts
* billing
* telemetry
* streaming transcription
* diarization
* browser extension

Product Direction

This should become the local backend for a fast, private, cross-platform dictation system.

Optimize for:

* privacy
* low latency
* local-first operation
* clean API boundaries
* future frontend flexibility
* simple installation
