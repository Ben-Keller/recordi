import AppKit
import UserNotifications
import OSLog
import RecordiCore

extension AppDelegate {
    func recordingEvent(_ kind: String, _ message: String) {
        let line = ISO8601DateFormatter().string(from: Date()) + " " + kind + " " + message
        // OS log remains useful when the recording volume cannot accept writes.
        Logger(subsystem: "local.recordi.app", category: "recording").error("\(line, privacy: .public)")
        let url = paths.logs.appendingPathComponent("Recording events.log")
        recordingEventQueue.async {
            do {
                if !fm.fileExists(atPath: url.path) { fm.createFile(atPath: url.path, contents: nil) }
                let handle = try FileHandle(forWritingTo: url)
                defer { try? handle.close() }
                try handle.seekToEnd(); try handle.write(contentsOf: Data((line + "\n").utf8))
            } catch { /* The independent unified log above still has the event. */ }
        }
    }
    func automaticStop(_ reason: String) {
        guard capture.running == true || native.running else { return }
        // Keep a pending stop across status/start transitions; never lose a fatal
        // stop just because a status request temporarily marks capture busy.
        if pendingAutomaticStop == nil {
            pendingAutomaticStop = reason
            showRecordingAlert(reason)
        }
        if !capture.busy { handleCapture(.stop) }
    }
    func showRecordingAlert(_ reason: String) {
        recordingEvent("AUTOMATIC STOP", reason)
        automaticStopMessage = reason
        let savedAlert = paths.state.appendingPathComponent("recording-alert.json")
        recordingEventQueue.async { try? atomic(["reason": reason], to: savedAlert) }
        let content = UNMutableNotificationContent()
        content.title = "Recordi stopped recording"
        content.body = reason; content.sound = .default
        content.interruptionLevel = .timeSensitive
        UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: "recordi-stop-" + UUID().uuidString, content: content, trigger: nil))
        if ProcessInfo.processInfo.environment["RECORDI_SMOKE_TEST"] != "1" {
            NSSound.beep(); NSApp.requestUserAttention(.criticalRequest)
        }
        revealRecordingAlert()
        render()
    }
    @objc func revealRecordingAlert() {
        guard let reason = automaticStopMessage else { return }
        stopAlertPanel?.orderOut(nil)
        let window = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 480, height: 300), styleMask: [.titled], backing: .buffered, defer: false)
        window.title = "Recordi — recording stopped"
        window.level = .floating; window.hidesOnDeactivate = false
        window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        let title = NSTextField(labelWithString: "Recording stopped automatically")
        title.font = .boldSystemFont(ofSize: 19)
        let message = NSTextField(wrappingLabelWithString: reason + "\n\nThe portion already saved is being preserved. Recording is no longer continuing.")
        let button = NSButton(title: "Acknowledge", target: self, action: #selector(acknowledgeRecordingAlert))
        let stack = NSStackView(views: [title, message, button]); stack.orientation = .vertical; stack.alignment = .leading; stack.spacing = 16
        stack.translatesAutoresizingMaskIntoConstraints = false
        window.contentView!.addSubview(stack)
        NSLayoutConstraint.activate([stack.leadingAnchor.constraint(equalTo: window.contentView!.leadingAnchor, constant: 24), stack.trailingAnchor.constraint(equalTo: window.contentView!.trailingAnchor, constant: -24), stack.topAnchor.constraint(equalTo: window.contentView!.topAnchor, constant: 24), stack.bottomAnchor.constraint(lessThanOrEqualTo: window.contentView!.bottomAnchor, constant: -20)])
        stopAlertPanel = window; window.center(); window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }
    @objc func acknowledgeRecordingAlert() {
        automaticStopMessage = nil; stopAlertPanel?.orderOut(nil); stopAlertPanel = nil
        let savedAlert = paths.state.appendingPathComponent("recording-alert.json")
        recordingEventQueue.async { try? fm.removeItem(at: savedAlert) }
        render()
    }
}
