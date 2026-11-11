import Foundation
import AVFoundation

public enum NativeRecovery {
    /// Only files created before this app launch can belong to an interrupted recording.
    public static func recover(_ paths: Paths, before launch: Date) throws -> Int {
        let lock = try FileLock(paths.state.appendingPathComponent("cleanup.lock"), wait: true)
        defer { withExtendedLifetime(lock) {} }
        var recovered = try NativeArchive.recover(paths, before: launch)
        let directory = paths.audio.appendingPathComponent("In Progress")
        guard fm.fileExists(atPath: directory.path) else { return recovered }
        for file in try fm.contentsOfDirectory(at: directory, includingPropertiesForKeys: [.creationDateKey]) where file.pathExtension == "wav" {
            guard let created = try file.resourceValues(forKeys: [.creationDateKey]).creationDate, created < launch,
                  let audio = try? AVAudioFile(forReading: file), audio.length > 0 else { continue }
            var destination = paths.audio.appendingPathComponent(file.lastPathComponent)
            if fm.fileExists(atPath: destination.path) { destination = paths.audio.appendingPathComponent(file.deletingPathExtension().lastPathComponent + " Recovered " + UUID().uuidString + ".wav") }
            try fm.moveItem(at: file, to: destination)
            try JobStore(paths).enqueue(destination); recovered += 1
        }
        return recovered
    }
}
