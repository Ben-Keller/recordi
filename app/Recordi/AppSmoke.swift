import AppKit
import RecordiCore
import AVFoundation

extension AppDelegate {
    func runLaunchChecksIfRequested() {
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
                _ = self.capture.begin(.status)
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
                _ = self.capture.begin(.stop)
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
}
