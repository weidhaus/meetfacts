import AVFoundation
import Foundation

/// Pause and Resume Recording: one session throughout, nothing captured
/// while paused, the gap left out of the tracks and marked in the transcript.
extension SelfTest {
    func pauseRecording(_ c: Checks) throws {
        print("\nPause and Resume Recording")
        pausePhases(c)
        try pauseSession(c)
        pauseMarkers(c)
        try pauseTranscriptFile(c)
        try pauseAlignment(c)
        pauseWatches(c)
        pauseWords(c)
    }

    /// What Pause, Resume and Stop do in each phase.
    private func pausePhases(_ c: Checks) {
        let phases: [AppController.Phase] = [.idle, .starting, .recording, .paused]
        c.expect(phases.map { $0.acts(pausing: true) }, [false, false, true, false],
                 "pause: only while recording — not idle, not during a start, and a second Pause does nothing")
        c.expect(phases.map { $0.acts(pausing: false) }, [false, false, false, true], "resume: only while paused")
        c.expect("\(AppController.toggling(recording: true, starting: false))", "stop",
                 "stop: works while paused, which still holds a session")
        c.expect(phases.map(\.busy), [false, true, true, true],
                 "paused counts as recording: updates wait, Uninstall refuses, the meeting watcher stays quiet")
        c.expect(phases.map(\.watched), [false, false, true, false],
                 "paused: no keep-alive, one-side-missing or auto-stop watch runs")
    }

    /// A real session, never started, so no device opens: pause, a second
    /// pause, resume, a second resume, pause again and stop while paused.
    private func pauseSession(_ c: Checks) throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("meetfacts-pause-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let session = try RecordingSession(root: root, consent: nil)
        let t0 = session.startedUptime, d0 = session.startedAt

        session.pause(now: t0 + 60, date: d0.addingTimeInterval(60))
        c.expect(session.isPaused, true, "session: paused")
        session.pause(now: t0 + 90, date: d0.addingTimeInterval(90))
        c.expect(session.pausedSince?.uptime, t0 + 60, "session: a second pause changes nothing")
        c.expect(session.captured(at: d0.addingTimeInterval(200)), 60, "session: the time recorded stands still while paused")
        session.resume(now: t0 + 300, date: d0.addingTimeInterval(300))
        session.resume(now: t0 + 310, date: d0.addingTimeInterval(310))
        c.expect(session.pauses, [Transcript.Pause(at_ms: 60_000, wall_seconds: 240)],
                 "session: resumed, the pause is kept where it fell and how long it lasted; a second resume adds none")
        c.expect(session.captured(at: d0.addingTimeInterval(330)), 90, "session: and the time recorded runs on")

        // Paused again, then stopped: it ended where that pause began.
        session.pause(now: t0 + 330, date: d0.addingTimeInterval(330))
        c.expect(session.pausedSince?.at, 90, "session: a later pause falls after the time recorded, not the clock")
        session.stop()
        let meta = (try? Data(contentsOf: session.dir.appendingPathComponent("meta.json")))
            .flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }
        c.expect(meta?["duration_seconds"] as? Int, 90, "meta.json: the length recorded, no pause in it")
        c.expect(meta?["ended"] as? String, ISO8601DateFormatter().string(from: d0.addingTimeInterval(330)),
                 "meta.json: stopped while paused, it ended where the pause began")
        c.expect((meta?["pauses"] as? [[String: Int]])?.map { [$0["at_ms"], $0["wall_seconds"]] }, [[60_000, 240]],
                 "meta.json: pauses, each at_ms and wall_seconds; the one it stopped in is the end, not a pause")
        c.expect(try SessionMeta.read(from: session.dir).pauses, [Transcript.Pause(at_ms: 60_000, wall_seconds: 240)],
                 "meta.json: and read back for the transcript")

        let plain = try RecordingSession(root: root, consent: nil)
        plain.stop()
        let plainMeta = (try? Data(contentsOf: plain.dir.appendingPathComponent("meta.json")))
            .flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }
        c.expect(plainMeta?["pauses"] == nil, true, "meta.json: never paused, no pauses key")
        c.expect(try SessionMeta.read(from: plain.dir).pauses, [], "meta.json: and none read back")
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

    /// Two tracks written as the recorders write them, with a synthetic
    /// 80 ms offset between their first buffers, a five-minute pause, and
    /// each track padded at resume to the uptime since its first buffer
    /// moved on by the pause (`MicRecorder.padSilence`, as `padIfPending`
    /// and `SystemAudioRecorder.open` pad). The recorders' own callbacks
    /// need devices; this is their timeline with synthetic buffers.
    private func pauseAlignment(_ c: Checks) throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("meetfacts-pause-align-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let rate = 48_000.0
        func track(_ name: String, channels: AVAudioChannelCount) throws -> AVAudioFile {
            try AVAudioFile(
                forWriting: dir.appendingPathComponent(name),
                settings: [
                    AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: rate, AVNumberOfChannelsKey: channels,
                    AVLinearPCMBitDepthKey: 16, AVLinearPCMIsFloatKey: false, AVLinearPCMIsBigEndianKey: false,
                ],
                commonFormat: .pcmFormatFloat32, interleaved: false)
        }
        /// Capture from uptime `from` to `to`, a clap (full scale, 10 ms) at each of `claps`.
        func capture(_ file: AVAudioFile, first: TimeInterval, from: TimeInterval, to: TimeInterval, claps: [TimeInterval]) throws {
            try MicRecorder.padSilence(file, to: from - first)
            let frames = AVAudioFrameCount(((to - from) * rate).rounded())
            let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: frames)!
            buffer.frameLength = frames
            for ch in 0..<Int(file.processingFormat.channelCount) {
                for i in 0..<Int(frames) { buffer.floatChannelData![ch][i] = 0.01 }
                for clap in claps where clap >= from && clap < to {
                    let at = Int(((clap - from) * rate).rounded())
                    for i in at..<min(at + 480, Int(frames)) { buffer.floatChannelData![ch][i] = 1 }
                }
            }
            try file.write(from: buffer)
        }
        func claps(in name: String, offset: TimeInterval) throws -> [Double] {
            let file = try AVAudioFile(forReading: dir.appendingPathComponent(name))
            let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(file.length))!
            try file.read(into: buffer)
            var found: [Double] = [], i = 0
            while i < Int(buffer.frameLength) {
                if buffer.floatChannelData![0][i] > 0.9 {
                    found.append(((Double(i) / rate + offset) * 1000).rounded() / 1000)
                    i += 4800
                } else {
                    i += 1
                }
            }
            return found
        }

        // Uptimes. The tracks' first buffers 80 ms apart; capture stops a
        // buffer or so before the pause, and comes back after it at its own
        // pace: the tap at once, the microphone 300 ms later.
        let micFirst = 100.0, systemFirst = 100.08, pausedAt = 110.0, resumedAt = 410.0, end = 420.0
        let gap = resumedAt - pausedAt
        let offsets = (mic: micFirst - min(micFirst, systemFirst), system: systemFirst - min(micFirst, systemFirst))
        let at = RecordingSession.position(of: pausedAt, trackStarts: [micFirst, systemFirst], fallback: 0)
        let clapTimes = [105.0, 412.0, 418.5]
        do {
            let mic = try track("mic.caf", channels: 1), system = try track("system.caf", channels: 2)
            try capture(mic, first: micFirst, from: micFirst, to: pausedAt - 0.05, claps: clapTimes)
            try capture(system, first: systemFirst, from: systemFirst, to: pausedAt - 0.1, claps: clapTimes)
            try capture(system, first: systemFirst + gap, from: resumedAt, to: end, claps: clapTimes)
            try capture(mic, first: micFirst + gap, from: resumedAt + 0.3, to: end, claps: clapTimes)
        }
        let heardMic = try claps(in: "mic.caf", offset: offsets.mic)
        let heardSystem = try claps(in: "system.caf", offset: offsets.system)
        // In the transcript's time, with the pause left out: 105 → 5 s, 412 → 12 s, 418.5 → 18.5 s.
        c.expect(heardMic, [5, 12, 18.5], "alignment: the microphone's claps land where they were made, pause left out")
        // Within 10 ms: AVAudioFile counts a stereo track's last few hundred
        // frames only once it has converted them, so padding it lands that late.
        c.expect(heardSystem.count == 3 && zip(heardSystem, heardMic).allSatisfy { abs($0 - $1) < 0.01 }, true,
                 "alignment: and the system track's on the same instants, before and after the resume")
        c.expect(at, 10, "alignment: the pause falls at 10 s, between the first clap and the second")
        let lengths = try ["mic.caf", "system.caf"].map {
            let file = try AVAudioFile(forReading: dir.appendingPathComponent($0))
            return ((Double(file.length) / rate) * 1000).rounded() / 1000
        }
        c.expect(lengths[0] == 20 && abs(lengths[1] - 19.92) < 0.01, true,
                 "alignment: each track holds only what was captured: 10 s, then 10 s")
        c.expect(lengths[0] + offsets.mic, at + (end - resumedAt),
                 "alignment: the length and the pause add up — the pause at 10 s, 10 s after it, no five minutes")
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
                 "heartbeat: a crash while paused says so, and Resume Recording still starts a new one")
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
