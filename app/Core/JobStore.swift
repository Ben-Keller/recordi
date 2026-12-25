import Foundation

public struct Job: Codable {
    public var source: Source
    public var status: String = "pending"
    public var attempts: Int = 0
    public var error: String?
    public var created: Date = Date()
    public var completed: Date?
}
public struct Completion: Codable {
    public let source: Source
    public let completed: Date
    public let outputs: [String]
    public init(source: Source, completed: Date = Date(), outputs: [String] = ["txt"]) {
        self.source = source; self.completed = completed; self.outputs = outputs
    }
}
public final class JobStore {
    public let paths: Paths
    public init(_ paths: Paths) { self.paths = paths }

    /// Called with worker.lock held. Recover and claim from one ordered snapshot
    /// under queue.lock so two workers cannot claim the same source.
    func claimNextJob() throws -> Job? {
        let lock = try FileLock(paths.state.appendingPathComponent("queue.lock"), wait: true)
        defer { withExtendedLifetime(lock) {} }
        var selected: Job?
        for var job in try jobs() {
            if job.status == "processing" {
                job.status = successful(job.source) ? "complete" : "pending"
                try save(job)
            }
            if job.status == "pending", selected == nil {
                selected = job
            } else if ["complete", "failed"].contains(job.status),
                      job.source.id.range(of: "^[a-f0-9]{64}$", options: .regularExpression) != nil {
                // A crash after publishing may have left disposable work files.
                try? fm.removeItem(at: paths.queue.appendingPathComponent(job.source.id + ".work"))
            }
        }
        guard var job = selected else { return nil }
        job.status = "processing"
        job.attempts += 1
        job.error = nil
        try save(job)
        return job
    }

    public func jobs() throws -> [Job] {
        try fm.contentsOfDirectory(at: paths.queue, includingPropertiesForKeys: nil)
            .filter { $0.pathExtension == "json" }.map { try readJSON(Job.self, $0) }
            .sorted { $0.created < $1.created }
    }
    public func save(_ job: Job) throws { try atomic(job, to: paths.queue.appendingPathComponent(job.source.id + ".json")) }
    public func marker(_ source: Source) -> URL { paths.completions.appendingPathComponent(source.basename + ".recordi-complete.json") }
    public func successful(_ source: Source) -> Bool {
        guard let c = try? readJSON(Completion.self, marker(source)), c.source == source,
              c.outputs == ["txt"] else { return false }
        // Completion belongs to the unchanged audio, not to a user-editable transcript name.
        return true
    }
    @discardableResult public func enqueue(_ url: URL) throws -> Bool {
        let lock = try FileLock(paths.state.appendingPathComponent("queue.lock"), wait: true)
        defer { withExtendedLifetime(lock) {} }
        let source = try Source(url, paths: paths)
        if successful(source) { return false }
        if var existing = try jobs().first(where: { $0.source.id == source.id }) {
            if existing.status == "complete", existing.source == source {
                existing.status = "pending"; existing.completed = nil; try save(existing); return true
            }
            return false
        }
        // A WAV and a FLAC with the same basename must not overwrite each other's products.
        if try jobs().contains(where: { $0.source.basename == source.basename }) {
            throw RecordiError("Another recording already owns transcript basename: \(source.basename)")
        }
        if fm.fileExists(atPath: marker(source).path) {
            guard let completion = try? readJSON(Completion.self, marker(source)), completion.source == source else {
                throw RecordiError("Source changed after completion: \(source.basename). Existing transcript retained.")
            }
        } else if ["txt"].contains(where: { fm.fileExists(atPath: paths.transcripts.appendingPathComponent(source.basename + "." + $0).path) }) {
            throw RecordiError("Existing transcript has no Recordi completion record: \(source.basename). It was left untouched.")
        }
        try save(Job(source: source)); return true
    }
    public func retryFailed() throws {
        let lock = try FileLock(paths.state.appendingPathComponent("queue.lock"), wait: true)
        defer { withExtendedLifetime(lock) {} }
        for var job in try jobs() where job.status == "failed" {
            job.status = "pending"; job.error = nil; try save(job)
        }
    }
    public func latest() -> URL? {
        // Resolve from the actual files so Finder can reveal renamed transcripts too.
        let files = (try? fm.contentsOfDirectory(at: paths.transcripts,
            includingPropertiesForKeys: [.contentModificationDateKey, .isRegularFileKey])) ?? []
        return files.filter { $0.pathExtension.lowercased() == "txt" }
            .compactMap { url -> (URL, Date)? in
                guard let values = try? url.resourceValues(forKeys: [.contentModificationDateKey, .isRegularFileKey]),
                      values.isRegularFile == true, let date = values.contentModificationDate else { return nil }
                return (url, date)
            }.max { $0.1 < $1.1 }?.0
    }
}
