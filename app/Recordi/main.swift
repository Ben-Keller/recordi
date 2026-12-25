import Foundation
import AppKit
import ServiceManagement
import RecordiCore
import Darwin

func anotherInstanceRunning() -> Bool {
    NSRunningApplication.runningApplications(withBundleIdentifier: "local.recordi.app")
        .contains { $0.processIdentifier != ProcessInfo.processInfo.processIdentifier }
}

let env = ProcessInfo.processInfo.environment
let paths = Paths(home: env["RECORDI_HOME"].map { URL(fileURLWithPath: $0) } ?? fm.homeDirectoryForCurrentUser)
let args = Array(CommandLine.arguments.dropFirst())
if args == ["--mcp-server"] {
    MeetingMCPServer(paths: paths).run()
} else if args == ["--connect-claude"] || args == ["--connect-codex"] {
    do {
        try AIConnections.connect(args[0] == "--connect-claude" ? .claude : .codex, paths: paths)
        print("Recordi connection saved. Restart the assistant to load it.")
    } catch { fputs("Recordi: \(error.localizedDescription)\n", stderr); exit(1) }
} else if args.isEmpty {
    let app = NSApplication.shared
    let delegate = AppDelegate(paths: paths); app.delegate = delegate
    withExtendedLifetime(delegate) { app.run() }
} else {
    do {
        try paths.create()
        switch args[0] {
        case "--credential-smoke":
            guard args.count == 3 else { throw RecordiError("Usage: --credential-smoke save|read TEST_UUID") }
            try LibraryKeychain.smoke(action: args[1], id: args[2])
            print("PASS disposable credential fixture")
        case "--authorize-saved-key":
            try LibraryKeychain.authorizeSavedKey()
            print("Saved key authorized. Its value was not displayed.")
        case "--compare-audio":
            guard args.count == 3 else { throw RecordiError("Usage: --compare-audio /path/sources.wav /path/NEW_COMPARISON_FOLDER") }
            let page = try AudioComparison.render(source: URL(fileURLWithPath: args[1]), folder: URL(fileURLWithPath: args[2]))
            print(page.path)
        case "--enqueue":
            guard args.count == 2 else { throw RecordiError("Usage: --enqueue /absolute/recording.mp3") }
            _ = try JobStore(paths).enqueue(URL(fileURLWithPath: args[1]))
        case "--work-one":
            let runner = ProcessRunner()
            signal(SIGTERM, SIG_IGN); signal(SIGINT, SIG_IGN)
            let term = DispatchSource.makeSignalSource(signal: SIGTERM, queue: .global())
            let interrupt = DispatchSource.makeSignalSource(signal: SIGINT, queue: .global())
            term.setEventHandler { runner.cancel() }; interrupt.setEventHandler { runner.cancel() }
            term.resume(); interrupt.resume()
            let result = try Worker(paths: paths, runner: runner).runOne(config: Configuration.load(paths))
            withExtendedLifetime((term, interrupt)) {}
            if let result {
                print("\(result.status): \(result.source.basename)")
                if result.status == "failed" { throw RecordiError(result.error ?? "Transcription failed.") }
            }
        case "--configure":
            guard (2...3).contains(args.count) else { throw RecordiError("Usage: --configure WHISPER [MODEL]") }
            let help = try ProcessRunner().capture(args[1], ["--help"])
            let direct = help.contains("supported audio formats: flac")
            let ffmpeg = ["/opt/homebrew/bin/ffmpeg", "/usr/local/bin/ffmpeg"].first { fm.isExecutableFile(atPath: $0) }
            guard (direct && help.contains("mp3")) || ffmpeg != nil else { throw RecordiError("This Whisper build requires ffmpeg. Install it with brew install ffmpeg.") }
            let config = Configuration(whisper: args[1], model: args.count == 3 ? args[2] : paths.model.path, ffmpeg: ffmpeg, directFLAC: direct)
            try atomic(config, to: paths.support.appendingPathComponent("config.json"))
        case "--status":
            if let status = try? readJSON(AppRecordingStatus.self, paths.state.appendingPathComponent("capture-status.json")),
               status.pid > 0, kill(status.pid, 0) == 0 {
                guard Date().timeIntervalSince(status.updated) < 10 else { throw RecordiError("Recordi’s capture status is stale. Check the app before restarting it.") }
                print(String(data: try JSONEncoder().encode(status.reply), encoding: .utf8)!)
                break
            }
            guard !anotherInstanceRunning() else { throw RecordiError("Recordi has no current recording status.") }
            let idle = SessionReply(id: "app", running: false, runTime: 0)
            print(String(decoding: try JSONEncoder().encode(idle), as: UTF8.self))
        case "--diagnose":
            let config = try Configuration.load(paths)
            print("Whisper: \(config.whisper) (\(fm.isExecutableFile(atPath: config.whisper) ? "available" : "missing"))")
            print("Model: \(config.model) (\(fm.fileExists(atPath: config.model) ? "available" : "missing"))")
            print("Queue: \(try JobStore(paths).jobs().count) jobs")
            print("Recording requires microphone and system-audio-only permissions.")
        case "--unregister-login":
            if SMAppService.mainApp.status == .enabled || SMAppService.mainApp.status == .requiresApproval { try SMAppService.mainApp.unregister() }
        case "--prepare-update":
            let readiness = try UpdateReadiness.check(paths: paths)
            if readiness == .needsAppCheck {
                let active = anotherInstanceRunning()

                guard !active else { throw RecordiError("This Recordi app has no fresh recording status. Finish recording/transcription, quit Recordi from its menu, then retry setup.") }
            }
            print("Recordi is idle and ready to update.")
        case "--quit-app":
            let running = NSRunningApplication.runningApplications(withBundleIdentifier: "local.recordi.app")
                .filter { $0.processIdentifier != ProcessInfo.processInfo.processIdentifier }
            for app in running { _ = app.terminate() }
            let deadline = Date().addingTimeInterval(15)
            // NSRunningApplication caches isTerminated until a run-loop turn; use a live process check here.
            while running.contains(where: { kill($0.processIdentifier, 0) == 0 }) && Date() < deadline {
                RunLoop.current.run(until: Date().addingTimeInterval(0.1))
            }
            guard running.allSatisfy({ kill($0.processIdentifier, 0) != 0 }) else { throw RecordiError("Quit Recordi from its menu, then rerun installation.") }
        case "--enable-login":
            try SMAppService.mainApp.register()
            print("Launch at login: \(SMAppService.mainApp.status == .enabled ? "enabled" : "approve in System Settings → General → Login Items")")
        default: throw RecordiError("Unknown Recordi command: \(args[0])")
        }
    } catch {
        fputs("Recordi: \(error.localizedDescription)\n", stderr); exit(1)
    }
}
