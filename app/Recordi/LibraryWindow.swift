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
        .onChange(of: model.collection) { selectVisible() }
        .onChange(of: model.attendee) { selectVisible() }
        .onChange(of: model.dateRange) { selectVisible() }
        .onChange(of: model.matchedIDs) { selectVisible() }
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
