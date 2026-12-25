import AppKit
import RecordiCore

extension LibraryModel {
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

    func enqueueAutomaticSummaries() {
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

    func processNextSummary() {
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
}
