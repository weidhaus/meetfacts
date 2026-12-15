import Foundation
import UniformTypeIdentifiers

/// A session's transcript as a file for somewhere else: plain text or
/// Markdown to read or hand to an assistant, SRT or WebVTT subtitles for a
/// video or an editor's timeline, JSON for a script.
///
/// What people asked other apps for, and what this does about it:
/// - Timecodes from the audio, not invented. Subtitle cues start and end on
///   when their first and last words were said (`WordTimings`). Only a
///   paragraph corrected by hand has its words spread over its span, and the
///   JSON says which those are.
/// - A cue never runs across two speakers, and is cut at a sentence's end
///   rather than mid-phrase when the sentence allows.
/// - Names as fixed in the window: one rename covers the export too.
/// - The same options for one session or a hundred (`ExportPanel`).
enum TranscriptExport {
    enum FileFormat: String, CaseIterable, Identifiable, Sendable {
        case text, markdown, srt, vtt, json

        var id: String { rawValue }

        var name: String {
            switch self {
            case .text: "Plain Text"
            case .markdown: "Markdown"
            case .srt: "SRT Subtitles"
            case .vtt: "WebVTT Subtitles"
            case .json: "JSON"
            }
        }

        var fileExtension: String {
            switch self {
            case .text: "txt"
            case .markdown: "md"
            case .srt: "srt"
            case .vtt: "vtt"
            case .json: "json"
            }
        }

        var contentType: UTType {
            switch self {
            case .text: .plainText
            case .json: .json
            default: UTType(filenameExtension: fileExtension) ?? .plainText
            }
        }

        var isSubtitles: Bool { self == .srt || self == .vtt }
    }

    struct Options: Equatable, Sendable {
        /// Who said it: before each paragraph, at each change of speaker in
        /// SRT, as a WebVTT voice on every cue.
        var speakers = true
        /// When, before each paragraph of text or Markdown.
        var timestamps = true
        /// Title, date, length and who spoke, above text or Markdown.
        var header = true
        /// Subtitles: characters a line may hold (42 is the broadcast norm),
        /// lines a cue may hold, and how long a cue may stay up.
        var lineLength = 42
        var lines = 2
        var cueSeconds = 7.0

        static let lineLengths = 24...80
    }

    /// One session's transcript and what is known about it.
    struct Source {
        var title: String
        var date: Date?
        var duration: TimeInterval?
        var transcript: Transcript
        var words = WordTimings()
        /// Made from a file (`MediaImport`): nobody in it is "me" or "them",
        /// so its unnamed voices are Speaker 1, Speaker 2…
        var imported = false
    }

    /// The session's transcript, read for export: nil when it has none that reads.
    static func source(for session: Session) -> Source? {
        guard let transcript = try? Transcript.read(from: session.dir, rewriting: false) else { return nil }
        let meta = (try? Data(contentsOf: session.dir.appendingPathComponent("meta.json")))
            .flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }
        return Source(
            title: session.title, date: session.date, duration: session.duration, transcript: transcript,
            words: WordTimings.read(from: session.dir), imported: meta?[MediaImport.metaKey] != nil)
    }

    static func render(_ source: Source, as format: FileFormat, options: Options = Options()) -> String {
        switch format {
        case .text: text(source, options)
        case .markdown: markdown(source, options)
        case .srt: srt(cues(source, options: options, labelled: options.speakers), options)
        case .vtt: vtt(cues(source, options: options, labelled: false), options)
        case .json: json(source)
        }
    }

    // MARK: - Speakers

    /// A label as a reader should see it: "me" is the microphone's name, or
    /// Me; the voices nobody has named yet are Them, Them 2… in a meeting,
    /// and Speaker 1, Speaker 2… in an imported file, which has no "us".
    static func speaker(_ label: String, mic: String?, imported: Bool = false) -> String {
        let lower = label.lowercased()
        if lower == "me" { return mic.flatMap { $0.isEmpty ? nil : $0 } ?? "Me" }
        if lower == "them" { return imported ? "Speaker 1" : "Them" }
        if lower.hasPrefix("them "), let n = Int(lower.dropFirst(5)) { return imported ? "Speaker \(n)" : "Them \(n)" }
        return label
    }

    /// Everyone who speaks, in the order they first do.
    static func speakers(of transcript: Transcript, imported: Bool = false) -> [String] {
        var seen: [String] = []
        for segment in transcript.segments where !WordTimings.normalized(segment.text).isEmpty {
            let name = speaker(segment.speaker, mic: transcript.mic, imported: imported)
            if !seen.contains(name) { seen.append(name) }
        }
        return seen
    }

    // MARK: - Text and Markdown

    /// What a reader takes as one paragraph: one speaker, nothing between
    /// their sentences longer than two seconds, and no pause of the
    /// recording inside it.
    struct Paragraph: Equatable {
        var speaker: String
        var startMs: Int
        var text: String
    }

    enum Piece: Equatable {
        case paragraph(Paragraph)
        case pause(String)
    }

    static func pieces(of transcript: Transcript, imported: Bool = false) -> [Piece] {
        var out: [Piece] = []
        var pauses = transcript.pauses ?? []
        var lastEnd: Int?
        for segment in transcript.segments {
            let text = WordTimings.normalized(segment.text)
            guard !text.isEmpty else { continue }
            var paused = false
            while let pause = pauses.first, pause.at_ms <= segment.start_ms {
                out.append(.pause(pauses.removeFirst().marker))
                paused = true
            }
            let name = speaker(segment.speaker, mic: transcript.mic, imported: imported)
            if !paused, let lastEnd, segment.start_ms - lastEnd < 2_000,
                case .paragraph(var current)? = out.last, current.speaker == name
            {
                current.text += " " + text
                out[out.count - 1] = .paragraph(current)
            } else {
                out.append(.paragraph(Paragraph(speaker: name, startMs: segment.start_ms, text: text)))
            }
            lastEnd = segment.end_ms
        }
        out += pauses.map { .pause($0.marker) }
        return out
    }

    /// `14 Dec 2026, 16:05 · 42 min · Anna, Ben`
    static func summaryLine(_ source: Source) -> String {
        var parts: [String] = []
        if let date = source.date { parts.append(date.formatted(date: .abbreviated, time: .shortened)) }
        if let duration = source.duration, duration > 0 { parts.append(Format.duration(duration)) }
        let names = speakers(of: source.transcript, imported: source.imported)
        if !names.isEmpty { parts.append(names.joined(separator: ", ")) }
        return parts.joined(separator: " · ")
    }

    private static func text(_ source: Source, _ options: Options) -> String {
        var lines: [String] = []
        if options.header {
            lines.append(source.title)
            let line = summaryLine(source)
            if !line.isEmpty { lines.append(line) }
            lines.append("")
        }
        for piece in pieces(of: source.transcript, imported: source.imported) {
            switch piece {
            case .pause(let marker):
                lines += [marker, ""]
            case .paragraph(let p):
                var lead = ""
                if options.timestamps { lead += "[\(clock(p.startMs))] " }
                if options.speakers { lead += "\(p.speaker): " }
                lines += [lead + p.text, ""]
            }
        }
        return lines.joined(separator: "\n").trimmingCharacters(in: .newlines) + "\n"
    }

    private static func markdown(_ source: Source, _ options: Options) -> String {
        var lines: [String] = []
        if options.header {
            lines += ["# \(source.title)", ""]
            let line = summaryLine(source)
            if !line.isEmpty { lines += ["*\(line)*", ""] }
        }
        for piece in pieces(of: source.transcript, imported: source.imported) {
            switch piece {
            case .pause(let marker):
                lines += ["*\(marker)*", ""]
            case .paragraph(let p):
                var lead: [String] = []
                if options.speakers { lead.append("**\(p.speaker)**") }
                if options.timestamps { lead.append("`\(clock(p.startMs))`") }
                // Two spaces: a line break in Markdown, not a new paragraph.
                lines += lead.isEmpty ? [p.text, ""] : [lead.joined(separator: " · ") + "  ", p.text, ""]
            }
        }
        return lines.joined(separator: "\n").trimmingCharacters(in: .newlines) + "\n"
    }

    /// `01:02:03`: always hours, so every line's text starts in one column.
    static func clock(_ ms: Int) -> String {
        let s = max(0, ms) / 1000
        return String(format: "%02d:%02d:%02d", s / 3600, s % 3600 / 60, s % 60)
    }

    // MARK: - Subtitles

    struct TimedWord: Equatable {
        let text: String
        let startMs: Int
        let endMs: Int
    }

    struct Cue: Equatable {
        var startMs: Int
        var endMs: Int
        var lines: [String]
        var speaker: String
    }

    /// A segment's words and when each was said: as transcribed, or for a
    /// paragraph corrected since, spread over its span by length.
    static func timedWords(_ segment: Transcript.Segment, _ timings: WordTimings) -> (words: [TimedWord], exact: Bool) {
        if let words = timings.words(start: segment.start_ms, end: segment.end_ms, text: segment.text) {
            return (words.map { TimedWord(text: $0.text, startMs: $0.startMs, endMs: $0.endMs) }, true)
        }
        let texts = segment.text.split(whereSeparator: \.isWhitespace).map(String.init)
        let weights = texts.map { Double($0.count + 1) }
        let total = weights.reduce(0, +)
        let span = Double(max(0, segment.end_ms - segment.start_ms))
        var at = Double(segment.start_ms)
        var out: [TimedWord] = []
        for (text, weight) in zip(texts, weights) {
            let length = total > 0 ? span * weight / total : 0
            out.append(TimedWord(text: text, startMs: Int(at.rounded()), endMs: Int((at + length).rounded())))
            at += length
        }
        return (out, false)
    }

    /// `words` as at most `lines` lines of at most `length` characters,
    /// two lines as even as they can be; nil when they do not fit. A word
    /// longer than a line on its own is a line on its own.
    static func wrap(_ words: [String], length: Int, lines: Int) -> [String]? {
        guard !words.isEmpty else { return [] }
        let one = words.joined(separator: " ")
        if one.count <= length || words.count == 1 { return [one] }
        guard lines >= 2 else { return nil }
        var best: (lines: [String], longest: Int)?
        for cut in 1..<words.count {
            let first = words[..<cut].joined(separator: " ")
            let second = words[cut...].joined(separator: " ")
            let longest = max(first.count, second.count)
            guard longest <= length else { continue }
            if best == nil || longest < best!.longest { best = ([first, second], longest) }
        }
        return best?.lines
    }

    private static func endsSentence(_ word: String) -> Bool {
        guard let last = word.last else { return false }
        return ".?!…".contains(last)
    }

    /// The transcript as cues. `labelled`: the first cue of each turn starts
    /// with "Name: " (SRT has nowhere else to say it).
    static func cues(_ source: Source, options: Options, labelled: Bool) -> [Cue] {
        let length = min(max(options.lineLength, Options.lineLengths.lowerBound), Options.lineLengths.upperBound)
        let lines = min(max(options.lines, 1), 2)
        let longest = Int(max(1, options.cueSeconds) * 1000)
        var cues: [Cue] = []
        var lastSpeaker: String?
        for segment in source.transcript.segments {
            let words = timedWords(segment, source.words).words
            guard !words.isEmpty else { continue }
            let name = speaker(segment.speaker, mic: source.transcript.mic, imported: source.imported)
            var turnStart = name != lastSpeaker
            var run: [TimedWord] = []
            func texts(_ run: [TimedWord]) -> [String] {
                let plain = run.map(\.text)
                return labelled && turnStart ? ["\(name):"] + plain : plain
            }
            func emit() {
                guard let first = run.first, let last = run.last,
                    let wrapped = wrap(texts(run), length: length, lines: lines)
                else { return }
                cues.append(Cue(startMs: first.startMs, endMs: last.endMs, lines: wrapped, speaker: name))
                turnStart = false
                run = []
            }
            for word in words {
                if let first = run.first, let last = run.last {
                    let tooLong = word.endMs - first.startMs > longest
                    let gap = word.startMs - last.endMs > 1_200
                    if tooLong || gap || wrap(texts(run + [word]), length: length, lines: lines) == nil { emit() }
                }
                run.append(word)
                // A sentence ends: a cue of a line or more stops here rather
                // than carrying the next sentence's first words.
                if endsSentence(word.text), texts(run).joined(separator: " ").count >= length { emit() }
            }
            emit()
            lastSpeaker = name
        }
        return settled(cues)
    }

    /// In time order, each up at least 0.8 s where the next allows, and
    /// never ending before it starts.
    static func settled(_ cues: [Cue]) -> [Cue] {
        var out = cues.enumerated().sorted { ($0.element.startMs, $0.offset) < ($1.element.startMs, $1.offset) }.map(\.element)
        for i in out.indices {
            let wanted = out[i].startMs + 800
            if out[i].endMs < wanted {
                let next = i + 1 < out.count ? out[i + 1].startMs : Int.max
                out[i].endMs = max(out[i].endMs, min(wanted, next - 1))
            }
            if out[i].endMs <= out[i].startMs { out[i].endMs = out[i].startMs + 1 }
        }
        return out
    }

    /// `01:02:03,456` (SRT) or `01:02:03.456` (WebVTT).
    static func cueTime(_ ms: Int, separator: Character) -> String {
        let ms = max(0, ms)
        let s = ms / 1000
        return String(format: "%02d:%02d:%02d", s / 3600, s % 3600 / 60, s % 60)
            + String(separator) + String(format: "%03d", ms % 1000)
    }

    private static func srt(_ cues: [Cue], _ options: Options) -> String {
        var out: [String] = []
        for (i, cue) in cues.enumerated() {
            out.append("\(i + 1)")
            out.append("\(cueTime(cue.startMs, separator: ",")) --> \(cueTime(cue.endMs, separator: ","))")
            out += cue.lines
            out.append("")
        }
        return out.joined(separator: "\n")
    }

    private static func vtt(_ cues: [Cue], _ options: Options) -> String {
        var out = ["WEBVTT", ""]
        for cue in cues {
            out.append("\(cueTime(cue.startMs, separator: ".")) --> \(cueTime(cue.endMs, separator: "."))")
            var lines = cue.lines.map(escapeVTT)
            if options.speakers, !lines.isEmpty { lines[0] = "<v \(escapeVTT(cue.speaker))>" + lines[0] }
            out += lines
            out.append("")
        }
        return out.joined(separator: "\n")
    }

    static func escapeVTT(_ text: String) -> String {
        text.replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
    }

    // MARK: - JSON

    /// Every segment with its speaker's name and its span, and its words
    /// with theirs where they are known (`word_timing` "exact"); a corrected
    /// paragraph says "estimated" and carries none.
    private static func json(_ source: Source) -> String {
        let iso = ISO8601DateFormatter()
        let transcript = source.transcript
        var segments: [[String: Any]] = []
        for segment in transcript.segments {
            let text = WordTimings.normalized(segment.text)
            guard !text.isEmpty else { continue }
            var entry: [String: Any] = [
                "speaker": speaker(segment.speaker, mic: transcript.mic, imported: source.imported),
                "start_ms": segment.start_ms,
                "end_ms": segment.end_ms,
                "text": text,
            ]
            if let words = source.words.words(start: segment.start_ms, end: segment.end_ms, text: segment.text) {
                entry["word_timing"] = "exact"
                entry["words"] = words.map { ["text": $0.text, "start_ms": $0.startMs, "end_ms": $0.endMs] as [String: Any] }
            } else {
                entry["word_timing"] = "estimated"
            }
            segments.append(entry)
        }
        var root: [String: Any] = [
            "title": source.title,
            "speakers": speakers(of: transcript, imported: source.imported),
            "segments": segments,
            "engine": transcript.engine,
            "model": transcript.model,
        ]
        if let date = source.date { root["recorded"] = iso.string(from: date) }
        if let duration = source.duration { root["duration_seconds"] = Int(duration.rounded()) }
        if let pauses = transcript.pauses, !pauses.isEmpty {
            root["pauses"] = pauses.map { ["at_ms": $0.at_ms, "wall_seconds": $0.wall_seconds] as [String: Any] }
        }
        guard
            let data = try? JSONSerialization.data(
                withJSONObject: root, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
        else { return "{}\n" }
        return String(decoding: data, as: UTF8.self) + "\n"
    }

    // MARK: - Files

    /// A file name from a title: what Finder and other systems refuse is
    /// replaced, and an empty one becomes "Transcript".
    static func fileName(_ title: String, _ format: FileFormat) -> String {
        let cleaned = title
            .replacingOccurrences(of: "/", with: "-")
            .replacingOccurrences(of: ":", with: "-")
            .trimmingCharacters(in: .whitespacesAndNewlines.union(CharacterSet(charactersIn: ".")))
        let base = cleaned.isEmpty ? "Transcript" : String(cleaned.prefix(200))
        return "\(base).\(format.fileExtension)"
    }

    /// Each session in each format into `folder`, named after the session,
    /// never over a file already there. Returns what was written and the
    /// sessions that had no transcript to write.
    static func export(
        _ sessions: [Session], formats: [FileFormat], options: Options, to folder: URL
    ) -> (written: [URL], skipped: [String], failed: [String]) {
        var written: [URL] = [], skipped: [String] = [], failed: [String] = []
        for session in sessions {
            guard let source = source(for: session) else {
                skipped.append(session.listTitle)
                continue
            }
            for format in formats {
                let name = fileName(session.title, format)
                let url = VoiceNotes.freeURL(
                    in: folder, base: (name as NSString).deletingPathExtension, ext: format.fileExtension)
                do {
                    try Data(render(source, as: format, options: options).utf8).write(to: url, options: .atomic)
                    written.append(url)
                } catch {
                    failed.append(url.lastPathComponent)
                }
            }
        }
        return (written, skipped, failed)
    }
}
