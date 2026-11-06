import Foundation

/// Full-text search across every transcript.
///
/// An actor because it caches: searching re-reads nothing after the first
/// query, and the reading happens off the main thread so typing never stutters
/// against a megabyte of JSON.
///
/// No inverted index. Nine sessions of an hour each is about a megabyte of
/// text, and a substring scan over that is faster than the keystroke that
/// triggered it. If someone accumulates a thousand meetings this becomes the
/// wrong shape — the cache is the seam where an index would go.
actor TranscriptSearch {
    /// Each transcript's text, with the modification date it was read at:
    /// a correction, a rename or a new transcript rewrites the file, and a
    /// cache that outlived that would search words that are gone.
    private var cache: [Session.ID: (stamp: Date?, text: String)] = [:]

    /// Sessions whose transcript contains `query`, with a match count each.
    func hits(for query: String, in sessions: [Session]) -> [Session.ID: Int] {
        let needle = query.trimmingCharacters(in: .whitespaces)
        // One character matches nearly everything and is never what was meant.
        guard needle.count >= 2 else { return [:] }

        var results: [Session.ID: Int] = [:]
        for session in sessions {
            let count = SessionStore.occurrences(of: needle, in: text(of: session))
            if count > 0 { results[session.id] = count }
        }
        return results
    }

    /// What VoiceOver says when the results land: the sidebar changes under
    /// the search field, and nothing else would tell anyone it had.
    nonisolated static func announcement(for hits: [Session.ID: Int]) -> String {
        switch hits.count {
        case 0: return "No matches"
        case 1: return "1 recording matches"
        default: return "\(hits.count) recordings match"
        }
    }

    private func text(of session: Session) -> String {
        let stamp = (try? session.dir.appendingPathComponent("transcript.json")
            .resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
        if let cached = cache[session.id], cached.stamp == stamp { return cached.text }
        let joined = (SessionStore.transcript(in: session.dir)?.segments ?? [])
            .map(\.text)
            .joined(separator: "\n")
        cache[session.id] = (stamp, joined)
        return joined
    }
}
