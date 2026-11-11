import Foundation
import AVFoundation
import RecordiCore

extension CoreTests {
    func testControlledAudioComparison() throws {
        let fixture = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("fixtures/jfk.wav")
        let input = try AVAudioFile(forReading: fixture)
        let converter = try CaptureResampler(format: input.processingFormat)
        let pcm = AVAudioPCMBuffer(pcmFormat: input.processingFormat, frameCapacity: 1024)!
        var speech: [Float] = []
        while input.framePosition < input.length {
            let time = Double(input.framePosition) / input.processingFormat.sampleRate
            try input.read(into: pcm)
            speech += try converter.convert(pcm, at: time).flatMap(\.samples)
        }
        speech += try converter.finish().flatMap(\.samples)
        let n = 60 * 48000
        var remote = [Float](repeating: 0, count: n), local = remote, mic = remote
        var seed: UInt32 = 23
        for i in 0..<n {
            let second = Double(i) / 48000
            if (5..<20).contains(second) || (35..<50).contains(second) { remote[i] = speech[i % speech.count] * 0.5 }
            if (20..<35).contains(second) || (35..<50).contains(second) { local[i] = speech[(i + 4 * 48000) % speech.count] * 0.35 }
            seed = seed &* 1664525 &+ 1013904223
            let noise = (Float(seed >> 8) / Float(1 << 24) - 0.5) * 0.006
            let echo: Float = i >= 3840 ? remote[i-3840] * 0.5 : 0
            mic[i] = local[i] + echo + noise
        }
        let source = try stereoOriginal(name: "Controlled sources", mic: mic, system: remote)
        var scores: [String: [String: Double]] = [:]
        for mode in CleanupMode.allCases {
            let url = root.appendingPathComponent(mode.rawValue + ".wav")
            try RecordingCleanup.render(source: source, destination: url, mode: mode)
            let samples = try readMono(url)
            checkEqual(samples.count, n)
            func residual(_ range: Range<Int>) -> Double {
                var sum = 0.0
                for i in range { let expected = Double((local[i] + remote[i]) * 0.5); sum += pow(Double(samples[i])-expected,2) }
                return sqrt(sum / Double(range.count))
            }
            scores[mode.rawValue] = ["remoteOnlyResidualRMS": residual(12*48000..<19*48000), "localOnlyResidualRMS": residual(23*48000..<34*48000), "overlapResidualRMS": residual(39*48000..<49*48000), "quietResidualRMS": residual(52*48000..<59*48000)]
        }
        // Known delayed echo must improve; these are signal residuals, not listening scores.
        checkTrue(scores["current"]!["remoteOnlyResidualRMS"]! < scores["unprocessed"]!["remoteOnlyResidualRMS"]! * 0.4)
        print("Controlled speech comparison: \(scores)")
        let destination = root.appendingPathComponent("Comparison")
        let page = try AudioComparison.render(source: source, folder: destination)
        checkTrue(fm.fileExists(atPath: page.path))
        checkThrows(try AudioComparison.render(source: source, folder: destination))
        let key = try readJSON([String: String].self, destination.appendingPathComponent("key.json"))
        checkEqual(Set(key.values), Set(CleanupMode.allCases.map(\.rawValue)))
        let levels = try readJSON([String: AudioComparison.Measurement].self, destination.appendingPathComponent("levels.json"))
        for measurement in levels.values { checkEqual(measurement.frames, Int64(n)); checkTrue(measurement.peak < 0.709) }
        let rms = levels.values.map(\.activeRMS)
        checkTrue(20 * log10(rms.max()! / rms.min()!) < 0.05)
        var codecScores: [String: Double] = [:]
        let clean = try readMono(destination.appendingPathComponent(key.first { $0.value == "current" }!.key + ".wav"))
        for name in ["AAC-96", "AAC-160"] {
            let url = destination.appendingPathComponent(name + ".m4a")
            let decoded = try readMono(url)
            checkTrue(abs(decoded.count - n) <= 2048)
            var energy = 0.0, error = 0.0
            for i in 4800..<min(decoded.count, clean.count)-4800 { energy += Double(clean[i]*clean[i]); error += pow(Double(decoded[i])-Double(clean[i]), 2) }
            codecScores[name + "_residual_dB"] = 10 * log10(error / max(energy,1e-20))
            codecScores[name + "_bytes"] = Double((try fm.attributesOfItem(atPath: url.path)[.size] as! NSNumber).intValue)
        }
        print("Controlled AAC comparison: \(codecScores)")
        if let output = ProcessInfo.processInfo.environment["RECORDI_AUDIO_EXPERIMENT_DIR"] {
            let folder = URL(fileURLWithPath: output)
            try fm.createDirectory(at: folder, withIntermediateDirectories: false)
            try fm.copyItem(at: source, to: folder.appendingPathComponent("sources.wav"))
            try fm.copyItem(at: destination, to: folder.appendingPathComponent("Comparison"))
            try atomic(scores, to: folder.appendingPathComponent("cleanup-metrics.json"))
            try atomic(codecScores, to: folder.appendingPathComponent("codec-metrics.json"))
            try "Synthetic room: public JFK speech, 80 ms / 50% echo, fixed white noise. 0–5 s noise; 5–20 s remote; 20–35 s local; 35–50 s overlap; 50–60 s noise. Residuals compare against the known clean mix; they are not perceptual scores. The two voices derive from shifted copies of one public sample, not independent real speakers.\n".write(to: folder.appendingPathComponent("Experiment.txt"), atomically: true, encoding: .utf8)
        }
    }
}
