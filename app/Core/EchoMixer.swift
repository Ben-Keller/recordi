import Foundation
import CSpeexDSP

/// 16 kHz / 20 ms frames. Playback is a reference only; it is never sent to a device.
public final class EchoCanceller {
    private let state: OpaquePointer
    public init() {
        state = speex_echo_state_init(320, 8000)!
        var rate: Int32 = 16000
        speex_echo_ctl(state, Int32(SPEEX_ECHO_SET_SAMPLING_RATE), &rate)
    }
    deinit { speex_echo_state_destroy(state) }
    public func reset() { speex_echo_state_reset(state) }
    public func process(microphone: [Float], reference: [Float]) -> [Float] {
        precondition(microphone.count == 320 && reference.count == 320)
        func pcm(_ samples: [Float]) -> [Int16] { samples.map { Int16(max(-32767, min(32767, ($0.isFinite ? $0 : 0) * 32767))) } }
        let mic = pcm(microphone), ref = pcm(reference)
        var clean = [Int16](repeating: 0, count: 320)
        speex_echo_cancellation(state, mic, ref, &clean)
        return clean.map { Float($0) / 32767 }
    }
}

/// Align microphone and system-audio streams on their presentation timestamps, tolerating callback reordering.
public final class EchoMixer {
    private struct Frame {
        var mic = [Float](repeating: 0, count: 320)
        var system = [Float](repeating: 0, count: 320)
    }
    private var frames: [Int64: Frame] = [:]
    private var next: Int64?
    private var end: Int64 = 0
    private let canceller = EchoCanceller()
    public var write: ([Float]) throws -> Void
    public init(write: @escaping ([Float]) throws -> Void) { self.write = write }
    public func append(_ samples: [Float], at time: Double, microphone: Bool) throws {
        guard time.isFinite, time >= 0, samples.count <= 16000 else { throw RecordiError("Invalid native audio timestamp or buffer.") }
        let start = Int64((time * 16000).rounded())
        let first = start / 320
        if next == nil { next = first }
        if end != 0, first > end + 100 { throw RecordiError("Native audio was interrupted. The partial recording is preserved.") }
        if let next, first < next - 100 { throw RecordiError("Native audio clock changed. The partial recording is preserved.") }
        var offset = 0
        while offset < samples.count {
            let position = start + Int64(offset), key = position / 320
            let within = Int(position % 320), count = min(320 - within, samples.count - offset)
            if key >= next! {
                var frame = frames.removeValue(forKey: key) ?? Frame()
                if microphone { frame.mic.replaceSubrange(within..<(within + count), with: samples[offset..<(offset + count)]) }
                else { frame.system.replaceSubrange(within..<(within + count), with: samples[offset..<(offset + count)]) }
                frames[key] = frame; end = max(end, key)
            }
            offset += count
        }
        try drain(through: end - 15) // 300 ms inter-stream jitter allowance, no playback latency.
    }
    private func drain(through limit: Int64) throws {
        guard var position = next else { return }
        while position <= limit {
            let frame = frames.removeValue(forKey: position) ?? Frame()
            let mic = canceller.process(microphone: frame.mic, reference: frame.system)
            try write(zip(mic, frame.system).map { max(-1, min(1, ($0 + $1) * 0.5)) })
            position += 1
        }
        next = position
    }
    public func resetEcho() { canceller.reset() }
    public func finish() throws { try drain(through: end) }
}

/// Update the WAV header every second so an app crash leaves a recoverable recording.
public final class RecoverableWAV {
    private let file: FileHandle
    private var bytes: UInt32 = 0
    private var checkpoint: UInt32 = 0
    private let sampleRate: UInt32
    private let channels: UInt16
    public var framesWritten: Int64 { Int64(bytes) / Int64(channels * 2) }
    public init(_ url: URL, sampleRate: UInt32 = 16000, channels: UInt16 = 1) throws {
        guard (8000...192000).contains(sampleRate), (1...2).contains(channels) else { throw RecordiError("Unsupported WAV format.") }
        self.sampleRate = sampleRate; self.channels = channels
        guard fm.createFile(atPath: url.path, contents: nil) else { throw RecordiError("Cannot create native recording.") }
        file = try FileHandle(forWritingTo: url)
        try header()
    }
    private func header() throws {
        var data = Data()
        func text(_ s: String) { data.append(Data(s.utf8)) }
        func u16(_ n: UInt16) { var n = n.littleEndian; withUnsafeBytes(of: &n) { data.append(contentsOf: $0) } }
        func u32(_ n: UInt32) { var n = n.littleEndian; withUnsafeBytes(of: &n) { data.append(contentsOf: $0) } }
        text("RIFF"); u32(36 + bytes); text("WAVEfmt "); u32(16); u16(1); u16(channels)
        u32(sampleRate); u32(sampleRate * UInt32(channels) * 2); u16(channels * 2); u16(16); text("data"); u32(bytes)
        try file.seek(toOffset: 0); try file.write(contentsOf: data); try file.seekToEnd()
    }
    public func append(_ samples: [Float]) throws {
        guard samples.count % Int(channels) == 0 else { throw RecordiError("Incomplete audio frame.") }
        guard UInt64(bytes) + UInt64(samples.count * 2) < UInt64(UInt32.max) - 36 else { throw RecordiError("Recording reached the WAV size limit.") }
        var pcm = samples.map { Int16(max(-32767, min(32767, ($0.isFinite ? $0 : 0) * 32767))).littleEndian }
        try pcm.withUnsafeMutableBytes { try file.write(contentsOf: Data($0)) }
        bytes += UInt32(samples.count * 2)
        if bytes - checkpoint >= sampleRate * UInt32(channels) * 2 { try header(); try file.synchronize(); checkpoint = bytes }
    }
    public func close() throws { try header(); try file.synchronize(); try file.close() }
    deinit { try? file.close() }
}
