import Foundation

/// When each word of a transcript was said: `words.json` beside
/// transcript.json, written by the transcription that wrote it.
///
/// A file of its own rather than a field of every segment. Every reader of
/// transcript.json (the window, search, summaries, renames) would otherwise
/// decode and write back about ten times the bytes for something only the
/// exports use, and a transcript from before this existed simply has none.
///
/// Keyed by each segment's span as transcribed. A paragraph corrected since
/// is one segment with other words (`SessionStore.correct`), so its timings
/// no longer match and are not used: the export then spreads its words over
/// the paragraph's span instead (`TranscriptExport.timedWords`), and says so
/// in JSON.
struct WordTimings: Equatable {
    struct Entry: Equatable {
        let startMs: Int
        let endMs: Int
        /// Each word and its span, in milliseconds on the transcript's clock.
        let words: [Word]
    }

    struct Word: Equatable {
        let text: String
        let startMs: Int
        let endMs: Int
    }

    static let fileName = "words.json"

    let entries: [Entry]
    /// `entries` by span, built once: an export looks up every segment.
    private let byspan: [String: [Entry]]

    init(entries: [Entry] = []) {
        self.entries = entries
        byspan = Dictionary(grouping: entries) { Self.key($0.startMs, $0.endMs) }
    }

    static func == (a: WordTimings, b: WordTimings) -> Bool { a.entries == b.entries }

    var isEmpty: Bool { entries.isEmpty }

    /// The words of a segment as it was transcribed, if it still says what
    /// they say. Nil for a corrected paragraph, or a transcript with none.
    func words(start: Int, end: Int, text: String) -> [Word]? {
        let said = Self.normalized(text)
        return byspan[Self.key(start, end)]?
            .first { Self.normalized($0.words.map(\.text).joined(separator: " ")) == said }?
            .words
    }

    private static func key(_ start: Int, _ end: Int) -> String { "\(start)-\(end)" }

    /// Whitespace runs as one space, ends trimmed: how the window joins a
    /// segment's text, so a match does not hang on spacing.
    static func normalized(_ text: String) -> String {
        text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }

    // MARK: - File

    /// Compact JSON, one array per word: `["Hello", 1200, 1480]`. An hour is
    /// about 9,000 words, some 200 KB written like this.
    func write(to dir: URL) throws {
        let url = dir.appendingPathComponent(Self.fileName)
        guard !entries.isEmpty else {
            try? FileManager.default.removeItem(at: url)
            return
        }
        let json: [String: Any] = [
            "version": 1,
            "segments": entries.map { entry in
                [
                    "start_ms": entry.startMs,
                    "end_ms": entry.endMs,
                    "words": entry.words.map { [$0.text, $0.startMs, $0.endMs] as [Any] },
                ] as [String: Any]
            },
        ]
        let data = try JSONSerialization.data(withJSONObject: json, options: [.sortedKeys])
        try data.write(to: url, options: .atomic)
    }

    /// The session's timings, or none: a file that is missing or does not
    /// read is no timings, never an error, since every export works without.
    static func read(from dir: URL) -> WordTimings {
        guard
            let data = try? Data(contentsOf: dir.appendingPathComponent(fileName)),
            let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
            let segments = json["segments"] as? [[String: Any]]
        else { return WordTimings() }
        var entries: [Entry] = []
        for segment in segments {
            guard let start = segment["start_ms"] as? Int, let end = segment["end_ms"] as? Int,
                let words = segment["words"] as? [[Any]]
            else { continue }
            let parsed = words.compactMap { word -> Word? in
                guard word.count == 3, let text = word[0] as? String, let s = word[1] as? Int, let e = word[2] as? Int
                else { return nil }
                return Word(text: text, startMs: s, endMs: e)
            }
            guard parsed.count == words.count, !parsed.isEmpty else { continue }
            entries.append(Entry(startMs: start, endMs: end, words: parsed))
        }
        return WordTimings(entries: entries)
    }
}
