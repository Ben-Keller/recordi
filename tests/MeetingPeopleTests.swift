import Foundation
import RecordiCore

extension CoreTests {
    func testPeopleGroupingAndMeetingCounts() throws {
        let earlier = Date(timeIntervalSince1970: 1_700_000_000)
        let later = earlier.addingTimeInterval(60 * 60)
        let meetings = [
            LibraryMeeting(id: "one", title: "First", recordedAt: earlier, attendees: [" Maya Chen ", "MAYA CHEN", "maya\tchen", "Ben", " \n "]),
            LibraryMeeting(id: "two", title: "Second", recordedAt: later, attendees: ["Maya Chen", "Sam"]),
            LibraryMeeting(id: "three", title: "Unidentified", recordedAt: later, attendees: [], mentionedPeople: ["Leo"])
        ]
        let profiles = MeetingPeople.profiles(in: meetings)
        checkEqual(profiles.map(\.name), ["Ben", "Maya Chen", "Sam"])
        let maya = try unwrap(profiles.first { $0.id == "maya chen" })
        checkEqual(maya.meetingCount, 2)
        checkEqual(maya.latestMeetingAt, later)
        checkEqual(profiles.first { $0.name == "Ben" }?.meetingCount, 1)
        checkFalse(profiles.contains { $0.name == "Leo" })
        checkEqual(MeetingPeople.profiles(in: Array(meetings.reversed())), profiles)
        checkEqual(MeetingPeople.profiles(in: meetings + [meetings[0]]), profiles)
        checkTrue(MeetingPeople.profiles(in: []).isEmpty)
        checkEqual(MeetingPeople.profiles(in: [meetings[0]]).first { $0.id == "maya chen" }?.meetingCount, 1)
    }

    func testPeopleIdentityPreservesDistinctNames() throws {
        checkEqual(MeetingPeople.key("  MAYA\t Chen\n"), "maya chen")
        checkEqual(MeetingPeople.key("Jos\u{0065}\u{0301}"), MeetingPeople.key("José"))
        checkFalse(MeetingPeople.key("José") == MeetingPeople.key("Jose"))
        checkFalse(MeetingPeople.key("Ben") == MeetingPeople.key("Benjamin"))
        checkFalse(MeetingPeople.key("Maya Chen") == MeetingPeople.key("Maya"))
        checkEqual(MeetingPeople.key("  \n\t"), "")
        let profiles = MeetingPeople.profiles(in: [LibraryMeeting(title: "Distinct attendees", attendees: ["José", "Jose", "Ben", "Benjamin"])])
        checkEqual(profiles.count, 4)
    }

    func testPeopleAvatarIdentity() throws {
        checkEqual(MeetingPeople.initials(for: "  maya \n chen "), "MC")
        checkEqual(MeetingPeople.initials(for: "Ben"), "B")
        checkEqual(MeetingPeople.initials(for: "Ana María García"), "AG")
        checkEqual(MeetingPeople.initials(for: "Élodie Åberg"), "ÉÅ")
        checkEqual(MeetingPeople.initials(for: "李 明"), "李明")
        checkEqual(MeetingPeople.initials(for: ""), "?")
        checkEqual(MeetingPeople.colorHex(for: " Maya Chen "), MeetingPeople.colorHex(for: "MAYA\tCHEN"))
        checkEqual(MeetingPeople.colorHex(for: "José"), MeetingPeople.colorHex(for: "Jos\u{0065}\u{0301}"))
        checkEqual(MeetingPeople.colorHex(for: "Ben"), "#7656B0")
        checkTrue(MeetingPeople.colorHex(for: "Maya").hasPrefix("#"))
        checkEqual(MeetingPeople.colorHex(for: "Maya").count, 7)
    }
}
