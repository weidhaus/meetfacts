import Foundation

/// Full-text search across every transcript.
///
/// An actor because it caches: searching re-reads nothing after the first
/// query, up to `cap`, and the reading happens off the main thread so typing
/// never stutters against a megabyte of JSON.
///
/// No inverted index. Each transcript is kept folded (`SessionStore.searchFolded`)
/// as UTF-8, and a query is a byte search over it: about 35 ms for a thousand
/// hour-long meetings. The cache is the seam where an index would go.
actor TranscriptSearch {
    /// Each transcript's folded text, with the modification date it was read
    /// at: a correction, a rename or a new transcript rewrites the file, and
    /// a cache that outlived that would search words that are gone.
    private var cache: [Session.ID: (stamp: Date?, text: [UInt8])] = [:]
    /// Bytes of folded text kept between searches, the sessions first in the
    /// list first: 5,000 half-hour meetings came to 148 MB, held for good.
    ///
    /// ponytail: keeps the front of the list rather than the least recently
    /// used, which a search over every session would turn over completely
    /// each time. Past the cap, the rest is read again on every search.
    private let cap: Int
    /// The cache goes this long after the last search.
    private let idleLimit: Duration
    private var idle: Task<Void, Never>?

    init(cap: Int = 64 << 20, idleLimit: Duration = .seconds(600)) {
        self.cap = cap
        self.idleLimit = idleLimit
    }

    /// For the selftest.
    var cachedBytes: Int { cache.values.reduce(0) { $0 + $1.text.count } }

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
        dropWhenIdle()

        var results: [Session.ID: Int] = [:]
        var bytes = 0
        // In batches, so a cancelled search stops reading within one, and
        // keeps what it read.
        for batch in stride(from: 0, to: sessions.count, by: 64) {
            if Task.isCancelled { return [:] }
            let slice = Array(sessions[batch..<min(batch + 64, sessions.count)])
            for (session, entry) in zip(slice, texts(slice)) {
                let count = SessionStore.count(folded: folded, in: entry.text)
                if count > 0 { results[session.id] = count }
                bytes += entry.text.count
                cache[session.id] = bytes <= cap ? entry : nil
            }
        }
        // Sessions gone from the list since.
        let listed = Set(sessions.map(\.id))
        cache = cache.filter { listed.contains($0.key) }
        return results
    }

    /// Let go of every transcript read so far. The window closing does
    /// this, and ten minutes without a search.
    func clear() {
        cache = [:]
        idle?.cancel()
        idle = nil
    }

    private func dropWhenIdle() {
        idle?.cancel()
        idle = Task { [idleLimit] in
            try? await Task.sleep(for: idleLimit)
            if !Task.isCancelled { clear() }
        }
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

    /// Each session's folded text: the cached one while its transcript is
    /// unchanged, else read, several at once — each is a JSON decode of its own.
    private func texts(_ slice: [Session]) -> [(stamp: Date?, text: [UInt8])] {
        let stamps = slice.map { session in
            (try? session.dir.appendingPathComponent("transcript.json")
                .resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
        }
        var texts = zip(slice, stamps).map { session, stamp in
            cache[session.id].flatMap { $0.stamp == stamp ? $0.text : nil }
        }
        let stale = texts.indices.filter { texts[$0] == nil }
        if !stale.isEmpty {
            let read = [[UInt8]](unsafeUninitializedCapacity: stale.count) { buffer, count in
                nonisolated(unsafe) let base = buffer.baseAddress!
                DispatchQueue.concurrentPerform(iterations: stale.count) { index in
                    // The paragraphs the transcript pane searches, so the two
                    // agree: a phrase split across two of one speaker's
                    // segments is one paragraph there, and a hit here too,
                    // unless a pause split them, as it splits the paragraph.
                    let transcript = SessionStore.transcript(in: slice[stale[index]].dir)
                    let joined = SessionStore.blocks(from: transcript?.segments ?? [], pauses: transcript?.pauses ?? [])
                        .map(\.text).joined(separator: "\n")
                    (base + index).initialize(to: Array(SessionStore.searchFolded(joined).utf8))
                }
                count = stale.count
            }
            for (index, text) in zip(stale, read) { texts[index] = text }
        }
        return zip(stamps, texts).map { ($0, $1 ?? []) }
    }
}
