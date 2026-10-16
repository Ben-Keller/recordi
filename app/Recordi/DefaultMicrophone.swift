import AVFoundation
import CoreAudio
import RecordiCore

/// Captures the selected macOS input without creating an AVAudioEngine playback graph.
final class DefaultMicrophone {
    private var device = AudioDeviceID(0)
    private var stream = AudioStreamID(0)
    private var io: AudioDeviceIOProcID?
    private var listener: AudioObjectPropertyListenerBlock?
    func start(queue: DispatchQueue, receive: @escaping (AVAudioPCMBuffer, UInt64) -> Void, changed: @escaping () -> Void) throws {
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
            guard let format = AVAudioFormat(streamDescription: &asbd), asbd.mBytesPerFrame > 0 else { throw RecordiError("The microphone has no usable audio format.") }
            let bytesPerFrame = asbd.mBytesPerFrame
            try check(AudioDeviceCreateIOProcIDWithBlock(&io, device, queue) { _, input, time, _, _ in
                guard time.pointee.mFlags.contains(.hostTimeValid), let pcm = copyCapturedPCM(input, format: format, bytesPerFrame: bytesPerFrame) else { return }
                receive(pcm, time.pointee.mHostTime)
            }, "Prepare microphone capture")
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

/// Core Audio owns callback buffers; copy them before passing to the converter.
func copyCapturedPCM(_ input: UnsafePointer<AudioBufferList>, format: AVAudioFormat, bytesPerFrame: UInt32) -> AVAudioPCMBuffer? {
    let buffers = UnsafeMutableAudioBufferListPointer(UnsafeMutablePointer(mutating: input))
    guard bytesPerFrame > 0, let first = buffers.first, first.mDataByteSize > 0 else { return nil }
    let count = first.mDataByteSize / bytesPerFrame
    guard count > 0, count <= UInt32(format.sampleRate), let pcm = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: count) else { return nil }
    pcm.frameLength = count
    let target = UnsafeMutableAudioBufferListPointer(pcm.mutableAudioBufferList)
    guard target.count == buffers.count else { return nil }
    for index in buffers.indices {
        guard let source = buffers[index].mData, let dest = target[index].mData,
              buffers[index].mDataByteSize == target[index].mDataByteSize else { return nil }
        memcpy(dest, source, Int(buffers[index].mDataByteSize))
    }
    return pcm
}
