import Foundation
import AVFoundation

public enum AudioEncoding {
    /// Native AAC-LC avoids an optional ffmpeg install and encodes the cleaned PCM once.
    public static func compress(source: URL, destination: URL, bitRate: Int = 96000) throws {
        let input = try AVAudioFile(forReading: source, commonFormat: .pcmFormatFloat32, interleaved: false)
        guard input.processingFormat.sampleRate == 48000, input.processingFormat.channelCount == 1 else { throw RecordiError("Expected cleaned mono audio at 48 kHz.") }
        let settings: [String: Any] = [AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: 48000,
                                      AVNumberOfChannelsKey: 1, AVEncoderBitRateKey: bitRate,
                                      AVEncoderAudioQualityKey: AVAudioQuality.high.rawValue]
        // AVAudioFile finalizes the M4A container when the writer is released.
        do {
            let output = try AVAudioFile(forWriting: destination, settings: settings, commonFormat: .pcmFormatFloat32, interleaved: false)
            let buffer = AVAudioPCMBuffer(pcmFormat: input.processingFormat, frameCapacity: 32768)!
            while input.framePosition < input.length {
                try input.read(into: buffer)
                guard buffer.frameLength > 0 else { throw RecordiError("Audio compression stopped early. The original has been kept.") }
                try output.write(from: buffer)
            }
        }
        try validateAudio(destination)
        let decoded = try AVAudioFile(forReading: destination)
        guard decoded.processingFormat.sampleRate == 48000, decoded.processingFormat.channelCount == 1,
              abs(decoded.length - input.length) <= 2048 else { throw RecordiError("Compressed audio failed its duration check. The original has been kept.") }
    }

    /// Whisper's bundled decoder does not read AAC. Decode locally into disposable PCM;
    /// the compressed recording remains the single stable source for queue/completion IDs.
    public static func transcriptionWAV(source: URL, destination: URL, isCancelled: () -> Bool = { false }) throws {
        let input = try AVAudioFile(forReading: source, commonFormat: .pcmFormatFloat32, interleaved: false)
        let converter = try CaptureResampler(format: input.processingFormat, outputRate: 16000)
        let buffer = AVAudioPCMBuffer(pcmFormat: input.processingFormat, frameCapacity: UInt32(min(16384, input.processingFormat.sampleRate)))!
        let writer = try RecoverableWAV(destination)
        while input.framePosition < input.length {
            if isCancelled() { throw RecordiError("Audio conversion interrupted.") }
            let position = input.framePosition
            try input.read(into: buffer)
            guard buffer.frameLength > 0 else { throw RecordiError("Compressed audio could not be fully decoded.") }
            for chunk in try converter.convert(buffer, at: Double(position) / input.processingFormat.sampleRate) { try writer.append(chunk.samples) }
        }
        for chunk in try converter.finish() { try writer.append(chunk.samples) }
        try writer.close()
        let expected = Double(input.length) * 16000 / input.processingFormat.sampleRate
        guard abs(Double(writer.framesWritten) - expected) <= 1 else { throw RecordiError("Temporary transcription audio has the wrong duration.") }
    }
}
