import Foundation

/// Calendar days, rather than fixed-length time intervals, keep recordings on
/// their local date across daylight-saving changes and week-start preferences.
public struct MeetingCalendarMonth {
    public let start: Date
    public let days: [Date]
    public let weekdays: [String]

    public init(containing date: Date, calendar: Calendar = .current) {
        let monthStart = calendar.dateInterval(of: .month, for: date)?.start ?? calendar.startOfDay(for: date)
        start = monthStart
        let leading = (calendar.component(.weekday, from: monthStart) - calendar.firstWeekday + 7) % 7
        let monthDays = calendar.range(of: .day, in: .month, for: monthStart)?.count ?? 0
        let cellCount = ((leading + monthDays + 6) / 7) * 7
        days = (0..<cellCount).compactMap { calendar.date(byAdding: .day, value: $0 - leading, to: monthStart) }
            .map { calendar.startOfDay(for: $0) }
        let symbols = calendar.shortStandaloneWeekdaySymbols
        weekdays = (0..<7).map { symbols[($0 + calendar.firstWeekday - 1) % 7] }
    }

    /// Accept the already-filtered library entries. Pinning and list sorting do
    /// not change the chronological order of conversations within a calendar day.
    public static func meetingsByDay(_ meetings: [LibraryMeeting], calendar: Calendar = .current) -> [Date: [LibraryMeeting]] {
        Dictionary(grouping: meetings, by: { calendar.startOfDay(for: $0.recordedAt) })
            .mapValues { entries in
                entries.sorted {
                    if $0.recordedAt != $1.recordedAt { return $0.recordedAt < $1.recordedAt }
                    return $0.id < $1.id
                }
            }
    }
}
