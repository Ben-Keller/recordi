import Foundation
import RecordiCore

extension CoreTests {
    private func deletionTranscript(_ name: String, _ text: String = "Discardable meeting notes.") throws -> URL {
        let file = paths.transcripts.appendingPathComponent(name + ".txt")
        try Data(text.utf8).write(to: file, options: .atomic)
        return file
    }

    /// Exercise real filesystem moves without ever sending test fixtures to the user's Trash.
    private func deletionTrash() throws -> (URL) throws -> URL {
        let directory = root.appendingPathComponent("Isolated Trash")
        try fm.createDirectory(at: directory, withIntermediateDirectories: true)
        return { file in
            let destination = directory.appendingPathComponent(file.lastPathComponent)
            try fm.moveItem(at: file, to: destination)
            return destination
        }
    }

    func testLibraryDeletionRemovesFilesSearchAndQueue() throws {
        let recording = try audio("Discard.wav")
        let jobs = JobStore(paths)
        checkTrue(try jobs.enqueue(recording))
        checkEqual(try Worker(paths: paths).runOne(config: mock())?.status, "complete")
        let source = try Source(recording, paths: paths)
        let transcript = paths.transcripts.appendingPathComponent("Discard.txt")
        let audioBytes = try Data(contentsOf: recording)
        let textBytes = try Data(contentsOf: transcript)
        let other = try audio("Keep.wav")
        checkTrue(try jobs.enqueue(other))
        let otherSource = try Source(other, paths: paths)
        let library = try LibraryStore(paths: paths)
        try library.syncFiles()
        let meeting = try unwrap(library.meetings().first { $0.audioPath == recording.path })
        let project = LibraryProject(name: "Keep this project")
        try library.saveProject(project)
        try library.updateDetails(id: meeting.id, title: "Discardable meeting", projectID: project.id,
                                  attendees: ["Maya"], context: "", summary: "Obsolete notes.")
        try library.togglePin(id: meeting.id)
        try library.requestSummary(id: meeting.id)
        let pending = try unwrap(library.nextPendingSummary())
        checkEqual(pending.id, meeting.id)

        try library.deleteRecording(id: meeting.id, trash: deletionTrash())

        checkFalse(fm.fileExists(atPath: recording.path))
        checkFalse(fm.fileExists(atPath: transcript.path))
        checkEqual(try Data(contentsOf: root.appendingPathComponent("Isolated Trash/Discard.wav")), audioBytes)
        checkEqual(try Data(contentsOf: root.appendingPathComponent("Isolated Trash/Discard.txt")), textBytes)
        checkEqual(try library.meetings(query: "Discardable").count, 0)
        checkFalse(try library.meetings().contains { $0.id == meeting.id })
        checkEqual(try library.projects(), [project])
        checkEqual(try jobs.jobs().map(\.source.id), [otherSource.id])
        checkFalse(fm.fileExists(atPath: jobs.marker(source).path))
        checkTrue(fm.fileExists(atPath: other.path))
        // A network request that finishes after deletion must not recreate the row.
        checkThrows(try library.applyEnrichment(id: pending.id,
            enrichment: LibraryEnrichment(title: "Too late", summary: "An old response."),
            sourceHash: pending.transcriptHash))
        checkEqual(try library.syncFiles(), 0)
        let scanner = RecoveryScanner()
        let now = Date()
        try scanner.scan(paths: paths, confirmedIdle: true, now: now)
        try scanner.scan(paths: paths, confirmedIdle: true, now: now.addingTimeInterval(30))
        checkFalse(try jobs.jobs().contains { $0.source.id == source.id })
        let reopened = try LibraryStore(paths: paths)
        checkFalse(try reopened.meetings().contains { $0.id == meeting.id })
        checkEqual(try reopened.meetings(query: "Discardable").count, 0)
    }

    func testLibraryDeletionRollsBackFailedTrashMove() throws {
        let recording = try audio("Rollback.wav")
        let jobs = JobStore(paths)
        checkTrue(try jobs.enqueue(recording))
        checkEqual(try Worker(paths: paths).runOne(config: mock())?.status, "complete")
        let source = try Source(recording, paths: paths)
        let transcript = paths.transcripts.appendingPathComponent("Rollback.txt")
        let queueFile = paths.queue.appendingPathComponent(source.id + ".json")
        let before = try [recording, transcript, queueFile, jobs.marker(source)].map { ($0, try Data(contentsOf: $0)) }
        let library = try LibraryStore(paths: paths)
        try library.syncFiles()
        let meeting = try unwrap(library.meetings().first)
        let move = try deletionTrash()
        var calls = 0

        checkThrows(try library.deleteRecording(id: meeting.id, trash: { file in
            calls += 1
            if calls == 2 { throw RecordiError("Simulated unavailable Trash.") }
            return try move(file)
        }))

        checkEqual(calls, 2)
        for (file, contents) in before { checkEqual(try Data(contentsOf: file), contents) }
        checkEqual(try library.meetings(), [meeting])
        checkEqual(try library.meetings(query: "local meeting").map(\.id), [meeting.id])
        checkEqual(try fm.contentsOfDirectory(atPath: root.appendingPathComponent("Isolated Trash").path), [])
        checkEqual(try library.syncFiles(), 0)
    }

    func testLibraryDeletionHandlesAbsentSources() throws {
        let audioOnly = try audio("Only audio.wav")
        let textOnly = try deletionTranscript("Only text")
        let absentAudio = try audio("Already missing.wav")
        let absentText = try deletionTranscript("Already missing")
        let library = try LibraryStore(paths: paths)
        try library.syncFiles()
        let entries = try library.meetings()
        checkEqual(entries.count, 3)
        try fm.removeItem(at: absentAudio)
        try fm.removeItem(at: absentText)
        let move = try deletionTrash()
        var moved: [String] = []

        for meeting in entries {
            try library.deleteRecording(id: meeting.id, trash: { file in
                moved.append(file.lastPathComponent)
                return try move(file)
            })
        }

        checkEqual(Set(moved), Set(["Only audio.wav", "Only text.txt"]))
        checkFalse(fm.fileExists(atPath: audioOnly.path))
        checkFalse(fm.fileExists(atPath: textOnly.path))
        checkTrue(try library.meetings().isEmpty)
        checkEqual(try library.syncFiles(), 0)
    }

    func testLibraryDeletionProtectsBusyAndReplacedSources() throws {
        let originalAudio = try audio("Original.wav")
        let originalText = try deletionTranscript("Original", "The original meeting.")
        let audioBytes = try Data(contentsOf: originalAudio)
        let textBytes = try Data(contentsOf: originalText)
        let library = try LibraryStore(paths: paths)
        try library.syncFiles()
        let meeting = try unwrap(library.meetings().first)
        var moved = 0
        do {
            let worker = try FileLock(paths.state.appendingPathComponent("worker.lock"))
            defer { withExtendedLifetime(worker) {} }
            checkThrows(try library.deleteRecording(id: meeting.id, trash: { file in
                moved += 1
                return file
            }))
        }
        checkEqual(moved, 0)
        checkEqual(try Data(contentsOf: originalAudio), audioBytes)
        checkEqual(try Data(contentsOf: originalText), textBytes)

        // Finder renames can happen between refresh and confirmation. Identity, not
        // the old name or a shared basename, must determine which files are removed.
        let renamedAudio = paths.audio.appendingPathComponent("Renamed audio.wav")
        let renamedText = paths.transcripts.appendingPathComponent("Renamed transcript.txt")
        try fm.moveItem(at: originalAudio, to: renamedAudio)
        try fm.moveItem(at: originalText, to: renamedText)
        _ = try audio("Original.wav")
        let anotherFormat = try audio("Original.mp3")
        let replacementText = try deletionTranscript("Original", "This is a different meeting.")
        let replacementBytes = try Data(contentsOf: replacementText)
        try library.deleteRecording(id: meeting.id, trash: deletionTrash())

        checkFalse(fm.fileExists(atPath: renamedAudio.path))
        checkFalse(fm.fileExists(atPath: renamedText.path))
        checkTrue(fm.fileExists(atPath: originalAudio.path))
        checkTrue(fm.fileExists(atPath: anotherFormat.path))
        checkEqual(try Data(contentsOf: replacementText), replacementBytes)
        checkEqual(try Data(contentsOf: root.appendingPathComponent("Isolated Trash/Renamed audio.wav")), audioBytes)
        checkEqual(try Data(contentsOf: root.appendingPathComponent("Isolated Trash/Renamed transcript.txt")), textBytes)
        checkFalse(try library.meetings().contains { $0.id == meeting.id })
    }
}
