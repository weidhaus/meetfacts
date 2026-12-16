import AVFoundation
import AppKit
import Sparkle
import SwiftUI
import Vision

/// Round 9, the alerts and window half: what weeks of use make of the
/// notifications, the nudge, the crash notice, the search cache and the
/// player — each played through on a simulated clock, against a stand-in for
/// Notification Center — and the Settings and voices sheet changes, drawn
/// offscreen.
extension SelfTest {
    func r9Alerts(_ c: Checks) throws {
        print("\nRound 9: alerts and the window")
        flakyMic(c)
        callNudges(c)
        notificationCenterMonth(c)
        try crashLoop(c)
        try searchCache(c)
        try playerLetsGo(c)
        try actionItemColours(c)
        whatsNewSkipped(c)
        try settingsRows(c)
        try voicesSearch(c)
        try templatesFree(c)
    }

    // MARK: - Simulations

    /// A mic gone for `gone` s and back for `back` s through a recording, on
    /// the minute timer: the banners, and what is left of them in
    /// Notification Center once the recording stops.
    @MainActor
    static func flap(gone: Int, back: Int, minutes: Int = 60) -> (banners: Int, left: Int) {
        let start = Date(timeIntervalSince1970: 1_800_000_000)
        var clock = start
        let center = FakeCenter()
        let health = Health(deferring: { _ in false }, now: { clock }) { center.post($0.title, id: $0.id) }
        health.withdraw = center.withdraw
        var down = false
        for second in 0..<(minutes * 60) {
            clock = start.addingTimeInterval(TimeInterval(second))
            if (second % (gone + back) < gone) != down {
                down.toggle()
                if down {
                    health.report("rec.mic.zeros", "Jabra is sending no signal")
                } else {
                    health.clear("rec.mic.zeros", resolved: "Jabra is sending sound again")
                }
            }
            if second % 60 == 59 { health.releaseDeferred() }
        }
        health.clearAll("rec.")
        return (center.posted, center.delivered.count)
    }

    private func flakyMic(_ c: Checks) {
        let (flaky, short) = MainActor.assumeIsolated { (Self.flap(gone: 70, back: 30), Self.flap(gone: 50, back: 30)) }
        print("  flaky mic, 60 min: 70 s gone / 30 s back → \(flaky.banners) banners; 50 s / 30 s → \(short.banners)")
        c.expect(flaky.banners, 3,
                 "flaky mic: 70 s gone, 30 s back for an hour — the alarm, one \"resolved\", and the alarm again (was 72)")
        c.expect(short.banners, 1, "flaky mic: gaps under a minute — the first alarm only (was 5)")
        c.expect([flaky.left, short.left], [0, 0], "flaky mic: and nothing of it left in Notification Center once it stops")

        let steps: [String] = MainActor.assumeIsolated {
            var clock = Date(timeIntervalSince1970: 1_800_000_000)
            var out: [String] = []
            let health = Health(deferring: { _ in false }, now: { clock }) { out.append("post \($0.id ?? "-")") }
            health.withdraw = { out.append("withdraw \($0)") }
            health.report("doctor.microphone", "Meetfacts can’t use the microphone")
            clock.addTimeInterval(120)
            health.clear("doctor.microphone", resolved: "The microphone works")
            health.report("disk.space", "Only 1.2 GB of disk space left")
            clock.addTimeInterval(10)
            health.clear("disk.space", resolved: "There’s enough disk space again")
            health.report("rec.mic.stopped", "Jabra stopped sending audio")
            health.clearAll("rec.")
            return out
        }
        // Review: a mic that really failed, back quietly within the
        // cooldown, waited five minutes to be told.
        let quietReturn: (String) -> [Int] = { id in
            MainActor.assumeIsolated {
                var clock = Date(timeIntervalSince1970: 1_800_000_000)
                var posted = 0
                let health = Health(deferring: { _ in false }, now: { clock }) { _ in posted += 1 }
                health.report(id, "Jabra stopped sending audio")
                clock.addTimeInterval(10)
                health.clear(id)
                clock.addTimeInterval(10)
                health.report(id, "Jabra stopped sending audio")
                return [59, 60, 300].map { at in
                    clock = Date(timeIntervalSince1970: 1_800_000_020 + TimeInterval(at))
                    health.releaseDeferred()
                    return posted
                }
            }
        }
        c.expect(quietReturn("rec.mic.stopped"), [1, 2, 2],
                 "quiet return: one that leaves the meeting unrecorded is announced after a minute")
        c.expect(quietReturn("rec.system.quiet"), [1, 1, 2], "quiet return: a warning, after five, as before")

        c.expect(steps, [
            "post meetfacts.health.doctor.microphone", "post meetfacts.health.doctor.microphone",
            "post meetfacts.health.disk.space", "withdraw meetfacts.health.disk.space",
            "post meetfacts.health.rec.mic.stopped", "withdraw meetfacts.health.rec.mic.stopped",
        ], "notice ids: one per problem; its \"resolved\" replaces it, a quiet end or the recording's end withdraws it")
    }

    /// One look every 20 s through a call: the nudges, and what was withdrawn.
    @MainActor
    static func nudges(_ looks: [MeetingDetector.Look], recordingFrom: Int? = nil) -> (nudges: Int, withdrawn: Int) {
        let watcher = MeetingWatcher(interval: 3_600, allowsPro: { true }) { _ in .init(processes: [], capturing: [], meeting: nil) }
        var nudges = 0, withdrawn = 0, index = 0
        watcher.isRecording = { recordingFrom.map { index >= $0 } ?? false }
        watcher.onMeetingDetected = { _ in nudges += 1 }
        watcher.withdraw = { if $0 == NoticeID.meetingNudge { withdrawn += 1 } }
        for (i, look) in looks.enumerated() {
            index = i
            watcher.looked(look)
        }
        return (nudges, withdrawn)
    }

    private func callNudges(_ c: Checks) {
        let zoom = AudioProcesses.Process(objectID: 1, pid: 1, name: "zoom.us", bundleID: "us.zoom.xos")
        let sync = MeetingContext(title: "Weekly sync", platform: "Zoom")
        let talking = MeetingDetector.Look(processes: [zoom], capturing: ["us.zoom.xos"], meeting: sync)
        let nothing = MeetingDetector.Look(processes: [], capturing: [], meeting: nil)
        // 45 minutes, a look every 20 s.
        let blips = (0..<135).map { $0 > 0 && $0 % 30 == 0 ? nothing : talking }
        // No calendar; muted for 80 s every 5 min, when Zoom lets go of the mic.
        let ad = MeetingDetector.Look(processes: [zoom], capturing: ["us.zoom.xos"], meeting: nil)
        let muted = MeetingDetector.Look(processes: [zoom], capturing: [], meeting: nil)
        let mutes = (0..<135).map { $0 % 15 >= 11 ? muted : ad }
        let (blipped, muting, recorded, ended) = MainActor.assumeIsolated {
            (Self.nudges(blips), Self.nudges(mutes), Self.nudges(blips, recordingFrom: 10),
             Self.nudges(Array(blips.prefix(60)) + Array(repeating: nothing, count: 6)
                + Array(repeating: MeetingDetector.Look(processes: [zoom], capturing: ["us.zoom.xos"],
                                                        meeting: MeetingContext(title: "1:1", platform: "Zoom")), count: 3)))
        }
        print("  45-min call: a blip every 10 min → \(blipped.nudges) nudges; 80 s muted every 5 min → \(muting.nudges)")
        c.expect(blipped.nudges, 1, "nudge: a blip every 10 min of a 45-min call nudges once (was 5)")
        c.expect(muting.nudges, 1, "nudge: an app letting go of the mic while muted nudges once (was 18)")
        c.expect([recorded.nudges, recorded.withdrawn], [1, 1], "nudge: withdrawn once the call is recorded")
        c.expect([ended.nudges, ended.withdrawn], [2, 1],
                 "nudge: withdrawn once the call is over (6 empty looks), and the next call is news")
    }

    /// A month of six meetings a day: a flaky mic in every third, the disk
    /// low once a day, a transcript ready after each, and `opened` of each
    /// day's sessions opened in the window. What Notification Center holds
    /// at the end, of how many posted.
    @MainActor
    static func month(opened: Int) -> (left: Int, posted: Int) {
        let start = Date(timeIntervalSince1970: 1_800_000_000)
        var clock = start
        let center = FakeCenter()
        let health = Health(deferring: { _ in false }, now: { clock }) { center.post($0.title, id: $0.id) }
        health.withdraw = center.withdraw
        let model = SessionsModel(licence: { false })
        model.activityLookup = { nil }
        model.withdraw = center.withdraw
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("meetfacts-r9-absent", isDirectory: true)
        for day in 0..<30 {
            let morning = start.addingTimeInterval(TimeInterval(day) * 86_400)
            clock = morning
            health.report("disk.space", "Only 1.2 GB of disk space left")
            var dirs: [URL] = []
            for meeting in 0..<6 {
                clock = morning.addingTimeInterval(TimeInterval(meeting) * 3_600)
                if meeting % 3 == 0 {
                    health.report("rec.mic.zeros", "Jabra is sending no signal")
                    clock.addTimeInterval(90)
                    health.clear("rec.mic.zeros", resolved: "Jabra is sending sound again")
                }
                clock.addTimeInterval(45 * 60)
                health.clearAll("rec.")
                let dir = root.appendingPathComponent(String(format: "2027.01.%02d-%02d00", day + 1, 9 + meeting))
                center.post("Meetfacts — Transcript ready", id: NoticeID.transcriptReady(dir))
                dirs.append(dir)
            }
            clock = morning.addingTimeInterval(8 * 3_600)
            health.clear("disk.space", resolved: "There’s enough disk space again")
            model.sessions = dirs.map {
                Session(dir: $0, started: nil, duration: 2_700, meeting: nil, hasTranscript: true, hasSummary: false,
                        hasSpeakers: false)
            }
            for dir in dirs.prefix(opened) { model.selection = [dir.lastPathComponent] }
        }
        model.selection = []
        return (center.delivered.count, center.posted)
    }

    private func notificationCenterMonth(_ c: Checks) {
        let (some, all) = MainActor.assumeIsolated { (Self.month(opened: 4), Self.month(opened: 6)) }
        print("  a month, 6 meetings a day: \(some.posted) posted; left in Notification Center: "
                + "\(some.left) opening 4 a day, \(all.left) opening all")
        c.expect(some.left, 30 * 2 + 1,
                 "notification center: after a month, the unopened sessions' Transcript ready and the disk's last word"
                    + " (was every one of \(some.posted))")
        c.expect(all.left, 1, "notification center: opening every session leaves only that last word")
    }

    /// `launches` launches `every` s apart, each crashing: what each said.
    static func crashes(_ launches: Int, every: TimeInterval, recordingIn: Set<Int> = [], cleanAfter: Set<Int> = [],
                        at url: URL) -> [String] {
        try? FileManager.default.removeItem(at: url)
        let start = Date(timeIntervalSince1970: 1_800_000_000)
        var said: [String] = []
        for launch in 0..<launches {
            let at = start.addingTimeInterval(TimeInterval(launch) * every)
            let started = Heartbeat.launched(after: Heartbeat.read(from: url))
            Heartbeat.streak = started.streak
            said.append(started.notice.map { $0.title.replacingOccurrences(of: "Meetfacts — ", with: "") } ?? "-")
            Heartbeat.write(.init(at: at, clean: false, recording: recordingIn.contains(launch) ? "Standup" : nil), to: url)
            if cleanAfter.contains(launch) { Heartbeat.write(.init(at: at, clean: true), to: url) }
        }
        Heartbeat.streak = nil
        return said
    }

    private func crashLoop(_ c: Checks) throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("meetfacts-r9-beat-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: url) }
        // KeepAlive brings a crashing app back every 10 s: an hour of it.
        let loop = Self.crashes(361, every: 10, at: url)
        let said = loop.filter { $0 != "-" }
        print("  crash loop, 1 h at 10 s: \(said.count) notices")
        c.expect(said, ["Stopped unexpectedly", "Stopped unexpectedly", "Keeps stopping"],
                 "crash loop: two \"Stopped unexpectedly\", then \"Keeps stopping\" once, for an hour of it (was 360)")
        let recording = Self.crashes(20, every: 10, recordingIn: [12], at: url)
        c.expect(recording.filter { $0 != "-" }.count, 4, "crash loop: a recording it cut short is said all the same")
        c.expect(Self.crashes(6, every: 86_400, at: url).filter { $0 != "-" },
                 Array(repeating: "Stopped unexpectedly", count: 5), "crash loop: a crash a day is never a loop")
        c.expect(Self.crashes(8, every: 10, cleanAfter: [3], at: url),
                 ["-", "Stopped unexpectedly", "Stopped unexpectedly", "Keeps stopping", "-",
                  "Stopped unexpectedly", "Stopped unexpectedly", "Keeps stopping"],
                 "crash loop: an orderly quit starts the count again")
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let old = try decoder.decode(Heartbeat.Beat.self, from: Data(
            #"{"at":"2026-11-05T14:02:00Z","clean":false,"recording":"Standup"}"#.utf8))
        c.expect([old.unclean == nil, Heartbeat.launched(after: old).notice?.title == "Meetfacts — Stopped unexpectedly"],
                 [true, true], "crash loop: an older copy's beat counts as the first")
    }

    // MARK: - The window

    /// The search cache stays under its cap, still finds every session, and
    /// goes when nobody has searched for a while.
    private func searchCache(_ c: Checks) throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("meetfacts-r9-search-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let sessions = try (0..<40).map { index -> Session in
            let dir = root.appendingPathComponent(String(format: "2026.10.%02d-0900", index % 28 + 1) + "-\(index)")
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            let words = String(repeating: "the quarterly numbers look fine ", count: 250)
            try Transcript(engine: "test", model: "test", created_at: "2026-10-01T09:00:00Z",
                           segments: [.init(speaker: "me", start_ms: 0, end_ms: 1_000, text: words)]).write(to: dir)
            return Session(dir: dir, started: nil, duration: 1_800, meeting: nil, hasTranscript: true, hasSummary: false,
                           hasSpeakers: false)
        }
        let search = TranscriptSearch(cap: 100_000, idleLimit: .milliseconds(200))
        let first = try runBlocking { await search.hits(for: "quarterly", in: sessions) }
        let kept = try runBlocking { await search.cachedBytes }
        let again = try runBlocking { await search.hits(for: "numbers", in: sessions) }
        c.expect([first.count, again.count], [40, 40], "search: every session found, also those past the cache's cap")
        c.expect(kept > 50_000 && kept <= 100_000, true, "search: the cache keeps to its cap (\(kept) of 320,000 bytes)")
        Thread.sleep(forTimeInterval: 0.6)
        c.expect(try runBlocking { await search.cachedBytes }, 0, "search: and is let go of after a while without a search")
    }

    /// Closing the window closes the track files, and reopening finds the place.
    private func playerLetsGo(_ c: Checks) throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("meetfacts-r9-player-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let format = AVAudioFormat(standardFormatWithSampleRate: 16_000, channels: 1)!
        for name in ["mic.caf", "system.caf"] {
            let file = try AVAudioFile(forWriting: dir.appendingPathComponent(name), settings: format.settings)
            let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 48_000)!
            buffer.frameLength = 48_000
            try file.write(from: buffer)
        }
        let (open, released, reopened, place) = MainActor.assumeIsolated {
            let player = SessionPlayer()
            player.load(dir)
            player.seek(to: 1.5)
            let open = Self.openFiles(in: dir)
            player.release()
            let released = Self.openFiles(in: dir)
            player.open(dir)
            return (open, released, Self.openFiles(in: dir), player.time)
        }
        c.expect([open, released, reopened], [2, 0, 2], "player: a closed window lets go of both track files, and reopening opens them")
        c.expect(place, 1.5, "player: where it was")
    }

    /// File descriptors this process has open on files in `dir`.
    static func openFiles(in dir: URL) -> Int {
        // By the folder's own name: F_GETPATH says /private/var where the URL says /var.
        let wanted = "/\(dir.lastPathComponent)/"
        var path = [CChar](repeating: 0, count: Int(MAXPATHLEN))
        return (0..<getdtablesize()).filter { fd in
            fcntl(fd, F_GETPATH, &path) != -1
                && String(decoding: path.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self).contains(wanted)
        }.count
    }

    /// The colours an action item's owner is drawn in, from its transcript.
    private func actionItemColours(_ c: Checks) throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("meetfacts-r9-actions-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        try Transcript(engine: "test", model: "test", created_at: "2026-10-01T09:00:00Z", segments: [
            .init(speaker: "Bob", start_ms: 0, end_ms: 1_000, text: "Hello."),
            .init(speaker: "me", start_ms: 1_000, end_ms: 2_000, text: "Hi."),
            .init(speaker: "Ann", start_ms: 2_000, end_ms: 3_000, text: "Morning."),
        ]).write(to: dir)
        c.expect(ActionItems.slots(in: dir), ["me": 0, "Bob": 1, "Ann": 2],
                 "action items: an owner's colour, read from the one session whose row shows")
    }

    private func whatsNewSkipped(_ c: Checks) {
        typealias Note = UpdateAttempt.Note
        let items = [
            Note(version: "1.2.20", build: "120", text: "<ul><li>Search voices.</li></ul>"),
            Note(version: "1.2.19", build: "119", text: "- Amber and blue.", format: "markdown"),
            Note(version: "1.2.18", build: "118", text: "<p>HoldFn's model is copied.</p>"),
            Note(version: "1.2.17", build: "117", text: "<p>Clearer wording.</p>"),
        ]
        let skipped = UpdateAttempt.notes(through: items[0], among: items, after: "117")
        c.expect(skipped.text, "Meetfacts 1.2.20\n• Search voices.\n\nMeetfacts 1.2.19\n• Amber and blue.\n\n"
                    + "Meetfacts 1.2.18\nHoldFn's model is copied.",
                 "what's new: two skipped versions' notes too, newest first, none from before the running one")
        let one = UpdateAttempt.notes(through: items[0], among: items, after: "119")
        c.expect([one.text, one.format], [items[0].text, nil], "what's new: one version up, its notes as they came")
        let listens = MainActor.assumeIsolated {
            Updater.shared.responds(to: #selector(SPUUpdaterDelegate.updater(_:didFinishLoading:)))
        }
        c.expect(listens, true, "what's new: Sparkle hands over every appcast item it loads")
    }

    // MARK: - Drawn offscreen

    /// The Transcript ready switch, saved like every other, and the login row
    /// when another copy opens at login.
    private func settingsRows(_ c: Checks) throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("meetfacts-r9-settings-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let restore = Self.setEnv("MEETFACTS_CONFIG", dir.appendingPathComponent("config.json").path)
        defer {
            restore()
            try? FileManager.default.removeItem(at: dir)
        }
        let (before, after, saved): (Bool?, Bool?, Bool?) = MainActor.assumeIsolated {
            let model = SessionsModel(licence: { false })
            // The pane on its own, the height of all of it, rather than in its scroll view.
            let shown = Offscreen(MeetingSettings().environment(model).padding().frame(width: 600, height: 1_000, alignment: .top)
                .background(Studio.surface), size: NSSize(width: 600, height: 1_000))
            defer { shown.close() }
            // macOS 27 draws the checkbox with no AppKit control in the tree,
            // so its state is read off the drawing — the tick OCRs as a "V"
            // ahead of the label — and the click aims inside the box itself.
            let label = "Notify me when the transcript is ready"
            // On and off as the switch is: read from what it saves, not from
            // the tick's OCR, which read "v" or not by where on the pane the
            // box sat (a section added above it moved it, and the tick read
            // as nothing). The label must still be drawn for the click.
            let ticked: () -> Bool? = {
                shown.text.contains { $0.contains(label) } ? Config.notifyTranscriptReady() : nil
            }
            let before = ticked()
            shown.click(beside: label)
            return (before, ticked(), Config.load()?["notify_transcript_ready"] as? Bool)
        }
        c.expect([before, after], [true, false], "settings: Notify me when the transcript is ready, on until turned off")
        c.expect(saved, false, "settings: and the switch is saved to the config")

        let path = "/Volumes/Meetfacts/Meetfacts.app/Contents/MacOS/meetfacts"
        let (stale, ok): (String, String) = MainActor.assumeIsolated {
            @MainActor func drawn(_ status: LoginItem.Status) -> String {
                // Laid out as its Settings section lays it out, on the pane's
                // surface: without it the dark-mode drawing lands transparent on
                // the white the OCR reads, and its light text cannot be seen.
                let shown = Offscreen(VStack(alignment: .leading, spacing: Studio.Space.s) {
                    StartupControls(login: .constant(status), failure: .constant(nil))
                }.padding().frame(width: 560, height: 200, alignment: .topLeading).background(Studio.surface),
                    size: NSSize(width: 560, height: 200))
                defer { shown.close() }
                return shown.text.joined(separator: " ")
            }
            return (drawn(.stale(path)), drawn(.ok))
        }
        c.expect(stale.contains("Nothing opens at login: it was set for") && stale.contains("Meetfacts/Meetfacts.app, which isn"), true,
                 "settings: a login item set for a copy that is gone says so")
        c.expect(stale.contains("Open This Copy at Login") != AppLocation.isTemporary, true,
                 "settings: with the button that points it at this copy, unless this one is on its disk image")
        c.expect(StartupControls.staleText(path, exists: { _ in true }),
                 "At login, macOS opens /Volumes/Meetfacts/Meetfacts.app, not this copy.",
                 "settings: and one that opens another copy, the app it is")
        c.expect(ok.contains("Open Meetfacts at login") && !ok.contains("Open This Copy"), true,
                 "settings: nothing more while it opens this copy")
    }

    /// Typing in the voices sheet's search field narrows the list.
    private func voicesSearch(_ c: Checks) throws {
        c.expect(SpeakerManager.matching(["Ann", "Andrés", "Bob", "Joanna"], " an"), ["Ann", "Andrés", "Joanna"],
                 "voices: search ignores case and accents and matches anywhere in the name")
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("meetfacts-r9-voices-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let restore = Self.setEnv("MEETFACTS_SPEAKERS", dir.appendingPathComponent("speakers.json").path)
        defer {
            restore()
            try? FileManager.default.removeItem(at: dir)
        }
        var registry = SpeakerRegistry()
        let voices = ["Ann", "Bob", "Andrés", "Chiara"]
        for (index, name) in voices.enumerated() {
            try registry.learn(name: name, embedding: (0..<8).map { Float($0 == index ? 1 : 0) })
        }
        let (all, narrowed, none): ([String], [String], Bool) = MainActor.assumeIsolated {
            let shown = Offscreen(SpeakerManager {}, size: NSSize(width: 460, height: 460))
            defer { shown.close() }
            let names = { shown.text.filter(voices.contains) }
            let all = names()
            shown.type("AN", into: "Search voices")
            let narrowed = names()
            shown.type("zz", into: "Search voices")
            return (all, narrowed, shown.text.contains("No Matches"))
        }
        c.expect(all, ["Andrés", "Ann", "Bob", "Chiara"], "voices: every voice, before a search")
        c.expect(narrowed, ["Andrés", "Ann"], "voices: typing narrows the list")
        c.expect(none, true, "voices: and says when nothing matches")

        // Review: a voice only an older copy held was never listed, so it
        // could never be forgotten.
        try SetAside.keep(SpeakerRegistry.url, "legacy", copying: JSONEncoder().encode([
            SpeakerRegistry.Profile(name: "Zoe", embedding: (0..<8).map { Float($0 == 7 ? 1 : 0) }),
        ]))
        let drawn: () -> [String] = {
            MainActor.assumeIsolated {
                let shown = Offscreen(SpeakerManager {}, size: NSSize(width: 460, height: 460))
                defer { shown.close() }
                return shown.text
            }
        }
        let older = drawn()
        print("  voices sheet with an older copy: \(older.joined(separator: " | "))")
        c.expect([older.contains("Zoe"), older.contains("Older copy"), older.filter { $0.contains("Rename") }.count == voices.count],
                 [true, true, true],
                 "voices: a voice only an older copy holds is listed, marked so, with Forget and no Rename")
        var fresh = SpeakerRegistry()
        try fresh.forget("Zoe")
        c.expect(drawn().contains("Zoe") || !SpeakerRegistry().olderOnly.isEmpty, false,
                 "voices: and once forgotten, it is gone from the list and every copy")
    }

    /// Summary templates are free, as meetfacts.com and the Pro list say:
    /// without Pro, the session's template menu and Settings › Templates are
    /// drawn, not a Pro lock. Only summaries written on their own are Pro.
    private func templatesFree(_ c: Checks) throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("meetfacts-r9-templates-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        var summary = MeetingSummary(overview: "Agreed to ship on Friday.")
        summary.template = "standup"
        summary.templateName = "Standup"
        try summary.write(to: dir, title: "Daily Standup")
        let session = Session(
            dir: dir, started: nil, duration: 600, meeting: nil,
            hasTranscript: false, hasSummary: true, hasSpeakers: false)
        let (pane, settings): ([String], [String]) = MainActor.assumeIsolated {
            let model = SessionsModel(licence: { false })
            model.activityLookup = { nil }
            let pane = Offscreen(SummaryPane(session: session).environment(model).padding()
                .frame(width: 640, height: 600, alignment: .top).background(Studio.surface),
                size: NSSize(width: 640, height: 600))
            defer { pane.close() }
            let settings = Offscreen(TemplatesSection().environment(model).padding()
                .frame(width: 640, height: 900, alignment: .top).background(Studio.surface),
                size: NSSize(width: 640, height: 900))
            defer { settings.close() }
            return (pane.text, settings.text)
        }
        print("  summary without Pro: \(pane.joined(separator: " | "))")
        print("  Settings › Templates without Pro: \(settings.joined(separator: " | "))")
        c.expect(pane.contains { $0.contains("Template: Standup") }, true,
                 "templates free: without Pro, a summary shows its template menu to pick another by hand")
        c.expect(settings.contains { $0.contains("New Template") }, true,
                 "templates free: without Pro, Settings › Templates lists and edits templates")
        c.expect((pane + settings).contains { $0.contains("Meetfacts Pro") }, false,
                 "templates free: and neither says templates are part of Meetfacts Pro")
    }
}

/// Notification Center, as far as the simulations need it: what is
/// delivered, by id. A post with no id gets one of its own, as macOS gives it.
@MainActor
private final class FakeCenter {
    var delivered: [String: String] = [:]
    var posted = 0

    func post(_ title: String, id: String?) {
        posted += 1
        delivered[id ?? UUID().uuidString] = title
    }

    func withdraw(_ id: String) { delivered[id] = nil }
}

/// A view hosted in a window far off screen and fully transparent, read the
/// way a person would: what it draws, through on-device text recognition —
/// SwiftUI builds no accessibility tree without an assistive app asking.
@MainActor
private final class Offscreen<V: View> {
    private let window: NSWindow
    private let host: NSHostingView<V>

    init(_ view: V, size: NSSize) {
        host = NSHostingView(rootView: view)
        window = NSWindow(
            contentRect: NSRect(origin: NSPoint(x: -30_000, y: -30_000), size: size), styleMask: [.borderless],
            backing: .buffered, defer: false)
        window.alphaValue = 0
        window.isReleasedWhenClosed = false
        window.contentView = host
        window.orderFrontRegardless()
        settle()
    }

    func close() { window.orderOut(nil) }

    func settle(_ seconds: TimeInterval = 0.3) {
        let end = Date().addingTimeInterval(seconds)
        while Date() < end { RunLoop.main.run(until: Date().addingTimeInterval(0.01)) }
        host.layoutSubtreeIfNeeded()
    }

    /// The lines drawn, top to bottom.
    var text: [String] { lines.map(\.text) }

    /// A click on the checkbox of the line that reads `label`. macOS 27 draws
    /// SwiftUI's checkboxes with no AppKit control in the tree, so the drawing's
    /// own position is the only thing there is to aim at: the recognised line
    /// starts at the tick inside the box, a few points right of it is the box's
    /// middle, and further left is the card's padding.
    func click(beside label: String) {
        guard let line = lines.first(where: { $0.text.contains(label) }) else { return }
        let y = host.isFlipped ? line.top : host.bounds.height - line.top
        sendClick(host.convert(NSPoint(x: max(line.minX + 8, 6), y: y), to: nil))
    }

    /// Text typed into the search field named `label`, as AppKit sends it.
    func type(_ text: String, into label: String) {
        guard let field = Self.views(host).compactMap({ $0 as? NSSearchField })
            .first(where: { $0.accessibilityLabel() == label }) else { return }
        field.stringValue = text
        field.sendAction(field.action, to: field.target)
        settle()
    }

    /// A click on `view`, as the window would get it from the mouse.
    func click(_ view: NSView) {
        sendClick(view.convert(NSPoint(x: view.bounds.midX, y: view.bounds.midY), to: nil))
    }

    /// The press and release, at a point in window coordinates.
    private func sendClick(_ point: NSPoint) {
        for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
            if let event = NSEvent.mouseEvent(
                with: type, location: point, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1) {
                window.sendEvent(event)
            }
        }
        settle()
    }

    /// Each line recognised, with its middle in points from the top.
    private var lines: [(text: String, top: CGFloat, minX: CGFloat)] {
        guard let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds) else { return [] }
        host.cacheDisplay(in: host.bounds, to: rep)
        // On white: read with its transparent parts as black, dark text vanished.
        guard let drawn = rep.cgImage, let canvas = CGContext(
            data: nil, width: drawn.width, height: drawn.height, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)
        else { return [] }
        canvas.setFillColor(gray: 1, alpha: 1)
        canvas.fill(CGRect(x: 0, y: 0, width: drawn.width, height: drawn.height))
        canvas.draw(drawn, in: CGRect(x: 0, y: 0, width: drawn.width, height: drawn.height))
        guard let image = canvas.makeImage() else { return [] }
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.usesLanguageCorrection = false
        try? VNImageRequestHandler(cgImage: image).perform([request])
        let height = host.bounds.height
        let parsed: [(text: String, top: CGFloat, minX: CGFloat)] = (request.results ?? []).compactMap { line in
            guard let candidate = line.topCandidates(1).first else { return nil }
            let box = line.boundingBox
            return (candidate.string, (1 - box.midY) * height, box.minX * host.bounds.width)
        }
        return parsed.sorted { $0.top < $1.top }
    }

    /// A rect in the host's coordinates, measured from the top.
    private func top(_ rect: NSRect) -> NSRect {
        host.isFlipped ? rect : NSRect(x: rect.minX, y: host.bounds.height - rect.maxY, width: rect.width, height: rect.height)
    }

    private static func views(_ view: NSView) -> [NSView] { [view] + view.subviews.flatMap(views) }
}
