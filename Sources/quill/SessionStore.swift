import Foundation

/// A recorded session on disk, as the sessions window needs it.
///
/// Everything past `dir` is optional by design: a recording that was never
/// transcribed, or predates diarization, or was made before calendar lookup
/// existed, is still a session worth listing. The window degrades a row rather
/// than hiding it — a session you cannot find is worse than one with blanks.
struct Session: Identifiable, Equatable {
    var id: String { dir.lastPathComponent }
    let dir: URL
    let started: Date?
    let duration: TimeInterval?
    /// From meeting.json, when the recording had calendar or app context.
    let meeting: MeetingContext?

    let hasTranscript: Bool
    let hasSummary: Bool
    let hasSpeakers: Bool

    /// What to show in the list. The folder name is already a timestamp, so it
    /// is a reasonable last resort rather than a placeholder.
    var title: String {
        if let t = meeting?.title, !t.isEmpty { return t }
        if let p = meeting?.platform, !p.isEmpty { return p }
        return dir.lastPathComponent
    }

    /// Names worth offering when labelling this session's speakers.
    var speakerCandidates: [String] { meeting?.speakerCandidates ?? [] }
}

/// Reads sessions out of the recordings directory.
///
/// Listing reads only meta.json and meeting.json — both tiny. Transcripts run
/// to megabytes, so they are loaded for the selected session and not before.
enum SessionStore {
    static func list(root: URL = Config.resolveRoot(cliOverride: nil)) -> [Session] {
        let fm = FileManager.default
        let entries =
            (try? fm.contentsOfDirectory(
                at: root, includingPropertiesForKeys: [.isDirectoryKey],
                options: [.skipsHiddenFiles])) ?? []
        return
            entries
            .filter { (try? $0.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true }
            .map(load(dir:))
            // Folder names are zero-padded timestamps, so lexical order is
            // chronological — and it still sorts sessions whose meta.json is
            // missing or unreadable.
            .sorted { $0.dir.lastPathComponent > $1.dir.lastPathComponent }
    }

    static func load(dir: URL) -> Session {
        let fm = FileManager.default
        func exists(_ name: String) -> Bool {
            fm.fileExists(atPath: dir.appendingPathComponent(name).path)
        }

        var started: Date?
        var duration: TimeInterval?
        if let data = try? Data(contentsOf: dir.appendingPathComponent("meta.json")),
            let meta = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        {
            if let s = meta["started"] as? String {
                started = ISO8601DateFormatter().date(from: s)
            }
            duration = meta["duration_seconds"] as? TimeInterval
        }

        return Session(
            dir: dir,
            started: started,
            duration: duration,
            meeting: meeting(in: dir),
            hasTranscript: exists("transcript.json"),
            hasSummary: exists("summary.json"),
            hasSpeakers: exists("speakers.json")
        )
    }

    static func meeting(in dir: URL) -> MeetingContext? {
        guard let data = try? Data(contentsOf: dir.appendingPathComponent("meeting.json")) else {
            return nil
        }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try? decoder.decode(MeetingContext.self, from: data)
    }

    static func summary(in dir: URL) -> MeetingSummary? {
        guard let data = try? Data(contentsOf: dir.appendingPathComponent("summary.json")) else {
            return nil
        }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try? decoder.decode(MeetingSummary.self, from: data)
    }

    static func transcript(in dir: URL) -> Transcript? {
        try? Transcript.read(from: dir)
    }

    /// Speaker labels present in this session, each with a sample line — the
    /// only way to tell "them 2" from "them 3" is to read something they said.
    static func speakers(in dir: URL) -> [(label: String, sample: String)] {
        guard let speakers = SessionSpeakers.read(from: dir) else { return [] }
        let segments = transcript(in: dir)?.segments ?? []
        return speakers.speakers.map { entry in
            let sample =
                segments.first { $0.speaker == entry.label && $0.text.count > 12 }?.text
                ?? segments.first { $0.speaker == entry.label }?.text
                ?? ""
            return (entry.label, sample)
        }
    }

    /// True once a label has been replaced by a real name. Diarization only
    /// ever produces "me" and "them N", so anything else was named by hand.
    static func isNamed(_ label: String) -> Bool {
        let lower = label.lowercased()
        if lower == "me" { return false }
        if lower.hasPrefix("them") {
            let rest = lower.dropFirst(4).trimmingCharacters(in: .whitespaces)
            return !(rest.isEmpty || Int(rest) != nil)
        }
        return true
    }
}
