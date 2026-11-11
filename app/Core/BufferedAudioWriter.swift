import Foundation

/// Disk stalls must not block the capture/resampling worker. The bounded backlog
/// includes the write currently in flight; a sustained stall still fails safely.
public final class BufferedAudioWriter {
    private let queue = DispatchQueue(label: "Recordi.audio-disk", qos: .userInitiated)
    private let lock = NSLock()
    private var pending = 0
    private var closed = false
    private var failure: Error?
    private let capacity: Int
    private let write: ([Float]) throws -> Void
    private let finish: () throws -> Void
    private let onFailure: (String) -> Void

    public init(capacity: Int = 48000 * 2 * 30, write: @escaping ([Float]) throws -> Void,
                finish: @escaping () throws -> Void, onFailure: @escaping (String) -> Void) {
        self.capacity = capacity; self.write = write; self.finish = finish; self.onFailure = onFailure
    }
    public convenience init(url: URL, onFailure: @escaping (String) -> Void) throws {
        let writer = try RecoverableWAV(url, sampleRate: 48000, channels: 2)
        self.init(write: { try writer.append($0) }, finish: { try writer.close() }, onFailure: onFailure)
    }
    public func append(_ samples: [Float]) throws {
        lock.lock()
        if let failure { lock.unlock(); throw failure }
        guard !closed else { lock.unlock(); throw RecordiError("The recording file is already closing.") }
        guard samples.count <= capacity - pending else {
            lock.unlock()
            throw RecordiError("The disk could not keep up for 30 seconds. Recording stopped; saved audio will be preserved.")
        }
        pending += samples.count
        // Submit while holding the lock so close cannot overtake an accepted append.
        queue.async {
            self.lock.lock(); let failed = self.failure != nil; self.lock.unlock()
            if !failed {
                do { try self.write(samples) }
                catch {
                    self.lock.lock(); self.failure = error; self.lock.unlock()
                    self.onFailure("Could not write recording audio: " + error.localizedDescription)
                }
            }
            self.lock.lock(); self.pending -= samples.count; self.lock.unlock()
        }
        lock.unlock()
    }
    public func close() async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            lock.lock()
            guard !closed else {
                lock.unlock(); continuation.resume(throwing: RecordiError("The recording file is already closing.")); return
            }
            closed = true
            queue.async {
                var closeError: Error?
                do { try self.finish() } catch { closeError = error }
                self.lock.lock(); let error = self.failure ?? closeError; self.lock.unlock()
                if let error { continuation.resume(throwing: error) } else { continuation.resume() }
            }
            lock.unlock()
        }
    }
}
