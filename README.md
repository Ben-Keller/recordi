# Recordi

Version 0.4.1 · local recording, transcription and a searchable meeting library for macOS.

A personal macOS menu-bar recorder with local Whisper transcription. On macOS 14.2+, Recordi captures the macOS default microphone and uses a private, unmuted Core Audio tap for computer audio. SpeexDSP uses that computer audio as a reference to reduce speaker pickup in the microphone. Audio Hijack is optional; turn off **Native Recording with Echo Cancellation** in the menu to use the legacy fallback. macOS 13–14.1 uses the fallback.

The native recorder follows macOS’s default input selection, including a Bluetooth microphone. Select it in **System Settings → Sound → Input**. It does not route microphone audio to your speakers or change playback output. A Bluetooth headset microphone can still make macOS lower headset playback quality. Recordi watches default input/output changes and reopens capture with fresh conversion state. Physical device switching and real speaker echo cancellation still need a listening test; synthetic echo tests do not establish performance in every room. A capture gap longer than two seconds stops and preserves the partial recording, so a slow Bluetooth reconnection may require starting a new recording.

Click **Start Recording** and grant microphone and system-audio-only permission when macOS asks. The latter may appear under **Privacy & Security → Screen & System Audio Recording → System Audio Recording Only**; its parent settings pane contains “Screen”, but Recordi does not request screen capture. This build does not link ScreenCaptureKit. Existing screen permission from an older build can be turned off. Click **Stop Recording** to finalize audio and queue local transcription. **Open Latest Transcript** selects the newest TXT in Finder.

Native capture temporarily saves separate microphone and computer channels in a recoverable **48 kHz lossless WAV**, under `recordings/In Progress/Sources/<recording>/sources.wav`. After stopping, Recordi applies echo cancellation, built-in DC filtering and up to 6 dB stationary-noise suppression to the microphone. Computer audio bypasses those filters. Both are mixed with headroom, with no automatic gain boost or voice gate.

The library shows **one compressed M4A recording**, encoded once to AAC at 96 kbps (about **43 MB/hour**). Encoding is built into macOS; ffmpeg is not needed. Temporary raw and cleaned WAVs are removed **only after the M4A fully decodes, its duration is verified, and transcription is queued**. Transcription decodes M4A to a disposable PCM WAV, removed afterward; Recordi never recompresses the finished audio after transcription. Settings → Audio explains storage. During capture/cleanup, allow roughly 1 GB of free space per hour for temporary audio.

The menu shows **Cleaning up recording…** while finishing; transcription follows automatically. Failed cleanup/compression leaves the temporary originals available and reports the error. Relaunching retries interrupted cleanup without duplicating completed meetings. WAV headers are checkpointed every second; a crash may lose the last uncommitted second. Updates and deletion wait for cleanup to finish. Old mono WAVs in `recordings/In Progress/` are still recovered. Existing recordings and imported files are not automatically cleaned or recompressed. [Audio design, evidence and limitations](docs/audio-quality.md).

The menu-bar meter shows recent captured audio levels. Native capture warns when microphone buffers stop arriving, but cannot reliably distinguish system-audio silence from unavailable or revoked system-audio capture; the Audio Hijack fallback checks file growth, readability and saved routing. Both check storage before starting and prevent idle sleep during recording. Closing the lid or explicitly sleeping the Mac can still interrupt capture. The mixed meter cannot prove both sources are audible: make a short recording with your voice and computer audio after changing devices.

To transcribe an existing audio file, choose **Transcribe Recording…** from the menu and select an M4A, MP3, FLAC or WAV. Recordi copies external files into `recordings/`, keeps the original untouched, and queues transcription. The TXT appears in `transcripts/`; conflicting names receive a numbered suffix.

**Recording interruptions:** temporary audio-buffer overloads resume automatically, with any missing audio kept as a gap at its original time and a warning. Disk writing has its own bounded 30-second queue. An automatic stop (including silence or critically low storage) immediately beeps, shows a floating alert until acknowledged, and leaves an orange menu warning. This in-app alert works independently of notification permission; system notifications also use sound. macOS muting, sleep, or an app/OS crash can prevent immediate presentation; an interrupted-session marker triggers an alert when Recordi next launches. Start/stop reasons and capture counters are in `logs/Recording events.log` and the macOS unified log.

Recordi checks storage every five seconds, warns below roughly 2 GB or 20 minutes of estimated room, and stops with an alert before consuming the space needed to finish cleanup. Estimates include the growing raw recording and temporary cleanup files; other apps can consume space faster. Starting requires at least 1 GB free. If cleanup cannot complete, original audio stays under `recordings/In Progress/Sources`; free space and restart Recordi to recover it. Recordi never deletes your other files to make room.

**Stop After 5 Minutes of Silence** is enabled by default in the menu. Native capture tracks continuous silence in its mixed audio, and the fallback checks the current file every 15 seconds for at least five continuous minutes below −60 dBFS in every channel. A quiet microphone alone is insufficient if the computer audio is audible. Short reads, decode errors, stale file writes, and ambiguous sources do not trigger a stop. It checks only the managed recording created at the current session start; split recordings and recordings saved elsewhere may not be eligible. The stop can occur a few seconds after five minutes because of polling and encoder buffering.

Disable the menu option for deliberate long silent breaks. Enabling it mid-recording gives another five-minute grace period. This detects low audio levels, not whether a meeting has ended: background sound can keep recording going, while a genuine five-minute silent break can stop it. The finalized recording is retained after transcription.

## Meeting Library

Recordi appears in the Dock and menu bar. Clicking its Dock icon opens the library; closing the library window keeps Recordi running.

Choose **Meeting Library…** from Recordi's menu. Existing M4A, MP3, FLAC and WAV recordings in `recordings/`, and TXT files in `transcripts/`, are cataloged automatically. Audio is cataloged while recording is idle; a finished transcript can enter the library immediately, even while another recording is underway. Importing into the library does not move files or retranscribe completed recordings.

- **Find a meeting:** keyword search covers titles, descriptions, tags, summaries, full transcripts, meeting details and project names. Filter by project, attendee or date, and sort newest first, oldest first or by title. Search runs locally and works without an API key.
- **Browse by date:** switch to **Calendar** at the top of the library. Browse months or choose **Today**, then click a day to reveal its meetings in time order below the calendar, with each recording’s length when available. Project colors carry into the calendar, and search, project, pin and people filters still apply. Click a meeting to open its transcript, summary and audio; **Back to Calendar** returns to the same month. The calendar uses each recording’s date in your Mac’s local time zone.
- **Browse by person:** switch to **People** to see attendees with colorful initial avatars, meeting counts and their latest meeting date. Find a name and click their card to browse their conversations, then open a meeting for its summary, transcript and audio. Project, pin, date and meeting-search filters apply. The selected person carries into List and Calendar, where the **×** beside their name clears the filter. People come from saved meeting attendees; no contacts access or profile download is needed. Edit a meeting’s people to correct its attendee names.
- **Organize by project:** each project has a distinct color and icon, or your own PNG/JPEG logo. Colorful project headers, badges and meeting cards make related meetings recognizable. Click **All projects** above **Pinned** in the sidebar to clear the selected project or pinned-only view. This works in List, Calendar and People and keeps your current person, date and search filters. AI can assign a supported existing project or create one from the meeting's content; you can edit projects yourself. Add a short project description to help future assignments. Right-click a project to edit it; deleting a project keeps its meetings.
- **Pin important conversations:** click a conversation's pin, or right-click it and choose **Pin Conversation**. Pinned conversations stay at the top of their project, including Unassigned; the selected date/title sort applies within each group. **Pinned** in the sidebar collects pins from every project and supports the usual search and filters. The full library keeps its normal sort order. Pins are saved locally, survive AI refreshes and file renames, and follow a conversation when you move it to another project. Click the pin again to unpin.
- **Edit meeting details:** title, description, project, attendees, tags, context and summary are editable. Display titles do not rename files. Your edits are kept when AI results refresh.
- **Read and listen:** switch between Overview and Transcript, play the linked audio, and reveal the original files in Finder. Each recording has a waveform in its project’s color, with playback progress; click or drag to seek, or use the arrow keys when focused. Waveforms are generated locally in the background when you open a recording and cached while Recordi is running. Decisions and next steps can link to their supporting transcript passages.
- **Delete an unwanted recording:** choose **Delete Recording…** from its **…** menu or right-click its card. Confirm to move the linked audio and transcript to the Mac’s Trash and remove the conversation’s saved details from the library. Files remain recoverable in Trash; summaries, tags and other library edits are removed. Finish active recording or transcription before deleting.

Recordi keeps known file associations when files are renamed. An old renamed transcript may not have enough information to identify its recording safely. Select that transcript and choose **Link Recording…** to select the correct file inside `recordings/`; ambiguous files are not guessed or overwritten.

### Settings and automatic organization

Open **Settings → AI connections**, connect Codex or Claude Desktop, then restart the assistant to ask questions across your meetings. The local connector offers read-only transcript and metadata access, source references and retrieval coverage. No additional API key or runtime is needed. Retrieved text becomes part of the assistant conversation. See [setup, examples and troubleshooting](docs/ai-connections.md).

Open **Settings…** from Recordi's menu, use the library's **Settings** button, or press **Command–,** while the library is active. Add your own OpenAI API key; it is saved for this macOS user in Keychain, not in the project or preferences file. The default model is `gpt-4.1-mini`; the Model setting can be changed to another compatible model available to your API account. API usage is billed separately from a ChatGPT subscription.

Automatic organization is enabled by default once a key is saved. Existing meetings without summaries and newly completed transcripts enter a queue and are processed one at a time. There is no daily meeting limit. You can turn automatic organization off in Settings and generate results manually from a meeting instead.

Each result fills a useful title, short description, summary, tags, project, attendees when supported, decisions and next steps. A supported project can be selected from your existing projects or created with its own color and icon. When the transcript does not establish a project or participant's identity, that field stays unassigned rather than inventing one. Extracted attendees require evidence of participation, such as a self-introduction or speaker label; **People mentioned** are kept separate. This extracts names from the transcript, not voice identification or speaker-by-speaker audio diarization.

All generated meeting details can be edited later, and refreshes preserve your edits. Use **Organize Meeting** or **Refresh AI Details** on an individual meeting. Failures appear on the meeting and can be retried there; they are not retried repeatedly in the background. Changes to a transcript or meeting context mark its summary as outdated. You can also use **Organize Meetings Without Summaries…** in the list's menu to process a filtered selection manually.

Summary requests send the transcript text, meeting details and project names/descriptions to OpenAI. Audio is not sent to OpenAI. Requests use `store: false`; this is not a guarantee of zero retention under OpenAI's [API data controls](https://developers.openai.com/api/docs/guides/your-data). Recording, transcription, searching and manual organization remain local. No key or AI processing is required to use the library.

### Sync transcripts and metadata with Google Drive

Recordi automatically keeps a portable copy of your meeting organization in `~/Documents/Recordi/transcripts/Metadata/`. Titles, descriptions, summaries, projects, attendees, tags, pins, decisions and next steps are saved in `Metadata/library.json`; project logos are saved in `Metadata/Logos/`. Your TXT files stay directly in `transcripts/`. There is no separate backup destination to configure and no extra copy of your audio.

1. Install [Google Drive for desktop](https://www.google.com/drive/download/) and sign in.
2. Open Recordi’s **Settings → Backups → Show Transcripts Folder** to find the folder. Metadata is saved automatically; **Save Now** requests an immediate refresh.
3. In Google Drive’s preferences, add **`~/Documents/Recordi/transcripts`** as a folder from your computer and choose **Sync with Google Drive**. Include its **Metadata** subfolder. [Google’s setup guide](https://support.google.com/drive/answer/10838124?hl=en) explains the desktop app.
4. Wait for Google Drive to finish syncing. Recordi reports when metadata is saved locally; Drive reports when the folder has uploaded.

Metadata updates after completed transcripts, AI organization and your edits. Unchanged metadata is left untouched to avoid needless uploads. The working database stays in Application Support. This export contains no audio, API key, transcription model, process state or live database. Recording lengths and existing summaries remain available when restoring without audio.

This is a portable copy for recovery, not a live shared library or a version-history system. Drive propagates edits and deletions to synced files. Keep a separate historical backup if you need to recover earlier deleted meetings. Audio recordings remain in `recordings/` and need their own backup if you want to preserve them off this Mac.

To restore on a new or empty installation:

1. Install Recordi normally. Download the complete **transcripts** folder from Drive, including **Metadata** and **Metadata/Logos**, and make its files available offline.
2. In **Settings → Backups**, choose **Restore from Folder…** and select that downloaded transcripts folder. Finish recording and processing first.
3. Recordi validates the files, then copies the transcripts and restores their saved organization into an empty library. It does not overwrite or merge an existing library. Existing summaries are restored without new API requests.
4. Enter your OpenAI API key again and enable automatic organization if wanted. Audio is not restored by this folder export.

If the full transcripts folder is already in `~/Documents/Recordi/transcripts` before Recordi first opens an empty library, Recordi reads its metadata before indexing the TXT files. This preserves titles, projects and pins instead of importing them as new, unorganized meetings. Older separate backups made by build 22 remain on disk; the new automatic export does not modify them.

## Easy setup (Apple Silicon)

1. Download **Recordi-Apple-Silicon.zip** from the [latest release](https://github.com/Ben-Keller/recordi/releases/latest).
2. Extract the whole ZIP and open **Start Here.html**.
3. Double-click **Set Up Recordi.command**. A Terminal window displays progress; no commands need to be typed.
4. Choose **Download** for the 1.6 GB model or **Use Existing File** to reuse `ggml-large-v3-turbo.bin` from another Mac. An installed model is reused automatically.
5. On macOS 14.2+, start recording and approve microphone and system-audio-only access. On macOS 13–14.1, configure the Audio Hijack fallback below. Try a short recording with both sources.

The download includes the app and a self-contained Whisper engine. **No Git, Homebrew, developer tools, or signing certificate is needed on the new Mac.** Setup needs internet if the model must be downloaded; optional AI summaries also need internet. To copy the existing model, find it under `~/Library/Application Support/Recordi/models/` on the first Mac. You can place it beside the setup file or select it when prompted.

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
4. Clone the repository. With the GitHub CLI installed (`brew install gh`):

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

While Audio Hijack is open and Meeting Recorder is idle, Recordi also checks that session’s finished-recording list. Misplaced M4A, MP3, FLAC and WAV recordings are moved into Recordi’s recordings folder using Audio Hijack’s own move operation, then picked up for transcription. Playing files, active sessions and existing destination filenames are left untouched. If Audio Hijack is closed, Recordi waits until it is next opened; it does not launch Audio Hijack just to scan.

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

Audio, transcripts and logs are under `~/Documents/Recordi`:

| Folder | Contents |
| --- | --- |
| `recordings/` | Finalized M4A, MP3, FLAC or WAV audio, preserved after transcription |
| `recordings/In Progress/` | Temporary native capture/encoding files; readable interrupted WAVs recover on launch |
| `transcripts/` | Plain-text TXT transcripts |
| `transcripts/Metadata/` | Automatically saved meeting organization and project logos for folder sync |
| `logs/` | Processing and app logs |

You can rename, move, or delete a finished transcript without triggering transcription again: completion is recorded against the unchanged audio file. **Open Latest Transcript** reveals the most recently modified TXT currently in `transcripts/`, including renamed files.

**Open Recordi Folder** opens this folder. The model, queue, completion metadata, generated commands, and local configuration live in `~/Library/Application Support/Recordi/`.

The library database, including its search index and meeting/project details, lives at `~/Library/Application Support/Recordi/Library/library.sqlite`. Project logos are in `Library/Logos/`, and AI preferences are in `Library/preferences.json`. The API key is stored separately in Keychain. Recordi automatically exports portable meeting details and project logos into `transcripts/Metadata/`, so syncing the transcripts folder also saves its organization. The export contains no live database or audio.

Recordings, transcripts, logs, model files, generated commands, signing material, and build output are excluded from Git. The committed audio fixtures are public JFK samples used only for tests. Recordi uploads transcript text and relevant details for requested or enabled AI organization; audio is not uploaded. Automatic organization includes existing unsummarized meetings once a key is saved, unless you turn it off in Settings. It does not configure syncing between Macs. Transcriptions and generated metadata can contain errors.

## Update

For the packaged app:

1. Finish any recording or transcription, then choose **Check for Updates…** from Recordi’s menu, then **Download Update**. Older versions call this **Download Updates…** and open the [latest release](https://github.com/Ben-Keller/recordi/releases/latest).
2. Download **Recordi-Apple-Silicon.zip** and extract the whole ZIP.
3. Double-click **Update Recordi.command**. Keep the window open until **Update verified** appears; Recordi reopens automatically. **Set Up Recordi.command** also detects updates.

Updates check that recording and transcription are idle; an older app without current status reporting must be quit manually first. They replace the app as a complete signed bundle, reuse the verified model (no 1.6 GB download), preserve recordings, transcripts, library metadata/logos/preferences, queue/state, and configured model/Audio Hijack paths, and regenerate local helper scripts. The API key stays in Keychain. The optional Audio Hijack session/routing needs no setup again. On macOS 14.2+, leave **Native Recording with Echo Cancellation** enabled for direct capture; this preference is preserved if you previously changed it. Audio Hijack can remain closed when using native recording. The installer still runs a short public-sample transcription check. No Git, Homebrew, build tools or signing setup is needed on the other Mac.

macOS may still require **Privacy & Security → Open Anyway** for a newly downloaded release because the app is not Apple-notarized. The menu compares your installed build with the latest published release and offers a direct ZIP download. If the check fails, it offers the release page. Installation remains explicit through Update Recordi.command. An older installer refuses to overwrite a newer build.

**Pushing source code alone does not publish an app update.** The maintainer must build, test and attach the ZIP to a GitHub release. The release link supplies the most recently published build; changes in this checkout appear there only after a new ZIP is published.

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

The installer also runs real M4A, MP3, FLAC and WAV transcriptions of the bundled public sample. The standard tests do not start a live microphone recording. `scripts/test-native-capture.sh` is a separate, explicit live capture test requiring macOS audio permission. It plays a short public sample, checks both input streams, reopens devices, and verifies stop/start. It does not establish acoustic echo quality in every room or physical Bluetooth hot-plug behavior. Test output stays in temporary directories or `.build/`.

## Build a download (maintainers)

With CMake, Apple Command Line Tools, and the existing local signing identity on the build Mac:

```bash
./scripts/package.sh
```

This builds pinned whisper.cpp v1.9.4 from checksum-verified official source, statically links its libraries with embedded Metal shaders, signs the helper and app, and creates `.build/download/Recordi-Apple-Silicon.zip` plus `SHA256SUMS.txt` and `Recordi-update.json`. SpeexDSP 1.2.1 resampling, echo cancellation and noise suppression are compiled from the vendored source; the app bundles its BSD license and the Whisper dependency notices. No recordings, transcripts, signing keys, or model are packaged. The archive is uploaded as a GitHub release asset, not a Git source file.

Before publishing, update the version/build in `scripts/build.sh`, commit and push the intended changes, then run:

```bash
./scripts/package.sh
./scripts/test-package.sh
# Publish only after both commands succeed, using the version built above:
gh release create v0.4.1 --target "$(git rev-parse HEAD)" --latest \
  --title "Recordi 0.4.1" --notes-file docs/releases/v0.4.1.md \
  .build/download/Recordi-Apple-Silicon.zip .build/download/SHA256SUMS.txt \
  .build/download/Recordi-update.json
```

Publish all three assets together; the update checker reads `Recordi-update.json` from the latest GitHub release. Keep build numbers increasing across releases. Write the corresponding release notes before publishing. The release target must be the pushed commit used for the build; use a new version/tag for subsequent releases. The package test performs an isolated fresh install and update without Audio Hijack, checks clean app replacement, signatures, custom-path/model reuse and data/state preservation, and runs real MP3/FLAC/WAV transcriptions. Do not upload source archives as the installer. Notarization and automatic installation remain separate from this lightweight update flow.

## Uninstall

Finish recording, disable **Launch at Login** if enabled, quit Recordi, and move `~/Applications/Recordi.app` to the Trash. Your data and model stay in place. If you used the Audio Hijack fallback, remove its Recording Stop automation.

For a source checkout, quit Recordi, then run:

```bash
./uninstall.sh --dry-run
./uninstall.sh
```

Recordings, transcripts, logs, library metadata/logos/preferences, completion records, the model, and the signing identity are kept. Use **Remove Key** in **Settings** before uninstalling if you also want to remove its OpenAI API key from Keychain. If you used the fallback, remove the Recording Stop automation from Audio Hijack manually. Homebrew dependencies are kept.

### Compare audio quality

Choose **Audio Quality Test…** in the menu bar for a guided, separate test. After stopping, compare matched-level cleanup versions and AAC compression in the local listening page. Repeat once with speakers and once with headphones. Test files stay in `Audio Quality Tests/`; delete that session folder after listening. Normal recording settings are unchanged. See [the audio design and test procedure](docs/audio-quality.md#controlled-listening-tests).

### Saved OpenAI key

Recordi keeps the API key in macOS Keychain and reuses it automatically. If an older installation repeatedly asks for the Mac password, open **Settings → Meeting intelligence → Authorize Saved Key** once. Complete the macOS approval there; the key is transferred inside the app to its stable signed credential component. Background summaries never open password dialogs. A locked or unauthorized Keychain pauses the queue until access is restored.

The component and app verify each other's signing identity, and credentials travel only through private process pipes and memory, never command arguments, logs, preferences or backups. Its exact signed binary is reused across ordinary app builds. Updating the credential component itself, changing signing identity, deleting the build cache before rebuilding it, or locking the login Keychain can require authorization again. The previous Keychain item is retained for rollback; **Remove Key** removes both copies. `scripts/test-credentials.sh` verifies access across a changed app signature using a disposable dummy key and rejects unrelated callers.
