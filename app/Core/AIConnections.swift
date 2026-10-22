import Foundation

public enum AIConnections {
    public enum Client { case codex, claude }

    public static func claudeConfiguration(existing: Data?, executable: String) throws -> Data {
        var configuration: [String: Any] = [:]
        if let existing {
            guard let object = try JSONSerialization.jsonObject(with: existing) as? [String: Any] else { throw RecordiError("Claude’s settings are not valid. They were left unchanged.") }
            configuration = object
        }
        guard configuration["mcpServers"] == nil || configuration["mcpServers"] is [String: Any] else { throw RecordiError("Claude’s connection settings are not valid. They were left unchanged.") }
        var servers = configuration["mcpServers"] as? [String: Any] ?? [:]
        servers["recordi"] = ["command": executable, "args": ["--mcp-server"]]
        configuration["mcpServers"] = servers
        return try JSONSerialization.data(withJSONObject: configuration, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
    }

    public static func codexCLI(home: URL) -> String? {
        let candidates = [home.appendingPathComponent(".local/bin/codex").path,
                          home.appendingPathComponent(".codex/packages/standalone/current/bin/codex").path,
                          "/Applications/Codex.app/Contents/Resources/codex",
                          "/opt/homebrew/bin/codex", "/usr/local/bin/codex"]
        return candidates.first { fm.isExecutableFile(atPath: $0) }
    }

    public static func connect(_ client: Client, paths: Paths) throws {
        guard fm.isExecutableFile(atPath: paths.executable.path) else { throw RecordiError("Install this Recordi update in your Applications folder first, then reconnect.") }
        switch client {
        case .codex:
            guard let cli = codexCLI(home: paths.home) else { throw RecordiError("Codex’s setup tool was not found. In Codex Settings → MCP servers, add a local STDIO server named recordi, using the command and argument shown below.") }
            _ = try ProcessRunner().capture(cli, ["mcp", "add", "recordi", "--", paths.executable.path, "--mcp-server"], timeout: 20)
        case .claude:
            let folder = paths.home.appendingPathComponent("Library/Application Support/Claude", isDirectory: true)
            let url = folder.appendingPathComponent("claude_desktop_config.json")
            let existing = fm.fileExists(atPath: url.path) ? try Data(contentsOf: url) : nil
            let updated = try claudeConfiguration(existing: existing, executable: paths.executable.path)
            if let existing, let old = try? JSONSerialization.jsonObject(with: existing) as? NSDictionary,
               let new = try? JSONSerialization.jsonObject(with: updated) as? NSDictionary, old == new { return }
            try fm.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            if let existing {
                let backup = folder.appendingPathComponent("claude_desktop_config.before-recordi-\(UUID().uuidString).json")
                try existing.write(to: backup, options: .atomic)
                try fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: backup.path)
            }
            // Refuse to overwrite a concurrent settings edit.
            let current = fm.fileExists(atPath: url.path) ? try Data(contentsOf: url) : nil
            guard current == existing else { throw RecordiError("Claude settings changed during setup. Try Connect again.") }
            try updated.write(to: url, options: .atomic)
            try fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
        }
    }
}
