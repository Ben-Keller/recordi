import AppKit
import RecordiCore

extension LibraryModel {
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
            if let cutoff, meeting.recordedAt < cutoff { return false }
            if let matchedIDs, !matchedIDs.contains(meeting.id) { return false }
            switch collection {
            case "all": return true
            case "pinned": return meeting.isPinned
            case "unassigned": return meeting.projectID == nil
            default: return meeting.projectID == collection
            }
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
}
