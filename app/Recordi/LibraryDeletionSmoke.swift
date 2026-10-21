import AppKit
import RecordiCore

extension AppDelegate {
    @MainActor func runLibraryDeletionSmoke() async throws {
        let isolated = Paths(home: paths.home.appendingPathComponent("deletion-library-fixture"))
        try isolated.create()
        let audio = isolated.audio.appendingPathComponent("Unwanted meeting.wav")
        let transcript = isolated.transcripts.appendingPathComponent("Unwanted meeting.txt")
        let fixture = paths.audio.appendingPathComponent("20261020 1000 Pricing.wav")
        try fm.copyItem(at: fixture, to: audio)
        try "A disposable conversation about a cancelled plan.".write(to: transcript, atomically: true, encoding: .utf8)
        let model = LibraryModel(paths: isolated)
        defer { model.shutdown() }
        func require(_ condition: Bool, _ message: String) throws {
            if !condition { throw RecordiError(message) }
        }
        func waitUntil(_ predicate: () -> Bool, _ message: String) async throws {
            for _ in 0..<150 {
                if predicate() { return }
                try await Task.sleep(nanoseconds: 30_000_000)
            }
            throw RecordiError(message)
        }
        try await waitUntil({ !model.loading && model.meetings.count == 1 }, "Deletion fixture did not load.")
        guard let meeting = model.meetings.first else { throw RecordiError("Deletion fixture missing.") }
        model.selectedID = meeting.id
        let alert = model.makeDeleteRecordingAlert(meeting)
        try require(alert.buttons.first?.title == "Cancel" && alert.buttons.first?.keyEquivalent == "\r",
                    "Delete confirmation does not default to Cancel.")
        try require(alert.buttons.last?.hasDestructiveAction == true &&
                    alert.informativeText.contains(audio.lastPathComponent) &&
                    alert.informativeText.contains(transcript.lastPathComponent),
                    "Delete confirmation does not describe both files.")
        let renamedAudio = audio.deletingLastPathComponent().appendingPathComponent("Renamed recording.wav")
        let renamedTranscript = transcript.deletingLastPathComponent().appendingPathComponent("Renamed notes.txt")
        try fm.moveItem(at: audio, to: renamedAudio)
        try fm.moveItem(at: transcript, to: renamedTranscript)
        let renamedAlert = model.makeDeleteRecordingAlert(meeting)
        try require(renamedAlert.buttons.last?.title == "Move to Trash" &&
                    renamedAlert.informativeText.contains("including files renamed within Recordi") &&
                    !renamedAlert.informativeText.contains("No saved audio"),
                    "Confirmation hides that renamed files will also be moved to Trash.")
        try fm.moveItem(at: renamedAudio, to: audio)
        try fm.moveItem(at: renamedTranscript, to: transcript)
        let trash = isolated.home.appendingPathComponent("Fixture Trash")
        try fm.createDirectory(at: trash, withIntermediateDirectories: true)
        var notifications = 0
        let meetingID = meeting.id
        let observer = NotificationCenter.default.addObserver(forName: .recordiLibraryDeleting, object: nil, queue: .main) { notification in
            if notification.object as? String == meetingID { notifications += 1 }
        }
        defer { NotificationCenter.default.removeObserver(observer) }
        model.trashRecordingFile = { source in
            let destination = trash.appendingPathComponent(source.lastPathComponent)
            try fm.moveItem(at: source, to: destination)
            return destination
        }
        model.canDeleteRecording = { false }
        model.performDeleteRecording(meeting)
        try require(model.errorMessage != nil && notifications == 0 && fm.fileExists(atPath: audio.path),
                    "Delete was allowed during an active recording operation.")
        model.errorMessage = nil
        model.canDeleteRecording = { true }
        model.performDeleteRecording(meeting)
        try await waitUntil({ model.deletingIDs.isEmpty && !model.refreshing }, "Deletion did not finish.")
        try require(model.errorMessage == nil && notifications == 1, "Confirmed deletion failed or did not stop playback.")
        try require(model.meetings.isEmpty && model.selectedID == nil, "Deleted conversation stayed selected.")
        try require(!fm.fileExists(atPath: audio.path) && !fm.fileExists(atPath: transcript.path) &&
                    fm.fileExists(atPath: trash.appendingPathComponent(audio.lastPathComponent).path) &&
                    fm.fileExists(atPath: trash.appendingPathComponent(transcript.lastPathComponent).path),
                    "Audio and transcript were not both moved to the fixture Trash.")
        model.refresh(synchronize: true)
        try await waitUntil({ !model.refreshing }, "Library did not refresh after deletion.")
        try require(model.meetings.isEmpty, "Deleted conversation returned after refresh.")
    }
}
