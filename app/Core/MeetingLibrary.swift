import Foundation
import AVFoundation
import CryptoKit
import SQLite3

public struct LibraryProject: Codable, Identifiable, Equatable {
    public var id: String
    public var name: String
    public var colorHex: String
    public var symbol: String
    public var logoFilename: String?
    public var notes: String
    public init(id: String = UUID().uuidString, name: String, colorHex: String = "#487D69",
                symbol: String = "folder.fill", logoFilename: String? = nil, notes: String = "") {
        self.id = id; self.name = name; self.colorHex = colorHex; self.symbol = symbol
        self.logoFilename = logoFilename; self.notes = notes
    }
}

public struct LibraryInsight: Codable, Equatable {
    public var text: String
    public var evidence: String
    public init(text: String, evidence: String = "") { self.text = text; self.evidence = evidence }
}

public struct LibraryProjectSuggestion: Codable, Equatable {
    public var name: String
    public var description: String
    public var colorHex: String
    public var symbol: String
    public var evidence: String
    public init(name: String, description: String, colorHex: String, symbol: String, evidence: String) {
        self.name = name; self.description = description; self.colorHex = colorHex
        self.symbol = symbol; self.evidence = evidence
    }
}

public struct LibraryEnrichment: Codable, Equatable {
    public var title: String
    public var summary: String
    public var projectID: String?
    public var mentionedPeople: [String]
    public var decisions: [LibraryInsight]
    public var actions: [LibraryInsight]
    public var description: String
    public var attendees: [String]
    public var tags: [String]
    public var suggestedProject: LibraryProjectSuggestion?
    public init(title: String, summary: String, projectID: String? = nil, mentionedPeople: [String] = [],
                decisions: [LibraryInsight] = [], actions: [LibraryInsight] = [], description: String = "",
                attendees: [String] = [], tags: [String] = [], suggestedProject: LibraryProjectSuggestion? = nil) {
        self.title = title; self.summary = summary; self.projectID = projectID
        self.mentionedPeople = mentionedPeople; self.decisions = decisions; self.actions = actions
        self.description = description; self.attendees = attendees; self.tags = tags; self.suggestedProject = suggestedProject
    }
}

public struct LibraryMeeting: Codable, Identifiable, Equatable {
    public var id: String
    public var title: String
    public var description: String
    public var tags: [String]
    public var recordedAt: Date
    public var duration: Double?
    public var audioPath: String?
    public var transcriptPath: String?
    public var transcriptText: String
    public var transcriptHash: String
    public var projectID: String?
    public var isPinned: Bool
    public var attendees: [String]
    public var context: String
    public var summary: String?
    public var decisions: [LibraryInsight]
    public var actions: [LibraryInsight]
    public var mentionedPeople: [String]
    public var summarySourceHash: String?
    public var summaryState: String
    public var summaryAutomatic: Bool
    public var summaryError: String?
    public var manualFields: Set<String>
    public var createdAt: Date
    public var sourceWarning: String?
    // Files can be renamed without changing the meeting's UUID or user-entered details.
    public var audioIdentity: String?
    public var transcriptIdentity: String?
    public var audioStamp: String?
    public var transcriptStamp: String?
    public var originalStem: String?
    public var summaryIsStale: Bool { summary != nil && summarySourceHash != transcriptHash }
    public init(id: String = UUID().uuidString, title: String, recordedAt: Date = Date(),
                duration: Double? = nil, audioPath: String? = nil, transcriptPath: String? = nil,
                transcriptText: String = "", transcriptHash: String = "", projectID: String? = nil,
                attendees: [String] = [], context: String = "", summary: String? = nil,
                decisions: [LibraryInsight] = [], actions: [LibraryInsight] = [], mentionedPeople: [String] = [],
                summarySourceHash: String? = nil, summaryState: String = "none", summaryError: String? = nil,
                manualFields: Set<String> = [], createdAt: Date = Date(), description: String = "", tags: [String] = [],
                summaryAutomatic: Bool = false, isPinned: Bool = false) {
        self.id = id; self.title = title; self.recordedAt = recordedAt; self.duration = duration
        self.audioPath = audioPath; self.transcriptPath = transcriptPath
        self.transcriptText = transcriptText; self.transcriptHash = transcriptHash
        self.projectID = projectID; self.attendees = attendees; self.context = context; self.summary = summary
        self.decisions = decisions; self.actions = actions; self.mentionedPeople = mentionedPeople
        self.summarySourceHash = summarySourceHash; self.summaryState = summaryState; self.summaryError = summaryError
        self.manualFields = manualFields; self.createdAt = createdAt
        self.description = description; self.tags = tags
        self.summaryAutomatic = summaryAutomatic
        self.isPinned = isPinned
    }
    private enum CodingKeys: String, CodingKey {
        case id, title, description, tags, recordedAt, duration, audioPath, transcriptPath, transcriptText, transcriptHash
        case projectID, isPinned, attendees, context, summary, decisions, actions, mentionedPeople, summarySourceHash, summaryState
        case summaryError, summaryAutomatic, manualFields, createdAt, sourceWarning, audioIdentity, transcriptIdentity, audioStamp, transcriptStamp, originalStem
    }
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        title = try c.decode(String.self, forKey: .title)
        description = try c.decodeIfPresent(String.self, forKey: .description) ?? ""
        tags = try c.decodeIfPresent([String].self, forKey: .tags) ?? []
        recordedAt = try c.decode(Date.self, forKey: .recordedAt)
        duration = try c.decodeIfPresent(Double.self, forKey: .duration)
        audioPath = try c.decodeIfPresent(String.self, forKey: .audioPath)
        transcriptPath = try c.decodeIfPresent(String.self, forKey: .transcriptPath)
        transcriptText = try c.decode(String.self, forKey: .transcriptText)
        transcriptHash = try c.decode(String.self, forKey: .transcriptHash)
        projectID = try c.decodeIfPresent(String.self, forKey: .projectID)
        isPinned = try c.decodeIfPresent(Bool.self, forKey: .isPinned) ?? false
        attendees = try c.decode([String].self, forKey: .attendees)
        context = try c.decode(String.self, forKey: .context)
        summary = try c.decodeIfPresent(String.self, forKey: .summary)
        decisions = try c.decode([LibraryInsight].self, forKey: .decisions)
        actions = try c.decode([LibraryInsight].self, forKey: .actions)
        mentionedPeople = try c.decode([String].self, forKey: .mentionedPeople)
        summarySourceHash = try c.decodeIfPresent(String.self, forKey: .summarySourceHash)
        summaryState = try c.decode(String.self, forKey: .summaryState)
        summaryAutomatic = try c.decodeIfPresent(Bool.self, forKey: .summaryAutomatic) ?? false
        summaryError = try c.decodeIfPresent(String.self, forKey: .summaryError)
        manualFields = try c.decode(Set<String>.self, forKey: .manualFields)
        // Before automatic people extraction, every saved attendee was entered by the user.
        if !c.contains(.description), !attendees.isEmpty { manualFields.insert("attendees") }
        createdAt = try c.decode(Date.self, forKey: .createdAt)
        sourceWarning = try c.decodeIfPresent(String.self, forKey: .sourceWarning)
        audioIdentity = try c.decodeIfPresent(String.self, forKey: .audioIdentity)
        transcriptIdentity = try c.decodeIfPresent(String.self, forKey: .transcriptIdentity)
        audioStamp = try c.decodeIfPresent(String.self, forKey: .audioStamp)
        transcriptStamp = try c.decodeIfPresent(String.self, forKey: .transcriptStamp)
        originalStem = try c.decodeIfPresent(String.self, forKey: .originalStem)
    }
}

public struct LibraryArchive: Codable {
    public var meetings: [LibraryMeeting]
    public var projects: [LibraryProject]
    public init(meetings: [LibraryMeeting], projects: [LibraryProject]) {
        self.meetings = meetings; self.projects = projects
    }
}

/// One small local database; audio and plain-text transcripts remain the source files.
/// All operations are serialized, including read/modify/write operations and the search index.
public final class LibraryStore: @unchecked Sendable {
    public let paths: Paths
    public let directory: URL
    public var databaseURL: URL { directory.appendingPathComponent("library.sqlite") }
    public var logoDirectory: URL { directory.appendingPathComponent("Logos", isDirectory: true) }
    private let lock = NSRecursiveLock()
    private var db: OpaquePointer?
    private let encoder = JSONEncoder()
    private let decoder = JSONDecoder()
    private let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

    public init(paths: Paths) throws {
        self.paths = paths
        directory = paths.support.appendingPathComponent("Library", isDirectory: true)
        try fm.createDirectory(at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        try fm.createDirectory(at: logoDirectory, withIntermediateDirectories: true)
        guard sqlite3_open_v2(databaseURL.path, &db, SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE | SQLITE_OPEN_FULLMUTEX, nil) == SQLITE_OK else {
            let message = databaseError()
            if let db { sqlite3_close(db) }; db = nil
            throw message
        }
        do {
            sqlite3_busy_timeout(db, 3000)
            let version = try rows("PRAGMA user_version").first?.first ?? "0"
            guard Int(version) ?? 0 <= 2 else { throw RecordiError("This meeting library needs a newer version of Recordi. Its data was left untouched.") }
            let check = try rows("PRAGMA quick_check(1)").first?.first
            guard check == "ok" else { throw RecordiError("The meeting library could not be read. Its database was left untouched at \(databaseURL.path).") }
            try execute("PRAGMA journal_mode=WAL")
            try transaction {
                try execute("CREATE TABLE IF NOT EXISTS meetings (id TEXT PRIMARY KEY NOT NULL, payload TEXT NOT NULL)")
                try execute("CREATE TABLE IF NOT EXISTS projects (id TEXT PRIMARY KEY NOT NULL, payload TEXT NOT NULL)")
                try execute("CREATE VIRTUAL TABLE IF NOT EXISTS meeting_search USING fts5(id UNINDEXED, content, tokenize='unicode61 remove_diacritics 2')")
                if (Int(version) ?? 0) < 2 {
                    // Rewrite legacy payloads once to preserve manual-people provenance and rebuild
                    // search for the additional metadata. A failure rolls back the whole migration.
                    for meeting in try allMeetings() { try write(meeting) }
                }
                try execute("PRAGMA user_version=2")
            }
            // Detect malformed rows explicitly. Never silently replace a failed library with an empty one.
            _ = try allMeetings(); _ = try allProjects()
            try fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: databaseURL.path)
        } catch {
            if let db { sqlite3_close(db) }; db = nil
            throw error
        }
    }
    deinit { if let db { sqlite3_close(db) } }

    /// Capture organization consistently without copying the live database or
    /// holding its lock while portable files are written.
    public func archiveSnapshot() throws -> LibraryArchive {
        try locked {
            LibraryArchive(meetings: try allMeetings().sorted { $0.id < $1.id },
                           projects: try allProjects().sorted { $0.id < $1.id })
        }
    }

    /// SQLite's backup API includes committed WAL data without copying a live WAL file.
    /// The JSON archive is captured under the same lock, for portable restores on another Mac.
    @discardableResult public func exportArchive(to destination: URL) throws -> LibraryArchive {
        try locked {
            let archive = LibraryArchive(meetings: try allMeetings().sorted { $0.id < $1.id },
                                         projects: try allProjects().sorted { $0.id < $1.id })
            let target = destination.appendingPathComponent("library.sqlite")
            guard !fm.fileExists(atPath: target.path) else { throw RecordiError("The backup database already exists.") }
            var copy: OpaquePointer?
            guard sqlite3_open_v2(target.path, &copy, SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE | SQLITE_OPEN_FULLMUTEX, nil) == SQLITE_OK else {
                if let copy { sqlite3_close(copy) }
                throw RecordiError("Could not create the backup database.")
            }
            defer { sqlite3_close(copy) }
            guard let backup = sqlite3_backup_init(copy, "main", db, "main") else {
                throw RecordiError("Could not begin the library backup.")
            }
            let step = sqlite3_backup_step(backup, -1)
            let finish = sqlite3_backup_finish(backup)
            guard step == SQLITE_DONE, finish == SQLITE_OK else {
                throw RecordiError("The library changed during backup. Recordi will try again.")
            }
            // A standalone snapshot must not depend on WAL sidecars when copied by Drive.
            guard sqlite3_exec(copy, "PRAGMA journal_mode=DELETE", nil, nil, nil) == SQLITE_OK else {
                throw RecordiError("Could not finish the backup database.")
            }
            // Sets have no stable encoding order. Canonicalize manual fields so unchanged
            // libraries do not create a new dated snapshot every time the app checks.
            var object = try JSONSerialization.jsonObject(with: encoder.encode(archive)) as! [String: Any]
            var records = object["meetings"] as! [[String: Any]]
            for i in records.indices { records[i]["manualFields"] = (records[i]["manualFields"] as? [String] ?? []).sorted() }
            object["meetings"] = records
            let data = try JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])
            try data.write(to: destination.appendingPathComponent("library.json"), options: .atomic)
            return archive
        }
    }

    /// Restore is deliberately limited to an empty library: existing meetings cannot
    /// be overwritten or silently merged with another Mac's copy.
    public func restoreArchive(meetings: [LibraryMeeting], projects: [LibraryProject]) throws {
        try locked {
            try transaction {
                guard try allMeetings().isEmpty, try allProjects().isEmpty else {
                    throw RecordiError("Restore needs an empty meeting library. Your current library was left untouched.")
                }
                guard Set(meetings.map(\.id)).count == meetings.count,
                      Set(projects.map(\.id)).count == projects.count else {
                    throw RecordiError("The backup contains duplicate meeting or project IDs.")
                }
                for project in projects {
                    guard !project.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                          project.colorHex.range(of: "^#[0-9A-Fa-f]{6}$", options: .regularExpression) != nil,
                          project.logoFilename.map({ $0 == URL(fileURLWithPath: $0).lastPathComponent && $0 != "." && $0 != ".." }) ?? true else {
                        throw RecordiError("The backup contains an invalid project.")
                    }
                    try execute("INSERT INTO projects(id,payload) VALUES(?,?)", [project.id, try encode(project)])
                }
                for meeting in meetings { try write(meeting) }
            }
        }
    }

    public func meetings(query: String = "") throws -> [LibraryMeeting] {
        try locked {
            let tokens = query.components(separatedBy: CharacterSet.alphanumerics.inverted).filter { !$0.isEmpty }
            let values: [LibraryMeeting]
            if tokens.isEmpty {
                values = try allMeetings()
            } else {
                // Quote tokens rather than treating user text as FTS syntax; partial last words also work.
                let expression = tokens.map { "\"" + $0.replacingOccurrences(of: "\"", with: "\"\"") + "\"*" }.joined(separator: " AND ")
                values = try rows("SELECT meetings.payload FROM meetings JOIN meeting_search ON meetings.id=meeting_search.id WHERE meeting_search MATCH ?", [expression])
                    .map { try decode(LibraryMeeting.self, $0[0]) }
            }
            return values.sorted { $0.recordedAt == $1.recordedAt ? $0.id < $1.id : $0.recordedAt > $1.recordedAt }
        }
    }
    public func projects() throws -> [LibraryProject] {
        try locked { try allProjects().sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending } }
    }
    public func saveProject(_ value: LibraryProject) throws {
        try locked {
            var project = value
            project.name = project.name.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !project.name.isEmpty else { throw RecordiError("Give the project a name.") }
            guard project.colorHex.range(of: "^#[0-9A-Fa-f]{6}$", options: .regularExpression) != nil else {
                throw RecordiError("Choose a valid project color.")
            }
            if let logo = project.logoFilename, logo != URL(fileURLWithPath: logo).lastPathComponent || logo == "." || logo == ".." {
                throw RecordiError("Project logos must be stored inside the library.")
            }
            guard try !allProjects().contains(where: { $0.id != project.id && $0.name.compare(project.name, options: [.caseInsensitive, .diacriticInsensitive]) == .orderedSame }) else {
                throw RecordiError("A project with that name already exists.")
            }
            try transaction {
                try execute("INSERT INTO projects(id,payload) VALUES(?,?) ON CONFLICT(id) DO UPDATE SET payload=excluded.payload", [project.id, try encode(project)])
                for meeting in try allMeetings() where meeting.projectID == project.id { try write(meeting) }
            }
        }
    }
    public func deleteProject(id: String) throws {
        try locked {
            try transaction {
                try execute("DELETE FROM projects WHERE id=?", [id])
                for var meeting in try allMeetings() where meeting.projectID == id {
                    meeting.projectID = nil; meeting.manualFields.insert("projectID"); try write(meeting)
                }
            }
        }
    }

    public static func moveRecordingFileToTrash(_ url: URL) throws -> URL {
        var destination: NSURL?
        try fm.trashItem(at: url, resultingItemURL: &destination)
        guard let destination else { throw RecordiError("macOS moved the file to Trash but did not return its new location.") }
        return destination as URL
    }

    /// The worker owns this same lock order until its transcript is written. Holding
    /// both locks prevents a pending job or recovery scan from recreating deleted files.
    /// The injectable move keeps tests entirely inside their isolated fixture folders.
    public func deleteRecording(id: String, trash: (URL) throws -> URL = LibraryStore.moveRecordingFileToTrash) throws {
        let cleanupLock: FileLock
        do { cleanupLock = try FileLock(paths.state.appendingPathComponent("cleanup.lock")) }
        catch { throw RecordiError("Audio cleanup is running. Wait for it to finish, then delete the recording.") }
        defer { withExtendedLifetime(cleanupLock) {} }
        let workerLock: FileLock
        do { workerLock = try FileLock(paths.state.appendingPathComponent("worker.lock")) }
        catch { throw RecordiError("A transcription is running. Wait for it to finish, then delete the recording.") }
        defer { withExtendedLifetime(workerLock) {} }
        let queueLock = try FileLock(paths.state.appendingPathComponent("queue.lock"), wait: true)
        defer { withExtendedLifetime(queueLock) {} }
        try locked {
            let meeting = try requireMeeting(id)
            let audio = try deletionSource(path: meeting.audioPath, identity: meeting.audioIdentity,
                                           directory: paths.audio, extensions: ["mp3", "flac", "wav", "m4a"])
            let transcript = try deletionSource(path: meeting.transcriptPath, identity: meeting.transcriptIdentity,
                                                directory: paths.transcripts, extensions: ["txt"])
            let original = try NativeArchive.original(for: meeting.audioIdentity, paths: paths)
            let sources = [audio, transcript, original].compactMap { $0 }
            var audioPaths = Set(audio.map { [$0.path] } ?? [])
            // If a file was renamed since indexing, the old job can still point to
            // its now-missing path. Never remove a job for a replacement at that path.
            if let old = meeting.audioPath, !fm.fileExists(atPath: old) { audioPaths.insert(old) }
            var metadata: [(URL, Data)] = []
            for directory in [paths.queue, paths.completions] {
                for file in try fm.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
                    where file.pathExtension == "json" {
                    let data = try Data(contentsOf: file)
                    let source = directory == paths.queue
                        ? (try? decoder.decode(Job.self, from: data))?.source
                        : (try? decoder.decode(Completion.self, from: data))?.source
                    if let source, audioPaths.contains(source.path) { metadata.append((file, data)) }
                }
            }
            var moved: [(original: URL, trashed: URL)] = []
            var removedMetadata: [(URL, Data)] = []
            do {
                try transaction {
                    for source in sources { moved.append((source, try trash(source))) }
                    for entry in metadata {
                        try fm.removeItem(at: entry.0)
                        removedMetadata.append(entry)
                    }
                    try execute("DELETE FROM meeting_search WHERE id=?", [id])
                    try execute("DELETE FROM meetings WHERE id=?", [id])
                }
            } catch {
                var restorationErrors: [String] = []
                for (url, data) in removedMetadata {
                    do { try data.write(to: url, options: .atomic) }
                    catch { restorationErrors.append(url.lastPathComponent) }
                }
                for entry in moved.reversed() {
                    do { try fm.moveItem(at: entry.trashed, to: entry.original) }
                    catch { restorationErrors.append(entry.original.lastPathComponent) }
                }
                if !restorationErrors.isEmpty {
                    throw RecordiError("Deletion did not finish: \(error.localizedDescription) Check Trash for these files before trying again: \(restorationErrors.joined(separator: ", ")).")
                }
                throw error
            }
        }
    }

    private func deletionSource(path: String?, identity: String?, directory: URL, extensions: Set<String>) throws -> URL? {
        guard let path else { return nil }
        let url = URL(fileURLWithPath: path).standardizedFileURL
        guard url.deletingLastPathComponent() == directory.standardizedFileURL,
              extensions.contains(url.pathExtension.lowercased()) else {
            throw RecordiError("This file is outside Recordi’s recording or transcript folder. It was left untouched.")
        }
        let candidates = try files(in: directory, extensions: extensions)
        if let identity {
            if let original = candidates.first(where: { $0.url == url && $0.identity == identity }) { return original.url }
            let renamed = candidates.filter { $0.identity == identity }
            if renamed.count == 1 { return renamed[0].url }
            guard renamed.isEmpty, !fm.fileExists(atPath: url.path) else {
                throw RecordiError("The recording’s files changed since they were shown. Refresh the library, then try deleting again.")
            }
            return nil
        }
        if let original = candidates.first(where: { $0.url == url }) { return original.url }
        guard !fm.fileExists(atPath: url.path) else { throw RecordiError("Recordi only moves regular audio and transcript files to Trash.") }
        return nil
    }

    /// Fields are marked manual only when their value actually changes. AI refreshes keep those changes.
    public func updateDetails(id: String, title: String, projectID: String?, attendees: [String],
                              context: String, summary: String?, description: String? = nil, tags: [String]? = nil,
                              decisions: [String]? = nil, actions: [String]? = nil) throws {
        try locked {
            try transaction {
                var meeting = try requireMeeting(id)
                try edit(&meeting, title: title, projectID: projectID, attendees: attendees, context: context, summary: summary,
                         description: description ?? meeting.description, tags: tags ?? meeting.tags,
                         decisions: decisions, actions: actions)
                try write(meeting)
            }
        }
    }
    /// A form may stay open while a summary finishes. Apply only the user's edits relative to
    /// the form's original snapshot, so unchanged fields keep their latest database values.
    public func updateDetails(from original: LibraryMeeting, title: String, projectID: String?,
                              attendees: [String], context: String, summary: String?,
                              description: String? = nil, tags: [String]? = nil,
                              decisions: [String]? = nil, actions: [String]? = nil) throws {
        try locked {
            try transaction {
                var current = try requireMeeting(original.id)
                let cleanTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
                let people = Self.uniqueNames(attendees)
                let cleanDescription = description?.trimmingCharacters(in: .whitespacesAndNewlines)
                let cleanTags = tags.map(Self.uniqueNames)
                try edit(&current,
                         title: cleanTitle == original.title ? current.title : cleanTitle,
                         projectID: projectID == original.projectID ? current.projectID : projectID,
                         attendees: people == original.attendees ? current.attendees : people,
                         context: context == original.context ? current.context : context,
                         summary: summary == original.summary ? current.summary : summary,
                         description: cleanDescription == nil || cleanDescription == original.description ? current.description : cleanDescription!,
                         tags: cleanTags == nil || cleanTags == original.tags ? current.tags : cleanTags!,
                         decisions: decisions.map(Self.uniqueNames) == original.decisions.map(\.text) ? nil : decisions,
                         actions: actions.map(Self.uniqueNames) == original.actions.map(\.text) ? nil : actions)
                try write(current)
            }
        }
    }
    /// Pins are a local user choice. Read the latest row so queued clicks and AI results cannot
    /// overwrite one another, and leave all meeting details and summary state untouched.
    public func togglePin(id: String) throws {
        try locked {
            try transaction {
                var meeting = try requireMeeting(id)
                meeting.isPinned.toggle()
                try write(meeting)
            }
        }
    }
    /// Moving a meeting between projects changes only that association, even while AI finishes.
    public func assignProject(id: String, projectID: String?) throws {
        try locked {
            try transaction {
                var meeting = try requireMeeting(id)
                if let projectID, try !allProjects().contains(where: { $0.id == projectID }) {
                    throw RecordiError("That project no longer exists.")
                }
                meeting.projectID = projectID
                meeting.manualFields.insert("projectID")
                try write(meeting)
            }
        }
    }
    private func edit(_ meeting: inout LibraryMeeting, title: String, projectID: String?,
                      attendees: [String], context: String, summary: String?, description: String, tags: [String],
                      decisions: [String]?, actions: [String]?) throws {
        let cleanTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanTitle.isEmpty else { throw RecordiError("Give the meeting a title.") }
        if let projectID, try !allProjects().contains(where: { $0.id == projectID }) {
            throw RecordiError("That project no longer exists.")
        }
        let people = Self.uniqueNames(attendees)
        let cleanDescription = description.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanTags = Self.uniqueNames(tags)
        if cleanTitle != meeting.title { meeting.title = cleanTitle; meeting.manualFields.insert("title") }
        if projectID != meeting.projectID { meeting.projectID = projectID; meeting.manualFields.insert("projectID") }
        if cleanDescription != meeting.description { meeting.description = cleanDescription; meeting.manualFields.insert("description") }
        if cleanTags != meeting.tags { meeting.tags = cleanTags; meeting.manualFields.insert("tags") }
        func editedInsights(_ texts: [String], existing: [LibraryInsight]) -> [LibraryInsight] {
            Self.uniqueNames(texts).map { text in existing.first(where: { $0.text == text }) ?? LibraryInsight(text: text) }
        }
        if let decisions, Self.uniqueNames(decisions) != meeting.decisions.map(\.text) {
            meeting.decisions = editedInsights(decisions, existing: meeting.decisions); meeting.manualFields.insert("decisions")
        }
        if let actions, Self.uniqueNames(actions) != meeting.actions.map(\.text) {
            meeting.actions = editedInsights(actions, existing: meeting.actions); meeting.manualFields.insert("actions")
        }
        if people != meeting.attendees { meeting.manualFields.insert("attendees") }
        if context != meeting.context || people != meeting.attendees {
            meeting.context = context; meeting.attendees = people
            meeting.summaryState = "none"; meeting.summarySourceHash = nil; meeting.summaryError = nil
        }
        if summary != meeting.summary {
            meeting.summary = summary?.trimmingCharacters(in: .whitespacesAndNewlines)
            meeting.manualFields.insert("summary"); meeting.summarySourceHash = meeting.transcriptHash
        }
    }
    public func requestSummary(id: String, automatic: Bool = false) throws {
        try locked {
            try transaction {
                var meeting = try requireMeeting(id)
                guard !meeting.transcriptText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                    throw RecordiError("This meeting does not have a readable transcript yet.")
                }
                // Repeated clicks cannot enqueue duplicate simultaneous requests.
                guard meeting.summaryState != "running" else { return }
                if meeting.summaryState == "pending" {
                    if !automatic && meeting.summaryAutomatic { meeting.summaryAutomatic = false; try write(meeting) }
                    return
                }
                meeting.summaryState = "pending"; meeting.summaryAutomatic = automatic
                meeting.summaryError = nil; try write(meeting)
            }
        }
    }
    public func recoverInterruptedSummaries() throws {
        try locked {
            try transaction {
                for var meeting in try allMeetings() where meeting.summaryState == "running" {
                    meeting.summaryState = "pending"; meeting.summaryError = nil; try write(meeting)
                }
            }
        }
    }
    /// Return an admitted automatic request to its durable queue before any network call.
    public func pauseRunningSummary(id: String) throws {
        try locked {
            try transaction {
                var meeting = try requireMeeting(id)
                guard meeting.summaryState == "running", meeting.summaryAutomatic else { return }
                meeting.summaryState = "pending"; meeting.summaryError = nil; try write(meeting)
            }
        }
    }
    public func nextPendingSummary(allowAutomatic: Bool = true) throws -> LibraryMeeting? {
        try locked {
            try transaction {
                guard var meeting = try allMeetings().filter({ $0.summaryState == "pending" && (allowAutomatic || !$0.summaryAutomatic) }).sorted(by: { $0.createdAt < $1.createdAt }).first else { return nil }
                meeting.summaryState = "running"; meeting.summaryError = nil; try write(meeting)
                return meeting
            }
        }
    }
    public func applyEnrichment(id: String, enrichment: LibraryEnrichment, sourceHash: String) throws {
        try locked {
            try transaction {
                var meeting = try requireMeeting(id)
                guard meeting.summaryState == "running", meeting.transcriptHash == sourceHash else {
                    throw RecordiError("The meeting changed while its summary was being generated. Generate it again to use the latest details.")
                }
                if !meeting.manualFields.contains("title"), !enrichment.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    meeting.title = enrichment.title.trimmingCharacters(in: .whitespacesAndNewlines)
                }
                if !meeting.manualFields.contains("summary") {
                    meeting.summary = enrichment.summary
                    meeting.summarySourceHash = sourceHash
                }
                if !meeting.manualFields.contains("description") { meeting.description = enrichment.description }
                if !meeting.manualFields.contains("attendees") { meeting.attendees = Self.uniqueNames(enrichment.attendees) }
                if !meeting.manualFields.contains("tags") { meeting.tags = Self.uniqueNames(enrichment.tags) }
                if !meeting.manualFields.contains("projectID") {
                    // A fresh analysis may no longer support the earlier automatic grouping.
                    meeting.projectID = nil
                    let existingProjects = try allProjects()
                    if let suggested = enrichment.projectID, existingProjects.contains(where: { $0.id == suggested }) {
                        meeting.projectID = suggested
                    } else if let suggestion = enrichment.suggestedProject,
                              !suggestion.evidence.isEmpty, meeting.transcriptText.contains(suggestion.evidence) {
                        let name = suggestion.name.trimmingCharacters(in: .whitespacesAndNewlines)
                        if let existing = existingProjects.first(where: { Self.projectKey($0.name) == Self.projectKey(name) }) {
                            meeting.projectID = existing.id
                        } else if !name.isEmpty, name.count <= 80, existingProjects.count < 200 {
                            let palette = ["#B55235", "#A73D61", "#7656B0", "#486DC4", "#277E9D", "#33836A", "#7B843B", "#A3782C"]
                            let used = Set(existingProjects.map { $0.colorHex.uppercased() })
                            let requested = suggestion.colorHex.uppercased()
                            let color = palette.contains(requested) && !used.contains(requested) ? requested
                                : (palette.first { !used.contains($0) } ?? palette[existingProjects.count % palette.count])
                            let symbols = ["folder.fill", "leaf.fill", "bolt.fill", "sparkles", "lightbulb.fill", "globe",
                                           "heart.fill", "building.2.fill", "paintbrush.fill", "hammer.fill", "book.fill", "flag.fill"]
                            let project = LibraryProject(name: name, colorHex: color,
                                symbol: symbols.contains(suggestion.symbol) ? suggestion.symbol : "folder.fill",
                                notes: String(suggestion.description.prefix(500)))
                            // Already in an enclosing transaction: avoid nested saveProject transactions.
                            try execute("INSERT INTO projects(id,payload) VALUES(?,?)", [project.id, try encode(project)])
                            meeting.projectID = project.id
                        }
                    }
                }
                meeting.mentionedPeople = Self.uniqueNames(enrichment.mentionedPeople)
                // Retain only genuine source excerpts. Quotes are navigation aids, not invented timestamps.
                func checked(_ insights: [LibraryInsight]) -> [LibraryInsight] {
                    insights.map {
                        LibraryInsight(text: $0.text, evidence: !$0.evidence.isEmpty && meeting.transcriptText.contains($0.evidence) ? $0.evidence : "")
                    }
                }
                if !meeting.manualFields.contains("decisions") { meeting.decisions = checked(enrichment.decisions) }
                if !meeting.manualFields.contains("actions") { meeting.actions = checked(enrichment.actions) }
                meeting.summaryState = "complete"; meeting.summaryError = nil
                try write(meeting)
            }
        }
    }
    public func failSummary(id: String, message: String) throws {
        try locked {
            try transaction {
                var meeting = try requireMeeting(id)
                // Do not let a late failure overwrite details changed while a request was running.
                guard meeting.summaryState == "running" else { return }
                meeting.summaryState = "failed"; meeting.summaryError = message; try write(meeting)
            }
        }
    }

    /// An explicit link resolves renamed legacy transcripts whose original audio cannot be inferred.
    /// An unannotated audio-only library row can be folded into the selected transcript row.
    public func linkAudio(meetingID: String, audioPath: String) throws {
        try locked {
            let url = URL(fileURLWithPath: audioPath).standardizedFileURL
            guard url.deletingLastPathComponent() == paths.audio.standardizedFileURL,
                  ["wav", "mp3", "flac", "m4a"].contains(url.pathExtension.lowercased()),
                  let file = try snapshot(url) else { throw RecordiError("Choose a finished recording from Recordi’s recordings folder.") }
            try transaction {
                var target = try requireMeeting(meetingID)
                if let previous = target.audioPath, previous != url.path, fm.fileExists(atPath: previous) {
                    throw RecordiError("This meeting already has a recording. Its existing link was left unchanged.")
                }
                for owner in try allMeetings() where owner.id != meetingID && owner.audioPath == url.path {
                    guard owner.transcriptPath == nil, owner.projectID == nil, !owner.isPinned, owner.attendees.isEmpty,
                          owner.context.isEmpty, owner.summary == nil, owner.manualFields.isEmpty else {
                        throw RecordiError("That recording belongs to another meeting with saved details. Its details were left unchanged.")
                    }
                    try execute("DELETE FROM meeting_search WHERE id=?", [owner.id])
                    try execute("DELETE FROM meetings WHERE id=?", [owner.id])
                }
                attachAudio(file, to: &target)
                try write(target)
            }
        }
    }

    /// Import/index only. This never moves sources, enqueues transcription, or invokes a network API.
    /// Transcript-only scans can run during capture without probing or treating skipped audio as missing.
    @discardableResult public func syncFiles(includeAudio: Bool = true) throws -> Int {
        try locked {
            let audio = includeAudio ? try files(in: paths.audio, extensions: ["mp3", "flac", "wav", "m4a"]) : []
            let text = try files(in: paths.transcripts, extensions: ["txt"])
            let audioIdentities = Set(audio.map(\.identity))
            let transcriptIdentities = Set(text.map(\.identity))
            let textPaths = Set(text.map { $0.url.path })
            let audioPaths = Set(audio.map { $0.url.path })
            let before = try allMeetings()
            var current = before
            var usedAudio = Set<String>()
            var usedText = Set<String>()
            let previousIDs = Set(before.map(\.id))

            func uniqueIndex(_ indices: [Int]) -> Int? { indices.count == 1 ? indices[0] : nil }
            for file in audio {
                let candidates = current.indices.filter { !usedAudio.contains(current[$0].id) }
                var index = uniqueIndex(candidates.filter { current[$0].audioIdentity == file.identity })
                if index == nil {
                    index = uniqueIndex(candidates.filter {
                        current[$0].audioPath == file.url.path &&
                        (current[$0].audioIdentity == nil || !audioIdentities.contains(current[$0].audioIdentity!))
                    })
                }
                if index == nil {
                    // Attach only if the exact stem is unambiguous across formats and transcript rows.
                    let sameAudioStem = audio.filter { $0.stem == file.stem }
                    if sameAudioStem.count == 1 {
                        index = uniqueIndex(candidates.filter {
                            current[$0].audioPath == nil && (current[$0].originalStem == file.stem ||
                                current[$0].transcriptPath.map { URL(fileURLWithPath: $0).deletingPathExtension().lastPathComponent == file.stem } == true)
                        })
                    }
                }
                if index == nil {
                    var meeting = LibraryMeeting(title: file.stem, recordedAt: Self.recordingDate(file))
                    meeting.originalStem = file.stem
                    current.append(meeting); index = current.count - 1
                }
                let i = index!
                attachAudio(file, to: &current[i]); usedAudio.insert(current[i].id)
            }

            for file in text {
                let candidates = current.indices.filter { !usedText.contains(current[$0].id) }
                var index = uniqueIndex(candidates.filter { current[$0].transcriptIdentity == file.identity })
                if index == nil {
                    index = uniqueIndex(candidates.filter {
                        current[$0].transcriptPath == file.url.path &&
                        (current[$0].transcriptIdentity == nil || !transcriptIdentities.contains(current[$0].transcriptIdentity!))
                    })
                }
                // Fingerprints are used only for missing paths; a copied transcript is not mistaken for a rename.
                var contents: (String, String)?
                var readWarning: String?
                let unchanged = index.map { current[$0].transcriptStamp == file.stamp && current[$0].transcriptIdentity == file.identity } ?? false
                if !unchanged {
                    do {
                        let data = try Data(contentsOf: file.url)
                        guard let value = String(data: data, encoding: .utf8) else { throw RecordiError("The transcript is not UTF-8 text.") }
                        contents = (value, Self.hash(data))
                    } catch {
                        readWarning = "Could not read this transcript: \(error.localizedDescription)"
                    }
                }
                if index == nil, let contents, !contents.0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    index = uniqueIndex(candidates.filter {
                        current[$0].transcriptHash == contents.1 &&
                        current[$0].transcriptPath.map { !textPaths.contains($0) } == true
                    })
                }
                if index == nil {
                    index = uniqueIndex(candidates.filter {
                        current[$0].transcriptPath == nil &&
                        current[$0].audioPath.map { URL(fileURLWithPath: $0).deletingPathExtension().lastPathComponent == file.stem } == true
                    })
                }
                if index == nil {
                    var meeting = LibraryMeeting(title: file.stem, recordedAt: Self.recordingDate(file))
                    meeting.originalStem = file.stem
                    current.append(meeting); index = current.count - 1
                }
                let i = index!
                current[i].transcriptPath = file.url.path; current[i].transcriptIdentity = file.identity
                if let contents {
                    if current[i].transcriptHash != contents.1 {
                        current[i].transcriptText = contents.0; current[i].transcriptHash = contents.1
                        current[i].summaryState = "none"; current[i].summaryError = nil
                    }
                    current[i].transcriptStamp = file.stamp
                }
                current[i].sourceWarning = readWarning
                usedText.insert(current[i].id)
            }
            for i in current.indices {
                var missing: [String] = []
                if includeAudio, let path = current[i].audioPath, !audioPaths.contains(path) { missing.append("Recording is missing from its saved location.") }
                else if !includeAudio, before.first(where: { $0.id == current[i].id })?.sourceWarning?.contains("Recording is missing from its saved location.") == true {
                    missing.append("Recording is missing from its saved location.")
                }
                if let path = current[i].transcriptPath, !textPaths.contains(path) { missing.append("Transcript is missing from its saved location. Its indexed text is still available.") }
                if !missing.isEmpty { current[i].sourceWarning = missing.joined(separator: " ") }
                else if current[i].transcriptPath == nil { current[i].sourceWarning = nil }
            }
            let old = Dictionary(uniqueKeysWithValues: before.map { ($0.id, $0) })
            try transaction {
                for meeting in current where old[meeting.id] != meeting { try write(meeting) }
            }
            return current.filter { !previousIDs.contains($0.id) }.count
        }
    }

    private struct FileSnapshot {
        let url: URL
        let identity: String
        let stamp: String
        let created: Date
        var stem: String { url.deletingPathExtension().lastPathComponent }
    }
    private func files(in directory: URL, extensions: Set<String>) throws -> [FileSnapshot] {
        guard fm.fileExists(atPath: directory.path) else { return [] }
        return try fm.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles])
            .filter { extensions.contains($0.pathExtension.lowercased()) }
            .compactMap { try snapshot($0) }
            .sorted { $0.url.path < $1.url.path }
    }
    private func snapshot(_ url: URL) throws -> FileSnapshot? {
        let attrs = try fm.attributesOfItem(atPath: url.path)
        // Symbolic links are deliberately excluded, even when they point back into the same folder.
        guard attrs[.type] as? FileAttributeType == .typeRegular,
              let inode = attrs[.systemFileNumber] as? NSNumber,
              let device = attrs[.systemNumber] as? NSNumber,
              let modified = attrs[.modificationDate] as? Date,
              let size = attrs[.size] as? NSNumber else { return nil }
        let created = attrs[.creationDate] as? Date ?? modified
        return FileSnapshot(url: url.standardizedFileURL,
                            identity: "\(device):\(inode):\(created.timeIntervalSince1970)",
                            stamp: "\(size):\(modified.timeIntervalSince1970)", created: created)
    }
    private func attachAudio(_ file: FileSnapshot, to meeting: inout LibraryMeeting) {
        if meeting.audioIdentity != file.identity || meeting.audioStamp != file.stamp {
            if let audio = try? AVAudioFile(forReading: file.url), audio.fileFormat.sampleRate > 0 {
                let duration = Double(audio.length) / audio.fileFormat.sampleRate
                meeting.duration = duration.isFinite && duration >= 0 ? duration : nil
            }
        }
        meeting.audioPath = file.url.path; meeting.audioIdentity = file.identity; meeting.audioStamp = file.stamp
    }
    private static func recordingDate(_ file: FileSnapshot) -> Date {
        let formatter = DateFormatter(); formatter.locale = Locale(identifier: "en_US_POSIX"); formatter.isLenient = false
        for (pattern, count, format) in [("^[0-9]{8} [0-9]{6}", 15, "yyyyMMdd HHmmss"),
                                       ("^[0-9]{8} [0-9]{4}", 13, "yyyyMMdd HHmm")] {
            if file.stem.range(of: pattern, options: .regularExpression) != nil {
                formatter.dateFormat = format
                if let date = formatter.date(from: String(file.stem.prefix(count))) { return date }
            }
        }
        return file.created
    }
    public static func hash(_ data: Data) -> String { SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined() }
    private static func uniqueNames(_ names: [String]) -> [String] {
        var seen = Set<String>()
        return names.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter {
            !$0.isEmpty && seen.insert($0.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: .current)).inserted
        }
    }
    private static func projectKey(_ name: String) -> String {
        name.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: Locale(identifier: "en_US_POSIX"))
            .components(separatedBy: .whitespacesAndNewlines).filter { !$0.isEmpty }.joined(separator: " ")
    }

    private func locked<T>(_ body: () throws -> T) rethrows -> T { lock.lock(); defer { lock.unlock() }; return try body() }
    private func transaction<T>(_ body: () throws -> T) throws -> T {
        try execute("BEGIN IMMEDIATE")
        do { let result = try body(); try execute("COMMIT"); return result }
        catch { try? execute("ROLLBACK"); throw error }
    }
    private func encode<T: Encodable>(_ value: T) throws -> String { String(decoding: try encoder.encode(value), as: UTF8.self) }
    private func decode<T: Decodable>(_ type: T.Type, _ json: String) throws -> T {
        do { return try decoder.decode(type, from: Data(json.utf8)) }
        catch { throw RecordiError("A saved meeting library entry could not be read. The database was left untouched.") }
    }
    private func allMeetings() throws -> [LibraryMeeting] {
        try rows("SELECT payload FROM meetings").map { try decode(LibraryMeeting.self, $0[0]) }
    }
    private func allProjects() throws -> [LibraryProject] {
        try rows("SELECT payload FROM projects").map { try decode(LibraryProject.self, $0[0]) }
    }
    private func requireMeeting(_ id: String) throws -> LibraryMeeting {
        guard let row = try rows("SELECT payload FROM meetings WHERE id=?", [id]).first else { throw RecordiError("That meeting is no longer in the library.") }
        return try decode(LibraryMeeting.self, row[0])
    }
    private func write(_ meeting: LibraryMeeting) throws {
        try execute("INSERT INTO meetings(id,payload) VALUES(?,?) ON CONFLICT(id) DO UPDATE SET payload=excluded.payload", [meeting.id, try encode(meeting)])
        let project = try allProjects().first { $0.id == meeting.projectID }
        let content = [meeting.title, meeting.description, meeting.tags.joined(separator: " "), meeting.summary ?? "", meeting.transcriptText, meeting.context,
                       meeting.attendees.joined(separator: " "), meeting.mentionedPeople.joined(separator: " "),
                       project?.name ?? "", project?.notes ?? "",
                       meeting.decisions.map(\.text).joined(separator: " "), meeting.actions.map(\.text).joined(separator: " ")].joined(separator: "\n")
        try execute("DELETE FROM meeting_search WHERE id=?", [meeting.id])
        try execute("INSERT INTO meeting_search(id,content) VALUES(?,?)", [meeting.id, content])
    }
    private func databaseError() -> RecordiError {
        let message = db.map { String(cString: sqlite3_errmsg($0)) } ?? "Could not open the database."
        return RecordiError("Meeting library: \(message)")
    }
    private func statement(_ sql: String, _ values: [String]) throws -> OpaquePointer {
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else { throw databaseError() }
        for (index, value) in values.enumerated() {
            guard value.withCString({ sqlite3_bind_text(stmt, Int32(index + 1), $0, -1, transient) }) == SQLITE_OK else {
                sqlite3_finalize(stmt); throw databaseError()
            }
        }
        return stmt
    }
    private func execute(_ sql: String, _ values: [String] = []) throws {
        let stmt = try statement(sql, values); defer { sqlite3_finalize(stmt) }
        var status = sqlite3_step(stmt)
        while status == SQLITE_ROW { status = sqlite3_step(stmt) }
        guard status == SQLITE_DONE else { throw databaseError() }
    }
    private func rows(_ sql: String, _ values: [String] = []) throws -> [[String]] {
        let stmt = try statement(sql, values); defer { sqlite3_finalize(stmt) }
        var output: [[String]] = []
        var status = sqlite3_step(stmt)
        while status == SQLITE_ROW {
            output.append((0..<sqlite3_column_count(stmt)).map { index in
                sqlite3_column_text(stmt, index).map { String(cString: $0) } ?? ""
            })
            status = sqlite3_step(stmt)
        }
        guard status == SQLITE_DONE else { throw databaseError() }
        return output
    }
}
