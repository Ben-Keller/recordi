import AVFoundation
import CoreAudio

/// Read-only route identity, including format changes that keep the same device ID.
public struct AudioDeviceRoute: Equatable {
    public let device: AudioDeviceID
    public let sampleRate: Double
    public let formats: [AVAudioFormat]
    public init(device: AudioDeviceID, sampleRate: Double, formats: [AVAudioFormat]) {
        self.device = device; self.sampleRate = sampleRate; self.formats = formats
    }
    public static func current(input: Bool) throws -> AudioDeviceRoute {
        var address = AudioObjectPropertyAddress(mSelector: input ? kAudioHardwarePropertyDefaultInputDevice : kAudioHardwarePropertyDefaultOutputDevice, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        var device: AudioDeviceID = 0, size = UInt32(MemoryLayout<AudioDeviceID>.size)
        guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size, &device) == noErr, device != 0 else { throw RecordiError("The selected audio device is unavailable.") }
        address.mSelector = kAudioDevicePropertyNominalSampleRate
        var rate = 0.0; size = UInt32(MemoryLayout<Double>.size)
        guard AudioObjectGetPropertyData(device, &address, 0, nil, &size, &rate) == noErr, rate.isFinite, rate > 0 else { throw RecordiError("Cannot read the audio device’s sample rate.") }
        address.mSelector = kAudioDevicePropertyStreams
        address.mScope = input ? kAudioDevicePropertyScopeInput : kAudioDevicePropertyScopeOutput
        guard AudioObjectGetPropertyDataSize(device, &address, 0, nil, &size) == noErr, size > 0, size % 4 == 0 else { throw RecordiError("The audio device has no usable streams.") }
        var streams = [AudioStreamID](repeating: 0, count: Int(size)/MemoryLayout<AudioStreamID>.size)
        guard AudioObjectGetPropertyData(device, &address, 0, nil, &size, &streams) == noErr else { throw RecordiError("Cannot read audio streams.") }
        let formats = try streams.map { stream -> AVAudioFormat in
            var property = AudioObjectPropertyAddress(mSelector: kAudioStreamPropertyVirtualFormat, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
            var asbd = AudioStreamBasicDescription(), bytes = UInt32(MemoryLayout<AudioStreamBasicDescription>.size)
            guard AudioObjectGetPropertyData(stream, &property, 0, nil, &bytes, &asbd) == noErr, let format = CaptureFormat.pcm(asbd) else { throw RecordiError("Cannot read the audio stream format.") }
            return format
        }
        return AudioDeviceRoute(device: device, sampleRate: rate, formats: formats)
    }
}

/// A Bluetooth microphone can renegotiate output after AudioDeviceStart returns.
/// Require both a minimum settling interval and an uninterrupted stable interval.
public struct AudioRouteSettler {
    private var previous: [AudioDeviceRoute]?
    private var began: Double?
    private var changed: Double = 0
    public init() {}
    public mutating func observe(_ routes: [AudioDeviceRoute], at time: Double) -> Bool {
        if began == nil { began = time }
        if previous != routes { previous = routes; changed = time }
        return time - began! >= 0.6 && time - changed >= 0.4
    }
}
