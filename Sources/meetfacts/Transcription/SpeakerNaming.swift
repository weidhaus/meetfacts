import Foundation

/// Naming a diarized speaker: rewrite this session's transcript and remember
/// the voice so later meetings label the same person automatically.
///
/// Extracted from `meetfacts speakers name` so the sessions window performs the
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
    ///
    /// The voice profile is saved when there is one to save. There is not
    /// always: only the system track is diarized, so `speakers.json` holds the
    /// remote voices and nothing for "me" — your own track is one speaker by
    /// construction. Naming "me" used to fail with `no speaker "me" — session
    /// has: them 1, them 2`, which is true and useless.
    struct Renamed {
        let previous: String
        /// False when there was no embedding to learn from — naming "me", or
        /// a session recorded before diarization existed. The caller must not
        /// promise that later meetings will recognise the voice.
        let voiceLearned: Bool
    }

    @discardableResult
    static func rename(_ label: String, to name: String, in dir: URL) throws -> Renamed {
        let wanted = canonical(label)
        var transcript = try Transcript.read(from: dir)
        guard
            transcript.segments.contains(where: { $0.speaker.lowercased() == wanted.lowercased() })
        else {
            throw NamingError.unknownLabel(
                wanted: wanted, known: labels(in: transcript))
        }

        // Read the transcript before touching the registry: learning a voice
        // for a rename that then fails leaves a profile behind that no
        // transcript backs up.
        var learned = false
        var speakers = SessionSpeakers.read(from: dir)
        if let index = speakers?.speakers.firstIndex(where: {
            $0.label.lowercased() == wanted.lowercased()
        }) {
            var registry = SpeakerRegistry()
            try registry.learn(name: name, embedding: speakers!.speakers[index].embedding)
            speakers!.speakers[index].label = name
            try speakers!.write(to: dir)
            learned = true
        }

        let old = relabel(&transcript, from: wanted, to: name)
        try transcript.write(to: dir)
        return Renamed(previous: old, voiceLearned: learned)
    }

    /// Fold `label` into `into`, for when diarization split one person across
    /// several voices — or parked audio it could not attribute under a bare
    /// "them". Over-splitting is the common failure on compressed call audio,
    /// and until now the only remedy was re-diarizing the whole session with a
    /// speaker count you had to guess.
    static func merge(_ label: String, into target: String, in dir: URL) throws {
        let source = canonical(label)
        guard source.lowercased() != target.lowercased() else { return }

        var transcript = try Transcript.read(from: dir)
        guard
            transcript.segments.contains(where: { $0.speaker.lowercased() == source.lowercased() })
        else {
            throw NamingError.unknownLabel(wanted: source, known: labels(in: transcript))
        }

        // Teach the target both voices. `learn` blends into an existing
        // profile, so the merged speaker is recognised from either cluster in
        // later meetings rather than only the one that was named first.
        if var speakers = SessionSpeakers.read(from: dir) {
            if let index = speakers.speakers.firstIndex(where: {
                $0.label.lowercased() == source.lowercased()
            }) {
                if SessionStore.isNamed(target) {
                    var registry = SpeakerRegistry()
                    try registry.learn(name: target, embedding: speakers.speakers[index].embedding)
                }
                speakers.speakers[index].label = target
                try speakers.write(to: dir)
            }
        }

        _ = relabel(&transcript, from: source, to: target)
        try transcript.write(to: dir)
    }

    // MARK: -

    @discardableResult
    private static func relabel(
        _ transcript: inout Transcript, from: String, to: String
    ) -> String {
        var replaced = from
        for i in transcript.segments.indices
        where transcript.segments[i].speaker.lowercased() == from.lowercased() {
            replaced = transcript.segments[i].speaker
            transcript.segments[i].speaker = to
        }
        return replaced
    }

    /// Labels actually present in the transcript, which is what the UI shows
    /// and therefore what an error message should list.
    private static func labels(in transcript: Transcript) -> [String] {
        var seen: Set<String> = []
        return transcript.segments.compactMap {
            seen.insert($0.speaker).inserted ? $0.speaker : nil
        }
    }
}
