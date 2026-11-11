import Foundation
import AVFoundation

public func validateAudio(_ url: URL) throws {
    let file = try AVAudioFile(forReading: url)
    guard file.length > 0, let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: 16384) else {
        throw RecordiError("Recording has no decodable audio.")
    }
    var frames: AVAudioFramePosition = 0
    while frames < file.length {
        try file.read(into: buffer)
        if buffer.frameLength == 0 { break }
        frames += AVAudioFramePosition(buffer.frameLength)
    }
    // MP3 length is an estimate and its decoder does not support framePosition.
    guard frames > 0, url.pathExtension.lowercased() == "mp3" || frames == file.length else {
        throw RecordiError("Recording could not be fully decoded.")
    }
}
public struct WhisperOutput: Decodable {
    public struct Segment: Decodable {
        public struct Offsets: Decodable { public let from: Int; public let to: Int }
        public let offsets: Offsets
        public let text: String
    }
    public let transcription: [Segment]
    // Conservative quality warning, not deduplication: repetition can replace real speech.
    public func repetitionWarning() -> String? {
        var words: [String] = []
        var times: [(Int, Int)] = []
        for segment in transcription {
            let tokens = segment.text.lowercased().components(separatedBy: CharacterSet.alphanumerics.inverted).filter { !$0.isEmpty }
            words.append(contentsOf: tokens)
            times.append(contentsOf: tokens.map { _ in (segment.offsets.from, segment.offsets.to) })
        }
        for start in words.indices {
            for length in 1...16 {
                let repeats = length == 1 ? 20 : (length < 4 ? 12 : 8)
                let end = start + length * repeats
                guard end <= words.count else { continue }
                // Short phrases spread across a long discussion are not a repetition loop.
                guard times[end - 1].1 - times[start].0 <= 120_000 else { continue }
                if (start + length..<end).allSatisfy({ words[$0] == words[start + ($0 - start) % length] }) {
                    func stamp(_ ms: Int) -> String { String(format: "%02d:%02d", ms / 60_000, (ms / 1000) % 60) }
                    return "Possible repetition loop at \(stamp(times[start].0))–\(stamp(times[end - 1].1)). Transcript needs review; audio is unchanged."
                }
            }
        }
        return nil
    }
    public func validate() throws {
        var last = -1
        for s in transcription {
            guard s.offsets.from >= last, s.offsets.to >= s.offsets.from else { throw RecordiError("Invalid transcript timestamps.") }
            last = s.offsets.from
        }
    }
}
public final class Worker {
    let store: JobStore
    public let runner: ProcessRunner
    public init(paths: Paths, runner: ProcessRunner = ProcessRunner()) { store = JobStore(paths); self.runner = runner }
    @discardableResult public func runOne(config: Configuration) throws -> Job? {
        let paths = store.paths
        // This helper owns the lock until its child has exited, even if the menu app crashes.
        guard let workerLock = try? FileLock(paths.state.appendingPathComponent("worker.lock")) else { return nil }
        defer { withExtendedLifetime(workerLock) {} }
        var selected: Job?
        do {
            let queueLock = try FileLock(paths.state.appendingPathComponent("queue.lock"), wait: true)
            defer { withExtendedLifetime(queueLock) {} }
            for var job in try store.jobs() where job.status == "processing" {
                job.status = store.successful(job.source) ? "complete" : "pending"; try store.save(job)
            }
            // A crash after writing completion can bypass the staging defer. Only
            // remove disposable WAV/transcript work folders for finished jobs while
            // this process exclusively owns the worker and queue locks.
            for job in try store.jobs() where ["complete", "failed"].contains(job.status) && job.source.id.range(of: "^[a-f0-9]{64}$", options: .regularExpression) != nil {
                try? fm.removeItem(at: paths.queue.appendingPathComponent(job.source.id + ".work"))
            }
            selected = try store.jobs().first { $0.status == "pending" }
            if var job = selected { job.status = "processing"; job.attempts += 1; job.error = nil; try store.save(job); selected = job }
        }
        guard var job = selected else { return nil }
        let log = paths.logs.appendingPathComponent(job.source.basename + ".log")
        func note(_ text: String) {
            if !fm.fileExists(atPath: log.path) { fm.createFile(atPath: log.path, contents: nil) }
            if let handle = try? FileHandle(forWritingTo: log) {
                defer { try? handle.close() }; _ = try? handle.seekToEnd()
                try? handle.write(contentsOf: Data("\(Date().ISO8601Format()) \(text)\n".utf8))
            }
        }
        let staging = paths.queue.appendingPathComponent(job.source.id + ".work")
        defer { try? fm.removeItem(at: staging) }
        do {
            note("Attempt \(job.attempts); source: \(job.source.path); Whisper: \(config.whisper); model: \(config.model)")
            guard fm.isExecutableFile(atPath: config.whisper) else { throw RecordiError("whisper-cli is missing. Rerun install.sh.") }
            guard fm.fileExists(atPath: config.model) else { throw RecordiError("Whisper model is missing. Rerun install.sh.") }
            guard try Source(URL(fileURLWithPath: job.source.path), paths: paths) == job.source else {
                throw RecordiError("Source changed after enqueueing. Original audio was left untouched.")
            }
            if store.successful(job.source) { job.status = "complete"; try store.save(job); return job }
            try validateAudio(URL(fileURLWithPath: job.source.path))
            let help = try runner.capture(config.whisper, ["--help"])
            for flag in ["--model", "--file", "--language", "--max-context", "--output-txt", "--output-json-full", "--output-file"] {
                guard help.contains(flag) else { throw RecordiError("Installed whisper-cli lacks \(flag). Rerun install.sh.") }
            }
            note((try? runner.capture(config.whisper, ["--version"])) ?? "Version unavailable")
            try? fm.removeItem(at: staging); try fm.createDirectory(at: staging, withIntermediateDirectories: true)
            var input = job.source.path
            let format = URL(fileURLWithPath: input).pathExtension.lowercased()
            let needsConversion = (format == "flac" && !config.directFLAC) || (format == "mp3" && !help.contains("mp3"))
            if format == "m4a" {
                let wav = staging.appendingPathComponent("input.wav")
                note("Decoding AAC locally to temporary PCM for transcription")
                try AudioEncoding.transcriptionWAV(source: URL(fileURLWithPath: input), destination: wav, isCancelled: { self.runner.isCancelled })
                input = wav.path
            } else if needsConversion {
                guard let ffmpeg = config.ffmpeg else { throw RecordiError("Audio conversion requires ffmpeg. Rerun install.sh.") }
                let wav = staging.appendingPathComponent("input.wav").path
                note("Converting audio to temporary WAV")
                guard try runner.run(ffmpeg, ["-nostdin", "-v", "error", "-i", input, "-ar", "16000", "-ac", "1", "-c:a", "pcm_s16le", wav], log: log) == 0 else { throw RecordiError("Audio conversion failed.") }
                input = wav
            }
            let base = staging.appendingPathComponent("transcript").path
            note("Decoding with --max-context 0 (previous-text carryover disabled)")
            let exitCode = try runner.run(config.whisper, ["--model", config.model, "--file", input, "--language", "auto", "--max-context", "0", "--output-txt", "--output-json-full", "--output-file", base], log: log)
            note("Whisper exited: \(exitCode)")
            guard exitCode == 0 else { throw RecordiError("Whisper exited with code \(exitCode). See the recording log.") }
            let raw = try Data(contentsOf: URL(fileURLWithPath: base + ".json"))
            let transcript = try JSONDecoder().decode(WhisperOutput.self, from: raw)
            try transcript.validate()
            // Empty text is valid for silence; missing or malformed UTF-8 is not.
            _ = try String(contentsOfFile: base + ".txt", encoding: .utf8)
            guard !runner.isCancelled else { throw RecordiError("Processing interrupted.") }
            guard try Source(URL(fileURLWithPath: job.source.path), paths: paths) == job.source else { throw RecordiError("Source changed during transcription.") }
            let draft = paths.logs.appendingPathComponent(job.source.basename + ".review.txt")
            if let warning = transcript.repetitionWarning() {
                let text = try String(contentsOfFile: base + ".txt", encoding: .utf8)
                try Data(("REVIEW REQUIRED: " + warning + "\n\n" + text).utf8).write(to: draft, options: .atomic)
                throw RecordiError(warning + " Draft saved at " + draft.path + ". Use Retry Failed Jobs to retry.")
            }
            for ext in ["txt"] {
                try Data(contentsOf: URL(fileURLWithPath: base + "." + ext)).write(to: paths.transcripts.appendingPathComponent(job.source.basename + "." + ext), options: .atomic)
            }
            try? fm.removeItem(at: draft)
            let completed = Date()
            try atomic(Completion(source: job.source, completed: completed, outputs: ["txt"]), to: store.marker(job.source))
            job.status = "complete"; job.completed = completed; job.error = nil
            note("Transcription complete")
        } catch {
            job.status = runner.isCancelled ? "pending" : "failed"
            job.error = error.localizedDescription; note("\(job.status): \(error.localizedDescription)")
        }
        let queueLock = try FileLock(paths.state.appendingPathComponent("queue.lock"), wait: true)
        defer { withExtendedLifetime(queueLock) {} }
        try store.save(job); return job
    }
}
public final class RecoveryScanner {
    private var observed: [String: (Source, Date)] = [:]
    public init() {}
    public func scan(paths: Paths, confirmedIdle: Bool, now: Date = Date()) throws {
        guard confirmedIdle else { observed.removeAll(); return }
        let store = JobStore(paths)
        let known = Set(try store.jobs().filter { $0.status != "complete" }.map { $0.source.id })
        for url in try fm.contentsOfDirectory(at: paths.audio, includingPropertiesForKeys: nil) where ["flac", "wav", "mp3", "m4a"].contains(url.pathExtension.lowercased()) {
            guard let source = try? Source(url, paths: paths), !known.contains(source.id), !store.successful(source) else { continue }
            if let previous = observed[source.path], previous.0 == source, now.timeIntervalSince(previous.1) >= 15,
               now.timeIntervalSince1970 - source.modified >= 15 {
                // Worker validates full decoding before invoking Whisper; unreadable files become failed jobs.
                try store.enqueue(url)
            } else if observed[source.path]?.0 != source { observed[source.path] = (source, now) }
        }
    }
}
