import Foundation
import AVFoundation

/// Reads the most recent half-second of saved audio, combining all channels by peak.
/// MP3 snapshots keep cost independent of the recording's length and avoid VBR seek errors.
public enum RecordingLevel {
    public static func decibels(_ url: URL) throws -> Double {
        var temporary: URL?
        defer { if let temporary { try? fm.removeItem(at: temporary) } }
        var input = url
        let mp3 = url.pathExtension.lowercased() == "mp3"
        if mp3 {
            let handle = try FileHandle(forReadingFrom: url)
            defer { try? handle.close() }
            let size = try handle.seekToEnd()
            let count = min(size, 128 * 1024)
            guard count > 0 else { throw RecordiError("Waiting for recorded audio.") }
            try handle.seek(toOffset: size - count)
            let snapshot = fm.temporaryDirectory.appendingPathComponent("recordi-level-" + UUID().uuidString + ".mp3")
            temporary = snapshot
            guard let data = try handle.read(upToCount: Int(count)), data.count == count else {
                throw RecordiError("Waiting for recorded audio.")
            }
            try data.write(to: snapshot); input = snapshot
        }
        let asset = AVURLAsset(url: input)
        guard let track = asset.tracks(withMediaType: .audio).first else { throw RecordiError("Audio level unavailable.") }
        let reader = try AVAssetReader(asset: asset)
        if !mp3 {
            let duration = CMTimeGetSeconds(asset.duration)
            guard duration.isFinite, duration > 0 else { throw RecordiError("Waiting for recorded audio.") }
            reader.timeRange = CMTimeRange(start: CMTime(seconds: max(0, duration - 0.5), preferredTimescale: 48000), duration: CMTime(seconds: 0.5, preferredTimescale: 48000))
        }
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: [
            AVFormatIDKey: kAudioFormatLinearPCM, AVLinearPCMBitDepthKey: 32,
            AVLinearPCMIsFloatKey: true, AVLinearPCMIsBigEndianKey: false, AVLinearPCMIsNonInterleaved: false
        ])
        reader.add(output)
        guard reader.startReading() else { throw reader.error ?? RecordiError("Audio level unavailable.") }
        var tail: [(Int, Float)] = []
        var frames = 0
        while let buffer = output.copyNextSampleBuffer() {
            guard let description = CMSampleBufferGetFormatDescription(buffer),
                  let format = CMAudioFormatDescriptionGetStreamBasicDescription(description)?.pointee,
                  format.mSampleRate > 0, format.mChannelsPerFrame > 0,
                  let block = CMSampleBufferGetDataBuffer(buffer) else { throw RecordiError("Audio level unavailable.") }
            let count = CMSampleBufferGetNumSamples(buffer)
            let bytes = CMBlockBufferGetDataLength(block)
            guard count > 0, bytes == count * Int(format.mChannelsPerFrame) * 4 else { throw RecordiError("Audio level unavailable.") }
            var samples = [Float](repeating: 0, count: bytes / 4)
            let status = samples.withUnsafeMutableBytes { CMBlockBufferCopyDataBytes(block, atOffset: 0, dataLength: bytes, destination: $0.baseAddress!) }
            guard status == kCMBlockBufferNoErr, samples.allSatisfy({ $0.isFinite }) else { throw RecordiError("Audio level unavailable.") }
            let peak = samples.reduce(Float(0)) { max($0, abs($1)) }
            tail.append((count, peak)); frames += count
            while tail.count > 1, frames - tail[0].0 >= Int(format.mSampleRate * 0.5) { frames -= tail.removeFirst().0 }
        }
        guard reader.status == .completed else { throw reader.error ?? RecordiError("Audio level unavailable.") }
        guard frames > 0 else { throw RecordiError("Waiting for recorded audio.") }
        let peak = Double(tail.map { $0.1 }.max() ?? 0)
        return max(-60, min(0, 20 * log10(max(peak, 0.000001))))
    }
}
