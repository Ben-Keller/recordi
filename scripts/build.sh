#!/bin/bash
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"
mkdir -p .build/module-cache
CLANG_MODULE_CACHE_PATH="$ROOT/.build/module-cache" swift build -c release --product Recordi --disable-sandbox --cache-path "$ROOT/.build/cache"
# Assemble a fresh bundle so removed helpers/resources cannot survive a rebuild.
STAGE="$(mktemp -d "$ROOT/.build/app-stage.XXXXXX")"
trap 'rm -rf "$STAGE"' EXIT
APP="$STAGE/Recordi.app"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$ROOT/.build/release/Recordi" "$APP/Contents/MacOS/Recordi"
cp "$ROOT/assets/Recordi.icns" "$APP/Contents/Resources/Recordi.icns"
cp "$ROOT/assets/MenuRecorder.png" "$APP/Contents/Resources/MenuRecorder.png"
mkdir -p "$APP/Contents/Resources/LibraryBackgrounds"
for artwork in fold flow terrain weave facet mist; do
  source_artwork="$ROOT/assets/library-backgrounds/$artwork.png"
  [[ -s "$source_artwork" ]] || { printf 'Missing library artwork: %s\n' "$source_artwork" >&2; exit 1; }
  cp "$source_artwork" "$APP/Contents/Resources/LibraryBackgrounds/$artwork.png"
done
cat > "$APP/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleIdentifier</key><string>local.recordi.app</string>
<key>CFBundleName</key><string>Recordi</string>
<key>CFBundleDisplayName</key><string>Recordi</string>
<key>CFBundleExecutable</key><string>Recordi</string>
<key>CFBundleIconFile</key><string>Recordi</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>CFBundleShortVersionString</key><string>0.5.0</string>
<key>CFBundleVersion</key><string>35</string>
<key>LSMinimumSystemVersion</key><string>14.2</string>
<key>NSMicrophoneUsageDescription</key><string>Recordi records your microphone locally to transcribe meetings and cancel speaker echo.</string>
<key>NSAudioCaptureUsageDescription</key><string>Recordi records computer audio locally for meeting transcripts and speaker echo cancellation.</string>
<key>LSUIElement</key><false/>
<key>NSHighResolutionCapable</key><true/>
</dict></plist>
PLIST
SIGNING_FILE="$HOME/Library/Application Support/Recordi/signing/identity.txt"
if [[ ! -s "$SIGNING_FILE" ]]; then
  echo 'Run ./scripts/setup-signing.sh once to create Recordi’s persistent local signing identity.' >&2
  exit 1
fi
SIGNING_ID="$(cat "$SIGNING_FILE")"
[[ "$SIGNING_ID" =~ ^[[:xdigit:]]{40}$ ]] || { echo 'Invalid Recordi signing fingerprint.' >&2; exit 1; }
# Never fall back to ad-hoc signing: doing so changes the app identity and resets privacy consent.
if [[ -n "${RECORDI_BUNDLED_WHISPER:-}" ]]; then
  mkdir -p "$APP/Contents/Helpers" "$APP/Contents/Resources/Licenses"
  cp "$RECORDI_BUNDLED_WHISPER" "$APP/Contents/Helpers/whisper-cli"
  cp "${RECORDI_WHISPER_SOURCE:?}/LICENSE" "$APP/Contents/Resources/Licenses/whisper.cpp.txt"
  /usr/bin/sed -n '/^This software is available as a choice of the following licenses\./,$p' \
    "$RECORDI_WHISPER_SOURCE/examples/miniaudio.h" > "$APP/Contents/Resources/Licenses/miniaudio.txt"
  /usr/bin/codesign --force --sign "$SIGNING_ID" --keychain "$HOME/Library/Keychains/login.keychain-db" \
    --timestamp=none "$APP/Contents/Helpers/whisper-cli"
else
  # A source build must not accidentally ship a helper left from an earlier package build.
  rm -rf "$APP/Contents/Helpers" "$APP/Contents/Resources/Licenses"
fi
# A stable signed credential executable avoids per-build cdhash permission prompts
# for locally signed macOS apps. Reuse exact bytes while its sources/identity match.
CREDENTIAL_SOURCE_HASH="$(cat app/Core/CredentialIdentity.swift app/Credentials/main.swift | shasum -a 256 | cut -d' ' -f1)"
CREDENTIAL_CACHE="$ROOT/.build/credential-helper/$SIGNING_ID/$CREDENTIAL_SOURCE_HASH"
mkdir -p "$CREDENTIAL_CACHE" "$APP/Contents/Helpers"
if [[ ! -f "$CREDENTIAL_CACHE/recordi-credentials" ]]; then
  CLANG_MODULE_CACHE_PATH="$ROOT/.build/module-cache" swiftc -O -target "$(uname -m)-apple-macos14.2" \
    app/Core/CredentialIdentity.swift app/Credentials/main.swift -o "$CREDENTIAL_CACHE/recordi-credentials.tmp"
  /usr/bin/codesign --force --sign "$SIGNING_ID" --keychain "$HOME/Library/Keychains/login.keychain-db" \
    --options runtime --timestamp=none --identifier local.recordi.credentials "$CREDENTIAL_CACHE/recordi-credentials.tmp"
  mv "$CREDENTIAL_CACHE/recordi-credentials.tmp" "$CREDENTIAL_CACHE/recordi-credentials"
fi
/usr/bin/codesign --verify --strict "$CREDENTIAL_CACHE/recordi-credentials"
cp "$CREDENTIAL_CACHE/recordi-credentials" "$APP/Contents/Helpers/recordi-credentials"
mkdir -p "$APP/Contents/Resources/Licenses"
cp "$ROOT/vendor/SpeexDSP/COPYING" "$APP/Contents/Resources/Licenses/SpeexDSP.txt"
/usr/bin/codesign --force --sign "$SIGNING_ID" --keychain "$HOME/Library/Keychains/login.keychain-db" \
  --timestamp=none --identifier local.recordi.app "$APP"
/usr/bin/codesign --verify --deep --strict "$APP"
if [[ -e "$ROOT/.build/Recordi.app" ]]; then mv "$ROOT/.build/Recordi.app" "$STAGE/Previous.app"; fi
if ! mv "$APP" "$ROOT/.build/Recordi.app"; then
  if [[ -e "$STAGE/Previous.app" ]]; then mv "$STAGE/Previous.app" "$ROOT/.build/Recordi.app"; fi
  exit 1
fi
printf 'Built %s\n' "$ROOT/.build/Recordi.app"
