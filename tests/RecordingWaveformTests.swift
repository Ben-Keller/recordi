import Foundation
import AVFoundation
import RecordiCore

extension CoreTests {
    private func waveformFixture(_ name: String, seconds: Int, sample: (Int, Int) -> Float) throws -> URL {
        let url = root.appendingPathComponent(name + ".wav")
        let format = AVAudioFormat(standardFormatWithSampleRate: 8000, channels: 2)!
        let file = try AVAudioFile(forWriting: url, settings: format.settings)
        let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 8000)!
        buffer.frameLength = 8000
        for second in 0..<seconds {
            for channel in 0..<2 {
                for frame in 0..<8000 {
                    buffer.floatChannelData![channel][frame] = sample(second * 8000 + frame, channel)
                }
            }
            try file.write(from: buffer)
        }
        return url
    }

    func testWaveformPreservesSilenceTimingAndStereo() throws {
        let silence = try waveformFixture("silence", seconds: 4) { _, _ in 0 }
        let quiet = try RecordingWaveform.read(url: silence, bins: 16)
        checkEqual(quiet.peaks, [Float](repeating: 0, count: 16))
        checkEqual(quiet.duration, 4)

        let stereo = try waveformFixture("stereo bursts", seconds: 4) { frame, channel in
            switch frame / 8000 {
            case 1: return channel == 0 ? 0 : 0.2
            case 3: return channel == 0 ? 0.8 : -0.8
            default: return 0
            }
        }
        let waveform = try RecordingWaveform.read(url: stereo, bins: 4)
        checkEqual(waveform.peaks, [0, 0.2, 0, 0.8])
        checkEqual(waveform.duration, 4)

        // A transient at a bin boundary must appear exactly where it occurred.
        let transient = try waveformFixture("boundary transient", seconds: 5) { frame, channel in
            frame == 32_768 && channel == 1 ? -0.65 : 0
        }
        let overview = try RecordingWaveform.read(url: transient, bins: 100)
        checkEqual(overview.peaks.enumerated().filter { $0.element > 0 }.map(\.offset), [81])
        checkTrue(abs((overview.peaks.max() ?? 0) - 0.65) < 0.001)
    }

    func testWaveformReadsExistingFormatsWithoutChangingSources() throws {
        let fixtures = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("fixtures")
        for ext in ["wav", "mp3", "flac"] {
            let url = fixtures.appendingPathComponent("jfk." + ext)
            let before = try Data(contentsOf: url)
            let waveform = try RecordingWaveform.read(url: url)
            let reference = try AVAudioPlayer(contentsOf: url)
            checkEqual(waveform.peaks.count, 1024)
            checkTrue(waveform.peaks.allSatisfy { $0.isFinite && $0 >= 0 && $0 <= 1 })
            checkTrue((waveform.peaks.max() ?? 0) > 0.05)
            checkTrue(Set(waveform.peaks).count > 100)
            checkTrue(abs(waveform.duration - reference.duration) < 0.05)
            checkEqual(try Data(contentsOf: url), before)
        }
    }

    func testWaveformCancellationAndInvalidAudio() throws {
        let url = try waveformFixture("cancelled", seconds: 12) { _, _ in 0.1 }
        var checks = 0
        do {
            _ = try RecordingWaveform.read(url: url, isCancelled: {
                checks += 1
                return checks >= 3
            })
            fail("Expected waveform decoding cancellation", #filePath, #line)
        } catch is CancellationError {
            checkEqual(checks, 3)
        }
        checkThrows(try RecordingWaveform.read(url: url, bins: 0))
        checkThrows(try RecordingWaveform.read(url: url, bins: 16_385))
        checkThrows(try RecordingWaveform.read(url: root.appendingPathComponent("missing.wav")))
        let invalid = root.appendingPathComponent("broken.mp3")
        try Data("not audio".utf8).write(to: invalid)
        checkThrows(try RecordingWaveform.read(url: invalid))
        let empty = try waveformFixture("empty", seconds: 0) { _, _ in 0 }
        checkThrows(try RecordingWaveform.read(url: empty))
    }
}
