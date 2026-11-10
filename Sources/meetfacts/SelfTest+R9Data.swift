import Foundation

/// Round 9, the daemon over weeks: upgrades and downgrades, a pause left on,
/// a moved app, a registry that grows. Every file a check writes is in a
/// scratch folder of its own; nothing reads or writes this Mac's settings,
/// voices, recordings, LaunchAgent or keychain.
extension SelfTest {
    func r9Data(_ c: Checks) throws {
        try legacyVoiceFile(c)
        try voiceMatching(c)
        try staleLoginItem(c)
        try clockSetBack(c)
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

    /// P2-12: matching got worse as the registry grew.
    private func voiceMatching(_ c: Checks) throws {
        print("\nR9 data: voice matching")
        typealias P = SpeakerRegistry.Profile
        let andres = P(name: "Andres", embedding: [1, 0, 0]), kai = P(name: "Kai", embedding: [0, 1, 0])
        let two = SpeakerRegistry(profiles: [andres, kai])
        c.expect(two.assign(["s1": [1, 0.05, 0], "s2": [0.97, 0.15, 0]]), ["s1": "Andres"],
                 "one-to-one: two voices close to Andres, only the closer is named")
        c.expect(two.assign(["s1": [1, 0.05, 0], "s2": [0.05, 1, 0]]), ["s1": "Andres", "s2": "Kai"],
                 "one-to-one: two voices, two names")
        let close = SpeakerRegistry(profiles: [andres, P(name: "Ann", embedding: [0.98, 0.2, 0])])
        c.expect(close.bestMatch(for: [1, 0.1, 0]), nil, "margin: two profiles about as close name nobody")
        c.expect(close.bestMatch(for: [1, -0.3, 0]), "Andres", "margin: one clearly closer is named")

        try r9Scratch("voices") { dir in
            let file = dir.appendingPathComponent("speakers.json")
            var registry = SpeakerRegistry(file: file, legacy: nil)
            for _ in 0..<3 { try registry.learn(name: "Ann", embedding: [1, 0]) }
            try registry.learn(name: "Ann", embedding: [0, 1])
            let ann = SpeakerRegistry(file: file, legacy: nil).profiles.first
            c.expect(ann?.samples, 4, "mean: samples counts the voices learned")
            c.expect(ann.map { SpeakerRegistry.cosine($0.embedding, [1, 0]) > 0.9 }, true,
                     "mean: weighted by them, one wrong naming moves a known voice by a little")
            let at = Date(timeIntervalSince1970: 1_800_000_000)
            try registry.heard(["Ann", "nobody"], at: at)
            c.expect(SpeakerRegistry(file: file, legacy: nil).profiles.first?.lastHeard, at, "heard: lastHeard is noted")
            try registry.learn(name: "Bob", embedding: [0, 1])
            try registry.rename("Ann", to: "Bob")
            let bob = SpeakerRegistry(file: file, legacy: nil).profiles.first
            c.expect([bob?.samples, bob?.lastHeard == at ? 1 : 0], [5, 1], "rename: a merge keeps both counts and the date")

            try Data(#"[{"name":"Old","embedding":[1,0]}]"#.utf8).write(to: file)
            registry = SpeakerRegistry(file: file, legacy: nil)
            c.expect(registry.profiles.map(\.samples), [nil], "migration: a profile from before reads, with no count")
            try registry.learn(name: "Old", embedding: [0, 1])
            c.expect(SpeakerRegistry(file: file, legacy: nil).profiles.first.map { [$0.embedding, [Float($0.samples ?? 0)]] },
                     [[0.5, 0.5], [2]], "migration: and counts as one voice")
        }
    }

    /// P1-3: a moved or renamed app left open at login pointing at nothing.
    private func staleLoginItem(_ c: Checks) throws {
        print("\nR9 data: open at login after the app moved")
        try r9Scratch("login") { dir in
            let plist = dir.appendingPathComponent("com.meetfacts.Meetfacts.plist")
            let old = "/Applications/Meetfacts.app/Contents/MacOS/meetfacts"
            let here = dir.appendingPathComponent("Apps/Meetfacts.app/Contents/MacOS/meetfacts").path
            let err = dir.appendingPathComponent("err.log").path
            func agent() -> [String: Any]? {
                (try? Data(contentsOf: plist))
                    .flatMap { try? PropertyListSerialization.propertyList(from: $0, format: nil) as? [String: Any] }
            }
            c.expect(LoginItem.status(plist: plist, executable: here), .off, "status: no plist is off")
            c.expect(LoginItem.repairIfStale(plist: plist, executable: here, installed: true), false,
                     "repair: and off is left off")
            try PropertyListSerialization.data(
                fromPropertyList: LoginItem.plist(executable: old, outLog: err, errLog: err), format: .xml, options: 0)
                .write(to: plist)
            c.expect(LoginItem.status(plist: plist, executable: here), .stale(old),
                     "status: a plist starting another copy is stale, and says which")
            let before = try Data(contentsOf: plist)
            c.expect(LoginItem.repairIfStale(plist: plist, executable: here, installed: false), false,
                     "repair: never from a disk image or a translocated copy")
            c.expect(try Data(contentsOf: plist), before, "repair: which leaves the plist as it was")
            c.expect(LoginItem.repairIfStale(plist: plist, executable: here, installed: true), true,
                     "repair: from a real install, the plist is rewritten")
            c.expect([LoginItem.program(in: plist), agent()?["StandardErrorPath"] as? String], [here, err],
                     "repair: to start this copy, the rest of it kept")
            c.expect(LoginItem.status(plist: plist, executable: here), .ok, "status: and it is ok")
            c.expect(LoginItem.repairIfStale(plist: plist, executable: here, installed: true), false,
                     "repair: once is enough")
            let link = dir.appendingPathComponent("Linked.app")
            try FileManager.default.createSymbolicLink(
                at: link, withDestinationURL: dir.appendingPathComponent("Apps/Meetfacts.app"))
            try FileManager.default.createDirectory(
                atPath: (here as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
            FileManager.default.createFile(atPath: here, contents: Data())
            c.expect(LoginItem.status(plist: plist, executable: link.path + "/Contents/MacOS/meetfacts"), .ok,
                     "status: the same copy through a link is not stale")
        }
    }

    /// P3-20: a recording's length ran on the wall clock.
    private func clockSetBack(_ c: Checks) throws {
        print("\nR9 data: the clock set back")
        try r9Scratch("clock") { root in
            let session = try RecordingSession(root: root, consent: nil)
            let k0 = session.startedClock
            c.expect(session.captured(at: k0 + 120), 120, "length: two minutes recorded, by the continuous clock")
            // Stopped two minutes in, with the clock set back an hour meanwhile.
            session.stop(endedAt: session.startedAt.addingTimeInterval(-3_600), endedClock: k0 + 120)
            let meta = (try? Data(contentsOf: session.dir.appendingPathComponent("meta.json")))
                .flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }
            c.expect(meta?["duration_seconds"] as? Int, 120, "length: meta.json says two minutes, not none")
            c.expect(MicRecorder.continuous >= k0, true, "length: the continuous clock never runs back")
        }
    }
}
