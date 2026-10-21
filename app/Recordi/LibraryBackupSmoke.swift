import AppKit
import RecordiCore

extension AppDelegate {
    @MainActor func runLibraryBackupSmoke(model: LibraryModel, window: NSWindow) async throws {
        guard let store = model.store else { throw RecordiError("Metadata fixture library is missing.") }
        let controller = model.backups
        let savedGate = controller.canRestore
        let savedPreferences = model.preferences
        model.preferences.hasAPIKey = true; model.preferences.automaticSummaries = false
        controller.canRestore = { false }
        controller.debounce = 0.05
        defer {
            controller.canRestore = savedGate; model.preferences = savedPreferences
            model.settingsPresented = false; model.settingsSection = "intelligence"
        }
        func require(_ value: Bool, _ message: String) throws { if !value { throw RecordiError(message) } }
        @MainActor func wait(_ condition: () -> Bool, _ message: String) async throws {
            for _ in 0..<200 {
                if condition() { return }
                if let error = controller.error { throw RecordiError(error) }
                try await Task.sleep(nanoseconds: 25_000_000)
            }
            throw RecordiError(message)
        }
        let metadata = TranscriptMetadata.metadataURL(paths: paths)
        controller.schedule()
        try await wait({ !controller.busy && controller.lastBackup != nil && fm.fileExists(atPath: metadata.path) },
                       "Metadata was not exported automatically without choosing a backup folder.")
        let firstDate = controller.lastBackup
        guard let meeting = try store.meetings().first else { throw RecordiError("Metadata fixture meeting missing.") }
        try await model.onDisk { try store.togglePin(id: meeting.id) }
        model.refresh(synchronize: false)
        try await wait({ !controller.busy && controller.lastBackup != firstDate },
                       "A library edit did not update metadata while capture/restore was busy.")
        let pinDate = controller.lastBackup
        try await model.onDisk { try store.togglePin(id: meeting.id) }
        model.refresh(synchronize: false)
        try await wait({ !controller.busy && controller.lastBackup != pinDate }, "Unpinning did not update metadata.")
        let document = try readJSON(TranscriptMetadataDocument.self, metadata)
        try require(document.library.meetings.count == model.meetings.count && document.library.meetings.allSatisfy { $0.audioPath == nil && $0.transcriptText.isEmpty },
                    "Metadata duplicated audio or transcript content, or missed meetings.")

        model.settingsSection = "backups"; openSettings()
        try await Task.sleep(nanoseconds: 350_000_000)
        guard let sheet = window.attachedSheet, let content = sheet.contentView else { throw RecordiError("Backup settings did not open.") }
        NSApp.accessibilitySetValue(true, forAttribute: NSAccessibility.Attribute(rawValue: "AXEnhancedUserInterface"))
        @MainActor func find(_ element: Any, id: String, depth: Int = 0) -> AnyObject? {
            guard depth < 30 else { return nil }
            let item = element as AnyObject
            if item.accessibilityIdentifier?() == id { return item }
            for child in item.accessibilityChildren?() ?? [] {
                if let found = find(child, id: id, depth: depth + 1) { return found }
            }
            return nil
        }
        for id in ["backup-show-transcripts", "backup-now", "backup-restore"] {
            try require(find(sheet, id: id) != nil, "Missing simplified backup control: " + id)
        }
        try require(find(sheet, id: "backup-choose-folder") == nil && find(sheet, id: "backup-automatic") == nil,
                    "The separate-folder setup is still shown.")
        guard let save = find(sheet, id: "backup-now"), save.accessibilityPerformPress?() == true else {
            throw RecordiError("Save Now could not be clicked.")
        }
        try await wait({ !controller.busy }, "Save Now did not complete.")
        if let destination = ProcessInfo.processInfo.environment["RECORDI_LIBRARY_SNAPSHOT"] {
            for (suffix, appearance) in [("backups", NSAppearance.Name.aqua), ("backups.dark", NSAppearance.Name.darkAqua)] {
                window.appearance = NSAppearance(named: appearance)
                try await Task.sleep(nanoseconds: 150_000_000)
                content.layoutSubtreeIfNeeded()
                if let bitmap = content.bitmapImageRepForCachingDisplay(in: content.bounds) {
                    content.cacheDisplay(in: content.bounds, to: bitmap)
                    if let png = bitmap.representation(using: .png, properties: [:]) {
                        try png.write(to: URL(fileURLWithPath: destination).deletingPathExtension().appendingPathExtension(suffix + ".png"))
                    }
                }
            }
            window.appearance = NSAppearance(named: .aqua)
        }
        let reopened = LibraryBackupController(paths: paths)
        try require(reopened.folder == paths.transcripts.path && reopened.lastBackup == controller.lastBackup,
                    "The automatic metadata status did not survive reopening.")
        let restoredPaths = Paths(home: paths.home.appendingPathComponent("Restored Mac"))
        try restoredPaths.create()
        let restoredStore = try LibraryStore(paths: restoredPaths)
        let restore = LibraryBackupController(paths: restoredPaths)
        restore.store = restoredStore
        restore.debounce = 0.05
        restore.schedule()
        try await Task.sleep(nanoseconds: 200_000_000)
        try require(!restore.busy && !fm.fileExists(atPath: TranscriptMetadata.metadataURL(paths: restoredPaths).path),
                    "The first empty metadata export blocked restoring into a fresh library.")
        var completed = false
        restore.onRestore = { completed = true }
        restore.restore(paths.transcripts)
        for _ in 0..<200 {
            if !restore.busy { break }
            try await Task.sleep(nanoseconds: 25_000_000)
        }
        try require(completed && restore.error == nil && !restore.restoring, "Folder restore failed: " + (restore.error ?? "no completion"))
        try require(try restoredStore.meetings().count == store.meetings().count, "The restored library is missing meetings.")
        restore.shutdown(); reopened.shutdown()
        await restore.finishWork(); await reopened.finishWork()

        // A folder copied before first launch must restore organization before
        // normal indexing or automatic metadata export can replace it.
        let bootstrapPaths = Paths(home: paths.home.appendingPathComponent("Copied Folder Mac"))
        try bootstrapPaths.create()
        try fm.removeItem(at: bootstrapPaths.transcripts)
        try fm.copyItem(at: paths.transcripts, to: bootstrapPaths.transcripts)
        let bootstrap = LibraryModel(paths: bootstrapPaths)
        for _ in 0..<200 {
            if !bootstrap.loading && !bootstrap.refreshing { break }
            try await Task.sleep(nanoseconds: 25_000_000)
        }
        try require(bootstrap.errorMessage == nil && bootstrap.meetings.count == model.meetings.count,
                    "A copied folder did not restore on launch: " + (bootstrap.errorMessage ?? "missing meetings"))
        try require(Set(bootstrap.meetings.map(\.id)) == Set(model.meetings.map(\.id)) && bootstrap.projects == model.projects,
                    "Startup recovery duplicated meetings or lost projects.")
        try require(!bootstrap.preferences.hasAPIKey && !bootstrap.preferences.automaticSummaries,
                    "Restoring a folder enabled automatic AI without setup.")
        bootstrap.shutdown(); await bootstrap.finishDiskWrites()
        model.settingsPresented = false
        try await Task.sleep(nanoseconds: 200_000_000)
    }
}
