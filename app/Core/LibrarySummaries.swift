import Foundation

extension LibraryStore {
    public func requestSummary(id: String, automatic: Bool = false) throws {
        try locked {
            try transaction {
                var meeting = try requireMeeting(id)
                guard !meeting.transcriptText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                    throw RecordiError("This meeting does not have a readable transcript yet.")
                }
                // Repeated clicks cannot enqueue duplicate simultaneous requests.
                guard meeting.summaryState != "running" else { return }
                if meeting.summaryState == "pending" {
                    if !automatic && meeting.summaryAutomatic { meeting.summaryAutomatic = false; try write(meeting) }
                    return
                }
                meeting.summaryState = "pending"; meeting.summaryAutomatic = automatic
                meeting.summaryError = nil; try write(meeting)
            }
        }
    }
    public func recoverInterruptedSummaries() throws {
        try locked {
            try transaction {
                for var meeting in try allMeetings() where meeting.summaryState == "running" {
                    meeting.summaryState = "pending"; meeting.summaryError = nil; try write(meeting)
                }
            }
        }
    }
    /// Return an admitted automatic request to its durable queue before any network call.
    public func pauseRunningSummary(id: String) throws {
        try locked {
            try transaction {
                var meeting = try requireMeeting(id)
                guard meeting.summaryState == "running", meeting.summaryAutomatic else { return }
                meeting.summaryState = "pending"; meeting.summaryError = nil; try write(meeting)
            }
        }
    }
    public func nextPendingSummary(allowAutomatic: Bool = true) throws -> LibraryMeeting? {
        try locked {
            try transaction {
                guard var meeting = try allMeetings().filter({ $0.summaryState == "pending" && (allowAutomatic || !$0.summaryAutomatic) }).sorted(by: { $0.createdAt < $1.createdAt }).first else { return nil }
                meeting.summaryState = "running"; meeting.summaryError = nil; try write(meeting)
                return meeting
            }
        }
    }
    public func applyEnrichment(id: String, enrichment: LibraryEnrichment, sourceHash: String) throws {
        try locked {
            try transaction {
                var meeting = try requireMeeting(id)
                guard meeting.summaryState == "running", meeting.transcriptHash == sourceHash else {
                    throw RecordiError("The meeting changed while its summary was being generated. Generate it again to use the latest details.")
                }
                if !meeting.manualFields.contains("title"), !enrichment.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    meeting.title = enrichment.title.trimmingCharacters(in: .whitespacesAndNewlines)
                }
                if !meeting.manualFields.contains("summary") {
                    meeting.summary = enrichment.summary
                    meeting.summarySourceHash = sourceHash
                }
                if !meeting.manualFields.contains("description") { meeting.description = enrichment.description }
                if !meeting.manualFields.contains("attendees") { meeting.attendees = Self.uniqueNames(enrichment.attendees) }
                if !meeting.manualFields.contains("tags") { meeting.tags = Self.uniqueNames(enrichment.tags) }
                if !meeting.manualFields.contains("projectID") {
                    // A fresh analysis may no longer support the earlier automatic grouping.
                    meeting.projectID = nil
                    let existingProjects = try allProjects()
                    if let suggested = enrichment.projectID, existingProjects.contains(where: { $0.id == suggested }) {
                        meeting.projectID = suggested
                    } else if let suggestion = enrichment.suggestedProject,
                              !suggestion.evidence.isEmpty, meeting.transcriptText.contains(suggestion.evidence) {
                        let name = suggestion.name.trimmingCharacters(in: .whitespacesAndNewlines)
                        if let existing = existingProjects.first(where: { Self.projectKey($0.name) == Self.projectKey(name) }) {
                            meeting.projectID = existing.id
                        } else if !name.isEmpty, name.count <= 80, existingProjects.count < 200 {
                            let palette = ["#B55235", "#A73D61", "#7656B0", "#486DC4", "#277E9D", "#33836A", "#7B843B", "#A3782C"]
                            let used = Set(existingProjects.map { $0.colorHex.uppercased() })
                            let requested = suggestion.colorHex.uppercased()
                            let color = palette.contains(requested) && !used.contains(requested) ? requested
                                : (palette.first { !used.contains($0) } ?? palette[existingProjects.count % palette.count])
                            let symbols = ["folder.fill", "leaf.fill", "bolt.fill", "sparkles", "lightbulb.fill", "globe",
                                           "heart.fill", "building.2.fill", "paintbrush.fill", "hammer.fill", "book.fill", "flag.fill"]
                            let project = LibraryProject(name: name, colorHex: color,
                                symbol: symbols.contains(suggestion.symbol) ? suggestion.symbol : "folder.fill",
                                notes: String(suggestion.description.prefix(500)))
                            // Already in an enclosing transaction: avoid nested saveProject transactions.
                            try execute("INSERT INTO projects(id,payload) VALUES(?,?)", [project.id, try encode(project)])
                            meeting.projectID = project.id
                        }
                    }
                }
                meeting.mentionedPeople = Self.uniqueNames(enrichment.mentionedPeople)
                // Retain only genuine source excerpts. Quotes are navigation aids, not invented timestamps.
                func checked(_ insights: [LibraryInsight]) -> [LibraryInsight] {
                    insights.map {
                        LibraryInsight(text: $0.text, evidence: !$0.evidence.isEmpty && meeting.transcriptText.contains($0.evidence) ? $0.evidence : "")
                    }
                }
                if !meeting.manualFields.contains("decisions") { meeting.decisions = checked(enrichment.decisions) }
                if !meeting.manualFields.contains("actions") { meeting.actions = checked(enrichment.actions) }
                meeting.summaryState = "complete"; meeting.summaryError = nil
                try write(meeting)
            }
        }
    }
    public func failSummary(id: String, message: String) throws {
        try locked {
            try transaction {
                var meeting = try requireMeeting(id)
                // Do not let a late failure overwrite details changed while a request was running.
                guard meeting.summaryState == "running" else { return }
                meeting.summaryState = "failed"; meeting.summaryError = message; try write(meeting)
            }
        }
    }

    private static func projectKey(_ name: String) -> String {
        name.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: Locale(identifier: "en_US_POSIX"))
            .components(separatedBy: .whitespacesAndNewlines).filter { !$0.isEmpty }.joined(separator: " ")
    }
}
