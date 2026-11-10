import Foundation

/// Round 10, fixes only: one check per fix. Every file a check writes is in
/// a scratch folder of its own; nothing reads or writes this Mac's settings,
/// voices, recordings, LaunchAgent or keychain.
extension SelfTest {
    func r10(_ c: Checks) throws {
        print("\nRound 10: fixes")
        try forgetOnlyThatVoice(c)
        try correctedName(c)
    }

    /// A folder of the check's own, gone when it ends.
    private func r10Scratch(_ name: String, _ body: (URL) throws -> Void) throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("meetfacts-r10-\(name)-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        try body(dir)
    }

    /// #4: Forget took every voice within the threshold of the forgotten one
    /// out of the older copy, whoever's it was.
    private func forgetOnlyThatVoice(_ c: Checks) throws {
        try r10Scratch("forget") { dir in
            typealias P = SpeakerRegistry.Profile
            let file = dir.appendingPathComponent("speakers.json")
            let legacy = dir.appendingPathComponent("legacy/speakers.json")
            try FileManager.default.createDirectory(at: legacy.deletingLastPathComponent(), withIntermediateDirectories: true)
            // Carl at 0.78 to Ann: within the threshold, someone else.
            let ann: [Float] = [1, 0, 0], annThen: [Float] = [0.95, 0.312, 0], carl: [Float] = [0.78, 0, 0.626]
            try JSONEncoder().encode([P(name: "Ann", embedding: ann), P(name: "Bob", embedding: [0, 1, 0])]).write(to: file)
            try JSONEncoder().encode([P(name: "Ann", embedding: annThen), P(name: "Carl", embedding: carl)]).write(to: legacy)
            var registry = SpeakerRegistry(file: file, legacy: legacy)
            // Ann's voice print as it was copied, under the name she had then.
            try SetAside.keep(file, "corrupt", copying: JSONEncoder().encode([P(name: "Annie", embedding: ann)]))
            try registry.forget("Ann")
            let copies = (SetAside.kept(file, "legacy") + SetAside.kept(file, "corrupt")).compactMap(SpeakerRegistry.profiles(at:))
            c.expect(copies.joined().map(\.name), ["Carl"],
                     "forget: Carl, a voice close to Ann's that only the older copy holds, stays")
            c.expect(SpeakerRegistry(file: file, legacy: nil).profiles.map(\.name), ["Bob"],
                     "forget: and Ann is gone everywhere, from the copy under her name and under her old one")
        }
    }

    /// #3: a name corrected in a session left two profiles of one voice,
    /// which the margin took for two people as close, naming nobody.
    private func correctedName(_ c: Checks) throws {
        try r10Scratch("corrected") { dir in
            let restore = Self.setEnv("MEETFACTS_SPEAKERS", dir.appendingPathComponent("speakers-registry.json").path)
            defer { restore() }
            let grace: [Float] = [0.2, 0.9, 0.4]
            try Data(#"{"engine":"parakeet","model":"v3","created_at":"2026-11-10T10:00:00Z","segments":[{"speaker":"them","start_ms":0,"end_ms":900,"text":"Hi."}]}"#.utf8)
                .write(to: dir.appendingPathComponent("transcript.json"))
            try SessionSpeakers(speakers: [.init(label: "them", embedding: grace)]).write(to: dir)
            try SpeakerNaming.rename("them", to: "Gracie", in: dir)
            try SpeakerNaming.rename("Gracie", to: "Grace", in: dir)
            let registry = SpeakerRegistry()
            c.expect(registry.assign(["s1": [0.25, 0.85, 0.45]]), ["s1": "Grace"],
                     "naming: Gracie corrected to Grace, the next meeting names Grace")
        }
    }
}
