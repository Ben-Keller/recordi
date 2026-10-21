import AppKit
import AVFoundation
import RecordiCore

extension AppDelegate {
    @MainActor func runLibraryAudioWaveformSmoke(source: URL) async throws {
        let audio = LibraryAudioPlayer()
        defer { audio.unload() }
        func require(_ value: Bool, _ message: String) throws {
            if !value { throw RecordiError(message) }
        }
        func waitForWaveform() async throws {
            for _ in 0..<100 {
                if !audio.waveformLoading { break }
                try await Task.sleep(nanoseconds: 20_000_000)
            }
            try require(!audio.waveform.isEmpty && audio.waveformError == nil,
                        "The native player did not load its audio waveform.")
        }
        let copy = paths.state.appendingPathComponent("waveform-smoke.wav")
        try fm.copyItem(at: source, to: copy)
        defer { try? fm.removeItem(at: copy) }
        audio.load(path: copy.path)
        try await waitForWaveform()
        let original = audio.waveform
        try require(original.count == 1024 && (original.max() ?? 0) > 0.05, "The player waveform has no audio detail.")
        audio.seek(audio.duration / 2)
        try require(abs(audio.current - audio.duration / 2) < 0.001 && !audio.playing,
                    "Seeking unexpectedly played or failed to seek the recording.")
        audio.seek(-10)
        try require(audio.current == 0, "Negative seek was not clamped.")
        audio.seek(audio.duration + 10)
        try require(audio.current == audio.duration, "Seek past the end was not clamped.")
        audio.seek(.nan)
        try require(audio.current.isFinite, "Invalid seek corrupted playback position.")
        audio.load(path: copy.path)
        try await waitForWaveform()
        try require(audio.waveform == original, "Reopening a cached waveform changed it.")

        // A replaced file at the same path must not reuse its predecessor's preview.
        audio.unload()
        try fm.removeItem(at: copy)
        try writeSilentWaveformFixture(to: copy)
        audio.load(path: copy.path)
        try await waitForWaveform()
        try require(audio.waveform.allSatisfy { $0 == 0 } && abs(audio.duration - 1) < 0.01,
                    "The waveform cache ignored a replaced recording.")

        // Pending work cannot repopulate a player after a selection changes or is deleted.
        audio.load(path: source.path)
        audio.load(path: nil)
        try await Task.sleep(nanoseconds: 100_000_000)
        try require(audio.waveform.isEmpty && audio.duration == 0 && !audio.waveformLoading,
                    "A stale waveform appeared after its recording was cleared.")
        audio.load(path: copy.deletingLastPathComponent().appendingPathComponent("missing-waveform.wav").path)
        try require(audio.error != nil && audio.waveform.isEmpty && !audio.waveformLoading,
                    "Missing audio did not leave a usable player error state.")
    }

    private func writeSilentWaveformFixture(to url: URL) throws {
        let format = AVAudioFormat(standardFormatWithSampleRate: 8000, channels: 1)!
        let file = try AVAudioFile(forWriting: url, settings: format.settings)
        let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 8000)!
        buffer.frameLength = 8000
        for index in 0..<8000 { buffer.floatChannelData![0][index] = 0 }
        try file.write(from: buffer)
    }
}
