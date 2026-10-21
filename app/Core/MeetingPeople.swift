import Foundation

public struct LibraryPerson: Identifiable, Equatable {
    public let id: String
    public let name: String
    public let meetingCount: Int
    public let latestMeetingAt: Date

    public init(id: String, name: String, meetingCount: Int, latestMeetingAt: Date) {
        self.id = id
        self.name = name
        self.meetingCount = meetingCount
        self.latestMeetingAt = latestMeetingAt
    }
}

/// People are derived from the attendees on the current set of meetings.
/// Only casing and whitespace are combined; similar names remain separate.
public enum MeetingPeople {
    private static let identityLocale = Locale(identifier: "en_US_POSIX")
    private static let colors = ["#33836A", "#486DC4", "#7656B0", "#A73D61", "#277E9D", "#A3782C", "#7B843B", "#BC5039"]

    private static func displayName(_ name: String) -> String {
        name.split(whereSeparator: \.isWhitespace).joined(separator: " ").precomposedStringWithCanonicalMapping
    }

    public static func key(_ name: String) -> String {
        displayName(name).lowercased(with: identityLocale).precomposedStringWithCanonicalMapping
    }

    public static func profiles(in meetings: [LibraryMeeting]) -> [LibraryPerson] {
        struct Group {
            var names: Set<String>
            var meetingIDs: Set<String>
            var latest: Date
        }
        var groups: [String: Group] = [:]
        for meeting in meetings {
            for rawName in meeting.attendees {
                let name = displayName(rawName)
                let id = key(name)
                guard !id.isEmpty else { continue }
                if var group = groups[id] {
                    group.names.insert(name)
                    group.meetingIDs.insert(meeting.id)
                    group.latest = max(group.latest, meeting.recordedAt)
                    groups[id] = group
                } else {
                    groups[id] = Group(names: [name], meetingIDs: [meeting.id], latest: meeting.recordedAt)
                }
            }
        }
        return groups.map { id, group in
            // Prefer an existing mixed-case spelling over an all-caps/lowercase
            // variant, with a deterministic tie-break independent of list order.
            let name = group.names.sorted {
                func rank(_ name: String) -> Int {
                    name != name.lowercased(with: identityLocale) && name != name.uppercased(with: identityLocale) ? 0 : 1
                }
                if rank($0) != rank($1) { return rank($0) < rank($1) }
                return $0 < $1
            }.first ?? id
            return LibraryPerson(id: id, name: name, meetingCount: group.meetingIDs.count, latestMeetingAt: group.latest)
        }.sorted {
            let comparison = $0.name.localizedCaseInsensitiveCompare($1.name)
            return comparison == .orderedSame ? $0.id < $1.id : comparison == .orderedAscending
        }
    }

    public static func initials(for name: String) -> String {
        let words = displayName(name).split(separator: " ")
        guard let first = words.first?.first else { return "?" }
        let initials = String(first) + (words.count > 1 ? String(words.last!.first!) : "")
        return initials.uppercased(with: identityLocale)
    }

    public static func colorHex(for name: String) -> String {
        // Swift's Hasher changes between launches; this hash keeps avatars stable.
        let hash = key(name).utf8.reduce(UInt64(14_695_981_039_346_656_037)) {
            ($0 ^ UInt64($1)) &* 1_099_511_628_211
        }
        return colors[Int(hash % UInt64(colors.count))]
    }
}
