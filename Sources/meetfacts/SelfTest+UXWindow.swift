import Foundation

/// Checks for the UX round's window work. Kept in its own file so the two
/// halves of the round never edit the same lines of SelfTest.swift.
extension SelfTest {
    func uxWindow(_ c: Checks) throws {
        print("\nUX · window")
        speakerPalette(c)
        searchHighlight(c)
        purchaseLinks(c)
        noTranscriptReasons(c)
        try correctionFailures(c)
        try staleCorrections(c)
        try playerReloads(c)
        speakerChangeFailures(c)
    }

    /// The reading surface, from the Studio tokens (art direction §3), as
    /// the opaque values the speaker inks are drawn on.
    private static let surfaceLight: UInt32 = 0xF7F8F7
    private static let surfaceDark: UInt32 = 0x1D2326

    /// Every speaker pair readable in both appearances: the name on the page,
    /// and the initials on their own disc. The hashed palette it replaces had
    /// names at about 2:1 in light mode.
    private func speakerPalette(_ c: Checks) {
        func hex(_ value: UInt32) -> String { String(format: "#%06X", value) }
        c.expect(
            (Contrast.ratio(0x000000, 0xFFFFFF) * 10).rounded() / 10, 21,
            "contrast of black on white is 21:1, so the formula is WCAG's")
        for pair in SpeakerPalette.pairs + [SpeakerPalette.neutral] {
            let checks: [(String, UInt32, UInt32)] = [
                ("light name on the page", pair.inkLight, Self.surfaceLight),
                ("light initials on the disc", pair.inkLight, pair.tintLight),
                ("dark name on the page", pair.inkDark, Self.surfaceDark),
                ("dark initials on the disc", pair.inkDark, pair.tintDark),
            ]
            for (what, ink, ground) in checks {
                let ratio = Contrast.ratio(ink, ground)
                c.expect(
                    ratio >= 4.5, true,
                    "\(pair.name): \(what) is at least 4.5:1 (\(hex(ink)) on \(hex(ground)), "
                        + String(format: "%.2f", ratio) + ":1)")
            }
        }
        c.expect(
            Set(SpeakerPalette.pairs.map(\.inkLight)).count, SpeakerPalette.pairs.count,
            "six different light inks")
        c.expect(
            Set(SpeakerPalette.pairs.map(\.inkDark)).count, SpeakerPalette.pairs.count,
            "six different dark inks")

        let order = ["them 2", "me", "Ada", "them 1", "them 3", "them 4", "them 5"]
        let slots = SpeakerPalette.slots(for: order)
        c.expect(
            order.map { slots[$0] ?? -1 }, [0, 1, 2, 3, 4, 5, 0],
            "colours go by order of first appearance, and wrap after six")
        c.expect(
            Set(order.prefix(4).map { SpeakerPalette.pair(slots[$0]).inkLight }).count, 4,
            "the first four voices are four different colours (the hash gave three of four brown)")
        c.expect(
            SpeakerPalette.slots(for: ["me", "Andre", "them 2"])["Andre"],
            SpeakerPalette.slots(for: ["me", "them 1", "them 2"])["them 1"],
            "naming a voice does not change its colour")
        c.expect(
            SpeakerPalette.slots(for: ["me", "me", "them 1"]),
            ["me": 0, "them 1": 1],
            "a speaker seen twice keeps the first slot")
        c.expect(SpeakerPalette.pair(nil), SpeakerPalette.neutral, "no session, no identity colour")
    }

    private func searchHighlight(_ c: Checks) {
        let light = Contrast.ratio(0x1C2427, SearchHighlight.light)
        let dark = Contrast.ratio(0xF4F6F5, SearchHighlight.dark)
        c.expect(light >= 4.5, true, "search highlight, light: text at " + String(format: "%.2f", light) + ":1")
        c.expect(dark >= 4.5, true, "search highlight, dark: text at " + String(format: "%.2f", dark) + ":1")
    }

    private func purchaseLinks(_ c: Checks) {
        let pro = "https://buy.polar.sh/polar_cl_w2YPPOxi0BtRwjFWA8bEOkjhY2l1d0EevTmWC1dWGT8"
        let bundle = "https://buy.polar.sh/polar_cl_RSwLYMVnvF0ECCj4mCmNPny3xAdC1yITpM36c2bi32y"
        c.expect(Purchase.pro, pro, "the Pro checkout is the one the owner gave")
        c.expect(Purchase.bundle, bundle, "and so is the HoldFn bundle")
        let cases: [([String], Bool, String)] = [
            (["de-DE"], true, "German first"),
            (["de"], true, "German with no region"),
            (["de-AT", "en-GB"], true, "Austrian German first"),
            (["de-CH"], true, "Swiss German first"),
            (["en-US", "de-DE"], false, "German only second"),
            (["fr-FR"], false, "French"),
            ([], false, "no preference at all"),
        ]
        for (languages, german, what) in cases {
            c.expect(
                Purchase.url(Purchase.pro, languages: languages).absoluteString,
                german ? pro + "?locale=de" : pro,
                "checkout locale: \(what) → \(german ? "?locale=de" : "Polar's default")")
        }
        c.expect(
            Purchase.url(Purchase.bundle, languages: ["de-DE"]).absoluteString, bundle + "?locale=de",
            "the bundle link follows the same rule")
        c.expect(ProFeature.autoSummary.isPlural, true, "“Automatic summaries are a Pro feature”")
        c.expect(ProFeature.meetingAlerts.isPlural, true, "“Meeting alerts are a Pro feature”")
        c.expect(ProFeature.calendar.isPlural, false, "“Calendar is a Pro feature”")
        c.expect(ProFeature.autoName.isPlural, false, "“Automatic naming is a Pro feature”")
    }

    private func noTranscriptReasons(_ c: Checks) {
        typealias R = SessionStore.NoTranscript
        let failed = "2026-11-04T16:21:00Z transcription failed: The operation couldn’t be completed."
        let models = "2026-11-04T16:21:00Z not transcribed: the speech model is not installed"
        let cases: [(String?, Bool, Bool, R, String)] = [
            (nil, true, false, .off, "transcription switched off"),
            (failed, true, false, .off, "off wins over an old failure"),
            (nil, false, true, .modelsMissing, "no models"),
            (failed, false, true, .modelsMissing, "no models, whatever the log says"),
            (models, false, true, .modelsMissing, "the models line, models still missing"),
            (models, true, true, .waiting, "the models line, models installed since: queued again"),
            (failed, true, true, .failed, "the last run failed"),
            (nil, true, true, .waiting, "nothing logged yet"),
            ("2026-11-04T16:21:00Z diarization failed (continuing with plain labels): x", true, true,
             .waiting, "a diarization note is not a failed transcription"),
        ]
        for (tail, ready, enabled, expected, what) in cases {
            c.expect(
                R.reason(logTail: tail, modelsReady: ready, transcriptionEnabled: enabled), expected,
                "no transcript: \(what) → \(expected)")
        }
    }

    private func correctionFailures(_ c: Checks) throws {
        let dir = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("meetfacts-uxwindow-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        try Transcript(
            engine: "test", model: "test", created_at: "now",
            segments: [.init(speaker: "me", start_ms: 0, end_ms: 1000, text: "Hallo.")]
        ).write(to: dir)

        // A paragraph that no longer lines up with the file: it used to
        // return quietly, which the window showed as the edit undoing itself.
        let stale = TranscriptBlock(id: 3, speaker: "me", startMs: 0, lines: ["x"], segments: 4..<6)
        var thrown: Error?
        do { try SessionStore.correct(stale, to: "Hello.", in: dir) } catch { thrown = error }
        var changed = false
        if case SessionStore.CorrectionError.transcriptChanged? = thrown { changed = true }
        c.expect(changed, true, "a correction against a changed transcript throws")
        c.expect(
            SessionStore.correctionFailure(SessionStore.CorrectionError.transcriptChanged)
                .contains("changed while you were editing"), true,
            "and says the transcript changed")
        let generic = SessionStore.correctionFailure(CocoaError(.fileWriteNoPermission))
        c.expect(
            generic.contains("could not be saved") && generic.contains("still here"), true,
            "a failed write says it was not saved and that the text is kept")

        let block = SessionStore.blocks(from: try Transcript.read(from: dir).segments)[0]
        try SessionStore.correct(block, to: "Hello.", in: dir)
        c.expect(try Transcript.read(from: dir).segments.map(\.text), ["Hello."], "a good correction still saves")
    }

    /// An editor opened on one paragraph, then the transcript changed under
    /// it. Paragraph ids are list positions and a merge renumbers them, so
    /// the save must go by what was being edited — or not happen at all.
    ///
    /// No speakers.json in the fixture, so the merges never reach the real
    /// voice registry.
    private func staleCorrections(_ c: Checks) throws {
        let dir = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("meetfacts-uxwindow-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        func reset() throws {
            try Transcript(
                engine: "test", model: "test", created_at: "now",
                segments: [
                    .init(speaker: "me", start_ms: 0, end_ms: 1000, text: "A"),
                    .init(speaker: "them 1", start_ms: 1000, end_ms: 2000, text: "B"),
                    .init(speaker: "them 2", start_ms: 2000, end_ms: 3000, text: "C"),
                    .init(speaker: "me", start_ms: 3000, end_ms: 4000, text: "D"),
                ]
            ).write(to: dir)
        }
        func blocks() throws -> [TranscriptBlock] {
            SessionStore.blocks(from: try Transcript.read(from: dir).segments)
        }
        func refused(_ body: () throws -> Void) -> Bool {
            do { try body() } catch SessionStore.CorrectionError.transcriptChanged { return true } catch {}
            return false
        }

        // Editing "them 2", which is then merged into "me": the paragraph
        // being corrected now belongs to someone else.
        try reset()
        let them2 = try blocks()[2]
        try SpeakerNaming.merge("them 2", into: "me", in: dir)
        c.expect(
            refused { try SessionStore.correct(them2, to: "C, corrected", in: dir) }, true,
            "edit opened → its speaker merged → save refuses")
        c.expect(
            try Transcript.read(from: dir).segments.map(\.text), ["A", "B", "C", "D"],
            "and nothing in the file changed")

        // Editing "me"'s last paragraph while "them 1" is merged into "me":
        // the list renumbers (D was block 3, is now block 2), but the words
        // under the editor are where they were, so the save lands on D.
        try reset()
        let d = try blocks()[3]
        try SpeakerNaming.merge("them 1", into: "me", in: dir)
        c.expect(try blocks().map(\.id), [0, 1, 2], "the merge renumbers the paragraphs")
        c.expect(try blocks()[3 - 1].text, "D", "D is now the third paragraph, not the fourth")
        try SessionStore.correct(d, to: "D, corrected", in: dir)
        c.expect(
            try Transcript.read(from: dir).segments.map(\.text), ["A", "B", "C", "D, corrected"],
            "a save after the renumbering corrects D and no other paragraph")

        // The same place, different words: corrected meanwhile elsewhere.
        try reset()
        let c2 = try blocks()[2]
        try SessionStore.correct(c2, to: "C!", in: dir)
        c.expect(
            refused { try SessionStore.correct(c2, to: "C?", in: dir) }, true,
            "a second save over words that have since changed refuses")

        try Data("2026-11-06T10:00:00Z first\n2026-11-06T10:05:00Z transcription failed: x\n".utf8)
            .write(to: dir.appendingPathComponent("transcribe.log"))
        c.expect(
            SessionStore.NoTranscript.logTail(in: dir), "2026-11-06T10:05:00Z transcription failed: x",
            "the log tail is the last line, which a retry that fails again changes")
    }

    /// The player reopens a folder only when its tracks are not the files it
    /// has open: a session selected while still recording gets new ones.
    private func playerReloads(_ c: Checks) throws {
        let dir = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("meetfacts-uxwindow-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let mic = dir.appendingPathComponent("mic.caf")
        try Data(count: 100).write(to: mic)
        let first = SessionPlayer.stamp(of: dir)
        c.expect(SessionPlayer.stamp(of: dir), first, "the same files stamp the same")
        try Data(count: 400).write(to: mic)
        try FileManager.default.setAttributes(
            [.modificationDate: Date().addingTimeInterval(60)], ofItemAtPath: mic.path)
        c.expect(SessionPlayer.stamp(of: dir) != first, true, "a rewritten track stamps differently")
        c.expect(SessionPlayer.stamp(of: dir)[1].size, nil, "a missing track is part of the stamp")
    }

    private func speakerChangeFailures(_ c: Checks) {
        let gone = SessionStore.speakerChangeFailure(
            SpeakerNaming.NamingError.unknownLabel(wanted: "them 2", known: ["me"]),
            speaker: "them 2", merging: false)
        c.expect(gone.contains("“them 2” is no longer in this transcript"), true, "an unknown label, as a sentence")
        c.expect(gone.contains("session has:"), false, "not the CLI's debug text")
        let rename = SessionStore.speakerChangeFailure(
            CocoaError(.fileWriteNoPermission), speaker: "them 2", merging: false)
        let merge = SessionStore.speakerChangeFailure(
            CocoaError(.fileWriteNoPermission), speaker: "them 2", merging: true)
        c.expect(rename.hasPrefix("The name could not be saved"), true, "a failed rename says so")
        c.expect(merge.hasPrefix("These speakers could not be merged"), true, "a failed merge says so")
        c.expect(
            rename.contains("Error Domain") || merge.contains("Error Domain"), false,
            "neither shows the raw error")
    }
}
