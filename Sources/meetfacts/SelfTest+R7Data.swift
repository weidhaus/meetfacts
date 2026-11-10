import AVFoundation
import Foundation

/// Round 7, data safety: writes that survive, and corrupt files set aside
/// rather than overwritten.
extension SelfTest {
    func r7Data(_ c: Checks) throws {
        summaryReply(c)
        try compressionOnAFullDisk(c)
        try transcriptsKept(c)
        try corruptVoices(c)
        try unreadableSettings(c)
        try unreadableMeta(c)
        try crashWhileTranscribing(c)
        try legacyVoicesRetired(c)
        try compressionPerTrack(c)
        try unreadableOrUnavailable(c)
        writeFailuresOnce(c)
    }

    /// A folder of the check's own, gone when it ends.
    private func r7Scratch(_ name: String, _ body: (URL) throws -> Void) throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("meetfacts-r7-\(name)-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        try body(dir)
    }

    /// A track as MicRecorder writes it: 16-bit LPCM in CAF, 48 kHz mono.
    private func r7Track(_ url: URL, seconds: Double) throws {
        let settings: [String: Any] = [
            AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: 48_000.0, AVNumberOfChannelsKey: 1,
            AVLinearPCMBitDepthKey: 16, AVLinearPCMIsFloatKey: false, AVLinearPCMIsBigEndianKey: false,
        ]
        let file = try AVAudioFile(forWriting: url, settings: settings, commonFormat: .pcmFormatFloat32, interleaved: false)
        let frames = AVAudioFrameCount(48_000 * seconds)
        let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: frames)!
        buffer.frameLength = frames
        // Noise, not a tone: it compresses like speech does, not to nothing.
        var seed: UInt32 = 7
        for i in 0..<Int(frames) {
            seed = seed &* 1_664_525 &+ 1_013_904_223
            buffer.floatChannelData![0][i] = 0.2 * (Float(seed >> 8) / Float(1 << 24) - 0.5)
        }
        try file.write(from: buffer)
    }

    private func r7Meta(_ dir: URL, _ extra: [String: Any] = [:]) throws {
        let meta = ["files": ["mic": "mic.caf"], "compressed": false].merging(extra) { $1 }
        try JSONSerialization.data(withJSONObject: meta).write(to: dir.appendingPathComponent("meta.json"))
    }

    private func r7MetaRead(_ dir: URL) -> [String: Any]? {
        (try? Data(contentsOf: dir.appendingPathComponent("meta.json")))
            .flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }
    }

    private func r7IsAAC(_ url: URL) -> Bool {
        ((try? AVAudioFile(forReading: url))?.fileFormat.settings[AVFormatIDKey] as? NSNumber)?.uint32Value
            == kAudioFormatMPEG4AAC
    }

    /// Runs `body` with every file this process writes capped at `bytes` —
    /// a disk that fills up at that size — and SIGXFSZ ignored, as a full
    /// disk kills nobody. Both are put back before it returns.
    private func r7Capped<T>(_ bytes: Int, _ body: () throws -> T) rethrows -> T {
        var was = rlimit()
        getrlimit(RLIMIT_FSIZE, &was)
        var capped = was
        capped.rlim_cur = rlim_t(bytes)
        let handler = signal(SIGXFSZ, SIG_IGN)
        setrlimit(RLIMIT_FSIZE, &capped)
        defer {
            setrlimit(RLIMIT_FSIZE, &was)
            signal(SIGXFSZ, handler)
        }
        return try body()
    }

    /// P1-1: the encoder writes its packet table as the file closes and
    /// does not report a failure there — the encode "succeeded", the result
    /// was unreadable, and it replaced the only copy of the track.
    private func compressionOnAFullDisk(_ c: Checks) throws {
        print("\nR7 data: compression on a full disk")
        try r7Scratch("aac") { dir in
            let fm = FileManager.default
            let source = dir.appendingPathComponent("source.caf")
            try r7Track(source, seconds: 20)
            let original = try Data(contentsOf: source)
            let probe = dir.appendingPathComponent("probe.caf")
            try Transcode.encode(from: source, to: probe)
            let full = try fm.attributesOfItem(atPath: probe.path)[.size] as! Int
            try fm.removeItem(at: probe)

            var reproduced = 0, lost: [Int] = [], compressedAtFull = false
            let track = dir.appendingPathComponent("mic.caf")
            for back in stride(from: 4096, through: 0, by: -256) {
                let cap = full - back
                try? fm.removeItem(at: track)
                try fm.copyItem(at: source, to: track)
                let (bug, compressed): (Bool, Bool) = r7Capped(cap) {
                    let returned = (try? Transcode.encode(from: source, to: probe)) != nil
                    let bug = returned && (try? Transcode.verify(probe, against: source)) == nil
                    try? fm.removeItem(at: probe)
                    return (bug, Transcode.toAAC(track))
                }
                if bug { reproduced += 1 }
                if back == 0 { compressedAtFull = compressed }
                let kept = compressed
                    ? (try? Transcode.verify(track, against: source)) != nil
                    : (try? Data(contentsOf: track)) == original
                if !kept { lost.append(cap) }
            }
            let leftovers = try fm.contentsOfDirectory(atPath: dir.path).filter { $0.hasSuffix(".tmp") }
            c.expect(reproduced > 0, true,
                     "full disk: reproduced — the disk fills as the file closes, encode returns, the file can't be read")
            c.expect(lost, [], "full disk: the track is never lost — kept as it was, or replaced by AAC that reads back")
            c.expect(leftovers, [], "full disk: no half-written copy is left behind")
            c.expect(compressedAtFull, true, "full disk: with just enough room, it compresses")
        }
    }

    /// P2-2: an old banner's Retry ran the queue over a transcript that had
    /// been edited since.
    private func transcriptsKept(_ c: Checks) throws {
        print("\nR7 data: a transcript is never transcribed over")
        try r7Scratch("kept") { root in
            let dir = root.appendingPathComponent("2026.11.07-0900", isDirectory: true)
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            c.expect(TranscriptionCoordinator.transcribed(dir), false, "kept: no transcript, so the queue may write one")
            try Data("{\"segm".utf8).write(to: dir.appendingPathComponent("transcript.json"))
            c.expect(TranscriptionCoordinator.transcribed(dir), false,
                     "kept: one that can't be read does not count (and is kept beside the new one)")
            try Transcript(engine: "t", model: "t", created_at: "now",
                           segments: [.init(speaker: "Ada", start_ms: 0, end_ms: 900, text: "Edited by hand.")])
                .write(to: dir)
            c.expect(TranscriptionCoordinator.transcribed(dir), true,
                     "kept: one that reads is done — a queued run, an old Retry included, is skipped")
            let slash = URL(fileURLWithPath: dir.path + "/", isDirectory: true)
            c.expect([TranscriptionCoordinator.failureNotice(dir), TranscriptionCoordinator.failureNotice(slash)],
                     Array(repeating: "transcription-failed:\(dir.standardizedFileURL.path)", count: 2),
                     "kept: one failure banner per session, however its folder is spelled, for a success to take away")
        }
    }

    /// P2-3: a registry that didn't decode loaded as no voices, and the next
    /// voice named was saved over all of them.
    private func corruptVoices(_ c: Checks) throws {
        print("\nR7 data: voice profiles that can't be read are kept")
        try r7Scratch("voices") { dir in
            let url = dir.appendingPathComponent("speakers.json")
            let restore = Self.setEnv("MEETFACTS_SPEAKERS", url.path)
            defer { restore() }
            let damaged = Data("[{\"name\":\"Ada\",\"embedding\":[0.1,".utf8)
            try damaged.write(to: url)
            c.expect(DoctorReport.checkVoiceProfiles(url).status.isFail, true, "voices: doctor says they can't be read")
            var registry = SpeakerRegistry()
            c.expect(registry.profiles.count, 0, "voices: none of them are used")
            try registry.learn(name: "Grace", embedding: [1, 0])
            try registry.learn(name: "Kai", embedding: [0, 1])
            let kept = SetAside.kept(url, "corrupt")
            c.expect(kept.count, 1, "voices: naming a voice keeps the damaged file first, once")
            c.expect(kept.first.flatMap { try? Data(contentsOf: $0) }, damaged, "voices: byte for byte")
            c.expect(SpeakerRegistry().profiles.map(\.name), ["Grace", "Kai"], "voices: and the new file reads")
            c.expect(DoctorReport.checkVoiceProfiles(url).status.isWarn, true, "voices: doctor says where the old one is")

            try Data("not json".utf8).write(to: url)
            var again = SpeakerRegistry()
            try again.forget("Grace")
            c.expect([SetAside.kept(url, "corrupt").count, kept.first.flatMap { try? Data(contentsOf: $0) } == damaged ? 1 : 0],
                     [2, 1], "voices: a second damaged file is kept too, never over the first")
        }
    }

    /// P2-4: a config that didn't parse read as no settings, and the next
    /// change wrote a file holding only that one key.
    private func unreadableSettings(_ c: Checks) throws {
        print("\nR7 data: a settings file that can't be read is never written over")
        try r7Scratch("config") { dir in
            let url = dir.appendingPathComponent("config.json")
            let restore = Self.setEnv("MEETFACTS_CONFIG", url.path)
            defer { restore() }
            c.expect([Config.isUnreadable(), DoctorReport.checkSettings().status.isFail], [false, false],
                     "settings: no file is not an unreadable one")
            let broken = Data("{\"recordings_dir\": \"/Volumes/NAS/Meetings\", \"on_stop\": \"hook-\(UUID())\"".utf8)
            try broken.write(to: url)
            c.expect(Config.isUnreadable(), true, "settings: a file that doesn't parse is unreadable")
            var refused: [String] = []
            let writes: [() throws -> Void] = [{ try Config.set("theme", to: "teal") }, { try Config.remove("on_stop") }]
            for write in writes {
                do { try write() } catch is Config.Unreadable { refused.append("refused") } catch { refused.append("\(error)") }
            }
            c.expect(refused, ["refused", "refused"], "settings: set and remove refuse rather than write a new file over it")
            c.expect(try Data(contentsOf: url), broken, "settings: the file is as it was")
            _ = Config.load()
            let kept = SetAside.kept(url, "broken")
            c.expect(kept.count, 1, "settings: a copy is kept beside it, once however often it is read")
            c.expect(kept.first.flatMap { try? Data(contentsOf: $0) }, broken, "settings: byte for byte")
            let mode = kept.first.flatMap { try? FileManager.default.attributesOfItem(atPath: $0.path)[.posixPermissions] }
            c.expect((mode as? NSNumber)?.intValue, 0o600, "settings: owner-only, as it may hold a token")
            let doctor = DoctorReport.checkSettings()
            c.expect(doctor.status.isFail, true, "settings: doctor fails")
            print("    doctor: \(doctor.status.text)  → \(doctor.remediation ?? "")")
            c.expect(SettingSave.failed.contains("can’t read its settings file"), true,
                     "settings: Settings says why nothing saves")
            let menu = MainActor.assumeIsolated { MenuBarController.sentence(for: Config.Unreadable(), writing: dir) }
            c.expect(menu.contains("Fix the file"), true, "settings: and so does the menu")

            try Data("{\"theme\": \"amber\"}".utf8).write(to: url)
            try Config.set("auto_stop", to: false)
            c.expect([Config.isUnreadable(), DoctorReport.checkSettings().status.isFail, Config.theme() == "amber"],
                     [false, false, true], "settings: mended, it reads and saves again, keeping what was in it")
        }
    }

    /// P2-5: a meta.json cut short stranded its session: "failed" at every
    /// launch, and Retry could not help.
    private func unreadableMeta(_ c: Checks) throws {
        print("\nR7 data: a session whose meta.json can't be read")
        try r7Scratch("meta") { root in
            let dir = root.appendingPathComponent("2026.11.07-1000", isDirectory: true)
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            try r7Track(dir.appendingPathComponent("mic.caf"), seconds: 0.5)
            let cut = Data("{\"files\": {\"mic\": \"mic.c".utf8)
            try cut.write(to: dir.appendingPathComponent("meta.json"))
            let midRun = TranscriptionCoordinator.pending(in: root, recover: false, skipping: [])
            c.expect([midRun.transcribe.count, (try? Data(contentsOf: dir.appendingPathComponent("meta.json"))) == cut ? 1 : 0],
                     [0, 1], "meta: mid-run it is neither queued to fail nor touched")
            let later = Date().addingTimeInterval(2 * TranscriptionCoordinator.liveWindow)
            let launch = TranscriptionCoordinator.pending(in: root, recover: true, skipping: [], now: later)
            c.expect(launch.transcribe.map(\.lastPathComponent), ["2026.11.07-1000"],
                     "meta: at launch it is rebuilt from the tracks, as after a crash, and queued")
            c.expect(r7MetaRead(dir)?["recovered"] as? Bool, true, "meta: the rebuilt one reads")
            c.expect(SetAside.kept(dir.appendingPathComponent("meta.json"), "corrupt").first.flatMap { try? Data(contentsOf: $0) },
                     cut, "meta: and the one cut short is kept beside it")

            let locked = root.appendingPathComponent("2026.11.07-1030", isDirectory: true)
            try FileManager.default.createDirectory(at: locked, withIntermediateDirectories: true)
            try r7Track(locked.appendingPathComponent("mic.caf"), seconds: 0.5)
            try r7Meta(locked, ["title": "kept as it is"])
            let meta = locked.appendingPathComponent("meta.json"), original = try Data(contentsOf: meta)
            try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: meta.path)
            let refused = TranscriptionCoordinator.pending(in: root, recover: true, skipping: [], now: later)
            try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: meta.path)
            c.expect([refused.transcribe.contains { $0.lastPathComponent == "2026.11.07-1030" },
                      (try? Data(contentsOf: meta)) == original, SetAside.kept(meta, "corrupt").isEmpty], [false, true, true],
                     "meta: one that can't be read at all (not allowed) is left as it is, pending, never rebuilt")
        }
    }

    /// P2-6: a recording that crashes the speech model crashed the app at
    /// every launch, cutting any recording made in between.
    private func crashWhileTranscribing(_ c: Checks) throws {
        print("\nR7 data: a crash while transcribing")
        try r7Scratch("crash") { root in
            let fm = FileManager.default
            let dir = root.appendingPathComponent("2026.11.07-1100", isDirectory: true)
            try fm.createDirectory(at: dir, withIntermediateDirectories: true)
            try r7Track(dir.appendingPathComponent("mic.caf"), seconds: 0.5)
            try r7Meta(dir)
            let marker = TranscriptionCoordinator.transcribingMarker
            let fd = RecordingSession.lockLive(dir, marker)
            let running = TranscriptionCoordinator.pending(in: root, recover: true, skipping: [])
            c.expect([running.transcribe.count, running.interrupted.count], [0, 0],
                     "crash: one being transcribed now, here or by another copy, is left to it")
            close(fd)
            let after = TranscriptionCoordinator.pending(in: root, recover: true, skipping: [])
            c.expect([after.transcribe.count, after.interrupted.count], [0, 1],
                     "crash: its marker left behind, it is not tried again on its own")
            c.expect(TranscriptionCoordinator.markInterrupted(dir), true, "crash: it is marked failed")
            let tail = SessionStore.NoTranscript.logTail(in: dir)
            c.expect(SessionStore.NoTranscript.reason(logTail: tail, modelsReady: true, transcriptionEnabled: true), .failed,
                     "crash: the window shows it failed, with Retry")
            c.expect(SessionStore.NoTranscript.failureReason(logTail: tail), TranscriptionCoordinator.interruptedReason,
                     "crash: and says why in plain words")
            c.expect(TranscriptionCoordinator.markInterrupted(dir), false, "crash: once, not at every launch")
            c.expect(fm.fileExists(atPath: dir.appendingPathComponent(TranscriptionCoordinator.untranscribable).path), false,
                     "crash: never given up on for good")
        }
    }

    /// P2-9: the old registry was copied, never removed, so a forgotten
    /// voice came back the moment the new one went.
    private func legacyVoicesRetired(_ c: Checks) throws {
        print("\nR7 data: the old copy of the voice profiles")
        c.expect(SpeakerRegistry.migrationSource() == nil, true,
                 "legacy: this run's registry is its own, so the real old copy is never read or removed")
        try r7Scratch("home") { home in
            let fm = FileManager.default
            let legacy = home.appendingPathComponent(".config/meetfacts/speakers.json")
            let current = home.appendingPathComponent("Library/Application Support/Meetfacts/speakers.json")
            try fm.createDirectory(at: legacy.deletingLastPathComponent(), withIntermediateDirectories: true)
            func voices(_ names: [String]) -> Data {
                try! JSONEncoder().encode(names.map { SpeakerRegistry.Profile(name: $0, embedding: [0.5, 0.5]) })
            }
            /// What became of the legacy copy (round 9): "deleted", "set aside"
            /// beside the new file, or "kept" where it was. `newer`: the new
            /// file was saved after the legacy one (an edit since the copy).
            func retired(legacy old: Data, current new: Data?, newer: Bool = false) throws -> String {
                for kept in SetAside.kept(current, "legacy") { try fm.removeItem(at: kept) }
                try old.write(to: legacy)
                if let new {
                    try fm.createDirectory(at: current.deletingLastPathComponent(), withIntermediateDirectories: true)
                    try new.write(to: current)
                    let now = Date()
                    try fm.setAttributes([.modificationDate: now], ofItemAtPath: legacy.path)
                    try fm.setAttributes([.modificationDate: now.addingTimeInterval(newer ? 60 : -60)],
                                         ofItemAtPath: current.path)
                } else {
                    try? fm.removeItem(at: current)
                }
                SpeakerRegistry.migrate(from: legacy, to: current)
                SpeakerRegistry.retireLegacy(legacy, current: current)
                if fm.fileExists(atPath: legacy.path) { return "kept" }
                return SetAside.kept(current, "legacy").map { try? Data(contentsOf: $0) } == [old] ? "set aside" : "deleted"
            }
            c.expect(try retired(legacy: voices(["Ada", "Kai"]), current: nil), "deleted",
                     "legacy: copied forward, and removed once the copy reads with every voice")
            c.expect(SpeakerRegistry.profiles(at: current)?.count, 2, "legacy: the voices are in the new file")
            c.expect(try retired(legacy: voices(["Ada", "Kai"]), current: voices(["Ada"])), "set aside",
                     "legacy: set aside beside the new file while that has fewer voices")
            c.expect(try retired(legacy: voices(["Ada", "Kai"]), current: voices(["Ada"]), newer: true), "set aside",
                     "legacy: and when the new file was edited since: nothing it alone holds is deleted")
            c.expect(try retired(legacy: voices(["Ada", "Kai"]), current: voices([]), newer: true), "set aside",
                     "legacy: set aside when the new file is empty")
            c.expect(try retired(legacy: voices(["Ada"]), current: Data("[{".utf8)), "kept",
                     "legacy: kept while the new file can't be read")
            c.expect(try retired(legacy: Data("[{".utf8), current: voices(["Ada"])), "kept",
                     "legacy: kept when it can't be read itself")
            c.expect(try retired(legacy: voices(["Ada", "Kai"]), current: voices(["Bob", "Eve"])), "set aside",
                     "legacy: set aside while the new file has as many voices, but not the same ones")
            let aside = current.deletingLastPathComponent().appendingPathComponent("speakers.json.corrupt-2026-11-01-120000")
            try Data("[{".utf8).write(to: aside)
            c.expect(try retired(legacy: voices(["Ada", "Kai"]), current: voices(["Ada"]), newer: true), "set aside",
                     "legacy: set aside, not deleted, while an unreadable registry is kept beside the new one")
            try fm.removeItem(at: aside)
        }
        try legacyVoicesKept(c)
    }

    /// P1 (review): the new registry unreadable, one voice named or
    /// forgotten, and the legacy copy — the only readable one of the rest —
    /// was deleted at the next launch.
    private func legacyVoicesKept(_ c: Checks) throws {
        try r7Scratch("home") { home in
            let fm = FileManager.default
            let legacy = home.appendingPathComponent(".config/meetfacts/speakers.json")
            let current = home.appendingPathComponent("Library/Application Support/Meetfacts/speakers.json")
            let five = ["Ada", "Kai", "Bob", "Eve", "Max"]
            let damaged = Data("[{\"name\":\"Ada\",\"embedding\":[0.1,".utf8)
            /// Each name its own voice: Forget takes voices within the
            /// threshold of the one forgotten out of the old copies too.
            func voices(_ names: [String]) -> Data {
                try! JSONEncoder().encode(names.map { name in
                    SpeakerRegistry.Profile(name: name, embedding: (five + ["Zoe"]).map { $0 == name ? 1 : 0 })
                })
            }
            func names(_ url: URL) -> [String]? { SpeakerRegistry.profiles(at: url)?.map(\.name) }
            /// The old copy, where it was or set aside beside the new file (round 9).
            func older() -> [String]? { names(legacy) ?? SetAside.kept(current, "legacy").first.flatMap(names) }
            /// A month-old legacy file, the new one as given, and an unreadable
            /// one already kept beside it when `kept`.
            func setUp(legacy old: Data, current new: Data, kept: Bool = false) throws {
                try? fm.removeItem(at: current.deletingLastPathComponent())
                try fm.createDirectory(at: current.deletingLastPathComponent(), withIntermediateDirectories: true)
                try fm.createDirectory(at: legacy.deletingLastPathComponent(), withIntermediateDirectories: true)
                try old.write(to: legacy)
                try fm.setAttributes([.modificationDate: Date().addingTimeInterval(-86_400 * 30)], ofItemAtPath: legacy.path)
                try new.write(to: current)
                if kept {
                    try damaged.write(to: current.deletingLastPathComponent()
                        .appendingPathComponent("speakers.json.corrupt-2026-11-01-120000"))
                }
            }
            func registry() -> SpeakerRegistry { SpeakerRegistry(file: current, legacy: legacy) }

            try setUp(legacy: voices(five), current: damaged)
            var named = registry()
            c.expect(named.profiles.map(\.name), five, "legacy: the new file unreadable, the old copy comes forward")
            c.expect(SetAside.kept(current, "corrupt").map { try? Data(contentsOf: $0) }, [damaged],
                     "legacy: and the unreadable one is kept beside it, byte for byte")
            try named.learn(name: "Zoe", embedding: [1, 0])
            _ = registry()
            c.expect(names(current), five + ["Zoe"], "legacy: naming a voice then, every voice still reads at the next launch")

            try setUp(legacy: voices(five), current: damaged)
            var forgetting = registry()
            try forgetting.forget("Zoe")
            _ = registry()
            c.expect(names(current), five, "legacy: and forgetting one loses none of the others")

            try setUp(legacy: Data("[{".utf8), current: damaged)
            var neither = registry()
            try neither.learn(name: "Zoe", embedding: [1, 0])
            _ = registry()
            c.expect([fm.fileExists(atPath: legacy.path), names(current) == ["Zoe"]], [true, true],
                     "legacy: an old copy that can't be read either is never removed")

            try setUp(legacy: voices(five), current: voices(["Zoe"]), kept: true)
            var aside = registry()
            c.expect(older(), five, "legacy: kept at launch while an unreadable registry sits beside the new one")
            try aside.forget("Zoe")
            c.expect(older(), five, "legacy: forgetting a voice it doesn't hold leaves it as it was")
            try aside.forget("Ada")
            c.expect([older(), names(current)], [["Kai", "Bob", "Eve", "Max"], []],
                     "legacy: forgetting one it holds writes it again without that voice, never deletes the rest")
            _ = registry()
            c.expect(older(), ["Kai", "Bob", "Eve", "Max"], "legacy: and the next launch keeps it")

            try setUp(legacy: voices(["Ada", "Kai"]), current: voices(["Kai", "Zoe"]), kept: true)
            var covered = registry()
            try covered.forget("Ada")
            c.expect([older() != nil, names(current) == ["Kai", "Zoe"]], [false, true],
                     "legacy: removed once every other voice in it is in the new file")

            try setUp(legacy: Data("[{".utf8), current: voices(["Zoe"]))
            var unread = registry()
            try unread.forget("Zoe")
            c.expect(try Data(contentsOf: legacy), Data("[{".utf8),
                     "legacy: forgetting leaves an old copy that can't be read as it is")
        }
    }

    /// P3: compression marked a session done when a track had failed.
    private func compressionPerTrack(_ c: Checks) throws {
        print("\nR7 data: compression is per track")
        try r7Scratch("tracks") { root in
            let dir = root.appendingPathComponent("2026.11.07-1200", isDirectory: true)
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            let mic = dir.appendingPathComponent("mic.caf"), system = dir.appendingPathComponent("system.caf")
            try r7Track(mic, seconds: 0.5)
            try Data(repeating: 9, count: 4096).write(to: system)
            try r7Meta(dir, ["files": ["mic": "mic.caf", "system": "system.caf"]])
            TranscriptionCoordinator.compressIfPending(in: dir)
            c.expect([r7IsAAC(mic), r7MetaRead(dir)?["compressed"] as? Bool == false], [true, true],
                     "tracks: the one that compressed is AAC, and the session still says it is not done")
            c.expect(r7MetaRead(dir)?["compress_failed"] as? [String], ["system.caf"], "tracks: naming the one that failed")
            c.expect(TranscriptionCoordinator.uncompressed(in: root, skipping: []), [],
                     "tracks: with transcription off, it is not taken up (and its hook run) again at every launch")
            c.expect(r7MetaRead(dir)?["compress_attempts"] as? Int, 1, "tracks: counting the attempt")
            let encoded = try Data(contentsOf: mic)
            func retried(free: Int) -> [String] {
                TranscriptionCoordinator.compressionRetries(in: root, skipping: [], free: { _ in free }).map(\.lastPathComponent)
            }
            c.expect([retried(free: 8_192), retried(free: 8_191)], [["2026.11.07-1200"], []],
                     "tracks: tried again at launch, only with twice the failed track's size free")
            c.expect((TranscriptionCoordinator.freeBytes(at: dir) ?? 0) > 0, true, "tracks: as the volume says it is")
            var launches: [Int] = []
            while !retried(free: .max).isEmpty, launches.count < 5 {
                TranscriptionCoordinator.compressIfPending(in: dir)
                launches.append(r7MetaRead(dir)?["compress_attempts"] as? Int ?? 0)
            }
            c.expect(launches, [2, 3], "tracks: three attempts in all, then it is left as LPCM")
            c.expect([try Data(contentsOf: system) == Data(repeating: 9, count: 4096), try Data(contentsOf: mic) == encoded],
                     [true, true], "tracks: the one that fails kept byte for byte, the one compressed never encoded twice")
            try r7Track(system, seconds: 0.5)
            TranscriptionCoordinator.compressIfPending(in: dir)
            c.expect([r7IsAAC(system), r7MetaRead(dir)?["compressed"] as? Bool == true,
                      r7MetaRead(dir)?["compress_failed"] == nil, r7MetaRead(dir)?["compress_attempts"] == nil,
                      (try? Data(contentsOf: mic)) == encoded],
                     [true, true, true, true, true], "tracks: the next time, the other is compressed, and the first left alone")
        }
    }

    /// P3: a session was given up on for good when its tracks could not be
    /// read at all — evicted to iCloud, on a volume gone away — not only
    /// when they were not audio.
    private func unreadableOrUnavailable(_ c: Checks) throws {
        print("\nR7 data: unreadable audio, and audio that can't be got at")
        try r7Scratch("io") { dir in
            struct Refusing: TranscriptionEngine {
                var name: String { "refusing" }
                var model: String { "refusing" }
                func prepare() async throws {}
                func transcribe(_ audio: URL) async throws -> [TranscriptSegment] { throw CocoaError(.fileReadUnknown) }
                func release() async {}
            }
            try Data(repeating: 3, count: 4096).write(to: dir.appendingPathComponent("noise.caf"))
            try r7Track(dir.appendingPathComponent("locked.caf"), seconds: 0.5)
            try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: dir.appendingPathComponent("locked.caf").path)
            defer {
                try? FileManager.default.setAttributes(
                    [.posixPermissions: 0o600], ofItemAtPath: dir.appendingPathComponent("locked.caf").path)
            }
            func forGood(_ name: String) -> String {
                let meta = SessionMeta(tracks: [.init(file: name, speaker: "me", offsetMs: 0)])
                do {
                    _ = try runBlocking {
                        try await TranscriptionCoordinator.segments(of: meta, in: dir, engine: Refusing(), labeler: nil)
                    }
                    return "transcribed"
                } catch let nothing as TranscriptionCoordinator.NothingTranscribed {
                    return nothing.forGood ? "for good" : "retried"
                } catch {
                    return "\(error)"
                }
            }
            c.expect([forGood("noise.caf"), forGood("locked.caf")], ["for good", "retried"],
                     "io: bytes that are not audio are given up on; a file that can't be read is tried again")
        }
    }

    /// P3: a full disk logged a line per buffer, about a hundred a second.
    private func writeFailuresOnce(_ c: Checks) {
        print("\nR7 data: failed writes are logged once a run")
        var writes = WriteFailures()
        let full = CocoaError(.fileWriteOutOfSpace)
        let lines = [writes.note(full, track: "test"), writes.note(full, track: "test"), writes.note(nil, track: "test"),
                     writes.note(nil, track: "test"), writes.note(full, track: "test")]
        c.expect(lines.map { $0 != nil }, [true, false, true, false, true],
                 "writes: the first failure of a run, and the success that ends it; nothing in between")
        c.expect(lines[2]?.contains("after 2 failed"), true, "writes: saying how many failed")
    }
}

private extension CheckStatus {
    var isFail: Bool { if case .fail = self { true } else { false } }
    var isWarn: Bool { if case .warn = self { true } else { false } }
    var text: String {
        switch self {
        case .ok: "ok"
        case .warn(let s), .fail(let s): s
        }
    }
}

extension SelfTest {
    /// A reasoning model that spent its whole reply thinking left no text,
    /// and the failure read as an unreadable reply. It is named for what it
    /// is now, and the request caps the reply and turns thinking off.
    private func summaryReply(_ c: Checks) {
        func reply(_ json: String) -> String {
            do { return try OMLXEngine.reply(from: Data(json.utf8)) } catch { return SessionStore.summaryFailure(error) }
        }
        c.expect(reply(#"{"choices":[{"message":{"content":"{\"title\":\"x\"}"},"finish_reason":"stop"}]}"#),
                 #"{"title":"x"}"#, "summary reply: the text is returned")
        let outOfRoom = reply(#"{"choices":[{"message":{"content":null,"reasoning_content":"…"},"finish_reason":"length"}]}"#)
        c.expect(outOfRoom.hasPrefix("The model used up its whole reply without writing the summary."), true,
                 "summary reply: none, stopped at the limit, says the model ran out of room")
        c.expect(reply(#"{"choices":[{"message":{"content":"  "},"finish_reason":"length"}]}"#) == outOfRoom, true,
                 "summary reply: blank text at the limit counts as none")
        c.expect(reply(#"{"choices":[{"message":{"content":"{\"title\":\"Budg"},"finish_reason":"length"}]}"#) == outOfRoom,
                 true, "summary reply: text cut off at the limit ran out of room too, never returned as if whole")
        c.expect(reply(#"{"choices":[]}"#).hasPrefix("The model’s reply could not be read"), true,
                 "summary reply: anything else is a reply that could not be read")
        c.expect(OMLXEngine.replyTokens, 8_192, "summary reply: capped, never unbounded")
    }
}
