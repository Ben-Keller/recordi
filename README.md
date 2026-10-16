# Recordi

Version 0.3.0 · local recording and transcription for macOS.

A personal macOS menu-bar recorder with local Whisper transcription. On macOS 14.2+, Recordi captures the macOS default microphone and uses a private, unmuted Core Audio tap for computer audio. SpeexDSP uses that computer audio as a reference to reduce speaker pickup in the microphone. Audio Hijack is optional; turn off **Native Recording with Echo Cancellation** in the menu to use the legacy fallback. macOS 13–14.1 uses the fallback.

The native recorder follows macOS’s default input selection, including a Bluetooth microphone. Select it in **System Settings → Sound → Input**. It does not route microphone audio to your speakers or change playback output. A Bluetooth headset microphone can still make macOS lower headset playback quality. Recordi watches default input/output changes and reopens capture with a fresh echo filter. Physical device switching and real speaker echo cancellation still need a listening test; synthetic echo tests do not establish performance in every room. A capture gap longer than two seconds stops and preserves the partial recording, so a slow Bluetooth reconnection may require starting a new recording.

Click **Start Recording** and grant microphone and system-audio-only permission when macOS asks. The latter may appear under **Privacy & Security → Screen & System Audio Recording → System Audio Recording Only**; its parent settings pane contains “Screen”, but Recordi does not request screen capture. This build does not link ScreenCaptureKit. Existing screen permission from an older build can be turned off. Click **Stop Recording** to finalize audio and queue local transcription. **Open Latest Transcript** selects the newest TXT in Finder.

Native capture writes a recoverable mono 16 kHz WAV in `recordings/In Progress/`, then moves the finished file into `recordings/`. If ffmpeg is available at a configured or standard Homebrew path, Recordi converts the finished WAV to MP3 at 128 kbps (about 58 MB per hour), validates it, and removes the intermediate WAV. Otherwise, or if conversion fails, it keeps WAV (about 115 MB per hour). **The downloadable package does not bundle ffmpeg, so a fresh installation saves WAV.** Both formats transcribe locally. Readable interrupted WAV recordings are recovered on the next launch; a crash may lose the last uncommitted second.

The menu-bar meter shows recent captured audio levels. Native capture warns when microphone buffers stop arriving, but cannot reliably distinguish system-audio silence from unavailable or revoked system-audio capture; the Audio Hijack fallback checks file growth, readability and saved routing. Both check storage before starting and prevent idle sleep during recording. Closing the lid or explicitly sleeping the Mac can still interrupt capture. The mixed meter cannot prove both sources are audible: make a short recording with your voice and computer audio after changing devices.

To transcribe an existing audio file, choose **Transcribe Recording…** from the menu and select an MP3, FLAC or WAV. Recordi copies external files into `recordings/`, keeps the original untouched, and queues transcription. The TXT appears in `transcripts/`; conflicting names receive a numbered suffix.

**Stop After 5 Minutes of Silence** is enabled by default in the menu. Native capture tracks continuous silence in its mixed audio, and the fallback checks the current file every 15 seconds for at least five continuous minutes below −60 dBFS in every channel. A quiet microphone alone is insufficient if the computer audio is audible. Short reads, decode errors, stale file writes, and ambiguous sources do not trigger a stop. It checks only the managed recording created at the current session start; split recordings and recordings saved elsewhere may not be eligible. The stop can occur a few seconds after five minutes because of polling and encoder buffering.

Disable the menu option for deliberate long silent breaks. Enabling it mid-recording gives another five-minute grace period. This detects low audio levels, not whether a meeting has ended: background sound can keep recording going, while a genuine five-minute silent break can stop it. The finalized recording is retained after transcription.

## Easy setup (Apple Silicon)

1. Download **Recordi-Apple-Silicon.zip** from the [latest release](https://github.com/Ben-Keller/recordi/releases/latest), signed in to the GitHub account with access to this private repository.
2. Extract the whole ZIP and open **Start Here.html**.
3. Double-click **Set Up Recordi.command**. A Terminal window displays progress; no commands need to be typed.
4. Choose **Download** for the 1.6 GB model or **Use Existing File** to reuse `ggml-large-v3-turbo.bin` from another Mac. An installed model is reused automatically.
5. On macOS 14.2+, start recording and approve microphone and system-audio-only access. On macOS 13–14.1, configure the Audio Hijack fallback below. Try a short recording with both sources.

The download includes the app and a self-contained Whisper engine. **No Git, Homebrew, developer tools, or signing certificate is needed on the new Mac.** Internet is only needed if the model must be downloaded. To copy the existing model, find it under `~/Library/Application Support/Recordi/models/` on the first Mac. You can place it beside the setup file or select it when prompted.

This personal package is signed with the project's local identity, **not notarized by Apple**. If macOS blocks the setup file or app, use **System Settings → Privacy & Security → Open Anyway** after the first opening attempt, as described in [Apple's instructions](https://support.apple.com/en-gb/102445). Keep the setup window open; after approving a blocked item, return to it and press Return to retry the failed step. Setup verifies configuration, optional Audio Hijack helper scripts, and a real sample transcription before reporting success. Errors and progress are saved to `~/Library/Application Support/Recordi/setup.log`. Do not disable Gatekeeper. Once installed, updates do not build or sign anything on the new Mac; normal macOS privacy permissions still apply.

The package targets Apple Silicon and macOS 13+. It has been tested on this development Mac in an isolated home, without Homebrew in PATH; a clean second-Mac installation remains to be confirmed.

## Install from source (developers / Intel Macs)

Building requires Apple Command Line Tools with Swift 5.9 or later and a macOS SDK that contains the macOS 14.2 Core Audio tap APIs. The SDK requirement is separate from the app’s macOS 13 deployment target: native capture requires macOS 14.2+, while macOS 13–14.1 uses Audio Hijack 4 with scripting support. Homebrew is needed to install missing transcription dependencies. This project has been tested on Apple Silicon with macOS 26.4.1, Swift 6.2.3 Command Line Tools, Audio Hijack 4.6.0, and whisper.cpp 1.9.4; other configurations have not been verified.

1. For macOS 13–14.1 only, install [Audio Hijack](https://rogueamoeba.com/audiohijack/) in Applications.
2. Install Apple's developer tools by running the following in Terminal, and wait for the installation to finish:

   ```bash
   xcode-select --install
   ```

3. Install [Homebrew](https://brew.sh/) and follow its instructions to add `brew` to your shell's PATH.
4. Clone this private repository using a GitHub account that has access. With the GitHub CLI installed and authenticated (`brew install gh`, then `gh auth login`):

   ```bash
   mkdir -p ~/Documents
   gh repo clone Ben-Keller/recordi ~/Documents/Recordi
   cd ~/Documents/Recordi
   ./scripts/setup-signing.sh
   ./install.sh
   ```

   If `~/Documents/Recordi` already contains this checkout, use it instead of cloning again. Do not clone over an existing data folder.

The installer builds `~/Applications/Recordi.app`, installs Whisper if needed, downloads and verifies the approximately 1.6 GB model, runs a sample transcription, and launches Recordi. It may install ffmpeg if the available Whisper build cannot read MP3 or FLAC directly. Internet access is needed for setup; recording and transcription run locally afterward.

Approve requested Keychain, Documents, notification, and audio permissions. Enable **Launch at Login** in Recordi's menu if desired. Full Xcode and Accessibility permission are not required.

The signing setup creates a persistent identity in this Mac's login Keychain so updates retain the same app identity. Run it once per Mac. Do not copy another Mac's signing files or recreate the identity for routine updates.

If you use the optional fallback and Audio Hijack is installed elsewhere:

```bash
RECORDI_AUDIO_HIJACK='/path/to/Audio Hijack.app' ./install.sh
```

## Optional Audio Hijack fallback

These steps are only needed when native recording is disabled. Echo cancellation is part of native recording, not this fallback.

1. Enable **Settings → Advanced → Allow execution of external scripts**.
2. Create exactly one session named **Meeting Recorder**.
3. Route **System-Wide Audio** through an **Output Device** for listening and into a **Recorder**. Connect your microphone's **Input Device** to that same Recorder. Keep the microphone out of the Output Device path to avoid monitoring/feedback. No separate left/right routing is needed.
4. Set the Recorder to **MP3, 128 kbps stereo**, with automatic date/time filenames, no automatic splitting, and this destination on the new Mac:

   ```text
   ~/Documents/Recordi/recordings/
   ```

While Audio Hijack is open and Meeting Recorder is idle, Recordi also checks that session’s finished-recording list. Misplaced MP3, FLAC and WAV recordings are moved into Recordi’s recordings folder using Audio Hijack’s own move operation, then picked up for transcription. Playing files, active sessions and existing destination filenames are left untouched. If Audio Hijack is closed, Recordi waits until it is next opened; it does not launch Audio Hijack just to scan.

You can use the existing working session as a reference, but check the microphone, output device, and destination on each Mac.

The intended routing is shown below. System audio goes separately to the Output Device and Recorder; the microphone goes only to the Recorder. There is no Output Device → Recorder connection.

![Audio Hijack setup with MP3 at 128 kbps stereo](docs/audio-hijack-setup.png)

For immediate transcription after stopping:

1. Open **Window → Script Library** and create a script called **Transcribe Finished Recording**.
2. Paste the contents of the script generated by installation on this Mac:

   ```text
   ~/Library/Application Support/Recordi/commands/Transcribe Finished Recording.js
   ```

3. In **Meeting Recorder → Scripting → New Automation**, choose **Recording Stop** and run that script.

Generated scripts contain this Mac's helper path; do not reuse a script copied from another account. If the callback is missed, Recordi also scans for finished recordings while idle, normally recovering them after about 30 seconds.

## Check the setup

Make a short recording containing both your voice and some computer audio. Stop, wait for transcription, and use **Open Latest Transcript** to find the text. Check that both sources were captured and the finalized audio remains in `recordings/`.

Quitting Recordi finalizes an active native recording; pending transcription resumes at the next launch. The Audio Hijack fallback continues recording if Recordi quits.

**Diagnostics** shows dependency/recorder status, failed jobs, and logs. **Retry Failed Jobs** retries failed transcriptions. Starting a new recording does not wait for an earlier transcription to finish.

Transcription disables previous-text carryover to reduce Whisper repetition loops. A conservative check flags extreme repetition instead of reporting success. Flagged text is retained as `logs/<recording>.review.txt`, with the suspicious time range in Diagnostics. The original audio and any existing successful transcript are preserved; use **Retry Failed Jobs** for an explicit retry. This detects some obvious failures, not every transcription error.

## Files and privacy

Everything you work with is under `~/Documents/Recordi`:

| Folder | Contents |
| --- | --- |
| `recordings/` | Finalized MP3, FLAC or WAV audio, preserved after transcription |
| `recordings/In Progress/` | Temporary native capture/encoding files; readable interrupted WAVs recover on launch |
| `transcripts/` | Plain text transcripts only |
| `logs/` | Processing and app logs |

You can rename, move, or delete a finished transcript without triggering transcription again: completion is recorded against the unchanged audio file. **Open Latest Transcript** reveals the most recently modified TXT currently in `transcripts/`, including renamed files.

**Open Recordi Folder** opens this folder. The model, queue, completion metadata, generated commands, and local configuration live in `~/Library/Application Support/Recordi/`.

Recordings, transcripts, logs, model files, generated commands, signing material, and build output are excluded from Git. The committed audio fixtures are public JFK samples used only for tests. Recordi does not upload recordings or transcripts and does not configure syncing between Macs. Transcriptions can contain recognition errors.

## Update

For the packaged app:

1. Finish any recording or transcription, then choose **Download Updates…** from Recordi’s menu (or open the [latest release](https://github.com/Ben-Keller/recordi/releases/latest)). Sign in to the GitHub account with access to this private repository.
2. Download **Recordi-Apple-Silicon.zip** and extract the whole ZIP.
3. Double-click **Update Recordi.command**. Keep the window open until **Update verified** appears; Recordi reopens automatically. **Set Up Recordi.command** also detects updates.

Updates check that recording and transcription are idle; an older app without current status reporting must be quit manually first. They replace the app as a complete signed bundle, reuse the verified model (no 1.6 GB download), preserve recordings, transcripts, queue/state, and configured model/Audio Hijack paths, and regenerate local helper scripts. The optional Audio Hijack session/routing needs no setup again. On macOS 14.2+, leave **Native Recording with Echo Cancellation** enabled for direct capture; this preference is preserved if you previously changed it. Audio Hijack can remain closed when using native recording. The installer still runs a short public-sample transcription check. No Git, Homebrew, build tools or signing setup is needed on the other Mac.

macOS may still require **Privacy & Security → Open Anyway** for a newly downloaded release because the app is not Apple-notarized. The menu link opens the releases page; it does not silently download or install updates.

**Pushing source code alone does not publish an app update.** The maintainer must build, test and attach the ZIP to a GitHub release.

For a source checkout:

```bash
cd ~/Documents/Recordi
git pull --ff-only
./install.sh
```

Finish recording and transcription before running the installer. Installation preserves recordings, transcripts, logs, and the model. Keep the original local signing identity. If you use the fallback and move Audio Hijack, rerun installation with its new path.

## Development and checks

```bash
./scripts/test.sh          # Core behavior and transcription pipeline tests
./scripts/build.sh         # Release app, signed with the local identity
./scripts/test-launch.sh   # Isolated native app/menu smoke test
./scripts/test-install.sh  # Isolated installation and uninstall preservation
./scripts/test-signing.sh  # Stable app identity across rebuilds
./scripts/test-setup-retry.sh # Retry after a blocked setup step
./scripts/test-native-capture.sh # Explicit live microphone/system capture and low-volume sample playback
```

The installer also runs real MP3, FLAC and WAV transcriptions of the bundled public sample. The standard tests do not start a live microphone recording. `scripts/test-native-capture.sh` is a separate, explicit live capture test requiring macOS audio permission. It plays a short public sample, checks both input streams, reopens devices, and verifies stop/start. It does not establish acoustic echo quality in every room or physical Bluetooth hot-plug behavior. Test output stays in temporary directories or `.build/`.

## Build a download (maintainers)

With CMake, Apple Command Line Tools, and the existing local signing identity on the build Mac:

```bash
./scripts/package.sh
```

This builds pinned whisper.cpp v1.9.4 from checksum-verified official source, statically links its libraries with embedded Metal shaders, signs the helper and app, and creates `.build/download/Recordi-Apple-Silicon.zip` plus `SHA256SUMS.txt`. SpeexDSP 1.2.1 echo cancellation is compiled from the vendored source; the app bundles its BSD license and the Whisper dependency notices. No recordings, transcripts, signing keys, or model are packaged. The archive is a private GitHub release asset, not a Git source file.

Before publishing, update the version/build in `scripts/build.sh`, commit and push the intended changes, then run:

```bash
./scripts/package.sh
./scripts/test-package.sh
# Publish only after both commands succeed, using the version built above:
gh release create v0.3.0 --target "$(git rev-parse HEAD)" --latest \
  --title "Recordi 0.3.0" --notes-file docs/releases/v0.3.0.md \
  .build/download/Recordi-Apple-Silicon.zip .build/download/SHA256SUMS.txt
```

The release target must be the pushed commit used for the build; use a new version/tag for subsequent releases. The package test performs an isolated fresh install and update without Audio Hijack, checks clean app replacement, signatures, custom-path/model reuse and data/state preservation, and runs real MP3/FLAC/WAV transcriptions. Do not upload source archives as the installer. Notarization and automatic installation remain separate from this lightweight update flow.

## Uninstall

Finish recording, disable **Launch at Login** if enabled, quit Recordi, and move `~/Applications/Recordi.app` to the Trash. Your data and model stay in place. If you used the Audio Hijack fallback, remove its Recording Stop automation.

For a source checkout, quit Recordi, then run:

```bash
./uninstall.sh --dry-run
./uninstall.sh
```

Recordings, transcripts, logs, completion records, the model, and the signing identity are kept. If you used the fallback, remove the Recording Stop automation from Audio Hijack manually. Homebrew dependencies are kept.
