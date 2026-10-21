import AppKit
import RecordiCore

extension AppDelegate {
    @MainActor func runLibraryCalendarSmoke(model: LibraryModel, window: NSWindow, selected: String) async throws {
        guard let meeting = model.meetings.first(where: { $0.id == selected }), let content = window.contentView else {
            throw RecordiError("Calendar fixture is missing.")
        }
        let savedMeetings = model.meetings
        let savedSize = content.bounds.size
        // SwiftUI creates its accessibility nodes lazily. Enable them only in this
        // isolated fixture so the actual button actions can be exercised.
        NSApp.accessibilitySetValue(true, forAttribute: NSAccessibility.Attribute(rawValue: "AXEnhancedUserInterface"))
        defer {
            model.meetings = savedMeetings
            model.collection = "all"; model.attendee = ""; model.query = ""; model.dateRange = 0
            model.layout = .list; model.selectedID = selected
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
                if let result = find(child, id: id, depth: depth + 1) { return result }
            }
            return nil
        }
        @MainActor func settle() async throws {
            try await Task.sleep(nanoseconds: 300_000_000)
            content.layoutSubtreeIfNeeded()
        }
        @MainActor func calendarScrollView(_ view: NSView) -> NSScrollView? {
            if let scroll = view as? NSScrollView, scroll.bounds.width > content.bounds.width / 2 { return scroll }
            return view.subviews.compactMap { calendarScrollView($0) }.first
        }
        @MainActor func scrollToGrid() async throws {
            guard let scroll = calendarScrollView(content), let document = scroll.documentView else {
                throw RecordiError("Calendar scroll view is missing.")
            }
            let top = document.isFlipped ? 0 : max(0, document.bounds.height - scroll.contentView.bounds.height)
            scroll.contentView.scroll(to: NSPoint(x: 0, y: top))
            scroll.reflectScrolledClipView(scroll.contentView)
            try await settle()
        }
        @MainActor func requireVisible(_ id: String, _ message: String) throws {
            guard let item = find(window, id: id), let frame = item.accessibilityFrame?(),
                  let scroll = calendarScrollView(content) else { throw RecordiError(message + " (Missing view.)") }
            let viewport = window.convertToScreen(scroll.contentView.convert(scroll.contentView.bounds, to: nil))
            let visible = frame.intersection(viewport)
            try require(!visible.isNull && visible.width > 0 && visible.height >= frame.height * 0.9,
                        message + " (Frame: \(frame), viewport: \(viewport).)")
        }
        @MainActor func press(_ id: String) async throws {
            guard let element = find(window, id: id), element.accessibilityPerformPress?() == true else {
                @MainActor func identifiers(_ element: Any, depth: Int = 0) -> [String] {
                    guard depth < 30 else { return [] }
                    let item = element as AnyObject
                    let identifier = item.accessibilityIdentifier?() ?? nil
                    let name = identifier.map { [$0] } ?? []
                    return name + (item.accessibilityChildren?() ?? []).flatMap { identifiers($0, depth: depth + 1) }
                }
                throw RecordiError("Calendar control could not be activated: \(id). Available: \(identifiers(window).prefix(40)).")
            }
            try await settle()
        }
        @MainActor func snapshot(_ suffix: String) throws {
            guard let destination = ProcessInfo.processInfo.environment["RECORDI_LIBRARY_SNAPSHOT"],
                  let bitmap = content.bitmapImageRepForCachingDisplay(in: content.bounds) else { return }
            content.cacheDisplay(in: content.bounds, to: bitmap)
            if let png = bitmap.representation(using: .png, properties: [:]) {
                try png.write(to: URL(fileURLWithPath: destination).deletingPathExtension().appendingPathExtension(suffix + ".png"))
            }
        }
        let calendar = Calendar.current
        func dayID(_ date: Date, prefix: String = "calendar-day-") -> String {
            let day = calendar.dateComponents([.year, .month, .day], from: date)
            return prefix + String(format: "%04d-%02d-%02d", day.year!, day.month!, day.day!)
        }
        model.layout = .calendar
        try await settle()
        try snapshot("calendar")
        try require(calendar.isDate(model.calendarMonth, equalTo: meeting.recordedAt, toGranularity: .month),
                    "Calendar did not open around the selected recording.")
        let month = model.calendarMonth
        try await press("calendar-prev-month")
        try require(model.calendarMonth == calendar.date(byAdding: .month, value: -1, to: month),
                    "Previous month did not navigate the calendar.")
        try await press("calendar-next-month")
        try require(model.calendarMonth == month, "Next month did not return to the original month.")
        try await press("calendar-today")
        try require(calendar.isDateInToday(model.calendarDay), "Today did not select the current date.")
        model.selectCalendarDay(meeting.recordedAt)
        try await settle()
        try await press("calendar-meeting-" + meeting.id)
        try require(model.calendarDetail?.id == selected && model.selectedID == selected,
                    "A calendar meeting did not open its details.")
        try await press("calendar-back")
        try require(model.calendarDetailID == nil && model.calendarMonth == month,
                    "Back to Calendar lost the selected month.")

        model.collection = "fixture-atlas"
        try await settle()
        try require(find(window, id: "calendar-meeting-" + selected) != nil, "Project filtering hid its own calendar meeting.")
        if let other = savedMeetings.first(where: { $0.projectID == "fixture-beacon" }) {
            try require(find(window, id: "calendar-meeting-" + other.id) == nil, "Project filtering left unrelated calendar meetings visible.")
        }
        model.attendee = "Sam"
        try await settle()
        try require(find(window, id: "calendar-meeting-" + selected) == nil, "The calendar ignored the attendee filter.")
        model.collection = "all"; model.attendee = ""; model.query = "usage limit"
        for _ in 0..<50 {
            if model.matchedIDs == Set([selected]) { break }
            try await Task.sleep(nanoseconds: 30_000_000)
        }
        try await settle()
        try require(model.matchedIDs == Set([selected]) && find(window, id: "calendar-meeting-" + selected) != nil,
                    "Calendar search did not display the matching meeting.")
        model.query = ""
        try await settle()

        // Busy-day previews are bounded, while the agenda retains every recording.
        for index in 1...3 {
            model.meetings.append(LibraryMeeting(id: "calendar-extra-\(index)", title: ["Customer follow-up", "Design check-in", "Launch decisions"][index - 1],
                recordedAt: calendar.date(byAdding: .minute, value: 60 * index, to: meeting.recordedAt)!,
                duration: [Double(25 * 60), Double(75 * 60), nil][index - 1],
                projectID: index == 2 ? "fixture-atlas" : "fixture-beacon", attendees: ["Ben", "Sam"]))
        }
        model.selectCalendarDay(meeting.recordedAt)
        try await settle()
        let days = MeetingCalendarMonth(containing: model.calendarMonth, calendar: calendar).days
        guard let busyIndex = days.firstIndex(where: { calendar.isDate($0, inSameDayAs: meeting.recordedAt) }),
              let busyFrame = find(window, id: dayID(days[busyIndex]))?.accessibilityFrame?() else {
            throw RecordiError("Calendar day geometry is unavailable.")
        }
        for day in days[(busyIndex / 7 * 7)..<(busyIndex / 7 * 7 + 7)] {
            guard let frame = find(window, id: dayID(day))?.accessibilityFrame?() else {
                throw RecordiError("A calendar day is missing from its week.")
            }
            try require(abs(frame.height - busyFrame.height) < 1 && abs(frame.minY - busyFrame.minY) < 1,
                        "Busy and empty calendar days do not align in the same row.")
        }
        for (name, appearance) in [("calendar", NSAppearance.Name.aqua), ("calendar.dark", NSAppearance.Name.darkAqua)] {
            window.appearance = NSAppearance(named: appearance)
            try await settle()
            try snapshot(name)
        }
        window.appearance = NSAppearance(named: .aqua)
        window.setContentSize(NSSize(width: 900, height: 560))
        try await settle()
        try require(content.bounds.width <= 901, "The calendar expanded the minimum library window.")
        try snapshot("calendar.compact")
        window.setContentSize(savedSize)
        model.selectCalendarDay(calendar.date(byAdding: .day, value: -1, to: meeting.recordedAt)!)
        try await settle()
        try await press(dayID(meeting.recordedAt))
        try requireVisible("calendar-agenda-meeting-" + selected, "Clicking a day did not reveal its meeting list.")
        try require(calendar.isDate(model.calendarDay, inSameDayAs: meeting.recordedAt), "Clicking a day selected the wrong date.")
        try await scrollToGrid()
        try await press(dayID(meeting.recordedAt))
        try requireVisible("calendar-agenda-meeting-" + selected, "Clicking the selected day did not reveal its meeting list again.")
        try await scrollToGrid()
        try await press(dayID(meeting.recordedAt, prefix: "calendar-more-"))
        try require(find(window, id: "calendar-agenda-meeting-calendar-extra-3") != nil,
                    "The daily agenda omitted a meeting beyond the grid preview.")
        try requireVisible("calendar-agenda-meeting-" + selected, "The overflow button did not reveal the meeting list.")
        for (id, duration) in [("calendar-extra-1", "25 min"), ("calendar-extra-2", "1 hr 15 min"), ("calendar-extra-3", "Duration unavailable")] {
            let label = find(window, id: "calendar-agenda-meeting-" + id)?.accessibilityLabel?() ?? ""
            try require(label.contains(duration), "The daily meeting list omitted its recording length: \(id), \(label).")
        }
        let chipLabel = find(window, id: "calendar-meeting-calendar-extra-1")?.accessibilityLabel?() ?? ""
        try require(!chipLabel.contains("25 min"), "Recording lengths should appear in the daily list, not the calendar preview.")
        try snapshot("calendar.agenda")
        // A neighboring-month day also changes the grid. Its agenda must win
        // over the month navigation's usual scroll back to the calendar top.
        try await scrollToGrid()
        guard let adjacent = days.first(where: { !calendar.isDate($0, equalTo: month, toGranularity: .month) }) else {
            throw RecordiError("Calendar fixture needs a neighboring-month day.")
        }
        model.meetings.append(LibraryMeeting(id: "calendar-adjacent", title: "Adjacent month recording", recordedAt: adjacent, duration: 40 * 60))
        try await settle()
        try await press(dayID(adjacent))
        try require(calendar.isDate(model.calendarDay, inSameDayAs: adjacent) && calendar.isDate(model.calendarMonth, equalTo: adjacent, toGranularity: .month),
                    "Clicking a neighboring-month day did not select that date and month.")
        try requireVisible("calendar-agenda-meeting-calendar-adjacent", "Clicking a neighboring-month day left its agenda off screen.")
        try snapshot("calendar.adjacent")
    }
}
