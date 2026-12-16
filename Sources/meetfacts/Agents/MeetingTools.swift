import Foundation

/// The meeting library as an AI agent sees it through `meetfacts mcp`.
///
/// Built around how people actually use a meeting MCP (Granola, Superwhisper
/// and Vowen users, December 2026): "what did we decide about X", "brief me
/// before my call with Anna", "what did I promise this week", "give me the
/// exact quote". So the tools find first and read second: a search answers
/// with the paragraphs that matched, a transcript comes in time ranges and
/// pages, and a meeting's facts come without its transcript. An agent that
/// pulls ten hour-long transcripts to answer one question has filled its
/// context and answered worse.
///
/// Everything reads the session folders directly, the same files the
/// library window reads: the app need not be running, nothing goes over the
/// network, and what is hidden (`AgentAccess`) is never read at all.
struct MeetingTools {
    let root: URL
    let access: AgentAccess
    var now = Date()

    init(root: URL, access: AgentAccess, now: Date = Date()) {
        self.root = root
        self.access = access
        self.now = now
    }

    /// A refusal or a bad argument, said to the agent as the tool's answer.
    struct Problem: Error, CustomStringConvertible {
        let description: String
        init(_ text: String) { description = text }
    }

    // MARK: - The library

    /// Every session an agent may see, newest first by when the meeting
    /// happened. An imported file's folder is named for the import, not the
    /// meeting, so folder order alone would put last month's import above
    /// today's call, and "latest" would read the wrong meeting.
    func sessions() -> [Session] {
        SessionStore.list(root: root).filter { access.admits($0, now: now) }
            .sorted { a, b in
                let (x, y) = (a.date ?? .distantPast, b.date ?? .distantPast)
                return x != y ? x > y : a.id > b.id
            }
    }

    /// One session by its id (the folder name), or the latest for "latest".
    func meeting(_ id: String) throws -> Session {
        let wanted = id.trimmingCharacters(in: .whitespacesAndNewlines)
        let all = sessions()
        if wanted.isEmpty || wanted.lowercased() == "latest" {
            guard let first = all.first else { throw Problem("There are no meetings to read.") }
            return first
        }
        guard let found = all.first(where: { $0.id == wanted }) else {
            throw Problem(
                "No meeting \"\(wanted)\". It may be outside the meetings this agent may read, "
                    + "or hidden from agents. Use list_meetings to find ids.")
        }
        return found
    }

    /// Sessions inside [since, until], both as the agent gave them.
    func sessions(since: String?, until: String?) throws -> [Session] {
        let from = try since.map { try Self.day($0, now: now, end: false) }
        let to = try until.map { try Self.day($0, now: now, end: true) }
        return sessions().filter { session in
            guard from != nil || to != nil else { return true }
            guard let date = session.date else { return false }
            if let from, date < from { return false }
            if let to, date > to { return false }
            return true
        }
    }

    // MARK: - list_meetings

    func listMeetings(_ args: [String: Any]) throws -> String {
        let query = Self.string(args["query"])
        let person = Self.string(args["person"])
        let limit = Self.int(args["limit"], default: 20, max: 200)
        let offset = Self.int(args["offset"], default: 0, max: Int.max)
        var matched: [[String: Any]] = []
        for session in try sessions(since: Self.string(args["since"]), until: Self.string(args["until"])) {
            let summary = session.hasSummary ? SessionStore.summary(in: session.dir) : nil
            let people = Self.people(in: session)
            if let person, !people.contains(where: { Self.folded($0).contains(Self.folded(person)) }) {
                continue
            }
            if let query {
                var fields = [session.title] + people + (summary?.decisions ?? []) + (summary?.keyPoints ?? [])
                fields += [session.meeting?.platform, session.meeting?.organizer, summary?.title, summary?.overview]
                    .compactMap { $0 }
                let haystack = Self.folded(fields.joined(separator: "\n"))
                guard Self.terms(query).allSatisfy({ haystack.contains($0) }) else { continue }
            }
            matched.append(brief(session, summary: summary, people: people))
        }
        var result: [String: Any] = [
            "total": matched.count,
            "meetings": Array(matched.dropFirst(offset).prefix(limit)),
        ]
        if offset + limit < matched.count { result["next_offset"] = offset + limit }
        if matched.isEmpty { result["note"] = emptyNote() }
        return Self.json(result)
    }

    /// One meeting in a list: enough to choose it, nothing it said.
    private func brief(_ session: Session, summary: MeetingSummary?, people: [String]) -> [String: Any] {
        var row: [String: Any] = [
            "id": session.id,
            "title": session.title,
            "has_transcript": session.hasTranscript && !session.nothingSaid,
            "has_summary": summary.map { !$0.isEmpty } ?? false,
        ]
        if let date = session.date { row["date"] = Self.stamp(date) }
        if let duration = session.duration { row["duration"] = Format.duration(duration) }
        if !people.isEmpty { row["people"] = people }
        if let platform = session.meeting?.platform { row["platform"] = platform }
        if let summary, !summary.overview.isEmpty { row["overview"] = Self.clip(summary.overview, 280) }
        let open = summary?.actionItems.filter { !$0.done }.count ?? 0
        if open > 0 { row["open_action_items"] = open }
        return row
    }

    /// Why a list came back empty, when the reason is a setting.
    private func emptyNote() -> String {
        var why = "No meetings matched."
        if access.days > 0 { why += " Agents may only read the last \(access.days) days (Meetfacts › Settings › Agents)." }
        return why
    }

    // MARK: - search_transcripts

    func searchTranscripts(_ args: [String: Any]) throws -> String {
        guard access.transcripts else { throw Problem(Self.transcriptsOff) }
        guard let query = Self.string(args["query"]) else { throw Problem("query is required.") }
        let mode = Self.string(args["match"]) ?? "all_words"
        guard ["all_words", "any_word", "phrase"].contains(mode) else {
            throw Problem("match is one of all_words, any_word, phrase.")
        }
        let needles = mode == "phrase" ? [Self.folded(query)] : Self.terms(query)
        guard !needles.isEmpty, needles.allSatisfy({ $0.count >= 2 }) else { throw Problem("Search for words of two letters or more.") }
        let speaker = Self.string(args["speaker"])
        let ids = (args["meeting_ids"] as? [Any])?.compactMap { $0 as? String }
        let context = Self.int(args["context"], default: 1, max: 3)
        let limit = Self.int(args["limit"], default: 20, max: 100)

        var hits: [[String: Any]] = []
        var perMeeting: [[String: Any]] = []
        var total = 0
        for session in try sessions(since: Self.string(args["since"]), until: Self.string(args["until"]))
        where session.hasTranscript && (ids == nil || ids!.contains(session.id)) {
            guard let transcript = SessionStore.transcript(in: session.dir) else { continue }
            let blocks = SessionStore.blocks(from: transcript.segments, pauses: transcript.pauses ?? [])
            var here = 0
            for (index, block) in blocks.enumerated() {
                if let speaker, !Self.isSpeaker(block.speaker, speaker, mic: transcript.mic) { continue }
                let text = Self.folded(block.text)
                let found = mode == "any_word"
                    ? needles.contains { text.contains($0) } : needles.allSatisfy { text.contains($0) }
                guard found else { continue }
                here += 1
                total += 1
                guard hits.count < limit else { continue }
                hits.append(Self.hit(blocks, index, in: session, needles: needles, context: context))
            }
            if here > 0 { perMeeting.append(["meeting_id": session.id, "meeting": session.title, "hits": here]) }
        }
        var result: [String: Any] = ["total_hits": total, "meetings_matched": perMeeting.count, "hits": hits]
        if total > hits.count {
            result["note"] = "Showing \(hits.count) of \(total). Narrow with since/until, speaker or meeting_ids, "
                + "or read a meeting with get_transcript around a hit's time."
            result["by_meeting"] = perMeeting
        }
        if total == 0 { result["note"] = emptyNote() }
        return Self.json(result)
    }

    /// One search hit: the paragraph, cut down around the match, and the
    /// paragraphs either side of it.
    private static func hit(
        _ blocks: [TranscriptBlock], _ index: Int, in session: Session, needles: [String], context: Int
    ) -> [String: Any] {
        let block = blocks[index]
        var hit: [String: Any] = [
            "meeting_id": session.id,
            "meeting": session.title,
            "at": Format.clock(block.startMs),
            "speaker": block.speaker,
            "text": excerpt(block.text, around: needles),
        ]
        if let date = session.date { hit["date"] = stamp(date) }
        let before = blocks[max(0, index - context)..<index].map(line)
        let after = blocks[(index + 1)..<min(blocks.count, index + 1 + context)].map(line)
        if !before.isEmpty { hit["before"] = before }
        if !after.isEmpty { hit["after"] = after }
        return hit
    }

    // MARK: - get_meeting

    func getMeeting(_ args: [String: Any]) throws -> String {
        let session = try meeting(Self.string(args["meeting_id"]) ?? "latest")
        let summary = session.hasSummary ? SessionStore.summary(in: session.dir) : nil
        var result = brief(session, summary: summary, people: Self.people(in: session))
        result["folder"] = session.dir.path
        if let date = session.date { result["weekday"] = date.formatted(.dateTime.weekday(.wide)) }
        if let meeting = session.meeting {
            if let organizer = meeting.organizer { result["organizer"] = organizer }
            if !meeting.attendees.isEmpty {
                result["attendees"] = meeting.attendees.map { $0.isOrganizer ? "\($0.name) (organizer)" : $0.name }
            }
        }

        if let transcript = session.hasTranscript ? SessionStore.transcript(in: session.dir) : nil {
            let blocks = SessionStore.blocks(from: transcript.segments, pauses: transcript.pauses ?? [])
            var talk: [String: (ms: Int, words: Int)] = [:]
            for segment in transcript.segments {
                let words = segment.text.split(whereSeparator: \.isWhitespace).count
                guard words > 0 else { continue }
                let old = talk[segment.speaker] ?? (0, 0)
                talk[segment.speaker] = (old.ms + max(0, segment.end_ms - segment.start_ms), old.words + words)
            }
            let spoken = max(1, talk.values.reduce(0) { $0 + $1.ms })
            result["speakers"] = SessionStore.speakerOrder(in: blocks).map { label -> [String: Any] in
                let stats = talk[label] ?? (0, 0)
                var row: [String: Any] = [
                    "label": label,
                    "talk_time": Format.duration(Double(stats.ms) / 1000),
                    "share_percent": Int((Double(stats.ms) / Double(spoken) * 100).rounded()),
                    "words": stats.words,
                ]
                if Self.isSpeaker(label, "me", mic: transcript.mic) { row["is_you"] = true }
                return row
            }
            result["transcript"] = access.transcripts
                ? ["paragraphs": blocks.count, "words": talk.values.reduce(0) { $0 + $1.words },
                   "read_with": "get_transcript"] as [String: Any]
                : ["hidden": Self.transcriptsOff]
        }

        if let summary, !summary.isEmpty {
            var part: [String: Any] = [
                "overview": summary.overview,
                "decisions": summary.decisions,
                "notes": summary.keyPoints,
                "action_items": summary.actionItems.enumerated().map { index, item -> [String: Any] in
                    var row: [String: Any] = ["index": index, "task": item.task, "done": item.done]
                    if let owner = item.owner, !owner.isEmpty { row["owner"] = owner }
                    return row
                },
                "written_by": summary.engine,
                "caution": "A summary is a model's reading and can be wrong. The transcript is the record.",
            ]
            if let coverage = summary.coverage { part["coverage"] = SessionStore.coverageText(coverage) }
            result["summary"] = part
        }
        return Self.json(result)
    }

    // MARK: - get_transcript

    func getTranscript(_ args: [String: Any]) throws -> String {
        guard access.transcripts else { throw Problem(Self.transcriptsOff) }
        let session = try meeting(Self.string(args["meeting_id"]) ?? "latest")
        guard session.hasTranscript, let transcript = SessionStore.transcript(in: session.dir) else {
            throw Problem("\(session.title) has no transcript yet.")
        }
        let from = try Self.string(args["from"]).map(Self.milliseconds) ?? 0
        let to = try Self.string(args["to"]).map(Self.milliseconds) ?? Int.max
        let speaker = Self.string(args["speaker"])
        let maxChars = Self.int(args["max_chars"], default: 30_000, max: 200_000)
        let cursor = Self.int(args["cursor"], default: 0, max: Int.max)

        let blocks = SessionStore.blocks(from: transcript.segments, pauses: transcript.pauses ?? [])
        let chosen = blocks.filter { block in
            block.startMs >= from && block.startMs < to
                && (speaker.map { Self.isSpeaker(block.speaker, $0, mic: transcript.mic) } ?? true)
        }
        var lines: [String] = []
        var used = 0
        var next: Int?
        for (index, block) in chosen.enumerated() where index >= cursor {
            var line = block.pausesBefore.map(\.marker).map { $0 + "\n" }.joined()
            line += "[\(Format.clock(block.startMs))] \(block.speaker): \(block.text)"
            if used + line.count > maxChars, !lines.isEmpty {
                next = index
                break
            }
            lines.append(line)
            used += line.count + 1
        }

        var head = ["# \(session.title)"]
        head.append(([session.date.map(Self.stamp), session.duration.map(Format.duration)].compactMap { $0 })
            .joined(separator: " · "))
        head.append("meeting_id: \(session.id)")
        head.append("\"\(transcript.mic ?? "me")\" is the person who recorded this (their microphone).")
        if from > 0 || to < Int.max || speaker != nil {
            head.append("Showing: " + [from > 0 ? "from \(Format.clock(from))" : nil,
                                       to < Int.max ? "to \(Format.clock(to))" : nil,
                                       speaker.map { "speaker \($0)" }].compactMap { $0 }.joined(separator: ", "))
        }
        if chosen.isEmpty { lines = ["(nothing said in this range)"] }
        var text = head.joined(separator: "\n") + "\n\n" + lines.joined(separator: "\n")
        if let next {
            text += "\n\n[More follows: call get_transcript again with cursor \(next). "
                + "\(chosen.count - next) of \(chosen.count) paragraphs left.]"
        }
        return text
    }

    // MARK: - list_action_items

    func listActionItems(_ args: [String: Any]) throws -> String {
        let status = Self.string(args["status"]) ?? "open"
        guard ["open", "done", "all"].contains(status) else { throw Problem("status is one of open, done, all.") }
        let owner = Self.string(args["owner"])
        let query = Self.string(args["query"])
        let limit = Self.int(args["limit"], default: 100, max: 500)
        let tracked = SessionStore.actionItems(
            in: try sessions(since: Self.string(args["since"]), until: Self.string(args["until"])),
            includingDone: status != "open")
        let items = tracked.filter { action in
            if status == "done", !action.item.done { return false }
            if let owner, !Self.folded(action.item.owner ?? "").contains(Self.folded(owner)) { return false }
            if let query, !Self.terms(query).allSatisfy({ Self.folded(action.item.task).contains($0) }) { return false }
            return true
        }
        let rows = items.prefix(limit).map { action -> [String: Any] in
            var row: [String: Any] = [
                "meeting_id": action.session.id, "meeting": action.session.title,
                "index": action.index, "task": action.item.task, "done": action.item.done,
            ]
            if let owner = action.item.owner, !owner.isEmpty { row["owner"] = owner }
            if let date = action.session.date { row["date"] = Self.stamp(date) }
            return row
        }
        var result: [String: Any] = ["total": items.count, "items": Array(rows)]
        if items.isEmpty { result["note"] = "No action items matched. Only meetings with a summary have them." }
        return Self.json(result)
    }

    // MARK: - list_people

    func listPeople(_ args: [String: Any]) throws -> String {
        let query = Self.string(args["query"])
        let limit = Self.int(args["limit"], default: 50, max: 500)
        struct Seen { var name: String; var meetings: [Session] = [] }
        var people: [String: Seen] = [:]
        for session in try sessions(since: Self.string(args["since"]), until: Self.string(args["until"])) {
            for name in Self.people(in: session) {
                let key = Self.folded(name)
                if let query, !key.contains(Self.folded(query)) { continue }
                people[key, default: Seen(name: name)].meetings.append(session)
            }
        }
        let ranked = people.values.sorted {
            $0.meetings.count != $1.meetings.count ? $0.meetings.count > $1.meetings.count : $0.name < $1.name
        }
        let rows = ranked.prefix(limit).map { seen -> [String: Any] in
            var row: [String: Any] = [
                "name": seen.name, "meetings": seen.meetings.count,
                "recent": seen.meetings.prefix(5).map { ["meeting_id": $0.id, "meeting": $0.title] },
            ]
            if let last = seen.meetings.first?.date { row["last_met"] = Self.stamp(last) }
            if let first = seen.meetings.last?.date { row["first_met"] = Self.stamp(first) }
            return row
        }
        var result: [String: Any] = ["total": ranked.count, "people": Array(rows)]
        if ranked.isEmpty {
            result["note"] = "No named people found. Names come from the calendar and from speakers "
                + "named in Meetfacts; unnamed voices (them, them 2) are not listed."
        }
        return Self.json(result)
    }

    // MARK: - Edits, only when allowed

    func setActionItem(_ args: [String: Any]) throws -> String {
        guard access.edits else { throw Problem(Self.editsOff) }
        guard let id = Self.string(args["meeting_id"]) else { throw Problem("meeting_id is required.") }
        let session = try meeting(id)
        guard let index = args["index"] as? Int, let task = Self.string(args["task"]), let done = args["done"] as? Bool
        else { throw Problem("meeting_id, index, task and done are required.") }
        do {
            try SessionStore.setActionItem(at: index, task: task, done: done, in: session.dir)
        } catch is SessionStore.ActionItemChanged {
            throw Problem("That action item is not at index \(index) any more. Read the meeting again with get_meeting.")
        }
        return "\(done ? "Ticked off" : "Reopened"): \(task) (\(session.title))"
    }

    func renameMeeting(_ args: [String: Any]) throws -> String {
        guard access.edits else { throw Problem(Self.editsOff) }
        guard let id = Self.string(args["meeting_id"]) else { throw Problem("meeting_id is required.") }
        let session = try meeting(id)
        let name = (args["name"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard name.count <= 200 else { throw Problem("Keep the name under 200 characters.") }
        try SessionStore.rename(session, to: name)
        return name.isEmpty ? "Name cleared: \(session.derivedTitle)" : "Renamed \(session.title) to \(name)"
    }

    static let transcriptsOff = "Transcripts are not shared with agents (Meetfacts › Settings › Agents). "
        + "Titles, people, summaries and action items still are."
    static let editsOff = "Agents may not change meetings (Meetfacts › Settings › Agents)."

    // MARK: - Helpers

    /// The people in a session: calendar attendees, then speakers named in
    /// Meetfacts, each once. "me" and "them 2" name nobody and are left out.
    static func people(in session: Session) -> [String] {
        var seen: Set<String> = []
        var out: [String] = []
        let speakers = SessionSpeakers.read(from: session.dir)?.speakers.map(\.label) ?? []
        for name in (session.meeting?.attendees.map(\.name) ?? []) + speakers.filter(SessionStore.isNamed) {
            let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty, seen.insert(folded(trimmed)).inserted else { continue }
            out.append(trimmed)
        }
        return out
    }

    /// Whether `label` is the speaker asked for. "me" (or "you") is whoever
    /// recorded, under whatever name their microphone has been given.
    static func isSpeaker(_ label: String, _ wanted: String, mic: String?) -> Bool {
        let want = folded(wanted)
        if want == "me" || want == "you" || want == "i" {
            return label == "me" || (mic != nil && label == mic)
        }
        return folded(label).contains(want)
    }

    static func folded(_ text: String) -> String { SessionStore.searchFolded(text) }

    /// Words to look for, folded: quoted phrases kept whole.
    static func terms(_ query: String) -> [String] {
        var out: [String] = []
        for (index, part) in query.components(separatedBy: "\"").enumerated() {
            if index % 2 == 1 {
                let phrase = part.trimmingCharacters(in: .whitespaces)
                if !phrase.isEmpty { out.append(folded(phrase)) }
            } else {
                out += part.split(whereSeparator: { $0.isWhitespace || $0 == "," }).map { folded(String($0)) }
            }
        }
        return out
    }

    /// A paragraph cut down to the part around its first match.
    static func excerpt(_ text: String, around needles: [String], width: Int = 600) -> String {
        guard text.count > width else { return text }
        let lower = folded(text)
        let first = needles.compactMap { lower.range(of: $0)?.lowerBound }.min()
        let offset = first.map { lower.distance(from: lower.startIndex, to: $0) } ?? 0
        let start = max(0, min(offset - width / 3, text.count - width))
        let from = text.index(text.startIndex, offsetBy: start)
        let to = text.index(from, offsetBy: width)
        return (start > 0 ? "…" : "") + String(text[from..<to]) + (to < text.endIndex ? "…" : "")
    }

    static func line(_ block: TranscriptBlock) -> String {
        "[\(Format.clock(block.startMs))] \(block.speaker): \(clip(block.text, 300))"
    }

    static func clip(_ text: String, _ count: Int) -> String {
        text.count > count ? String(text.prefix(count)) + "…" : text
    }

    static func string(_ value: Any?) -> String? {
        guard let text = (value as? String)?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty
        else { return nil }
        return text
    }

    static func int(_ value: Any?, default fallback: Int, max cap: Int) -> Int {
        let number = (value as? Int) ?? (value as? Double).map { Int($0) } ?? (value as? String).flatMap { Int($0) }
        return Swift.min(cap, Swift.max(0, number ?? fallback))
    }

    /// "2026-12-01", or "7d" / "2w" / "3m" back from now. `end` takes the
    /// last moment of that day, so until 2026-12-01 includes the first.
    static func day(_ text: String, now: Date, end: Bool) throws -> Date {
        let calendar = Calendar.current
        let lower = text.lowercased()
        if let unit = lower.last, "dwmy".contains(unit), let count = Int(lower.dropLast()), count >= 0 {
            let component: Calendar.Component = unit == "d" ? .day : unit == "w" ? .weekOfYear : unit == "m" ? .month : .year
            return calendar.date(byAdding: component, value: -count, to: now) ?? now
        }
        if lower == "today" { return end ? now : calendar.startOfDay(for: now) }
        let parts = text.split(separator: "-").compactMap { Int($0) }
        if parts.count == 3, let date = calendar.date(from: DateComponents(year: parts[0], month: parts[1], day: parts[2])) {
            return end ? calendar.date(byAdding: DateComponents(day: 1, second: -1), to: date) ?? date : date
        }
        if let date = ISO8601DateFormatter().date(from: text) { return date }
        throw Problem("Dates are YYYY-MM-DD, today, or a span back from now like 7d, 2w, 3m.")
    }

    /// "12:03", "1:02:03" or plain seconds, as milliseconds.
    static func milliseconds(_ text: String) throws -> Int {
        let parts = text.split(separator: ":").map { Double($0) }
        guard !parts.isEmpty, parts.count <= 3, parts.allSatisfy({ $0 != nil && $0! >= 0 }) else {
            throw Problem("Times are m:ss, h:mm:ss or seconds, from the start of the recording.")
        }
        let seconds = parts.compactMap { $0 }.reduce(0) { $0 * 60 + $1 }
        return Int(seconds * 1000)
    }

    static func stamp(_ date: Date) -> String {
        let formatter = ISO8601DateFormatter()
        formatter.timeZone = .current
        return formatter.string(from: date)
    }

    static func json(_ object: Any) -> String {
        guard let data = try? JSONSerialization.data(
            withJSONObject: object, options: [.sortedKeys, .withoutEscapingSlashes])
        else { return "{}" }
        return String(decoding: data, as: UTF8.self)
    }
}
