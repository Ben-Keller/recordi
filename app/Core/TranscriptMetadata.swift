import Foundation

public struct TranscriptMetadataLogo: Codable, Equatable {
    public var filename: String
    public var sha256: String
    public var size: Int64
    public init(filename: String, sha256: String, size: Int64) {
        self.filename = filename; self.sha256 = sha256; self.size = size
    }
}

/// Portable organization for the TXT files immediately above Metadata/.
/// It intentionally contains neither audio nor machine-specific configuration.
public struct TranscriptMetadataDocument: Codable {
    public var version: Int
    public var exportedAt: Date
    public var fingerprint: String
    public var library: LibraryArchive
    public var logos: [TranscriptMetadataLogo]
    public init(version: Int = 1, exportedAt: Date, fingerprint: String,
                library: LibraryArchive, logos: [TranscriptMetadataLogo]) {
        self.version = version; self.exportedAt = exportedAt; self.fingerprint = fingerprint
        self.library = library; self.logos = logos
    }
}

public struct TranscriptMetadataResult {
    public let date: Date
    public let changed: Bool
    public let meetingCount: Int
}

public enum TranscriptMetadata {
    private struct Stamp: Equatable {
        let size: Int64
        let modified: Date
        let created: Date
        let identity: String
    }

    public static func metadataURL(paths: Paths) -> URL {
        paths.transcripts.appendingPathComponent("Metadata", isDirectory: true).appendingPathComponent("library.json")
    }

    @discardableResult public static func export(paths: Paths, store: LibraryStore,
                                                 isCancelled: () -> Bool = { false }) throws -> TranscriptMetadataResult {
        guard store.paths.home.standardizedFileURL == paths.home.standardizedFileURL else {
            throw RecordiError("The transcript folder does not belong to this library.")
        }
        try checkCancellation(isCancelled)
        try requireDirectory(paths.transcripts)
        let metadata = metadataURL(paths: paths), directory = metadata.deletingLastPathComponent()
        let logosDirectory = directory.appendingPathComponent("Logos", isDirectory: true)
        let previous: TranscriptMetadataDocument?
        if fm.fileExists(atPath: directory.path) {
            try requireDirectory(directory)
            if fm.fileExists(atPath: metadata.path) {
                _ = try stamp(metadata)
                previous = try readJSON(TranscriptMetadataDocument.self, metadata)
                guard previous!.version == 1,
                      previous!.fingerprint == (try fingerprint(library: previous!.library, logos: previous!.logos)) else {
                    throw RecordiError("Saved transcript metadata is not valid. It was left unchanged.")
                }
            } else { previous = nil }
        } else { previous = nil }

        let snapshot = try store.archiveSnapshot()
        var archive = LibraryArchive(meetings: [], projects: snapshot.projects)
        var observed: [(URL, Stamp)] = []
        var transcriptNames = Set<String>()
        for var meeting in snapshot.meetings {
            try checkCancellation(isCancelled)
            guard let path = meeting.transcriptPath else { continue }
            let url = URL(fileURLWithPath: path).standardizedFileURL
            guard url.deletingLastPathComponent().resolvingSymlinksInPath() == paths.transcripts.standardizedFileURL.resolvingSymlinksInPath(),
                  safeFilename(url.lastPathComponent), url.pathExtension.lowercased() == "txt" else {
                throw RecordiError("A transcript is outside Recordi’s transcripts folder. Its metadata was not exported.")
            }
            guard fm.fileExists(atPath: url.path) else { continue }
            let before = try stamp(url)
            let bytes = try Data(contentsOf: url)
            guard String(data: bytes, encoding: .utf8) != nil else {
                throw RecordiError("A transcript is not readable UTF-8 text: " + url.lastPathComponent)
            }
            guard before == (try stamp(url)), LibraryStore.hash(bytes) == meeting.transcriptHash else {
                throw changedError()
            }
            guard transcriptNames.insert(url.lastPathComponent.lowercased()).inserted else {
                throw RecordiError("Two meetings refer to the same transcript. Metadata was left unchanged.")
            }
            observed.append((url, before))
            meeting.transcriptPath = url.lastPathComponent
            meeting.audioPath = nil; meeting.transcriptText = ""
            meeting.audioIdentity = nil; meeting.transcriptIdentity = nil
            meeting.audioStamp = nil; meeting.transcriptStamp = nil
            meeting.sourceWarning = nil; meeting.summaryError = nil; meeting.summaryAutomatic = false
            if ["pending", "running", "failed"].contains(meeting.summaryState) {
                meeting.summaryState = meeting.summary == nil ? "none" : "complete"
            }
            archive.meetings.append(meeting)
        }

        var logos: [TranscriptMetadataLogo] = []
        var logoBytes: [String: Data] = [:]
        for i in archive.projects.indices {
            try checkCancellation(isCancelled)
            guard let original = archive.projects[i].logoFilename else { continue }
            guard safeFilename(original), ["png", "jpg", "jpeg"].contains(URL(fileURLWithPath: original).pathExtension.lowercased()) else {
                throw RecordiError("A project logo has an invalid filename. Metadata was left unchanged.")
            }
            try requireDirectory(store.logoDirectory)
            let url = store.logoDirectory.appendingPathComponent(original)
            guard fm.fileExists(atPath: url.path) else { archive.projects[i].logoFilename = nil; continue }
            let before = try stamp(url)
            guard before.size <= 8 * 1024 * 1024 else { throw RecordiError("A project logo is too large to export.") }
            let bytes = try Data(contentsOf: url)
            guard before == (try stamp(url)) else { throw changedError() }
            observed.append((url, before))
            let hash = LibraryStore.hash(bytes)
            let name = hash + "." + url.pathExtension.lowercased()
            archive.projects[i].logoFilename = name
            if logoBytes[name] == nil {
                logos.append(TranscriptMetadataLogo(filename: name, sha256: hash, size: Int64(bytes.count)))
                logoBytes[name] = bytes
            }
        }
        archive.meetings.sort { $0.id < $1.id }; archive.projects.sort { $0.id < $1.id }
        logos.sort { $0.filename < $1.filename }
        let signature = try fingerprint(library: archive, logos: logos)
        try checkCancellation(isCancelled)
        // A new installation must remain an empty restore destination until it
        // has something to export. Existing exports still record real deletions.
        if previous == nil && archive.meetings.isEmpty && archive.projects.isEmpty {
            return TranscriptMetadataResult(date: Date(), changed: false, meetingCount: 0)
        }
        // Check every source again before publishing. A failed or cancelled export
        // keeps the last complete JSON; unused immutable logos are harmless.
        for (url, before) in observed { guard before == (try stamp(url)) else { throw changedError() } }
        try createDirectory(directory)
        if !logos.isEmpty { try createDirectory(logosDirectory) }
        for logo in logos {
            try checkCancellation(isCancelled)
            let url = logosDirectory.appendingPathComponent(logo.filename)
            if fm.fileExists(atPath: url.path) {
                _ = try stamp(url)
                if LibraryStore.hash(try Data(contentsOf: url)) == logo.sha256 { continue }
            }
            try logoBytes[logo.filename]!.write(to: url, options: .atomic)
        }
        try checkCancellation(isCancelled)
        for (url, before) in observed { guard before == (try stamp(url)) else { throw changedError() } }
        if let previous, previous.fingerprint == signature {
            return TranscriptMetadataResult(date: previous.exportedAt, changed: false, meetingCount: archive.meetings.count)
        }
        let date = Date()
        let document = TranscriptMetadataDocument(exportedAt: date, fingerprint: signature, library: archive, logos: logos)
        let data = try canonicalDocument(document)
        try checkCancellation(isCancelled)
        try data.write(to: metadata, options: .atomic)
        return TranscriptMetadataResult(date: date, changed: true, meetingCount: archive.meetings.count)
    }

    /// Shared with restore so it can validate a copied document without trusting
    /// timestamps, file paths or unordered Set encodings.
    public static func fingerprint(library: LibraryArchive, logos: [TranscriptMetadataLogo]) throws -> String {
        struct Content: Encodable { let library: LibraryArchive; let logos: [TranscriptMetadataLogo] }
        return LibraryStore.hash(try canonical(Content(library: library, logos: logos)))
    }

    private static func canonicalDocument(_ document: TranscriptMetadataDocument) throws -> Data { try canonical(document) }

    private static func canonical<T: Encodable>(_ value: T) throws -> Data {
        let encoder = JSONEncoder()
        var object = try JSONSerialization.jsonObject(with: encoder.encode(value)) as! [String: Any]
        var library = object["library"] as! [String: Any]
        var meetings = library["meetings"] as! [[String: Any]]
        for i in meetings.indices { meetings[i]["manualFields"] = (meetings[i]["manualFields"] as? [String] ?? []).sorted() }
        library["meetings"] = meetings; object["library"] = library
        return try JSONSerialization.data(withJSONObject: object, options: [.prettyPrinted, .sortedKeys])
    }

    private static func safeFilename(_ value: String) -> Bool {
        !value.isEmpty && value != "." && value != ".." && !value.hasPrefix(".") && !value.contains("/") && !value.contains("\\") && !value.contains("\0")
    }
    private static func requireDirectory(_ url: URL) throws {
        guard try fm.attributesOfItem(atPath: url.path)[.type] as? FileAttributeType == .typeDirectory else {
            throw RecordiError("Transcript metadata folders must be ordinary folders, not symbolic links.")
        }
    }
    private static func createDirectory(_ url: URL) throws {
        if fm.fileExists(atPath: url.path) { try requireDirectory(url) }
        else { try fm.createDirectory(at: url, withIntermediateDirectories: false) }
    }
    private static func stamp(_ url: URL) throws -> Stamp {
        let values = try fm.attributesOfItem(atPath: url.path)
        guard values[.type] as? FileAttributeType == .typeRegular,
              let size = values[.size] as? NSNumber, let modified = values[.modificationDate] as? Date,
              let created = values[.creationDate] as? Date, let volume = values[.systemNumber] as? NSNumber,
              let inode = values[.systemFileNumber] as? NSNumber else {
            throw RecordiError("Metadata export only accepts ordinary files: " + url.lastPathComponent)
        }
        return Stamp(size: size.int64Value, modified: modified, created: created, identity: "\(volume):\(inode)")
    }
    private static func checkCancellation(_ cancelled: () -> Bool) throws {
        if cancelled() { throw RecordiError("Metadata export was cancelled.") }
    }
    private static func changedError() -> RecordiError {
        RecordiError("A transcript or logo changed. Recordi will refresh and save its metadata again.")
    }
}
