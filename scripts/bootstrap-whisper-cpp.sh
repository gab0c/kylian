#!/usr/bin/env bash
set -euo pipefail

MODEL="base.en"
WRITE_CONFIG="false"
PREFIX="${LOCAL_DICTATION_RUNTIME_DIR:-"$HOME/.local/share/local-dictation"}"
REF="${WHISPER_CPP_REF:-master}"

usage() {
  cat <<'USAGE'
Build whisper.cpp locally and download a ggml model.

Usage:
  scripts/bootstrap-whisper-cpp.sh [--model base.en] [--prefix DIR] [--ref REF] [--write-config]

Defaults:
  --model base.en
  --prefix ~/.local/share/local-dictation
  --ref master

The script prints LOCAL_DICTATION_WHISPER_BINARY and LOCAL_DICTATION_WHISPER_MODEL exports.
With --write-config, it also writes ~/.config/local-dictation/config.toml.
USAGE
}

while [[ $# -gt 0 ]]; do
  case "$1" in
    --model)
      MODEL="${2:?missing value for --model}"
      shift 2
      ;;
    --prefix)
      PREFIX="${2:?missing value for --prefix}"
      shift 2
      ;;
    --ref)
      REF="${2:?missing value for --ref}"
      shift 2
      ;;
    --write-config)
      WRITE_CONFIG="true"
      shift
      ;;
    -h|--help)
      usage
      exit 0
      ;;
    *)
      echo "Unknown argument: $1" >&2
      usage >&2
      exit 2
      ;;
  esac
done

require_command() {
  if ! command -v "$1" >/dev/null 2>&1; then
    echo "Missing required command: $1" >&2
    exit 1
  fi
}

require_command git
require_command cmake
require_command curl

if ! command -v ffmpeg >/dev/null 2>&1; then
  echo "Warning: ffmpeg is not on PATH. Install it or set LOCAL_DICTATION_FFMPEG_BINARY." >&2
fi

mkdir -p "$PREFIX"
WHISPER_DIR="$PREFIX/whisper.cpp"

if [[ ! -d "$WHISPER_DIR/.git" ]]; then
  git clone https://github.com/ggml-org/whisper.cpp.git "$WHISPER_DIR"
fi

git -C "$WHISPER_DIR" fetch --tags --depth 1 origin "$REF" || git -C "$WHISPER_DIR" fetch --tags origin "$REF"
git -C "$WHISPER_DIR" checkout FETCH_HEAD

CMAKE_ARGS=(
  -B "$WHISPER_DIR/build"
  -S "$WHISPER_DIR"
  -DCMAKE_BUILD_TYPE=Release
)

if [[ -n "${WHISPER_CPP_CMAKE_FLAGS:-}" ]]; then
  # shellcheck disable=SC2206
  EXTRA_CMAKE_ARGS=(${WHISPER_CPP_CMAKE_FLAGS})
  CMAKE_ARGS+=("${EXTRA_CMAKE_ARGS[@]}")
fi

cmake "${CMAKE_ARGS[@]}"

JOBS="${LOCAL_DICTATION_BUILD_JOBS:-}"
if [[ -z "$JOBS" ]]; then
  if command -v sysctl >/dev/null 2>&1; then
    JOBS="$(sysctl -n hw.ncpu)"
  elif command -v nproc >/dev/null 2>&1; then
    JOBS="$(nproc)"
  else
    JOBS="2"
  fi
fi

cmake --build "$WHISPER_DIR/build" --config Release -j "$JOBS"

(
  cd "$WHISPER_DIR"
  bash ./models/download-ggml-model.sh "$MODEL"
)

WHISPER_BINARY="$WHISPER_DIR/build/bin/whisper-cli"
if [[ ! -x "$WHISPER_BINARY" && -x "$WHISPER_DIR/build/bin/Release/whisper-cli" ]]; then
  WHISPER_BINARY="$WHISPER_DIR/build/bin/Release/whisper-cli"
fi

MODEL_PATH="$WHISPER_DIR/models/ggml-$MODEL.bin"

if [[ ! -x "$WHISPER_BINARY" ]]; then
  echo "Built whisper.cpp, but whisper-cli was not found at the expected path." >&2
  echo "Look under: $WHISPER_DIR/build/bin" >&2
  exit 1
fi

if [[ ! -f "$MODEL_PATH" ]]; then
  echo "Model was not found at expected path: $MODEL_PATH" >&2
  exit 1
fi

if [[ "$WRITE_CONFIG" == "true" ]]; then
  CONFIG_DIR="${XDG_CONFIG_HOME:-"$HOME/.config"}/local-dictation"
  mkdir -p "$CONFIG_DIR"
  cat >"$CONFIG_DIR/config.toml" <<EOF
[server]
host = "127.0.0.1"
port = 8787

[audio]
ffmpeg_binary_path = "ffmpeg"

[transcription]
engine = "whisper_cpp"
binary_path = "$WHISPER_BINARY"
model_path = "$MODEL_PATH"
default_language = "en"

[rewrite]
enabled = false
provider = "ollama"
base_url = "http://127.0.0.1:11434"
model = "llama3.1:8b"
EOF
  echo "Wrote config: $CONFIG_DIR/config.toml"
fi

cat <<EOF

whisper.cpp is ready.

Use these environment variables when running the backend:

export LOCAL_DICTATION_WHISPER_BINARY="$WHISPER_BINARY"
export LOCAL_DICTATION_WHISPER_MODEL="$MODEL_PATH"
export LOCAL_DICTATION_REWRITE_ENABLED=false

Then run:

cd backend
cargo run
EOF
