#!/bin/bash
# Disposable test secret only. Never accesses or prints the user's OpenAI key.
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
APP="$ROOT/.build/Recordi.app"
WORK="$(mktemp -d "$ROOT/.build/credential-test.XXXXXX")"
TEST_ID="$(uuidgen)"
export RECORDI_HOME="$WORK/home"
trap 'rm -rf "$WORK"' EXIT
# An unrelated process must not be able to ask the helper for a credential.
if printf '%s' '{"action":"read","interactive":false}' | "$APP/Contents/Helpers/recordi-credentials" > "$WORK/rejected.json"; then
  echo 'FAIL helper accepted an unsigned parent' >&2; exit 1
fi
python3 - "$WORK/rejected.json" <<'PY'
import json,sys
r=json.load(open(sys.argv[1])); assert r['status'] != 0 and not r.get('key')
PY
"$APP/Contents/MacOS/Recordi" --credential-smoke save "$TEST_ID"
# Change the outer app's signing hash but retain the helper's exact bytes.
ditto "$APP" "$WORK/Recordi.app"
/usr/libexec/PlistBuddy -c 'Set :CFBundleVersion 99999' "$WORK/Recordi.app/Contents/Info.plist"
SIGNING_ID="$(cat "$HOME/Library/Application Support/Recordi/signing/identity.txt")"
codesign --force --sign "$SIGNING_ID" --timestamp=none --identifier local.recordi.app "$WORK/Recordi.app"
cmp "$APP/Contents/Helpers/recordi-credentials" "$WORK/Recordi.app/Contents/Helpers/recordi-credentials"
"$WORK/Recordi.app/Contents/MacOS/Recordi" --credential-smoke read "$TEST_ID"
printf 'PASS unauthorized caller rejection, fresh-process reads, app-update persistence, and fixture removal\n'
