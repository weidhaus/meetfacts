import Foundation

/// Naming a diarized speaker: rewrite this session's transcript and remember
/// the voice so later meetings label the same person automatically.
///
/// Extracted from `quill speakers name` so the sessions window performs the
/// identical operation rather than a second implementation of it. The order
/// below is load-bearing and easy to get wrong twice.
enum SpeakerNaming {
    enum NamingError: Error, CustomStringConvertible {
        case noSpeakerData(session: String)
        case unknownLabel(wanted: String, known: [String])

        var description: String {
            switch self {
            case .noSpeakerData(let session):
                return
                    "no speaker data for \(session) — the session predates diarization, or it is disabled"
            case .unknownLabel(let wanted, let known):
                return "no speaker \"\(wanted)\" — session has: \(known.joined(separator: ", "))"
            }
        }
    }

    /// What the user typed, as a label. Bare digits mean a remote speaker, so
    /// `2` and `them 2` are the same request.
    static func canonical(_ label: String) -> String {
        let trimmed = label.trimmingCharacters(in: .whitespaces)
        return Int(trimmed).map { "them \($0)" } ?? trimmed
    }

    /// Rename `label` to `name` in `dir`. Returns the label that was replaced.
    @discardableResult
    static func rename(_ label: String, to name: String, in dir: URL) throws -> String {
        guard var speakers = SessionSpeakers.read(from: dir) else {
            throw NamingError.noSpeakerData(session: dir.lastPathComponent)
        }
        let wanted = canonical(label)
        guard
            let index = speakers.speakers.firstIndex(where: {
                $0.label.lowercased() == wanted.lowercased()
            })
        else {
            throw NamingError.unknownLabel(
                wanted: wanted, known: speakers.speakers.map(\.label))
        }

        // Read the transcript before touching the registry: learning a voice
        // for a rename that then fails leaves a profile behind that no
        // transcript backs up.
        let old = speakers.speakers[index].label
        var transcript = try Transcript.read(from: dir)

        var registry = SpeakerRegistry()
        try registry.learn(name: name, embedding: speakers.speakers[index].embedding)
        for i in transcript.segments.indices where transcript.segments[i].speaker == old {
            transcript.segments[i].speaker = name
        }
        try transcript.write(to: dir)
        speakers.speakers[index].label = name
        try speakers.write(to: dir)
        return old
    }
}
