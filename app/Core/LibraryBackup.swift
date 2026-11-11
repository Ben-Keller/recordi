import Foundation
import CryptoKit

public struct BackupFile: Codable {
    public var relativePath: String
    public var blobPath: String
    public var sha256: String
    public var size: Int64
    public var modified: Date
    public var sourceIdentity: String
}

public struct BackupMetadataFile: Codable {
    public var relativePath: String
    public var sha256: String
    public var size: Int64
}

public struct BackupManifest: Codable {
    public var version: Int
    public var createdAt: Date
    public var sourceHome: String
    public var deviceID: String
    public var deviceName: String
    public var files: [BackupFile]
    public var metadata: [BackupMetadataFile]
    public var fingerprint: String
}

public struct BackupResult {
    public let snapshotURL: URL?
    public let date: Date
    public let copiedFiles: Int
    public let skippedUnchanged: Bool
}

/// Google Drive (or another desktop sync app) uploads this ordinary folder.
/// The working database stays local; only completed, independent snapshots go here.
public enum LibraryBackup {
    private struct Stamp: Equatable {
        let size: Int64
        let modified: Date
        let identity: String
    }

    public static func deviceDirectory(destination: URL, deviceID: String) throws -> URL {
        guard let id = UUID(uuidString: deviceID) else { throw RecordiError("The backup device ID is invalid.") }
        return destination.appendingPathComponent("Recordi-" + id.uuidString, isDirectory: true)
    }

    @discardableResult public static func run(paths: Paths, store: LibraryStore, destination: URL,
                                              deviceID: String, deviceName: String, force: Bool = false,
                                              isCancelled: () -> Bool = { false }) throws -> BackupResult {
        try checkCancellation(isCancelled)
        let selected = destination.standardizedFileURL.resolvingSymlinksInPath()
        guard selected.isFileURL else { throw RecordiError("Choose a local backup folder.") }
        // In particular, never copy the app's source folder or a backup into itself.
        for source in [paths.recordi, paths.support] {
            let source = source.standardizedFileURL.resolvingSymlinksInPath()
            guard !contains(selected, source), !contains(source, selected) else {
                throw RecordiError("Choose a backup folder outside Recordi’s own files, such as a folder in Google Drive.")
            }
        }
        let device = try deviceDirectory(destination: selected, deviceID: deviceID)
        try directory(selected)
        try directory(device)
        let objects = device.appendingPathComponent("objects", isDirectory: true)
        let snapshots = device.appendingPathComponent("snapshots", isDirectory: true)
        try directory(objects); try directory(snapshots)

        // Match the worker/deletion lock order. Capture can still start immediately;
        // the caller cancels this operation, and copies check cancellation per chunk.
        let workerLock = try FileLock(paths.state.appendingPathComponent("worker.lock"))
        defer { withExtendedLifetime(workerLock) {} }
        let queueLock = try FileLock(paths.state.appendingPathComponent("queue.lock"), wait: true)
        defer { withExtendedLifetime(queueLock) {} }

        let previous = try completedSnapshots(in: snapshots).first
        let previousFiles = previous?.1.files ?? []
        let staging = snapshots.appendingPathComponent(".pending-" + UUID().uuidString, isDirectory: true)
        try directory(staging)
        defer { try? fm.removeItem(at: staging) }
        var copiedFiles = 0
        var files: [BackupFile] = []
        var observed: [(URL, Stamp)] = []

        for (folder, prefix, extensions) in [(paths.audio, "recordings", Set(["mp3", "wav", "flac", "m4a"])),
                                              (paths.transcripts, "transcripts", Set(["txt"]))] {
            try assertDirectory(folder)
            for source in try fm.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil).sorted(by: { $0.lastPathComponent < $1.lastPathComponent }) {
                guard !source.lastPathComponent.hasPrefix("."), extensions.contains(source.pathExtension.lowercased()) else { continue }
                try checkCancellation(isCancelled)
                let stamp = try fileStamp(source)
                guard stamp.size > 0 else { continue }
                observed.append((source, stamp))
                let relative = prefix + "/" + source.lastPathComponent
                // Reuse immutable content even when Finder has renamed a transcript.
                if let old = previousFiles.first(where: {
                    $0.sourceIdentity == stamp.identity && $0.size == stamp.size && $0.modified == stamp.modified
                }), validBlobPath(old.blobPath, hash: old.sha256),
                   let existing = try? fileStamp(device.appendingPathComponent(old.blobPath)), existing.size == old.size {
                    files.append(BackupFile(relativePath: relative, blobPath: old.blobPath, sha256: old.sha256,
                                            size: stamp.size, modified: stamp.modified, sourceIdentity: stamp.identity))
                    continue
                }
                let temp = objects.appendingPathComponent(".pending-" + UUID().uuidString)
                defer { try? fm.removeItem(at: temp) }
                let hash = try copyAndHash(source, to: temp, expected: stamp, isCancelled: isCancelled)
                let blobPath = "objects/" + hash + "." + source.pathExtension.lowercased()
                let blob = device.appendingPathComponent(blobPath)
                if fm.fileExists(atPath: blob.path) {
                    let existing = try fileStamp(blob)
                    guard existing.size == stamp.size, try hashFile(blob, isCancelled: isCancelled) == hash else {
                        throw RecordiError("A backup file is damaged. Choose a new backup folder; existing backups were kept.")
                    }
                } else {
                    try checkCancellation(isCancelled)
                    try fm.moveItem(at: temp, to: blob)
                    copiedFiles += 1
                }
                files.append(BackupFile(relativePath: relative, blobPath: blobPath, sha256: hash,
                                        size: stamp.size, modified: stamp.modified, sourceIdentity: stamp.identity))
            }
        }

        try checkCancellation(isCancelled)
        let archive = try store.exportArchive(to: staging)
        var metadataNames = ["library.sqlite", "library.json", "completions.json"]
        // Queue state, process locks, models and credentials intentionally stay local.
        // Only successful completion markers belonging to backed-up audio are retained.
        let audioFiles = Dictionary(uniqueKeysWithValues: files.filter { $0.relativePath.hasPrefix("recordings/") }
            .map { (paths.recordi.appendingPathComponent($0.relativePath).standardizedFileURL.resolvingSymlinksInPath().path, $0) })
        var completions: [Completion] = []
        try assertDirectory(paths.completions)
        for url in try fm.contentsOfDirectory(at: paths.completions, includingPropertiesForKeys: nil)
            .sorted(by: { $0.lastPathComponent < $1.lastPathComponent }) where url.pathExtension == "json" && !url.lastPathComponent.hasPrefix(".") {
            let before = try fileStamp(url)
            let completion = try readJSON(Completion.self, url)
            guard before == (try fileStamp(url)) else { throw changedError() }
            if let file = audioFiles[completion.source.path], completion.source.size == file.size,
               completion.source.modified == file.modified.timeIntervalSince1970, completion.outputs == ["txt"] {
                completions.append(completion)
            }
        }
        try atomic(completions, to: staging.appendingPathComponent("completions.json"))

        let preferences = store.directory.appendingPathComponent("preferences.json")
        if fm.fileExists(atPath: preferences.path) {
            let stamp = try fileStamp(preferences)
            guard let raw = try JSONSerialization.jsonObject(with: Data(contentsOf: preferences)) as? [String: Any] else {
                throw RecordiError("The library preferences could not be backed up.")
            }
            guard stamp == (try fileStamp(preferences)) else { throw changedError() }
            // Keep only library preferences. A future setting must never accidentally
            // copy an API key, security bookmark, or this Mac's backup destination.
            var clean = raw.filter { ["model", "automaticSummaries", "automationVersion"].contains($0.key) }
            clean["hasAPIKey"] = false
            try JSONSerialization.data(withJSONObject: clean, options: [.sortedKeys])
                .write(to: staging.appendingPathComponent("preferences.json"), options: .atomic)
            metadataNames.append("preferences.json")
        }
        // Copy only referenced logos, not arbitrary files placed beside the database.
        let logos = Set(archive.projects.compactMap(\.logoFilename)).sorted()
        if !logos.isEmpty {
            try assertDirectory(store.logoDirectory)
            try directory(staging.appendingPathComponent("Logos", isDirectory: true))
        }
        for name in logos {
            guard isFilename(name) else { throw RecordiError("A project logo has an invalid filename.") }
            let source = store.logoDirectory.appendingPathComponent(name)
            guard fm.fileExists(atPath: source.path) else { continue }
            let stamp = try fileStamp(source)
            _ = try copyAndHash(source, to: staging.appendingPathComponent("Logos/" + name), expected: stamp, isCancelled: isCancelled)
            metadataNames.append("Logos/" + name)
        }

        var metadata: [BackupMetadataFile] = []
        for name in metadataNames.sorted() {
            let url = staging.appendingPathComponent(name)
            metadata.append(BackupMetadataFile(relativePath: name, sha256: try hashFile(url, isCancelled: isCancelled),
                                               size: try fileStamp(url).size))
        }
        files.sort { $0.relativePath < $1.relativePath }
        // The logical JSON is stable; SQLite's physical pages need not be.
        let fingerprint = try fingerprint(files: files, metadata: metadata.filter { $0.relativePath != "library.sqlite" })
        for (url, stamp) in observed { guard stamp == (try fileStamp(url)) else { throw changedError() } }
        try checkCancellation(isCancelled)
        if !force, let previous, previous.1.fingerprint == fingerprint {
            return BackupResult(snapshotURL: previous.0, date: previous.1.createdAt, copiedFiles: copiedFiles, skippedUnchanged: true)
        }
        let date = Date()
        let manifest = BackupManifest(version: 1, createdAt: date, sourceHome: paths.home.standardizedFileURL.path,
                                      deviceID: deviceID, deviceName: deviceName, files: files, metadata: metadata, fingerprint: fingerprint)
        try atomic(manifest, to: staging.appendingPathComponent("manifest.json"))
        try checkCancellation(isCancelled)
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX"); formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.dateFormat = "yyyyMMdd-HHmmss"
        let completed = snapshots.appendingPathComponent(formatter.string(from: date) + "-" + UUID().uuidString, isDirectory: true)
        try fm.moveItem(at: staging, to: completed)
        // Delete metadata versions only after publication. Objects are shared by older
        // snapshots and retained even after a recording is deleted from the local app.
        for old in (try? completedSnapshots(in: snapshots).dropFirst(10)) ?? [] { try? fm.removeItem(at: old.0) }
        return BackupResult(snapshotURL: completed, date: date, copiedFiles: copiedFiles, skippedUnchanged: false)
    }

    private static func completedSnapshots(in directory: URL) throws -> [(URL, BackupManifest)] {
        try fm.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
            .filter { !$0.lastPathComponent.hasPrefix(".") }
            .compactMap { url -> (URL, BackupManifest)? in
                guard (try? assertDirectory(url)) != nil,
                      (try? fileStamp(url.appendingPathComponent("manifest.json"))) != nil,
                      let manifest = try? readJSON(BackupManifest.self, url.appendingPathComponent("manifest.json")), manifest.version == 1 else { return nil }
                return (url, manifest)
            }.sorted { $0.1.createdAt > $1.1.createdAt }
    }

    private static func fingerprint(files: [BackupFile], metadata: [BackupMetadataFile]) throws -> String {
        struct Contents: Encodable { let files: [BackupFile]; let metadata: [BackupMetadataFile] }
        let encoder = JSONEncoder(); encoder.outputFormatting = [.sortedKeys]
        return digest(try encoder.encode(Contents(files: files, metadata: metadata)))
    }

    private static func directory(_ url: URL) throws {
        if fm.fileExists(atPath: url.path) { try assertDirectory(url) }
        else { try fm.createDirectory(at: url, withIntermediateDirectories: true) }
    }

    private static func assertDirectory(_ url: URL) throws {
        let attributes = try fm.attributesOfItem(atPath: url.path)
        guard attributes[.type] as? FileAttributeType == .typeDirectory else {
            throw RecordiError("Backup folders must be ordinary folders, not aliases or symbolic links.")
        }
    }

    private static func fileStamp(_ url: URL) throws -> Stamp {
        let attributes = try fm.attributesOfItem(atPath: url.path)
        guard attributes[.type] as? FileAttributeType == .typeRegular,
              let size = attributes[.size] as? NSNumber,
              let modified = attributes[.modificationDate] as? Date,
              let volume = attributes[.systemNumber] as? NSNumber,
              let inode = attributes[.systemFileNumber] as? NSNumber else {
            throw RecordiError("Backup only accepts regular files: " + url.lastPathComponent)
        }
        let created = attributes[.creationDate] as? Date ?? modified
        return Stamp(size: size.int64Value, modified: modified, identity: "\(volume):\(inode):\(created.timeIntervalSince1970)")
    }

    private static func copyAndHash(_ source: URL, to destination: URL, expected: Stamp,
                                    isCancelled: () -> Bool) throws -> String {
        try checkCancellation(isCancelled)
        let input = try FileHandle(forReadingFrom: source)
        defer { try? input.close() }
        guard fm.createFile(atPath: destination.path, contents: nil) else { throw RecordiError("Could not create a backup file.") }
        let output = try FileHandle(forWritingTo: destination)
        defer { try? output.close() }
        var hasher = SHA256()
        var length: Int64 = 0
        while true {
            try checkCancellation(isCancelled)
            guard let data = try input.read(upToCount: 1_048_576), !data.isEmpty else { break }
            hasher.update(data: data); try output.write(contentsOf: data); length += Int64(data.count)
        }
        try output.synchronize()
        guard length == expected.size, expected == (try fileStamp(source)) else { throw changedError() }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }

    private static func hashFile(_ url: URL, isCancelled: () -> Bool) throws -> String {
        let before = try fileStamp(url)
        let input = try FileHandle(forReadingFrom: url)
        defer { try? input.close() }
        var hasher = SHA256()
        while true {
            try checkCancellation(isCancelled)
            guard let data = try input.read(upToCount: 1_048_576), !data.isEmpty else { break }
            hasher.update(data: data)
        }
        guard before == (try fileStamp(url)) else { throw changedError() }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }

    private static func digest(_ data: Data) -> String { SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined() }
    private static func checkCancellation(_ isCancelled: () -> Bool) throws {
        if isCancelled() { throw RecordiError("Backup paused while Recordi is busy. It will try again when idle.") }
    }
    private static func changedError() -> RecordiError { RecordiError("A recording changed during backup. Recordi will try again when it is finished.") }
    private static func contains(_ parent: URL, _ child: URL) -> Bool {
        parent.path == "/" || child.path == parent.path || child.path.hasPrefix(parent.path + "/")
    }
    private static func isFilename(_ name: String) -> Bool { !name.isEmpty && name != "." && name != ".." && !name.hasPrefix(".") && !name.contains("/") }
    private static func validBlobPath(_ path: String, hash: String) -> Bool {
        hash.range(of: "^[0-9a-f]{64}$", options: .regularExpression) != nil &&
        path.range(of: "^objects/" + hash + "\\.(mp3|wav|flac|m4a|txt)$", options: .regularExpression) != nil
    }
}
