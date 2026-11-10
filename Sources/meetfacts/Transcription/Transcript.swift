import Foundation

/// Canonical transcript. Property names are the JSON schema — this struct
/// exists to be serialized (and re-read by `meetfacts speakers`).
struct Transcript: Codable {
    struct Segment: Codable {
        var speaker: String
        let start_ms: Int
        let end_ms: Int
        let text: String
    }

    /// Where the recording was paused (meta.json's `pauses`): `at_ms` in the
    /// segments' time, which has no gap there, and how long it lasted.
    struct Pause: Codable, Hashable {
        let at_ms: Int
        let wall_seconds: Int

        /// "— paused 4 min —", the line the transcript shows there.
        var marker: String {
            let (h, m, s) = length
            let text = h == 0 && m == 0 ? "\(s) s" : h == 0 ? "\(m) min" : m == 0 ? "\(h) h" : "\(h) h \(m) min"
            return "— paused \(text) —"
        }

        /// The marker as VoiceOver says it: "Recording paused for 2 minutes".
        var spoken: String {
            let (h, m, s) = length
            func count(_ n: Int, _ unit: String) -> String { "\(n) \(unit)\(n == 1 ? "" : "s")" }
            let parts = h == 0 && m == 0 ? [count(s, "second")]
                : [h > 0 ? count(h, "hour") : nil, m > 0 ? count(m, "minute") : nil].compactMap { $0 }
            return "Recording paused for " + parts.joined(separator: " ")
        }

        /// How long, rounded once for the line and for VoiceOver alike: to
        /// the second under a minute, to the nearest minute above. Rounded
        /// apart, 90 s read "2 min" and was heard as "1 minute".
        private var length: (hours: Int, minutes: Int, seconds: Int) {
            let s = max(1, wall_seconds)
            guard s >= 60 else { return (0, 0, s) }
            let minutes = Int((Double(s) / 60).rounded())
            return (minutes / 60, minutes % 60, 0)
        }
    }

    let engine: String
    let model: String
    let created_at: String
    var segments: [Segment]
    /// None for a recording that was never paused.
    var pauses: [Pause]?
    /// The microphone's label once "me" has been renamed; none while it is
    /// still "me". Your colour follows it (`SpeakerPalette.slots`).
    var mic: String?

    static func read(from dir: URL) throws -> Transcript {
        let data = try Data(contentsOf: dir.appendingPathComponent("transcript.json"))
        return try JSONDecoder().decode(Transcript.self, from: data)
    }

    /// Render transcript.md, then write transcript.json. Both writes are atomic
    /// (temp file + rename), and the order matters: resumePending treats the
    /// presence of transcript.json as "done", so it is written last. Reversed,
    /// a crash between the two writes leaves a session that is never retried
    /// and never gets its markdown.
    func write(to dir: URL) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let json = try encoder.encode(self)
        try Data(rendered(title: dir.lastPathComponent).utf8)
            .write(to: dir.appendingPathComponent("transcript.md"), options: .atomic)
        try json.write(to: dir.appendingPathComponent("transcript.json"), options: .atomic)
    }

    /// Readable rendering. Internal rather than private: the summarizer feeds
    /// exactly this text to the model, so a summary describes the same
    /// speaker-labelled transcript a person would read.
    func rendered(title: String) -> String {
        var lines = ["# \(title)", "", "engine: \(engine) (\(model))", ""]
        // Each before the first segment starting at or after it; any left once
        // nothing more was said, at the end.
        var pauses = pauses ?? []
        for seg in segments {
            while let pause = pauses.first, pause.at_ms <= seg.start_ms {
                lines += [pauses.removeFirst().marker, ""]
            }
            lines.append("**[\(Self.clock(seg.start_ms))] \(seg.speaker):** \(seg.text)")
            lines.append("")
        }
        for pause in pauses { lines += [pause.marker, ""] }
        return lines.joined(separator: "\n")
    }

    private static func clock(_ ms: Int) -> String {
        let total = ms / 1000
        let h = total / 3600, m = (total % 3600) / 60, s = total % 60
        return h > 0
            ? String(format: "%d:%02d:%02d", h, m, s)
            : String(format: "%d:%02d", m, s)
    }
}