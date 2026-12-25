#!/bin/bash
set -euo pipefail
ROOT="$(cd "$(dirname "$0")" && pwd)"
LOCAL_HOME="${RECORDI_HOME:-$HOME}"
source "$ROOT/scripts/setup-common.sh"
[[ "$(uname -s)" == Darwin ]] || { echo 'Recordi requires macOS.' >&2; exit 1; }
TEST_MODE=0
if [[ "${1:-}" == --test-install ]]; then
  [[ -n "${RECORDI_HOME:-}" && "$RECORDI_HOME" != "$HOME" ]] || { echo 'Test installation needs an isolated RECORDI_HOME.' >&2; exit 1; }
  TEST_MODE=1
elif [[ $# -gt 0 ]]; then echo 'Usage: ./install.sh [--test-install]' >&2; exit 1; fi
APP="$LOCAL_HOME/Applications/Recordi.app"
SUPPORT="$LOCAL_HOME/Library/Application Support/Recordi"
require_recording_support
WHISPER="$(command -v whisper-cli || true)"
if [[ -z "$WHISPER" ]]; then
  BREW="$(command -v brew || true)"
  if [[ -z "$BREW" ]]; then echo 'Install Homebrew from https://brew.sh, then rerun ./install.sh.' >&2; exit 1; fi
  HOMEBREW_NO_AUTO_UPDATE=1 "$BREW" install whisper.cpp
  WHISPER="$(command -v whisper-cli || true)"
  [[ -n "$WHISPER" ]] || WHISPER="$($BREW --prefix)/bin/whisper-cli"
fi
HELP="$("$WHISPER" --help 2>&1)"
if ! /usr/bin/grep -q 'supported audio formats: flac' <<< "$HELP" || ! /usr/bin/grep -q 'mp3' <<< "$HELP"; then
  if ! command -v ffmpeg >/dev/null; then
    command -v brew >/dev/null || { echo 'This Whisper build needs ffmpeg. Install Homebrew, then rerun.' >&2; exit 1; }
    HOMEBREW_NO_AUTO_UPDATE=1 brew install ffmpeg
  fi
fi
if [[ "$TEST_MODE" == 0 ]]; then "$ROOT/scripts/build.sh"; fi
[[ -x "$ROOT/.build/Recordi.app/Contents/MacOS/Recordi" ]] || { echo 'Run scripts/build.sh first.' >&2; exit 1; }
MODEL="${RECORDI_MODEL:-}"
if [[ -z "$MODEL" && -f "$SUPPORT/config.json" ]]; then
  SAVED_MODEL="$(/usr/bin/plutil -extract model raw "$SUPPORT/config.json" 2>/dev/null || true)"
  if [[ -f "$SAVED_MODEL" ]]; then MODEL="$SAVED_MODEL"; fi
fi
MODEL="${MODEL:-$SUPPORT/models/ggml-large-v3-turbo.bin}"
if [[ "$TEST_MODE" == 0 ]]; then "$ROOT/scripts/model.sh" "$MODEL"; fi
if [[ "$TEST_MODE" == 0 ]]; then
  "$ROOT/.build/Recordi.app/Contents/MacOS/Recordi" --prepare-update
  "$ROOT/.build/Recordi.app/Contents/MacOS/Recordi" --quit-app
  "$ROOT/.build/Recordi.app/Contents/MacOS/Recordi" --prepare-update
fi
replace_recordi_app "$ROOT/.build/Recordi.app" "$APP"
EXE="$APP/Contents/MacOS/Recordi"
"$EXE" --configure "$WHISPER" "$MODEL"
if [[ "$TEST_MODE" == 0 ]]; then
  "$ROOT/scripts/smoke-transcription.sh" "$EXE" "$WHISPER" "$MODEL"
  "$EXE" --diagnose
  "$EXE" --enable-login || echo 'Enable Launch at Login from the Recordi menu if desired.'
  /usr/bin/open "$APP"
  printf '\nStart Recording from the menu and approve microphone and system-audio-only permissions.\n'
fi
