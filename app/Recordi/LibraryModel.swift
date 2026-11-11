import AppKit
import SwiftUI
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
    private var summaryTask: Task<Void, Never>?
    private var summaryMeetingID: String?
    private var stopped = false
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

    var preferencesURL: URL { paths.support.appendingPathComponent("Library/preferences.json") }
    var selected: LibraryMeeting? { meetings.first { $0.id == selectedID } }
    var calendarDetail: LibraryMeeting? { visible.first { $0.id == calendarDetailID } }
    var peopleDetail: LibraryMeeting? { visible.first { $0.id == peopleDetailID } }
    var selectedProject: LibraryProject? { projects.first { $0.id == collection } }
    var people: [String] { MeetingPeople.profiles(in: meetings).map(\.name) }
    var peopleProfiles: [LibraryPerson] { MeetingPeople.profiles(in: scopedMeetings) }
    var visible: [LibraryMeeting] {
        let key = MeetingPeople.key(attendee)
        return scopedMeetings.filter { meeting in
            key.isEmpty || meeting.attendees.contains { MeetingPeople.key($0) == key }
        }
    }
    // The directory keeps the current project/search/date scope, so choosing a
    // person never hides the other people available in that same scope.
    var scopedMeetings: [LibraryMeeting] {
        let cutoff = dateRange > 0 ? Calendar.current.date(byAdding: .day, value: -dateRange, to: Date()) : nil
        let pinsFirst = collection != "all" && collection != "pinned"
        return meetings.filter { meeting in
            (collection == "all" || (collection == "pinned" ? meeting.isPinned :
                (collection == "unassigned" ? meeting.projectID == nil : meeting.projectID == collection)))
                && (cutoff == nil || meeting.recordedAt >= cutoff!)
                && (matchedIDs == nil || matchedIDs!.contains(meeting.id))
        }.sorted {
            if pinsFirst && $0.isPinned != $1.isPinned { return $0.isPinned }
            if sort == "title" {
                let comparison = $0.title.localizedCaseInsensitiveCompare($1.title)
                if comparison != .orderedSame { return comparison == .orderedAscending }
            } else if $0.recordedAt != $1.recordedAt {
                return sort == "oldest" ? $0.recordedAt < $1.recordedAt : $0.recordedAt > $1.recordedAt
            }
            return $0.id < $1.id
        }
    }
    func project(for meeting: LibraryMeeting) -> LibraryProject? { projects.first { $0.id == meeting.projectID } }

    func selectPerson(_ name: String) {
        attendee = name
        peopleDetailID = nil
        if !visible.contains(where: { $0.id == selectedID }) { selectedID = visible.first?.id }
    }
    func openPeopleMeeting(_ meeting: LibraryMeeting) {
        guard visible.contains(where: { $0.id == meeting.id }), !deletingIDs.contains(meeting.id) else { return }
        selectedID = meeting.id
        peopleDetailID = meeting.id
    }

    func selectCalendarDay(_ date: Date) {
        let calendar = Calendar.current
        calendarDay = calendar.startOfDay(for: date)
        calendarMonth = calendar.dateInterval(of: .month, for: date)?.start ?? calendarDay
        calendarDetailID = nil
    }
    func moveCalendarMonth(_ offset: Int) {
        guard let date = Calendar.current.date(byAdding: .month, value: offset, to: calendarMonth) else { return }
        selectCalendarDay(date)
    }
    func showCalendarToday() { selectCalendarDay(Date()) }
    func openCalendarMeeting(_ meeting: LibraryMeeting) {
        guard visible.contains(where: { $0.id == meeting.id }), !deletingIDs.contains(meeting.id) else { return }
        selectCalendarDay(meeting.recordedAt)
        selectedID = meeting.id
        calendarDetailID = meeting.id
    }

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

    func requestSummaries(_ entries: [LibraryMeeting]) {
        guard preferences.hasAPIKey else { settingsPresented = true; return }
        let eligible = entries.filter {
            !deletingIDs.contains($0.id) && !$0.transcriptText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty &&
            $0.summaryState != "running" && ($0.summaryState != "pending" || $0.summaryAutomatic)
        }
        guard !eligible.isEmpty else { return }
        if eligible.count > 1 {
            let alert = NSAlert()
            alert.messageText = "Organize \(eligible.count) meetings?"
            alert.informativeText = "Their transcript text, meeting details and project descriptions will be sent to OpenAI. API charges apply. Audio is not sent to OpenAI. Your edited details will be kept."
            alert.addButton(withTitle: "Organize Meetings"); alert.addButton(withTitle: "Cancel")
            guard alert.runModal() == .alertFirstButtonReturn else { return }
        }
        mutate { store in for meeting in eligible { try store.requestSummary(id: meeting.id) } }
    }

    private var automaticAdmissionBusy = false
    private func enqueueAutomaticSummaries() {
        guard hasScannedFiles, !backups.restoring, !automaticAdmissionBusy, preferences.automaticSummaries, preferences.hasAPIKey,
              let store else { return }
        // Eligibility follows the transcript, not the recording's date. This includes older
        // imports and audio cataloged before transcription finished. Durable states deduplicate.
        let selected = meetings.filter { !deletingIDs.contains($0.id) && $0.summaryState == "none" && !$0.transcriptText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
        guard !selected.isEmpty else { return }
        automaticAdmissionBusy = true
        disk.async {
            let result = Result { for meeting in selected { try store.requestSummary(id: meeting.id, automatic: true) } }
            DispatchQueue.main.async {
                self.automaticAdmissionBusy = false
                guard !self.stopped else { return }
                if case .failure(let error) = result { self.errorMessage = error.localizedDescription }
                self.refresh(synchronize: false)
            }
        }
    }

    private func processNextSummary() {
        guard !summaryBusy, !stopped, !keyOperationBusy, !keyNeedsAuthorization, !backups.restoring, preferences.hasAPIKey, let store else { return }
        summaryBusy = true
        let model = preferences.model
        summaryTask = Task { @MainActor [weak self] in
            guard let self else { return }
            var pending: LibraryMeeting?
            do {
                let allowAutomatic = self.preferences.automaticSummaries
                pending = try await self.onDisk { try store.nextPendingSummary(allowAutomatic: allowAutomatic) }
                guard let meeting = pending else {
                    self.summaryBusy = false; self.summaryTask = nil
                    self.backups.schedule()
                    return
                }
                self.summaryMeetingID = meeting.id
                self.refresh(synchronize: false)
                let projectList = try await self.onDisk { try store.projects() }
                // Settings can change while disk selection is in flight. Do not begin a
                // previously queued automatic request after the user pauses it or removes the key.
                if !self.preferences.hasAPIKey || (meeting.summaryAutomatic && !self.preferences.automaticSummaries) {
                    let keyRemoved = !self.preferences.hasAPIKey
                    try await self.onDisk {
                        if keyRemoved { try store.recoverInterruptedSummaries() }
                        else { try store.pauseRunningSummary(id: meeting.id) }
                    }
                    self.summaryBusy = false; self.summaryTask = nil; self.summaryMeetingID = nil
                    self.refresh(synchronize: false)
                    return
                }
                let readKey = self.readSummaryKey
                guard let key = try await self.onDisk({ try readKey() }), !key.isEmpty else { throw RecordiError("Add your OpenAI API key in Settings.") }
                try Task.checkCancellation()
                guard !self.stopped, self.preferences.hasAPIKey else { throw CancellationError() }
                let result = try await self.generateSummary(key, model, meeting, projectList)
                try Task.checkCancellation()
                guard !self.stopped else { return }
                try await self.onDisk { try store.applyEnrichment(id: meeting.id, enrichment: result, sourceHash: meeting.transcriptHash) }
            } catch {
                if error is LibraryKeychain.AuthorizationRequired {
                    self.keyNeedsAuthorization = true; self.errorMessage = error.localizedDescription
                }
                if let pending, !self.stopped {
                    try? await self.onDisk { try store.failSummary(id: pending.id, message: error.localizedDescription) }
                }
            }
            guard !self.stopped else { return }
            self.summaryBusy = false; self.summaryTask = nil; self.summaryMeetingID = nil
            self.refresh(synchronize: false)
        }
    }

    func onDisk<T>(_ operation: @escaping () throws -> T) async throws -> T {
        try await withCheckedThrowingContinuation { continuation in
            disk.async { continuation.resume(with: Result { try operation() }) }
        }
    }

    func saveSettings(key: String, automatic: Bool, model: String) async -> Bool {
        guard !keyOperationBusy else { return false }
        keyOperationBusy = true; defer { keyOperationBusy = false }
        guard !backups.restoring else { errorMessage = "Wait for the backup to finish restoring before changing settings."; return false }
        do {
            let cleanKey = key.trimmingCharacters(in: .whitespacesAndNewlines)
            if !cleanKey.isEmpty {
                try await onDisk { try LibraryKeychain.save(cleanKey) }
                keyNeedsAuthorization = false
            }
            var prefs = preferences
            if !cleanKey.isEmpty { prefs.hasAPIKey = true }
            prefs.automaticSummaries = automatic
            prefs.model = model.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "gpt-4.1-mini" : model.trimmingCharacters(in: .whitespacesAndNewlines)
            try atomic(prefs, to: preferencesURL); preferences = prefs
            refresh(synchronize: true)
            return true
        } catch { errorMessage = error.localizedDescription; return false }
    }

    func removeKey() async {
        guard !backups.restoring, !keyOperationBusy else { return }
        keyOperationBusy = true; defer { keyOperationBusy = false }
        summaryTask?.cancel()
        do {
            try await onDisk { try LibraryKeychain.delete() }
            keyNeedsAuthorization = false
            var prefs = preferences; prefs.hasAPIKey = false; prefs.automaticSummaries = false
            try atomic(prefs, to: preferencesURL); preferences = prefs
            summaryTask?.cancel()
        } catch { errorMessage = error.localizedDescription }
    }

    func authorizeSavedKey() async {
        guard !keyOperationBusy, !backups.restoring else { return }
        keyOperationBusy = true
        do {
            try await onDisk { try LibraryKeychain.authorizeSavedKey() }
            keyNeedsAuthorization = false; errorMessage = nil
            if let store {
                try await onDisk {
                    for meeting in try store.meetings() where meeting.summaryState == "failed" {
                        let message = meeting.summaryError ?? ""
                        if message.contains("macOS needs one-time approval") || message.contains("Keychain access was not allowed") || message.contains("Unlock your login Keychain") {
                            try store.requestSummary(id: meeting.id, automatic: meeting.summaryAutomatic)
                        }
                    }
                }
            }
        } catch { errorMessage = error.localizedDescription }
        keyOperationBusy = false
        refresh(synchronize: false)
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
        picker.directoryURL = paths.audio; picker.allowedContentTypes = [.mpeg4Audio, .mp3, .wav, .init(filenameExtension: "flac")!]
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
