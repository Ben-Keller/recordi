import AppKit
import SwiftUI
import UniformTypeIdentifiers
import AVFoundation
import RecordiCore

struct LibraryPreferences: Codable {
    var hasAPIKey = false
    var automaticSummaries = true
    var automationVersion: Int? = 1
    var model = "gpt-4.1-mini"
}

enum LibraryLayout: String { case list, calendar, people }

/// UI state lives on the main thread; a single utility queue owns library disk work.
final class LibraryModel: ObservableObject {
    let paths: Paths
    let backups: LibraryBackupController
    let disk = DispatchQueue(label: "Recordi.library", qos: .utility)
    private(set) var store: LibraryStore?
    @Published var meetings: [LibraryMeeting] = []
    @Published var projects: [LibraryProject] = []
    @Published var selectedID: String?
    @Published var layout: LibraryLayout = .list {
        didSet {
            guard layout != oldValue else { return }
            calendarDetailID = nil
            peopleDetailID = nil
            if layout == .calendar && !calendarOpened {
                calendarOpened = true
                selectCalendarDay(selected?.recordedAt ?? Date())
            }
        }
    }
    @Published var calendarMonth = Calendar.current.dateInterval(of: .month, for: Date())?.start ?? Date()
    @Published var calendarDay = Calendar.current.startOfDay(for: Date())
    @Published var calendarDetailID: String?
    @Published var peopleDetailID: String?
    @Published var collection = "all"
    @Published var attendee = ""
    @Published var dateRange = 0
    @Published var sort = "newest"
    @Published var query = "" { didSet { search() } }
    @Published var matchedIDs: Set<String>?
    @Published var loading = true
    @Published var refreshing = false
    @Published var hasScannedFiles = false
    @Published var errorMessage: String?
    @Published var notice: String?
    @Published var settingsPresented = false
    @Published var settingsSection = "intelligence"
    @Published var preferences = LibraryPreferences()
    @Published var summaryBusy = false
    @Published var editingProject: LibraryProject?
    @Published var creatingProject = false
    @Published var editingMeeting: LibraryMeeting?
    @Published private(set) var deletingIDs = Set<String>()
    var canScan: () -> Bool = { true }
    var canDeleteRecording: () -> Bool = { true }
    var onTranscribe: (() -> Void)?
    private var searchWork: DispatchWorkItem?
    var summaryTask: Task<Void, Never>?
    var summaryMeetingID: String?
    private(set) var stopped = false
    private var refreshRequested = false
    private var scanRequested = false
    private var calendarOpened = false
    // Injectable so the actual queue can be exercised without a credential or network.
    @Published var keyOperationBusy = false
    @Published var keyNeedsAuthorization = false
    var readSummaryKey: () throws -> String? = LibraryKeychain.read
    var generateSummary: (String, String, LibraryMeeting, [LibraryProject]) async throws -> LibraryEnrichment = { key, model, meeting, projects in
        try await MeetingSummaryClient(apiKey: key, model: model).summarize(meeting: meeting, projects: projects)
    }
    var trashRecordingFile: (URL) throws -> URL = LibraryStore.moveRecordingFileToTrash

    var automaticAdmissionBusy = false
    var preferencesURL: URL { paths.support.appendingPathComponent("Library/preferences.json") }
    init(paths: Paths) {
        self.paths = paths
        backups = LibraryBackupController(paths: paths)
        backups.onRestore = { [weak self] in
            guard let self else { return }
            do { self.preferences = try readJSON(LibraryPreferences.self, self.preferencesURL) }
            catch { self.preferences = LibraryPreferences(); self.preferences.automaticSummaries = false; self.preferences.hasAPIKey = false }
            self.refresh(synchronize: true)
        }
        disk.async {
            let result = Result { () -> (LibraryStore, LibraryPreferences) in
                let library = try LibraryStore(paths: paths)
                // A downloaded transcript folder can carry its organization to a
                // fresh Mac. Import it before scanning or publishing any metadata.
                if fm.fileExists(atPath: TranscriptMetadata.metadataURL(paths: paths).path),
                   try library.meetings().isEmpty, try library.projects().isEmpty {
                    let document = try readJSON(TranscriptMetadataDocument.self, TranscriptMetadata.metadataURL(paths: paths))
                    if !document.library.meetings.isEmpty || !document.library.projects.isEmpty {
                        _ = try TranscriptMetadataRestore.restore(folder: paths.transcripts, paths: paths, store: library, duringStartup: true)
                    }
                }
                try library.recoverInterruptedSummaries()
                let url = paths.support.appendingPathComponent("Library/preferences.json")
                // A damaged settings file must not silently opt a user back into cloud processing.
                var prefs = fm.fileExists(atPath: url.path) ? try readJSON(LibraryPreferences.self, url) : LibraryPreferences()
                // Migrate the preview's no-key default once; subsequent user choices persist.
                if prefs.automationVersion == nil {
                    if !prefs.hasAPIKey { prefs.automaticSummaries = true }
                    prefs.automationVersion = 1
                    try atomic(prefs, to: url)
                }
                return (library, prefs)
            }
            DispatchQueue.main.async {
                guard !self.stopped else { return }
                switch result {
                case .success(let (library, prefs)):
                    self.store = library; self.preferences = prefs
                    self.backups.store = library
                    self.refresh(synchronize: true)
                case .failure(let error): self.loading = false; self.errorMessage = error.localizedDescription
                }
            }
        }
    }

    func refresh(synchronize: Bool = true) {
        guard !stopped, !backups.restoring, let store else { return }
        if refreshing {
            refreshRequested = true
            scanRequested = scanRequested || synchronize
            return
        }
        let scanAudio = canScan()
        refreshing = true
        disk.async {
            let result = Result { () -> ([LibraryMeeting], [LibraryProject]) in
                if synchronize { _ = try store.syncFiles(includeAudio: scanAudio) }
                return (try store.meetings(), try store.projects())
            }
            DispatchQueue.main.async {
                guard !self.stopped else { return }
                self.loading = false; self.refreshing = false
                switch result {
                case .success(let (meetings, projects)):
                    if synchronize { self.hasScannedFiles = true }
                    self.meetings = meetings; self.projects = projects
                    if !self.visible.contains(where: { $0.id == self.selectedID }) {
                        self.selectedID = self.visible.first?.id
                    }
                    self.search()
                    self.enqueueAutomaticSummaries()
                    self.processNextSummary()
                    self.backups.schedule()
                case .failure(let error): self.errorMessage = error.localizedDescription
                }
                if self.refreshRequested {
                    let synchronize = self.scanRequested
                    self.refreshRequested = false; self.scanRequested = false
                    self.refresh(synchronize: synchronize)
                }
            }
        }
    }

    private func search() {
        searchWork?.cancel()
        let value = query.trimmingCharacters(in: .whitespacesAndNewlines)
        if value.isEmpty { matchedIDs = nil; return }
        guard let store else { return }
        let work = DispatchWorkItem { [weak self] in
            let result = Result { Set(try store.meetings(query: value).map(\.id)) }
            DispatchQueue.main.async {
                guard let self, !self.stopped, self.query.trimmingCharacters(in: .whitespacesAndNewlines) == value else { return }
                switch result {
                case .success(let ids): self.matchedIDs = ids
                case .failure(let error): self.errorMessage = error.localizedDescription
                }
            }
        }
        searchWork = work; disk.asyncAfter(deadline: .now() + 0.18, execute: work)
    }

    func mutate(_ operation: @escaping (LibraryStore) throws -> Void, onFailure: (() -> Void)? = nil, completion: (() -> Void)? = nil) {
        guard let store, !stopped, !backups.restoring else { onFailure?(); return }
        disk.async {
            let result = Result { try operation(store) }
            DispatchQueue.main.async {
                guard !self.stopped else { return }
                if case .failure(let error) = result { self.errorMessage = error.localizedDescription; onFailure?() }
                else { completion?() }
                self.refresh(synchronize: false)
            }
        }
    }

    func togglePin(_ meeting: LibraryMeeting) {
        guard !deletingIDs.contains(meeting.id) else { return }
        mutate { try $0.togglePin(id: meeting.id) }
    }

    func deleteRecording(_ meeting: LibraryMeeting) {
        guard let current = meetings.first(where: { $0.id == meeting.id }),
              !deletingIDs.contains(meeting.id), !stopped else { return }
        guard canDeleteRecording() else {
            errorMessage = "Wait for recording, importing, or the library scan to finish, then delete the recording."
            return
        }
        guard makeDeleteRecordingAlert(current).runModal() == .alertSecondButtonReturn else { return }
        performDeleteRecording(current)
    }

    func makeDeleteRecordingAlert(_ meeting: LibraryMeeting) -> NSAlert {
        let files = [("Audio", meeting.audioPath), ("Transcript", meeting.transcriptPath)]
        let existing = files.compactMap { kind, path -> String? in
            guard let path, fm.fileExists(atPath: path) else { return nil }
            return "\(kind): \(URL(fileURLWithPath: path).lastPathComponent)"
        }
        let missing = files.compactMap { kind, path -> String? in
            guard let path, !fm.fileExists(atPath: path) else { return nil }
            return "\(kind): \(URL(fileURLWithPath: path).lastPathComponent) — not at its saved location."
        }
        let hasLinkedFiles = files.contains { $0.1 != nil }
        var details = hasLinkedFiles
            ? ["Recordi will move the linked audio, transcript, and any unprocessed original recording to the Mac’s Trash, including files renamed within Recordi."]
            : ["This conversation has no linked audio or transcript files."]
        if !existing.isEmpty {
            details.append(existing.joined(separator: "\n"))
        }
        if !missing.isEmpty {
            details.append(missing.joined(separator: "\n") + "\nRenamed files will be found; files already missing will be skipped.")
        }
        if hasLinkedFiles { details.append("You can recover moved files from Trash.") }
        details.append("This also removes the conversation, its summary, tags, and other saved details from your library.")
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = "Delete “\(meeting.title)”?"
        alert.informativeText = details.joined(separator: "\n\n")
        let cancel = alert.addButton(withTitle: "Cancel")
        cancel.keyEquivalent = "\r"
        let remove = alert.addButton(withTitle: hasLinkedFiles ? "Move to Trash" : "Delete Conversation")
        remove.keyEquivalent = ""
        remove.hasDestructiveAction = true
        return alert
    }

    /// Called only after confirmation, or with isolated fixtures in native smoke tests.
    func performDeleteRecording(_ meeting: LibraryMeeting) {
        guard !stopped, store != nil, !deletingIDs.contains(meeting.id) else { return }
        guard canDeleteRecording() else {
            errorMessage = "Wait for recording, importing, or the library scan to finish, then delete the recording."
            return
        }
        deletingIDs.insert(meeting.id)
        if editingMeeting?.id == meeting.id { editingMeeting = nil }
        NotificationCenter.default.post(name: .recordiLibraryDeleting, object: meeting.id)
        let trash = trashRecordingFile
        mutate({ try $0.deleteRecording(id: meeting.id, trash: trash) }, onFailure: {
            self.deletingIDs.remove(meeting.id)
            self.refresh(synchronize: true)
        }, completion: {
            if self.summaryMeetingID == meeting.id { self.summaryTask?.cancel() }
            self.deletingIDs.remove(meeting.id)
            self.meetings.removeAll { $0.id == meeting.id }
            self.matchedIDs?.remove(meeting.id)
            if self.selectedID == meeting.id { self.selectedID = self.visible.first?.id }
            self.notice = "Recording deleted."
            self.refresh(synchronize: true)
        })
    }

    func saveDetails(_ meeting: LibraryMeeting, title: String, projectID: String?, attendees: String, context: String, summary: String, description: String = "", tags: String = "", decisions: String = "", actions: String = "", onFailure: @escaping () -> Void, completion: @escaping () -> Void) {
        let names = attendees.components(separatedBy: CharacterSet(charactersIn: ",\n"))
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
        mutate({ store in
            try store.updateDetails(from: meeting, title: title, projectID: projectID,
                attendees: names, context: context, summary: summary.isEmpty ? nil : summary,
                description: description, tags: tags.components(separatedBy: CharacterSet(charactersIn: ",\n"))
                    .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty },
                decisions: decisions.components(separatedBy: .newlines),
                actions: actions.components(separatedBy: .newlines))
        }, onFailure: onFailure, completion: completion)
    }

    func onDisk<T>(_ operation: @escaping () throws -> T) async throws -> T {
        try await withCheckedThrowingContinuation { continuation in
            disk.async { continuation.resume(with: Result { try operation() }) }
        }
    }

    func chooseLogo(projectID: String) -> String? {
        guard let store else { return nil }
        let panel = NSOpenPanel(); panel.title = "Choose Project Logo"
        panel.allowedContentTypes = [.png, .jpeg]; panel.allowsMultipleSelection = false
        guard panel.runModal() == .OK, let url = panel.url else { return nil }
        do {
            let data = try Data(contentsOf: url)
            guard data.count <= 8 * 1024 * 1024, let image = NSImage(data: data), image.isValid else {
                throw RecordiError("Choose a PNG or JPEG image smaller than 8 MB.")
            }
            let filename = projectID + "-" + UUID().uuidString + "." + url.pathExtension.lowercased()
            try data.write(to: store.logoDirectory.appendingPathComponent(filename), options: .atomic)
            return filename
        } catch { errorMessage = error.localizedDescription; return nil }
    }

    func logoURL(_ project: LibraryProject?) -> URL? {
        guard let filename = project?.logoFilename, filename == (filename as NSString).lastPathComponent,
              let store else { return nil }
        return store.logoDirectory.appendingPathComponent(filename)
    }

    func linkAudio(_ meeting: LibraryMeeting) {
        let picker = NSOpenPanel(); picker.title = "Link Existing Recording"
        picker.message = "Choose this meeting’s recording inside Recordi’s recordings folder. Files will not be moved."
        picker.directoryURL = paths.audio; picker.allowedContentTypes = Source.audioExtensions.sorted().compactMap { UTType(filenameExtension: $0) }
        guard picker.runModal() == .OK, let url = picker.url else { return }
        mutate { try $0.linkAudio(meetingID: meeting.id, audioPath: url.path) }
    }

    func shutdown() {
        stopped = true; searchWork?.cancel(); summaryTask?.cancel()
        backups.shutdown()
        // A running summary remains durable and will be returned to pending at the next launch.
    }
    func finishDiskWrites() async {
        await withCheckedContinuation { continuation in disk.async { continuation.resume() } }
        await backups.finishWork()
    }
}
