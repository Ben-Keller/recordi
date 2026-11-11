import AppKit
import SwiftUI
import UniformTypeIdentifiers
import RecordiCore

final class MeetingLibraryWindowController: NSWindowController, NSWindowDelegate {
    let model: LibraryModel
    init(model: LibraryModel) {
        self.model = model
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1120, height: 740),
            styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: false)
        window.title = "Recordi — Meeting Library"
        window.minSize = NSSize(width: 900, height: 560)
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: LibraryView(model: model))
        super.init(window: window)
        window.delegate = self
        if ProcessInfo.processInfo.environment["RECORDI_SMOKE_TEST"] != "1" {
            window.setFrameAutosaveName("RecordiMeetingLibrary")
        }
        window.center()
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
    func show() {
        showWindow(nil); window?.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        model.refresh()
    }
    func windowWillClose(_ notification: Notification) {
        NotificationCenter.default.post(name: .recordiLibraryClosed, object: nil)
    }
}

extension Notification.Name {
    static let recordiLibraryClosed = Notification.Name("RecordiLibraryClosed")
    static let recordiLibrarySearch = Notification.Name("RecordiLibrarySearch")
    static let recordiLibraryDeleting = Notification.Name("RecordiLibraryDeleting")
}

extension Color {
    static let libraryAccent = Color.project("#BC5039")
    static let libraryPin = Color.project("#AD772D")
    static let libraryCanvas = adaptive(light: 0xFBF8F4, dark: 0x211F24)
    static let librarySidebar = adaptive(light: 0xF3ECE5, dark: 0x29242A)
    static let libraryCard = adaptive(light: 0xFFFFFF, dark: 0x302C33)
    static func adaptive(light: UInt32, dark: UInt32) -> Color {
        Color(nsColor: NSColor(name: nil) { appearance in
            let value = appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? dark : light
            return NSColor(srgbRed: Double((value >> 16) & 255) / 255,
                green: Double((value >> 8) & 255) / 255, blue: Double(value & 255) / 255, alpha: 1)
        })
    }
    static func project(_ hex: String) -> Color {
        let value = UInt64(hex.replacingOccurrences(of: "#", with: ""), radix: 16) ?? 0xB55235
        let red = Double((value >> 16) & 255) / 255
        let green = Double((value >> 8) & 255) / 255
        let blue = Double(value & 255) / 255
        return Color(nsColor: NSColor(name: nil) { appearance in
            let dark = appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            func component(_ value: Double) -> Double { dark ? value * 0.65 + 0.35 : value }
            return NSColor(srgbRed: component(red), green: component(green), blue: component(blue), alpha: 1)
        })
    }
}

struct ProjectBadge: View {
    let project: LibraryProject?
    let logo: URL?
    var size: CGFloat = 30
    var body: some View {
        let color = Color.project(project?.colorHex ?? "#BC5039")
        ZStack {
            RoundedRectangle(cornerRadius: size * 0.28)
                .fill(LinearGradient(colors: [color, color.opacity(0.72)], startPoint: .topLeading, endPoint: .bottomTrailing))
            if let logo, let image = NSImage(contentsOf: logo) {
                RoundedRectangle(cornerRadius: size * 0.20).fill(.white).padding(size * 0.08)
                Image(nsImage: image).resizable().scaledToFit().padding(size * 0.14)
            } else {
                Image(systemName: project?.symbol ?? "waveform")
                    .font(.system(size: size * 0.46, weight: .semibold)).foregroundStyle(.white)
            }
        }.frame(width: size, height: size)
        .shadow(color: color.opacity(0.16), radius: 4, y: 2)
        .accessibilityLabel(project?.name ?? "Unassigned")
    }
}

private struct LibraryLogoFocusStyle: ViewModifier {
    @ViewBuilder func body(content: Content) -> some View {
        if #available(macOS 14.0, *) {
            content.focusEffectDisabled()
        } else {
            content
        }
    }
}

struct LibraryView: View {
    @ObservedObject var model: LibraryModel
    @FocusState private var searchFocused: Bool
    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                Button { model.collection = "all" } label: {
                    HStack(spacing: 9) {
                        ProjectBadge(project: nil, logo: nil, size: 30)
                        Text("Recordi").font(.system(size: 20, weight: .bold, design: .rounded)).foregroundStyle(Color.libraryAccent)
                    }
                }.buttonStyle(.plain).modifier(LibraryLogoFocusStyle()).libraryCursor()
                    .help("Show the full meeting library").accessibilityIdentifier("library-home")
                Picker("Library view", selection: $model.layout) {
                    Label("List", systemImage: "list.bullet").tag(LibraryLayout.list)
                    Label("Calendar", systemImage: "calendar").tag(LibraryLayout.calendar)
                    Label("People", systemImage: "person.2").tag(LibraryLayout.people)
                }.pickerStyle(.segmented).labelsHidden().frame(width: 228).libraryCursor()
                    .accessibilityIdentifier("library-view-picker")
                Spacer(minLength: 10)
                HStack(spacing: 6) {
                    Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                    TextField("Search meetings, people, tags…", text: $model.query).textFieldStyle(.plain)
                        .focused($searchFocused).accessibilityIdentifier("library-search")
                    if !model.query.isEmpty { Button { model.query = "" } label: { Image(systemName: "xmark.circle.fill") }.buttonStyle(.plain).libraryCursor().help("Clear search") }
                }.padding(8).frame(minWidth: 180, maxWidth: 390).background(Color.libraryCard, in: RoundedRectangle(cornerRadius: 10))
                Button { model.onTranscribe?() } label: { Label("Import Audio", systemImage: "square.and.arrow.down") }
                    .buttonStyle(.borderedProminent).libraryCursor().tint(Color.libraryAccent)
                    .help("Copy a recording into Recordi and transcribe it")
            }.padding(.horizontal, 18).padding(.vertical, 13).background(Color.librarySidebar)
            Divider()
            HSplitView {
                sidebar.frame(minWidth: 180, idealWidth: 200, maxWidth: 230)
                if model.layout == .calendar {
                    calendarContent.frame(minWidth: 630, maxWidth: .infinity)
                } else if model.layout == .people {
                    peopleContent.frame(minWidth: 630, maxWidth: .infinity)
                } else {
                    meetingList.frame(minWidth: 265, idealWidth: 320, maxWidth: 420)
                    if let selected = model.selected {
                        MeetingDetailView(model: model, meeting: selected).id(selected.id).frame(minWidth: 370, maxWidth: .infinity)
                    } else {
                        VStack(spacing: 12) {
                            ProjectBadge(project: nil, logo: nil, size: 72)
                            Text(model.loading ? "Opening your library…" : "Your conversations, in one place").font(.title3)
                            Text("Choose a conversation to explore its story, people, and next steps.")
                                .foregroundStyle(.secondary).multilineTextAlignment(.center).frame(maxWidth: 300)
                        }.frame(minWidth: 370, maxWidth: .infinity, maxHeight: .infinity)
                    }
                }
            }
            Divider()
            HStack {
                if model.loading || model.refreshing { ProgressView().controlSize(.small) }
                Text(model.loading ? "Importing existing recordings and transcripts…" : "\(model.meetings.count) meetings")
                Spacer()
                if let notice = model.notice { Text(notice).lineLimit(1).help(notice) }
                if model.summaryBusy { Label("Organizing a meeting…", systemImage: "sparkles").foregroundStyle(Color.libraryAccent) }
                Button { model.refresh() } label: { Image(systemName: "arrow.clockwise") }.buttonStyle(.plain).libraryCursor().help("Refresh from recordings and transcripts")
            }.font(.caption).foregroundStyle(.secondary).padding(.horizontal, 16).padding(.vertical, 8)
        }
        .background(Color.libraryCanvas)
        .tint(Color.libraryAccent)
        .onReceive(NotificationCenter.default.publisher(for: .recordiLibrarySearch)) { _ in searchFocused = true }
        .onChange(of: model.collection) { _ in selectVisible() }
        .onChange(of: model.attendee) { _ in selectVisible() }
        .onChange(of: model.dateRange) { _ in selectVisible() }
        .onChange(of: model.matchedIDs) { _ in selectVisible() }
        .sheet(isPresented: $model.settingsPresented) { LibraryAISettings(model: model) }
        .sheet(isPresented: $model.creatingProject) { ProjectEditor(model: model, project: nil) }
        .sheet(item: $model.editingProject) { ProjectEditor(model: model, project: $0) }
        .sheet(item: $model.editingMeeting) { MeetingEditor(model: model, meeting: $0) }
        .alert("Recordi Library", isPresented: Binding(get: { model.errorMessage != nil }, set: { if !$0 { model.errorMessage = nil } })) {
            Button("OK") { model.errorMessage = nil }
        } message: { Text(model.errorMessage ?? "") }
    }
    private func selectVisible() {
        model.calendarDetailID = nil
        model.peopleDetailID = nil
        if !model.visible.contains(where: { $0.id == model.selectedID }) { model.selectedID = model.visible.first?.id }
    }
    private var peopleContent: some View {
        VStack(spacing: 0) {
            if let meeting = model.peopleDetail {
                HStack(spacing: 8) {
                    Button { model.peopleDetailID = nil } label: {
                        Label(model.attendee.isEmpty ? "Back to People" : "Back to \(model.attendee)", systemImage: "chevron.left")
                    }.buttonStyle(.plain).libraryCursor().accessibilityIdentifier("people-back")
                    Spacer()
                }.padding(.horizontal, 24).padding(.vertical, 12).background(Color.librarySidebar)
                Divider()
                MeetingDetailView(model: model, meeting: meeting).id(meeting.id)
            } else {
                LibraryPeopleView(model: model)
            }
        }.frame(maxWidth: .infinity, maxHeight: .infinity)
    }
    private var calendarContent: some View {
        VStack(spacing: 0) {
            if let meeting = model.calendarDetail {
                HStack {
                    Button { model.calendarDetailID = nil } label: {
                        Label("Back to Calendar", systemImage: "chevron.left")
                    }.buttonStyle(.plain).libraryCursor().accessibilityIdentifier("calendar-back")
                    Spacer()
                }.padding(.horizontal, 24).padding(.vertical, 12).background(Color.librarySidebar)
                Divider()
                MeetingDetailView(model: model, meeting: meeting).id(meeting.id)
            } else {
                LibraryCalendarView(model: model)
            }
        }.frame(maxWidth: .infinity, maxHeight: .infinity)
    }
    private var sidebar: some View {
        VStack(alignment: .leading, spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 4) {
                    Button { model.collection = "all" } label: {
                        HStack(spacing: 9) {
                            Image(systemName: "square.grid.2x2.fill").font(.system(size: 15, weight: .semibold))
                                .foregroundStyle(Color.libraryAccent).frame(width: 28, height: 28)
                            Text("All projects").fontWeight(model.collection == "all" ? .semibold : .regular)
                            Spacer(minLength: 1)
                            Text("\(model.meetings.count)").font(.caption).foregroundStyle(.secondary)
                        }.padding(9).contentShape(Rectangle())
                    }.buttonStyle(.plain).libraryCursor()
                    .background(Color.libraryAccent.opacity(model.collection == "all" ? 0.19 : 0.06), in: RoundedRectangle(cornerRadius: 10))
                    .help("Show meetings across all projects, including Unassigned")
                    .accessibilityValue(model.collection == "all" ? "Selected" : "")
                    .accessibilityIdentifier("library-all-projects")
                    Button { model.collection = "pinned" } label: {
                        HStack(spacing: 9) {
                            Image(systemName: "pin.fill").font(.system(size: 15, weight: .semibold))
                                .foregroundStyle(Color.libraryPin).frame(width: 28, height: 28)
                            Text("Pinned").fontWeight(model.collection == "pinned" ? .semibold : .regular)
                            Spacer(minLength: 1)
                            Text("\(model.meetings.filter(\.isPinned).count)").font(.caption).foregroundStyle(.secondary)
                        }.padding(9).contentShape(Rectangle())
                    }.buttonStyle(.plain).libraryCursor()
                    .background(Color.libraryPin.opacity(model.collection == "pinned" ? 0.19 : 0.06), in: RoundedRectangle(cornerRadius: 10))
                    .help("Pinned conversations across every project")
                    .accessibilityIdentifier("library-pinned")
                    HStack {
                        Text("PROJECTS").font(.caption).fontWeight(.semibold).foregroundStyle(.secondary)
                        Spacer()
                        Button { model.creatingProject = true } label: { Image(systemName: "plus") }.buttonStyle(.plain).libraryCursor().help("New project")
                    }.padding(.top, 12).padding(.horizontal, 10).padding(.bottom, 6)
                    ForEach(model.projects) { project in
                        projectRow(project)
                            .contextMenu {
                                Button("Edit Project…") { model.editingProject = project }
                                Button("Delete Project…") { deleteProject(project) }
                            }
                    }
                    projectRow(nil)
                    if model.projects.isEmpty {
                        Text("Projects give related conversations a home. AI can organize them for you, or create one yourself.")
                            .font(.caption).foregroundStyle(.secondary).padding(10)
                        Button("Create Project…") { model.creatingProject = true }.libraryCursor().padding(.horizontal, 10)
                    }
                }.padding(10)
            }
            Divider()
            Button { model.settingsPresented = true } label: { Label("Settings", systemImage: "gearshape").frame(maxWidth: .infinity, alignment: .leading).padding(13) }.buttonStyle(.plain).libraryCursor()
        }.background(Color.librarySidebar)
    }
    private func projectRow(_ project: LibraryProject?) -> some View {
        let id = project?.id ?? "unassigned"
        let color = Color.project(project?.colorHex ?? "#BC5039")
        return Button { model.collection = id } label: {
            HStack(spacing: 9) {
                ProjectBadge(project: project, logo: model.logoURL(project), size: 28)
                Text(project?.name ?? "Unassigned").fontWeight(model.collection == id ? .semibold : .regular).lineLimit(2)
                Spacer(minLength: 1)
                Text("\(model.meetings.filter { $0.projectID == project?.id }.count)").font(.caption).foregroundStyle(.secondary)
            }.padding(9).contentShape(Rectangle())
        }.buttonStyle(.plain).libraryCursor()
        .background(color.opacity(model.collection == id ? 0.19 : 0.06), in: RoundedRectangle(cornerRadius: 10))
    }
    private func deleteProject(_ project: LibraryProject) {
        let alert = NSAlert(); alert.messageText = "Delete \(project.name)?"
        alert.informativeText = "Its meetings and files will be kept and become unassigned."
        alert.addButton(withTitle: "Delete Project"); alert.addButton(withTitle: "Cancel")
        if alert.runModal() == .alertFirstButtonReturn {
            model.mutate({ try $0.deleteProject(id: project.id) }, completion: { if model.collection == project.id { model.collection = "all" } })
        }
    }
    private var meetingList: some View {
        VStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 12) {
                if model.selectedProject != nil || model.collection == "unassigned" {
                    let project = model.selectedProject
                    HStack(alignment: .top, spacing: 10) {
                        ProjectBadge(project: project, logo: model.logoURL(project), size: 46)
                        VStack(alignment: .leading, spacing: 3) {
                            Text(project?.name ?? "Unassigned").font(.system(size: 21, weight: .bold, design: .rounded))
                            if let project, !project.notes.isEmpty { Text(project.notes).font(.caption).foregroundStyle(.secondary).lineLimit(3) }
                        }
                        Spacer(minLength: 0)
                        if let project {
                            Button { model.editingProject = project } label: { Image(systemName: "ellipsis") }.buttonStyle(.plain).libraryCursor().help("Edit project")
                        }
                    }
                } else {
                    HStack {
                        if model.collection == "pinned" {
                            Label("Pinned", systemImage: "pin.fill")
                                .font(.system(size: 23, weight: .bold, design: .rounded))
                                .foregroundStyle(Color.libraryPin)
                        } else {
                            Text("Meetings").font(.system(size: 23, weight: .bold, design: .rounded))
                        }
                        Spacer()
                        Text("\(model.visible.count)").font(.caption.bold()).padding(.horizontal, 9).padding(.vertical, 5).background(collectionColor.opacity(0.12), in: Capsule()).foregroundStyle(collectionColor)
                    }
                    if model.collection == "pinned" {
                        Text("Conversations from every project").font(.caption).foregroundStyle(.secondary)
                    }
                }
                HStack(spacing: 6) {
                    LibraryPersonFilter(model: model)
                    Menu {
                        Picker("Date", selection: $model.dateRange) {
                            Text("Any date").tag(0); Text("Past week").tag(7); Text("Past month").tag(30); Text("Past 90 days").tag(90)
                        }
                    } label: { Label(model.dateRange == 0 ? "Date" : "\(model.dateRange) days", systemImage: "calendar") }.libraryCursor()
                    Spacer(minLength: 0)
                    Menu {
                        Picker("Sort", selection: $model.sort) {
                            Text("Newest first").tag("newest"); Text("Oldest first").tag("oldest"); Text("Title A–Z").tag("title")
                        }
                        Divider()
                        Button("Organize Meetings Without Summaries…") {
                            model.requestSummaries(model.visible.filter { $0.summary == nil })
                        }.disabled(model.loading || model.visible.allSatisfy { $0.summary != nil || $0.transcriptText.isEmpty })
                    } label: { Image(systemName: "line.3.horizontal.decrease") }.menuStyle(.borderlessButton).frame(width: 24).libraryCursor().help("Sort and meeting actions")
                }.controlSize(.small)
            }.padding(18).background(LibraryArtworkBackground(color: collectionColor, artwork: collectionArtwork))
            Divider()
            if model.visible.isEmpty {
                VStack(spacing: 10) {
                    let noPins = model.collection == "pinned" && !model.meetings.contains(where: \.isPinned)
                    Image(systemName: noPins ? "pin" : "magnifyingglass").font(.title2).foregroundStyle(.tertiary)
                    Text(model.loading ? "Loading meetings…" : (noPins ? "No pinned conversations yet" : "No matching meetings")).font(.headline)
                    Text(noPins ? "Use the pin on a conversation to keep it at the top of its project and find it here." : (model.meetings.isEmpty ? "Existing recordings and TXT transcripts appear here automatically." : "Try another search or filter.")).font(.caption).foregroundStyle(.secondary).multilineTextAlignment(.center)
                    if model.collection != "all" {
                        Button("Back to Library") { model.collection = "all"; model.query = ""; model.attendee = ""; model.dateRange = 0 }.libraryCursor()
                    }
                }.padding(22).frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                List(selection: $model.selectedID) {
                    ForEach(model.visible) { meeting in
                        MeetingRow(model: model, meeting: meeting).tag(meeting.id)
                            .listRowSeparator(.hidden)
                            .listRowInsets(EdgeInsets(top: 5, leading: 10, bottom: 5, trailing: 10))
                            .listRowBackground(Color.clear)
                    }
                }.listStyle(.plain).scrollContentBackground(.hidden)
            }
        }.background(Color.libraryCanvas)
    }
    private var collectionColor: Color {
        model.collection == "pinned" ? .libraryPin : Color.project(model.selectedProject?.colorHex ?? "#BC5039")
    }
    private var collectionArtwork: LibraryArtwork {
        switch model.collection {
        case "all": return .flow
        case "pinned": return .fold
        default: return .project(model.selectedProject)
        }
    }
}

struct MeetingRow: View {
    @ObservedObject var model: LibraryModel
    let meeting: LibraryMeeting
    var body: some View {
        let project = model.project(for: meeting)
        let accent = Color.project(project?.colorHex ?? "#BC5039")
        let selected = model.selectedID == meeting.id
        HStack(alignment: .top, spacing: 10) {
            ProjectBadge(project: project, logo: model.logoURL(project), size: 32)
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Text(meeting.recordedAt, format: .dateTime.month(.abbreviated).day().year())
                    Spacer()
                    if let duration = meeting.duration { Text("\(max(1, Int(duration / 60))) min") }
                    Button { model.togglePin(meeting) } label: {
                        Image(systemName: meeting.isPinned ? "pin.fill" : "pin")
                            .foregroundStyle(meeting.isPinned ? Color.libraryPin : .secondary)
                            .frame(width: 22, height: 22).contentShape(Rectangle())
                    }.buttonStyle(.plain).libraryCursor()
                    .help(meeting.isPinned ? "Unpin conversation" : "Pin to the top of its project")
                    .accessibilityLabel(meeting.isPinned ? "Unpin conversation" : "Pin conversation")
                    .accessibilityValue(meeting.isPinned ? "Pinned" : "Not pinned")
                }.font(.caption2).foregroundStyle(.secondary)
                Text(meeting.title).font(.system(size: 14, weight: .semibold)).lineLimit(2)
                if let snippet = snippet {
                    Text(snippet).font(.caption).foregroundStyle(.secondary).lineLimit(2)
                }
                HStack(spacing: 6) {
                    Text(project?.name ?? "Unassigned").fontWeight(.medium).foregroundStyle(Color.project(project?.colorHex ?? "#BC5039"))
                    if !meeting.attendees.isEmpty { Text("· " + meeting.attendees.joined(separator: ", ")).foregroundStyle(.secondary).lineLimit(1) }
                    if ["pending", "running"].contains(meeting.summaryState) { Image(systemName: "sparkles").foregroundStyle(.secondary) }
                }.font(.caption2)
            }
        }.padding(12)
        .background(Color.libraryCard, in: RoundedRectangle(cornerRadius: 12))
        .overlay { RoundedRectangle(cornerRadius: 12).fill(accent.opacity(selected ? 0.12 : 0.025)).allowsHitTesting(false) }
        .overlay { RoundedRectangle(cornerRadius: 12).strokeBorder(accent.opacity(selected ? 0.65 : 0.14), lineWidth: selected ? 1.5 : 1).allowsHitTesting(false) }
        .overlay(alignment: .leading) { RoundedRectangle(cornerRadius: 2).fill(accent).frame(width: 3).padding(.vertical, 18).allowsHitTesting(false) }
        .contentShape(RoundedRectangle(cornerRadius: 12))
        .libraryCursor()
        .disabled(model.deletingIDs.contains(meeting.id))
        .contextMenu {
            Button {
                model.togglePin(meeting)
            } label: {
                Label(meeting.isPinned ? "Unpin Conversation" : "Pin Conversation", systemImage: meeting.isPinned ? "pin.slash" : "pin")
            }
            Divider()
            Button(role: .destructive) {
                model.deleteRecording(meeting)
            } label: {
                Label("Delete Recording…", systemImage: "trash")
            }.disabled(model.deletingIDs.contains(meeting.id))
        }
    }
    private var snippet: String? {
        let q = model.query.trimmingCharacters(in: .whitespacesAndNewlines)
        if !q.isEmpty, let range = meeting.transcriptText.range(of: q, options: [.caseInsensitive, .diacriticInsensitive]) {
            let start = meeting.transcriptText.index(range.lowerBound, offsetBy: -35, limitedBy: meeting.transcriptText.startIndex) ?? meeting.transcriptText.startIndex
            let end = meeting.transcriptText.index(range.upperBound, offsetBy: 120, limitedBy: meeting.transcriptText.endIndex) ?? meeting.transcriptText.endIndex
            return (start == meeting.transcriptText.startIndex ? "" : "…") + String(meeting.transcriptText[start..<end]).replacingOccurrences(of: "\n", with: " ")
        }
        if !meeting.description.isEmpty { return meeting.description }
        return meeting.summary?.isEmpty == false ? meeting.summary : (meeting.transcriptText.isEmpty ? "Recording imported · awaiting transcript" : String(meeting.transcriptText.prefix(160)).replacingOccurrences(of: "\n", with: " "))
    }
}

struct MeetingDetailView: View {
    @ObservedObject var model: LibraryModel
    let meeting: LibraryMeeting
    @StateObject private var audio = LibraryAudioPlayer()
    @State private var tab = "overview"
    @State private var passage = ""
    private var accent: Color { Color.project(model.project(for: meeting)?.colorHex ?? "#BC5039") }
    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    let project = model.project(for: meeting)
                    ProjectBadge(project: project, logo: model.logoURL(project), size: 32)
                    Menu {
                        Button("Unassigned") { setProject(nil) }
                        ForEach(model.projects) { project in Button(project.name) { setProject(project.id) } }
                        Divider(); Button("New Project…") { model.creatingProject = true }
                    } label: { Text(project?.name ?? "Add to project").font(.subheadline).foregroundStyle(Color.project(project?.colorHex ?? "#BC5039")) }.menuStyle(.borderlessButton).fixedSize().libraryCursor()
                    Spacer()
                    Button { model.togglePin(meeting) } label: {
                        Image(systemName: meeting.isPinned ? "pin.fill" : "pin")
                    }.controlSize(.small).tint(meeting.isPinned ? Color.libraryPin : accent).libraryCursor()
                    .help(meeting.isPinned ? "Unpin conversation" : "Pin to the top of its project")
                    .accessibilityLabel(meeting.isPinned ? "Unpin conversation" : "Pin conversation")
                    .accessibilityValue(meeting.isPinned ? "Pinned" : "Not pinned")
                    Button { model.editingMeeting = meeting } label: { Label("Edit Details", systemImage: "pencil") }.controlSize(.small).libraryCursor()
                }
                Text(meeting.title).font(.system(size: 26, weight: .bold, design: .rounded)).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                if !meeting.description.isEmpty {
                    Text(meeting.description).font(.subheadline).foregroundStyle(.secondary).textSelection(.enabled).lineLimit(3)
                }
                Text(meeting.recordedAt, format: .dateTime.weekday(.abbreviated).day().month(.wide).year().hour().minute()).font(.caption).foregroundStyle(.secondary)
                Button { model.editingMeeting = meeting } label: {
                    HStack(alignment: .top, spacing: 7) {
                        Image(systemName: "person.2")
                        Text(meeting.attendees.isEmpty ? "People not identified · edit" : meeting.attendees.joined(separator: " · ")).multilineTextAlignment(.leading)
                    }.font(.subheadline).foregroundStyle(meeting.attendees.isEmpty ? .secondary : .primary)
                }.buttonStyle(.plain).libraryCursor().help("People supported by the transcript or entered by you. Names mentioned in passing are kept separately; voices are not identified from audio.")
                if !meeting.tags.isEmpty {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 6) {
                            ForEach(meeting.tags, id: \.self) { tag in
                                Button { model.query = tag } label: {
                                    Text("#" + tag).font(.caption).fontWeight(.medium).padding(.horizontal, 9).padding(.vertical, 5)
                                        .foregroundStyle(accent).background(accent.opacity(0.12), in: Capsule())
                                }.buttonStyle(.plain).libraryCursor().help("Search for \(tag)")
                            }
                        }
                    }.frame(height: 28)
                }
                if meeting.audioPath != nil {
                    audioBar
                } else {
                    Button("Link Recording…") { model.linkAudio(meeting) }.controlSize(.small).libraryCursor()
                }
                if let warning = meeting.sourceWarning { Text(warning).font(.caption).foregroundStyle(.secondary) }
                HStack(spacing: 20) {
                    tabButton("Overview", value: "overview")
                    tabButton("Transcript", value: "transcript")
                    Spacer()
                    Menu {
                        if let path = meeting.transcriptPath { Button("Reveal Transcript in Finder") { reveal(path) } }
                        if let path = meeting.audioPath { Button("Reveal Recording in Finder") { reveal(path) } }
                        Button("Copy Transcript") { NSPasteboard.general.clearContents(); NSPasteboard.general.setString(meeting.transcriptText, forType: .string) }.disabled(meeting.transcriptText.isEmpty)
                        Divider()
                        Button(role: .destructive) {
                            model.deleteRecording(meeting)
                        } label: {
                            Label("Delete Recording…", systemImage: "trash")
                        }.disabled(model.deletingIDs.contains(meeting.id))
                    } label: { Image(systemName: "ellipsis") }.menuStyle(.borderlessButton).frame(width: 22).libraryCursor().help("Meeting actions")
                }.padding(.top, 7)
            }.padding(24).padding(.bottom, -8)
                .background(LibraryArtworkBackground(color: accent, artwork: .project(model.project(for: meeting))))
            Divider().padding(.top, 0)
            if tab == "transcript" {
                if meeting.transcriptText.isEmpty {
                    VStack(spacing: 10) {
                        Text("No transcript yet").font(.headline)
                        Text("Recordi’s transcription queue will process new recordings. Existing files are kept as they are.").foregroundStyle(.secondary).multilineTextAlignment(.center)
                        if let path = meeting.audioPath { Button("Transcribe This Recording") { transcribe(path) }.libraryCursor() }
                    }.padding(28).frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    VStack(spacing: 10) {
                        HStack {
                            Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                            TextField("Find in transcript", text: $passage)
                            if !passage.isEmpty { Button { passage = "" } label: { Image(systemName: "xmark.circle.fill") }.buttonStyle(.plain).libraryCursor() }
                        }.padding(.horizontal, 20).padding(.top, 12)
                        TranscriptTextView(text: meeting.transcriptText, find: passage).padding(.horizontal, 16).padding(.bottom, 12)
                    }
                }
            } else { overview }
        }.background(Color.libraryCanvas).tint(accent)
        .disabled(model.deletingIDs.contains(meeting.id))
        .onAppear { audio.load(path: meeting.audioPath) }
        .onChange(of: meeting.audioPath) { audio.load(path: $0) }
        .onDisappear { audio.unload() }
        .onReceive(NotificationCenter.default.publisher(for: .recordiLibraryClosed)) { _ in audio.stop() }
        .onReceive(NotificationCenter.default.publisher(for: .recordiLibraryDeleting)) { notification in
            if notification.object as? String == meeting.id { audio.stop() }
        }
    }
    private func setProject(_ id: String?) {
        model.mutate { try $0.assignProject(id: meeting.id, projectID: id) }
    }
    private func reveal(_ path: String) { NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: path)]) }
    private func transcribe(_ path: String) { model.mutate { _ in _ = try JobStore(model.paths).enqueue(URL(fileURLWithPath: path)) } }
    private func tabButton(_ title: String, value: String) -> some View {
        Button { tab = value } label: {
            Text(title).fontWeight(tab == value ? .semibold : .regular).foregroundStyle(tab == value ? .primary : .secondary)
                .padding(.bottom, 8).overlay(alignment: .bottom) { if tab == value { RoundedRectangle(cornerRadius: 2).fill(accent).frame(height: 3) } }
        }.buttonStyle(.plain).libraryCursor()
    }
    private var audioBar: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 10) {
                Button { audio.toggle() } label: { Image(systemName: audio.playing ? "pause.fill" : "play.fill").font(.system(size: 12, weight: .bold)).foregroundStyle(.white).frame(width: 32, height: 32).background(accent, in: Circle()) }.buttonStyle(.plain).libraryCursor().help(audio.playing ? "Pause recording" : "Play recording").accessibilityLabel(audio.playing ? "Pause recording" : "Play recording").disabled(audio.duration == 0)
                VStack(spacing: 3) {
                    if audio.waveform.isEmpty {
                        Slider(value: Binding(get: { min(audio.current, max(audio.duration, 1)) }, set: { audio.seek($0) }), in: 0...max(audio.duration, 1))
                            .accessibilityLabel("Recording position")
                            .disabled(audio.duration == 0).frame(height: 46)
                    } else {
                        LibraryWaveform(peaks: audio.waveform,
                            current: Binding(get: { audio.current }, set: { audio.seek($0) }),
                            duration: audio.duration, color: accent).frame(height: 46)
                    }
                    HStack {
                        Text(time(audio.current)).monospacedDigit()
                        Spacer()
                        if audio.waveformLoading { Text("Drawing waveform…") }
                        Spacer()
                        Text(time(audio.duration)).monospacedDigit()
                    }.font(.system(size: 10)).foregroundStyle(.secondary)
                }
            }.padding(.horizontal, 12).padding(.vertical, 8)
                .background(Color.libraryCard.opacity(0.85), in: RoundedRectangle(cornerRadius: 12))
                .overlay { RoundedRectangle(cornerRadius: 12).strokeBorder(accent.opacity(0.15)).allowsHitTesting(false) }
            if let error = audio.error { Text(error).font(.caption).foregroundStyle(.secondary) }
            if let error = audio.waveformError { Text(error).font(.caption).foregroundStyle(.secondary) }
        }
    }
    private func time(_ value: Double) -> String {
        let seconds = max(0, Int(value))
        return seconds >= 3600 ? String(format: "%d:%02d:%02d", seconds / 3600, (seconds / 60) % 60, seconds % 60)
            : String(format: "%d:%02d", seconds / 60, seconds % 60)
    }
    private var overview: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                if !meeting.context.isEmpty {
                    VStack(alignment: .leading, spacing: 5) { Text("Your context").font(.caption).foregroundStyle(.secondary); Text(meeting.context).textSelection(.enabled) }
                }
                if let summary = meeting.summary, !summary.isEmpty {
                    VStack(alignment: .leading, spacing: 11) {
                        Label("The short version", systemImage: "sparkles").font(.headline).foregroundStyle(accent)
                        Text(summary).font(.system(size: 14)).lineSpacing(4).textSelection(.enabled)
                    }.padding(18).frame(maxWidth: .infinity, alignment: .leading)
                        .background(Color.libraryCard, in: RoundedRectangle(cornerRadius: 14))
                        .overlay { RoundedRectangle(cornerRadius: 14).strokeBorder(accent.opacity(0.13)) }
                    if !meeting.decisions.isEmpty { insights("Decisions", items: meeting.decisions) }
                    if !meeting.actions.isEmpty { insights("Next steps", items: meeting.actions) }
                } else {
                    VStack(alignment: .leading, spacing: 10) {
                        Image(systemName: "sparkles").font(.title2).foregroundStyle(accent)
                        Text("Make room for the conversation").font(.headline)
                        Text(model.preferences.hasAPIKey ? "Recordi organizes transcripts into a title, description, people, project, tags, and a useful summary. Every detail stays editable." : "Add your OpenAI key in Settings to turn transcripts into organized meetings automatically.").foregroundStyle(.secondary)
                    }
                }
                if meeting.summaryIsStale {
                    Label("The transcript or meeting context changed. Refresh the summary when ready.", systemImage: "arrow.clockwise").font(.caption).foregroundStyle(.secondary)
                }
                if let error = meeting.summaryError { Text(error).font(.caption).foregroundStyle(.red) }
                HStack {
                    if ["pending", "running"].contains(meeting.summaryState) {
                        if model.preferences.hasAPIKey {
                            if meeting.summaryState == "pending" && meeting.summaryAutomatic && !model.preferences.automaticSummaries {
                                Label("Automatic organization paused", systemImage: "pause.circle").font(.caption).foregroundStyle(.secondary)
                                Button("Organize Now") { model.requestSummaries([meeting]) }.libraryCursor()
                            } else {
                                ProgressView().controlSize(.small)
                                Text(meeting.summaryState == "pending" ? "Organization queued…" : "Organizing this meeting…").foregroundStyle(.secondary)
                            }
                        } else {
                            Button("Add an API Key to Resume") { model.settingsPresented = true }.libraryCursor()
                        }
                    } else {
                        Button { model.requestSummaries([meeting]) } label: {
                            Label(meeting.summary == nil ? "Organize Meeting" : "Refresh AI Details", systemImage: "sparkles")
                        }.buttonStyle(.bordered).libraryCursor().tint(accent).disabled(meeting.transcriptText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || model.loading)
                    }
                }
                Text("AI details use transcript text sent to OpenAI. Your audio stays on this Mac. Your edits are kept when details refresh.")
                    .font(.caption).foregroundStyle(.secondary)
                if !meeting.mentionedPeople.isEmpty {
                    Divider()
                    VStack(alignment: .leading, spacing: 5) {
                        Text("People mentioned").font(.caption).foregroundStyle(.secondary)
                        Text(meeting.mentionedPeople.joined(separator: " · ")).textSelection(.enabled)
                        Text("These names were mentioned; they are not identified as participants.").font(.caption).foregroundStyle(.secondary)
                    }
                }
            }.padding(24).frame(maxWidth: .infinity, alignment: .leading)
        }
    }
    private func insights(_ title: String, items: [LibraryInsight]) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Label(title, systemImage: title == "Decisions" ? "checkmark.seal.fill" : "arrow.up.right.circle.fill").font(.headline).foregroundStyle(accent)
            ForEach(Array(items.enumerated()), id: \.offset) { _, item in
                VStack(alignment: .leading, spacing: 4) {
                    Text(item.text).textSelection(.enabled)
                    if !item.evidence.isEmpty {
                        Button("Show supporting passage") { passage = item.evidence; tab = "transcript" }.buttonStyle(.link).libraryCursor().font(.caption)
                    }
                }.padding(12).frame(maxWidth: .infinity, alignment: .leading).background(accent.opacity(0.055), in: RoundedRectangle(cornerRadius: 10))
                    .overlay(alignment: .leading) { RoundedRectangle(cornerRadius: 2).fill(accent.opacity(0.55)).frame(width: 3).padding(.vertical, 10) }
            }
        }
    }
}

struct TranscriptTextView: NSViewRepresentable {
    var text: String
    var find: String
    final class Coordinator { var lastText = ""; var lastFind = "" }
    func makeCoordinator() -> Coordinator { Coordinator() }
    func makeNSView(context: Context) -> NSScrollView {
        let scroll = NSTextView.scrollableTextView()
        let view = scroll.documentView as! NSTextView
        view.isEditable = false; view.isSelectable = true
        view.font = .systemFont(ofSize: 13)
        view.textContainerInset = NSSize(width: 6, height: 12)
        view.drawsBackground = false; scroll.drawsBackground = false
        view.autoresizingMask = [.width]; view.isHorizontallyResizable = false
        view.textContainer?.widthTracksTextView = true
        return scroll
    }
    func updateNSView(_ scroll: NSScrollView, context: Context) {
        guard let view = scroll.documentView as? NSTextView else { return }
        if context.coordinator.lastText != text {
            view.string = text; view.textColor = .labelColor; context.coordinator.lastText = text
            context.coordinator.lastFind = ""
        }
        if context.coordinator.lastFind != find {
            context.coordinator.lastFind = find
            let range = (text as NSString).range(of: find, options: [.caseInsensitive, .diacriticInsensitive])
            if !find.isEmpty, range.location != NSNotFound { view.setSelectedRange(range); view.scrollRangeToVisible(range) }
            else { view.setSelectedRange(NSRange(location: 0, length: 0)) }
        }
    }
}

struct MeetingEditor: View {
    @ObservedObject var model: LibraryModel
    let meeting: LibraryMeeting
    @Environment(\.dismiss) private var dismiss
    @State private var title = ""
    @State private var projectID = ""
    @State private var attendees = ""
    @State private var descriptionText = ""
    @State private var tags = ""
    @State private var context = ""
    @State private var summary = ""
    @State private var decisions = ""
    @State private var actions = ""
    @State private var saving = false
    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Meeting Details").font(.title2).fontWeight(.semibold)
            ScrollView {
              Form {
                TextField("Title", text: $title)
                TextField("Description", text: $descriptionText, prompt: Text("A one-sentence overview"))
                Picker("Project", selection: $projectID) {
                    Text("Unassigned").tag("")
                    ForEach(model.projects) { Text($0.name).tag($0.id) }
                }.libraryCursor()
                TextField("People / speakers", text: $attendees, prompt: Text("Names, separated by commas"))
                TextField("Tags", text: $tags, prompt: Text("Topics, separated by commas"))
                VStack(alignment: .leading) {
                    Text("Context").font(.caption).foregroundStyle(.secondary)
                    TextEditor(text: $context).frame(height: 65).border(Color.secondary.opacity(0.2))
                    Text("Optional background to help the summary understand this meeting.").font(.caption).foregroundStyle(.secondary)
                }
                VStack(alignment: .leading) {
                    Text("Summary").font(.caption).foregroundStyle(.secondary)
                    TextEditor(text: $summary).frame(height: 110).border(Color.secondary.opacity(0.2))
                }
                DisclosureGroup {
                    VStack(alignment: .leading, spacing: 7) {
                        Text("Decisions · one per line").font(.caption).foregroundStyle(.secondary)
                        TextEditor(text: $decisions).frame(height: 65).border(Color.secondary.opacity(0.2))
                        Text("Next steps · one per line").font(.caption).foregroundStyle(.secondary)
                        TextEditor(text: $actions).frame(height: 65).border(Color.secondary.opacity(0.2))
                        Text("Edited items are kept. Supporting passages stay attached only to unchanged items.").font(.caption).foregroundStyle(.secondary)
                    }.padding(.top, 8)
                } label: { Text("Decisions & next steps").libraryCursor() }
              }.padding(2)
            }.frame(maxHeight: 420)
            Text("AI fills in the details; your changes take priority. Files keep their original names.").font(.caption).foregroundStyle(.secondary)
            if let error = model.errorMessage { Text(error).font(.caption).foregroundStyle(.red) }
            HStack { Spacer(); Button("Cancel") { dismiss() }.libraryCursor().keyboardShortcut(.cancelAction).disabled(saving)
                Button(saving ? "Saving…" : "Save") {
                    saving = true; model.errorMessage = nil
                    model.saveDetails(meeting, title: title, projectID: projectID.isEmpty ? nil : projectID, attendees: attendees, context: context, summary: summary, description: descriptionText, tags: tags, decisions: decisions, actions: actions,
                        onFailure: { saving = false }, completion: { dismiss() })
                }.libraryCursor().keyboardShortcut(.defaultAction).disabled(saving || title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }.padding(24).frame(width: 520)
        .onAppear { title = meeting.title; projectID = meeting.projectID ?? ""; attendees = meeting.attendees.joined(separator: ", "); descriptionText = meeting.description; tags = meeting.tags.joined(separator: ", "); context = meeting.context; summary = meeting.summary ?? ""; decisions = meeting.decisions.map(\.text).joined(separator: "\n"); actions = meeting.actions.map(\.text).joined(separator: "\n") }
    }
}

struct ProjectEditor: View {
    @ObservedObject var model: LibraryModel
    let project: LibraryProject?
    @Environment(\.dismiss) private var dismiss
    @State private var id = UUID().uuidString
    @State private var name = ""
    @State private var notes = ""
    @State private var color = "#B55235"
    @State private var symbol = "square.stack.3d.up.fill"
    @State private var logo: String?
    @State private var saving = false
    private let colors = ["#B55235", "#A73D61", "#7656B0", "#486DC4", "#277E9D", "#33836A", "#7B843B", "#A3782C"]
    private let symbols = ["square.stack.3d.up.fill", "bolt.fill", "leaf.fill", "sparkles", "globe", "cube.fill", "flag.fill", "paintpalette.fill", "hammer.fill", "book.closed.fill", "paperplane.fill", "star.fill"]
    private var value: LibraryProject { LibraryProject(id: id, name: name.trimmingCharacters(in: .whitespacesAndNewlines), colorHex: color, symbol: symbol, logoFilename: logo, notes: notes) }
    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            Text(project == nil ? "New Project" : "Edit Project").font(.title2).fontWeight(.semibold)
            HStack(spacing: 14) {
                ProjectBadge(project: value, logo: model.logoURL(value), size: 58)
                VStack(alignment: .leading, spacing: 8) {
                    TextField("Project name", text: $name).textFieldStyle(.roundedBorder)
                    HStack {
                        Button("Choose Logo…") { if let chosen = model.chooseLogo(projectID: id) { logo = chosen } }.libraryCursor()
                        if logo != nil { Button("Use Icon") { logo = nil }.libraryCursor() }
                    }.controlSize(.small)
                }
            }
            Text("Color").font(.caption).foregroundStyle(.secondary)
            HStack(spacing: 12) {
                ForEach(colors, id: \.self) { item in
                    Button { color = item } label: {
                        Circle().fill(Color.project(item)).frame(width: 27, height: 27)
                            .overlay { if color == item { Image(systemName: "checkmark").font(.caption.bold()).foregroundStyle(.white) } }
                    }.buttonStyle(.plain).libraryCursor().accessibilityLabel("Project color \(item)").accessibilityAddTraits(color == item ? .isSelected : [])
                }
            }
            Text("Icon").font(.caption).foregroundStyle(.secondary)
            LazyVGrid(columns: Array(repeating: GridItem(.flexible()), count: 6), spacing: 10) {
                ForEach(symbols, id: \.self) { item in
                    Button { symbol = item; logo = nil } label: {
                        Image(systemName: item).font(.title3).frame(maxWidth: .infinity).frame(height: 36)
                            .foregroundStyle(Color.project(color)).background(symbol == item && logo == nil ? Color.project(color).opacity(0.14) : .clear, in: RoundedRectangle(cornerRadius: 7))
                    }.buttonStyle(.plain).libraryCursor().accessibilityLabel(item)
                }
            }
            VStack(alignment: .leading, spacing: 6) {
                Text("About this project").font(.caption).foregroundStyle(.secondary)
                TextEditor(text: $notes).frame(height: 70).border(Color.secondary.opacity(0.2))
                Text("A short description helps AI suggest the right project for a meeting.").font(.caption).foregroundStyle(.secondary)
            }
            if let error = model.errorMessage { Text(error).font(.caption).foregroundStyle(.red) }
            HStack { Spacer(); Button("Cancel") { dismiss() }.libraryCursor().keyboardShortcut(.cancelAction).disabled(saving)
                Button(saving ? "Saving…" : "Save Project") {
                    let saved = value
                    saving = true; model.errorMessage = nil
                    model.mutate({ try $0.saveProject(saved) }, onFailure: { saving = false }) { model.collection = saved.id; dismiss() }
                }.libraryCursor().keyboardShortcut(.defaultAction).disabled(saving || name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }.padding(24).frame(width: 460)
        .onAppear { if let project { id = project.id; name = project.name; notes = project.notes; color = project.colorHex; symbol = project.symbol; logo = project.logoFilename } }
    }
}

struct LibraryAISettings: View {
    @ObservedObject var model: LibraryModel
    @Environment(\.dismiss) private var dismiss
    @State private var key = ""
    @State private var automatic = true
    @State private var modelName = ""
    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            HStack(spacing: 12) {
                Image(systemName: "gearshape.fill").font(.title2).foregroundStyle(Color.libraryAccent)
                    .frame(width: 44, height: 44).background(Color.libraryAccent.opacity(0.12), in: RoundedRectangle(cornerRadius: 12))
                VStack(alignment: .leading, spacing: 3) {
                    Text("Settings").font(.system(size: 24, weight: .bold, design: .rounded))
                    Text("Make Recordi work your way.").foregroundStyle(.secondary)
                }
            }
            Picker("Settings section", selection: $model.settingsSection) {
                Text("Meeting intelligence").tag("intelligence")
                Text("Audio").tag("audio")
                Text("Backups").tag("backups")
                Text("AI connections").tag("connections")
            }.pickerStyle(.segmented).labelsHidden().libraryCursor().accessibilityIdentifier("settings-section")
            ScrollView {
                if model.settingsSection == "audio" {
                    LibraryAudioSettings(paths: model.paths)
                } else if model.settingsSection == "backups" {
                    LibraryBackupSettings(controller: model.backups)
                } else if model.settingsSection == "connections" {
                    LibraryAIConnections(paths: model.paths)
                } else { intelligence }
            }.frame(height: 440)
            HStack {
                if model.settingsSection == "backups" {
                    LibraryBackupRestoreButton(controller: model.backups)
                }
                Spacer()
                if model.settingsSection != "intelligence" {
                    Button("Done") { dismiss() }.keyboardShortcut(.defaultAction).libraryCursor()
                } else {
                    Button("Cancel") { dismiss() }.libraryCursor().keyboardShortcut(.cancelAction)
                    Button("Save Settings") {
                        Task { if await model.saveSettings(key: key, automatic: automatic, model: modelName) { key = ""; dismiss() } }
                    }.keyboardShortcut(.defaultAction).buttonStyle(.borderedProminent).libraryCursor().disabled(model.loading || model.keyOperationBusy)
                }
            }
        }.padding(26).frame(width: 510).background(Color.libraryCanvas).tint(Color.libraryAccent)
        .onAppear { automatic = model.preferences.automaticSummaries; modelName = model.preferences.model }
    }
    private var intelligence: some View {
        VStack(alignment: .leading, spacing: 18) {
            VStack(alignment: .leading, spacing: 14) {
                Label("Meeting intelligence", systemImage: "sparkles").font(.headline).foregroundStyle(Color.libraryAccent)
                Text("Titles, descriptions, summaries, projects, tags, and people—organized from each transcript and always editable.")
                    .font(.subheadline).foregroundStyle(.secondary)
                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        Text("OpenAI API key").font(.subheadline).fontWeight(.semibold)
                        Spacer()
                        if model.preferences.hasAPIKey {
                            Label("Saved in Keychain", systemImage: "lock.fill").font(.caption).foregroundStyle(Color.project("#33836A"))
                        }
                    }
                    SecureField(model.preferences.hasAPIKey ? "Enter a new key to replace it" : "Paste your API key", text: $key)
                        .textFieldStyle(.roundedBorder).accessibilityIdentifier("library-api-key")
                    HStack {
                        Link("Get an API key", destination: URL(string: "https://platform.openai.com/api-keys")!).libraryCursor()
                        Spacer()
                        if model.preferences.hasAPIKey { Button("Remove Key") { Task { await model.removeKey(); automatic = false } }.disabled(model.keyOperationBusy).libraryCursor() }
                    }.font(.caption)
                    if model.preferences.hasAPIKey {
                        Button(model.keyOperationBusy ? "Authorizing…" : "Authorize Saved Key") {
                            Task { await model.authorizeSavedKey() }
                        }.libraryCursor().disabled(model.keyOperationBusy)
                        Text("Use this once if macOS asks repeatedly. Your saved key stays in Keychain; future summaries use it automatically.")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
                Divider()
                Toggle("Automatically organize transcripts", isOn: $automatic)
                    .font(.subheadline).fontWeight(.medium).libraryCursor()
                Text("With a saved key, existing meetings without summaries and newly completed transcripts are processed automatically, one at a time. Turn this off to organize meetings manually.")
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                DisclosureGroup {
                    TextField("OpenAI model", text: $modelName).textFieldStyle(.roundedBorder).padding(.top, 8)
                } label: { Text("Advanced").libraryCursor() }
                .font(.subheadline)
            }.padding(18).background(Color.libraryCard, in: RoundedRectangle(cornerRadius: 14))
            Text("Transcript text, meeting details, and project descriptions are sent to OpenAI. Audio is not sent to OpenAI. API charges apply separately from ChatGPT. Names are added only when the transcript supports who participated; Recordi does not identify individual voices.")
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            if let error = model.errorMessage { Text(error).font(.caption).foregroundStyle(.red) }
        }
    }
}
