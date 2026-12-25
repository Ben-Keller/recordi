import Foundation

public struct LibraryProject: Codable, Identifiable, Equatable {
    public var id: String
    public var name: String
    public var colorHex: String
    public var symbol: String
    public var logoFilename: String?
    public var notes: String
    public init(id: String = UUID().uuidString, name: String, colorHex: String = "#487D69",
                symbol: String = "folder.fill", logoFilename: String? = nil, notes: String = "") {
        self.id = id; self.name = name; self.colorHex = colorHex; self.symbol = symbol
        self.logoFilename = logoFilename; self.notes = notes
    }
}

public struct LibraryInsight: Codable, Equatable {
    public var text: String
    public var evidence: String
    public init(text: String, evidence: String = "") { self.text = text; self.evidence = evidence }
}

public struct LibraryProjectSuggestion: Codable, Equatable {
    public var name: String
    public var description: String
    public var colorHex: String
    public var symbol: String
    public var evidence: String
    public init(name: String, description: String, colorHex: String, symbol: String, evidence: String) {
        self.name = name; self.description = description; self.colorHex = colorHex
        self.symbol = symbol; self.evidence = evidence
    }
}

public struct LibraryEnrichment: Codable, Equatable {
    public var title: String
    public var summary: String
    public var projectID: String?
    public var mentionedPeople: [String]
    public var decisions: [LibraryInsight]
    public var actions: [LibraryInsight]
    public var description: String
    public var attendees: [String]
    public var tags: [String]
    public var suggestedProject: LibraryProjectSuggestion?
    public init(title: String, summary: String, projectID: String? = nil, mentionedPeople: [String] = [],
                decisions: [LibraryInsight] = [], actions: [LibraryInsight] = [], description: String = "",
                attendees: [String] = [], tags: [String] = [], suggestedProject: LibraryProjectSuggestion? = nil) {
        self.title = title; self.summary = summary; self.projectID = projectID
        self.mentionedPeople = mentionedPeople; self.decisions = decisions; self.actions = actions
        self.description = description; self.attendees = attendees; self.tags = tags; self.suggestedProject = suggestedProject
    }
}

public struct LibraryMeeting: Codable, Identifiable, Equatable {
    public var id: String
    public var title: String
    public var description: String
    public var tags: [String]
    public var recordedAt: Date
    public var duration: Double?
    public var audioPath: String?
    public var transcriptPath: String?
    public var transcriptText: String
    public var transcriptHash: String
    public var projectID: String?
    public var isPinned: Bool
    public var attendees: [String]
    public var context: String
    public var summary: String?
    public var decisions: [LibraryInsight]
    public var actions: [LibraryInsight]
    public var mentionedPeople: [String]
    public var summarySourceHash: String?
    public var summaryState: String
    public var summaryAutomatic: Bool
    public var summaryError: String?
    public var manualFields: Set<String>
    public var createdAt: Date
    public var sourceWarning: String?
    // Files can be renamed without changing the meeting's UUID or user-entered details.
    public var audioIdentity: String?
    public var transcriptIdentity: String?
    public var audioStamp: String?
    public var transcriptStamp: String?
    public var originalStem: String?
    public var summaryIsStale: Bool { summary != nil && summarySourceHash != transcriptHash }
    public init(id: String = UUID().uuidString, title: String, recordedAt: Date = Date(),
                duration: Double? = nil, audioPath: String? = nil, transcriptPath: String? = nil,
                transcriptText: String = "", transcriptHash: String = "", projectID: String? = nil,
                attendees: [String] = [], context: String = "", summary: String? = nil,
                decisions: [LibraryInsight] = [], actions: [LibraryInsight] = [], mentionedPeople: [String] = [],
                summarySourceHash: String? = nil, summaryState: String = "none", summaryError: String? = nil,
                manualFields: Set<String> = [], createdAt: Date = Date(), description: String = "", tags: [String] = [],
                summaryAutomatic: Bool = false, isPinned: Bool = false) {
        self.id = id; self.title = title; self.recordedAt = recordedAt; self.duration = duration
        self.audioPath = audioPath; self.transcriptPath = transcriptPath
        self.transcriptText = transcriptText; self.transcriptHash = transcriptHash
        self.projectID = projectID; self.attendees = attendees; self.context = context; self.summary = summary
        self.decisions = decisions; self.actions = actions; self.mentionedPeople = mentionedPeople
        self.summarySourceHash = summarySourceHash; self.summaryState = summaryState; self.summaryError = summaryError
        self.manualFields = manualFields; self.createdAt = createdAt
        self.description = description; self.tags = tags
        self.summaryAutomatic = summaryAutomatic
        self.isPinned = isPinned
    }
    private enum CodingKeys: String, CodingKey {
        case id, title, description, tags, recordedAt, duration, audioPath, transcriptPath, transcriptText, transcriptHash
        case projectID, isPinned, attendees, context, summary, decisions, actions, mentionedPeople, summarySourceHash, summaryState
        case summaryError, summaryAutomatic, manualFields, createdAt, sourceWarning, audioIdentity, transcriptIdentity, audioStamp, transcriptStamp, originalStem
    }
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        title = try c.decode(String.self, forKey: .title)
        description = try c.decodeIfPresent(String.self, forKey: .description) ?? ""
        tags = try c.decodeIfPresent([String].self, forKey: .tags) ?? []
        recordedAt = try c.decode(Date.self, forKey: .recordedAt)
        duration = try c.decodeIfPresent(Double.self, forKey: .duration)
        audioPath = try c.decodeIfPresent(String.self, forKey: .audioPath)
        transcriptPath = try c.decodeIfPresent(String.self, forKey: .transcriptPath)
        transcriptText = try c.decode(String.self, forKey: .transcriptText)
        transcriptHash = try c.decode(String.self, forKey: .transcriptHash)
        projectID = try c.decodeIfPresent(String.self, forKey: .projectID)
        isPinned = try c.decodeIfPresent(Bool.self, forKey: .isPinned) ?? false
        attendees = try c.decode([String].self, forKey: .attendees)
        context = try c.decode(String.self, forKey: .context)
        summary = try c.decodeIfPresent(String.self, forKey: .summary)
        decisions = try c.decode([LibraryInsight].self, forKey: .decisions)
        actions = try c.decode([LibraryInsight].self, forKey: .actions)
        mentionedPeople = try c.decode([String].self, forKey: .mentionedPeople)
        summarySourceHash = try c.decodeIfPresent(String.self, forKey: .summarySourceHash)
        summaryState = try c.decode(String.self, forKey: .summaryState)
        summaryAutomatic = try c.decodeIfPresent(Bool.self, forKey: .summaryAutomatic) ?? false
        summaryError = try c.decodeIfPresent(String.self, forKey: .summaryError)
        manualFields = try c.decode(Set<String>.self, forKey: .manualFields)
        // Before automatic people extraction, every saved attendee was entered by the user.
        if !c.contains(.description), !attendees.isEmpty { manualFields.insert("attendees") }
        createdAt = try c.decode(Date.self, forKey: .createdAt)
        sourceWarning = try c.decodeIfPresent(String.self, forKey: .sourceWarning)
        audioIdentity = try c.decodeIfPresent(String.self, forKey: .audioIdentity)
        transcriptIdentity = try c.decodeIfPresent(String.self, forKey: .transcriptIdentity)
        audioStamp = try c.decodeIfPresent(String.self, forKey: .audioStamp)
        transcriptStamp = try c.decodeIfPresent(String.self, forKey: .transcriptStamp)
        originalStem = try c.decodeIfPresent(String.self, forKey: .originalStem)
    }
}

public struct LibraryArchive: Codable {
    public var meetings: [LibraryMeeting]
    public var projects: [LibraryProject]
    public init(meetings: [LibraryMeeting], projects: [LibraryProject]) {
        self.meetings = meetings; self.projects = projects
    }
}
