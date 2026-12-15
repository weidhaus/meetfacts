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
        print("\nUX · shell, round 3")
        try quitAndStop(c)
        try resumeSkips(c)
        try oldRoots(c)
        try nothingTranscribed(c)
        sleepSpan(c)
        channelMix(c)
        alarmWords(c)
        trialEnd(c)
        try summaryRecord(c)
        print("\nUX · shell, round 4")
        spokenAloud(c)
        seams(c)
        print("\nUX · shell, round 5")
        try zeroRateAudio(c)
        licenceCache(c)
        meetingWatch(c)
        launchedByAgent(c)
        menuSections(c)
        freeSpace(c)
        speakerOverride(c)
        scratchDefaults(c)
    }

    /// A voice note whose header says 0 Hz trapped FluidAudio on
    /// `Int(length * 16000 / 0)`, at every launch while it sat in the Inbox.
    /// It, a NaN rate and no frames are unreadable audio now, to the engine
    /// and to compression. (The diarizer asks the same probe once its models
    /// are loaded, which a check without models cannot reach.)
    private func zeroRateAudio(_ c: Checks) throws {
        func le<T: FixedWidthInteger>(_ v: T) -> [UInt8] { withUnsafeBytes(of: v.littleEndian, Array.init) }
        func be<T: FixedWidthInteger>(_ v: T) -> [UInt8] { withUnsafeBytes(of: v.bigEndian, Array.init) }
        func wav(rate: UInt32, frames: Int) -> Data {
            var b: [UInt8] = Array("RIFF".utf8) + le(UInt32(36 + frames * 2)) + Array("WAVE".utf8)
            b += Array("fmt ".utf8) + le(UInt32(16)) + le(UInt16(1)) + le(UInt16(1)) + le(rate)
            b += le(rate &* 2) + le(UInt16(2)) + le(UInt16(16))
            b += Array("data".utf8) + le(UInt32(frames * 2)) + [UInt8](repeating: 1, count: frames * 2)
            return Data(b)
        }
        func caf(rate: Double, frames: Int) -> Data {
            var b: [UInt8] = Array("caff".utf8) + be(UInt16(1)) + be(UInt16(0))
            b += Array("desc".utf8) + be(Int64(32))
            b += be(rate.bitPattern) + Array("lpcm".utf8) + be(UInt32(2))
            b += be(UInt32(2)) + be(UInt32(1)) + be(UInt32(1)) + be(UInt32(16))
            b += Array("data".utf8) + be(Int64(4 + frames * 2)) + be(UInt32(0))
            return Data(b + [UInt8](repeating: 1, count: frames * 2))
        }
        func unreadable(_ work: @escaping @Sendable () async throws -> Void) -> String {
            do {
                try runBlocking(work)
                return "read"
            } catch ParakeetEngine.EngineError.unreadableAudio {
                return "unreadable"
            } catch {
                return "\(error)"
            }
        }
        try scratch("rate0") { dir in
            let files = [
                ("rate0.wav", wav(rate: 0, frames: 48_000)), ("rate0-empty.wav", wav(rate: 0, frames: 0)),
                ("rateNaN.caf", caf(rate: .nan, frames: 4_800)), ("rate0.caf", caf(rate: 0, frames: 4_800)),
                ("rateTiny.caf", caf(rate: 1e-12, frames: 4_800)), ("rateHuge.caf", caf(rate: 1e12, frames: 4_800)),
                ("ok.wav", wav(rate: 48_000, frames: 48_000)),
            ].map { name, bytes in
                let url = dir.appendingPathComponent(name)
                try? bytes.write(to: url)
                return url
            }
            c.expect(files.map { url in unreadable { try ParakeetEngine.probe(url) } },
                     ["unreadable", "unreadable", "unreadable", "unreadable", "unreadable", "unreadable", "read"],
                     "0 Hz: a 0 Hz, empty, NaN, 1e-12 Hz or 1e12 Hz header is unreadable audio to the engine, "
                        + "a 48 kHz one is read")
            let before = try Data(contentsOf: files[0])
            c.expect(Transcode.toAAC(files[0]), false, "0 Hz: compression declines it")
            c.expect(try Data(contentsOf: files[0]) == before, true, "0 Hz: and leaves the file as it was")
            c.expect(Transcode.toAAC(files[4]), false, "1e-12 Hz: compression declines it too")

            // The queue: a track no rate can be read from is as good as
            // missing, for good, rather than a failure retried every launch.
            struct Probing: TranscriptionEngine {
                var name: String { "probe" }
                var model: String { "probe" }
                func prepare() async throws {}
                func transcribe(_ audio: URL) async throws -> [TranscriptSegment] {
                    try ParakeetEngine.probe(audio)
                    return [.init(start: 0, end: 1, text: "Hello.")]
                }
                func release() async {}
            }
            func outcome(_ names: [String]) -> String {
                let meta = SessionMeta(tracks: names.map { .init(file: $0, speaker: "me", offsetMs: 0) })
                do {
                    let segments = try runBlocking {
                        try await TranscriptionCoordinator.segments(of: meta, in: dir, engine: Probing(), labeler: nil)
                    }
                    return "\(segments.count) segments"
                } catch let nothing as TranscriptionCoordinator.NothingTranscribed {
                    return nothing.forGood ? "untranscribable" : "retried"
                } catch {
                    return "\(error)"
                }
            }
            c.expect([["rate0.wav"], ["rateTiny.caf"], ["rate0.caf", "rateTiny.caf"], ["ok.wav"]].map(outcome),
                     ["untranscribable", "untranscribable", "untranscribable", "1 segments"],
                     "0 Hz and 1e-12 Hz: a session of such tracks is untranscribable, not retried at every launch; "
                        + "48 kHz transcribes")

            // The player: whatever length such a header makes, the clock
            // never gets it.
            let session = dir.appendingPathComponent("session")
            try FileManager.default.createDirectory(at: session, withIntermediateDirectories: true)
            try FileManager.default.copyItem(at: files[4], to: session.appendingPathComponent("mic.caf"))
            let duration = MainActor.assumeIsolated {
                let player = SessionPlayer()
                player.load(session)
                return player.duration
            }
            c.expect((0..<1e9).contains(duration), true, "1e-12 Hz: the player's length is one a clock can show")
        }
    }

    /// `allowsPro` reads the keychain once, not every 20 s: a write clears
    /// it, the lifetime ends it, and the clock still ends a trial without a
    /// read.
    private func licenceCache(_ c: Checks) {
        final class Reads: @unchecked Sendable { var count = 0 }
        let reads = Reads()
        let t0 = Date(timeIntervalSince1970: 1_800_000_000)
        let begun = t0.addingTimeInterval(-(Double(Trial.days) * 86_400 - 100))
        let cache = LicenceCache {
            reads.count += 1
            return (nil, begun)
        }
        c.expect(cache.entitlement(now: t0), .trial(daysLeft: 1), "licence cache: the first ask reads")
        c.expect([cache.entitlement(now: t0.addingTimeInterval(60)).allowsPro, reads.count == 1], [true, true],
                 "licence cache: the next one, a minute later, does not")
        c.expect([cache.entitlement(now: t0.addingTimeInterval(200)) == .free, reads.count == 1], [true, true],
                 "licence cache: a trial still ends on the clock, with nothing read")
        cache.invalidate()
        _ = cache.entitlement(now: t0.addingTimeInterval(210))
        c.expect(reads.count, 2, "licence cache: a licence or trial written is read at the next ask")
        _ = cache.entitlement(now: t0.addingTimeInterval(210 + LicenceCache.lifetime))
        c.expect(reads.count, 3, "licence cache: and anything changed outside the app within \(Int(LicenceCache.lifetime)) s")
        _ = cache.entitlement(now: t0)
        c.expect(reads.count, 4, "licence cache: a clock set back reads again, rather than never")
    }

    /// The look moved off the main thread and after the Pro check, and the
    /// nudge is the one it was: on the third look in a row, once a call,
    /// never while recording — a recording begun during the look included.
    private func meetingWatch(_ c: Checks) {
        final class Box: @unchecked Sendable {
            var pro = false, recording = false, looks = 0, asked = 0
            var signal = true, startRecordingOnLook: Int?
        }
        let box = Box()
        let zoom = MeetingDetector.Look(processes: [], capturing: ["us.zoom.xos"], meeting: nil)
        let quiet = MeetingDetector.Look(processes: [], capturing: [], meeting: nil)
        do {
            try withScratchConfig {
                try Config.set("meeting_reminders", to: true)
                let notified: [String?] = MainActor.assumeIsolated {
                    var notified: [String?] = []
                    let watcher = MeetingWatcher(interval: 3_600, allowsPro: { box.pro }) { _ in
                        box.looks += 1
                        if box.looks == box.startRecordingOnLook { box.recording = true }
                        return box.signal ? zoom : quiet
                    }
                    watcher.isRecording = { box.asked += 1; return box.recording }
                    watcher.withdraw = { _ in }
                    watcher.onMeetingDetected = { notified.append($0?.platform) }
                    // Each start ticks once; the look comes back on the main
                    // queue, where it asks whether a recording runs.
                    @MainActor func tick() {
                        let asked = box.asked
                        watcher.start()
                        let deadline = Date().addingTimeInterval(5)
                        while box.asked == asked, Date() < deadline {
                            RunLoop.main.run(mode: .default, before: Date().addingTimeInterval(0.01))
                        }
                    }
                    for _ in 0..<3 { watcher.start() }
                    notified.append(box.looks == 0 ? "free: no look" : "free: looked")
                    box.pro = true
                    for _ in 0..<2 { tick() }
                    notified.append("after two: \(box.looks)")
                    for _ in 0..<3 { tick() }
                    box.signal = false
                    tick()
                    box.signal = true
                    box.startRecordingOnLook = box.looks + 3
                    for _ in 0..<3 { tick() }
                    watcher.stop()
                    return notified
                }
                c.expect(notified, ["free: no look", "after two: 2", "us.zoom.xos"],
                         "meeting watch: no look without Pro; with it, a nudge on the third look, once a call,"
                            + " and none for a recording begun during the look")
            }
        } catch {
            c.expect("\(error)", "", "meeting watch: scratch config")
        }
    }

    /// Launched by launchd as the agent, there is nothing to hand off to, so
    /// the 75 ms `launchctl print` is skipped; any other launch still asks.
    private func launchedByAgent(_ c: Checks) {
        let cases: [[String: String]] = [
            ["XPC_SERVICE_NAME": LoginItem.label], ["XPC_SERVICE_NAME": "application.\(LoginItem.label).1234.5678"],
            ["XPC_SERVICE_NAME": "\(LoginItem.label).relaunch"], ["XPC_SERVICE_NAME": "0"], [:],
        ]
        c.expect(cases.map(Updater.launchedByAgent), [true, false, false, false, false],
                 "launch: only the agent's own job skips asking launchctl; Finder, Sparkle's relaunch and a terminal ask")
    }

    /// No section of the menu mixes rows with and without an image, in any
    /// state: macOS 26 indents a whole section's titles once one row has
    /// one, which left the state line and its neighbours over an empty
    /// column whenever a problem showed.
    private func menuSections(_ c: Checks) {
        let mixed: [String] = MainActor.assumeIsolated {
            let bar = MenuBarController(statusBar: nil)
            let now = Date()
            let problems = [
                Health.Problem(
                    id: "doctor.microphone", text: "Meetfacts can’t use the microphone", detail: "Allow it.",
                    settingsURL: AppLink.microphone, raisedAt: now),
                Health.Problem(id: "disk.space", text: "Only 1.2 GB of disk space left", raisedAt: now),
            ]
            var found: [String] = []
            for recording in [false, true] {
                bar.update(recording: recording, elapsed: recording ? "12:00" : nil, title: "Standup")
                for countdown in [nil, 30] {
                    bar.setAutoStop(countdown)
                    for transcription in [nil, "Transcribing Standup…", "Transcription failed"] {
                        bar.updateTranscription(
                            transcription, transcribing: transcription?.hasPrefix("Transcribing") == true,
                            canRetry: transcription == "Transcription failed")
                        for shown in [[], Array(problems.prefix(1)), problems] {
                            bar.setProblems(shown)
                            for off in [false, true] {
                                bar.showNotificationsOff(off, neverAnswered: false)
                                for row in [
                                    nil,
                                    LicenceMenuRow(title: "Trial ends in 2 days", detail: LicenceStore.trialHintDetail, trial: true),
                                    LicenceMenuRow(title: LicenceStore.proIsOffTitle, detail: "Offline too long.", trial: false),
                                ] {
                                    bar.show(row)
                                    found += MenuBarController.mixedSections(in: bar.menu).map {
                                        "recording \(recording), \(shown.count) problems: \($0)"
                                    }
                                }
                            }
                        }
                    }
                }
            }
            bar.setUpdateAvailable("9.9")
            found += MenuBarController.mixedSections(in: bar.menu).map { "update: \($0)" }
            let mics = NSMenu()
            bar.fillMicMenu(mics, mics: [], configured: "unplugged")
            found += MenuBarController.mixedSections(in: mics).map { "microphones: \($0)" }
            return found
        }
        c.expect(mixed, [], "menu: every section's rows all have an image or none does, in every state")
        let walked: [[String]] = MainActor.assumeIsolated {
            let menu = NSMenu()
            menu.addItem(withTitle: "Idle", action: nil, keyEquivalent: "")
            menu.addItem(withTitle: "Microphone denied", action: nil, keyEquivalent: "").image =
                MenuBarController.warningImage(.critical)
            menu.addItem(.separator())
            menu.addItem(withTitle: "Start Recording", action: nil, keyEquivalent: "")
            return MenuBarController.mixedSections(in: menu)
        }
        c.expect(walked, [["Idle", "⚠ Microphone denied"]], "menu: and the walk finds the mix it looks for")
    }

    /// Free space is asked of the volume every five minutes, or at every
    /// check once near the warning: each ask logs about 190 lines.
    private func freeSpace(_ c: Checks) {
        let far = 10 * AppController.lowDiskBytes, near = 3 * AppController.lowDiskBytes / 2
        c.expect([AppController.capacityDue(lastBytes: nil, age: 0),
                  AppController.capacityDue(lastBytes: far, age: 299), AppController.capacityDue(lastBytes: far, age: 300),
                  AppController.capacityDue(lastBytes: near, age: 29), AppController.capacityDue(lastBytes: near, age: 30),
                  AppController.capacityDue(lastBytes: AppController.lowDiskBytes / 2, age: 30)],
                 [true, false, true, false, true, true],
                 "free space: asked again after five minutes, after 30 s near the warning, and always after no answer")
    }

    /// MEETFACTS_SPEAKERS points the registry somewhere disposable, and
    /// nothing is migrated into it from the real voice prints.
    private func speakerOverride(_ c: Checks) {
        c.expect([SpeakerRegistry.migrationSource(["MEETFACTS_SPEAKERS": "/tmp/voices.json"]),
                  SpeakerRegistry.migrationSource(["MEETFACTS_SPEAKERS": ""]), SpeakerRegistry.migrationSource([:])],
                 [nil, SpeakerRegistry.legacyURL, SpeakerRegistry.legacyURL],
                 "speakers: an override migrates nothing; an empty or absent one migrates as before")
    }

    /// The run's defaults suites live in a folder of the run's own, never in
    /// ~/Library/Preferences, which is what `defaults domains` lists.
    private func scratchDefaults(_ c: Checks) {
        let fm = FileManager.default
        let defaults = SelfTest.scratchDefaults()
        let suite = URL(fileURLWithPath: SelfTest.scratchSuites.last ?? "")
        defaults.set(19, forKey: "probe")
        CFPreferencesAppSynchronize(suite.path as CFString)
        let kept = [defaults.integer(forKey: "probe"), fm.fileExists(atPath: suite.path + ".plist") ? 1 : 0]
        SelfTest.removeScratchDefaults()
        let listed = fm.homeDirectoryForCurrentUser.appendingPathComponent("Library/Preferences/\(suite.lastPathComponent).plist")
        c.expect(kept + [fm.fileExists(atPath: SelfTest.scratchPreferences.path) ? 1 : 0, fm.fileExists(atPath: listed.path) ? 1 : 0],
                 [19, 1, 0, 0], "defaults: a check's suite is a file in the run's folder, gone with it, and never a domain")
    }

    /// VoiceOver hears a recording start and stop, the countdown and a new
    /// problem, once each: never a tick, never a flap. The consent panel
    /// says its question and stays while VoiceOver runs.
    private func spokenAloud(_ c: Checks) {
        let steps: [(String, String, String)] = MainActor.assumeIsolated {
            var out: [(String, String, String)] = []
            func note(_ actual: Any?, _ expected: Any?, _ label: String) {
                out.append(("\(actual.map { "\($0)" } ?? "nil")", "\(expected.map { "\($0)" } ?? "nil")", label))
            }
            var menu = MenuAnnouncer()
            note([menu.phase(.idle), menu.phase(.starting), menu.phase(.recording), menu.phase(.recording),
                  menu.phase(.recording), menu.phase(.idle, lasted: 754), menu.phase(.idle)].map { $0 ?? "-" },
                 ["-", "Starting recording", "Recording", "-", "-", "Recording stopped, 12 minutes", "-"],
                 "spoken: starting, recording and stopped with its length, once each; the ticks between say nothing")
            note([menu.phase(.starting), menu.phase(.idle)].map { $0 ?? "-" }, ["Starting recording", "-"],
                 "spoken: a failed start leaves it to the problem row")
            note([0.4, 40, 60, 119, 3_600, 3_660, 7_380].map(MenuAnnouncer.spoken),
                 ["0 seconds", "40 seconds", "1 minute", "1 minute", "1 hour", "1 hour 1 minute", "2 hours 3 minutes"],
                 "spoken: a length in words, never “12:34”, which reads as a time of day")
            let countdown = [nil, 60, 59, 58, nil, nil, 60].map { menu.countdown($0) != nil }
            note(countdown, [false, true, false, false, false, false, true],
                 "spoken: the auto-stop countdown when it begins, not every second of it")
            var fresh = MenuAnnouncer()
            note(menu.countdown(nil) == nil && fresh.countdown(60)?.contains("Keep Recording") == true, true,
                 "spoken: and it says how to keep recording")

            var clock = Date(timeIntervalSince1970: 1_800_000_000)
            var deferring = false
            var changes = 0
            let health = Health(deferring: { _ in deferring }, now: { clock }) { _ in }
            health.onChange = { changes += 1 }
            var said = MenuAnnouncer()
            health.report("rec.mic.zeros", "Jabra is sending no signal")
            note(said.problems(health.problems), "Meetfacts: Jabra is sending no signal", "spoken: a problem as it alerts")
            health.report("rec.mic.zeros", "Jabra Link 390 is sending no signal")
            note(said.problems(health.problems), nil, "spoken: reworded, it is not said again")
            clock.addTimeInterval(10)
            health.clear("rec.mic.zeros")
            _ = said.problems(health.problems)
            health.report("rec.mic.zeros", "Jabra is sending no signal")
            note(said.problems(health.problems), nil, "spoken: a flap's quiet return is not said, as it is not alerted")
            deferring = true
            health.report("doctor.microphone", "Meetfacts can’t use the microphone")
            note(said.problems(health.problems), nil, "spoken: held back while the alert is")
            deferring = false
            let before = changes
            health.releaseDeferred()
            note(changes - before, 1, "spoken: a released alert tells the menu")
            note(said.problems(health.problems), "Meetfacts: Meetfacts can’t use the microphone",
                 "spoken: and is said when it goes out")
            health.releaseDeferred()
            note(changes - before, 1, "spoken: nothing released, nothing changed")

            note([ConsentPanel.autoCloseDelay(voiceOver: false), ConsentPanel.autoCloseDelay(voiceOver: true)].map {
                $0.map { "\($0)" } ?? "-"
            }, ["\(Duration.seconds(10))", "-"], "consent: closes itself after 10 s, never while VoiceOver runs")
            note(ConsentPanel.recordingAnnouncement(.deSie), "Meetfacts is recording. Ask: Die Aufnahme läuft – sind alle einverstanden?",
                 "consent: the switch to recording says the question to ask")
            return out
        }
        for (actual, expected, label) in steps { c.expect(actual, expected, label) }
    }

    /// The round's seams: a lobby's end is not news, a recording sleep
    /// ended offers the next, a session in an old folder opens in Finder,
    /// and every Start/Stop is the menu's button.
    private func seams(_ c: Checks) {
        let steps: [(String, String, String)] = MainActor.assumeIsolated {
            var out: [(String, String, String)] = []
            func note(_ actual: Any?, _ expected: Any?, _ label: String) {
                out.append(("\(actual.map { "\($0)" } ?? "nil")", "\(expected.map { "\($0)" } ?? "nil")", label))
            }
            var clock = Date(timeIntervalSince1970: 1_800_000_000)
            var alerts: [Health.Alert] = []
            let health = Health(deferring: { _ in false }, now: { clock }) { alerts.append($0) }
            let lobby = OneSideMissing.words(heardThisRecording: false, workedOnThisMac: true, leftOut: nil)
            for (id, text) in [(lobby.id, lobby.text), ("rec.mic.zeros", "Jabra is sending no signal"),
                               ("disk.space", "Only 1.2 GB of disk space left"),
                               ("doctor.microphone", "Meetfacts can’t use the microphone")] {
                health.report(id, text)
            }
            clock.addTimeInterval(120)
            alerts = []
            AppController.otherSideHeard(health)
            note(alerts.count, 0, "lobby: they joined — the warning goes with no second notice")
            note(health.problems.contains { $0.id == lobby.id }, false, "lobby: and is gone from the menu")
            let permission = OneSideMissing.words(heardThisRecording: false, workedOnThisMac: false, leftOut: nil)
            health.report(permission.id, permission.text)
            clock.addTimeInterval(120)
            AppController.otherSideHeard(health)
            note(alerts.last?.title, "Meetfacts — Your call’s audio is recording",
                 "lobby: a missing side that was the permission still says it is back")

            let stopped = AppController.sleepNotice(.stopped(minutes: 20), title: "Standup")
            note(stopped?.category, Notifications.Meeting.category,
                 "sleep: the notice that a sleep ended the recording carries Start Recording")
            note(stopped?.body.hasSuffix("Start a new recording for what’s next.") == true
                    && AppController.sleepNotice(.paused(minutes: 3), title: "Standup")?.category == nil
                    && AppController.sleepNotice(.carryOn, title: "Standup") == nil, true,
                 "sleep: a pause has no button, and a moment's sleep no notice")

            let root = URL(fileURLWithPath: "/Users/someone/Recordings", isDirectory: true)
            let here = AppController.sessionDir("/Users/someone/Recordings/2026-11-06 10-00", root: root)!
            let old = AppController.sessionDir("/Volumes/Old/Recordings/2026-10-01 09-00", root: root)!
            let named = AppController.sessionDir("2026-11-05 15-30", root: root)!
            note([here, named, old].map { AppController.inLibrary($0, root: root) }, [true, true, false],
                 "old folder: a session in this folder opens in the library, one in an earlier folder in Finder")
            note(AppController.inLibrary(here, root: URL(fileURLWithPath: "/Users/someone/Recordings/")), true,
                 "old folder: whatever the slash at the end of the folder's path")

            note([(false, false), (true, false), (false, true), (true, true)]
                .map { "\(AppController.toggling(recording: $0.0, starting: $0.1))" },
                 ["start", "stop", "stopOnceStarted", "stopOnceStarted"],
                 "toggle: start when idle, stop when recording, and a Stop during a start kept until it runs")
            // An intent presses only through `toggling`, so Start never opens
            // a second recording and Stop during a start is kept, not lost.
            // The empty library's Start Recording is the same Start: a second
            // click while the mic prompt is up must not stop the meeting.
            note([(true, false), (true, true), (false, true), (false, false)]
                .map { RecordingIntents.presses(start: $0.0, recordingOrStarting: $0.1) },
                 [true, false, true, false],
                 "intents and the empty library: Start presses only while idle — never a Stop during a start — "
                    + "Stop only while recording or starting")
            note([IntentsMetadata.objects(beside: "/Users/someone/meetfacts/.build/out/Products/Release/meetfacts")?.path,
                  IntentsMetadata.objects(beside: "/Applications/meetfacts.app/Contents/MacOS/meetfacts")?.path],
                 ["/Users/someone/meetfacts/.build/out/Intermediates.noindex/meetfacts.build/Release/meetfacts-p.build/"
                    + "Objects-normal/arm64", nil],
                 "intents: their metadata is built from the objects beside a checkout's binary, and only there")
            return out
        }
        for (actual, expected, label) in steps { c.expect(actual, expected, label) }
    }

    /// The policy: alert when raised unless deferred, then once the
    /// deferral ends; "resolved" only after a minute, and once per recording;
    /// a return is quiet until the problem has stayed clear for 5 min, unless
    /// the last word was "resolved", and a quiet return that lasts 5 min is
    /// announced after all — a minute, when it leaves the meeting unrecorded.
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

        tick(4 * 60)
        health.report(mic, jabra)
        note(alerts.count, 1, "policy: back 4 min after an announced flap, quietly")
        note(health.problems.map(\.id), [mic], "policy: but the menu shows it")
        tick(59)
        health.releaseDeferred()
        note(alerts.count, 1, "policy: a quiet return under a minute old stays quiet: the last word was the alarm")
        tick(1)
        health.releaseDeferred()
        note(alerts.count, 2, "policy: a quiet return of a mic sending nothing is announced on the timer after a minute")
        tick(4 * 60)
        health.releaseDeferred()
        note(alerts.count, 2, "policy: and only once")
        tick(60)
        health.clear(mic, resolved: back)
        note(alerts.last?.title, "Meetfacts — \(back)", "policy: active 60 s and announced, resolved is said")

        tick(30)
        health.report(mic, jabra)
        note(alerts.count, 4, "policy: back 30 s after \"resolved\", it alerts: the last word must not stay \"all clear\"")
        // A flapping headset: down and up every half minute, for 20 min.
        for _ in 0..<20 {
            tick(30)
            health.clear(mic, resolved: back)
            tick(30)
            health.report(mic, jabra)
            health.releaseDeferred()
        }
        note(alerts.count, 4, "policy: a flap after that stays one alarm, and \"resolved\" is said once per recording")
        tick(30)
        health.clear(mic, resolved: back)
        tick(5 * 60 - 1)
        health.report(mic, jabra)
        note(alerts.count, 4, "policy: still quiet just inside 5 min of the last clear")
        tick(30)
        health.clear(mic, resolved: back)
        tick(5 * 60)
        health.report(mic, jabra)
        note(alerts.count, 5, "policy: and news once it has stayed clear for 5 min")
        tick(60)
        health.clear(mic, resolved: back)
        note(alerts.count, 5, "policy: its end, in the same recording, is not said a second time")
        let base = alerts.count

        deferring = true
        health.report("doctor.microphone", "Meetfacts can’t use the microphone")
        note(alerts.count, base, "policy: held back while deferring")
        note(health.problems.contains { $0.id == "doctor.microphone" }, true, "policy: but the menu shows it")
        health.releaseDeferred()
        note(alerts.count, base, "policy: not released while the deferral lasts")
        health.report("rec.start", "Recording didn’t start")
        tick(10)
        health.clear("rec.start", resolved: "Recording works")
        deferring = false
        health.releaseDeferred()
        note(alerts.map(\.title).suffix(1), ["Meetfacts — Meetfacts can’t use the microphone"],
             "policy: when it ends, what is still active alerts once; what cleared meanwhile does not")
        health.releaseDeferred()
        note(alerts.count, base + 1, "policy: and only once")
        health.report("rec.start", "Recording didn’t start")
        note(alerts.count, base + 2, "policy: a clear of a never-announced problem starts no cooldown")

        health.report("disk.space", "Only 1.2 GB of disk space left")
        note(alerts.last?.link, AppLink.menu, "policy: a problem with nowhere to go opens the menu")

        let tap = "rec.system.stopped", stopped = "Other apps’ audio stopped recording"
        health.report(tap, stopped)
        tick(10)
        health.clear(tap)
        health.report(tap, stopped)
        note(alerts.count, base + 4, "policy: (a flap: quiet)")
        health.clearAll("rec.")
        health.report(tap, stopped)
        note(alerts.count, base + 5, "policy: a stopped recording's problems carry no cooldown into the next")

        note(["doctor.microphone", "disk.space", "rec.mic.stopped", "rec.start"]
            .map { AppController.holdsAlert($0, onboarding: true, undecided: false) },
             [true, true, false, false], "policy: onboarding never holds a recording's own problems")
        note(AppController.holdsAlert("rec.mic.stopped", onboarding: false, undecided: true), true,
             "policy: an undecided permission holds everything, for its limited while")
    }

    /// "You are not being recorded" first; within a severity, oldest first.
    @MainActor
    private func problemOrder(_ note: (Any?, Any?, String) -> Void) {
        let health = Health { _, _ in }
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
        jobs = TranscriptionCoordinator.activity(queued: [next], summaries: [later], current: nil, summarizing: false)
        c.expect([ask(next), ask(later)], [.queued, .summarizing],
                 "activity: a summary waiting to be written again is summarizing, not queued for a transcript it has")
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
        enum Condense: Sendable { case shrinks, grows, barely, outOfRoom }
        struct Scripted: SummaryEngine {
            let condensing: Condense
            var name: String { "scripted" }
            var contextBudget: Int { 2_000 }
            func availability() async -> SummaryAvailability { .available }
            func condense(_ text: String, notes: MeetingNotes?) async throws -> String {
                switch condensing {
                case .shrinks: "NOTE \(text.count)"
                case .grows: text + text
                case .barely: "NOTE " + text.prefix(text.count * 9 / 10)
                case .outOfRoom: throw SummaryError.ranOutOfRoom
                }
            }
            func summarize(
                _ text: String, context: MeetingContext?, template: SummaryTemplate, notes: MeetingNotes?
            ) async throws -> MeetingSummary {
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
        var failed: String?
        do { _ = try run(.outOfRoom, 300) } catch { failed = SessionStore.summaryFailure(error) }
        c.expect(failed, SessionStore.summaryFailure(SummaryError.ranOutOfRoom),
                 "coverage: a part whose notes ran out of room fails the summary, saying so — never counted as covered")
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
    /// A scope that leaves the call out, and never heard on a Mac that never
    /// recorded system audio, are said in a minute; never heard where it has
    /// worked waits 3 min, talking or not; heard, then quiet, waits 3 min and
    /// never while you are the one talking.
    private func oneSideMissing(_ c: Checks) {
        /// A call on since `call` s ago; the system track silent `silent` s;
        /// the mic talking for `talked` s of the quiet.
        func them(_ silent: TimeInterval, heard: Bool = false, talked: TimeInterval = 0, call: TimeInterval? = 3_600,
                  stalled: TimeInterval = 0, worked: Bool = false, leftOut: Bool = false) -> Bool {
            let now: TimeInterval = 10_000
            return OneSideMissing.them(.init(
                now: now, callSince: call.map { now - $0 }, micSoundAtCall: 0, systemSilentFor: silent,
                systemStalled: stalled, systemHeard: heard, workedOnThisMac: worked, scopeLeavesOutCall: leftOut,
                micSound: 500 + talked, micSoundAtSystemSignal: 500))
        }
        c.expect([them(61, worked: true), them(179, worked: true), them(181, worked: true)], [false, false, true],
                 "one side: never heard, but system audio has worked here — a lobby waits 3 min")
        c.expect([them(179, talked: 150, worked: true), them(181, talked: 150, worked: true),
                  them(3_000, talked: 2_700, worked: true)], [false, true, true],
                 "one side: never heard in a two-way call you talk through — still said at 3 min (a permission "
                    + "macOS reset), the talking check is only for a track that went quiet")
        c.expect([them(59, worked: true, leftOut: true), them(61, worked: true, leftOut: true),
                  them(61, heard: true, talked: 61, worked: true, leftOut: true)], [false, true, true],
                 "one side: a scope that leaves the call app out is certain — said at a minute, before any lobby "
                    + "rule, talking or not")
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

    // MARK: - Round 3

    /// A temporary folder, removed after `body`.
    private func scratch(_ name: String, _ body: (URL) throws -> Void) throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("meetfacts-\(name)-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        try body(dir)
    }

    /// Half a second of tone (or `frames` of it) as a recording writes it:
    /// 16-bit LPCM in CAF, at 16 kHz.
    private func writeLPCM(_ url: URL, frames: AVAudioFrameCount = 8_000) throws {
        let format = AVAudioFormat(standardFormatWithSampleRate: 16_000, channels: 1)!
        let settings: [String: Any] = [
            AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: 16_000.0, AVNumberOfChannelsKey: 1,
            AVLinearPCMBitDepthKey: 16, AVLinearPCMIsFloatKey: false, AVLinearPCMIsBigEndianKey: false,
        ]
        let file = try AVAudioFile(forWriting: url, settings: settings, commonFormat: .pcmFormatFloat32, interleaved: false)
        let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frames)!
        buffer.frameLength = frames
        for i in 0..<Int(frames) { buffer.floatChannelData![0][i] = 0.2 * sin(Float(i) * 0.1) }
        try file.write(from: buffer)
    }

    private func isAAC(_ url: URL) -> Bool {
        ((try? AVAudioFile(forReading: url))?.fileFormat.settings[AVFormatIDKey] as? NSNumber)?.uint32Value
            == kAudioFormatMPEG4AAC
    }

    private func meta(_ dir: URL) -> [String: Any]? {
        (try? Data(contentsOf: dir.appendingPathComponent("meta.json")))
            .flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }
    }

    /// Every quit stops and saves the recording first, and stopping is the
    /// quick half only: tracks closed and meta.json written, compression left
    /// to the queue. An update's relaunch waits for the recording to stop.
    private func quitAndStop(_ c: Checks) throws {
        try scratch("stop") { root in
            // Never started, so no device is opened.
            let session = try RecordingSession(root: root, consent: nil)
            let track = session.dir.appendingPathComponent("mic.caf")
            try writeLPCM(track)
            let later = Date().addingTimeInterval(2 * TranscriptionCoordinator.liveWindow)
            c.expect(TranscriptionCoordinator.isLive(session.dir, now: later), true,
                     "live: a recording holds its folder locked from the moment it is made")
            session.sleptSeconds = 600
            session.stop(endedAt: session.startedAt.addingTimeInterval(1_000), endedClock: session.startedClock + 1_000)
            c.expect([TranscriptionCoordinator.isLive(session.dir, now: later),
                      FileManager.default.fileExists(atPath: session.dir.appendingPathComponent(RecordingSession.liveMarker).path)],
                     [false, false], "live: and lets go, marker and all, once meta.json is written")
            let written = meta(session.dir)
            c.expect(written?["compressed"] as? Bool, false,
                     "stop: meta.json is written at once, and says the tracks still want compressing")
            c.expect(isAAC(track), false, "stop: the tracks are not compressed on the way out — the app never freezes")
            c.expect(written?["duration_seconds"] as? Int, 400, "stop: the length leaves out the time asleep")
            c.expect(written?["slept_seconds"] as? Int, 600, "stop: and records the sleep")
            c.expect(TranscriptionCoordinator.uncompressed(in: root, skipping: []).map(\.lastPathComponent),
                     [session.dir.lastPathComponent], "stop: with transcription off, the next launch finds it to compress")
            TranscriptionCoordinator.compressIfPending(in: session.dir)
            c.expect([isAAC(track), meta(session.dir)?["compressed"] as? Bool == true], [true, true],
                     "stop: the queue compresses before transcribing, then says so")
            let encoded = try Data(contentsOf: track)
            RecordingSession.compressTracks(in: session.dir)
            c.expect(try Data(contentsOf: track) == encoded, true,
                     "stop: a track already AAC (a quit before meta.json said so) is not encoded twice")
        }
        // Made on the main actor, checked off it, as in the health section.
        let update: [String] = MainActor.assumeIsolated {
            let updater = Updater()
            var recording = true, installs = 0
            updater.isRecording = { recording }
            let held = updater.postpone { installs += 1 }
            updater.recordingStopped()
            let whileRecording = installs
            recording = false
            updater.recordingStopped()
            updater.recordingStopped()
            return ["\(held)", "\(whileRecording)", "\(installs)", "\(updater.postpone {})"]
        }
        c.expect(update, ["true", "0", "1", "false"],
                 "update: a relaunch waits while recording, even past a stop a back-to-back recording followed; "
                    + "installs once it stops, once; and goes at once with nothing recording")
        let failedStart: [Int] = MainActor.assumeIsolated {
            let updater = Updater()
            var starting = true, installs = 0
            updater.isRecording = { starting }
            _ = updater.postpone { installs += 1 }
            let held = installs
            starting = false
            updater.recordingStopped()
            return [held, installs]
        }
        c.expect(failedStart, [0, 1],
                 "update: a relaunch held for a start that then failed goes ahead, not at some later recording's stop")
    }

    /// Mid-run, a folder without meta.json is a recording, not a crash: it
    /// is neither rebuilt nor queued. At launch, crashed ones are rebuilt and
    /// compressed; a summary a crash cut short is queued again.
    private func resumeSkips(_ c: Checks) throws {
        try scratch("resume") { root in
            let fm = FileManager.default
            func folder(_ name: String, _ files: [String], meta: Bool = false) throws -> URL {
                let dir = root.appendingPathComponent(name, isDirectory: true)
                try fm.createDirectory(at: dir, withIntermediateDirectories: true)
                try writeLPCM(dir.appendingPathComponent("mic.caf"))
                if meta {
                    try JSONSerialization.data(withJSONObject: ["files": ["mic": "mic.caf"], "compressed": false])
                        .write(to: dir.appendingPathComponent("meta.json"))
                }
                for file in files { try Data("{}".utf8).write(to: dir.appendingPathComponent(file)) }
                return dir
            }
            let crashed = try folder("2026.11.06-0900", [])
            let stopped = try folder("2026.11.06-1000", [], meta: true)
            _ = try folder("2026.11.06-1100", ["transcript.json"], meta: true)
            _ = try folder("2026.11.06-1200", ["transcript.json", TranscriptionCoordinator.summaryPending], meta: true)
            _ = try folder("2026.11.06-1300", ["transcript.json", "summary.json", TranscriptionCoordinator.summaryPending],
                           meta: true)
            let live = try folder("2026.11.06-1400", [])
            let hopeless = try folder("2026.11.06-1500", [TranscriptionCoordinator.untranscribable], meta: true)
            func names(_ dirs: [URL]) -> [String] { dirs.map(\.lastPathComponent) }

            let midRun = TranscriptionCoordinator.pending(in: root, recover: false, skipping: [live])
            c.expect(names(midRun.transcribe), ["2026.11.06-1000"],
                     "resume after a model install: only stopped sessions, never the one recording")
            try fm.removeItem(at: hopeless.appendingPathComponent(TranscriptionCoordinator.untranscribable))
            c.expect(names(TranscriptionCoordinator.pending(in: root, recover: false, skipping: [live]).transcribe),
                     ["2026.11.06-1000", "2026.11.06-1500"],
                     "resume: a session no track of which could be transcribed is not failed again at every launch — "
                        + "only once Retry has cleared its mark")
            try fm.removeItem(at: hopeless)
            c.expect([crashed, live].map { fm.fileExists(atPath: $0.appendingPathComponent("meta.json").path) },
                     [false, false], "resume after a model install: no meta.json is rebuilt for a live folder")
            c.expect(names(midRun.summarize), ["2026.11.06-1200"],
                     "resume: a transcript whose summary was cut short is summarized again, a finished one is not")
            c.expect(names(TranscriptionCoordinator.pending(in: root, recover: false, skipping: [stopped]).transcribe), [],
                     "resume: a skipped folder is never queued, meta.json or not")

            let fresh = TranscriptionCoordinator.pending(in: root, recover: true, skipping: [live])
            c.expect([names(fresh.live), names(fresh.transcribe)], [["2026.11.06-0900"], ["2026.11.06-1000"]],
                     "resume at launch: a folder whose track was written within the minute is left as live, for now")
            c.expect(isAAC(crashed.appendingPathComponent("mic.caf")) || meta(crashed) != nil, false,
                     "resume at launch: and neither rebuilt nor compressed")
            // Another copy's recording, as `meetfacts run` from a terminal holds it.
            let other = try folder("2026.11.06-1600", [])
            let held = RecordingSession.lockLive(other)
            let later = Date().addingTimeInterval(2 * TranscriptionCoordinator.liveWindow)
            let launch = TranscriptionCoordinator.pending(in: root, recover: true, skipping: [live], now: later)
            c.expect(names(launch.transcribe), ["2026.11.06-0900", "2026.11.06-1000"],
                     "resume at launch: a crashed session is rebuilt and queued, oldest first")
            c.expect([isAAC(crashed.appendingPathComponent("mic.caf")), meta(crashed)?["compressed"] as? Bool == true],
                     [true, true], "resume at launch: and its tracks compressed, not left at a gigabyte an hour")
            c.expect(isAAC(live.appendingPathComponent("mic.caf")) || meta(live) != nil, false,
                     "resume at launch: a skipped folder is left exactly as it was")
            c.expect([held >= 0, names(launch.live) == ["2026.11.06-1600"],
                      isAAC(other.appendingPathComponent("mic.caf")) || meta(other) != nil], [true, true, false],
                     "resume at launch: a folder another recording holds locked is live however old its tracks — "
                        + "never compressed from under the writer")
            close(held)
            let free = TranscriptionCoordinator.pending(in: root, recover: true, skipping: [live], now: later)
            c.expect(names(free.transcribe).contains("2026.11.06-1600") && free.live.isEmpty, true,
                     "resume at launch: once nothing holds it, it is a crashed session like any other")
            let cut = root.appendingPathComponent("2026.11.06-1200")
            c.expect(TranscriptionCoordinator.summaryCutShort(cut), true, "resume: the cut-short summary is still owed")
            try Data("{}".utf8).write(to: cut.appendingPathComponent("summary.json"))
            c.expect(TranscriptionCoordinator.summaryCutShort(cut), false,
                     "resume: and not once one was written meanwhile — queued twice, it runs once")
            try fm.removeItem(at: stopped)
            c.expect(TranscriptionCoordinator.exists(stopped), false,
                     "a queued folder that was trashed is skipped, with no failure and no Retry")
        }
    }

    /// A recordings folder changed in Settings: the folders sessions were
    /// made in before are still scanned at launch, and a notification finds
    /// its session by path, wherever the folder is now.
    private func oldRoots(_ c: Checks) throws {
        let defaults = SelfTest.scratchDefaults()
        try scratch("roots") { base in
            let old = base.appendingPathComponent("Old", isDirectory: true)
            let new = base.appendingPathComponent("New", isDirectory: true)
            func roots(_ current: URL) -> [String] { Config.recordingRoots(current: current, defaults).map(\.lastPathComponent) }
            c.expect(roots(new), ["New"], "roots: nothing remembered — the current folder only")
            Config.rememberRoot(old, defaults)
            c.expect(roots(new), ["New", "Old"], "roots: after a change of folder, the last one is scanned too")
            Config.rememberRoot(new, defaults)
            Config.rememberRoot(URL(fileURLWithPath: old.path + "/"), defaults)
            c.expect(roots(base.appendingPathComponent("Other")), ["Other", "Old", "New"],
                     "roots: newest first, each folder once however it is spelled")
            for i in 0..<9 { Config.rememberRoot(base.appendingPathComponent("R\(i)"), defaults) }
            c.expect(roots(base.appendingPathComponent("R8")), ["R8", "R7", "R6", "R5", "R4"],
                     "roots: only the last \(Config.rootsKept) are kept")

            Config.rememberRoot(old, defaults)
            let queued = old.appendingPathComponent("2026.11.06-0900", isDirectory: true)
            try FileManager.default.createDirectory(at: queued, withIntermediateDirectories: true)
            try writeLPCM(queued.appendingPathComponent("mic.caf"))
            try JSONSerialization.data(withJSONObject: ["files": ["mic": "mic.caf"], "compressed": false])
                .write(to: queued.appendingPathComponent("meta.json"))
            let found = Config.recordingRoots(current: new, defaults)
                .flatMap { TranscriptionCoordinator.pending(in: $0, recover: true, skipping: []).transcribe }
            c.expect(found.map { $0.standardizedFileURL.path }, [queued.standardizedFileURL.path],
                     "roots: a session left queued in the last folder is found at launch and finished there")
            c.expect([AppController.sessionDir(queued.path, root: new), AppController.sessionDir("2026.11.06-1000", root: new)]
                        .map { $0?.standardizedFileURL.path },
                     [queued.standardizedFileURL.path, new.appendingPathComponent("2026.11.06-1000").standardizedFileURL.path],
                     "roots: a notification's Retry finds its session by path in the old folder; an older one by name")
        }
    }

    /// No track transcribed is a failure to retry, and so is a failed track
    /// beside silent ones; tracks that transcribed and held no speech are a
    /// transcript with nothing said, which gets no banner and no summary.
    private func nothingTranscribed(_ c: Checks) throws {
        /// Throws for the files in `failing`, says a line for those in `speaking`.
        struct Stub: TranscriptionEngine {
            var failing: Set<String> = []
            var speaking: Set<String> = []
            var name: String { "stub" }
            var model: String { "stub" }
            func prepare() async throws {}
            func transcribe(_ audio: URL) async throws -> [TranscriptSegment] {
                if failing.contains(audio.lastPathComponent) { throw CocoaError(.fileReadCorruptFile) }
                return speaking.contains(audio.lastPathComponent) ? [.init(start: 0, end: 1, text: "Hello.")] : []
            }
            func release() async {}
        }
        try scratch("tracks") { dir in
            for name in ["mic.caf", "system.caf"] { try Data(repeating: 7, count: 64).write(to: dir.appendingPathComponent(name)) }
            let both = SessionMeta(tracks: [.init(file: "mic.caf", speaker: "me", offsetMs: 0),
                                            .init(file: "system.caf", speaker: "them", offsetMs: 0)])
            func outcome(_ meta: SessionMeta, _ engine: Stub) -> String {
                do {
                    let segments = try runBlocking {
                        try await TranscriptionCoordinator.segments(of: meta, in: dir, engine: engine, labeler: nil)
                    }
                    return "\(segments.count) segments"
                } catch let nothing as TranscriptionCoordinator.NothingTranscribed {
                    return nothing.forGood ? "nothing transcribed, for good" : "nothing transcribed"
                } catch {
                    return "\(error)"
                }
            }
            c.expect(outcome(both, Stub(failing: ["mic.caf", "system.caf"])), "nothing transcribed, for good",
                     "transcribe: every track failing is a failure, not an empty transcript saved as done — and, "
                        + "neither being audio, one no launch retries")
            let missing = SessionMeta(tracks: [.init(file: "gone.caf", speaker: "me", offsetMs: 0)])
            c.expect(outcome(missing, Stub()), "nothing transcribed, for good", "transcribe: and so is no track there at all")
            c.expect(outcome(both, Stub()), "0 segments",
                     "transcribe: tracks that transcribed with nobody speaking are a transcript (“Nothing was said”)")
            c.expect(outcome(both, Stub(failing: ["mic.caf"])), "nothing transcribed",
                     "transcribe: in person, the mic failing beside a silent system track is a failure to retry, "
                        + "not “Nothing was said”")
            c.expect(outcome(both, Stub(failing: ["mic.caf"], speaking: ["system.caf"])), "1 segments",
                     "transcribe: a failed track beside one with speech costs only its own part")
            try writeLPCM(dir.appendingPathComponent("short.caf"), frames: 1_600)
            let short = SessionMeta(tracks: [.init(file: "short.caf", speaker: "me", offsetMs: 0)])
            c.expect(outcome(short, Stub(failing: ["short.caf"])), "0 segments",
                     "transcribe: a track too short for a word (0.1 s) is nobody speaking, not a failure every launch")
            try writeLPCM(dir.appendingPathComponent("tone.caf"))
            let readable = SessionMeta(tracks: [.init(file: "tone.caf", speaker: "me", offsetMs: 0)])
            c.expect(outcome(readable, Stub(failing: ["tone.caf"])), "nothing transcribed",
                     "transcribe: the engine failing on audio that opens fine may be the engine's fault — tried again at launch")
        }
        c.expect([0, 1].map(TranscriptionCoordinator.followsUp), [false, true],
                 "transcribe: nothing said — no “Transcript ready” and no automatic summary; one line said — both")
    }

    /// Sleep while recording is counted, said, and after 15 minutes ends it.
    private func sleepSpan(_ c: Checks) {
        c.expect([59, 60, 14 * 60 + 59, 15 * 60, 9 * 3600].map(AppController.afterSleep),
                 [.carryOn, .paused(minutes: 1), .paused(minutes: 15), .stopped(minutes: 15), .stopped(minutes: 540)],
                 "sleep: under a minute counted, then “paused (N min)”, from 15 min the recording stops at the sleep")
        let lines = RecordingSession.shortfalls(
            duration: 1_800, micHeard: true, micMissing: 0, systemHeard: true, writeError: nil, slept: 420)
        c.expect(lines, ["Nothing was recorded for about 7 min while your Mac was asleep."],
                 "sleep: the end-of-meeting shortfalls count it")
        c.expect(RecordingSession.shortfalls(
            duration: 1_800, micHeard: true, micMissing: 0, systemHeard: true, writeError: nil, slept: 30), [],
                 "sleep: a moment's sleep is not worth saying afterwards")
    }

    /// The mic track takes one input channel, never a mix: channel 1, until
    /// another is 6 dB louder for a second on end while the other side is quiet.
    private func channelMix(_ c: Checks) {
        /// Quarter-second buffers, so a second is four of them exactly.
        func run(_ buffers: [[Float]], quiet: Bool = true, from start: MicRecorder.ChannelPick = .init()) -> [Int] {
            var pick = start
            return buffers.map { pick.take(power: $0, seconds: 0.25, otherSideQuiet: quiet) }
        }
        let voice: Float = 0.01, floor: Float = 1e-7, louder6dB: Float = 0.01 * 3.99, louder5dB: Float = 0.01 * 3.1
        c.expect(run(Array(repeating: [0, voice], count: 5)), [0, 0, 0, 1, 1],
                 "pick: channel 1 digital silence, the voice on input 2 — taken after a second, not before")
        c.expect(run(Array(repeating: [0, voice], count: 5), quiet: false), [0, 0, 0, 1, 1],
                 "pick: and even while the other side is heard: digital silence is never your voice")
        c.expect(run(Array(repeating: [floor, voice], count: 5)), [0, 0, 0, 1, 1],
                 "pick: a noise floor on channel 1 gives way to you talking on input 2")
        let loopback = Array(repeating: [floor, floor, voice, voice], count: 40)
        c.expect(Set(run(loopback, quiet: false)), [0],
                 "pick: a loopback input loud while the other side talks never takes the track (Rodecaster, Scarlett)")
        c.expect(Set(run(Array(repeating: [voice, louder5dB], count: 40))), [0],
                 "pick: a channel under 6 dB louder never takes over, however long")
        c.expect(run([[voice, louder6dB], [voice, louder6dB], [voice, louder6dB], [voice, voice],
                      [voice, louder6dB], [voice, louder6dB], [voice, louder6dB], [voice, louder6dB]]),
                 [0, 0, 0, 0, 0, 0, 0, 1], "pick: 6 dB louder for three quarters of a second, twice, is not a second on end")
        var onTwo = MicRecorder.ChannelPick()
        for _ in 0..<4 { _ = onTwo.take(power: [0, voice], seconds: 0.25) }
        c.expect(run([[louder6dB, voice], [louder6dB, voice], [voice, voice]], from: onTwo), [1, 1, 1],
                 "pick: once on input 2, a burst on channel 1 does not move it back (hysteresis)")
        c.expect([run([[voice]]), run([[]]), run([[voice]], from: onTwo)], [[0], [0], [0]],
                 "pick: a mono input is channel 1; a device with fewer channels starts again from channel 1")

        let stereo = AVAudioFormat(standardFormatWithSampleRate: 48_000, channels: 2)!
        let mono = AVAudioFormat(standardFormatWithSampleRate: 48_000, channels: 1)!
        let buffer = AVAudioPCMBuffer(pcmFormat: stereo, frameCapacity: 12_000)!
        buffer.frameLength = 12_000
        for i in 0..<12_000 {
            buffer.floatChannelData![0][i] = 0
            buffer.floatChannelData![1][i] = 0.5 * sin(Float(i) * 0.06)
        }
        var pick = MicRecorder.ChannelPick()
        let first = (0..<4).compactMap { _ in MicRecorder.downmix(buffer, to: mono, pick: &pick) }
        func samples(_ b: AVAudioPCMBuffer?) -> [Float] {
            b.map { Array(UnsafeBufferPointer(start: $0.floatChannelData![0], count: Int($0.frameLength))) } ?? []
        }
        let input2 = Array(UnsafeBufferPointer(start: buffer.floatChannelData![1], count: 12_000))
        c.expect([samples(first.first) == [Float](repeating: 0, count: 12_000), samples(first.last) == input2], [true, true],
                 "pick: the tap's buffer comes out as exactly one channel, untouched — channel 1, then input 2 a second on")
        let interleaved = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 48_000, channels: 2, interleaved: true)!
        c.expect([MicRecorder.mixFormat(for: stereo) != nil, MicRecorder.mixFormat(for: mono) != nil,
                  MicRecorder.mixFormat(for: interleaved) != nil], [true, false, false],
                 "pick: an interleaved input goes to the converter whole, never read a channel at a time")
        let woven = AVAudioPCMBuffer(pcmFormat: interleaved, frameCapacity: 16)!
        woven.frameLength = 16
        c.expect(MicRecorder.downmix(woven, to: mono, pick: &pick) == nil, true,
                 "pick: and one handed to it anyway is refused, not read past its one pointer")
    }

    /// Alarms that do not cry wolf: no "isn't installed" while it downloads,
    /// no permission blamed for a lobby, a scope that leaves the call out named.
    private func alarmWords(_ c: Checks) {
        c.expect(AppController.speechModelRow("Parakeet v3 not installed (600 MB)", downloading: true) == nil, true,
                 "download: no row, badge or notification while the speech model downloads")
        c.expect(AppController.speechModelRow("Parakeet v3 damaged", downloading: true) == nil, true,
                 "download: nor while a damaged one is downloaded again")
        c.expect(AppController.speechModelRow("Parakeet v3 not installed (600 MB)", downloading: false)?.text,
                 "The speech model isn’t installed", "download: and the row once nothing is downloading")

        let firstTime = OneSideMissing.words(heardThisRecording: false, workedOnThisMac: false, leftOut: nil)
        c.expect(firstTime.id == "rec.system.silent" && firstTime.detail.contains("Screen & System Audio Recording"), true,
                 "one side: a Mac that never recorded system audio is pointed at the permission")
        let lobby = OneSideMissing.words(heardThisRecording: false, workedOnThisMac: true, leftOut: nil)
        c.expect([lobby.id, lobby.text], ["rec.system.quiet", "No sound from the other side yet"],
                 "one side: once system audio has worked here, a silent call is “not yet”")
        c.expect(lobby.detail.contains("expected in a lobby")
                    && lobby.detail.contains("if macOS reset the permission, allow Meetfacts under Privacy & Security › "
                                             + "Screen & System Audio Recording"), true,
                 "one side: a lobby first, and the permission macOS can reset as the other cause")
        c.expect([Health.severity(of: lobby.id), Health.severity(of: firstTime.id)], [.warning, .critical],
                 "one side: “not yet” warns; the permission, which loses the call, stays critical")
        let excluded = OneSideMissing.words(heardThisRecording: false, workedOnThisMac: false, leftOut: "Zoom")
        c.expect(excluded.text == "Zoom isn’t being recorded" && excluded.detail.contains("Record System Audio From leaves out Zoom")
                    && !excluded.detail.contains("Allow"), true,
                 "one side: a scope that leaves the call app out is named before the permission is blamed")
        let zoom = "us.zoom.xos", teams = "com.microsoft.teams2"
        c.expect([
            OneSideMissing.leftOut(by: .only([zoom]), callApps: [teams]),
            OneSideMissing.leftOut(by: .only([zoom, teams]), callApps: [teams]),
            OneSideMissing.leftOut(by: .excluding([zoom]), callApps: [zoom]),
            OneSideMissing.leftOut(by: .excluding([zoom]), callApps: [zoom, teams]),
            OneSideMissing.leftOut(by: .everything, callApps: [zoom]),
            OneSideMissing.leftOut(by: .only([zoom]), callApps: []),
        ], [teams, nil, zoom, nil, nil, nil],
                 "one side: left out — not on “only these”, or on “everything except”, unless another call app is let in")
        let folder = MainActor.assumeIsolated {
            AppController.sentence("recordings folder", "not writable", root: URL(fileURLWithPath: "/Volumes/Gone/Recordings"))
        }
        c.expect(folder.detail?.hasSuffix("choose another folder in Settings › General.") == true, true,
                 "folder: a folder that can't be written names where to choose another")
    }

    /// The trial's last days are said in the menu, and its end once
    /// (`ProEnded`, checked in r6Licence).
    private func trialEnd(_ c: Checks) {
        c.expect([.trial(daysLeft: 4), .trial(daysLeft: 3), .trial(daysLeft: 2), .trial(daysLeft: 1), .free, .pro]
            .map(LicenceStore.trialHint),
                 [nil, "Trial ends in 3 days", "Trial ends in 2 days", "Trial ends within a day", nil, nil],
                 "trial: the menu says so for the last three days, and not before or after")
        c.expect(LicenceStore.trialEndedBody(ProFeature.allCases),
                 "Automatic summaries, calendar titles and meeting alerts have stopped. Recording and transcripts carry on, free; "
                    + "Pro turns the rest back on.", "trial: the notification names what stopped")
        c.expect(LicenceStore.trialEndedBody([.calendar]).hasPrefix("Calendar titles have stopped."), true,
                 "trial: only what was switched on")
        c.expect(
            [Summarizer.allowed(automatic: false, allowsPro: false), Summarizer.allowed(automatic: false, allowsPro: true),
             Summarizer.allowed(automatic: true, allowsPro: false), Summarizer.allowed(automatic: true, allowsPro: true)],
            [true, true, false, true], "pro: a summary by hand is free; one written on its own after a recording is Pro")
        c.expect(ProFeature.allCases.first, .autoSummary, "pro: automatic summaries lead the licence pane's list")
    }

    /// A summary says where it was written, in the meeting's language, and a
    /// failed one leaves its reason for the window.
    private func summaryRecord(_ c: Checks) throws {
        let prompt = SummaryPrompt.build(transcript: "me: Hallo zusammen.", context: nil)
        c.expect(prompt.contains(SummaryPrompt.language) && SummaryPrompt.language.contains("German meeting gets a German summary"),
                 true, "language: the summary, title and action items are asked for in the transcript's language")
        c.expect(SummaryPrompt.language.contains("in the language most of the transcript is spoken in, all of them in that one language"),
                 true, "language: one language, the one most of it is spoken in — never half German, half English")
        c.expect(SummaryPrompt.condense(chunk: "me: Hallo.").contains("Write them all in the language most of it is spoken in."),
                 true, "language: and so are the notes a long meeting is condensed into")

        let remote = URL(string: "https://mac-studio.local:8000")!
        c.expect([OMLXEngine.ranOn(URL(string: "http://127.0.0.1:8000")!), OMLXEngine.ranOn(URL(string: "http://localhost:8000")!),
                  OMLXEngine.ranOn(remote)], [nil, nil, "mac-studio.local"],
                 "ranOn: nil on this Mac, the host when oMLX is elsewhere")
        c.expect(Summarizer.plan(for: .engine(OMLXEngine(host: remote, model: "qwen"), skipped: [])),
                 "oMLX (qwen) on mac-studio.local will write it — the transcript is sent there.",
                 "ranOn: the plan never says “on this Mac, offline” for a server elsewhere")
        c.expect(Summarizer.plan(for: .engine(AppleSummaryEngine(), skipped: [])),
                 "Apple on-device model will write it — on this Mac, offline.", "ranOn: and still does for this Mac")

        try scratch("summary") { dir in
            let failed = try? runBlocking {
                try await Summarizer.keepingOutcome(in: dir) { throw SummaryError.badResponse("no JSON object") }
            }
            c.expect(failed == nil && SummaryFailure.load(in: dir) == SessionStore.summaryFailure(SummaryError.badResponse("")),
                     true, "summary failure: kept beside the session in the window's words")
            _ = try runBlocking { try await Summarizer.keepingOutcome(in: dir) { MeetingSummary(overview: "Agreed.") } }
            c.expect(SummaryFailure.load(in: dir), nil, "summary failure: cleared when a summary lands")
        }
    }
}
