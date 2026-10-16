import AVFoundation
import CoreAudio
import RecordiCore

/// Private, unmuted audio-only tap. Never becomes a system input or output device.
@available(macOS 14.2, *)
final class SystemAudioTap {
    private var tap = AudioObjectID(kAudioObjectUnknown)
    private var device = AudioObjectID(kAudioObjectUnknown)
    private var io: AudioDeviceIOProcID?
    private var formatListener: AudioObjectPropertyListenerBlock?
    private let queue: DispatchQueue
    init(queue: DispatchQueue) { self.queue = queue }
    func start(receive: @escaping (AVAudioPCMBuffer, UInt64) -> Void, changed: @escaping () -> Void) throws {
        do {
            let description = CATapDescription(stereoGlobalTapButExcludeProcesses: [])
            description.name = "Recordi System Audio"
            description.isPrivate = true
            description.muteBehavior = .unmuted
            try check(AudioHardwareCreateProcessTap(description, &tap), "Create system-audio tap")
            var address = AudioObjectPropertyAddress(mSelector: kAudioTapPropertyFormat, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
            var asbd = AudioStreamBasicDescription(); var size = UInt32(MemoryLayout.size(ofValue: asbd))
            try check(AudioObjectGetPropertyData(tap, &address, 0, nil, &size, &asbd), "Read system-audio format")
            guard let format = AVAudioFormat(streamDescription: &asbd), asbd.mBytesPerFrame > 0 else { throw RecordiError("System audio has no usable format.") }
            let aggregate: [String: Any] = [
                kAudioAggregateDeviceNameKey: "Recordi Audio Capture",
                kAudioAggregateDeviceUIDKey: "local.recordi.capture." + UUID().uuidString,
                kAudioAggregateDeviceIsPrivateKey: true,
                kAudioAggregateDeviceTapAutoStartKey: false,
                kAudioAggregateDeviceTapListKey: [[kAudioSubTapUIDKey: description.uuid.uuidString, kAudioSubTapDriftCompensationKey: true]]
            ]
            try check(AudioHardwareCreateAggregateDevice(aggregate as CFDictionary, &device), "Create audio capture device")
            let bytesPerFrame = asbd.mBytesPerFrame
            try check(AudioDeviceCreateIOProcIDWithBlock(&io, device, queue) { _, input, inputTime, _, _ in
                guard inputTime.pointee.mFlags.contains(.hostTimeValid), let pcm = copyCapturedPCM(input, format: format, bytesPerFrame: bytesPerFrame) else { return }
                receive(pcm, inputTime.pointee.mHostTime)
            }, "Prepare system-audio capture")
            let listener: AudioObjectPropertyListenerBlock = { _, _ in changed() }
            try check(AudioObjectAddPropertyListenerBlock(tap, &address, .main, listener), "Observe system-audio format")
            formatListener = listener
            try check(AudioDeviceStart(device, io), "Start system audio (allow Recordi in Privacy & Security → Screen & System Audio Recording → System Audio Recording Only)")
        } catch { stop(); throw error }
    }
    func stop() {
        if let listener = formatListener {
            var address = AudioObjectPropertyAddress(mSelector: kAudioTapPropertyFormat, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
            AudioObjectRemovePropertyListenerBlock(tap, &address, .main, listener); formatListener = nil
        }
        if let io { AudioDeviceStop(device, io); AudioDeviceDestroyIOProcID(device, io) }; io = nil
        if device != kAudioObjectUnknown { AudioHardwareDestroyAggregateDevice(device); device = AudioObjectID(kAudioObjectUnknown) }
        if tap != kAudioObjectUnknown { AudioHardwareDestroyProcessTap(tap); tap = AudioObjectID(kAudioObjectUnknown) }
    }
    deinit { stop() }
    private func check(_ status: OSStatus, _ action: String) throws {
        guard status == noErr else { throw RecordiError("\(action) failed (Core Audio \(status)).") }
    }
}
