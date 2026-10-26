import Foundation

/// The voice-note inbox, without audio hardware or models: when a dropped
/// file counts as arrived, what its transcript is called and says, where the
/// audio ends up, and how the Ogg container of a WhatsApp note is taken apart.
/// The decoding itself needs the system's Opus decoder and is checked in
/// VoiceNoteDecodeChecks.
enum VoiceNoteChecks {
    static func inbox(_ c: Checks) throws {
        print("\nVoice-note inbox")
        settling(c)
        naming(c)
        text(c)
        try filing(c)
    }

    static func ogg(_ c: Checks) throws {
        print("\nOgg Opus demuxing")
        for (fixture, packets, frames) in [(tone20ms, 51, 960), (tone60ms, 17, 2880)] {
            let stream = try OggOpus.parse(fixture)
            c.expect(stream.channels, 1, "mono (\(frames / 48) ms packets)")
            c.expect(stream.preSkip, 312, "pre-skip read from OpusHead (\(frames / 48) ms)")
            c.expect(stream.packets.count, packets, "audio packets, header and tags left out (\(frames / 48) ms)")
            c.expect(stream.playableFrames, 48_000, "one second at 48 kHz, end granule less pre-skip (\(frames / 48) ms)")
            c.expect(
                Set(stream.packets.compactMap(OggOpus.samplesPerPacket)), [frames],
                "TOC byte gives \(frames) samples per packet")
        }

        let cut = try OggOpus.parse(tone20ms.prefix(1_500))
        c.expect(cut.packets.count < 51 && !cut.packets.isEmpty, true, "a file cut off mid-page keeps the packets before the cut")
        c.expect(cut.playableFrames, nil, "…and does not trust an end position for packets it does not have")

        var notOpus = tone20ms
        if let range = notOpus.range(of: Data("OpusHead".utf8)) {
            notOpus.replaceSubrange(range, with: Data("OpusHeax".utf8))
        }
        c.expect(parseError(notOpus), .notOpus, "Ogg that is not Opus is refused")
        c.expect(parseError(Data("RIFF\0\0\0\0WAVE".utf8)), .notOgg, "a WAV is not taken for Ogg")
        c.expect(OggOpus.isOgg(tone20ms), true, "the Ogg magic is recognised")

        // Code-3 packets carry their frame count in the second byte.
        c.expect(OggOpus.samplesPerPacket(Data([0xFB, 0x03])), 2_880, "code 3: three 20 ms CELT frames")
        c.expect(OggOpus.samplesPerPacket(Data([0xFB])), nil, "code 3 without its count byte says nothing")
        c.expect(OggOpus.samplesPerPacket(Data([0x08])), 960, "SILK 20 ms, one frame")
        c.expect(OggOpus.samplesPerPacket(Data([0x0D])), 1_920, "SILK 40 ms… as two 20 ms frames (code 1)")
    }

    private static func parseError(_ data: Data) -> OggOpus.ParseError? {
        do {
            _ = try OggOpus.parse(data)
            return nil
        } catch {
            return error as? OggOpus.ParseError
        }
    }

    /// A file is handed on once it has stopped changing, and only once.
    private static func settling(_ c: Checks) {
        var tracker = VoiceNoteInboxTracker()
        let t0 = Date(timeIntervalSince1970: 1_000)
        let t1 = Date(timeIntervalSince1970: 1_002)
        typealias Seen = VoiceNoteInboxTracker.Seen

        c.expect(tracker.settled(["a.opus": Seen(size: 100, modified: t0)]), [], "first sighting: not yet")
        c.expect(tracker.settled(["a.opus": Seen(size: 200, modified: t1)]), [], "still growing: not yet")
        c.expect(tracker.settled(["a.opus": Seen(size: 200, modified: t1)]), ["a.opus"], "unchanged twice: ready")
        c.expect(tracker.settled(["a.opus": Seen(size: 200, modified: t1)]), [], "handed on once, not every look")
        c.expect(tracker.settled([:]), [], "gone from the Inbox")
        c.expect(tracker.settled(["a.opus": Seen(size: 200, modified: t1)]), [], "same name back: first sighting again")
        c.expect(tracker.settled(["a.opus": Seen(size: 200, modified: t1)]), ["a.opus"], "…and ready after it settles")

        var several = VoiceNoteInboxTracker()
        let drop = [
            "Voice note 2.m4a": Seen(size: 5, modified: t0),
            "voice note 1.opus": Seen(size: 5, modified: t0),
            "empty.wav": Seen(size: 0, modified: t0),
        ]
        _ = several.settled(drop)
        c.expect(several.settled(drop), ["Voice note 2.m4a", "voice note 1.opus"], "several at once, in name order; an empty file waits")
    }

    private static func naming(_ c: Checks) {
        func stamp(_ name: String) -> String {
            guard let found = VoiceNotes.timestamp(inName: name) else { return "nil" }
            let format = DateFormatter()
            format.locale = Locale(identifier: "en_US_POSIX")
            format.dateFormat = found.hasTime ? "yyyy-MM-dd HH:mm:ss" : "yyyy-MM-dd"
            return format.string(from: found.date)
        }
        c.expect(stamp("WhatsApp Audio 2026-10-26 at 13.16.42.opus"), "2026-10-26 13:16:42", "“2026-10-26 at 13.16.42”")
        c.expect(stamp("WhatsApp Ptt 2026-10-26 at 09.05.01.ogg"), "2026-10-26 09:05:01", "same form, other prefix")
        c.expect(stamp("PTT-20261026-WA0003.opus"), "2026-10-26", "date-only PTT-YYYYMMDD-WAnnnn")
        c.expect(stamp("AUD-20261026-WA0001.opus"), "2026-10-26", "date-only AUD-YYYYMMDD-WAnnnn")
        c.expect(stamp("rec_20261026_131642.m4a"), "2026-10-26 13:16:42", "YYYYMMDD_HHMMSS")
        c.expect(stamp("Voice note from Anna.m4a"), "nil", "no date in the name")
        c.expect(stamp("2026-13-45 at 99.99.99.opus"), "nil", "an impossible date is not a date")
        c.expect(stamp("track 120261026.mp3"), "nil", "digits inside a longer number are not a date")
    }

    private static func text(_ c: Checks) {
        let segments = [
            TranscriptSegment(start: 0, end: 2.5, text: "Hallo zusammen."),
            TranscriptSegment(start: 2.8, end: 5, text: " Kurz wegen morgen. "),
            TranscriptSegment(start: 8, end: 9, text: "Und noch was."),
            TranscriptSegment(start: 9.2, end: 9.4, text: "  "),
        ]
        c.expect(
            VoiceNotes.plainText(segments),
            "Hallo zusammen. Kurz wegen morgen.\n\nUnd noch was.",
            "sentences run on; a pause of 2 s or more starts a paragraph")
        c.expect(VoiceNotes.plainText([]), "", "no segments, no text")

        let recorded = VoiceNotes.timestamp(inName: "x 2026-10-26 at 13.16.42")!
        c.expect(
            VoiceNotes.markdown("Hallo.", fileName: "x.opus", recorded: recorded),
            "# Voice note · 2026-10-26 13:16\n\nSource: `x.opus`\n\nHallo.\n",
            "Markdown carries the date as its header")
    }

    /// The real filesystem, in a scratch folder: what lands in Output and
    /// where the audio goes, for a success, a failure and an unknown type.
    private static func filing(_ c: Checks) throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("meetfacts-voice-\(UUID().uuidString)")
        defer { try? fm.removeItem(at: root) }
        let folders = VoiceNoteFolders(root: root)
        try folders.create()

        func drop(_ name: String) throws -> URL {
            let url = folders.inbox.appendingPathComponent(name)
            try Data("audio".utf8).write(to: url)
            return url
        }
        func names(_ dir: URL) -> [String] {
            ((try? fm.contentsOfDirectory(atPath: dir.path)) ?? []).filter { $0 != "failed" }.sorted()
        }
        func contents(_ url: URL) -> String {
            (try? String(contentsOf: url, encoding: .utf8)) ?? "<missing>"
        }
        func process(_ note: URL, markdown: Bool = false, fails: Bool = false) throws -> VoiceNotes.Outcome {
            try runBlocking {
                await VoiceNotes.process(note, in: VoiceNoteFolders(inboxFile: note), markdown: markdown) { _ in
                    if fails { throw CocoaError(.fileReadCorruptFile) }
                    return [TranscriptSegment(start: 0, end: 1, text: "Hallo.")]
                }
            }
        }

        let spaced = try drop("WhatsApp Audio 2026-10-26 at 13.16.42.opus")
        let first = try process(spaced)
        c.expect(names(folders.output), ["WhatsApp Audio 2026-10-26 at 13.16.42.txt"], "transcript named like the audio, spaces and all")
        c.expect(contents(folders.output.appendingPathComponent("WhatsApp Audio 2026-10-26 at 13.16.42.txt")), "Hallo.\n", "plain text")
        c.expect(names(folders.done), ["WhatsApp Audio 2026-10-26 at 13.16.42.opus"], "audio moved to Done")
        c.expect(names(folders.inbox), [], "Inbox empty again")
        if case .transcribed = first {} else { c.expect("\(first)", "transcribed", "outcome") }

        _ = try process(try drop("WhatsApp Audio 2026-10-26 at 13.16.42.opus"))
        c.expect(
            names(folders.output),
            ["WhatsApp Audio 2026-10-26 at 13.16.42 2.txt", "WhatsApp Audio 2026-10-26 at 13.16.42.txt"],
            "the same note twice does not overwrite the first transcript")
        c.expect(names(folders.done).count, 2, "…nor the first audio")

        let broken = try drop("broken.m4a")
        let failed = try process(broken, fails: true)
        c.expect(names(folders.failed), ["broken.m4a"], "a failure moves the audio to Done/failed")
        let report = contents(folders.output.appendingPathComponent("broken.error.txt"))
        c.expect(report.hasPrefix("broken.m4a was not transcribed:"), true, "…and writes <name>.error.txt")
        c.expect(report.contains("Move it back into Inbox to try again."), true, "…which says how to retry")
        if case .failed(_, let archived) = failed {
            c.expect(archived?.lastPathComponent, "broken.m4a", "outcome names where the audio went")
        } else {
            c.expect("\(failed)", "failed", "outcome")
        }

        _ = try process(try drop("notes.pdf"))
        c.expect(names(folders.failed), ["broken.m4a", "notes.pdf"], "an unsupported type is not transcribed")
        c.expect(
            contents(folders.output.appendingPathComponent("notes.error.txt")).contains(".pdf files are not transcribed"),
            true, "…and the report says why")

        _ = try process(try drop("PTT-20261026-WA0003.opus"), markdown: true)
        c.expect(
            contents(folders.output.appendingPathComponent("PTT-20261026-WA0003.md")),
            "# Voice note · 2026-10-26\n\nSource: `PTT-20261026-WA0003.opus`\n\nHallo.\n",
            "markdown: true writes .md with the date from the name")
        c.expect(names(folders.inbox), [], "nothing left behind in the Inbox")
    }

    /// One second of a 440 Hz tone, mono, 16 kb/s, 20 ms packets
    /// (`ffmpeg -f lavfi -i sine=frequency=440:duration=1:sample_rate=48000
    /// -ac 1 -c:a libopus -b:a 16k -frame_duration 20`).
    static let tone20ms = Data(base64Encoded: """
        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
        """, options: .ignoreUnknownCharacters)!

    /// The same tone in 60 ms packets (`-frame_duration 60`).
    static let tone60ms = Data(base64Encoded: """
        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
        E/yIrA==
        """, options: .ignoreUnknownCharacters)!
}
