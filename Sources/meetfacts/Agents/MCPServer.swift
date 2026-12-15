import Foundation

/// Meetfacts as a Model Context Protocol server, over stdio.
///
/// Claude, Cursor, Codex, LM Studio or any MCP client starts `meetfacts mcp`
/// and talks JSON-RPC on its stdin and stdout, one message per line. Nothing
/// listens on a port and nothing leaves the Mac except what the client itself
/// sends on to its model.
///
/// Dual-era (MCP 2026-07-28 "Versioning"): a client that opens with
/// `initialize` is served the legacy revision it asked for; a client that
/// sends the version in each request's `_meta`, or probes `server/discover`,
/// is served statelessly. Every request reads the settings and the library
/// afresh, so there is no session state to lose either way.
///
/// No SDK: the stdio protocol is a handful of methods, and every dependency
/// in this binary is one more thing to sign, notarize and keep current.
struct MCPServer {
    var root: URL?
    /// Instead of the saved settings, for the selftest.
    var access: AgentAccess?
    var now: Date?

    static let modernVersions = ["2026-07-28"]
    /// Newest first: an `initialize` asking for something else gets the first.
    static let legacyVersions = ["2025-11-25", "2025-06-18", "2025-03-26", "2024-11-05"]

    static var serverInfo: [String: Any] {
        ["name": "meetfacts", "title": "Meetfacts", "version": PolarConfig.appVersion,
         "websiteUrl": "https://meetfacts.com"]
    }

    static let instructions = """
        Meetfacts records meetings on this Mac and transcribes them on-device. These tools read that library.
        Find first, then read: list_meetings, search_transcripts, list_action_items and list_people answer \
        most questions without whole transcripts. Read a transcript with get_transcript, by time range \
        (from/to around a search hit) or page by page with cursor, rather than all of a long meeting at once.
        Speaker "me" (or the name the microphone was given, marked is_you) is the person using Meetfacts; \
        "them", "them 2" are voices nobody has named yet.
        Summaries are a model's reading and can be wrong; when it matters, check the transcript and quote it \
        with the meeting title and the time, like [12:03].
        """

    // MARK: - The loop

    /// Read requests from stdin until it closes, answering each on stdout.
    func serve() {
        // Unbuffered writes, so an answer is never stuck behind a full
        // buffer while the client waits for it.
        while let line = readLine(strippingNewline: true) {
            guard let reply = handle(line) else { continue }
            var data = Data(reply.utf8)
            data.append(0x0A)
            try? FileHandle.standardOutput.write(contentsOf: data)
        }
    }

    /// One line in, the line to send back (nil for a notification).
    func handle(_ line: String) -> String? {
        let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        guard let parsed = try? JSONSerialization.jsonObject(with: Data(trimmed.utf8)) else {
            return MeetingTools.json(Self.error(id: NSNull(), code: -32700, "Parse error"))
        }
        // A batch, which 2025-03-26 allowed.
        if let batch = parsed as? [Any] {
            let replies = batch.compactMap { respond(to: $0) }
            return replies.isEmpty ? nil : MeetingTools.json(replies)
        }
        return respond(to: parsed).map { MeetingTools.json($0) }
    }

    private func respond(to message: Any) -> [String: Any]? {
        guard let request = message as? [String: Any], let method = request["method"] as? String else {
            return Self.error(id: NSNull(), code: -32600, "Invalid request")
        }
        // A notification (no id) is never answered, whatever it is.
        guard let id = request["id"], !(id is NSNull) else { return nil }
        let params = request["params"] as? [String: Any] ?? [:]
        let meta = params["_meta"] as? [String: Any]
        let modernVersion = meta?["io.modelcontextprotocol/protocolVersion"] as? String
        if let modernVersion, !Self.modernVersions.contains(modernVersion), method != "initialize" {
            return Self.error(
                id: id, code: -32022, "Unsupported protocol version",
                data: ["supported": Self.modernVersions + Self.legacyVersions, "requested": modernVersion])
        }

        var result: [String: Any]
        do {
            switch method {
            case "initialize":
                let asked = params["protocolVersion"] as? String ?? ""
                result = [
                    "protocolVersion": Self.legacyVersions.contains(asked) ? asked : Self.legacyVersions[0],
                    "capabilities": Self.capabilities,
                    "serverInfo": Self.serverInfo,
                    "instructions": Self.instructions,
                ]
            case "server/discover":
                result = [
                    "supportedVersions": Self.modernVersions + Self.legacyVersions,
                    "capabilities": Self.capabilities,
                    "instructions": Self.instructions,
                    "ttlMs": 0, "cacheScope": "private",
                ]
            case "ping":
                result = [:]
            case "tools/list":
                result = ["tools": tools().map(\.listing), "ttlMs": 0, "cacheScope": "private"]
            case "tools/call":
                result = callTool(params)
            case "prompts/list":
                result = ["prompts": MCPPrompt.all.map(\.listing), "ttlMs": 0, "cacheScope": "private"]
            case "prompts/get":
                result = try MCPPrompt.get(params)
            default:
                return Self.error(id: id, code: -32601, "Method not found: \(method)")
            }
        } catch let problem as MeetingTools.Problem {
            return Self.error(id: id, code: -32602, problem.description)
        } catch {
            return Self.error(id: id, code: -32603, "\(error)")
        }
        result["resultType"] = "complete"
        if modernVersion != nil || method == "server/discover" {
            result["_meta"] = ["io.modelcontextprotocol/serverInfo": Self.serverInfo]
        }
        return ["jsonrpc": "2.0", "id": id, "result": result]
    }

    nonisolated(unsafe) static let capabilities: [String: Any] = [
        "tools": ["listChanged": false],
        "prompts": ["listChanged": false],
    ]

    static func error(id: Any, code: Int, _ message: String, data: Any? = nil) -> [String: Any] {
        var error: [String: Any] = ["code": code, "message": message]
        if let data { error["data"] = data }
        return ["jsonrpc": "2.0", "id": id, "error": error]
    }

    // MARK: - Tools

    private var library: MeetingTools {
        MeetingTools(root: root ?? Config.resolveRoot(cliOverride: nil),
                     access: access ?? AgentAccess.current(), now: now ?? Date())
    }

    /// The tools this agent may use under the current settings, always in
    /// the same order (clients cache the list against it).
    func tools() -> [MCPTool] {
        let access = access ?? AgentAccess.current()
        return MCPTool.all.filter { tool in
            switch tool.needs {
            case .nothing: return true
            case .transcripts: return access.transcripts
            case .edits: return access.edits
            }
        }
    }

    /// A tool's own failure is its answer, marked as an error, so the agent
    /// reads it and tries again; only a tool that does not exist is a
    /// protocol error (MCP "Tools", error handling).
    private func callTool(_ params: [String: Any]) -> [String: Any] {
        let name = params["name"] as? String ?? ""
        let args = params["arguments"] as? [String: Any] ?? [:]
        guard let tool = tools().first(where: { $0.name == name }) else {
            let known = MCPTool.all.contains { $0.name == name }
            return Self.toolResult(
                known ? "\(name) is turned off in Meetfacts › Settings › Agents." : "No tool called \(name).",
                isError: true)
        }
        do {
            return Self.toolResult(try tool.run(library, args), isError: false)
        } catch {
            return Self.toolResult("\(error)", isError: true)
        }
    }

    static func toolResult(_ text: String, isError: Bool) -> [String: Any] {
        ["content": [["type": "text", "text": text]], "isError": isError]
    }
}

/// One tool, as listed to the agent and run for it.
struct MCPTool {
    enum Needs { case nothing, transcripts, edits }

    let name: String
    let title: String
    let description: String
    let properties: [String: Any]
    var required: [String] = []
    var needs = Needs.nothing
    let run: (MeetingTools, [String: Any]) throws -> String

    var listing: [String: Any] {
        var schema: [String: Any] = ["type": "object", "properties": properties, "additionalProperties": false]
        if !required.isEmpty { schema["required"] = required }
        return [
            "name": name, "title": title, "description": description, "inputSchema": schema,
            "annotations": [
                "title": title,
                "readOnlyHint": needs != .edits,
                "destructiveHint": false,
                "idempotentHint": true,
                "openWorldHint": false,
            ],
        ]
    }

    private static func text(_ description: String) -> [String: Any] {
        ["type": "string", "description": description]
    }

    private static func number(_ description: String, min: Int = 0, max: Int) -> [String: Any] {
        ["type": "integer", "description": description, "minimum": min, "maximum": max]
    }

    nonisolated(unsafe) private static let since = text("Only meetings on or after this day: YYYY-MM-DD, today, or back from now like 7d, 2w, 3m.")
    nonisolated(unsafe) private static let until = text("Only meetings on or before this day, same forms as since.")
    nonisolated(unsafe) private static let meetingID = text("The meeting's id from list_meetings or a search hit, or \"latest\".")

    nonisolated(unsafe) static let all: [MCPTool] = [
        MCPTool(
            name: "list_meetings", title: "List meetings",
            description: "Meetings recorded with Meetfacts, newest first: id, title, date, length, people, "
                + "a short overview and how many action items are open. Filter by date, by a person, or by words "
                + "in the title, people, summary and decisions (not the transcript: use search_transcripts for what was said).",
            properties: [
                "since": since, "until": until,
                "query": text("Words that must all appear in the title, people or summary."),
                "person": text("Only meetings with this person, from the calendar or a named speaker."),
                "limit": number("How many to return, default 20.", min: 1, max: 200),
                "offset": number("Skip this many, for the next page (next_offset).", max: 1_000_000),
            ],
            run: { try $0.listMeetings($1) }),
        MCPTool(
            name: "search_transcripts", title: "Search what was said",
            description: "Find what was said across every transcript. Returns the matching paragraphs with meeting, "
                + "time and speaker, plus the paragraphs around them, so most questions are answered without "
                + "reading whole transcripts. Matching ignores case and accents. Use speaker \"me\" for what the "
                + "user said themself, e.g. commitments like \"I'll\" or \"I will\".",
            properties: [
                "query": text("Words to find. By default every word must be in the same paragraph; put a phrase in quotes to keep it together."),
                "match": ["type": "string", "enum": ["all_words", "any_word", "phrase"],
                          "description": "all_words (default), any_word, or phrase for the whole query as written."],
                "speaker": text("Only this speaker: a name, a label like \"them 2\", or \"me\" for the user."),
                "since": since, "until": until,
                "meeting_ids": ["type": "array", "items": ["type": "string"], "description": "Only these meetings."],
                "context": number("Paragraphs before and after each hit, 0 to 3, default 1.", max: 3),
                "limit": number("Most hits to return, default 20.", min: 1, max: 100),
            ],
            required: ["query"], needs: .transcripts,
            run: { try $0.searchTranscripts($1) }),
        MCPTool(
            name: "get_meeting", title: "Read a meeting",
            description: "One meeting's facts without its transcript: date, platform, organizer, attendees, each "
                + "speaker's talk time and share, and the summary (overview, decisions, notes, action items with "
                + "their index and owner).",
            properties: ["meeting_id": meetingID],
            run: { try $0.getMeeting($1) }),
        MCPTool(
            name: "get_transcript", title: "Read a transcript",
            description: "A meeting's transcript as timestamped paragraphs, \"[12:03] Anna: …\". Read a time range "
                + "(from/to, e.g. around a search hit) or one speaker; long transcripts come in pages, continue "
                + "with the cursor the answer gives.",
            properties: [
                "meeting_id": meetingID,
                "from": text("Start time in the recording: m:ss, h:mm:ss or seconds."),
                "to": text("End time in the recording, same forms."),
                "speaker": text("Only this speaker, or \"me\" for the user."),
                "cursor": number("Where to continue, from the previous answer.", max: 1_000_000),
                "max_chars": number("Most characters per page, default 30000.", min: 1000, max: 200_000),
            ],
            required: ["meeting_id"], needs: .transcripts,
            run: { try $0.getTranscript($1) }),
        MCPTool(
            name: "list_action_items", title: "List action items",
            description: "Action items from meeting summaries, across all meetings, newest meeting first, each "
                + "with its owner, whether it is done, and the meeting it came from. Open items by default.",
            properties: [
                "status": ["type": "string", "enum": ["open", "done", "all"], "description": "open (default), done or all."],
                "owner": text("Only items whose owner contains this, e.g. a name or \"me\"."),
                "query": text("Words that must all appear in the task."),
                "since": since, "until": until,
                "limit": number("Most items to return, default 100.", min: 1, max: 500),
            ],
            run: { try $0.listActionItems($1) }),
        MCPTool(
            name: "list_people", title: "List people",
            description: "The people in your meetings, from the calendar and from speakers named in Meetfacts, "
                + "most-met first, with when you last and first met and their latest meetings. Start here to "
                + "prepare for a conversation with someone.",
            properties: [
                "query": text("Only names containing this."),
                "since": since, "until": until,
                "limit": number("Most people to return, default 50.", min: 1, max: 500),
            ],
            run: { try $0.listPeople($1) }),
        MCPTool(
            name: "set_action_item", title: "Tick an action item",
            description: "Mark one action item done or open again. Give the task text exactly as get_meeting or "
                + "list_action_items showed it, so a summary rewritten since cannot tick the wrong item.",
            properties: [
                "meeting_id": meetingID,
                "index": number("The item's index.", max: 1000),
                "task": text("The task text, as listed."),
                "done": ["type": "boolean", "description": "true to tick off, false to reopen."],
            ],
            required: ["meeting_id", "index", "task", "done"], needs: .edits,
            run: { try $0.setActionItem($1) }),
        MCPTool(
            name: "rename_meeting", title: "Rename a meeting",
            description: "Give a meeting a name, or clear it with an empty name to go back to the calendar title or date.",
            properties: ["meeting_id": meetingID, "name": text("The new name; empty clears it.")],
            required: ["meeting_id", "name"], needs: .edits,
            run: { try $0.renameMeeting($1) }),
    ]
}

/// Ready-made requests, which clients offer as slash commands
/// (`/mcp__meetfacts__prepare` in Claude Code).
struct MCPPrompt {
    let name: String
    let title: String
    let description: String
    let arguments: [(name: String, description: String, required: Bool)]
    let text: ([String: String]) -> String

    var listing: [String: Any] {
        ["name": name, "title": title, "description": description,
         "arguments": arguments.map { ["name": $0.name, "description": $0.description, "required": $0.required] }]
    }

    static func get(_ params: [String: Any]) throws -> [String: Any] {
        let name = params["name"] as? String ?? ""
        guard let prompt = all.first(where: { $0.name == name }) else {
            throw MeetingTools.Problem("No prompt called \(name).")
        }
        let given = (params["arguments"] as? [String: Any] ?? [:]).compactMapValues { $0 as? String }
        for argument in prompt.arguments where argument.required && (given[argument.name] ?? "").isEmpty {
            throw MeetingTools.Problem("\(argument.name) is required.")
        }
        return ["description": prompt.description,
                "messages": [["role": "user", "content": ["type": "text", "text": prompt.text(given)]]]]
    }

    nonisolated(unsafe) static let all: [MCPPrompt] = [
        MCPPrompt(
            name: "prepare", title: "Prepare for a meeting",
            description: "A brief before you talk to someone, or about something, again.",
            arguments: [("with", "A person, company or topic.", true)],
            text: { args in
                let who = args["with"] ?? ""
                return """
                    Brief me before my next conversation with or about \(who), from my Meetfacts meetings.
                    Use list_people and list_meetings to find the meetings, get_meeting for their summaries, and \
                    search_transcripts for what was actually said. Give me: what we last discussed and when, what \
                    was decided, what is still open (and who owes it), anything I promised, and three questions \
                    worth asking. Cite each point with the meeting title and time.
                    """
            }),
        MCPPrompt(
            name: "commitments", title: "What did I promise?",
            description: "Everything you said you would do, from summaries and from your own words.",
            arguments: [("since", "How far back, e.g. 7d or 2026-12-01. Default 7d.", false)],
            text: { args in
                let since = args["since"].flatMap { $0.isEmpty ? nil : $0 } ?? "7d"
                return """
                    List every commitment I made in my Meetfacts meetings since \(since).
                    Take open action items from list_action_items, then search_transcripts with speaker "me" \
                    for what I said I would do ("I'll", "I will", "let me", "I need to", "I'm going to", and the \
                    same in any other language the meetings are in). Merge duplicates. For each: what, for whom, \
                    by when if said, and the meeting and time. Flag anything time-sensitive first.
                    """
            }),
        MCPPrompt(
            name: "decisions", title: "What was decided?",
            description: "The decisions on a topic, over time, with the words they were made in.",
            arguments: [("about", "The topic.", true), ("since", "How far back. Default: all meetings.", false)],
            text: { args in
                let since = args["since"].flatMap { $0.isEmpty ? nil : " since \($0)" } ?? ""
                return """
                    What was decided about \(args["about"] ?? "")\(since) in my Meetfacts meetings?
                    Check the decisions in get_meeting summaries, then confirm each in the transcript with \
                    search_transcripts. Order them by date, say who decided, quote the words with meeting and \
                    time, and point out any decision a later meeting changed.
                    """
            }),
        MCPPrompt(
            name: "digest", title: "Week in meetings",
            description: "A digest of recent meetings: decisions, open items, who you met.",
            arguments: [("since", "How far back. Default 7d.", false)],
            text: { args in
                let since = args["since"].flatMap { $0.isEmpty ? nil : $0 } ?? "7d"
                return """
                    Give me a digest of my Meetfacts meetings since \(since): one line per meeting, then the \
                    decisions, the open action items by owner, and the people I met most. Use list_meetings, \
                    get_meeting and list_action_items; read transcripts only to settle something unclear.
                    """
            }),
    ]
}
