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
    private var cache: [Session.ID: String] = [:]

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

    private func text(of session: Session) -> String {
        if let cached = cache[session.id] { return cached }
        let joined = (SessionStore.transcript(in: session.dir)?.segments ?? [])
            .map(\.text)
            .joined(separator: "\n")
        cache[session.id] = joined
        return joined
    }
}
