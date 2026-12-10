import Foundation

// MARK: - oMLX model types, audio cleanup, and the sibling host

extension SelfTest {
    /// Which oMLX model types are offered as summary models, and what an
    /// empty choice resolves to.
    ///
    /// The type filter is the fix for "oMLX is running but serving no text
    /// model" beside a server full of working chat models: oMLX reports the
    /// mlx-vlm conversions — most text models people actually run — as
    /// `vlm`, and an `llm`-only filter found nothing on such a server.
    func omlxModelTypes(_ c: Checks) throws {
        print("\nOMLXEngine.models — which types can write a summary")
        guard let server = LoopbackHTTP.start() else {
            c.expect(false, true, "a loopback listener could be opened")
            return
        }
        defer { server.stop() }
        let host = URL(string: server.base)!

        // The shapes oMLX 0.8.5 answers with: text under both spellings —
        // the mlx-vlm conversions included — and the non-chat kinds beside
        // them.
        let mixed = #"""
        {"models":[
          {"id":"glm-ocr","model_type":"vlm","loaded":true},
          {"id":"chat-mlx-lm","model_type":"llm","loaded":false},
          {"id":"qwen-vlm","model_type":"vlm","loaded":true},
          {"id":"embeddings","model_type":"embedding","loaded":true},
          {"id":"stt","model_type":"audio_stt","loaded":true},
          {"id":"tts","model_type":"audio_tts","loaded":false},
          {"id":"reranker","model_type":"reranker","loaded":false},
          {"id":"decision","model_type":"decision","loaded":true}
        ]}
        """#
        server.plan(LoopbackHTTP.Reply(status: 200, body: mixed))
        let engine = OMLXEngine(host: host, credential: .fixed(nil), model: "")
        c.expect(
            try? runBlocking { try await engine.models() },
            ["glm-ocr", "qwen-vlm", "chat-mlx-lm"],
            "llm and vlm are offered, loaded first with the server's order inside each group — "
                + "and embedding, speech, reranker and decision models are not")

        // A named model that is not served is still named.
        server.plan(LoopbackHTTP.Reply(status: 200, body: mixed))
        let wrong = OMLXEngine(host: host, credential: .fixed(nil), model: "nope")
        c.expect(
            try runBlocking { await wrong.availability() },
            .unavailable("nope is not one of oMLX's models"),
            "a chosen model oMLX does not serve is reported, with the list beside it in the UI")

        // Exactly one served, nothing chosen: Automatic's fall-through has
        // a name to use — an empty model name is a 404 from oMLX, not a
        // summary.
        let only = #"{"models":[{"id":"only","model_type":"llm","loaded":true}]}"#
        server.plan(LoopbackHTTP.Reply(status: 200, body: only))
        let single = OMLXEngine(host: host, credential: .fixed(nil), model: "")
        c.expect(try runBlocking { await single.availability() }, .available,
                 "one text model served with none chosen is available")
        c.expect(try? runBlocking { try await single.effectiveModel() }, "only",
                 "and the request will name it")

        // Several served, nothing chosen: a choice, not a guess.
        server.plan(LoopbackHTTP.Reply(status: 200, body: mixed))
        var saidChoose = false
        if case .unavailable(let why) = try runBlocking { await engine.availability() },
            why.contains("none is chosen")
        { saidChoose = true }
        c.expect(saidChoose, true, "several served with none chosen says to choose, before a run starts")
        do {
            _ = try runBlocking { try await engine.effectiveModel() }
            c.expect(false, true, "and a request reaching that state is refused, not sent with an empty name")
        } catch OMLXEngine.Trouble.redirected {
            c.expect(false, true, "refusal is not a redirect")
        } catch SummaryError.unavailable(let why) {
            c.expect(why.contains("none is chosen"), true,
                     "the refusal is the choose-a-model sentence, not a 404 from an empty model name")
        } catch {
            c.expect(false, true, "the refusal is the choose-a-model sentence, got \(error)")
        }

        // A named model reaches the wire by name, and only once: the request
        // carries it, not an empty string.
        server.plan(LoopbackHTTP.Reply(
            status: 200, body: #"{"choices":[{"message":{"content":"notes"},"finish_reason":"stop"}]}"#))
        let named = OMLXEngine(host: host, credential: .fixed(nil), model: "chat-mlx-lm")
        c.expect(try? runBlocking { try await named.condense("marker") }, "notes",
                 "a named model answers")
        c.expect(
            server.taken().last?.body.contains(#""model":"chat-mlx-lm""#), true,
            "and the chat request carries that name")

        // An oMLX without /v1/models/status falls back to /v1/models; a
        // server answering neither says so by name rather than empty.
        server.plan(LoopbackHTTP.Reply(status: 404))
        do {
            _ = try runBlocking { try await engine.models() }
            c.expect(false, true, "no status and no list: the fallback is reported, not silently empty")
        } catch SummaryError.badResponse(let why) {
            c.expect(why, "oMLX did not answer /v1/models",
                     "the older-server fallback is the one that speaks when both answers are missing")
        } catch {
            c.expect(false, true, "the fallback failure names /v1/models, got \(error)")
        }
    }

    /// What happens to a session's audio once its transcript exists.
    func audioCleanup(_ c: Checks) throws {
        print("\nAudioCleanup")
        let fm = FileManager.default
        let root = fm.temporaryDirectory
            .appendingPathComponent("audio-cleanup-\(UUID().uuidString)", isDirectory: true)
        try? fm.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: root) }
        let now = Date()
        let iso = ISO8601DateFormatter()

        /// A session folder: named by its timestamp, with meta.json, a
        /// transcript that reads, and two tracks with bytes in them — each
        /// piece optional, so the gates can be missed one at a time.
        func session(
            _ name: String, started: Date = Date(), meta: Bool = true,
            transcript: Bool = true, words: Bool = true, tracks: Bool = true
        ) -> URL {
            let dir = root.appendingPathComponent(name, isDirectory: true)
            try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
            if meta {
                let startedISO = iso.string(from: started)
                let payload: [String: Any] = [
                    "started": startedISO, "ended": startedISO, "duration_seconds": 60,
                    "files": ["mic": "mic.caf", "system": "system.caf"], "compressed": true,
                ]
                if let data = try? JSONSerialization.data(withJSONObject: payload) {
                    try? data.write(to: dir.appendingPathComponent("meta.json"))
                }
            }
            if transcript {
                let segments = words
                    ? #"[{"speaker":"you","start_ms":0,"end_ms":1000,"text":"Hello."}]"#
                    : "[]"
                let body = #"{"engine":"selftest","model":"test","created_at":"2026-12-09T00:00:00Z","segments":"#
                    + segments + "}"
                try? body.data(using: .utf8)?.write(to: dir.appendingPathComponent("transcript.json"))
            }
            if tracks {
                for track in ["mic.caf", "system.caf"] {
                    try? Data(repeating: 0x41, count: 2048).write(to: dir.appendingPathComponent(track))
                }
            }
            return dir
        }
        func gone(_ dir: URL, _ name: String) -> Bool {
            !fm.fileExists(atPath: dir.appendingPathComponent(name).path)
        }

        // Keep — the default: nothing goes, in any age.
        let kept = session("2026.12.01-0900", started: now.addingTimeInterval(-86_400))
        c.expect(AudioCleanup.eligible(dir: kept, mode: .off), false, "keep mode never deletes")
        try Config.setAudioCleanup("mode", to: "off")
        AudioCleanup.run(afterTranscriptionOf: kept)
        c.expect(gone(kept, "mic.caf"), false, "and a run under keep mode leaves the tracks")

        // Right after transcription: the tracks go, the transcript stays.
        let finished = session("2026.12.02-0900", started: now.addingTimeInterval(-86_400))
        try Config.setAudioCleanup("mode", to: "after_transcription")
        AudioCleanup.run(afterTranscriptionOf: finished)
        c.expect(
            [gone(finished, "mic.caf"), gone(finished, "system.caf"),
             fm.fileExists(atPath: finished.appendingPathComponent("transcript.json").path)],
            [true, true, true],
            "after transcription the tracks go and the transcript stays")

        // A session with no transcript keeps its audio in every mode: the
        // recording is the only thing that can still be transcribed.
        let untranscribed = session("2026.12.03-0900", started: now.addingTimeInterval(-86_400), transcript: false)
        AudioCleanup.run(afterTranscriptionOf: untranscribed)
        c.expect(gone(untranscribed, "mic.caf"), false,
                 "no transcript, no deletion — whatever the mode")

        // An empty transcript is not the audio become text: a silent mic or
        // a failed engine writes one, and the audio is what a Retry needs.
        let empty = session("2026.12.04-0900", started: now.addingTimeInterval(-100 * 86_400), words: false)
        AudioCleanup.run(afterTranscriptionOf: empty)
        c.expect(gone(empty, "mic.caf"), false,
                 "a transcript with no words keeps its audio right after transcription")
        c.expect(
            AudioCleanup.eligible(dir: empty, mode: .afterDays, days: 14, now: now), false,
            "and however old it gets")

        // A track that failed beside one that worked: the transcript reads,
        // but that side of the meeting is only audio.
        let partial = session("2026.12.05-0900", started: now.addingTimeInterval(-100 * 86_400))
        try? Data().write(to: partial.appendingPathComponent(TranscriptionCoordinator.trackFailedMarker))
        AudioCleanup.run(afterTranscriptionOf: partial)
        c.expect(gone(partial, "system.caf"), false,
                 "a session with a track that failed keeps its audio right after transcription")
        c.expect(
            AudioCleanup.eligible(dir: partial, mode: .afterDays, days: 14, now: now), false,
            "and however old it gets")

        // A meta.json naming a track outside its folder deletes nothing.
        let escape = session("2026.12.06-0900", started: now.addingTimeInterval(-100 * 86_400))
        let outside = root.appendingPathComponent("outside.caf")
        try? Data(repeating: 0x41, count: 16).write(to: outside)
        let hostile: [String: Any] = [
            "started": iso.string(from: now.addingTimeInterval(-100 * 86_400)),
            "files": ["mic": "../outside.caf", "system": "system.caf"],
        ]
        if let data = try? JSONSerialization.data(withJSONObject: hostile) {
            try? data.write(to: escape.appendingPathComponent("meta.json"))
        }
        c.expect(AudioCleanup.audioFiles(in: escape), [], "a track name that leaves the folder refuses the session")
        AudioCleanup.run(afterTranscriptionOf: escape)
        c.expect(fm.fileExists(atPath: outside.path), true, "and nothing outside it is deleted")

        // A transcription holding the folder: not eligible while it holds.
        let held = session("2026.09.01-0900", started: now.addingTimeInterval(-100 * 86_400))
        let fd = RecordingSession.lockLive(held, TranscriptionCoordinator.transcribingMarker)
        c.expect(fd >= 0, true, "the transcription marker could be locked")
        c.expect(
            AudioCleanup.eligible(dir: held, mode: .afterDays, days: 14, now: now), false,
            "a session being transcribed is left alone, however old")
        if fd >= 0 { close(fd) }
        c.expect(
            AudioCleanup.eligible(dir: held, mode: .afterDays, days: 14, now: now), true,
            "and once the lock is gone it is fair game")
        try? fm.removeItem(at: held.appendingPathComponent(TranscriptionCoordinator.transcribingMarker))

        // afterDays: the sweep takes the old and leaves the young. The
        // no-meta session is aged by its folder name, and its tracks found
        // by the fallback names.
        let old = session("2026.11.01-0900", started: now.addingTimeInterval(-20 * 86_400))
        let young = session("2026.12.08-0900")
        let nometa = session("2020.01.01-0900", meta: false)
        try Config.setAudioCleanup("mode", to: "after_days")
        try Config.setAudioCleanup("days", to: 14)
        let swept = AudioCleanup.sweep(roots: [root], now: now, days: 14)
        c.expect(
            Set(swept.map(\.lastPathComponent)),
            Set(["2026.11.01-0900", "2020.01.01-0900", "2026.09.01-0900"]),
            "the sweep takes every transcribed session past its days, and nothing younger")
        c.expect(gone(old, "mic.caf"), true, "old audio went")
        c.expect(gone(nometa, "system.caf"), true,
                 "a session without meta.json is aged by its folder name and its tracks found by name")
        c.expect(gone(young, "mic.caf"), false, "young audio stayed")
        c.expect(gone(untranscribed, "mic.caf"), false, "and audio without a transcript stayed")
        c.expect(gone(empty, "mic.caf"), false, "and audio beside an empty transcript stayed")
        c.expect(gone(partial, "mic.caf"), false, "and audio beside a failed track stayed")
        c.expect(fm.fileExists(atPath: outside.path), true, "and the file outside a session's folder stayed")
        // kept is one day old — the sweep must not have touched it.
        c.expect(gone(kept, "mic.caf"), false, "a session younger than its days stayed")

        // The config round-trip, and a hand-edited file outside the range.
        c.expect(Config.audioCleanupMode(), .afterDays, "the mode reads back")
        c.expect(Config.audioCleanupDays(), 14, "and the days with it")
        try Config.setAudioCleanup("days", to: 0)
        c.expect(Config.audioCleanupDays(), 1, "zero days clamps to the youngest")
        try Config.setAudioCleanup("days", to: 999)
        c.expect(Config.audioCleanupDays(), 365, "and 999 to the oldest")
        try Config.remove("audio_cleanup")
        c.expect(Config.audioCleanupMode(), .off, "removed, it is back to keeping audio")
    }

    /// Meetfacts' oMLX address: its own `omlx_host`, else HoldFn's loopback one.
    func siblingHost(_ c: Checks) {
        print("\nConfig.siblingHost — Meetfacts' own, else HoldFn's")
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("meetfacts-sibling-\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let own = dir.appendingPathComponent("meetfacts.json")
        let sibling = dir.appendingPathComponent("holdfn.json")

        func write(_ url: URL, _ object: [String: Any]) {
            if let data = try? JSONSerialization.data(withJSONObject: object) {
                try? data.write(to: url)
            }
        }
        func setEnv(_ key: String, _ value: String) -> String? {
            let before = getenv(key).map { String(cString: $0) }
            setenv(key, value, 1)
            return before
        }
        func restore(_ key: String, _ before: String?) {
            if let before { setenv(key, before, 1) } else { unsetenv(key) }
        }
        write(sibling, ["omlx_host": "http://127.0.0.1:9123"])
        write(own, [:])
        let restoreConfig = setEnv("MEETFACTS_CONFIG", own.path)
        let restoreSibling = setEnv("MEETFACTS_SIBLING_CONFIG", sibling.path)
        defer {
            restore("MEETFACTS_CONFIG", restoreConfig)
            restore("MEETFACTS_SIBLING_CONFIG", restoreSibling)
        }
        c.expect(
            Config.omlxHost()?.absoluteString, "http://127.0.0.1:9123",
            "with no host of its own, Meetfacts follows the one HoldFn is set to")
        write(own, ["omlx_host": "http://127.0.0.1:8123"])
        c.expect(
            Config.omlxHost()?.absoluteString, "http://127.0.0.1:8123",
            "and its own host wins when it has one")
        write(own, [:])
        write(sibling, ["omlx_host": "studio.example:8000"])
        c.expect(
            Config.omlxHost(), nil,
            "a sibling host on another machine is not followed: transcripts go there only on Meetfacts' own say")
        write(sibling, ["omlx_host": "http://192.168.1.5:8000"])
        c.expect(Config.omlxHost(), nil, "nor a plain-HTTP one on the network")
        write(sibling, ["omlx_host": "localhost:9124"])
        c.expect(
            Config.omlxHost()?.absoluteString, "http://localhost:9124",
            "a typed loopback address without a scheme is still followed")
        write(sibling, ["omlx_host": "studio.example:8000"])
        write(own, ["omlx_host": "studio.example:8000"])
        try? Config.remove("omlx_host")
        c.expect(
            Config.omlxHost(), nil,
            "Use This Mac clears Meetfacts' own host and lands on this Mac, not on HoldFn's remote one")
        try? FileManager.default.removeItem(at: own)
        try? FileManager.default.removeItem(at: sibling)
        c.expect(Config.omlxHost(), nil, "neither file has a host: nil, and the default port takes over")
    }
}