import Foundation
import AVFoundation
import CCaptureBuffer
import RecordiCore

extension CoreTests {
    func testCaptureBufferFormatOrderingAndOverflow() throws {
        for interleaved in [false, true] {
            let format = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 48000, channels: 2, interleaved: interleaved)!
            let ring = try CaptureBuffer(format: format, slots: 4, maxFrames: 512)
            let input = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 256)!
            input.frameLength = 256
            let planes = UnsafeMutableAudioBufferListPointer(input.mutableAudioBufferList)
            for p in planes.indices {
                let samples = planes[p].mData!.assumingMemoryBound(to: Float.self)
                for i in 0..<Int(planes[p].mDataByteSize)/4 { samples[i] = Float(p * 1000 + i) }
            }
            // Repeated wraparound with exact plane/sample/timestamp preservation.
            for batch in 0..<100 {
                for i in 0..<4 { recordi_capture_push(ring.handle, input.audioBufferList, UInt64(batch * 4 + i + 1)) }
                for i in 0..<4 {
                    let (pcm, time) = try unwrap(ring.pop())
                    checkEqual(time, UInt64(batch * 4 + i + 1)); checkEqual(pcm.frameLength, 256)
                    let output = UnsafeMutableAudioBufferListPointer(pcm.mutableAudioBufferList)
                    for p in planes.indices { checkEqual(memcmp(planes[p].mData!, output[p].mData!, Int(planes[p].mDataByteSize)), 0) }
                }
            }
            checkNil(ring.error)
            for i in 0..<5 { recordi_capture_push(ring.handle, input.audioBufferList, UInt64(i+1)) }
            checkNil(ring.error); checkEqual(ring.droppedFrames, 256); checkEqual(ring.evidence["highWaterBuffers"], "4")
            for i in 0..<4 { checkEqual(try unwrap(ring.pop()).1, UInt64(i+1)) }
            checkNil(try ring.pop()) // Fifth buffer does not overwrite unread audio.
            recordi_capture_push(ring.handle, input.audioBufferList, 999)
            checkEqual(try unwrap(ring.pop()).1, 999) // Capture resumes after overload.
            checkNil(ring.error)
        }
        let format = AVAudioFormat(standardFormatWithSampleRate: 48000, channels: 1)!
        let ring = try CaptureBuffer(format: format, slots: 4, maxFrames: 128)
        var empty = AudioBufferList(), invalidTime = AudioTimeStamp()
        _ = recordi_capture_callback(0, &invalidTime, &empty, &invalidTime, nil, &invalidTime, UnsafeMutableRawPointer(ring.handle))
        checkNil(ring.error) // Idle callbacks need no timestamp.
        let oversized = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 256)!; oversized.frameLength = 256
        recordi_capture_push(ring.handle, oversized.audioBufferList, 1)
        checkNotNil(ring.error); checkNil(try ring.pop())
    }
    func testCaptureResumesAfterLongWorkerStall() throws {
        let ring = try CaptureBuffer(format: AVAudioFormat(standardFormatWithSampleRate: 48000, channels: 1)!, maxFrames: 256)
        let producer = DispatchGroup(); producer.enter()
        DispatchQueue(label: "test.long-stall-producer").async {
            let pcm = AVAudioPCMBuffer(pcmFormat: ring.format, frameCapacity: 256)!; pcm.frameLength = 256
            for sequence in 1...1400 {
                pcm.floatChannelData![0][0] = Float(sequence)
                recordi_capture_push(ring.handle, pcm.audioBufferList, UInt64(sequence))
                usleep(1000)
            }
            producer.leave()
        }
        // Deliberately exceed the default queue's 512 callbacks.
        usleep(850000)
        var last: UInt64 = 0, received = 0
        let deadline = Date().addingTimeInterval(5)
        while last < 1400 && Date() < deadline {
            if let (pcm, time) = try ring.pop() {
                checkTrue(time > last); checkEqual(pcm.floatChannelData![0][0], Float(time))
                last = time; received += 1
            } else { usleep(1000) }
        }
        producer.wait()
        checkEqual(last, 1400); checkNil(ring.error)
        checkTrue(ring.droppedFrames > 0)
        checkEqual(UInt64(received * 256) + ring.droppedFrames, 1400 * 256)
    }
    func testCaptureCallbackSurvivesWorkerStall() throws {
        let ring = try CaptureBuffer(format: AVAudioFormat(standardFormatWithSampleRate: 48000, channels: 1)!, slots: 256, maxFrames: 256)
        let group = DispatchGroup()
        group.enter()
        DispatchQueue(label: "test.audio-producer").async {
            let pcm = AVAudioPCMBuffer(pcmFormat: ring.format, frameCapacity: 256)!; pcm.frameLength = 256
            for sequence in 1...1000 {
                for i in 0..<256 { pcm.floatChannelData![0][i] = Float(sequence) }
                var time = AudioTimeStamp(); time.mFlags = .hostTimeValid; time.mHostTime = UInt64(sequence)
                _ = recordi_capture_callback(0, &time, pcm.audioBufferList, &time, nil, &time, UnsafeMutableRawPointer(ring.handle))
                usleep(1000)
            }
            group.leave()
        }
        // A blocked writer must not block the callback. At 1 ms simulated delivery,
        // this is more aggressive than a typical 256-frame/48 kHz device.
        usleep(180000)
        var expected: UInt64 = 1
        let deadline = Date().addingTimeInterval(10)
        while expected <= 1000 && Date() < deadline {
            if let (pcm, time) = try ring.pop() {
                checkEqual(time, expected)
                checkTrue((0..<256).allSatisfy { pcm.floatChannelData![0][$0] == Float(expected) })
                expected += 1
            } else {
                if ring.error != nil { break }
                usleep(1000)
            }
        }
        group.wait()
        checkNil(ring.error); checkEqual(expected, 1001)
        checkTrue(Int(ring.evidence["highWaterBuffers"]!)! > 20)
        print("Callback stall test: \(ring.evidence)")
    }
}
