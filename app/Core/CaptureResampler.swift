import Foundation
import AVFoundation
import CSpeexDSP

public struct CaptureChunk {
    public let samples: [Float]
    public let time: Double
    public init(samples: [Float], time: Double) { self.samples = samples; self.time = time }
}

/// Device timestamps describe input, not the variable-size output of a resampler.
/// Keep one output cursor per stream; adjust the resampling ratio slowly to follow
/// the hardware clock instead of inserting/removing samples at callback boundaries.
public struct CaptureClock {
    public let nominalRate: Double
    public let outputRate: Double
    private var anchor: Double?
    private var lastUpdate = 0.0
    public private(set) var inputFrames: Int64 = 0
    public private(set) var estimatedRate: Double
    public init(inputRate: Double, outputRate: Double = 48000) {
        nominalRate = inputRate; self.outputRate = outputRate; estimatedRate = inputRate
    }
    public mutating func observe(time: Double, count: Int, produced: Int64, latency: Int) -> Double? {
        if anchor == nil { anchor = time; lastUpdate = time }
        defer { inputFrames += Int64(count) }
        let elapsed = time - anchor!
        guard elapsed >= 1, time - lastUpdate >= 1 else { return nil }
        lastUpdate = time
        let measured = Double(inputFrames) / elapsed
        guard abs(measured / nominalRate - 1) < 0.005 else { return nil }
        estimatedRate = measured
        let phaseError = elapsed - Double(produced + Int64(latency)) / outputRate
        let correction = max(-0.001, min(0.001, phaseError / 5))
        return measured * (1 - correction)
    }
}

public final class CaptureResampler {
    private let inputFormat: AVAudioFormat
    private let decodedFormat: AVAudioFormat
    private let decoder: AVAudioConverter
    private let state: OpaquePointer
    private let outputRate: Double
    private var clock: CaptureClock
    private var anchor: Double?
    private var expectedInput: Double?
    private var lastHost: Double?
    private var produced: Int64 = 0
    private var endTime: Double = 0
    public init(format: AVAudioFormat, outputRate: Double = 48000) throws {
        guard format.sampleRate.isFinite, (8000...192000).contains(format.sampleRate), format.channelCount > 0, format.channelCount <= 64, outputRate.isFinite, (8000...192000).contains(outputRate) else { throw RecordiError("Unsupported capture format.") }
        inputFormat = format; self.outputRate = outputRate
        guard let decoded = CaptureFormat.planarFloat(matching: format) else { throw RecordiError("Cannot describe the microphone’s audio channels.") }
        decodedFormat = decoded
        guard let decoder = AVAudioConverter(from: format, to: decodedFormat) else { throw RecordiError("Cannot read capture samples.") }
        self.decoder = decoder
        var error: Int32 = 0
        guard let state = speex_resampler_init(1, UInt32(format.sampleRate), UInt32(outputRate), 8, &error), error == 0 else { throw RecordiError("Cannot initialize audio resampling.") }
        self.state = state; clock = CaptureClock(inputRate: format.sampleRate, outputRate: outputRate)
        speex_resampler_skip_zeros(state)
    }
    deinit { speex_resampler_destroy(state) }
    public var format: AVAudioFormat { inputFormat }

    public func convert(_ pcm: AVAudioPCMBuffer, at time: Double) throws -> [CaptureChunk] {
        guard time.isFinite, time >= 0, pcm.format == inputFormat, pcm.frameLength > 0,
              pcm.frameLength <= UInt32(inputFormat.sampleRate) else { throw RecordiError("Invalid capture buffer.") }
        if let lastHost, time <= lastHost { throw RecordiError("Audio device supplied out-of-order timestamps. The original recording is preserved.") }
        var chunks: [CaptureChunk] = []
        if let expectedInput, abs(time - expectedInput) > 0.01 {
            chunks += try finish()
            speex_resampler_reset_mem(state); speex_resampler_skip_zeros(state)
            clock = CaptureClock(inputRate: inputFormat.sampleRate, outputRate: outputRate)
            anchor = nil; produced = 0
        }
        if anchor == nil { anchor = time }
        // A bounded denominator avoids overflow in Speex 1.2.1 phase arithmetic.
        // One-Hz input steps are <63 ppm even for a 16 kHz Bluetooth microphone.
        if let rate = clock.observe(time: time, count: Int(pcm.frameLength), produced: produced, latency: Int(speex_resampler_get_output_latency(state))) {
            guard speex_resampler_set_rate_frac(state, UInt32(rate.rounded()), UInt32(outputRate), UInt32(inputFormat.sampleRate), UInt32(outputRate)) == 0 else { throw RecordiError("Audio clock correction failed.") }
        }
        let buffer = AVAudioPCMBuffer(pcmFormat: decodedFormat, frameCapacity: pcm.frameLength)!
        try decoder.convert(to: buffer, from: pcm)
        guard buffer.frameLength == pcm.frameLength, let channels = buffer.floatChannelData else { throw RecordiError("Incomplete microphone or system-audio buffer.") }
        var mono = [Float](repeating: 0, count: Int(buffer.frameLength))
        let channelCount = Int(inputFormat.channelCount)
        for channel in 0..<channelCount {
            for i in mono.indices { mono[i] += channels[channel][i] / Float(channelCount) }
        }
        chunks += try resample(mono)
        lastHost = time
        expectedInput = time + Double(pcm.frameLength) / inputFormat.sampleRate
        endTime = time + Double(pcm.frameLength) / clock.estimatedRate
        return chunks
    }
    private func resample(_ samples: [Float], maximum: Int? = nil) throws -> [CaptureChunk] {
        var result: [CaptureChunk] = [], offset = 0
        while offset < samples.count {
            var inputCount = UInt32(samples.count - offset), outputCount = UInt32(ceil(Double(samples.count - offset) * outputRate / inputFormat.sampleRate)) + 512
            var output = [Float](repeating: 0, count: Int(outputCount))
            let status = samples.withUnsafeBufferPointer { input in
                speex_resampler_process_float(state, 0, input.baseAddress! + offset, &inputCount, &output, &outputCount)
            }
            guard status == 0, inputCount > 0 || outputCount > 0 else { throw RecordiError("Audio conversion made no progress.") }
            offset += Int(inputCount)
            let count = min(Int(outputCount), maximum.map { max(0, $0 - result.reduce(0) { $0 + $1.samples.count }) } ?? Int(outputCount))
            if count > 0 {
                result.append(CaptureChunk(samples: Array(output.prefix(count)), time: anchor! + Double(produced) / outputRate))
                produced += Int64(count)
            }
        }
        return result
    }
    /// Drain the filter tail without extending the original's duration.
    public func finish() throws -> [CaptureChunk] {
        guard let anchor else { return [] }
        let missing = max(0, Int(((endTime - anchor) * outputRate).rounded()) - Int(produced))
        guard missing <= Int(outputRate / 10) else { throw RecordiError("Audio clock drift exceeded the recovery limit.") }
        guard missing > 0 else { return [] }
        let padding = Int(speex_resampler_get_input_latency(state)) * 2 + Int(ceil(Double(missing) * inputFormat.sampleRate / outputRate)) + 64
        return try resample([Float](repeating: 0, count: padding), maximum: missing)
    }
}

/// Raw aligned channels, with a bounded reordering window. No DSP or mixing during capture.
public final class CaptureTimeline {
    public static let sampleRate = 48000
    public static let frameSize = 960
    private struct Frame { var mic = [Float](repeating: 0, count: frameSize); var system = [Float](repeating: 0, count: frameSize) }
    private var frames: [Int64: Frame] = [:]
    private var origin: Double?
    private var next: Int64 = 0
    private var end: Int64 = -1
    private var finalSample: Int64 = 0
    private let write: ([Float], [Float]) throws -> Void
    private let recoverOverloads: Bool
    private let onGap: () -> Void
    public init(recoverOverloads: Bool = false, onGap: @escaping () -> Void = {}, write: @escaping ([Float], [Float]) throws -> Void) {
        self.recoverOverloads = recoverOverloads; self.onGap = onGap; self.write = write
    }
    public func append(_ chunk: CaptureChunk, microphone: Bool) throws {
        guard !chunk.samples.isEmpty else { return }
        if origin == nil { origin = floor(chunk.time * 50) / 50 - 0.1 }
        let start = Int64(((chunk.time - origin!) * 48000).rounded())
        guard start >= 0, end < 0 || start / 960 <= end + (recoverOverloads ? 1500 : 100),
              recoverOverloads || start / 960 >= next else { throw RecordiError("Audio capture was interrupted or arrived too late. The original is preserved.") }
        // A temporarily starved stream may resume after its partner has advanced.
        // Keep timestamps (silence occupies missing samples), never shift later speech.
        var offset = Int(max(0, next * 960 - start))
        if offset > 0 || (end >= 0 && start / 960 > end + 100) { onGap() }
        guard offset < chunk.samples.count else { return }
        while offset < chunk.samples.count {
            let position = start + Int64(offset), key = position / 960, within = Int(position % 960)
            let count = min(960 - within, chunk.samples.count - offset)
            var frame = frames.removeValue(forKey: key) ?? Frame()
            if microphone { frame.mic.replaceSubrange(within..<within+count, with: chunk.samples[offset..<offset+count]) }
            else { frame.system.replaceSubrange(within..<within+count, with: chunk.samples[offset..<offset+count]) }
            frames[key] = frame; end = max(end, key); offset += count
        }
        finalSample = max(finalSample, start + Int64(chunk.samples.count))
        try drain(through: end - 15, final: false)
    }
    private func drain(through limit: Int64, final: Bool) throws {
        while next <= limit {
            let frame = frames.removeValue(forKey: next) ?? Frame()
            let count = final ? min(960, Int(finalSample - next * 960)) : 960
            try write(Array(frame.mic.prefix(count)), Array(frame.system.prefix(count)))
            next += 1
        }
    }
    public func finish() throws { try drain(through: end, final: true) }
}
