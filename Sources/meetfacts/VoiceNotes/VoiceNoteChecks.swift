import Foundation

/// The voice-note inbox, without models: when a dropped file counts as
/// arrived, what its transcript is called and says, where the audio ends up,
/// and what the drop overlay promises. Foundation only; the parts that need
/// the system's audio and drawing are VoiceNoteOggChecks and
/// VoiceNoteOverlayChecks.
enum VoiceNoteChecks {
    static func inbox(_ c: Checks) throws {
        print("\nVoice-note inbox")
        settling(c)
        naming(c)
        text(c)
        dropSummary(c)
        try filing(c)
    }

    /// The overlay says what the drop will do; these are its words. A drop
    /// on the icon makes sessions (`SessionImporter`), not Inbox copies.
    private static func dropSummary(_ c: Checks) {
        let one = VoiceNoteDropSummary(
            audio: ["WhatsApp Audio 2026-10-26 at 13.16.42.opus"], seconds: 192)
        c.expect(one.title, "Transcribe 1 file", "one file: counted in the title")
        c.expect(
            one.details,
            [
                "WhatsApp Audio 2026-10-26 at 13.16.42.opus",
                "3 min 12 s · stays on this Mac",
                "Speakers, summary and search in Meetfacts",
            ],
            "…named, timed, and where it goes")

        let mixed = VoiceNoteDropSummary(
            audio: ["a.m4a", "b.mov"], promised: 1, skipped: 2, seconds: nil)
        c.expect(mixed.title, "Transcribe 3 files", "promised files count too")
        c.expect(
            mixed.details,
            [
                "Stays on this Mac",
                "Speakers, summary and search in Meetfacts",
                "2 files skipped — not audio or video",
            ],
            "several: no single name, no length when one is unknown, skips said")

        let none = VoiceNoteDropSummary(skipped: 1)
        c.expect(none.title, "Nothing to transcribe", "nothing accepted: said plainly")
        c.expect(none.details, ["Drop audio or video files"], "…with what would be")

        c.expect(VoiceNoteDropSummary.duration(0.4), "1 s", "under a second rounds up to one")
        c.expect(VoiceNoteDropSummary.duration(42), "42 s", "seconds")
        c.expect(VoiceNoteDropSummary.duration(180), "3 min", "whole minutes")
        c.expect(VoiceNoteDropSummary.duration(3_870), "1 h 4 min", "hours")
        c.expect(VoiceNoteDropSummary.added(1).title, "Added to Meetfacts", "after the drop: one")
        c.expect(
            VoiceNoteDropSummary.added(1).details.first, "Your original stays where it was",
            "…and the original was read, not moved")
        c.expect(VoiceNoteDropSummary.added(3).title, "3 added to Meetfacts", "after the drop: several")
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

        // Done and moved out, and another file by the same name dropped
        // before the next look: it never seemed to leave.
        var reused = VoiceNoteInboxTracker()
        let first = Seen(size: 200, modified: t1, file: 1)
        let second = Seen(size: 200, modified: t1, file: 2)
        _ = reused.settled(["a.opus": first])
        c.expect(reused.settled(["a.opus": first]), ["a.opus"], "the first file, handed on")
        c.expect(reused.settled(["a.opus": second]), [], "another file under the name: first sighting")
        c.expect(reused.settled(["a.opus": second]), ["a.opus"], "…and handed on once it settles")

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
    static let tone = Data(base64Encoded: """
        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
        """, options: .ignoreUnknownCharacters)!
}
