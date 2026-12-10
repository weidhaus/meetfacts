import Foundation

// MARK: - The oMLX speech path

extension SelfTest {
    /// What oMLX's speech endpoint is asked and answered: the `audio_stt`
    /// filter, the multipart contract, the failures, the model choice, and the
    /// engine end to end over a real CAF track.
    func omlxSpeech(_ c: Checks) throws {
        print("\nOMLXSpeech — the audio_stt path")
        guard let server = LoopbackHTTP.start() else {
            c.expect(false, true, "a loopback listener could be opened")
            return
        }
        defer { server.stop() }
        let host = URL(string: server.base)!

        // The shape the live oMLX answers with (checked 2026-12-10): the
        // speech model beside language, speech-output and embedding kinds.
        let status = #"""
        {"models":[
          {"id":"parakeet-tdt-0.6b-v3","model_type":"audio_stt","loaded":true},
          {"id":"qwen4-35b","model_type":"vlm","loaded":true},
          {"id":"parakeet-tdt-0.6b-v2","model_type":"audio_stt","loaded":false},
          {"id":"tts-base","model_type":"audio_tts","loaded":false}
        ]}
        """#
        let speech = OMLXSpeech(host: host, credential: .fixed(nil))

        server.plan(LoopbackHTTP.Reply(status: 200, body: status))
        c.expect(try? runBlocking { try await speech.speechModels() },
                 ["parakeet-tdt-0.6b-v3", "parakeet-tdt-0.6b-v2"],
                 "only audio_stt models are offered, in the server's order — language and speech-output models are not")

        // An oMLX without the status endpoint reports nothing, not everything.
        server.plan(LoopbackHTTP.Reply(status: 404, body: "{}"))
        do {
            _ = try runBlocking { try await speech.speechModels() }
            c.expect(false, true, "an endpoint that is not there throws, rather than answering with everything")
        } catch OMLXSpeech.Trouble.noStatus {
            c.expect(true, true, "an oMLX too old for /v1/models/status says so, instead of guessing")
        }

        // The transcriptions contract: model and audio in one multipart body,
        // the words back, trimmed.
        server.plan(LoopbackHTTP.Reply(
            status: 200, body: #"{"text":"  Good morning everyone ","duration":4.19,"segments":null}"#))
        let wav = Data("RIFFfake-wav-bytes".utf8)
        c.expect(try? runBlocking { try await speech.transcribe(wav, model: "parakeet-tdt-0.6b-v3") },
                 "Good morning everyone",
                 "the words come back trimmed")
        if let request = server.taken().last {
            c.expect(request.path, "/v1/audio/transcriptions", "the recording goes to the transcriptions endpoint")
            c.expect(request.body.contains("name=\"model\"\r\n\r\nparakeet-tdt-0.6b-v3"), true,
                     "the chosen model rides in the form")
            c.expect(
                request.body.contains("filename=\"track.wav\"")
                    && request.body.contains("Content-Type: audio/wav")
                    && request.body.contains("RIFFfake-wav-bytes"),
                true, "the audio rides as a wav file part")
            c.expect(request.headers["authorization"] ?? request.headers["Authorization"], nil,
                     "no key is offered when there is none to offer")
        }

        // A fixed key rides as Bearer.
        let keyed = OMLXSpeech(host: host, credential: .fixed("sk-test"))
        server.plan(LoopbackHTTP.Reply(status: 200, body: #"{"text":"ok"}"#))
        _ = try? runBlocking { try await keyed.transcribe(wav, model: "m") }
        c.expect(server.taken().last?.headers.values.contains("Bearer sk-test"), true,
                 "a fixed key is offered as a Bearer token")

        // The failures, phrased for action.
        server.plan(LoopbackHTTP.Reply(status: 401, body: #"{"error":{"message":"API key required"}}"#))
        do {
            _ = try runBlocking { try await speech.transcribe(wav, model: "m") }
            c.expect(false, true, "a refused key throws")
        } catch OMLXSpeech.Trouble.needsKey {
            c.expect(true, true, "401 and 403 are a key to paste, not a server to restart")
        }
        server.plan(LoopbackHTTP.Reply(status: 500, body: #"{"error":{"message":"model not loaded"}}"#))
        do {
            _ = try runBlocking { try await speech.transcribe(wav, model: "m") }
            c.expect(false, true, "a server error throws")
        } catch OMLXSpeech.Trouble.badReply(let why) {
            c.expect(why, "model not loaded", "oMLX's own message is the one shown, not a status code")
        }
        server.plan(LoopbackHTTP.Reply(status: 200, body: #"{"duration":1.0}"#))
        do {
            _ = try runBlocking { try await speech.transcribe(wav, model: "m") }
            c.expect(false, true, "a reply without text throws")
        } catch OMLXSpeech.Trouble.badReply(let why) {
            c.expect(why, "oMLX's reply had no text", "no words is said as such")
        }

        // The choice: named, single-served, several, none.
        c.expect(try? OMLXSpeech.resolveModel("parakeet-tdt-0.6b-v3", serving: ["parakeet-tdt-0.6b-v3", "v2"]),
                 "parakeet-tdt-0.6b-v3", "a named model that is served is used as named")
        c.expect(try? OMLXSpeech.resolveModel("", serving: ["only-one"]), "only-one",
                 "one served with none chosen resolves to it")
        do {
            _ = try OMLXSpeech.resolveModel("", serving: ["two", "three"])
            c.expect(false, true, "several served with none chosen throws")
        } catch OMLXSpeech.Trouble.badReply(let why) {
            c.expect(why.contains("2 speech models") && why.contains("Settings › Models"), true,
                     "the sentence names the count and where to choose")
        }
        do {
            _ = try OMLXSpeech.resolveModel(nil, serving: [])
            c.expect(false, true, "nothing served throws")
        } catch OMLXSpeech.Trouble.badReply(let why) {
            c.expect(why.contains("no speech model"), true, "an empty server says so, as the summaries' does")
        }
        do {
            _ = try OMLXSpeech.resolveModel("gone", serving: ["here"])
            c.expect(false, true, "a named model that is gone throws")
        } catch OMLXSpeech.Trouble.badReply(let why) {
            c.expect(why.contains("gone") && why.contains("Settings › Models"), true,
                     "a stale choice names itself and the way out")
        }

        // The engine end to end: one speech model served, nothing named, a
        // real CAF track of the shape a session records.
        let single = #"{"models":[{"id":"parakeet-tdt-0.6b-v3","model_type":"audio_stt","loaded":true}]}"#
        server.plan(LoopbackHTTP.Reply(status: 200, body: single))
        let engine = OMLXSpeechEngine(speech: OMLXSpeech(host: host, credential: .fixed(nil)))
        try runBlocking { try await engine.prepare() }
        c.expect(engine.model, "parakeet-tdt-0.6b-v3",
                 "the engine resolves the single served speech model and carries it as provenance")

        let track = FileManager.default.temporaryDirectory
            .appendingPathComponent("omlx-speech-track-\(UUID().uuidString).wav")
        try stereoWave(at: track)
        server.plan(LoopbackHTTP.Reply(status: 200, body: #"{"text":"hello there","duration":1.0}"#))
        let segments = try runBlocking { try await engine.transcribe(track) }
        c.expect(segments.map(\.text), ["hello there"], "the words become the track's text")
        c.expect(segments.first.map { $0.start == 0 && $0.end > 0.9 && $0.end < 1.2 }, true,
                 "one segment spans the whole track — the endpoint sends no timings")

        // The conversion carries the audio itself: the fixture is a tone, and
        // the bytes out are not silence. The words-only checks above cannot
        // see a converted file that arrives empty of sound.
        let (converted, length) = try OMLXSpeech.wav(from: track)
        guard let dataTag = converted.range(of: Data("data".utf8)) else {
            c.expect(false, true, "the converted file has a data chunk")
            return
        }
        let sampleStart = (dataTag.upperBound + 4) / 2
        var maxAmp = 0
        converted.withUnsafeBytes { (raw: UnsafeRawBufferPointer) in
            let ints = raw.bindMemory(to: Int16.self)
            for i in sampleStart..<ints.count {
                let v = Int(ints[i])
                maxAmp = max(maxAmp, v < 0 ? -v : v)
            }
        }
        c.expect(maxAmp > 1_000, true, "the converted bytes carry the tone, not silence (max \(maxAmp))")
        c.expect(abs(length - 1.0) < 0.05, true, "the converted length is the track's (\(length) s)")

        server.plan(LoopbackHTTP.Reply(status: 200, body: #"{"text":"   ","duration":0.4}"#))
        let silent = try runBlocking { try await engine.transcribe(track) }
        c.expect(silent.map(\.text), [], "a track that held no speech is empty, not a failure")
        try? FileManager.default.removeItem(at: track)
    }

    /// A one-second 48 kHz stereo WAV, hand-built the way the other audio
    /// fixtures are: the shape a session's tracks arrive in, with no writer
    /// that can disagree with the reader about the bytes.
    private func stereoWave(at url: URL, seconds: Double = 1.0) throws {
        let frames = Int(48_000 * seconds)
        func little<T: FixedWidthInteger>(_ v: T) -> [UInt8] {
            withUnsafeBytes(of: v.littleEndian, Array.init)
        }
        var b: [UInt8] = Array("RIFF".utf8) + little(UInt32(36 + frames * 4)) + Array("WAVE".utf8)
        b += Array("fmt ".utf8) + little(UInt32(16)) + little(UInt16(1)) + little(UInt16(2))
        b += little(UInt32(48_000)) + little(UInt32(192_000)) + little(UInt16(4)) + little(UInt16(16))
        b += Array("data".utf8) + little(UInt32(frames * 4))
        for frame in 0..<frames {
            let t = Double(frame) / 48_000
            b += little(Int16(sin(2 * .pi * 440 * t) * 8_000))
            b += little(Int16(sin(2 * .pi * 550 * t) * 8_000))
        }
        try Data(b).write(to: url)
    }
}