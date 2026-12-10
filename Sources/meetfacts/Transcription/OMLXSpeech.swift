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

    /// Send one track's audio and get the words back. The endpoint answers with
    /// the text, a duration and no timings — one block for the whole file,
    /// which is what the engine turns into the track's single segment.
    func transcribe(_ wav: Data, model: String) async throws -> String {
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
            guard let words = object?["text"] as? String else {
                throw Trouble.badReply("oMLX's reply had no text")
            }
            return words.trimmingCharacters(in: .whitespacesAndNewlines)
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
    /// length in seconds. The endpoint answers with text and no timings, so the
    /// one segment a track becomes spans the whole of it, and this is the
    /// length that segment gets.
    static func wav(from url: URL) throws -> (Data, TimeInterval) {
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

        // A canonical 44-byte header over the scaled samples: no second
        // encoder to disagree with the first about the bytes.
        let frames = Int(out.frameLength)
        let floats = out.floatChannelData![0]
        var samples = [Int16]()
        samples.reserveCapacity(frames)
        for i in 0..<frames {
            samples.append(Int16(clamping: Int((floats[i] * 32767).rounded())))
        }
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
        return (data, Double(frames) / 16_000)
    }
}

/// Transcription through the oMLX server: one plain block of text per track,
/// spanning the whole of it. oMLX's transcriptions endpoint answers with the
/// words and no timings — not even as `verbose_json` — so a track transcribed
/// this way is a single segment and the speaker labeler has nothing to place a
/// voice in; the coordinator skips it. Nothing is held locally: `prepare()`
/// warms the server's model, `release()` has nothing to let go of.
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

    func transcribe(_ audio: URL) async throws -> [TranscriptSegment] {
        let (wav, seconds) = try OMLXSpeech.wav(from: audio)
        let text = try await speech.transcribe(wav, model: resolved)
        guard !text.isEmpty else { return [] }   // a track that held no speech
        return [TranscriptSegment(start: 0, end: seconds, text: text)]
    }

    func release() async {}
}