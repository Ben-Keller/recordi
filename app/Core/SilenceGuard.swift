import Foundation
import AVFoundation

/// Requires a fully decoded five-minute tail below -60 dBFS in every channel.
/// Failures and short/unfinished reads never count as silence.
public enum SilenceGuard {
    public static func isSilentTail(_ url: URL, seconds: Double = 300) throws -> Bool {
        var temporary: URL?
        defer { if let temporary { try? fm.removeItem(at: temporary) } }
        let isMP3 = url.pathExtension.lowercased() == "mp3"
        var input = url
        if isMP3 {
            // MP3 VBR time-based seeks can land on the wrong samples. Decode a byte-tail
            // snapshot sequentially instead. 13 MiB holds >5 minutes even at 320 kbps.
            let handle = try FileHandle(forReadingFrom: url)
            defer { try? handle.close() }
            let size = try handle.seekToEnd()
            let count = min(size, 13 * 1024 * 1024)
            try handle.seek(toOffset: size - count)
            guard let data = try handle.read(upToCount: Int(count)), data.count == count else { return false }
            let snapshot = fm.temporaryDirectory.appendingPathComponent("recordi-silence-" + UUID().uuidString + ".mp3")
            temporary = snapshot
            try data.write(to: snapshot)
            input = snapshot
        }
        let asset = AVURLAsset(url: input)
        let duration = isMP3 ? 0 : CMTimeGetSeconds(asset.duration)
        guard isMP3 || (duration.isFinite && duration >= seconds + 1),
              let track = asset.tracks(withMediaType: .audio).first else { return false }
        let reader = try AVAssetReader(asset: asset)
        if !isMP3 {
            reader.timeRange = CMTimeRange(start: CMTime(seconds: duration - seconds - 1, preferredTimescale: 600), duration: CMTime(seconds: seconds + 1, preferredTimescale: 600))
        }
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: [
            AVFormatIDKey: kAudioFormatLinearPCM,
            AVLinearPCMBitDepthKey: 32, AVLinearPCMIsFloatKey: true,
            AVLinearPCMIsBigEndianKey: false, AVLinearPCMIsNonInterleaved: false
        ])
        reader.add(output)
        guard reader.startReading() else { throw reader.error ?? RecordiError("Cannot read silence-check audio.") }
        var quietSeconds = 0.0
        var previousEnd: Double?
        while let buffer = output.copyNextSampleBuffer() {
            guard let description = CMSampleBufferGetFormatDescription(buffer),
                  let format = CMAudioFormatDescriptionGetStreamBasicDescription(description)?.pointee,
                  format.mSampleRate > 0, format.mChannelsPerFrame > 0,
                  let block = CMSampleBufferGetDataBuffer(buffer) else { reader.cancelReading(); return false }
            let start = CMTimeGetSeconds(CMSampleBufferGetPresentationTimeStamp(buffer))
            let length = Double(CMSampleBufferGetNumSamples(buffer)) / format.mSampleRate
            guard start.isFinite, length > 0 else { reader.cancelReading(); return false }
            if let end = previousEnd, abs(start - end) > 0.1 { reader.cancelReading(); return false }
            previousEnd = start + length
            let bytes = CMBlockBufferGetDataLength(block)
            guard bytes == CMSampleBufferGetNumSamples(buffer) * Int(format.mChannelsPerFrame) * 4 else { reader.cancelReading(); return false }
            var samples = [Float](repeating: 0, count: bytes / 4)
            let status = samples.withUnsafeMutableBytes { CMBlockBufferCopyDataBytes(block, atOffset: 0, dataLength: bytes, destination: $0.baseAddress!) }
            guard status == kCMBlockBufferNoErr else { reader.cancelReading(); return false }
            // Peak, not average: even a quiet utterance in either channel resets the test.
            if samples.contains(where: { !$0.isFinite || abs($0) >= 0.001 }) {
                quietSeconds = 0
                if !isMP3 { reader.cancelReading(); return false }
            } else { quietSeconds += length }
        }
        return reader.status == .completed && quietSeconds >= seconds && (isMP3 || (previousEnd ?? 0) >= duration - 0.1)
    }
}
