import AppKit
import SwiftUI

/// Round 10, fixes only: one check per fix. Every file a check writes is in
/// a scratch folder of its own; nothing reads or writes this Mac's settings,
/// voices, recordings, LaunchAgent or keychain.
extension SelfTest {
    func r10(_ c: Checks) throws {
        print("\nRound 10: fixes")
        try forgetOnlyThatVoice(c)
        try correctedName(c)
        try heardOnMain(c)
        try splitVoiceRenamed(c)
        fallbackAfterStop(c)
        try legacyLogNamesNobody(c)
        soundCheckInCard(c)
        noticesAtLaunch(c)
        isolated(c)
        try failingWrites(c)
        settingsStayOnScreen(c)
        speakerStoreLock(c)
        keychainScope(c)
    }

    /// holdfn#82: a profiled build keeps its items in the data-protection keychain.
    private func keychainScope(_ c: Checks) {
        let item: [String: Any] = [kSecAttrService as String: "x"]
        c.expect([Keychain.scoped(item, modern: false)[kSecUseDataProtectionKeychain as String] == nil,
                  Keychain.scoped(item, modern: true)[kSecUseDataProtectionKeychain as String] as? Bool == true],
                 [true, true], "keychain: without the profile the login keychain; with it, the data-protection one")
        c.expect([Keychain.combined(errSecItemNotFound, errSecSuccess), Keychain.combined(errSecItemNotFound, errSecItemNotFound),
                  Keychain.combined(errSecInteractionNotAllowed, errSecItemNotFound)],
                 [errSecSuccess, errSecItemNotFound, errSecInteractionNotAllowed],
                 "keychain: a delete takes it from either keychain; nothing in both is not found; a refusal is said")
        c.expect([Keychain.mayPrompt(team: "5SB3S8ESR3"), Keychain.mayPrompt(team: nil), Keychain.mayPrompt(team: "ABCDE12345")],
                 [true, false, false], "keychain: only a build signed by our team may ask for the password; an ad-hoc build never does")
        let plain = Install.entitlements(profiled: false), profiled = Install.entitlements(profiled: true)
        let kept = ["com.apple.security.device.audio-input", "com.apple.security.personal-information.calendars"]
        c.expect(kept.map { [plain[$0] as? Bool, profiled[$0] as? Bool] }, [[true, true], [true, true]],
                 "entitlements: the mic and the calendar, with or without a profile")
        c.expect([plain.count == 2, profiled["com.apple.application-identifier"] as? String == "5SB3S8ESR3.com.meetfacts.Meetfacts",
                  profiled["keychain-access-groups"] as? [String] == ["5SB3S8ESR3.com.meetfacts.Meetfacts"]],
                 [true, true, true], "entitlements: with a profile, the app id and its keychain access group, nothing more")
        let now = Date()
        let good: [String: Any] = [
            "TeamIdentifier": ["5SB3S8ESR3"], "ProvisionsAllDevices": true, "ExpirationDate": now.addingTimeInterval(86_400),
            "Entitlements": ["com.apple.application-identifier": "5SB3S8ESR3.com.meetfacts.Meetfacts",
                             "keychain-access-groups": ["5SB3S8ESR3.*"]],
        ]
        func with(_ key: String, _ value: Any) -> [String: Any] { good.merging([key: value]) { $1 } }
        let problems = [
            Install.profileProblem(good, now: now),
            Install.profileProblem(with("TeamIdentifier", ["XXXXXXXXXX"]), now: now),
            Install.profileProblem(with("Entitlements", ["com.apple.application-identifier": "5SB3S8ESR3.com.holdfn.HoldFn",
                                                         "keychain-access-groups": ["5SB3S8ESR3.*"]]), now: now),
            Install.profileProblem(with("ProvisionsAllDevices", false), now: now),
            Install.profileProblem(with("ExpirationDate", now.addingTimeInterval(-1)), now: now),
            Install.profileProblem(with("Entitlements", ["com.apple.application-identifier": "5SB3S8ESR3.com.meetfacts.Meetfacts"]),
                                   now: now),
        ].map { $0 == nil ? "ok" : "refused" }
        c.expect(problems, ["ok", "refused", "refused", "refused", "refused", "refused"],
                 "profile: Meetfacts' Developer ID profile in date with the group; another team's, HoldFn's, "
                    + "a development one, an expired one or one without the group stops the build")
    }

    /// meetfacts#75: the CLI and the app take turns at the voice file.
    private func speakerStoreLock(_ c: Checks) {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("meetfacts-lock-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appendingPathComponent("speakers.json.lock")
        c.expect((try? SpeakerStoreLock.with(at: url) { "ran" }) ?? "failed", "ran", "speakers lock: free, the change runs")
        // The other process stood in for by a second open of the file: flock
        // locks belong to the open, so the two exclude each other as two
        // processes do.
        let other = open(url.path, O_RDWR)
        guard other >= 0, flock(other, LOCK_EX | LOCK_NB) == 0 else { return c.expect(false, true, "speakers lock: held by another") }
        var ran = false
        let began = Date()
        let busy: Bool
        do {
            try SpeakerStoreLock.with(at: url, wait: 0.3) { ran = true }
            busy = false
        } catch is SpeakerStoreLock.Busy {
            busy = true
        } catch {
            busy = false
        }
        c.expect([busy, ran, Date().timeIntervalSince(began) >= 0.3], [true, false, true],
                 "speakers lock: held by the other side, the change waits, then says so and changes nothing")
        flock(other, LOCK_UN)
        close(other)
        c.expect((try? SpeakerStoreLock.with(at: url, wait: 0.3) { "ran" }) ?? "failed", "ran", "speakers lock: let go, it runs")
    }

    /// The Settings window: every page in the sidebar once, Home above the
    /// groups, and a size that fits a 13-inch MacBook Air.
    private func settingsStayOnScreen(_ c: Checks) {
        let grouped = SettingsSheet.Tab.allCases.filter { $0.group != nil }
        c.expect(grouped.count, SettingsSheet.Tab.allCases.count - 1, "settings: every page but Home sits in a sidebar group")
        c.expect(SettingsSheet.Tab.home.group == nil, true, "settings: Home stands above the groups")
        let size = MainActor.assumeIsolated { SettingsWindowController.defaultSize }
        let minimum = MainActor.assumeIsolated { SettingsWindowController.minimumSize }
        c.expect(size.width >= minimum.width && size.height <= 800, true, "settings: wide, and short enough for a laptop")
    }

    /// A folder of the check's own, gone when it ends.
    private func r10Scratch(_ name: String, _ body: (URL) throws -> Void) throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("meetfacts-r10-\(name)-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        try body(dir)
    }

    /// #4: Forget took every voice within the threshold of the forgotten one
    /// out of the older copy, whoever's it was.
    private func forgetOnlyThatVoice(_ c: Checks) throws {
        try r10Scratch("forget") { dir in
            typealias P = SpeakerRegistry.Profile
            let file = dir.appendingPathComponent("speakers.json")
            let legacy = dir.appendingPathComponent("legacy/speakers.json")
            try FileManager.default.createDirectory(at: legacy.deletingLastPathComponent(), withIntermediateDirectories: true)
            // Carl at 0.78 to Ann: within the threshold, someone else.
            let ann: [Float] = [1, 0, 0], annThen: [Float] = [0.95, 0.312, 0], carl: [Float] = [0.78, 0, 0.626]
            try JSONEncoder().encode([P(name: "Ann", embedding: ann), P(name: "Bob", embedding: [0, 1, 0])]).write(to: file)
            try JSONEncoder().encode([P(name: "Ann", embedding: annThen), P(name: "Carl", embedding: carl)]).write(to: legacy)
            var registry = SpeakerRegistry(file: file, legacy: legacy)
            // Ann's voice print as it was copied, under the name she had then.
            try SetAside.keep(file, "corrupt", copying: JSONEncoder().encode([P(name: "Annie", embedding: ann)]))
            try registry.forget("Ann")
            let copies = (SetAside.kept(file, "legacy") + SetAside.kept(file, "corrupt")).compactMap(SpeakerRegistry.profiles(at:))
            c.expect(copies.joined().map(\.name), ["Carl"],
                     "forget: Carl, a voice close to Ann's that only the older copy holds, stays")
            c.expect(SpeakerRegistry(file: file, legacy: nil).profiles.map(\.name), ["Bob"],
                     "forget: and Ann is gone everywhere, from the copy under her name and under her old one")

            // As 1.2.20 left a correction: Grace's voice print under Gracie too.
            let grace: [Float] = [0.2, 0.9, 0.4]
            try JSONEncoder().encode([P(name: "Gracie", embedding: grace), P(name: "Grace", embedding: grace),
                                      P(name: "Kai", embedding: [0, 0, 1])]).write(to: file)
            var corrected = SpeakerRegistry(file: file, legacy: nil)
            try corrected.forget("Grace")
            c.expect(SpeakerRegistry(file: file, legacy: nil).profiles.map(\.name), ["Kai"],
                     "forget: Grace takes her voice print under Gracie with it")
        }
    }

    /// #3: a name corrected in a session left two profiles of one voice,
    /// which the margin took for two people as close, naming nobody. A
    /// mistyped name's own voice print is renamed now; a name wrongly given
    /// to someone else's voice keeps its profile, and the margin still holds
    /// between two people who only sound alike (R9's own case, in r9Data).
    private func correctedName(_ c: Checks) throws {
        try r10Scratch("corrected") { dir in
            let registryFile = dir.appendingPathComponent("speakers-registry.json")
            let restore = Self.setEnv("MEETFACTS_SPEAKERS", registryFile.path)
            defer { restore() }
            typealias P = SpeakerRegistry.Profile
            /// A session whose one remote voice is labelled `label`.
            func session(_ label: String, _ voice: [Float]) throws {
                try Data(#"{"engine":"parakeet","model":"v3","created_at":"2026-11-10T10:00:00Z","segments":[{"speaker":"\#(label)","start_ms":0,"end_ms":900,"text":"Hi."}]}"#.utf8)
                    .write(to: dir.appendingPathComponent("transcript.json"))
                try SessionSpeakers(speakers: [.init(label: label, embedding: voice)]).write(to: dir)
            }
            let grace: [Float] = [0.2, 0.9, 0.4]
            try session("them", grace)
            try SpeakerNaming.rename("them", to: "Gracie", in: dir)
            try SpeakerNaming.rename("Gracie", to: "Grace", in: dir)
            var registry = SpeakerRegistry()
            c.expect(registry.profiles.map(\.name), ["Grace"], "naming: Gracie corrected to Grace renames her profile")
            c.expect([registry.assign(["s1": grace]), registry.assign(["s1": [0.25, 0.85, 0.45]])], [["s1": "Grace"], ["s1": "Grace"]],
                     "naming: and names Grace, for this meeting's voice and the next meeting's")

            // As 1.2.20 left a correction: two names on one voice print.
            try JSONEncoder().encode([P(name: "Gracie", embedding: grace), P(name: "Grace", embedding: grace)]).write(to: registryFile)
            c.expect(SpeakerRegistry().assign(["s1": [0.25, 0.85, 0.45]]), ["s1": "Grace"],
                     "naming: a registry with Gracie and Grace on one voice print names Grace")

            // Ann's name given to Bea's voice by a meeting, and put right.
            let ann: [Float] = [1, 0, 0], bea: [Float] = [0.9, 0.43589, 0]
            try JSONEncoder().encode([P(name: "Ann", embedding: ann)]).write(to: registryFile)
            try session("Ann", bea)
            try SpeakerNaming.rename("Ann", to: "Bea", in: dir)
            registry = SpeakerRegistry()
            // A voice at 0.951 to Ann and 0.947 to Bea.
            let y: Float = (0.947 - 0.9 * 0.951) / 0.43589
            let between: [Float] = [0.951, y, (1 - 0.951 * 0.951 - y * y).squareRoot()]
            c.expect([registry.profiles.map(\.name), registry.assign(["s1": between]).values.sorted()], [["Ann", "Bea"], []],
                     "naming: Ann wrongly given and corrected to Bea keeps Ann's profile, and a voice between them is nobody's")
        }
    }

    /// #5: who was heard was noted from the transcription actor while the
    /// Speakers sheet and naming wrote on main, each reading the voice file
    /// whole and writing it back. Now on main too (`matchVoices`, which the
    /// compiler holds to the main actor); here, what it does there.
    private func heardOnMain(_ c: Checks) throws {
        try r10Scratch("heard") { dir in
            let file = dir.appendingPathComponent("speakers.json")
            let restore = Self.setEnv("MEETFACTS_SPEAKERS", file.path)
            defer { restore() }
            var sheet = SpeakerRegistry()
            try sheet.learn(name: "Ann", embedding: [1, 0, 0])
            try sheet.learn(name: "Kai", embedding: [0, 1, 0])
            let result = SpeakerDiarizer.Result(
                turns: [.init(speakerId: "s1", start: 0, end: 5)], embeddings: ["s1": [0.98, 0.1, 0]])
            let (known, noted): (Set<String>, Bool) = MainActor.assumeIsolated {
                let match = TranscriptionCoordinator.matchVoices(result)
                return (match.labeler.known, (try? match.noted?.get()) != nil)
            }
            c.expect([known == ["Ann"], noted], [true, true], "heard: the call's voices are named, and noted, on main")
            c.expect(SpeakerRegistry(file: file, legacy: nil).profiles.map { "\($0.name) \($0.lastHeard != nil)" },
                     ["Ann true", "Kai false"], "heard: Ann's last heard is in the voice file, Kai's isn't")
        }
    }

    /// #7: both halves of a voice the diarizer split carry its name, and
    /// rename and merge changed only the first in the session's speakers.json.
    private func splitVoiceRenamed(_ c: Checks) throws {
        try r10Scratch("split") { dir in
            let restore = Self.setEnv("MEETFACTS_SPEAKERS", dir.appendingPathComponent("speakers-registry.json").path)
            defer { restore() }
            func session(_ labels: [String]) throws {
                let segments = labels.enumerated().map {
                    #"{"speaker":"\#($0.element)","start_ms":\#($0.offset * 1000),"end_ms":\#($0.offset * 1000 + 900),"text":"Hi."}"#
                }
                try Data(#"{"engine":"parakeet","model":"v3","created_at":"2026-11-10T10:00:00Z","segments":[\#(segments.joined(separator: ","))]}"#.utf8)
                    .write(to: dir.appendingPathComponent("transcript.json"))
                try SessionSpeakers(speakers: labels.enumerated().map {
                    .init(label: $0.element, embedding: [1, Float($0.offset) * 0.1, 0])
                }).write(to: dir)
            }
            func sidecar() -> [String] { SessionSpeakers.read(from: dir)?.speakers.map(\.label) ?? [] }
            try session(["Andres", "Andres"])
            try SpeakerNaming.rename("Andres", to: "Andreas", in: dir)
            c.expect(sidecar(), ["Andreas", "Andreas"], "rename: both halves of a split voice take the new name")
            c.expect(SpeakerRegistry().profiles.map { "\($0.name) \($0.samples ?? 0)" }, ["Andreas 2"],
                     "rename: and the voice is learned from both")
            try session(["them 1", "them 1", "Ann"])
            try SpeakerNaming.merge("them 1", into: "Ann", in: dir)
            c.expect(sidecar(), ["Ann", "Ann", "Ann"], "merge: both halves are merged")
        }
    }

    /// #9: the voice-processing fallback, queued, ran after a Stop that came
    /// first: it deleted the finished mic track and held the microphone.
    private func fallbackAfterStop(_ c: Checks) {
        func rebuild(_ discarding: Bool, _ stopped: Bool, _ track: Bool) -> MicRecorder.Rebuild {
            MicRecorder.rebuild(discarding: discarding, stopped: stopped, hasTrack: track)
        }
        c.expect([rebuild(true, true, false), rebuild(true, true, true), rebuild(false, true, true)], [.nothing, .nothing, .nothing],
                 "mic: a restart queued before Stop builds nothing after it, the fallback included")
        c.expect([rebuild(true, false, true), rebuild(false, false, true), rebuild(false, false, false)],
                 [.newTrack, .sameTrack, .nothing], "mic: before it, the fallback starts the track again, a restart carries it on")
    }

    /// #10: setting the old voice file aside named the voices that differ
    /// in err.log.
    private func legacyLogNamesNobody(_ c: Checks) throws {
        try r10Scratch("legacy-log") { dir in
            typealias P = SpeakerRegistry.Profile
            let file = dir.appendingPathComponent("speakers.json"), legacy = dir.appendingPathComponent("old.json")
            try JSONEncoder().encode([P(name: "Kai", embedding: [0, 1])]).write(to: file)
            try JSONEncoder().encode([P(name: "Kai", embedding: [0, 1]), P(name: "Zoe Example", embedding: [1, 0])]).write(to: legacy)
            let line = r9Logged { SpeakerRegistry.retireLegacy(legacy, current: file) }
            c.expect([line.contains("1 of its 2 voices differ"), line.contains("Zoe"), line.contains("Kai")], [true, false, false],
                     "legacy: the log counts the voices that differ, and names nobody")
        }
    }

    /// #2: in the welcome window, SwiftUI sized the Sound Check to no width
    /// before its own, and the autoresizing bars kept the lost inset,
    /// sticking out of their card. Never ordered in: off every screen.
    private func soundCheckInCard(_ c: Checks) {
        let frames: [String] = MainActor.assumeIsolated {
            let meter = SoundCheckView(rows: 2)
            let window = NSWindow(contentRect: NSRect(x: -30_000, y: -30_000, width: 300, height: 120), styleMask: [.borderless],
                                  backing: .buffered, defer: false)
            window.alphaValue = 0
            window.isReleasedWhenClosed = false
            window.contentView = NSHostingView(rootView: R10Meter(view: meter).frame(width: 260, height: 84))
            let end = Date().addingTimeInterval(0.3)
            while Date() < end { RunLoop.main.run(until: Date().addingTimeInterval(0.01)) }
            window.contentView?.layoutSubtreeIfNeeded()
            defer { window.close() }
            return meter.subviews.map { "\($0.frame.minX) \($0.frame.width)" }
        }
        c.expect(frames, Array(repeating: "20.0 220.0", count: 4),
                 "Sound Check: in the welcome window's card, every row 20 pt in from each side")
    }

    /// #6: health alerts, the nudge and "Still paused" outlived the run that
    /// posted them, and nothing withdrew them; the 2-hour pause notice and
    /// "Speech model needed" had no id to be withdrawn by.
    private func noticesAtLaunch(_ c: Checks) {
        let dir = URL(fileURLWithPath: "/tmp/Recordings/2026.11.10-1000")
        c.expect([Health.noticeID("disk.space"), Health.noticeID("rec.mic.stopped"), NoticeID.meetingNudge, NoticeID.longPause]
            .map(Notifications.leftOver), [true, true, true, true],
                 "launch: an earlier run's health alerts, nudge or Still paused, and long pause are withdrawn")
        c.expect([NoticeID.transcriptReady(dir), TranscriptionCoordinator.failureNotice(dir), NoticeID.speechModelNeeded,
                  Notifications.StoppedUnexpectedly.id, Updater.availableNotification, "meetfacts.incomplete.2026.11.10-1000"]
            .map(Notifications.leftOver), [false, false, false, false, false, false],
                 "launch: what is still true after it stays")
        Notifications.posting(Health.noticeID("disk.space"))
        c.expect(Notifications.leftovers([Health.noticeID("disk.space"), NoticeID.meetingNudge, NoticeID.transcriptReady(dir)]),
                 [NoticeID.meetingNudge], "launch: and what this run has said again under the same id stays too")
    }

    /// #8: the selftest itself reached this Mac's models folder and audio
    /// devices (and its Notification Center and HTTP cache, which the checks
    /// that did no longer touch).
    private func isolated(_ c: Checks) {
        c.expect(LocalModelStore.standard.root.path.hasPrefix(FileManager.default.temporaryDirectory.path), true,
                 "selftest: the run has a models folder of its own")
        let listed = MainActor.assumeIsolated { MenuBarController(statusBar: nil).microphones.count }
        c.expect(listed, 0, "selftest: a menu with no status item lists no microphones, so asks CoreAudio about none")
    }

    /// #1: a full disk aborted the app at its first log line, then at every
    /// relaunch: `FileHandle.write(_:)` raises when the write fails, and
    /// Swift can't catch it. Here stderr and a session's transcribe.log are
    /// a pipe nobody reads, so every write fails, and seeking too; a write
    /// that raised would end the selftest right here, with 134. SIGPIPE is
    /// ignored for this check alone, so the write fails rather than kills.
    private func failingWrites(_ c: Checks) throws {
        try r10Scratch("failing") { dir in
            var ends: [Int32] = [0, 0]
            guard pipe(&ends) == 0 else { return c.expect(false, true, "writes: a pipe to fail on") }
            close(ends[0])
            try FileManager.default.createSymbolicLink(
                atPath: dir.appendingPathComponent("transcribe.log").path, withDestinationPath: "/dev/fd/\(ends[1])")
            let sigpipe = signal(SIGPIPE, SIG_IGN)
            fflush(stderr)
            let saved = dup(2)
            dup2(ends[1], 2)
            logError(Data("a line nobody reads\n".utf8))
            TranscriptionCoordinator.appendLog(dir, "a line nobody reads")
            dup2(saved, 2)
            close(saved)
            close(ends[1])
            signal(SIGPIPE, sigpipe)
            c.expect(true, true, "writes: a log line that can't be written, to err.log or transcribe.log, is dropped, not fatal")

            // A transcribe.log whose end can't be found: a pipe, read here.
            var open: [Int32] = [0, 0]
            guard pipe(&open) == 0 else { return c.expect(false, true, "writes: a pipe to read") }
            let log = dir.appendingPathComponent("transcribe.log")
            try FileManager.default.removeItem(at: log)
            try FileManager.default.createSymbolicLink(atPath: log.path, withDestinationPath: "/dev/fd/\(open[1])")
            TranscriptionCoordinator.appendLog(dir, "over the start")
            close(open[1])
            let reader = FileHandle(fileDescriptor: open[0], closeOnDealloc: true)
            c.expect((try? reader.readToEnd()).flatMap { $0 }?.count ?? 0, 0,
                     "writes: where transcribe.log's end can't be found, nothing is written over its start")
        }
    }
}

/// The welcome window's meter, as it hosts it.
private struct R10Meter: NSViewRepresentable {
    let view: SoundCheckView
    func makeNSView(context: Context) -> SoundCheckView { view }
    func updateNSView(_ nsView: SoundCheckView, context: Context) {}
}
