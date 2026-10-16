import Foundation
import AVFoundation
import CoreAudio
import RecordiCore

/// All audio processing/file access is serialized on queue; lifecycle is called on the main actor.
final class NativeRecorder: NSObject {
    private let queue = DispatchQueue(label: "Recordi.native-audio", qos: .userInitiated)
    private var systemTap: AnyObject?
    private var microphone: DefaultMicrophone?
    private var deviceListener: AudioObjectPropertyListenerBlock?
    private var routeChange: DispatchWorkItem?
    private var pendingMicChange = false
    private var pendingSystemChange = false
    private var tapGeneration = 0 // Main-thread lifecycle token rejects callbacks from retired taps.
    private var micGeneration = 0
    private var accepting = false
    private var micBuffers = 0
    private var systemBuffers = 0
    private var micPeak: Float = 0
    private var systemPeak: Float = 0
    var testEvidence: [String: String] {
        queue.sync { ["microphoneBuffers": String(micBuffers), "systemBuffers": String(systemBuffers), "microphonePeak": String(micPeak), "systemPeak": String(systemPeak)] }
    }
    private var writer: RecoverableWAV?
    private var mixer: EchoMixer?
    private var converters: [Bool: AVAudioConverter] = [:]
    private var processingStarted: Date?
    private var lastMic = Date.distantPast
    private var lastSystem = Date.distantPast
    private var level: Double = -60
    private var written = Date.distantPast
    private var silenceSeconds = 0.0
    private var failure: String?
    private(set) var started: Date?
    private var temporary: URL?
    private var destination: URL?
    var onFailure: ((String) -> Void)?
    var running: Bool { started != nil }
    var snapshot: (level: Double, written: Date, quiet: Double, warning: String?) {
        queue.sync {
            var warning = failure
            if let processingStarted, Date().timeIntervalSince(processingStarted) > 15 {
                if Date().timeIntervalSince(lastMic) > 5 { warning = "Microphone audio stopped arriving. Stop and restart recording." }
                // System audio may legitimately stop delivering buffers when nothing is playing.
            }
            return (level, written, silenceSeconds, warning)
        }
    }
    @MainActor func start(paths: Paths) async throws {
        guard #available(macOS 14.2, *) else { throw RecordiError("Native recording requires macOS 14.2 or later. Use the Audio Hijack fallback on this Mac.") }
        guard systemTap == nil else { throw RecordiError("A native recording is already active.") }
        try RecordingChecks.checkStorage(paths)
        guard await AVCaptureDevice.requestAccess(for: .audio) else { throw RecordiError("Allow Recordi microphone access in System Settings → Privacy & Security → Microphone.") }
        let formatter = DateFormatter(); formatter.dateFormat = "yyyyMMdd HHmmss"
        let name = formatter.string(from: Date()) + " Recording " + String(UUID().uuidString.prefix(6))
        let pending = paths.audio.appendingPathComponent("In Progress", isDirectory: true)
        try fm.createDirectory(at: pending, withIntermediateDirectories: true)
        let temp = pending.appendingPathComponent(name + ".wav")
        temporary = temp; destination = paths.audio.appendingPathComponent(name + ".wav")
        try queue.sync {
            self.writer = try RecoverableWAV(temp)
            self.accepting = true; self.micBuffers = 0; self.systemBuffers = 0; self.micPeak = 0; self.systemPeak = 0
            self.converters.removeAll(); self.failure = nil; self.lastMic = .distantPast; self.lastSystem = .distantPast
            self.written = .distantPast; self.silenceSeconds = 0; self.level = -60; self.processingStarted = Date()
            self.mixer = EchoMixer { [weak self] samples in
                guard let self else { return }
                try self.writer?.append(samples)
                let peak = samples.reduce(Float(0)) { max($0, abs($1)) }
                self.level = max(-60, 20 * log10(max(Double(peak), 0.000001)))
                self.silenceSeconds = peak < 0.0005 ? self.silenceSeconds + 0.02 : 0
                self.written = Date()
            }
        }
        do {
            try startMicrophone()
            try startSystemTap()
            try observeDefaultDevices()
            started = Date()
        } catch {
            stopDevices()
            queue.sync { self.accepting = false; try? self.writer?.close(); self.writer = nil; self.mixer = nil; self.processingStarted = nil }
            // Preserve any data; remove only an empty WAV header.
            if ((try? fm.attributesOfItem(atPath: temp.path)[.size] as? NSNumber)?.intValue ?? 0) <= 44 { try? fm.removeItem(at: temp) }
            throw error
        }
    }
    @MainActor func stop() async throws -> URL? {
        guard started != nil || systemTap != nil || microphone != nil else { return nil }
        stopDevices(); started = nil
        let result = try queue.sync { () -> URL? in
            self.accepting = false
            defer { self.writer = nil; self.mixer = nil; self.converters.removeAll(); self.processingStarted = nil }
            try self.mixer?.finish(); try self.writer?.close()
            guard let temp = self.temporary, let destination = self.destination else { return nil }
            let size = (try fm.attributesOfItem(atPath: temp.path)[.size] as? NSNumber)?.intValue ?? 0
            guard size > 44 else { try? fm.removeItem(at: temp); return nil }
            try fm.moveItem(at: temp, to: destination)
            return destination
        }
        return result
    }
    private func report(_ message: String) {
        queue.async {
            guard self.failure == nil else { return }; self.failure = message
            DispatchQueue.main.async { self.onFailure?(message) }
        }
    }
    private func receive(_ pcm: AVAudioPCMBuffer, hostTime: UInt64, microphone mic: Bool) {
        guard accepting, failure == nil else { return }
        do {
            let format = pcm.format, count = Int(pcm.frameLength)
            let target = AVAudioFormat(standardFormatWithSampleRate: 16000, channels: 1)!
            if converters[mic]?.inputFormat != format { converters[mic] = AVAudioConverter(from: format, to: target) }
            guard let converter = converters[mic], let output = AVAudioPCMBuffer(pcmFormat: target, frameCapacity: AVAudioFrameCount(ceil(Double(count) * 16000 / format.sampleRate) + 64)) else { throw RecordiError("Cannot convert captured audio.") }
            converter.primeMethod = .none
            var consumed = false; var error: NSError?
            let status = converter.convert(to: output, error: &error) { _, state in
                if consumed { state.pointee = .noDataNow; return nil }
                consumed = true; state.pointee = .haveData; return pcm
            }
            guard status != .error else { throw error ?? RecordiError("Native audio conversion failed.") as NSError }
            if mic { lastMic = Date(); micBuffers += 1 } else { lastSystem = Date(); systemBuffers += 1 }
            guard output.frameLength > 0, let channel = output.floatChannelData?[0] else { return }
            let samples = Array(UnsafeBufferPointer(start: channel, count: Int(output.frameLength)))
            let peak = samples.reduce(Float(0)) { max($0, abs($1)) }
            if mic { micPeak = max(micPeak, peak) } else { systemPeak = max(systemPeak, peak) }
            try mixer?.append(samples, at: AVAudioTime.seconds(forHostTime: hostTime), microphone: mic)
        } catch { report(error.localizedDescription) }
    }

    @MainActor private func startSystemTap() throws {
        guard #available(macOS 14.2, *) else { return }
        let tap = SystemAudioTap(queue: queue)
        tapGeneration += 1
        let current = tapGeneration
        try tap.start(receive: { [weak self] pcm, time in self?.receive(pcm, hostTime: time, microphone: false) }, changed: { [weak self] in
            guard let self, current == self.tapGeneration else { return }
            self.scheduleRouteChange(microphone: false)
        })
        systemTap = tap
    }
    @MainActor private func startMicrophone() throws {
        let mic = DefaultMicrophone()
        micGeneration += 1
        let current = micGeneration
        queue.sync { self.converters[true] = nil }
        try mic.start(queue: queue, receive: { [weak self] pcm, time in
            self?.receive(pcm, hostTime: time, microphone: true)
        }, changed: { [weak self] in
            guard let self, current == self.micGeneration else { return }
            self.scheduleRouteChange()
        })
        microphone = mic
    }
    @MainActor private func observeDefaultDevices() throws {
        let listener: AudioObjectPropertyListenerBlock = { [weak self] count, addresses in
            let changed = UnsafeBufferPointer(start: addresses, count: Int(count))
            self?.scheduleRouteChange(microphone: changed.contains { $0.mSelector == kAudioHardwarePropertyDefaultInputDevice })
        }
        deviceListener = listener
        for selector in [kAudioHardwarePropertyDefaultInputDevice, kAudioHardwarePropertyDefaultOutputDevice] {
            var address = AudioObjectPropertyAddress(mSelector: selector, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
            guard AudioObjectAddPropertyListenerBlock(AudioObjectID(kAudioObjectSystemObject), &address, .main, listener) == noErr else { throw RecordiError("Could not observe default audio device changes.") }
        }
    }
    private func scheduleRouteChange(microphone: Bool = true) {
        DispatchQueue.main.async { [weak self] in
            guard let self, self.running else { return }
            self.pendingMicChange = self.pendingMicChange || microphone
            self.pendingSystemChange = true
            self.routeChange?.cancel()
            let work = DispatchWorkItem { [weak self] in
                guard let self, self.running else { return }
                do {
                    let mic = self.pendingMicChange, system = self.pendingSystemChange
                    self.pendingMicChange = false; self.pendingSystemChange = false
                    try self.refreshDefaultDevices(microphone: mic, system: system)
                } catch { self.report("Audio device changed: " + error.localizedDescription) }
            }
            self.routeChange = work
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.3, execute: work)
        }
    }
    @MainActor func refreshDefaultDevices(microphone changeMic: Bool = true, system changeSystem: Bool = true) throws {
        guard running else { return }
        if changeSystem {
            tapGeneration += 1
            if #available(macOS 14.2, *) { (systemTap as? SystemAudioTap)?.stop() }; systemTap = nil
        }
        if changeMic { stopMicrophone() }
        queue.sync {
            if changeMic { self.converters[true] = nil }
            if changeSystem { self.converters[false] = nil }
            self.mixer?.resetEcho()
        }
        if changeMic { try startMicrophone() }
        if changeSystem { try startSystemTap() }
    }
    @MainActor private func stopMicrophone() {
        micGeneration += 1; microphone?.stop(); microphone = nil
    }
    @MainActor private func stopDevices() {
        routeChange?.cancel(); routeChange = nil; pendingMicChange = false; pendingSystemChange = false; tapGeneration += 1
        if let listener = deviceListener {
            for selector in [kAudioHardwarePropertyDefaultInputDevice, kAudioHardwarePropertyDefaultOutputDevice] {
                var address = AudioObjectPropertyAddress(mSelector: selector, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
                AudioObjectRemovePropertyListenerBlock(AudioObjectID(kAudioObjectSystemObject), &address, .main, listener)
            }
            deviceListener = nil
        }
        stopMicrophone()
        if #available(macOS 14.2, *) { (systemTap as? SystemAudioTap)?.stop() }; systemTap = nil
    }
}
