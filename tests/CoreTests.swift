import Foundation
import AVFoundation
import RecordiCore

final class CoreTests {
    var paths: Paths!
    var root: URL!
    func setUpWithError() throws {
        root = fm.temporaryDirectory.appendingPathComponent("Recordi tests ü ' " + UUID().uuidString)
        paths = Paths(home: root); try paths.create()
    }
    func tearDownWithError() throws { try? fm.removeItem(at: root) }
    func audio(_ name: String = "Meeting ' İstanbul.wav") throws -> URL {
        let url = paths.audio.appendingPathComponent(name)
        let fixture = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent(name.lowercased().hasSuffix(".mp3") ? "fixtures/jfk.mp3" : "fixtures/jfk.wav")
        try fm.copyItem(at: fixture, to: url); return url
    }
    func mock(fail: Bool = false, delay: Bool = false) throws -> Configuration {
        let script = root.appendingPathComponent("mock whisper ' ü")
        let body = """
        #!/bin/bash
        set -eu
        if [[ "$1" == "--help" ]]; then
          echo 'supported audio formats: flac, mp3, wav --model --file --language --max-context --output-txt --output-srt --output-json-full --output-file'; exit 0
        fi
        if [[ "$1" == "--version" ]]; then echo 'Mock 1'; exit 0; fi
        \(delay ? "/bin/sleep 0.5" : ":")
        \(fail ? "exit 9" : ":")
        [[ " $* " == *" --max-context 0 "* ]] || exit 18
        while [[ $# -gt 0 ]]; do
          if [[ "$1" == "--output-file" ]]; then base="$2"; shift 2; else shift; fi
        done
        printf '%s' 'Hello from a local meeting.' > "$base.txt"
        printf '1\\n00:00:00,000 --> 00:00:02,000\\nHello from a local meeting.\\n' > "$base.srt"
        printf '%s' '{"transcription":[{"offsets":{"from":0,"to":2000},"text":" Hello from a local meeting."}]}' > "$base.json"
        """
        try Data(body.utf8).write(to: script)
        try fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: script.path)
        try Data("mock".utf8).write(to: paths.model)
        return Configuration(whisper: script.path, model: paths.model.path)
    }
    func testManualImportPreservesOriginalAndAvoidsCollisions() throws {
        let original = root.appendingPathComponent("Selected meeting.wav")
        let fixture = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("fixtures/jfk.wav")
        try fm.copyItem(at: fixture, to: original)
        let bytes = try Data(contentsOf: original)
        let store = JobStore(paths)
        try Data("existing transcript".utf8).write(to: paths.transcripts.appendingPathComponent("Selected meeting.txt"))
        checkTrue(try store.importRecording(original))
        checkEqual(try store.jobs().first?.source.basename, "Selected meeting (2)")
        checkEqual(try Data(contentsOf: original), bytes)
        let imported = paths.audio.appendingPathComponent("Selected meeting (2).wav")
        checkEqual(try Data(contentsOf: imported), bytes)
        checkFalse(try store.importRecording(imported))
        checkEqual(try Worker(paths: paths).runOne(config: mock())?.status, "complete")
        checkTrue(fm.fileExists(atPath: paths.transcripts.appendingPathComponent("Selected meeting (2).txt").path))
        let bad = root.appendingPathComponent("broken.wav")
        try Data("not audio".utf8).write(to: bad)
        checkThrows(try store.importRecording(bad))
        checkThrows(try store.importRecording(root.appendingPathComponent("notes.txt")))
        checkEqual(try store.jobs().count, 1)
        checkFalse(fm.fileExists(atPath: paths.audio.appendingPathComponent("broken.wav").path))
        checkFalse(try fm.contentsOfDirectory(atPath: paths.queue.path).contains { $0.hasPrefix("import-") })
    }
    func testRecordingStoragePreflight() throws {
        try RecordingStorage.checkStorage(paths)
        checkFalse(try fm.contentsOfDirectory(atPath: paths.audio.path).contains { $0.hasPrefix(".recordi-write-check") })
    }
    func testNativeEchoCancellationAndRecovery() throws {
        let aec = EchoCanceller()
        var seed: UInt32 = 12345
        func noise() -> Float { seed = seed &* 1664525 &+ 1013904223; return (Float(seed >> 8) / Float(1 << 24) - 0.5) * 0.5 }
        var history = [Float](repeating: 0, count: 960)
        var before = 0.0, after = 0.0, speechError = 0.0, speechEnergy = 0.0
        for frame in 0..<1000 {
            let ref = (0..<320).map { _ in noise() }
            history.append(contentsOf: ref)
            let echo = Array(history.prefix(320)).map { $0 * 0.6 }; history.removeFirst(320)
            let voice = (0..<320).map { i -> Float in
                frame >= 750 ? 0.12 * sin(Float(frame * 320 + i) * 2 * .pi * 233 / 16000) : 0
            }
            let mic = zip(echo, voice).map(+)
            let clean = aec.process(microphone: mic, reference: ref)
            if frame >= 500 && frame < 750 {
                before += echo.reduce(0) { $0 + Double($1 * $1) }
                after += clean.reduce(0) { $0 + Double($1 * $1) }
            }
            if frame >= 850 {
                speechError += zip(clean, voice).reduce(0) { $0 + Double(($1.0 - $1.1) * ($1.0 - $1.1)) }
                speechEnergy += voice.reduce(0) { $0 + Double($1 * $1) }
            }
        }
        print("Synthetic AEC reduction:", 10 * log10(before / max(after, 1e-12)), "dB; double-talk relative error:", speechError / speechEnergy)
        checkTrue(after < before * 0.1) // at least 10 dB echo reduction after convergence
        checkTrue(speechError < speechEnergy * 0.5) // do not solve echo by muting local speech
        aec.reset()
        let voice = (0..<320).map { Float(sin(Double($0) * 0.1)) * 0.1 }
        checkTrue(aec.process(microphone: voice, reference: [Float](repeating: 0, count: 320)).contains { abs($0) > 0.01 })
        let wav = root.appendingPathComponent("recoverable.wav")
        let writer = try RecoverableWAV(wav)
        try writer.append([Float](repeating: 0.1, count: 16000))
        // Header is valid before close, as it would be after an app interruption.
        checkEqual(try AVAudioFile(forReading: wav).length, 16000)
        try writer.close()
        let pending = paths.audio.appendingPathComponent("In Progress")
        try fm.createDirectory(at: pending, withIntermediateDirectories: true)
        try fm.copyItem(at: wav, to: pending.appendingPathComponent("Interrupted.wav"))
        checkEqual(try NativeRecovery.recover(paths, before: Date().addingTimeInterval(2)), 1)
        checkEqual(try NativeRecovery.recover(paths, before: Date().addingTimeInterval(2)), 0)
        checkEqual(try JobStore(paths).jobs().count, 1)
        var blocks: [[Float]] = []
        let mixer = EchoMixer { blocks.append($0) }
        for index in 0..<25 {
            try mixer.append([Float](repeating: 0.2, count: 320), at: 100 + Double(index) * 0.02, microphone: false)
            try mixer.append([Float](repeating: 0, count: 320), at: 100 + Double(index) * 0.02, microphone: true)
        }
        try mixer.finish()
        checkEqual(blocks.count, 25)
        checkTrue(blocks.flatMap { $0 }.allSatisfy { $0.isFinite && abs($0 - 0.1) < 0.01 })
        checkThrows(try mixer.append([0], at: 200, microphone: true))
    }
    func testQueueDeduplicatesAndRejectsOutsidePaths() throws {
        let store = JobStore(paths); let file = try audio()
        checkTrue(try store.enqueue(file)); checkFalse(try store.enqueue(file))
        checkEqual(try store.jobs().count, 1)
        checkThrows(try store.enqueue(root.appendingPathComponent("anything.wav")))
    }
    func testSequentialOutputAndCompletionSurviveStateRemoval() throws {
        let config = try mock(); let store = JobStore(paths)
        let first = try audio("Meeting MP3.MP3"); let second = try audio("Next meeting.wav")
        let original = try Data(contentsOf: first)
        try store.enqueue(first); try store.enqueue(second)
        let worker = Worker(paths: paths)
        checkEqual(try worker.runOne(config: config)?.status, "complete")
        checkEqual(try store.jobs().filter { $0.status == "pending" }.count, 1)
        checkEqual(try worker.runOne(config: config)?.status, "complete")
        checkNil(try worker.runOne(config: config))
        checkEqual(try Data(contentsOf: first), original)
        let source = try Source(first, paths: paths)
        checkTrue(store.successful(source)); checkEqual(store.latest()?.pathExtension, "txt")
        checkTrue(try fm.contentsOfDirectory(at: paths.transcripts, includingPropertiesForKeys: nil).allSatisfy { $0.pathExtension == "txt" })
        try fm.removeItem(at: paths.queue); try fm.createDirectory(at: paths.queue, withIntermediateDirectories: true)
        checkFalse(try store.enqueue(first))
        try fm.removeItem(at: paths.transcripts.appendingPathComponent(source.basename + ".txt"))
        checkTrue(store.successful(source))
        checkFalse(try store.enqueue(first))
    }
    func testRenamedTranscriptDoesNotRetranscribe() throws {
        let store = JobStore(paths); let file = try audio()
        let config = try mock()
        try store.enqueue(file)
        let worker = Worker(paths: paths)
        checkEqual(try worker.runOne(config: config)?.status, "complete")
        let source = try Source(file, paths: paths)
        let renamed = paths.transcripts.appendingPathComponent("My renamed meeting.txt")
        try fm.moveItem(at: paths.transcripts.appendingPathComponent(source.basename + ".txt"), to: renamed)
        checkTrue(store.successful(source))
        checkFalse(try store.enqueue(file))
        checkEqual(store.latest()?.resolvingSymlinksInPath(), renamed.resolvingSymlinksInPath())
        // A redundant job queued by an older app must skip Whisper too.
        var job = try unwrap(store.jobs().first); job.status = "pending"; try store.save(job)
        checkEqual(try worker.runOne(config: mock(fail: true))?.status, "complete")
        try fm.removeItem(at: paths.queue); try fm.createDirectory(at: paths.queue, withIntermediateDirectories: true)
        let scanner = RecoveryScanner(); let now = Date().addingTimeInterval(60)
        try scanner.scan(paths: paths, confirmedIdle: true, now: now)
        try scanner.scan(paths: paths, confirmedIdle: true, now: now.addingTimeInterval(20))
        checkEqual(try store.jobs().count, 0)
        checkFalse(try store.enqueue(file))
        checkEqual(try fm.contentsOfDirectory(atPath: paths.transcripts.path), [renamed.lastPathComponent])
        try fm.removeItem(at: renamed)
        checkTrue(store.successful(source)); checkNil(store.latest())
        try Data("changed audio".utf8).write(to: file)
        checkFalse(store.successful(try Source(file, paths: paths)))
    }
    func testFailureExplicitRetryAndInterruptedRecovery() throws {
        let file = try audio(); let store = JobStore(paths); try store.enqueue(file)
        checkEqual(try Worker(paths: paths).runOne(config: mock(fail: true))?.status, "failed")
        checkNil(try Worker(paths: paths).runOne(config: mock()))
        try store.retryFailed()
        var job = try unwrap(store.jobs().first); job.status = "processing"; try store.save(job)
        checkEqual(try Worker(paths: paths).runOne(config: mock())?.status, "complete")
        checkTrue(fm.fileExists(atPath: file.path))
    }
    func testMissingDependenciesAndBadAudioFailWithoutDeleting() throws {
        let file = try audio(); let store = JobStore(paths); try store.enqueue(file)
        var config = try mock(); config.whisper = root.appendingPathComponent("absent").path
        checkEqual(try Worker(paths: paths).runOne(config: config)?.status, "failed")
        try store.retryFailed(); config = try mock(); config.model = root.appendingPathComponent("no model").path
        checkEqual(try Worker(paths: paths).runOne(config: config)?.status, "failed")
        checkTrue(fm.fileExists(atPath: file.path))
        let bad = paths.audio.appendingPathComponent("bad.flac"); try Data("not audio".utf8).write(to: bad)
        try store.enqueue(bad)
        checkEqual(try Worker(paths: paths).runOne(config: mock())?.status, "failed")
        checkEqual(try String(contentsOf: bad), "not audio")
    }
    func testWorkerLockExcludesAnotherWorker() throws {
        let store = JobStore(paths); try store.enqueue(audio())
        let lock = try FileLock(paths.state.appendingPathComponent("worker.lock"))
        checkNil(try Worker(paths: paths).runOne(config: mock()))
        checkEqual(try store.jobs().first?.status, "pending")
        withExtendedLifetime(lock) {}
    }
    func testUpdateReadinessRequiresIdleLiveProcesses() throws {
        let file = paths.state.appendingPathComponent("capture-status.json")
        let now = Date()
        struct Status: Encodable {
            let reply: SessionReply
            let pid: Int32
            let updated: Date
            let backend = "native"
        }
        func save(running: Bool?, age: TimeInterval = 0, pid: Int32 = ProcessInfo.processInfo.processIdentifier, error: String? = nil) throws {
            try atomic(Status(reply: SessionReply(id: "update-test", running: running, error: error),
                              pid: pid, updated: now.addingTimeInterval(-age)), to: file)
        }
        checkEqual(try UpdateReadiness.check(paths: paths, now: now), .needsAppCheck)
        try save(running: false)
        checkEqual(try UpdateReadiness.check(paths: paths, now: now), .confirmedIdle)
        try save(running: true)
        checkThrows(try UpdateReadiness.check(paths: paths, now: now))
        try save(running: nil)
        checkThrows(try UpdateReadiness.check(paths: paths, now: now))
        try save(running: false, error: "Unknown capture state")
        checkThrows(try UpdateReadiness.check(paths: paths, now: now))
        try save(running: false, age: 10)
        checkThrows(try UpdateReadiness.check(paths: paths, now: now))
        try save(running: false, age: -60)
        checkThrows(try UpdateReadiness.check(paths: paths, now: now))
        try save(running: true, age: 100, pid: Int32.max)
        checkEqual(try UpdateReadiness.check(paths: paths, now: now), .needsAppCheck)
        try save(running: false, pid: 0)
        checkEqual(try UpdateReadiness.check(paths: paths, now: now), .needsAppCheck)
        try Data("broken status".utf8).write(to: file)
        checkEqual(try UpdateReadiness.check(paths: paths, now: now), .needsAppCheck)
        try save(running: false)
        do {
            let lock = try FileLock(paths.state.appendingPathComponent("worker.lock"))
            checkThrows(try UpdateReadiness.check(paths: paths, now: now))
            withExtendedLifetime(lock) {}
        }
        checkEqual(try UpdateReadiness.check(paths: paths, now: now), .confirmedIdle)
        // A crash can leave a processing job behind after its worker has exited.
        // Job text must not permanently prevent an update once the lock is free.
        let store = JobStore(paths)
        try store.enqueue(audio())
        var job = try unwrap(store.jobs().first); job.status = "processing"
        try store.save(job)
        checkEqual(try UpdateReadiness.check(paths: paths, now: now), .confirmedIdle)
    }
    func testRecordingControlsRemainUsableDuringTranscription() throws {
        let store = JobStore(paths); try store.enqueue(audio()); let config = try mock(delay: true)
        let done = DispatchSemaphore(value: 0)
        let worker = Worker(paths: paths)
        DispatchQueue.global().async { _ = try? worker.runOne(config: config); done.signal() }
        var state = CaptureState(); checkTrue(state.begin(.status))
        state.accept(SessionReply(id: "x", running: false, runTime: 0))
        checkTrue(state.begin(.start)); checkFalse(state.begin(.start))
        state.accept(SessionReply(id: "x", running: true, runTime: 0))
        checkTrue(state.begin(.stop))
        state.beginFinishing()
        checkEqual(state.running, false); checkTrue(state.busy)
        checkFalse(state.begin(.status)); checkFalse(state.begin(.start))
        state.accept(SessionReply(id: "x", running: false, runTime: 0))
        checkFalse(state.busy); checkTrue(state.begin(.start))
        checkEqual(done.wait(timeout: .now() + 10), .success)
        checkEqual(try store.jobs().first?.status, "complete")
    }
    func testRecoveryDefersActiveUnknownAndUnstableFiles() throws {
        let file = try audio("Recovery.mp3"); let source = try Source(file, paths: paths); let store = JobStore(paths)
        let scan = RecoveryScanner(); let now = Date(timeIntervalSince1970: source.modified + 30)
        try scan.scan(paths: paths, confirmedIdle: false, now: now)
        checkTrue(try store.jobs().isEmpty)
        try scan.scan(paths: paths, confirmedIdle: true, now: now)
        checkTrue(try store.jobs().isEmpty)
        try scan.scan(paths: paths, confirmedIdle: false, now: now.addingTimeInterval(20))
        try scan.scan(paths: paths, confirmedIdle: true, now: now.addingTimeInterval(40))
        checkTrue(try store.jobs().isEmpty)
        try scan.scan(paths: paths, confirmedIdle: true, now: now.addingTimeInterval(60))
        checkEqual(try store.jobs().count, 1)
    }
    func testProcessArgumentsAreLiteralAndTimeoutIsBounded() throws {
        let value = "spaces ' ü $(touch /tmp/recordi-should-never-exist); `whoami`"
        checkEqual(try ProcessRunner().capture("/usr/bin/printf", ["%s", value]), value)
        checkThrows(try ProcessRunner().capture("/bin/sleep", ["2"], timeout: 0.1))
    }
    func testMalformedOutputsAreNotSuccessful() throws {
        let file = try audio(); let source = try Source(file, paths: paths)
        try Data("partial".utf8).write(to: paths.transcripts.appendingPathComponent(source.basename + ".md"))
        checkFalse(JobStore(paths).successful(source))
        let bad = Data("{\"transcription\":[{\"offsets\":{\"from\":4,\"to\":2},\"text\":\"x\"}]}".utf8)
        let parsed = try JSONDecoder().decode(WhisperOutput.self, from: bad)
        checkThrows(try parsed.validate())
    }
    func testRepetitionSafeguard() throws {
        func output(_ texts: [String]) throws -> WhisperOutput {
            let segments = texts.enumerated().map { i, text in
                ["offsets": ["from": i * 1000, "to": (i + 1) * 1000], "text": text] as [String: Any]
            }
            return try JSONDecoder().decode(WhisperOutput.self, from: JSONSerialization.data(withJSONObject: ["transcription": segments]))
        }
        checkNil(try output([]).repetitionWarning())
        checkNil(try output(Array(repeating: "Thank you.", count: 5)).repetitionWarning())
        checkNotNil(try output(Array(repeating: "We are going to build an AI functionality.", count: 73)).repetitionWarning())
        checkNotNil(try output([Array(repeating: "Thank you!", count: 18).joined(separator: " ")]).repetitionWarning())
        checkNotNil(try output(Array(repeating: ["We are going", "to build an AI functionality."], count: 8).flatMap { $0 }).repetitionWarning())
        let file = try audio(); let store = JobStore(paths); try store.enqueue(file)
        let config = try mock()
        var script = try String(contentsOfFile: config.whisper, encoding: .utf8)
        script = script.replacingOccurrences(of: "Hello from a local meeting.", with: Array(repeating: "Thank you.", count: 18).joined(separator: " "))
        try script.write(toFile: config.whisper, atomically: true, encoding: .utf8)
        let result = try unwrap(Worker(paths: paths).runOne(config: config))
        checkEqual(result.status, "failed")
        checkTrue(result.error?.contains("00:00") == true)
        checkFalse(store.successful(result.source))
        checkTrue(fm.fileExists(atPath: paths.logs.appendingPathComponent(result.source.basename + ".review.txt").path))
        checkFalse(fm.fileExists(atPath: paths.transcripts.appendingPathComponent(result.source.basename + ".txt").path))
        checkNil(try Worker(paths: paths).runOne(config: config))
        try store.retryFailed()
        checkEqual(try Worker(paths: paths).runOne(config: mock())?.status, "complete")
        checkFalse(fm.fileExists(atPath: paths.logs.appendingPathComponent(result.source.basename + ".review.txt").path))
    }
    func testCancellationRequeuesAndSourceChangesFailSafely() throws {
        let file = try audio(); let store = JobStore(paths); try store.enqueue(file)
        let config = try mock(delay: true)
        let runner = ProcessRunner(); let done = DispatchSemaphore(value: 0)
        DispatchQueue.global().async { _ = try? Worker(paths: self.paths, runner: runner).runOne(config: config); done.signal() }
        Thread.sleep(forTimeInterval: 0.1); runner.cancel()
        checkEqual(done.wait(timeout: .now() + 5), .success)
        checkEqual(try store.jobs().first?.status, "pending")
        checkTrue(fm.fileExists(atPath: file.path))
        let handle = try FileHandle(forWritingTo: file); try handle.seekToEnd(); try handle.write(contentsOf: Data([0])); try handle.close()
        checkEqual(try Worker(paths: paths).runOne(config: config)?.status, "failed")
        checkTrue(fm.fileExists(atPath: file.path))
    }
}
