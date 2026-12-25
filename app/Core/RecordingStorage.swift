import Foundation

public enum RecordingStorage {
    public static func available(at url: URL) throws -> Int64 {
        let attributes = try fm.attributesOfFileSystem(forPath: url.path)
        guard let bytes = attributes[.systemFreeSize] as? NSNumber else { throw RecordiError("Cannot check free recording space.") }
        return bytes.int64Value
    }
    /// Live source: 192 KB/s. Cleanup additionally needs mono PCM + AAC. Reserve
    /// that space before the volume fills, plus headroom for checks and other apps.
    public static func reserve(seconds: Double) -> Int64 {
        256 * 1024 * 1024 + Int64(max(0, seconds) * 112000)
    }
    public static func mustStop(available: Int64, seconds: Double) -> Bool {
        available <= reserve(seconds: seconds) + 15 * 304000
    }
    public static func warning(available: Int64, seconds: Double) -> String? {
        let minutes = max(0, Int(Double(available - reserve(seconds: seconds)) / 304000 / 60))
        guard available < 2 * 1024 * 1024 * 1024 || minutes < 20 else { return nil }
        return "Recording storage is low (about \(minutes) minutes of room remaining at the current recording rate). Free disk space now; Recordi will alert you if it has to stop."
    }
    public static func checkCleanup(source: URL) throws {
        let size = (try fm.attributesOfItem(atPath: source.path)[.size] as? NSNumber)?.int64Value ?? 0
        let needed = size / 2 + size / 12 + 64 * 1024 * 1024
        guard try available(at: source) > needed else {
            throw RecordiError("Not enough disk space to clean up this recording. Its original audio is safe in recordings/In Progress/Sources. Free space, then restart Recordi to finish it.")
        }
    }

    public static func checkStorage(_ paths: Paths) throws {
        if try available(at: paths.audio) < 1024 * 1024 * 1024 {
            throw RecordiError("Less than 1 GB of disk space remains. Free some space before recording.")
        }
        let probe = paths.audio.appendingPathComponent(".recordi-write-check-" + UUID().uuidString)
        defer { try? fm.removeItem(at: probe) }
        try Data("Recordi".utf8).write(to: probe, options: .atomic)
    }
}
