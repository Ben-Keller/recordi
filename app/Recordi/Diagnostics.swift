import AppKit
import RecordiCore

extension AppDelegate {
    func diagnosticSummary() -> String {
        let config = try? Configuration.load(paths)
        return """
        Recorder: Core Audio taps with echo cancellation
        Sources: Default microphone and system audio
        Session running: \(capture.running.map { $0 ? "Yes" : "No" } ?? "Unknown")
        Recording health: \(healthWarning ?? (currentLevel != nil ? "Recent recorded audio is readable" : "Waiting for recorded audio"))
        Input and computer audio are mixed; one active source cannot verify the other.
        System playback is unchanged.
        whisper-cli: \(config.map { fm.isExecutableFile(atPath: $0.whisper) } == true ? "Available" : "Missing")
        large-v3-turbo model: \(config.map { fm.fileExists(atPath: $0.model) } == true ? "Available" : "Missing")
        Audio folder writable: \(fm.isWritableFile(atPath: paths.audio.path) ? "Yes" : "No")
        Transcript folder writable: \(fm.isWritableFile(atPath: paths.transcripts.path) ? "Yes" : "No")
        Queue writable: \(fm.isWritableFile(atPath: paths.queue.path) ? "Yes" : "No")
        Pending / processing: \(jobs.filter { ["pending", "processing"].contains($0.status) }.count)
        Failed: \(jobs.filter { $0.status == "failed" }.count)

        \(capture.error ?? runtimeError ?? jobs.last(where: { $0.status == "failed" })?.error ?? "No errors reported.")

        Quitting finalizes the recording. Pending transcription resumes next launch.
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
}
