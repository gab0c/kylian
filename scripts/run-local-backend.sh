#!/usr/bin/env bash
set -euo pipefail

PREFIX="${LOCAL_DICTATION_RUNTIME_DIR:-"$HOME/.local/share/local-dictation"}"
MODEL="${LOCAL_DICTATION_WHISPER_MODEL_NAME:-base.en}"
DEFAULT_WHISPER_BINARY="$PREFIX/whisper.cpp/build/bin/whisper-cli"
DEFAULT_WHISPER_MODEL="$PREFIX/whisper.cpp/models/ggml-$MODEL.bin"

export LOCAL_DICTATION_HOST="${LOCAL_DICTATION_HOST:-127.0.0.1}"
export LOCAL_DICTATION_PORT="${LOCAL_DICTATION_PORT:-8787}"
export LOCAL_DICTATION_WHISPER_BINARY="${LOCAL_DICTATION_WHISPER_BINARY:-"$DEFAULT_WHISPER_BINARY"}"
export LOCAL_DICTATION_WHISPER_MODEL="${LOCAL_DICTATION_WHISPER_MODEL:-"$DEFAULT_WHISPER_MODEL"}"
export LOCAL_DICTATION_REWRITE_ENABLED="${LOCAL_DICTATION_REWRITE_ENABLED:-false}"

case "$LOCAL_DICTATION_WHISPER_BINARY" in
  /path/to/whisper-cli|/path/to/whisper.cpp/build/bin/whisper-cli)
    echo "Ignoring placeholder LOCAL_DICTATION_WHISPER_BINARY=$LOCAL_DICTATION_WHISPER_BINARY" >&2
    export LOCAL_DICTATION_WHISPER_BINARY="$DEFAULT_WHISPER_BINARY"
    ;;
esac

case "$LOCAL_DICTATION_WHISPER_MODEL" in
  /path/to/ggml-model.bin|/path/to/ggml-base.en.bin|/path/to/model.gguf|/path/to/model.bin)
    echo "Ignoring placeholder LOCAL_DICTATION_WHISPER_MODEL=$LOCAL_DICTATION_WHISPER_MODEL" >&2
    export LOCAL_DICTATION_WHISPER_MODEL="$DEFAULT_WHISPER_MODEL"
    ;;
esac

if [[ ! -x "$LOCAL_DICTATION_WHISPER_BINARY" ]]; then
  echo "Missing whisper-cli: $LOCAL_DICTATION_WHISPER_BINARY" >&2
  echo "Run: scripts/bootstrap-whisper-cpp.sh --model $MODEL" >&2
  exit 1
fi

if [[ ! -f "$LOCAL_DICTATION_WHISPER_MODEL" ]]; then
  echo "Missing whisper model: $LOCAL_DICTATION_WHISPER_MODEL" >&2
  echo "Run: scripts/bootstrap-whisper-cpp.sh --model $MODEL" >&2
  exit 1
fi

if command -v lsof >/dev/null 2>&1; then
  EXISTING_PROCESS="$(lsof -nP -iTCP:"$LOCAL_DICTATION_PORT" -sTCP:LISTEN 2>/dev/null | awk 'NR == 2 { print $1 " pid=" $2 }' || true)"
  if [[ -n "$EXISTING_PROCESS" ]]; then
    echo "Port $LOCAL_DICTATION_PORT is already in use by: $EXISTING_PROCESS" >&2
    echo "Stop that process before starting the backend, or choose another port:" >&2
    echo "  LOCAL_DICTATION_PORT=8788 scripts/run-local-backend.sh" >&2
    exit 1
  fi
fi

cd "$(dirname "$0")/../backend"
exec cargo run
