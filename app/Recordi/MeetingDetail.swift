import AppKit
import SwiftUI
import UniformTypeIdentifiers
import RecordiCore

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
        .onChange(of: meeting.audioPath) { _, path in audio.load(path: path) }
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
