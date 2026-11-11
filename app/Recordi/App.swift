import AppKit
import UserNotifications
import ServiceManagement
import UniformTypeIdentifiers
import AVFoundation
import RecordiCore

final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate, UNUserNotificationCenterDelegate {
    let paths: Paths
    let store: JobStore
    let native = NativeRecorder()
    var useNative = UserDefaults.standard.object(forKey: "UseNativeRecording") as? Bool ?? ProcessInfo.processInfo.isOperatingSystemAtLeast(OperatingSystemVersion(majorVersion: 14, minorVersion: 2, patchVersion: 0))
    let bridge: AudioHijackBridge
    var appLock: FileLock?
    var statusItem: NSStatusItem!
    var menu = NSMenu()
    var capture = CaptureState()
    var elapsedBase: (Double, Date)?
    var timer: Timer?
    var recordingHealth = RecordingHealth()
    var recordingWarning: String?
    var setupWarning: String?
    var storageWarning: String?
    var checkBusy = false
    var lastConfirmedRunning = false
    var healthSessionStart: Date?
    var sleepActivity: NSObjectProtocol?
    var healthNoticeDates: [String: Date] = [:]
    let recordingEventQueue = DispatchQueue(label: "Recordi.recording-events", qos: .utility)
    var pendingAutomaticStop: String?
    var automaticStopMessage: String?
    var stopAlertPanel: NSPanel?
    var requestedSilenceStop = false
    var levelBusy = false
    var audioLevel: (db: Double, written: Date)?
    var tick = 0
    var worker: Process?
    var workerOutput: FileHandle?
    var silenceCheckBusy = false
    var silenceSuppressedUntil = Date.distantPast
    var autoStopSilence = UserDefaults.standard.object(forKey: "AutoStopSilence") as? Bool ?? true
    var checkingUpdates = false
    var importing = false
    var scanBusy = false
    let scanner = RecoveryScanner()
    let scannerQueue = DispatchQueue(label: "Recordi.recovery", qos: .utility)
    var jobs: [Job] = []
    var notified: [String: String] = [:]
    var latest: URL?
    var latestRefreshBusy = false
    var runtimeError: String?
    var panel: NSWindow?
    var diagnosticsText: NSTextField?
    var libraryModel: LibraryModel?
    var libraryWindow: MeetingLibraryWindowController?
    var quitting = false
    var recoveringNative = true
    var audioComparisonFolder: URL?
    var canStartAudioQualityTest: Bool {
        useNative && !quitting && !recoveringNative && !capture.busy && capture.running == false && !deletingRecording
    }
    init(paths: Paths) {
        self.paths = paths; store = JobStore(paths)
        bridge = AudioHijackBridge(paths: paths, executable: paths.executable.path)
        super.init()
    }
    func applicationDidFinishLaunching(_ notification: Notification) {
        do { try paths.create(); appLock = try FileLock(paths.state.appendingPathComponent("app.lock")) }
        catch { NSApp.terminate(nil); return }
        let launched = Date()
        DispatchQueue.global(qos: .utility).async {
            defer { DispatchQueue.main.async { self.recoveringNative = false; self.render() } }
            do {
                let count = try NativeRecovery.recover(self.paths, before: launched)
                if count > 0 { DispatchQueue.main.async { self.healthNotice("Recovered \(count) interrupted native recording(s). Transcription is queued.") } }
            } catch { DispatchQueue.main.async { self.runtimeError = "Recording recovery: " + error.localizedDescription } }
        }
        NSApp.setActivationPolicy(.regular)
        installApplicationMenu()
        libraryModel = LibraryModel(paths: paths)
        libraryModel?.canScan = { [weak self] in
            guard let self else { return false }
            return !self.native.running && !self.recoveringNative && !self.capture.busy && self.capture.running == false
        }
        libraryModel?.canDeleteRecording = { [weak self] in
            guard let self else { return false }
            return !self.quitting && !self.native.running && !self.recoveringNative && !self.capture.busy && self.capture.running == false
                && !self.importing && !self.scanBusy && !self.deletingRecording
        }
        libraryModel?.backups.canRestore = { [weak self] in
            guard let self else { return false }
            return !self.quitting && !self.native.running && !self.recoveringNative && !self.capture.busy && self.capture.running == false
                && !self.importing && !self.scanBusy && self.worker == nil && !self.deletingRecording
                && self.libraryModel?.refreshing == false && self.libraryModel?.summaryBusy == false
                && !self.jobs.contains(where: { ["pending", "processing"].contains($0.status) })
        }
        libraryModel?.onTranscribe = { [weak self] in self?.transcribeRecording() }
        let rememberPosition = ProcessInfo.processInfo.environment["RECORDI_SMOKE_TEST"] != "1"
        let positionKey = "NSStatusItem Preferred Position Recordi"
        // Seed only once; preserve subsequent Command-drag placement chosen by the user.
        // An unnamed item defaults to the left edge, which can be behind a MacBook notch.
        if rememberPosition && UserDefaults.standard.object(forKey: positionKey) == nil {
            UserDefaults.standard.set(150, forKey: positionKey)
        }
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        if rememberPosition { statusItem.autosaveName = "Recordi" }
        statusItem.isVisible = true
        menu.delegate = self; statusItem.menu = menu
        UNUserNotificationCenter.current().delegate = self
        if ProcessInfo.processInfo.environment["RECORDI_SMOKE_TEST"] != "1" {
            UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { _, _ in }
        }
        native.onFailure = { [weak self] message in
            guard let self else { return }
            self.runtimeError = message
            if ProcessInfo.processInfo.environment["RECORDI_NATIVE_SMOKE"] != "1", self.native.running { self.automaticStop(message) }
            self.healthNotice(message)
        }
        native.onInterruption = { [weak self] message in
            guard let self else { return }
            self.silenceSuppressedUntil = Date().addingTimeInterval(300)
            self.recordingEvent("AUDIO GAP", message)
            if self.native.running { self.healthNotice(message) }
        }
        if let saved = try? readJSON([String: String].self, paths.state.appendingPathComponent("recording-alert.json")) {
            automaticStopMessage = saved["reason"]; revealRecordingAlert()
        }
        if fm.fileExists(atPath: paths.state.appendingPathComponent("active-recording.json").path) {
            showRecordingAlert("Recordi closed unexpectedly during the previous recording. Any recoverable audio is being restored.")
            try? fm.removeItem(at: paths.state.appendingPathComponent("active-recording.json"))
        }
        notified = (try? readJSON([String: String].self, paths.state.appendingPathComponent("notified.json"))) ?? [:]
        NSWorkspace.shared.notificationCenter.addObserver(self, selector: #selector(woke), name: NSWorkspace.didWakeNotification, object: nil)
        refreshJobs(); auditRecordingSetup(); query("status"); render()
        DispatchQueue.main.asyncAfter(deadline: .now() + 2) {
            guard let button = self.statusItem.button else { return }
            let details: [String: String] = [
                "visible": String(self.statusItem.isVisible),
                "windowVisible": String(button.window?.isVisible ?? false),
                "windowFrame": button.window.map { NSStringFromRect($0.frame) } ?? "none",
                "buttonFrame": NSStringFromRect(button.frame),
                "imageValid": String(button.image?.isValid ?? false),
                "screenFrame": button.window?.screen.map { NSStringFromRect($0.frame) } ?? "none"
            ]
            try? atomic(details, to: self.paths.state.appendingPathComponent("menu-status.json"))
        }
        timer = Timer(timeInterval: 1, repeats: true) { [weak self] _ in self?.pulse() }
        RunLoop.main.add(timer!, forMode: .common) // Keep the meter updating while the menu is open.
        if ProcessInfo.processInfo.environment["RECORDI_LIBRARY_SMOKE"] == "1" {
            timer?.invalidate()
            runLibrarySmoke()
            return
        }
        if ProcessInfo.processInfo.environment["RECORDI_OPEN_LIBRARY"] == "1" {
            DispatchQueue.main.async { self.openLibrary() }
        }
        if ProcessInfo.processInfo.environment["RECORDI_NATIVE_SMOKE"] == "1" {
            Task { @MainActor in
                do {
                    try await native.start(paths: paths)
                    try await Task.sleep(nanoseconds: 3_000_000_000)
                    let beforeNoOp = native.testEvidence
                    try await native.refreshDefaultDevices(force: false)
                    try await native.refreshDefaultDevices(force: false)
                    guard native.testEvidence["micStarts"] == beforeNoOp["micStarts"], native.testEvidence["tapStarts"] == beforeNoOp["tapStarts"] else { throw RecordiError("Duplicate route events reopened unchanged audio devices.") }
                    try await native.refreshDefaultDevices() // Exercise the same teardown/reopen path as a device switch.
                    try await Task.sleep(nanoseconds: 8_000_000_000)
                    let snapshot = native.snapshot
                    guard snapshot.warning == nil, Date().timeIntervalSince(snapshot.written) < 2 else { throw RecordiError(snapshot.warning ?? "Live audio stopped arriving.") }
                    let file = try await native.stop()
                    guard let file, let audio = try? AVAudioFile(forReading: file), audio.length >= 480000 else { throw RecordiError("Native test captured less than ten seconds of audio.") }
                    let cleaned = try await Task.detached { try NativeArchive.finish(file, paths: self.paths) }.value
                    let cleanedAudio = try AVAudioFile(forReading: cleaned)
                    guard cleanedAudio.processingFormat.sampleRate == 48000, cleanedAudio.processingFormat.channelCount == 1 else { throw RecordiError("Cleanup produced an invalid audio format.") }
                    var evidence = native.testEvidence
                    evidence["unchangedRoutesIgnored"] = "passed"
                    evidence["cleanup"] = "passed"; evidence["cleanedFile"] = cleaned.path
                    guard Int(evidence["microphoneBuffers"] ?? "0") ?? 0 > 0, Int(evidence["systemBuffers"] ?? "0") ?? 0 > 0 else { throw RecordiError("Live test did not receive both microphone and system-audio buffers.") }
                    evidence.merge(["success": "true", "file": file.path, "frames": String(audio.length), "warning": snapshot.warning ?? "none", "routeReopen": "passed"]) { _, new in new }
                    try await native.start(paths: paths)
                    try await Task.sleep(nanoseconds: 2_000_000_000)
                    let repeated = try await native.stop()
                    guard let repeated, let repeatedAudio = try? AVAudioFile(forReading: repeated), repeatedAudio.length > 48000 else { throw RecordiError("Restart test captured no readable audio.") }
                    _ = try await Task.detached { try NativeArchive.finish(repeated, paths: self.paths) }.value
                    evidence["temporarySourcesRemoved"] = String(!fm.fileExists(atPath: file.path) && !fm.fileExists(atPath: repeated.path))
                    evidence["stopStart"] = "passed"
                    let jobsBefore = try store.jobs().count
                    let comparison = try AudioComparison.createFolder(paths: paths)
                    audioComparisonFolder = comparison
                    try await native.start(paths: paths, comparisonFolder: comparison)
                    try await Task.sleep(nanoseconds: 2_000_000_000)
                    guard let testSource = try await native.stop() else { throw RecordiError("Audio test captured nothing.") }
                    try await finishNative(testSource)
                    acceptNative()
                    guard audioComparisonFolder == nil, try store.jobs().count == jobsBefore,
                          fm.fileExists(atPath: comparison.appendingPathComponent("sources.wav").path),
                          fm.fileExists(atPath: comparison.appendingPathComponent("Comparison/Listen.html").path) else {
                        throw RecordiError("Audio comparison did not remain isolated from meetings.")
                    }
                    evidence["comparisonIsolated"] = "passed"
                    try atomic(evidence, to: paths.state.appendingPathComponent("native-smoke.json"))
                } catch {
                    _ = try? await native.stop()
                    try? atomic(["success": "false", "error": error.localizedDescription], to: paths.state.appendingPathComponent("native-smoke.json"))
                }
                self.quit()
            }
        }
        // A noninteractive launch smoke test uses the real AppKit lifecycle/menu and exits cleanly.
        if ProcessInfo.processInfo.environment["RECORDI_SMOKE_TEST"] == "1" {
            DispatchQueue.main.asyncAfter(deadline: .now() + 2) {
                let menuTitles = self.menu.items.map(\.title)
                try? atomic(menuTitles, to: self.paths.state.appendingPathComponent("launch-smoke.json"))
                self.diagnostics()
                try? atomic(["windowCreated": self.panel != nil, "textMatches": self.diagnosticsText?.stringValue == self.diagnosticSummary()], to: self.paths.state.appendingPathComponent("diagnostics-smoke.json"))
                self.closePanel()
                // Exercise the real persistent alert while a status request is busy.
                self.capture.accept(SessionReply(id: "smoke", running: true, runTime: 60))
                _ = self.capture.begin("status")
                self.automaticStop("Simulated storage interruption")
                self.render()
                self.recordingEventQueue.sync {} // Test only: wait for persisted alert.
                try? atomic([
                    "panelVisible": self.stopAlertPanel?.isVisible == true,
                    "pendingStopRetained": self.pendingAutomaticStop != nil,
                    "menuAlert": self.menu.items.contains { $0.title == "Recording stopped — Show Alert" },
                    "persisted": fm.fileExists(atPath: self.paths.state.appendingPathComponent("recording-alert.json").path)
                ], to: self.paths.state.appendingPathComponent("automatic-stop-smoke.json"))
                self.acknowledgeRecordingAlert(); self.pendingAutomaticStop = nil
                self.capture.accept(SessionReply(id: "smoke", running: false))
                // Regression: a scan due on the same tick as status must see the last confirmed idle state.
                // Seed one stable observation of the isolated test fixture, then exercise the real pulse().
                self.timer?.invalidate()
                do { try self.scanner.scan(paths: self.paths, confirmedIdle: true, now: Date().addingTimeInterval(-20)) }
                catch { self.runtimeError = error.localizedDescription }
                self.capture.accept(SessionReply(id: "smoke", running: false, runTime: 0))
                // Simulate slow post-recording cleanup without recording the microphone.
                self.capture.accept(SessionReply(id: "smoke", running: true, runTime: 60))
                self.elapsedBase = (60, Date().addingTimeInterval(-20))
                self.lastConfirmedRunning = true
                _ = self.capture.begin("stop")
                self.showNativeFinishing()
                self.tick = 4; self.pulse() // A status tick must not restart the timer.
                try? atomic([
                    "timerClosed": self.elapsedBase == nil && self.statusItem.button?.title == "" && self.statusItem.length == NSStatusItem.squareLength,
                    "captureStopped": self.capture.running == false && !self.lastConfirmedRunning,
                    "cleanupStillBusy": self.capture.busy && self.menu.items.contains { $0.title == "Cleaning up recording…" && !$0.isEnabled },
                    "noRecordingLabel": !self.menu.items.contains { $0.title.hasPrefix("Recording: ") },
                    "noStaleWarning": self.recordingWarning == nil
                ], to: self.paths.state.appendingPathComponent("cleanup-timer-smoke.json"))
                self.acceptNative()
                self.tick = 14
                self.pulse()
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
                    let recovered = (try? self.store.jobs().contains { $0.source.basename == "Recovery fixture" }) ?? false
                    try? atomic(["recoveredOnStatusTick": recovered], to: self.paths.state.appendingPathComponent("recovery-smoke.json"))
                    self.quit()
                }
            }
        }
    }
    @objc func woke() {
        elapsedBase = nil; audioLevel = nil; recordingHealth.reset()
        silenceSuppressedUntil = Date().addingTimeInterval(300)
        if lastConfirmedRunning { healthNotice("Mac woke during a recording. Checking that audio capture resumed.") }
        query("status")
    }
    func pulse() {
        guard !quitting else { return }
        tick += 1
        if pendingAutomaticStop != nil, !capture.busy, capture.running == true { query("stop") }
        if tick % 5 == 0 { auditRecordingSetup() }
        if audioComparisonFolder != nil, let started = native.started, Date().timeIntervalSince(started) >= AudioComparison.maximumSeconds, !capture.busy {
            automaticStop("The audio quality test reached its three-minute limit.")
        }
        if tick % 2 == 0 { refreshJobs(); startWorker() }
        if tick % 15 == 0 { recover(); auditRecordingSetup(); checkForSilence(); libraryModel?.refresh() }
        // Scan before starting a status request: query() marks capture busy synchronously.
        // The old order made every 15-second scan skip, since status also runs every 5 seconds.
        if tick % (capture.error == nil ? 5 : 30) == 0 { query("status") }
        refreshLevel()
        if lastConfirmedRunning, elapsedBase == nil || Date().timeIntervalSince(elapsedBase!.1) > 15 {
            recordingWarning = "Cannot confirm recording status. Check Diagnostics."
            healthNotice(recordingWarning!)
        }
        render()
    }
    @objc func toggleSilenceStop() {
        autoStopSilence.toggle()
        UserDefaults.standard.set(autoStopSilence, forKey: "AutoStopSilence")
        // Enabling it during a recording starts a fresh five-minute grace period.
        silenceSuppressedUntil = Date().addingTimeInterval(300)
        render()
    }
    var healthWarning: String? { recordingWarning ?? storageWarning ?? setupWarning }
    func healthNotice(_ message: String) {
        guard Date().timeIntervalSince(healthNoticeDates[message] ?? .distantPast) > 300 else { return }
        healthNoticeDates[message] = Date()
        let content = UNMutableNotificationContent()
        content.title = "Recordi recording check"; content.body = message; content.sound = .default
        UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: "recordi-capture-health", content: content, trigger: nil))
        let url = paths.logs.appendingPathComponent("Capture.log")
        var data = (try? Data(contentsOf: url)) ?? Data()
        if data.count > 128 * 1024 { data = data.suffix(64 * 1024) }
        data.append(Data((ISO8601DateFormatter().string(from: Date()) + " " + message + "\n").utf8))
        try? data.write(to: url, options: .atomic)
    }
    func auditRecordingSetup() {
        if useNative { setupWarning = nil }
        guard !checkBusy else { return }; checkBusy = true
        let started = native.started
        DispatchQueue.global(qos: .utility).async {
            let setup = self.useNative ? nil : RecordingChecks.sessionWarning(self.paths)
            var storage: String?, stop: String?
            do {
                let available = try RecordingStorage.available(at: self.paths.audio)
                if let started {
                    let seconds = Date().timeIntervalSince(started)
                    storage = RecordingStorage.warning(available: available, seconds: seconds)
                    if RecordingStorage.mustStop(available: available, seconds: seconds) {
                        stop = "Disk space is critically low. Recording stopped to reserve room to save and clean up the audio. Free disk space before recording again."
                    }
                } else { try RecordingChecks.checkStorage(self.paths) }
            } catch { storage = error.localizedDescription }
            DispatchQueue.main.async {
                self.checkBusy = false
                guard self.native.started == started else { return } // Discard stale checks.
                self.setupWarning = setup; self.storageWarning = storage
                if let stop, self.native.running { self.automaticStop(stop) }
                else if self.capture.running == true, let warning = self.healthWarning { self.healthNotice(warning) }
                self.render()
            }
        }
    }
    var currentLevel: Double? {
        guard capture.running == true, let (_, observed) = elapsedBase,
              Date().timeIntervalSince(observed) < 12,
              let level = audioLevel, Date().timeIntervalSince(level.written) < 8 else { return nil }
        return level.db
    }
    func refreshLevel() {
        if useNative {
            guard native.running else { audioLevel = nil; return }
            let snapshot = native.snapshot
            audioLevel = (snapshot.level, snapshot.written); recordingWarning = snapshot.warning
            if let warning = recordingWarning { healthNotice(warning) }
            return
        }
        guard capture.running == true, let (runtime, observed) = elapsedBase,
              Date().timeIntervalSince(observed) < 12 else { audioLevel = nil; return }
        guard !levelBusy else { return }
        levelBusy = true
        let started = observed.addingTimeInterval(-runtime)
        DispatchQueue.global(qos: .utility).async {
            let result: (file: URL, size: Int64, written: Date, db: Double?)? = {
                guard let files = try? fm.contentsOfDirectory(at: self.paths.audio,
                    includingPropertiesForKeys: [.creationDateKey, .contentModificationDateKey]) else { return nil }
                let candidates = files.compactMap { url -> (URL, Date)? in
                    guard ["mp3", "flac", "wav", "m4a"].contains(url.pathExtension.lowercased()),
                          let attrs = try? url.resourceValues(forKeys: [.creationDateKey, .contentModificationDateKey]),
                          let created = attrs.creationDate, let modified = attrs.contentModificationDate,
                          created >= started.addingTimeInterval(-5), Date().timeIntervalSince(modified) < 8 else { return nil }
                    return (url, modified)
                }
                guard candidates.count == 1, let (file, written) = candidates.first,
                      let attrs = try? fm.attributesOfItem(atPath: file.path), let size = attrs[.size] as? NSNumber else { return nil }
                return (file, size.int64Value, written, try? RecordingLevel.decibels(file))
            }()
            DispatchQueue.main.async {
                self.levelBusy = false
                guard !self.quitting, self.capture.running == true, let (runtime, observed) = self.elapsedBase,
                      abs(observed.addingTimeInterval(-runtime).timeIntervalSince(started)) < 2 else { self.audioLevel = nil; return }
                if let result, let db = result.db { self.audioLevel = (db, result.written) } else { self.audioLevel = nil }
                self.recordingWarning = self.recordingHealth.observe(path: result?.file.path, size: result?.size, readable: result?.db != nil)
                if let warning = self.healthWarning { self.healthNotice(warning) }
                self.render()
            }
        }
    }
    func checkForSilence() {
        if useNative {
            let snapshot = native.snapshot
            if autoStopSilence, native.running, !capture.busy, healthWarning == nil,
               snapshot.quiet >= 300, Date().timeIntervalSince(snapshot.written) < 3, Date() >= silenceSuppressedUntil {
                requestedSilenceStop = true; automaticStop("Five minutes of silence were detected. Your saved audio will be transcribed.")
            }
            return
        }
        guard autoStopSilence, healthWarning == nil, currentLevel != nil, !silenceCheckBusy, !capture.busy, capture.running == true,
              let (runtime, observed) = elapsedBase, runtime >= 301,
              Date().timeIntervalSince(observed) < 12, Date() >= silenceSuppressedUntil else { return }
        let started = observed.addingTimeInterval(-runtime)
        let checkStarted = Date()
        silenceCheckBusy = true
        DispatchQueue.global(qos: .utility).async {
            let result: URL? = {
                guard let files = try? fm.contentsOfDirectory(at: self.paths.audio, includingPropertiesForKeys: [.creationDateKey, .contentModificationDateKey]) else { return nil }
                let candidates = files.filter { url in
                    guard ["mp3", "flac", "wav", "m4a"].contains(url.pathExtension.lowercased()),
                          let attrs = try? url.resourceValues(forKeys: [.creationDateKey, .contentModificationDateKey]),
                          let created = attrs.creationDate, let modified = attrs.contentModificationDate else { return false }
                    return abs(created.timeIntervalSince(started)) < 5 && Date().timeIntervalSince(modified) < 15
                }
                // Ambiguous source, paused/stalled writes, or decode errors: keep recording.
                guard candidates.count == 1, let file = candidates.first,
                      (try? SilenceGuard.isSilentTail(file)) == true else { return nil }
                return file
            }()
            DispatchQueue.main.async {
                self.silenceCheckBusy = false
                guard result != nil, Date().timeIntervalSince(checkStarted) < 5, self.autoStopSilence, !self.quitting, !self.capture.busy,
                      self.capture.running == true, let (nowRuntime, nowObserved) = self.elapsedBase,
                      Date().timeIntervalSince(nowObserved) < 12,
                      abs(nowObserved.addingTimeInterval(-nowRuntime).timeIntervalSince(started)) < 2,
                      Date() >= self.silenceSuppressedUntil else { return }
                guard self.healthWarning == nil else { return }
                self.requestedSilenceStop = true
                self.automaticStop("Five minutes of silence were detected. Your saved audio will be transcribed.")
            }
        }
    }
    func query(_ action: String) {
        guard action != "start" || !deletingRecording else { return }
        if useNative { queryNative(action); return }
        guard !quitting, !recoveringNative || action == "status", capture.begin(action) else { return }
        render()
        DispatchQueue.global(qos: .utility).async {
            let result = Result { () -> SessionReply in
                let config = try Configuration.load(self.paths)
                guard let ah = config.audioHijack else { throw RecordiError("Audio Hijack is not configured. Rerun install.sh.") }
                if action == "start" { try RecordingChecks.checkStorage(self.paths) }
                var reply = try self.bridge.perform(action, audioHijack: ah)
                if action != "status" {
                    let wanted = action == "start"
                    let deadline = Date().addingTimeInterval(3)
                    while reply.running != wanted && Date() < deadline {
                        Thread.sleep(forTimeInterval: 0.15)
                        reply = try self.bridge.perform("status", audioHijack: ah)
                    }
                    guard reply.running == wanted else {
                        throw RecordiError("Audio Hijack did not reach the requested state. Checking again before allowing another command.")
                    }
                }
                return reply
            }
            DispatchQueue.main.async {
                switch result {
                case .success(let reply):
                    let wasRunning = self.lastConfirmedRunning
                    self.capture.accept(reply)
                    self.elapsedBase = reply.running == true ? reply.runTime.map { ($0, Date()) } : nil
                    self.lastConfirmedRunning = reply.running == true
                    if reply.running == true {
                        let started = reply.runTime.map { Date().addingTimeInterval(-$0) }
                        if !wasRunning || (started != nil && self.healthSessionStart != nil && abs(started!.timeIntervalSince(self.healthSessionStart!)) > 5) {
                            self.recordingHealth.reset(); self.recordingWarning = nil; self.audioLevel = nil
                            self.healthNoticeDates.removeAll(); self.healthSessionStart = started
                        }
                        if self.sleepActivity == nil {
                            self.sleepActivity = ProcessInfo.processInfo.beginActivity(options: [.idleSystemSleepDisabled], reason: "Recordi is recording audio")
                        }
                    } else {
                        if let activity = self.sleepActivity { ProcessInfo.processInfo.endActivity(activity); self.sleepActivity = nil }
                        self.recordingHealth.reset(); self.recordingWarning = nil; self.audioLevel = nil; self.healthSessionStart = nil
                        if wasRunning && action == "status" { self.showRecordingAlert("Recording stopped outside Recordi. Check Audio Hijack before restarting.") }
                        if action == "stop" && self.requestedSilenceStop { self.healthNotice("Recording stopped after five minutes of silence. Your saved audio will be transcribed.") }
                    }
                    if action == "stop" { self.requestedSilenceStop = false }
                case .failure(let error):
                    self.capture.fail(error.localizedDescription); self.elapsedBase = nil
                    if action != "status" || self.lastConfirmedRunning { self.healthNotice(error.localizedDescription) }
                    if action == "stop" { self.requestedSilenceStop = false }
                }
                self.render()
            }
        }
    }
    @objc func toggleNative() {
        guard !capture.busy, capture.running != true else { return }
        useNative.toggle(); UserDefaults.standard.set(useNative, forKey: "UseNativeRecording")
        capture = CaptureState(); audioLevel = nil; recordingWarning = nil; setupWarning = nil
        lastConfirmedRunning = false; elapsedBase = nil
        auditRecordingSetup(); query("status")
    }
    func queryNative(_ action: String) {
        guard !quitting, !recoveringNative || action == "status", capture.begin(action) else { return }
        if action == "status" {
            if lastConfirmedRunning && !native.running && pendingAutomaticStop == nil { showRecordingAlert("The audio recorder stopped unexpectedly. Check Diagnostics before restarting.") }
            acceptNative(); return
        }
        render()
        Task { @MainActor in
            do {
                if action == "start" {
                    pendingAutomaticStop = nil
                    try await native.start(paths: paths, comparisonFolder: audioComparisonFolder)
                    recordingEvent("START", "Native recording started")
                    try? atomic(["started": ISO8601DateFormatter().string(from: Date())], to: paths.state.appendingPathComponent("active-recording.json"))
                    silenceSuppressedUntil = Date().addingTimeInterval(300)
                    runtimeError = nil
                    if let warning = native.snapshot.warning {
                        showRecordingAlert(warning)
                        showNativeFinishing()
                        if let file = try await native.stop() { try await finishNative(file) }
                        throw RecordiError(warning)
                    }
                } else {
                    recordingEvent("STOP REQUEST", pendingAutomaticStop ?? "User requested stop")
                    showNativeFinishing()
                    if let file = try await native.stop() {
                        recordingEvent("CAPTURE CLOSED", "\(file.deletingLastPathComponent().lastPathComponent) \(native.testEvidence)")
                        try await finishNative(file)
                    }
                }
                if !native.running {
                    audioComparisonFolder = nil; pendingAutomaticStop = nil
                    try? fm.removeItem(at: paths.state.appendingPathComponent("active-recording.json"))
                }
                requestedSilenceStop = false; acceptNative(); refreshJobs(); startWorker()
            } catch {
                if !native.running {
                    audioComparisonFolder = nil; pendingAutomaticStop = nil
                    try? fm.removeItem(at: paths.state.appendingPathComponent("active-recording.json"))
                }
                recordingEvent("RECORDING ERROR", error.localizedDescription)
                requestedSilenceStop = false; runtimeError = error.localizedDescription
                healthNotice(error.localizedDescription); acceptNative(); diagnostics()
            }
        }
    }
    func acceptNative() {
        let running = native.running
        capture.accept(SessionReply(id: "native", running: running, runTime: native.started.map { Date().timeIntervalSince($0) } ?? 0))
        elapsedBase = native.started.map { (Date().timeIntervalSince($0), Date()) }
        lastConfirmedRunning = running
        if running && sleepActivity == nil { sleepActivity = ProcessInfo.processInfo.beginActivity(options: [.idleSystemSleepDisabled], reason: "Recordi is recording audio") }
        if !running {
            audioLevel = nil; recordingWarning = nil
            if let activity = sleepActivity { ProcessInfo.processInfo.endActivity(activity); sleepActivity = nil }
        }
        render()
    }
    func showNativeFinishing() {
        capture.beginFinishing()
        elapsedBase = nil; lastConfirmedRunning = false
        audioLevel = nil; recordingWarning = nil
        render()
    }
    func finishNative(_ file: URL) async throws {
        // Stop the timer before yielding to cleanup. Keep busy until finalization
        // succeeds or fails, so starting another recording or updating remains blocked.
        showNativeFinishing()
        if let folder = audioComparisonFolder {
            defer { audioComparisonFolder = nil }
            let evidence = native.testEvidence
            let page = try await Task.detached(priority: .utility) {
                try AudioComparison.render(source: file, folder: folder.appendingPathComponent("Comparison"), evidence: evidence)
            }.value
            if !quitting && ProcessInfo.processInfo.environment["RECORDI_NATIVE_SMOKE"] != "1" { NSWorkspace.shared.open(page) }
            return
        }
        let paths = self.paths
        try await Task.detached(priority: .utility) {
            let lock = try FileLock(paths.state.appendingPathComponent("cleanup.lock"), wait: true)
            defer { withExtendedLifetime(lock) {} }
            try NativeArchive.finish(file, paths: paths)
        }.value
    }
    func refreshJobs() {
        do {
            jobs = try store.jobs()
            refreshLatest()
            var notificationsChanged = false
            var transcriptCompleted = false
            for job in jobs where job.status == "complete" || job.status == "failed" {
                let key = "\(job.status)-\(job.attempts)"
                if notified[job.source.id] != key {
                    let content = UNMutableNotificationContent()
                    content.title = job.status == "complete" ? "Meeting transcript ready" : "Meeting transcription failed"
                    content.body = job.source.basename
                    if job.status == "complete" { content.userInfo = ["path": paths.transcripts.appendingPathComponent(job.source.basename + ".txt").path] }
                    UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: job.source.id + key, content: content, trigger: nil))
                    notified[job.source.id] = key
                    notificationsChanged = true
                    transcriptCompleted = transcriptCompleted || job.status == "complete"
                }
            }
            if notificationsChanged { try atomic(notified, to: paths.state.appendingPathComponent("notified.json")) }
            if transcriptCompleted { libraryModel?.refresh() }
        } catch { runtimeError = error.localizedDescription }
    }
    func refreshLatest() {
        guard !latestRefreshBusy else { return }
        latestRefreshBusy = true
        DispatchQueue.global(qos: .utility).async {
            let transcript = self.store.latest()
            DispatchQueue.main.async {
                self.latest = transcript
                self.latestRefreshBusy = false
            }
        }
    }
    func startWorker() {
        guard worker == nil, jobs.contains(where: { ["pending", "processing"].contains($0.status) }), !quitting, !deletingRecording else { return }
        let process = Process(); process.executableURL = paths.executable; process.arguments = ["--work-one"]
        do {
            let log = paths.logs.appendingPathComponent("Recordi.log")
            if !fm.fileExists(atPath: log.path) { fm.createFile(atPath: log.path, contents: nil) }
            let handle = try FileHandle(forWritingTo: log); try handle.seekToEnd(); workerOutput = handle
            process.standardInput = FileHandle.nullDevice; process.standardOutput = handle; process.standardError = handle
            process.terminationHandler = { [weak self] _ in DispatchQueue.main.async {
                guard let self else { return }; self.worker = nil; try? self.workerOutput?.close(); self.workerOutput = nil
                self.refreshJobs(); self.libraryModel?.refresh(); self.render()
            } }
            try process.run(); worker = process
        } catch { runtimeError = error.localizedDescription }
    }
    func recover() {
        guard !scanBusy, !deletingRecording else { return }
        scanBusy = true
        let idle = capture.running == false && !capture.busy
        scannerQueue.async {
            let result = Result { try self.scanner.scan(paths: self.paths, confirmedIdle: idle) }
            DispatchQueue.main.async {
                self.scanBusy = false
                if case .failure(let error) = result { self.runtimeError = error.localizedDescription }
            }
        }
    }
    var elapsed: String {
        guard let (seconds, date) = elapsedBase else { return "Recording" }
        let s = max(0, Int(seconds + Date().timeIntervalSince(date)))
        return s >= 3600 ? String(format: "%d:%02d:%02d", s / 3600, s / 60 % 60, s % 60) : String(format: "%02d:%02d", s / 60, s % 60)
    }
    var levelDescription: String {
        guard let db = currentLevel else { return "Waiting for audio…" }
        if db <= -60 { return "Quiet (below −60 dBFS)" }
        return String(format: "%.0f dBFS", db) + (db >= -1 ? " • Near clipping" : "")
    }
    func menuWillOpen(_ menu: NSMenu) { render(); query("status") }
    func render() {
        guard statusItem != nil else { return }
        let status = AppRecordingStatus(reply: SessionReply(id: "app", running: (capture.busy || recoveringNative) ? true : (useNative ? native.running : capture.running),
            runTime: native.started.map { Date().timeIntervalSince($0) }), pid: ProcessInfo.processInfo.processIdentifier, backend: useNative ? "native" : "audio-hijack")
        try? atomic(status, to: paths.state.appendingPathComponent("capture-status.json"))
        let recording = capture.running == true
        statusItem.length = recording ? NSStatusItem.variableLength : NSStatusItem.squareLength
        let button = statusItem.button!
        button.imagePosition = recording ? .imageLeading : .imageOnly
        button.imageScaling = .scaleProportionallyDown
        button.image = IconArt.menu(recording: recording, needsAttention: capture.error != nil || healthWarning != nil || automaticStopMessage != nil, level: currentLevel)
        button.contentTintColor = healthWarning != nil || capture.error != nil || automaticStopMessage != nil ? .systemOrange : (recording ? .systemRed : nil)
        button.title = recording ? " " + elapsed : ""
        button.toolTip = recording ? "Recordi — recording • " + levelDescription : "Recordi"
        var desired: [NSMenuItem] = []
        func item(_ title: String, _ selector: Selector?, enabled: Bool = true) -> NSMenuItem {
            let item = NSMenuItem(title: title, action: selector, keyEquivalent: ""); item.target = self; item.isEnabled = enabled; desired.append(item); return item
        }
        menu.autoenablesItems = false
        let title = recoveringNative ? "Recovering recordings…" : capture.busy ? (capture.running == nil ? "Checking recorder…" : (useNative && !native.running ? "Cleaning up recording…" : "Updating…")) : (recording ? (audioComparisonFolder == nil ? "Stop Recording" : "Stop Audio Quality Test") : "Start Recording")
        _ = item(title, #selector(toggleRecording), enabled: !recoveringNative && !capture.busy && capture.running != nil && !deletingRecording)
        _ = item(importing ? "Importing Recording…" : "Transcribe Recording…", #selector(transcribeRecording), enabled: !importing && !deletingRecording)
        if recording { _ = item("Recording: " + elapsed, nil, enabled: false) }
        _ = item(recording ? "Recorded audio: " + levelDescription : "Audio level: Not recording", nil, enabled: false)
        let count = jobs.filter { ["pending", "processing"].contains($0.status) }.count
        if count > 0 { _ = item("Transcribing: \(count) meeting\(count == 1 ? "" : "s")", nil, enabled: false) }
        if automaticStopMessage != nil { _ = item("Recording stopped — Show Alert", #selector(revealRecordingAlert)) }
        if capture.error != nil { _ = item("Recording needs setup — Diagnostics", #selector(diagnostics)) }
        if healthWarning != nil { _ = item("Recording needs attention — Diagnostics", #selector(diagnostics)) }
        let failed = jobs.filter { $0.status == "failed" }.count
        if failed > 0 { _ = item("\(failed) failed — Diagnostics", #selector(diagnostics)) }
        desired.append(.separator())
        _ = item("Meeting Library…", #selector(openLibrary))
        _ = item("Settings…", #selector(openSettings))
        _ = item("Open Recordi Folder", #selector(openRecordi))
        _ = item("Open Latest Transcript", #selector(openLatest), enabled: latest != nil)
        let silence = item("Stop After 5 Minutes of Silence", #selector(toggleSilenceStop))
        silence.state = autoStopSilence ? .on : .off
        let backend = item("Native Recording with Echo Cancellation", #selector(toggleNative), enabled: !capture.busy && !recording)
        backend.state = useNative ? .on : .off
        _ = item(checkingUpdates ? "Checking for Updates…" : "Check for Updates…", #selector(downloadUpdates), enabled: !checkingUpdates)
        _ = item("Audio Quality Test…", #selector(startAudioQualityTest), enabled: canStartAudioQualityTest)
        _ = item("Diagnostics", #selector(diagnostics))
        let login = item("Launch at Login", #selector(toggleLogin)); login.state = SMAppService.mainApp.status == .enabled ? .on : .off
        desired.append(.separator()); _ = item("Quit", #selector(quit))
        // Preserve tracked menu items while the timer updates; avoid replacing a row under the pointer.
        if menu.items.count == desired.count && zip(menu.items, desired).allSatisfy({ $0.isSeparatorItem == $1.isSeparatorItem }) {
            for (existing, updated) in zip(menu.items, desired) {
                existing.title = updated.title; existing.action = updated.action; existing.target = self
                existing.isEnabled = updated.isEnabled; existing.state = updated.state
            }
        } else {
            menu.removeAllItems(); desired.forEach { menu.addItem($0) }
        }
        diagnosticsText?.stringValue = diagnosticSummary()
    }
    @objc func toggleRecording() { query(capture.running == true ? "stop" : "start") }
    private var deletingRecording: Bool {
        !(libraryModel?.deletingIDs.isEmpty ?? true) || (libraryModel?.backups.restoring ?? false) || (libraryModel?.loading ?? true)
    }
    @objc func transcribeRecording() {
        guard !importing, !deletingRecording else { return }
        let picker = NSOpenPanel()
        picker.title = "Transcribe Recording"
        picker.message = "Choose an MP3, FLAC or WAV file. A copy will be kept in Recordi; the transcript will appear in transcripts."
        picker.prompt = "Transcribe"
        picker.canChooseDirectories = false
        picker.allowsMultipleSelection = false
        picker.allowedContentTypes = ["mp3", "flac", "wav", "m4a"].compactMap { UTType(filenameExtension: $0) }
        NSApp.activate(ignoringOtherApps: true)
        guard picker.runModal() == .OK, let url = picker.url, !deletingRecording else { return }
        importing = true; render()
        DispatchQueue.global(qos: .userInitiated).async {
            let accessed = url.startAccessingSecurityScopedResource()
            defer { if accessed { url.stopAccessingSecurityScopedResource() } }
            let result = Result { try self.store.importRecording(url) }
            DispatchQueue.main.async {
                self.importing = false
                switch result {
                case .success(let queued):
                    self.refreshJobs(); self.startWorker()
                    if !queued {
                        let alert = NSAlert()
                        alert.messageText = "Recording already added"
                        alert.informativeText = "This recording is already queued or transcribed. If it previously failed, use Diagnostics → Retry Failed Jobs."
                        alert.runModal()
                    }
                case .failure(let error):
                    let alert = NSAlert()
                    alert.messageText = "Could not import recording"
                    alert.informativeText = error.localizedDescription
                    alert.runModal()
                }
                self.render()
            }
        }
    }
    @objc func openRecordi() { NSWorkspace.shared.open(paths.recordi) }
    @objc func openLibrary() {
        guard let libraryModel else { return }
        if libraryWindow == nil { libraryWindow = MeetingLibraryWindowController(model: libraryModel) }
        libraryWindow?.show()
    }
    @objc func focusLibrarySearch() {
        openLibrary()
        NotificationCenter.default.post(name: .recordiLibrarySearch, object: nil)
    }
    @objc func openSettings() {
        openLibrary()
        libraryModel?.settingsPresented = true
    }
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        openLibrary(); return true
    }
    func installApplicationMenu() {
        let main = NSMenu()
        let appItem = NSMenuItem(); let appMenu = NSMenu()
        let library = NSMenuItem(title: "Meeting Library…", action: #selector(openLibrary), keyEquivalent: "l")
        library.target = self; appMenu.addItem(library)
        let settings = NSMenuItem(title: "Settings…", action: #selector(openSettings), keyEquivalent: ",")
        settings.target = self; appMenu.addItem(settings)
        appMenu.addItem(.separator())
        let quitItem = NSMenuItem(title: "Quit Recordi", action: #selector(quit), keyEquivalent: "q")
        quitItem.target = self; appMenu.addItem(quitItem)
        appItem.submenu = appMenu; main.addItem(appItem)
        let editItem = NSMenuItem(); let editMenu = NSMenu(title: "Edit")
        for (title, selector, key) in [("Undo", "undo:", "z"), ("Cut", "cut:", "x"), ("Copy", "copy:", "c"), ("Paste", "paste:", "v"), ("Select All", "selectAll:", "a")] {
            editMenu.addItem(NSMenuItem(title: title, action: Selector(selector), keyEquivalent: key))
        }
        editMenu.addItem(.separator())
        let search = NSMenuItem(title: "Search Meetings", action: #selector(focusLibrarySearch), keyEquivalent: "f")
        search.target = self; editMenu.addItem(search)
        editItem.submenu = editMenu; main.addItem(editItem)
        let windowItem = NSMenuItem(); let windowMenu = NSMenu(title: "Window")
        windowMenu.addItem(NSMenuItem(title: "Close Window", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w"))
        windowMenu.addItem(NSMenuItem(title: "Minimize", action: #selector(NSWindow.performMiniaturize(_:)), keyEquivalent: "m"))
        windowItem.submenu = windowMenu; main.addItem(windowItem)
        NSApp.windowsMenu = windowMenu; NSApp.mainMenu = main
    }
    @objc func openLatest() { if let latest { NSWorkspace.shared.activateFileViewerSelecting([latest]) } }
    @objc func toggleLogin() {
        do {
            if SMAppService.mainApp.status == .enabled { try SMAppService.mainApp.unregister() }
            else { try SMAppService.mainApp.register(); if SMAppService.mainApp.status == .requiresApproval { SMAppService.openSystemSettingsLoginItems() } }
        } catch { runtimeError = error.localizedDescription; diagnostics() }
        render()
    }
    func diagnosticSummary() -> String {
        let config = try? Configuration.load(paths)
        let ah = config?.audioHijack.map { fm.fileExists(atPath: $0) } ?? false
        return """
        Recorder: \(useNative ? "Core Audio taps · reference-based echo cancellation" : "Audio Hijack fallback")
        Audio Hijack installed: \(ah ? "Yes" : "No")
        Session: \(useNative ? "Native microphone + system audio" : "Meeting Recorder")
        Session running: \(capture.running.map { $0 ? "Yes" : "No" } ?? "Unknown")
        Recording health: \(healthWarning ?? (currentLevel != nil ? "Recent recorded audio is readable" : "Waiting for recorded audio"))
        Input and computer audio are mixed; one active source cannot verify the other.
        Recorder output/routing: \(useNative ? "System playback is unchanged; macOS default microphone" : "Requires one-time manual verification")
        whisper-cli: \(config.map { fm.isExecutableFile(atPath: $0.whisper) } == true ? "Available" : "Missing")
        large-v3-turbo model: \(config.map { fm.fileExists(atPath: $0.model) } == true ? "Available" : "Missing")
        Audio folder writable: \(fm.isWritableFile(atPath: paths.audio.path) ? "Yes" : "No")
        Transcript folder writable: \(fm.isWritableFile(atPath: paths.transcripts.path) ? "Yes" : "No")
        Queue writable: \(fm.isWritableFile(atPath: paths.queue.path) ? "Yes" : "No")
        Pending / processing: \(jobs.filter { ["pending", "processing"].contains($0.status) }.count)
        Failed: \(jobs.filter { $0.status == "failed" }.count)

        \(capture.error ?? runtimeError ?? jobs.last(where: { $0.status == "failed" })?.error ?? "No errors reported.")

        Quit finalizes native recording. Audio Hijack fallback keeps recording. Pending transcription resumes next launch.
        """
    }
    @objc func diagnostics() {
        if panel == nil {
            let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 610, height: 500), styleMask: [.titled, .closable], backing: .buffered, defer: false)
            window.title = "Recordi Diagnostics"; window.isReleasedWhenClosed = false; window.center()
            let text = NSTextField(wrappingLabelWithString: diagnosticSummary()); text.font = .systemFont(ofSize: 13); text.isSelectable = true
            text.frame = NSRect(x: 22, y: 70, width: 566, height: 408); window.contentView?.addSubview(text); diagnosticsText = text
            let buttons: [(String, Selector)] = [("Recordi Folder", #selector(openRecordi)), ("Retry Failed Jobs", #selector(retry)), ("Reveal Log", #selector(revealLog)), ("Close", #selector(closePanel))]
            for (i, spec) in buttons.enumerated() {
                let button = NSButton(title: spec.0, target: self, action: spec.1); button.bezelStyle = .rounded
                button.frame = NSRect(x: 18 + i * 146, y: 20, width: 140, height: 32); window.contentView?.addSubview(button)
            }
            panel = window
        }
        render(); panel?.makeKeyAndOrderFront(nil); NSApp.activate(ignoringOtherApps: true)
    }
    @objc func closePanel() { panel?.close() }
    @objc func retry() { do { try store.retryFailed(); runtimeError = nil; refreshJobs(); startWorker() } catch { runtimeError = error.localizedDescription }; render() }
    @objc func revealLog() {
        let url = jobs.last(where: { $0.status == "failed" }).map { paths.logs.appendingPathComponent($0.source.basename + ".log") } ?? paths.logs
        NSWorkspace.shared.activateFileViewerSelecting([url])
    }
    @objc func quit() {
        // Enter AppKit termination from the run loop, not while holding Swift's main actor.
        // Its nested termination loop must be able to run the asynchronous save/capture drain.
        NSApp.perform(#selector(NSApplication.terminate(_:)), with: nil, afterDelay: 0)
    }
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        if recoveringNative || (useNative && capture.busy) { healthNotice("Please wait for the recording operation to finish, then quit again."); return .terminateCancel }
        quitting = true; timer?.invalidate(); libraryModel?.shutdown()
        Task { @MainActor in
            if native.running {
                do { if let file = try await native.stop() { try await finishNative(file) } }
                catch { healthNotice("Could not finalize recording: " + error.localizedDescription) }
            }
            try? fm.removeItem(at: paths.state.appendingPathComponent("active-recording.json"))
            if let activity = sleepActivity { ProcessInfo.processInfo.endActivity(activity); sleepActivity = nil }
            if let worker, worker.isRunning { worker.terminate(); await Task.detached { worker.waitUntilExit() }.value }
            await libraryModel?.finishDiskWrites()
            NSApp.reply(toApplicationShouldTerminate: true)
        }
        return .terminateLater
    }
    func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification, withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void) { completionHandler([.banner, .sound]) }
    func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse, withCompletionHandler completionHandler: @escaping () -> Void) {
        if let path = response.notification.request.content.userInfo["path"] as? String {
            DispatchQueue.main.async { NSWorkspace.shared.open(URL(fileURLWithPath: path)) }
        }
        completionHandler()
    }
}
