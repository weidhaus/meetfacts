import AppKit
import SwiftUI

/// Speaker name suggestions and your name: which signals make a
/// suggestion, when one is given on its own, Approve, Keep, Undo, and your
/// name across recordings. In a scratch session and the run's own voice
/// memory, never near real recordings.
enum SpeakerSuggestionChecks {
    typealias S = SpeakerSuggestions

    static func run(_ c: Checks) throws {
        print("\nSpeaker suggestions")
        parsing(c)
        combining(c)
        try session(c)
        try yourName(c)
        try render(c)
    }

    private static func parsing(_ c: Checks) {
        c.expect(S.parse("them 1 (Daniel)").map { [$0.label, $0.name] }, ["them 1", "Daniel"],
                 "suggest: the summary's \"them 1 (Daniel)\" is a guess for them 1")
        c.expect(S.parse("Daniel (Sales)") == nil, true, "suggest: a name with a note is a name, not a guess")
        c.expect(S.parse("them 1") == nil, true, "suggest: a bare label guesses nobody")
        c.expect(S.invitee("daniel", in: ["Daniel Weber", "Ana Ruiz"]), "Daniel Weber",
                 "suggest: a first name is the one invitee with it, as the invite spells them")
        c.expect(S.invitee("Daniel", in: ["Daniel Weber", "Daniel Ko"]), nil, "suggest: two Daniels invited is no answer")
        c.expect(S.invitee("Bob", in: ["Daniel Weber"]), nil, "suggest: someone not invited is not suggested by the summary")
    }

    private static func combining(_ c: Checks) {
        let invited = ["Daniel Weber", "Ana Ruiz"]
        let summary = S.combine(labels: ["me", "them 1", "them 2"], voice: [:], owners: ["them 1 (Daniel)"], invited: invited)
        c.expect(summary.map(\.name), ["Daniel Weber"], "suggest: the summary's guess, on the invite")
        c.expect(summary.first?.signals.agreed, true, "suggest: the summary and the invite are two signals")

        let voice = S.combine(labels: ["me", "them 1", "them 2"], voice: ["them 2": "Ana Ruiz"], owners: [], invited: [])
        c.expect(voice.first?.signals.agreed, false, "suggest: a voice that only sounds like someone asks")

        let both = S.combine(labels: ["me", "them"], voice: ["them": "Daniel Weber"], owners: [], invited: ["Daniel Weber"])
        c.expect(both.first?.signals, [.voice, .invite], "suggest: voice and a one-guest invite agree")
        c.expect(both.first?.signals.agreed, true, "suggest: and two agreeing signals may be approved automatically")

        let clash = S.combine(labels: ["them 1"], voice: ["them 1": "Ana Ruiz"], owners: ["them 1 (Daniel)"], invited: invited)
        c.expect(clash.map(\.name), ["Daniel Weber"], "suggest: the better-backed name wins a disagreement")

        let twice = S.combine(labels: ["them 1", "them 2"], voice: ["them 1": "Ana Ruiz", "them 2": "Ana Ruiz"], owners: [], invited: [])
        c.expect(twice, [], "suggest: one name for two voices, equally backed, is suggested for neither")

        let taken = S.combine(labels: ["them 1", "Ana Ruiz"], voice: ["them 1": "Ana Ruiz"], owners: [], invited: [])
        c.expect(taken, [], "suggest: never a name a voice already has")
        c.expect(S.Signals([.voice, .summary]).words, "voice, summary and invite", "suggest: the bar says what agreed")
    }

    /// A session with them 1 (sounds a little like Ana) and them 2 (the
    /// summary's Daniel), through automatic naming, Keep, Undo, Approve.
    private static func session(_ c: Checks) throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("meetfacts-suggest-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let restoreSpeakers = SelfTest.setEnv("MEETFACTS_SPEAKERS", dir.appendingPathComponent("voices.json").path)
        defer {
            restoreSpeakers()
            try? FileManager.default.removeItem(at: dir)
        }
        try write(dir, labels: ["me", "them 1", "them 2"])
        var registry = SpeakerRegistry()
        // Close to them 1's voice, but under the bar for naming it.
        try registry.learn(name: "Ana Ruiz", embedding: [0.7, 0.65, 0])
        var summary = MeetingSummary(overview: "Pilot.")
        summary.actionItems = [.init(task: "Send the plan", owner: "them 2 (Daniel)")]

        let found = S.suggestions(in: dir, summary: summary)
        c.expect(found.map(\.name), ["Ana Ruiz", "Daniel Weber"], "session: each unnamed voice gets its suggestion")

        c.expect(S.applyAutomatic(in: dir, summary: summary, enabled: false)?.actionItems.first?.owner, "them 2 (Daniel)",
                 "session: asking (the default) names nobody on its own")
        let owned = S.applyAutomatic(in: dir, summary: summary, enabled: true)
        c.expect(owned?.actionItems.first?.owner, "Daniel Weber", "session: automatic, the owner becomes the name")
        c.expect(labels(dir), ["me", "them 1", "Daniel Weber"],
                 "session: only the voice two signals agree on is named, them 1 still asks")
        c.expect(SpeakerRegistry().profiles.map(\.name), ["Ana Ruiz"], "session: a name given on its own teaches no voice")
        let given = S.given(in: dir, labels: labels(dir))
        c.expect(given.map(\.label), ["them 2"], "session: it waits for Keep or Undo")

        try owned?.write(to: dir, title: "Pilot")
        try S.undo(given[0], in: dir)
        c.expect(labels(dir), ["me", "them 1", "them 2"], "session: Undo gives the voice its label back")
        c.expect(SessionStore.summary(in: dir)?.actionItems.first?.owner, "them 2", "session: and the owner")
        c.expect(S.suggestions(in: dir).map(\.name), ["Ana Ruiz"], "session: an undone name is not suggested again")

        try S.approve(found[0], in: dir)
        c.expect(labels(dir), ["me", "Ana Ruiz", "them 2"], "session: Approve names the voice")
        c.expect(SpeakerRegistry().profiles.first?.samples, 2, "session: and remembers it, as naming by hand does")

        // Keep, on a fresh guess.
        try write(dir, labels: ["me", "them 1", "them 2"])
        try? FileManager.default.removeItem(at: dir.appendingPathComponent(S.fileName))
        S.applyAutomatic(in: dir, summary: summary, enabled: true)
        try S.keep(S.given(in: dir, labels: labels(dir))[0], in: dir)
        c.expect(SpeakerRegistry().profiles.map(\.name).sorted(), ["Ana Ruiz", "Daniel Weber"], "session: Keep remembers the voice")
        c.expect(S.given(in: dir, labels: labels(dir)), [], "session: and nothing is left to keep")
    }

    private static func yourName(_ c: Checks) throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("meetfacts-yourname-\(UUID().uuidString)", isDirectory: true)
        let restoreSpeakers = SelfTest.setEnv("MEETFACTS_SPEAKERS", root.appendingPathComponent("voices.json").path)
        defer {
            restoreSpeakers()
            try? FileManager.default.removeItem(at: root)
        }
        let dirs = (0..<3).map { root.appendingPathComponent("s\($0)", isDirectory: true) }
        for dir in dirs {
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            try write(dir, labels: ["me", "them"])
        }
        // One where "me" was named by hand, for that meeting.
        try SpeakerNaming.rename("me", to: "Chef", in: dirs[2], learnVoice: false)
        c.expect(YourName.apply("Constantin", replacing: nil, in: dirs), 2, "your name: every recording still under \"me\"")
        c.expect(labels(dirs[0]), ["Constantin", "them"], "your name: is shown instead of me")
        c.expect(try Transcript.read(from: dirs[0]).mic, "Constantin", "your name: and is still your track")
        c.expect(labels(dirs[2]), ["Chef", "them"], "your name: a name given by hand in one meeting stays")
        YourName.apply("Constantin W.", replacing: "Constantin", in: dirs)
        c.expect(labels(dirs[1]), ["Constantin W.", "them"], "your name: changed, it follows everywhere")
        YourName.apply("", replacing: "Constantin W.", in: dirs)
        c.expect(labels(dirs[1]), ["me", "them"], "your name: cleared, it is me again")
        c.expect(try Transcript.read(from: dirs[1]).mic, nil, "your name: with no name of its own")
        c.expect(YourName.label(" "), "me", "your name: blank is me")
    }

    // MARK: -

    private static func write(_ dir: URL, labels: [String]) throws {
        let segments = labels.enumerated().map { i, label in
            Transcript.Segment(speaker: label, start_ms: i * 4_000, end_ms: i * 4_000 + 3_000, text: "Line \(i).")
        }
        try Transcript(engine: "test", model: "test", created_at: "2026-12-16T00:00:00Z", segments: segments)
            .write(to: dir)
        let voices: [String: [Float]] = ["them 1": [0, 1, 0], "them 2": [0, 0, 1], "them": [1, 1, 1]]
        try SessionSpeakers(speakers: labels.compactMap { label in
            voices[label].map { SessionSpeakers.Entry(label: label, embedding: $0) }
        }).write(to: dir)
        let meeting = MeetingContext(attendees: [.init(name: "Daniel Weber", isOrganizer: false), .init(name: "Ana Ruiz", isOrganizer: true)])
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        try encoder.encode(meeting).write(to: dir.appendingPathComponent("meeting.json"))
    }

    private static func labels(_ dir: URL) -> [String] {
        var out: [String] = []
        for segment in (try? Transcript.read(from: dir).segments) ?? [] where !out.contains(segment.speaker) {
            out.append(segment.speaker)
        }
        return out
    }

    // MARK: Previews

    /// The bar above the transcript, both kinds of row, in both appearances.
    /// With MEETFACTS_PREVIEW_DIR set, written there as PNGs.
    private static func render(_ c: Checks) throws {
        let previews = ProcessInfo.processInfo.environment["MEETFACTS_PREVIEW_DIR"].map {
            URL(fileURLWithPath: ($0 as NSString).expandingTildeInPath, isDirectory: true)
        }
        if let previews { try FileManager.default.createDirectory(at: previews, withIntermediateDirectories: true) }
        let config = FileManager.default.temporaryDirectory.appendingPathComponent("meetfacts-suggest-config-\(UUID().uuidString).json")
        try JSONSerialization.data(withJSONObject: ["your_name": "Constantin", "speaker_names": "auto"]).write(to: config)
        let restoreConfig = SelfTest.setEnv("MEETFACTS_CONFIG", config.path)
        defer {
            restoreConfig()
            try? FileManager.default.removeItem(at: config)
        }
        c.expect(Config.yourName(), "Constantin", "settings: your name is read from the config")
        c.expect(Config.speakerNamesAutomatic(), true, "settings: and automatic naming")
        let shots: [(String, Data?)] = MainActor.assumeIsolated {
            let bar = SuggestionBar(
                suggested: [S.Suggestion(label: "them 1", name: "Ana Ruiz", signals: [.voice])],
                given: [S.Suggestion(label: "them 2", name: "Daniel Weber", signals: [.summary])],
                slots: ["me": 0, "them 1": 1, "them 2": 2], act: { _, _ in })
            var out: [(String, Data?)] = []
            for (look, appearance) in [("dark", NSAppearance.Name.darkAqua), ("light", .aqua)] {
                out.append(("suggestions-\(look)", shot(bar.background(Studio.canvas), appearance, height: 120)))
                let pane = MeetingSettings().environment(SessionsModel(licence: { true }))
                    .padding().frame(width: 760, height: 900, alignment: .top).background(Studio.surface)
                out.append(("settings-speakers-\(look)", shot(pane, appearance, height: 900)))
            }
            return out
        }
        for (name, png) in shots { c.expect(png != nil, true, "\(name): draws") }
        guard let previews else { return }
        for (name, png) in shots { try png?.write(to: previews.appendingPathComponent("\(name).png")) }
        print("  (written to \(previews.path))")
    }

    @MainActor
    private static func shot(_ view: some View, _ appearance: NSAppearance.Name, height: CGFloat) -> Data? {
        let host = NSHostingView(rootView: view)
        host.appearance = NSAppearance(named: appearance)
        host.frame = NSRect(x: 0, y: 0, width: 760, height: height)
        let window = NSWindow(contentRect: host.frame, styleMask: [.borderless], backing: .buffered, defer: false)
        window.appearance = host.appearance
        window.contentView = host
        host.layoutSubtreeIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.3))
        guard let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds) else { return nil }
        host.cacheDisplay(in: host.bounds, to: rep)
        return rep.representation(using: .png, properties: [:])
    }
}
