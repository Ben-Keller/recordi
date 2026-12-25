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
    var appLock: FileLock?
    var statusItem: NSStatusItem!
    var menu = NSMenu()
    var capture = CaptureState()
    var elapsedBase: (Double, Date)?
    var timer: Timer?
    var recordingWarning: String?
    var storageWarning: String?
    var checkBusy = false
    var lastConfirmedRunning = false
    var sleepActivity: NSObjectProtocol?
    var healthNoticeDates: [String: Date] = [:]
    let recordingEventQueue = DispatchQueue(label: "Recordi.recording-events", qos: .utility)
    var pendingAutomaticStop: String?
    var automaticStopMessage: String?
    var stopAlertPanel: NSPanel?
    var audioLevel: (db: Double, written: Date)?
    var tick = 0
    var worker: Process?
    var workerOutput: FileHandle?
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
    var recordingIdle: Bool {
        !native.running && !recoveringNative && !capture.busy && capture.running == false
    }

    var canModifyLibraryFiles: Bool {
        recordingIdle && !quitting && !importing && !scanBusy && !deletingRecording
    }

    var canStartAudioQualityTest: Bool {
        recordingIdle && !quitting && !deletingRecording
    }
    init(paths: Paths) {
        self.paths = paths; store = JobStore(paths)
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
            return self.recordingIdle
        }
        libraryModel?.canDeleteRecording = { [weak self] in
            guard let self else { return false }
            return self.canModifyLibraryFiles
        }
        libraryModel?.backups.canRestore = { [weak self] in
            guard let self else { return false }
            return self.canModifyLibraryFiles && self.worker == nil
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
        refreshJobs(); auditRecordingSetup(); handleCapture(.status); render()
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
        runLaunchChecksIfRequested()
    }
    var deletingRecording: Bool {
        !(libraryModel?.deletingIDs.isEmpty ?? true) || (libraryModel?.backups.restoring ?? false) || (libraryModel?.loading ?? true)
    }
    @objc func quit() {
        // Enter AppKit termination from the run loop, not while holding Swift's main actor.
        // Its nested termination loop must be able to run the asynchronous save/capture drain.
        NSApp.perform(#selector(NSApplication.terminate(_:)), with: nil, afterDelay: 0)
    }
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        if recoveringNative || capture.busy { healthNotice("Please wait for the recording operation to finish, then quit again."); return .terminateCancel }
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
