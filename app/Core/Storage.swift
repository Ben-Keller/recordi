import Foundation
import CryptoKit
import Darwin

public struct RecordiError: LocalizedError {
    public let message: String
    public init(_ message: String) { self.message = message }
    public var errorDescription: String? { message }
}
public let fm = FileManager.default
public func atomic<T: Encodable>(_ value: T, to url: URL) throws {
    let encoder = JSONEncoder(); encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
    try encoder.encode(value).write(to: url, options: .atomic)
}
public func readJSON<T: Decodable>(_ type: T.Type, _ url: URL) throws -> T {
    try JSONDecoder().decode(type, from: Data(contentsOf: url))
}
public struct Paths: Sendable {
    public let home: URL
    public init(home: URL = fm.homeDirectoryForCurrentUser) { self.home = home }
    public var support: URL { home.appendingPathComponent("Library/Application Support/Recordi") }
    public var recordi: URL { home.appendingPathComponent("Documents/Recordi") }
    public var audio: URL { recordi.appendingPathComponent("recordings") }
    public var transcripts: URL { recordi.appendingPathComponent("transcripts") }
    public var logs: URL { recordi.appendingPathComponent("logs") }
    public var queue: URL { support.appendingPathComponent("queue") }
    public var state: URL { support.appendingPathComponent("state") }
    public var completions: URL { support.appendingPathComponent("completions") }
    public var model: URL { support.appendingPathComponent("models/ggml-large-v3-turbo.bin") }
    public var app: URL { home.appendingPathComponent("Applications/Recordi.app") }
    public var executable: URL { app.appendingPathComponent("Contents/MacOS/Recordi") }
    public func create() throws {
        for dir in [audio, transcripts, logs, queue, state, completions, model.deletingLastPathComponent()] {
            try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        }
    }
}
public final class FileLock {
    private var fd: Int32 = -1
    public init(_ url: URL, wait: Bool = false) throws {
        fd = Darwin.open(url.path, O_CREAT | O_RDWR | O_CLOEXEC, S_IRUSR | S_IWUSR)
        guard fd >= 0 else { throw RecordiError("Cannot open lock: \(url.path)") }
        guard flock(fd, LOCK_EX | (wait ? 0 : LOCK_NB)) == 0 else {
            Darwin.close(fd); fd = -1; throw RecordiError("Another Recordi process is busy.")
        }
    }
    deinit { if fd >= 0 { flock(fd, LOCK_UN); Darwin.close(fd) } }
}
public struct Source: Codable, Equatable {
    public static let audioExtensions: Set<String> = ["m4a", "mp3", "flac", "wav"]
    public let path: String
    public let size: Int64
    public let modified: Double
    public let id: String
    public init(_ url: URL, paths: Paths) throws {
        let resolved = url.standardizedFileURL.resolvingSymlinksInPath()
        guard resolved.deletingLastPathComponent() == paths.audio.standardizedFileURL.resolvingSymlinksInPath(),
              Source.audioExtensions.contains(resolved.pathExtension.lowercased()) else {
            throw RecordiError("Recording must be an M4A, MP3, FLAC or WAV directly inside \(paths.audio.path).")
        }
        let attrs = try fm.attributesOfItem(atPath: resolved.path)
        guard attrs[.type] as? FileAttributeType == .typeRegular,
              let n = attrs[.size] as? NSNumber, n.int64Value > 0,
              let m = attrs[.modificationDate] as? Date else { throw RecordiError("Recording is empty or not a regular file.") }
        path = resolved.path; size = n.int64Value; modified = m.timeIntervalSince1970
        // Identity intentionally excludes metadata: an existing source path is never a new output destination.
        id = SHA256.hash(data: Data(path.utf8)).map { String(format: "%02x", $0) }.joined()
    }
    public var basename: String { URL(fileURLWithPath: path).deletingPathExtension().lastPathComponent }
}

public struct AppRecordingStatus: Codable {
    public let reply: SessionReply
    public let pid: Int32
    public let updated: Date
    public let backend: String
    public init(reply: SessionReply, pid: Int32, backend: String) {
        self.reply = reply; self.pid = pid; self.backend = backend; updated = Date()
    }
}
