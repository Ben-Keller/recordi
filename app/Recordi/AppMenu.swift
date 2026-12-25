import AppKit
import RecordiCore
import ServiceManagement

extension AppDelegate {
    var elapsed: String {
        guard let (seconds, date) = elapsedBase else { return "Recording" }
        let s = max(0, Int(seconds + Date().timeIntervalSince(date)))
        return s >= 3600 ? String(format: "%d:%02d:%02d", s / 3600, s / 60 % 60, s % 60) : String(format: "%02d:%02d", s / 60, s % 60)
    }
    var levelDescription: String {
        guard let db = currentLevel else { return "Waiting for audio…" }
        if db <= -60 { return "Quiet (below −60 dBFS)" }
        return String(format: "%.0f dBFS", db) + (db >= -1 ? " • Near clipping" : "")
    }
    func menuWillOpen(_ menu: NSMenu) { render(); handleCapture(.status) }
    func render() {
        guard statusItem != nil else { return }
        let status = AppRecordingStatus(reply: SessionReply(id: "app", running: capture.busy || recoveringNative || native.running,
            runTime: native.started.map { Date().timeIntervalSince($0) }), pid: ProcessInfo.processInfo.processIdentifier, backend: "native")
        try? atomic(status, to: paths.state.appendingPathComponent("capture-status.json"))
        let recording = capture.running == true
        statusItem.length = recording ? NSStatusItem.variableLength : NSStatusItem.squareLength
        let button = statusItem.button!
        button.imagePosition = recording ? .imageLeading : .imageOnly
        button.imageScaling = .scaleProportionallyDown
        button.image = IconArt.menu(recording: recording, needsAttention: capture.error != nil || healthWarning != nil || automaticStopMessage != nil, level: currentLevel)
        button.contentTintColor = healthWarning != nil || capture.error != nil || automaticStopMessage != nil ? .systemOrange : (recording ? .systemRed : nil)
        button.title = recording ? " " + elapsed : ""
        button.toolTip = recording ? "Recordi — recording • " + levelDescription : "Recordi"
        var desired: [NSMenuItem] = []
        func item(_ title: String, _ selector: Selector?, enabled: Bool = true) -> NSMenuItem {
            let item = NSMenuItem(title: title, action: selector, keyEquivalent: ""); item.target = self; item.isEnabled = enabled; desired.append(item); return item
        }
        menu.autoenablesItems = false
        let title = recoveringNative ? "Recovering recordings…" : capture.busy ? (capture.running == nil ? "Checking recorder…" : (!native.running ? "Cleaning up recording…" : "Updating…")) : (recording ? (audioComparisonFolder == nil ? "Stop Recording" : "Stop Audio Quality Test") : "Start Recording")
        _ = item(title, #selector(toggleRecording), enabled: !recoveringNative && !capture.busy && capture.running != nil && !deletingRecording)
        _ = item(importing ? "Importing Recording…" : "Transcribe Recording…", #selector(transcribeRecording), enabled: !importing && !deletingRecording)
        if recording { _ = item("Recording: " + elapsed, nil, enabled: false) }
        _ = item(recording ? "Recorded audio: " + levelDescription : "Audio level: Not recording", nil, enabled: false)
        let count = jobs.filter { ["pending", "processing"].contains($0.status) }.count
        if count > 0 { _ = item("Transcribing: \(count) meeting\(count == 1 ? "" : "s")", nil, enabled: false) }
        if automaticStopMessage != nil { _ = item("Recording stopped — Show Alert", #selector(revealRecordingAlert)) }
        if capture.error != nil { _ = item("Recording needs setup — Diagnostics", #selector(diagnostics)) }
        if healthWarning != nil { _ = item("Recording needs attention — Diagnostics", #selector(diagnostics)) }
        let failed = jobs.filter { $0.status == "failed" }.count
        if failed > 0 { _ = item("\(failed) failed — Diagnostics", #selector(diagnostics)) }
        desired.append(.separator())
        _ = item("Meeting Library…", #selector(openLibrary))
        _ = item("Settings…", #selector(openSettings))
        _ = item("Open Recordi Folder", #selector(openRecordi))
        _ = item("Open Latest Transcript", #selector(openLatest), enabled: latest != nil)
        let silence = item("Stop After 5 Minutes of Silence", #selector(toggleSilenceStop))
        silence.state = autoStopSilence ? .on : .off
        _ = item(checkingUpdates ? "Checking for Updates…" : "Check for Updates…", #selector(downloadUpdates), enabled: !checkingUpdates)
        _ = item("Audio Quality Test…", #selector(startAudioQualityTest), enabled: canStartAudioQualityTest)
        _ = item("Diagnostics", #selector(diagnostics))
        let login = item("Launch at Login", #selector(toggleLogin)); login.state = SMAppService.mainApp.status == .enabled ? .on : .off
        desired.append(.separator()); _ = item("Quit", #selector(quit))
        // Preserve tracked menu items while the timer updates; avoid replacing a row under the pointer.
        if menu.items.count == desired.count && zip(menu.items, desired).allSatisfy({ $0.isSeparatorItem == $1.isSeparatorItem }) {
            for (existing, updated) in zip(menu.items, desired) {
                existing.title = updated.title; existing.action = updated.action; existing.target = self
                existing.isEnabled = updated.isEnabled; existing.state = updated.state
            }
        } else {
            menu.removeAllItems(); desired.forEach { menu.addItem($0) }
        }
        diagnosticsText?.stringValue = diagnosticSummary()
    }
    @objc func openRecordi() { NSWorkspace.shared.open(paths.recordi) }
    @objc func openLibrary() {
        guard let libraryModel else { return }
        if libraryWindow == nil { libraryWindow = MeetingLibraryWindowController(model: libraryModel) }
        libraryWindow?.show()
    }
    @objc func focusLibrarySearch() {
        openLibrary()
        NotificationCenter.default.post(name: .recordiLibrarySearch, object: nil)
    }
    @objc func openSettings() {
        openLibrary()
        libraryModel?.settingsPresented = true
    }
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        openLibrary(); return true
    }
    func installApplicationMenu() {
        let main = NSMenu()
        let appItem = NSMenuItem(); let appMenu = NSMenu()
        let library = NSMenuItem(title: "Meeting Library…", action: #selector(openLibrary), keyEquivalent: "l")
        library.target = self; appMenu.addItem(library)
        let settings = NSMenuItem(title: "Settings…", action: #selector(openSettings), keyEquivalent: ",")
        settings.target = self; appMenu.addItem(settings)
        appMenu.addItem(.separator())
        let quitItem = NSMenuItem(title: "Quit Recordi", action: #selector(quit), keyEquivalent: "q")
        quitItem.target = self; appMenu.addItem(quitItem)
        appItem.submenu = appMenu; main.addItem(appItem)
        let editItem = NSMenuItem(); let editMenu = NSMenu(title: "Edit")
        for (title, selector, key) in [("Undo", "undo:", "z"), ("Cut", "cut:", "x"), ("Copy", "copy:", "c"), ("Paste", "paste:", "v"), ("Select All", "selectAll:", "a")] {
            editMenu.addItem(NSMenuItem(title: title, action: Selector(selector), keyEquivalent: key))
        }
        editMenu.addItem(.separator())
        let search = NSMenuItem(title: "Search Meetings", action: #selector(focusLibrarySearch), keyEquivalent: "f")
        search.target = self; editMenu.addItem(search)
        editItem.submenu = editMenu; main.addItem(editItem)
        let windowItem = NSMenuItem(); let windowMenu = NSMenu(title: "Window")
        windowMenu.addItem(NSMenuItem(title: "Close Window", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w"))
        windowMenu.addItem(NSMenuItem(title: "Minimize", action: #selector(NSWindow.performMiniaturize(_:)), keyEquivalent: "m"))
        windowItem.submenu = windowMenu; main.addItem(windowItem)
        NSApp.windowsMenu = windowMenu; NSApp.mainMenu = main
    }
    @objc func openLatest() { if let latest { NSWorkspace.shared.activateFileViewerSelecting([latest]) } }
    @objc func toggleLogin() {
        do {
            if SMAppService.mainApp.status == .enabled { try SMAppService.mainApp.unregister() }
            else { try SMAppService.mainApp.register(); if SMAppService.mainApp.status == .requiresApproval { SMAppService.openSystemSettingsLoginItems() } }
        } catch { runtimeError = error.localizedDescription; diagnostics() }
        render()
    }
}
