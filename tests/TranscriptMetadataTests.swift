import Foundation
import SQLite3
import RecordiCore

extension CoreTests {
    private func transcriptMetadataFixture() throws -> (store: LibraryStore, transcript: URL, meeting: LibraryMeeting, logo: Data) {
        _ = try audio("20261021 100000 Planning.wav")
        let original = paths.transcripts.appendingPathComponent("20261021 100000 Planning.txt")
        let text = "Maya: The Atlas pilot launches Friday. Ben will write the release notes. We discussed a simple plan and agreed to test it with three customers."
        try Data(text.utf8).write(to: original)
        let library = try LibraryStore(paths: paths)
        try library.syncFiles()
        let meeting = try unwrap(library.meetings().first)
        let logo = Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8/x8AAwMCAO+/lNcAAAAASUVORK5CYII=")!
        try logo.write(to: library.logoDirectory.appendingPathComponent("atlas.png"))
        let project = LibraryProject(name: "Atlas", colorHex: "#4466AA", symbol: "sparkles", logoFilename: "atlas.png", notes: "Pilot planning")
        try library.saveProject(project)
        try library.requestSummary(id: meeting.id)
        _ = try library.nextPendingSummary()
        try library.applyEnrichment(id: meeting.id, enrichment: LibraryEnrichment(title: "Atlas pilot",
            summary: "The pilot launches Friday, with release notes from Ben.", projectID: project.id,
            mentionedPeople: ["Avery"], decisions: [LibraryInsight(text: "Launch Friday", evidence: "The Atlas pilot launches Friday.")],
            actions: [LibraryInsight(text: "Prepare release notes", evidence: "Ben will write the release notes.")],
            description: "Planning the first customer pilot", attendees: ["Maya", "Ben"], tags: ["launch", "pilot"]),
            sourceHash: meeting.transcriptHash)
        let enriched = try unwrap(library.meetings().first)
        try library.updateDetails(id: meeting.id, title: "My Atlas pilot notes", projectID: project.id,
                                  attendees: enriched.attendees, context: "First customer pilot", summary: enriched.summary)
        try library.togglePin(id: meeting.id)
        let renamed = paths.transcripts.appendingPathComponent("Atlas pilot notes ü.txt")
        try fm.moveItem(at: original, to: renamed)
        try library.syncFiles()
        return (library, renamed, try unwrap(library.meetings().first), logo)
    }

    private func metadataDocument(_ paths: Paths) throws -> TranscriptMetadataDocument {
        try readJSON(TranscriptMetadataDocument.self, TranscriptMetadata.metadataURL(paths: paths))
    }

    private func metadataDestination(_ name: String) throws -> (Paths, LibraryStore) {
        let restored = Paths(home: root.appendingPathComponent(name))
        try restored.create()
        return (restored, try LibraryStore(paths: restored))
    }

    func testTranscriptMetadataExportsPortableOrganizationOnly() throws {
        let fixture = try transcriptMetadataFixture()
        _ = try audio("Not transcribed.wav")
        try fixture.store.syncFiles()
        let before = try fixture.store.meetings()
        let textBytes = try Data(contentsOf: fixture.transcript)
        let privateText = "private-secret-never-exported"
        for file in [paths.model, paths.support.appendingPathComponent("api-key.txt"), paths.queue.appendingPathComponent("private-job.json")] {
            try Data(privateText.utf8).write(to: file)
        }
        let result = try TranscriptMetadata.export(paths: paths, store: fixture.store)
        checkTrue(result.changed)
        checkEqual(result.meetingCount, 1)
        let document = try metadataDocument(paths)
        checkEqual(document.version, 1)
        checkEqual(document.library.meetings.count, 1)
        let meeting = try unwrap(document.library.meetings.first)
        checkEqual(meeting.id, fixture.meeting.id)
        checkEqual(meeting.transcriptPath, fixture.transcript.lastPathComponent)
        checkEqual(meeting.transcriptText, "")
        checkEqual(meeting.transcriptHash, fixture.meeting.transcriptHash)
        checkNil(meeting.audioPath)
        checkNil(meeting.audioIdentity)
        checkNil(meeting.transcriptIdentity)
        checkNil(meeting.audioStamp)
        checkNil(meeting.transcriptStamp)
        checkEqual(meeting.title, fixture.meeting.title)
        checkEqual(meeting.summary, fixture.meeting.summary)
        checkEqual(meeting.description, fixture.meeting.description)
        checkEqual(meeting.tags, fixture.meeting.tags)
        checkEqual(meeting.attendees, fixture.meeting.attendees)
        checkEqual(meeting.mentionedPeople, fixture.meeting.mentionedPeople)
        checkEqual(meeting.context, fixture.meeting.context)
        checkEqual(meeting.decisions, fixture.meeting.decisions)
        checkEqual(meeting.actions, fixture.meeting.actions)
        checkEqual(meeting.manualFields, fixture.meeting.manualFields)
        checkEqual(meeting.duration, fixture.meeting.duration)
        checkTrue(meeting.isPinned)
        let project = try unwrap(document.library.projects.first)
        checkEqual(project.id, fixture.meeting.projectID)
        let logo = try unwrap(project.logoFilename)
        let metadata = paths.transcripts.appendingPathComponent("Metadata")
        checkEqual(try Data(contentsOf: metadata.appendingPathComponent("Logos/" + logo)), fixture.logo)
        let files = fm.enumerator(at: metadata, includingPropertiesForKeys: [.isRegularFileKey])!
        for case let file as URL in files where (try? file.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true {
            let bytes = try Data(contentsOf: file)
            checkFalse(bytes.range(of: Data(privateText.utf8)) != nil)
            checkFalse(bytes.range(of: Data(paths.home.path.utf8)) != nil)
            checkFalse(["sqlite", "wav", "mp3", "flac", "bin"].contains(file.pathExtension))
        }
        checkEqual(try Data(contentsOf: fixture.transcript), textBytes)
        checkEqual(try fixture.store.meetings(), before)
    }

    func testTranscriptMetadataNoOpEditsRenamesAndRemoval() throws {
        let fixture = try transcriptMetadataFixture()
        _ = try TranscriptMetadata.export(paths: paths, store: fixture.store)
        let metadata = TranscriptMetadata.metadataURL(paths: paths)
        let original = try Data(contentsOf: metadata)
        let stamp = try fm.attributesOfItem(atPath: metadata.path)[.modificationDate] as? Date
        let unchanged = try TranscriptMetadata.export(paths: paths, store: fixture.store)
        checkFalse(unchanged.changed)
        checkEqual(try Data(contentsOf: metadata), original)
        checkEqual(try fm.attributesOfItem(atPath: metadata.path)[.modificationDate] as? Date, stamp)
        try fixture.store.togglePin(id: fixture.meeting.id)
        var project = try unwrap(fixture.store.projects().first)
        project.notes = "Changed project guidance"
        try fixture.store.saveProject(project)
        checkTrue(try TranscriptMetadata.export(paths: paths, store: fixture.store).changed)
        checkFalse(try unwrap(metadataDocument(paths).library.meetings.first).isPinned)
        checkEqual(try metadataDocument(paths).library.projects.first?.notes, project.notes)
        let renamed = paths.transcripts.appendingPathComponent("Renamed one more time.txt")
        try fm.moveItem(at: fixture.transcript, to: renamed)
        try fixture.store.syncFiles()
        checkTrue(try TranscriptMetadata.export(paths: paths, store: fixture.store).changed)
        checkEqual(try metadataDocument(paths).library.meetings.first?.transcriptPath, renamed.lastPathComponent)
        let trash = root.appendingPathComponent("fixture Trash")
        try fm.createDirectory(at: trash, withIntermediateDirectories: true)
        try fixture.store.deleteRecording(id: fixture.meeting.id, trash: { source in
            let target = trash.appendingPathComponent(source.lastPathComponent)
            try fm.moveItem(at: source, to: target)
            return target
        })
        _ = try TranscriptMetadata.export(paths: paths, store: fixture.store)
        checkTrue(try metadataDocument(paths).library.meetings.isEmpty)
    }

    func testTranscriptMetadataFailedExportPreservesPreviousCopy() throws {
        let fixture = try transcriptMetadataFixture()
        _ = try TranscriptMetadata.export(paths: paths, store: fixture.store)
        let metadata = TranscriptMetadata.metadataURL(paths: paths)
        let original = try Data(contentsOf: metadata)
        try Data("This transcript was changed before the library caught up.".utf8).write(to: fixture.transcript, options: .atomic)
        checkThrows(try TranscriptMetadata.export(paths: paths, store: fixture.store))
        checkEqual(try Data(contentsOf: metadata), original)
        try fixture.store.syncFiles()
        checkThrows(try TranscriptMetadata.export(paths: paths, store: fixture.store, isCancelled: { true }))
        checkEqual(try Data(contentsOf: metadata), original)
        let replacementLogo = fixture.logo + Data([0])
        try replacementLogo.write(to: fixture.store.logoDirectory.appendingPathComponent("atlas.png"))
        let copiedLogo = metadata.deletingLastPathComponent().appendingPathComponent("Logos/" + LibraryStore.hash(replacementLogo) + ".png")
        var cancelledBeforePublish = false
        checkThrows(try TranscriptMetadata.export(paths: paths, store: fixture.store, isCancelled: {
            if fm.fileExists(atPath: copiedLogo.path) { cancelledBeforePublish = true }
            return cancelledBeforePublish
        }))
        checkTrue(cancelledBeforePublish)
        checkEqual(try Data(contentsOf: metadata), original)
        _ = try TranscriptMetadata.export(paths: paths, store: fixture.store)
        let changed = try Data(contentsOf: metadata)
        let external = root.appendingPathComponent("External transcript.txt")
        try fm.moveItem(at: fixture.transcript, to: external)
        try fm.createSymbolicLink(at: fixture.transcript, withDestinationURL: external)
        checkThrows(try TranscriptMetadata.export(paths: paths, store: fixture.store))
        checkEqual(try Data(contentsOf: metadata), changed)
        try fm.removeItem(at: fixture.transcript)
        try fm.moveItem(at: external, to: fixture.transcript)
        let redirected = root.appendingPathComponent("Other Metadata")
        try fm.moveItem(at: metadata.deletingLastPathComponent(), to: redirected)
        try fm.createSymbolicLink(at: metadata.deletingLastPathComponent(), withDestinationURL: redirected)
        checkThrows(try TranscriptMetadata.export(paths: paths, store: fixture.store))
        checkEqual(try Data(contentsOf: redirected.appendingPathComponent("library.json")), changed)
    }

    func testTranscriptMetadataRestoresOnAnotherMacWithoutAudio() throws {
        let fixture = try transcriptMetadataFixture()
        _ = try TranscriptMetadata.export(paths: paths, store: fixture.store)
        let (restored, library) = try metadataDestination("Another Mac ü")
        // A newly opened empty app must remain ready for Restore from Folder.
        checkFalse(try TranscriptMetadata.export(paths: restored, store: library).changed)
        checkFalse(fm.fileExists(atPath: TranscriptMetadata.metadataURL(paths: restored).path))
        let result = try TranscriptMetadataRestore.restore(folder: paths.transcripts, paths: restored, store: library)
        checkEqual(result.meetingCount, 1)
        let meeting = try unwrap(library.meetings().first)
        checkEqual(meeting.id, fixture.meeting.id)
        checkEqual(meeting.title, fixture.meeting.title)
        checkEqual(meeting.description, fixture.meeting.description)
        checkEqual(meeting.projectID, fixture.meeting.projectID)
        checkEqual(meeting.summary, fixture.meeting.summary)
        checkEqual(meeting.summarySourceHash, fixture.meeting.summarySourceHash)
        checkEqual(meeting.tags, fixture.meeting.tags)
        checkEqual(meeting.attendees, fixture.meeting.attendees)
        checkEqual(meeting.mentionedPeople, fixture.meeting.mentionedPeople)
        checkEqual(meeting.context, fixture.meeting.context)
        checkEqual(meeting.decisions, fixture.meeting.decisions)
        checkEqual(meeting.actions, fixture.meeting.actions)
        checkEqual(meeting.manualFields, fixture.meeting.manualFields)
        checkEqual(meeting.duration, fixture.meeting.duration)
        checkTrue(meeting.isPinned)
        checkNil(meeting.audioPath)
        checkEqual(meeting.transcriptPath, restored.transcripts.appendingPathComponent(fixture.transcript.lastPathComponent).path)
        checkEqual(meeting.transcriptText, fixture.meeting.transcriptText)
        checkEqual(meeting.transcriptHash, fixture.meeting.transcriptHash)
        checkEqual(try library.syncFiles(), 0)
        checkEqual(try library.meetings().count, 1)
        checkEqual(try library.meetings(query: "customer pilot").map(\.id), [fixture.meeting.id])
        checkTrue(try fm.contentsOfDirectory(atPath: restored.audio.path).isEmpty)
        checkTrue(try fm.contentsOfDirectory(atPath: restored.queue.path).isEmpty)
        checkTrue(try fm.contentsOfDirectory(atPath: restored.completions.path).isEmpty)
        let project = try unwrap(library.projects().first)
        checkEqual(try Data(contentsOf: library.logoDirectory.appendingPathComponent(try unwrap(project.logoFilename))), fixture.logo)
        let prefs = try JSONSerialization.jsonObject(with: Data(contentsOf: library.directory.appendingPathComponent("preferences.json"))) as! [String: Any]
        checkEqual(prefs["hasAPIKey"] as? Bool, false)
        checkEqual(prefs["automaticSummaries"] as? Bool, false)
    }

    func testTranscriptMetadataBootstrapsCopiedFolderInPlace() throws {
        let fixture = try transcriptMetadataFixture()
        _ = try TranscriptMetadata.export(paths: paths, store: fixture.store)
        let restored = Paths(home: root.appendingPathComponent("Already downloaded"))
        try restored.create()
        try fm.removeItem(at: restored.transcripts)
        try fm.copyItem(at: paths.transcripts, to: restored.transcripts)
        let beforeMetadata = try Data(contentsOf: TranscriptMetadata.metadataURL(paths: restored))
        let transcript = restored.transcripts.appendingPathComponent(fixture.transcript.lastPathComponent)
        let beforeText = try Data(contentsOf: transcript)
        let library = try LibraryStore(paths: restored)
        checkEqual(try TranscriptMetadataRestore.restore(folder: restored.transcripts, paths: restored, store: library, duringStartup: true).meetingCount, 1)
        checkEqual(try Data(contentsOf: transcript), beforeText)
        checkEqual(try Data(contentsOf: TranscriptMetadata.metadataURL(paths: restored)), beforeMetadata)
        checkEqual(try library.syncFiles(), 0)
        checkEqual(try library.meetings().map(\.id), [fixture.meeting.id])
        checkTrue(try unwrap(library.meetings().first).isPinned)
        checkEqual(try library.projects().first?.name, "Atlas")
    }

    func testTranscriptMetadataRestoreRejectsInvalidAndNonemptyInput() throws {
        let fixture = try transcriptMetadataFixture()
        _ = try TranscriptMetadata.export(paths: paths, store: fixture.store)
        let (restored, library) = try metadataDestination("Invalid copy destination")
        let metadata = TranscriptMetadata.metadataURL(paths: paths)
        let originalMetadata = try Data(contentsOf: metadata)
        let originalText = try Data(contentsOf: fixture.transcript)
        try Data("Changed after upload".utf8).write(to: fixture.transcript)
        checkThrows(try TranscriptMetadataRestore.restore(folder: paths.transcripts, paths: restored, store: library))
        try originalText.write(to: fixture.transcript)
        for path in ["../outside.txt", "/tmp/outside.txt", "Metadata/library.json"] {
            var document = try readJSON(TranscriptMetadataDocument.self, metadata)
            document.library.meetings[0].transcriptPath = path
            document.fingerprint = try TranscriptMetadata.fingerprint(library: document.library, logos: document.logos)
            try atomic(document, to: metadata)
            checkThrows(try TranscriptMetadataRestore.restore(folder: paths.transcripts, paths: restored, store: library))
            checkTrue(try library.meetings().isEmpty)
            checkTrue(try library.projects().isEmpty)
            checkTrue(try fm.contentsOfDirectory(atPath: restored.transcripts.path).isEmpty)
            try originalMetadata.write(to: metadata)
        }
        let redirected = root.appendingPathComponent("Redirected transcript.txt")
        try fm.moveItem(at: fixture.transcript, to: redirected)
        try fm.createSymbolicLink(at: fixture.transcript, withDestinationURL: redirected)
        checkThrows(try TranscriptMetadataRestore.restore(folder: paths.transcripts, paths: restored, store: library))
        try fm.removeItem(at: fixture.transcript)
        try fm.moveItem(at: redirected, to: fixture.transcript)
        let sentinel = restored.transcripts.appendingPathComponent("Existing notes.txt")
        let sentinelBytes = Data("Keep these existing notes.".utf8)
        try sentinelBytes.write(to: sentinel)
        checkThrows(try TranscriptMetadataRestore.restore(folder: paths.transcripts, paths: restored, store: library))
        checkEqual(try Data(contentsOf: sentinel), sentinelBytes)
        checkTrue(try library.meetings().isEmpty)
        try fm.removeItem(at: sentinel)
        let transientProject = LibraryProject(name: "A project that was removed")
        try library.saveProject(transientProject)
        _ = try TranscriptMetadata.export(paths: restored, store: library)
        try library.deleteProject(id: transientProject.id)
        _ = try TranscriptMetadata.export(paths: restored, store: library)
        let unknownFile = restored.transcripts.appendingPathComponent("Metadata/Keep my file.txt")
        try sentinelBytes.write(to: unknownFile)
        checkThrows(try TranscriptMetadataRestore.restore(folder: paths.transcripts, paths: restored, store: library))
        checkEqual(try Data(contentsOf: unknownFile), sentinelBytes)
        try fm.removeItem(at: unknownFile)
        let existing = LibraryProject(name: "Keep my existing project")
        try library.saveProject(existing)
        checkThrows(try TranscriptMetadataRestore.restore(folder: paths.transcripts, paths: restored, store: library))
        checkEqual(try library.projects(), [existing])
        checkTrue(try library.meetings().isEmpty)
        checkEqual(try Data(contentsOf: metadata), originalMetadata)
    }

    func testTranscriptMetadataRestoreRollsBackFailedImport() throws {
        let fixture = try transcriptMetadataFixture()
        _ = try TranscriptMetadata.export(paths: paths, store: fixture.store)
        let (restored, library) = try metadataDestination("Rollback metadata destination")
        // Deleting all library contents leaves a valid empty metadata export.
        // A restore may replace it, but must put it back if the import fails.
        let temporaryProject = LibraryProject(name: "Temporary project")
        try library.saveProject(temporaryProject)
        _ = try TranscriptMetadata.export(paths: restored, store: library)
        try library.deleteProject(id: temporaryProject.id)
        _ = try TranscriptMetadata.export(paths: restored, store: library)
        let emptyMetadataURL = TranscriptMetadata.metadataURL(paths: restored)
        let emptyMetadata = try Data(contentsOf: emptyMetadataURL)
        let preferences = library.directory.appendingPathComponent("preferences.json")
        let previousPreferences = Data(#"{"hasAPIKey":false,"automaticSummaries":false,"model":"keep-setting"}"#.utf8)
        try previousPreferences.write(to: preferences)
        var database: OpaquePointer?
        guard sqlite3_open_v2(library.databaseURL.path, &database, SQLITE_OPEN_READWRITE, nil) == SQLITE_OK else {
            if let database { sqlite3_close(database) }
            throw RecordiError("Could not open metadata restore fixture database.")
        }
        defer { sqlite3_close(database) }
        guard sqlite3_exec(database, "CREATE TRIGGER reject_metadata_restore BEFORE INSERT ON meetings BEGIN SELECT RAISE(ABORT, 'simulated metadata write failure'); END", nil, nil, nil) == SQLITE_OK else {
            throw RecordiError("Could not install metadata restore failure fixture.")
        }
        checkThrows(try TranscriptMetadataRestore.restore(folder: paths.transcripts, paths: restored, store: library))
        checkTrue(try library.meetings().isEmpty)
        checkTrue(try library.projects().isEmpty)
        checkEqual(try fm.contentsOfDirectory(atPath: restored.transcripts.path), ["Metadata"])
        checkEqual(try Data(contentsOf: emptyMetadataURL), emptyMetadata)
        checkTrue(try fm.contentsOfDirectory(atPath: library.logoDirectory.path).isEmpty)
        checkEqual(try Data(contentsOf: preferences), previousPreferences)
        guard sqlite3_exec(database, "DROP TRIGGER reject_metadata_restore", nil, nil, nil) == SQLITE_OK else {
            throw RecordiError("Could not remove metadata restore failure fixture.")
        }
        checkEqual(try TranscriptMetadataRestore.restore(folder: paths.transcripts, paths: restored, store: library).meetingCount, 1)
    }
}
