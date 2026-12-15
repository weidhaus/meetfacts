import Foundation

/// A place finished meetings are sent: a folder (an Obsidian vault, say), a
/// Slack channel, a Notion database, or any URL that takes a webhook.
///
/// Nothing leaves the Mac unless one of these was added in Settings › Export.
/// Each one says on its own what it sends and for which meetings, rather than
/// one global "send everything everywhere" switch: a sales call belongs in the
/// CRM's channel, a one-to-one in nobody's.
///
/// Stored in config.json under "exports". Secrets — a Slack hook URL, a Notion
/// token, a webhook's signing secret — are not: they go in the keychain
/// (`ExportSecrets`), because config.json is the file people paste into
/// support mails.
struct ExportDestination: Codable, Identifiable, Equatable {
    enum Kind: String, Codable, CaseIterable, Identifiable {
        case folder, slack, notion, webhook

        var id: String { rawValue }

        var label: String {
            switch self {
            case .folder: return "Folder or Obsidian vault"
            case .slack: return "Slack channel"
            case .notion: return "Notion database"
            case .webhook: return "Webhook (Zapier, Make, n8n…)"
            }
        }

        var shortLabel: String {
            switch self {
            case .folder: return "Folder"
            case .slack: return "Slack"
            case .notion: return "Notion"
            case .webhook: return "Webhook"
            }
        }

        var symbol: String {
            switch self {
            case .folder: return "folder"
            case .slack: return "number"
            case .notion: return "doc.richtext"
            case .webhook: return "point.3.connected.trianglepath.dotted"
            }
        }

        /// Writing a file on this Mac is free; anything that leaves it is Pro.
        var needsPro: Bool { self != .folder }

        /// What each kind sends unless told otherwise: everything into notes,
        /// what people act on into a chat.
        var defaultFields: [Field] {
            switch self {
            case .folder, .notion:
                return [.details, .attendees, .overview, .decisions, .actionItems, .keyPoints, .sections, .notes, .transcript]
            case .slack:
                return [.details, .overview, .decisions, .actionItems]
            case .webhook:
                return Field.allCases
            }
        }
    }

    enum Trigger: String, Codable, CaseIterable, Identifiable {
        /// When a meeting is done: after its summary, or after its
        /// transcript when summaries are not automatic.
        case automatic
        /// Only from a session's Send menu.
        case manual

        var id: String { rawValue }
    }

    /// The parts of a meeting a destination can carry, in the order they are
    /// written.
    enum Field: String, Codable, CaseIterable, Identifiable {
        case details, attendees, overview, decisions, actionItems, keyPoints, sections, notes, transcript

        var id: String { rawValue }

        var label: String {
            switch self {
            case .details: return "Date, length and app"
            case .attendees: return "People"
            case .overview: return "Overview"
            case .decisions: return "Decisions"
            case .actionItems: return "Action items"
            case .keyPoints: return "Key points"
            case .sections: return "Template sections"
            case .notes: return "My notes"
            case .transcript: return "Full transcript"
            }
        }
    }

    var id: String = UUID().uuidString
    var name: String
    var kind: Kind
    var enabled = true
    var trigger: Trigger = .automatic
    var rules = ExportRules()
    var fields: [Field]
    /// Action items already ticked off left out.
    var openItemsOnly = false

    // Folder
    var folder: String?
    /// Inside `folder`, e.g. "Meetings/{year}". Empty: straight into it.
    var subfolder = ""
    var fileName = ExportDestination.defaultFileName
    /// People as [[Name]], so Obsidian links each meeting to its people.
    var wikiLinks = true
    var tags: [String] = ["meeting"]

    // Notion: the database's id or link. The token is a secret.
    var notionDatabase: String?

    static let defaultFileName = "{date} {title}"

    init(name: String, kind: Kind) {
        self.name = name
        self.kind = kind
        fields = kind.defaultFields
    }

    /// Read leniently: a key missing from an older file, or one from a
    /// newer Meetfacts this one does not know, keeps its default rather than
    /// dropping the whole destination.
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decodeIfPresent(String.self, forKey: .id) ?? UUID().uuidString
        name = try c.decodeIfPresent(String.self, forKey: .name) ?? ""
        kind = try c.decode(Kind.self, forKey: .kind)
        enabled = try c.decodeIfPresent(Bool.self, forKey: .enabled) ?? true
        trigger = (try? c.decodeIfPresent(Trigger.self, forKey: .trigger)) ?? .automatic
        rules = (try? c.decodeIfPresent(ExportRules.self, forKey: .rules)) ?? ExportRules()
        let raw = try c.decodeIfPresent([String].self, forKey: .fields)
        fields = raw.map { $0.compactMap(Field.init(rawValue:)) } ?? kind.defaultFields
        openItemsOnly = try c.decodeIfPresent(Bool.self, forKey: .openItemsOnly) ?? false
        folder = try c.decodeIfPresent(String.self, forKey: .folder)
        subfolder = try c.decodeIfPresent(String.self, forKey: .subfolder) ?? ""
        fileName = try c.decodeIfPresent(String.self, forKey: .fileName) ?? Self.defaultFileName
        wikiLinks = try c.decodeIfPresent(Bool.self, forKey: .wikiLinks) ?? true
        tags = try c.decodeIfPresent([String].self, forKey: .tags) ?? ["meeting"]
        notionDatabase = try c.decodeIfPresent(String.self, forKey: .notionDatabase)
    }

    func includes(_ field: Field) -> Bool { fields.contains(field) }

    var displayName: String { name.isEmpty ? kind.shortLabel : name }
}

/// Which meetings a destination takes. Every rule that is set must hold;
/// an empty rule holds for every meeting.
struct ExportRules: Codable, Equatable {
    /// Summary template ids or names. "general" stands for a summary written
    /// without one, and for every summary from before templates existed.
    var templates: [String] = []
    /// Any of these in the title.
    var titleIncludes: [String] = []
    /// None of these in the title.
    var titleExcludes: [String] = []
    /// "Zoom", "Google Meet"… as Meetfacts recognised the call.
    var platforms: [String] = []
    /// Any of these among the people in the meeting.
    var people: [String] = []
    var minMinutes = 0
    var needsActionItems = false

    init() {}

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        templates = try c.decodeIfPresent([String].self, forKey: .templates) ?? []
        titleIncludes = try c.decodeIfPresent([String].self, forKey: .titleIncludes) ?? []
        titleExcludes = try c.decodeIfPresent([String].self, forKey: .titleExcludes) ?? []
        platforms = try c.decodeIfPresent([String].self, forKey: .platforms) ?? []
        people = try c.decodeIfPresent([String].self, forKey: .people) ?? []
        minMinutes = try c.decodeIfPresent(Int.self, forKey: .minMinutes) ?? 0
        needsActionItems = try c.decodeIfPresent(Bool.self, forKey: .needsActionItems) ?? false
    }

    var isEmpty: Bool { self == ExportRules() }

    /// Whether `meeting` passes, and if not, the first rule that stopped it —
    /// in words, for the Send menu and the log.
    func refusal(for meeting: ExportMeeting) -> String? {
        let title = meeting.title
        if !templates.isEmpty {
            let wanted = Set(templates.map(Self.fold))
            let has = [meeting.templateID, meeting.templateName].compactMap { $0 }.map(Self.fold)
            if !has.contains(where: wanted.contains) { return "not a \(templates.joined(separator: " or ")) summary" }
        }
        if !titleIncludes.isEmpty, !titleIncludes.contains(where: { Self.contains(title, $0) }) {
            return "title has none of \(Self.list(titleIncludes))"
        }
        if let hit = titleExcludes.first(where: { Self.contains(title, $0) }) {
            return "title has “\(hit)”"
        }
        if !platforms.isEmpty {
            guard let platform = meeting.platform,
                platforms.contains(where: { Self.contains(platform, $0) })
            else { return "not a \(platforms.joined(separator: " or ")) call" }
        }
        if !people.isEmpty {
            let names = meeting.people
            if !people.contains(where: { want in names.contains { Self.contains($0, want) } }) {
                return "none of \(Self.list(people)) took part"
            }
        }
        if minMinutes > 0, (meeting.duration ?? 0) < TimeInterval(minMinutes * 60) {
            return "shorter than \(minMinutes) min"
        }
        if needsActionItems, meeting.summary?.actionItems.isEmpty ?? true {
            return "no action items"
        }
        return nil
    }

    /// The rules in a line, for the destination's row in Settings.
    var description: String {
        var parts: [String] = []
        if !templates.isEmpty { parts.append(templates.joined(separator: ", ")) }
        if !titleIncludes.isEmpty { parts.append("title has \(Self.list(titleIncludes))") }
        if !titleExcludes.isEmpty { parts.append("not \(Self.list(titleExcludes))") }
        if !platforms.isEmpty { parts.append(platforms.joined(separator: ", ")) }
        if !people.isEmpty { parts.append("with \(people.joined(separator: ", "))") }
        if minMinutes > 0 { parts.append("\(minMinutes) min or longer") }
        if needsActionItems { parts.append("with action items") }
        return parts.isEmpty ? "Every meeting" : parts.joined(separator: " · ")
    }

    static func fold(_ text: String) -> String {
        text.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
            .trimmingCharacters(in: .whitespaces)
    }

    private static func contains(_ haystack: String, _ needle: String) -> Bool {
        let n = needle.trimmingCharacters(in: .whitespaces)
        return !n.isEmpty && haystack.range(of: n, options: [.caseInsensitive, .diacriticInsensitive]) != nil
    }

    private static func list(_ words: [String]) -> String {
        words.map { "“\($0)”" }.joined(separator: ", ")
    }

    /// A comma-separated field, as typed, into its words.
    static func words(_ text: String) -> [String] {
        text.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
    }
}

extension Config {
    /// The destinations, in the order they were added. One that cannot be
    /// read is skipped, not fatal: the rest still send.
    static func exportDestinations() -> [ExportDestination] {
        guard let array = load()?["exports"] as? [Any] else { return [] }
        return array.compactMap { item in
            guard let data = try? JSONSerialization.data(withJSONObject: item) else { return nil }
            return try? JSONDecoder().decode(ExportDestination.self, from: data)
        }
    }

    static func setExportDestinations(_ destinations: [ExportDestination]) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let data = try encoder.encode(destinations)
        let object = try JSONSerialization.jsonObject(with: data)
        try set("exports", to: object)
    }
}
