import Foundation

// MARK: - meetfacts mcp

extension SelfTest {
    /// The MCP server end to end over a made-up library: the protocol in
    /// both eras, every tool, each privacy switch, and connecting an app
    /// without touching anything else in its settings.
    func agents(_ c: Checks) throws {
        print("\nAgents — meetfacts mcp")
        let scratch = FileManager.default.temporaryDirectory
            .appendingPathComponent("meetfacts-selftest-mcp-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: scratch) }
        let root = scratch.appendingPathComponent("Recordings", isDirectory: true)
        let restoreConfig = Self.setEnv("MEETFACTS_CONFIG", scratch.appendingPathComponent("config.json").path)
        defer { restoreConfig() }

        let now = Self.date("2026.12.15-1800")
        let pricing = try Self.session(
            root, "2026.12.14-1000", minutes: 30, title: "Acme pricing",
            attendees: ["Anna Berg", "Constantin"], speakers: ["me", "Anna"],
            segments: [
                ("me", 0, "Thanks for making the time."),
                ("Anna", 5_000, "We looked at the pricing again and the bundle at 45 euros works for us."),
                ("me", 12_000, "Good. I'll send the contract by Friday."),
                ("Anna", 20_000, "Then we sign before Christmas."),
            ],
            summary: MeetingSummary(
                overview: "Acme accepts the bundle price.", decisions: ["Bundle at €45"],
                actionItems: [.init(task: "Send the contract", owner: "me"),
                              .init(task: "Book the kickoff", owner: "Anna", done: true)]))
        let standup = try Self.session(
            root, "2026.12.01-0930", minutes: 15, title: nil, attendees: [], speakers: ["me", "them"],
            segments: [("them", 0, "The build is green again."), ("me", 4_000, "Then we release the pricing page.")],
            summary: nil)
        let old = try Self.session(
            root, "2026.06.01-0900", minutes: 10, title: "Old offsite", attendees: ["Anna Berg"],
            speakers: ["me"], segments: [("me", 0, "Pricing was not on the table yet.")], summary: nil)

        var server = MCPServer(root: root, access: AgentAccess(), now: now)
        func call(_ method: String, _ params: [String: Any] = [:], id: Int = 1) -> [String: Any] {
            let line = MeetingTools.json(["jsonrpc": "2.0", "id": id, "method": method, "params": params])
            guard let reply = server.handle(line), let data = reply.data(using: .utf8),
                let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
            else { return [:] }
            return object
        }
        func tool(_ name: String, _ args: [String: Any] = [:]) -> (text: String, isError: Bool, json: [String: Any]) {
            let result = call("tools/call", ["name": name, "arguments": args])["result"] as? [String: Any] ?? [:]
            let text = ((result["content"] as? [[String: Any]])?.first?["text"] as? String) ?? ""
            let json = (try? JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any]) ?? [:]
            return (text, result["isError"] as? Bool ?? true, json)
        }

        // The protocol, legacy and modern.
        let initialize = call("initialize", ["protocolVersion": "2025-06-18", "capabilities": [:],
                                             "clientInfo": ["name": "selftest", "version": "1"]])
        let initialized = initialize["result"] as? [String: Any] ?? [:]
        c.expect(initialized["protocolVersion"] as? String, "2025-06-18", "initialize answers with the version asked for")
        c.expect((initialized["capabilities"] as? [String: Any])?["tools"] != nil, true, "and offers tools")
        c.expect((call("initialize", ["protocolVersion": "1999-01-01"])["result"] as? [String: Any])?["protocolVersion"]
                    as? String, MCPServer.legacyVersions[0], "an unknown version gets the newest legacy one")
        c.expect(server.handle(#"{"jsonrpc":"2.0","method":"notifications/initialized"}"#), nil,
                 "a notification is never answered")
        let discover = call("server/discover")["result"] as? [String: Any] ?? [:]
        c.expect((discover["supportedVersions"] as? [String])?.first, "2026-07-28", "server/discover leads with 2026-07-28")
        c.expect(discover["resultType"] as? String, "complete", "and marks its result complete")
        let modern = call("tools/list", ["_meta": ["io.modelcontextprotocol/protocolVersion": "2026-07-28"]])
        c.expect((modern["result"] as? [String: Any])?["_meta"] != nil, true, "a modern request is answered with serverInfo")
        let tooNew = call("tools/list", ["_meta": ["io.modelcontextprotocol/protocolVersion": "2099-01-01"]])
        c.expect((tooNew["error"] as? [String: Any])?["code"] as? Int, -32022, "an unknown modern version is refused with -32022")
        c.expect((call("nope/nothing")["error"] as? [String: Any])?["code"] as? Int, -32601, "an unknown method is -32601")
        c.expect(((try? JSONSerialization.jsonObject(with: Data(server.handle("{not json")!.utf8))) as? [String: Any])
                    .flatMap { ($0["error"] as? [String: Any])?["code"] as? Int }, -32700, "garbage is a parse error")
        c.expect(server.handle("{\"jsonrpc\":\"2.0\",\"id\":1,\"method\":\"ping\"}")?.contains("\n"), false,
                 "an answer is one line, as stdio framing needs")

        func names() -> [String] {
            ((call("tools/list")["result"] as? [String: Any])?["tools"] as? [[String: Any]])?
                .compactMap { $0["name"] as? String } ?? []
        }
        c.expect(names(), ["list_meetings", "search_transcripts", "get_meeting", "get_transcript", "list_action_items",
                           "list_people"], "read tools only, in a fixed order, by default")

        // Tools.
        let listed = tool("list_meetings").json
        c.expect(listed["total"] as? Int, 3, "list_meetings lists every meeting")
        c.expect(((listed["meetings"] as? [[String: Any]])?.first)?["id"] as? String, pricing.lastPathComponent,
                 "newest first")
        c.expect(tool("list_meetings", ["since": "7d"]).json["total"] as? Int, 1, "since 7d keeps the last week")
        c.expect(tool("list_meetings", ["until": "2026-12-01"]).json["total"] as? Int, 2,
                 "until a day includes that day")
        c.expect(tool("list_meetings", ["person": "anna"]).json["total"] as? Int, 2, "person matches attendees and speakers")
        c.expect(tool("list_meetings", ["query": "bundle"]).json["total"] as? Int, 1, "query reads the summary")
        c.expect(tool("list_meetings", ["since": "last tuesday"]).isError, true, "a date it cannot read is an error the agent sees")

        let search = tool("search_transcripts", ["query": "pricing"]).json
        c.expect(search["total_hits"] as? Int, 3, "search finds a word in every meeting")
        let words = tool("search_transcripts", ["query": "pricing bundle"]).json
        c.expect(words["total_hits"] as? Int, 1, "all_words wants every word in one paragraph")
        let hit = (words["hits"] as? [[String: Any]])?.first ?? [:]
        c.expect(hit["at"] as? String, "0:05", "a hit says when")
        c.expect(hit["speaker"] as? String, "Anna", "and who")
        c.expect((hit["before"] as? [String])?.first?.hasPrefix("[0:00] me:"), true, "with the paragraph before it")
        c.expect(tool("search_transcripts", ["query": "I'll", "speaker": "me"]).json["total_hits"] as? Int, 1,
                 "speaker me finds what the user said")
        c.expect(tool("search_transcripts", ["query": "PRICING", "match": "phrase"]).json["total_hits"] as? Int, 3,
                 "case does not matter")
        c.expect(tool("search_transcripts", ["query": "x"]).isError, true, "a one-letter search is refused")

        let meeting = tool("get_meeting", ["meeting_id": pricing.lastPathComponent]).json
        c.expect((meeting["summary"] as? [String: Any])?["decisions"] as? [String], ["Bundle at €45"], "get_meeting has the decisions")
        let speakers = meeting["speakers"] as? [[String: Any]] ?? []
        c.expect(speakers.first(where: { $0["label"] as? String == "me" })?["is_you"] as? Bool, true, "and marks the user")
        c.expect(meeting["has_summary"] as? Bool, true, "and says it has a summary")
        c.expect(tool("get_meeting", ["meeting_id": "../../etc"]).isError, true, "an id that is not a listed meeting is refused")

        let transcript = tool("get_transcript", ["meeting_id": pricing.lastPathComponent, "from": "0:10"]).text
        c.expect(transcript.contains("[0:12] me: Good."), true, "get_transcript reads from a time")
        c.expect(transcript.contains("Thanks for making"), false, "and not before it")
        let paged = tool("get_transcript", ["meeting_id": pricing.lastPathComponent, "max_chars": 1000]).text
        c.expect(paged.contains("cursor"), false, "a short transcript comes in one page")

        c.expect(tool("list_action_items").json["total"] as? Int, 1, "list_action_items: open ones by default")
        c.expect(tool("list_action_items", ["status": "all"]).json["total"] as? Int, 2, "all includes done ones")
        let people = tool("list_people").json["people"] as? [[String: Any]] ?? []
        c.expect(people.first?["name"] as? String, "Anna Berg", "list_people ranks the most met first")
        c.expect(people.contains { ($0["name"] as? String) == "them" }, false, "an unnamed voice is not a person")

        // Edits, off then on.
        c.expect(tool("set_action_item", ["meeting_id": pricing.lastPathComponent, "index": 0,
                                          "task": "Send the contract", "done": true]).isError, true,
                 "edits are refused while off")
        server.access = AgentAccess(transcripts: true, days: 0, edits: true)
        c.expect(names().contains("set_action_item"), true, "turned on, the edit tools are listed")
        c.expect(tool("set_action_item", ["meeting_id": pricing.lastPathComponent, "index": 0,
                                          "task": "Book the kickoff", "done": true]).isError, true,
                 "a task that is not at that index is not ticked")
        c.expect(tool("set_action_item", ["meeting_id": pricing.lastPathComponent, "index": 0,
                                          "task": "Send the contract", "done": true]).isError, false, "the right one is")
        c.expect(SessionStore.summary(in: pricing)?.actionItems.first?.done, true, "and the tick is in summary.json")
        _ = tool("rename_meeting", ["meeting_id": standup.lastPathComponent, "name": "Standup"])
        c.expect(SessionStore.name(in: standup), "Standup", "rename_meeting names it")

        // Privacy.
        server.access = AgentAccess(transcripts: false, days: 0, edits: false)
        c.expect(names().contains("search_transcripts") || names().contains("get_transcript"), false,
                 "transcripts off: no transcript tools")
        c.expect(tool("get_transcript", ["meeting_id": "latest"]).text.contains("Settings › Agents"), true,
                 "and asking anyway says where the switch is")
        c.expect((tool("get_meeting", ["meeting_id": pricing.lastPathComponent]).json["transcript"] as? [String: Any])?["hidden"]
                    != nil, true, "get_meeting says the transcript is held back")
        server.access = AgentAccess(transcripts: true, days: 30, edits: false)
        c.expect(tool("list_meetings").json["total"] as? Int, 2, "a 30-day window hides the June offsite")
        c.expect(tool("get_meeting", ["meeting_id": old.lastPathComponent]).isError, true, "even by id")
        try AgentAccess.setHidden(true, pricing)
        c.expect(tool("list_meetings").json["total"] as? Int, 1, "a hidden recording is not listed")
        c.expect(tool("search_transcripts", ["query": "bundle"]).json["total_hits"] as? Int, 0, "nor searched")
        try AgentAccess.setHidden(false, pricing)
        c.expect(AgentAccess.isHidden(pricing), false, "and shows again")

        try AgentAccess.set("transcripts", to: false)
        try AgentAccess.set("days", to: 7)
        c.expect(AgentAccess.current(), AgentAccess(transcripts: false, days: 7, edits: false),
                 "the switches round-trip through config.json")

        // An import is listed by when the meeting was, not when it came in.
        let importRoot = scratch.appendingPathComponent("Imported", isDirectory: true)
        _ = try Self.session(
            importRoot, "2026.12.15-1700", minutes: 5, title: "Imported voice memo", attendees: [], speakers: ["me"],
            segments: [("me", 0, "Recorded weeks ago.")], summary: nil, started: Self.date("2026.11.20-1000"))
        _ = try Self.session(
            importRoot, "2026.12.15-0900", minutes: 5, title: "Morning call", attendees: [], speakers: ["me"],
            segments: [("me", 0, "Recorded today.")], summary: nil)
        let importTools = MeetingTools(root: importRoot, access: AgentAccess(), now: now)
        c.expect(importTools.sessions().map(\.id), ["2026.12.15-0900", "2026.12.15-1700"],
                 "an imported recording sorts by its meeting date")
        c.expect(try importTools.meeting("latest").id, "2026.12.15-0900", "and latest is the newest meeting")

        // Prompts.
        let prompts = (call("prompts/list")["result"] as? [String: Any])?["prompts"] as? [[String: Any]] ?? []
        c.expect(prompts.compactMap { $0["name"] as? String }, ["prepare", "commitments", "decisions", "digest"], "four prompts")
        let prepared = call("prompts/get", ["name": "prepare", "arguments": ["with": "Acme"]])
        c.expect(String(describing: prepared).contains("Acme"), true, "a prompt carries its argument")
        c.expect((call("prompts/get", ["name": "prepare"])["error"] as? [String: Any])?["code"] as? Int, -32602,
                 "a missing argument is invalid params")

        // Connecting an app leaves the rest of its settings alone.
        let codex = """
            model = "gpt-6"

            [mcp_servers.other]
            command = "other"

            [mcp_servers.meetfacts]
            command = "/old/meetfacts"
            args = ["mcp"]

            [mcp_servers.meetfacts.env]
            X = "1"

            [profiles.fast]
            model = "mini"
            """
        let block = AgentClient.tomlBlock(in: codex)
        var removed = codex
        if let block { removed.removeSubrange(block) }
        c.expect(removed.contains("/old/meetfacts") || removed.contains("X = \"1\""), false,
                 "the meetfacts table and its sub-table come out of config.toml")
        c.expect(removed.contains("[mcp_servers.other]") && removed.contains("[profiles.fast]"), true,
                 "and every other table stays")
        c.expect(AgentClient.tomlEntry("/Applications/Meetfacts.app/Contents/MacOS/meetfacts"),
                 "[mcp_servers.meetfacts]\ncommand = \"/Applications/Meetfacts.app/Contents/MacOS/meetfacts\"\nargs = [\"mcp\"]\n",
                 "the entry Codex reads")
    }

    private static func date(_ folder: String) -> Date { SessionStore.date(fromFolderName: folder)! }

    /// One recording folder, as the recorder and transcriber leave it.
    private static func session(
        _ root: URL, _ folder: String, minutes: Int, title: String?, attendees: [String], speakers: [String],
        segments: [(String, Int, String)], summary: MeetingSummary?, started startDate: Date? = nil
    ) throws -> URL {
        let dir = root.appendingPathComponent(folder, isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let started = ISO8601DateFormatter().string(from: startDate ?? date(folder))
        try JSONSerialization.data(withJSONObject: ["started": started, "duration_seconds": Double(minutes * 60)])
            .write(to: dir.appendingPathComponent("meta.json"))
        let transcript = Transcript(
            engine: "selftest", model: "none", created_at: started,
            segments: segments.map { .init(speaker: $0.0, start_ms: $0.1, end_ms: $0.1 + 4_000, text: $0.2) },
            pauses: nil, mic: nil)
        try transcript.write(to: dir)
        try SessionSpeakers(speakers: speakers.map { .init(label: $0, embedding: []) }).write(to: dir)
        if title != nil || !attendees.isEmpty {
            let meeting = MeetingContext(
                title: title, platform: "Zoom", organizer: nil,
                attendees: attendees.map { .init(name: $0, isOrganizer: false) }, sources: ["calendar"])
            let encoder = JSONEncoder()
            encoder.dateEncodingStrategy = .iso8601
            try encoder.encode(meeting).write(to: dir.appendingPathComponent("meeting.json"))
        }
        try summary?.write(to: dir, title: title ?? folder)
        return dir
    }
}
