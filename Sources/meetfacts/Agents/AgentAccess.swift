import Foundation

/// What an AI agent connected through `meetfacts mcp` may read and change.
///
/// Kept in config.json under `agents`, read afresh on every request, so a
/// switch flipped in Settings › Agents holds for the next question an agent
/// asks, with no restart of Claude, Cursor or whatever launched the server.
///
/// The defaults are what someone connecting an agent expects: everything
/// they recorded is readable, nothing is changed. Each switch narrows that,
/// and none of them widens it past what is on disk.
struct AgentAccess: Equatable {
    /// Transcripts, word for word. Off, agents get titles, people, summaries
    /// and action items, and nothing anyone said.
    var transcripts = true
    /// Only meetings from the last this many days; 0 for all of them.
    var days = 0
    /// Agents may tick action items off and rename meetings. Nothing else is
    /// ever written: no transcript, no summary text, no deletion.
    var edits = false

    static let key = "agents"
    /// The windows Settings offers for `days`.
    static let dayChoices = [0, 7, 30, 90, 365]

    static func current() -> AgentAccess {
        guard let saved = Config.load()?[key] as? [String: Any] else { return AgentAccess() }
        var access = AgentAccess()
        if let value = saved["transcripts"] as? Bool { access.transcripts = value }
        if let value = saved["days"] as? Int, value >= 0 { access.days = value }
        if let value = saved["edits"] as? Bool { access.edits = value }
        return access
    }

    /// Change one switch, keeping the others as saved.
    static func set(_ field: String, to value: Any) throws {
        var saved = Config.load()?[key] as? [String: Any] ?? [:]
        saved[field] = value
        try Config.set(key, to: saved)
    }

    /// The oldest recording an agent may see, or nil for no limit.
    func cutoff(now: Date = Date()) -> Date? {
        days > 0 ? Calendar.current.date(byAdding: .day, value: -days, to: now) : nil
    }

    /// Whether this session is one an agent may see at all.
    func admits(_ session: Session, now: Date = Date()) -> Bool {
        if AgentAccess.isHidden(session.dir) { return false }
        guard let cutoff = cutoff(now: now) else { return true }
        // A session with no date anywhere is kept out of a dated window
        // rather than let through it: nothing says it is recent.
        guard let date = session.date else { return false }
        return date >= cutoff
    }

    // MARK: - One meeting at a time

    /// The marker that keeps one recording away from every agent.
    ///
    /// A file in the session folder, like `name.txt`, so the choice travels
    /// with the recording: copied to another Mac or restored from a backup,
    /// it is still hidden.
    static let hiddenMarker = "hidden-from-agents"

    static func isHidden(_ dir: URL) -> Bool {
        FileManager.default.fileExists(atPath: dir.appendingPathComponent(hiddenMarker).path)
    }

    static func setHidden(_ hidden: Bool, _ dir: URL) throws {
        let url = dir.appendingPathComponent(hiddenMarker)
        if hidden {
            try Data("This recording is hidden from AI agents connected to Meetfacts.\n".utf8)
                .write(to: url, options: .atomic)
        } else if FileManager.default.fileExists(atPath: url.path) {
            try FileManager.default.removeItem(at: url)
        }
    }
}
