import SwiftUI
import AppKit
import RecordiCore

struct LibraryAIConnections: View {
    let paths: Paths
    @State private var busy = false
    @State private var message: String?
    @State private var failed = false
    static let example = "Use Recordi to find every meeting for [project]. Read all their complete transcripts, report your coverage, then summarize decisions, open questions and next steps with source references."

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            VStack(alignment: .leading, spacing: 12) {
                Label("Your meetings, in your assistant", systemImage: "bubble.left.and.text.bubble.right.fill")
                    .font(.headline).foregroundStyle(Color.libraryAccent)
                Text("Let Codex and Claude Desktop search projects, find conversations and read complete transcripts.")
                    .font(.subheadline).foregroundStyle(.secondary)
                HStack {
                    Button("Connect Codex") { connect(.codex, name: "Codex") }
                        .accessibilityIdentifier("connect-codex").libraryCursor()
                    Button("Connect Claude") { connect(.claude, name: "Claude Desktop") }
                        .accessibilityIdentifier("connect-claude").libraryCursor()
                }.buttonStyle(.borderedProminent).disabled(busy)
                if busy { ProgressView().controlSize(.small) }
                if let message { Text(message).font(.caption).foregroundStyle(failed ? Color.red : Color.secondary).textSelection(.enabled) }
                Text("Restart the assistant after connecting, then enable Recordi in its tools. Reconnect here if you reinstall or move Recordi.")
                    .font(.caption).foregroundStyle(.secondary)
            }.padding(18).background(Color.libraryCard, in: RoundedRectangle(cornerRadius: 14))
            VStack(alignment: .leading, spacing: 10) {
                Text("Try asking").font(.headline)
                Text(Self.example).font(.subheadline).textSelection(.enabled)
                Button("Copy example") {
                    NSPasteboard.general.clearContents(); NSPasteboard.general.setString(Self.example, forType: .string)
                }.libraryCursor()
            }
            Text("Read-only access to transcripts and meeting details. No audio, API keys or file changes. Retrieved text is shared with the assistant you use, under that service’s privacy settings. Recordi makes no extra AI requests for this connection.")
                .font(.caption).foregroundStyle(.secondary)
            DisclosureGroup("Manual connection details") {
                VStack(alignment: .leading, spacing: 5) {
                    Text("Local STDIO server: recordi")
                    Text("Command: \(paths.executable.path)")
                    Text("Argument: --mcp-server")
                    Text("This connects the local Codex app and Claude Desktop. ChatGPT web/mobile needs a separate connection.")
                }.font(.caption).textSelection(.enabled).padding(.top, 6)
            }.libraryCursor()
        }
    }

    private func connect(_ client: AIConnections.Client, name: String) {
        busy = true; message = nil; failed = false
        DispatchQueue.global(qos: .userInitiated).async {
            let error: String?
            do { try AIConnections.connect(client, paths: paths); error = nil }
            catch let caught { error = caught.localizedDescription }
            DispatchQueue.main.async {
                busy = false; failed = error != nil
                message = error ?? "Connection saved. Restart \(name) to use Recordi."
            }
        }
    }
}
