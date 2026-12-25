#!/bin/bash
# Idempotent setup steps may be retried only after the user explicitly requests it.
setup_step() {
  local label="$1" result answer
  shift
  while true; do
    printf '\nSTEP: %s\n' "$label"
    if "$@"; then return 0; else result=$?; fi
    printf '\n%s did not finish (exit %s). Setup is not complete.\n' "$label" "$result" >&2
    printf 'If macOS blocked Recordi or whisper-cli, approve that item in System Settings → Privacy & Security → Open Anyway. If Documents access was denied, allow it for the requesting app. Otherwise check the error above.\n' >&2
    printf 'After resolving the error, press Return here to retry this step, or type q to stop: ' >&2
    if ! IFS= read -r answer || [[ -n "$answer" ]]; then return "$result"; fi
  done
}
require_recording_support() {
  local version
  version="$(/usr/bin/sw_vers -productVersion | awk -F. '{print ($1 * 100 + $2)}')"
  if [[ "$version" -lt 1402 ]]; then
    echo 'Recordi requires macOS 14.2 or later.' >&2
    return 1
  fi
}

verify_setup_files() {
  local support="$1"
  /usr/bin/plutil -extract whisper raw "$support/config.json" >/dev/null || return 1
  /usr/bin/plutil -extract model raw "$support/config.json" >/dev/null || return 1
}

# Validate a fresh bundle, then replace the app directory rather than overlaying files.
# The prior bundle remains available until the replacement is in place and verified.
replace_recordi_app() (
  set -e
  local source="$1" destination="$2" work
  [[ "$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "$source/Contents/Info.plist")" == local.recordi.app ]] || { echo 'The package is not a Recordi app.' >&2; exit 1; }
  if [[ -e "$destination" ]]; then
    [[ "$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "$destination/Contents/Info.plist")" == local.recordi.app ]] || { echo 'Refusing to replace an unrelated app.' >&2; exit 1; }
  fi
  mkdir -p "$(dirname "$destination")"
  work="$(mktemp -d "$(dirname "$destination")/.recordi-install.XXXXXX")"
  cleanup_replacement() {
    if [[ -e "$work/Previous.app" ]]; then
      printf 'Previous app preserved for recovery: %s\n' "$work/Previous.app" >&2
    else
      rm -rf "$work"
    fi
  }
  trap cleanup_replacement EXIT
  /usr/bin/ditto "$source" "$work/Recordi.app" || exit 1
  /usr/bin/codesign --verify --deep --strict "$work/Recordi.app" || exit 1
  if [[ -e "$destination" ]]; then mv "$destination" "$work/Previous.app" || exit 1; fi
  if ! mv "$work/Recordi.app" "$destination"; then
    if [[ -e "$work/Previous.app" ]]; then mv "$work/Previous.app" "$destination"; fi
    exit 1
  fi
  if ! /usr/bin/codesign --verify --deep --strict "$destination"; then
    mv "$destination" "$work/Rejected.app"
    if [[ -e "$work/Previous.app" ]]; then mv "$work/Previous.app" "$destination"; fi
    exit 1
  fi
  rm -rf "$work/Previous.app"
)
