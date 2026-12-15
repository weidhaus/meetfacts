import Foundation

/// Summary templates and meeting notes: choosing, prompting, parsing,
/// rendering and the files. No model runs; every file is in a scratch folder.
extension SelfTest {
    func templatesAndNotes(_ c: Checks) throws {
        print("\nSummary templates")
        let all = SummaryTemplate.builtIns
        c.expect(Set(all.map(\.id)).count, all.count, "templates: built-in ids are unique")
        c.expect(all.allSatisfy { $0.sections.contains { $0.kind == .actionItems } }, true,
                 "templates: every built-in keeps typed action items, so ticks and Reminders work")
        c.expect(all.allSatisfy { $0.id == SummaryTemplate.slug($0.id) }, true, "templates: ids are slugs")
        c.expect(SummaryTemplate.slug("Kundengespräch: Q4 / Ö"), "kundengesprach-q4-o", "templates: a slug from any name")

        func pick(_ title: String?, chosen: String? = nil, remembered: [String: String] = [:],
                  automatic: Bool = true, standard: String? = nil) -> String {
            SummaryTemplate.resolve(chosen: chosen, title: title, templates: all, remembered: remembered,
                                    automatic: automatic, standard: standard).template.id
        }
        c.expect(pick("Daily Standup"), "standup", "templates: a keyword in the title picks one")
        c.expect(pick("Jour Fixe Marketing"), "project-status", "templates: German keywords too")
        c.expect(pick("Retrofit pricing"), "general", "templates: only whole words — retro is not Retrofit")
        c.expect(pick("Job interview: Anna"), "hiring-interview", "templates: the longest keyword wins")
        c.expect(pick("Kick-off Acme"), "kickoff", "templates: hyphens are word breaks on both sides")
        c.expect(pick("1:1 Kai"), "one-on-one", "templates: 1:1 is a word")
        c.expect(pick("Daily Standup", automatic: false), "general", "templates: automatic off, the default")
        c.expect(pick("Daily Standup", automatic: false, standard: "minutes"), "minutes", "templates: the chosen default")
        c.expect(pick("Weekly Sync ", remembered: ["weekly sync": "sales-call"]), "sales-call",
                 "templates: a remembered title beats a keyword, whatever its case and spaces")
        c.expect(pick("Daily", chosen: "brainstorm", remembered: ["daily": "sales-call"]), "brainstorm",
                 "templates: the session's own choice beats everything")
        c.expect(pick("Daily", chosen: "deleted-one"), "standup", "templates: a choice since deleted falls through")
        c.expect(SummaryTemplate.resolve(chosen: nil, title: "Daily", templates: all, remembered: [:], automatic: true, standard: nil).reason,
                 .keyword("daily"), "templates: and says why")

        try templatesScratch("templates") { dir in
            var mine = SummaryTemplate(id: "acme", name: "Acme Review", sections: [.init(.bullets, "Risks", "what could go wrong")], keywords: ["acme"])
            try mine.save(in: dir)
            var edited = SummaryTemplate.general
            edited.instructions = "Short."
            try edited.save(in: dir)
            try Data("{not json".utf8).write(to: dir.appendingPathComponent("broken.json"))
            try Data(#"{"name": "By Hand"}"#.utf8).write(to: dir.appendingPathComponent("by-hand.json"))
            let loaded = SummaryTemplate.all(in: dir)
            c.expect(loaded.first?.instructions, "Short.", "templates: a file with a built-in's id replaces it, in its place")
            c.expect(Array(loaded.map(\.id).suffix(2)), ["acme", "by-hand"], "templates: the user's own follow, by name; a broken file is left out")
            c.expect(loaded.first { $0.id == "by-hand" }?.sections, SummaryTemplate.general.sections,
                     "templates: a hand-written file with only a name still works")
            c.expect(SummaryTemplate.freeID(for: "Acme Review", in: dir), "acme-review", "templates: a free id")
            mine.id = "acme-review"
            try mine.save(in: dir)
            c.expect(SummaryTemplate.freeID(for: "Acme Review", in: dir), "acme-review-2", "templates: and the next one")
            try SummaryTemplate.remove("general", in: dir)
            c.expect(SummaryTemplate.all(in: dir).first?.instructions, "", "templates: Restore Original brings the built-in back")
        }

        print("\nSummary prompt with a template")
        let sales = all.first { $0.id == "sales-call" }!
        let prompt = SummaryPrompt.build(transcript: "me: Hallo.", context: nil, template: sales)
        c.expect(prompt.contains(#""s0": ["Their Situation: "#), true, "prompt: a template section is a numbered key")
        c.expect(prompt.contains(#""decisions""#), false, "prompt: a typed kind the template lacks is not asked for")
        c.expect(prompt.contains(sales.instructions), true, "prompt: the template's instructions are in it")
        c.expect(SummaryPrompt.build(transcript: "x", context: nil).contains("\"s0\""), false,
                 "prompt: General asks for what it always did")

        let reply = """
            ```json
            {"title": "Acme discovery", "overview": "Acme needs SSO.",
             "s0": ["Their Situation: 40 people on spreadsheets"], "s1": "SSO is missing",
             "s4": [], "actionItems": [{"task": "Send pricing", "owner": "me"}],
             "answers": [{"question": "who signs off", "answer": "Their CFO"}, {"question": "budget", "answer": null}]}
            ```
            """
        let notes = MeetingNotes.parse("- [1:05] ? who signs off\n- [2:00] ? budget\n")
        let parsed = try SummaryPrompt.parse(reply, template: sales, notes: notes)
        c.expect(parsed.sections.first?.items, ["40 people on spreadsheets"], "parse: a section's items, its echoed heading taken off")
        c.expect(parsed.sections[1].items, ["SSO is missing"], "parse: a sentence where a list was asked is kept")
        func heading(_ part: MeetingSummary.Part) -> String {
            switch part {
            case .list(let title, _), .paragraph(let title, _), .actions(let title): return title
            }
        }
        c.expect(parsed.parts.map(heading),
                 ["Their Situation", "Pain Points", "Next Steps"], "parse: the page is the template's order, empty sections left out")
        c.expect(parsed.answers, [.init(question: "who signs off", answer: "Their CFO"), .init(question: "budget", answer: nil)],
                 "parse: questions answered, or plainly not")
        let markdown = parsed.rendered(title: "Acme", notes: notes)
        c.expect(markdown.contains("## Pain Points\n\n- SSO is missing"), true, "render: template sections in summary.md")
        c.expect(markdown.contains("Not answered in the meeting."), true, "render: an open question says so")
        c.expect(markdown.contains("## Your Notes\n\n- [1:05] ? who signs off"), true, "render: the notes as typed")

        let legacy = try JSONDecoder.templateISO.decode(MeetingSummary.self, from: Data(
            #"{"overview":"Old.","keyPoints":["k"],"decisions":["d"],"actionItems":[],"engine":"x","generatedAt":"2026-10-01T10:00:00Z"}"#.utf8))
        c.expect(legacy.parts, [.list("Decisions", ["d"]), .list("Key Points", ["k"])],
                 "summary.json: one from before templates opens, in the old order")
        var whole = parsed
        whole.generatedAt = Date(timeIntervalSince1970: 1_800_000_000)
        let roundTrip = try JSONDecoder.templateISO.decode(MeetingSummary.self, from: JSONEncoder.templateISO.encode(whole))
        c.expect(roundTrip, whole, "summary.json: a template summary round-trips")

        print("\nMeeting notes")
        let text = "# Notes\n- [14:20] pricing??\n- [1:02:03] ! SSO first\n* [] send the questionnaire\nloose line\n- [ ] book a room\n"
        let read = MeetingNotes.parse(text)
        c.expect(read.notes.map(\.at), [860, 3723, nil, nil, nil], "notes: stamps read, a heading skipped, any line kept")
        c.expect(read.notes.map { $0.parsed.mark }, [.plain, .important, .todo, .plain, .todo], "notes: the marks")
        c.expect(read.notes[1].parsed.body, "SSO first", "notes: the mark is taken off the text")
        c.expect(MeetingNotes.parse(read.markdown), read, "notes: written as read")
        c.expect(read.during(from: 600, to: 840).notes.map(\.text), ["pricing??"],
                 "notes: a note typed just after a part belongs to it")
        let withTodo = SummaryPrompt.build(transcript: "x", context: nil, template: all.first { $0.id == "brainstorm" }!, notes: read)
        c.expect(withTodo.contains("MY TO-DO: send the questionnaire"), true, "notes: in the prompt, marks spelled out")
        c.expect(withTodo.contains("[after the meeting]"), true, "notes: an unstamped note says so")
        c.expect(SummaryPrompt.condense(chunk: "x", notes: read.during(from: 600, to: 840)).contains("pricing??"), true,
                 "notes: condensing a part keeps what its notes point at")
        try templatesScratch("notes") { dir in
            try read.save(in: dir)
            c.expect(MeetingNotes.load(in: dir), read, "notes: saved and loaded")
            try MeetingNotes().save(in: dir)
            c.expect(FileManager.default.fileExists(atPath: MeetingNotes.url(in: dir).path), false, "notes: none left, no file")
            try SummaryTemplate.setChoice("standup", in: dir)
            c.expect(SummaryTemplate.choice(in: dir), "standup", "notes: a session's template choice round-trips")
        }
    }

    private func templatesScratch(_ name: String, _ body: (URL) throws -> Void) throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("meetfacts-\(name)-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        try body(dir)
    }
}

private extension JSONDecoder {
    static var templateISO: JSONDecoder {
        let d = JSONDecoder()
        d.dateDecodingStrategy = .iso8601
        return d
    }
}

private extension JSONEncoder {
    static var templateISO: JSONEncoder {
        let e = JSONEncoder()
        e.dateEncodingStrategy = .iso8601
        return e
    }
}
