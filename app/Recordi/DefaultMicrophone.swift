import AVFoundation
import CoreAudio
import CCaptureBuffer
import RecordiCore

/// Captures the selected macOS input without creating an AVAudioEngine playback graph.
final class DefaultMicrophone {
    private var device = AudioDeviceID(0)
    private var stream = AudioStreamID(0)
    private var buffer: CaptureBuffer?
    private var io: AudioDeviceIOProcID?
    private var capturedRoute: AudioDeviceRoute?
    func needsRefresh() throws -> Bool { try AudioDeviceRoute.current(input: true) != capturedRoute }
    private var listener: AudioObjectPropertyListenerBlock?
    func start(prepared: (CaptureBuffer) -> Void, changed: @escaping () -> Void) throws {
        do {
            var address = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyDefaultInputDevice, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
            var size = UInt32(MemoryLayout.size(ofValue: device))
            try check(AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size, &device), "Find default microphone")
            guard device != 0 else { throw RecordiError("The macOS default microphone is unavailable.") }
            address.mSelector = kAudioDevicePropertyStreams; address.mScope = kAudioDevicePropertyScopeInput
            try check(AudioObjectGetPropertyDataSize(device, &address, 0, nil, &size), "Read microphone streams")
            guard size == MemoryLayout<AudioStreamID>.size else { throw RecordiError("Select a microphone with one input stream in System Settings → Sound → Input.") }
            try check(AudioObjectGetPropertyData(device, &address, 0, nil, &size, &stream), "Read microphone stream")
            address = AudioObjectPropertyAddress(mSelector: kAudioStreamPropertyVirtualFormat, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
            var asbd = AudioStreamBasicDescription(); size = UInt32(MemoryLayout.size(ofValue: asbd))
            try check(AudioObjectGetPropertyData(stream, &address, 0, nil, &size, &asbd), "Read microphone format")
            guard let format = CaptureFormat.pcm(asbd), asbd.mBytesPerFrame > 0 else { throw RecordiError("The microphone has no usable audio format.") }
            capturedRoute = try AudioDeviceRoute.current(input: true)
            let buffer = try CaptureBuffer(format: format)
            self.buffer = buffer
            prepared(buffer)
            try check(AudioDeviceCreateIOProcID(device, recordi_capture_io_proc(), UnsafeMutableRawPointer(buffer.handle), &io), "Prepare microphone capture")
            let listener: AudioObjectPropertyListenerBlock = { _, _ in changed() }
            try check(AudioObjectAddPropertyListenerBlock(stream, &address, .main, listener), "Observe microphone format")
            self.listener = listener
            try check(AudioDeviceStart(device, io), "Start the default microphone")
        } catch { stop(); throw error }
    }
    func stop() {
        if let listener {
            var address = AudioObjectPropertyAddress(mSelector: kAudioStreamPropertyVirtualFormat, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
            AudioObjectRemovePropertyListenerBlock(stream, &address, .main, listener)
        }
        listener = nil
        if let io { AudioDeviceStop(device, io); AudioDeviceDestroyIOProcID(device, io) }; io = nil
        device = 0; stream = 0
    }
    deinit { stop() }
    private func check(_ status: OSStatus, _ action: String) throws {
        guard status == noErr else { throw RecordiError("\(action) failed (Core Audio \(status)).") }
    }
}
