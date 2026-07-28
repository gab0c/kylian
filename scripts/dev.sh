#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"
BACKEND_RUNNER="$SCRIPT_DIR/run-local-backend.sh"
MACOS_PACKAGE="$REPO_ROOT/frontend/macos"
PRODUCT_NAME="Kylian"
DEV_BUNDLE_ID="com.kylian.dictation.development"
STARTUP_TIMEOUT_SECONDS="${KYLIAN_DEV_STARTUP_TIMEOUT_SECONDS:-120}"
SHUTDOWN_TIMEOUT_SECONDS="${KYLIAN_DEV_SHUTDOWN_TIMEOUT_SECONDS:-5}"

BACKEND_PID=""
BUILD_PID=""
FRONTEND_PID=""
HEALTH_JSON=""
BACKEND_BASE_URL=""
DEV_APP_BUNDLE=""
APP_EXECUTABLE=""
PREEXISTING_FRONTEND_PIDS=""

usage() {
  cat <<'USAGE'
Start the Kylian backend and macOS client for local development.

Usage:
  scripts/dev.sh

Environment:
  KYLIAN_DEV_STARTUP_TIMEOUT_SECONDS  Backend readiness timeout (default: 120)
  KYLIAN_DEV_SHUTDOWN_TIMEOUT_SECONDS Child shutdown grace period (default: 5)

LOCAL_DICTATION_* backend overrides remain supported. This script never installs
or manages whisper.cpp, Ollama, or the developer's config.
USAGE
}

require_command() {
  if ! command -v "$1" >/dev/null 2>&1; then
    echo "Missing required development command: $1" >&2
    exit 1
  fi
}

validate_positive_integer() {
  local name="$1"
  local value="$2"

  case "$value" in
    ""|*[!0-9]*|0)
      echo "$name must be a positive whole number; received: $value" >&2
      exit 2
      ;;
  esac
}

process_is_running() {
  local pid="$1"
  [[ -n "$pid" ]] && kill -0 "$pid" >/dev/null 2>&1
}

development_app_process_ids() {
  ps -axo pid=,command= | awk -v executable="$APP_EXECUTABLE" '
    {
      pid = $1
      command = $0
      sub(/^[[:space:]]*[0-9]+[[:space:]]+/, "", command)
      if (command == executable || index(command, executable " ") == 1) {
        print pid
      }
    }
  '
}

process_was_running_before_launch() {
  local candidate="$1"
  local existing

  for existing in $PREEXISTING_FRONTEND_PIDS; do
    if [[ "$existing" == "$candidate" ]]; then
      return 0
    fi
  done
  return 1
}

launch_development_app() {
  local launch_started_at
  local launch_now
  local candidate

  PREEXISTING_FRONTEND_PIDS="$(development_app_process_ids)"
  /usr/bin/open \
    -n \
    -g \
    --env "KYLIAN_BACKEND_URL=$BACKEND_BASE_URL" \
    "$DEV_APP_BUNDLE"

  launch_started_at="$(date +%s)"
  while true; do
    for candidate in $(development_app_process_ids); do
      if ! process_was_running_before_launch "$candidate"; then
        FRONTEND_PID="$candidate"
        return 0
      fi
    done

    launch_now="$(date +%s)"
    if (( launch_now - launch_started_at >= 10 )); then
      echo "LaunchServices did not start Kylian within 10 seconds." >&2
      return 1
    fi
    sleep 0.1
  done
}

backend_process_is_server() {
  local command_name

  if ! process_is_running "$BACKEND_PID"; then
    return 1
  fi
  command_name="$(ps -p "$BACKEND_PID" -o comm= 2>/dev/null || true)"
  case "$command_name" in
    *local-dictation-backend)
      return 0
      ;;
    *)
      return 1
      ;;
  esac
}

wait_for_process() {
  local pid="$1"
  if wait "$pid"; then
    return 0
  else
    return $?
  fi
}

terminate_process() {
  local pid="$1"
  local label="$2"
  local started_at
  local now

  if [[ -z "$pid" ]]; then
    return
  fi

  if process_is_running "$pid"; then
    echo "Stopping $label..."
    kill -TERM "$pid" >/dev/null 2>&1 || true
    started_at="$(date +%s)"
    while process_is_running "$pid"; do
      now="$(date +%s)"
      if (( now - started_at >= SHUTDOWN_TIMEOUT_SECONDS )); then
        echo "$label did not stop within ${SHUTDOWN_TIMEOUT_SECONDS}s; forcing shutdown." >&2
        kill -KILL "$pid" >/dev/null 2>&1 || true
        break
      fi
      sleep 0.1
    done
  fi

  wait "$pid" >/dev/null 2>&1 || true
}

cleanup() {
  local exit_status=$?
  trap - EXIT INT TERM

  terminate_process "$FRONTEND_PID" "Kylian"
  terminate_process "$BUILD_PID" "Swift build"
  terminate_process "$BACKEND_PID" "backend"

  exit "$exit_status"
}

handle_interrupt() {
  exit 130
}

handle_terminate() {
  exit 143
}

json_value() {
  local key_path="$1"
  printf '%s' "$HEALTH_JSON" | /usr/bin/plutil -extract "$key_path" raw -o - - 2>/dev/null
}

component_guidance() {
  local component="$1"

  case "$component" in
    ffmpeg)
      echo "    Install FFmpeg or set LOCAL_DICTATION_FFMPEG_BINARY."
      ;;
    whisper)
      echo "    Run scripts/bootstrap-whisper-cpp.sh or set LOCAL_DICTATION_WHISPER_BINARY."
      ;;
    model)
      echo "    Run scripts/bootstrap-whisper-cpp.sh or set LOCAL_DICTATION_WHISPER_MODEL."
      ;;
    ollama)
      echo "    Start Ollama and pull the configured model yourself, or disable local AI features."
      ;;
    history)
      echo "    Check the configured SQLite path and its directory permissions."
      ;;
  esac
}

explain_health() {
  local status
  local component
  local state

  if ! status="$(json_value status)"; then
    echo "The backend returned invalid JSON from /health." >&2
    return 1
  fi
  if [[ "$status" != "ok" && "$status" != "degraded" ]]; then
    echo "The backend returned an unknown health status: ${status:-<missing>}" >&2
    return 1
  fi

  echo "Backend health: $status"
  for component in ffmpeg whisper model ollama history; do
    state="$(json_value "components.$component" || true)"
    echo "  $component: ${state:-unknown}"
    if [[ "$state" == "unavailable" ]]; then
      component_guidance "$component"
    fi
  done

  if [[ "$status" == "degraded" ]]; then
    echo "Kylian will still launch. FFmpeg, whisper, and the model are required for dictation;"
    echo "Standard Dictation remains local; AI Compose reports a typed failure until Ollama is ready."
  fi
}

build_development_app() {
  local swift_bin_dir
  local built_executable
  local app_contents
  local bundled_executable
  local info_plist
  local build_status
  local designated_requirement

  echo "Building the Kylian Swift package..."
  swift build --package-path "$MACOS_PACKAGE" --product "$PRODUCT_NAME" &
  BUILD_PID=$!
  if wait_for_process "$BUILD_PID"; then
    build_status=0
  else
    build_status=$?
  fi
  BUILD_PID=""

  if [[ "$build_status" -ne 0 ]]; then
    echo "Swift package build failed with status $build_status." >&2
    return "$build_status"
  fi

  swift_bin_dir="$(swift build --package-path "$MACOS_PACKAGE" --show-bin-path)"
  built_executable="$swift_bin_dir/$PRODUCT_NAME"
  if [[ ! -x "$built_executable" ]]; then
    echo "Swift built successfully, but its executable was not found: $built_executable" >&2
    return 1
  fi

  DEV_APP_BUNDLE="$MACOS_PACKAGE/.build/kylian-development/$PRODUCT_NAME.app"
  app_contents="$DEV_APP_BUNDLE/Contents"
  bundled_executable="$app_contents/MacOS/$PRODUCT_NAME"
  info_plist="$app_contents/Info.plist"

  mkdir -p "$app_contents/MacOS"
  install -m 0755 "$built_executable" "$bundled_executable"
  cat >"$info_plist" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleDevelopmentRegion</key>
    <string>en</string>
    <key>CFBundleDisplayName</key>
    <string>Kylian (Development)</string>
    <key>CFBundleExecutable</key>
    <string>$PRODUCT_NAME</string>
    <key>CFBundleIdentifier</key>
    <string>$DEV_BUNDLE_ID</string>
    <key>CFBundleInfoDictionaryVersion</key>
    <string>6.0</string>
    <key>CFBundleName</key>
    <string>$PRODUCT_NAME</string>
    <key>CFBundlePackageType</key>
    <string>APPL</string>
    <key>CFBundleShortVersionString</key>
    <string>0.1.0</string>
    <key>CFBundleVersion</key>
    <string>1</string>
    <key>LSMinimumSystemVersion</key>
    <string>14.0</string>
    <key>NSHighResolutionCapable</key>
    <true/>
    <key>NSMicrophoneUsageDescription</key>
    <string>Kylian needs microphone access to transcribe your dictation locally.</string>
    <key>NSPrincipalClass</key>
    <string>NSApplication</string>
</dict>
</plist>
EOF

  if ! /usr/bin/plutil -lint "$info_plist" >/dev/null; then
    echo "The generated development Info.plist is invalid." >&2
    return 1
  fi
  designated_requirement="=designated => identifier \"$DEV_BUNDLE_ID\""
  if ! codesign \
    --force \
    --sign - \
    --timestamp=none \
    --identifier "$DEV_BUNDLE_ID" \
    --requirements "$designated_requirement" \
    "$DEV_APP_BUNDLE"; then
    echo "Could not ad-hoc sign the development app bundle." >&2
    echo "Ensure Xcode Command Line Tools are installed and codesign is available." >&2
    return 1
  fi
  if ! codesign --verify --strict "$DEV_APP_BUNDLE"; then
    echo "The generated development app bundle failed code-signature verification." >&2
    return 1
  fi

  APP_EXECUTABLE="$bundled_executable"
}

case "${1:-}" in
  "")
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

validate_positive_integer "KYLIAN_DEV_STARTUP_TIMEOUT_SECONDS" "$STARTUP_TIMEOUT_SECONDS"
validate_positive_integer "KYLIAN_DEV_SHUTDOWN_TIMEOUT_SECONDS" "$SHUTDOWN_TIMEOUT_SECONDS"

if [[ "$(uname -s)" != "Darwin" ]]; then
  echo "scripts/dev.sh requires macOS because it launches the native Kylian client." >&2
  exit 1
fi

require_command cargo
require_command swift
require_command curl
require_command awk
require_command install
require_command codesign
require_command ps

if [[ ! -x /usr/bin/plutil ]]; then
  echo "Missing required macOS command: /usr/bin/plutil" >&2
  exit 1
fi
if [[ ! -x /usr/bin/open ]]; then
  echo "Missing required macOS command: /usr/bin/open" >&2
  exit 1
fi
if [[ ! -x "$BACKEND_RUNNER" ]]; then
  echo "Backend runner is missing or not executable: $BACKEND_RUNNER" >&2
  exit 1
fi
if [[ ! -f "$MACOS_PACKAGE/Package.swift" ]]; then
  echo "Swift package was not found: $MACOS_PACKAGE" >&2
  exit 1
fi

trap cleanup EXIT
trap handle_interrupt INT
trap handle_terminate TERM

HEALTH_URL="$("$BACKEND_RUNNER" --health-url)"
BACKEND_BASE_URL="${HEALTH_URL%/health}"
echo "Starting backend; waiting for $HEALTH_URL ..."
"$BACKEND_RUNNER" &
BACKEND_PID=$!

startup_started_at="$(date +%s)"
while true; do
  if ! process_is_running "$BACKEND_PID"; then
    if wait_for_process "$BACKEND_PID"; then
      backend_status=0
    else
      backend_status=$?
    fi
    BACKEND_PID=""
    echo "Backend exited before becoming ready (status $backend_status)." >&2
    if [[ "$backend_status" -eq 0 ]]; then
      exit 1
    fi
    exit "$backend_status"
  fi

  if backend_process_is_server \
    && HEALTH_JSON="$(curl --noproxy '*' --silent --fail --connect-timeout 1 --max-time 4 "$HEALTH_URL" 2>/dev/null)"; then
    sleep 0.1
    if backend_process_is_server \
      && HEALTH_JSON="$(curl --noproxy '*' --silent --fail --connect-timeout 1 --max-time 4 "$HEALTH_URL" 2>/dev/null)"; then
      break
    fi
    continue
  fi

  startup_now="$(date +%s)"
  if (( startup_now - startup_started_at >= STARTUP_TIMEOUT_SECONDS )); then
    echo "Backend did not respond within ${STARTUP_TIMEOUT_SECONDS}s: $HEALTH_URL" >&2
    echo "Review the backend output above, then verify its config and selected port." >&2
    exit 1
  fi
  sleep 0.25
done

explain_health
build_development_app
echo "Launching development app: $DEV_APP_BUNDLE"
echo "macOS may ask for Microphone and Accessibility permission on first use."
launch_development_app

while true; do
  if ! process_is_running "$FRONTEND_PID"; then
    FRONTEND_PID=""
    echo "Kylian stopped."
    exit 0
  fi

  if ! process_is_running "$BACKEND_PID"; then
    if wait_for_process "$BACKEND_PID"; then
      backend_status=0
    else
      backend_status=$?
    fi
    BACKEND_PID=""
    echo "Backend stopped while Kylian was running (status $backend_status)." >&2
    if [[ "$backend_status" -eq 0 ]]; then
      exit 1
    fi
    exit "$backend_status"
  fi

  sleep 0.25
done
