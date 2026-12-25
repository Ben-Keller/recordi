import Foundation
import AVFoundation

extension LibraryStore {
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
                                           directory: paths.audio, extensions: Source.audioExtensions)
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
                        ? (try? JSONDecoder().decode(Job.self, from: data))?.source
                        : (try? JSONDecoder().decode(Completion.self, from: data))?.source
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

    /// An explicit link resolves renamed legacy transcripts whose original audio cannot be inferred.
    /// An unannotated audio-only library row can be folded into the selected transcript row.
    public func linkAudio(meetingID: String, audioPath: String) throws {
        try locked {
            let url = URL(fileURLWithPath: audioPath).standardizedFileURL
            guard url.deletingLastPathComponent() == paths.audio.standardizedFileURL,
                  Source.audioExtensions.contains(url.pathExtension.lowercased()),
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
            let audio = includeAudio ? try files(in: paths.audio, extensions: Source.audioExtensions) : []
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
}
