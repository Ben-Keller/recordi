import AVFoundation
import CCaptureBuffer

/// Device callback owns the producer; only the serial processing queue consumes.
/// Destroy only after AudioDeviceStop/DestroyIOProcID and the final drain.
public final class CaptureBuffer {
    public let handle: OpaquePointer
    public let format: AVAudioFormat
    public init(format: AVAudioFormat, slots: UInt32 = 512, maxFrames: UInt32 = 8192) throws {
        self.format = format
        let asbd = format.streamDescription.pointee
        let planes = format.isInterleaved ? 1 : format.channelCount
        let channels = format.isInterleaved ? format.channelCount : 1
        guard let handle = recordi_capture_create(slots, maxFrames, planes, channels, asbd.mBytesPerFrame) else {
            throw RecordiError("The selected audio format exceeds Recordi’s capture-buffer limits.")
        }
        self.handle = handle
    }
    deinit { recordi_capture_destroy(handle) }
    public var nextTime: UInt64? {
        var time: UInt64 = 0
        return recordi_capture_peek(handle, &time) > 0 ? time : nil
    }
    public func pop() throws -> (AVAudioPCMBuffer, UInt64)? {
        var time: UInt64 = 0
        let frames = recordi_capture_peek(handle, &time)
        guard frames > 0 else { return nil }
        guard let pcm = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frames) else { throw RecordiError("Cannot allocate a processing buffer.") }
        pcm.frameLength = frames
        guard recordi_capture_pop(handle, pcm.mutableAudioBufferList) == 1 else { throw RecordiError("Cannot read the capture buffer.") }
        return (pcm, time)
    }
    public var droppedFrames: UInt64 { recordi_capture_dropped_frames(handle) }
    public var error: String? {
        switch recordi_capture_fault(handle) {
        case 0: return nil
        case 2: return "The audio device changed its buffer format. The partial recording has been preserved."
        default: return "The audio device supplied an invalid timestamp. The partial recording has been preserved."
        }
    }
    public var evidence: [String: String] {
        ["droppedFrames": String(droppedFrames), "callbacks": String(recordi_capture_callbacks(handle)), "maxCallbackMicroseconds": String(AVAudioTime.seconds(forHostTime: recordi_capture_max_ticks(handle)) * 1_000_000),
         "highWaterBuffers": String(recordi_capture_high_water(handle)), "bufferFault": String(recordi_capture_fault(handle))]
    }
}
