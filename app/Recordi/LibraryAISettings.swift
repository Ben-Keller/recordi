import AppKit
import SwiftUI
import UniformTypeIdentifiers
import RecordiCore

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
