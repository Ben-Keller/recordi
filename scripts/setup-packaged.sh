#!/bin/bash
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
LOCAL_HOME="${RECORDI_HOME:-$HOME}"
TEST_MODE="${RECORDI_SETUP_TEST:-0}"
source "$ROOT/scripts/setup-common.sh"
if [[ "$TEST_MODE" != 0 ]]; then
  [[ -n "${RECORDI_HOME:-}" && "$LOCAL_HOME" != "$HOME" ]] || { echo 'Tests require an isolated RECORDI_HOME.' >&2; exit 1; }
fi
[[ "$(uname -s)" == Darwin ]] || { echo 'Recordi requires macOS.' >&2; exit 1; }
[[ "$(/usr/sbin/sysctl -n hw.optional.arm64 2>/dev/null || true)" == 1 ]] || { echo 'This download is for Apple Silicon Macs (M1 or later). Intel Macs need the source installation.' >&2; exit 1; }
[[ "$(/usr/bin/sw_vers -productVersion | cut -d. -f1)" -ge 13 ]] || { echo 'Recordi requires macOS 13 or later.' >&2; exit 1; }
BUNDLE="$ROOT/Recordi.app"
APP="$LOCAL_HOME/Applications/Recordi.app"
SUPPORT="$LOCAL_HOME/Library/Application Support/Recordi"
mkdir -p "$SUPPORT"
LOG="$SUPPORT/setup.log"
# Append each attempt; preserve the original error even if the Terminal window is closed.
exec > >(/usr/bin/tee -a "$LOG") 2>&1
printf '\n=== Recordi setup %s ===\nLog: %s\n' "$(date -u '+%Y-%m-%dT%H:%M:%SZ')" "$LOG"
MODEL="$SUPPORT/models/ggml-large-v3-turbo.bin"
# Reuse paths from the existing installation, including custom model/app locations.
UPDATING=0
if [[ -x "$APP/Contents/MacOS/Recordi" && -f "$SUPPORT/config.json" ]]; then
  UPDATING=1
  SAVED_MODEL="$(/usr/bin/plutil -extract model raw "$SUPPORT/config.json" 2>/dev/null || true)"
  if [[ -n "$SAVED_MODEL" && -f "$SAVED_MODEL" ]]; then MODEL="$SAVED_MODEL"; fi
  echo 'Updating your existing Recordi installation. Recordings, transcripts and settings will be kept.'
fi
EXPECTED=1fc70f774d38eb169993ac391eea357ef47c88757ef72ee5943879b7e8e2bc69
check_model() { [[ -f "$MODEL" ]] && [[ "$(/usr/bin/shasum -a 256 "$MODEL" | cut -d' ' -f1)" == "$EXPECTED" ]]; }
[[ -x "$BUNDLE/Contents/Helpers/whisper-cli" ]] || { echo 'The setup folder is incomplete. Extract the whole ZIP and try again.' >&2; exit 1; }
/usr/bin/codesign --verify --deep --strict "$BUNDLE"
PACKAGE_VERSION="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$BUNDLE/Contents/Info.plist")"
PACKAGE_BUILD="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleVersion' "$BUNDLE/Contents/Info.plist")"
[[ "$PACKAGE_BUILD" =~ ^[0-9]+$ ]] || { echo 'The installer has an invalid build number.' >&2; exit 1; }
if [[ -f "$APP/Contents/Info.plist" ]]; then
  INSTALLED_BUILD="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleVersion' "$APP/Contents/Info.plist" 2>/dev/null || true)"
  if [[ "$INSTALLED_BUILD" =~ ^[0-9]+$ ]] && (( 10#$INSTALLED_BUILD > 10#$PACKAGE_BUILD )); then
    echo "This installer contains build $PACKAGE_BUILD, but you already have newer build $INSTALLED_BUILD. Nothing was changed." >&2
    echo 'Download the newest ZIP from https://github.com/Ben-Keller/recordi/releases/latest and use its Update Recordi.command.' >&2
    exit 1
  fi
fi
printf 'Installer version: %s (build %s)\n' "$PACKAGE_VERSION" "$PACKAGE_BUILD"
[[ -x "$BUNDLE/Contents/Helpers/recordi-credentials" ]] || { echo 'The setup folder is missing its credential helper. Extract the whole ZIP again.' >&2; exit 1; }
AH="${RECORDI_AUDIO_HIJACK:-}"
if [[ -z "$AH" && "$UPDATING" == 1 ]]; then
  SAVED_AH="$(/usr/bin/plutil -extract audioHijack raw "$SUPPORT/config.json" 2>/dev/null || true)"
  if [[ -d "$SAVED_AH" ]]; then AH="$SAVED_AH"; fi
fi
if [[ -z "$AH" ]]; then
  for candidate in '/Applications/Audio Hijack.app' "$HOME/Applications/Audio Hijack.app" "$HOME/Downloads/Audio Hijack.app"; do
    if [[ -d "$candidate" ]]; then AH="$candidate"; break; fi
  done
fi
if [[ "$(/usr/bin/sw_vers -productVersion | awk -F. '{print ($1 * 100 + $2)}')" -lt 1402 && ! -d "$AH" ]]; then
  echo 'Install Audio Hijack in Applications, then run Set Up Recordi again.'
  if [[ "$TEST_MODE" == 0 ]]; then /usr/bin/open 'https://rogueamoeba.com/audiohijack/'; fi
  exit 1
fi
[[ -d "$AH" ]] || AH=""
printf 'Setting up Recordi. No Homebrew, developer tools, or signing certificate is needed.\n'
if ! check_model; then
  SOURCE="${RECORDI_MODEL_SOURCE:-}"
  if [[ -z "$SOURCE" && -f "$ROOT/ggml-large-v3-turbo.bin" ]]; then SOURCE="$ROOT/ggml-large-v3-turbo.bin"; fi
  if [[ -z "$SOURCE" && "$TEST_MODE" == 0 ]]; then
    CHOICE="$(/usr/bin/osascript <<'APPLESCRIPT'
button returned of (display dialog "Recordi needs a 1.6 GB speech model. Download it once, or choose ggml-large-v3-turbo.bin copied from your other Mac." with title "Set Up Recordi" buttons {"Cancel", "Use Existing File", "Download"} default button "Download" cancel button "Cancel")
APPLESCRIPT
)"
    if [[ "$CHOICE" == 'Use Existing File' ]]; then
      SOURCE="$(/usr/bin/osascript -e 'POSIX path of (choose file with prompt "Choose ggml-large-v3-turbo.bin from your other Mac")')"
    fi
  fi
  if [[ -n "$SOURCE" ]]; then
    echo 'Checking the copied model…'
    [[ -f "$SOURCE" && "$(/usr/bin/shasum -a 256 "$SOURCE" | cut -d' ' -f1)" == "$EXPECTED" ]] || { echo 'That is not the expected model. Choose ggml-large-v3-turbo.bin, or select Download on the next attempt.' >&2; exit 1; }
    mkdir -p "$(dirname "$MODEL")"
    /bin/cp "$SOURCE" "$MODEL.part"
  elif [[ "$TEST_MODE" != 0 ]]; then
    echo 'An isolated test needs RECORDI_MODEL_SOURCE; downloads are disabled in test mode.' >&2; exit 1
  else
    echo 'Downloading the model (about 1.6 GB). Interrupted downloads can resume on the next attempt.'
  fi
  "$ROOT/scripts/model.sh" "$MODEL"
else
  echo 'Using the model already installed on this Mac.'
fi
mkdir -p "$LOCAL_HOME/Applications"
if [[ -e "$APP" ]]; then
  [[ "$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "$APP/Contents/Info.plist")" == local.recordi.app ]] || { echo 'An unrelated app occupies the install location. Nothing was replaced.' >&2; exit 1; }
fi
# Test homes must never quit the real user's app.
if [[ "$TEST_MODE" == 0 && -x "$APP/Contents/MacOS/Recordi" ]]; then
  close_for_update() {
    "$BUNDLE/Contents/MacOS/Recordi" --prepare-update || return $?
    "$BUNDLE/Contents/MacOS/Recordi" --quit-app || return $?
    "$BUNDLE/Contents/MacOS/Recordi" --prepare-update
  }
  setup_step 'Wait for recording/transcription to finish and close Recordi' close_for_update
fi
setup_step 'Install the verified app' replace_recordi_app "$BUNDLE" "$APP"
EXE="$APP/Contents/MacOS/Recordi"
WHISPER="$APP/Contents/Helpers/whisper-cli"
configure_and_verify() {
  "$EXE" --configure "$WHISPER" "$AH" "$MODEL" || return $?
  verify_setup_files "$SUPPORT"
}
setup_step 'Configure Recordi and optional fallback scripts' configure_and_verify
echo 'Checking transcription using public sample audio (no microphone recording)…'
setup_step 'Verify sample transcription' "$ROOT/scripts/smoke-transcription.sh" "$EXE" "$WHISPER" "$MODEL" "$AH"
verify_setup_files "$SUPPORT"
echo 'Setup verified. Start Recording and approve microphone and system-audio-only access.'
if [[ "$UPDATING" == 1 ]]; then
  echo "Update verified: Recordi $PACKAGE_VERSION (build $PACKAGE_BUILD). Your recordings and settings are preserved."
else
  echo 'Recordi is installed. Follow the included setup guide for permissions and a short recording test.'
fi
if [[ "$TEST_MODE" == 0 ]]; then
  setup_step 'Open Recordi' /usr/bin/open "$APP"
  if [[ "$UPDATING" == 0 ]]; then
    /usr/bin/open "$ROOT/Start Here.html" || echo 'Open Start Here.html in the setup folder for the remaining setup instructions.'
  fi
fi
