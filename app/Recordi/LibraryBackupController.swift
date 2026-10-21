import AppKit
import Combine
import RecordiCore

private final class MetadataCancellation {
    private let lock = NSLock()
    private var value = false
    var cancelled: Bool { lock.lock(); defer { lock.unlock() }; return value }
    func cancel() { lock.lock(); value = true; lock.unlock() }
}

/// The transcript folder is the only sync destination. Its portable metadata is
/// always refreshed locally; a desktop sync app handles any upload separately.
final class LibraryBackupController: ObservableObject {
    let paths: Paths
    var store: LibraryStore?
    var canRestore: () -> Bool = { true }
    var onRestore: (() -> Void)?
    @Published private(set) var busy = false
    @Published private(set) var restoring = false
    @Published private(set) var lastBackup: Date?
    @Published private(set) var status = "Preparing meeting metadata…"
    @Published private(set) var error: String?
    private let queue = DispatchQueue(label: "Recordi.metadata", qos: .utility)
    private var pending: DispatchWorkItem?
    private var cancellation: MetadataCancellation?
    private var changedDuringSave = false
    private var stopped = false
    var debounce: TimeInterval = 0.5
    var folder: String { paths.transcripts.path }

    init(paths: Paths) {
        self.paths = paths
        if let document = try? readJSON(TranscriptMetadataDocument.self, TranscriptMetadata.metadataURL(paths: paths)) {
            lastBackup = document.exportedAt
            status = "Metadata saved with your transcripts."
        }
    }

    func saveNow() {
        guard !stopped, !restoring else { return }
        pending?.cancel(); pending = nil
        if busy { changedDuringSave = true; return }
        beginSave()
    }

    func schedule() {
        guard !stopped, !restoring, store != nil else { return }
        if busy { changedDuringSave = true; return }
        guard pending == nil else { return }
        let work = DispatchWorkItem { [weak self] in self?.pending = nil; self?.beginSave() }
        pending = work
        DispatchQueue.main.asyncAfter(deadline: .now() + debounce, execute: work)
    }

    private func beginSave() {
        guard !stopped, !busy, let store else { return }
        let token = MetadataCancellation()
        cancellation = token; busy = true; error = nil; status = "Saving meeting metadata…"
        queue.async {
            let result = Result { try TranscriptMetadata.export(paths: self.paths, store: store, isCancelled: { token.cancelled }) }
            DispatchQueue.main.async {
                self.busy = false; self.cancellation = nil
                guard !self.stopped else { return }
                switch result {
                case .success(let saved):
                    if fm.fileExists(atPath: TranscriptMetadata.metadataURL(paths: self.paths).path) {
                        self.lastBackup = saved.date; self.status = "Metadata saved with your transcripts."
                    } else {
                        self.lastBackup = nil; self.status = "Metadata will be saved when transcripts are ready."
                    }
                case .failure(let error):
                    self.error = error.localizedDescription; self.status = "Metadata needs attention."
                }
                if self.changedDuringSave {
                    self.changedDuringSave = false; self.schedule()
                }
            }
        }
    }

    func revealFolder() { NSWorkspace.shared.open(paths.transcripts) }

    func chooseRestore() {
        guard !busy, canRestore(), let store else { error = "Wait for recording and processing to finish before restoring."; return }
        do {
            guard try store.meetings().isEmpty, try store.projects().isEmpty else {
                throw RecordiError("Restore is available in a new, empty library. Your current meetings will not be overwritten.")
            }
            let picker = NSOpenPanel()
            picker.title = "Restore Transcripts and Meeting Details"
            picker.message = "Choose the synced transcripts folder containing its Metadata folder. Download the folder from Google Drive first. Older dated Recordi backup folders are also supported."
            picker.prompt = "Select Folder"
            picker.canChooseDirectories = true; picker.canChooseFiles = false; picker.allowsMultipleSelection = false
            guard picker.runModal() == .OK, let folder = picker.url else { return }
            let alert = NSAlert()
            alert.messageText = "Restore this meeting library?"
            alert.informativeText = "Transcripts and saved meeting details will be copied into Recordi. The transcripts folder does not include audio. Automatic AI processing will be turned off."
            alert.addButton(withTitle: "Cancel"); alert.addButton(withTitle: "Restore")
            guard alert.runModal() == .alertSecondButtonReturn else { return }
            restore(folder)
        } catch { self.error = error.localizedDescription }
    }

    func restore(_ folder: URL) {
        guard !busy, !stopped, canRestore(), let store else { return }
        pending?.cancel(); pending = nil; changedDuringSave = false
        busy = true; restoring = true; error = nil; status = "Restoring meeting library…"
        let accessed = folder.startAccessingSecurityScopedResource()
        queue.async {
            let result = Result { () -> Int in
                if fm.fileExists(atPath: folder.appendingPathComponent("manifest.json").path) {
                    return try BackupRestore.restore(snapshot: folder, paths: self.paths, store: store).meetingCount
                }
                return try TranscriptMetadataRestore.restore(folder: folder, paths: self.paths, store: store).meetingCount
            }
            if accessed { folder.stopAccessingSecurityScopedResource() }
            DispatchQueue.main.async {
                self.busy = false; self.restoring = false
                guard !self.stopped else { return }
                switch result {
                case .success(let count): self.status = "Restored \(count) meetings."; self.onRestore?(); self.schedule()
                case .failure(let error): self.error = error.localizedDescription; self.status = "Restore did not complete."
                }
            }
        }
    }

    func shutdown() {
        stopped = true; pending?.cancel(); pending = nil; cancellation?.cancel()
    }

    /// Called after the library's pending edits have drained. A final export keeps
    /// Save-then-Quit from losing the newest organization in the synced folder.
    func finishWork() async {
        let finalStore = stopped ? store : nil
        let finalPaths = paths
        await withCheckedContinuation { continuation in
            queue.async {
                if let finalStore {
                    do { _ = try TranscriptMetadata.export(paths: finalPaths, store: finalStore) }
                    catch { NSLog("Recordi could not update transcript metadata at shutdown: %@", error.localizedDescription) }
                }
                continuation.resume()
            }
        }
    }
}
