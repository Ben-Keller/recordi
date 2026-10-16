#!/bin/bash
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
TEST_HOME="$(mktemp -d "${TMPDIR:-/tmp}/recordi-install.XXXXXX")"
trap 'rm -rf "$TEST_HOME"' EXIT
export RECORDI_HOME="$TEST_HOME"
source "$ROOT/scripts/setup-common.sh"
# Exercise the production installer/remover paths without downloads, login registration or app launch.
"$ROOT/install.sh" --test-install
AUDIO="$TEST_HOME/Documents/Recordi/recordings/Keep me.flac"
MODEL="$TEST_HOME/Library/Application Support/Recordi/models/ggml-large-v3-turbo.bin"
printf 'keep audio' > "$AUDIO"
printf 'keep model' > "$MODEL"
# An invalid new package must leave the installed app intact.
/usr/bin/ditto "$ROOT/.build/Recordi.app" "$TEST_HOME/Bad.app"
printf 'unsigned file' > "$TEST_HOME/Bad.app/Contents/Resources/rejected-test.txt"
if replace_recordi_app "$TEST_HOME/Bad.app" "$TEST_HOME/Applications/Recordi.app" > "$TEST_HOME/rejected.log" 2>&1; then
  echo 'Accepted an invalid app signature' >&2; exit 1
fi
[[ ! -e "$TEST_HOME/Applications/Recordi.app/Contents/Resources/rejected-test.txt" ]]
/usr/bin/codesign --verify --deep --strict "$TEST_HOME/Applications/Recordi.app"
printf 'obsolete' > "$TEST_HOME/Applications/Recordi.app/Contents/Resources/obsolete-test.txt"
"$ROOT/install.sh" --test-install
[[ ! -e "$TEST_HOME/Applications/Recordi.app/Contents/Resources/obsolete-test.txt" ]]
/usr/bin/codesign --verify --deep --strict "$TEST_HOME/Applications/Recordi.app"
[[ "$(cat "$AUDIO")" == 'keep audio' ]]
"$ROOT/uninstall.sh" --dry-run
[[ -d "$TEST_HOME/Applications/Recordi.app" ]]
"$ROOT/uninstall.sh"
[[ ! -e "$TEST_HOME/Applications/Recordi.app" ]]
[[ "$(cat "$AUDIO")" == 'keep audio' ]]
[[ "$(cat "$MODEL")" == 'keep model' ]]
printf 'PASS invalid-package rejection, fresh bundle replacement, installer twice, uninstall dry-run, uninstall preservation\n'
