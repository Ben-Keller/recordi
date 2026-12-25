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

public final class Worker {
    let store: JobStore
    public let runner: ProcessRunner
    public init(paths: Paths, runner: ProcessRunner = ProcessRunner()) { store = JobStore(paths); self.runner = runner }
    @discardableResult public func runOne(config: Configuration) throws -> Job? {
        let paths = store.paths
        // This helper owns the lock until its child has exited, even if the menu app crashes.
        guard let workerLock = try? FileLock(paths.state.appendingPathComponent("worker.lock")) else { return nil }
        defer { withExtendedLifetime(workerLock) {} }
        guard var job = try store.claimNextJob() else { return nil }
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
            let input = try prepareInput(job.source, config: config, help: help, staging: staging, log: log, note: note)
            let base = staging.appendingPathComponent("transcript").path
            note("Decoding with --max-context 0 (previous-text carryover disabled)")
            let exitCode = try runner.run(config.whisper, ["--model", config.model, "--file", input, "--language", "auto", "--max-context", "0", "--output-txt", "--output-json-full", "--output-file", base], log: log)
            note("Whisper exited: \(exitCode)")
            guard exitCode == 0 else { throw RecordiError("Whisper exited with code \(exitCode). See the recording log.") }
            try publishTranscript(base: base, job: &job)
            note("Transcription complete")
        } catch {
            job.status = runner.isCancelled ? "pending" : "failed"
            job.error = error.localizedDescription; note("\(job.status): \(error.localizedDescription)")
        }
        let queueLock = try FileLock(paths.state.appendingPathComponent("queue.lock"), wait: true)
        defer { withExtendedLifetime(queueLock) {} }
        try store.save(job); return job
    }

    private func prepareInput(_ source: Source, config: Configuration, help: String,
                              staging: URL, log: URL, note: (String) -> Void) throws -> String {
        var input = source.path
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
        return input
    }

    private func publishTranscript(base: String, job: inout Job) throws {
        let paths = store.paths
        let raw = try Data(contentsOf: URL(fileURLWithPath: base + ".json"))
        let transcript = try JSONDecoder().decode(WhisperOutput.self, from: raw)
        try transcript.validate()
        // Empty text is valid for silence; missing or malformed UTF-8 is not.
        let text = try String(contentsOfFile: base + ".txt", encoding: .utf8)
        guard !runner.isCancelled else { throw RecordiError("Processing interrupted.") }
        guard try Source(URL(fileURLWithPath: job.source.path), paths: paths) == job.source else { throw RecordiError("Source changed during transcription.") }
        let draft = paths.logs.appendingPathComponent(job.source.basename + ".review.txt")
        if let warning = transcript.repetitionWarning() {
            try Data(("REVIEW REQUIRED: " + warning + "\n\n" + text).utf8).write(to: draft, options: .atomic)
            throw RecordiError(warning + " Draft saved at " + draft.path + ". Use Retry Failed Jobs to retry.")
        }
        let destination = paths.transcripts.appendingPathComponent(job.source.basename + ".txt")
        try Data(text.utf8).write(to: destination, options: .atomic)
        try? fm.removeItem(at: draft)
        let completed = Date()
        try atomic(Completion(source: job.source, completed: completed, outputs: ["txt"]), to: store.marker(job.source))
        job.status = "complete"; job.completed = completed; job.error = nil
    }
}
