import SwiftUI
import RecordiCore

struct PersonAvatar: View {
    let name: String
    var size: CGFloat = 44

    var body: some View {
        let color = Color.project(MeetingPeople.colorHex(for: name))
        Text(MeetingPeople.initials(for: name))
            .font(.system(size: size * 0.34, weight: .semibold, design: .rounded))
            .foregroundStyle(.white)
            .frame(width: size, height: size)
            .background(LinearGradient(colors: [color, color.opacity(0.75)],
                startPoint: .topLeading, endPoint: .bottomTrailing), in: Circle())
            .shadow(color: color.opacity(0.15), radius: 4, y: 2)
            .accessibilityHidden(true)
    }
}

/// The old attendee menu becomes a visual entry point into the People view.
/// A selected person remains visible and easy to clear in List and Calendar.
struct LibraryPersonFilter: View {
    @ObservedObject var model: LibraryModel

    var body: some View {
        if model.attendee.isEmpty {
            Button { model.layout = .people } label: {
                Label("Browse People", systemImage: "person.2")
            }.libraryCursor().accessibilityIdentifier("people-filter-browse")
        } else {
            HStack(spacing: 5) {
                Button { model.layout = .people } label: {
                    HStack(spacing: 5) {
                        PersonAvatar(name: model.attendee, size: 20)
                        Text(model.attendee).lineLimit(1)
                    }.contentShape(Rectangle())
                }.buttonStyle(.plain).libraryCursor()
                    .help("Browse meetings with \(model.attendee)")
                    .accessibilityLabel("Meetings with \(model.attendee)")
                    .accessibilityIdentifier("people-filter-browse")
                Button { model.selectPerson("") } label: {
                    Image(systemName: "xmark").font(.system(size: 9, weight: .semibold))
                        .frame(width: 18, height: 20).contentShape(Rectangle())
                }.buttonStyle(.plain).libraryCursor().help("Clear person filter")
                    .accessibilityLabel("Clear person filter")
                    .accessibilityIdentifier("people-filter-clear")
            }.padding(.leading, 4).padding(.trailing, 2).padding(.vertical, 3)
                .background(Color.libraryCard.opacity(0.8), in: Capsule())
                .overlay { Capsule().strokeBorder(Color.project(MeetingPeople.colorHex(for: model.attendee)).opacity(0.22)) }
                .accessibilityElement(children: .contain)
        }
    }
}

struct LibraryPeopleView: View {
    @ObservedObject var model: LibraryModel
    @State private var peopleQuery = ""
    @State private var hoveredPerson: String?
    private let columns = [GridItem(.adaptive(minimum: 220, maximum: 320), spacing: 14)]

    private var accent: Color {
        model.attendee.isEmpty ? Color.project("#277E9D") : Color.project(MeetingPeople.colorHex(for: model.attendee))
    }
    private var scope: String {
        model.selectedProject?.name ?? (model.collection == "pinned" ? "Pinned conversations" :
            (model.collection == "unassigned" ? "Unassigned" : "Across all projects"))
    }
    private var matchingPeople: [LibraryPerson] {
        let query = peopleQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        return query.isEmpty ? model.peopleProfiles : model.peopleProfiles.filter { $0.name.localizedStandardContains(query) }
    }

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()
            if model.attendee.isEmpty {
                directory
            } else {
                meetings
            }
        }.frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Color.libraryCanvas).tint(accent)
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("people-directory")
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 14) {
            if !model.attendee.isEmpty {
                Button { model.selectPerson("") } label: {
                    Label("All People", systemImage: "chevron.left")
                }.buttonStyle(.plain).libraryCursor().font(.caption).foregroundStyle(.secondary)
                    .accessibilityIdentifier("people-all")
            }
            HStack(spacing: 14) {
                if model.attendee.isEmpty {
                    Image(systemName: "person.2.fill")
                        .font(.system(size: 24, weight: .medium)).foregroundStyle(accent)
                        .frame(width: 52, height: 52)
                        .background(accent.opacity(0.12), in: RoundedRectangle(cornerRadius: 16))
                } else {
                    PersonAvatar(name: model.attendee, size: 52)
                }
                VStack(alignment: .leading, spacing: 4) {
                    Text(model.attendee.isEmpty ? "People" : model.attendee)
                        .font(.system(size: 26, weight: .bold, design: .rounded)).lineLimit(2)
                    Text(scope).font(.caption).foregroundStyle(accent)
                }
                Spacer(minLength: 8)
                let count = model.attendee.isEmpty ? model.peopleProfiles.count : model.visible.count
                let noun = model.attendee.isEmpty ? (count == 1 ? "person" : "people") : (count == 1 ? "meeting" : "meetings")
                Text("\(count) \(noun)").font(.caption.weight(.medium)).foregroundStyle(accent)
                    .padding(.horizontal, 10).padding(.vertical, 6)
                    .background(accent.opacity(0.10), in: Capsule()).fixedSize()
            }
            HStack(spacing: 10) {
                if model.attendee.isEmpty {
                    HStack(spacing: 6) {
                        Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                        TextField("Find a person…", text: $peopleQuery).textFieldStyle(.plain)
                            .accessibilityIdentifier("people-search")
                        if !peopleQuery.isEmpty {
                            Button { peopleQuery = "" } label: { Image(systemName: "xmark.circle.fill") }
                                .buttonStyle(.plain).libraryCursor().foregroundStyle(.secondary)
                                .help("Clear name search").accessibilityLabel("Clear name search")
                        }
                    }.padding(8).frame(maxWidth: 300)
                        .background(Color.libraryCard.opacity(0.85), in: RoundedRectangle(cornerRadius: 8))
                }
                Menu {
                    Picker("Date", selection: $model.dateRange) {
                        Text("Any date").tag(0)
                        Text("Past week").tag(7)
                        Text("Past month").tag(30)
                        Text("Past 90 days").tag(90)
                    }
                } label: {
                    Label(model.dateRange == 0 ? "Any date" : "\(model.dateRange) days", systemImage: "calendar")
                }.libraryCursor().fixedSize()
                Spacer(minLength: 0)
                if !model.attendee.isEmpty {
                    Menu {
                        Picker("Sort meetings", selection: $model.sort) {
                            Text("Newest first").tag("newest")
                            Text("Oldest first").tag("oldest")
                            Text("Title A–Z").tag("title")
                        }
                    } label: {
                        Label(model.sort == "title" ? "Title A–Z" : (model.sort == "oldest" ? "Oldest first" : "Newest first"),
                            systemImage: "arrow.up.arrow.down")
                    }.libraryCursor().fixedSize()
                }
            }.controlSize(.small)
        }.padding(22).background(LibraryArtworkBackground(color: accent, artwork: .weave))
    }

    private var directory: some View {
        ScrollView {
            if matchingPeople.isEmpty {
                emptyState(
                    title: model.loading ? "Loading people…" : (peopleQuery.isEmpty && !model.scopedMeetings.isEmpty ? "No people in these meetings yet" : "No matching people"),
                    message: !peopleQuery.isEmpty ? "Try another name." : (model.scopedMeetings.isEmpty
                        ? "Try another project, date or meeting search."
                        : "People appear from your meetings’ attendee names. You can add or edit names in any meeting."))
            } else {
                LazyVGrid(columns: columns, alignment: .leading, spacing: 14) {
                    ForEach(matchingPeople) { person in personCard(person) }
                }.padding(22)
            }
        }
    }

    private func personCard(_ person: LibraryPerson) -> some View {
        let color = Color.project(MeetingPeople.colorHex(for: person.name))
        return Button { model.selectPerson(person.name) } label: {
            VStack(alignment: .leading, spacing: 18) {
                HStack(alignment: .center, spacing: 12) {
                    PersonAvatar(name: person.name, size: 44)
                    VStack(alignment: .leading, spacing: 4) {
                        Text(person.name).font(.system(size: 15, weight: .semibold)).foregroundStyle(.primary).lineLimit(2)
                        Text("\(person.meetingCount) \(person.meetingCount == 1 ? "meeting" : "meetings")")
                            .font(.caption).foregroundStyle(color)
                    }
                    Spacer(minLength: 0)
                }
                HStack(spacing: 5) {
                    Text("Latest").foregroundStyle(.secondary)
                    Text(person.latestMeetingAt, format: .dateTime.month(.abbreviated).day().year()).foregroundStyle(.secondary)
                    Spacer(minLength: 0)
                    Image(systemName: "arrow.up.right").foregroundStyle(color)
                }.font(.caption2)
            }.padding(16).frame(maxWidth: .infinity, minHeight: 100, alignment: .leading)
                .background(Color.libraryCard, in: RoundedRectangle(cornerRadius: 14))
                .overlay { RoundedRectangle(cornerRadius: 14).fill(color.opacity(hoveredPerson == person.id ? 0.06 : 0.015)) }
                .overlay { RoundedRectangle(cornerRadius: 14).strokeBorder(color.opacity(hoveredPerson == person.id ? 0.5 : 0.15)) }
                .contentShape(RoundedRectangle(cornerRadius: 14))
        }.buttonStyle(.plain).libraryCursor()
            .onHover { hoveredPerson = $0 ? person.id : nil }
            .accessibilityLabel("\(person.name), \(person.meetingCount) \(person.meetingCount == 1 ? "meeting" : "meetings"), latest \(person.latestMeetingAt.formatted(date: .abbreviated, time: .omitted))")
            .accessibilityIdentifier("people-person-" + person.id)
    }

    private var meetings: some View {
        ScrollView {
            if model.visible.isEmpty {
                emptyState(title: "No matching meetings with \(model.attendee)",
                    message: "Try another project, date or search, or choose All People to browse someone else.")
            } else {
                LazyVStack(spacing: 10) {
                    ForEach(model.visible) { meeting in meetingRow(meeting) }
                }.padding(22)
            }
        }
    }

    private func meetingRow(_ meeting: LibraryMeeting) -> some View {
        let project = model.project(for: meeting)
        let color = Color.project(project?.colorHex ?? "#BC5039")
        let attendees = MeetingPeople.profiles(in: [meeting]).map(\.name)
        return Button { model.openPeopleMeeting(meeting) } label: {
            HStack(alignment: .top, spacing: 13) {
                ProjectBadge(project: project, logo: model.logoURL(project), size: 36)
                VStack(alignment: .leading, spacing: 6) {
                    HStack(spacing: 8) {
                        Text(meeting.recordedAt, format: .dateTime.month(.abbreviated).day().year().hour().minute())
                        Spacer(minLength: 0)
                        if let duration = durationLabel(meeting.duration) { Label(duration, systemImage: "clock").fixedSize() }
                        if meeting.isPinned { Image(systemName: "pin.fill").foregroundStyle(Color.libraryPin) }
                    }.font(.caption2).foregroundStyle(.secondary)
                    Text(meeting.title).font(.system(size: 15, weight: .semibold)).foregroundStyle(.primary).lineLimit(2)
                    if !meeting.description.isEmpty {
                        Text(meeting.description).font(.caption).foregroundStyle(.secondary).lineLimit(2)
                    }
                    HStack(spacing: 5) {
                        Text(project?.name ?? "Unassigned").foregroundStyle(color)
                        if !attendees.isEmpty {
                            Text("· " + attendees.joined(separator: ", ")).foregroundStyle(.secondary).lineLimit(1)
                        }
                    }.font(.caption)
                }
                Image(systemName: "chevron.right").font(.caption).foregroundStyle(.tertiary).padding(.top, 3)
            }.padding(16).frame(maxWidth: .infinity, alignment: .leading)
                .background(Color.libraryCard, in: RoundedRectangle(cornerRadius: 12))
                .overlay { RoundedRectangle(cornerRadius: 12).strokeBorder(color.opacity(0.16)) }
                .contentShape(RoundedRectangle(cornerRadius: 12))
        }.buttonStyle(.plain).libraryCursor().disabled(model.deletingIDs.contains(meeting.id))
            .accessibilityLabel("\(meeting.title), \(meeting.recordedAt.formatted(date: .abbreviated, time: .shortened)), \(project?.name ?? "Unassigned"), \(durationLabel(meeting.duration) ?? "Duration unavailable")")
            .accessibilityIdentifier("people-meeting-" + meeting.id)
            .contextMenu {
                Button { model.togglePin(meeting) } label: {
                    Label(meeting.isPinned ? "Unpin Conversation" : "Pin Conversation", systemImage: meeting.isPinned ? "pin.slash" : "pin")
                }
                Divider()
                Button(role: .destructive) { model.deleteRecording(meeting) } label: {
                    Label("Delete Recording…", systemImage: "trash")
                }.disabled(model.deletingIDs.contains(meeting.id))
            }
    }

    private func emptyState(title: String, message: String) -> some View {
        VStack(spacing: 12) {
            Image(systemName: "person.2").font(.system(size: 28)).foregroundStyle(accent.opacity(0.7))
            Text(title).font(.headline)
            Text(message).font(.subheadline).foregroundStyle(.secondary)
                .multilineTextAlignment(.center).frame(maxWidth: 360)
        }.frame(maxWidth: .infinity).padding(.horizontal, 24).padding(.vertical, 65)
    }

    private func durationLabel(_ duration: Double?) -> String? {
        guard let duration, duration.isFinite, duration > 0, duration < Double(Int.max) else { return nil }
        let seconds = max(1, Int(duration))
        if seconds < 60 { return "\(seconds) sec" }
        let minutes = seconds / 60
        if minutes < 60 { return "\(minutes) min" }
        return "\(minutes / 60) hr" + (minutes % 60 == 0 ? "" : " \(minutes % 60) min")
    }
}
