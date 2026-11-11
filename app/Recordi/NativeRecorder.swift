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
    private var starting = false
    private var settlingRoute = false
    private var routeTask: Task<Void, Never>?
    private var outputRateDevice: AudioDeviceID?
    private var outputRateListener: AudioObjectPropertyListenerBlock?
    private var pendingMicChange = false
    private var pendingSystemChange = false
    private var tapGeneration = 0 // Main-thread lifecycle token rejects callbacks from retired taps.
    private var micGeneration = 0
    private var captureBuffers: [Bool: CaptureBuffer] = [:] // Accessed only on processing queue.
    private var drainTimer: DispatchSourceTimer?
    private var callbackEvidence: [String: String] = [:]
    private var accepting = false
    private var micBuffers = 0
    private var systemBuffers = 0
    private var micPeak: Float = 0
    private var systemPeak: Float = 0
    var testEvidence: [String: String] {
        queue.sync { ["microphoneBuffers": String(micBuffers), "systemBuffers": String(systemBuffers), "microphonePeak": String(micPeak), "systemPeak": String(systemPeak)].merging(callbackEvidence) { _, new in new } }
    }
    private var writer: BufferedAudioWriter?
    private var mixer: CaptureTimeline?
    private var converters: [Bool: CaptureResampler] = [:]
    private var streamTimes: [Bool: Double] = [:]
    private var processingStarted: Date?
    private var lastMic = Date.distantPast
    private var lastSystem = Date.distantPast
    private var level: Double = -60
    private var written = Date.distantPast
    private var silenceSeconds = 0.0
    private var failure: String?
    private(set) var started: Date?
    private var temporary: URL?
    private var observedDrops: [Bool: UInt64] = [:]
    private var lastInterruption = Date.distantPast
    var onInterruption: ((String) -> Void)?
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
    @MainActor func start(paths: Paths, comparisonFolder: URL? = nil) async throws {
        guard #available(macOS 14.2, *) else { throw RecordiError("Native recording requires macOS 14.2 or later. Use the Audio Hijack fallback on this Mac.") }
        guard systemTap == nil else { throw RecordiError("A native recording is already active.") }
        try RecordingChecks.checkStorage(paths)
        guard await AVCaptureDevice.requestAccess(for: .audio) else { throw RecordiError("Allow Recordi microphone access in System Settings → Privacy & Security → Microphone.") }
        let formatter = DateFormatter(); formatter.dateFormat = "yyyyMMdd HHmmss"
        let name = formatter.string(from: Date()) + " Recording " + String(UUID().uuidString.prefix(6))
        let temp = try comparisonFolder.map { folder -> URL in
            let source = folder.appendingPathComponent("sources.wav")
            guard !fm.fileExists(atPath: source.path) else { throw RecordiError("This test already contains a recording.") }
            return source
        } ?? NativeArchive.create(paths, name: name)
        temporary = temp
        try queue.sync {
            self.writer = try BufferedAudioWriter(url: temp) { [weak self] message in self?.report(message) }
            self.observedDrops.removeAll(); self.lastInterruption = .distantPast
            self.accepting = true; self.micBuffers = 0; self.systemBuffers = 0; self.micPeak = 0; self.systemPeak = 0
            self.captureBuffers.removeAll(); self.callbackEvidence.removeAll(); self.converters.removeAll(); self.streamTimes.removeAll(); self.failure = nil; self.lastMic = .distantPast; self.lastSystem = .distantPast
            self.written = .distantPast; self.silenceSeconds = 0; self.level = -60; self.processingStarted = Date()
            self.mixer = CaptureTimeline(recoverOverloads: true, onGap: { [weak self] in self?.noteInterruption() }) { [weak self] mic, system in
                guard let self else { return }
                var interleaved = [Float](); interleaved.reserveCapacity(mic.count * 2)
                for i in mic.indices { interleaved.append(mic[i]); interleaved.append(system[i]) }
                try self.writer?.append(interleaved)
                let peak = interleaved.reduce(Float(0)) { max($0, abs($1)) }
                self.level = max(-60, 20 * log10(max(Double(peak), 0.000001)))
                self.silenceSeconds = peak < 0.0005 && Date().timeIntervalSince(self.lastInterruption) > 5 ? self.silenceSeconds + Double(mic.count) / 48000 : 0
                self.written = Date()
            }
        }
        starting = true
        defer { starting = false }
        do {
            try observeDefaultDevices()
            let timer = DispatchSource.makeTimerSource(queue: queue)
            timer.schedule(deadline: .now(), repeating: .milliseconds(5), leeway: .milliseconds(1))
            timer.setEventHandler { [weak self] in self?.drainCapture() }
            drainTimer = timer; timer.resume()
            try startMicrophone()
            try await waitForAudioRoute()
            // A microphone format may change while Bluetooth enters call mode.
            // Reopen only when its actual device/format changed, never for a duplicate notification.
            if try microphone?.needsRefresh() == true {
                stopMicrophone()
                try queue.sync { self.drainCapture(); self.retireBuffer(true); try self.flushConverter(true) }
                try startMicrophone()
                try await waitForAudioRoute()
                guard try microphone?.needsRefresh() == false else { throw RecordiError("The microphone is still changing format. Please try recording again once the headset has connected.") }
            }
            try startSystemTap()
            try observeOutputRate()
            started = Date()
            if try (systemTap as? SystemAudioTap)?.needsRefresh() == true { pendingSystemChange = true }
            // Recheck any route change delivered during startup after capture is running.
            if pendingMicChange || pendingSystemChange { scheduleRouteChange() }
        } catch {
            stopDevices()
            let closing = queue.sync { () -> BufferedAudioWriter? in
                self.accepting = false
                defer { self.writer = nil; self.mixer = nil; self.processingStarted = nil }
                return self.writer
            }
            try? await closing?.close()
            // Preserve any data; remove only an empty WAV header.
            if ((try? fm.attributesOfItem(atPath: temp.path)[.size] as? NSNumber)?.intValue ?? 0) <= 44 { try? fm.removeItem(at: temp) }
            throw error
        }
    }
    @MainActor func stop() async throws -> URL? {
        guard started != nil || systemTap != nil || microphone != nil else { return nil }
        stopDevices(); started = nil
        let closing = queue.sync { self.writer }
        var drainError: Error?
        do {
            try queue.sync {
                self.accepting = false
                for mic in [true, false] { try self.flushConverter(mic) }
                try self.mixer?.finish()
            }
        } catch { drainError = error }
        do { try await closing?.close() } catch { drainError = drainError ?? error }
        queue.sync { self.writer = nil; self.mixer = nil; self.converters.removeAll(); self.processingStarted = nil }
        if let drainError { throw drainError }
        guard let result = temporary else { return nil }
        let size = (try fm.attributesOfItem(atPath: result.path)[.size] as? NSNumber)?.intValue ?? 0
        guard size > 44 else { try? fm.removeItem(at: result); return nil }
        return result
    }
    private func noteInterruption() {
        let notify = Date().timeIntervalSince(lastInterruption) > 5
        lastInterruption = Date(); silenceSeconds = 0
        if notify { DispatchQueue.main.async { self.onInterruption?("Recording is continuing after an audio interruption. A gap may be present in the saved audio.") } }
    }
    private func report(_ message: String) {
        queue.async {
            self.failCapture(message)
        }
    }
    private func failCapture(_ message: String) {
        guard failure == nil else { return }; failure = message
        DispatchQueue.main.async { self.onFailure?(message) }
    }
    private func receive(_ pcm: AVAudioPCMBuffer, hostTime: UInt64, microphone mic: Bool) {
        guard accepting, failure == nil else { return }
        do {
            let time = AVAudioTime.seconds(forHostTime: hostTime)
            // A quiet system tap may stop callbacks. Drain its resampler tail while
            // it is still inside the timeline's 300 ms reordering window.
            if let other = streamTimes[!mic], time - other > 0.15 { try flushConverter(!mic) }
            streamTimes[mic] = time
            let format = pcm.format
            if converters[mic]?.format != format {
                try flushConverter(mic)
                converters[mic] = try CaptureResampler(format: format)
            }
            guard let converter = converters[mic] else { throw RecordiError("Cannot convert captured audio.") }
            if mic { lastMic = Date(); micBuffers += 1 } else { lastSystem = Date(); systemBuffers += 1 }
            for chunk in try converter.convert(pcm, at: time) {
                let peak = chunk.samples.reduce(Float(0)) { max($0, abs($1)) }
                if mic { micPeak = max(micPeak, peak) } else { systemPeak = max(systemPeak, peak) }
                try mixer?.append(chunk, microphone: mic)
            }
        } catch { failCapture(error.localizedDescription) }
    }

    private func flushConverter(_ mic: Bool) throws {
        guard let converter = converters.removeValue(forKey: mic) else { return }
        for chunk in try converter.finish() { try mixer?.append(chunk, microphone: mic) }
    }

    @MainActor private func startSystemTap() throws {
        guard #available(macOS 14.2, *) else { return }
        let tap = SystemAudioTap()
        tapGeneration += 1
        let current = tapGeneration
        try tap.start(prepared: { buffer in self.queue.sync { self.captureBuffers[false] = buffer } }, changed: { [weak self] in
            guard let self, current == self.tapGeneration else { return }
            self.scheduleRouteChange(microphone: false)
        })
        systemTap = tap
        queue.sync { self.callbackEvidence["tapStarts"] = String((Int(self.callbackEvidence["tapStarts"] ?? "0") ?? 0) + 1) }
    }
    @MainActor private func startMicrophone() throws {
        let mic = DefaultMicrophone()
        micGeneration += 1
        let current = micGeneration
        try mic.start(prepared: { buffer in self.queue.sync {
            self.captureBuffers[true] = buffer
            self.callbackEvidence["micChannels"] = String(buffer.format.channelCount)
            self.callbackEvidence["micSampleRate"] = String(buffer.format.sampleRate)
        } }, changed: { [weak self] in
            guard let self, current == self.micGeneration else { return }
            self.scheduleRouteChange()
        })
        microphone = mic
        queue.sync { self.callbackEvidence["micStarts"] = String((Int(self.callbackEvidence["micStarts"] ?? "0") ?? 0) + 1) }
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
    @MainActor private func waitForAudioRoute() async throws {
        var settler = AudioRouteSettler()
        let deadline = ProcessInfo.processInfo.systemUptime + 3
        while ProcessInfo.processInfo.systemUptime < deadline {
            try Task.checkCancellation()
            do {
                let routes = try [AudioDeviceRoute.current(input: true), AudioDeviceRoute.current(input: false)]
                if settler.observe(routes, at: ProcessInfo.processInfo.systemUptime) { return }
            } catch {
                // Bluetooth may temporarily remove its stream while changing mode.
                settler = AudioRouteSettler()
            }
            try await Task.sleep(nanoseconds: 100_000_000)
        }
        throw RecordiError("The audio device is still switching modes. The recording has been stopped safely; reconnect the headset and try again.")
    }
    @MainActor private func observeOutputRate() throws {
        let device = try AudioDeviceRoute.current(input: false).device
        guard outputRateDevice != device else { return }
        stopObservingOutputRate()
        var address = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyNominalSampleRate, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        let listener: AudioObjectPropertyListenerBlock = { [weak self] _, _ in self?.scheduleRouteChange(microphone: false) }
        guard AudioObjectAddPropertyListenerBlock(device, &address, .main, listener) == noErr else { throw RecordiError("Cannot observe output audio mode changes.") }
        outputRateDevice = device; outputRateListener = listener
    }
    @MainActor private func stopObservingOutputRate() {
        if let device = outputRateDevice, let listener = outputRateListener {
            var address = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyNominalSampleRate, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
            AudioObjectRemovePropertyListenerBlock(device, &address, .main, listener)
        }
        outputRateDevice = nil; outputRateListener = nil
    }
    private func scheduleRouteChange(microphone: Bool = true) {
        DispatchQueue.main.async { [weak self] in
            guard let self, self.running || self.starting else { return }
            self.pendingMicChange = self.pendingMicChange || microphone
            self.pendingSystemChange = true
            guard !self.starting, !self.settlingRoute else { return }
            self.routeChange?.cancel()
            let work = DispatchWorkItem { [weak self] in
                guard let self, self.running else { return }
                self.routeTask = Task { @MainActor [weak self] in
                    guard let self else { return }
                    self.settlingRoute = true
                    defer {
                        self.settlingRoute = false
                        if self.running && (self.pendingMicChange || self.pendingSystemChange) { self.scheduleRouteChange() }
                    }
                    do {
                        try await self.waitForAudioRoute()
                        guard self.running else { return }
                        self.pendingMicChange = false; self.pendingSystemChange = false
                        try await self.refreshDefaultDevices(force: false)
                        try self.observeOutputRate()
                    } catch is CancellationError {} catch {
                        if self.running && !Task.isCancelled { self.report("Audio device changed: " + error.localizedDescription) }
                    }
                }
            }
            self.routeChange = work
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.3, execute: work)
        }
    }
    @MainActor func refreshDefaultDevices(microphone requestedMic: Bool = true, system requestedSystem: Bool = true, force: Bool = true) async throws {
        guard running else { return }
        let micChanged = force ? true : try microphone?.needsRefresh() ?? true
        let changeMic = requestedMic && micChanged
        var changeSystem = requestedSystem
        if #available(macOS 14.2, *), !force {
            let tapChanged = try (systemTap as? SystemAudioTap)?.needsRefresh() ?? true
            changeSystem = requestedSystem && tapChanged
        }
        changeSystem = changeSystem || changeMic
        guard changeMic || changeSystem else { return }
        // Explicit diagnostic reopens use the same exclusion as notification-driven
        // reopens, so callbacks during an await cannot start a second route task.
        let ownsSettling = !settlingRoute
        if ownsSettling { settlingRoute = true }
        defer {
            if ownsSettling {
                settlingRoute = false
                if running && (pendingMicChange || pendingSystemChange) { scheduleRouteChange() }
            }
        }
        if changeSystem {
            tapGeneration += 1
            if #available(macOS 14.2, *) { (systemTap as? SystemAudioTap)?.stop() }; systemTap = nil
        }
        if changeMic { stopMicrophone() }
        try queue.sync {
            self.drainCapture()
            if changeMic { self.retireBuffer(true) }
            if changeSystem { self.retireBuffer(false) }
            if changeMic { try self.flushConverter(true) }
            if changeSystem { try self.flushConverter(false) }
        }
        if changeMic {
            try startMicrophone()
            try await waitForAudioRoute()
            try Task.checkCancellation()
            guard running else { return }
        }
        if changeSystem { try startSystemTap() }
    }
    @MainActor private func stopMicrophone() {
        micGeneration += 1; microphone?.stop(); microphone = nil
    }
    @MainActor private func stopDevices() {
        routeTask?.cancel(); routeTask = nil
        stopObservingOutputRate()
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
        drainTimer?.cancel(); drainTimer = nil
        queue.sync {
            self.drainCapture()
            self.retireBuffer(true); self.retireBuffer(false)
        }
    }

    private func retireBuffer(_ mic: Bool) {
        guard let buffer = captureBuffers.removeValue(forKey: mic) else { return }
        observedDrops.removeValue(forKey: mic)
        let prefix = mic ? "mic" : "system"
        for (key, value) in buffer.evidence {
            let name = prefix + "_" + key
            let previous = Double(callbackEvidence[name] ?? "0") ?? 0, next = Double(value) ?? 0
            if key == "callbacks" || key == "droppedFrames" { callbackEvidence[name] = String(Int(previous + next)) }
            else if key == "maxCallbackMicroseconds" { callbackEvidence[name] = String(max(previous, next)) }
            else { callbackEvidence[name] = String(Int(max(previous, next))) }
        }
    }
    private func drainCapture() {
        // Merge both queues by timestamp. Draining one whole source first after a
        // slow disk write would push its partner outside the alignment window.
        do {
            for _ in 0..<512 {
                let micTime = captureBuffers[true]?.nextTime, systemTime = captureBuffers[false]?.nextTime
                guard micTime != nil || systemTime != nil else { break }
                let mic = systemTime == nil || (micTime != nil && micTime! <= systemTime!)
                guard let (pcm, time) = try captureBuffers[mic]?.pop() else { break }
                receive(pcm, hostTime: time, microphone: mic)
            }
            for (mic, buffer) in captureBuffers {
                if buffer.droppedFrames > (observedDrops[mic] ?? 0) {
                    observedDrops[mic] = buffer.droppedFrames; noteInterruption()
                }
                if let error = buffer.error { failCapture(error) }
            }
        } catch { failCapture(error.localizedDescription) }
    }
}
