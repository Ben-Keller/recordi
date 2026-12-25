import Foundation

extension LibraryStore {
    /// Fields are marked manual only when their value actually changes. AI refreshes keep those changes.
    public func updateDetails(id: String, title: String, projectID: String?, attendees: [String],
                              context: String, summary: String?, description: String? = nil, tags: [String]? = nil,
                              decisions: [String]? = nil, actions: [String]? = nil) throws {
        try locked {
            try transaction {
                var meeting = try requireMeeting(id)
                try edit(&meeting, title: title, projectID: projectID, attendees: attendees, context: context, summary: summary,
                         description: description ?? meeting.description, tags: tags ?? meeting.tags,
                         decisions: decisions, actions: actions)
                try write(meeting)
            }
        }
    }
    /// A form may stay open while a summary finishes. Apply only the user's edits relative to
    /// the form's original snapshot, so unchanged fields keep their latest database values.
    public func updateDetails(from original: LibraryMeeting, title: String, projectID: String?,
                              attendees: [String], context: String, summary: String?,
                              description: String? = nil, tags: [String]? = nil,
                              decisions: [String]? = nil, actions: [String]? = nil) throws {
        try locked {
            try transaction {
                var current = try requireMeeting(original.id)
                let cleanTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
                let people = Self.uniqueNames(attendees)
                let cleanDescription = description?.trimmingCharacters(in: .whitespacesAndNewlines)
                let cleanTags = tags.map(Self.uniqueNames)
                try edit(&current,
                         title: cleanTitle == original.title ? current.title : cleanTitle,
                         projectID: projectID == original.projectID ? current.projectID : projectID,
                         attendees: people == original.attendees ? current.attendees : people,
                         context: context == original.context ? current.context : context,
                         summary: summary == original.summary ? current.summary : summary,
                         description: cleanDescription == nil || cleanDescription == original.description ? current.description : cleanDescription!,
                         tags: cleanTags == nil || cleanTags == original.tags ? current.tags : cleanTags!,
                         decisions: decisions.map(Self.uniqueNames) == original.decisions.map(\.text) ? nil : decisions,
                         actions: actions.map(Self.uniqueNames) == original.actions.map(\.text) ? nil : actions)
                try write(current)
            }
        }
    }
    /// Pins are a local user choice. Read the latest row so queued clicks and AI results cannot
    /// overwrite one another, and leave all meeting details and summary state untouched.
    public func togglePin(id: String) throws {
        try locked {
            try transaction {
                var meeting = try requireMeeting(id)
                meeting.isPinned.toggle()
                try write(meeting)
            }
        }
    }
    /// Moving a meeting between projects changes only that association, even while AI finishes.
    public func assignProject(id: String, projectID: String?) throws {
        try locked {
            try transaction {
                var meeting = try requireMeeting(id)
                if let projectID, try !allProjects().contains(where: { $0.id == projectID }) {
                    throw RecordiError("That project no longer exists.")
                }
                meeting.projectID = projectID
                meeting.manualFields.insert("projectID")
                try write(meeting)
            }
        }
    }
    private func edit(_ meeting: inout LibraryMeeting, title: String, projectID: String?,
                      attendees: [String], context: String, summary: String?, description: String, tags: [String],
                      decisions: [String]?, actions: [String]?) throws {
        let cleanTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanTitle.isEmpty else { throw RecordiError("Give the meeting a title.") }
        if let projectID, try !allProjects().contains(where: { $0.id == projectID }) {
            throw RecordiError("That project no longer exists.")
        }
        let people = Self.uniqueNames(attendees)
        let cleanDescription = description.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanTags = Self.uniqueNames(tags)
        if cleanTitle != meeting.title { meeting.title = cleanTitle; meeting.manualFields.insert("title") }
        if projectID != meeting.projectID { meeting.projectID = projectID; meeting.manualFields.insert("projectID") }
        if cleanDescription != meeting.description { meeting.description = cleanDescription; meeting.manualFields.insert("description") }
        if cleanTags != meeting.tags { meeting.tags = cleanTags; meeting.manualFields.insert("tags") }
        func editedInsights(_ texts: [String], existing: [LibraryInsight]) -> [LibraryInsight] {
            Self.uniqueNames(texts).map { text in existing.first(where: { $0.text == text }) ?? LibraryInsight(text: text) }
        }
        if let decisions, Self.uniqueNames(decisions) != meeting.decisions.map(\.text) {
            meeting.decisions = editedInsights(decisions, existing: meeting.decisions); meeting.manualFields.insert("decisions")
        }
        if let actions, Self.uniqueNames(actions) != meeting.actions.map(\.text) {
            meeting.actions = editedInsights(actions, existing: meeting.actions); meeting.manualFields.insert("actions")
        }
        if people != meeting.attendees { meeting.manualFields.insert("attendees") }
        if context != meeting.context || people != meeting.attendees {
            meeting.context = context; meeting.attendees = people
            meeting.summaryState = "none"; meeting.summarySourceHash = nil; meeting.summaryError = nil
        }
        if summary != meeting.summary {
            meeting.summary = summary?.trimmingCharacters(in: .whitespacesAndNewlines)
            meeting.manualFields.insert("summary"); meeting.summarySourceHash = meeting.transcriptHash
        }
    }
    static func uniqueNames(_ names: [String]) -> [String] {
        var seen = Set<String>()
        return names.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter {
            !$0.isEmpty && seen.insert($0.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: .current)).inserted
        }
    }
}
