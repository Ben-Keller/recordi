import SwiftUI

struct LibraryBackupSettings: View {
    @ObservedObject var controller: LibraryBackupController
    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            VStack(alignment: .leading, spacing: 16) {
                Label("Everything beside your transcripts", systemImage: "folder.badge.gearshape")
                    .font(.headline).foregroundStyle(Color.libraryAccent)
                Text("Recordi automatically saves titles, summaries, projects, people, tags, pins and project logos in the Metadata folder beside your TXT files.")
                    .font(.subheadline).foregroundStyle(.secondary)
                VStack(alignment: .leading, spacing: 9) {
                    Text("Folder to sync").font(.subheadline.bold())
                    Text(controller.folder).font(.caption).foregroundStyle(.secondary)
                        .textSelection(.enabled).lineLimit(3).truncationMode(.middle)
                    Button("Show Transcripts Folder") { controller.revealFolder() }
                        .libraryCursor().accessibilityIdentifier("backup-show-transcripts")
                }
                Divider()
                HStack(alignment: .center, spacing: 10) {
                    if controller.busy { ProgressView().controlSize(.small) }
                    VStack(alignment: .leading, spacing: 4) {
                        Text(controller.status).font(.subheadline).accessibilityIdentifier("backup-status")
                        if let date = controller.lastBackup {
                            Text("Last saved: \(date.formatted(date: .abbreviated, time: .shortened))")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                    }
                    Spacer()
                    Button("Save Now") { controller.saveNow() }.libraryCursor()
                        .disabled(controller.busy).accessibilityIdentifier("backup-now")
                }
                if let error = controller.error { Text(error).font(.caption).foregroundStyle(.red).textSelection(.enabled) }
            }.padding(18).background(Color.libraryCard, in: RoundedRectangle(cornerRadius: 14))
            VStack(alignment: .leading, spacing: 8) {
                Label("One folder in Google Drive", systemImage: "cloud").font(.subheadline.bold())
                Text("Add the transcripts folder to Google Drive for desktop and choose “Sync with Google Drive.” Include the Metadata subfolder. Check Drive’s sync status to confirm the upload.")
                    .font(.subheadline).foregroundStyle(.secondary)
                Link("Google Drive setup guide", destination: URL(string: "https://support.google.com/drive/answer/10838124?hl=en")!)
                    .font(.caption).libraryCursor()
            }
            Text("This saves your transcripts and their organization. Audio recordings, API keys and the transcription model are not included. Folder sync also follows edits and deletions.")
                .font(.caption).foregroundStyle(.secondary)
        }
    }
}

struct LibraryBackupRestoreButton: View {
    @ObservedObject var controller: LibraryBackupController
    var body: some View {
        Button("Restore from Folder…") { controller.chooseRestore() }.libraryCursor()
            .disabled(controller.busy).accessibilityIdentifier("backup-restore")
            .help("Restore transcripts and metadata into a new, empty library.")
    }
}
