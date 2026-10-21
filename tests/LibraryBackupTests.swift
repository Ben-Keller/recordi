import Foundation
import SQLite3
import RecordiCore

private struct BackupFixtureCompletion: Codable {
    let source: Source
    let completed: Date
    let outputs: [String]
}

extension CoreTests {
    private func backupFixture() throws -> (store: LibraryStore, audio: URL, transcript: URL, project: LibraryProject) {
        let recording = try audio("20261021 090000 Recording.wav")
        let original = paths.transcripts.appendingPathComponent("20261021 090000 Recording.txt")
        try Data("Maya: The Atlas launch is on Friday. Ben will prepare the release notes.".utf8).write(to: original)
        let source = try Source(recording, paths: paths)
        try atomic(BackupFixtureCompletion(source: source, completed: Date(), outputs: ["txt"]),
                   to: JobStore(paths).marker(source))
        let library = try LibraryStore(paths: paths)
        try library.syncFiles()
        let meeting = try unwrap(library.meetings().first)
        let logoName = "atlas.png"
        // Logo backup preserves bytes; image decoding is tested by the library UI separately.
        try Data("test project logo".utf8).write(to: library.logoDirectory.appendingPathComponent(logoName))
        let project = LibraryProject(name: "Atlas", colorHex: "#4466AA", symbol: "sparkles",
                                     logoFilename: logoName, notes: "A small product launch")
        try library.saveProject(project)
        try library.requestSummary(id: meeting.id)
        _ = try library.nextPendingSummary()
        try library.applyEnrichment(id: meeting.id, enrichment: LibraryEnrichment(title: "Atlas launch",
            summary: "The launch is on Friday, with release notes from Ben.", projectID: project.id,
            mentionedPeople: ["Avery"], decisions: [LibraryInsight(text: "Launch Friday", evidence: "The Atlas launch is on Friday.")],
            actions: [LibraryInsight(text: "Prepare release notes", evidence: "Ben will prepare the release notes.")],
            description: "Launch planning", attendees: ["Maya", "Ben"], tags: ["launch", "planning"]),
            sourceHash: meeting.transcriptHash)
        let enriched = try unwrap(library.meetings().first)
        try library.updateDetails(id: enriched.id, title: "My Atlas launch notes", projectID: project.id,
                                  attendees: enriched.attendees, context: "Pilot release", summary: enriched.summary)
        try library.togglePin(id: meeting.id)
        let renamed = paths.transcripts.appendingPathComponent("Atlas launch notes.txt")
        try fm.moveItem(at: original, to: renamed)
        try library.syncFiles()
        try Data(#"{"hasAPIKey":true,"automaticSummaries":true,"automationVersion":1,"model":"gpt-4.1-mini"}"#.utf8)
            .write(to: library.directory.appendingPathComponent("preferences.json"))
        return (library, recording, renamed, project)
    }

    private func backupDestination(_ name: String = "Recordi Backups") -> URL { root.appendingPathComponent(name) }

    private func backupManifest(_ snapshot: URL) throws -> BackupManifest {
        try readJSON(BackupManifest.self, snapshot.appendingPathComponent("manifest.json"))
    }

    private func backupFile(_ file: BackupFile, snapshot: URL) -> URL {
        snapshot.deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent(file.blobPath)
    }

    private func publishedSnapshots(_ destination: URL) -> [URL] {
        guard let files = fm.enumerator(at: destination, includingPropertiesForKeys: nil) else { return [] }
        return files.compactMap { ($0 as? URL) }.filter {
            $0.lastPathComponent == "manifest.json" && $0.deletingLastPathComponent().deletingLastPathComponent().lastPathComponent == "snapshots"
        }.map { $0.deletingLastPathComponent() }
    }

    private func hasPartiallyCopiedBackupFile(_ destination: URL) -> Bool {
        guard let files = fm.enumerator(at: destination, includingPropertiesForKeys: nil) else { return false }
        for case let file as URL in files where file.deletingLastPathComponent().lastPathComponent == "objects" && file.lastPathComponent.hasPrefix(".pending-") {
            if let size = (try? fm.attributesOfItem(atPath: file.path)[.size]) as? NSNumber, size.int64Value > 0 { return true }
        }
        return false
    }

    private func emptyRestore(_ name: String) throws -> (Paths, LibraryStore) {
        let destination = Paths(home: root.appendingPathComponent(name))
        try destination.create()
        return (destination, try LibraryStore(paths: destination))
    }

    private func sqliteSnapshotMeetings(_ file: URL) throws -> [LibraryMeeting] {
        var database: OpaquePointer?
        guard sqlite3_open_v2(file.path, &database, SQLITE_OPEN_READONLY, nil) == SQLITE_OK else {
            if let database { sqlite3_close(database) }
            throw RecordiError("Could not open snapshot database.")
        }
        defer { sqlite3_close(database) }
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(database, "SELECT payload FROM meetings", -1, &statement, nil) == SQLITE_OK else {
            throw RecordiError("Could not read snapshot meetings.")
        }
        defer { sqlite3_finalize(statement) }
        var rows: [LibraryMeeting] = []
        while sqlite3_step(statement) == SQLITE_ROW {
            let string = String(cString: sqlite3_column_text(statement, 0))
            rows.append(try JSONDecoder().decode(LibraryMeeting.self, from: Data(string.utf8)))
        }
        return rows
    }

    func testBackupCapturesLiveLibraryAndOnlyFinishedFiles() throws {
        let fixture = try backupFixture()
        let inProgress = paths.audio.appendingPathComponent("In Progress")
        try fm.createDirectory(at: inProgress, withIntermediateDirectories: true)
        let ignored = [paths.model, paths.support.appendingPathComponent("api-key.txt"),
                       paths.logs.appendingPathComponent("diagnostics.log"),
                       paths.commands.appendingPathComponent("command.json"),
                       paths.state.appendingPathComponent("process.pid"),
                       paths.queue.appendingPathComponent("old-work.tmp"),
                       inProgress.appendingPathComponent("unfinished.wav"),
                       paths.audio.appendingPathComponent("recording.tmp"),
                       paths.transcripts.appendingPathComponent("unfinished.txt.tmp")]
        for file in ignored { try Data("excluded-private-fixture".utf8).write(to: file) }
        checkTrue(fm.fileExists(atPath: fixture.store.databaseURL.path + "-wal"))
        let before = try fixture.store.meetings()
        let result = try LibraryBackup.run(paths: paths, store: fixture.store, destination: backupDestination(),
            deviceID: UUID().uuidString, deviceName: "Test Mac")
        let snapshot = try unwrap(result.snapshotURL)
        checkFalse(result.skippedUnchanged)
        let manifest = try backupManifest(snapshot)
        checkEqual(Set(manifest.files.map(\.relativePath)), Set([
            "recordings/20261021 090000 Recording.wav", "transcripts/Atlas launch notes.txt"
        ]))
        checkTrue(Set(manifest.metadata.map(\.relativePath)).isSuperset(of:
            ["library.sqlite", "library.json", "preferences.json", "completions.json", "Logos/atlas.png"]))
        checkEqual(try sqliteSnapshotMeetings(snapshot.appendingPathComponent("library.sqlite")), before)
        let archive = try readJSON(LibraryArchive.self, snapshot.appendingPathComponent("library.json"))
        checkEqual(archive.meetings, before)
        checkEqual(archive.projects, [fixture.project])
        checkEqual(try readJSON([Completion].self, snapshot.appendingPathComponent("completions.json")).count, 1)
        for file in manifest.files {
            checkEqual(try Data(contentsOf: backupFile(file, snapshot: snapshot)),
                       try Data(contentsOf: paths.recordi.appendingPathComponent(file.relativePath)))
        }
        checkEqual(try Data(contentsOf: snapshot.appendingPathComponent("Logos/atlas.png")), Data("test project logo".utf8))
        let allFiles = fm.enumerator(at: backupDestination(), includingPropertiesForKeys: [.isRegularFileKey])!
        for case let file as URL in allFiles where (try? file.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true {
            checkFalse(try Data(contentsOf: file).range(of: Data("excluded-private-fixture".utf8)) != nil)
        }
        checkEqual(try fixture.store.meetings(), before)
    }

    func testBackupIsIncrementalAndEarlierSnapshotsSurviveChanges() throws {
        let fixture = try backupFixture()
        let device = UUID().uuidString
        let destination = backupDestination()
        let first = try LibraryBackup.run(paths: paths, store: fixture.store, destination: destination, deviceID: device, deviceName: "Test Mac")
        let snapshot = try unwrap(first.snapshotURL)
        let firstManifest = try backupManifest(snapshot)
        let originalText = try Data(contentsOf: fixture.transcript)
        let firstAudio = try unwrap(firstManifest.files.first { $0.relativePath.hasPrefix("recordings/") })
        let objectDate = try fm.attributesOfItem(atPath: backupFile(firstAudio, snapshot: snapshot).path)[.modificationDate] as? Date
        let unchanged = try LibraryBackup.run(paths: paths, store: fixture.store, destination: destination, deviceID: device, deviceName: "Test Mac")
        checkTrue(unchanged.skippedUnchanged)
        checkEqual(unchanged.copiedFiles, 0)
        checkEqual(publishedSnapshots(destination).count, 1)
        var updatedProject = fixture.project
        updatedProject.notes = "Updated project guidance"
        try fixture.store.saveProject(updatedProject)
        let metadataOnly = try LibraryBackup.run(paths: paths, store: fixture.store, destination: destination, deviceID: device, deviceName: "Test Mac")
        checkFalse(metadataOnly.skippedUnchanged)
        checkEqual(metadataOnly.copiedFiles, 0)
        let renamed = paths.transcripts.appendingPathComponent("Renamed again.txt")
        try fm.moveItem(at: fixture.transcript, to: renamed)
        try Data("Updated: The Atlas launch is now Monday.".utf8).write(to: renamed, options: .atomic)
        try fixture.store.syncFiles()
        let second = try LibraryBackup.run(paths: paths, store: fixture.store, destination: destination, deviceID: device, deviceName: "Test Mac")
        let secondSnapshot = try unwrap(second.snapshotURL)
        let secondManifest = try backupManifest(secondSnapshot)
        checkFalse(second.skippedUnchanged)
        checkEqual(second.copiedFiles, 1)
        checkEqual(secondManifest.files.first { $0.relativePath.hasPrefix("recordings/") }?.blobPath, firstAudio.blobPath)
        checkEqual(try fm.attributesOfItem(atPath: backupFile(firstAudio, snapshot: snapshot).path)[.modificationDate] as? Date, objectDate)
        checkTrue(secondManifest.files.contains { $0.relativePath == "transcripts/Renamed again.txt" })
        // Removing local originals must not destroy the older, independently restorable snapshot.
        try fm.removeItem(at: renamed)
        try fm.removeItem(at: fixture.audio)
        let (restored, restoredStore) = try emptyRestore("another user with spaces")
        let restoredResult = try BackupRestore.restore(snapshot: snapshot, paths: restored, store: restoredStore)
        checkEqual(restoredResult.meetingCount, 1)
        checkEqual(try Data(contentsOf: restored.transcripts.appendingPathComponent("Atlas launch notes.txt")), originalText)
        checkTrue(fm.fileExists(atPath: restored.audio.appendingPathComponent(fixture.audio.lastPathComponent).path))
        // Prune old metadata versions only; even an unreferenced audio object stays available.
        for _ in 0..<8 {
            _ = try LibraryBackup.run(paths: paths, store: fixture.store, destination: destination,
                                      deviceID: device, deviceName: "Test Mac", force: true)
        }
        checkEqual(publishedSnapshots(destination).count, 10)
        checkFalse(fm.fileExists(atPath: snapshot.path))
        checkTrue(fm.fileExists(atPath: backupFile(firstAudio, snapshot: snapshot).path))
    }

    func testBackupCancellationAndUnsafeSourcesDoNotPublish() throws {
        let fixture = try backupFixture()
        let destination = backupDestination()
        let device = UUID().uuidString
        var cancelledDuringCopy = false
        checkThrows(try LibraryBackup.run(paths: paths, store: fixture.store, destination: destination,
            deviceID: device, deviceName: "Test Mac", isCancelled: {
                if self.hasPartiallyCopiedBackupFile(destination) { cancelledDuringCopy = true }
                return cancelledDuringCopy
            }))
        checkTrue(cancelledDuringCopy)
        checkTrue(publishedSnapshots(destination).isEmpty)
        let original = try Data(contentsOf: fixture.audio)
        var sourceChanged = false
        var mutationError: Error?
        checkThrows(try LibraryBackup.run(paths: paths, store: fixture.store, destination: destination,
            deviceID: device, deviceName: "Test Mac", isCancelled: {
                if !sourceChanged && self.hasPartiallyCopiedBackupFile(destination) {
                    sourceChanged = true
                    do { try fm.setAttributes([.modificationDate: Date().addingTimeInterval(30)], ofItemAtPath: fixture.audio.path) }
                    catch { mutationError = error }
                }
                return false
            }))
        checkTrue(sourceChanged)
        checkNil(mutationError)
        checkTrue(publishedSnapshots(destination).isEmpty)
        let outside = root.appendingPathComponent("Outside.wav")
        try original.write(to: outside)
        let symbolic = paths.audio.appendingPathComponent("Unsafe.wav")
        try fm.createSymbolicLink(at: symbolic, withDestinationURL: outside)
        checkThrows(try LibraryBackup.run(paths: paths, store: fixture.store, destination: destination,
            deviceID: device, deviceName: "Test Mac"))
        checkTrue(publishedSnapshots(destination).isEmpty)
        checkEqual(try Data(contentsOf: fixture.audio), original)
        checkThrows(try LibraryBackup.run(paths: paths, store: fixture.store, destination: paths.recordi,
            deviceID: device, deviceName: "Test Mac"))
        checkThrows(try LibraryBackup.run(paths: paths, store: fixture.store, destination: paths.support,
            deviceID: device, deviceName: "Test Mac"))
    }

    func testBackupRestorePreservesOrganizationAndRenamedCompletion() throws {
        let fixture = try backupFixture()
        let original = try unwrap(fixture.store.meetings().first)
        let result = try LibraryBackup.run(paths: paths, store: fixture.store, destination: backupDestination(),
            deviceID: UUID().uuidString, deviceName: "First Mac")
        let snapshot = try unwrap(result.snapshotURL)
        let (restored, store) = try emptyRestore("Different Mac User ü")
        try fm.createDirectory(at: restored.audio.appendingPathComponent("In Progress"), withIntermediateDirectories: true)
        let restoredResult = try BackupRestore.restore(snapshot: snapshot, paths: restored, store: store)
        checkEqual(restoredResult.meetingCount, 1)
        let meeting = try unwrap(store.meetings().first)
        checkEqual(meeting.id, original.id)
        checkEqual(meeting.title, original.title)
        checkEqual(meeting.projectID, original.projectID)
        checkTrue(meeting.isPinned)
        checkEqual(meeting.attendees, original.attendees)
        checkEqual(meeting.mentionedPeople, original.mentionedPeople)
        checkEqual(meeting.description, original.description)
        checkEqual(meeting.tags, original.tags)
        checkEqual(meeting.summary, original.summary)
        checkEqual(meeting.context, original.context)
        checkEqual(meeting.decisions, original.decisions)
        checkEqual(meeting.actions, original.actions)
        checkEqual(meeting.manualFields, original.manualFields)
        checkEqual(try store.projects(), [fixture.project])
        checkEqual(meeting.audioPath, restored.audio.appendingPathComponent(fixture.audio.lastPathComponent).path)
        checkEqual(meeting.transcriptPath, restored.transcripts.appendingPathComponent(fixture.transcript.lastPathComponent).path)
        checkEqual(try store.syncFiles(), 0)
        checkEqual(try store.meetings(query: "Pilot release").map(\.id), [original.id])
        let audio = restored.audio.appendingPathComponent(fixture.audio.lastPathComponent)
        let source = try Source(audio, paths: restored)
        checkTrue(JobStore(restored).successful(source))
        checkFalse(try JobStore(restored).enqueue(audio))
        checkTrue(try JobStore(restored).jobs().isEmpty)
        checkFalse(fm.fileExists(atPath: restored.transcripts.appendingPathComponent(source.basename + ".txt").path))
        let prefs = try JSONSerialization.jsonObject(with: Data(contentsOf: store.directory.appendingPathComponent("preferences.json"))) as! [String: Any]
        checkEqual(prefs["hasAPIKey"] as? Bool, false)
        checkEqual(prefs["automaticSummaries"] as? Bool, false)
        checkEqual(prefs["model"] as? String, "gpt-4.1-mini")
        checkFalse(fm.fileExists(atPath: restored.model.path))
    }

    func testBackupRestoreRefusesNonemptyDestinationsWithoutChanges() throws {
        let fixture = try backupFixture()
        let result = try LibraryBackup.run(paths: paths, store: fixture.store, destination: backupDestination(),
            deviceID: UUID().uuidString, deviceName: "Test Mac")
        let snapshot = try unwrap(result.snapshotURL)
        for kind in ["project", "transcript", "audio", "completion", "queue", "meeting", "unfinished recording"] {
            let (restored, store) = try emptyRestore("Existing " + kind)
            var sentinel: URL?
            switch kind {
            case "project": try store.saveProject(LibraryProject(name: "Keep this project"))
            case "transcript", "meeting": sentinel = restored.transcripts.appendingPathComponent("Keep.txt")
            case "audio": sentinel = restored.audio.appendingPathComponent("Keep.wav")
            case "unfinished recording":
                let staging = restored.audio.appendingPathComponent("In Progress")
                try fm.createDirectory(at: staging, withIntermediateDirectories: true)
                sentinel = staging.appendingPathComponent("Keep.wav")
            case "completion": sentinel = restored.completions.appendingPathComponent("Keep.recordi-complete.json")
            default: sentinel = restored.queue.appendingPathComponent("keep.json")
            }
            if let sentinel { try Data("Keep existing data".utf8).write(to: sentinel) }
            if kind == "meeting" {
                try store.syncFiles()
                try fm.removeItem(at: sentinel!); sentinel = nil
            }
            let meetings = try store.meetings(), projects = try store.projects()
            checkThrows(try BackupRestore.restore(snapshot: snapshot, paths: restored, store: store))
            checkEqual(try store.meetings(), meetings)
            checkEqual(try store.projects(), projects)
            if let sentinel { checkEqual(try Data(contentsOf: sentinel), Data("Keep existing data".utf8)) }
            checkFalse(fm.fileExists(atPath: restored.audio.appendingPathComponent(fixture.audio.lastPathComponent).path))
        }
    }

    func testBackupRestoreRejectsTamperingAndPathTraversal() throws {
        let fixture = try backupFixture()
        let result = try LibraryBackup.run(paths: paths, store: fixture.store, destination: backupDestination(),
            deviceID: UUID().uuidString, deviceName: "Test Mac")
        let snapshot = try unwrap(result.snapshotURL)
        let manifest = try backupManifest(snapshot)
        let blob = backupFile(try unwrap(manifest.files.first), snapshot: snapshot)
        let blobBytes = try Data(contentsOf: blob)
        try Data("corrupt download".utf8).write(to: blob)
        let (restored, store) = try emptyRestore("Validation destination")
        checkThrows(try BackupRestore.restore(snapshot: snapshot, paths: restored, store: store))
        checkTrue(try store.meetings().isEmpty)
        checkTrue(try fm.contentsOfDirectory(atPath: restored.audio.path).isEmpty)
        try blobBytes.write(to: blob)
        let redirected = root.appendingPathComponent("External backup object")
        try fm.moveItem(at: blob, to: redirected)
        try fm.createSymbolicLink(at: blob, withDestinationURL: redirected)
        checkThrows(try BackupRestore.restore(snapshot: snapshot, paths: restored, store: store))
        try fm.removeItem(at: blob)
        try fm.moveItem(at: redirected, to: blob)
        let metadata = snapshot.appendingPathComponent("library.json")
        let metadataBytes = try Data(contentsOf: metadata)
        try Data("{}".utf8).write(to: metadata)
        checkThrows(try BackupRestore.restore(snapshot: snapshot, paths: restored, store: store))
        try metadataBytes.write(to: metadata)
        let manifestURL = snapshot.appendingPathComponent("manifest.json")
        let manifestBytes = try Data(contentsOf: manifestURL)
        for (key, malicious) in [("relativePath", "../escape.wav"), ("relativePath", "/tmp/escape.wav"),
                                 ("blobPath", "../../escape.wav")] {
            var json = try JSONSerialization.jsonObject(with: manifestBytes) as! [String: Any]
            var files = json["files"] as! [[String: Any]]
            files[0][key] = malicious; json["files"] = files
            try JSONSerialization.data(withJSONObject: json).write(to: manifestURL)
            checkThrows(try BackupRestore.restore(snapshot: snapshot, paths: restored, store: store))
            checkTrue(try store.meetings().isEmpty)
            checkTrue(try fm.contentsOfDirectory(atPath: restored.audio.path).isEmpty)
            checkTrue(try fm.contentsOfDirectory(atPath: restored.transcripts.path).isEmpty)
        }
        try manifestBytes.write(to: manifestURL)
        checkEqual(try BackupRestore.restore(snapshot: snapshot, paths: restored, store: store).meetingCount, 1)
    }

    func testBackupRestoreRollsBackFailedDatabaseImport() throws {
        let fixture = try backupFixture()
        let result = try LibraryBackup.run(paths: paths, store: fixture.store, destination: backupDestination(),
            deviceID: UUID().uuidString, deviceName: "Test Mac")
        let snapshot = try unwrap(result.snapshotURL)
        let manifestBytes = try Data(contentsOf: snapshot.appendingPathComponent("manifest.json"))
        let (restored, store) = try emptyRestore("Rollback destination")
        let preferences = store.directory.appendingPathComponent("preferences.json")
        let previousPreferences = Data(#"{"hasAPIKey":false,"automaticSummaries":false,"model":"keep-existing-setting"}"#.utf8)
        try previousPreferences.write(to: preferences)
        var database: OpaquePointer?
        guard sqlite3_open_v2(store.databaseURL.path, &database, SQLITE_OPEN_READWRITE, nil) == SQLITE_OK else {
            if let database { sqlite3_close(database) }
            throw RecordiError("Could not open restore fixture database.")
        }
        defer { sqlite3_close(database) }
        guard sqlite3_exec(database, "CREATE TRIGGER reject_restore BEFORE INSERT ON meetings BEGIN SELECT RAISE(ABORT, 'simulated database write failure'); END", nil, nil, nil) == SQLITE_OK else {
            throw RecordiError("Could not install restore failure fixture.")
        }
        checkThrows(try BackupRestore.restore(snapshot: snapshot, paths: restored, store: store))
        checkTrue(try store.meetings().isEmpty)
        checkTrue(try store.projects().isEmpty)
        for folder in [restored.audio, restored.transcripts, restored.completions, store.logoDirectory] {
            checkTrue(try fm.contentsOfDirectory(atPath: folder.path).isEmpty)
        }
        checkEqual(try Data(contentsOf: preferences), previousPreferences)
        checkEqual(try Data(contentsOf: snapshot.appendingPathComponent("manifest.json")), manifestBytes)
        checkEqual(sqlite3_exec(database, "DROP TRIGGER reject_restore", nil, nil, nil), SQLITE_OK)
        checkEqual(try BackupRestore.restore(snapshot: snapshot, paths: restored, store: store).meetingCount, 1)
    }
}
