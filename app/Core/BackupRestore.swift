import Foundation
import CryptoKit
import Darwin

public struct BackupRestoreResult {
    public let meetingCount: Int
    public let fileCount: Int
}

/// A restore is deliberately limited to a fresh library. Files are checked and
/// staged before any are installed; the live SQLite database is never replaced.
public enum BackupRestore {
    public static func restore(snapshot: URL, paths: Paths, store: LibraryStore) throws -> BackupRestoreResult {
        let archive = try validated(snapshot: snapshot)
        guard store.paths.home.standardizedFileURL == paths.home.standardizedFileURL else {
            throw RecordiError("The restore destination does not match this meeting library.")
        }
        try requireEmpty(paths: paths, store: store)
        try requireIdle(paths: paths)
        let workerLock = try FileLock(paths.state.appendingPathComponent("worker.lock"))
        defer { withExtendedLifetime(workerLock) {} }
        let queueLock = try FileLock(paths.state.appendingPathComponent("queue.lock"))
        defer { withExtendedLifetime(queueLock) {} }
        try requireEmpty(paths: paths, store: store)

        var meetings = archive.library.meetings
        var projects = archive.library.projects
        let originalPaths = Paths(home: URL(fileURLWithPath: archive.manifest.sourceHome, isDirectory: true))
        for i in meetings.indices {
            meetings[i].audioPath = try remap(meetings[i].audioPath, from: originalPaths.audio, to: paths.audio,
                                               extensions: ["mp3", "flac", "wav", "m4a"])
            meetings[i].transcriptPath = try remap(meetings[i].transcriptPath, from: originalPaths.transcripts,
                                                    to: paths.transcripts, extensions: ["txt"])
            // Inodes, creation dates, and paths belong to the original Mac. The
            // next scan must match by the restored path before recording new IDs.
            meetings[i].audioIdentity = nil; meetings[i].transcriptIdentity = nil
            meetings[i].audioStamp = nil; meetings[i].transcriptStamp = nil
            if ["pending", "running"].contains(meetings[i].summaryState) {
                meetings[i].summaryState = meetings[i].summary == nil ? "none" : "complete"
                meetings[i].summaryError = nil
            }
            meetings[i].summaryAutomatic = false
        }
        for i in projects.indices {
            if let name = projects[i].logoFilename, archive.metadata["Logos/" + name] == nil {
                projects[i].logoFilename = nil
            }
        }
        let stage = paths.support.appendingPathComponent(".restore-" + UUID().uuidString, isDirectory: true)
        try fm.createDirectory(at: stage, withIntermediateDirectories: false,
                               attributes: [.posixPermissions: 0o700])
        defer { try? fm.removeItem(at: stage) }
        var staged: [(URL, URL)] = []
        for file in archive.manifest.files {
            let temporary = stage.appendingPathComponent(file.relativePath)
            try fm.createDirectory(at: temporary.deletingLastPathComponent(), withIntermediateDirectories: true)
            try fm.copyItem(at: archive.sources[file.relativePath]!, to: temporary)
            try verify(temporary, size: file.size, hash: file.sha256)
            try fm.setAttributes([.modificationDate: file.modified, .posixPermissions: 0o600], ofItemAtPath: temporary.path)
            let destination = file.relativePath.hasPrefix("recordings/")
                ? paths.audio.appendingPathComponent(temporary.lastPathComponent)
                : paths.transcripts.appendingPathComponent(temporary.lastPathComponent)
            staged.append((temporary, destination))
        }
        for entry in archive.manifest.metadata where entry.relativePath.hasPrefix("Logos/") {
            let temporary = stage.appendingPathComponent(entry.relativePath)
            try fm.createDirectory(at: temporary.deletingLastPathComponent(), withIntermediateDirectories: true)
            try fm.copyItem(at: archive.metadata[entry.relativePath]!, to: temporary)
            try verify(temporary, size: entry.size, hash: entry.sha256)
            try fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: temporary.path)
            staged.append((temporary, store.logoDirectory.appendingPathComponent(temporary.lastPathComponent)))
        }
        let preferences = store.directory.appendingPathComponent("preferences.json")
        let previousPreferences: Data?
        if fm.fileExists(atPath: preferences.path) {
            try requireRegular(preferences)
            previousPreferences = try Data(contentsOf: preferences)
        } else { previousPreferences = nil }
        let restoredPreferences = archive.preferences

        // This second check catches changes made while a large audio copy was
        // staging. The caller also holds the app's recording/import idle gate.
        try requireEmpty(paths: paths, store: store)
        try requireIdle(paths: paths)
        var installed: [URL] = []
        var wrotePreferences = false
        do {
            for (temporary, destination) in staged {
                try fm.moveItem(at: temporary, to: destination)
                installed.append(destination)
            }
            let byPath = Dictionary(uniqueKeysWithValues: archive.manifest.files.map { ($0.relativePath, $0) })
            var markerNames = Set<String>()
            for completion in archive.completions {
                guard completion.outputs == ["txt"],
                      let path = try remap(completion.source.path, from: originalPaths.audio, to: paths.audio,
                                           extensions: ["mp3", "flac", "wav", "m4a"]),
                      let file = byPath["recordings/" + URL(fileURLWithPath: path).lastPathComponent],
                      file.size == completion.source.size,
                      abs(file.modified.timeIntervalSince1970 - completion.source.modified) < 0.000001 else { continue }
                // A stale marker must not make changed audio look transcribed.
                guard completion.source.id == digest(Data(completion.source.path.utf8)) else { continue }
                let source = try Source(URL(fileURLWithPath: path), paths: paths)
                let marker = JobStore(paths).marker(source)
                guard markerNames.insert(marker.lastPathComponent.lowercased()).inserted else {
                    throw RecordiError("This backup has conflicting transcription completion records.")
                }
                // Register first so an atomic-write failure can be rolled back.
                installed.append(marker)
                try atomic(Completion(source: source, completed: completion.completed, outputs: ["txt"]), to: marker)
            }
            wrotePreferences = true
            try restoredPreferences.write(to: preferences, options: .atomic)
            try store.restoreArchive(meetings: meetings, projects: projects)
        } catch {
            var failures: [String] = []
            if wrotePreferences {
                do {
                    if let previousPreferences { try previousPreferences.write(to: preferences, options: .atomic) }
                    else if fm.fileExists(atPath: preferences.path) { try fm.removeItem(at: preferences) }
                } catch { failures.append("settings") }
            }
            for file in installed.reversed() where fm.fileExists(atPath: file.path) {
                do { try fm.removeItem(at: file) }
                catch { failures.append(file.lastPathComponent) }
            }
            if !failures.isEmpty {
                throw RecordiError("Restore did not finish: \(error.localizedDescription) Some newly copied files could not be removed: \(failures.joined(separator: ", ")). The backup is unchanged.")
            }
            throw error
        }
        return BackupRestoreResult(meetingCount: meetings.count, fileCount: archive.manifest.files.count)
    }

    private struct ValidatedArchive {
        let manifest: BackupManifest
        let library: LibraryArchive
        let completions: [Completion]
        let sources: [String: URL]
        let metadata: [String: URL]
        let preferences: Data
    }

    private static func validated(snapshot: URL) throws -> ValidatedArchive {
        let snapshot = snapshot.standardizedFileURL
        guard snapshot.isFileURL, snapshot.deletingLastPathComponent().lastPathComponent == "snapshots" else {
            throw RecordiError("Choose a dated Recordi backup folder inside the snapshots folder.")
        }
        let device = snapshot.deletingLastPathComponent().deletingLastPathComponent()
        try requireDirectory(device)
        try requireDirectory(snapshot.deletingLastPathComponent())
        try requireDirectory(snapshot)
        let manifestURL = snapshot.appendingPathComponent("manifest.json")
        try requireRegular(manifestURL)
        let manifest = try readJSON(BackupManifest.self, manifestURL)
        guard manifest.version == 1 else { throw RecordiError("This backup needs a different version of Recordi.") }
        let home = URL(fileURLWithPath: manifest.sourceHome, isDirectory: true)
        guard manifest.sourceHome.hasPrefix("/"), !manifest.sourceHome.contains("\0"),
              home.standardizedFileURL.path == manifest.sourceHome,
              UUID(uuidString: manifest.deviceID) != nil else { throw RecordiError("The backup manifest is not valid.") }

        var sources: [String: URL] = [:]
        var sourceNames = Set<String>()
        for file in manifest.files {
            let components = file.relativePath.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
            guard components.count == 2, ["recordings", "transcripts"].contains(components[0]),
                  safeName(components[1]), validDigest(file.sha256), file.size >= 0,
                  file.modified.timeIntervalSince1970.isFinite else { throw invalidPath() }
            let ext = URL(fileURLWithPath: components[1]).pathExtension.lowercased()
            let blobExtension = URL(fileURLWithPath: file.blobPath).pathExtension
            guard (components[0] == "recordings" ? ["mp3", "flac", "wav", "m4a"].contains(ext) && file.size > 0 : ext == "txt"),
                  ["mp3", "flac", "wav", "txt", "m4a"].contains(blobExtension),
                  file.blobPath == "objects/" + file.sha256 + "." + blobExtension,
                  sourceNames.insert(file.relativePath.lowercased()).inserted else { throw invalidPath() }
            try requireDirectory(device.appendingPathComponent("objects", isDirectory: true))
            let url = device.appendingPathComponent(file.blobPath)
            try verify(url, size: file.size, hash: file.sha256)
            sources[file.relativePath] = url
        }
        var metadata: [String: URL] = [:]
        var metadataNames = Set<String>()
        for file in manifest.metadata {
            let components = file.relativePath.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
            let isLogo = components.count == 2 && components[0] == "Logos" && safeName(components[1])
            guard ["library.sqlite", "library.json", "completions.json", "preferences.json"].contains(file.relativePath) || isLogo,
                  validDigest(file.sha256), file.size >= 0,
                  metadataNames.insert(file.relativePath.lowercased()).inserted else { throw invalidPath() }
            if isLogo { try requireDirectory(snapshot.appendingPathComponent("Logos", isDirectory: true)) }
            let url = snapshot.appendingPathComponent(file.relativePath)
            try verify(url, size: file.size, hash: file.sha256)
            metadata[file.relativePath] = url
        }
        guard let libraryURL = metadata["library.json"], metadata["library.sqlite"] != nil,
              let completionsURL = metadata["completions.json"] else {
            throw RecordiError("This backup is missing its meeting library or transcription records.")
        }
        let metadataEntries = Dictionary(uniqueKeysWithValues: manifest.metadata.map { ($0.relativePath, $0) })
        let library = try JSONDecoder().decode(LibraryArchive.self, from: verifiedData(libraryURL, entry: metadataEntries["library.json"]!))
        let completions = try JSONDecoder().decode([Completion].self, from: verifiedData(completionsURL, entry: metadataEntries["completions.json"]!))
        guard Set(library.meetings.map(\.id)).count == library.meetings.count,
              Set(library.projects.map(\.id)).count == library.projects.count,
              library.meetings.allSatisfy({ !$0.id.isEmpty }), library.projects.allSatisfy({ !$0.id.isEmpty }) else {
            throw RecordiError("This backup contains conflicting meeting library entries.")
        }
        let oldPaths = Paths(home: home)
        var audioPaths = Set<String>(), textPaths = Set<String>()
        let projectIDs = Set(library.projects.map(\.id))
        for meeting in library.meetings {
            _ = try remap(meeting.audioPath, from: oldPaths.audio, to: oldPaths.audio, extensions: ["mp3", "flac", "wav", "m4a"])
            _ = try remap(meeting.transcriptPath, from: oldPaths.transcripts, to: oldPaths.transcripts, extensions: ["txt"])
            if let path = meeting.audioPath, !audioPaths.insert(path.lowercased()).inserted { throw invalidPath() }
            if let path = meeting.transcriptPath, !textPaths.insert(path.lowercased()).inserted { throw invalidPath() }
            if let id = meeting.projectID, !projectIDs.contains(id) {
                throw RecordiError("A meeting in this backup refers to a missing project.")
            }
        }
        for project in library.projects {
            guard !project.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                  project.colorHex.range(of: "^#[0-9A-Fa-f]{6}$", options: .regularExpression) != nil else {
                throw RecordiError("This backup contains an invalid project.")
            }
            if let logo = project.logoFilename, !safeName(logo) { throw invalidPath() }
        }
        for completion in completions {
            _ = try remap(completion.source.path, from: oldPaths.audio, to: oldPaths.audio, extensions: ["mp3", "flac", "wav", "m4a"])
        }
        // Parse before creating staging folders, including optional preferences.
        let savedPreferences = try metadata["preferences.json"].map { try verifiedData($0, entry: metadataEntries["preferences.json"]!) }
        let preferences = try preferenceData(savedPreferences)
        return ValidatedArchive(manifest: manifest, library: library, completions: completions, sources: sources,
                                metadata: metadata, preferences: preferences)
    }

    private static func requireEmpty(paths: Paths, store: LibraryStore) throws {
        for directory in [paths.recordi, paths.support, paths.state, store.directory] { try requireDirectory(directory) }
        guard try store.meetings().isEmpty, try store.projects().isEmpty else { throw notEmpty() }
        for directory in [paths.audio, paths.transcripts, paths.completions, paths.queue, store.logoDirectory] {
            try requireDirectory(directory)
            for entry in try fm.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil) {
                if entry.lastPathComponent == ".DS_Store" { continue }
                // Capture leaves its empty staging folder behind after a recording.
                if directory == paths.audio && entry.lastPathComponent == "In Progress" {
                    try requireDirectory(entry)
                    guard try fm.contentsOfDirectory(at: entry, includingPropertiesForKeys: nil)
                        .allSatisfy({ $0.lastPathComponent == ".DS_Store" }) else { throw notEmpty() }
                } else { throw notEmpty() }
            }
        }
    }

    private static func requireIdle(paths: Paths) throws {
        let statusURL = paths.state.appendingPathComponent("capture-status.json")
        guard fm.fileExists(atPath: statusURL.path) else { return }
        guard let status = try? readJSON(AppRecordingStatus.self, statusURL), status.pid > 0 else {
            throw RecordiError("Recordi’s recording state is unknown. Restart Recordi before restoring a backup.")
        }
        if kill(status.pid, 0) != 0, errno == ESRCH { return }
        let age = Date().timeIntervalSince(status.updated)
        guard age >= -5, age < 10, status.reply.running == false, status.reply.error == nil else {
            throw RecordiError("Stop recording and wait for Recordi to finish before restoring a backup.")
        }
    }

    private static func remap(_ path: String?, from old: URL, to destination: URL, extensions: Set<String>) throws -> String? {
        guard let path else { return nil }
        let url = URL(fileURLWithPath: path)
        guard path.hasPrefix("/"), !path.contains("\0"), url.standardizedFileURL.path == path,
              [old.path, old.resolvingSymlinksInPath().path].contains(url.deletingLastPathComponent().path), safeName(url.lastPathComponent),
              extensions.contains(url.pathExtension.lowercased()) else { throw invalidPath() }
        return destination.appendingPathComponent(url.lastPathComponent).path
    }

    private static func preferenceData(_ data: Data?) throws -> Data {
        var model = "gpt-4.1-mini"
        if let data {
            guard let preferences = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
                throw RecordiError("This backup’s settings could not be read.")
            }
            if let saved = preferences["model"] as? String, !saved.isEmpty, saved.count <= 128 { model = saved }
        }
        // Only portable, non-secret settings are accepted. Restoring never opts
        // into sending transcripts to an AI service or enables another Mac's backup.
        return try JSONSerialization.data(withJSONObject: ["model": model, "hasAPIKey": false,
            "automaticSummaries": false, "automationVersion": 1], options: [.prettyPrinted, .sortedKeys])
    }

    private static func safeName(_ name: String) -> Bool {
        !name.isEmpty && name != "." && name != ".." && !name.hasPrefix(".") &&
        !name.contains("/") && !name.contains("\\") && !name.contains("\0")
    }
    private static func validDigest(_ value: String) -> Bool {
        value.count == 64 && value.utf8.allSatisfy { (48...57).contains($0) || (97...102).contains($0) }
    }
    private static func requireDirectory(_ url: URL) throws {
        guard try fm.attributesOfItem(atPath: url.path)[.type] as? FileAttributeType == .typeDirectory else { throw invalidPath() }
    }
    private static func requireRegular(_ url: URL) throws {
        guard try fm.attributesOfItem(atPath: url.path)[.type] as? FileAttributeType == .typeRegular else { throw invalidPath() }
    }
    private static func verify(_ url: URL, size: Int64, hash: String) throws {
        try requireRegular(url)
        guard let actual = try fm.attributesOfItem(atPath: url.path)[.size] as? NSNumber, actual.int64Value == size else {
            throw RecordiError("A backup file is incomplete: \(url.lastPathComponent). Wait for Google Drive to finish downloading it, then try again.")
        }
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        var hasher = SHA256()
        while let data = try handle.read(upToCount: 1024 * 1024), !data.isEmpty { hasher.update(data: data) }
        let actualHash = hasher.finalize().map { String(format: "%02x", $0) }.joined()
        guard actualHash == hash else { throw RecordiError("A backup file failed its integrity check: \(url.lastPathComponent). No recordings were restored.") }
    }
    private static func verifiedData(_ url: URL, entry: BackupMetadataFile) throws -> Data {
        try requireRegular(url)
        let data = try Data(contentsOf: url)
        guard Int64(data.count) == entry.size, digest(data) == entry.sha256 else {
            throw RecordiError("The backup changed while it was being read. Wait for it to finish syncing, then try again.")
        }
        return data
    }
    private static func digest(_ data: Data) -> String { SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined() }
    private static func invalidPath() -> RecordiError { RecordiError("This backup contains an invalid file path or symbolic link. Nothing was restored.") }
    private static func notEmpty() -> RecordiError { RecordiError("Restore requires an empty Recordi library. Existing recordings, transcripts, projects, and meetings were left untouched.") }
}
