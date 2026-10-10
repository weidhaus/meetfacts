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

    let engine: String
    let model: String
    let created_at: String
    var segments: [Segment]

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
        for seg in segments {
            lines.append("**[\(Self.clock(seg.start_ms))] \(seg.speaker):** \(seg.text)")
            lines.append("")
        }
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