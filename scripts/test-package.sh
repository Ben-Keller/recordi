#!/bin/bash
# Run on an Apple Silicon Mac with an existing model; never touch the real installation.
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
ZIP="${1:-$ROOT/.build/download/Recordi-Apple-Silicon.zip}"
MODEL="${2:-$HOME/Library/Application Support/Recordi/models/ggml-large-v3-turbo.bin}"
# Prove the native package installs without Audio Hijack even when it is installed on the test Mac.
AH=/nonexistent/AudioHijack-Not-Installed.app
WORK="$(mktemp -d "${TMPDIR:-/tmp}/recordi-package.XXXXXX")"
trap 'rm -rf "$WORK"' EXIT
/usr/bin/ditto -x -k "$ZIP" "$WORK/Unpacked elsewhere"
PACKAGE="$WORK/Unpacked elsewhere/Recordi Setup"
APP="$PACKAGE/Recordi.app"
/usr/bin/codesign --verify --deep --strict "$APP"
for artwork in fold flow terrain weave facet mist; do
  resource="$APP/Contents/Resources/LibraryBackgrounds/$artwork.png"
  [[ -s "$resource" ]] || { printf 'Missing packaged library artwork: %s\n' "$resource" >&2; exit 1; }
done
[[ -s "$APP/Contents/Resources/Licenses/SpeexDSP.txt" ]]
[[ "$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$APP/Contents/Info.plist")" == 0.4.1 ]]
/usr/libexec/PlistBuddy -c 'Print :NSAudioCaptureUsageDescription' "$APP/Contents/Info.plist" >/dev/null
if /usr/libexec/PlistBuddy -c 'Print :NSScreenCaptureUsageDescription' "$APP/Contents/Info.plist" >/dev/null 2>&1; then exit 1; fi
if /usr/bin/otool -L "$APP/Contents/MacOS/Recordi" | grep -q ScreenCaptureKit; then exit 1; fi
[[ -s "$APP/Contents/Resources/Licenses/miniaudio.txt" ]]
[[ -s "$APP/Contents/Resources/Licenses/whisper.cpp.txt" ]]
[[ -x "$PACKAGE/Set Up Recordi.command" ]]
[[ -x "$PACKAGE/Update Recordi.command" ]]
[[ -x "$APP/Contents/Helpers/recordi-credentials" ]]
[[ ! -e "$PACKAGE/ggml-large-v3-turbo.bin" ]]
if /usr/bin/otool -L "$APP/Contents/Helpers/whisper-cli" | tail -n +2 | awk '{print $1}' | grep -Ev '^(/usr/lib/|/System/Library/)' ; then exit 1; fi
export PATH=/usr/bin:/bin:/usr/sbin:/sbin
export RECORDI_HOME="$WORK/Test home ü"
export RECORDI_SETUP_TEST=1
export RECORDI_AUDIO_HIJACK="$AH"
export RECORDI_MODEL_SOURCE="$MODEL"
/bin/bash "$PACKAGE/scripts/setup-packaged.sh"
if /usr/bin/plutil -extract audioHijack raw "$RECORDI_HOME/Library/Application Support/Recordi/config.json" >/dev/null 2>&1; then echo 'Unexpected mandatory Audio Hijack configuration' >&2; exit 1; fi
# An old extracted installer must not overwrite a newer installed app.
INSTALLED_PLIST="$RECORDI_HOME/Applications/Recordi.app/Contents/Info.plist"
cp "$INSTALLED_PLIST" "$WORK/installed-info.plist"
/usr/bin/plutil -replace CFBundleVersion -string 99999 "$INSTALLED_PLIST"
if /bin/bash "$PACKAGE/scripts/setup-packaged.sh" > "$WORK/downgrade.log" 2>&1; then
  echo 'Accepted a downgrade to an older build' >&2; exit 1
fi
[[ "$(/usr/bin/plutil -extract CFBundleVersion raw "$INSTALLED_PLIST")" == 99999 ]]
grep -q 'Nothing was changed' "$WORK/downgrade.log"
cp "$WORK/installed-info.plist" "$INSTALLED_PLIST"
DATA="$RECORDI_HOME/Documents/Recordi"
printf 'preserve audio' > "$DATA/recordings/keep.mp3"
printf 'preserve transcript' > "$DATA/transcripts/keep.txt"
BEFORE="$(shasum -a 256 "$RECORDI_HOME/Library/Application Support/Recordi/models/ggml-large-v3-turbo.bin")"
# Updates must keep custom model and Audio Hijack paths without environment overrides.
SUPPORT="$RECORDI_HOME/Library/Application Support/Recordi"
mkdir -p "$SUPPORT/Library/Logos"
/usr/bin/sqlite3 "$SUPPORT/Library/library.sqlite" 'CREATE TABLE fixture(value TEXT); INSERT INTO fixture VALUES("keep project metadata");'
printf 'keep logo' > "$SUPPORT/Library/Logos/fixture.png"
printf '{"hasAPIKey":false,"automaticSummaries":false}' > "$SUPPORT/Library/preferences.json"
LIBRARY_BEFORE="$(shasum -a 256 "$SUPPORT/Library/library.sqlite")"
CUSTOM_MODEL="$RECORDI_HOME/Custom models/model.bin"
mkdir -p "$(dirname "$CUSTOM_MODEL")"
mv "$SUPPORT/models/ggml-large-v3-turbo.bin" "$CUSTOM_MODEL"
/usr/bin/plutil -replace model -string "$CUSTOM_MODEL" "$SUPPORT/config.json"
CUSTOM_AH="$RECORDI_HOME/Custom apps/Audio Hijack.app"
mkdir -p "$CUSTOM_AH"
/usr/bin/plutil -replace audioHijack -string "$CUSTOM_AH" "$SUPPORT/config.json"
unset RECORDI_AUDIO_HIJACK
printf 'preserve state' > "$SUPPORT/state/update-test"
BEFORE="$(shasum -a 256 "$CUSTOM_MODEL")"
# Removed resources must not survive updates or invalidate the signature.
printf 'obsolete helper' > "$RECORDI_HOME/Applications/Recordi.app/Contents/Resources/obsolete-test.txt"
# A verified installed model must be reused even if the supplied copy is unavailable.
export RECORDI_MODEL_SOURCE="$WORK/not-a-model"
/bin/bash "$PACKAGE/scripts/setup-packaged.sh"
[[ ! -e "$RECORDI_HOME/Applications/Recordi.app/Contents/Resources/obsolete-test.txt" ]]
/usr/bin/codesign --verify --deep --strict "$RECORDI_HOME/Applications/Recordi.app"
[[ "$(cat "$DATA/recordings/keep.mp3")" == 'preserve audio' ]]
[[ "$(cat "$DATA/transcripts/keep.txt")" == 'preserve transcript' ]]
[[ "$BEFORE" == "$(shasum -a 256 "$CUSTOM_MODEL")" ]]
[[ "$(cat "$SUPPORT/state/update-test")" == 'preserve state' ]]
[[ "$LIBRARY_BEFORE" == "$(shasum -a 256 "$SUPPORT/Library/library.sqlite")" ]]
[[ "$(cat "$SUPPORT/Library/Logos/fixture.png")" == 'keep logo' ]]
[[ "$(/usr/bin/plutil -extract automaticSummaries raw "$SUPPORT/Library/preferences.json")" == false ]]
grep -q 'Update verified' "$SUPPORT/setup.log"
CONFIG="$RECORDI_HOME/Library/Application Support/Recordi/config.json"
[[ "$(plutil -extract whisper raw "$CONFIG")" == "$RECORDI_HOME/Applications/Recordi.app/Contents/Helpers/whisper-cli" ]]
[[ "$(plutil -extract model raw "$CONFIG")" == "$CUSTOM_MODEL" ]]
[[ "$(plutil -extract audioHijack raw "$CONFIG")" == "$CUSTOM_AH" ]]
export RECORDI_AUDIO_HIJACK="$AH"
# Invalid model input must fail before installing anything or downloading in tests.
export RECORDI_HOME="$WORK/Invalid model home"
printf 'bad model' > "$WORK/bad.bin"
export RECORDI_MODEL_SOURCE="$WORK/bad.bin"
if /bin/bash "$PACKAGE/scripts/setup-packaged.sh" > "$WORK/invalid.log" 2>&1; then echo 'Accepted invalid model' >&2; exit 1; fi
[[ ! -e "$RECORDI_HOME/Applications/Recordi.app" ]]
grep -q 'not the expected model' "$WORK/invalid.log"
printf 'PASS audio-only relocated ZIP without Audio Hijack, clean app replacement, bundled dependencies, real M4A/MP3/FLAC/WAV transcription, model import/reuse, repeat setup, data preservation and invalid-model rejection.\n'
