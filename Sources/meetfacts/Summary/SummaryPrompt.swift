import Foundation

/// Prompt construction and reply parsing, kept apart from any one engine so
/// both backends ask for the same thing and parse it the same way — and so
/// the parsing can be tested without a model.
enum SummaryPrompt {
    static func build(
        transcript: String, context: MeetingContext?, template: SummaryTemplate = .general,
        notes: MeetingNotes? = nil
    ) -> String {
        var header = ""
        if let context {
            if let title = context.title { header += "Meeting: \(title)\n" }
            if !context.attendees.isEmpty {
                // Giving the model real names lets it attribute actions to
                // people rather than to "them 2".
                header += "Participants: \(context.attendees.map(\.name).joined(separator: ", "))\n"
            }
            if !header.isEmpty { header += "\n" }
        }
        let notes = notes.flatMap { $0.isEmpty ? nil : $0 }
        let shape = Self.shape(template: template, notes: notes)
        let rules = Self.rules(template: template, notes: notes)

        var prompt = """
            You are summarizing a meeting transcript. The transcript is labelled by
            speaker: "me" is the person recording, and other labels are the people
            they spoke with.

            \(header)
            """
        if let notes {
            prompt += """
                Notes the person recording typed during the meeting, each with how far
                into the meeting it was typed:
                \(notes.forPrompt)


                """
        }
        prompt += """
            Transcript:
            \"\"\"
            \(transcript)
            \"\"\"

            Reply with JSON only, in exactly this shape:
            {
            \(shape.joined(separator: ",\n"))
            }

            Rules:
            \(rules.map { "- " + $0 }.joined(separator: "\n"))
            """
        let instructions = template.instructions.trimmingCharacters(in: .whitespacesAndNewlines)
        if !instructions.isEmpty {
            prompt += "\n\nHow this kind of meeting is written up (follow it, but never invent anything for it):\n" + instructions
        }
        return prompt
    }

    /// The JSON the model is asked for: the template's sections in order,
    /// its own as numbered keys, and answers when there are questions.
    static func shape(template: SummaryTemplate, notes: MeetingNotes?) -> [String] {
        let sections = Self.sections(of: template, notes: notes)
        var shape = [
            #"  "title": "a short name for this meeting, three to six words, no date""#,
            #"  "overview": ""# + jsonText(template.overview.isEmpty
                ? "two or three sentences on what the meeting was about and what came of it"
                : template.overview) + "\"",
        ]
        for (index, section) in sections.enumerated() {
            switch section.kind {
            case .decisions:
                shape.append(#"  "decisions": ["# + quoted(section.prompt.isEmpty
                    ? "decisions actually made, not topics discussed" : section.prompt) + "]")
            case .actionItems:
                shape.append(#"  "actionItems": [{"task": "what someone committed to do", "owner": "who, or null"}]"#)
            case .keyPoints:
                shape.append(#"  "keyPoints": ["# + quoted(section.prompt.isEmpty
                    ? "the points worth remembering" : section.prompt) + "]")
            case .bullets:
                shape.append("  \"s\(index)\": [" + quoted("\(section.title): \(section.prompt)") + "]")
            case .paragraph:
                shape.append("  \"s\(index)\": " + quoted("\(section.title): \(section.prompt), in a few sentences"))
            }
        }
        if let notes, !notes.questions.isEmpty {
            shape.append(#"  "answers": [{"question": "each QUESTION note, as typed", "answer": "the answer the meeting gave, or null"}]"#)
        }
        return shape
    }

    static func rules(template: SummaryTemplate, notes: MeetingNotes?) -> [String] {
        let sections = Self.sections(of: template, notes: notes)
        var rules = [
            language,
            "Use only what the transcript says. Invent nothing.",
            "A decision is something settled, not merely raised.",
            "An action item is a commitment someone made, not a suggestion.",
            "Attribute an owner only when the transcript makes it clear; otherwise null.",
            "Any list may be empty. An empty list is a better answer than a guess.",
            "The title names the subject, the way a person would label the meeting\n  afterwards. Not a sentence, no trailing full stop, no \"Meeting about\".",
        ]
        if sections.contains(where: { $0.kind == .bullets || $0.kind == .paragraph }) {
            rules.append("Each \"s\" key is a section of its own, described by its value above. Put each point in the one section it fits best; do not repeat it in another.")
        }
        if notes != nil {
            rules.append(contentsOf: [
                "The notes are what mattered to the person recording. Reflect every note in the summary, in the section it belongs to, completed from what was being said around its time. A terse note is a pointer to that moment, not a sentence to copy.",
                "An IMPORTANT note must appear in the summary.",
                "A MY TO-DO note is an action item owned by \"me\".",
                "A QUESTION note is answered in \"answers\" only from what the meeting said; if it was not answered, the answer is null.",
                "Notes can hold thoughts never said aloud. Keep them, but never put them in a speaker's mouth.",
            ])
        }
        return rules
    }

    /// The template's sections, each typed kind once, with Action Items
    /// added when a to-do note needs somewhere to go.
    static func sections(of template: SummaryTemplate, notes: MeetingNotes?) -> [SummaryTemplate.Section] {
        var seen = Set<SummaryTemplate.Section.Kind>()
        var out = template.sections.filter { section in
            switch section.kind {
            case .bullets, .paragraph: return true
            default: return seen.insert(section.kind).inserted
            }
        }
        let todo = notes?.notes.contains { $0.parsed.mark == .todo } ?? false
        if todo, !seen.contains(.actionItems) { out.append(.init(.actionItems, "Action Items")) }
        return out
    }

    /// A string as a JSON string literal, quotes included.
    private static func quoted(_ text: String) -> String { "\"" + jsonText(text) + "\"" }

    private static func jsonText(_ text: String) -> String {
        text.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"")
            .replacingOccurrences(of: "\n", with: " ")
    }

    /// The summary is for the people in the meeting, so it is in their
    /// language, however English the instructions around it are: a German
    /// meeting gets a German summary, title and action items included. One
    /// language, the one most of it is spoken in: told only "the language it
    /// is spoken in", a German meeting with English in it came back half in each.
    static let language = "Write the title, overview, every section and answer, key points, decisions and action items in the "
        + "language most of the transcript is spoken in, all of them in that one language, even where some "
        + "of it is in another and even though these instructions are in English: a German meeting gets a "
        + "German summary. Only the JSON keys stay in English."

    /// First pass for a transcript too long to summarize in one request.
    /// Notes in the meeting's own language, so the summary written from
    /// them is too.
    static func condense(chunk: String, notes: MeetingNotes? = nil) -> String {
        var prompt = """
            Condense this section of a meeting transcript into terse notes. Keep
            every decision, commitment, name and number. Drop small talk and
            repetition. Write notes, not prose, and invent nothing.
            Write them all in the language most of it is spoken in.

            """
        // The person flagged moments in this part: whatever they point at
        // must survive condensing, or the summary cannot answer them.
        if let notes, !notes.isEmpty {
            prompt += """
                The person recording typed these notes while this part was said. Keep
                everything about what they point at, in full:
                \(notes.forPrompt)

                """
        }
        return prompt + """
            \"\"\"
            \(chunk)
            \"\"\"
            """
    }

    /// Parse a model reply into a summary.
    ///
    /// Models wrap JSON in prose or code fences no matter how firmly they are
    /// asked not to, so the object is extracted rather than assumed.
    static func parse(
        _ reply: String, template: SummaryTemplate = .general, notes: MeetingNotes? = nil
    ) throws -> MeetingSummary {
        guard let data = jsonObject(in: reply) else {
            throw SummaryError.badResponse("no JSON object in the reply")
        }
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw SummaryError.badResponse("the JSON did not parse")
        }

        let overview = (object["overview"] as? String)?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let items = (object["actionItems"] as? [[String: Any]] ?? []).compactMap {
            item -> MeetingSummary.ActionItem? in
            guard let task = (item["task"] as? String)?
                .trimmingCharacters(in: .whitespacesAndNewlines), !task.isEmpty
            else { return nil }
            let owner = (item["owner"] as? String)?
                .trimmingCharacters(in: .whitespacesAndNewlines)
            return MeetingSummary.ActionItem(
                task: task, owner: (owner?.isEmpty ?? true) ? nil : owner)
        }

        var summary = MeetingSummary(overview: overview)
        summary.title = title(object["title"])
        summary.keyPoints = strings(object["keyPoints"])
        summary.decisions = strings(object["decisions"])
        summary.actionItems = items
        summary.sections = parseSections(object, template: template, notes: notes)
        let layout = Self.sections(of: template, notes: notes).map {
            MeetingSummary.Block(kind: $0.kind.rawValue, title: $0.title)
        }
        summary.layout = layout == MeetingSummary.defaultLayout ? nil : layout
        summary.answers = parseAnswers(object["answers"])
        guard !summary.isEmpty else {
            throw SummaryError.badResponse("the reply contained no summary content")
        }
        return summary
    }

    /// A model's suggested name, cleaned up enough to use as one.
    ///
    /// Models answer this field with a sentence, or wrap it in quotes, or
    /// prefix it with "Meeting:" however plainly they are asked not to. A
    /// title is going in a sidebar next to six others, so it is trimmed to
    /// something that fits rather than trusted verbatim — and dropped
    /// entirely when what came back is a paragraph.
    static func title(_ value: Any?) -> String? {
        guard var text = (value as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
            !text.isEmpty
        else { return nil }
        for prefix in ["meeting:", "meeting about", "title:", "subject:"] {
            if text.lowercased().hasPrefix(prefix) {
                text = String(text.dropFirst(prefix.count))
                    .trimmingCharacters(in: .whitespaces)
            }
        }
        text = text.trimmingCharacters(in: CharacterSet(charactersIn: "\"'“”.·-–— "))
        // A name, not a summary: anything this long is the model answering the
        // wrong question, and a date is a better label than a paragraph.
        guard !text.isEmpty, text.count <= 60, !text.contains("\n") else { return nil }
        return text
    }

    /// The template's own sections from their numbered keys.
    static func parseSections(
        _ object: [String: Any], template: SummaryTemplate, notes: MeetingNotes?
    ) -> [MeetingSummary.Section] {
        var out: [MeetingSummary.Section] = []
        for (index, section) in sections(of: template, notes: notes).enumerated()
        where section.kind == .bullets || section.kind == .paragraph {
            let value = object["s\(index)"]
            // A model asked for a list sometimes writes a sentence, and one
            // asked for a sentence a list: either is kept.
            var items = (value as? String).map { [$0] } ?? strings(value)
            items = items.map { droppingEcho($0, of: section.title) }.filter { !$0.isEmpty }
            var parsed = MeetingSummary.Section(title: section.title)
            if section.kind == .paragraph {
                parsed.text = items.isEmpty ? nil : items.joined(separator: " ")
            } else {
                parsed.items = items
            }
            out.append(parsed)
        }
        return out
    }

    static func parseAnswers(_ value: Any?) -> [MeetingSummary.Answer] {
        (value as? [[String: Any]] ?? []).compactMap { entry in
            guard let question = (entry["question"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
                !question.isEmpty
            else { return nil }
            let answer = (entry["answer"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
            return MeetingSummary.Answer(question: question, answer: (answer?.isEmpty ?? true) ? nil : answer)
        }
    }

    /// A model copies the section's "Title: what belongs here" line into
    /// its answer often enough that the heading is taken off when it leads.
    static func droppingEcho(_ text: String, of title: String) -> String {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        for prefix in [title + ":", title + " -", title + " –"] where trimmed.lowercased().hasPrefix(prefix.lowercased()) {
            return String(trimmed.dropFirst(prefix.count)).trimmingCharacters(in: .whitespaces)
        }
        return trimmed
    }

    private static func strings(_ value: Any?) -> [String] {
        (value as? [Any] ?? []).compactMap {
            ($0 as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
        }.filter { !$0.isEmpty }
    }

    /// Extract the outermost JSON object, ignoring fences and commentary.
    static func jsonObject(in reply: String) -> Data? {
        guard let start = reply.firstIndex(of: "{") else { return nil }
        var depth = 0
        var inString = false
        var escaped = false
        var index = start
        while index < reply.endIndex {
            let character = reply[index]
            if escaped {
                escaped = false
            } else if character == "\\" {
                escaped = true
            } else if character == "\"" {
                inString.toggle()
            } else if !inString {
                if character == "{" { depth += 1 }
                if character == "}" {
                    depth -= 1
                    if depth == 0 {
                        return String(reply[start...index]).data(using: .utf8)
                    }
                }
            }
            index = reply.index(after: index)
        }
        return nil
    }
}
