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
player = subprocess.Popen(['/usr/bin/afplay', '-v', '0.2', str(root/'tests/fixtures/jfk.wav')])
started = False
for _ in range(300):
    if result.exists(): break
    try:
        started = json.loads((state/'capture-status.json').read_text())['reply'].get('running') is True
    except (OSError, ValueError, KeyError): pass
    if started: break
    time.sleep(.2)
if started:
    # Finish the first speech sample, then play another through the route reopen.
    try: player.wait(timeout=12)
    except subprocess.TimeoutExpired: player.terminate(); player.wait()
    player = subprocess.Popen(['/usr/bin/afplay', '-v', '0.2', str(root/'tests/fixtures/jfk.wav')])
for _ in range(200):
    if result.exists(): break
    time.sleep(.2)
if player.poll() is None: player.terminate(); player.wait()
if not result.exists(): sys.exit('Live test did not finish. Check macOS audio permissions and the test app; no success is claimed.')
evidence = json.loads(result.read_text())
print(json.dumps(evidence, indent=2))
assert evidence.get('success') == 'true', 'Live capture failed'
assert int(evidence['microphoneBuffers']) > 0 and int(evidence['systemBuffers']) > 0
assert float(evidence['systemPeak']) > .001, 'System audio did not contain the audible test sample'
assert evidence.get('unchangedRoutesIgnored') == 'passed'
assert evidence.get('routeReopen') == 'passed' and evidence.get('stopStart') == 'passed'
assert evidence.get('warning') == 'none'
assert evidence.get('cleanup') == 'passed'
assert evidence.get('comparisonIsolated') == 'passed'
for source in ['mic', 'system']:
    assert evidence[source+'_bufferFault'] == '0', 'Callback queue fault'
    assert int(evidence[source+'_callbacks']) > 0
    assert float(evidence[source+'_maxCallbackMicroseconds']) < 5000, 'Callback unexpectedly slow'

assert evidence.get('temporarySourcesRemoved') == 'true'
assert pathlib.Path(evidence['cleanedFile']).exists()
print('PASS audio-only build, live default microphone/system audio, route reopen, and stop/start')
PY
