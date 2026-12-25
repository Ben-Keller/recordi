import Foundation
import SQLite3
import CryptoKit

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

    public static func hash(_ data: Data) -> String { SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined() }
    func locked<T>(_ body: () throws -> T) rethrows -> T { lock.lock(); defer { lock.unlock() }; return try body() }
    func transaction<T>(_ body: () throws -> T) throws -> T {
        try execute("BEGIN IMMEDIATE")
        do { let result = try body(); try execute("COMMIT"); return result }
        catch { try? execute("ROLLBACK"); throw error }
    }
    func encode<T: Encodable>(_ value: T) throws -> String { String(decoding: try encoder.encode(value), as: UTF8.self) }
    private func decode<T: Decodable>(_ type: T.Type, _ json: String) throws -> T {
        do { return try decoder.decode(type, from: Data(json.utf8)) }
        catch { throw RecordiError("A saved meeting library entry could not be read. The database was left untouched.") }
    }
    func allMeetings() throws -> [LibraryMeeting] {
        try rows("SELECT payload FROM meetings").map { try decode(LibraryMeeting.self, $0[0]) }
    }
    func allProjects() throws -> [LibraryProject] {
        try rows("SELECT payload FROM projects").map { try decode(LibraryProject.self, $0[0]) }
    }
    func requireMeeting(_ id: String) throws -> LibraryMeeting {
        guard let row = try rows("SELECT payload FROM meetings WHERE id=?", [id]).first else { throw RecordiError("That meeting is no longer in the library.") }
        return try decode(LibraryMeeting.self, row[0])
    }
    func write(_ meeting: LibraryMeeting) throws {
        try execute("INSERT INTO meetings(id,payload) VALUES(?,?) ON CONFLICT(id) DO UPDATE SET payload=excluded.payload", [meeting.id, try encode(meeting)])
        let project = try meeting.projectID.flatMap { id in
            try rows("SELECT payload FROM projects WHERE id=?", [id]).first.map {
                try decode(LibraryProject.self, $0[0])
            }
        }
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
    func execute(_ sql: String, _ values: [String] = []) throws {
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
