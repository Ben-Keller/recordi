import Foundation
import Darwin

public struct TranscriptMetadataRestoreResult {
    public let meetingCount: Int
}

/// Restore portable meeting details from a copied transcripts folder. This is
/// recovery into an empty library, not merging two independently edited Macs.
public enum TranscriptMetadataRestore {
    public static func restore(folder: URL, paths: Paths, store: LibraryStore,
                               duringStartup: Bool = false) throws -> TranscriptMetadataRestoreResult {
        let source = folder.standardizedFileURL
        guard source.isFileURL, store.paths.home.standardizedFileURL == paths.home.standardizedFileURL else {
            throw RecordiError("Choose a local transcripts folder for this Recordi library.")
        }
        let inPlace = source.resolvingSymlinksInPath() == paths.transcripts.standardizedFileURL.resolvingSymlinksInPath()
        guard !duringStartup || inPlace else { throw RecordiError("Startup recovery can only use Recordi’s own transcripts folder.") }
        let archive = try validate(source)
        let workerLock = try FileLock(paths.state.appendingPathComponent("worker.lock"))
        defer { withExtendedLifetime(workerLock) {} }
        let queueLock = try FileLock(paths.state.appendingPathComponent("queue.lock"))
        defer { withExtendedLifetime(queueLock) {} }
        let previousEmptyMetadata = try requireEmpty(paths: paths, store: store, inPlace: inPlace)
        // Startup owns the app's loading gate before capture status is initialized.
        // Explicit restores still require a fresh, idle recording status.
        if !duringStartup { try requireIdle(paths) }

        var meetings = archive.document.library.meetings
        for i in meetings.indices {
            let name = meetings[i].transcriptPath!
            meetings[i].transcriptPath = paths.transcripts.appendingPathComponent(name).path
            meetings[i].transcriptText = String(data: archive.transcripts[name]!, encoding: .utf8)!
            meetings[i].audioPath = nil
            meetings[i].audioIdentity = nil; meetings[i].transcriptIdentity = nil
            meetings[i].audioStamp = nil; meetings[i].transcriptStamp = nil
            meetings[i].sourceWarning = nil; meetings[i].summaryError = nil
            meetings[i].summaryAutomatic = false
            if ["pending", "running", "failed"].contains(meetings[i].summaryState) {
                meetings[i].summaryState = meetings[i].summary == nil ? "none" : "complete"
            }
        }

        let stage = paths.support.appendingPathComponent(".metadata-restore-" + UUID().uuidString, isDirectory: true)
        try fm.createDirectory(at: stage, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        var preserveStage = false
        defer { if !preserveStage { try? fm.removeItem(at: stage) } }
        var staged: [(source: URL, destination: URL)] = []
        if !inPlace {
            for (name, data) in archive.transcripts.sorted(by: { $0.key < $1.key }) {
                let temporary = stage.appendingPathComponent(name)
                try data.write(to: temporary)
                staged.append((temporary, paths.transcripts.appendingPathComponent(name)))
            }
            let metadata = stage.appendingPathComponent("Metadata", isDirectory: true)
            try fm.createDirectory(at: metadata, withIntermediateDirectories: false)
            try archive.manifestData.write(to: metadata.appendingPathComponent("library.json"))
            if !archive.logos.isEmpty {
                let logos = metadata.appendingPathComponent("Logos", isDirectory: true)
                try fm.createDirectory(at: logos, withIntermediateDirectories: false)
                for (name, data) in archive.logos { try data.write(to: logos.appendingPathComponent(name)) }
            }
            staged.append((metadata, paths.transcripts.appendingPathComponent("Metadata", isDirectory: true)))
        }
        let stagedLogos = stage.appendingPathComponent("ProjectLogos", isDirectory: true)
        try fm.createDirectory(at: stagedLogos, withIntermediateDirectories: false)
        for (name, data) in archive.logos {
            let destination = store.logoDirectory.appendingPathComponent(name)
            if fm.fileExists(atPath: destination.path) {
                guard try regularData(destination) == data else {
                    throw RecordiError("A project logo already exists with different contents. The library was left untouched.")
                }
            } else {
                let temporary = stagedLogos.appendingPathComponent(name)
                try data.write(to: temporary)
                staged.append((temporary, destination))
            }
        }

        let preferences = store.directory.appendingPathComponent("preferences.json")
        let previousPreferences = fm.fileExists(atPath: preferences.path) ? try regularData(preferences) : nil
        var model = "gpt-4.1-mini"
        if let previousPreferences,
           let saved = try? JSONSerialization.jsonObject(with: previousPreferences) as? [String: Any],
           let value = saved["model"] as? String, !value.isEmpty, value.count <= 128 { model = value }
        let restoredPreferences = try JSONSerialization.data(withJSONObject: ["model": model, "hasAPIKey": false,
            "automaticSummaries": false, "automationVersion": 1], options: [.prettyPrinted, .sortedKeys])

        // Drive may still be downloading a folder. Never combine an earlier
        // manifest with files replaced during staging.
        try verifyUnchanged(archive, folder: source)
        guard previousEmptyMetadata == (try requireEmpty(paths: paths, store: store, inPlace: inPlace)) else { throw changed() }
        if !duringStartup { try requireIdle(paths) }
        var installed: [URL] = []
        var wrotePreferences = false
        var movedPreviousMetadata = false
        let metadataDestination = paths.transcripts.appendingPathComponent("Metadata", isDirectory: true)
        let previousMetadataFolder = stage.appendingPathComponent("PreviousMetadata", isDirectory: true)
        do {
            if previousEmptyMetadata != nil {
                try fm.moveItem(at: metadataDestination, to: previousMetadataFolder)
                movedPreviousMetadata = true
            }
            for entry in staged {
                try fm.moveItem(at: entry.source, to: entry.destination)
                installed.append(entry.destination)
            }
            wrotePreferences = true
            try restoredPreferences.write(to: preferences, options: .atomic)
            try store.restoreArchive(meetings: meetings, projects: archive.document.library.projects)
        } catch {
            var failures: [String] = []
            if wrotePreferences {
                do {
                    if let previousPreferences { try previousPreferences.write(to: preferences, options: .atomic) }
                    else if fm.fileExists(atPath: preferences.path) { try fm.removeItem(at: preferences) }
                } catch { failures.append("settings") }
            }
            for file in installed.reversed() {
                do { try fm.removeItem(at: file) }
                catch { failures.append(file.lastPathComponent) }
            }
            if movedPreviousMetadata {
                do { try fm.moveItem(at: previousMetadataFolder, to: metadataDestination) }
                catch {
                    preserveStage = true
                    failures.append("previous Metadata folder (preserved at \(previousMetadataFolder.path))")
                }
            }
            if !failures.isEmpty {
                throw RecordiError("Restore did not finish: \(error.localizedDescription) Some newly copied files could not be removed: \(failures.joined(separator: ", ")). The source folder is unchanged.")
            }
            throw error
        }
        return TranscriptMetadataRestoreResult(meetingCount: meetings.count)
    }

    private struct Archive {
        let document: TranscriptMetadataDocument
        let manifestData: Data
        let transcripts: [String: Data]
        let logos: [String: Data]
    }

    private static func validate(_ folder: URL) throws -> Archive {
        try requireDirectory(folder)
        let metadata = folder.appendingPathComponent("Metadata", isDirectory: true)
        try requireDirectory(metadata)
        let data = try regularData(metadata.appendingPathComponent("library.json"))
        let document = try JSONDecoder().decode(TranscriptMetadataDocument.self, from: data)
        guard document.version == 1 else { throw RecordiError("This transcript metadata needs a different version of Recordi.") }
        guard document.exportedAt.timeIntervalSince1970.isFinite,
              document.fingerprint == (try TranscriptMetadata.fingerprint(library: document.library, logos: document.logos)) else {
            throw RecordiError("The meeting metadata is incomplete or changed. Wait for Google Drive to finish syncing, then try again.")
        }
        let library = document.library
        guard Set(library.meetings.map(\.id)).count == library.meetings.count,
              Set(library.projects.map(\.id)).count == library.projects.count,
              library.meetings.allSatisfy({ !$0.id.isEmpty }), library.projects.allSatisfy({ !$0.id.isEmpty }) else {
            throw RecordiError("This folder contains conflicting meeting or project details.")
        }
        var transcripts: [String: Data] = [:]
        var names = Set<String>()
        for url in try fm.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)
            where !url.lastPathComponent.hasPrefix(".") && url.pathExtension.lowercased() == "txt" {
            let name = url.lastPathComponent
            guard safeName(name), names.insert(name.lowercased()).inserted else { throw invalidPath() }
            let contents = try regularData(url)
            guard String(data: contents, encoding: .utf8) != nil else {
                throw RecordiError("A transcript is not readable UTF-8 text: " + name)
            }
            transcripts[name] = contents
        }
        var usedTranscripts = Set<String>()
        let projectIDs = Set(library.projects.map(\.id))
        for meeting in library.meetings {
            guard let name = meeting.transcriptPath, safeName(name), URL(fileURLWithPath: name).pathExtension.lowercased() == "txt",
                  usedTranscripts.insert(name.lowercased()).inserted,
                  meeting.audioPath == nil, meeting.transcriptText.isEmpty,
                  meeting.duration.map({ $0.isFinite && $0 >= 0 }) ?? true else { throw invalidPath() }
            guard let contents = transcripts[name], LibraryStore.hash(contents) == meeting.transcriptHash else {
                throw RecordiError("The transcript and its saved metadata do not match: \(name). Wait for the folder to finish syncing, then try again.")
            }
            if let id = meeting.projectID, !projectIDs.contains(id) {
                throw RecordiError("A meeting in this folder refers to a missing project.")
            }
        }
        var logos: [String: Data] = [:]
        var logoNames = Set<String>()
        if !document.logos.isEmpty { try requireDirectory(metadata.appendingPathComponent("Logos", isDirectory: true)) }
        for logo in document.logos {
            let ext = URL(fileURLWithPath: logo.filename).pathExtension.lowercased()
            guard safeName(logo.filename), ["png", "jpg", "jpeg"].contains(ext), validDigest(logo.sha256),
                  logo.filename == logo.sha256 + "." + ext, logo.size >= 0,
                  logoNames.insert(logo.filename.lowercased()).inserted else { throw invalidPath() }
            let contents = try regularData(metadata.appendingPathComponent("Logos/" + logo.filename))
            guard Int64(contents.count) == logo.size, LibraryStore.hash(contents) == logo.sha256 else {
                throw RecordiError("A project logo is incomplete. Wait for Google Drive to finish syncing, then try again.")
            }
            logos[logo.filename] = contents
        }
        for project in library.projects {
            guard !project.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                  project.colorHex.range(of: "^#[0-9A-Fa-f]{6}$", options: .regularExpression) != nil else {
                throw RecordiError("This folder contains an invalid project.")
            }
            if let name = project.logoFilename, !safeName(name) || logos[name] == nil { throw invalidPath() }
        }
        return Archive(document: document, manifestData: data, transcripts: transcripts, logos: logos)
    }

    private static func verifyUnchanged(_ archive: Archive, folder: URL) throws {
        let metadata = folder.appendingPathComponent("Metadata", isDirectory: true)
        guard try regularData(metadata.appendingPathComponent("library.json")) == archive.manifestData else { throw changed() }
        for (name, data) in archive.transcripts where try regularData(folder.appendingPathComponent(name)) != data { throw changed() }
        for (name, data) in archive.logos where try regularData(metadata.appendingPathComponent("Logos/" + name)) != data { throw changed() }
    }

    private static func requireEmpty(paths: Paths, store: LibraryStore, inPlace: Bool) throws -> Data? {
        for directory in [paths.recordi, paths.support, paths.state, paths.transcripts, store.directory, store.logoDirectory] {
            try requireDirectory(directory)
        }
        guard try store.meetings().isEmpty, try store.projects().isEmpty else {
            throw RecordiError("Restore requires an empty meeting library. Your current meetings and projects were left untouched.")
        }
        guard !inPlace else { return nil }
        var emptyMetadata: Data?
        for entry in try fm.contentsOfDirectory(at: paths.transcripts, includingPropertiesForKeys: nil) {
            if entry.lastPathComponent == ".DS_Store" { continue }
            guard entry.lastPathComponent == "Metadata" else {
                throw RecordiError("Restore requires an empty transcripts folder. Its existing files were left untouched.")
            }
            // An automatic export after deleting every meeting can leave this
            // harmless marker behind. Replace only a verified, empty export.
            try requireDirectory(entry)
            let data = try regularData(entry.appendingPathComponent("library.json"))
            let document = try JSONDecoder().decode(TranscriptMetadataDocument.self, from: data)
            guard document.version == 1, document.library.meetings.isEmpty,
                  document.library.projects.isEmpty, document.logos.isEmpty,
                  document.exportedAt.timeIntervalSince1970.isFinite,
                  document.fingerprint == (try TranscriptMetadata.fingerprint(library: document.library, logos: document.logos)) else {
                throw RecordiError("The existing Metadata folder contains saved meeting details. It was left untouched.")
            }
            for file in try fm.contentsOfDirectory(at: entry, includingPropertiesForKeys: nil) {
                if ["library.json", ".DS_Store"].contains(file.lastPathComponent) { continue }
                guard file.lastPathComponent == "Logos" else {
                    throw RecordiError("The existing Metadata folder contains other files. It was left untouched.")
                }
                try requireDirectory(file)
                guard try fm.contentsOfDirectory(at: file, includingPropertiesForKeys: nil)
                    .allSatisfy({ $0.lastPathComponent == ".DS_Store" }) else {
                    throw RecordiError("The existing Metadata folder contains project logos. It was left untouched.")
                }
            }
            emptyMetadata = data
        }
        return emptyMetadata
    }

    private static func requireIdle(_ paths: Paths) throws {
        let url = paths.state.appendingPathComponent("capture-status.json")
        guard fm.fileExists(atPath: url.path) else { return }
        guard let status = try? readJSON(AppRecordingStatus.self, url), status.pid > 0 else {
            throw RecordiError("Recordi’s recording state is unknown. Restart Recordi before restoring.")
        }
        if kill(status.pid, 0) != 0, errno == ESRCH { return }
        let age = Date().timeIntervalSince(status.updated)
        guard age >= -5, age < 10, status.reply.running == false, status.reply.error == nil else {
            throw RecordiError("Stop recording and wait for Recordi to finish before restoring.")
        }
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
    private static func regularData(_ url: URL) throws -> Data {
        guard try fm.attributesOfItem(atPath: url.path)[.type] as? FileAttributeType == .typeRegular else { throw invalidPath() }
        return try Data(contentsOf: url)
    }
    private static func invalidPath() -> RecordiError { RecordiError("The transcript metadata contains an invalid path or symbolic link. Nothing was restored.") }
    private static func changed() -> RecordiError { RecordiError("The transcripts folder changed during restore. Wait for syncing to finish, then try again.") }
}
