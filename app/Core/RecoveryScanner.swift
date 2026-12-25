import Foundation

public final class RecoveryScanner {
    private var observed: [String: (Source, Date)] = [:]
    public init() {}
    public func scan(paths: Paths, confirmedIdle: Bool, now: Date = Date()) throws {
        guard confirmedIdle else { observed.removeAll(); return }
        let store = JobStore(paths)
        let known = Set(try store.jobs().filter { $0.status != "complete" }.map { $0.source.id })
        for url in try fm.contentsOfDirectory(at: paths.audio, includingPropertiesForKeys: nil) where Source.audioExtensions.contains(url.pathExtension.lowercased()) {
            guard let source = try? Source(url, paths: paths), !known.contains(source.id), !store.successful(source) else { continue }
            if let previous = observed[source.path], previous.0 == source, now.timeIntervalSince(previous.1) >= 15,
               now.timeIntervalSince1970 - source.modified >= 15 {
                // Worker validates full decoding before invoking Whisper; unreadable files become failed jobs.
                try store.enqueue(url)
            } else if observed[source.path]?.0 != source { observed[source.path] = (source, now) }
        }
    }
}
