import Foundation
import AVFoundation
import Accelerate

/// A compact, linear-amplitude overview of an audio file. Decoding is read-only
/// and uses a fixed PCM buffer, so a long meeting does not require a long PCM array.
public struct RecordingWaveform: Codable, Sendable {
    public let peaks: [Float]
    public let duration: Double

    /// Run on a background queue. Every channel contributes independently, so
    /// opposite-phase stereo audio and a microphone on only one channel stay visible.
    public static func read(url: URL, bins: Int = 1024,
                            isCancelled: () -> Bool = { false }) throws -> RecordingWaveform {
        guard bins > 0, bins <= 16_384 else { throw RecordiError("Invalid waveform resolution.") }
        if isCancelled() { throw CancellationError() }
        let file = try AVAudioFile(forReading: url, commonFormat: .pcmFormatFloat32, interleaved: false)
        let format = file.processingFormat
        let totalFrames = file.length
        guard totalFrames > 0, format.sampleRate.isFinite, format.sampleRate > 0, format.channelCount > 0,
              let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 32_768) else {
            throw RecordiError("This recording has no readable audio.")
        }
        let count = min(bins, Int(totalFrames))
        var peaks = [Float](repeating: 0, count: count)
        var position: AVAudioFramePosition = 0
        while position < totalFrames {
            if isCancelled() { throw CancellationError() }
            try file.read(into: buffer, frameCount: AVAudioFrameCount(min(AVAudioFramePosition(buffer.frameCapacity), totalFrames - position)))
            let frames = Int(buffer.frameLength)
            guard frames > 0 else { break }
            guard let channels = buffer.floatChannelData else { throw RecordiError("Audio waveform unavailable.") }
            var offset = 0
            while offset < frames {
                let frame = position + AVAudioFramePosition(offset)
                let bin = min(count - 1, Int(Double(frame) * Double(count) / Double(totalFrames)))
                let endFrame = AVAudioFramePosition(ceil(Double(bin + 1) * Double(totalFrames) / Double(count)))
                let length = min(frames - offset, max(1, Int(endFrame - frame)))
                for channel in 0..<Int(format.channelCount) {
                    var peak: Float = 0
                    vDSP_maxmgv(channels[channel].advanced(by: offset), 1, &peak, vDSP_Length(length))
                    guard peak.isFinite else { throw RecordiError("Audio waveform contains unreadable samples.") }
                    peaks[bin] = max(peaks[bin], min(1, peak))
                }
                offset += length
            }
            position += AVAudioFramePosition(frames)
        }
        if isCancelled() { throw CancellationError() }
        guard position > 0 else { throw RecordiError("This recording has no readable audio.") }
        return RecordingWaveform(peaks: peaks, duration: Double(position) / format.sampleRate)
    }
}
