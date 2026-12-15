import AVFoundation
import AppKit
import SwiftUI

/// Files made into sessions, and transcripts made into files: what an
/// import leaves on disk, and the exact text of every export format.
/// The system's audio framework, no models.
enum ImportExportChecks {
    // MARK: - Export

    static func export(_ c: Checks) throws {
        print("\nTranscript export")
        let source = sample()

        let srt = TranscriptExport.render(source, as: .srt)
        c.expect(
            srt,
            """
            1
            00:00:01,000 --> 00:00:02,400
            Me: Hello there.

            2
            00:00:03,000 --> 00:00:04,780
            Anna: We ship on Friday,
            if the build is green.

            3
            00:00:05,100 --> 00:00:06,000
            Ben: Corrected words here.

            """,
            "SRT: real word times, a name at each change of speaker, a two-line cue balanced")

        let vtt = TranscriptExport.render(source, as: .vtt)
        c.expect(
            vtt.hasPrefix("WEBVTT\n\n00:00:01.000 --> 00:00:02.400\n<v Me>Hello there.\n"), true,
            "WebVTT: header, dotted times, the speaker as a voice")
        var plain = TranscriptExport.Options()
        plain.speakers = false
        c.expect(
            TranscriptExport.render(source, as: .vtt, options: plain).contains("<v "), false,
            "WebVTT: no voices when speaker names are off")
        c.expect(TranscriptExport.escapeVTT("a < b & c"), "a &lt; b &amp; c", "WebVTT: text escaped")

        let text = TranscriptExport.render(source, as: .text)
        c.expect(
            text.components(separatedBy: "\n").dropFirst(3).joined(separator: "\n"),
            """
            [00:00:01] Me: Hello there.

            [00:00:03] Anna: We ship on Friday, if the build is green.

            [00:00:05] Ben: Corrected words here.

            """,
            "text: a paragraph per turn, timestamp and name before it")
        c.expect(text.hasPrefix("Planning\n"), true, "text: titled")
        var bare = TranscriptExport.Options()
        bare.speakers = false
        bare.timestamps = false
        bare.header = false
        c.expect(
            TranscriptExport.render(source, as: .text, options: bare),
            "Hello there.\n\nWe ship on Friday, if the build is green.\n\nCorrected words here.\n",
            "text: every option off is the words alone")

        let markdown = TranscriptExport.render(source, as: .markdown)
        c.expect(markdown.hasPrefix("# Planning\n\n*"), true, "Markdown: title, then the summary line")
        c.expect(markdown.contains("**Anna** · `00:00:03`  \nWe ship on Friday"), true, "Markdown: name and time over each paragraph")

        let json = TranscriptExport.render(source, as: .json)
        let parsed = (try? JSONSerialization.jsonObject(with: Data(json.utf8))) as? [String: Any]
        let segments = parsed?["segments"] as? [[String: Any]] ?? []
        c.expect(segments.count, 3, "JSON: every spoken segment")
        c.expect(segments.map { $0["word_timing"] as? String ?? "" }, ["exact", "exact", "estimated"],
                 "JSON: says which times are the audio's and which are spread")
        c.expect(((segments.first?["words"] as? [[String: Any]])?.first?["start_ms"] as? Int), 1_000,
                 "JSON: words carry their own times")
        c.expect(parsed?["speakers"] as? [String] ?? [], ["Me", "Anna", "Ben"], "JSON: speakers in order of speaking")

        var imported = source
        imported.imported = true
        imported.transcript.segments[0].speaker = "them"
        imported.transcript.segments[2].speaker = "them 2"
        c.expect(TranscriptExport.speakers(of: imported.transcript, imported: true), ["Speaker 1", "Anna", "Speaker 2"],
                 "an imported file's unnamed voices are Speaker 1, 2…, not Them")
        c.expect(TranscriptExport.speaker("them 2", mic: nil), "Them 2", "…and a meeting's stay Them")

        wrapping(c)
        cueRules(c)
        try wordFile(c)
        try batch(c)
    }

    /// A meeting of three: "me", Anna named, and a paragraph of Ben's
    /// corrected after transcription, so its words no longer match.
    static func sample() -> TranscriptExport.Source {
        func seg(_ speaker: String, _ start: Int, _ end: Int, _ text: String) -> Transcript.Segment {
            Transcript.Segment(speaker: speaker, start_ms: start, end_ms: end, text: text)
        }
        let transcript = Transcript(
            engine: "parakeet", model: "test", created_at: "2026-12-15T10:00:00Z",
            segments: [
                seg("me", 1_000, 2_400, "Hello there."),
                seg("Anna", 3_000, 5_000, "We ship on Friday, if the build is green."),
                seg("them 2", 5_100, 6_000, "Corrected words here."),
            ])
        let words = WordTimings(entries: [
            .init(startMs: 1_000, endMs: 2_400, words: [
                .init(text: "Hello", startMs: 1_000, endMs: 1_500), .init(text: "there.", startMs: 1_600, endMs: 2_400),
            ]),
            .init(startMs: 3_000, endMs: 5_000, words: "We ship on Friday, if the build is green."
                .split(separator: " ").enumerated().map { i, w in
                    .init(text: String(w), startMs: 3_000 + i * 200, endMs: 3_000 + i * 200 + 180)
                }),
            // What Ben's paragraph said before it was corrected.
            .init(startMs: 5_100, endMs: 6_000, words: [.init(text: "Wrong", startMs: 5_100, endMs: 6_000)]),
        ])
        var transcriptWithBen = transcript
        transcriptWithBen.segments[2].speaker = "Ben"
        return TranscriptExport.Source(
            title: "Planning", date: Date(timeIntervalSince1970: 1_765_792_800), duration: 6,
            transcript: transcriptWithBen, words: words)
    }

    private static func wrapping(_ c: Checks) {
        let words = "We ship on Friday, if the build is green.".split(separator: " ").map(String.init)
        c.expect(TranscriptExport.wrap(words, length: 42, lines: 2), ["We ship on Friday, if the build is green."],
                 "wrap: what fits on one line stays on one")
        c.expect(TranscriptExport.wrap(words, length: 24, lines: 2), ["We ship on Friday, if", "the build is green."],
                 "wrap: two lines, as even as the words allow")
        c.expect(TranscriptExport.wrap(words, length: 24, lines: 1), nil, "wrap: one line asked, and it doesn't fit")
        c.expect(TranscriptExport.wrap(["Donaudampfschifffahrtsgesellschaft"], length: 24, lines: 2),
                 ["Donaudampfschifffahrtsgesellschaft"], "wrap: a word longer than a line stands alone")
    }

    /// Long speech is cut into cues that fit, end at sentences where they
    /// can, and never hold two speakers.
    private static func cueRules(_ c: Checks) {
        let sentence = "This is a fairly long sentence that keeps going and going. Then another one starts here."
        let texts = sentence.split(separator: " ").map(String.init)
        let words = texts.enumerated().map { i, w in
            WordTimings.Word(text: w, startMs: i * 300, endMs: i * 300 + 250)
        }
        let transcript = Transcript(
            engine: "parakeet", model: "test", created_at: "",
            segments: [
                Transcript.Segment(speaker: "Anna", start_ms: 0, end_ms: words.last!.endMs, text: sentence),
                Transcript.Segment(speaker: "Ben", start_ms: words.last!.endMs + 100, end_ms: words.last!.endMs + 900, text: "Yes."),
            ])
        let source = TranscriptExport.Source(
            title: "t", transcript: transcript,
            words: WordTimings(entries: [.init(startMs: 0, endMs: words.last!.endMs, words: words)]))
        var options = TranscriptExport.Options()
        options.lineLength = 32
        let cues = TranscriptExport.cues(source, options: options, labelled: false)
        c.expect(cues.allSatisfy { $0.lines.count <= 2 && $0.lines.allSatisfy { $0.count <= 32 } }, true,
                 "cues: every line within its length, two lines at most")
        c.expect(cues.allSatisfy { $0.endMs - $0.startMs <= 7_000 }, true, "cues: none up longer than allowed")
        c.expect(cues.contains { $0.lines.joined(separator: " ").hasSuffix("going.") }, true,
                 "cues: one ends where the sentence does")
        c.expect(cues.last?.lines, ["Yes."], "cues: the next speaker starts a cue of their own")
        c.expect(zip(cues, cues.dropFirst()).allSatisfy { $0.endMs <= $1.startMs }, true, "cues: none overlaps the next")

        let short = TranscriptExport.settled([
            .init(startMs: 0, endMs: 100, lines: ["Hi."], speaker: "a"),
            .init(startMs: 500, endMs: 900, lines: ["Yo."], speaker: "b"),
        ])
        c.expect(short.map(\.endMs), [499, 1_300], "cues: a short one stays up longer, up to the next")
    }

    private static func wordFile(_ c: Checks) throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("meetfacts-words-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let words = sample().words
        try words.write(to: dir)
        c.expect(WordTimings.read(from: dir), words, "words.json: read back as written")
        c.expect(WordTimings.read(from: dir).words(start: 5_100, end: 6_000, text: "Corrected words here.") == nil, true,
                 "words.json: a corrected paragraph's old words are not used")
        c.expect(WordTimings.read(from: dir).words(start: 1_000, end: 2_400, text: "Hello  there.")?.count, 2,
                 "words.json: spacing does not stop a match")
        try WordTimings().write(to: dir)
        c.expect(FileManager.default.fileExists(atPath: dir.appendingPathComponent(WordTimings.fileName).path), false,
                 "words.json: none written, and an old one removed, when there are no timings")
        try Data("{not json".utf8).write(to: dir.appendingPathComponent(WordTimings.fileName))
        c.expect(WordTimings.read(from: dir).isEmpty, true, "words.json: an unreadable file is no timings, not an error")
    }

    /// Several sessions, several formats, one folder.
    private static func batch(_ c: Checks) throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("meetfacts-export-\(UUID().uuidString)")
        defer { try? fm.removeItem(at: root) }
        let out = root.appendingPathComponent("out")
        try fm.createDirectory(at: out, withIntermediateDirectories: true)
        var sessions: [Session] = []
        for (folder, name) in [("2026.12.15-1000", "Planning: Q1"), ("2026.12.15-1100", "Planning: Q1"), ("2026.12.15-1200", "")] {
            let dir = root.appendingPathComponent(folder)
            try fm.createDirectory(at: dir, withIntermediateDirectories: true)
            if !name.isEmpty {
                try sample().transcript.write(to: dir)
                try Data(name.utf8).write(to: SessionStore.nameURL(in: dir))
            }
            sessions.append(SessionStore.load(dir: dir))
        }
        let result = TranscriptExport.export(sessions, formats: [.text, .srt], options: .init(), to: out)
        c.expect(result.written.map(\.lastPathComponent).sorted(),
                 ["Planning- Q1 2.srt", "Planning- Q1 2.txt", "Planning- Q1.srt", "Planning- Q1.txt"],
                 "batch: each format for each session, named after it, never over another")
        c.expect(result.skipped.count, 1, "batch: a session with no transcript is reported, not written")
    }

    // MARK: - Import

    static func importing(_ c: Checks) throws {
        print("\nImporting audio and video")
        let fm = FileManager.default
        let base = fm.temporaryDirectory.appendingPathComponent("meetfacts-import-\(UUID().uuidString)")
        let root = base.appendingPathComponent("Recordings")
        let files = base.appendingPathComponent("files")
        try fm.createDirectory(at: files, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: base) }

        // A stereo 44.1 kHz WAV, named as a phone names a recording.
        let wav = files.appendingPathComponent("Interview 2026-10-26 at 13.16.42.wav")
        try tone(to: wav, seconds: 3, rate: 44_100, channels: 2, settings: [AVFormatIDKey: kAudioFormatLinearPCM])
        let now = Date(timeIntervalSince1970: 1_765_800_000)
        let imported = try runBlocking { try await MediaImport.makeSession(from: wav, in: root, now: now) }
        let dir = imported.dir
        c.expect(imported.title, "Interview 2026-10-26 at 13.16.42", "import: titled after the file")
        c.expect(fm.fileExists(atPath: wav.path), true, "import: the original stays where it was")
        let meta = (try? JSONSerialization.jsonObject(with: Data(contentsOf: dir.appendingPathComponent("meta.json")))) as? [String: Any]
        c.expect(meta?["files"] as? [String: String], ["system": "system.caf"], "import: one track, the one told apart by speaker")
        c.expect(meta?["duration_seconds"] as? Int, 3, "import: its length")
        c.expect((meta?[MediaImport.metaKey] as? [String: Any])?["file"] as? String, wav.lastPathComponent,
                 "import: where it came from")
        c.expect((try? SessionMeta.read(from: dir))?.tracks.map(\.speaker), ["them"], "import: the queue reads it as a session")
        let session = SessionStore.load(dir: dir)
        c.expect(session.title, imported.title, "import: the library calls it by that name")
        var parts = DateComponents()
        (parts.year, parts.month, parts.day, parts.hour, parts.minute, parts.second) = (2026, 10, 26, 13, 16, 42)
        c.expect(session.started, Calendar(identifier: .gregorian).date(from: parts), "import: dated when it was recorded")
        let track = try AVAudioFile(forReading: dir.appendingPathComponent("system.caf"))
        c.expect(track.fileFormat.streamDescription.pointee.mFormatID, kAudioFormatMPEG4AAC, "import: the track is AAC")
        c.expect(track.fileFormat.channelCount, 1, "import: mixed to one channel")
        c.expect(track.fileFormat.sampleRate, MediaImport.trackRate, "import: at 48 kHz")
        c.expect(abs(Double(track.length) / track.fileFormat.sampleRate - 3) < 0.1, true, "import: none of it lost")
        let age = AudioCleanup.sessionAge(dir, now: now.addingTimeInterval(60))
        c.expect(age.map { Int($0) }, 60, "import: audio cleanup counts its age from the import, not the recording")

        // Audio inside an MPEG-4 file, as a video's is: the reader's path.
        let mp4 = files.appendingPathComponent("Screen Recording.mp4")
        try tone(to: mp4, seconds: 2, rate: 48_000, channels: 1, settings: [AVFormatIDKey: kAudioFormatMPEG4AAC])
        let video = try runBlocking { try await MediaImport.makeSession(from: mp4, in: root, now: now) }
        c.expect(video.dir.lastPathComponent, dir.lastPathComponent + "-2", "import: a second in the same minute gets a folder of its own")
        c.expect(SessionStore.load(dir: video.dir).duration, 2, "import: MPEG-4 audio read")

        // Not audio at all, and audio that isn't.
        let note = files.appendingPathComponent("notes.txt")
        try Data("hello".utf8).write(to: note)
        let broken = files.appendingPathComponent("broken.mp3")
        try Data(repeating: 0, count: 2_048).write(to: broken)
        for (file, label) in [(note, "a text file"), (broken, "an MP3 that holds no audio")] {
            let failed = (try? runBlocking { try await MediaImport.makeSession(from: file, in: root, now: now) }) == nil
            c.expect(failed, true, "import: \(label) is refused")
        }
        let folders = (try? fm.contentsOfDirectory(atPath: root.path))?.sorted() ?? []
        c.expect(folders, [dir.lastPathComponent, video.dir.lastPathComponent],
                 "import: a refused file leaves nothing in the recordings folder")
        c.expect(MediaImport.accepts(URL(fileURLWithPath: "/a/B.MOV")), true, "import: extensions in any case")
        c.expect(MediaImport.accepts(URL(fileURLWithPath: "/a/b.mkv")), false, "import: what AVFoundation can't read is not offered")
    }

    /// A 440 Hz tone, written with `settings` (format) at `rate` and `channels`.
    static func tone(to url: URL, seconds: Double, rate: Double, channels: AVAudioChannelCount, settings: [String: Any]) throws {
        var all = settings
        all[AVSampleRateKey] = rate
        all[AVNumberOfChannelsKey] = channels
        let file = try AVAudioFile(forWriting: url, settings: all, commonFormat: .pcmFormatFloat32, interleaved: false)
        let frames = AVAudioFrameCount(seconds * rate)
        guard let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: frames) else { return }
        buffer.frameLength = frames
        for ch in 0..<Int(channels) {
            let data = buffer.floatChannelData![ch]
            for i in 0..<Int(frames) { data[i] = 0.3 * sin(2 * .pi * 440 * Float(i) / Float(rate)) }
        }
        try file.write(from: buffer)
    }
}

/// Stills of the export options and the window's drop hint, for a person to
/// look at: written only with MEETFACTS_PREVIEW_DIR set, light and dark.
/// Drawn through a window offscreen, since the checkboxes and steppers are
/// AppKit's and an ImageRenderer leaves them out.
enum ImportExportPreviews {
    static func render(_ c: Checks) throws {
        print("\nImport and export previews")
        guard let dir = ProcessInfo.processInfo.environment["MEETFACTS_PREVIEW_DIR"] else {
            print("  (skipped: set MEETFACTS_PREVIEW_DIR to write them)")
            return
        }
        let out = URL(fileURLWithPath: (dir as NSString).expandingTildeInPath, isDirectory: true)
        try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
        let pngs: [(String, Data?)] = MainActor.assumeIsolated {
            let defaults = SelfTest.scratchDefaults()
            var shots: [(String, Data?)] = []
            for (look, name) in [("light", NSAppearance.Name.aqua), ("dark", .darkAqua)] {
                let one = ExportChoice(multiple: false, defaults: defaults)
                one.format = .srt
                let many = ExportChoice(multiple: true, defaults: defaults)
                many.formats = [.text, .srt, .json]
                shots.append(("export-one-\(look)", snapshot(ExportOptionsView(choice: one), name)))
                shots.append(("export-several-\(look)", snapshot(ExportOptionsView(choice: many), name)))
                let hint = ZStack {
                    Color(nsColor: .windowBackgroundColor)
                    ImportDropHint()
                }
                .frame(width: 760, height: 460)
                shots.append(("window-drop-\(look)", snapshot(hint, name)))
            }
            return shots
        }
        for (name, png) in pngs {
            c.expect(png != nil, true, "\(name): draws")
            try png?.write(to: out.appendingPathComponent("\(name).png"))
        }
        print("  (written to \(out.path))")
    }

    @MainActor
    static func snapshot<V: View>(_ view: V, _ appearance: NSAppearance.Name) -> Data? {
        // cacheDisplay leaves the window's background out, so paint one.
        let host = NSHostingView(rootView: view.background(Color(nsColor: .windowBackgroundColor)))
        host.appearance = NSAppearance(named: appearance)
        let size = host.fittingSize
        let window = NSWindow(
            contentRect: NSRect(origin: .zero, size: size), styleMask: [.borderless], backing: .buffered, defer: false)
        window.appearance = NSAppearance(named: appearance)
        window.backgroundColor = .windowBackgroundColor
        window.contentView = host
        host.frame = NSRect(origin: .zero, size: size)
        host.layoutSubtreeIfNeeded()
        guard let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds) else { return nil }
        host.cacheDisplay(in: host.bounds, to: rep)
        return rep.representation(using: .png, properties: [:])
    }
}
