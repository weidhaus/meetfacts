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
    }

    /// The policy holdfn shares: alert when raised unless deferred, then once
    /// the deferral ends; "resolved" only after a minute; quiet for ten
    /// minutes after a clear; a recording's own problems carry no cooldown.
    @MainActor
    private func alertPolicy(_ note: (Any?, Any?, String) -> Void) {
        var clock = Date(timeIntervalSince1970: 1_800_000_000)
        var deferring = false
        var alerts: [Health.Alert] = []
        let health = Health(deferring: { deferring }, now: { clock }) { alerts.append($0) }
        func tick(_ seconds: TimeInterval) { clock.addTimeInterval(seconds) }

        health.report("rec.mic.zeros", "Jabra is sending no signal", detail: "Muted?", settingsURL: AppLink.microphone)
        note(alerts.map(\.title), ["Meetfacts — Jabra is sending no signal"], "policy: a new problem alerts when raised")
        note(alerts.last?.body, "Muted?", "policy: with its detail as the body")
        note(alerts.last?.link, AppLink.microphone, "policy: and what it opens")
        tick(30)
        health.clear("rec.mic.zeros", resolved: "Jabra is sending sound again")
        note(alerts.count, 1, "policy: cleared after 30 s, no resolved notice")

        tick(5 * 60)
        health.report("rec.mic.zeros", "Jabra is sending no signal")
        note(alerts.count, 1, "policy: back 5 min after clearing, no alert")
        note(health.problems.map(\.id), ["rec.mic.zeros"], "policy: but the menu shows it")
        tick(120)
        health.clear("rec.mic.zeros", resolved: "Jabra is sending sound again")
        note(alerts.count, 1, "policy: a problem never announced is never announced as resolved")

        tick(10 * 60 + 1)
        health.report("rec.mic.zeros", "Jabra is sending no signal")
        note(alerts.count, 2, "policy: back after more than 10 min, it alerts again")
        tick(60)
        health.clear("rec.mic.zeros", resolved: "Jabra is sending sound again")
        note(alerts.last?.title, "Meetfacts — Jabra is sending sound again", "policy: active 60 s, resolved is said")
        note(alerts.last?.urgent, false, "policy: and is not urgent")

        health.report("disk.space", "Only 1.2 GB of disk space left")
        note(alerts.last?.link, AppLink.menu, "policy: a problem with nowhere to go opens the menu")

        deferring = true
        health.report("doctor.microphone", "Meetfacts can’t use the microphone")
        note(alerts.count, 4, "policy: while onboarding shows or notifications are undecided, no alert")
        note(health.problems.contains { $0.id == "doctor.microphone" }, true, "policy: but the menu shows it")
        health.releaseDeferred()
        note(alerts.count, 4, "policy: not while the deferral lasts")
        health.report("rec.start", "Recording didn’t start")
        tick(10)
        health.clear("rec.start", resolved: "Recording works")
        deferring = false
        health.releaseDeferred()
        note(alerts.map(\.title).suffix(1), ["Meetfacts — Meetfacts can’t use the microphone"],
             "policy: when it ends, what is still active alerts once; what cleared meanwhile does not")
        health.releaseDeferred()
        note(alerts.count, 5, "policy: and only once")

        health.report("rec.system.stopped", "Other apps’ audio stopped recording")
        health.clearAll("rec.")
        health.report("rec.system.stopped", "Other apps’ audio stopped recording")
        note(alerts.count, 7, "policy: a stopped recording's problems carry no cooldown into the next")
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
        func decide(
            quiet: TimeInterval, seen: Bool = false, capturing: Bool = false, prompted: TimeInterval? = nil,
            heardSincePrompt: Bool = false, snoozed: TimeInterval? = nil
        ) -> AutoStop.Decision {
            let now: TimeInterval = 10_000
            let last = heardSincePrompt ? now - 1 : now - quiet
            return AutoStop.decide(.init(
                now: now, lastSound: last, callAppSeen: seen, callAppCapturing: capturing,
                promptedAt: prompted.map { now - $0 }, snoozedUntil: snoozed.map { now + $0 }))
        }
        c.expect(decide(quiet: 119, seen: true), .wait, "auto-stop: the call app let go, quiet 1:59 — wait")
        c.expect(decide(quiet: 120, seen: true), .prompt, "auto-stop: the call app let go, quiet 2:00 — ask")
        c.expect(decide(quiet: 3600, seen: true, capturing: true), .wait, "auto-stop: never while a call app holds the mic")
        c.expect(decide(quiet: 599), .wait, "auto-stop: no call app seen, quiet 9:59 — wait")
        c.expect(decide(quiet: 600), .prompt, "auto-stop: no call app seen, quiet 10:00 — ask")
        c.expect(decide(quiet: 300, seen: true, prompted: 59), .wait, "auto-stop: asked 59 s ago — wait for an answer")
        c.expect(decide(quiet: 300, seen: true, prompted: 60), .stop, "auto-stop: asked 60 s ago, no answer — stop")
        c.expect(decide(quiet: 300, seen: true, prompted: 30, heardSincePrompt: true), .withdraw,
                 "auto-stop: sound after the question takes it back — never stops over sound")
        c.expect(decide(quiet: 300, seen: true, capturing: true, prompted: 30), .withdraw,
                 "auto-stop: a call app taking the mic again takes it back")
        c.expect(decide(quiet: 3600, seen: true, snoozed: 1), .wait, "auto-stop: Keep Recording holds it off")
        c.expect(decide(quiet: 3600, seen: true, snoozed: 0), .prompt, "auto-stop: until the 15 minutes are up")
        c.expect(AutoStop.snooze, 900, "auto-stop: Keep Recording lasts 15 minutes")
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
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("meetfacts-consent-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let previous = ProcessInfo.processInfo.environment["MEETFACTS_CONFIG"]
        setenv("MEETFACTS_CONFIG", dir.appendingPathComponent("config.json").path, 1)
        defer {
            if let previous { setenv("MEETFACTS_CONFIG", previous, 1) } else { unsetenv("MEETFACTS_CONFIG") }
            try? FileManager.default.removeItem(at: dir)
        }
        c.expect(Consent.isEnabled, false, "consent: off when nothing is stored")
        try Config.set("consent_enabled", to: true)
        c.expect(Consent.isEnabled, true, "consent: on once Settings stores consent_enabled")
        try Config.set("consent_enabled", to: false)
        c.expect(Consent.isEnabled, false, "consent: and off again, without a restart")
    }
}
