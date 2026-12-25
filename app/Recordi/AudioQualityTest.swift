import AppKit
import RecordiCore

extension AppDelegate {
    @objc func startAudioQualityTest() {
        guard canStartAudioQualityTest else { return }
        let alert = NSAlert()
        alert.messageText = "Compare your recording quality"
        alert.informativeText = "Use a short call or a speech video. Keep the same input and output devices throughout this test.\n\n• 20 seconds: other voice only; stay quiet.\n• 20 seconds: your voice only.\n• 20 seconds: both voices together.\n• 10 seconds: quiet, then type a little.\n\nStop from the menu when finished (three-minute limit). A listening page will open with matched-level versions. Repeat separately for speakers and headphones.\n\nThis test saves separate original channels and comparison files in Recordi → Audio Quality Tests, outside your meeting library. Nothing is uploaded or transcribed. Delete the test folder after comparing."
        alert.addButton(withTitle: "Start Test"); alert.addButton(withTitle: "Cancel")
        NSApp.activate(ignoringOtherApps: true)
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        // Recheck after the modal run loop: another action could have started capture.
        guard canStartAudioQualityTest, !native.running else { return }
        do {
            audioComparisonFolder = try AudioComparison.createFolder(paths: paths)
            handleCapture(.start)
        } catch { runtimeError = error.localizedDescription; diagnostics() }
    }
}
