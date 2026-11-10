import AVFoundation
import Foundation

/// Pause and Resume Recording: one session throughout, nothing captured
/// while paused, the gap left out of the tracks and marked in the transcript.
extension SelfTest {
    func pauseRecording(_ c: Checks) throws {
        print("\nPause and Resume Recording")
        pausePhases(c)
        try pauseSession(c)
        try pauseLiveMarker(c)
        pauseMarkers(c)
        try pauseTranscriptFile(c)
        try pauseSearch(c)
        try pauseAlignment(c)
        pauseWatches(c)
        pauseWords(c)
    }

    /// What Pause, Resume and Stop do in each phase.
    private func pausePhases(_ c: Checks) {
        let phases: [AppController.Phase] = [.idle, .starting, .recording, .paused, .resuming]
        c.expect(phases.map { $0.acts(pausing: true) }, [false, false, true, false, false],
                 "pause: only while recording — not idle, not during a start or a resume, and a second Pause does nothing")
        c.expect(phases.map { $0.acts(pausing: false) }, [false, false, false, true, false],
                 "resume: only while paused, and a second Resume while the devices open does nothing")
        c.expect("\(AppController.toggling(recording: true, starting: false))", "stop",
                 "stop: works while paused or resuming, which still hold a session")
        c.expect(phases.map(\.busy), [false, true, true, true, true],
                 "paused counts as recording: updates wait, Uninstall refuses, the meeting watcher stays quiet")
        c.expect(phases.map(\.watched), [false, false, true, false, false],
                 "paused or resuming: no keep-alive, one-side-missing or auto-stop watch runs")
        c.expect(phases.map { RecordingIntents.refusal(pausing: true, in: $0) },
                 ["Nothing is recording.", "Recording is still starting.", nil, "Recording is already paused.",
                  "Recording is resuming."],
                 "intents: Pause fails, saying why, wherever it would do nothing")
        c.expect(phases.map { RecordingIntents.refusal(pausing: false, in: $0) },
                 ["Nothing is recording.", "Recording is still starting.", "Recording isn’t paused.", nil,
                  "Recording is resuming."],
                 "intents: and so does Resume")
        c.expect(phases.allSatisfy { phase in
            [true, false].allSatisfy { (RecordingIntents.refusal(pausing: $0, in: phase) == nil) == phase.acts(pausing: $0) }
        }, true, "intents: they fail exactly where the menu's would do nothing")
    }

    /// A real session, never started, so no device opens: pause, a second
    /// pause, resume, a second resume, pause again and stop while paused.
    private func pauseSession(_ c: Checks) throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("meetfacts-pause-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let session = try RecordingSession(root: root, consent: nil)
        let t0 = session.startedUptime, k0 = session.startedClock, d0 = session.startedAt
        /// Resume `at` seconds in, as the app does (`AppController.resume`),
        /// with the microphone given rather than read from the settings.
        func resume(_ session: RecordingSession, at t: TimeInterval) {
            let now = session.startedUptime + t
            let gap = session.endPause(now: now, clock: session.startedClock + t, micUID: nil)
            session.reopen(afterPause: gap)
            session.resumed(now: now)
        }

        session.pause(now: t0 + 60, clock: k0 + 60, date: d0.addingTimeInterval(60))
        c.expect(session.isPaused, true, "session: paused")
        session.pause(now: t0 + 90, clock: k0 + 90, date: d0.addingTimeInterval(90))
        c.expect(session.pausedSince?.uptime, t0 + 60, "session: a second pause changes nothing")
        c.expect(session.captured(at: k0 + 200), 60, "session: the time recorded stands still while paused")
        resume(session, at: 300)
        resume(session, at: 310)
        c.expect(session.pauses, [Transcript.Pause(at_ms: 60_250, wall_seconds: 240)],
                 "session: resumed, the pause is kept where it fell, in the middle of the half second of silence after "
                    + "it, and how long it lasted; a second resume adds none")
        c.expect(session.captured(at: k0 + 330), 90, "session: and the time recorded runs on")

        // Paused again, then stopped: it ended where that pause began.
        session.pause(now: t0 + 330, clock: k0 + 330, date: d0.addingTimeInterval(330))
        c.expect(session.pausedSince?.at, 90.5,
                 "session: a later pause falls after the time recorded, the silence at the resume included, not the clock")
        session.stop()
        let meta = (try? Data(contentsOf: session.dir.appendingPathComponent("meta.json")))
            .flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }
        c.expect(meta?["duration_seconds"] as? Int, 90, "meta.json: the length recorded, no pause in it")
        c.expect(meta?["ended"] as? String, ISO8601DateFormatter().string(from: d0.addingTimeInterval(330)),
                 "meta.json: stopped while paused, it ended where the pause began")
        c.expect((meta?["pauses"] as? [[String: Int]])?.map { [$0["at_ms"], $0["wall_seconds"]] }, [[60_250, 240]],
                 "meta.json: pauses, each at_ms and wall_seconds; the one it stopped in is the end, not a pause")
        c.expect(try SessionMeta.read(from: session.dir).pauses, [Transcript.Pause(at_ms: 60_250, wall_seconds: 240)],
                 "meta.json: and read back for the transcript")

        // Killed after a pause: the pauses are kept beside the tracks as it
        // records, and a rebuilt meta.json has them, its length without them.
        let crashed = try RecordingSession(root: root, consent: nil)
        crashed.pause(
            now: crashed.startedUptime + 60, clock: crashed.startedClock + 60, date: crashed.startedAt.addingTimeInterval(60))
        resume(crashed, at: 300)
        let track = crashed.dir.appendingPathComponent("mic.caf")
        try Data(repeating: 7, count: 4096).write(to: track)
        try FileManager.default.setAttributes([.modificationDate: crashed.startedAt.addingTimeInterval(600)],
                                              ofItemAtPath: track.path)
        try FileManager.default.setAttributes([.creationDate: crashed.startedAt], ofItemAtPath: crashed.dir.path)
        TranscriptionCoordinator.recoverMeta(in: crashed.dir)
        let recovered = (try? Data(contentsOf: crashed.dir.appendingPathComponent("meta.json")))
            .flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }
        c.expect(try SessionMeta.read(from: crashed.dir).pauses, [Transcript.Pause(at_ms: 60_250, wall_seconds: 240)],
                 "crash: a rebuilt meta.json keeps the pauses, from pauses.json")
        c.expect(recovered?["duration_seconds"] as? Int, 360, "crash: and its length leaves them out")

        // Quit while a resume opens the devices: meta.json at once, without them.
        let quit = try RecordingSession(root: root, consent: nil)
        quit.pause(now: quit.startedUptime + 10, clock: quit.startedClock + 10, date: quit.startedAt.addingTimeInterval(10))
        _ = quit.endPause(now: quit.startedUptime + 40, clock: quit.startedClock + 40, micUID: nil)
        quit.writeMeta()
        c.expect(try SessionMeta.read(from: quit.dir).pauses, [Transcript.Pause(at_ms: 10_250, wall_seconds: 30)],
                 "quit while resuming: meta.json is written with the pause just ended")
        c.expect(TranscriptionCoordinator.isLive(quit.dir), true,
                 "quit while resuming: and the folder stays locked until the process goes")
        quit.stop()

        let plain = try RecordingSession(root: root, consent: nil)
        plain.stop()
        let plainMeta = (try? Data(contentsOf: plain.dir.appendingPathComponent("meta.json")))
            .flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }
        c.expect(plainMeta?["pauses"] == nil, true, "meta.json: never paused, no pauses key")
        c.expect(try SessionMeta.read(from: plain.dir).pauses, [], "meta.json: and none read back")
    }

    /// Where `flock` can't be had, a paused recording writes no track, and a
    /// scan took it for crashed after a minute: the marker it touches keeps
    /// it live, and stops doing so once it ages as a crash leaves it.
    private func pauseLiveMarker(_ c: Checks) throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("meetfacts-pause-live-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let fm = FileManager.default
        let old = Date().addingTimeInterval(-10 * TranscriptionCoordinator.liveWindow)
        let track = dir.appendingPathComponent("mic.caf"), marker = dir.appendingPathComponent(RecordingSession.liveMarker)
        try Data(repeating: 7, count: 4096).write(to: track)
        try fm.setAttributes([.modificationDate: old], ofItemAtPath: track.path)
        // Never locked, as on a volume without `flock`.
        try Data().write(to: marker)
        c.expect(TranscriptionCoordinator.isLive(dir), true, "live: paused, its tracks long unwritten, a fresh marker keeps it live")
        try fm.setAttributes([.modificationDate: old], ofItemAtPath: marker.path)
        c.expect(TranscriptionCoordinator.isLive(dir), false, "live: a marker left that old is a crash's, and recovered")

        let session = try RecordingSession(root: dir, consent: nil)
        let touched = session.dir.appendingPathComponent(RecordingSession.liveMarker)
        func age() -> TimeInterval? {
            (try? fm.attributesOfItem(atPath: touched.path)[.modificationDate] as? Date).map { -$0.timeIntervalSinceNow }
        }
        session.pause()
        try fm.setAttributes([.modificationDate: old], ofItemAtPath: touched.path)
        session.touchLive(now: session.startedUptime + RecordingSession.touchEvery - 1)
        c.expect(age().map { $0 > TranscriptionCoordinator.liveWindow }, true, "live: not touched more often than it needs")
        session.touchLive(now: session.startedUptime + RecordingSession.touchEvery + 1)
        c.expect(age().map { $0 < 5 }, true, "live: paused, the ticker keeps the marker young")
        c.expect(RecordingSession.touchEvery * 2 < TranscriptionCoordinator.liveWindow, true,
                 "live: often enough that a late tick never lets it age past the window")
        session.stop()
    }

    /// "— paused 4 min —" before the first words after it, in transcript.md
    /// and in the window's paragraphs.
    private func pauseMarkers(_ c: Checks) {
        c.expect([0, 59, 60, 89, 240, 3599, 3900, 7200].map { Transcript.Pause(at_ms: 0, wall_seconds: $0).marker },
                 ["— paused 1 s —", "— paused 59 s —", "— paused 1 min —", "— paused 1 min —", "— paused 4 min —",
                  "— paused 1 h —", "— paused 1 h 5 min —", "— paused 2 h —"],
                 "marker: seconds, minutes, hours")
        func seg(_ speaker: String, _ at: Int, _ text: String) -> Transcript.Segment {
            .init(speaker: speaker, start_ms: at, end_ms: at + 2000, text: text)
        }
        let early = Transcript.Pause(at_ms: 60_000, wall_seconds: 240)
        let late = Transcript.Pause(at_ms: 90_000, wall_seconds: 30)
        let segments = [seg("me", 0, "Before."), seg("me", 5000, "Still before."), seg("me", 61_000, "After."),
                        seg("them", 70_000, "Them after.")]
        let transcript = Transcript(engine: "t", model: "t", created_at: "", segments: segments, pauses: [early, late])
        let md = transcript.rendered(title: "Standup")
        let lines = md.split(separator: "\n").map(String.init)
        let marker = lines.firstIndex(of: "— paused 4 min —") ?? -1
        c.expect(marker > (lines.firstIndex { $0.hasSuffix("Still before.") } ?? .max)
                    && marker < (lines.firstIndex { $0.hasSuffix("After.") } ?? -1), true,
                 "transcript.md: the marker sits between the last words before the pause and the first after")
        c.expect(lines.last, "— paused 30 s —", "transcript.md: a pause nothing was said after closes it")
        c.expect(md.contains("**[1:01] me:** After."), true, "transcript.md: timestamps stay the file's, with no gap")
        let plain = Transcript(engine: "t", model: "t", created_at: "", segments: segments).rendered(title: "Standup")
        c.expect(plain.contains("paused"), false, "transcript.md: never paused, no marker")

        let blocks = SessionStore.blocks(from: segments, pauses: [early, late])
        c.expect(blocks.map(\.text), ["Before. Still before.", "After.", "Them after."],
                 "window: a pause ends a paragraph, even with the same speaker either side")
        c.expect(blocks.map(\.pausesBefore), [[], [early], []], "window: and the marker goes above the next one")
        c.expect(blocks[1].segments, 2..<3, "window: a split paragraph still corrects its own segments")
        c.expect(Array([early, late].dropFirst(blocks.map(\.pausesBefore.count).reduce(0, +))), [late],
                 "window: the pause nothing was said after is left for the end")
        c.expect(SessionStore.blocks(from: segments).map(\.text), ["Before. Still before. After.", "Them after."],
                 "window: without pauses, paragraphs merge as before")
    }

    /// transcript.json carries the pauses, so a rename or a correction,
    /// which write it again, keeps them; one from before has none.
    private func pauseTranscriptFile(_ c: Checks) throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("meetfacts-pause-json-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let pause = Transcript.Pause(at_ms: 60_000, wall_seconds: 240)
        try Transcript(
            engine: "t", model: "t", created_at: "",
            segments: [.init(speaker: "me", start_ms: 61_000, end_ms: 62_000, text: "After.")], pauses: [pause]
        ).write(to: dir)
        c.expect(try Transcript.read(from: dir).pauses, [pause], "transcript.json: the pauses round-trip")
        let md = try String(contentsOf: dir.appendingPathComponent("transcript.md"), encoding: .utf8)
        c.expect(md.contains("— paused 4 min —"), true, "transcript.md: written with the marker")
        try Data(#"{"engine":"t","model":"t","created_at":"","segments":[]}"#.utf8)
            .write(to: dir.appendingPathComponent("transcript.json"))
        c.expect(try Transcript.read(from: dir).pauses == nil, true, "transcript.json: one from before reads, with none")
    }

    /// The sidebar's count agrees with the pane, which a pause splits: a
    /// phrase across it is no hit in either.
    private func pauseSearch(_ c: Checks) throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("meetfacts-pause-search-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let segments: [Transcript.Segment] = [
            .init(speaker: "me", start_ms: 0, end_ms: 900, text: "We wrote the action"),
            .init(speaker: "me", start_ms: 1_000, end_ms: 1_800, text: "items down."),
            .init(speaker: "them 1", start_ms: 1_800, end_ms: 2_700, text: "Action items, again."),
        ]
        let pauses = [Transcript.Pause(at_ms: 950, wall_seconds: 60)]
        try Transcript(engine: "test", model: "test", created_at: "now", segments: segments, pauses: pauses).write(to: dir)
        let session = SessionStore.load(dir: dir)
        let sidebar = try runBlocking { await TranscriptSearch().hits(for: "action items", in: [session]) }
        let pane = SessionStore.blocks(from: segments, pauses: pauses).map { SessionStore.ranges(of: "action items", in: $0.text).count }
        c.expect(pane, [0, 0, 1], "search: the pane finds no phrase across a pause, which splits its paragraph")
        c.expect(sidebar[session.id], 1, "search: and the sidebar counts the same")
    }

    /// Two tracks written as the recorders write them: whole tap-sized
    /// buffers, 4800 and 512 frames, a mono microphone and a stereo system
    /// track with a synthetic 80 ms between their first buffers, and three
    /// pauses. At each resume a track is padded up to the uptime since its
    /// first buffer, moved on by the pauses less `resumeSilence`, counted
    /// against the frames it was handed (`MicRecorder.padSilence`, as
    /// `padIfPending` and `SystemAudioRecorder.open` pad). Counted against `AVAudioFile.length`,
    /// 4800-frame buffers came out 59 ms late after the first pause, and a
    /// stereo track later by 16 ms every few. The recorders' own callbacks
    /// need devices; this is their timeline with synthetic buffers.
    private func pauseAlignment(_ c: Checks) throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("meetfacts-pause-align-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let rate = 48_000.0

        // Uptimes. Capture stops a buffer or so before each pause, and comes
        // back after it at its own pace: the tap at once, the microphone
        // 300 ms later. A clap (full scale, 10 ms) in every stretch.
        let micFirst = 100.0, systemFirst = 100.08
        let pauses: [(at: TimeInterval, resumed: TimeInterval)] = [(110, 410), (420, 500), (510, 700)]
        let end = 712.0
        let clapTimes = [105.0, 412, 418.5, 503, 705, 711]
        /// What the pauses before uptime `t` took out of the tracks.
        let silence = RecordingSession.resumeSilence
        func shift(before t: TimeInterval) -> TimeInterval {
            pauses.filter { $0.resumed <= t }.reduce(0) { $0 + ($1.resumed - $1.at - silence) }
        }
        /// Where each clap belongs in the transcript's time.
        let expected = clapTimes.map { $0 - min(micFirst, systemFirst) - shift(before: $0) }

        /// One track: `frames`-frame buffers from `first` to each pause less
        /// `early`, then from each resume plus `late`, padded at each resume.
        func record(
            _ name: String, channels: AVAudioChannelCount, frames: AVAudioFrameCount, first: TimeInterval,
            early: TimeInterval, late: TimeInterval
        ) throws {
            let file = try AVAudioFile(
                forWriting: dir.appendingPathComponent(name),
                settings: [
                    AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: rate, AVNumberOfChannelsKey: channels,
                    AVLinearPCMBitDepthKey: 16, AVLinearPCMIsFloatKey: false, AVLinearPCMIsBigEndianKey: false,
                ],
                commonFormat: .pcmFormatFloat32, interleaved: false)
            let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: frames)!
            buffer.frameLength = frames
            var written: AVAudioFramePosition = 0
            let stretches = zip([first] + pauses.map { $0.resumed + late }, pauses.map { $0.at - early } + [end])
            for (from, to) in stretches {
                written += try MicRecorder.padSilence(file, to: from - first - shift(before: from), written: written)
                var n = 0
                while from + Double(n + Int(frames)) / rate <= to {
                    for i in 0..<Int(frames) {
                        let t = from + Double(n + i) / rate
                        let sample: Float = clapTimes.contains { t >= $0 && t < $0 + 0.01 } ? 1 : 0.01
                        for ch in 0..<Int(channels) { buffer.floatChannelData![ch][i] = sample }
                    }
                    try file.write(from: buffer)
                    written += AVAudioFramePosition(frames)
                    n += Int(frames)
                }
            }
        }
        /// Where each pause falls in the transcript's time.
        let marks = pauses.map { $0.at - min(micFirst, systemFirst) - shift(before: $0.at) }
        /// The claps in track `name`, in the transcript's time; its length
        /// there; and whether every channel is silent for `silence` after each pause.
        func heard(_ name: String, offset: TimeInterval) throws -> (claps: [Double], length: Double, quiet: Bool) {
            let file = try AVAudioFile(forReading: dir.appendingPathComponent(name))
            let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(file.length))!
            try file.read(into: buffer)
            var found: [Double] = [], i = 0
            while i < Int(buffer.frameLength) {
                if buffer.floatChannelData![0][i] > 0.9 {
                    found.append(Double(i) / rate + offset)
                    i += 4800
                } else {
                    i += 1
                }
            }
            let quiet = marks.allSatisfy { mark in
                let from = Int(((mark - offset) * rate).rounded())
                return (0..<Int(buffer.format.channelCount)).allSatisfy { ch in
                    // To a millisecond short: a pad's end is cut to the frame.
                    (from..<from + Int((silence - 0.001) * rate)).allSatisfy { buffer.floatChannelData![ch][$0] == 0 }
                }
            }
            return (found, Double(file.length) / rate + offset, quiet)
        }

        let offsets = (mic: micFirst - min(micFirst, systemFirst), system: systemFirst - min(micFirst, systemFirst))
        for frames: AVAudioFrameCount in [4800, 512] {
            // Closed before they are read, as a stopped recording's are.
            try record("mic-\(frames).caf", channels: 1, frames: frames, first: micFirst, early: 0.05, late: 0.3)
            try record("system-\(frames).caf", channels: 2, frames: frames, first: systemFirst, early: 0.1, late: 0)
            let mic = try heard("mic-\(frames).caf", offset: offsets.mic)
            let system = try heard("system-\(frames).caf", offset: offsets.system)
            // Within a millisecond: a clap is found to the sample, and one
            // padded against `AVAudioFile.length` was 16 ms out or more.
            func lands(_ claps: [Double]) -> Bool {
                claps.count == expected.count && zip(claps, expected).allSatisfy { abs($0 - $1) < 0.001 }
            }
            c.expect(lands(mic.claps), true,
                     "alignment, \(frames)-frame buffers: the microphone's claps land where they were made, across three pauses")
            c.expect(lands(system.claps), true,
                     "alignment, \(frames)-frame buffers: and the stereo system track's on the same instants")
            // Each holds only what was captured, up to its last whole buffer.
            let captured = end - min(micFirst, systemFirst) - shift(before: end)
            c.expect([mic.length, system.length].allSatisfy { $0 <= captured && captured - $0 < Double(frames) / rate }, true,
                     "alignment, \(frames)-frame buffers: no pause is in either track")
            c.expect([mic.quiet, system.quiet], [true, true],
                     "alignment, \(frames)-frame buffers: both tracks are silent for half a second where each pause falls")
        }
        let at = RecordingSession.position(of: pauses[0].at, trackStarts: [micFirst, systemFirst], fallback: 0)
        c.expect([at, marks[1]], [10, 20.5],
                 "alignment: the first pause falls at 10 s, and the second after the silence at the first resume")
    }

    /// The watches start over at a resume: half an hour paused is neither
    /// quiet to stop for nor a side gone missing.
    private func pauseWatches(_ c: Checks) {
        let resumed: TimeInterval = 10_000, now = resumed + 60
        var (kept, _) = AppController.watches(from: resumed - 1800)
        var (fresh, freshSide) = AppController.watches(from: resumed)
        kept.now = now
        fresh.now = now
        c.expect(AutoStop.decide(kept), .prompt, "watches: carried over a 30-minute pause, auto-stop would ask")
        c.expect(AutoStop.decide(fresh), .wait, "watches: started over at the resume, it waits")
        // A call on before the pause and after, its side silent only while paused.
        let keptSide = OneSideMissing.Facts(now: now, callSince: resumed - 1800, systemSilentFor: 1860, systemHeard: true)
        freshSide.now = now
        freshSide.callSince = resumed
        freshSide.systemSilentFor = 60
        freshSide.systemHeard = true
        c.expect(OneSideMissing.them(keptSide), true, "watches: carried over, the call's side would be raised as missing")
        c.expect(OneSideMissing.them(freshSide), false, "watches: started over, its silence counts from the resume")
    }

    /// The menu's words, the mark, VoiceOver and the heartbeat.
    private func pauseWords(_ c: Checks) {
        c.expect([MenuBarController.stateTitle(paused: true, elapsed: "12:34"),
                  MenuBarController.stateTitle(paused: false, elapsed: "12:34")],
                 ["Paused · 12:34", "Recording · 12:34"], "menu: the state line says paused, with the time recorded")
        c.expect([MenuBarController.pauseTitle(paused: false), MenuBarController.pauseTitle(paused: true)],
                 ["Pause Recording", "Resume Recording"], "menu: Pause Recording, then Resume Recording")
        c.expect(BrandMark.State(recording: true, paused: true, transcribing: true), .paused,
                 "mark: paused wins over transcribing, as recording does")
        let paused = BrandMark.glyph(.paused), recording = BrandMark.glyph(.recording)
        c.expect(paused.lines.boundingBoxOfPath == recording.lines.boundingBoxOfPath && paused.stem == recording.stem, true,
                 "mark: paused keeps the recording's heavy M")
        c.expect(paused.dotPath.contains(CGPoint(x: paused.axis, y: paused.vertex)), false,
                 "mark: and a pause sign for the dot, open in the middle")
        c.expect(paused.dotPath.subtracting(BrandMark.disc(CGPoint(x: paused.axis, y: paused.vertex), paused.dot)).isEmpty,
                 true, "mark: the bars stay inside the dot's circle, so they keep its clearance")
        var spoken = MenuAnnouncer()
        _ = spoken.phase(.recording)
        c.expect([spoken.phase(.paused), spoken.phase(.recording), spoken.phase(.paused), spoken.phase(.idle, lasted: 720)],
                 ["Recording paused", "Recording resumed", "Recording paused", "Recording stopped, 12 minutes"],
                 "VoiceOver: paused, resumed, and stopped from paused")
        let when = Date(timeIntervalSince1970: 1_790_000_000)
        let beat = Heartbeat.Beat(at: when, clean: false, recording: "Standup", paused: true)
        c.expect(Heartbeat.uncleanExit(beat)?.contains("with Standup paused"), true,
                 "heartbeat: a crash while paused says so")
        c.expect(Notifications.StoppedUnexpectedly.title, "Start New Recording",
                 "crash notification: its button starts a new recording, so it isn't called Resume Recording")
        let old = try? JSONDecoder.iso.decode(Heartbeat.Beat.self, from: Data(
            #"{"at":"2026-11-07T10:00:00Z","clean":false,"recording":"Standup"}"#.utf8))
        c.expect(old?.paused == nil && old?.recording == "Standup", true, "heartbeat: one from before reads as not paused")
    }
}

private extension JSONDecoder {
    static var iso: JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }
}
