import Foundation
import Darwin

public enum UpdateReadiness {
    public enum Result: Equatable {
        case confirmedIdle
        // No readable live app status is available. The caller must confirm no
        // Recordi app is running, then check any legacy Audio Hijack session.
        case needsLegacyCheck
    }

    /// Refuses updates while a recording or transcription is active or uncertain.
    /// Run immediately before asking the app to quit, and again after it exits.
    public static func check(paths: Paths, now: Date = Date()) throws -> Result {
        let cleanupLock: FileLock
        do { cleanupLock = try FileLock(paths.state.appendingPathComponent("cleanup.lock")) }
        catch { throw RecordiError("Recordi is finishing audio cleanup. Wait before updating.") }
        defer { withExtendedLifetime(cleanupLock) {} }
        let workerLock: FileLock
        do { workerLock = try FileLock(paths.state.appendingPathComponent("worker.lock")) }
        catch {
            throw RecordiError("Cannot confirm transcription is idle. Wait for any transcription to finish, then retry the update. (\(error.localizedDescription))")
        }
        defer { withExtendedLifetime(workerLock) {} }

        let file = paths.state.appendingPathComponent("capture-status.json")
        guard fm.fileExists(atPath: file.path) else { return .needsLegacyCheck }
        guard let status = try? readJSON(AppRecordingStatus.self, file), status.pid > 0 else {
            return .needsLegacyCheck
        }
        if kill(status.pid, 0) != 0 {
            // EPERM and other unexpected failures are not evidence that a process exited.
            if errno == ESRCH { return .needsLegacyCheck }
            throw RecordiError("Cannot confirm whether Recordi is running. Check the app before updating.")
        }
        let age = now.timeIntervalSince(status.updated)
        guard age >= -5, age < 10 else {
            throw RecordiError("Recordi’s recording status is stale. Check the app and quit it from its menu before retrying the update.")
        }
        guard status.reply.running == false, status.reply.error == nil else {
            throw RecordiError("Recordi is recording, finishing a recording, or its state is unknown. Stop recording and wait for it to finish before updating.")
        }
        return .confirmedIdle
    }
}
