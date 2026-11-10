import Foundation

/// Round 9, the daemon over weeks: upgrades and downgrades, a pause left on,
/// a moved app, a registry that grows. Every file a check writes is in a
/// scratch folder of its own; nothing reads or writes this Mac's settings,
/// voices, recordings, LaunchAgent or keychain.
extension SelfTest {
    func r9Data(_ c: Checks) throws {
        try legacyVoiceFile(c)
    }

    /// A folder of the check's own, gone when it ends.
    private func r9Scratch(_ name: String, _ body: (URL) throws -> Void) throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("meetfacts-r9-\(name)-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        try body(dir)
    }

    /// P1-1: the old voice file was deleted after a check by name only.
    private func legacyVoiceFile(_ c: Checks) throws {
        print("\nR9 data: the legacy voice file")
        try r9Scratch("legacy") { home in
            let fm = FileManager.default
            let legacy = home.appendingPathComponent(".config/meetfacts/speakers.json")
            let current = home.appendingPathComponent("Library/Application Support/Meetfacts/speakers.json")
            try fm.createDirectory(at: legacy.deletingLastPathComponent(), withIntermediateDirectories: true)
            try fm.createDirectory(at: current.deletingLastPathComponent(), withIntermediateDirectories: true)
            typealias P = SpeakerRegistry.Profile
            func write(_ profiles: [P], to url: URL) throws { try JSONEncoder().encode(profiles).write(to: url) }
            func kept() -> [[P]] { SetAside.kept(current, "legacy").compactMap(SpeakerRegistry.profiles(at:)) }

            try write([P(name: "Ann", embedding: [1, 0]), P(name: "Kai", embedding: [0, 1])], to: legacy)
            try write([P(name: "Ann", embedding: [0.6, 0.8]), P(name: "Kai", embedding: [0, 1])], to: current)
            _ = SpeakerRegistry(file: current, legacy: legacy)
            c.expect(fm.fileExists(atPath: legacy.path), false, "legacy: gone from where it is copied forward from")
            c.expect(kept().map { $0.map(\.embedding) }, [[[1, 0], [0, 1]]],
                     "legacy: an Ann with another embedding is set aside beside the registry, not deleted")
            c.expect(SetAside.kept(current, "legacy").first?.lastPathComponent.hasPrefix("speakers.json.legacy-"), true,
                     "legacy: as speakers.json.legacy-<date>")
            _ = SpeakerRegistry(file: current, legacy: legacy)
            c.expect(kept().count, 1, "legacy: the next launch sets nothing aside again")
            try write([P(name: "Ann", embedding: [1, 0]), P(name: "Kai", embedding: [0, 1])], to: legacy)
            _ = SpeakerRegistry(file: current, legacy: legacy)
            c.expect(kept().count, 1, "legacy: and the same file again is not kept twice")

            var registry = SpeakerRegistry(file: current, legacy: legacy)
            try registry.forget("Ann")
            c.expect(kept().count, 0,
                     "forget: takes Ann out of the copy set aside, which goes once all it has left is in the registry")
            try write([P(name: "Ann", embedding: [1, 0]), P(name: "Bob", embedding: [0.3, 0.7])], to: legacy)
            registry = SpeakerRegistry(file: current, legacy: legacy)
            try registry.forget("Ann")
            c.expect(kept().map { $0.map(\.name) }, [["Bob"]], "forget: a copy holding a voice nothing else does is rewritten")

            try write([P(name: "Kai", embedding: [0, 1])], to: legacy)
            _ = SpeakerRegistry(file: current, legacy: legacy)
            c.expect([fm.fileExists(atPath: legacy.path), kept().count == 1], [false, true],
                     "legacy: identical in name and embedding, it is deleted, and nothing more is kept")

            let plan = Uninstall.plan(home: home, uid: getuid(), app: nil, protected: [])
            let copy = home.standardized.path + "/Library/Application Support/Meetfacts/"
                + (SetAside.kept(current, "legacy").first?.lastPathComponent ?? "")
            c.expect([plan.protected.contains(copy), plan.allows(copy)], [true, false],
                     "uninstall: keeps the copy set aside, as it keeps the speaker names")
            c.expect(Uninstall.kept(recordings: home, earlier: 0, voiceNotes: nil, licence: false, olderVoices: true)
                .contains("An older copy of your speaker names, beside them"), true, "uninstall: and says so")
        }
    }
}
