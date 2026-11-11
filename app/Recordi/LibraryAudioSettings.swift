import SwiftUI
import RecordiCore

struct LibraryAudioSettings: View {
    let paths: Paths
    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            Label("Clearer recordings", systemImage: "waveform").font(.headline).foregroundStyle(Color.libraryAccent)
            Text("Recordi saves your microphone and computer audio separately at 48 kHz. After you stop, it reduces microphone noise and speaker echo, then makes one finished recording.")
            Text("Computer audio bypasses the noise filter. There is no voice gate or automatic volume boost. Noise reduction is deliberately gentle to protect quiet speech.")
                .font(.subheadline).foregroundStyle(.secondary)
            Divider()
            Label("Small finished recordings", systemImage: "externaldrive").font(.headline)
            Text("Finished recordings use AAC in an M4A file at 96 kbps—about 43 MB per hour. No extra software is needed. The temporary unprocessed audio is removed only after the compressed recording has been verified and queued for transcription.")
                .font(.subheadline).foregroundStyle(.secondary)
            Text("Transcription uses a temporary WAV that is removed afterward. If cleanup or compression fails, the original stays available and Recordi retries when you reopen the app.")
                .font(.subheadline).foregroundStyle(.secondary)
            Button("Show Recordings") { NSWorkspace.shared.open(paths.audio) }.libraryCursor()
            Text("These settings apply to native recording. Existing recordings and files you import are left unchanged. Bluetooth microphone quality still depends on the headset’s call mode.")
                .font(.caption).foregroundStyle(.secondary)
        }.padding(.vertical, 8).frame(maxWidth: .infinity, alignment: .leading)
    }
}
