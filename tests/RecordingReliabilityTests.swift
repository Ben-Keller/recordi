import Foundation
import RecordiCore

extension CoreTests {
    func testBufferedAudioWriter() throws {
        let entered = DispatchSemaphore(value: 0), release = DispatchSemaphore(value: 0)
        let done = DispatchSemaphore(value: 0)
        var saved: [Float] = [], closed = false
        let writer = BufferedAudioWriter(capacity: 6, write: { samples in
            if saved.isEmpty { entered.signal(); _ = release.wait(timeout: .now() + 5) }
            saved += samples
        }, finish: { closed = true }, onFailure: { _ in fail("Unexpected disk failure", #filePath, #line) })
        try writer.append([1, 2])
        checkEqual(entered.wait(timeout: .now() + 2), .success)
        try writer.append([3, 4, 5, 6]) // Accepted while the disk is blocked.
        checkThrows(try writer.append([7])) // Includes in-flight samples in memory limit.
        Task.detached {
            do { try await writer.close() } catch { fail(error.localizedDescription, #filePath, #line) }
            done.signal()
        }
        release.signal()
        checkEqual(done.wait(timeout: .now() + 5), .success)
        checkEqual(saved, [1, 2, 3, 4, 5, 6]); checkTrue(closed)
        checkThrows(try writer.append([8]))

        let errorNotice = DispatchSemaphore(value: 0)
        var failureCount = 0, finishAttempted = false, closeFailed = false
        let failing = BufferedAudioWriter(write: { _ in throw RecordiError("simulated disk full") }, finish: { finishAttempted = true }, onFailure: { _ in failureCount += 1; errorNotice.signal() })
        try failing.append([1, 2])
        checkEqual(errorNotice.wait(timeout: .now() + 2), .success)
        checkThrows(try failing.append([3]))
        Task.detached {
            do { try await failing.close() } catch { closeFailed = true }
            done.signal()
        }
        checkEqual(done.wait(timeout: .now() + 5), .success)
        checkEqual(failureCount, 1); checkTrue(finishAttempted); checkTrue(closeFailed)
    }
    func testOverloadTimelineRecovery() throws {
        var mic: [Float] = [], system: [Float] = [], gaps = 0
        let timeline = CaptureTimeline(recoverOverloads: true, onGap: { gaps += 1 }) { a, b in mic += a; system += b }
        try timeline.append(CaptureChunk(samples: Array(repeating: 0.25, count: 960), time: 10), microphone: true)
        try timeline.append(CaptureChunk(samples: Array(repeating: 0.5, count: 960), time: 15), microphone: true)
        // A lagging partner must not end the meeting or move later speech earlier.
        try timeline.append(CaptureChunk(samples: Array(repeating: 0.1, count: 960), time: 10.02), microphone: false)
        try timeline.append(CaptureChunk(samples: Array(repeating: 0.75, count: 960), time: 15), microphone: false)
        try timeline.finish()
        checkTrue(gaps >= 2)
        let first = try unwrap(mic.firstIndex(of: 0.25)), resumed = try unwrap(mic.firstIndex(of: 0.5))
        checkEqual(resumed - first, 240000)
        checkTrue(mic[(first + 960)..<resumed].allSatisfy { $0 == 0 })
        checkEqual(system[resumed], 0.75)
    }
    func testRecordingStoragePolicy() throws {
        checkTrue(RecordingStorage.reserve(seconds: 7200) > RecordingStorage.reserve(seconds: 3600))
        let reserve = RecordingStorage.reserve(seconds: 3600)
        checkTrue(RecordingStorage.mustStop(available: reserve, seconds: 3600))
        checkFalse(RecordingStorage.mustStop(available: reserve + 100_000_000, seconds: 3600))
        checkNotNil(RecordingStorage.warning(available: reserve + 100_000_000, seconds: 3600))
        checkNil(RecordingStorage.warning(available: 10_000_000_000, seconds: 3600))
    }
}
