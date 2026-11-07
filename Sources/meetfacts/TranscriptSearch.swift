import Foundation

/// Full-text search across every transcript.
///
/// An actor because it caches: searching re-reads nothing after the first
/// query, and the reading happens off the main thread so typing never stutters
/// against a megabyte of JSON.
///
/// No inverted index. Each transcript is kept folded (`SessionStore.searchFolded`)
/// as UTF-8, and a query is a byte search over it: about 35 ms for a thousand
/// hour-long meetings. The cache is the seam where an index would go.
actor TranscriptSearch {
    /// Each transcript's folded text, with the modification date it was read
    /// at: a correction, a rename or a new transcript rewrites the file, and
    /// a cache that outlived that would search words that are gone.
    private var cache: [Session.ID: (stamp: Date?, text: [UInt8])] = [:]

    /// Sessions whose transcript contains `query`, with a match count each.
    ///
    /// Gives up, with nothing, once the task asking is cancelled: the next
    /// keystroke's search is waiting for this actor, and this answer would
    /// be thrown away.
    func hits(for query: String, in sessions: [Session]) -> [Session.ID: Int] {
        let needle = query.trimmingCharacters(in: .whitespaces)
        // One character matches nearly everything and is never what was meant.
        guard needle.count >= 2 else { return [:] }
        let folded = Array(SessionStore.searchFolded(needle).utf8)

        read(sessions)
        var results: [Session.ID: Int] = [:]
        for session in sessions {
            if Task.isCancelled { return [:] }
            let count = SessionStore.count(folded: folded, in: cache[session.id]?.text ?? [])
            if count > 0 { results[session.id] = count }
        }
        return results
    }

    /// Let go of every transcript read so far. The window closing does
    /// this: at a thousand meetings the cache is tens of megabytes, held for
    /// a window nobody is looking at.
    func clear() { cache = [:] }

    /// What VoiceOver says when the results land: the sidebar changes under
    /// the search field, and nothing else would tell anyone it had.
    nonisolated static func announcement(for hits: [Session.ID: Int]) -> String {
        switch hits.count {
        case 0: return "No matches"
        case 1: return "1 recording matches"
        default: return "\(hits.count) recordings match"
        }
    }

    /// Reads the transcripts not cached yet, or changed since, several at
    /// once: each is a JSON decode of its own. In batches, so a cancelled
    /// search stops reading within one.
    private func read(_ sessions: [Session]) {
        let stale = sessions.compactMap { session -> (Session, Date?)? in
            let stamp = (try? session.dir.appendingPathComponent("transcript.json")
                .resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
            if let cached = cache[session.id], cached.stamp == stamp { return nil }
            return (session, stamp)
        }
        for batch in stride(from: 0, to: stale.count, by: 64) {
            if Task.isCancelled { return }
            let slice = Array(stale[batch..<min(batch + 64, stale.count)])
            let texts = [[UInt8]](unsafeUninitializedCapacity: slice.count) { buffer, count in
                nonisolated(unsafe) let base = buffer.baseAddress!
                DispatchQueue.concurrentPerform(iterations: slice.count) { index in
                    // The paragraphs the transcript pane searches, so the two
                    // agree: a phrase split across two of one speaker's
                    // segments is one paragraph there, and a hit here too,
                    // unless a pause split them, as it splits the paragraph.
                    let transcript = SessionStore.transcript(in: slice[index].0.dir)
                    let joined = SessionStore.blocks(from: transcript?.segments ?? [], pauses: transcript?.pauses ?? [])
                        .map(\.text).joined(separator: "\n")
                    (base + index).initialize(to: Array(SessionStore.searchFolded(joined).utf8))
                }
                count = slice.count
            }
            for ((session, stamp), text) in zip(slice, texts) { cache[session.id] = (stamp, text) }
        }
    }
}
