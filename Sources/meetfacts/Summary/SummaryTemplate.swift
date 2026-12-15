import Foundation

/// The shape a summary takes: which sections it has, in what order, and what
/// belongs in each.
///
/// Sections rather than one free-text prompt, because a free-text prompt is
/// how every other tool does it and how every other tool ends up with
/// summaries that come back in a different shape each time. A section is a
/// heading, a sentence on what belongs under it, and a shape (bullets or a
/// paragraph); the model fills slots it was given rather than inventing a
/// layout. Decisions and action items stay typed whatever the template, so
/// ticking, Reminders and anything reading summary.json keep working.
///
/// Built-ins live in code. A template is also a JSON file in
/// `~/Library/Application Support/Meetfacts/Templates/<id>.json` — written by
/// Settings › Summaries, or by hand, or copied from someone else — and a file
/// with a built-in's id replaces that built-in.
struct SummaryTemplate: Codable, Equatable, Identifiable, Sendable {
    struct Section: Codable, Equatable, Sendable {
        enum Kind: String, Codable, CaseIterable, Sendable {
            /// Typed: settled outcomes (`MeetingSummary.decisions`).
            case decisions
            /// Typed: commitments with owners, tickable, sent to Reminders.
            case actionItems
            /// `MeetingSummary.keyPoints`, under the template's heading.
            case keyPoints
            /// A list of the template's own.
            case bullets
            /// A few sentences of the template's own.
            case paragraph

            var label: String {
                switch self {
                case .decisions: return "Decisions"
                case .actionItems: return "Action items"
                case .keyPoints: return "Key points"
                case .bullets: return "List"
                case .paragraph: return "Paragraph"
                }
            }
        }

        var kind: Kind
        var title: String
        /// What belongs here, said to the model. Empty for the typed kinds
        /// means their usual rule.
        var prompt: String

        init(_ kind: Kind, _ title: String, _ prompt: String = "") {
            self.kind = kind
            self.title = title
            self.prompt = prompt
        }

        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            // A hand-written file that names a kind this version does not
            // know gets a list, rather than failing the whole template.
            kind = (try? c.decode(Kind.self, forKey: .kind)) ?? .bullets
            title = try c.decodeIfPresent(String.self, forKey: .title) ?? ""
            prompt = try c.decodeIfPresent(String.self, forKey: .prompt) ?? ""
        }
    }

    var id: String
    var name: String
    /// One line on what it is for, shown in pickers.
    var about: String = ""
    /// Said to the model on top of the section rules: tone, length, what to
    /// leave out. "Write for my manager", "No names", "Keep it to 150 words".
    var instructions: String = ""
    /// What the overview paragraph should say; empty means the usual one.
    var overview: String = ""
    var sections: [Section] = []
    /// Picked automatically when the meeting's title contains one of these
    /// (case and accents ignored, whole words). Empty: picked only by hand.
    var keywords: [String] = []

    init(
        id: String, name: String, about: String = "", instructions: String = "", overview: String = "",
        sections: [Section], keywords: [String] = []
    ) {
        self.id = id
        self.name = name
        self.about = about
        self.instructions = instructions
        self.overview = overview
        self.sections = sections
        self.keywords = keywords
    }

    /// Lenient, because people write these by hand: anything missing but the
    /// name falls back to something that works.
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        name = try c.decode(String.self, forKey: .name)
        id = try c.decodeIfPresent(String.self, forKey: .id) ?? Self.slug(name)
        about = try c.decodeIfPresent(String.self, forKey: .about) ?? ""
        instructions = try c.decodeIfPresent(String.self, forKey: .instructions) ?? ""
        overview = try c.decodeIfPresent(String.self, forKey: .overview) ?? ""
        sections = try c.decodeIfPresent([Section].self, forKey: .sections) ?? Self.general.sections
        keywords = try c.decodeIfPresent([String].self, forKey: .keywords) ?? []
    }

    var isBuiltIn: Bool { Self.builtIns.contains { $0.id == id } }

    /// An id from a name: lowercase ASCII words joined by hyphens, so it is a
    /// safe file name and a stable key for anything routing on it.
    static func slug(_ name: String) -> String {
        let folded = name.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: nil)
        let words = folded.lowercased().split { !($0.isASCII && ($0.isLetter || $0.isNumber)) }
        let slug = words.joined(separator: "-")
        return slug.isEmpty ? "template" : String(slug.prefix(48))
    }
}

// MARK: - Where templates come from

extension SummaryTemplate {
    static var folder: URL {
        if let override = ProcessInfo.processInfo.environment["MEETFACTS_TEMPLATES"], !override.isEmpty {
            return URL(fileURLWithPath: (override as NSString).expandingTildeInPath, isDirectory: true)
        }
        return FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/Meetfacts/Templates", isDirectory: true)
    }

    /// Built-ins first, in their order, each replaced by a file of the same
    /// id; then the user's own, by name. A file that does not parse is left
    /// out rather than taking the others with it.
    static func all(in folder: URL = folder) -> [SummaryTemplate] {
        let files = ((try? FileManager.default.contentsOfDirectory(
            at: folder, includingPropertiesForKeys: nil)) ?? [])
            .filter { $0.pathExtension == "json" }
        var own: [String: SummaryTemplate] = [:]
        for file in files {
            guard let data = try? Data(contentsOf: file),
                var template = try? JSONDecoder().decode(SummaryTemplate.self, from: data)
            else { continue }
            // The file's name is the id: renaming a file is how someone would
            // expect to rename a template's key, and two files cannot clash.
            template.id = file.deletingPathExtension().lastPathComponent
            own[template.id] = template
        }
        let builtIn = builtIns.map { own.removeValue(forKey: $0.id) ?? $0 }
        return builtIn + own.values.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    static func named(_ id: String, in folder: URL = folder) -> SummaryTemplate? {
        all(in: folder).first { $0.id == id }
    }

    func save(in folder: URL = Self.folder) throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        try encoder.encode(self).write(to: folder.appendingPathComponent("\(id).json"), options: .atomic)
    }

    /// Delete a template of the user's, or the change to a built-in (which
    /// brings the built-in back).
    static func remove(_ id: String, in folder: URL = folder) throws {
        let file = folder.appendingPathComponent("\(id).json")
        guard FileManager.default.fileExists(atPath: file.path) else { return }
        try FileManager.default.removeItem(at: file)
    }

    static func isEdited(_ id: String, in folder: URL = folder) -> Bool {
        FileManager.default.fileExists(atPath: folder.appendingPathComponent("\(id).json").path)
    }

    /// An id not yet taken, for a copy or a new template.
    static func freeID(for name: String, in folder: URL = folder) -> String {
        let base = slug(name)
        let taken = Set(all(in: folder).map(\.id))
        if !taken.contains(base) { return base }
        var n = 2
        while taken.contains("\(base)-\(n)") { n += 1 }
        return "\(base)-\(n)"
    }
}

// MARK: - Which template a session gets

extension SummaryTemplate {
    /// Why a session got the template it got, so the page can say so — a
    /// template picked silently is indistinguishable from a bug.
    enum Reason: Equatable, Sendable {
        /// Chosen for this session, by hand or on the command line.
        case chosen
        /// This meeting's title was remembered with the template.
        case remembered(String)
        /// The title contains one of the template's keywords.
        case keyword(String)
        /// Settings › Summaries' default.
        case standard

        var sentence: String? {
            switch self {
            case .chosen, .standard: return nil
            case .remembered(let title): return "Used for every meeting called “\(title)”"
            case .keyword(let word): return "Picked because the title says “\(word)”"
            }
        }
    }

    /// A session's choice, by hand: `template.txt` beside the audio, as
    /// `name.txt` holds a typed name — it travels with the recording.
    static func choiceURL(in dir: URL) -> URL { dir.appendingPathComponent("template.txt") }

    static func choice(in dir: URL) -> String? {
        guard let text = try? String(contentsOf: choiceURL(in: dir), encoding: .utf8) else { return nil }
        let id = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return id.isEmpty ? nil : id
    }

    static func setChoice(_ id: String?, in dir: URL) throws {
        let url = choiceURL(in: dir)
        if let id {
            try Data((id + "\n").utf8).write(to: url, options: .atomic)
        } else if FileManager.default.fileExists(atPath: url.path) {
            try FileManager.default.removeItem(at: url)
        }
    }

    /// The template a session is summarized with, and why.
    ///
    /// In order: what was chosen for it; what its meeting title was
    /// remembered with; a keyword in its title, when automatic picking is
    /// on; the default. A choice naming a template that has since been
    /// deleted falls through rather than failing the summary.
    static func resolve(
        chosen: String?, title: String?, templates: [SummaryTemplate] = all(),
        remembered: [String: String] = Config.summaryTemplateTitles(),
        automatic: Bool = Config.summaryTemplateAutomatic(),
        standard: String? = Config.summaryTemplateDefault()
    ) -> (template: SummaryTemplate, reason: Reason) {
        func find(_ id: String?) -> SummaryTemplate? { id.flatMap { id in templates.first { $0.id == id } } }
        if let template = find(chosen) { return (template, .chosen) }
        if let title, !title.isEmpty {
            let key = titleKey(title)
            if let template = find(remembered[key]) { return (template, .remembered(title)) }
            if automatic, let (template, word) = keywordMatch(title, templates) {
                return (template, .keyword(word))
            }
        }
        return (find(standard) ?? find(general.id) ?? general, .standard)
    }

    static func resolve(session dir: URL, chosen: String? = nil) -> (template: SummaryTemplate, reason: Reason) {
        let session = SessionStore.load(dir: dir)
        return resolve(chosen: chosen ?? choice(in: dir), title: session.meeting?.title ?? session.name)
    }

    /// How a title is remembered: folded, so "Weekly Sync" and "weekly sync "
    /// are one meeting.
    static func titleKey(_ title: String) -> String {
        title.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: nil)
            .lowercased().trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// The template whose keyword is the longest whole word or phrase of the
    /// title; ties go to the earlier template. Whole words, because "retro"
    /// must not pick the retrospective for "Retrofit pricing", and longest,
    /// because "Job interview" is a job interview before it is an interview.
    static func keywordMatch(_ title: String, _ templates: [SummaryTemplate]) -> (SummaryTemplate, String)? {
        let words = phrase(title)
        var best: (SummaryTemplate, String, Int)?
        for template in templates {
            for keyword in template.keywords {
                let key = phrase(keyword)
                guard key.count > 2, words.contains(key), key.count > (best?.2 ?? 0) else { continue }
                best = (template, keyword, key.count)
            }
        }
        return best.map { ($0.0, $0.1) }
    }

    /// Words separated by single spaces, with a space either side, so a
    /// phrase is found only on word boundaries. Hyphens split words: a
    /// keyword "kick-off" and a title "Kick off" are the same words.
    static func phrase(_ text: String) -> String {
        // ":" stays inside a word ("1:1") and goes at its edges ("Interview:").
        " " + titleKey(text).split { !($0.isLetter || $0.isNumber || $0 == ":") }
            .map { $0.trimmingCharacters(in: CharacterSet(charactersIn: ":")) }.filter { !$0.isEmpty }
            .joined(separator: " ") + " "
    }
}

// MARK: - Built-ins

extension SummaryTemplate {
    /// Today's summary, unchanged: overview, decisions, action items, notes.
    static let general = SummaryTemplate(
        id: "general", name: "General",
        about: "Any meeting: what it was about, what was decided, who does what.",
        sections: [
            Section(.decisions, "Decisions"),
            Section(.actionItems, "Action Items"),
            Section(.keyPoints, "Key Points", "the points worth remembering"),
        ])

    /// Written for Meetfacts from how each kind of meeting is followed up,
    /// not copied: section lists of open meeting-note projects (Meetily,
    /// Char, Zoom's and Granola's published examples) were read for what
    /// people ask of each kind, and every list here keeps decisions and
    /// commitments typed. Keywords include German, because so do the people
    /// using it.
    static let builtIns: [SummaryTemplate] = [
        general,
        SummaryTemplate(
            id: "one-on-one", name: "One-on-One",
            about: "Manager and report, mentor and mentee: how they are, what they need, what changes.",
            instructions: "Write it so both people could read it. Keep personal matters to what was said plainly; leave out anything said in passing about third parties.",
            overview: "one or two sentences on how things stand for the person, in their own terms",
            sections: [
                Section(.bullets, "How It’s Going", "wins, worries, workload and mood as the person described them"),
                Section(.bullets, "Feedback", "feedback given in either direction, specific rather than general"),
                Section(.bullets, "Growth", "goals, skills, career topics raised and what was offered"),
                Section(.decisions, "Agreed"),
                Section(.actionItems, "Follow-ups"),
                Section(.bullets, "For Next Time", "topics deferred or to check on next meeting"),
            ],
            keywords: ["1:1", "1on1", "1-on-1", "one-on-one", "one on one", "mitarbeitergespräch", "mitarbeitergesprach", "jahresgespräch", "check-in", "checkin", "mentoring", "coaching"]),
        SummaryTemplate(
            id: "standup", name: "Standup",
            about: "Daily team sync: done, next, blocked. Short.",
            instructions: "Terse. One line per item, grouped by person where the transcript makes clear who said it. No overview beyond one sentence.",
            overview: "one sentence: the state of the team today",
            sections: [
                Section(.bullets, "Done", "finished since the last standup, with who did it"),
                Section(.bullets, "Next", "what each person is working on next"),
                Section(.bullets, "Blocked", "blockers, who is blocked and who can unblock them"),
                Section(.actionItems, "Follow-ups"),
            ],
            keywords: ["standup", "stand-up", "daily", "daily scrum", "scrum", "huddle"]),
        SummaryTemplate(
            id: "project-status", name: "Project Status",
            about: "Recurring project or team sync: progress, risks, decisions, owners.",
            overview: "two sentences: where the project stands and whether it is on track",
            sections: [
                Section(.bullets, "Progress", "what moved since last time, by workstream"),
                Section(.bullets, "Risks and Blockers", "each with its impact and who is handling it"),
                Section(.decisions, "Decisions"),
                Section(.actionItems, "Action Items"),
                Section(.bullets, "Open Questions", "raised but not settled, and who will settle them"),
            ],
            keywords: ["sync", "status", "weekly", "jour fixe", "jourfixe", "steering", "statusmeeting", "abstimmung"]),
        SummaryTemplate(
            id: "sales-call", name: "Sales Call",
            about: "Discovery or demo with a prospect: their problem, fit, objections, next step.",
            instructions: "Write from the seller's side (“me” is the seller). Use the prospect's own words for their problems where you can. Never infer a budget, a date or a decision-maker the transcript does not state.",
            overview: "two sentences: who the prospect is, what they need and how the call ended",
            sections: [
                Section(.bullets, "Their Situation", "the prospect's current setup, team and process as they described it"),
                Section(.bullets, "Pain Points", "problems they named, and what each costs them, in their words"),
                Section(.bullets, "What They Need", "requirements, must-haves and success criteria"),
                Section(.bullets, "Budget, Timing and Decision", "budget, timeline, who decides and how, only as stated"),
                Section(.bullets, "Objections and Concerns", "hesitations raised and how they were answered, or that they were not"),
                Section(.bullets, "Competitors and Alternatives", "other vendors, tools or doing nothing, as mentioned"),
                Section(.bullets, "Buying Signals", "statements showing interest or urgency"),
                Section(.actionItems, "Next Steps"),
            ],
            keywords: ["discovery", "demo", "sales", "prospect", "pitch", "intro call", "erstgespräch", "vertrieb", "angebot", "kundentermin", "qualification"]),
        SummaryTemplate(
            id: "customer-interview", name: "Customer Interview",
            about: "User research or feedback call: problems, workarounds, quotes, requests.",
            instructions: "Separate what the customer said from what they did and from your reading of it. Quote short phrases exactly; do not polish their words. Do not turn a request into a commitment.",
            overview: "two sentences: who they are and the most important thing learned",
            sections: [
                Section(.paragraph, "About Them", "role, context and how they use the product or solve the problem today"),
                Section(.bullets, "Problems", "problems and frustrations, each with how often and how badly it hurts"),
                Section(.bullets, "Workarounds", "what they do today instead, including other tools"),
                Section(.bullets, "Quotes", "short exact quotes worth keeping, with who said them"),
                Section(.bullets, "Requests", "features or changes they asked for, as asked"),
                Section(.bullets, "Surprises", "anything that contradicts what the team assumed"),
                Section(.actionItems, "Follow-ups"),
            ],
            keywords: ["user interview", "customer interview", "user research", "feedback", "usability", "kundeninterview", "nutzerinterview"]),
        SummaryTemplate(
            id: "hiring-interview", name: "Job Interview",
            about: "Interviewing a candidate: evidence per topic, strengths, concerns. No verdict.",
            instructions: "Record evidence, not judgement: what the candidate said and did, with examples. Do not rate, recommend or guess at age, origin, family or health. Leave out anything not relevant to the job.",
            overview: "two sentences: the role and what the interview covered",
            sections: [
                Section(.bullets, "Background", "experience and roles the candidate described"),
                Section(.bullets, "Evidence by Topic", "for each topic or question, what the candidate said or showed, with the example they gave"),
                Section(.bullets, "Strengths", "where the evidence was strong, and the evidence"),
                Section(.bullets, "Concerns to Probe", "gaps or unclear answers worth following up, without judgement"),
                Section(.bullets, "Their Questions", "what the candidate asked and what they were told"),
                Section(.actionItems, "Next Steps"),
            ],
            keywords: ["job interview", "candidate", "hiring", "vorstellungsgespräch", "bewerbungsgespräch", "bewerber", "screening"]),
        SummaryTemplate(
            id: "kickoff", name: "Kickoff",
            about: "Start of a project or engagement: goals, scope, roles, plan.",
            overview: "two sentences: what is being started and what success looks like",
            sections: [
                Section(.bullets, "Goals and Success", "goals and how success will be measured"),
                Section(.bullets, "Scope", "what is in and, as stated, what is out"),
                Section(.bullets, "Roles", "who owns what, and who to go to for what"),
                Section(.bullets, "Timeline", "milestones and dates as stated"),
                Section(.bullets, "Risks and Assumptions", "risks named and assumptions made"),
                Section(.decisions, "Decisions"),
                Section(.actionItems, "Action Items"),
            ],
            keywords: ["kickoff", "kick-off", "kick off", "onboarding", "auftaktgespräch", "projektstart", "auftakt"]),
        SummaryTemplate(
            id: "brainstorm", name: "Brainstorm",
            about: "Idea sessions: every idea kept, grouped, with what the room favoured.",
            instructions: "Keep every distinct idea, even ones dismissed, in a few words each. Group related ideas under a short label. Say which ideas the group favoured only where the transcript shows it.",
            overview: "one or two sentences: the question being explored and where the group landed",
            sections: [
                Section(.bullets, "Ideas", "every distinct idea, grouped as “Group: idea”"),
                Section(.bullets, "Favoured", "the ideas the group liked most, and why"),
                Section(.bullets, "Parked", "ideas set aside, and the reason"),
                Section(.decisions, "Decisions"),
                Section(.actionItems, "Next Steps"),
            ],
            keywords: ["brainstorm", "brainstorming", "ideation", "workshop", "ideen"]),
        SummaryTemplate(
            id: "retrospective", name: "Retrospective",
            about: "Looking back on a sprint or project: what worked, what didn’t, what changes.",
            overview: "one or two sentences: the period reviewed and the main takeaway",
            sections: [
                Section(.bullets, "Went Well", "what worked and should continue"),
                Section(.bullets, "Didn’t Go Well", "what hurt, with the concrete example given"),
                Section(.bullets, "Try Next", "changes or experiments proposed"),
                Section(.decisions, "Agreed Changes"),
                Section(.actionItems, "Action Items"),
            ],
            keywords: ["retro", "retrospective", "retrospektive", "post-mortem", "postmortem", "lessons learned"]),
        SummaryTemplate(
            id: "minutes", name: "Formal Minutes",
            about: "Board, committee or association meetings: agenda items, motions, results.",
            instructions: "Neutral and formal, third person, past tense. Name who proposed what where the transcript makes it clear. Record outcomes exactly; never invent a vote count.",
            overview: "one sentence: which body met, and the main outcome",
            sections: [
                Section(.bullets, "Present", "participants named in the meeting, and roles where stated"),
                Section(.bullets, "Agenda Items", "each item discussed, as “Item: what was said”"),
                Section(.decisions, "Resolutions"),
                Section(.actionItems, "Actions"),
                Section(.bullets, "Next Meeting", "date or topics for the next meeting, if set"),
            ],
            keywords: ["board", "committee", "minutes", "protokoll", "vorstand", "beirat", "mitgliederversammlung", "gesellschafterversammlung", "aufsichtsrat", "agm"]),
        SummaryTemplate(
            id: "talk", name: "Lecture or Talk",
            about: "A talk, class or webinar you listened to: ideas, examples, terms.",
            instructions: "Write it as study notes for someone who missed it: the argument in order, with the examples that made it concrete.",
            overview: "two or three sentences: the topic and the speaker's main argument",
            sections: [
                Section(.bullets, "Main Ideas", "the main points in the order they were made"),
                Section(.bullets, "Examples", "examples, numbers and stories used to make them"),
                Section(.bullets, "Terms", "terms or names introduced, each with its meaning as explained"),
                Section(.bullets, "Questions Raised", "questions from the audience and the answers given"),
                Section(.actionItems, "To Do"),
            ],
            keywords: ["lecture", "talk", "webinar", "class", "seminar", "keynote", "vorlesung", "vortrag", "schulung", "training"]),
    ]
}
