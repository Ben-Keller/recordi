import Foundation
import RecordiCore

extension CoreTests {
    @discardableResult private func connectorFixture() throws -> [LibraryMeeting] {
        let texts = ["Maya: Café launch\n" + String(repeating: "Plan İstanbul 👩🏽‍💻. ", count: 1000), "Ben: Budget discussion."]
        let meetings = try texts.enumerated().map { index, text -> LibraryMeeting in
            let filename = "Meeting \(index).txt", data = Data(text.utf8)
            try data.write(to: paths.transcripts.appendingPathComponent(filename))
            return LibraryMeeting(id: "m\(index)", title: "Meeting \(index)", recordedAt: Date(timeIntervalSince1970: Double(index)), transcriptPath: filename,
                                  transcriptHash: LibraryStore.hash(data), projectID: index == 0 ? "p1" : nil,
                                  attendees: index == 0 ? ["Maya"] : ["Ben"], summary: "A short summary.")
        }
        try connectorMetadata(meetings)
        return meetings
    }
    private func connectorMetadata(_ meetings: [LibraryMeeting]) throws {
        let archive = LibraryArchive(meetings: meetings, projects: [LibraryProject(id: "p1", name: "Atlas")])
        let document = TranscriptMetadataDocument(exportedAt: Date(), fingerprint: try TranscriptMetadata.fingerprint(library: archive, logos: []), library: archive, logos: [])
        let url = TranscriptMetadata.metadataURL(paths: paths)
        try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try atomic(document, to: url)
    }

    func testConnectorEnumerationSearchAndCoverage() throws {
        let meetings = try connectorFixture(), connector = MeetingConnector(paths: paths)
        let original = try Data(contentsOf: TranscriptMetadata.metadataURL(paths: paths))
        let projects = try connector.call("list_projects", arguments: [:])
        checkEqual(projects["total_meetings"] as? Int, 2)
        let snapshot = try unwrap(projects["snapshot"] as? String)
        let first = try connector.call("list_meetings", arguments: ["limit": 1, "snapshot": snapshot])
        checkEqual(first["total"] as? Int, 2); checkEqual(first["next_offset"] as? Int, 1)
        let second = try connector.call("list_meetings", arguments: ["offset": 1, "snapshot": snapshot])
        checkTrue(second["next_offset"] is NSNull)
        let filtered = try connector.call("list_meetings", arguments: ["project_id": "p1", "attendee": "maya"])
        checkEqual(filtered["total"] as? Int, 1)
        checkEqual(try connector.call("list_meetings", arguments: ["project_id": "unassigned"])["total"] as? Int, 1)
        let search = try connector.call("search_meetings", arguments: ["query": "cafe istanbul", "snapshot": snapshot])
        checkEqual(search["total"] as? Int, 1)
        checkEqual(try connector.call("retrieval_coverage", arguments: ["snapshot": snapshot])["counts"] as? [String: Int], ["complete": 0, "partial": 0, "unread": 2, "unavailable": 0])
        let text = try String(contentsOf: paths.transcripts.appendingPathComponent(meetings[0].transcriptPath!), encoding: .utf8)
        var reconstructed = "", offset = 0
        repeat {
            let chunk = try connector.call("read_transcript", arguments: ["meeting_id": "m0", "snapshot": snapshot, "offset": offset, "limit": 201])
            reconstructed += try unwrap(chunk["text"] as? String)
            if let next = chunk["next_offset"] as? Int { offset = next } else { break }
        } while true
        checkEqual(reconstructed, text)
        _ = try connector.call("read_transcript", arguments: ["meeting_id": "m0", "snapshot": snapshot, "limit": 300])
        let coverage = try connector.call("retrieval_coverage", arguments: ["snapshot": snapshot, "project_id": "p1"])
        checkEqual((coverage["counts"] as? [String: Int])?["complete"], 1)
        let covered = try unwrap((coverage["meetings"] as? [[String: Any]])?.first)
        checkEqual(covered["delivered_characters"] as? Int, text.count)
        let newConnection = MeetingConnector(paths: paths)
        checkEqual((try newConnection.call("retrieval_coverage", arguments: ["snapshot": snapshot])["counts"] as? [String: Int])?["unread"], 2)
        checkEqual(try Data(contentsOf: TranscriptMetadata.metadataURL(paths: paths)), original)
        checkEqual(try String(contentsOf: paths.transcripts.appendingPathComponent(meetings[0].transcriptPath!), encoding: .utf8), text)
    }

    func testConnectorChangedMissingAndUnsafeSources() throws {
        var meetings = try connectorFixture(); let connector = MeetingConnector(paths: paths)
        var snapshot = try unwrap(connector.call("list_projects", arguments: [:])["snapshot"] as? String)
        checkThrows(try connector.call("read_transcript", arguments: ["meeting_id": "m0"]))
        for arguments: [String: Any] in [["offset": -1], ["limit": true], ["limit": 2.5], ["limit": 101], ["project_id": "missing"], ["snapshot": "stale"], ["path": "/etc/passwd"]] {
            checkThrows(try connector.call("list_meetings", arguments: arguments))
        }
        _ = try connector.call("read_transcript", arguments: ["meeting_id": "m0", "snapshot": snapshot, "limit": 10])
        checkEqual((try connector.call("retrieval_coverage", arguments: ["snapshot": snapshot])["counts"] as? [String: Int])?["partial"], 1)
        let source = paths.transcripts.appendingPathComponent("Meeting 0.txt")
        try Data("Changed".utf8).write(to: source)
        checkThrows(try connector.call("read_transcript", arguments: ["meeting_id": "m0", "snapshot": snapshot]))
        try fm.removeItem(at: paths.transcripts.appendingPathComponent("Meeting 1.txt"))
        let search = try connector.call("search_meetings", arguments: ["query": "absent"])
        checkEqual((search["unavailable_transcripts"] as? [[String: String]])?.count, 2)
        checkEqual((try connector.call("retrieval_coverage", arguments: ["snapshot": snapshot])["counts"] as? [String: Int])?["unavailable"], 2)
        meetings[0].transcriptPath = "../outside.txt"; try connectorMetadata(meetings)
        checkThrows(try connector.call("list_meetings", arguments: ["snapshot": snapshot]))
        snapshot = try unwrap(connector.call("list_projects", arguments: [:])["snapshot"] as? String)
        checkThrows(try connector.call("read_transcript", arguments: ["meeting_id": "m0", "snapshot": snapshot]))
        meetings = try connectorFixture()
        let outside = root.appendingPathComponent("outside.txt")
        try fm.moveItem(at: source, to: outside)
        try fm.createSymbolicLink(at: source, withDestinationURL: outside)
        snapshot = try unwrap(connector.call("list_projects", arguments: [:])["snapshot"] as? String)
        checkThrows(try connector.call("read_transcript", arguments: ["meeting_id": "m0", "snapshot": snapshot]))
    }

    func testConnectorProtocolAndEmptyHome() throws {
        let absent = Paths(home: root.appendingPathComponent("Never created"))
        let server = MeetingMCPServer(paths: absent)
        func request(_ method: String, _ params: [String: Any] = [:]) throws -> [String: Any] {
            try unwrap(server.handle(JSONSerialization.data(withJSONObject: ["jsonrpc": "2.0", "id": 1, "method": method, "params": params])))
        }
        checkEqual((try request("server/discover")["error"] as? [String: Any])?["code"] as? Int, -32601)
        checkTrue(try request("tools/list")["error"] != nil)
        checkEqual((try request("initialize", ["protocolVersion": "2025-11-25"])["result"] as? [String: Any])?["protocolVersion"] as? String, "2025-11-25")
        checkEqual(((try request("tools/list")["result"] as? [String: Any])?["tools"] as? [[String: Any]])?.count, 5)
        checkEqual((try request("tools/call", ["name": "list_projects"])["result"] as? [String: Any])?["isError"] as? Bool, true)
        checkTrue(try request("tools/call", ["name": "delete_recording"])["error"] != nil)
        checkNil(server.handle(Data("{\"jsonrpc\":\"2.0\",\"method\":\"notifications/initialized\"}".utf8)))
        checkEqual((server.handle(Data("invalid".utf8))?["error"] as? [String: Any])?["code"] as? Int, -32700)
        checkFalse(fm.fileExists(atPath: absent.home.path))
    }

    func testAIConnectionSettingsPreserveOtherClients() throws {
        let executable = "/Users/Test ' ü/Applications/Recordi.app/Contents/MacOS/Recordi"
        let existing: [String: Any] = ["preferences": ["theme": "dark"], "mcpServers": ["other": ["command": "/test/other", "env": ["EXAMPLE": "preserved"]]]]
        let data = try JSONSerialization.data(withJSONObject: existing)
        let updated = try AIConnections.claudeConfiguration(existing: data, executable: executable)
        let result = try unwrap(JSONSerialization.jsonObject(with: updated) as? [String: Any])
        checkEqual(result["preferences"] as? [String: String], ["theme": "dark"])
        let servers = try unwrap(result["mcpServers"] as? [String: [String: Any]])
        checkEqual(servers["recordi"]?["command"] as? String, executable)
        checkEqual(servers["recordi"]?["args"] as? [String], ["--mcp-server"])
        checkEqual(servers["other"]?["env"] as? [String: String], ["EXAMPLE": "preserved"])
        checkEqual(try AIConnections.claudeConfiguration(existing: updated, executable: executable), updated)
        checkThrows(try AIConnections.claudeConfiguration(existing: Data("broken".utf8), executable: executable))
        checkThrows(try AIConnections.claudeConfiguration(existing: Data("{\"mcpServers\":[]}".utf8), executable: executable))
    }
}
