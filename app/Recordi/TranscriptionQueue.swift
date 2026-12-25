import AppKit
import RecordiCore
import UserNotifications
import UniformTypeIdentifiers

extension AppDelegate {
    func refreshJobs() {
        do {
            jobs = try store.jobs()
            refreshLatest()
            var notificationsChanged = false
            var transcriptCompleted = false
            for job in jobs where job.status == "complete" || job.status == "failed" {
                let key = "\(job.status)-\(job.attempts)"
                if notified[job.source.id] != key {
                    let content = UNMutableNotificationContent()
                    content.title = job.status == "complete" ? "Meeting transcript ready" : "Meeting transcription failed"
                    content.body = job.source.basename
                    if job.status == "complete" { content.userInfo = ["path": paths.transcripts.appendingPathComponent(job.source.basename + ".txt").path] }
                    UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: job.source.id + key, content: content, trigger: nil))
                    notified[job.source.id] = key
                    notificationsChanged = true
                    transcriptCompleted = transcriptCompleted || job.status == "complete"
                }
            }
            if notificationsChanged { try atomic(notified, to: paths.state.appendingPathComponent("notified.json")) }
            if transcriptCompleted { libraryModel?.refresh() }
        } catch { runtimeError = error.localizedDescription }
    }
    func refreshLatest() {
        guard !latestRefreshBusy else { return }
        latestRefreshBusy = true
        DispatchQueue.global(qos: .utility).async {
            let transcript = self.store.latest()
            DispatchQueue.main.async {
                self.latest = transcript
                self.latestRefreshBusy = false
            }
        }
    }
    func startWorker() {
        guard worker == nil, jobs.contains(where: { ["pending", "processing"].contains($0.status) }), !quitting, !deletingRecording else { return }
        let process = Process(); process.executableURL = paths.executable; process.arguments = ["--work-one"]
        do {
            let log = paths.logs.appendingPathComponent("Recordi.log")
            if !fm.fileExists(atPath: log.path) { fm.createFile(atPath: log.path, contents: nil) }
            let handle = try FileHandle(forWritingTo: log); try handle.seekToEnd(); workerOutput = handle
            process.standardInput = FileHandle.nullDevice; process.standardOutput = handle; process.standardError = handle
            process.terminationHandler = { [weak self] _ in DispatchQueue.main.async {
                guard let self else { return }; self.worker = nil; try? self.workerOutput?.close(); self.workerOutput = nil
                self.refreshJobs(); self.libraryModel?.refresh(); self.render()
            } }
            try process.run(); worker = process
        } catch { runtimeError = error.localizedDescription }
    }
    func recover() {
        guard !scanBusy, !deletingRecording else { return }
        scanBusy = true
        let idle = capture.running == false && !capture.busy
        scannerQueue.async {
            let result = Result { try self.scanner.scan(paths: self.paths, confirmedIdle: idle) }
            DispatchQueue.main.async {
                self.scanBusy = false
                if case .failure(let error) = result { self.runtimeError = error.localizedDescription }
            }
        }
    }
    @objc func transcribeRecording() {
        guard !importing, !deletingRecording else { return }
        let picker = NSOpenPanel()
        picker.title = "Transcribe Recording"
        picker.message = "Choose an M4A, MP3, FLAC or WAV file. A copy will be kept in Recordi; the transcript will appear in transcripts."
        picker.prompt = "Transcribe"
        picker.canChooseDirectories = false
        picker.allowsMultipleSelection = false
        picker.allowedContentTypes = Source.audioExtensions.sorted().compactMap { UTType(filenameExtension: $0) }
        NSApp.activate(ignoringOtherApps: true)
        guard picker.runModal() == .OK, let url = picker.url, !deletingRecording else { return }
        importing = true; render()
        DispatchQueue.global(qos: .userInitiated).async {
            let accessed = url.startAccessingSecurityScopedResource()
            defer { if accessed { url.stopAccessingSecurityScopedResource() } }
            let result = Result { try self.store.importRecording(url) }
            DispatchQueue.main.async {
                self.importing = false
                switch result {
                case .success(let queued):
                    self.refreshJobs(); self.startWorker()
                    if !queued {
                        let alert = NSAlert()
                        alert.messageText = "Recording already added"
                        alert.informativeText = "This recording is already queued or transcribed. If it previously failed, use Diagnostics → Retry Failed Jobs."
                        alert.runModal()
                    }
                case .failure(let error):
                    let alert = NSAlert()
                    alert.messageText = "Could not import recording"
                    alert.informativeText = error.localizedDescription
                    alert.runModal()
                }
                self.render()
            }
        }
    }
    @objc func retry() { do { try store.retryFailed(); runtimeError = nil; refreshJobs(); startWorker() } catch { runtimeError = error.localizedDescription }; render() }
    @objc func revealLog() {
        let url = jobs.last(where: { $0.status == "failed" }).map { paths.logs.appendingPathComponent($0.source.basename + ".log") } ?? paths.logs
        NSWorkspace.shared.activateFileViewerSelecting([url])
    }
}
