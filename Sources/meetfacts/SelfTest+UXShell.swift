import AVFoundation
import AppKit
import Foundation

/// Checks for the UX round's shell work. Kept in its own file so the two
/// halves of the round never edit the same lines of SelfTest.swift.
extension SelfTest {
    func uxShell(_ c: Checks) throws {
        print("\nUX · shell")
        // Health and the menu's helpers live on the main actor; the checks
        // are made outside it, as in the health section.
        let steps: [(String, String, String)] = MainActor.assumeIsolated {
            var out: [(String, String, String)] = []
            func note(_ actual: Any?, _ expected: Any?, _ label: String) {
                out.append(("\(actual.map { "\($0)" } ?? "nil")", "\(expected.map { "\($0)" } ?? "nil")", label))
            }
            alertPolicy(note)
            problemOrder(note)
            plainWords(note)
            return out
        }
        for (actual, expected, label) in steps { c.expect(actual, expected, label) }
        autoStop(c)
        startErrors(c)
        alertGlyph(c)
        try consentSwitch(c)
        activity(c)
        try coverage(c)
        oneSideMissing(c)
        try autoStopSwitch(c)
        badgeTint(c)
        try proGates(c)
        summaryWords(c)
    }

    /// The policy holdfn shares: alert when raised unless deferred, then once
    /// the deferral ends; "resolved" only after a minute; a return is quiet
    /// only after an announced occurrence whose end was not announced, and a
    /// quiet return that lasts a minute is announced after all.
    @MainActor
    private func alertPolicy(_ note: (Any?, Any?, String) -> Void) {
        var clock = Date(timeIntervalSince1970: 1_800_000_000)
        var deferring = false
        var alerts: [Health.Alert] = []
        let health = Health(deferring: { _ in deferring }, now: { clock }) { alerts.append($0) }
        func tick(_ seconds: TimeInterval) { clock.addTimeInterval(seconds) }
        let mic = "rec.mic.zeros", jabra = "Jabra is sending no signal", back = "Jabra is sending sound again"

        health.report(mic, jabra, detail: "Muted?", settingsURL: AppLink.microphone)
        note(alerts.map(\.title), ["Meetfacts — \(jabra)"], "policy: a new problem alerts when raised")
        note(alerts.last?.body, "Muted?", "policy: with its detail as the body")
        note(alerts.last?.link, AppLink.microphone, "policy: and what it opens")
        tick(30)
        health.clear(mic, resolved: back)
        note(alerts.count, 1, "policy: cleared after 30 s, no resolved notice")

        tick(5 * 60)
        health.report(mic, jabra)
        note(alerts.count, 1, "policy: back 5 min after an announced flap, quietly")
        note(health.problems.map(\.id), [mic], "policy: but the menu shows it")
        tick(30)
        health.releaseDeferred()
        note(alerts.count, 1, "policy: a quiet return 30 s old stays quiet")
        tick(30)
        health.releaseDeferred()
        note(alerts.count, 2, "policy: a quiet return that lasts 60 s is announced on the timer")
        tick(60)
        health.clear(mic, resolved: back)
        note(alerts.last?.title, "Meetfacts — \(back)", "policy: active 60 s and announced, resolved is said")
        note(alerts.last?.urgent, false, "policy: and is not urgent")

        tick(4 * 60)
        health.report(mic, jabra)
        note(alerts.count, 4, "policy: back 4 min after \"resolved\", it alerts: the last word is not \"all clear\"")
        // A flapping headset: announced, then down and up every half minute.
        tick(30)
        health.clear(mic, resolved: back)
        tick(30)
        health.report(mic, jabra)
        note(alerts.count, 4, "policy: a flap after an alert stays one alarm")
        tick(30)
        health.clear(mic, resolved: back)
        tick(30)
        health.report(mic, jabra)
        note(alerts.count, 4, "policy: a quiet return's clear keeps the window: still quiet, 90 s after the first clear")
        tick(30)
        health.clear(mic, resolved: back)
        tick(10 * 60 - 120 - 1)
        health.report(mic, jabra)
        note(alerts.count, 4, "policy: still quiet just inside 10 min of the first clear")
        tick(30)
        health.clear(mic, resolved: back)
        tick(2)
        health.report(mic, jabra)
        note(alerts.count, 5, "policy: and alerts once 10 min have passed since it: once per 10 min, not every other flap")
        tick(60)
        health.clear(mic, resolved: back)

        deferring = true
        health.report("doctor.microphone", "Meetfacts can’t use the microphone")
        note(alerts.count, 6, "policy: held back while deferring")
        note(health.problems.contains { $0.id == "doctor.microphone" }, true, "policy: but the menu shows it")
        health.releaseDeferred()
        note(alerts.count, 6, "policy: not released while the deferral lasts")
        health.report("rec.start", "Recording didn’t start")
        tick(10)
        health.clear("rec.start", resolved: "Recording works")
        deferring = false
        health.releaseDeferred()
        note(alerts.map(\.title).suffix(1), ["Meetfacts — Meetfacts can’t use the microphone"],
             "policy: when it ends, what is still active alerts once; what cleared meanwhile does not")
        health.releaseDeferred()
        note(alerts.count, 7, "policy: and only once")
        health.report("rec.start", "Recording didn’t start")
        note(alerts.count, 8, "policy: a clear of a never-announced problem starts no cooldown")

        health.report("disk.space", "Only 1.2 GB of disk space left")
        note(alerts.last?.link, AppLink.menu, "policy: a problem with nowhere to go opens the menu")

        let tap = "rec.system.stopped", stopped = "Other apps’ audio stopped recording"
        health.report(tap, stopped)
        tick(10)
        health.clear(tap)
        health.report(tap, stopped)
        note(alerts.count, 10, "policy: (a flap: quiet)")
        health.clearAll("rec.")
        health.report(tap, stopped)
        note(alerts.count, 11, "policy: a stopped recording's problems carry no cooldown into the next")

        note(["doctor.microphone", "disk.space", "rec.mic.stopped", "rec.start"]
            .map { AppController.holdsAlert($0, onboarding: true, undecided: false) },
             [true, true, false, false], "policy: onboarding never holds a recording's own problems")
        note(AppController.holdsAlert("rec.mic.stopped", onboarding: false, undecided: true), true,
             "policy: an undecided permission holds everything, for its limited while")
    }

    /// "You are not being recorded" first; within a severity, oldest first.
    @MainActor
    private func problemOrder(_ note: (Any?, Any?, String) -> Void) {
        let health = Health { _, _, _ in }
        health.report("disk.space", "Only 1.2 GB of disk space left")
        health.report("doctor.transcription", "The speech model isn’t installed")
        health.report("rec.mic.stopped", "Jabra stopped sending audio")
        health.report("doctor.microphone", "Meetfacts can’t use the microphone")
        note(health.problems.map(\.id), ["rec.mic.stopped", "doctor.microphone", "disk.space", "doctor.transcription"],
             "order: critical first, then oldest first")
        note(["rec.write", "rec.start", "doctor.recordings folder", "disk.space", "settings.save", "doctor.transcription"]
            .map { Health.severity(of: $0) == .critical },
             [true, true, true, false, false, false], "order: what loses the recording is critical, the rest warnings")
    }

    /// Doctor's terminal words become sentences, and file errors never show
    /// the NSError.
    @MainActor
    private func plainWords(_ note: (Any?, Any?, String) -> Void) {
        note(AppController.sentence("microphone", "denied").text, "Meetfacts can’t use the microphone",
             "words: a denied microphone, in a sentence")
        note(AppController.sentence("transcription", nil).text, "The speech model is ready", "words: and its all-clear")
        note(AppController.sentence("system audio", "odd").text, "System audio isn’t working",
             "words: an unforeseen check is still sentence case")
        let folder = URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Transcribe")
        note(MenuBarController.sentence(for: CocoaError(.fileWriteNoPermission), writing: folder),
             "Meetfacts isn’t allowed to write to ~/Transcribe.", "words: a refused write names the folder")
        note(MenuBarController.sentence(for: CocoaError(.fileWriteOutOfSpace), writing: folder), "The disk is full.",
             "words: a full disk says so")
    }

    private func autoStop(_ c: Checks) {
        /// `released`: seconds before the quiet began that a call app let go
        /// of the mic; negative is during the quiet.
        func facts(
            quiet: TimeInterval, released: TimeInterval? = nil, capturing: Bool = false, micFault: Bool = false,
            prompted: TimeInterval? = nil, heardSincePrompt: Bool = false, snoozed: TimeInterval? = nil
        ) -> AutoStop.Facts {
            let now: TimeInterval = 10_000
            let quietSince = now - quiet
            return .init(
                now: now, lastSound: heardSincePrompt ? now - 1 : quietSince, callAppCapturing: capturing,
                callAppReleasedAt: released.map { quietSince - $0 }, micFault: micFault,
                promptedAt: prompted.map { now - $0 }, snoozedUntil: snoozed.map { now + $0 })
        }
        func decide(
            quiet: TimeInterval, released: TimeInterval? = nil, capturing: Bool = false, micFault: Bool = false,
            prompted: TimeInterval? = nil, heardSincePrompt: Bool = false, snoozed: TimeInterval? = nil
        ) -> AutoStop.Decision {
            AutoStop.decide(facts(
                quiet: quiet, released: released, capturing: capturing, micFault: micFault, prompted: prompted,
                heardSincePrompt: heardSincePrompt, snoozed: snoozed))
        }
        c.expect(decide(quiet: 119, released: -30), .wait, "auto-stop: a call app let go in the quiet, 1:59 — wait")
        c.expect(decide(quiet: 120, released: -30), .prompt, "auto-stop: a call app let go in the quiet, 2:00 — ask")
        c.expect(decide(quiet: 120, released: 60), .prompt, "auto-stop: let go 60 s before the quiet began — 2 min")
        c.expect(decide(quiet: 120, released: 61), .wait, "auto-stop: let go 61 s before — not this quiet's call")
        c.expect(decide(quiet: 1800, released: 1800), .prompt, "auto-stop: a call app that let go long before leaves the 10 min rule")
        c.expect(AutoStop.quietLimit(facts(quiet: 300, released: 1800)), AutoStop.quietWithoutCall,
                 "auto-stop: a brief mic grab early on does not arm the 2 min rule for the rest of the recording")
        c.expect(AutoStop.quietLimit(facts(quiet: 300, released: -10)), AutoStop.quietAfterCall,
                 "auto-stop: a release in this quiet stretch does")
        c.expect(decide(quiet: 3600, released: -30, capturing: true), .wait, "auto-stop: never while a call app holds the mic")
        c.expect(decide(quiet: 599), .wait, "auto-stop: no call app, quiet 9:59 — wait")
        c.expect(decide(quiet: 600), .prompt, "auto-stop: no call app, quiet 10:00 — ask")
        c.expect(decide(quiet: 3600, micFault: true), .wait,
                 "auto-stop: never asks while the mic has a fault — a muted or stalled mic reads as silence")
        c.expect(decide(quiet: 300, released: -30, micFault: true, prompted: 30), .withdraw,
                 "auto-stop: a mic fault after the question takes it back")
        c.expect(decide(quiet: 300, released: -30, prompted: 59), .wait, "auto-stop: asked 59 s ago — wait for an answer")
        c.expect(decide(quiet: 300, released: -30, prompted: 60), .stop, "auto-stop: asked 60 s ago, no answer — stop")
        c.expect(decide(quiet: 300, released: -30, prompted: 30, heardSincePrompt: true), .withdraw,
                 "auto-stop: sound after the question takes it back — never stops over sound")
        c.expect(decide(quiet: 300, released: -30, capturing: true, prompted: 30), .withdraw,
                 "auto-stop: a call app taking the mic again takes it back")
        c.expect(decide(quiet: 3600, snoozed: 1), .wait, "auto-stop: Keep Recording holds it off")
        c.expect(decide(quiet: 3600, snoozed: 0), .prompt, "auto-stop: until the 15 minutes are up")
        c.expect(AutoStop.snooze, 900, "auto-stop: Keep Recording lasts 15 minutes")

        let folder = URL(fileURLWithPath: "/tmp/recordings", isDirectory: true)
        c.expect(
            TranscriptionCoordinator.samePath(
                folder.appendingPathComponent("2026.11.05-1400", isDirectory: true),
                URL(fileURLWithPath: "/tmp/recordings/../recordings").appendingPathComponent("2026.11.05-1400")),
            true, "retry: a folder rebuilt from its name is the same queued session")
    }

    /// Every way a start fails, in words the user can act on.
    private func startErrors(_ c: Checks) {
        let screen = "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture"
        let stereo = AVAudioFormat(standardFormatWithSampleRate: 48_000, channels: 2)!
        let cases: [(Error, String?, String)] = [
            (MicRecorder.RecorderError.engineStartFailed(NSError(domain: NSOSStatusErrorDomain, code: -10_875)),
             AppLink.microphone, "the mic would not open"),
            (MicRecorder.RecorderError.formatUnsupported(stereo), AppLink.microphone, "a mic format it cannot record"),
            (MicRecorder.RecorderError.fileCreationFailed(CocoaError(.fileWriteOutOfSpace)), nil, "the mic track's file"),
            (SystemAudioRecorder.RecorderError.tapCreationFailed(-1), screen, "no permission for other apps' audio"),
            (SystemAudioRecorder.RecorderError.deviceStartFailed(560_947_818), AppLink.soundCheck, "the tap would not start"),
            (SystemAudioRecorder.RecorderError.fileCreationFailed(CocoaError(.fileWriteNoPermission)), nil, "the system track's file"),
            (CocoaError(.fileWriteNoPermission), nil, "the session folder"),
            (NSError(domain: "Elsewhere", code: 7), nil, "anything else"),
        ]
        for (error, link, what) in cases {
            let why = RecordingSession.whyNotStarted(error)
            c.expect(why.link, link, "start failed, \(what): opens the right fix")
            let raw = ["OSStatus", "Error Domain", "NSError", "-10875", "560947818", "Elsewhere"].filter(why.detail.contains)
            c.expect(raw, [], "start failed, \(what): a sentence, no error dump")
        }
    }

    /// The alert variants of the menu-bar glyph keep the 18 pt box, so the
    /// status item never changes width, and keep the M.
    private func alertGlyph(_ c: Checks) {
        let box = CGRect(x: 0, y: 0, width: 18, height: 18)
        for state in BrandMark.State.allCases {
            let mark = BrandMark.glyph(state)
            for badge in BrandMark.Badge.allCases {
                let path = BrandMark.glyphPath(state, badge: badge)
                c.expect(box.contains(path.boundingBoxOfPath), true, "\(state) glyph, \(badge) badge: inside 18 pt")
                let image = MenuBarController.glyph(state, badge: badge)
                c.expect(image.isTemplate && image.size == NSSize(width: 18, height: 18), true,
                         "\(state) glyph, \(badge) badge: the same 18 pt template")
                c.expect(mark.dotPath.subtracting(path).isEmpty, true, "\(state) glyph, \(badge) badge: the dot is untouched")
                c.expect(BrandMark.badgePath(badge).subtracting(path).isEmpty, true, "\(state) glyph, \(badge) badge: drawn whole")
                // Both stems, halfway up, and the left apex: still an M.
                let points = [CGPoint(x: 9 - mark.half, y: 9), CGPoint(x: 9 + mark.half, y: 9),
                              CGPoint(x: 9 - mark.half, y: mark.apex)]
                c.expect(points.allSatisfy { path.contains($0) }, true, "\(state) glyph, \(badge) badge: still an M")
                let clear = BrandMark.disc(BrandMark.badgeCentre, BrandMark.badgeSize + BrandMark.badgeClear)
                c.expect(path.subtracting(BrandMark.badgePath(badge)).intersection(clear).isEmpty, true,
                         "\(state) glyph, \(badge) badge: a clear gap between the badge and the M")
            }
        }
        let critical = BrandMark.glyphPath(.idle, badge: .critical), warning = BrandMark.glyphPath(.idle, badge: .warning)
        c.expect(critical.contains(BrandMark.badgeCentre) && !warning.contains(BrandMark.badgeCentre), true,
                 "the critical badge is filled, the warning badge a ring: they differ without colour")
    }

    /// Consent is opt-in: off with nothing stored, on only for `consent_enabled`.
    private func consentSwitch(_ c: Checks) throws {
        try withScratchConfig {
            c.expect(Consent.isEnabled, false, "consent: off when nothing is stored")
            try Config.set("consent_enabled", to: true)
            c.expect(Consent.isEnabled, true, "consent: on once Settings stores consent_enabled")
            try Config.set("consent_enabled", to: false)
            c.expect(Consent.isEnabled, false, "consent: and off again, without a restart")
        }
    }

    /// Settings in a disposable file, never the real one.
    private func withScratchConfig(_ body: () throws -> Void) throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("meetfacts-config-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let previous = ProcessInfo.processInfo.environment["MEETFACTS_CONFIG"]
        setenv("MEETFACTS_CONFIG", dir.appendingPathComponent("config.json").path, 1)
        defer {
            if let previous { setenv("MEETFACTS_CONFIG", previous, 1) } else { unsetenv("MEETFACTS_CONFIG") }
            try? FileManager.default.removeItem(at: dir)
        }
        try body()
    }

    /// What the window is told about each session: recording wins, then the
    /// queue's own answer, whatever spelling of the folder it is asked with.
    private func activity(_ c: Checks) {
        let root = URL(fileURLWithPath: "/tmp/recordings", isDirectory: true)
        let now = root.appendingPathComponent("2026.11.06-0900"), next = root.appendingPathComponent("2026.11.06-1000")
        let later = root.appendingPathComponent("2026.11.06-1100"), live = root.appendingPathComponent("2026.11.06-1200")
        var jobs = TranscriptionCoordinator.activity(queued: [next, later], current: now, summarizing: false)
        func ask(_ dir: URL) -> SessionActivity { AppController.activity(of: dir, recording: live, jobs: jobs) }
        c.expect([now, next, later, live].map(ask), [.transcribing, .queued, .queued, .recording],
                 "activity: the job transcribing, the rest queued, the live one recording")
        c.expect(ask(URL(fileURLWithPath: "/tmp/recordings/2026.11.06-1000/")), .queued,
                 "activity: a folder asked for with a trailing slash is the same session")
        c.expect(ask(root.appendingPathComponent("2026.11.05-0900")), .idle, "activity: anything else is idle")
        jobs = TranscriptionCoordinator.activity(queued: [], current: now, summarizing: true)
        c.expect(ask(now), .summarizing, "activity: a transcript being summarized says so")
        c.expect(AppController.activity(of: now, recording: now, jobs: jobs), .recording,
                 "activity: recording outranks the queue")
        c.expect(TranscriptionCoordinator.activity(queued: [], current: nil, summarizing: false).isEmpty, true,
                 "activity: an empty queue says nothing")
        let stopped = TranscriptionCoordinator.key(live)
        c.expect(AppController.activity(of: live, recording: nil, jobs: [:], handingOver: [stopped]), .queued,
                 "activity: a recording just stopped reads queued before the queue reports it")
        c.expect(AppController.activity(of: live, recording: nil, jobs: [stopped: .transcribing], handingOver: [stopped]),
                 .transcribing, "activity: and the queue's own word wins once it has one")
    }

    /// A transcript that does not fit is condensed for every engine, not cut
    /// to its opening; only notes that still do not fit are cut, between
    /// parts, and the summary then says exactly how far they reach.
    private func coverage(_ c: Checks) throws {
        enum Condense: Sendable { case shrinks, grows, barely }
        struct Scripted: SummaryEngine {
            let condensing: Condense
            var name: String { "scripted" }
            var contextBudget: Int { 2_000 }
            func availability() async -> SummaryAvailability { .available }
            func condense(_ text: String) async throws -> String {
                switch condensing {
                case .shrinks: "NOTE \(text.count)"
                case .grows: text + text
                case .barely: "NOTE " + text.prefix(text.count * 9 / 10)
                }
            }
            func summarize(_ text: String, context: MeetingContext?) async throws -> MeetingSummary {
                var summary = MeetingSummary(overview: text)
                summary.title = "Budget review"
                return summary
            }
        }
        func transcript(_ count: Int) -> Transcript {
            Transcript(engine: "test", model: "test", created_at: "", segments: (0..<count).map {
                .init(speaker: $0 % 2 == 0 ? "me" : "them", start_ms: $0 * 10_000, end_ms: $0 * 10_000 + 8_000,
                      text: "Line \($0) of the meeting, said at some length to fill the window.")
            })
        }
        func run(_ condensing: Condense, _ count: Int) throws -> MeetingSummary {
            let long = transcript(count)
            return try runBlocking {
                try await Summarizer.summarize(long, context: nil, engine: Scripted(condensing: condensing))
            }
        }
        let condensed = try run(.shrinks, 300)
        c.expect(condensed.coverage, nil, "coverage: a condensed transcript covers the whole meeting")
        c.expect(condensed.overview.hasPrefix("NOTE") && condensed.overview.count <= 2_000, true,
                 "coverage: and the engine read the notes, within its window — not the opening")
        let short = try run(.shrinks, 5)
        c.expect(short.coverage == nil && !short.overview.contains("NOTE"), true,
                 "coverage: a transcript that fits is read whole, uncondensed")
        let still = try run(.barely, 300)
        let reach = still.coverage?.coveredSeconds ?? 0
        c.expect(still.overview.hasPrefix("NOTE") && still.overview.count <= 2_000 && still.coverage?.totalSeconds == 2_998,
                 true, "coverage: notes still too long after every round are cut to fit — notes, not the opening")
        c.expect(reach > 0 && reach < 2_998 && (reach - 8) % 10 == 0, true,
                 "coverage: and say how far the kept notes reach, to the end of a turn (\(reach) of 2998 s)")
        let cut = try run(.grows, 300)
        let covered = cut.coverage?.coveredSeconds ?? 0
        c.expect(cut.coverage?.totalSeconds, 2_998, "coverage: condensing that stops shrinking names the meeting's length")
        c.expect(cut.overview.count <= 2_000 && !cut.overview.contains("NOTE"), true,
                 "coverage: and reads the turns it has, within the window")
        let turns = (covered - 8) / 10 + 1
        c.expect(covered > 0 && (covered - 8) % 10 == 0
                    && Summarizer.joined(Summarizer.turns(of: transcript(turns + 1))).count > 2_000, true,
                 "coverage: up to the last whole turn that fits, and not one more (\(covered) of 2998 s)")
        let page = cut.coverage.map { "*\(SessionStore.coverageText($0)).*" } ?? "?"
        c.expect([cut, condensed].map { $0.rendered(title: "t").contains(page) }, [true, false],
                 "coverage: summary.md says it in the window's words, and only for a partial summary")
        c.expect(try run(.shrinks, 0).coverage, nil, "coverage: an empty transcript is not a partial one")
    }

    /// One side missing: a call is on and a track carries only digital silence.
    /// Never heard is the permission and is said in a minute; heard, then
    /// quiet, waits 3 min, or 5 while you are the one talking.
    private func oneSideMissing(_ c: Checks) {
        /// A call on since `call` s ago; the system track silent `silent` s;
        /// the mic talking for `talked` s of the quiet.
        func them(_ silent: TimeInterval, heard: Bool = false, talked: TimeInterval = 0, call: TimeInterval? = 3_600,
                  stalled: TimeInterval = 0) -> Bool {
            let now: TimeInterval = 10_000
            return OneSideMissing.them(.init(
                now: now, callSince: call.map { now - $0 }, micSoundAtCall: 0, systemSilentFor: silent,
                systemStalled: stalled, systemHeard: heard, micSound: 500 + talked, micSoundAtSystemSignal: 500))
        }
        c.expect([them(59), them(61)], [false, true],
                 "one side: never heard in a call — said after a minute, not before (the permission)")
        c.expect([them(125, call: 5), them(125, call: 59), them(125, call: 61)], [false, false, true],
                 "one side: a call joined 2 min into a quiet recording counts from the call, not the recording")
        c.expect([them(179, heard: true), them(181, heard: true, talked: 0.29 * 181)], [false, true],
                 "one side: heard, then quiet, you mostly silent — said after 3 min, not before")
        c.expect([them(200, heard: true, talked: 60), them(3_000, heard: true, talked: 2_700)], [false, false],
                 "one side: heard, then quiet while you talk (≥ 30 %) — a presentation, never said")
        c.expect(them(3_600, call: nil), false,
                 "one side: no call app on the mic — a meeting in the room has no other side to miss")
        c.expect(them(600, stalled: 10), false, "one side: a stalled tap is rec.system.stopped's, not a second alarm")
        var talkBeforeCall = OneSideMissing.Facts(
            now: 10_000, callSince: 10_000 - 200, micSoundAtCall: 900, systemSilentFor: 5_000, systemHeard: true,
            micSound: 900, micSoundAtSystemSignal: 0)
        c.expect(OneSideMissing.them(talkBeforeCall), true,
                 "one side: talk before the call does not count as talking through it")
        talkBeforeCall.micSound = 900 + 0.3 * 200
        c.expect(OneSideMissing.them(talkBeforeCall), false, "one side: talk during it does")
        c.expect(OneSideMissing.you(silentFor: 61, heardBefore: true, stalled: 0), true,
                 "one side: you, silent a minute while a call is on — said, and sooner (30 s once heard)")
        c.expect([9, 10, 29, 30].map { OneSideMissing.you(silentFor: $0, heardBefore: $0 < 20 ? false : true, stalled: 0) },
                 [false, true, false, true], "one side: you — 10 s before any signal, 30 s after")
        c.expect(OneSideMissing.you(silentFor: 61, heardBefore: true, stalled: 5), false,
                 "one side: a stalled mic is rec.mic.stopped's")
    }

    /// `auto_stop` off: no question, and one already out is taken back.
    private func autoStopSwitch(_ c: Checks) throws {
        var off = AutoStop.Facts(now: 10_000, lastSound: 0, callAppCapturing: false, micFault: false)
        off.enabled = false
        c.expect(AutoStop.decide(off), .wait, "auto_stop off: an hour of quiet asks nothing")
        off.promptedAt = 10_000 - 59
        c.expect(AutoStop.decide(off), .withdraw, "auto_stop off: a countdown already running is taken back")
        off.promptedAt = 10_000 - 600
        c.expect(AutoStop.decide(off), .withdraw, "auto_stop off: and never stops the recording")
        try withScratchConfig {
            c.expect(Config.autoStopEnabled(), true, "auto_stop: on when nothing is stored")
            try Config.set("auto_stop", to: false)
            c.expect(Config.autoStopEnabled(), false, "auto_stop: off once Settings stores it, read live")
        }
    }

    /// Red means you are being recorded: a critical problem while recording
    /// takes it away, so the failing glyph is not red on red.
    private func badgeTint(_ c: Checks) {
        let cases: [(Bool, BrandMark.Badge?)] = [(true, nil), (true, .warning), (true, .critical), (false, nil), (false, .critical)]
        c.expect(cases.map { MenuBarController.isRed(recording: $0.0, badge: $0.1) }, [true, true, false, false, false],
                 "badge: red while recording, but not while you are not being recorded")
    }

    /// Each Pro feature runs only switched on and with Pro, and the licence is
    /// not read for a switch that is off.
    private func proGates(_ c: Checks) throws {
        try withScratchConfig {
            try Config.set("summary_enabled", to: true)
            c.expect(ProFeature.autoSummary.isActive(allowsPro: false), false,
                     "pro: “Summarize automatically” on, free — does not run")
            c.expect(ProFeature.autoSummary.isActive(allowsPro: true), true, "pro: on, with Pro — runs")
            c.expect(ProFeature.autoName.isActive(allowsPro: false), false, "pro: automatic naming, free — does not run")
            var read = false
            c.expect(ProFeature.calendar.isActive(allowsPro: { read = true; return true }()), false,
                     "pro: the calendar switched off — off")
            c.expect(read, false, "pro: and the licence is not read for it")
            // Never the live licence here: reading it can block on the keychain.
            try Config.set("calendar_enabled", to: true)
            c.expect([false, true].map { ProFeature.calendar.isActive(allowsPro: $0) }, [false, true],
                     "pro: the calendar (and the menu’s Enable Calendar Access…) only with the switch on and Pro")
        }
    }

    /// What the window shows when a summary cannot be made: sentences and a
    /// place in Settings, never a command line or a parser's complaint.
    private func summaryWords(_ c: Checks) {
        let errors: [Error] = [SummaryError.badResponse("no JSON object in the reply"), SummaryError.needsPro,
                               SummaryError.server("model not loaded"), OMLXEngine.Trouble.needsKey,
                               OMLXEngine.Trouble.insecureTransport]
        let raw = errors.map(\.localizedDescription).filter { $0.contains("JSON") || $0.contains("error ") || $0.contains("Trouble") }
        c.expect(raw, [], "summary errors: a sentence each, no internals")
        c.expect(SummaryError.needsPro.localizedDescription, "Summaries are part of Meetfacts Pro.", "summary errors: Pro, plainly")
        let none = Summarizer.noEngine([.init(engine: "Apple on-device model", reason: "Apple Intelligence is off")])
        c.expect(["meetfacts summarize", "sessions window", "`"].filter(none.contains), [],
                 "summary plan: no command line, no “sessions window”")
        c.expect(none.contains("Settings › Summaries"), true, "summary plan: it names where to fix it")
    }
}
