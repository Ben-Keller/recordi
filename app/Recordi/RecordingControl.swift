import AppKit
import RecordiCore
import UserNotifications
import AVFoundation

extension AppDelegate {
    @objc func woke() {
        elapsedBase = nil; audioLevel = nil
        silenceSuppressedUntil = Date().addingTimeInterval(300)
        if lastConfirmedRunning { healthNotice("Mac woke during a recording. Checking that audio capture resumed.") }
        handleCapture(.status)
    }
    func pulse() {
        guard !quitting else { return }
        tick += 1
        if pendingAutomaticStop != nil, !capture.busy, capture.running == true { handleCapture(.stop) }
        if tick % 5 == 0 { auditRecordingSetup() }
        if audioComparisonFolder != nil, let started = native.started, Date().timeIntervalSince(started) >= AudioComparison.maximumSeconds, !capture.busy {
            automaticStop("The audio quality test reached its three-minute limit.")
        }
        if tick % 2 == 0 { refreshJobs(); startWorker() }
        if tick % 15 == 0 { recover(); checkForSilence(); libraryModel?.refresh() }
        // Scan before starting a status request: handleCapture() marks capture busy synchronously.
        // The old order made every 15-second scan skip, since status also runs every 5 seconds.
        if tick % 5 == 0 { handleCapture(.status) }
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
    var healthWarning: String? { recordingWarning ?? storageWarning }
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
        guard !checkBusy else { return }; checkBusy = true
        let started = native.started
        DispatchQueue.global(qos: .utility).async {
            var storage: String?, stop: String?
            do {
                let available = try RecordingStorage.available(at: self.paths.audio)
                if let started {
                    let seconds = Date().timeIntervalSince(started)
                    storage = RecordingStorage.warning(available: available, seconds: seconds)
                    if RecordingStorage.mustStop(available: available, seconds: seconds) {
                        stop = "Disk space is critically low. Recording stopped to reserve room to save and clean up the audio. Free disk space before recording again."
                    }
                } else { try RecordingStorage.checkStorage(self.paths) }
            } catch { storage = error.localizedDescription }
            DispatchQueue.main.async {
                self.checkBusy = false
                guard self.native.started == started else { return } // Discard stale checks.
                self.storageWarning = storage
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
        guard native.running else { audioLevel = nil; return }
        let snapshot = native.snapshot
        audioLevel = (snapshot.level, snapshot.written); recordingWarning = snapshot.warning
        if let warning = recordingWarning { healthNotice(warning) }
    }
    func checkForSilence() {
        let snapshot = native.snapshot
        if autoStopSilence, native.running, !capture.busy, healthWarning == nil,
           snapshot.quiet >= 300, Date().timeIntervalSince(snapshot.written) < 3, Date() >= silenceSuppressedUntil {
            automaticStop("Five minutes of silence were detected. Your saved audio will be transcribed.")
        }
    }
    func handleCapture(_ action: CaptureAction) {
        guard action != .start || !deletingRecording else { return }
        guard !quitting, !recoveringNative || action == .status, capture.begin(action) else { return }
        if action == .status {
            if lastConfirmedRunning && !native.running && pendingAutomaticStop == nil { showRecordingAlert("The audio recorder stopped unexpectedly. Check Diagnostics before restarting.") }
            acceptNative(); return
        }
        render()
        Task { @MainActor in
            do {
                if action == .start {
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
                finishCaptureAction(); refreshJobs(); startWorker()
            } catch {
                recordingEvent("RECORDING ERROR", error.localizedDescription)
                runtimeError = error.localizedDescription
                healthNotice(error.localizedDescription); finishCaptureAction(); diagnostics()
            }
        }
    }

    private func finishCaptureAction() {
        if !native.running {
            audioComparisonFolder = nil
            pendingAutomaticStop = nil
            try? fm.removeItem(at: paths.state.appendingPathComponent("active-recording.json"))
        }
        acceptNative()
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
    @objc func toggleRecording() { handleCapture(capture.running == true ? .stop : .start) }
}
