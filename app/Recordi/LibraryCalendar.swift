import SwiftUI
import RecordiCore

struct LibraryCalendarView: View {
    @ObservedObject var model: LibraryModel
    @State private var agendaRequest = 0
    @State private var handledAgendaRequest = 0
    private let calendar = Calendar.current
    private let columns = Array(repeating: GridItem(.flexible(minimum: 0), spacing: 5), count: 7)

    private struct ScrollRequest: Equatable {
        let month: Date
        let agenda: Int
    }

    private var accent: Color {
        model.collection == "pinned" ? .libraryPin : Color.project(model.selectedProject?.colorHex ?? "#BC5039")
    }
    private var artwork: LibraryArtwork {
        model.collection == "all" ? .terrain : (model.collection == "pinned" ? .fold : .project(model.selectedProject))
    }

    var body: some View {
        let month = MeetingCalendarMonth(containing: model.calendarMonth, calendar: calendar)
        let meetings = model.visible
        let grouped = MeetingCalendarMonth.meetingsByDay(meetings, calendar: calendar)
        let monthMeetings = meetings.filter { calendar.isDate($0.recordedAt, equalTo: month.start, toGranularity: .month) }
        VStack(spacing: 0) {
            header(month: month, count: monthMeetings.count)
            Divider()
            ScrollViewReader { proxy in
                ScrollView {
                    VStack(alignment: .leading, spacing: 18) {
                        VStack(spacing: 6) {
                            LazyVGrid(columns: columns, spacing: 0) {
                                ForEach(Array(month.weekdays.enumerated()), id: \.offset) { _, weekday in
                                    Text(weekday).font(.system(size: 10, weight: .semibold))
                                        .foregroundStyle(.secondary).frame(maxWidth: .infinity, alignment: .leading)
                                        .padding(.leading, 8).padding(.vertical, 4)
                                }
                            }.accessibilityHidden(true)
                            LazyVGrid(columns: columns, spacing: 5) {
                                ForEach(month.days, id: \.self) { day in
                                    dayCell(day, month: month.start, meetings: grouped[calendar.startOfDay(for: day)] ?? []) {
                                        model.selectCalendarDay(day)
                                        agendaRequest += 1
                                    }
                                }
                            }
                        }.id("calendar-month-grid")
                        if monthMeetings.isEmpty {
                            HStack(spacing: 8) {
                                Image(systemName: "calendar").foregroundStyle(accent)
                                Text(model.loading ? "Loading meetings…" : "No matching meetings this month.")
                                    .foregroundStyle(.secondary)
                                Spacer(minLength: 0)
                                if let latest = meetings.max(by: { $0.recordedAt < $1.recordedAt }) {
                                    Button("Go to latest meeting") { model.selectCalendarDay(latest.recordedAt) }
                                        .libraryCursor().controlSize(.small)
                                }
                            }.font(.caption).padding(.horizontal, 3)
                        }
                        agenda(grouped[calendar.startOfDay(for: model.calendarDay)] ?? [])
                            .id("calendar-agenda")
                    }.padding(18)
                }.onChange(of: ScrollRequest(month: model.calendarMonth, agenda: agendaRequest)) { _, request in
                    // Handle a day selection and its possible month change together,
                    // so an adjacent-month day still reveals the daily list.
                    let revealAgenda = request.agenda != handledAgendaRequest
                    handledAgendaRequest = request.agenda
                    withAnimation(.easeInOut(duration: 0.18)) {
                        proxy.scrollTo(revealAgenda ? "calendar-agenda" : "calendar-month-grid", anchor: .top)
                    }
                }
            }
        }.background(Color.libraryCanvas).tint(accent)
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("library-calendar")
    }

    private func header(month: MeetingCalendarMonth, count: Int) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 10) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(month.start, format: .dateTime.month(.wide).year())
                        .font(.system(size: 25, weight: .bold, design: .rounded))
                        .accessibilityIdentifier("calendar-month-title")
                    Text(model.selectedProject?.name ?? (model.collection == "unassigned" ? "Unassigned" : (model.collection == "pinned" ? "Pinned conversations" : "Meetings by date")))
                        .font(.caption).foregroundStyle(accent)
                }
                Text("\(count)").font(.caption.bold()).foregroundStyle(accent)
                    .padding(.horizontal, 8).padding(.vertical, 5)
                    .background(accent.opacity(0.12), in: Capsule())
                    .accessibilityLabel("\(count) \(count == 1 ? "meeting" : "meetings") this month")
                Spacer(minLength: 8)
                HStack(spacing: 5) {
                    Button { model.moveCalendarMonth(-1) } label: { Image(systemName: "chevron.left").frame(width: 17, height: 20) }
                        .libraryCursor().help("Previous month").accessibilityLabel("Previous month")
                        .accessibilityIdentifier("calendar-prev-month")
                    Button("Today") { model.showCalendarToday() }.libraryCursor().help("Show today")
                        .accessibilityIdentifier("calendar-today")
                    Button { model.moveCalendarMonth(1) } label: { Image(systemName: "chevron.right").frame(width: 17, height: 20) }
                        .libraryCursor().help("Next month").accessibilityLabel("Next month")
                        .accessibilityIdentifier("calendar-next-month")
                }.controlSize(.small)
            }
            HStack(spacing: 8) {
                LibraryPersonFilter(model: model)
                Menu {
                    Picker("Date", selection: $model.dateRange) {
                        Text("Any date").tag(0)
                        Text("Past week").tag(7)
                        Text("Past month").tag(30)
                        Text("Past 90 days").tag(90)
                    }
                } label: { Label(model.dateRange == 0 ? "Date" : "\(model.dateRange) days", systemImage: "calendar") }
                    .libraryCursor().fixedSize()
                Spacer(minLength: 0)
                Text("Recorded dates").font(.caption).foregroundStyle(.secondary)
            }.controlSize(.small)
        }.padding(18).background(LibraryArtworkBackground(color: accent, artwork: artwork))
    }

    private func dayCell(_ day: Date, month: Date, meetings: [LibraryMeeting], showAgenda: @escaping () -> Void) -> some View {
        let selected = calendar.isDate(day, inSameDayAs: model.calendarDay)
        let today = calendar.isDateInToday(day)
        let inMonth = calendar.isDate(day, equalTo: month, toGranularity: .month)
        return ZStack(alignment: .topLeading) {
            Button(action: showAgenda) {
                RoundedRectangle(cornerRadius: 9)
                    .fill(selected ? accent.opacity(0.09) : Color.libraryCard.opacity(inMonth ? 1 : 0.45))
                    .overlay {
                        RoundedRectangle(cornerRadius: 9)
                            .strokeBorder(selected ? accent.opacity(0.65) : accent.opacity(inMonth ? 0.12 : 0.05), lineWidth: selected ? 1.5 : 1)
                    }
                    .contentShape(RoundedRectangle(cornerRadius: 9))
            }.buttonStyle(.plain).libraryCursor()
                .accessibilityLabel("\(day.formatted(date: .complete, time: .omitted)), \(meetings.count) \(meetings.count == 1 ? "meeting" : "meetings")")
                .accessibilityValue(selected ? "Selected" : (today ? "Today" : ""))
                .accessibilityIdentifier(dayIdentifier(day))
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 2) {
                    Text("\(calendar.component(.day, from: day))")
                        .font(.system(size: 11, weight: selected || today ? .bold : .medium))
                        .foregroundStyle(today ? Color.white : (inMonth ? Color.primary : Color.secondary))
                        .frame(width: 23, height: 23)
                        .background(today ? accent : .clear, in: Circle())
                    Spacer(minLength: 0)
                }.allowsHitTesting(false).accessibilityHidden(true)
                ForEach(Array(meetings.prefix(2))) { meeting in
                    calendarMeeting(meeting)
                }
                if meetings.count > 2 {
                    Button("+\(meetings.count - 2) more", action: showAgenda)
                        .font(.system(size: 10, weight: .medium)).foregroundStyle(accent)
                        .buttonStyle(.plain).libraryCursor().padding(.leading, 3)
                        .help("Show every meeting on this day")
                        .accessibilityIdentifier(dayIdentifier(day).replacingOccurrences(of: "calendar-day-", with: "calendar-more-"))
                }
            }.padding(6)
        }.frame(height: 105)
    }

    private func calendarMeeting(_ meeting: LibraryMeeting) -> some View {
        let project = model.project(for: meeting)
        let color = Color.project(project?.colorHex ?? "#BC5039")
        return Button { model.openCalendarMeeting(meeting) } label: {
            HStack(spacing: 4) {
                RoundedRectangle(cornerRadius: 1).fill(color).frame(width: 2, height: 12)
                Text(meeting.title).font(.system(size: 10, weight: .medium)).lineLimit(1)
                Spacer(minLength: 0)
            }.foregroundStyle(color).padding(.horizontal, 4)
                .frame(maxWidth: .infinity, minHeight: 20, maxHeight: 20, alignment: .leading)
                .background(color.opacity(0.11), in: RoundedRectangle(cornerRadius: 4))
                .contentShape(RoundedRectangle(cornerRadius: 4))
        }.buttonStyle(.plain).libraryCursor()
            .disabled(model.deletingIDs.contains(meeting.id))
            .help("\(meeting.recordedAt.formatted(date: .omitted, time: .shortened)) · \(meeting.title) · \(project?.name ?? "Unassigned")")
            .accessibilityLabel("\(meeting.recordedAt.formatted(date: .omitted, time: .shortened)), \(meeting.title), \(project?.name ?? "Unassigned")")
            .accessibilityIdentifier("calendar-meeting-\(meeting.id)")
    }

    private func agenda(_ meetings: [LibraryMeeting]) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text(model.calendarDay, format: .dateTime.weekday(.wide).month(.abbreviated).day())
                    .font(.system(size: 17, weight: .bold, design: .rounded))
                Spacer()
                Text("\(meetings.count) \(meetings.count == 1 ? "meeting" : "meetings")")
                    .font(.caption).foregroundStyle(.secondary)
            }
            if meetings.isEmpty {
                HStack(spacing: 10) {
                    Image(systemName: "calendar").font(.title3).foregroundStyle(accent)
                    Text("No matching meetings on this day.").font(.subheadline).foregroundStyle(.secondary)
                }.frame(maxWidth: .infinity, alignment: .leading).padding(18)
                    .background(Color.libraryCard, in: RoundedRectangle(cornerRadius: 10))
            } else {
                ForEach(meetings) { meeting in
                    let project = model.project(for: meeting)
                    let color = Color.project(project?.colorHex ?? "#BC5039")
                    let length = recordingLength(meeting.duration)
                    Button { model.openCalendarMeeting(meeting) } label: {
                        HStack(spacing: 12) {
                            Text(meeting.recordedAt, format: .dateTime.hour().minute())
                                .font(.caption).monospacedDigit().foregroundStyle(.secondary).frame(width: 64, alignment: .leading)
                            ProjectBadge(project: project, logo: model.logoURL(project), size: 30)
                            VStack(alignment: .leading, spacing: 3) {
                                Text(meeting.title).font(.system(size: 13, weight: .semibold)).foregroundStyle(.primary).lineLimit(2)
                                HStack(spacing: 5) {
                                    Text(project?.name ?? "Unassigned").foregroundStyle(color)
                                    if !meeting.attendees.isEmpty {
                                        Text("· " + meeting.attendees.joined(separator: ", ")).foregroundStyle(.secondary).lineLimit(1)
                                    }
                                }.font(.caption)
                            }
                            Spacer(minLength: 0)
                            if let length {
                                Label(length, systemImage: "clock")
                                    .font(.caption).monospacedDigit().foregroundStyle(.secondary)
                                    .fixedSize()
                            }
                            if meeting.isPinned { Image(systemName: "pin.fill").foregroundStyle(Color.libraryPin).font(.caption) }
                            Image(systemName: "chevron.right").font(.caption).foregroundStyle(.tertiary)
                        }.padding(12).frame(maxWidth: .infinity, alignment: .leading)
                            .background(Color.libraryCard, in: RoundedRectangle(cornerRadius: 10))
                            .overlay { RoundedRectangle(cornerRadius: 10).strokeBorder(color.opacity(0.15)) }
                            .contentShape(RoundedRectangle(cornerRadius: 10))
                    }.buttonStyle(.plain).libraryCursor().disabled(model.deletingIDs.contains(meeting.id))
                        .accessibilityLabel("\(meeting.recordedAt.formatted(date: .omitted, time: .shortened)), \(meeting.title), \(project?.name ?? "Unassigned"), \(length ?? "Duration unavailable")")
                        .accessibilityIdentifier("calendar-agenda-meeting-\(meeting.id)")
                }
            }
        }.accessibilityElement(children: .contain)
            .accessibilityIdentifier("calendar-agenda")
    }

    private func recordingLength(_ duration: Double?) -> String? {
        guard let duration, duration.isFinite, duration > 0, duration < Double(Int.max) else { return nil }
        let seconds = max(1, Int(duration))
        if seconds < 60 { return "\(seconds) sec" }
        let minutes = seconds / 60
        if minutes < 60 { return "\(minutes) min" }
        let remainder = minutes % 60
        return "\(minutes / 60) hr" + (remainder > 0 ? " \(remainder) min" : "")
    }

    private func dayIdentifier(_ day: Date) -> String {
        let parts = calendar.dateComponents([.year, .month, .day], from: day)
        return String(format: "calendar-day-%04d-%02d-%02d", parts.year ?? 0, parts.month ?? 0, parts.day ?? 0)
    }
}
