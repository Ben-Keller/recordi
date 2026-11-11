import Foundation
import AVFoundation

/// In Progress/Sources are deliberately outside the top-level audio scan. One meeting, one finished file.
public enum NativeArchive {
    private struct Receipt: Codable {
        var outputName: String
        var outputIdentity: String
        var queued: Bool
        var keepOriginal: Bool
    }
    public static func directory(_ paths: Paths) -> URL { paths.audio.appendingPathComponent("In Progress/Sources", isDirectory: true) }
    public static func create(_ paths: Paths, name: String) throws -> URL {
        let folder = directory(paths).appendingPathComponent(name, isDirectory: true)
        guard !fm.fileExists(atPath: folder.path) else { throw RecordiError("An original recording already has this name.") }
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder.appendingPathComponent("sources.wav")
    }
    public static func identity(_ url: URL) throws -> String {
        let a = try fm.attributesOfItem(atPath: url.path)
        guard a[.type] as? FileAttributeType == .typeRegular,
              let device = a[.systemNumber] as? NSNumber, let inode = a[.systemFileNumber] as? NSNumber,
              let created = a[.creationDate] as? Date else { throw RecordiError("Expected a regular recording file.") }
        return "\(device):\(inode):\(created.timeIntervalSince1970)"
    }
    private static func folders(_ paths: Paths) throws -> [URL] {
        let root = directory(paths)
        guard fm.fileExists(atPath: root.path) else { return [] }
        return try fm.contentsOfDirectory(at: root, includingPropertiesForKeys: nil).filter {
            (try? fm.attributesOfItem(atPath: $0.path)[.type] as? FileAttributeType) == .typeDirectory
        }
    }
    public static func original(for identity: String?, paths: Paths) throws -> URL? {
        guard let identity else { return nil }
        return try folders(paths).first { folder in
            (try? readJSON(Receipt.self, folder.appendingPathComponent("finished.json")))?.outputIdentity == identity
        }
    }
    /// Called under cleanup.lock by the app and startup recovery. The receipt is saved
    /// before publication so a crash between moving the file and enqueueing it is retryable.
    @discardableResult public static func finish(_ source: URL, paths: Paths, keepOriginal: Bool = false) throws -> URL {
        let folder = source.deletingLastPathComponent()
        guard source.lastPathComponent == "sources.wav", folder.deletingLastPathComponent().standardizedFileURL == directory(paths).standardizedFileURL,
              folder.resolvingSymlinksInPath() == folder.standardizedFileURL else { throw RecordiError("Original recording is outside the archive.") }
        let receiptURL = folder.appendingPathComponent("finished.json")
        var receipt: Receipt
        var output: URL
        if fm.fileExists(atPath: receiptURL.path) {
            receipt = try readJSON(Receipt.self, receiptURL)
            guard URL(fileURLWithPath: receipt.outputName).lastPathComponent == receipt.outputName else { throw RecordiError("Invalid original recording receipt.") }
            let candidates = try fm.contentsOfDirectory(at: paths.audio, includingPropertiesForKeys: nil)
            if let existing = candidates.first(where: { (try? identity($0)) == receipt.outputIdentity }) {
                output = existing
            } else {
                output = paths.audio.appendingPathComponent(receipt.outputName)
                let stage = folder.appendingPathComponent("finished." + output.pathExtension)
                guard !receipt.queued, (try? identity(stage)) == receipt.outputIdentity, !fm.fileExists(atPath: output.path) else {
                    // A previously completed meeting may have been removed outside Recordi.
                    // Do not resurrect it or overwrite a replacement.
                    throw RecordiError("The finished recording was moved or removed. Its original is still in Recordings → In Progress/Sources.")
                }
                try fm.moveItem(at: stage, to: output)
            }
        } else {
            _ = try identity(source)
            let wave = folder.appendingPathComponent("finished.wav")
            if fm.fileExists(atPath: wave.path) { try fm.removeItem(at: wave) }
            try RecordingStorage.checkCleanup(source: source)
            try RecordingCleanup.render(source: source, destination: wave)
            let stage = folder.appendingPathComponent("finished.m4a")
            if fm.fileExists(atPath: stage.path) { try fm.removeItem(at: stage) }
            try AudioEncoding.compress(source: wave, destination: stage)
            let stem = folder.lastPathComponent
            output = paths.audio.appendingPathComponent(stem + "." + stage.pathExtension)
            if fm.fileExists(atPath: output.path) {
                output = paths.audio.appendingPathComponent(stem + " Recovered " + UUID().uuidString.prefix(8) + "." + stage.pathExtension)
            }
            receipt = Receipt(outputName: output.lastPathComponent, outputIdentity: try identity(stage), queued: false, keepOriginal: keepOriginal)
            try atomic(receipt, to: receiptURL)
            try fm.moveItem(at: stage, to: output)
        }
        if !receipt.queued {
            try JobStore(paths).enqueue(output)
            receipt.queued = true; try atomic(receipt, to: receiptURL)
        }
        // Never remove the recoverable sources until the published compressed audio
        // fully decodes, has its recorded identity, and is safely queued for transcription.
        try validateAudio(output)
        guard try identity(output) == receipt.outputIdentity else { throw RecordiError("Finished audio changed. Temporary sources were kept.") }
        if !receipt.keepOriginal { try fm.removeItem(at: folder) }
        else { try? fm.removeItem(at: folder.appendingPathComponent("finished.wav")) }
        return output
    }
    public static func recover(_ paths: Paths, before launch: Date) throws -> Int {
        var count = 0, errors: [String] = []
        for folder in try folders(paths) {
            let source = folder.appendingPathComponent("sources.wav")
            guard let created = try? folder.resourceValues(forKeys: [.creationDateKey]).creationDate, created < launch else { continue }
            let receipt = try? readJSON(Receipt.self, folder.appendingPathComponent("finished.json"))
            if receipt?.queued == true && receipt?.keepOriginal == true { continue }
            // A crash during removal may already have removed sources.wav; the
            // receipt still lets us verify the published file and finish removal.
            if receipt == nil {
                guard let audio = try? AVAudioFile(forReading: source), audio.length > 0 else { continue }
            }
            do { try finish(source, paths: paths); count += 1 }
            catch { errors.append(folder.lastPathComponent + ": " + error.localizedDescription) }
        }
        if !errors.isEmpty { throw RecordiError(errors.joined(separator: "\n")) }
        return count
    }
}
