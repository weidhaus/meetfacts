import Foundation

/// Who an unnamed voice ("them 1") probably is, from three signals:
///
/// - voice: it sounds like a remembered voice, but not enough to be named on
///   its own (`SpeakerRegistry.suggestion`, between `suggestionFloor` and a
///   clear match);
/// - summary: the summary gave an action item to "them 1 (Daniel)", and
///   Daniel is on the invite;
/// - invite: the only unnamed voice in a call with one other guest.
///
/// A suggestion waits for Approve or Dismiss above the transcript. With
/// "Name speakers automatically" on (`speaker_names` = "auto"), one that two
/// signals agree on is given straight away — the summary's guess counts as
/// two, the summary and the invite — and waits instead for Keep or Undo.
/// One signal alone always asks.
///
/// A name given on its own does not teach the voice memory: one wrong guess
/// there names the wrong person in every later meeting. Approve and Keep do,
/// as naming by hand does.
enum SpeakerSuggestions {
    struct Signals: OptionSet, Codable, Hashable {
        let rawValue: Int
        static let voice = Signals(rawValue: 1)
        static let summary = Signals(rawValue: 2)
        static let invite = Signals(rawValue: 4)

        /// The summary names only invitees, so it is the invite's word too.
        var weight: Int { (contains(.voice) ? 1 : 0) + (contains(.summary) ? 2 : contains(.invite) ? 1 : 0) }
        var agreed: Bool { weight >= 2 }

        /// "voice and invite", for the bar.
        var words: String {
            var parts: [String] = []
            if contains(.voice) { parts.append("voice") }
            if contains(.summary) { parts.append("summary") }
            if contains(.invite) || contains(.summary) { parts.append("invite") }
            return parts.count <= 1 ? parts.joined()
                : parts.dropLast().joined(separator: ", ") + " and " + (parts.last ?? "")
        }
    }

    struct Suggestion: Codable, Equatable, Hashable {
        let label: String
        let name: String
        var signals: Signals
    }

    /// What waits on a person, beside the session.
    struct State: Codable, Equatable {
        /// Given automatically, waiting for Keep or Undo.
        var given: [Suggestion] = []
        /// Dismissed: not suggested again for this session.
        var dismissed: [Suggestion] = []
    }

    static let fileName = "speaker-suggestions.json"

    // MARK: The signals, pure

    /// "them 1 (Daniel)" → ("them 1", "Daniel"). Only an unnamed voice's
    /// label in front: "Daniel (Sales)" is a name already.
    static func parse(_ owner: String) -> (label: String, name: String)? {
        let text = owner.trimmingCharacters(in: .whitespaces)
        guard text.hasSuffix(")"), let open = text.lastIndex(of: "(") else { return nil }
        let label = text[..<open].trimmingCharacters(in: .whitespaces)
        let name = text[text.index(after: open)..<text.index(before: text.endIndex)]
            .trimmingCharacters(in: .whitespaces)
        guard !name.isEmpty, label.lowercased().hasPrefix("them"), !SessionStore.isNamed(label) else { return nil }
        return (label, name)
    }

    /// The invitee `guess` means, as the invite spells them: their whole
    /// name, or the one invitee with that first name. Two Daniels invited is
    /// no answer.
    static func invitee(_ guess: String, in invited: [String]) -> String? {
        let wanted = guess.trimmingCharacters(in: .whitespaces).lowercased()
        if let whole = invited.first(where: { $0.trimmingCharacters(in: .whitespaces).lowercased() == wanted }) {
            return whole.trimmingCharacters(in: .whitespaces)
        }
        let byFirst = invited.filter { $0.split(separator: " ").first?.lowercased() == wanted }
        guard Set(byFirst.map { $0.lowercased() }).count == 1 else { return nil }
        return byFirst.first?.trimmingCharacters(in: .whitespaces)
    }

    /// One suggestion per unnamed voice in `labels`, from what each signal
    /// said (label → name). A voice the signals disagree on is left alone,
    /// and so is a name two voices are suggested, or one a voice has.
    static func combine(
        labels: [String], voice: [String: String], owners: [String], invited: [String]
    ) -> [Suggestion] {
        let unnamed = labels.filter { !SessionStore.isNamed($0) && $0.lowercased() != "me" }
        let taken = Set(labels.filter(SessionStore.isNamed).map { $0.lowercased() })
        var votes: [String: [String: Signals]] = [:]  // label → name → signals
        func vote(_ label: String, _ name: String, _ signal: Signals) {
            guard let real = unnamed.first(where: { $0.lowercased() == label.lowercased() }) else { return }
            let key = votes[real]?.keys.first { $0.lowercased() == name.lowercased() } ?? name
            votes[real, default: [:]][key, default: []].insert(signal)
        }
        for (label, name) in voice { vote(label, name, .voice) }
        var fromSummary: [String: Set<String>] = [:]
        for owner in owners {
            guard let (label, guess) = parse(owner), let name = invitee(guess, in: invited) else { continue }
            fromSummary[label.lowercased(), default: []].insert(name)
        }
        for (label, names) in fromSummary where names.count == 1 { vote(label, names.first ?? "", .summary) }
        // A call with one stranger and one guest not yet anyone's.
        let guests = Set(invited.map { $0.trimmingCharacters(in: .whitespaces) }.filter { !taken.contains($0.lowercased()) })
        if unnamed.count == 1, guests.count == 1, let label = unnamed.first, let guest = guests.first {
            vote(label, guest, .invite)
        }
        // Each voice's best-backed name, when nothing ties it.
        var picked: [Suggestion] = []
        for (label, names) in votes {
            let ranked = names.sorted { $0.value.weight > $1.value.weight }
            guard let top = ranked.first, ranked.dropFirst().first?.value.weight != top.value.weight,
                !taken.contains(top.key.lowercased())
            else { continue }
            picked.append(Suggestion(label: label, name: top.key, signals: top.value))
        }
        // A name suggested for two voices: the better-backed keeps it.
        return picked.filter { mine in
            !picked.contains { other in
                other.label != mine.label && other.name.lowercased() == mine.name.lowercased()
                    && other.signals.weight >= mine.signals.weight
            }
        }.sorted { $0.label.localizedStandardCompare($1.label) == .orderedAscending }
    }

    // MARK: A session

    static func state(in dir: URL) -> State {
        (try? Data(contentsOf: dir.appendingPathComponent(fileName)))
            .flatMap { try? JSONDecoder().decode(State.self, from: $0) } ?? State()
    }

    private static func save(_ state: State, in dir: URL) {
        let url = dir.appendingPathComponent(fileName)
        if state == State() {
            try? FileManager.default.removeItem(at: url)
        } else {
            try? JSONEncoder().encode(state).write(to: url, options: .atomic)
        }
    }

    /// The suggestions for `dir` as it is now, without the dismissed ones.
    /// Reads the voice memory, so not on every redraw.
    static func suggestions(
        in dir: URL, registry: SpeakerRegistry = SpeakerRegistry(), summary: MeetingSummary? = nil
    ) -> [Suggestion] {
        guard let transcript = try? Transcript.read(from: dir, rewriting: false) else { return [] }
        var labels: [String] = []
        for segment in transcript.segments where !labels.contains(segment.speaker) { labels.append(segment.speaker) }
        let taken = Set(labels.map { $0.lowercased() })
        var voice: [String: String] = [:]
        for entry in SessionSpeakers.read(from: dir)?.speakers ?? [] where !SessionStore.isNamed(entry.label) {
            if let name = registry.suggestion(for: entry.embedding, excluding: taken) { voice[entry.label] = name }
        }
        let summary = summary ?? SessionStore.summary(in: dir)
        // Only what the whole meeting says: a summary of its first part
        // owns nothing to whoever spoke later.
        let owners = summary?.coverage == nil ? summary?.actionItems.compactMap(\.owner) ?? [] : []
        let dismissed = state(in: dir).dismissed
        return combine(
            labels: labels, voice: voice, owners: owners,
            invited: Summarizer.loadMeeting(in: dir)?.speakerCandidates ?? []
        ).filter { found in !dismissed.contains { $0.label == found.label && $0.name == found.name } }
    }

    /// Give the names two signals agree on, when that is switched on: after
    /// a transcript, and after a summary (then `summary`, before it is
    /// written, which comes back with those owners as the name). Best-effort.
    @discardableResult
    static func applyAutomatic(
        in dir: URL, summary: MeetingSummary? = nil, enabled: Bool = Config.speakerNamesAutomatic()
    ) -> MeetingSummary? {
        guard enabled else { return summary }
        var given: [Suggestion] = []
        for found in suggestions(in: dir, summary: summary) where found.signals.agreed {
            guard (try? SpeakerNaming.rename(found.label, to: found.name, in: dir, learnVoice: false)) != nil
            else { continue }
            given.append(found)
        }
        guard !given.isEmpty else { return summary }
        var state = state(in: dir)
        state.given.removeAll { old in given.contains { $0.label == old.label } }
        state.given += given
        save(state, in: dir)
        if let summary { return owners(of: summary, given) }
        if let written = SessionStore.summary(in: dir) {
            try? owners(of: written, given).write(to: dir, title: SessionStore.summaryTitle(in: dir))
        }
        return nil
    }

    /// Given automatically and not yet kept or undone, while the voice still
    /// has that name (`labels`): renamed by hand since, it is not this guess.
    static func given(in dir: URL, labels: [String]) -> [Suggestion] {
        state(in: dir).given.filter { found in labels.contains { $0.lowercased() == found.name.lowercased() } }
    }

    /// Approve: name the voice, and remember it, as naming by hand does.
    static func approve(_ found: Suggestion, in dir: URL) throws {
        try SpeakerNaming.rename(found.label, to: found.name, in: dir)
        if let summary = SessionStore.summary(in: dir) {
            try owners(of: summary, [found]).write(to: dir, title: SessionStore.summaryTitle(in: dir))
        }
    }

    static func dismiss(_ found: Suggestion, in dir: URL) {
        var state = state(in: dir)
        if !state.dismissed.contains(found) { state.dismissed.append(found) }
        save(state, in: dir)
    }

    /// Keep: this voice is who it was named, so later meetings name it too.
    static func keep(_ found: Suggestion, in dir: URL) throws {
        try SpeakerStoreLock.with {
            guard let speakers = SessionSpeakers.read(from: dir) else { return }
            var registry = SpeakerRegistry()
            for voice in speakers.speakers where voice.label.lowercased() == found.name.lowercased() {
                try registry.learn(name: found.name, embedding: voice.embedding)
            }
        }
        var state = state(in: dir)
        state.given.removeAll { $0.label == found.label }
        save(state, in: dir)
    }

    /// Undo: the voice is its label again, so is the owner, and the name is
    /// not suggested again here.
    static func undo(_ found: Suggestion, in dir: URL) throws {
        try SpeakerNaming.rename(found.name, to: found.label, in: dir, learnVoice: false)
        if let summary = SessionStore.summary(in: dir) {
            var out = summary
            out.actionItems = summary.actionItems.map { item in
                guard item.owner?.lowercased() == found.name.lowercased() else { return item }
                return .init(task: item.task, owner: found.label, done: item.done, reminderID: item.reminderID)
            }
            try out.write(to: dir, title: SessionStore.summaryTitle(in: dir))
        }
        var state = state(in: dir)
        state.given.removeAll { $0.label == found.label }
        state.dismissed.append(found)
        save(state, in: dir)
    }

    /// `summary` with the owners these voices had as their new names:
    /// "them 1 (Daniel)" and "them 1" alike.
    static func owners(of summary: MeetingSummary, _ named: [Suggestion]) -> MeetingSummary {
        var out = summary
        out.actionItems = summary.actionItems.map { item in
            guard let owner = item.owner,
                let found = named.first(where: { found in
                    owner.lowercased() == found.label.lowercased()
                        || parse(owner)?.label.lowercased() == found.label.lowercased()
                })
            else { return item }
            return .init(task: item.task, owner: found.name, done: item.done, reminderID: item.reminderID)
        }
        return out
    }
}

/// Your name in place of "me": set once (`your_name`), it is the
/// microphone's label in every recording, past and future. Each transcript
/// keeps it as its `mic`, as naming "me" by hand always has, so exports,
/// agents and colours already follow it.
enum YourName {
    /// The label for your own track in a new transcript.
    static func label(_ configured: String? = Config.yourName()) -> String {
        guard let name = configured?.trimmingCharacters(in: .whitespaces), !name.isEmpty else { return "me" }
        return name
    }

    /// Every transcript whose microphone is still "me" or `previous` takes
    /// `name` ("" or "me": back to "me"). A microphone named something else
    /// by hand in one recording keeps that. Returns how many changed.
    @discardableResult
    static func apply(_ name: String, replacing previous: String?, in sessions: [URL]) -> Int {
        let wanted = label(name)
        let old = Set(["me", previous.map { label($0) } ?? "me"].map { $0.lowercased() })
        var changed = 0
        for dir in sessions {
            guard let transcript = try? Transcript.read(from: dir, rewriting: false) else { continue }
            let mine = transcript.mic ?? "me"
            guard old.contains(mine.lowercased()), mine.lowercased() != wanted.lowercased(),
                transcript.segments.contains(where: { $0.speaker.lowercased() == mine.lowercased() })
            else { continue }
            if (try? SpeakerNaming.rename(mine, to: wanted, in: dir, learnVoice: false)) != nil { changed += 1 }
        }
        return changed
    }
}
