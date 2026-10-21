import AppKit
import RecordiCore

extension AppDelegate {
    @MainActor func runLibraryPeopleSmoke(model: LibraryModel, window: NSWindow, selected: String) async throws {
        guard let meeting = model.meetings.first(where: { $0.id == selected }), let content = window.contentView else {
            throw RecordiError("People fixture is missing.")
        }
        let savedMeetings = model.meetings
        let savedSize = content.bounds.size
        NSApp.accessibilitySetValue(true, forAttribute: NSAccessibility.Attribute(rawValue: "AXEnhancedUserInterface"))
        defer {
            model.meetings = savedMeetings
            model.collection = "all"; model.attendee = ""; model.query = ""; model.dateRange = 0
            model.peopleDetailID = nil; model.layout = .list; model.selectedID = selected
            window.setContentSize(savedSize); window.appearance = NSAppearance(named: .aqua)
        }
        func require(_ condition: Bool, _ message: String) throws {
            if !condition { throw RecordiError(message) }
        }
        @MainActor func find(_ element: Any, id: String, depth: Int = 0) -> AnyObject? {
            guard depth < 30 else { return nil }
            let item = element as AnyObject
            if item.accessibilityIdentifier?() == id { return item }
            for child in item.accessibilityChildren?() ?? [] {
                if let found = find(child, id: id, depth: depth + 1) { return found }
            }
            return nil
        }
        @MainActor func settle() async throws {
            try await Task.sleep(nanoseconds: 200_000_000)
            content.layoutSubtreeIfNeeded()
        }
        @MainActor func press(_ id: String) async throws {
            guard let element = find(window, id: id), element.accessibilityPerformPress?() == true else {
                throw RecordiError("People control could not be activated: \(id).")
            }
            try await settle()
        }
        @MainActor func searchPeople(_ value: String) async throws -> String {
            @MainActor func nameSearchField(_ view: NSView) -> NSTextField? {
                if let field = view as? NSTextField, field.isEditable,
                   field.placeholderString == "Find a person…" { return field }
                return view.subviews.compactMap { nameSearchField($0) }.first
            }
            guard let field = nameSearchField(content) else {
                throw RecordiError("The People name-search field is missing.")
            }
            // Use the field editor so AppKit delivers the complete editing
            // lifecycle to SwiftUI, just as it does for user-entered text.
            guard window.makeFirstResponder(field), let editor = field.currentEditor() as? NSTextView else {
                throw RecordiError("The People name-search field could not begin editing.")
            }
            editor.insertText(value, replacementRange: NSRange(location: 0, length: editor.string.utf16.count))
            try await settle()
            let delegate = field.delegate.map { String(describing: type(of: $0)) } ?? "nil"
            let receivesChanges = field.delegate?.responds(to: NSSelectorFromString("controlTextDidChange:")) ?? false
            return "field=\(field.stringValue.debugDescription), editor=\(field.currentEditor()?.string.debugDescription ?? "nil"), delegate=\(delegate), receivesChanges=\(receivesChanges), action=\(field.action.map(NSStringFromSelector) ?? "nil")"
        }
        @MainActor func snapshot(_ suffix: String) throws {
            guard let destination = ProcessInfo.processInfo.environment["RECORDI_LIBRARY_SNAPSHOT"],
                  let bitmap = content.bitmapImageRepForCachingDisplay(in: content.bounds) else { return }
            content.cacheDisplay(in: content.bounds, to: bitmap)
            if let png = bitmap.representation(using: .png, properties: [:]) {
                try png.write(to: URL(fileURLWithPath: destination).deletingPathExtension().appendingPathExtension(suffix + ".png"))
            }
        }
        func mayaCount() -> Int { model.peopleProfiles.first { $0.id == MeetingPeople.key("Maya") }?.meetingCount ?? 0 }

        model.meetings += [
            LibraryMeeting(id: "people-extra-a", title: "Product direction", recordedAt: meeting.recordedAt.addingTimeInterval(-3600),
                duration: 45 * 60, projectID: "fixture-atlas", attendees: ["Maya", " maya ", "Noor Haddad"],
                description: "A clearer plan for the next release."),
            LibraryMeeting(id: "people-extra-b", title: "Customer research", recordedAt: meeting.recordedAt.addingTimeInterval(-172800),
                duration: 30 * 60, projectID: "fixture-beacon", attendees: ["Sam", "Rosa Chen"],
                description: "What we learned from the first customer interviews."),
            LibraryMeeting(id: "people-extra-c", title: "Next quarter priorities", recordedAt: meeting.recordedAt.addingTimeInterval(-259200),
                duration: 65 * 60, attendees: ["Elena Ruiz", "Ben"], description: "Choose the work that matters most.")
        ]
        model.collection = "all"; model.attendee = ""; model.query = ""; model.dateRange = 0
        model.layout = .people
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        try await settle()
        try require(model.peopleProfiles.count == 6 && mayaCount() == 3,
                    "The People directory duplicated an attendee or counted one meeting twice.")
        try require(!model.peopleProfiles.contains(where: { $0.id == MeetingPeople.key("Leo") }),
                    "People mentioned in passing were added as meeting attendees.")
        let searchDetails = try await searchPeople("Maya")
        try snapshot("people.search")
        @MainActor func cardDetails(_ name: String) -> String {
            guard let card = find(window, id: "people-person-" + MeetingPeople.key(name)) else { return "\(name): absent" }
            return "\(name): label=\(card.accessibilityLabel?() ?? "nil"), frame=\(String(describing: card.accessibilityFrame?()))"
        }
        try require(find(window, id: "people-person-" + MeetingPeople.key("Maya")) != nil &&
                    find(window, id: "people-person-" + MeetingPeople.key("Sam")) == nil,
                    "Searching by name did not narrow the People directory. \(searchDetails). \(cardDetails("Maya")). \(cardDetails("Sam")).")
        _ = try await searchPeople("")
        try require(find(window, id: "people-person-" + MeetingPeople.key("Sam")) != nil,
                    "Clearing the name search did not restore the People directory.")
        for (suffix, appearance) in [("people", NSAppearance.Name.aqua), ("people.dark", NSAppearance.Name.darkAqua)] {
            window.appearance = NSAppearance(named: appearance)
            try await settle()
            try snapshot(suffix)
        }
        window.appearance = NSAppearance(named: .aqua)
        window.setContentSize(NSSize(width: 900, height: 560))
        try await settle()
        try require(content.bounds.width <= 901, "The People view expanded the minimum library window.")
        try require(find(window, id: "people-person-" + MeetingPeople.key("Maya")) != nil,
                    "The People directory did not render its person cards.")
        try snapshot("people.compact")
        window.setContentSize(savedSize)
        try await settle()

        try await press("people-person-" + MeetingPeople.key("Maya"))
        let mayaIDs = Set(savedMeetings.filter { $0.attendees.contains("Maya") }.map(\.id) + ["people-extra-a"])
        try require(MeetingPeople.key(model.attendee) == MeetingPeople.key("Maya") && Set(model.visible.map(\.id)) == mayaIDs,
                    "Clicking a person did not show only that person's meetings.")
        try require(find(window, id: "people-meeting-" + selected) != nil && find(window, id: "people-meeting-people-extra-b") == nil,
                    "The selected person's list contains an unrelated conversation.")
        try snapshot("people.person")
        try await press("people-meeting-" + selected)
        try require(model.peopleDetail?.id == selected, "A person's meeting did not open its detail.")
        try await press("people-back")
        try require(model.peopleDetailID == nil && MeetingPeople.key(model.attendee) == MeetingPeople.key("Maya"),
                    "Returning from meeting detail lost the selected person.")

        model.collection = "fixture-atlas"
        try await settle()
        try require(mayaCount() == 3 && model.visible.count == 3 && !model.peopleProfiles.contains(where: { $0.id == "sam" }),
                    "The People directory did not intersect the project filter.")
        model.collection = "pinned"
        try await settle()
        try require(mayaCount() == 1 && model.visible.map(\.id) == [selected],
                    "The People view did not intersect person and pin filters.")
        model.collection = "all"; model.query = "usage limit"
        for _ in 0..<50 {
            if model.matchedIDs == Set([selected]) { break }
            try await Task.sleep(nanoseconds: 20_000_000)
        }
        try await settle()
        try require(mayaCount() == 1 && model.visible.map(\.id) == [selected],
                    "People search did not intersect the selected attendee with matching transcripts.")
        model.query = ""
        let datedMeetings = model.meetings
        for index in model.meetings.indices {
            model.meetings[index].recordedAt = model.meetings[index].id == selected ? Date() : .distantPast
        }
        model.dateRange = 1
        try require(mayaCount() == 1 && model.visible.map(\.id) == [selected],
                    "The People view ignored the date filter.")
        model.dateRange = 0; model.meetings = datedMeetings
        model.attendee = " MAYA "
        try require(Set(model.visible.map(\.id)) == mayaIDs, "Person filtering disagrees with normalized directory names.")
        try await settle()
        try await press("people-all")
        try require(model.attendee.isEmpty && find(window, id: "people-person-" + MeetingPeople.key("Sam")) != nil,
                    "Back to People did not restore the directory.")

        try await press("people-person-" + MeetingPeople.key("Maya"))
        model.layout = .calendar
        try await settle()
        try require(Set(model.visible.map(\.id)) == mayaIDs, "Switching to Calendar lost the selected person.")
        try await press("people-filter-clear")
        try require(model.attendee.isEmpty && model.visible.count == 7, "The Calendar person filter could not be cleared.")
        try await press("people-filter-browse")
        try require(model.layout == .people, "Browse People did not open the People view.")
        try await press("people-person-" + MeetingPeople.key("Maya"))
        model.layout = .list
        try await settle()
        try require(Set(model.visible.map(\.id)) == mayaIDs, "Switching to List lost the selected person.")
        try await press("people-filter-clear")
        try require(model.attendee.isEmpty && model.visible.count == 7, "The List person filter could not be cleared.")
    }
}
