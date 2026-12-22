#!/usr/bin/env bash
set -euo pipefail

RELEASES="https://github.com/k2-fsa/sherpa-onnx/releases/download/asr-models"
RUNTIME_DIR="${LOCAL_DICTATION_RUNTIME_DIR:-"${HOME:-}/.local/share/local-dictation"}"

usage() {
  cat <<'USAGE'
Download a Parakeet speech model for the cross-platform engine.

Usage:
  scripts/download-speech-model.sh small|standard [DESTINATION]

  small      English only. About 100 MB to download. Uses 35 MB of
             memory when idle and up to 200 MB while transcribing.
             For old or low-power machines.
  standard   25 European languages. About 470 MB to download. Uses 70 MB of
             memory when idle and up to 260 MB while transcribing.

Prints the model directory to use as LOCAL_DICTATION_MODEL_DIR.
USAGE
}

case "${1:-}" in
  small)
    ARCHIVE="sherpa-onnx-nemo-parakeet_tdt_ctc_110m-en-36000-int8"
    SHA256="17f945007b52ccd8b7200ffc7c5652e9e8e961dfdf479cefcabd06cf5703630b"
    ;;
  standard)
    ARCHIVE="sherpa-onnx-nemo-parakeet-tdt-0.6b-v3-int8"
    SHA256="a2bc508667e1016024d4a335627c1f3d866a0b9e70a2279fed299b18e756e3d1"
    ;;
  -h|--help)
    usage
    exit 0
    ;;
  *)
    usage >&2
    exit 2
    ;;
esac

DESTINATION="${2:-"$RUNTIME_DIR/models/parakeet-$1"}"
# Lets the engine read the weights from disk instead of holding them in memory.
# Without Python the model works the same, but uses more memory.
split_weights() {
  if command -v python3 >/dev/null 2>&1; then
    local model
    for model in "$1"/*.onnx; do
      python3 "$(dirname "${BASH_SOURCE[0]}")/split-model-weights.py" "$model"
    done
  else
    echo "Python 3 was not found, so this model will use more memory." >&2
  fi
}

if [[ -f "$DESTINATION/tokens.txt" ]]; then
  split_weights "$DESTINATION"
  echo "$DESTINATION"
  exit 0
fi
if [[ -e "$DESTINATION" ]]; then
  echo "$DESTINATION exists but holds no model. Move it away or choose another destination." >&2
  exit 1
fi

mkdir -p "$(dirname "$DESTINATION")"
# Unpack next to the destination, so the final move is atomic.
WORK="$(mktemp -d "$(dirname "$DESTINATION")/.download.XXXXXX")"
trap 'rm -rf "${WORK:?}"' EXIT

curl --fail --location --silent --show-error \
  --output "$WORK/model.tar.bz2" "$RELEASES/$ARCHIVE.tar.bz2"
if command -v sha256sum >/dev/null 2>&1; then
  ACTUAL="$(sha256sum "$WORK/model.tar.bz2" | cut -d ' ' -f 1)"
else
  ACTUAL="$(shasum -a 256 "$WORK/model.tar.bz2" | cut -d ' ' -f 1)"
fi
if [[ "$ACTUAL" != "$SHA256" ]]; then
  echo "The download does not match its expected checksum." >&2
  exit 1
fi

tar -xjf "$WORK/model.tar.bz2" -C "$WORK"
rm -rf "${WORK:?}/${ARCHIVE:?}/test_wavs"
split_weights "$WORK/$ARCHIVE"
mv "$WORK/$ARCHIVE" "$DESTINATION"
echo "$DESTINATION"
