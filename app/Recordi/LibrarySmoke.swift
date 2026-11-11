import AppKit
import RecordiCore

extension AppDelegate {
    /// Exercise the real native window using only an explicitly isolated fixture home.
    func runLibrarySmoke() {
        Task { @MainActor in
            do {
                guard ProcessInfo.processInfo.environment["RECORDI_SMOKE_TEST"] == "1",
                      paths.home != fm.homeDirectoryForCurrentUser, let model = libraryModel else {
                    throw RecordiError("Library smoke tests require an isolated RECORDI_HOME.")
                }
                model.canScan = { true }
                func require(_ condition: Bool, _ message: String) throws {
                    if !condition { throw RecordiError(message) }
                }
                for artwork in LibraryArtwork.allCases {
                    try require(artwork.image?.isValid == true, "Bundled \(artwork.rawValue) artwork could not be decoded.")
                }
                for _ in 0..<100 {
                    if !model.loading && model.store != nil { break }
                    try await Task.sleep(nanoseconds: 100_000_000)
                }
                guard let store = model.store else { throw RecordiError(model.errorMessage ?? "Library did not load.") }
                try await runAutomaticLibrarySmoke()
                try await runLibraryDeletionSmoke()
                let selected = try await model.onDisk { () -> String in
                    _ = try store.syncFiles()
                    let atlas = LibraryProject(id: "fixture-atlas", name: "Atlas", colorHex: "#33836A", symbol: "leaf.fill", notes: "A calmer way to manage daily work.")
                    let beacon = LibraryProject(id: "fixture-beacon", name: "Beacon", colorHex: "#7656B0", symbol: "bolt.fill", notes: "Launch planning and customer research.")
                    try store.saveProject(atlas); try store.saveProject(beacon)
                    let entries = try store.meetings()
                    guard let first = entries.first(where: { $0.transcriptText.contains("usage limit") }) else { throw RecordiError("Missing transcript fixture.") }
                    for meeting in entries {
                        let isAtlas = meeting.transcriptText.contains("usage limit") || meeting.transcriptText.contains("onboarding")
                        try store.updateDetails(id: meeting.id, title: meeting.title, projectID: isAtlas ? atlas.id : beacon.id,
                            attendees: isAtlas ? ["Ben", "Maya"] : ["Ben", "Sam"], context: "", summary: nil)
                    }
                    try store.requestSummary(id: first.id)
                    _ = try store.nextPendingSummary()
                    try store.applyEnrichment(id: first.id, enrichment: LibraryEnrichment(title: "A simpler pricing plan for launch",
                        summary: "The launch will use one starter plan. The team will validate the usage limit with a small customer group before setting the final price.",
                        projectID: atlas.id, mentionedPeople: ["Leo"],
                        decisions: [LibraryInsight(text: "Launch with one starter plan.", evidence: "Let’s go with a single starter plan.")],
                        actions: [LibraryInsight(text: "Maya to draft the pricing page for Thursday.", evidence: "Maya will draft the pricing page for Thursday.")],
                        description: "One clear plan, ready for launch.", tags: ["pricing", "launch"]),
                        sourceHash: first.transcriptHash)
                    return first.id
                }
                model.refresh(synchronize: true)
                for _ in 0..<100 {
                    if !model.refreshing && model.meetings.count == 4 { break }
                    try await Task.sleep(nanoseconds: 50_000_000)
                }
                try require(model.meetings.count == 4, "Existing recordings/transcripts were not imported once.")
                model.selectedID = selected
                model.query = "usage limit"
                try await Task.sleep(nanoseconds: 400_000_000)
                try require(model.visible.count == 1, "Full-text search did not find a transcript passage.")
                model.query = "missingwordqz"
                try await Task.sleep(nanoseconds: 400_000_000)
                try require(model.visible.isEmpty, "Search returned an unrelated meeting.")
                model.query = ""; model.collection = "fixture-atlas"
                try require(model.visible.count == 2, "Project filter failed.")
                model.attendee = "Sam"
                try require(model.visible.isEmpty, "Attendee filter failed.")
                model.attendee = ""; model.query = ""
                try await runPinnedLibrarySmoke(model: model, selected: selected)
                model.attendee = ""; model.collection = "all"; model.selectedID = selected
                guard let recording = model.selected?.audioPath else { throw RecordiError("Waveform fixture audio is missing.") }
                try await runLibraryAudioWaveformSmoke(source: URL(fileURLWithPath: recording))
                try runLibraryWaveformControlSmoke()
                openLibrary()
                try await Task.sleep(nanoseconds: 600_000_000)
                guard let window = libraryWindow?.window, let view = window.contentView else { throw RecordiError("Library window missing.") }
                try require(window.isVisible, "Library window is not visible.")
                @MainActor func waveformViews(_ view: NSView) -> [LibraryWaveformSlider] {
                    if let waveform = view as? LibraryWaveformSlider { return [waveform] }
                    return view.subviews.flatMap(waveformViews)
                }
                for _ in 0..<100 {
                    if waveformViews(view).contains(where: { !$0.peaks.isEmpty }) { break }
                    try await Task.sleep(nanoseconds: 20_000_000)
                }
                try require(waveformViews(view).contains(where: { !$0.peaks.isEmpty && $0.isEnabled }),
                            "The meeting detail did not render its recording waveform.")
                if let waveform = waveformViews(view).first {
                    let position = waveform.maxValue * 0.35
                    waveform.setPosition(position)
                    try await Task.sleep(nanoseconds: 100_000_000)
                    try require(abs(waveform.doubleValue - position) < 0.001,
                                "Seeking the meeting waveform did not keep the player position.")
                }
                try await runLibraryCursorSmoke(window: window)
                try require(NSApp.mainMenu?.items.contains(where: { $0.submenu?.title == "Edit" }) == true, "Editing shortcuts missing.")
                try require(NSApp.mainMenu?.items.first?.submenu?.items.contains(where: {
                    $0.action == #selector(openSettings) && $0.keyEquivalent == ","
                }) == true, "Settings keyboard shortcut missing.")
                if let destination = ProcessInfo.processInfo.environment["RECORDI_LIBRARY_SNAPSHOT"] {
                    for (name, appearance) in [("", NSAppearance.Name.aqua), ("-dark", NSAppearance.Name.darkAqua)] {
                        window.appearance = NSAppearance(named: appearance)
                        try await Task.sleep(nanoseconds: 250_000_000)
                        view.layoutSubtreeIfNeeded()
                        if let bitmap = view.bitmapImageRepForCachingDisplay(in: view.bounds) {
                            view.cacheDisplay(in: view.bounds, to: bitmap)
                            if let png = bitmap.representation(using: .png, properties: [:]) {
                                let base = URL(fileURLWithPath: destination)
                                try png.write(to: base.deletingPathExtension().appendingPathExtension(name.isEmpty ? "png" : "dark.png"))
                            }
                        }
                    }
                    window.appearance = NSAppearance(named: .aqua)
                    openSettings()
                    try await Task.sleep(nanoseconds: 350_000_000)
                    try require(window.attachedSheet != nil, "Settings did not open from the application menu.")
                    if let settingsView = window.attachedSheet?.contentView,
                       let bitmap = settingsView.bitmapImageRepForCachingDisplay(in: settingsView.bounds) {
                        settingsView.cacheDisplay(in: settingsView.bounds, to: bitmap)
                        if let png = bitmap.representation(using: .png, properties: [:]) {
                            try png.write(to: URL(fileURLWithPath: destination).deletingPathExtension().appendingPathExtension("settings.png"))
                        }
                    }
                    model.settingsSection = "connections"
                    try await Task.sleep(nanoseconds: 250_000_000)
                    if let settingsView = window.attachedSheet?.contentView,
                       let bitmap = settingsView.bitmapImageRepForCachingDisplay(in: settingsView.bounds) {
                        settingsView.cacheDisplay(in: settingsView.bounds, to: bitmap)
                        if let png = bitmap.representation(using: .png, properties: [:]) {
                            try png.write(to: URL(fileURLWithPath: destination).deletingPathExtension().appendingPathExtension("connections.png"))
                        }
                    }
                    model.settingsSection = "intelligence"
                    model.settingsPresented = false
                    try await Task.sleep(nanoseconds: 250_000_000)
                }
                try await runLibraryCalendarSmoke(model: model, window: window, selected: selected)
                try await runLibraryPeopleSmoke(model: model, window: window, selected: selected)
                try await runLibraryBackupSmoke(model: model, window: window)
                try await Task.sleep(nanoseconds: 200_000_000)
                window.performClose(nil)
                try require(!quitting, "Closing the library quit Recordi.")
                openLibrary()
                try require(libraryWindow?.window?.isVisible == true, "Library did not reopen.")
                try await Task.sleep(nanoseconds: 100_000_000)
                for _ in 0..<100 {
                    if waveformViews(view).contains(where: { !$0.peaks.isEmpty && $0.isEnabled }) { break }
                    try await Task.sleep(nanoseconds: 20_000_000)
                }
                try require(waveformViews(view).contains(where: { !$0.peaks.isEmpty && $0.isEnabled }),
                            "Reopening the library left the recording player unavailable.")
                let reload = try LibraryStore(paths: paths)
                try require(try reload.meetings(query: "pricing").contains(where: { $0.id == selected }), "Library persistence failed.")
                try atomic(["success": true, "import": true, "search": true, "projectFilter": true,
                            "attendeeFilter": true, "windowReopen": true, "editMenu": true,
                            "automaticOrganization": true, "settingsMenu": true, "pinning": true,
                            "cursors": true, "deletion": true, "waveforms": true, "calendar": true, "people": true, "backups": true], to: paths.state.appendingPathComponent("library-smoke.json"))
                // Quit immediately after scheduling a save. Termination must drain this write.
                model.mutate { library in
                    Thread.sleep(forTimeInterval: 0.15)
                    guard let meeting = try library.meetings().first(where: { $0.id == selected }) else { throw RecordiError("Saved meeting missing.") }
                    try library.updateDetails(id: selected, title: meeting.title, projectID: meeting.projectID,
                        attendees: meeting.attendees, context: "Saved just before quit.", summary: meeting.summary)
                }
            } catch {
                try? atomic(LibrarySmokeFailure(error: error.localizedDescription), to: paths.state.appendingPathComponent("library-smoke.json"))
            }
            quit()
        }
    }

    @MainActor private func runPinnedLibrarySmoke(model: LibraryModel, selected: String) async throws {
        guard let store = model.store,
              let pricing = model.meetings.first(where: { $0.id == selected }),
              let onboarding = model.meetings.first(where: { $0.transcriptText.contains("onboarding") }),
              let release = model.meetings.first(where: { $0.transcriptText.contains("daily workflow") }),
              let handoff = model.meetings.first(where: { $0.transcriptText.contains("Ownership") }) else {
            throw RecordiError("Pin fixtures are missing.")
        }
        func require(_ condition: Bool, _ message: String) throws {
            if !condition { throw RecordiError(message) }
        }
        func waitUntil(_ predicate: () -> Bool, _ message: String) async throws {
            for _ in 0..<100 {
                if predicate() { return }
                try await Task.sleep(nanoseconds: 30_000_000)
            }
            throw RecordiError(message)
        }
        func toggle(_ meeting: LibraryMeeting, expected: Bool) async throws {
            model.togglePin(meeting)
            try await waitUntil({
                !model.refreshing && model.meetings.first(where: { $0.id == meeting.id })?.isPinned == expected
            }, "Pin toggle did not refresh the library.")
        }
        try await model.onDisk {
            try store.updateDetails(id: onboarding.id, title: "The first five minutes", projectID: onboarding.projectID,
                attendees: onboarding.attendees, context: onboarding.context, summary: onboarding.summary)
        }
        try await toggle(onboarding, expected: true)
        model.collection = "fixture-atlas"
        for sort in ["newest", "oldest", "title"] {
            model.sort = sort
            try require(model.visible.map(\.id) == [onboarding.id, pricing.id], "A project pin did not stay ahead of unpinned meetings when sorting \(sort).")
        }
        model.collection = "all"; model.sort = "newest"
        try require(model.visible.first?.id == pricing.id, "A project pin changed the full library's date order.")
        try await toggle(pricing, expected: true)
        model.collection = "fixture-atlas"
        for (sort, expected) in [("newest", [pricing.id, onboarding.id]), ("oldest", [onboarding.id, pricing.id]), ("title", [pricing.id, onboarding.id])] {
            model.sort = sort
            try require(model.visible.map(\.id) == expected, "Pinned meetings ignored the selected \(sort) order.")
        }
        try await toggle(release, expected: true)
        model.collection = "pinned"; model.sort = "newest"
        try require(Set(model.visible.map(\.id)) == Set([pricing.id, onboarding.id, release.id]), "Pinned view did not combine projects.")
        model.query = "usage limit"
        try await waitUntil({ model.visible.map(\.id) == [pricing.id] }, "Pinned search did not match the transcript.")
        model.attendee = "Sam"
        try require(model.visible.isEmpty, "Pinned search and attendee filters did not intersect.")
        model.query = ""
        try require(model.visible.map(\.id) == [release.id], "Pinned attendee filter included an unrelated meeting.")
        model.attendee = ""
        if let index = model.meetings.firstIndex(where: { $0.id == release.id }) {
            let date = model.meetings[index].recordedAt
            model.meetings[index].recordedAt = .distantPast
            model.dateRange = 1
            try require(!model.visible.contains(where: { $0.id == release.id }), "Pinning bypassed the date filter.")
            model.dateRange = 0
            model.meetings[index].recordedAt = date
        }

        // Unassigned behaves like a project, while its pins also appear in the shared view.
        try await model.onDisk {
            try store.assignProject(id: onboarding.id, projectID: nil)
            try store.assignProject(id: handoff.id, projectID: nil)
        }
        model.refresh(synchronize: false)
        try await waitUntil({ !model.refreshing && model.meetings.first(where: { $0.id == onboarding.id })?.projectID == nil },
                            "Moving a pin to Unassigned did not refresh.")
        model.collection = "unassigned"; model.sort = "oldest"
        try require(model.visible.map(\.id) == [onboarding.id, handoff.id], "Unassigned did not keep its pin first.")
        model.collection = "pinned"
        try require(model.visible.contains(where: { $0.id == onboarding.id }), "An unassigned pin disappeared from Pinned.")
        model.selectedID = pricing.id
        try await toggle(pricing, expected: false)
        try require(!model.visible.contains(where: { $0.id == pricing.id }) && model.selectedID != pricing.id,
                    "Unpinning left an invisible meeting selected in Pinned.")
        try await model.onDisk {
            try store.assignProject(id: onboarding.id, projectID: "fixture-atlas")
            try store.assignProject(id: handoff.id, projectID: "fixture-beacon")
        }
        try await toggle(onboarding, expected: false)
        try await toggle(pricing, expected: true)
        let reopened = try LibraryStore(paths: model.paths)
        try require(Set(try reopened.meetings().filter(\.isPinned).map(\.id)) == Set([pricing.id, release.id]),
                    "Pins did not survive reopening the library.")
        model.collection = "all"; model.sort = "newest"; model.selectedID = selected
    }

    @MainActor private func runAutomaticLibrarySmoke() async throws {
        let isolated = Paths(home: paths.home.appendingPathComponent("automatic-library-fixture"))
        try isolated.create()
        // More than the old daily cap, all dated before today.
        for index in 0..<12 {
            try "Maya: Welcome to our Atlas project meeting number \(index). We agreed to ship the prototype."
                .write(to: isolated.transcripts.appendingPathComponent("20260101 100\(index) Recording.txt"), atomically: true, encoding: .utf8)
        }
        let model = LibraryModel(paths: isolated)
        model.canScan = { false } // A different recording is in progress.
        model.readSummaryKey = { "offline-fixture-key" }
        var requests = 0
        model.generateSummary = { _, _, meeting, _ in
            requests += 1
            try await Task.sleep(nanoseconds: 5_000_000)
            return LibraryEnrichment(title: "Organized " + meeting.title,
                summary: "The team discussed the Atlas prototype.",
                description: "Atlas prototype planning", attendees: ["Maya"], tags: ["prototype", "planning"])
        }
        defer { model.shutdown() }
        func waitUntil(_ predicate: () -> Bool, _ failure: String) async throws {
            for _ in 0..<160 {
                if predicate() { return }
                try await Task.sleep(nanoseconds: 30_000_000)
            }
            throw RecordiError(failure)
        }
        try await waitUntil({ !model.loading && model.meetings.count == 12 }, "Transcript import waited for recording to stop.")
        guard model.preferences.automaticSummaries, requests == 0 else {
            throw RecordiError("Automatic organization must default on but wait for a key.")
        }
        guard await model.saveSettings(key: "", automatic: false, model: "gpt-4.1-mini") else {
            throw RecordiError("Could not save an opt-out before entering a key.")
        }
        let reopened = LibraryModel(paths: isolated)
        try await waitUntil({ !reopened.loading }, "Saved settings did not reopen.")
        guard !reopened.preferences.automaticSummaries else {
            reopened.shutdown()
            throw RecordiError("The automatic organization opt-out was lost on restart.")
        }
        reopened.shutdown()
        await reopened.finishDiskWrites()
        model.preferences.hasAPIKey = true
        guard await model.saveSettings(key: "", automatic: true, model: "gpt-4.1-mini") else {
            throw RecordiError("Could not enable automatic organization.")
        }
        try await waitUntil({ model.meetings.filter { $0.summaryState == "complete" }.count == 12 && !model.summaryBusy },
                            "Existing transcripts were not all organized automatically.")
        guard requests == 12, model.meetings.allSatisfy({ $0.tags == ["prototype", "planning"] && $0.attendees == ["Maya"] }) else {
            throw RecordiError("Automatic metadata fields or request deduplication failed.")
        }
        let renamed = model.meetings[0]
        try fm.moveItem(atPath: renamed.transcriptPath!, toPath: isolated.transcripts.appendingPathComponent("Renamed by me.txt").path)
        model.refresh()
        try await waitUntil({ !model.refreshing }, "Rename refresh did not finish.")
        try await Task.sleep(nanoseconds: 150_000_000)
        guard requests == 12 else { throw RecordiError("Renaming a transcript triggered another AI request.") }

        // An old audio entry gets its transcript only after it has been cataloged.
        guard let store = model.store, let source = try fm.contentsOfDirectory(at: paths.audio, includingPropertiesForKeys: nil).first else {
            throw RecordiError("Missing automatic-queue audio fixture.")
        }
        try fm.copyItem(at: source, to: isolated.audio.appendingPathComponent("20250101 0900 Late transcript.wav"))
        _ = try await model.onDisk { try store.syncFiles() }
        try "Maya: We are finishing the old Atlas project recording.".write(
            to: isolated.transcripts.appendingPathComponent("20250101 0900 Late transcript.txt"), atomically: true, encoding: .utf8)
        model.refresh()
        try await waitUntil({ model.meetings.count == 13 && model.meetings.allSatisfy({ $0.summaryState == "complete" }) && !model.summaryBusy },
                            "An already-cataloged old recording was not organized when its transcript arrived.")
        guard requests == 13 else { throw RecordiError("A newly finished transcript was not processed exactly once.") }

        guard await model.saveSettings(key: "", automatic: false, model: "gpt-4.1-mini") else { throw RecordiError("Could not pause automatic organization.") }
        try "Maya: A paused meeting.".write(to: isolated.transcripts.appendingPathComponent("Paused.txt"), atomically: true, encoding: .utf8)
        model.refresh()
        try await waitUntil({ model.meetings.count == 14 && !model.refreshing }, "Paused transcript was not imported.")
        guard requests == 13 else { throw RecordiError("Automatic organization ignored its Settings switch.") }
        guard let paused = model.meetings.first(where: { $0.summaryState == "none" }) else {
            throw RecordiError("Missing paused transcript.")
        }
        try await model.onDisk { try store.requestSummary(id: paused.id, automatic: true) }
        model.refresh(synchronize: false)
        try await waitUntil({ model.meetings.contains { $0.id == paused.id && $0.summaryState == "pending" } && !model.refreshing },
                            "Paused automatic entry disappeared.")
        model.requestSummaries(model.meetings.filter { $0.id == paused.id })
        try await waitUntil({ model.meetings.allSatisfy { $0.summaryState == "complete" } && !model.summaryBusy },
                            "Organize Now did not run a paused automatic entry.")
        guard requests == 14 else { throw RecordiError("A manual request repeated completed meetings.") }
        try "Maya: A meeting to organize after resuming.".write(to: isolated.transcripts.appendingPathComponent("Resume.txt"), atomically: true, encoding: .utf8)
        guard await model.saveSettings(key: "", automatic: true, model: "gpt-4.1-mini") else { throw RecordiError("Could not resume automatic organization.") }
        try await waitUntil({ model.meetings.count == 15 && model.meetings.allSatisfy({ $0.summaryState == "complete" }) && !model.summaryBusy }, "Resuming automatic organization did not drain the queue.")
        guard requests == 15 else { throw RecordiError("Queue resume repeated a completed request.") }
        // Locked/unauthorized credentials pause admission after one failed read;
        // they never open repeated prompts or consume every queued meeting.
        var keyReads = 0
        model.readSummaryKey = {
            guard !Thread.isMainThread else { throw RecordiError("Credential read ran on the UI thread.") }
            keyReads += 1
            throw LibraryKeychain.AuthorizationRequired()
        }
        let retryIDs = Array(model.meetings.prefix(2).map(\.id))
        try await model.onDisk { for id in retryIDs { try store.requestSummary(id: id) } }
        model.refresh(synchronize: false)
        try await waitUntil({ model.keyNeedsAuthorization && !model.summaryBusy }, "Credential failure did not pause automatic requests.")
        model.refresh(synchronize: false)
        try await waitUntil({ !model.refreshing }, "Credential pause refresh did not finish.")
        guard keyReads == 1, requests == 15 else { throw RecordiError("Credential failure repeatedly attempted access.") }
        model.readSummaryKey = { "offline-fixture-key" }; model.keyNeedsAuthorization = false
        try await model.onDisk { for id in retryIDs { try store.requestSummary(id: id) } }
        model.refresh(synchronize: false)
        try await waitUntil({ model.meetings.allSatisfy { $0.summaryState == "complete" } && !model.summaryBusy }, "Authorized queue did not resume.")
        guard requests == 17 else { throw RecordiError("Credential resume did not process both meetings once.") }
        model.shutdown()
        await model.finishDiskWrites()
    }
}

private struct LibrarySmokeFailure: Encodable {
    let success = false
    let error: String
}
