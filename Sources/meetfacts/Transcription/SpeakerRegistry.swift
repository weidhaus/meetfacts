import Foundation

/// Named voice profiles in ~/Library/Application Support/Meetfacts. A profile is a
/// speaker embedding captured when the user names a diarized speaker
/// (`meetfacts speakers name …`); later meetings cosine-match diarized voices
/// against these so "them 2" becomes "Andres" automatically once known.
///
/// These used to live in ~/.config/meetfacts, which is invisible in Finder and
/// skipped by backup tools that ignore dotfiles — a bad home for the one file
/// here that cannot be regenerated. Settings stay in ~/.config (they are
/// text you edit); voice prints are data, so they moved.
struct SpeakerRegistry {
    struct Profile: Codable, Equatable {
        let name: String
        var embedding: [Float]
        /// How many voices were blended into `embedding` (round 9 contract). Absent in older files.
        var samples: Int? = nil
        /// When this voice was last matched (round 9 contract). Absent in older files.
        var lastHeard: Date? = nil
    }

    /// Overridable through MEETFACTS_SPEAKERS so a test can point somewhere
    /// disposable. Without it, tests blend into the real registry — which has
    /// happened, and silently corrupts voice matching in later meetings.
    static var url: URL {
        override() ?? FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/Meetfacts/speakers.json")
    }

    /// The registry MEETFACTS_SPEAKERS points at, or nil when it is unset.
    static func override(_ environment: [String: String] = ProcessInfo.processInfo.environment) -> URL? {
        guard let path = environment["MEETFACTS_SPEAKERS"], !path.isEmpty else { return nil }
        return URL(fileURLWithPath: (path as NSString).expandingTildeInPath)
    }

    /// Where `init()` copies an old registry from: the legacy path, or
    /// nowhere while MEETFACTS_SPEAKERS points elsewhere. A disposable
    /// registry used to start as a copy of the real voice prints.
    static func migrationSource(_ environment: [String: String] = ProcessInfo.processInfo.environment) -> URL? {
        override(environment) == nil ? legacyURL : nil
    }

    /// Where the registry lived before. Read once, on first use, when the new
    /// path has nothing or can't be read — written to again only to take a
    /// forgotten voice out (`forget`), and deleted or set aside beside the
    /// new one once that reads (`retireLegacy`).
    static var legacyURL: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".config/meetfacts/speakers.json")
    }

    /// Cosine-similarity floor for treating a voice as a known speaker —
    /// conservative on purpose: a wrong name is worse than "them 2".
    static let threshold: Float = 0.72

    /// How far a voice's best match must beat its second best to be named:
    /// two profiles about as close is a guess, and a wrong name is worse
    /// than "them 2".
    static let margin: Float = 0.05

    /// Two embeddings this close are one voice print, as it was copied or
    /// renamed, not two people's.
    static let same: Float = 0.99

    private(set) var profiles: [Profile]

    /// The file was there and could not be read when this was loaded, so
    /// `profiles` may be missing every voice in it.
    private var unreadAtLoad = false

    /// The file this reads and saves (`url`), and the old copy beside it
    /// (`migrationSource`): given, so a selftest can run all of it in a
    /// scratch home, never near the real voice prints.
    let file: URL
    let legacy: URL?

    /// Seed a registry directly, bypassing the on-disk store (tests).
    init(profiles: [Profile]) {
        self.profiles = profiles
        file = Self.url
        legacy = nil
    }

    /// The profiles in the file at `url`, or nil when there is none or it
    /// can't be read.
    static func profiles(at url: URL) -> [Profile]? {
        (try? Data(contentsOf: url)).flatMap { try? JSONDecoder().decode([Profile].self, from: $0) }
    }

    /// A registry file that is there and can't be read: no voice in it is
    /// recognised, and the next save keeps it beside the new one.
    static func unreadable(_ url: URL = url) -> Bool {
        FileManager.default.fileExists(atPath: url.path) && profiles(at: url) == nil
    }

    /// Retire the legacy copy once both it and `current` read. Deleted only
    /// when it holds nothing the new file doesn't — every voice in it is
    /// there by the same name with the same embedding; otherwise kept beside
    /// the registry (`speakers.json.legacy-<date>`), where `forget` and
    /// Uninstall reach it, and the voices that differ are counted in the log,
    /// never named: the log is no place for people's names.
    /// Either way it is gone from where `init` copies forward from, so a
    /// forgotten voice never comes back. A check by name alone deleted a
    /// voice print whose name the new file held for someone else's voice,
    /// and an "edited since" rule deleted voices nothing else held. Kept
    /// where it is while either file can't be read. Idempotent: a copy of
    /// the same bytes is not set aside twice.
    @discardableResult
    static func retireLegacy(_ legacy: URL, current: URL) -> Bool {
        guard let data = try? Data(contentsOf: legacy),
            let old = try? JSONDecoder().decode([Profile].self, from: data),
            let new = profiles(at: current)
        else { return false }
        let fm = FileManager.default
        if holds(new, every: old) {
            guard (try? fm.removeItem(at: legacy)) != nil else { return false }
            logError(Data(
                "removed the old copy of the voice profiles, \(legacy.path): every voice in it is in \(current.path)\n"
                    .utf8))
            return true
        }
        // By what it holds, not its bytes: an encoder may order keys otherwise.
        guard let kept = try? SetAside.kept(current, "legacy").first(where: { profiles(at: $0) == old })
                ?? SetAside.keep(current, "legacy", copying: data),
            (try? fm.removeItem(at: legacy)) != nil
        else { return false }
        let differing = old.filter { !holds(new, every: [$0]) }.count
        logError(Data(
            ("moved the old copy of the voice profiles, \(legacy.path), beside the new one as "
                + "\(kept.lastPathComponent): \(differing) of its \(old.count) voices differ from \(current.path)\n").utf8))
        return true
    }

    /// Every voice in `old` is in `new` as it is: the same name, the same
    /// embedding.
    private static func holds(_ new: [Profile], every old: [Profile]) -> Bool {
        old.allSatisfy { voice in new.contains { $0.name == voice.name && $0.embedding == voice.embedding } }
    }

    /// Copy the registry forward from an older location, once.
    ///
    /// Deliberately a copy, not a move: these embeddings cannot be recaptured
    /// without the original audio, so the old file is left exactly where it
    /// was until the copy is known to read (`retireLegacy`). Returns true
    /// when it actually copied something. Takes its paths so
    /// it can be tested without going near the real registry.
    @discardableResult
    static func migrate(from legacy: URL, to current: URL) -> Bool {
        let fm = FileManager.default
        guard !fm.fileExists(atPath: current.path),
            let data = try? Data(contentsOf: legacy)
        else { return false }
        try? fm.createDirectory(
            at: current.deletingLastPathComponent(), withIntermediateDirectories: true)
        do {
            try data.write(to: current, options: .atomic)
            return true
        } catch {
            return false
        }
    }

    init(file: URL = Self.url, legacy: URL? = Self.migrationSource()) {
        self.file = file
        self.legacy = legacy
        if let legacy {
            // The new file can't be read and the old one can: the old one is
            // the only copy of these voices that reads, so it comes forward,
            // and the new one is kept beside it rather than saved over later.
            if Self.unreadable(file), Self.profiles(at: legacy) != nil, let kept = try? SetAside.keep(file, "corrupt") {
                logError(Data(
                    "voice profiles at \(file.path) couldn’t be read — kept as \(kept.lastPathComponent)\n".utf8))
            }
            if Self.migrate(from: legacy, to: file) {
                logError(Data("copied voice profiles to \(file.path)\n".utf8))
            }
            Self.retireLegacy(legacy, current: file)
        }
        let loaded = Self.profiles(at: file)
        profiles = loaded ?? []
        unreadAtLoad = loaded == nil && FileManager.default.fileExists(atPath: file.path)
    }

    /// Lower than `threshold`: a voice this close to a known one is worth
    /// asking about ("them 1 — Daniel?"), never worth naming on its own.
    static let suggestionFloor: Float = 0.6

    /// The known voice `embedding` sounds like without clearing `threshold`
    /// — or clearing it, where `assign` gave that name to a closer voice —
    /// for a suggestion. Not a name in `excluding` (the call's own labels),
    /// and only when it beats the runner-up by `margin`.
    func suggestion(for embedding: [Float], excluding taken: Set<String>) -> String? {
        let scores = profiles.filter { !taken.contains($0.name.lowercased()) }
            .map { (profile: $0, score: Self.cosine($0.embedding, embedding)) }
            .sorted { $0.score > $1.score }
        guard let top = scores.first, top.score >= Self.suggestionFloor else { return nil }
        let rival = scores.dropFirst().first { Self.cosine($0.profile.embedding, top.profile.embedding) < Self.same }
        guard top.score - (rival?.score ?? -1) >= Self.margin else { return nil }
        return top.profile.name
    }

    func bestMatch(for embedding: [Float]) -> String? {
        assign(["": embedding])[""]
    }

    /// Names for the voices of one call, by cluster id: each voice is named
    /// for its best match when that clears `threshold` and beats its second
    /// best by `margin`, and no name goes to two voices — the closer one
    /// keeps it, the other stays unnamed. Matched one at a time, two voices
    /// in a call both came out "Andres". Unless the two are within
    /// `threshold` of each other too: that is one voice the diarizer split
    /// in two, and both halves are named.
    ///
    /// A runner-up with the best profile's own voice print (`same`) is no
    /// rival to it: that is one voice under two names, as a name corrected
    /// before round 10 left it, and the margin left it unnamed in every
    /// meeting after. The newer name, learned last, takes a tie. Two people
    /// who only sound alike are still two rivals.
    func assign(_ voices: [String: [Float]]) -> [String: String] {
        var best: [String: (name: String, score: Float)] = [:]
        for (id, embedding) in voices {
            let scores = profiles.enumerated()
                .map { (at: $0.offset, profile: $0.element, score: Self.cosine($0.element.embedding, embedding)) }
                .sorted { ($0.score, $0.at) > ($1.score, $1.at) }
            guard let top = scores.first, top.score > Self.threshold else { continue }
            let rival = scores.dropFirst().first { Self.cosine($0.profile.embedding, top.profile.embedding) < Self.same }
            guard top.score - (rival?.score ?? -1) >= Self.margin else { continue }
            best[id] = (top.profile.name, top.score)
        }
        return best.filter { id, match in
            !best.contains { other in
                other.key != id && other.value.name == match.name && (other.value.score, other.key) > (match.score, id)
                    && Self.cosine(voices[other.key] ?? [], voices[id] ?? []) <= Self.threshold
            }
        }.mapValues(\.name)
    }

    /// Learn `embedding` as `name`'s, `samples` voices' worth: into an
    /// existing profile as a mean weighted by the voices already in it, so
    /// the profile tracks the voice across meetings, mics and codecs, and
    /// one wrong naming moves a well-known voice by a little — blended half
    /// and half, it took a profile from 0.99 to 0.77 against the true
    /// voice, near the threshold. A profile from before `samples` counts as
    /// one. `heard`: when the voice was last matched, kept on a rename.
    mutating func learn(name: String, embedding: [Float], samples: Int = 1, heard: Date? = nil) throws {
        let added = max(1, samples)
        if let i = profiles.firstIndex(where: { $0.name.lowercased() == name.lowercased() }) {
            let old = profiles[i].embedding, had = max(1, profiles[i].samples ?? 1)
            if old.count == embedding.count {
                let n = Float(had), m = Float(added)
                profiles[i].embedding = zip(old, embedding).map { ($0 * n + $1 * m) / (n + m) }
                profiles[i].samples = had + added
            } else {
                profiles[i].embedding = embedding
                profiles[i].samples = added
            }
            profiles[i].lastHeard = [profiles[i].lastHeard, heard].compactMap { $0 }.max()
        } else {
            profiles.append(Profile(name: name, embedding: embedding, samples: added, lastHeard: heard))
        }
        try save()
    }

    /// Note that these voices were matched in a meeting just now
    /// (`lastHeard`), in the file as it is now rather than as it was
    /// loaded: saved whole from then, a voice forgotten in the Speakers
    /// sheet meanwhile came back. Nothing is noted when it can't be read.
    /// Saved only when one of them is a profile.
    mutating func heard(_ names: Set<String>, at date: Date = Date()) throws {
        guard let now = Self.profiles(at: file) else { return }
        profiles = now
        let matched = profiles.indices.filter { names.contains(profiles[$0].name) }
        guard !matched.isEmpty else { return }
        for i in matched { profiles[i].lastHeard = date }
        try save()
    }

    /// Rename a remembered voice, in the older copies too (`copies`): a
    /// Forget by the new name then reaches it there.
    ///
    /// Renaming onto a name that already exists blends the two embeddings —
    /// the same operation as merging two voices inside a session, and for the
    /// same reason: one person recognised from either recording.
    mutating func rename(_ name: String, to newName: String) throws {
        let wanted = newName.trimmingCharacters(in: .whitespaces)
        guard !wanted.isEmpty, wanted != name,
            let index = profiles.firstIndex(where: { $0.name == name })
        else { return }
        let moved = profiles.remove(at: index)
        try learn(name: wanted, embedding: moved.embedding, samples: moved.samples ?? 1, heard: moved.lastHeard)
        for copy in copies {
            guard let old = Self.profiles(at: copy), old.contains(where: { $0.name == name }) else { continue }
            let renamed = old.map { $0.name == name ? Profile(
                name: wanted, embedding: $0.embedding, samples: $0.samples, lastHeard: $0.lastHeard) : $0 }
            try JSONEncoder().encode(renamed).write(to: copy, options: .atomic)
        }
    }

    /// Forget a voice. Transcripts that already carry the name keep it — this
    /// only stops future meetings being labelled automatically.
    mutating func forget(_ name: String) throws {
        // The voice as every copy has it, to find it there under another name.
        let voice = (profiles + copies.compactMap(Self.profiles(at:)).joined()).filter { $0.name == name }.map(\.embedding)
        // Here too: a name corrected before round 10 left the voice print
        // under its old name beside the new one, still matching.
        profiles.removeAll { kept in kept.name == name || voice.contains { Self.cosine($0, kept.embedding) >= Self.same } }
        try save()
        // Forgetting is the owner asking for a voice print to be gone, and an
        // older copy may still hold it (`copies`), by this name or — renamed
        // since — under another with the same embedding (`same`). Not every
        // voice within `threshold` of it: that took other people's out too,
        // held nowhere else.
        // A copy goes once every other voice in it is in the saved file as
        // it is; until then it is written again without this one, never
        // deleted with voices nothing else holds readably.
        guard let new = Self.profiles(at: file) else { return }
        for copy in copies {
            guard let old = Self.profiles(at: copy) else { continue }
            let rest = old.filter { kept in
                kept.name != name && !voice.contains { Self.cosine($0, kept.embedding) >= Self.same }
            }
            if Self.holds(new, every: rest) {
                try FileManager.default.removeItem(at: copy)
            } else if rest.count < old.count {
                try JSONEncoder().encode(rest).write(to: copy, options: .atomic)
            }
        }
    }

    /// Every older copy of these voices: the legacy file, while it is where
    /// it was, and each copy set aside beside the registry, older or
    /// unreadable once (`SetAside`). No legacy file under an override
    /// (`migrationSource`); copies beside it are its own.
    private var copies: [URL] {
        (legacy.map { [$0] } ?? []) + SetAside.kept(file, "legacy") + SetAside.kept(file, "corrupt")
    }

    /// The names only an older copy holds, for the Speakers sheet, where
    /// Forget reaches them: a voice print the list never showed was one
    /// nobody could ask to be gone.
    var olderOnly: [String] {
        Array(Set(copies.compactMap(Self.profiles(at:)).joined().map(\.name)).subtracting(profiles.map(\.name)))
    }

    /// A file that could not be read when this loaded — or still can't —
    /// is kept beside the new one (`speakers.json.corrupt-<date>`): written
    /// over, every voice in it was gone for good. A save that can't keep it
    /// doesn't happen.
    private mutating func save() throws {
        try FileManager.default.createDirectory(
            at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        if (unreadAtLoad && FileManager.default.fileExists(atPath: file.path)) || Self.unreadable(file) {
            let kept = try SetAside.keep(file, "corrupt")
            unreadAtLoad = false
            logError(Data(
                "voice profiles at \(file.path) couldn’t be read — kept as \(kept.lastPathComponent)\n".utf8))
        }
        try JSONEncoder().encode(profiles).write(to: file, options: .atomic)
    }

    static func cosine(_ a: [Float], _ b: [Float]) -> Float {
        guard a.count == b.count, !a.isEmpty else { return -1 }
        var dot: Float = 0, na: Float = 0, nb: Float = 0
        for i in 0..<a.count {
            dot += a[i] * b[i]
            na += a[i] * a[i]
            nb += b[i] * b[i]
        }
        let denom = na.squareRoot() * nb.squareRoot()
        return denom > 0 ? dot / denom : -1
    }
}

/// Per-session speaker record written next to the transcript
/// (`<session>/speakers.json`): the final label of each diarized voice plus
/// its embedding, so `meetfacts speakers name` can rename and enroll later.
struct SessionSpeakers: Codable {
    struct Entry: Codable {
        var label: String
        let embedding: [Float]
    }

    var speakers: [Entry]

    static func fileURL(in dir: URL) -> URL {
        dir.appendingPathComponent("speakers.json")
    }

    static func read(from dir: URL) -> SessionSpeakers? {
        guard let data = try? Data(contentsOf: fileURL(in: dir)) else { return nil }
        return try? JSONDecoder().decode(SessionSpeakers.self, from: data)
    }

    func write(to dir: URL) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(self).write(to: Self.fileURL(in: dir), options: .atomic)
    }
}

/// Maps diarizer output onto transcript segments: orders clusters by first
/// appearance, resolves display labels through the registry ("Andres" when
/// the voice is known, "them N" otherwise — plain "them" when the call had a
/// single remote voice), and answers overlap queries during merging.
struct SpeakerLabeler {
    private let turns: [SpeakerDiarizer.SpeakerTurn]
    private let labelByCluster: [String: String]
    private let embeddings: [String: [Float]]
    /// The registered voices this call matched, for `SpeakerRegistry.heard`.
    let known: Set<String>

    init(result: SpeakerDiarizer.Result, registry: SpeakerRegistry) {
        turns = result.turns.sorted { $0.start < $1.start }
        embeddings = result.embeddings

        var firstSeen: [String] = []
        for turn in turns where !firstSeen.contains(turn.speakerId) {
            firstSeen.append(turn.speakerId)
        }
        for id in result.embeddings.keys where !firstSeen.contains(id) {
            firstSeen.append(id)
        }

        let named = registry.assign(result.embeddings)
        known = Set(named.values)

        // Numbering counts only the voices we could not name: a call with one
        // known speaker and one stranger reads "Andres" and "them".
        let unnamedCount = firstSeen.count - named.count
        var labels: [String: String] = [:]
        var unnamedIndex = 0
        for id in firstSeen {
            if let known = named[id] {
                labels[id] = known
            } else {
                unnamedIndex += 1
                labels[id] = unnamedCount == 1 ? "them" : "them \(unnamedIndex)"
            }
        }
        labelByCluster = labels
    }

    var labelSummary: String {
        let names = labelByCluster.values.sorted()
        return "\(names.count) speaker(s): \(names.joined(separator: ", "))"
    }

    /// Display label for the diarized voice overlapping [start, end] most.
    /// Segments in coverage gaps snap to the nearest turn within 2 s rather
    /// than falling back to an unlabeled "them".
    func label(start: TimeInterval, end: TimeInterval) -> String? {
        var overlapByCluster: [String: TimeInterval] = [:]
        for turn in turns {
            let overlap = min(end, turn.end) - max(start, turn.start)
            if overlap > 0 {
                overlapByCluster[turn.speakerId, default: 0] += overlap
            }
        }
        if let best = overlapByCluster.max(by: { $0.value < $1.value }) {
            return labelByCluster[best.key]
        }
        var nearest: (id: String, gap: TimeInterval)?
        for turn in turns {
            let gap = turn.start > end ? turn.start - end : (start > turn.end ? start - turn.end : 0)
            if nearest == nil || gap < nearest!.gap {
                nearest = (turn.speakerId, gap)
            }
        }
        guard let nearest, nearest.gap <= 2.0 else { return nil }
        return labelByCluster[nearest.id]
    }

    func writeSidecar(to dir: URL) throws {
        let entries = labelByCluster.compactMap { cluster, label -> SessionSpeakers.Entry? in
            guard let embedding = embeddings[cluster] else { return nil }
            return SessionSpeakers.Entry(label: label, embedding: embedding)
        }.sorted { $0.label < $1.label }
        try SessionSpeakers(speakers: entries).write(to: dir)
    }
}