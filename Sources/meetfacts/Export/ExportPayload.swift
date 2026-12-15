import Foundation

/// One finished meeting, as every destination sees it: read once from the
/// session folder, then rendered for a file, a chat message, a Notion page
/// or a webhook.
struct ExportMeeting: Equatable {
    struct Section: Equatable {
        let title: String
        let items: [String]
        /// Prose, for a section the template asks for as a paragraph.
        var text: String? = nil
    }

    /// The session folder's name: stable, and unique on this Mac.
    let id: String
    let title: String
    let date: Date?
    let duration: TimeInterval?
    let platform: String?
    let organizer: String?
    /// From the calendar, then any speaker someone named.
    let people: [String]
    let templateID: String?
    let templateName: String?
    let summary: MeetingSummary?
    /// Template-specific sections, when the template wrote any.
    let sections: [Section]
    /// What was typed during the meeting (notes.md).
    let notes: String?
    /// The transcript in Markdown, without its title line.
    let transcript: String?

    static func load(_ session: Session) -> ExportMeeting {
        let dir = session.dir
        let raw = (try? Data(contentsOf: dir.appendingPathComponent("summary.json")))
            .flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }
        let sections = (raw?["sections"] as? [[String: Any]] ?? []).compactMap { entry -> Section? in
            guard let title = entry["title"] as? String else { return nil }
            let items = (entry["items"] as? [Any] ?? []).compactMap { $0 as? String }
            let text = (entry["text"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !items.isEmpty || text?.isEmpty == false else { return nil }
            return Section(title: title, items: items, text: text?.isEmpty == false ? text : nil)
        }
        var people = session.meeting?.attendees.map(\.name).filter { !$0.isEmpty } ?? []
        for entry in SessionSpeakers.read(from: dir)?.speakers ?? [] {
            let name = entry.label
            if SessionStore.isNamed(name), !people.contains(name) { people.append(name) }
        }
        let notes = (try? String(contentsOf: dir.appendingPathComponent("notes.md"), encoding: .utf8))?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return ExportMeeting(
            id: session.id, title: session.title, date: session.date, duration: session.duration,
            platform: session.meeting?.platform, organizer: session.meeting?.organizer, people: people,
            templateID: raw?["template"] as? String ?? (raw == nil ? nil : "general"),
            templateName: raw?["templateName"] as? String,
            summary: SessionStore.summary(in: dir).flatMap { $0.isEmpty ? nil : $0 },
            sections: sections,
            notes: notes?.isEmpty == false ? notes : nil,
            transcript: SessionStore.transcriptMarkdown(for: session).map(Self.droppingTitle))
    }

    /// `Transcript.rendered` heads the text with "# title"; every
    /// destination has its own place for the title.
    static func droppingTitle(_ markdown: String) -> String {
        var lines = markdown.split(separator: "\n", omittingEmptySubsequences: false)
        if lines.first?.hasPrefix("# ") == true { lines.removeFirst() }
        // …then the engine line, which says which model wrote it: a note
        // for the record on disk, noise in someone's vault or channel.
        while lines.first?.trimmingCharacters(in: .whitespaces).isEmpty == true { lines.removeFirst() }
        if lines.first?.hasPrefix("engine: ") == true { lines.removeFirst() }
        return lines.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
    }

    func actionItems(openOnly: Bool) -> [MeetingSummary.ActionItem] {
        (summary?.actionItems ?? []).filter { !openOnly || !$0.done }
    }

    /// "Tue 15 Dec 2026, 14:00 · 42m · Zoom · Ana Ruiz"
    var detailLine: String {
        var parts: [String] = []
        if let date { parts.append(date.formatted(date: .abbreviated, time: .shortened)) }
        if let duration { parts.append(Format.duration(duration)) }
        if let platform { parts.append(platform) }
        if let organizer, !organizer.isEmpty { parts.append(organizer) }
        return parts.joined(separator: " · ")
    }
}

/// The renderings. Pure functions of a meeting and a destination, so the
/// Settings preview shows exactly what will be sent.
enum ExportRender {
    // MARK: Markdown, for a folder

    /// A note with YAML front matter Obsidian reads as properties (and Dataview
    /// can query): date, people, template, tags.
    static func markdown(_ m: ExportMeeting, _ d: ExportDestination) -> String {
        var out = "---\n"
        out += "title: \(yaml(m.title))\n"
        if let date = m.date { out += "date: \(isoLocal(date))\n" }
        if d.includes(.details) {
            if let duration = m.duration { out += "duration_minutes: \(Int((duration / 60).rounded()))\n" }
            if let platform = m.platform { out += "app: \(yaml(platform))\n" }
            if let organizer = m.organizer, !organizer.isEmpty { out += "organizer: \(yaml(organizer))\n" }
        }
        if d.includes(.attendees), !m.people.isEmpty {
            out += "people:\n"
            for person in m.people { out += "  - \(yaml(d.wikiLinks ? "[[\(person)]]" : person))\n" }
        }
        if let template = m.templateName ?? m.templateID { out += "template: \(yaml(template))\n" }
        if !d.tags.isEmpty {
            out += "tags:\n"
            for tag in d.tags { out += "  - \(yaml(tag.replacingOccurrences(of: " ", with: "-")))\n" }
        }
        out += "meetfacts_id: \(yaml(m.id))\n"
        out += "---\n\n# \(m.title)\n\n"
        if d.includes(.details), !m.detailLine.isEmpty { out += "*\(m.detailLine)*\n\n" }
        if d.includes(.attendees), !m.people.isEmpty {
            let names = m.people.map { d.wikiLinks ? "[[\($0)]]" : $0 }
            out += "**People:** \(names.joined(separator: ", "))\n\n"
        }
        out += summaryMarkdown(m, d)
        if d.includes(.notes), let notes = m.notes { out += "## My notes\n\n\(notes)\n\n" }
        if d.includes(.transcript), let transcript = m.transcript, !transcript.isEmpty {
            out += "## Transcript\n\n\(transcript)\n"
        }
        return out.trimmingCharacters(in: .whitespacesAndNewlines) + "\n"
    }

    private static func summaryMarkdown(_ m: ExportMeeting, _ d: ExportDestination) -> String {
        guard let s = m.summary else { return "" }
        var out = ""
        if d.includes(.overview), !s.overview.isEmpty { out += "\(s.overview)\n\n" }
        if d.includes(.decisions), !s.decisions.isEmpty {
            out += "## Decisions\n\n" + s.decisions.map { "- \($0)\n" }.joined() + "\n"
        }
        let items = m.actionItems(openOnly: d.openItemsOnly)
        if d.includes(.actionItems), !items.isEmpty {
            out += "## Action items\n\n"
            for item in items {
                out += "- [\(item.done ? "x" : " ")] \(item.task)"
                if let owner = item.owner, !owner.isEmpty {
                    out += " — " + (d.wikiLinks ? "[[\(owner)]]" : "**\(owner)**")
                }
                out += "\n"
            }
            out += "\n"
        }
        if d.includes(.keyPoints), !s.keyPoints.isEmpty {
            out += "## Key points\n\n" + s.keyPoints.map { "- \($0)\n" }.joined() + "\n"
        }
        if d.includes(.sections) {
            for section in m.sections {
                out += "## \(section.title)\n\n" + (section.text.map { "\($0)\n\n" } ?? "")
                    + section.items.map { "- \($0)\n" }.joined() + (section.items.isEmpty ? "" : "\n")
            }
        }
        return out
    }

    /// Where in the folder the note goes, from the destination's patterns:
    /// {date} {time} {year} {month} {day} {title} {app} {template}.
    static func relativePath(_ m: ExportMeeting, _ d: ExportDestination) -> String {
        let sub = fill(d.subfolder, m, safe: true)
            .split(separator: "/").map { String($0).trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty && $0 != "." && $0 != ".." }
        let pattern = d.fileName.trimmingCharacters(in: .whitespaces)
        var name = fill(pattern.isEmpty ? ExportDestination.defaultFileName : pattern, m, safe: true)
            .replacingOccurrences(of: "/", with: "-")
            .trimmingCharacters(in: CharacterSet(charactersIn: " ."))
        if name.isEmpty { name = m.id }
        return (sub + [String(name.prefix(180)) + ".md"]).joined(separator: "/")
    }

    static let tokens = ["{date}", "{time}", "{year}", "{month}", "{day}", "{title}", "{app}", "{template}"]

    static func fill(_ pattern: String, _ m: ExportMeeting, safe: Bool) -> String {
        let date = m.date ?? Date(timeIntervalSince1970: 0)
        let c = Calendar.current.dateComponents([.year, .month, .day, .hour, .minute], from: date)
        func two(_ n: Int?) -> String { String(format: "%02d", n ?? 0) }
        let clean: (String) -> String = { text in
            guard safe else { return text }
            // Characters a file name on macOS, iCloud or a synced vault on
            // Windows can't carry.
            return String(text.map { ":/\\?*\"<>|#^[]".contains($0) ? "-" : $0 })
        }
        let values: [String: String] = [
            "{date}": "\(c.year ?? 0)-\(two(c.month))-\(two(c.day))",
            "{time}": "\(two(c.hour))\(two(c.minute))",
            "{year}": "\(c.year ?? 0)",
            "{month}": two(c.month),
            "{day}": two(c.day),
            "{title}": clean(m.title),
            "{app}": clean(m.platform ?? ""),
            "{template}": clean(m.templateName ?? m.templateID ?? ""),
        ]
        var out = pattern
        for (token, value) in values { out = out.replacingOccurrences(of: token, with: value) }
        return out.replacingOccurrences(of: "  ", with: " ")
    }

    // MARK: Slack

    /// Slack's own mrkdwn. A message over Slack's limit is cut, with a line
    /// saying so: Slack truncates silently otherwise.
    static func slack(_ m: ExportMeeting, _ d: ExportDestination) -> String {
        var out = "*\(slackEscape(m.title))*\n"
        if d.includes(.details), !m.detailLine.isEmpty { out += "_\(slackEscape(m.detailLine))_\n" }
        if d.includes(.attendees), !m.people.isEmpty { out += "People: \(slackEscape(m.people.joined(separator: ", ")))\n" }
        out += "\n"
        if let s = m.summary {
            if d.includes(.overview), !s.overview.isEmpty { out += "\(slackEscape(s.overview))\n\n" }
            if d.includes(.decisions), !s.decisions.isEmpty {
                out += "*Decisions*\n" + s.decisions.map { "• \(slackEscape($0))\n" }.joined() + "\n"
            }
            let items = m.actionItems(openOnly: d.openItemsOnly)
            if d.includes(.actionItems), !items.isEmpty {
                out += "*Action items*\n"
                for item in items {
                    out += "\(item.done ? "☑︎" : "☐") \(slackEscape(item.task))"
                    if let owner = item.owner, !owner.isEmpty { out += " — *\(slackEscape(owner))*" }
                    out += "\n"
                }
                out += "\n"
            }
            if d.includes(.keyPoints), !s.keyPoints.isEmpty {
                out += "*Key points*\n" + s.keyPoints.map { "• \(slackEscape($0))\n" }.joined() + "\n"
            }
        }
        if d.includes(.sections) {
            for section in m.sections {
                out += "*\(slackEscape(section.title))*\n" + (section.text.map { "\(slackEscape($0))\n" } ?? "")
                    + section.items.map { "• \(slackEscape($0))\n" }.joined() + "\n"
            }
        }
        if d.includes(.notes), let notes = m.notes { out += "*My notes*\n\(slackEscape(notes))\n\n" }
        if d.includes(.transcript), let transcript = m.transcript { out += "*Transcript*\n\(slackEscape(transcript))\n" }
        return cut(out.trimmingCharacters(in: .whitespacesAndNewlines), to: slackLimit)
    }

    static let slackLimit = 39_000

    static func slackEscape(_ text: String) -> String {
        text.replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
    }

    static func cut(_ text: String, to limit: Int) -> String {
        guard text.count > limit else { return text }
        let note = "\n\n… cut here: the rest is in Meetfacts on the Mac."
        return String(text.prefix(limit - note.count)) + note
    }

    // MARK: Webhook JSON

    static let schema = "meetfacts.meeting/1"

    /// The webhook body. Only the fields the destination includes are
    /// present at all, so a field left out is never sent, not even empty.
    static func json(_ m: ExportMeeting, _ d: ExportDestination, event: String = "meeting.exported") -> [String: Any] {
        var body: [String: Any] = [
            "schema": schema, "event": event, "id": m.id, "title": m.title, "destination": d.displayName,
        ]
        if let date = m.date { body["started_at"] = ISO8601DateFormatter().string(from: date) }
        if let template = m.templateID {
            body["template"] = ["id": template, "name": m.templateName ?? template]
        }
        if d.includes(.details) {
            if let duration = m.duration { body["duration_seconds"] = Int(duration.rounded()) }
            if let platform = m.platform { body["app"] = platform }
            if let organizer = m.organizer { body["organizer"] = organizer }
        }
        if d.includes(.attendees) { body["people"] = m.people }
        if let s = m.summary {
            var summary: [String: Any] = ["engine": s.engine]
            if d.includes(.overview) { summary["overview"] = s.overview }
            if d.includes(.decisions) { summary["decisions"] = s.decisions }
            if d.includes(.actionItems) {
                summary["action_items"] = m.actionItems(openOnly: d.openItemsOnly).map { item -> [String: Any] in
                    var entry: [String: Any] = ["task": item.task, "done": item.done]
                    if let owner = item.owner { entry["owner"] = owner }
                    return entry
                }
            }
            if d.includes(.keyPoints) { summary["key_points"] = s.keyPoints }
            if d.includes(.sections) {
                summary["sections"] = m.sections.map { section -> [String: Any] in
                    var entry: [String: Any] = ["title": section.title, "items": section.items]
                    if let text = section.text { entry["text"] = text }
                    return entry
                }
            }
            body["summary"] = summary
        }
        if d.includes(.notes), let notes = m.notes { body["notes"] = notes }
        if d.includes(.transcript), let transcript = m.transcript { body["transcript"] = transcript }
        return body
    }

    static func jsonData(_ object: [String: Any]) -> Data {
        (try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys, .withoutEscapingSlashes])) ?? Data()
    }

    // MARK: Notion

    /// The page's blocks, in Notion's API shape. Text over Notion's 2,000
    /// characters a run is split across runs, and a long transcript across
    /// paragraphs, so nothing is refused for length.
    static func notionBlocks(_ m: ExportMeeting, _ d: ExportDestination) -> [[String: Any]] {
        var blocks: [[String: Any]] = []
        func add(_ type: String, _ text: String, extra: [String: Any] = [:]) {
            var content: [String: Any] = ["rich_text": richText(text)]
            for (k, v) in extra { content[k] = v }
            blocks.append(["object": "block", "type": type, type: content])
        }
        if d.includes(.details), !m.detailLine.isEmpty { add("paragraph", m.detailLine) }
        if d.includes(.attendees), !m.people.isEmpty { add("paragraph", "People: " + m.people.joined(separator: ", ")) }
        if let s = m.summary {
            if d.includes(.overview), !s.overview.isEmpty { add("paragraph", s.overview) }
            if d.includes(.decisions), !s.decisions.isEmpty {
                add("heading_2", "Decisions")
                s.decisions.forEach { add("bulleted_list_item", $0) }
            }
            let items = m.actionItems(openOnly: d.openItemsOnly)
            if d.includes(.actionItems), !items.isEmpty {
                add("heading_2", "Action items")
                for item in items {
                    let owner = item.owner.map { $0.isEmpty ? "" : " — \($0)" } ?? ""
                    add("to_do", item.task + owner, extra: ["checked": item.done])
                }
            }
            if d.includes(.keyPoints), !s.keyPoints.isEmpty {
                add("heading_2", "Key points")
                s.keyPoints.forEach { add("bulleted_list_item", $0) }
            }
        }
        if d.includes(.sections) {
            for section in m.sections {
                add("heading_2", section.title)
                if let text = section.text { paragraphs(text).forEach { add("paragraph", $0) } }
                section.items.forEach { add("bulleted_list_item", $0) }
            }
        }
        if d.includes(.notes), let notes = m.notes {
            add("heading_2", "My notes")
            paragraphs(notes).forEach { add("paragraph", $0) }
        }
        if d.includes(.transcript), let transcript = m.transcript, !transcript.isEmpty {
            add("heading_2", "Transcript")
            paragraphs(transcript).forEach { add("paragraph", $0) }
        }
        return blocks
    }

    static let notionTextLimit = 2_000

    static func richText(_ text: String) -> [[String: Any]] {
        chunks(text, notionTextLimit).map { ["type": "text", "text": ["content": $0]] }
    }

    private static func paragraphs(_ text: String) -> [String] {
        text.components(separatedBy: "\n\n").map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
    }

    static func chunks(_ text: String, _ size: Int) -> [String] {
        guard !text.isEmpty else { return [""] }
        var out: [String] = []
        var rest = Substring(text)
        while !rest.isEmpty {
            out.append(String(rest.prefix(size)))
            rest = rest.dropFirst(size)
        }
        return out
    }

    // MARK: Helpers

    static func yaml(_ text: String) -> String {
        let escaped = text.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"")
            .replacingOccurrences(of: "\n", with: " ")
        return "\"\(escaped)\""
    }

    static func isoLocal(_ date: Date) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd'T'HH:mm"
        return f.string(from: date)
    }
}
