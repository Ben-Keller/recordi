import Foundation
import AVFoundation

/// Explicit, short diagnostic sessions only. Never changes normal recording settings.
public enum AudioComparison {
    public static let maximumSeconds = 180.0
    public static func createFolder(paths: Paths) throws -> URL {
        let parent = paths.recordi.appendingPathComponent("Audio Quality Tests", isDirectory: true)
        try fm.createDirectory(at: parent, withIntermediateDirectories: true)
        let formatter = DateFormatter(); formatter.dateFormat = "yyyyMMdd HHmmss"
        let folder = parent.appendingPathComponent(formatter.string(from: Date()) + " " + UUID().uuidString.prefix(6))
        try fm.createDirectory(at: folder, withIntermediateDirectories: false)
        try "Diagnostic audio only. Not imported or transcribed. Keep this folder for listening; delete the whole folder afterward. sources.wav contains microphone (left) and computer (right). If interrupted, it can be rendered again with Recordi --compare-audio sources.wav NEW_OUTPUT_FOLDER.\n".write(to: folder.appendingPathComponent("Read me.txt"), atomically: true, encoding: .utf8)
        return folder
    }
    public struct Measurement: Codable {
        public let activeRMS: Double
        public let peak: Double
        public let frames: Int64
    }
    public static func measure(_ url: URL) throws -> Measurement {
        let file = try AVAudioFile(forReading: url, commonFormat: .pcmFormatFloat32, interleaved: false)
        guard file.processingFormat.channelCount == 1 else { throw RecordiError("Expected a mono comparison file.") }
        let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: 960)!
        var energies: [Double] = [], peak = 0.0
        while file.framePosition < file.length {
            try file.read(into: buffer)
            let n = Int(buffer.frameLength)
            guard n > 0, let samples = buffer.floatChannelData?[0] else { throw RecordiError("Cannot measure comparison audio.") }
            var sum = 0.0
            for i in 0..<n { let x = Double(samples[i]); guard x.isFinite else { throw RecordiError("Invalid comparison samples.") }; sum += x*x; peak = max(peak, abs(x)) }
            energies.append(sum / Double(n))
        }
        // Top fifth of 20 ms frame energies approximates active speech level. This is
        // explicitly not LUFS or a perceptual quality score. Ignore empty frames.
        let active = energies.filter { $0 > 1e-12 }.sorted(by: >)
        let count = max(1, Int(ceil(Double(active.count) * 0.2)))
        let rms = sqrt(active.prefix(count).reduce(0,+) / Double(count))
        return Measurement(activeRMS: rms, peak: peak, frames: file.length)
    }
    private static func gainCopy(_ source: URL, _ destination: URL, gain: Double) throws {
        let file = try AVAudioFile(forReading: source)
        let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: 8192)!
        let writer = try RecoverableWAV(destination, sampleRate: 48000)
        while file.framePosition < file.length {
            try file.read(into: buffer)
            guard buffer.frameLength > 0, let samples = buffer.floatChannelData?[0] else { throw RecordiError("Cannot normalize comparison audio.") }
            try writer.append((0..<Int(buffer.frameLength)).map { Float(Double(samples[$0]) * gain) })
        }
        try writer.close()
    }
    public static func render(source: URL, folder: URL, evidence: [String: String] = [:]) throws -> URL {
        let file = try AVAudioFile(forReading: source)
        guard file.processingFormat.sampleRate == 48000, file.processingFormat.channelCount == 2,
              file.length > 0, Double(file.length)/48000 <= maximumSeconds + 15 else {
            throw RecordiError("Use a separate microphone/computer test recording of three minutes or less.")
        }
        // Unique directory prevents overwriting an earlier experiment or original.
        try fm.createDirectory(at: folder, withIntermediateDirectories: false)
        let modes = CleanupMode.allCases.shuffled()
        var measurements: [Measurement] = []
        for (index, mode) in modes.enumerated() {
            let url = folder.appendingPathComponent("work-\(index).wav")
            try RecordingCleanup.render(source: source, destination: url, mode: mode)
            measurements.append(try measure(url))
        }
        let gains = measurements.map { min(10, 0.063095734 / max($0.activeRMS, 0.000001)) }
        let maxPeak = zip(measurements, gains).map { $0.peak * $1 }.max() ?? 1
        let ceiling = min(1, 0.707945784 / max(maxPeak, 0.000001))
        var mapping: [String: String] = [:], metrics: [String: Measurement] = [:]
        var current = ""
        for index in modes.indices {
            let label = String(UnicodeScalar(65 + index)!)
            let work = folder.appendingPathComponent("work-\(index).wav"), output = folder.appendingPathComponent("\(label).wav")
            try gainCopy(work, output, gain: gains[index] * ceiling)
            try fm.removeItem(at: work)
            mapping[label] = modes[index].rawValue; metrics[label] = try measure(output)
            if modes[index] == .current { current = label }
        }
        let currentURL = folder.appendingPathComponent("\(current).wav")
        try AudioEncoding.compress(source: currentURL, destination: folder.appendingPathComponent("AAC-96.m4a"))
        try AudioEncoding.compress(source: currentURL, destination: folder.appendingPathComponent("AAC-160.m4a"), bitRate: 160000)
        // Raw references help locate problems before cleanup. Use the baseline mix's
        // gain so reference levels retain their relationship with that mix.
        let rawIndex = modes.firstIndex(of: .unprocessed)!
        let referenceGain = gains[rawIndex] * ceiling * 0.5
        let mic = try RecoverableWAV(folder.appendingPathComponent("Microphone.wav"), sampleRate: 48000)
        let system = try RecoverableWAV(folder.appendingPathComponent("Computer.wav"), sampleRate: 48000)
        let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: 8192)!
        while file.framePosition < file.length {
            try file.read(into: buffer)
            guard buffer.frameLength > 0, let channels = buffer.floatChannelData else { throw RecordiError("Cannot read comparison sources.") }
            try mic.append((0..<Int(buffer.frameLength)).map { Float(Double(channels[0][$0]) * referenceGain) })
            try system.append((0..<Int(buffer.frameLength)).map { Float(Double(channels[1][$0]) * referenceGain) })
        }
        try mic.close(); try system.close()
        try atomic(mapping, to: folder.appendingPathComponent("key.json"))
        try atomic(metrics, to: folder.appendingPathComponent("levels.json"))
        try atomic(evidence, to: folder.appendingPathComponent("capture.json"))
        let key = mapping.sorted { $0.key < $1.key }.map { "\($0.key): \($0.value)" }.joined(separator: " · ")
        let html = """
        <!doctype html><meta charset="utf-8"><meta name="viewport" content="width=device-width, initial-scale=1">
        <title>Recordi · Audio comparison</title>
        <style>body{background:#211f22;color:#eee;font:17px system-ui;max-width:820px;margin:50px auto;padding:20px;line-height:1.65}h1{font-size:36px}h2{margin-top:30px;font-size:21px}button{background:#38343a;border:1px solid #655861;color:white;border-radius:12px;padding:12px 18px;margin:4px;cursor:pointer}button.active{background:#af6657}audio{width:100%;margin:16px 0}p,li{color:#bbb}small{color:#aaa}details{margin-top:24px}</style>
        <h1>Listen, compare, choose.</h1><p>Switch versions at the same point. First compare remote speech, then your voice, overlapping speech, and quiet/typing. Note which sounds most natural, whether words disappear, and whether echo or noise remains.</p>
        <audio id="player" controls preload="metadata" src="A.wav"></audio><div id="now">A</div>
        <h2>1 · Cleanup</h2><p>Same capture, randomized labels, lossless WAV. Active speech levels are approximately matched using the loudest fifth of 20 ms frames, with shared peak headroom. This is not a LUFS measurement.</p>
        <div><button data-file="A.wav">A</button><button data-file="B.wav">B</button><button data-file="C.wav">C</button><button data-file="D.wav">D</button></div>
        <h2>2 · Compression</h2><p>Identical current-cleanup audio and gain; only encoding changes. Listen for muffled consonants, watery sounds and background texture.</p>
        <button data-file="\(current).wav">Lossless</button><button data-file="AAC-96.m4a">AAC 96</button><button data-file="AAC-160.m4a">AAC 160</button>
        <h2>3 · Source check</h2><p>These isolated channels help locate the problem. They are not complete meeting mixes or independent loudness matches.</p>
        <button data-file="Computer.wav">Computer only</button><button data-file="Microphone.wav">Microphone only</button>
        <details><summary>Reveal cleanup versions</summary><p>\(key)</p><p>current: existing echo cancellation + gentle noise/residual echo suppression. unprocessed: neither. echoOnly: echo cancellation without suppression. noiseOnly: gentle noise suppression without echo cancellation (headphone candidate).</p></details>
        <h2>Your notes</h2><textarea rows="5" style="width:100%" placeholder="Setup: speakers/headphones and microphone… Preferred version… Time and issue…"></textarea><p><small>Notes are not saved automatically; copy them before closing. All files stay on this Mac. No upload, transcription or settings change. Delete the entire test session folder after comparing; it temporarily includes the separate original channels.</small></p>
        <script>
        const player=document.querySelector('audio');let selection=0;
        document.querySelectorAll('button[data-file]').forEach(button=>button.onclick=()=>{const t=player.currentTime,playing=!player.paused,token=++selection;player.pause();player.src=button.dataset.file;document.querySelectorAll('button').forEach(b=>b.classList.toggle('active',b===button));document.querySelector('#now').textContent=button.textContent;player.onloadedmetadata=()=>{if(token!==selection)return;player.currentTime=Math.min(t,player.duration||0);if(playing)player.play().catch(()=>{});};player.load();});
        </script>
        """
        let page = folder.appendingPathComponent("Listen.html")
        try html.write(to: page, atomically: true, encoding: .utf8)
        return page
    }
}
