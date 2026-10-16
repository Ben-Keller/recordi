#!/bin/bash
# Explicit live test: records the current microphone/system audio and plays a public sample.
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
python3 - "$ROOT" <<'PY'
import json, pathlib, subprocess, sys, tempfile, time
root = pathlib.Path(sys.argv[1])
app = root / '.build/Recordi.app'
# Assert this build cannot request screen capture through the old backend.
links = subprocess.check_output(['/usr/bin/otool', '-L', str(app/'Contents/MacOS/Recordi')], text=True)
assert 'ScreenCaptureKit' not in links, 'Old screen-capture backend still linked'
import plistlib
info = plistlib.loads((app/'Contents/Info.plist').read_bytes())
assert 'NSAudioCaptureUsageDescription' in info and 'NSScreenCaptureUsageDescription' not in info
home = pathlib.Path(tempfile.mkdtemp(prefix='tap-live-', dir=root/'.build'))
state = home/'Library/Application Support/Recordi/state'
result = state/'native-smoke.json'
print('Live test home:', home, flush=True)
subprocess.run(['/usr/bin/open', '-n', str(app), '--env', 'RECORDI_HOME='+str(home), '--env', 'RECORDI_NATIVE_SMOKE=1'], check=True)
started = False
for _ in range(300):
    if result.exists(): break
    try:
        started = json.loads((state/'capture-status.json').read_text())['reply'].get('running') is True
    except (OSError, ValueError, KeyError): pass
    if started: break
    time.sleep(.2)
if started:
    # Allow Bluetooth profile settling and the test's mid-recording reopen before playback.
    time.sleep(5)
    player = subprocess.Popen(['/usr/bin/afplay', '-v', '0.2', str(root/'tests/fixtures/jfk.wav')])
    try: player.wait(timeout=4)
    except subprocess.TimeoutExpired: player.terminate(); player.wait()
for _ in range(200):
    if result.exists(): break
    time.sleep(.2)
if not result.exists(): sys.exit('Live test did not finish. Check macOS audio permissions and the test app; no success is claimed.')
evidence = json.loads(result.read_text())
print(json.dumps(evidence, indent=2))
assert evidence.get('success') == 'true', 'Live capture failed'
assert int(evidence['microphoneBuffers']) > 0 and int(evidence['systemBuffers']) > 0
assert float(evidence['systemPeak']) > .001, 'System audio did not contain the audible test sample'
assert evidence.get('routeReopen') == 'passed' and evidence.get('stopStart') == 'passed'
assert evidence.get('warning') == 'none'
print('PASS audio-only build, live default microphone/system audio, route reopen, and stop/start')
PY
