import Foundation
import AVFoundation
import CSpeexDSP

/// Offline microphone DSP. Computer audio is a reference only, never filtered or played.
public enum CleanupMode: String, CaseIterable, Codable {
    case current, unprocessed, echoOnly, noiseOnly
}
public final class MicrophoneCleanup {
    public static let frameSize = 960
    private let echo: OpaquePointer
    private let preprocess: OpaquePointer
    private let mode: CleanupMode
    public init(mode: CleanupMode = .current) {
        self.mode = mode
        echo = speex_echo_state_init(960, 9600)!
        var rate: Int32 = 48000
        speex_echo_ctl(echo, Int32(SPEEX_ECHO_SET_SAMPLING_RATE), &rate)
        preprocess = speex_preprocess_state_init(960, 48000)!
        if mode == .current { speex_preprocess_ctl(preprocess, Int32(SPEEX_PREPROCESS_SET_ECHO_STATE), UnsafeMutableRawPointer(echo)) }
        // Gentle suppression; no gain boost, voice gate, or experimental dereverberation.
        for (setting, value) in [(SPEEX_PREPROCESS_SET_DENOISE, 1), (SPEEX_PREPROCESS_SET_AGC, 0),
                                 (SPEEX_PREPROCESS_SET_NOISE_SUPPRESS, -6),
                                 (SPEEX_PREPROCESS_SET_ECHO_SUPPRESS, -18),
                                 (SPEEX_PREPROCESS_SET_ECHO_SUPPRESS_ACTIVE, -3)] {
            var value = Int32(value)
            speex_preprocess_ctl(preprocess, Int32(setting), &value)
        }
    }
    deinit { speex_preprocess_state_destroy(preprocess); speex_echo_state_destroy(echo) }
    /// Returns the previous frame (Speex's overlap/add preprocessor has 20 ms latency).
    public func process(microphone: [Float], reference: [Float]) -> [Float] {
        precondition(microphone.count == 960 && reference.count == 960)
        func pcm(_ value: Float) -> Int16 { Int16(max(-32767, min(32767, (value.isFinite ? value : 0) * 32767))) }
        // Speex AEC already includes its own DC notch. Do not stack another
        // high-pass here: that adds phase rotation and thins low-pitched voices.
        let mic = microphone.map(pcm)
        let ref = reference.map(pcm)
        var clean = [Int16](repeating: 0, count: 960)
        if mode == .unprocessed { return microphone }
        if mode == .noiseOnly { clean = mic } else { speex_echo_cancellation(echo, mic, ref, &clean) }
        if mode != .echoOnly { speex_preprocess_run(preprocess, &clean) }
        return clean.map { Float($0) / 32767 }
    }
}

public enum RecordingCleanup {
    /// One pass from lossless sources. Keep the reference aligned with delayed microphone DSP.
    public static func render(source: URL, destination: URL, mode: CleanupMode = .current) throws {
        let file = try AVAudioFile(forReading: source)
        guard file.processingFormat.sampleRate == 48000, file.processingFormat.channelCount == 2, file.length > 0 else {
            throw RecordiError("The original recording must contain separate microphone and computer channels at 48 kHz.")
        }
        let writer = try RecoverableWAV(destination, sampleRate: 48000)
        let cleanup = MicrophoneCleanup(mode: mode)
        let delayed = mode == .current || mode == .noiseOnly
        let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: 960)!
        let zeros = [Float](repeating: 0, count: 960)
        var previousReference = zeros, previousCount = 0
        while file.framePosition < file.length {
            try file.read(into: buffer, frameCount: 960)
            let count = Int(buffer.frameLength)
            guard count > 0, let channels = buffer.floatChannelData else { throw RecordiError("Could not read original audio. It has been kept for recovery.") }
            var mic = zeros, reference = zeros
            mic.replaceSubrange(0..<count, with: UnsafeBufferPointer(start: channels[0], count: count))
            reference.replaceSubrange(0..<count, with: UnsafeBufferPointer(start: channels[1], count: count))
            let cleaned = cleanup.process(microphone: mic, reference: reference)
            if !delayed { try writer.append((0..<count).map { (cleaned[$0] + reference[$0]) * 0.5 }) }
            else if previousCount > 0 { try writer.append((0..<previousCount).map { (cleaned[$0] + previousReference[$0]) * 0.5 }) }
            previousReference = reference; previousCount = count
        }
        if delayed {
            let tail = cleanup.process(microphone: zeros, reference: zeros)
            try writer.append((0..<previousCount).map { (tail[$0] + previousReference[$0]) * 0.5 })
        }
        try writer.close()
        guard writer.framesWritten == file.length else { throw RecordiError("Audio cleanup did not preserve the complete recording.") }
    }
}
