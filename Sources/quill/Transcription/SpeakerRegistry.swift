import Foundation

/// Named voice profiles at ~/.config/quill/speakers.json. A profile is a
/// speaker embedding captured when the user names a diarized speaker
/// (`quill speakers name …`); later meetings cosine-match diarized voices
/// against these so "them 2" becomes "Andres" automatically once known.
struct SpeakerRegistry {
    struct Profile: Codable {
        let name: String
        var embedding: [Float]
    }

    static let url = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent(".config/quill/speakers.json")

    /// Cosine-similarity floor for treating a voice as a known speaker —
    /// conservative on purpose: a wrong name is worse than "them 2".
    static let threshold: Float = 0.72

    private(set) var profiles: [Profile]

    /// Seed a registry directly, bypassing the on-disk store (tests).
    init(profiles: [Profile]) {
        self.profiles = profiles
    }

    init() {
        if let data = try? Data(contentsOf: Self.url),
            let decoded = try? JSONDecoder().decode([Profile].self, from: data)
        {
            profiles = decoded
        } else {
            profiles = []
        }
    }

    func bestMatch(for embedding: [Float]) -> String? {
        var bestName: String?
        var bestScore = Self.threshold
        for profile in profiles {
            let score = Self.cosine(profile.embedding, embedding)
            if score > bestScore {
                bestScore = score
                bestName = profile.name
            }
        }
        return bestName
    }

    mutating func learn(name: String, embedding: [Float]) throws {
        if let i = profiles.firstIndex(where: { $0.name.lowercased() == name.lowercased() }) {
            // Blend with the stored embedding so the profile tracks the voice
            // across different meetings, mics, and call codecs.
            let old = profiles[i].embedding
            if old.count == embedding.count {
                profiles[i].embedding = zip(old, embedding).map { ($0 + $1) / 2 }
            } else {
                profiles[i].embedding = embedding
            }
        } else {
            profiles.append(Profile(name: name, embedding: embedding))
        }
        try save()
    }

    private func save() throws {
        try FileManager.default.createDirectory(
            at: Self.url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try JSONEncoder().encode(profiles).write(to: Self.url, options: .atomic)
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
/// its embedding, so `quill speakers name` can rename and enroll later.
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

        var named: [String: String] = [:]
        for id in firstSeen {
            if let embedding = result.embeddings[id],
                let known = registry.bestMatch(for: embedding)
            {
                named[id] = known
            }
        }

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