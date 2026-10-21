#!/bin/bash
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
for artwork in fold flow terrain weave facet mist; do
  resource="$ROOT/.build/Recordi.app/Contents/Resources/LibraryBackgrounds/$artwork.png"
  [[ -s "$resource" ]] || { printf 'Missing bundled library artwork: %s\n' "$resource" >&2; exit 1; }
done
TEST_HOME="$(mktemp -d "${TMPDIR:-/tmp}/recordi-library.XXXXXX")"
trap 'if [[ -n "${TEST_PID:-}" ]]; then kill "$TEST_PID" 2>/dev/null || true; fi; rm -rf "$TEST_HOME"' EXIT
export RECORDI_HOME="$TEST_HOME"
TRANSCRIPTS="$TEST_HOME/Documents/Recordi/transcripts"
AUDIO="$TEST_HOME/Documents/Recordi/recordings"
mkdir -p "$TRANSCRIPTS" "$AUDIO"
cp "$ROOT/tests/fixtures/jfk.wav" "$AUDIO/20261020 1000 Pricing.wav"
cat > "$TRANSCRIPTS/20261020 1000 Pricing.txt" <<'TEXT'
Let’s go with a single starter plan. We should test the usage limit before setting a final price.
Maya will draft the pricing page for Thursday. We can ask Leo for feedback after that.
TEXT
cat > "$TRANSCRIPTS/20261019 1000 Make the first five minutes easier.txt" <<'TEXT'
Show a sample project before onboarding. Make the checklist optional and remove two required fields.
TEXT
cat > "$TRANSCRIPTS/20261016 1000 A smaller first release.txt" <<'TEXT'
Ship the daily workflow first. Reporting can move to the next release.
TEXT
cat > "$TRANSCRIPTS/20261014 1000 Why the handoff gets lost.txt" <<'TEXT'
Ownership becomes unclear when work moves between teams. Test a visible owner field.
TEXT
RECORDI_SMOKE_TEST=1 RECORDI_LIBRARY_SMOKE=1 RECORDI_LIBRARY_SNAPSHOT="$ROOT/.build/library-smoke.png" \
  "$ROOT/.build/Recordi.app/Contents/MacOS/Recordi" &
TEST_PID=$!
for ((attempt=0; attempt<60; attempt++)); do
  if ! kill -0 "$TEST_PID" 2>/dev/null; then break; fi
  sleep 1
done
if kill -0 "$TEST_PID" 2>/dev/null; then
  echo 'Library smoke test timed out.' >&2
  RESULT="$TEST_HOME/Library/Application Support/Recordi/state/library-smoke.json"
  if [[ -f "$RESULT" ]]; then cat "$RESULT"; fi
  /usr/bin/sample "$TEST_PID" 1 1 -file "$ROOT/.build/library-smoke-timeout.txt" >/dev/null 2>&1 || true
  exit 1
fi
wait "$TEST_PID"
TEST_PID=""
RESULT="$TEST_HOME/Library/Application Support/Recordi/state/library-smoke.json"
if [[ "$(/usr/bin/plutil -extract success raw "$RESULT")" != true ]]; then
  cat "$RESULT"
  exit 1
fi
[[ "$(/usr/bin/plutil -extract pinning raw "$RESULT")" == true ]]
[[ "$(/usr/bin/plutil -extract cursors raw "$RESULT")" == true ]]
[[ "$(/usr/bin/plutil -extract deletion raw "$RESULT")" == true ]]
[[ "$(/usr/bin/plutil -extract waveforms raw "$RESULT")" == true ]]
[[ "$(/usr/bin/plutil -extract calendar raw "$RESULT")" == true ]]
[[ "$(/usr/bin/plutil -extract people raw "$RESULT")" == true ]]
[[ "$(/usr/bin/plutil -extract backups raw "$RESULT")" == true ]]
DATABASE="$TEST_HOME/Library/Application Support/Recordi/Library/library.sqlite"
[[ "$(/usr/bin/sqlite3 "$DATABASE" "SELECT count(*) FROM meetings WHERE json_extract(payload,'$.context')='Saved just before quit.';")" == 1 ]]
METADATA="$TEST_HOME/Documents/Recordi/transcripts/Metadata/library.json"
/usr/bin/plutil -p "$METADATA" | /usr/bin/grep -F '"context" => "Saved just before quit."' >/dev/null
printf 'PASS bundled library artwork, native Library import, search, deletion, project pins, hover cursors, waveform loading/cache/seeking, calendar navigation/filtering/details, people browsing/filtering/details, automatic transcript metadata and folder restore, persistence, Settings, automatic metadata queue, close/reopen and Save-then-Quit\n'
