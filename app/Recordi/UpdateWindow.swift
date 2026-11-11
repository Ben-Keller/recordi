import AppKit
import RecordiCore

extension AppDelegate {
    @objc func downloadUpdates() {
        guard !checkingUpdates else { return }
        checkingUpdates = true; render()
        Task { @MainActor in
            defer { checkingUpdates = false; render() }
            let alert = NSAlert()
            let installed = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "Unknown"
            let build = Int(Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "0") ?? 0
            do {
                let release = try await ReleaseUpdate.latest()
                if release.isNewer(than: build) {
                    alert.messageText = "Recordi \(release.version) is available"
                    alert.informativeText = "Installed: \(installed) (build \(build))\nAvailable: \(release.version) (build \(release.build))\n\nDownload and extract the ZIP, then open Update Recordi.command. It preserves your recordings, library, settings and speech model. Finish recording and transcription before running it."
                    alert.addButton(withTitle: "Download Update")
                    alert.addButton(withTitle: "Later")
                    if alert.runModal() == .alertFirstButtonReturn { NSWorkspace.shared.open(release.downloadURL) }
                } else {
                    alert.messageText = "Recordi is up to date"
                    alert.informativeText = "You have \(installed) (build \(build)). The latest published build is \(release.build)."
                    alert.addButton(withTitle: "OK"); alert.runModal()
                }
            } catch {
                alert.messageText = "Couldn’t check for updates"
                alert.informativeText = error.localizedDescription
                alert.addButton(withTitle: "Open GitHub Releases"); alert.addButton(withTitle: "Cancel")
                if alert.runModal() == .alertFirstButtonReturn { NSWorkspace.shared.open(ReleaseUpdate.releasesURL) }
            }
        }
    }
}
