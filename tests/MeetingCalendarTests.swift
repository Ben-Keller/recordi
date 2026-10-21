import Foundation
import RecordiCore

extension CoreTests {
    private func meetingCalendar(timeZone: String = "UTC", firstWeekday: Int = 2) -> Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.locale = Locale(identifier: "en_US")
        calendar.timeZone = TimeZone(identifier: timeZone)!
        calendar.firstWeekday = firstWeekday
        return calendar
    }

    private func meetingDate(_ year: Int, _ month: Int, _ day: Int, calendar: Calendar) -> Date {
        calendar.date(from: DateComponents(year: year, month: month, day: day))!
    }

    func testCalendarMonthGridAndWeekStart() throws {
        let monday = meetingCalendar()
        let february = MeetingCalendarMonth(containing: meetingDate(2024, 2, 14, calendar: monday), calendar: monday)
        checkEqual(february.start, meetingDate(2024, 2, 1, calendar: monday))
        checkEqual(february.days.count, 35)
        checkEqual(february.days.first, meetingDate(2024, 1, 29, calendar: monday))
        checkEqual(february.days.last, meetingDate(2024, 3, 3, calendar: monday))
        checkEqual(february.weekdays, ["Mon", "Tue", "Wed", "Thu", "Fri", "Sat", "Sun"])
        checkEqual(february.days.filter { monday.isDate($0, equalTo: february.start, toGranularity: .month) }.count, 29)
        checkEqual(Set(february.days).count, february.days.count)

        let sunday = meetingCalendar(firstWeekday: 1)
        let sundayFebruary = MeetingCalendarMonth(containing: february.start, calendar: sunday)
        checkEqual(sundayFebruary.days.first, meetingDate(2024, 1, 28, calendar: sunday))
        checkEqual(sundayFebruary.days.last, meetingDate(2024, 3, 2, calendar: sunday))
        checkEqual(sundayFebruary.weekdays, ["Sun", "Mon", "Tue", "Wed", "Thu", "Fri", "Sat"])

        let fourWeeks = MeetingCalendarMonth(containing: meetingDate(2021, 2, 5, calendar: monday), calendar: monday)
        checkEqual(fourWeeks.days.count, 28)
        let sixWeeks = MeetingCalendarMonth(containing: meetingDate(2026, 3, 5, calendar: monday), calendar: monday)
        checkEqual(sixWeeks.days.count, 42)
        checkEqual(sixWeeks.days.first, meetingDate(2026, 2, 23, calendar: monday))
        checkEqual(sixWeeks.days.last, meetingDate(2026, 4, 5, calendar: monday))

        let december = MeetingCalendarMonth(containing: meetingDate(2026, 12, 31, calendar: monday), calendar: monday)
        let january = MeetingCalendarMonth(containing: monday.date(byAdding: .month, value: 1, to: december.start)!, calendar: monday)
        checkEqual(january.start, meetingDate(2027, 1, 1, calendar: monday))
        checkEqual(december.days.last, meetingDate(2027, 1, 3, calendar: monday))
        checkEqual(january.days.first, meetingDate(2026, 12, 28, calendar: monday))
    }

    func testCalendarLocalDatesAndDaylightSaving() throws {
        let calendar = meetingCalendar(timeZone: "America/Los_Angeles")
        let formatter = ISO8601DateFormatter()
        func at(_ value: String) -> Date { formatter.date(from: value)! }
        let entries = [
            LibraryMeeting(id: "late", title: "After midnight", recordedAt: at("2026-03-08T08:30:00Z"), isPinned: true),
            LibraryMeeting(id: "early", title: "Before midnight", recordedAt: at("2026-03-08T07:30:00Z")),
            LibraryMeeting(id: "after-gap", title: "After clock change", recordedAt: at("2026-03-08T10:30:00Z")),
            LibraryMeeting(id: "before-gap", title: "Before clock change", recordedAt: at("2026-03-08T09:30:00Z")),
            LibraryMeeting(id: "fall-second", title: "Repeated hour later", recordedAt: at("2026-11-01T09:30:00Z")),
            LibraryMeeting(id: "fall-first", title: "Repeated hour earlier", recordedAt: at("2026-11-01T08:30:00Z"))
        ]
        let grouped = MeetingCalendarMonth.meetingsByDay(entries, calendar: calendar)
        checkEqual(grouped[meetingDate(2026, 3, 7, calendar: calendar)]?.map(\.id), ["early"])
        checkEqual(grouped[meetingDate(2026, 3, 8, calendar: calendar)]?.map(\.id), ["late", "before-gap", "after-gap"])
        checkEqual(grouped[meetingDate(2026, 11, 1, calendar: calendar)]?.map(\.id), ["fall-first", "fall-second"])

        let march = MeetingCalendarMonth(containing: meetingDate(2026, 3, 1, calendar: calendar), calendar: calendar)
        let eighth = meetingDate(2026, 3, 8, calendar: calendar)
        let ninth = meetingDate(2026, 3, 9, calendar: calendar)
        checkTrue(march.days.contains(eighth) && march.days.contains(ninth))
        checkEqual(ninth.timeIntervalSince(eighth), 23 * 60 * 60)
        checkTrue(march.days.allSatisfy { calendar.component(.hour, from: $0) == 0 })
        checkEqual(Set(march.days).count, march.days.count)
    }

    func testCalendarGroupingIsChronologicalAndStable() throws {
        let calendar = meetingCalendar()
        let day = meetingDate(2026, 10, 20, calendar: calendar)
        let entries = [
            LibraryMeeting(id: "pinned-late", title: "A title", recordedAt: day.addingTimeInterval(12 * 3600), isPinned: true),
            LibraryMeeting(id: "b", title: "B title", recordedAt: day.addingTimeInterval(9 * 3600)),
            LibraryMeeting(id: "a", title: "Z title", recordedAt: day.addingTimeInterval(9 * 3600))
        ]
        checkEqual(MeetingCalendarMonth.meetingsByDay(entries, calendar: calendar)[day]?.map(\.id), ["a", "b", "pinned-late"])
        checkEqual(MeetingCalendarMonth.meetingsByDay(Array(entries.prefix(1)), calendar: calendar)[day]?.map(\.id), ["pinned-late"])
        checkTrue(MeetingCalendarMonth.meetingsByDay([], calendar: calendar).isEmpty)
    }
}
