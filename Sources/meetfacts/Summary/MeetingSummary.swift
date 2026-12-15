import Foundation

/// The structured read-out of a meeting.
///
/// Typed rather than prose so the parts people actually act on — decisions and
/// action items — can be rendered, counted, and fed to a hook, instead of
/// being buried in a paragraph.
struct MeetingSummary: Codable, Equatable {
    struct ActionItem: Codable, Equatable {
        let task: String
        /// Speaker label or attendee name, when the transcript makes it clear.
        let owner: String?
        /// Ticked off.
        var done: Bool = false
        /// The Reminders item this was pushed to, when it was. Recorded so a
        /// second push cannot duplicate it, and so ticking here can tick
        /// there.
        var reminderID: String? = nil

        init(task: String, owner: String?, done: Bool = false, reminderID: String? = nil) {
            self.task = task
            self.owner = owner
            self.done = done
            self.reminderID = reminderID
        }

        /// Decoded leniently, because every summary written before this
        /// existed has no `done` key — and a missing tick must not make the
        /// whole summary unreadable.
        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            task = try c.decode(String.self, forKey: .task)
            owner = try c.decodeIfPresent(String.self, forKey: .owner)
            done = try c.decodeIfPresent(Bool.self, forKey: .done) ?? false
            reminderID = try c.decodeIfPresent(String.self, forKey: .reminderID)
        }
    }

    /// A short name the model suggested for this meeting. Used to name the
    /// session when nothing better exists — never to overwrite a calendar
    /// title or a name someone typed.
    var title: String? = nil
    var overview: String
    var keyPoints: [String] = []
    var decisions: [String] = []
    var actionItems: [ActionItem] = []
    /// Which engine produced this, so a summary is never mistaken for a
    /// transcript — one is a record, the other is a guess.
    var engine: String = ""
    var generatedAt: Date = Date()
    /// How much of the meeting the engine actually read, when it read less
    /// than all of it. Nil for a summary of the whole transcript.
    var coverage: Coverage? = nil
    /// The host that wrote it when that was not this Mac (an oMLX server
    /// elsewhere); nil for a summary written here.
    var ranOn: String? = nil
    /// The template it was written with (`SummaryTemplate.id`), and its name
    /// then, so anything routing on it needs no lookup. Nil: written before
    /// templates, which is General.
    var template: String? = nil
    var templateName: String? = nil
    /// The template's own sections, in its order.
    var sections: [Section] = []
    /// The page's blocks in the template's order, with its headings. Nil is
    /// the order every summary had before templates.
    var layout: [Block]? = nil
    /// The questions the person typed during the meeting ("?" notes), each
    /// answered from the transcript or marked unanswered.
    var answers: [Answer] = []

    struct Section: Codable, Equatable {
        var title: String
        var items: [String] = []
        /// For a paragraph section.
        var text: String? = nil

        var isEmpty: Bool { items.isEmpty && (text ?? "").isEmpty }
    }

    struct Block: Codable, Equatable {
        /// A `SummaryTemplate.Section.Kind`'s raw value.
        var kind: String
        var title: String
    }

    struct Answer: Codable, Equatable {
        var question: String
        /// Nil when the meeting did not answer it — said, not guessed.
        var answer: String?
    }

    static let defaultLayout = [
        Block(kind: "decisions", title: "Decisions"), Block(kind: "actionItems", title: "Action Items"),
        Block(kind: "keyPoints", title: "Key Points"),
    ]

    /// One block of the page, ready to show: the order and headings the
    /// template set, each with its content. Empty blocks are left out.
    enum Part: Equatable {
        case list(String, [String])
        case paragraph(String, String)
        case actions(String)
    }

    var parts: [Part] {
        var custom = sections.makeIterator()
        var out: [Part] = []
        for block in layout ?? Self.defaultLayout {
            switch block.kind {
            case "decisions": if !decisions.isEmpty { out.append(.list(block.title, decisions)) }
            case "actionItems": if !actionItems.isEmpty { out.append(.actions(block.title)) }
            case "keyPoints": if !keyPoints.isEmpty { out.append(.list(block.title, keyPoints)) }
            default:
                guard let section = custom.next(), !section.isEmpty else { continue }
                if let text = section.text, !text.isEmpty {
                    out.append(.paragraph(section.title, text))
                } else {
                    out.append(.list(section.title, section.items))
                }
            }
        }
        return out
    }

    struct Coverage: Codable, Equatable {
        let coveredSeconds: Int
        let totalSeconds: Int
    }

    /// A title alone is not a summary: it is one line a model guessed, and
    /// showing a page for it would be showing nothing.
    var isEmpty: Bool {
        overview.isEmpty && keyPoints.isEmpty && decisions.isEmpty && actionItems.isEmpty
            && sections.allSatisfy(\.isEmpty)
    }

    /// Readable rendering, written beside transcript.md.
    func rendered(title: String, notes: MeetingNotes? = nil) -> String {
        var out = "# \(title)\n\n"
        if !overview.isEmpty { out += "\(overview)\n\n" }
        for part in parts {
            switch part {
            case .paragraph(let heading, let text):
                out += "## \(heading)\n\n\(text)\n\n"
            case .list(let heading, let items):
                out += "## \(heading)\n\n"
                for item in items { out += "- \(item)\n" }
                out += "\n"
            case .actions(let heading):
                out += "## \(heading)\n\n"
                for a in actionItems {
                    out += "- [\(a.done ? "x" : " ")] \(a.task)"
                    if let owner = a.owner, !owner.isEmpty { out += " — **\(owner)**" }
                    out += "\n"
                }
                out += "\n"
            }
        }
        if !answers.isEmpty {
            out += "## Your Questions\n\n"
            for a in answers {
                out += "- **\(a.question)** \(a.answer ?? "Not answered in the meeting.")\n"
            }
            out += "\n"
        }
        if let notes, !notes.isEmpty {
            out += "## Your Notes\n\n\(notes.markdown)\n"
        }
        out += "---\n\n"
        // The window's words, so the file and the page cannot disagree.
        if let coverage { out += "*\(SessionStore.coverageText(coverage)).*\n\n" }
        out += "*Written by \(engine)\(ranOn.map { " on \($0)" } ?? "")\(templateName.map { ", \($0) template" } ?? ""). Summaries can be wrong — transcript.md is the record.*\n"
        return out
    }

    /// Carry ticks and reminder links across a re-summary.
    ///
    /// A regenerated summary is a different set of sentences from the same
    /// meeting, so an item whose wording survived is the same commitment and
    /// keeps its tick. One the model reworded starts fresh, which is the
    /// honest answer — matching loosely would tick off something nobody did.
    ///
    /// The reminder id travels with it, so a re-summary does not orphan a
    /// reminder and then create a second one beside it.
    func carryingProgress(from old: MeetingSummary) -> MeetingSummary {
        var merged = self
        let previous = Dictionary(
            old.actionItems.map { ($0.task, $0) }, uniquingKeysWith: { first, _ in first })
        for index in merged.actionItems.indices {
            guard let match = previous[merged.actionItems[index].task] else { continue }
            merged.actionItems[index].done = match.done
            merged.actionItems[index].reminderID = match.reminderID
        }
        return merged
    }

    /// Write both files beside the transcript.
    ///
    /// Markdown first, JSON second — the same ordering the transcript uses, so
    /// a crash between the two never leaves the canonical file without its
    /// readable twin.
    func write(to dir: URL, title: String, notes: MeetingNotes? = nil) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        try Data(rendered(title: title, notes: notes ?? MeetingNotes.load(in: dir)).utf8)
            .write(to: dir.appendingPathComponent("summary.md"), options: .atomic)
        try encoder.encode(self)
            .write(to: dir.appendingPathComponent("summary.json"), options: .atomic)
    }
}

/// Anything that can turn a transcript into a summary.
///
/// Mirrors TranscriptionEngine deliberately: the point is that no single
/// backend is load-bearing. Apple Intelligence is unavailable to plenty of
/// people, and a cloud API would contradict the entire premise of this app.
protocol SummaryEngine: Sendable {
    /// Human-readable name, recorded in the summary.
    var name: String { get }
    /// Whether this engine can run right now, and why not if it cannot.
    func availability() async -> SummaryAvailability
    /// Roughly how much transcript fits in one request, in characters.
    var contextBudget: Int { get }
    /// In the template's shape, reading the person's notes alongside.
    func summarize(
        _ text: String, context: MeetingContext?, template: SummaryTemplate, notes: MeetingNotes?
    ) async throws -> MeetingSummary
    /// Terse notes on one part of a transcript too long for one request,
    /// for `summarize` to read in its place (`SummaryPrompt.condense`),
    /// keeping whatever the person's notes from that part point at.
    func condense(_ text: String, notes: MeetingNotes?) async throws -> String
}

enum SummaryAvailability: Equatable {
    case available
    case unavailable(String)

    var isAvailable: Bool { self == .available }
}

/// `errorDescription` is what the window shows: a sentence and what to do.
/// `description` keeps the detail, for the session's log and the terminal.
enum SummaryError: LocalizedError, CustomStringConvertible {
    /// Already a sentence saying why, and what to do (`Summarizer.noEngine`).
    case unavailable(String)
    case badResponse(String)
    /// The model used its whole reply without writing the summary.
    case ranOutOfRoom
    /// oMLX answered with an error of its own, in its own words.
    case server(String)
    /// The trial ended and there is no licence. Distinct from `unavailable`,
    /// which means something is broken — this means nothing is wrong.
    case needsPro

    var errorDescription: String? {
        switch self {
        case .unavailable(let why): return why
        case .badResponse:
            return "The model’s answer couldn’t be read as a summary. Try again; if it keeps happening, "
                + "choose another model under Settings › Summaries."
        case .server(let message): return "oMLX couldn’t write the summary: \(message)"
        case .ranOutOfRoom:
            return "The model used up its whole reply without writing the summary. "
                + "Choose another model under Settings › Summaries, then try again."
        case .needsPro: return "Summaries are part of Meetfacts Pro."
        }
    }

    var description: String {
        switch self {
        // Already the sentence the window shows, and complete for a log too.
        case .unavailable(let why): return why
        case .badResponse(let why): return "could not read the model's reply: \(why)"
        case .server(let message): return "oMLX error: \(message)"
        case .ranOutOfRoom: return "the model reached its reply limit without writing the summary"
        case .needsPro: return "summaries are a Pro feature"
        }
    }
}

extension MeetingSummary {
    /// Every key but the overview may be missing: a summary.json written
    /// before templates has no sections, layout or answers, and must still
    /// open — with the page it always had.
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init(overview: try c.decodeIfPresent(String.self, forKey: .overview) ?? "")
        title = try c.decodeIfPresent(String.self, forKey: .title)
        keyPoints = try c.decodeIfPresent([String].self, forKey: .keyPoints) ?? []
        decisions = try c.decodeIfPresent([String].self, forKey: .decisions) ?? []
        actionItems = try c.decodeIfPresent([ActionItem].self, forKey: .actionItems) ?? []
        engine = try c.decodeIfPresent(String.self, forKey: .engine) ?? ""
        generatedAt = try c.decodeIfPresent(Date.self, forKey: .generatedAt) ?? Date()
        coverage = try c.decodeIfPresent(Coverage.self, forKey: .coverage)
        ranOn = try c.decodeIfPresent(String.self, forKey: .ranOn)
        template = try c.decodeIfPresent(String.self, forKey: .template)
        templateName = try c.decodeIfPresent(String.self, forKey: .templateName)
        sections = try c.decodeIfPresent([Section].self, forKey: .sections) ?? []
        layout = try c.decodeIfPresent([Block].self, forKey: .layout)
        answers = try c.decodeIfPresent([Answer].self, forKey: .answers) ?? []
    }
}

extension SummaryEngine {
    /// General, without notes: what every summary was before templates.
    func summarize(_ text: String, context: MeetingContext?) async throws -> MeetingSummary {
        try await summarize(text, context: context, template: .general, notes: nil)
    }

    func condense(_ text: String) async throws -> String { try await condense(text, notes: nil) }
}
