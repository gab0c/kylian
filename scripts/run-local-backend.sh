#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"
PREFIX="${LOCAL_DICTATION_RUNTIME_DIR:-"$HOME/.local/share/local-dictation"}"
MODEL="${LOCAL_DICTATION_WHISPER_MODEL_NAME:-base.en}"
DEFAULT_WHISPER_BINARY="$PREFIX/whisper.cpp/build/bin/whisper-cli"
DEFAULT_WHISPER_MODEL="$PREFIX/whisper.cpp/models/ggml-$MODEL.bin"

usage() {
  cat <<'USAGE'
Run the local Kylian backend with development-friendly defaults.

Usage:
  scripts/run-local-backend.sh
  scripts/run-local-backend.sh --health-url

When a config file exists, its values are preserved. LOCAL_DICTATION_* variables
still override the config. Without a config, the script uses the paths created by
scripts/bootstrap-whisper-cpp.sh and disables rewriting by default.
USAGE
}

resolve_config_path() {
  if [[ "${LOCAL_DICTATION_CONFIG+x}" == "x" ]]; then
    printf '%s\n' "$LOCAL_DICTATION_CONFIG"
    return
  fi

  if [[ -n "${XDG_CONFIG_HOME:-}" && "$XDG_CONFIG_HOME" == /* ]]; then
    printf '%s/local-dictation/config.toml\n' "${XDG_CONFIG_HOME%/}"
    return
  fi

  if [[ -z "${HOME:-}" ]]; then
    return 1
  fi
  printf '%s/.config/local-dictation/config.toml\n' "${HOME%/}"
}

toml_server_value() {
  local key="$1"
  local path="$2"

  awk -v wanted="$key" '
    function trim(value) {
      sub(/^[[:space:]]+/, "", value)
      sub(/[[:space:]]+$/, "", value)
      return value
    }

    /^[[:space:]]*\[/ {
      section = $0
      sub(/[[:space:]]*#.*/, "", section)
      section = trim(section)
      in_server = (section == "[server]")
      next
    }

    in_server {
      line = trim($0)
      if (substr(line, 1, length(wanted)) != wanted) {
        next
      }

      value = substr(line, length(wanted) + 1)
      if (value !~ /^[[:space:]]*=/) {
        next
      }
      sub(/^[[:space:]]*=[[:space:]]*/, "", value)

      if (substr(value, 1, 1) == "\"") {
        value = substr(value, 2)
        sub(/".*$/, "", value)
      } else {
        sub(/[[:space:]]*#.*/, "", value)
        value = trim(value)
      }

      print value
      exit
    }
  ' "$path"
}

CONFIG_PATH="$(resolve_config_path)" || {
  echo "Unable to determine the Kylian config path because HOME is not set." >&2
  exit 1
}
CONFIG_USABLE="false"
if [[ -f "$CONFIG_PATH" && -r "$CONFIG_PATH" ]]; then
  CONFIG_USABLE="true"
fi

effective_server_host() {
  if [[ "${LOCAL_DICTATION_HOST+x}" == "x" ]]; then
    printf '%s\n' "$LOCAL_DICTATION_HOST"
  elif [[ "$CONFIG_USABLE" == "true" ]]; then
    toml_server_value host "$CONFIG_PATH" || true
  else
    printf '127.0.0.1\n'
  fi
}

effective_server_port() {
  if [[ "${LOCAL_DICTATION_PORT+x}" == "x" ]]; then
    printf '%s\n' "$LOCAL_DICTATION_PORT"
  elif [[ "$CONFIG_USABLE" == "true" ]]; then
    toml_server_value port "$CONFIG_PATH" || true
  else
    printf '8787\n'
  fi
}

health_url() {
  local host
  local port
  local connect_host

  host="$(effective_server_host)"
  port="$(effective_server_port)"
  host="${host:-127.0.0.1}"
  port="${port:-8787}"
  port="${port//_/}"

  case "$host" in
    0.0.0.0)
      connect_host="127.0.0.1"
      ;;
    ::)
      connect_host="[::1]"
      ;;
    \[*\])
      connect_host="$host"
      ;;
    *:*)
      connect_host="[$host]"
      ;;
    *)
      connect_host="$host"
      ;;
  esac

  printf 'http://%s:%s/health\n' "$connect_host" "$port"
}

case "${1:-}" in
  "")
    ;;
  --health-url)
    health_url
    exit 0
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

if [[ "${LOCAL_DICTATION_CONFIG+x}" == "x" && ! -f "$CONFIG_PATH" ]]; then
  echo "Configured file does not exist: $CONFIG_PATH" >&2
  exit 1
fi
if [[ -e "$CONFIG_PATH" && "$CONFIG_USABLE" != "true" ]]; then
  echo "Config is not a readable regular file: $CONFIG_PATH" >&2
  exit 1
fi

if [[ "$CONFIG_USABLE" == "true" ]]; then
  echo "Using backend config: $CONFIG_PATH"
else
  export LOCAL_DICTATION_HOST="${LOCAL_DICTATION_HOST:-127.0.0.1}"
  export LOCAL_DICTATION_PORT="${LOCAL_DICTATION_PORT:-8787}"
  export LOCAL_DICTATION_WHISPER_BINARY="${LOCAL_DICTATION_WHISPER_BINARY:-"$DEFAULT_WHISPER_BINARY"}"
  export LOCAL_DICTATION_WHISPER_MODEL="${LOCAL_DICTATION_WHISPER_MODEL:-"$DEFAULT_WHISPER_MODEL"}"
  export LOCAL_DICTATION_REWRITE_ENABLED="${LOCAL_DICTATION_REWRITE_ENABLED:-false}"
  echo "No backend config found; using bootstrap defaults under: $PREFIX"
fi

case "${LOCAL_DICTATION_WHISPER_BINARY:-}" in
  /path/to/whisper-cli|/path/to/whisper.cpp/build/bin/whisper-cli)
    echo "Ignoring placeholder LOCAL_DICTATION_WHISPER_BINARY=$LOCAL_DICTATION_WHISPER_BINARY" >&2
    unset LOCAL_DICTATION_WHISPER_BINARY
    if [[ "$CONFIG_USABLE" != "true" ]]; then
      export LOCAL_DICTATION_WHISPER_BINARY="$DEFAULT_WHISPER_BINARY"
    fi
    ;;
esac

case "${LOCAL_DICTATION_WHISPER_MODEL:-}" in
  /path/to/ggml-model.bin|/path/to/ggml-base.en.bin|/path/to/model.gguf|/path/to/model.bin)
    echo "Ignoring placeholder LOCAL_DICTATION_WHISPER_MODEL=$LOCAL_DICTATION_WHISPER_MODEL" >&2
    unset LOCAL_DICTATION_WHISPER_MODEL
    if [[ "$CONFIG_USABLE" != "true" ]]; then
      export LOCAL_DICTATION_WHISPER_MODEL="$DEFAULT_WHISPER_MODEL"
    fi
    ;;
esac

if [[ "${LOCAL_DICTATION_WHISPER_BINARY+x}" == "x" ]]; then
  if [[ "$LOCAL_DICTATION_WHISPER_BINARY" == */* ]]; then
    WHISPER_BINARY_READY="false"
    if [[ -x "$LOCAL_DICTATION_WHISPER_BINARY" ]]; then
      WHISPER_BINARY_READY="true"
    fi
  elif command -v "$LOCAL_DICTATION_WHISPER_BINARY" >/dev/null 2>&1; then
    WHISPER_BINARY_READY="true"
  else
    WHISPER_BINARY_READY="false"
  fi

  if [[ "$WHISPER_BINARY_READY" != "true" ]]; then
    echo "Missing whisper-cli: $LOCAL_DICTATION_WHISPER_BINARY" >&2
    echo "Run: scripts/bootstrap-whisper-cpp.sh --model $MODEL" >&2
    exit 1
  fi
fi

if [[ "${LOCAL_DICTATION_WHISPER_MODEL+x}" == "x" && ! -f "$LOCAL_DICTATION_WHISPER_MODEL" ]]; then
  echo "Missing whisper model: $LOCAL_DICTATION_WHISPER_MODEL" >&2
  echo "Run: scripts/bootstrap-whisper-cpp.sh --model $MODEL" >&2
  exit 1
fi

EFFECTIVE_PORT="$(effective_server_port)"
EFFECTIVE_PORT="${EFFECTIVE_PORT//_/}"
if command -v lsof >/dev/null 2>&1 && [[ "$EFFECTIVE_PORT" != *[!0-9]* && -n "$EFFECTIVE_PORT" ]]; then
  EXISTING_PROCESS="$(lsof -nP -iTCP:"$EFFECTIVE_PORT" -sTCP:LISTEN 2>/dev/null | awk 'NR == 2 { print $1 " pid=" $2 }' || true)"
  if [[ -n "$EXISTING_PROCESS" ]]; then
    echo "Port $EFFECTIVE_PORT is already in use by: $EXISTING_PROCESS" >&2
    echo "Stop that process before starting the backend, or choose another port:" >&2
    echo "  LOCAL_DICTATION_PORT=8788 scripts/run-local-backend.sh" >&2
    exit 1
  fi
fi

cd "$REPO_ROOT/backend"
exec cargo run
