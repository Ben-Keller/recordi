import AVFoundation
import CCaptureBuffer
import RecordiCore

extension CoreTests {
    func testMultichannelMicrophone() throws {
        for interleaved in [true, false] {
            // Actual MacBook Air: 48 kHz, three Float32 channels, 12 bytes/frame.
            var description = AudioStreamBasicDescription()
            description.mSampleRate = 48000
            description.mFormatID = kAudioFormatLinearPCM
            description.mFormatFlags = kAudioFormatFlagIsFloat
            description.mFormatFlags |= kAudioFormatFlagIsPacked
            description.mBytesPerFrame = 12
            if !interleaved {
                description.mFormatFlags |= kAudioFormatFlagIsNonInterleaved
                description.mBytesPerFrame = 4
            }
            description.mBytesPerPacket = description.mBytesPerFrame
            description.mFramesPerPacket = 1
            description.mChannelsPerFrame = 3
            description.mBitsPerChannel = 32
            let format = try unwrap(CaptureFormat.pcm(description))
            checkEqual(format.channelCount, UInt32(3))
            checkEqual(format.isInterleaved, interleaved)
            let same = try unwrap(CaptureFormat.pcm(description))
            let route = AudioDeviceRoute(device: 1, sampleRate: 48000, formats: [format])
            let repeated = AudioDeviceRoute(device: 1, sampleRate: 48000, formats: [same])
            checkTrue(route == repeated)
            let ring = try CaptureBuffer(format: format)
            let resampler = try CaptureResampler(format: format)
            let pcm = try unwrap(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 480))
            pcm.frameLength = 480
            let planes = UnsafeMutableAudioBufferListPointer(pcm.mutableAudioBufferList)
            var samples = [Float]()
            // Activate each microphone channel in turn, including the third.
            for batch in 0..<90 {
                let active = batch / 30
                for plane in planes.indices {
                    let data = planes[plane].mData!.assumingMemoryBound(to: Float.self)
                    let count = Int(planes[plane].mDataByteSize) / 4
                    for i in 0..<count {
                        let channel = interleaved ? i % 3 : plane
                        data[i] = channel == active ? Float(0.6) : Float(0)
                    }
                }
                let timestamp = UInt64(batch + 1)
                recordi_capture_push(ring.handle, pcm.audioBufferList, timestamp)
                let popped = try ring.pop()
                let (copied, stamp) = try unwrap(popped)
                checkEqual(stamp, timestamp)
                let seconds = 10.0 + Double(batch) * 0.01
                let chunks = try resampler.convert(copied, at: seconds)
                for chunk in chunks { samples.append(contentsOf: chunk.samples) }
            }
            let tail = try resampler.finish()
            for chunk in tail { samples.append(contentsOf: chunk.samples) }
            checkNil(ring.error)
            checkEqual(samples.count, 43200)
            var sum: Double = 0
            for value in samples[1000..<42200] { sum += Double(value) }
            let average = sum / 41200.0
            checkTrue(abs(average - 0.2) < 0.001)
            description.mSampleRate = 0
            checkNil(CaptureFormat.pcm(description))
            description.mSampleRate = 48000
            description.mBytesPerFrame = 0
            checkNil(CaptureFormat.pcm(description))
        }
    }
}
