import Foundation

/// Export destinations without the network: which meetings a destination
/// takes, what each rendering holds and leaves out, where a note lands, and
/// that a note someone edited is never written over. `delivery` then sends
/// for real, to a loopback server.
enum ExportChecks {
    static func render(_ c: Checks) throws {
        print("\nExport — rules and renderings")
        rules(c)
        decoding(c)
        markdown(c)
        paths(c)
        slack(c)
        webhookJSON(c)
        notion(c)
        addresses(c)
        try folders(c)
    }

    static func sample(
        title: String = "Acme renewal", template: String? = "sales-call", platform: String? = "zoom.us",
        minutes: Double = 42, items: [MeetingSummary.ActionItem]? = nil
    ) -> ExportMeeting {
        var summary = MeetingSummary(overview: "Acme renews for two years.")
        summary.decisions = ["Two-year term"]
        summary.keyPoints = ["Budget approved in Q1"]
        summary.actionItems = items ?? [
            .init(task: "Send the contract", owner: "Ana Ruiz"),
            .init(task: "Book the kickoff", owner: nil, done: true),
        ]
        summary.engine = "Apple Intelligence"
        var parts = DateComponents()
        parts.year = 2026
        parts.month = 12
        parts.day = 15
        parts.hour = 14
        parts.minute = 5
        return ExportMeeting(
            id: "2026.12.15-1405", title: title, date: Calendar.current.date(from: parts), duration: minutes * 60,
            platform: platform, organizer: "Ana Ruiz", people: ["Ana Ruiz", "Ben Ode"],
            templateID: template, templateName: template == "sales-call" ? "Sales call" : nil,
            summary: summary, sections: [.init(title: "Objections", items: ["Price"]), .init(title: "Next step", items: [], text: "Legal review")],
            notes: "Ask about SSO", transcript: "**me** 0:00\nHello & welcome <team>")
    }

    private static func rules(_ c: Checks) {
        let m = sample()
        var r = ExportRules()
        c.expect(r.refusal(for: m), nil, "no rules: every meeting")
        r.templates = ["Sales call"]
        c.expect(r.refusal(for: m), nil, "template by its name")
        r.templates = ["SALES-CALL"]
        c.expect(r.refusal(for: m), nil, "…or its id, case aside")
        r.templates = ["1:1"]
        c.expect(r.refusal(for: m) != nil, true, "another template: refused")
        r.templates = ["general"]
        c.expect(r.refusal(for: sample(template: "general")), nil, "a summary without a template counts as general")
        c.expect(r.refusal(for: sample(template: nil)) != nil, true, "no summary at all is no template")

        r = ExportRules()
        r.titleIncludes = ["acme", "globex"]
        c.expect(r.refusal(for: m), nil, "title has any of the words")
        r.titleExcludes = ["Renewal"]
        c.expect(r.refusal(for: m), "title has “Renewal”", "…and a word it must not have wins, said why")
        r = ExportRules()
        r.platforms = ["Zoom"]
        c.expect(r.refusal(for: m), nil, "Zoom matches the app zoom.us")
        c.expect(r.refusal(for: sample(platform: nil)) != nil, true, "no app known: not a Zoom call")
        r = ExportRules()
        r.people = ["ben"]
        c.expect(r.refusal(for: m), nil, "one of the people, by part of the name")
        r.people = ["Carla"]
        c.expect(r.refusal(for: m) != nil, true, "nobody named: refused")
        r = ExportRules()
        r.minMinutes = 45
        c.expect(r.refusal(for: m), "shorter than 45 min", "too short")
        r = ExportRules()
        r.needsActionItems = true
        c.expect(r.refusal(for: sample(items: [])), "no action items", "needs action items")
        c.expect(ExportRules().description, "Every meeting", "the empty rules in words")
        c.expect(ExportRules.words(" a, ,b ,"), ["a", "b"], "a comma field into words")
    }

    private static func decoding(_ c: Checks) {
        let old = #"{"kind":"slack","name":"Sales","fields":["overview","bogus"],"rules":{"templates":["x"]}}"#
        let d = try? JSONDecoder().decode(ExportDestination.self, from: Data(old.utf8))
        c.expect(d?.fields, [.overview], "a field this build doesn't know is dropped, the rest kept")
        c.expect(d?.trigger, .automatic, "missing keys take their defaults")
        c.expect(d?.rules.templates, ["x"], "…inside the rules too")
        c.expect(d?.enabled, true, "on unless switched off")
        let bare = try? JSONDecoder().decode(ExportDestination.self, from: Data(#"{"kind":"folder"}"#.utf8))
        c.expect(bare?.fields, ExportDestination.Kind.folder.defaultFields, "no fields saved: the kind's defaults")

        var a = ExportDestination(name: "Vault", kind: .folder)
        a.folder = "/tmp/v"
        a.rules.people = ["Ana"]
        try? Config.setExportDestinations([a, ExportDestination(name: "", kind: .webhook)])
        let back = Config.exportDestinations()
        c.expect(back.first, a, "saved and read back the same")
        c.expect(back.count, 2, "…both of them")
        c.expect(back.last?.displayName, "Webhook", "no name: called by its kind")
        try? Config.remove("exports")
    }

    private static func markdown(_ c: Checks) {
        let m = sample()
        var d = ExportDestination(name: "Vault", kind: .folder)
        d.tags = ["meeting", "sales team"]
        let note = ExportRender.markdown(m, d)
        c.expect(note.hasPrefix("---\ntitle: \"Acme renewal\"\ndate: 2026-12-15T14:05\n"), true, "front matter: title and date first")
        c.expect(note.contains("  - \"[[Ana Ruiz]]\"\n"), true, "people as Obsidian links")
        c.expect(note.contains("template: \"Sales call\"\n"), true, "the template by name")
        c.expect(note.contains("  - \"sales-team\"\n"), true, "a tag with a space is joined")
        c.expect(note.contains("- [ ] Send the contract — [[Ana Ruiz]]\n- [x] Book the kickoff\n"), true, "action items as tasks with owners")
        c.expect(note.contains("## Objections\n\n- Price"), true, "template sections")
        c.expect(note.contains("## Next step\n\nLegal review"), true, "…a section written as prose too")
        c.expect(note.contains("## My notes\n\nAsk about SSO"), true, "my notes")
        c.expect(note.contains("## Transcript"), true, "the transcript")

        d.fields = [.overview, .actionItems]
        d.openItemsOnly = true
        d.wikiLinks = false
        let lean = ExportRender.markdown(m, d)
        c.expect(lean.contains("Book the kickoff"), false, "ticked items left out when asked")
        c.expect(lean.contains("— **Ana Ruiz**"), true, "owners in bold without links")
        c.expect(lean.contains("people:") || lean.contains("Transcript") || lean.contains("Decisions"), false,
                 "fields not chosen are not there at all")
        c.expect(ExportMeeting.droppingTitle("# Acme\n\nengine: parakeet (v3)\n\n**[0:00] me:** Hi\n"),
                 "**[0:00] me:** Hi", "the transcript without its title and engine line")
        c.expect(ExportRender.yaml("say \"hi\"\nnow"), #""say \"hi\" now""#, "YAML strings escaped, one line")
    }

    private static func paths(_ c: Checks) {
        var d = ExportDestination(name: "", kind: .folder)
        d.subfolder = "Meetings/{year}/../{month}"
        c.expect(ExportRender.relativePath(sample(), d), "Meetings/2026/12/2026-12-15 Acme renewal.md",
                 "tokens filled; .. can't climb out of the folder")
        d.subfolder = ""
        d.fileName = "{date} {time} {title} ({app}, {template})"
        c.expect(ExportRender.relativePath(sample(title: "Q1: plan/next?"), d), "2026-12-15 1405 Q1- plan-next- (zoom.us, Sales call).md",
                 "characters a file name can't carry are replaced")
        d.fileName = "   "
        c.expect(ExportRender.relativePath(sample(title: ""), d), "2026-12-15.md", "a blank pattern falls back to date and title")
    }

    private static func slack(_ c: Checks) {
        let d = ExportDestination(name: "#sales", kind: .slack)
        let text = ExportRender.slack(sample(), d)
        c.expect(text.hasPrefix("*Acme renewal*\n_"), true, "title in bold, details in italics")
        c.expect(text.contains("☐ Send the contract — *Ana Ruiz*"), true, "open items with owners")
        c.expect(text.contains("Transcript"), false, "Slack defaults leave the transcript out")
        var all = d
        all.fields = ExportDestination.Field.allCases
        c.expect(ExportRender.slack(sample(), all).contains("Hello &amp; welcome &lt;team&gt;"), true, "Slack's control characters escaped")
        let long = ExportRender.cut(String(repeating: "x", count: 50_000), to: ExportRender.slackLimit)
        c.expect(long.count, ExportRender.slackLimit, "a long message cut to Slack's limit")
        c.expect(long.hasSuffix("the rest is in Meetfacts on the Mac."), true, "…saying so")
    }

    private static func webhookJSON(_ c: Checks) {
        var d = ExportDestination(name: "n8n", kind: .webhook)
        let full = ExportRender.json(sample(), d)
        c.expect(full["schema"] as? String, "meetfacts.meeting/1", "versioned schema")
        c.expect((full["summary"] as? [String: Any])?["action_items"] != nil, true, "action items")
        c.expect(full["transcript"] != nil, true, "everything by default")
        c.expect((full["template"] as? [String: String])?["id"], "sales-call", "template id and name")
        d.fields = [.actionItems]
        let lean = ExportRender.json(sample(), d)
        c.expect(lean["transcript"] == nil && lean["people"] == nil && lean["notes"] == nil, true, "left-out fields are not sent at all")
        c.expect(((lean["summary"] as? [String: Any])?["overview"]) == nil, true, "…not even the overview")

        let body = Data(#"{"a":1}"#.utf8)
        c.expect(Exports.signature(body: body, timestamp: "1700000000", secret: "s3cret"),
                 "1698a50bc74d1ff1db85c4e0a5297c2ad9fdba245d5737cdb789e4cc6e098940",
                 "HMAC-SHA256 of timestamp.body, hex (checked against Python's hmac)")
        let signed = Exports.signedRequest(url: URL(string: "https://x.test")!, body: body, secret: "s3cret",
                                           now: Date(timeIntervalSince1970: 1_700_000_000), delivery: "d1")
        c.expect(signed.value(forHTTPHeaderField: "X-Meetfacts-Signature"),
                 "sha256=1698a50bc74d1ff1db85c4e0a5297c2ad9fdba245d5737cdb789e4cc6e098940", "the signature header")
        c.expect(signed.value(forHTTPHeaderField: "X-Meetfacts-Timestamp"), "1700000000", "the timestamp header")
        let unsigned = Exports.signedRequest(url: URL(string: "https://x.test")!, body: body, secret: nil)
        c.expect(unsigned.value(forHTTPHeaderField: "X-Meetfacts-Signature"), nil, "no secret, no signature")
    }

    private static func notion(_ c: Checks) {
        c.expect(NotionExport.databaseID("https://www.notion.so/acme/Meetings-1a2b3c4d5e6f47a8b9c0d1e2f3a4b5c6?v=99aa88bb77cc66dd55ee44ff33aa22bb"),
                 "1a2b3c4d5e6f47a8b9c0d1e2f3a4b5c6", "the database id from a link, not the view id")
        c.expect(NotionExport.databaseID("1a2b3c4d-5e6f-47a8-b9c0-d1e2f3a4b5c6"), "1a2b3c4d5e6f47a8b9c0d1e2f3a4b5c6", "…or a dashed id")
        c.expect(NotionExport.databaseID("not a link"), nil, "nothing that looks like one")
        c.expect(ExportRender.richText(String(repeating: "y", count: 4_500)).count, 3, "text over 2,000 characters split into runs")
        let blocks = ExportRender.notionBlocks(sample(), ExportDestination(name: "", kind: .notion))
        let todo = blocks.first { $0["type"] as? String == "to_do" }?["to_do"] as? [String: Any]
        c.expect(todo?["checked"] as? Bool, false, "action items as to-dos")
    }

    private static func addresses(_ c: Checks) {
        c.expect((try? Exports.checkedURL("https://hooks.slack.com/services/T/B/x", what: "URL"))?.host(), "hooks.slack.com", "https accepted")
        c.expect((try? Exports.checkedURL("http://localhost:5678/webhook/x", what: "URL")) != nil, true, "http to this Mac accepted (n8n)")
        c.expect((try? Exports.checkedURL("http://example.com/hook", what: "URL")) == nil, true, "plain http elsewhere refused")
        c.expect((try? Exports.checkedURL("  ", what: "URL")) == nil, true, "nothing typed")
    }

    private static func folders(_ c: Checks) throws {
        let fm = FileManager.default
        let scratch = fm.temporaryDirectory.appendingPathComponent("meetfacts-export-\(UUID().uuidString)")
        let vault = scratch.appendingPathComponent("Vault")
        let session = scratch.appendingPathComponent("2026.12.15-1405")
        try fm.createDirectory(at: vault, withIntermediateDirectories: true)
        try fm.createDirectory(at: session, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: scratch) }

        var d = ExportDestination(name: "Vault", kind: .folder)
        d.folder = vault.path
        let first = try Exports.writeFile(sample(), d, dir: session, manual: false)
        ExportDelivery.record(first, for: d.id, in: session)
        let note = vault.appendingPathComponent("2026-12-15 Acme renewal.md")
        c.expect(fm.fileExists(atPath: note.path), true, "the note is written")
        c.expect(ExportDelivery.all(in: session)[d.id]?.detail, note.path, "…and recorded beside the recording")

        try Data("edited by hand".utf8).write(to: note)
        let again = try Exports.writeFile(sample(title: "Acme renewal"), d, dir: session, manual: false)
        c.expect(try String(contentsOf: note, encoding: .utf8), "edited by hand", "an edited note is never overwritten automatically")
        c.expect(again.ok, true, "…and that is not a failure")
        let copy = try Exports.writeFile(sample(), d, dir: session, manual: true)
        c.expect(URL(fileURLWithPath: copy.detail).lastPathComponent, "2026-12-15 Acme renewal 2.md", "sent by hand: a copy beside it")

        try fm.removeItem(at: note)
        ExportDelivery.record(try Exports.writeFile(sample(), d, dir: session, manual: false), for: d.id, in: session)
        let renamed = try Exports.writeFile(sample(title: "Acme renewal signed"), d, dir: session, manual: false)
        c.expect(fm.fileExists(atPath: note.path), false, "renamed: the old untouched note goes")
        c.expect(URL(fileURLWithPath: renamed.detail).lastPathComponent, "2026-12-15 Acme renewal signed.md", "…the new one is there")

        d.folder = scratch.appendingPathComponent("Gone").path
        c.expect((try? Exports.writeFile(sample(), d, dir: session, manual: false)) == nil, true, "a folder that isn't there is a failure, not a new folder")
    }

    // MARK: - Delivery, for real

    /// A meeting on disk sent the way the app sends it: rules, keychain,
    /// HTTP, the record beside the recording, and once only.
    static func delivery(_ c: Checks) throws {
        print("\nExport — delivery to a loopback webhook")
        guard let server = LoopbackHTTP.start() else {
            c.expect(false, true, "a loopback listener could be opened")
            return
        }
        defer { server.stop() }
        let fm = FileManager.default
        let root = Config.resolveRoot(cliOverride: nil)
        let dir = root.appendingPathComponent("2026.12.15-1405")
        try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: dir) }
        try JSONSerialization.data(withJSONObject: ["started": "2026-12-15T14:05:00Z", "duration_seconds": 2520])
            .write(to: dir.appendingPathComponent("meta.json"))
        let segment = Transcript.Segment(speaker: "me", start_ms: 0, end_ms: 4_000, text: "Let's renew Acme.")
        try Transcript(engine: "test", model: "test", created_at: "", segments: [segment]).write(to: dir)
        var summary = MeetingSummary(overview: "Renewal agreed.")
        summary.actionItems = [.init(task: "Send the contract", owner: "Ana")]
        try summary.write(to: dir, title: "Acme")

        var hook = ExportDestination(name: "n8n", kind: .webhook)
        hook.rules.titleExcludes = ["private"]
        var skipped = ExportDestination(name: "Long ones", kind: .webhook)
        skipped.rules.minMinutes = 60
        let restore = SelfTest.setEnv("MEETFACTS_EXPORT_SECRETS", "memory")
        defer {
            ExportSecrets.forget(hook.id)
            ExportSecrets.forget(skipped.id)
            restore()
            try? Config.remove("exports")
        }
        ExportSecrets.store(server.base + "/hook", hook.id, .url)
        ExportSecrets.store("s3cret", hook.id, .signingSecret)
        ExportSecrets.store(server.base + "/long", skipped.id, .url)
        c.expect(ExportSecrets.read(hook.id, .url), server.base + "/hook", "the URL is kept as a secret")
        try Config.setExportDestinations([hook, skipped])
        let saved = (try? String(contentsOf: Config.path, encoding: .utf8)) ?? ""
        c.expect(saved.contains(server.base), false, "…and not in config.json")

        try runBlocking { await Exports.automatic(dir, allowsPro: true) }
        let got = server.taken()
        c.expect(got.map(\.path), ["/hook"], "sent to the destination that takes it, not the one whose rule refused it")
        let request = got.first
        let body = Data((request?.body ?? "").utf8)
        let headers = (request?.headers ?? [:]).reduce(into: [String: String]()) { $0[$1.key.lowercased()] = $1.value }
        let stamp = headers["x-meetfacts-timestamp"] ?? ""
        c.expect(headers["x-meetfacts-signature"], "sha256=" + Exports.signature(body: body, timestamp: stamp, secret: "s3cret"),
                 "the body arrives signed")
        let json = try? JSONSerialization.jsonObject(with: body) as? [String: Any]
        c.expect(((json?["summary"] as? [String: Any])?["action_items"] as? [[String: Any]])?.first?["task"] as? String,
                 "Send the contract", "with its action items")
        c.expect(ExportDelivery.all(in: dir)[hook.id]?.ok, true, "recorded as sent")

        try runBlocking { await Exports.automatic(dir, allowsPro: true) }
        c.expect(server.taken().count, 0, "a meeting already sent is not sent again automatically")
        try runBlocking { await Exports.automatic(dir, allowsPro: false) }
        c.expect(server.taken().count, 0, "nothing leaves the Mac without Pro")

        server.plan(LoopbackHTTP.Reply(status: 400, body: "bad"))
        let sentHook = hook
        let refused = try runBlocking { await Exports.send(SessionStore.load(dir: dir), to: sentHook) }
        c.expect(refused.ok, false, "a 4xx is a failure")
        c.expect(server.taken().count, 1, "…and not tried again")
        c.expect(refused.detail, "Refused (HTTP 400): bad", "…in words, with what the server said")

        // Notion: one reply that answers all three calls — the database's
        // data sources, the source's columns, the page made.
        let answer = #"{"data_sources":[{"id":"ds1"}],"properties":{"Name":{"type":"title"},"When":{"type":"date"},"Owner":{"type":"people"}},"id":"page1","url":"https://www.notion.so/page1"}"#
        server.plan(LoopbackHTTP.Reply(status: 200, body: answer))
        let restoreNotion = SelfTest.setEnv("MEETFACTS_NOTION_API", server.base + "/v1/")
        defer { restoreNotion() }
        var notion = ExportDestination(name: "Notes", kind: .notion)
        notion.notionDatabase = "https://www.notion.so/acme/1a2b3c4d5e6f47a8b9c0d1e2f3a4b5c6"
        ExportSecrets.store("ntn_test", notion.id, .token)
        defer { ExportSecrets.forget(notion.id) }
        let notionDestination = notion
        let page = try runBlocking { await Exports.send(SessionStore.load(dir: dir), to: notionDestination) }
        c.expect(page.detail, "https://www.notion.so/page1", "a Notion page is made, and its link kept")
        let calls = server.taken()
        c.expect(calls.map { "\($0.method) \($0.path)" },
                 ["GET /v1/databases/1a2b3c4d5e6f47a8b9c0d1e2f3a4b5c6", "GET /v1/data_sources/ds1", "POST /v1/pages"],
                 "database, then its data source, then the page")
        let pageBody = (try? JSONSerialization.jsonObject(with: Data((calls.last?.body ?? "").utf8)) as? [String: Any]) ?? [:]
        c.expect((pageBody["parent"] as? [String: String])?["data_source_id"], "ds1", "the page goes into the data source")
        let props = pageBody["properties"] as? [String: Any] ?? [:]
        c.expect(Set(props.keys), ["Name", "When"], "title and date columns filled, others left alone")
        let auth = calls.first?.headers.first { $0.key.lowercased() == "authorization" }?.value
        c.expect(auth, "Bearer ntn_test", "the token from the secrets")
    }
}
