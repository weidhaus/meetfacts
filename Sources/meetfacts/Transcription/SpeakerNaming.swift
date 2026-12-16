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

    /// `learnVoice` false: the transcript and the session's voices take the
    /// name, the remembered voices don't — a name Meetfacts gave on its own
    /// (`SpeakerSuggestions`), until someone keeps it.
    @discardableResult
    static func rename(_ label: String, to name: String, in dir: URL, learnVoice: Bool = true) throws -> Renamed {
        try SpeakerStoreLock.with { try renameLocked(label, to: name, in: dir, learnVoice: learnVoice) }
    }

    private static func renameLocked(_ label: String, to name: String, in dir: URL, learnVoice: Bool) throws -> Renamed {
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
        // transcript backs up. Every voice by that label: both halves of one
        // the diarizer split in two carry its name (`SpeakerRegistry.assign`).
        // A name's own voice print, renamed: the name was mistyped, and a
        // second profile beside it left two names on one voice. Any other
        // voice under that name is someone it was wrongly given to, whose
        // profile stays theirs.
        var learned = false, relabelled = false
        if var speakers = SessionSpeakers.read(from: dir) {
            var registry = learnVoice ? SpeakerRegistry() : SpeakerRegistry(profiles: [])
            for index in speakers.speakers.indices where speakers.speakers[index].label.lowercased() == wanted.lowercased() {
                let voice = speakers.speakers[index].embedding
                relabelled = true
                guard learnVoice else {
                    speakers.speakers[index].label = name
                    continue
                }
                if let mistyped = registry.profiles.first(where: { $0.name.lowercased() == wanted.lowercased() }),
                   SpeakerRegistry.cosine(mistyped.embedding, voice) >= SpeakerRegistry.same {
                    try registry.rename(mistyped.name, to: name)
                } else {
                    try registry.learn(name: name, embedding: voice)
                }
                speakers.speakers[index].label = name
                learned = true
            }
            if relabelled { try speakers.write(to: dir) }
        }

        let old = relabel(&transcript, from: wanted, to: name)
        // Your own track, under its new name: still yours. Back to "me", it
        // has no name of its own again.
        if old.lowercased() == (transcript.mic ?? "me").lowercased() {
            transcript.mic = name.lowercased() == "me" ? nil : name
        }
        try transcript.write(to: dir)
        return Renamed(previous: old, voiceLearned: learned)
    }

    /// Fold `label` into `into`, for when diarization split one person across
    /// several voices — or parked audio it could not attribute under a bare
    /// "them". Over-splitting is the common failure on compressed call audio,
    /// and until now the only remedy was re-diarizing the whole session with a
    /// speaker count you had to guess.
    static func merge(_ label: String, into target: String, in dir: URL) throws {
        try SpeakerStoreLock.with { try mergeLocked(label, into: target, in: dir) }
    }

    private static func mergeLocked(_ label: String, into target: String, in dir: URL) throws {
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
            var registry = SpeakerRegistry(), moved = false
            for index in speakers.speakers.indices where speakers.speakers[index].label.lowercased() == source.lowercased() {
                if SessionStore.isNamed(target) {
                    try registry.learn(name: target, embedding: speakers.speakers[index].embedding)
                }
                speakers.speakers[index].label = target
                moved = true
            }
            if moved { try speakers.write(to: dir) }
        }

        _ = relabel(&transcript, from: source, to: target)
        try transcript.write(to: dir)
    }

    /// Whether merging `label` into `target` would teach the voice profile:
    /// only a named target learns, and only from a voice diarization kept.
    static func mergeTeachesVoice(_ label: String, into target: String, in dir: URL) -> Bool {
        let source = canonical(label).lowercased()
        guard SessionStore.isNamed(target) else { return false }
        return SessionSpeakers.read(from: dir)?.speakers.contains { $0.label.lowercased() == source }
            ?? false
    }

    /// What the merge confirmation says (interaction spec §6): both names,
    /// how many paragraphs change hands, and what happens to the voice
    /// profile — the part of a merge that outlives this transcript.
    static func mergeConfirmation(
        _ label: String, into target: String, paragraphs: Int, teachesVoice: Bool
    ) -> (title: String, message: String, button: String) {
        let count = paragraphs == 1 ? "Its one paragraph is" : "All \(paragraphs) of its paragraphs are"
        let voice = teachesVoice
            ? " Meetfacts also adds this voice to \(target)’s voice profile, so later meetings "
                + "label either voice \(target)."
            : " No voice profile changes."
        return (
            "Merge “\(label)” into \(target)?",
            "\(count) relabelled \(target) in this transcript.\(voice) There is no undo.",
            "Merge into \(target)"
        )
    }

    /// The invite's names to offer for `speaker`: each once, whatever its
    /// case, and not the name the speaker already has. A calendar lists the
    /// same person twice often enough, and a list that offers "rename Alex
    /// to Alex" is offering nothing.
    static func inviteNames(_ candidates: [String], for speaker: String) -> [String] {
        func key(_ name: String) -> String { name.trimmingCharacters(in: .whitespaces).lowercased() }
        var seen: Set<String> = [key(speaker)]
        return candidates.filter { seen.insert(key($0)).inserted }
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
