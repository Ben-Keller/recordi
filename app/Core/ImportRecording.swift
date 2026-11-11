import Foundation

public extension JobStore {
    /// Copy external files into managed storage; never move or modify the selected original.
    @discardableResult func importRecording(_ url: URL) throws -> Bool {
        let source = url.standardizedFileURL.resolvingSymlinksInPath()
        guard ["mp3", "flac", "wav", "m4a"].contains(source.pathExtension.lowercased()) else {
            throw RecordiError("Choose an M4A, MP3, FLAC or WAV recording.")
        }
        if source.deletingLastPathComponent() == paths.audio.standardizedFileURL.resolvingSymlinksInPath() {
            return try enqueue(source)
        }
        let staging = paths.queue.appendingPathComponent("import-" + UUID().uuidString + "." + source.pathExtension)
        defer { try? fm.removeItem(at: staging) }
        try fm.copyItem(at: source, to: staging)
        try validateAudio(staging)
        // Reserve the basename across audio formats, transcripts, and remembered jobs.
        var occupied = Set(try jobs().map { $0.source.basename })
        for file in try fm.contentsOfDirectory(at: paths.audio, includingPropertiesForKeys: nil) {
            occupied.insert(file.deletingPathExtension().lastPathComponent)
        }
        let stem = source.deletingPathExtension().lastPathComponent
        var name = stem
        var suffix = 2
        while occupied.contains(name) || fm.fileExists(atPath: paths.transcripts.appendingPathComponent(name + ".txt").path) || fm.fileExists(atPath: paths.completions.appendingPathComponent(name + ".recordi-complete.json").path) {
            name = stem + " (\(suffix))"; suffix += 1
        }
        let destination = paths.audio.appendingPathComponent(name + "." + source.pathExtension.lowercased())
        try fm.moveItem(at: staging, to: destination)
        // Keep the managed copy if enqueue fails, so recovery can pick it up later.
        return try enqueue(destination)
    }
}
