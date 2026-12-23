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
                 OMLXSpeech.Reply(text: "Good morning everyone", segments: []),
                 "the words come back trimmed, and no segments is no timings")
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
        _ = server.taken()
        server.plan(LoopbackHTTP.Reply(status: 200, body: #"{"text":"hello there","duration":1.0}"#))
        let segments = try runBlocking { try await engine.transcribe(track) }
        c.expect(segments.map(\.text), ["hello there"], "the words become the track's text")
        c.expect(segments.first.map { $0.start == 0 && $0.end > 0.9 && $0.end < 1.2 && $0.timed }, true,
                 "an oMLX that sends no segments: the one stretch of sound is sent on its own and timed by where it sits")
        c.expect(server.taken().count, 2, "the whole track once (no timings back), then its one run")

        // Two stretches of speech with a pause between, on a server that sends
        // no timings: one request per stretch, each timed where it sits.
        let paused = FileManager.default.temporaryDirectory
            .appendingPathComponent("omlx-speech-paused-\(UUID().uuidString).wav")
        try patternWave(at: paused, [(1.0, true), (1.5, false), (1.0, true)])
        server.plan(LoopbackHTTP.Reply(status: 200, body: #"{"text":"piece","duration":1.0,"segments":null}"#))
        let pieces = try runBlocking { try await engine.transcribe(paused) }
        c.expect(server.taken().count, 2, "a server known to send no timings is asked per stretch only, not for the whole again")
        c.expect(pieces.map(\.text), ["piece", "piece"], "each stretch is its own segment")
        c.expect(pieces.count == 2 && pieces[0].end < 1.3 && pieces[1].start > 2.2 && pieces[1].start < 2.5, true,
                 "and each is timed where it sits (\(pieces.map { ($0.start, $0.end) }))")
        c.expect(pieces.allSatisfy(\.timed), true, "so the speaker labeler can place a voice in each")
        try? FileManager.default.removeItem(at: paused)

        // A timed reply, the shape oMLX passes on from Parakeet: the engine
        // hands the timed spans over, not the one block.
        server.plan(LoopbackHTTP.Reply(status: 200, body: single))
        let fresh = OMLXSpeechEngine(speech: OMLXSpeech(host: host, credential: .fixed(nil)))
        try runBlocking { try await fresh.prepare() }
        server.plan(LoopbackHTTP.Reply(status: 200, body: Self.parakeetReply))
        let timed = try runBlocking { try await fresh.transcribe(track) }
        c.expect(timed.map(\.text), ["Hello there.", "Second voice here."],
                 "a timed reply becomes its sentences, not one block")
        c.expect(timed.allSatisfy(\.timed), true, "and they are timed, so voices can be placed in them")

        // A track longer than one section: several requests, one clock.
        let meeting = FileManager.default.temporaryDirectory
            .appendingPathComponent("omlx-speech-long-\(UUID().uuidString).wav")
        try patternWave(at: meeting, [(50, true), (1, false), (30, true)])
        _ = server.taken()
        let joined = try runBlocking { try await fresh.transcribe(meeting) }
        c.expect(server.taken().count, 2, "a long track is sent in sections, never whole")
        c.expect(joined.count == 4 && joined[2].start > 50.2 && joined[2].start < 51.3, true,
                 "and the second section's times carry on from the first's (\(joined.map(\.start)))")
        c.expect(joined.last?.words.first?.start == joined.last?.start, true, "its words' times with them")
        try? FileManager.default.removeItem(at: meeting)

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

    /// What oMLX answers for parakeet-tdt-0.6b-v3: mlx-audio's sentences
    /// handed on as `segments`, each with its word-piece `tokens` (a piece
    /// that starts with a space starts a word). Extra keys ride along.
    static let parakeetReply = #"""
    {"text":"Hello there. Second voice here.","language":null,"duration":5.0,"segments":[
      {"text":"Hello there.","start":0.24,"end":1.2,"duration":0.96,"tokens":[
        {"id":1,"text":" Hel","start":0.24,"duration":0.16,"end":0.4},
        {"id":2,"text":"lo","start":0.4,"duration":0.16,"end":0.56},
        {"id":3,"text":" there","start":0.64,"duration":0.4,"end":1.04},
        {"id":4,"text":".","start":1.04,"duration":0.16,"end":1.2}]},
      {"text":" Second voice here.","start":3.2,"end":4.4,"duration":1.2,"tokens":[
        {"id":5,"text":" Second","start":3.2,"duration":0.4,"end":3.6},
        {"id":6,"text":" voice","start":3.6,"duration":0.32,"end":3.92},
        {"id":7,"text":" here","start":3.92,"duration":0.32,"end":4.24},
        {"id":8,"text":".","start":4.24,"duration":0.16,"end":4.4}]}
    ]}
    """#

    /// The timings in a transcriptions reply, for each shape a model sends.
    func omlxTimings(_ c: Checks) throws {
        print("\nOMLXSpeech.segments — timings oMLX passes on")
        func parse(_ json: String) -> [TranscriptSegment] {
            let object = (try? JSONSerialization.jsonObject(with: Data(json.utf8))) as? [String: Any] ?? [:]
            return OMLXSpeech.segments(in: object)
        }

        let parakeet = parse(Self.parakeetReply)
        c.expect(parakeet.map(\.text), ["Hello there.", "Second voice here."],
                 "Parakeet: word pieces are joined into words, sentences kept")
        c.expect(parakeet.first?.words.map(\.text), ["Hello", "there."],
                 "Parakeet: a piece without a leading space continues the word, punctuation included")
        c.expect(parakeet.first.map { ($0.start, $0.end) == (0.24, 1.2) }, true,
                 "Parakeet: a segment runs from its first word's start to its last word's end")
        c.expect(parakeet.first?.words.first.map { ($0.start, $0.end) == (0.24, 0.56) }, true,
                 "Parakeet: a word runs from its first piece's start to its last piece's end")
        c.expect(parakeet.last?.start, 3.2, "Parakeet: the second sentence keeps its own time")

        // Whisper asked for word timestamps: `words` beside id-only tokens.
        let whisper = parse(#"""
        {"text":"one two three","segments":[{"id":0,"start":0.0,"end":2.0,"text":" one two three","tokens":[50364,472,732],
          "words":[{"word":" one","start":0.0,"end":0.5,"probability":0.9},{"word":" two","start":0.6,"end":1.0,"probability":0.9},
                   {"word":" three","start":1.1,"end":2.0,"probability":0.9}]}]}
        """#)
        c.expect(whisper.first?.words.map(\.text), ["one", "two", "three"], "Whisper: `words` are the words")
        c.expect(whisper.map(\.text), ["one two three"], "Whisper: the text is the words, spaced as Parakeet's are")

        // Whisper plain: spans only, and the bare token ids are not words.
        let spans = parse(#"""
        {"text":"first part. second part.","segments":[{"id":0,"start":0.0,"end":4.5,"text":" first part.","tokens":[1,2]},
          {"id":1,"start":4.5,"end":9.0,"text":" second part.","tokens":[3,4]}]}
        """#)
        c.expect(spans.map(\.text), ["first part.", "second part."], "spans without words keep oMLX's text")
        c.expect(spans.map(\.start), [0.0, 4.5], "and their times")
        c.expect(spans.allSatisfy { $0.words.isEmpty && $0.timed }, true, "timed, with no invented word timings")

        // What does not read as time is no timing at all, never a guess.
        c.expect(parse(#"{"text":"x","segments":null}"#), [], "segments: null is no timings")
        c.expect(parse(#"{"text":"x","segments":[{"text":"x","start":"0","end":1}]}"#), [],
                 "a start that is not a number is no timings")
        c.expect(parse(#"{"text":"x","segments":[{"text":"x","start":3,"end":1}]}"#), [],
                 "an end before its start is no timings")
        c.expect(parse(#"{"text":"x","segments":[{"text":"x","start":true,"end":1}]}"#), [],
                 "a boolean is not a time")
        let brokenToken = parse(#"""
        {"text":"a b","segments":[{"text":"a b","start":0,"end":1,"tokens":[{"text":" a","start":0,"end":0.4},{"text":" b","start":"x","end":1}]}]}
        """#)
        c.expect(brokenToken.map(\.text), ["a b"], "a token that does not read drops the words, not the span")
        c.expect(brokenToken.first?.words, [], "and no word timings are made up for it")
    }

    /// Where the speech is, for an oMLX that sends no timings.
    func omlxSpeechRuns(_ c: Checks) {
        print("\nOMLXSpeech.speechRuns — stretches of speech")
        func tone(_ seconds: Double) -> [Int16] {
            (0..<Int(seconds * 16_000)).map { Int16(sin(2 * .pi * 220 * Double($0) / 16_000) * 6_000) }
        }
        func hush(_ seconds: Double) -> [Int16] {
            (0..<Int(seconds * 16_000)).map { $0 % 2 == 0 ? 20 : -20 }   // a room, not digital zero
        }
        func secs(_ r: [Range<Int>]) -> [String] {
            r.map { String(format: "%.2f-%.2f", Double($0.lowerBound) / 16_000, Double($0.upperBound) / 16_000) }
        }

        let two = OMLXSpeech.speechRuns(hush(0.5) + tone(2) + hush(1) + tone(3) + hush(0.5))
        c.expect(secs(two), ["0.34-2.66", "3.34-6.66"],
                 "two stretches a second apart are two runs, padded 160 ms each side")
        let breath = OMLXSpeech.speechRuns(tone(1) + hush(0.3) + tone(1))
        c.expect(breath.count, 1, "a pause shorter than half a second does not split a run")
        c.expect(OMLXSpeech.speechRuns(hush(5)), [], "a quiet track has no runs")
        c.expect(OMLXSpeech.speechRuns(tone(1) + hush(1) + tone(0.1) + hush(1)).count, 1,
                 "a click under 200 ms is not a run")
        let long = OMLXSpeech.speechRuns(tone(70))
        c.expect(long.count >= 3 && long.allSatisfy { $0.count <= Int(30.4 * 16_000) }, true,
                 "a run that goes on is cut, none much over 30 s (\(secs(long)))")
        c.expect(long.first?.lowerBound, 0, "and it starts where the sound does")

        print("\nOMLXSpeech.sections — a long track in requests of bounded length")
        c.expect(OMLXSpeech.sections(tone(59)), [0..<(59 * 16_000)], "a short track is one section")
        let track = tone(50) + hush(1) + tone(80) + [1, 2, 3]
        let sections = OMLXSpeech.sections(track)
        c.expect(sections.first?.lowerBound == 0 && sections.last?.upperBound == track.count
                 && zip(sections, sections.dropFirst()).allSatisfy { $0.upperBound == $1.lowerBound }, true,
                 "sections cover the track end to end, with no gap or overlap (\(secs(sections)))")
        c.expect(sections.allSatisfy { $0.count <= 60 * 16_000 + 320 }, true, "none longer than a minute")
        c.expect(sections[0].upperBound >= 50 * 16_000 && sections[0].upperBound <= 51 * 16_000, true,
                 "the cut falls in the pause")
    }

    /// A 48 kHz stereo WAV of tone and near-silence in the given stretches.
    private func patternWave(at url: URL, _ pattern: [(seconds: Double, loud: Bool)]) throws {
        func little<T: FixedWidthInteger>(_ v: T) -> [UInt8] {
            withUnsafeBytes(of: v.littleEndian, Array.init)
        }
        var body: [UInt8] = []
        for part in pattern {
            for frame in 0..<Int(48_000 * part.seconds) {
                let v = part.loud ? Int16(sin(2 * .pi * 440 * Double(frame) / 48_000) * 8_000) : 0
                body += little(v) + little(v)
            }
        }
        var b: [UInt8] = Array("RIFF".utf8) + little(UInt32(36 + body.count)) + Array("WAVE".utf8)
        b += Array("fmt ".utf8) + little(UInt32(16)) + little(UInt16(1)) + little(UInt16(2))
        b += little(UInt32(48_000)) + little(UInt32(192_000)) + little(UInt16(4)) + little(UInt16(16))
        b += Array("data".utf8) + little(UInt32(body.count)) + body
        try Data(b).write(to: url)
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