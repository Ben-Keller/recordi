import AppKit
import SwiftUI
import UniformTypeIdentifiers
import RecordiCore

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
