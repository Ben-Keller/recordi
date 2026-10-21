import AVFoundation
import SwiftUI
import RecordiCore

final class LibraryAudioPlayer: ObservableObject {
    @Published private(set) var playing = false
    @Published private(set) var current: Double = 0
    @Published private(set) var duration: Double = 0
    @Published private(set) var error: String?
    @Published private(set) var waveform: [Float] = []
    @Published private(set) var waveformLoading = false
    @Published private(set) var waveformError: String?
    private var player: AVAudioPlayer?
    private var timer: Timer?
    private var waveformTask: Task<Void, Never>?
    private var generation = UUID()

    func load(path: String?) {
        unload()
        guard let path else { return }
        let url = URL(fileURLWithPath: path)
        do {
            player = try AVAudioPlayer(contentsOf: url)
            duration = player?.duration ?? 0
        } catch {
            self.error = "This recording could not be played. You can reveal it in Finder."
            return
        }
        let request = generation
        waveformLoading = true
        waveformTask = Task.detached(priority: .utility) { [weak self] in
            do {
                let key = try LibraryWaveformCache.key(for: url)
                let result: RecordingWaveform
                if let cached = LibraryWaveformCache.values.object(forKey: key) {
                    result = cached.waveform
                } else {
                    result = try RecordingWaveform.read(url: url, isCancelled: { Task.isCancelled })
                    try Task.checkCancellation()
                    guard try LibraryWaveformCache.key(for: url) == key else {
                        throw RecordiError("The recording changed while its waveform was being drawn.")
                    }
                    LibraryWaveformCache.values.setObject(LibraryWaveformCache(result), forKey: key,
                        cost: result.peaks.count * MemoryLayout<Float>.size)
                }
                try Task.checkCancellation()
                await MainActor.run { [weak self] in
                    guard let self, self.generation == request else { return }
                    self.waveform = result.peaks
                    self.waveformLoading = false
                }
            } catch is CancellationError {
                // A different recording was selected, or the detail view was removed.
            } catch {
                await MainActor.run { [weak self] in
                    guard let self, self.generation == request else { return }
                    self.waveformLoading = false
                    self.waveformError = "Waveform unavailable. You can still use the playback slider."
                }
            }
        }
    }

    func toggle() {
        guard let player else { return }
        if playing { player.pause() } else {
            if current >= duration { player.currentTime = 0; current = 0 }
            player.prepareToPlay()
            guard player.play() else { error = "Audio playback could not start."; return }
        }
        playing = player.isPlaying
        timer?.invalidate()
        if playing {
            let timer = Timer(timeInterval: 0.05, repeats: true) { [weak self] _ in
                guard let self, let player = self.player else { return }
                self.current = player.isPlaying ? player.currentTime : self.duration
                self.playing = player.isPlaying
                if !self.playing { self.timer?.invalidate() }
            }
            self.timer = timer
            RunLoop.main.add(timer, forMode: .common)
        }
    }

    func seek(_ value: Double) {
        guard value.isFinite, duration > 0 else { return }
        current = min(max(0, value), duration)
        player?.currentTime = current
    }

    func stop() {
        player?.pause(); playing = false; timer?.invalidate(); timer = nil
    }

    func unload() {
        generation = UUID()
        waveformTask?.cancel(); waveformTask = nil
        stop(); player?.stop(); player = nil
        current = 0; duration = 0; error = nil
        waveform = []; waveformLoading = false; waveformError = nil
    }

    deinit { waveformTask?.cancel(); timer?.invalidate(); player?.stop() }
}

/// Small, disposable in-memory previews. Reopening a meeting is instant while the app
/// is running; modified or replaced recordings always get a new preview.
private final class LibraryWaveformCache {
    let waveform: RecordingWaveform
    init(_ waveform: RecordingWaveform) { self.waveform = waveform }
    static let values: NSCache<NSString, LibraryWaveformCache> = {
        let cache = NSCache<NSString, LibraryWaveformCache>()
        cache.totalCostLimit = 2 * 1024 * 1024
        cache.countLimit = 128
        return cache
    }()
    static func key(for url: URL) throws -> NSString {
        let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
        guard let size = attributes[.size] as? NSNumber,
              let modified = attributes[.modificationDate] as? Date else {
            throw RecordiError("The recording is unavailable.")
        }
        let identity = attributes[.systemFileNumber] as? NSNumber
        return "\(url.standardizedFileURL.path)|\(identity?.stringValue ?? "")|\(size)|\(modified.timeIntervalSince1970)" as NSString
    }
}
