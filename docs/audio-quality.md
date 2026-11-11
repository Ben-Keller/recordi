# Audio quality and original recordings

Recordi 0.4.1 captures first and cleans up after stopping. This keeps recoverable temporary originals and moves echo cancellation/noise suppression away from live capture. It does not route audio to a speaker or change the selected input device.

## Why the pipeline changed

The previous converter produced variable-size 16 kHz output buffers, but the mixer placed every output buffer at the rounded timestamp of its **input** buffer. At 48 kHz with 256-sample callbacks, a ten-second deterministic reproduction inserted 624 one-sample gaps and overwrote 624 samples. That introduced distortion even into a clean tone. Continuous output positions fix this; denoising alone cannot fix faulty sample placement.

The new capture path decodes the hardware PCM format, explicitly averages channels with headroom, and uses a persistent Speex resampler with one continuous output cursor per source. It slowly follows timestamp-derived clock drift instead of dropping/repeating samples. A 300 ms alignment window accommodates microphone/tap delivery differences. Idle streams have their resampling tail drained before that window expires. Device changes reset conversion state; missing audio is represented as silence, not fabricated speech. Larger interruptions stop capture and preserve the partial original.

## Capture and finishing

1. Record two aligned channels at 48 kHz into `recordings/In Progress/Sources/<name>/sources.wav`: microphone left, computer right. The PCM WAV header is checkpointed every second. These are lossless unprocessed sources after channel averaging/resampling, not hardware-bit-exact streams.
2. After stopping, process microphone audio in 20 ms frames. Speex echo cancellation uses the computer channel as its reference, with a 200 ms filter tail. Speex’s built-in DC notch handles low-frequency offset; there is no additional stacked high-pass filter. Stationary noise suppression is limited to 6 dB. Residual echo suppression is milder during overlapping speech. Automatic gain control, voice gating and experimental dereverberation are disabled.
3. Compensate the preprocessor’s one-frame latency, flush the final frame, and mix the microphone and untouched computer channel at half gain each. The finished recording has the same sample count as the original.
4. Encode the cleaned PCM once to AAC-LC in an M4A file at 96 kbps with macOS’s built-in encoder. Fully decode it and verify its sample rate, channels and duration before publication. Publish one finished file directly in `recordings/`, then enqueue transcription and remove the temporary source folder. The temporary subfolder is excluded from library/queue scanning.
5. Whisper’s bundled decoder does not read AAC, so the worker decodes M4A locally to a temporary 16 kHz PCM WAV. That file is removed after the transcription attempt, on success or failure. The final M4A is never recompressed or renamed during transcription; its queue identity stays stable. M4A import, playback, waveform display, library scanning, backup and restore are supported alongside MP3, FLAC and WAV.

No cloud service is used for cleanup. The OpenAI API key is unrelated to audio processing.

## Originals and recovery

The finished M4A uses about **43 MB/hour**. Raw capture temporarily uses approximately 691 MB/hour, and the cleaned PCM intermediate uses another 346 MB/hour. Allow roughly 1 GB/hour of temporary free space while finishing. Transcription temporarily adds about 115 MB/hour for its 16 kHz PCM input.

The user’s selected policy is **keep only the cleaned, compressed recording after successful cleanup**. Settings → Audio explains it. Temporary originals and cleanup intermediates are removed only after the published M4A fully decodes, passes its duration check, retains the expected file identity and is queued for transcription. Transcription success does not trigger another lossy encoding pass.

Cleanup writes to a staging file inside the temporary folder and saves a completion receipt before publishing. Startup can finish an interrupted operation without creating a second meeting, including a crash between publication and queueing or removal of temporary files. A receipt tracks file identity, so a renamed finished file can still be found. Any associated temporary original is included when a meeting is deleted through Recordi, with rollback on failure.

Failed cleanup/compression keeps its temporary sources. If finishing fails, check available disk space, then relaunch Recordi to retry. Updating or deleting while cleanup owns its lock is rejected. Old mono recordings in `In Progress/` still use the legacy recovery path. Existing and imported recordings are never automatically recompressed or deleted.

Syncing only `transcripts/` backs up TXT and meeting metadata, **not** audio. Include finished files in `recordings/` separately if you want an audio backup; do not sync the in-progress folder as a finished meeting library.

## What cleanup can and cannot do

Gentle suppression reduces steady fan/hiss without trying to erase every non-voice sound. Keyboard transients, room reverberation, source clipping and a Bluetooth microphone’s reduced call-mode bandwidth cannot reliably be repaired by this filter. Old combined recordings do not contain separate references, so they are not automatically reprocessed. A headset can still change playback quality when macOS activates its microphone; this implementation follows the selected default input.

Automated tests cover conversion continuity across 16/24/44.1/48 kHz and several callback sizes, independent clock drift, channel averaging, unchanged computer audio, exact duration, stationary noise, quiet speech, overlapping voices, original recovery/deletion and cleanup failure protection. The explicit live test exercises both devices, reopening them, stop/start and finalization. Neither synthetic nor single-device live tests establish acoustic quality in every room. Physical Bluetooth switching and a real speakerphone meeting still need listening checks.

## Primary references

- [Apple TN3136: AVAudioConverter sample-rate conversion](https://developer.apple.com/documentation/technotes/tn3136-avaudioconverter-performing-sample-rate-conversions): input and output buffer counts need not match.
- [Speex programming guide](https://www.speex.org/docs/manual/speex-manual/node7.html): align microphone and playback references; independent clocks and excessive filter lengths hurt cancellation.
- [Speex preprocessor API](https://www.speex.org/docs/api/speex-api-reference/speex__preprocess_8h.html): independent controls for noise suppression, residual echo and gain control.
- [Pinned SpeexDSP 1.2.1 source](https://github.com/xiph/speexdsp/tree/SpeexDSP-1.2.1): resampling and preprocessing are vendored unmodified, with the BSD license. Recordi compensates overlap/add latency explicitly.

## Callback isolation (build 28)

Core Audio now calls a small C IOProc directly. It validates buffer shape/timestamps, copies PCM into a preallocated single-producer/single-consumer ring, and updates lock-free counters. It performs no Swift calls, allocation, file operations, DSP, locks, or dispatch to another queue. Memory pages are touched before capture starts. Each device has its own ring; a 5 ms processing timer merges available buffers by host timestamp before conversion and writing. Core Audio owns the input memory, so one bounded copy is necessary.

Each ring has 256 slots, at most 8,192 frames per callback, and a 64 MB allocation limit. Typical 256-frame/48 kHz delivery has about 1.36 seconds of buffering. Oversized/changed formats, missing timestamps and buffer overflow latch an error rather than overwrite unread samples. The app stops and saves the partial recording. Rings remain alive until device IO is stopped/destroyed and queued samples have drained. Route changes drain retired streams before resetting their converters. No claim is made that a bounded buffer can survive an indefinitely blocked disk.

This fixes a workload hazard, not an automatic tonal enhancement: the old block API dispatched synchronously, so conversion and the once-per-second disk checkpoint could delay Core Audio. With identical delivered samples, the new path is intended to produce identical sound. Buffer tests verify exact PCM/timestamp preservation across planar/interleaved formats, wraparound, explicit overflow and a stalled processing consumer. Live evidence records maximum callback time, backlog and faults.

## Controlled listening tests

Use **Audio Quality Test…** from the menu bar. Follow the short guided test and choose **Stop Audio Quality Test**. Tests stop automatically after three minutes. Repeat separately with speakers and headphones, keeping each test's selected input/output unchanged.

A local listening page compares four randomized cleanup versions from the same source: existing cleanup, no processing, echo cancellation only, and noise reduction only. The latter is a headphone candidate, not a speaker-safe replacement. WAV comparisons isolate DSP from encoding. A separate section compares the same normalized current-cleanup PCM losslessly and encoded as AAC 96/160 kbps. Isolated microphone/computer references help identify whether artifacts originate before cleanup. Clicking a version preserves playback position.

Active levels are approximately matched using the loudest fifth of nonempty 20 ms frame energies and a shared peak ceiling, with at most 20 dB of gain. This is not BS.1770/LUFS normalization or a perceptual quality score; pause/noise differences can affect the approximation. The codec section uses identical input PCM/gain for both encodes. Playback volume remains under user control.

These explicit tests are saved under `Recordi/Audio Quality Tests/`, excluded from Git and meeting scanning. They temporarily keep separated sources and listening files, do not run transcription/AI, and never change normal recording settings. Delete the entire session folder when finished. An interrupted test remains there; it does not silently become a meeting. A source can be rendered again to a **new** destination folder with `Recordi --compare-audio /path/sources.wav /path/new-comparison-folder`.

A repeatable public-speech experiment is included in the test suite (60 seconds, simulated 80 ms echo, stationary noise, remote/local/overlapping speech). Set `RECORDI_AUDIO_EXPERIMENT_DIR` to a new directory when running `scripts/test.sh` to retain its audio and JSON metrics. Results measure deviation from a known clean mixture; phase changes count as error even when they may not sound worse. The repeated/shifted JFK sample does not replace listening with two real speakers.

### Initial controlled results (27 October 2026)

The 60-second public-speech fixture produced these results before level matching. Residual measurements compare the output with the known clean microphone-plus-computer mix, including phase changes; they must not be read as listening-quality rankings.

| Variant | Remote-only residual reduction versus untreated | Quiet noise reduction versus untreated |
| --- | ---: | ---: |
| Current cleanup | 28.17 dB | 6.23 dB |
| Echo cancellation only | 22.01 dB | 0.02 dB |
| Noise reduction only | 0.10 dB | 6.21 dB |

During local speech alone, current/AEC-only output differed more from the original waveform than noise-only output (RMS residual approximately 0.00494/0.00500 versus 0.00081). The AEC includes a DC notch, whose phase response contributes to this residual; this does not prove audible degradation. It motivates comparing a lighter headphone path, while keeping echo cancellation for speakers until real recordings establish a better choice.

With identical current-cleanup input and gain, AAC 96 had a −31.10 dB residual relative to the lossless signal and used 796,549 bytes; AAC 160 had a −36.30 dB residual and used 1,284,473 bytes. The higher bitrate reduced sample error by about 5.2 dB at 61% more storage in this fixture. It remains a listening decision whether the difference justifies that cost. File size and measured residual vary with content.

The callback stress test preserved 1,000 buffers through a 180 ms consumer stall. A live default-device test passed route reopening, stop/start, cleanup, and comparison isolation with no ring faults. Observed maximum callback work was 146 µs (microphone) and 89 µs (computer). These are observations from a short run, not latency guarantees. Normal cleanup and AAC bitrate are unchanged while collecting speaker/headphone listening feedback.

## Bluetooth startup (build 30)

Starting a Bluetooth headset microphone can change playback mode and its rate/channel layout. Recordi now installs route observers before microphone activation, then requires at least 600 ms of settling and 400 ms without an input/output route change before creating the system tap. Transient unavailable streams are retried within a three-second bound. It continues to follow the macOS default microphone and never changes the output device, volume or mute settings.

Route identity includes both the device ID and stream format. Duplicate notifications are coalesced and do not reopen unchanged devices. Output sample-rate changes are observed even when the default device ID does not change. Actual microphone replacements settle before system capture is recreated, and stopping cancels pending route work. A persistently unstable route fails explicitly and preserves partial audio rather than reopening indefinitely.

The live test now plays speech across startup, checks that repeated unchanged-route requests do not restart capture, exercises a deliberate route reopen, and verifies stop/start. Digital capture checks cannot establish whether physical Bluetooth playback stayed audible; the user must confirm the headphone output. A short Bluetooth profile-switch pause or quality reduction can still occur when its microphone is activated ([Apple’s explanation](https://support.apple.com/en-ie/102217)); persistent silence is not an expected successful recording state.

### Recording continuity (build 32)

Disk writes and checkpoint synchronization now run on a separate serial writer with a bounded 30-second backlog (about 11.5 MB of Float32 samples). The capture worker does not wait for disk flushes; stop drains the writer asynchronously. Sustained backlog exhaustion or a write error triggers an immediate automatic-stop alert and preserves the saved original.

Device rings hold 512 callbacks. Overflow counts dropped input frames without latching a permanent fault or overwriting unread audio. Subsequent callbacks resume as space becomes available. Timeline recovery keeps host-time placement, represents missing samples with silence, and discards late samples already passed by the other stream. Forward interruptions up to 30 seconds are tolerated; larger clock discontinuities remain explicit failures. Interruptions reset the silence countdown and are reported. Format errors and invalid timestamps remain fatal.

Storage monitoring reserves 256 MiB plus estimated mono cleanup/AAC space, checks every five seconds, and warns before a critical stop. Cleanup independently verifies capacity and retains the source if insufficient. Automatic-stop alerts are independent of notification settings and do not wait for cleanup. Crash/OS termination cannot show an in-process alert immediately; a session marker reports interruption on relaunch.

### Multichannel microphone arrays (build 33)

A MacBook Air microphone reported a valid 48 kHz, three-channel, interleaved Float32 format (12 bytes/frame). AVAudioFormat’s stream-description-only and channel-count-only initializers reject more than two channels. Capture formats now supply an explicit discrete-in-order layout for microphone arrays and multichannel device routes; the resampler carries that layout into its planar Float32 conversion, then averages all channels as before. Mono/stereo behavior is unchanged. The regression covers interleaved and planar three-channel formats, callback round trips, and each microphone channel reaching the mono recording; existing mono/stereo tests remain in place.
