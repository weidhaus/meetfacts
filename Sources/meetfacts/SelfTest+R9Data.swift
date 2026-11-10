import Foundation

/// Round 9, the daemon over weeks: upgrades and downgrades, a pause left on,
/// a moved app, a registry that grows. Every file a check writes is in a
/// scratch folder of its own; nothing reads or writes this Mac's settings,
/// voices, recordings, LaunchAgent or keychain.
extension SelfTest {
    func r9Data(_ c: Checks) throws {
        try legacyVoiceFile(c)
        try forgetEveryCopy(c)
        try voiceMatching(c)
        try staleLoginItem(c)
        try clockSetBack(c)
        proRecheck(c)
        try forgottenPause(c)
        diskHysteresis(c)
        try failedTranscriptions(c)
        try modelLeftovers(c)
        try transcriptRoundTrip(c)
        try loggedWrites(c)
    }

    /// A folder of the check's own, gone when it ends.
    private func r9Scratch(_ name: String, _ body: (URL) throws -> Void) throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("meetfacts-r9-\(name)-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        try body(dir)
    }

    /// P1-1: the old voice file was deleted after a check by name only.
    private func legacyVoiceFile(_ c: Checks) throws {
        print("\nR9 data: the legacy voice file")
        try r9Scratch("legacy") { home in
            let fm = FileManager.default
            let legacy = home.appendingPathComponent(".config/meetfacts/speakers.json")
            let current = home.appendingPathComponent("Library/Application Support/Meetfacts/speakers.json")
            try fm.createDirectory(at: legacy.deletingLastPathComponent(), withIntermediateDirectories: true)
            try fm.createDirectory(at: current.deletingLastPathComponent(), withIntermediateDirectories: true)
            typealias P = SpeakerRegistry.Profile
            func write(_ profiles: [P], to url: URL) throws { try JSONEncoder().encode(profiles).write(to: url) }
            func kept() -> [[P]] { SetAside.kept(current, "legacy").compactMap(SpeakerRegistry.profiles(at:)) }

            try write([P(name: "Ann", embedding: [1, 0]), P(name: "Kai", embedding: [0, 1])], to: legacy)
            try write([P(name: "Ann", embedding: [0.6, 0.8]), P(name: "Kai", embedding: [0, 1])], to: current)
            _ = SpeakerRegistry(file: current, legacy: legacy)
            c.expect(fm.fileExists(atPath: legacy.path), false, "legacy: gone from where it is copied forward from")
            c.expect(kept().map { $0.map(\.embedding) }, [[[1, 0], [0, 1]]],
                     "legacy: an Ann with another embedding is set aside beside the registry, not deleted")
            c.expect(SetAside.kept(current, "legacy").first?.lastPathComponent.hasPrefix("speakers.json.legacy-"), true,
                     "legacy: as speakers.json.legacy-<date>")
            _ = SpeakerRegistry(file: current, legacy: legacy)
            c.expect(kept().count, 1, "legacy: the next launch sets nothing aside again")
            try write([P(name: "Ann", embedding: [1, 0]), P(name: "Kai", embedding: [0, 1])], to: legacy)
            _ = SpeakerRegistry(file: current, legacy: legacy)
            c.expect(kept().count, 1, "legacy: and the same file again is not kept twice")

            var registry = SpeakerRegistry(file: current, legacy: legacy)
            try registry.forget("Ann")
            c.expect(kept().count, 0,
                     "forget: takes Ann out of the copy set aside, which goes once all it has left is in the registry")
            try write([P(name: "Ann", embedding: [1, 0]), P(name: "Bob", embedding: [0.3, 0.7])], to: legacy)
            registry = SpeakerRegistry(file: current, legacy: legacy)
            try registry.forget("Ann")
            c.expect(kept().map { $0.map(\.name) }, [["Bob"]], "forget: a copy holding a voice nothing else does is rewritten")

            try write([P(name: "Kai", embedding: [0, 1])], to: legacy)
            _ = SpeakerRegistry(file: current, legacy: legacy)
            c.expect([fm.fileExists(atPath: legacy.path), kept().count == 1], [false, true],
                     "legacy: identical in name and embedding, it is deleted, and nothing more is kept")

            let plan = Uninstall.plan(home: home, uid: getuid(), app: nil, protected: [])
            let copy = home.standardized.path + "/Library/Application Support/Meetfacts/"
                + (SetAside.kept(current, "legacy").first?.lastPathComponent ?? "")
            c.expect([plan.protected.contains(copy), plan.allows(copy)], [true, false],
                     "uninstall: keeps the copy set aside, as it keeps the speaker names")
            c.expect(Uninstall.kept(recordings: home, earlier: 0, voiceNotes: nil, licence: false, olderVoices: true)
                .contains("An older copy of your speaker names, beside them"), true, "uninstall: and says so")
        }
    }

    /// Review: a voice renamed in the registry stayed under its old name in
    /// the older copies, where Forget by the new name never reached it.
    private func forgetEveryCopy(_ c: Checks) throws {
        print("\nR9 data: forget reaches every copy")
        try r9Scratch("copies") { dir in
            typealias P = SpeakerRegistry.Profile
            let file = dir.appendingPathComponent("speakers.json")
            let ann: [Float] = [1, 0, 0], kai: [Float] = [0, 1, 0]
            try JSONEncoder().encode([P(name: "Ann", embedding: ann), P(name: "Kai", embedding: kai)]).write(to: file)
            try SetAside.keep(file, "legacy", copying: JSONEncoder().encode([
                P(name: "Ann", embedding: [0.95, 0.1, 0]), P(name: "Annie", embedding: [1, 0, 0.01]),
                P(name: "Zoe", embedding: [0, 0, 1]),
            ]))
            try SetAside.keep(file, "corrupt", copying: JSONEncoder().encode([P(name: "Ann", embedding: ann)]))
            var registry = SpeakerRegistry(file: file, legacy: nil)
            c.expect(registry.olderOnly.sorted(), ["Annie", "Zoe"], "copies: the names only an older copy holds")
            try registry.rename("Ann", to: "Anna")
            let copies = SetAside.kept(file, "legacy") + SetAside.kept(file, "corrupt")
            func names() -> [[String]] { copies.map { (SpeakerRegistry.profiles(at: $0) ?? []).map(\.name) } }
            c.expect(names(), [["Anna", "Annie", "Zoe"], ["Anna"]], "rename: renames the voice in every copy too")
            try registry.forget("Anna")
            let left = copies.compactMap(SpeakerRegistry.profiles(at:)).joined()
            c.expect([left.map(\.name), SpeakerRegistry(file: file, legacy: nil).profiles.map(\.name)], [["Zoe"], ["Kai"]],
                     "forget: after a rename, no trace in any copy — Annie, Ann's voice print by her old name, with it")
            c.expect(FileManager.default.fileExists(atPath: copies[1].path), false,
                     "forget: and a copy left with nothing the registry lacks goes")
            registry = SpeakerRegistry(file: file, legacy: nil)
            try registry.forget("Zoe")
            c.expect([registry.olderOnly, Array(names().joined())], [[], []],
                     "forget: a voice only an older copy holds is forgotten there")
        }
    }

    /// P2-12: matching got worse as the registry grew.
    private func voiceMatching(_ c: Checks) throws {
        print("\nR9 data: voice matching")
        typealias P = SpeakerRegistry.Profile
        let andres = P(name: "Andres", embedding: [1, 0, 0]), kai = P(name: "Kai", embedding: [0, 1, 0])
        let two = SpeakerRegistry(profiles: [andres, kai])
        c.expect(two.assign(["s1": [0.8, 0, 0.6], "s2": [0.77, 0, -0.64]]), ["s1": "Andres"],
                 "one-to-one: two voices close to Andres, not to each other, only the closer is named")
        c.expect(two.assign(["s1": [1, 0.05, 0], "s2": [0.97, 0.15, 0]]), ["s1": "Andres", "s2": "Andres"],
                 "over-split: two halves of one voice, close to Andres and to each other, both named")
        c.expect(two.assign(["s1": [1, 0.05, 0], "s2": [0.05, 1, 0]]), ["s1": "Andres", "s2": "Kai"],
                 "one-to-one: two voices, two names")
        let close = SpeakerRegistry(profiles: [andres, P(name: "Ann", embedding: [0.98, 0.2, 0])])
        c.expect(close.bestMatch(for: [1, 0.1, 0]), nil, "margin: two profiles about as close name nobody")
        c.expect(close.bestMatch(for: [1, -0.3, 0]), "Andres", "margin: one clearly closer is named")

        try r9Scratch("voices") { dir in
            let file = dir.appendingPathComponent("speakers.json")
            var registry = SpeakerRegistry(file: file, legacy: nil)
            for _ in 0..<3 { try registry.learn(name: "Ann", embedding: [1, 0]) }
            try registry.learn(name: "Ann", embedding: [0, 1])
            let ann = SpeakerRegistry(file: file, legacy: nil).profiles.first
            c.expect(ann?.samples, 4, "mean: samples counts the voices learned")
            c.expect(ann.map { SpeakerRegistry.cosine($0.embedding, [1, 0]) > 0.9 }, true,
                     "mean: weighted by them, one wrong naming moves a known voice by a little")
            let at = Date(timeIntervalSince1970: 1_800_000_000)
            try registry.heard(["Ann", "nobody"], at: at)
            c.expect(SpeakerRegistry(file: file, legacy: nil).profiles.first?.lastHeard, at, "heard: lastHeard is noted")
            let raced = dir.appendingPathComponent("raced.json")
            var sheet = SpeakerRegistry(file: raced, legacy: nil)
            try sheet.learn(name: "Ann", embedding: [1, 0])
            try sheet.learn(name: "Kai", embedding: [0, 1])
            var loaded = SpeakerRegistry(file: raced, legacy: nil)
            try sheet.forget("Ann")
            try loaded.heard(["Ann", "Kai"], at: at)
            c.expect(SpeakerRegistry(file: raced, legacy: nil).profiles.map { [$0.name, "\($0.lastHeard == at)"] },
                     [["Kai", "true"]], "heard: a voice forgotten between load and save stays forgotten, the rest noted")
            try registry.learn(name: "Bob", embedding: [0, 1])
            try registry.rename("Ann", to: "Bob")
            let bob = SpeakerRegistry(file: file, legacy: nil).profiles.first
            c.expect([bob?.samples, bob?.lastHeard == at ? 1 : 0], [5, 1], "rename: a merge keeps both counts and the date")

            try Data(#"[{"name":"Old","embedding":[1,0]}]"#.utf8).write(to: file)
            registry = SpeakerRegistry(file: file, legacy: nil)
            c.expect(registry.profiles.map(\.samples), [nil], "migration: a profile from before reads, with no count")
            try registry.learn(name: "Old", embedding: [0, 1])
            c.expect(SpeakerRegistry(file: file, legacy: nil).profiles.first.map { [$0.embedding, [Float($0.samples ?? 0)]] },
                     [[0.5, 0.5], [2]], "migration: and counts as one voice")
        }
    }

    /// P1-3: a moved or renamed app left open at login pointing at nothing.
    private func staleLoginItem(_ c: Checks) throws {
        print("\nR9 data: open at login after the app moved")
        try r9Scratch("login") { dir in
            let fm = FileManager.default
            let plist = dir.appendingPathComponent("com.meetfacts.Meetfacts.plist")
            let old = dir.appendingPathComponent("Applications/Meetfacts.app/Contents/MacOS/meetfacts").path
            let here = dir.appendingPathComponent("Apps/Meetfacts.app/Contents/MacOS/meetfacts").path
            let err = dir.appendingPathComponent("err.log").path
            func agent() -> [String: Any]? {
                (try? Data(contentsOf: plist))
                    .flatMap { try? PropertyListSerialization.propertyList(from: $0, format: nil) as? [String: Any] }
            }
            func make(_ executable: String) throws {
                try fm.createDirectory(atPath: (executable as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
                fm.createFile(atPath: executable, contents: Data(), attributes: [.posixPermissions: 0o755])
            }
            func pointAt(_ executable: String) throws {
                try PropertyListSerialization.data(
                    fromPropertyList: LoginItem.plist(executable: executable, outLog: err, errLog: err), format: .xml, options: 0)
                    .write(to: plist)
            }
            c.expect(LoginItem.status(plist: plist, executable: here), .off, "status: no plist is off")
            c.expect(LoginItem.repairIfStale(plist: plist, executable: here, installed: true), false,
                     "repair: and off is left off")
            try make(old)
            try pointAt(old)
            c.expect(LoginItem.status(plist: plist, executable: here), .stale(old),
                     "status: a plist starting another copy is stale, and says which")
            let before = try Data(contentsOf: plist)
            c.expect(LoginItem.repairIfStale(plist: plist, executable: here, installed: true), false,
                     "repair: a second copy opened elsewhere leaves open at login with the one still there")
            c.expect(try Data(contentsOf: plist), before, "repair: which leaves the plist as it was")
            try fm.removeItem(atPath: old)
            c.expect(LoginItem.repairIfStale(plist: plist, executable: here, installed: false), false,
                     "repair: never from a disk image or a translocated copy")
            c.expect(LoginItem.repairIfStale(
                plist: plist, executable: "/Volumes/Meetfacts/Meetfacts.app/Contents/MacOS/meetfacts", installed: true),
                false, "repair: nor from a copy under /Volumes, though the old one is gone")
            c.expect(try Data(contentsOf: plist), before, "repair: which leave the plist as it was")
            c.expect(LoginItem.repairIfStale(plist: plist, executable: here, installed: true), true,
                     "repair: the app moved, its old path gone, from a real install the plist is rewritten")
            c.expect([LoginItem.program(in: plist), agent()?["StandardErrorPath"] as? String], [here, err],
                     "repair: to start this copy, the rest of it kept")
            c.expect(LoginItem.status(plist: plist, executable: here), .ok, "status: and it is ok")
            c.expect(LoginItem.repairIfStale(plist: plist, executable: here, installed: true), false,
                     "repair: once is enough")
            let link = dir.appendingPathComponent("Linked.app")
            try fm.createSymbolicLink(at: link, withDestinationURL: dir.appendingPathComponent("Apps/Meetfacts.app"))
            try make(here)
            c.expect(LoginItem.status(plist: plist, executable: link.path + "/Contents/MacOS/meetfacts"), .ok,
                     "status: the same copy through a link is not stale")

            try pointAt(dir.appendingPathComponent("apps/meetfacts.app/Contents/MacOS/meetfacts").path)
            let cased = try Data(contentsOf: plist)
            let caseless = (try? dir.resourceValues(forKeys: [.volumeSupportsCaseSensitiveNamesKey]))?
                .volumeSupportsCaseSensitiveNames == false
            c.expect(LoginItem.repairIfStale(plist: plist, executable: here, installed: true), !caseless,
                     "repair: on a volume that ignores case, a path that differs only in case is this copy")
            if caseless {
                c.expect([LoginItem.status(plist: plist, executable: here) == .ok, (try Data(contentsOf: plist)) == cased],
                         [true, true], "status: not stale, and the plist left as it was")
            }
        }
    }

    /// P3-20: a recording's length ran on the wall clock.
    private func clockSetBack(_ c: Checks) throws {
        print("\nR9 data: the clock set back")
        try r9Scratch("clock") { root in
            let session = try RecordingSession(root: root, consent: nil)
            let k0 = session.startedClock
            c.expect(session.captured(at: k0 + 120), 120, "length: two minutes recorded, by the continuous clock")
            // Stopped two minutes in, with the clock set back an hour meanwhile.
            session.stop(endedAt: session.startedAt.addingTimeInterval(-3_600), endedClock: k0 + 120)
            let meta = (try? Data(contentsOf: session.dir.appendingPathComponent("meta.json")))
                .flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }
            c.expect(meta?["duration_seconds"] as? Int, 120, "length: meta.json says two minutes, not none")
            c.expect(MicRecorder.continuous >= k0, true, "length: the continuous clock never runs back")
        }
        let day: TimeInterval = 86_400
        let seen = Date(timeIntervalSince1970: 1_794_052_800), back = seen.addingTimeInterval(-10 * day)
        c.expect(Trial.latest(clock: back, tick: 160, first: (seen, 100)), seen.addingTimeInterval(60),
                 "trial: set back, the latest time seen counts on with the continuous clock")
        c.expect(Trial.latest(clock: seen.addingTimeInterval(day), tick: 100 + day, first: (seen, 100)), seen.addingTimeInterval(day),
                 "trial: running on as it should, the clock is the time")
        c.expect(Trial.latest(clock: seen.addingTimeInterval(300), tick: 160, first: (seen, 100)), seen.addingTimeInterval(300),
                 "trial: and a few minutes' correction is taken as it is")
        let start = seen.addingTimeInterval(-29.5 * day)
        // Review: set 45 days ahead for a minute and back, the latest time
        // seen stayed 45 days on, and the trial was over for good.
        let looks = [(10, 45 * day + 10), (60, 45 * day + 60), (70, 70)].map { elapsed, ahead in
            Trial.latest(clock: seen.addingTimeInterval(ahead), tick: 100 + TimeInterval(elapsed), first: (seen, 100))
        }
        c.expect(looks.map { $0.timeIntervalSince(seen) }, [610, 660, 70],
                 "trial: 45 days ahead for a minute, the latest time seen moves as far as the continuous clock and 10 minutes")
        c.expect([Trial.started(start, clock: seen.addingTimeInterval(70), latest: looks[2]) == start,
                  Entitlement.resolve(record: nil, trialStarted: Trial.started(start, clock: seen.addingTimeInterval(70),
                                                                              latest: looks[2]), now: seen.addingTimeInterval(70))
                    == .trial(daysLeft: 1)], [true, true],
                 "trial: and the clock put back, the trial is as it was, its one day left")
        let setBack = Trial.latest(clock: back, tick: 170, first: (seen, 100))
        c.expect(Entitlement.resolve(record: nil, trialStarted: Trial.started(start, clock: back, latest: setBack), now: back),
                 .trial(daysLeft: 1), "trial: while the clock set back ten days still gives no day more")
        c.expect(Entitlement.resolve(record: nil, trialStarted: start, now: back), .trial(daysLeft: 11),
                 "trial: taken as it reads, a clock set back ten days gave ten days more")
        c.expect(Entitlement.resolve(
            record: nil, trialStarted: Trial.started(start, clock: back, latest: seen), now: back), .trial(daysLeft: 1),
            "trial: counted from the latest time seen, it has the one day left it had")
        c.expect(Trial.started(start, clock: seen.addingTimeInterval(day), latest: seen.addingTimeInterval(day)), start,
                 "trial: and a clock that was never set back moves nothing")
        c.expect(Trial.latest(back), back, "trial: outside the menu-bar app, nothing is kept or read")
    }

    /// Review: at a stop, a keychain read that failed — locked, or
    /// `errSecInteractionNotAllowed` — read as no licence, and switched Pro
    /// off. The real vault with only its read replaced: no keychain.
    private func proRecheck(_ c: Checks) {
        print("\nR9 data: Pro asked again at a stop")
        let now = Date(timeIntervalSince1970: 1_794_052_800)
        let ended = now.addingTimeInterval(-40 * 86_400), live = now.addingTimeInterval(-86_400)
        func vault(_ status: OSStatus) -> KeychainVault {
            KeychainVault(service: "com.meetfacts.Meetfacts.selftest.licence", copyItem: { _, _ in status })
        }
        c.expect([vault(errSecInteractionNotAllowed).lookup() == nil, vault(errSecItemNotFound).lookup() == .some(nil)],
                 [true, true], "licence: a read the keychain won't perform is no answer, unlike nothing stored")
        c.expect([errSecInteractionNotAllowed, errSecAuthFailed].map {
            LicenceStore.proEnded(in: vault($0), trialStarted: ended, now: now)
        }, [false, false], "recheck: a failed read ends nothing, and so says nothing, though the trial is over")
        c.expect(LicenceStore.proEnded(in: vault(errSecItemNotFound), trialStarted: ended, now: now), true,
                 "recheck: nothing stored and the trial over, Pro has ended")
        c.expect(LicenceStore.proEnded(in: vault(errSecItemNotFound), trialStarted: live, now: now), false,
                 "recheck: and a trial still running goes on")
    }

    /// P1-2: a pause left on blocked meeting nudges and updates for good.
    private func forgottenPause(_ c: Checks) throws {
        print("\nR9 data: a forgotten pause")
        let hour: TimeInterval = 3600
        c.expect([1, 2, 11.9, 12, 30].map { AppController.afterPause($0 * hour, noted: false) },
                 [.carryOn, .note, .note, .end, .end], "pause: a notice at 2 hours, the end at 12")
        c.expect([2, 11.9, 12].map { AppController.afterPause($0 * hour, noted: true) }, [.carryOn, .carryOn, .end],
                 "pause: the notice once, the end whatever")
        try r9Scratch("pause") { root in
            let session = try RecordingSession(root: root, consent: nil)
            let k0 = session.startedClock, d0 = session.startedAt
            c.expect(session.pausedFor(clock: k0 + 5), nil, "pause: none running, nothing to count")
            session.pause(now: session.startedUptime + 600, clock: k0 + 600, date: d0.addingTimeInterval(600))
            // Uptime stands still while the Mac sleeps; the continuous clock does not.
            let later = k0 + 600 + 12 * hour
            // To the millisecond: the clock's own value leaves a rounding trace in the sum.
            let paused = session.pausedFor(clock: later).map { ($0 * 1000).rounded() / 1000 }
            c.expect(paused, 12 * hour, "pause: counted on the clock that runs through sleep")
            c.expect(AppController.afterPause(paused ?? 0, noted: true), .end,
                     "pause: so a weekend asleep ends it on waking")
            c.expect(session.captured(at: later), 600, "pause: the recording stands where the pause began")
            session.stop()
            let meta = (try? Data(contentsOf: session.dir.appendingPathComponent("meta.json")))
                .flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }
            c.expect([meta?["ended"] as? String, (meta?["duration_seconds"] as? Int).map(String.init)],
                     [ISO8601DateFormatter().string(from: d0.addingTimeInterval(600)), "600"],
                     "pause: ended where the pause began, ten minutes long")
        }
        c.expect(StillPaused.notice("Weekly sync").title, "Meetfacts — Still paused on Weekly sync",
                 "still paused: names the meeting that looks live")
        c.expect(StillPaused.notice(nil).title, "Meetfacts — Still paused on a meeting", "still paused: or says a meeting")
        c.expect(StillPaused.notificationCategory.actions.map(\.title), ["Resume", "Stop and Record This"],
                 "still paused: with Resume, and Stop and Record This")
    }

    /// P2-5: free space around 2 GB raised and cleared the warning all day.
    private func diskHysteresis(_ c: Checks) {
        print("\nR9 data: disk space")
        c.expect([1.95e9, 2.05e9].map { AppController.lowDisk(Int($0), showing: false) }, [true, false],
                 "disk: raised under 2 GB")
        c.expect([2.95e9, 3.05e9].map { AppController.lowDisk(Int($0), showing: true) }, [true, false],
                 "disk: cleared only over 3 GB")
        let banners = MainActor.assumeIsolated { Self.diskBanners() }
        c.expect(banners[0], 1, "disk: 1.95 and 2.05 GB in turn for a day of checks, one banner")
        c.expect([banners[1], banners[2]], [1, 1], "disk: idle, the menu row and no banner")
        c.expect(banners[3], 2, "disk: a recording starting brings the banner")
        c.expect(MainActor.assumeIsolated {
            AppController.holdsAlert("doctor.microphone", onboarding: false, undecided: false, idle: true)
        }, false, "disk: idle holds back nothing else")

        print("\nR9 data: the microphone off on purpose")
        let denied = AppController.problemID(Check(name: "microphone", status: .fail("denied"), remediation: nil))
        c.expect([denied, "\(Health.severity(of: denied))"], ["doctor.microphone.off", "warning"],
                 "mic off: switched off in Privacy & Security, a row that warns, not the filled badge")
        let broken = AppController.problemID(Check(name: "microphone", status: .fail("unknown state"), remediation: nil))
        c.expect([broken, "\(Health.severity(of: broken))"], ["doctor.microphone", "critical"],
                 "mic off: anything else wrong with it still fills the badge")
    }

    /// "Only … left" banners after a day of flapping; banners and rows while
    /// idle; banners once a recording starts.
    @MainActor
    private static func diskBanners() -> [Int] {
        var idle = false, posts = 0, clock = Date(timeIntervalSince1970: 1_800_000_000)
        let health = Health(
            deferring: { AppController.holdsAlert($0, onboarding: false, undecided: false, idle: idle) }, now: { clock }
        ) { if !$0.title.contains("enough") { posts += 1 } }
        func check(_ free: Double) {
            if AppController.lowDisk(Int(free), showing: health.problems.contains { $0.id == "disk.space" }) {
                health.report("disk.space", "Only a little disk space left")
            } else {
                health.clear("disk.space", resolved: "There’s enough disk space again")
            }
        }
        for i in 0..<320 {
            check(i.isMultiple(of: 2) ? 1.95e9 : 2.05e9)
            clock.addTimeInterval(90)
        }
        let flapped = posts
        check(3.5e9)
        clock.addTimeInterval(3600)
        idle = true
        check(1.5e9)
        let quiet = [posts, health.problems.count]
        idle = false
        health.releaseDeferred()
        return [flapped] + quiet + [posts]
    }

    /// P2-8: a session that fails for good was retried, with a banner, at every launch.
    private func failedTranscriptions(_ c: Checks) throws {
        print("\nR9 data: failed transcriptions")
        try r9Scratch("failed") { root in
            func session(_ name: String, log lines: [String]) throws {
                let dir = root.appendingPathComponent(name, isDirectory: true)
                try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
                try JSONSerialization.data(withJSONObject: ["files": ["mic": "mic.caf"]])
                    .write(to: dir.appendingPathComponent("meta.json"))
                try Data(lines.map { "2026-11-07T10:00:00Z \($0)\n" }.joined().utf8)
                    .write(to: dir.appendingPathComponent("transcribe.log"))
            }
            try session("2026.11.07-1000", log: ["transcribing mic.caf (parakeet)", "transcription failed: engine"])
            try session("2026.11.07-1100", log: ["transcription failed: engine", "transcription failed: engine"])
            try session("2026.11.07-1200", log: ["not transcribed: models missing", "not transcribed: models missing"])
            try session("2026.11.07-1300", log: [])
            c.expect(["1000", "1100", "1200"].map { TranscriptionCoordinator.failures(in: root.appendingPathComponent("2026.11.07-\($0)")) },
                     [1, 2, 0], "failures: counted from transcribe.log, not the models' wait")
            let queued = TranscriptionCoordinator.pending(in: root, recover: false, skipping: []).transcribe
            c.expect(queued.map(\.lastPathComponent), ["2026.11.07-1000", "2026.11.07-1200", "2026.11.07-1300"],
                     "failures: after two, a session is left for Retry; one, or the models' wait, is tried again")

            // P3-16: the launch scan read every meta.json in each of its passes.
            let metas = MetaReads()
            _ = TranscriptionCoordinator.compressionRetries(in: root, skipping: [], meta: metas.json)
            let again = TranscriptionCoordinator.pending(in: root, recover: true, skipping: [], metas: metas).transcribe
            c.expect([metas.reads, again.count], [4, 3], "scan: four sessions, four reads of meta.json, whatever the passes")
        }
        try r9Scratch("ready") { dir in
            let file = dir.appendingPathComponent("config.json")
            let restore = Self.setEnv("MEETFACTS_CONFIG", file.path)
            defer { restore() }
            c.expect(Config.notifyTranscriptReady(), true, "transcript ready: on unless switched off")
            try Data(#"{"notify_transcript_ready": false}"#.utf8).write(to: file)
            c.expect(Config.notifyTranscriptReady(), false, "transcript ready: notify_transcript_ready switches it off")
        }
    }

    /// P3-14/15: model leftovers were never swept, and an import from HoldFn
    /// put 480 MB on disk twice.
    private func modelLeftovers(_ c: Checks) throws {
        print("\nR9 data: model leftovers")
        try r9Scratch("models") { dir in
            let fm = FileManager.default
            let root = dir.appendingPathComponent("Models", isDirectory: true)
            let outside = dir.appendingPathComponent("elsewhere", isDirectory: true)
            let old = Date().addingTimeInterval(-2 * 86_400)
            for name in [".staging-A", ".removed-C", ".download-old", ".download-new", "parakeet", ".other-D"] {
                try fm.createDirectory(at: root.appendingPathComponent(name), withIntermediateDirectories: true)
                try Data("x".utf8).write(to: root.appendingPathComponent("\(name)/file"))
            }
            try fm.createDirectory(at: outside, withIntermediateDirectories: true)
            try fm.createSymbolicLink(at: root.appendingPathComponent(".staging-link"), withDestinationURL: outside)
            try Data("x".utf8).write(to: root.appendingPathComponent(".staging-file"))
            for path in [".download-old/file", ".download-old"] {
                try fm.setAttributes([.modificationDate: old], ofItemAtPath: root.appendingPathComponent(path).path)
            }
            let store = LocalModelStore(root: root)
            // Review: a replace that stopped between its two moves left the
            // old model only in `.replaced-…`, and the sweep deleted it.
            try store.importModel(from: LocalModelChecks.synthetic(.diarization, in: dir), allowUnpinned: true)
            try fm.copyItem(at: store.directory(for: .diarization), to: root.appendingPathComponent(".replaced-B"))
            try fm.copyItem(at: LocalModelChecks.synthetic(.parakeetV3, in: dir), to: root.appendingPathComponent(".replaced-E"))
            let held = HeldFolder(root)
            c.expect([held?.lock() == true, store.sweepLeftovers().isEmpty], [true, true],
                     "sweep: nothing while an import holds the store's lock")
            held?.unlock()
            c.expect(store.sweepLeftovers().sorted(), [".download-old", ".removed-C", ".replaced-B", ".staging-A"],
                     "sweep: the store's own leftovers, and a download untouched for a day")
            c.expect(((try? fm.contentsOfDirectory(atPath: root.path)) ?? []).sorted(),
                     [".download-new", ".other-D", ".replaced-E", ".staging-file", ".staging-link", "parakeet",
                      LocalModel.diarization.folder],
                     "sweep: never a download in progress, a model, another name, a file or a link")
            c.expect(fm.fileExists(atPath: root.appendingPathComponent(".replaced-E").path), true,
                     "sweep: nor a model set aside by a replace that never finished, the only copy of it")
            c.expect(fm.fileExists(atPath: outside.path), true, "sweep: nor what a link points at")

            let model = LocalModel.allCases[0]
            let source = dir.appendingPathComponent("weights.bin")
            try Data((0..<300_000).map { UInt8($0 % 251) }).write(to: source)
            var made: [(Int64, String)] = []
            for (name, clone) in [("cloned.bin", true), ("copied.bin", false)] {
                let input = try FileHandle(forReadingFrom: source)
                defer { try? input.close() }
                made.append(try LocalModelStore.copyFile(model, "weights.bin", from: input, to: dir.appendingPathComponent(name), clone: clone))
            }
            c.expect(made.map(\.0), [300_000, 300_000], "import: cloned or copied, the same size")
            c.expect(made[0].1 == made[1].1 && made[0].1.count == 64, true, "import: and the same hash")
            c.expect([try Data(contentsOf: dir.appendingPathComponent("cloned.bin")) == Data(contentsOf: source)], [true],
                     "import: the clone holds the bytes")
            let input = try FileHandle(forReadingFrom: source)
            defer { try? input.close() }
            c.expect([LocalModelStore.clone(input, to: dir.appendingPathComponent("again.bin")),
                      LocalModelStore.clone(input, to: dir.appendingPathComponent("again.bin"))], [true, false],
                     "import: a clone on APFS, and never over a file already there")
        }
    }

    /// P3-19: a rewrite by a build that didn't know a field dropped it.
    private func transcriptRoundTrip(_ c: Checks) throws {
        print("\nR9 data: a transcript from a newer build")
        try r9Scratch("transcript") { dir in
            let file = dir.appendingPathComponent("transcript.json")
            let newer = #"""
                {"engine":"parakeet","model":"v3","created_at":"2026-11-07T10:00:00Z","mic":"Ann",
                 "pauses":[{"at_ms":500,"wall_seconds":60}],"schema":4,"flag":true,"none":null,
                 "speaker_colors":{"Ann":3,"them 1":[1,2.5]},
                 "segments":[{"speaker":"them 1","start_ms":0,"end_ms":900,"text":"Hello","confidence":0.93},
                             {"speaker":"Ann","start_ms":1000,"end_ms":1900,"text":"Hi"}]}
                """#
            try Data(newer.utf8).write(to: file)
            func value(_ data: Data) throws -> JSONValue { try JSONDecoder().decode(JSONValue.self, from: data) }
            try Transcript.read(from: dir).write(to: dir)
            c.expect(try value(Data(contentsOf: file)), try value(Data(newer.utf8)),
                     "round trip: read and written back, every field is as it was, those it doesn't know too")
            var renamed = try Transcript.read(from: dir)
            renamed.segments[0].speaker = "Bob"
            try renamed.write(to: dir)
            let back = try JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? [String: Any]
            let first = (back?["segments"] as? [[String: Any]])?.first
            c.expect([first?["speaker"] as? String, (first?["confidence"] as? Double).map { "\($0)" },
                      back?["mic"] as? String, (back?["pauses"] as? [Any]).map { "\($0.count)" },
                      (back?["schema"] as? Int).map(String.init)],
                     ["Bob", "0.93", "Ann", "1", "4"], "round trip: a speaker renamed, pauses, mic and the rest kept")
            c.expect(SessionStore.transcript(in: dir)?.segments.map(\.others.isEmpty), [true, true],
                     "round trip: a read only to show it skips the segments' extras")
        }
    }

    /// What `body` writes to stderr, which is the LaunchAgent's log.
    func r9Logged(_ body: () throws -> Void) rethrows -> String {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("meetfacts-r9-stderr-\(UUID().uuidString)")
        FileManager.default.createFile(atPath: file.path, contents: nil)
        defer { try? FileManager.default.removeItem(at: file) }
        fflush(stderr)
        let saved = dup(2), log = open(file.path, O_WRONLY | O_APPEND)
        dup2(log, 2)
        close(log)
        defer {
            fflush(stderr)
            dup2(saved, 2)
            close(saved)
        }
        try body()
        return (try? String(contentsOf: file, encoding: .utf8)) ?? ""
    }

    /// P3-21/23: writes on the app's own schedule said nothing, and the logs
    /// were never cut back.
    private func loggedWrites(_ c: Checks) throws {
        print("\nR9 data: writes the app makes by itself, and its logs")
        try r9Scratch("writes") { home in
            let fm = FileManager.default
            let session = home.appendingPathComponent("2026.11.07-1000", isDirectory: true)
            try fm.createDirectory(at: session, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o755])
            let tightened = r9Logged { SessionStore.tighten(session) }
            c.expect([tightened.contains("made 2026.11.07-1000 owner-only"), r9Logged { SessionStore.tighten(session) }.isEmpty],
                     [true, true], "logged: a session folder made owner-only, once")
            let licence = home.appendingPathComponent(Uninstall.leftovers[0])
            try fm.createDirectory(at: licence.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data("old".utf8).write(to: licence)
            let removed = r9Logged { Uninstall.removeLeftovers(home: home) }
            c.expect([removed.contains("removed Library/Application Support/Meetfacts/licence.txt"),
                      r9Logged { Uninstall.removeLeftovers(home: home) }.isEmpty], [true, true],
                     "logged: the old licence file removed, once")
            let config = home.appendingPathComponent("config.json")
            try Data(#"{"alerts_ntfy_url":"https://example.invalid","auto_stop":true}"#.utf8).write(to: config)
            let restore = Self.setEnv("MEETFACTS_CONFIG", config.path)
            defer { restore() }
            let dropped = r9Logged { Config.dropRetiredKeys() }
            c.expect([dropped.contains("removed the old ntfy settings"), Config.load()?["auto_stop"] as? Bool == true],
                     [true, true], "logged: retired settings removed, the rest kept")
            let defaults = Self.scratchDefaults()
            let remembered = r9Logged { Config.rememberRoot(home, defaults) }
            c.expect([remembered.contains("recordings folders remembered"), r9Logged { Config.rememberRoot(home, defaults) }.isEmpty],
                     [true, true], "logged: the recordings folders remembered, written only when they change")

            let log = home.appendingPathComponent("meetfacts.err.log")
            let line = Data(String(repeating: "x", count: 99).utf8) + Data([0x0A])
            var big = Data()
            for _ in 0..<60_000 { big.append(line) }
            big.append(Data("the last line\n".utf8))
            try big.write(to: log)
            c.expect(LoginItem.trimLog(at: log.path, limit: 5_000_000, kept: 1_000_000), true, "logs: past 5 MB, cut")
            let kept = try Data(contentsOf: log)
            c.expect([kept.count <= 1_000_000, kept.first == 0x78, String(decoding: kept.suffix(14), as: UTF8.self) == "the last line\n"],
                     [true, true, true], "logs: to the last 1 MB, from a line's start, its end as it was")
            c.expect(LoginItem.trimLog(at: log.path, limit: 5_000_000, kept: 1_000_000), false, "logs: under 5 MB, left alone")
        }
    }
}
