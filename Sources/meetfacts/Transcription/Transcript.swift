import Foundation

/// Canonical transcript. Property names are the JSON schema — this struct
/// exists to be serialized (and re-read by `meetfacts speakers`).
///
/// What it doesn't know is kept (`others`) and written back as it was: an
/// older build's rewrite — a rename, a merge, a speaker named — dropped
/// `pauses` and `mic`, and would drop whatever a newer build adds next.
struct Transcript: Codable {
    struct Segment: Codable {
        var speaker: String
        let start_ms: Int
        let end_ms: Int
        let text: String
        /// Fields this build doesn't know, as read.
        var others: [String: JSONValue] = [:]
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
    /// Fields this build doesn't know, as read.
    var others: [String: JSONValue] = [:]

    /// `rewriting` false, for a read nothing writes back — the window,
    /// search, a summary: the segments' unknown fields are not kept, which
    /// cost search half its decode again. Anything that writes it back reads
    /// it whole.
    static func read(from dir: URL, rewriting: Bool = true) throws -> Transcript {
        let data = try Data(contentsOf: dir.appendingPathComponent("transcript.json"))
        let decoder = JSONDecoder()
        if !rewriting { decoder.userInfo[readOnly] = true }
        return try decoder.decode(Transcript.self, from: data)
    }

    /// Set by `read(from:rewriting: false)`.
    static let readOnly = CodingUserInfoKey(rawValue: "meetfacts.transcript.read-only")!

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

extension Transcript {
    private enum CodingKeys: String, CodingKey, CaseIterable { case engine, model, created_at, segments, pauses, mic }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        engine = try c.decode(String.self, forKey: .engine)
        model = try c.decode(String.self, forKey: .model)
        created_at = try c.decode(String.self, forKey: .created_at)
        segments = try c.decode([Segment].self, forKey: .segments)
        pauses = try c.decodeIfPresent([Pause].self, forKey: .pauses)
        mic = try c.decodeIfPresent(String.self, forKey: .mic)
        others = try JSONValue.others(in: decoder, known: CodingKeys.allCases.map(\.rawValue))
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(engine, forKey: .engine)
        try c.encode(model, forKey: .model)
        try c.encode(created_at, forKey: .created_at)
        try c.encode(segments, forKey: .segments)
        try c.encodeIfPresent(pauses, forKey: .pauses)
        try c.encodeIfPresent(mic, forKey: .mic)
        try JSONValue.encode(others, to: encoder)
    }
}

extension Transcript.Segment {
    private enum CodingKeys: String, CodingKey, CaseIterable { case speaker, start_ms, end_ms, text }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        speaker = try c.decode(String.self, forKey: .speaker)
        start_ms = try c.decode(Int.self, forKey: .start_ms)
        end_ms = try c.decode(Int.self, forKey: .end_ms)
        text = try c.decode(String.self, forKey: .text)
        if decoder.userInfo[Transcript.readOnly] == nil {
            others = try JSONValue.others(in: decoder, known: CodingKeys.allCases.map(\.rawValue))
        }
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(speaker, forKey: .speaker)
        try c.encode(start_ms, forKey: .start_ms)
        try c.encode(end_ms, forKey: .end_ms)
        try c.encode(text, forKey: .text)
        try JSONValue.encode(others, to: encoder)
    }
}

/// Any JSON value, kept as it was read: a field a newer build wrote, for
/// this one to write back untouched (`Transcript.others`).
/// ponytail: a number past Int and Double's exact range comes back rounded.
enum JSONValue: Codable, Hashable, Sendable {
    case null, bool(Bool), int(Int), double(Double), string(String), array([JSONValue]), object([String: JSONValue])

    init(from decoder: Decoder) throws {
        let c = try decoder.singleValueContainer()
        if c.decodeNil() {
            self = .null
        } else if let value = try? c.decode(Bool.self) {
            self = .bool(value)
        } else if let value = try? c.decode(Int.self) {
            self = .int(value)
        } else if let value = try? c.decode(Double.self) {
            self = .double(value)
        } else if let value = try? c.decode(String.self) {
            self = .string(value)
        } else if let value = try? c.decode([JSONValue].self) {
            self = .array(value)
        } else {
            self = .object(try c.decode([String: JSONValue].self))
        }
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.singleValueContainer()
        switch self {
        case .null: try c.encodeNil()
        case .bool(let value): try c.encode(value)
        case .int(let value): try c.encode(value)
        case .double(let value): try c.encode(value)
        case .string(let value): try c.encode(value)
        case .array(let value): try c.encode(value)
        case .object(let value): try c.encode(value)
        }
    }

    /// Any key at all.
    private struct Key: CodingKey {
        let stringValue: String
        init(_ name: String) { stringValue = name }
        init(stringValue: String) { self.stringValue = stringValue }
        var intValue: Int? { nil }
        init?(intValue: Int) { nil }
    }

    /// The fields of the object `decoder` is at, but for those named `known`.
    static func others(in decoder: Decoder, known: [String]) throws -> [String: JSONValue] {
        let c = try decoder.container(keyedBy: Key.self)
        var out: [String: JSONValue] = [:]
        for key in c.allKeys where !known.contains(key.stringValue) {
            out[key.stringValue] = try c.decode(JSONValue.self, forKey: key)
        }
        return out
    }

    /// Those fields again, beside what the encoder has written there.
    static func encode(_ fields: [String: JSONValue], to encoder: Encoder) throws {
        guard !fields.isEmpty else { return }
        var c = encoder.container(keyedBy: Key.self)
        for (name, value) in fields { try c.encode(value, forKey: Key(name)) }
    }
}
