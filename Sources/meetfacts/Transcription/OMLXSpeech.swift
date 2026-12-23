import AVFoundation
import Foundation

/// The speech-to-text half of oMLX: `/v1/models/status` names the `audio_stt`
/// models it serves, `/v1/audio/transcriptions` answers with the words. The
/// contract is HoldFn's oMLX client's, duplicated here by the standing rule
/// between the two apps; the transport policy — the redirect-refusing session,
/// the status mapping, the key lookup — is Meetfacts' summaries engine's.
struct OMLXSpeech {
    var host: URL = Config.omlxHost() ?? OMLXEngine.defaultHost
    var credential: OMLXEngine.Credential = .live

    /// Why oMLX cannot transcribe, phrased for whoever has to act on it.
    enum Trouble: Error, Equatable, CustomStringConvertible {
        case unreachable(String)
        case needsKey
        case noStatus
        case redirected(to: String?)
        case insecureTransport(String)
        case unreadableAudio(String)
        case badReply(String)

        var description: String {
            switch self {
            case .unreachable(let host):
                return "oMLX isn't answering at \(host) — start it there, or point Meetfacts at the right server under Settings › Summaries."
            case .needsKey:
                return "oMLX wants an API key Meetfacts doesn't have."
            case .noStatus:
                return "this oMLX doesn't say what kind of model each one is — update oMLX to transcribe through it."
            case .redirected(let elsewhere):
                return "oMLX redirected to \(elsewhere ?? "another address"), and Meetfacts doesn't follow it."
            case .insecureTransport(let host):
                return "Meetfacts won't send recordings over plain HTTP to \(host) — allow it under Settings › Summaries, or use an https:// address."
            case .unreadableAudio(let file):
                return "unreadable or empty audio \(file)"
            case .badReply(let why):
                return why
            }
        }
    }

    /// The speech models oMLX serves, by the name its API answers to.
    ///
    /// Read from `/v1/models/status`, the only endpoint that reports what kind
    /// of model each one is: `/v1/models` lists language models in the same
    /// breath, and sending a recording to one of those is a failure with a
    /// confusing message attached — an oMLX too old to have the status endpoint
    /// reports nothing rather than everything.
    func speechModels() async throws -> [String] {
        guard let status = try await get("/v1/models/status"),
            let models = status["models"] as? [[String: Any]]
        else { throw Trouble.noStatus }
        return models.compactMap {
            ($0["model_type"] as? String) == "audio_stt" ? $0["id"] as? String : nil
        }
    }

    /// Ask oMLX to load a model now. Best-effort: transcription loads it
    /// anyway, this only moves the wait off the first recording.
    func load(_ model: String) async {
        guard mayTransmit() else { return }
        var request = URLRequest(url: host.appending(path: "/v1/models/\(model)/load"))
        request.httpMethod = "POST"
        request.timeoutInterval = 300
        authorize(&request)
        _ = try? await OMLXEngine.session.data(for: request, delegate: OMLXEngine.refusal)
    }

    /// What oMLX said about one track: all of its words, and when they were
    /// said, as far as the model told it.
    struct Reply: Equatable {
        let text: String
        /// Timed spans, on the track's own clock. Empty when oMLX sent none
        /// (an oMLX from before it passed the model's segments on).
        let segments: [TranscriptSegment]
    }

    /// Send one track's audio and get the words back, with the timings oMLX
    /// passes on from the model: `segments`, each with a start and an end,
    /// and for Parakeet the timed tokens the words are rebuilt from.
    func transcribe(_ wav: Data, model: String) async throws -> Reply {
        guard mayTransmit() else { throw Trouble.insecureTransport(host.absoluteString) }
        let boundary = "meetfacts-\(UUID().uuidString)"
        var request = URLRequest(url: host.appending(path: "/v1/audio/transcriptions"))
        request.httpMethod = "POST"
        request.setValue(
            "multipart/form-data; boundary=\(boundary)", forHTTPHeaderField: "Content-Type")
        // A meeting is hours where a dictation is seconds — and a cold model on
        // a busy server is not seconds either. Throwing here loses a recording
        // the person waited through.
        request.timeoutInterval = 600
        authorize(&request)
        request.httpBody = body(wav: wav, model: model, boundary: boundary)

        let (data, response) = try await sending(request)
        let http = response as? HTTPURLResponse
        switch OMLXEngine.Answer.of(http?.statusCode ?? 0, location: http?.value(forHTTPHeaderField: "Location")) {
        case .ok:
            let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
            guard let object, let words = object["text"] as? String else {
                throw Trouble.badReply("oMLX's reply had no text")
            }
            return Reply(
                text: words.trimmingCharacters(in: .whitespacesAndNewlines),
                segments: Self.segments(in: object))
        case .needsKey:
            throw Trouble.needsKey
        case .redirected(let elsewhere):
            throw Trouble.redirected(to: elsewhere)
        case .other(let code):
            // oMLX answers with an OpenAI-shaped error; its message is the
            // useful half and is worth showing instead of a status code.
            let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
            let detail = (object?["error"] as? [String: Any])?["message"] as? String
            throw Trouble.badReply(detail ?? "oMLX returned \(code)")
        }
    }

    // MARK: - Timings

    /// The timed spans of a transcriptions reply, regrouped the way the local
    /// Parakeet groups its own. oMLX hands on what mlx-audio returns, whose
    /// shape is the model's: Parakeet sends sentences with timed `tokens`
    /// (word pieces, a new word where a piece starts with a space), Whisper
    /// sends segments with `words` when asked and plain spans otherwise.
    /// Words where there are any, spans where there are only spans, nothing
    /// where a span does not read as time — never a guessed timing.
    static func segments(in reply: [String: Any]) -> [TranscriptSegment] {
        guard let raw = reply["segments"] as? [[String: Any]] else { return [] }
        var spans: [TranscriptSegment] = []
        var words: [TranscriptSegment.Word] = []
        var allWorded = true
        for segment in raw {
            guard let start = seconds(segment["start"]), let end = seconds(segment["end"]), start <= end
            else { return [] }
            let found = Self.words(of: segment)
            if found.isEmpty { allWorded = false }
            words += found
            let text = (segment["text"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            if !text.isEmpty { spans.append(TranscriptSegment(start: start, end: end, text: text)) }
        }
        if allWorded, !words.isEmpty {
            return TranscriptSegment.grouped(words.sorted { $0.start < $1.start })
        }
        return spans
    }

    /// One segment's words: its `words` (Whisper's `{word, start, end}`),
    /// else its `tokens` (Parakeet's `{text, start, end}` word pieces) joined
    /// into words. Empty when either is missing or a timing does not read.
    private static func words(of segment: [String: Any]) -> [TranscriptSegment.Word] {
        if let listed = segment["words"] as? [[String: Any]] {
            var out: [TranscriptSegment.Word] = []
            for word in listed {
                guard let text = (word["word"] ?? word["text"]) as? String,
                    let start = seconds(word["start"]), let end = seconds(word["end"]), start <= end
                else { return [] }
                let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
                if !trimmed.isEmpty { out.append(.init(text: trimmed, start: start, end: end)) }
            }
            return out
        }
        // Whisper's own `tokens` are bare ids: not dictionaries, not words.
        guard let tokens = segment["tokens"] as? [[String: Any]] else { return [] }
        var out: [TranscriptSegment.Word] = []
        var text = ""
        var start = 0.0
        var end = 0.0
        func close() {
            let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty { out.append(.init(text: trimmed, start: start, end: end)) }
            text = ""
        }
        for token in tokens {
            guard let piece = token["text"] as? String, let s = seconds(token["start"]),
                let e = seconds(token["end"]), s <= e
            else { return [] }
            if piece.first?.isWhitespace == true || text.isEmpty {
                close()
                start = s
            }
            text += piece
            end = e
        }
        close()
        return out
    }

    /// A time in seconds as JSON gives it: a finite, non-negative number.
    private static func seconds(_ value: Any?) -> TimeInterval? {
        // Not `is Bool`: a bridged 0 or 1 answers yes to that, so a segment
        // starting at 0.0 would read as no time at all.
        guard let number = value as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID()
        else { return nil }
        let v = number.doubleValue
        return v.isFinite && v >= 0 ? v : nil
    }

    // MARK: - HTTP

    /// GET a JSON endpoint. nil means the server answered something other than
    /// 200 — a path it does not have, typically — which is a different thing
    /// from the server not being there.
    func get(_ path: String) async throws -> [String: Any]? {
        guard mayTransmit() else { throw Trouble.insecureTransport(host.absoluteString) }
        var request = URLRequest(url: host.appending(path: path))
        request.timeoutInterval = 5
        authorize(&request)
        let (data, response) = try await sending(request)
        let http = response as? HTTPURLResponse
        switch OMLXEngine.Answer.of(http?.statusCode ?? 0, location: http?.value(forHTTPHeaderField: "Location")) {
        case .ok: return try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        case .needsKey: throw Trouble.needsKey
        case .redirected(let elsewhere): throw Trouble.redirected(to: elsewhere)
        case .other: return nil
        }
    }

    /// The one transport: every failure that is not oMLX's answer — nothing
    /// listening, a connection that never opened — is the same thing to a
    /// person, that the server is not there.
    private func sending(_ request: URLRequest) async throws -> (Data, URLResponse) {
        do {
            return try await OMLXEngine.session.data(for: request, delegate: OMLXEngine.refusal)
        } catch {
            throw Trouble.unreachable(host.absoluteString)
        }
    }

    private func mayTransmit() -> Bool {
        guard OMLXEngine.isInsecureRemote(host) else { return true }
        return Config.omlxInsecureOptIn() == host.absoluteString
    }

    /// Bearer, which is what an OpenAI-compatible server expects. Omitted
    /// entirely when there is no key, because oMLX can be told not to want one.
    private func authorize(_ request: inout URLRequest) {
        let key: String?
        switch credential {
        case .live: key = OMLXKey.current(for: host)
        case .fixed(let fixed): key = fixed?.isEmpty == false ? fixed : nil
        }
        if let key { request.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization") }
    }

    private func body(wav: Data, model: String, boundary: String) -> Data {
        var body = Data()
        body.append(Data("--\(boundary)\r\n".utf8))
        body.append(Data("Content-Disposition: form-data; name=\"model\"\r\n\r\n".utf8))
        body.append(Data("\(model)\r\n".utf8))
        body.append(Data("--\(boundary)\r\n".utf8))
        body.append(Data("Content-Disposition: form-data; name=\"file\"; filename=\"track.wav\"\r\n".utf8))
        body.append(Data("Content-Type: audio/wav\r\n\r\n".utf8))
        body.append(wav)
        body.append(Data("\r\n--\(boundary)--\r\n".utf8))
        return body
    }

    // MARK: - The choice and the audio

    /// The model a transcription carries: the named one, or — when nothing was
    /// named — the single speech model oMLX serves. Phrased like the summaries'
    /// own choice, for the same reasons: an empty name is a 404 from oMLX, and
    /// several served with none chosen is the person's choice to make, not a
    /// guess to make.
    static func resolveModel(_ requested: String?, serving served: [String]) throws -> String {
        if let requested, !requested.isEmpty {
            guard served.contains(requested) else {
                throw Trouble.badReply(
                    "\(requested) is not one of oMLX's speech models — choose the one that should transcribe under Settings › Models")
            }
            return requested
        }
        guard served.count == 1 else {
            throw Trouble.badReply(served.isEmpty
                ? "oMLX is serving no speech model — add one in its dashboard"
                : "oMLX is serving \(served.count) speech models and none is chosen — choose the one that should transcribe under Settings › Models")
        }
        return served[0]
    }

    /// Any file Meetfacts holds — a session's CAF tracks, a voice note — as the
    /// 16 kHz mono WAV the transcriptions endpoint expects, with the audio's
    /// length in seconds. When the endpoint answers with no timings, the one
    /// segment a track becomes spans the whole of it, and this is the length
    /// that segment gets.
    static func wav(from url: URL) throws -> (Data, TimeInterval) {
        let samples = try pcm(from: url)
        return (wav(samples[...]), Double(samples.count) / 16_000)
    }

    /// The file as 16 kHz mono 16-bit samples, what `wav` wraps in a header.
    static func pcm(from url: URL) throws -> [Int16] {
        // Float32 out, scaled to Int16 by hand: the converter's own Int16 path
        // came back as garbage on macOS 27, while float out is the path the
        // recorders already prove — and the scale below is three lines.
        let format = AVAudioFormat(
            commonFormat: .pcmFormatFloat32, sampleRate: 16_000, channels: 1, interleaved: true)!
        // A long meeting read at once would be gigabytes of input: the
        // converter is fed in chunks, and the output is sized from the length.
        // Reads land in the file's processing format — the one AVAudioFile
        // converts to on the way out — which is what the converter is built
        // from, not the format the bytes sit in on disk.
        let input = try AVAudioFile(forReading: url)
        let seconds = Double(input.length) / Double(input.fileFormat.sampleRate)
        guard seconds > 0, input.fileFormat.sampleRate > 0,
            let converter = AVAudioConverter(from: input.processingFormat, to: format)
        else { throw Trouble.unreadableAudio(url.lastPathComponent) }
        let outCapacity = AVAudioFrameCount(max(seconds * 16_000 + 16_000, 1_024))
        guard let out = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: outCapacity),
            let chunk = AVAudioPCMBuffer(pcmFormat: input.processingFormat, frameCapacity: 4_096)
        else { throw Trouble.unreadableAudio(url.lastPathComponent) }

        var readError: Error?
        var convertError: NSError?
        // The file's own length is the map: reading past it throws rather
        // than reporting nothing, so the loop stops at the end it knows.
        let total = Int(input.length)
        var consumed = 0
        let status = converter.convert(to: out, error: &convertError) { _, stream in
            guard consumed < total else {
                stream.pointee = .endOfStream
                return nil
            }
            do {
                try input.read(into: chunk)
                let got = Int(chunk.frameLength)
                guard got > 0 else {
                    stream.pointee = .endOfStream
                    return nil
                }
                consumed += got
                stream.pointee = .haveData
                return chunk
            } catch {
                readError = error
                stream.pointee = .endOfStream
                return nil
            }
        }
        guard status != .error, readError == nil, convertError == nil, out.frameLength > 0 else {
            throw Trouble.unreadableAudio(url.lastPathComponent)
        }

        let frames = Int(out.frameLength)
        let floats = out.floatChannelData![0]
        var samples = [Int16]()
        samples.reserveCapacity(frames)
        for i in 0..<frames {
            samples.append(Int16(clamping: Int((floats[i] * 32767).rounded())))
        }
        return samples
    }

    /// 16 kHz mono samples as a WAV file: a canonical 44-byte header over
    /// them, no second encoder to disagree with the first about the bytes.
    static func wav(_ samples: ArraySlice<Int16>) -> Data {
        let frames = samples.count
        var data = Data(capacity: 44 + frames * 2)
        func little(_ v: some FixedWidthInteger) {
            withUnsafeBytes(of: v.littleEndian) { data.append(contentsOf: $0) }
        }
        data.append(contentsOf: Array("RIFF".utf8))
        little(UInt32(36 + frames * 2))
        data.append(contentsOf: Array("WAVE".utf8))
        data.append(contentsOf: Array("fmt ".utf8))
        little(UInt32(16))      // the fmt chunk that follows
        little(UInt16(1))       // PCM
        little(UInt16(1))       // one channel
        little(UInt32(16_000))  // samples per second
        little(UInt32(32_000))  // bytes per second
        little(UInt16(2))       // bytes per frame
        little(UInt16(16))      // bits per sample
        data.append(contentsOf: Array("data".utf8))
        little(UInt32(frames * 2))
        samples.withUnsafeBytes { data.append(contentsOf: $0) }
        return data
    }

    /// Where the speech is in 16 kHz mono `samples`: runs of sound split at
    /// every pause of `pause` seconds, none longer than `longest` (a run that
    /// goes on is cut at its quietest moment), each padded a little so a
    /// word's edges are not clipped. Used when oMLX sends no timings: each
    /// run is sent on its own and is timed by where it sits, and a change of
    /// speaker nearly always falls in a pause, so the speaker labeler can
    /// place a voice in each.
    static func speechRuns(
        _ samples: [Int16], pause: TimeInterval = 0.5, longest: TimeInterval = 30
    ) -> [Range<Int>] {
        let loudness = loudness(samples)
        let count = loudness.count
        guard count > 0 else { return [] }
        // Sound is what stands clear of the track's own quiet, and of a floor
        // near -47 dBFS for a track that is never quite silent. A track that
        // is talk from end to end has no quiet of its own to stand clear of:
        // its loud end caps the bar, so it is one run, not none.
        let sorted = loudness.sorted()
        let quiet = sorted[count / 10]
        let loud = sorted[min(count - 1, count * 9 / 10)]
        let threshold = max(min(quiet * 3, loud / 4), 150)

        let gap = Int(pause * 50)
        var runs: [Range<Int>] = []   // in frames
        var start: Int?
        var lastSound = -1
        for f in 0..<count where loudness[f] >= threshold {
            if let s = start, f - lastSound > gap {
                runs.append(s..<(lastSound + 1))
                start = f
            } else if start == nil {
                start = f
            }
            lastSound = f
        }
        if let s = start { runs.append(s..<(lastSound + 1)) }

        let pad = 8   // frames, 160 ms each side
        return runs.flatMap { cut($0, longest: longest, loudness) }.filter { $0.count >= 10 }.map {   // under 200 ms is a click, not a word
            (max(0, $0.lowerBound - pad) * frame)..<(min(count, $0.upperBound + pad) * frame)
        }
    }

    /// All of `samples` in consecutive sections of at most `longest` seconds,
    /// cut at quiet moments, nothing left out. What oMLX holds while it works
    /// grows with the length of one request (Cohere Transcribe 2: 9 GB for 20
    /// minutes, 3.6 GB in sections), so a long track is never sent whole.
    static func sections(_ samples: [Int16], longest: TimeInterval = 60) -> [Range<Int>] {
        guard Double(samples.count) > longest * 16_000 else { return [0..<samples.count] }
        let loudness = loudness(samples)
        var out = cut(0..<loudness.count, longest: longest, loudness).map {
            ($0.lowerBound * frame)..<($0.upperBound * frame)
        }
        // The samples after the last whole frame belong to the last section.
        out.append(out.removeLast().lowerBound..<samples.count)
        return out
    }

    /// 20 ms of 16 kHz audio, the unit sound is measured in.
    private static let frame = 320

    /// How loud each whole frame of `samples` is (RMS).
    private static func loudness(_ samples: [Int16]) -> [Float] {
        (0..<(samples.count / frame)).map { f in
            var sum: Float = 0
            for i in (f * frame)..<((f + 1) * frame) {
                let v = Float(samples[i])
                sum += v * v
            }
            return (sum / Float(frame)).squareRoot()
        }
    }

    /// `run`, in frames, cut at the quietest frame of the back half of every
    /// `longest` seconds.
    private static func cut(_ run: Range<Int>, longest: TimeInterval, _ loudness: [Float]) -> [Range<Int>] {
        let most = Int(longest * 50)
        var rest = run
        var out: [Range<Int>] = []
        while rest.count > most {
            let window = (rest.lowerBound + most / 2)..<(rest.lowerBound + most)
            let at = window.min { loudness[$0] < loudness[$1] } ?? window.upperBound
            out.append(rest.lowerBound..<at)
            rest = at..<rest.upperBound
        }
        return out + [rest]
    }
}

/// Transcription through the oMLX server, timed as the model times it: an
/// oMLX that passes the model's segments on (0.8.6 on, for Parakeet) gives
/// timed spans the speaker labeler places voices in, as it does for the local
/// Parakeet. One that sends no timings (0.8.5 and older) gets each stretch of
/// speech sent on its own instead (`OMLXSpeech.speechRuns`), timed by where it
/// sits in the track. A long track goes in sections (`OMLXSpeech.sections`),
/// so the server's memory stays level however long the meeting was. Nothing is
/// held locally: `prepare()` warms the server's model, `release()` has nothing
/// to let go of.
actor OMLXSpeechEngine: TranscriptionEngine {
    nonisolated let name = "omlx"

    /// The model `prepare()` resolved. Written once, before the first
    /// transcription; the coordinator reads provenance off a finished engine.
    nonisolated(unsafe) private var resolved: String = ""
    nonisolated var model: String { resolved }

    private let requested: String
    private let speech: OMLXSpeech

    init(requested: String = "", speech: OMLXSpeech = OMLXSpeech()) {
        self.requested = requested
        self.speech = speech
    }

    func prepare() async throws {
        let served = try await speech.speechModels()
        resolved = try OMLXSpeech.resolveModel(
            requested.isEmpty ? nil : requested, serving: served)
        await speech.load(resolved)
    }

    /// Set once oMLX has answered a section with no timings: the server does
    /// not send them, so later sections go straight to one request per run.
    private var untimedServer = false

    func transcribe(_ audio: URL) async throws -> [TranscriptSegment] {
        let samples = try OMLXSpeech.pcm(from: audio)
        guard !samples.isEmpty else { throw OMLXSpeech.Trouble.unreadableAudio(audio.lastPathComponent) }
        var out: [TranscriptSegment] = []
        for section in OMLXSpeech.sections(samples) {
            let start = Double(section.lowerBound) / 16_000
            out += try await transcribe(Array(samples[section])).map { $0.shifted(by: start) }
        }
        return out
    }

    /// One section's segments, on the section's own clock.
    private func transcribe(_ samples: [Int16]) async throws -> [TranscriptSegment] {
        let seconds = Double(samples.count) / 16_000
        let runs = OMLXSpeech.speechRuns(samples)
        var whole: String?
        if !untimedServer || runs.isEmpty {
            let reply = try await speech.transcribe(OMLXSpeech.wav(samples[...]), model: resolved)
            guard !reply.text.isEmpty else { return [] }   // a section that held no speech
            if !reply.segments.isEmpty { return reply.segments }
            untimedServer = true
            whole = reply.text
        }
        var out: [TranscriptSegment] = []
        for run in runs {
            let reply = try await speech.transcribe(OMLXSpeech.wav(samples[run]), model: resolved)
            guard !reply.text.isEmpty else { continue }
            out.append(TranscriptSegment(
                start: Double(run.lowerBound) / 16_000, end: Double(run.upperBound) / 16_000,
                text: reply.text))
        }
        // Words heard in the whole that no run found (speech too quiet to
        // stand out): kept as one untimed block rather than lost.
        if out.isEmpty, let whole {
            return [TranscriptSegment(start: 0, end: seconds, text: whole, timed: false)]
        }
        return out
    }

    func release() async {}
}