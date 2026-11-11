import Foundation
import AVFoundation
import RecordiCore

extension CoreTests {
    func testContinuousCaptureResampling() throws {
        for rate in [48000.0, 44100.0, 24000.0, 16000.0] {
            for block in [256, 512, 997] {
                let format = AVAudioFormat(standardFormatWithSampleRate: rate, channels: 1)!
                let converter = try CaptureResampler(format: format)
                let total = Int(rate * 3), frequency = 997.0
                var chunks: [CaptureChunk] = []
                for start in stride(from: 0, to: total, by: block) {
                    let count = min(block, total - start)
                    let pcm = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: UInt32(count))!
                    pcm.frameLength = UInt32(count)
                    for i in 0..<count { pcm.floatChannelData![0][i] = Float(0.4 * sin(2 * .pi * frequency * Double(start+i) / rate)) }
                    chunks += try converter.convert(pcm, at: 1000 + Double(start) / rate)
                }
                chunks += try converter.finish()
                let samples = chunks.flatMap(\.samples)
                checkEqual(samples.count, 144000)
                var end = chunks[0].time
                for chunk in chunks {
                    checkTrue(abs(chunk.time - end) < 1e-8)
                    end = chunk.time + Double(chunk.samples.count) / 48000
                }
                var error = 0.0, energy = 0.0
                for i in 4800..<samples.count-4800 {
                    let ideal = 0.4 * sin(2 * .pi * frequency * Double(i) / 48000)
                    error += pow(Double(samples[i]) - ideal, 2); energy += ideal * ideal
                }
                let relative = 10 * log10(error / energy)
                print("Resampler \(Int(rate)) Hz / \(block): \(relative) dB residual")
                checkTrue(relative < -55)
            }
        }
    }
    func testCaptureStereoDownmix() throws {
        let format = AVAudioFormat(standardFormatWithSampleRate: 48000, channels: 2)!
        let pcm = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 48000)!
        pcm.frameLength = 48000
        for i in 0..<48000 { pcm.floatChannelData![0][i] = 0; pcm.floatChannelData![1][i] = 0.4 }
        let converter = try CaptureResampler(format: format)
        var samples = try converter.convert(pcm, at: 100).flatMap(\.samples)
        samples += try converter.finish().flatMap(\.samples)
        checkEqual(samples.count, 48000)
        checkTrue(samples[1000..<47000].allSatisfy { abs($0 - 0.2) < 0.00001 })
    }
    func testCleanupEchoAndDoubleTalk() throws {
        let cleanup = MicrophoneCleanup()
        var seed: UInt32 = 12345
        func noise() -> Float { seed = seed &* 1664525 &+ 1013904223; return (Float(seed >> 8) / Float(1 << 24) - 0.5) * 0.5 }
        var history = [Float](repeating: 0, count: 2880)
        var before = 0.0, after = 0.0, voiceError = 0.0, voiceEnergy = 0.0
        var outputEnergy = 0.0, cross = 0.0
        var previousEcho = [Float](repeating: 0, count: 960), previousVoice = previousEcho
        for frame in 0..<1000 {
            let ref = (0..<960).map { _ in noise() }
            history.append(contentsOf: ref)
            let echo = Array(history.prefix(960)).map { $0 * 0.6 }; history.removeFirst(960)
            let voice = (0..<960).map { i -> Float in
                let t = Float(frame * 960 + i) / 48000
                return frame >= 750 ? 0.12 * (0.7 + 0.3 * sin(2 * .pi * 4 * t)) * sin(2 * .pi * 233 * t) : 0
            }
            let clean = cleanup.process(microphone: zip(echo, voice).map(+), reference: ref)
            if frame >= 501 && frame < 750 {
                before += previousEcho.reduce(0) { $0 + Double($1 * $1) }
                after += clean.reduce(0) { $0 + Double($1 * $1) }
            }
            if frame >= 850 {
                voiceError += zip(clean, previousVoice).reduce(0) { $0 + Double(($1.0 - $1.1) * ($1.0 - $1.1)) }
                outputEnergy += clean.reduce(0) { $0 + Double($1*$1) }
                cross += zip(clean, previousVoice).reduce(0) { $0 + Double($1.0*$1.1) }
                voiceEnergy += previousVoice.reduce(0) { $0 + Double($1 * $1) }
            }
            previousEcho = echo; previousVoice = voice
        }
        print("48 kHz cleanup echo reduction: \(10 * log10(before / max(after, 1e-12))) dB; double-talk relative error: \(voiceError / voiceEnergy)")
        print("Double-talk output energy ratio: \(outputEnergy/voiceEnergy), correlation gain: \(cross/voiceEnergy)")
        checkTrue(after < before * 0.1)
        checkTrue(voiceError < voiceEnergy * 0.5)
    }
    func testCaptureClockDriftAndGap() throws {
        for drift in [-0.00015, 0.00015] {
            let format = AVAudioFormat(standardFormatWithSampleRate: 48000, channels: 1)!
            let converter = try CaptureResampler(format: format)
            let pcm = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 480)!
            pcm.frameLength = 480
            for i in 0..<480 { pcm.floatChannelData![0][i] = 0.2 }
            var end: Double?, total = 0
            for i in 0..<3000 {
                for chunk in try converter.convert(pcm, at: 1000 + Double(i * 480) / (48000 * (1+drift))) {
                    if let end { checkTrue(abs(chunk.time - end) < 1e-8) }
                    end = chunk.time + Double(chunk.samples.count) / 48000; total += chunk.samples.count
                }
            }
            let expected = 30 / (1+drift)
            for chunk in try converter.finish() { total += chunk.samples.count }
            checkTrue(abs(Double(total)/48000 - expected) < 0.001)
            let resumed = try converter.convert(pcm, at: 1031)
            checkTrue(try unwrap(resumed.first).time >= 1031)
        }
        var micSamples: [Float] = [], systemSamples: [Float] = []
        let timeline = CaptureTimeline { mic, system in micSamples += mic; systemSamples += system }
        try timeline.append(CaptureChunk(samples: [Float](repeating: 0.2, count: 480), time: 10), microphone: true)
        try timeline.append(CaptureChunk(samples: [Float](repeating: 0.4, count: 480), time: 10), microphone: false)
        try timeline.append(CaptureChunk(samples: [Float](repeating: 0.3, count: 480), time: 10.1), microphone: true)
        try timeline.finish()
        checkEqual(micSamples.filter { $0 == 0.2 }.count, 480)
        checkEqual(micSamples.filter { $0 == 0.3 }.count, 480)
        checkEqual(systemSamples.filter { $0 == 0.4 }.count, 480)
        checkTrue(zip(micSamples, systemSamples).contains { $0 == 0 && $1 == 0 })
    }
    func stereoOriginal(name: String, mic: [Float], system: [Float]) throws -> URL {
        checkEqual(mic.count, system.count)
        let source = try NativeArchive.create(paths, name: name)
        let writer = try RecoverableWAV(source, sampleRate: 48000, channels: 2)
        var interleaved: [Float] = []; interleaved.reserveCapacity(mic.count * 2)
        for i in mic.indices { interleaved.append(mic[i]); interleaved.append(system[i]) }
        try writer.append(interleaved); try writer.close()
        return source
    }
    func readMono(_ url: URL) throws -> [Float] {
        let file = try AVAudioFile(forReading: url)
        let pcm = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: UInt32(file.length))!
        try file.read(into: pcm)
        return Array(UnsafeBufferPointer(start: pcm.floatChannelData![0], count: Int(pcm.frameLength)))
    }
    func testCleanupPreservesSystemAndDuration() throws {
        let count = 48000 * 3 + 123
        let reference = (0..<count).map { Float(0.3 * sin(2 * .pi * 997 * Double($0) / 48000)) }
        let source = try stereoOriginal(name: "System only", mic: [Float](repeating: 0, count: count), system: reference)
        let originalBytes = try Data(contentsOf: source)
        let output = try NativeArchive.finish(source, paths: paths, keepOriginal: true)
        let uncompressed = root.appendingPathComponent("clean-system.wav")
        try RecordingCleanup.render(source: source, destination: uncompressed)
        let samples = try readMono(uncompressed)
        checkEqual(samples.count, count)
        let maxError = zip(samples, reference).map { abs($0 - $1 * 0.5) }.max()!
        checkTrue(maxError < 0.00006)
        checkEqual(try Data(contentsOf: source), originalBytes)
        checkEqual(try NativeArchive.finish(source, paths: paths, keepOriginal: true).resolvingSymlinksInPath(), output.resolvingSymlinksInPath())
        checkEqual(try JobStore(paths).jobs().count, 1)
        // Rename the finished recording: its original still follows its file identity.
        let renamed = output.deletingLastPathComponent().appendingPathComponent("Renamed.m4a")
        try fm.moveItem(at: output, to: renamed)
        checkEqual(try NativeArchive.original(for: NativeArchive.identity(renamed), paths: paths)?.resolvingSymlinksInPath(), source.deletingLastPathComponent().resolvingSymlinksInPath())
        checkEqual(try NativeArchive.finish(source, paths: paths, keepOriginal: true).resolvingSymlinksInPath(), renamed.resolvingSymlinksInPath())
        checkEqual(try NativeArchive.recover(paths, before: Date().addingTimeInterval(1)), 0)
    }
    func testCleanupNoiseAndQuietSpeech() throws {
        let count = 48000 * 10
        var seed: UInt64 = 42
        var noise = [Float](); noise.reserveCapacity(count)
        for _ in 0..<count {
            seed = seed &* 6364136223846793005 &+ 1
            noise.append(Float(Double(seed >> 32) / Double(UInt32.max) * 2 - 1) * 0.025)
        }
        let source = try stereoOriginal(name: "Noise", mic: noise, system: [Float](repeating: 0, count: count))
        let output = paths.audio.appendingPathComponent("noise-clean.wav")
        try RecordingCleanup.render(source: source, destination: output)
        let clean = try readMono(output)
        func energy(_ x: ArraySlice<Float>) -> Double { x.reduce(0) { $0 + Double($1 * $1) } }
        let reduction = 10 * log10(energy(noise.suffix(48000*4)) * 0.25 / energy(clean.suffix(48000*4)))
        print("Steady microphone noise reduction: \(reduction) dB")
        checkTrue(reduction > 4); checkTrue(reduction < 8)
        // Quiet changing speech-like harmonics must remain audible, with no gate/AGC.
        var quiet = [Float](repeating: 0, count: count)
        for i in 48000*2..<count {
            let t = Double(i)/48000
            quiet[i] = Float(0.012 * (0.65 + 0.35*sin(2 * .pi * 3 * t)) * (sin(2 * .pi * 137*t) + 0.4*sin(2 * .pi * 274*t)))
        }
        let quietSource = try stereoOriginal(name: "Quiet", mic: quiet, system: [Float](repeating: 0, count: count))
        let quietOutput = paths.audio.appendingPathComponent("quiet-clean.wav")
        try RecordingCleanup.render(source: quietSource, destination: quietOutput)
        let quietClean = try readMono(quietOutput)
        let ratio = energy(quietClean.suffix(48000*4)) / (energy(quiet.suffix(48000*4)) * 0.25)
        print("Quiet speech-like energy retained: \(ratio)")
        checkTrue(ratio > 0.17); checkTrue(ratio < 1.2)
    }
    func testCleanupRealQuietSpeech() throws {
        let fixture = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("fixtures/jfk.wav")
        let input = try AVAudioFile(forReading: fixture)
        let converter = try CaptureResampler(format: input.processingFormat)
        let buffer = AVAudioPCMBuffer(pcmFormat: input.processingFormat, frameCapacity: 1024)!
        var speech = [Float](repeating: 0, count: 48000)
        while input.framePosition < input.length {
            let start = input.framePosition
            try input.read(into: buffer, frameCount: 1024)
            speech += try converter.convert(buffer, at: 100 + Double(start) / input.processingFormat.sampleRate).flatMap(\.samples).map { $0 * 0.05 }
        }
        speech += try converter.finish().flatMap(\.samples).map { $0 * 0.05 }
        let source = try stereoOriginal(name: "Quiet real speech", mic: speech, system: [Float](repeating: 0, count: speech.count))
        let destination = paths.audio.appendingPathComponent("Quiet real speech.wav")
        try RecordingCleanup.render(source: source, destination: destination)
        let clean = try readMono(destination)
        let originalEnergy = speech.reduce(0.0) { $0 + Double($1*$1) }
        let cleanedEnergy = clean.reduce(0.0) { $0 + Double($1*$1) }
        let ratio = cleanedEnergy / (originalEnergy * 0.25)
        print("Quiet real speech energy retained: \(ratio)")
        checkTrue(ratio > 0.6); checkTrue(ratio < 1.2)
    }
    func testCompressedRecordingAndTranscription() throws {
        let fixture = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("fixtures/jfk.wav")
        let file = try AVAudioFile(forReading: fixture)
        let converter = try CaptureResampler(format: file.processingFormat)
        let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: 1024)!
        var samples: [Float] = []
        while file.framePosition < file.length {
            let start = file.framePosition
            try file.read(into: buffer, frameCount: 1024)
            samples += try converter.convert(buffer, at: Double(start)/file.processingFormat.sampleRate).flatMap(\.samples)
        }
        samples += try converter.finish().flatMap(\.samples)
        let source = try stereoOriginal(name: "Compressed meeting", mic: [Float](repeating: 0, count: samples.count), system: samples)
        let output = try NativeArchive.finish(source, paths: paths)
        checkEqual(output.pathExtension, "m4a"); checkFalse(fm.fileExists(atPath: source.path))
        let size = (try fm.attributesOfItem(atPath: output.path)[.size] as! NSNumber).intValue
        checkTrue(size < samples.count / 2) // AAC substantially smaller than mono PCM.
        let config = try mock()
        let result = try Worker(paths: paths).runOne(config: config)
        checkEqual(result?.status, "complete")
        checkTrue(fm.fileExists(atPath: output.path))
        let abandoned = paths.queue.appendingPathComponent(try unwrap(result).source.id + ".work")
        try fm.createDirectory(at: abandoned, withIntermediateDirectories: true)
        try Data("temporary PCM".utf8).write(to: abandoned.appendingPathComponent("input.wav"))
        checkNil(try Worker(paths: paths).runOne(config: config))
        checkFalse(fm.fileExists(atPath: abandoned.path))
        checkEqual(try fm.contentsOfDirectory(atPath: paths.queue.path).filter { $0.hasSuffix(".work") }.count, 0)
        let decoded = root.appendingPathComponent("decoded.wav")
        try AudioEncoding.transcriptionWAV(source: output, destination: decoded)
        checkTrue(abs(Double(try AVAudioFile(forReading: decoded).length) / 16000 - Double(samples.count) / 48000) < 0.05)
        let waveform = try RecordingWaveform.read(url: output)
        checkTrue(waveform.peaks.contains { $0 > 0.01 })
        let library = try LibraryStore(paths: paths); try library.syncFiles()
        checkEqual(try library.meetings().count, 1)
        let backup = try LibraryBackup.run(paths: paths, store: library, destination: root.appendingPathComponent("Backup"), deviceID: UUID().uuidString, deviceName: "AAC test")
        let restoredPaths = Paths(home: root.appendingPathComponent("Restored")); try restoredPaths.create()
        let restoredStore = try LibraryStore(paths: restoredPaths)
        let restored = try BackupRestore.restore(snapshot: unwrap(backup.snapshotURL), paths: restoredPaths, store: restoredStore)
        checkEqual(restored.meetingCount, 1)
        checkTrue(fm.fileExists(atPath: restoredPaths.audio.appendingPathComponent(output.lastPathComponent).path))
        let imported = root.appendingPathComponent("External.m4a"); try fm.copyItem(at: output, to: imported)
        checkTrue(try JobStore(paths).importRecording(imported))
        checkTrue(fm.fileExists(atPath: imported.path))
    }
    func testArchiveRecoveryDeletionAndFailure() throws {
        let count = 4800, source = try stereoOriginal(name: "Interrupted", mic: [Float](repeating: 0.1, count: 4800), system: [Float](repeating: 0, count: 4800))
        let finished = try NativeArchive.finish(source, paths: paths, keepOriginal: true)
        let pending = try stereoOriginal(name: "Pending", mic: [Float](repeating: 0.1, count: 4800), system: [Float](repeating: 0, count: 4800))
        checkEqual(try NativeRecovery.recover(paths, before: Date().addingTimeInterval(1)), 1)
        checkFalse(fm.fileExists(atPath: pending.path)) // Default policy removes verified originals.
        checkEqual(try NativeRecovery.recover(paths, before: Date().addingTimeInterval(1)), 0)
        let jobs = try JobStore(paths).jobs(); checkEqual(jobs.count, 2)
        checkTrue(abs(try AVAudioFile(forReading: finished).length - Int64(count)) <= 2048)
        let library = try LibraryStore(paths: paths); _ = try library.syncFiles()
        let meeting = try unwrap(library.meetings().first { $0.audioPath?.contains("Interrupted.m4a") == true })
        let trash = root.appendingPathComponent("Trash"); try fm.createDirectory(at: trash, withIntermediateDirectories: true)
        do {
            try library.deleteRecording(id: meeting.id) { file in
                if file.resolvingSymlinksInPath() == source.deletingLastPathComponent().resolvingSymlinksInPath() { throw RecordiError("Simulated original Trash failure") }
                let dest = trash.appendingPathComponent(file.lastPathComponent); try fm.moveItem(at: file, to: dest); return dest
            }
            checkTrue(false)
        } catch { checkTrue(fm.fileExists(atPath: finished.path)); checkTrue(fm.fileExists(atPath: source.path)) }
        try library.deleteRecording(id: meeting.id) { file in
            let dest = trash.appendingPathComponent(file.lastPathComponent); try fm.moveItem(at: file, to: dest); return dest
        }
        checkFalse(fm.fileExists(atPath: source.path)); checkFalse(fm.fileExists(atPath: finished.path))
        checkTrue(fm.fileExists(atPath: trash.appendingPathComponent("Interrupted/sources.wav").path))
        let interruptedRemoval = try stereoOriginal(name: "Removing", mic: [Float](repeating: 0.1, count: 4800), system: [Float](repeating: 0, count: 4800))
        let removalOutput = try NativeArchive.finish(interruptedRemoval, paths: paths, keepOriginal: true)
        let receiptURL = interruptedRemoval.deletingLastPathComponent().appendingPathComponent("finished.json")
        var receipt = try JSONSerialization.jsonObject(with: Data(contentsOf: receiptURL)) as! [String: Any]
        receipt["keepOriginal"] = false
        try JSONSerialization.data(withJSONObject: receipt).write(to: receiptURL, options: .atomic)
        try fm.removeItem(at: interruptedRemoval)
        checkEqual(try NativeRecovery.recover(paths, before: Date().addingTimeInterval(1)), 1)
        checkFalse(fm.fileExists(atPath: receiptURL.path)); checkTrue(fm.fileExists(atPath: removalOutput.path))
        let bad = try NativeArchive.create(paths, name: "Bad")
        try Data("invalid".utf8).write(to: bad)
        checkThrows(try NativeArchive.finish(bad, paths: paths, keepOriginal: true))
        checkEqual(try Data(contentsOf: bad), Data("invalid".utf8))
        let lock = try FileLock(paths.state.appendingPathComponent("cleanup.lock"))
        checkThrows(try UpdateReadiness.check(paths: paths))
        withExtendedLifetime(lock) {}
    }
}
