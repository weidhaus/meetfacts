import Foundation

/// Summarizes through a model served locally by oMLX.
///
/// oMLX is an Apache-2.0 inference server built on Apple's MLX, for Apple
/// Silicon only. It listens on loopback and the weights sit on your disk, so
/// the "nothing leaves the Mac" promise holds exactly as it did under Ollama —
/// and on the machines Meetfacts is for it is the faster path, because MLX is what
/// the hardware actually wants.
///
/// Replaced Ollama rather than joining it. Two local engines is a maintenance
/// tax on a one-person product, and Ollama's generic runner has no advantage
/// on a Mac.
struct OMLXEngine: SummaryEngine {
    /// Where oMLX is listening. Its own default unless the user named
    /// somewhere else — a different port, or another machine entirely.
    ///
    /// Always one of `allowedSchemes`, because every way of setting it goes
    /// through `address(_:)`.
    var host: URL = Config.omlxHost() ?? Self.defaultHost

    static let defaultHost = URL(string: "http://127.0.0.1:8000")!

    /// The only two schemes oMLX can be reached over. A typed `file://` or a
    /// pasted `ftp://` is a mistake rather than an address, and allowing it
    /// would hand the transcript to whatever URLSession made of it.
    static let allowedSchemes: Set<String> = ["http", "https"]

    /// Whether this address is this machine, decided by the name itself and
    /// never by resolving it. A DNS name that points at 127.0.0.1 today can
    /// point at a rented box tomorrow, and what hangs on this answer is
    /// whether the transcript may cross a network in the clear.
    static func isLoopback(_ host: String?) -> Bool {
        guard let host = host?.lowercased() else { return false }
        if host == "localhost" || host == "::1" { return true }
        // The whole of 127.0.0.0/8 is this machine, not just 127.0.0.1.
        let parts = host.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 4, parts[0] == "127" else { return false }
        return parts.allSatisfy { part in
            // ASCII digits only, and at most three of them. `Int(_:)` alone
            // accepts "+1" and would have read 127.+1.0.1 as this machine.
            guard (1...3).contains(part.count),
                part.allSatisfy({ $0.isASCII && $0.isNumber }),
                let number = Int(part)
            else { return false }
            return (0...255).contains(number)
        }
    }

    /// Whether this address would send everything to another machine in the
    /// clear. The pair that matters: plain HTTP is fine for oMLX on this Mac
    /// and is a disclosure anywhere else.
    static func isInsecureRemote(_ url: URL) -> Bool {
        url.scheme?.lowercased() == "http" && !isLoopback(url.host())
    }

    /// What someone typed, as a URL, or nil if it cannot be one.
    ///
    /// The scheme is optional because nobody types one for a machine on their
    /// own network: `mac-studio.local:8000` and `192.168.1.5:8000` are what
    /// people actually write down. Filling in that blank used to mean `http`,
    /// which quietly put the transcript, the meeting title, the attendees'
    /// names and the oMLX key on the wire unencrypted. It now means `https`
    /// for everywhere except this machine, where there is no wire to listen to
    /// and oMLX serves plain HTTP by default.
    ///
    /// A trailing `/v1` is dropped: many apps want it in the address, and
    /// every request here adds its own.
    static func address(_ typed: String) -> URL? {
        let trimmed = typed.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty else { return nil }
        let text: String
        if trimmed.contains("://") {
            text = trimmed
        } else {
            let bare = URL(string: "http://\(trimmed)")?.host()
            text = (isLoopback(bare) ? "http://" : "https://") + trimmed
        }
        guard var parts = URLComponents(string: text), let url = parts.url,
            let host = url.host(), !host.isEmpty,
            let scheme = url.scheme?.lowercased(), allowedSchemes.contains(scheme)
        else { return nil }
        guard parts.path == "/v1" || parts.path == "/v1/" else { return url }
        parts.path = ""
        return parts.url
    }

    /// Where the plain-HTTP permission is read from when a request is about
    /// to go out.
    ///
    /// Then, rather than when the engine was built. A long transcript is a
    /// dozen requests over several minutes, and **Stop Sending Over Plain
    /// HTTP** in Settings → Model has to stop the next one — including the next
    /// one from the engine `Summarizer` is already part-way through using.
    enum Permission: Equatable, Sendable {
        /// The config file, read again for every request. What the app uses.
        case liveConfig
        /// A fixed answer, which has to be asked for by name so that nothing
        /// in the app can end up holding a stale grant by accident. Tests.
        case fixed(String?)
    }

    var permission: Permission = .liveConfig

    /// Where the oMLX API key comes from.
    ///
    /// The app has one answer — the real one, keychain then oMLX's own
    /// settings file. The reason this is a choice at all is that a check which
    /// sends a real request to a throwaway listener would otherwise pick up
    /// whatever key the person running it happens to have, and offer it to
    /// that listener: a real secret in a synthetic fixture, for no benefit to
    /// the thing being checked. Asking for a fixed key by name keeps the
    /// credential lookup out of the checks that have no business doing one,
    /// and means an assertion about the `Authorization` header is about a
    /// value the check chose rather than about whatever was lying around.
    enum Credential: Equatable, Sendable {
        /// `OMLXKey.current(for:)` — the keychain, then oMLX's settings file
        /// when `host` is this Mac. What the app uses.
        case live
        /// A fixed key, or nil for none. Tests, which must ask by name.
        case fixed(String?)
    }

    var credential: Credential = .live

    /// Whether anything at all may be sent to `host`, answered now.
    ///
    /// False only for plain HTTP to another machine that has not been
    /// explicitly allowed — and false there for every request, so the refusal
    /// cannot be stepped around by whichever endpoint is asked first, nor
    /// outlive the permission it was given under.
    func mayTransmit() -> Bool {
        guard Self.isInsecureRemote(host) else { return true }
        switch permission {
        case .fixed(let allowed):
            return allowed == host.absoluteString
        case .liveConfig:
            // One read of the file, so the address and the permission cannot
            // come from two different versions of it. Both must still name
            // this exact address: a yes for another server is not a yes for
            // this one, and a config whose address has moved on means this
            // engine is pointed at the previous one.
            let live = Config.omlxTransport()
            guard live.host == host else { return false }
            return live.insecureOptIn == host.absoluteString
        }
    }

    /// Whatever oMLX calls the model — a directory name or an alias someone
    /// set in its admin panel. There is no fixed catalogue to match against,
    /// which is why Meetfacts lists what the server reports rather than shipping
    /// a list of its own.
    var model: String

    /// The model types that can write a summary: text chat, which oMLX serves
    /// through `/v1/chat/completions` under either spelling.
    ///
    /// `vlm` belongs here because most text models people run under oMLX
    /// arrive as mlx-vlm conversions — the Qwen MLX builds included — and
    /// oMLX reports those as `vlm` even when nothing about the checkpoint is
    /// visual. Filtering on `llm` alone found nothing on such a server and
    /// said "serving no text model" beside models that answer fine. Speech,
    /// embedding, reranker and decision models are not chat models and stay
    /// out: Meetfacts does its own transcription and never asks oMLX for it.
    static let summarizingTypes: Set<String> = ["llm", "vlm"]

    var name: String { model.isEmpty ? "oMLX" : "oMLX (\(model))" }

    /// The host that writes summaries when it is not this Mac, for the
    /// summary to say so (`MeetingSummary.ranOn`); nil on loopback.
    var ranOn: String? { Self.ranOn(host) }

    static func ranOn(_ host: URL) -> String? {
        isLoopback(host.host()) ? nil : host.host()
    }

    /// How much transcript goes into one request.
    ///
    /// A flat figure, because oMLX reports no context length for a model and
    /// MLX builds vary widely. Conservative on purpose: too small only costs
    /// a second pass over an already-condensed transcript, while too large
    /// gets the end of a meeting silently truncated by the server.
    static let defaultContextChars = 48_000

    var contextBudget: Int { Config.summaryContext() ?? Self.defaultContextChars }

    /// Why oMLX cannot answer. Kept apart from "not running", because the
    /// three have completely different remedies and reporting all of them as
    /// silence sends people to reinstall a server that was already up.
    enum Trouble: LocalizedError, Equatable {
        case unreachable
        case needsKey
        case insecureTransport
        /// The endpoint answered with a redirect, which is refused rather than
        /// followed. Its own case because an address that points somewhere
        /// else is a wrong address, not a server that is down, and the two
        /// have nothing in common to do about them.
        case redirected(to: String?)

        /// What the window says when a summary stops on one of these.
        var errorDescription: String? {
            switch self {
            case .unreachable: return "oMLX isn’t answering. Check it’s running."
            case .needsKey:
                return "oMLX needs an API key. Paste one under Settings › Summaries, or turn off the key "
                    + "check for this Mac in oMLX’s dashboard."
            case .insecureTransport:
                return "Meetfacts won’t send a transcript over plain HTTP to another Mac. Use an https:// "
                    + "address, or allow plain HTTP for it under Settings › Summaries."
            case .redirected:
                return "The oMLX address points somewhere else, and Meetfacts doesn’t follow it. "
                    + "Point the setting at oMLX itself, under Settings › Summaries."
            }
        }
    }

    /// What a status code means for an oMLX request. Shared by both request
    /// paths so that neither can disagree with the other about a 3xx.
    enum Answer: Equatable {
        case ok
        case needsKey
        case redirected(to: String?)
        case other(Int)

        static func of(_ status: Int, location: String? = nil) -> Answer {
            switch status {
            case 200: return .ok
            case 401, 403: return .needsKey
            // Only reachable because the redirect was refused: had it been
            // followed, this status would be the other server's answer and
            // the transcript would already be there.
            case 300...399: return .redirected(to: location)
            default: return .other(status)
            }
        }
    }

    func availability() async -> SummaryAvailability {
        let served: [String]
        do {
            served = try await models()
        } catch Trouble.insecureTransport {
            return .unavailable(
                "\(host.host() ?? "That server") is an http:// address on another Mac — use https://, "
                    + "or allow plain HTTP for it under Settings › Summaries")
        } catch Trouble.redirected(let elsewhere) {
            return .unavailable(
                "\(host.host() ?? "That server") answered with a redirect"
                    + (elsewhere.map { " to \($0)" } ?? "")
                    + " — Meetfacts does not follow one, because the address it names was never "
                    + "checked; point the setting at oMLX itself")
        } catch Trouble.needsKey {
            return .unavailable(
                "oMLX needs an API key — paste one under Settings › Summaries, or turn off the key check for this Mac in its dashboard")
        } catch {
            return .unavailable("oMLX is not running on this Mac")
        }
        guard !served.isEmpty else {
            return .unavailable("oMLX is serving no text model — add one in its dashboard")
        }
        if model.isEmpty {
            // Nothing chosen works only when there is exactly one to mean.
            // Several is a choice only the person can make, and an empty
            // model name is a 404 from oMLX, not a summary (`effectiveModel`).
            guard served.count == 1 else {
                return .unavailable(
                    "oMLX is serving \(served.count) models and none is chosen — choose the one "
                        + "that should write summaries under Settings › Summaries")
            }
        } else {
            guard served.contains(model) else {
                return .unavailable("\(model) is not one of oMLX's models")
            }
        }
        return .available
    }

    /// Whether the server is reachable at all, separate from having a model.
    func serverRunning() async -> Bool {
        (try? await models()) != nil
    }

    /// The models oMLX is serving that can actually write a summary.
    ///
    /// Filtered by the type oMLX reports, loaded ones first — an engine with
    /// nothing chosen asks the first of these, and a model already in memory
    /// starts a summary at once. It serves speech-to-text models from the
    /// same list, and offering one here is a choice that can only fail —
    /// Meetfacts does its own transcription and never asks oMLX for it.
    func models() async throws -> [String] {
        if let status = try await fetch("/v1/models/status"),
            let models = status["models"] as? [[String: Any]]
        {
            let text = models.compactMap { entry -> (id: String, loaded: Bool)? in
                guard let type = entry["model_type"] as? String,
                    Self.summarizingTypes.contains(type),
                    let id = entry["id"] as? String
                else { return nil }
                return (id, entry["loaded"] as? Bool ?? false)
            }
            // Stable, so the server's own order decides within each group.
            return text.sorted { $0.loaded && !$1.loaded }.map(\.id)
        }
        // An oMLX without /v1/models/status reports no types, so everything
        // it serves is offered rather than nothing.
        guard let list = try await fetch("/v1/models") else {
            throw SummaryError.badResponse("oMLX did not answer /v1/models")
        }
        let entries = list["data"] as? [[String: Any]] ?? []
        return entries.compactMap { $0["id"] as? String }
    }

    /// The model name a request carries: the chosen one, or — when nothing
    /// was chosen — the single text model oMLX serves.
    ///
    /// An empty name is not oMLX's "whatever is default": it answers 404
    /// "Model '' not found", so Automatic's fall-through to oMLX has to
    /// resolve a real name before the first request goes out. Several served
    /// with none chosen is the person's choice to make, not a guess to make
    /// (`availability()` says so before a run starts); this throws the same
    /// sentence for a request that reaches it anyway.
    func effectiveModel() async throws -> String {
        if !model.isEmpty { return model }
        let served = try await models()
        guard served.count == 1 else {
            throw SummaryError.unavailable(
                served.isEmpty
                    ? "oMLX is serving no text model — add one in its dashboard"
                    : "oMLX is serving \(served.count) models and none is chosen — choose the one "
                        + "that should write summaries under Settings › Summaries")
        }
        return served[0]
    }

    /// GET a JSON endpoint. nil means the server answered something other
    /// than 200 — a path it does not have, typically — which is a different
    /// thing from the server not being there, and only the caller knows
    /// whether that matters.
    private func fetch(_ path: String) async throws -> [String: Any]? {
        guard mayTransmit() else { throw Trouble.insecureTransport }
        var request = URLRequest(url: host.appending(path: path))
        request.timeoutInterval = 5
        authorize(&request)
        let (data, response) = try await Self.session.data(for: request, delegate: Self.refusal)
        let http = response as? HTTPURLResponse
        switch Answer.of(http?.statusCode ?? 0, location: http?.value(forHTTPHeaderField: "Location")) {
        case .ok: return try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        case .needsKey: throw Trouble.needsKey
        case .redirected(let elsewhere): throw Trouble.redirected(to: elsewhere)
        case .other: return nil
        }
    }

    /// Bearer, which is what an OpenAI-compatible server expects. Omitted
    /// entirely when there is no key, because oMLX can be told not to want one.
    private func authorize(_ request: inout URLRequest) {
        guard let key = bearer() else { return }
        request.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
    }

    /// The key to offer, from this engine's own credential source. This is
    /// the only path either request path takes to a key, so a `.fixed` source
    /// calls neither `OMLXKey.typed()` nor `OMLXKey.fromSettings()` — not even
    /// to find nothing there.
    private func bearer() -> String? {
        switch credential {
        case .live: return OMLXKey.current(for: host)
        case .fixed(let key):
            guard let key, !key.isEmpty else { return nil }
            return key
        }
    }

    func summarize(
        _ text: String, context: MeetingContext?, template: SummaryTemplate, notes: MeetingNotes?
    ) async throws -> MeetingSummary {
        let reply = try await chat(prompt: SummaryPrompt.build(
            transcript: text, context: context, template: template, notes: notes))
        var summary = try SummaryPrompt.parse(reply, template: template, notes: notes)
        summary.engine = name
        summary.ranOn = ranOn
        return summary
    }

    /// Condense one chunk of a long transcript into plain notes, for the
    /// second pass to summarize.
    func condense(_ text: String, notes: MeetingNotes?) async throws -> String {
        try await chat(prompt: SummaryPrompt.condense(chunk: text, notes: notes))
    }

    // MARK: - HTTP

    private func chat(prompt: String) async throws -> String {
        // Before the body is built, not after: the transcript, the meeting
        // title, the attendees' names and the Authorization header all live in
        // this request, and none of them may be assembled for a host that is
        // not allowed to receive them.
        guard mayTransmit() else { throw Trouble.insecureTransport }
        // An empty choice resolves to the single served model here, at the
        // first request, rather than going out as `"model": ""` — which
        // oMLX answers 404, not a summary (`effectiveModel`).
        let chosen = try await effectiveModel()
        var request = URLRequest(url: host.appending(path: "/v1/chat/completions"))
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        // Generous: a 27B model on a long transcript is minutes, not seconds,
        // and a timeout here throws away work that was nearly done.
        request.timeoutInterval = 900
        authorize(&request)
        request.httpBody = try JSONSerialization.data(withJSONObject: [
            "model": chosen,
            "messages": [["role": "user", "content": prompt]],
            "stream": false,
            "temperature": 0.2,
            // A summary is a page of JSON. Unbounded, a reasoning model once
            // thought for 32,768 tokens and six minutes and never wrote it;
            // with thinking off and a ceiling it answers, or fails in under a
            // minute and says why (`reply(from:)`).
            "max_tokens": Self.replyTokens,
            "chat_template_kwargs": ["enable_thinking": false],
        ])

        let (data, response) = try await Self.session.data(for: request, delegate: Self.refusal)
        guard let http = response as? HTTPURLResponse else {
            throw SummaryError.badResponse("no response from oMLX")
        }
        switch Answer.of(http.statusCode, location: http.value(forHTTPHeaderField: "Location")) {
        case .ok: break
        case .needsKey: throw Trouble.needsKey
        case .redirected(let elsewhere): throw Trouble.redirected(to: elsewhere)
        case .other:
            // oMLX returns an OpenAI-shaped error; its message is the useful
            // half and is worth showing rather than a status code.
            let detail = (try? JSONSerialization.jsonObject(with: data) as? [String: Any])
                .flatMap { ($0?["error"] as? [String: Any])?["message"] as? String }
            throw SummaryError.server(detail ?? "it answered HTTP \(http.statusCode)")
        }
        return try Self.reply(from: data)
    }

    /// The most a summary reply may run to.
    static let replyTokens = 8_192

    /// The summary text in an OpenAI-shaped reply. A reply that stopped at
    /// its length limit is a model that ran out of room (most often still
    /// thinking), which another model fixes — with text or without: text cut
    /// off there is the start of an answer, and a part's notes read as whole
    /// would be summarized as all of that part. A reply with no text is one
    /// that could not be read. Pure.
    static func reply(from data: Data) throws -> String {
        let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        let choice = (object?["choices"] as? [[String: Any]])?.first
        if choice?["finish_reason"] as? String == "length" { throw SummaryError.ranOutOfRoom }
        let message = choice?["message"] as? [String: Any]
        if let content = message?["content"] as? String,
            !content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        {
            return content
        }
        throw SummaryError.badResponse("oMLX's reply had no message content")
    }

    // MARK: - Transport

    /// The session both request paths use, and the only one either may use.
    ///
    /// Its own rather than `URLSession.shared` for one reason: shared follows
    /// redirects by itself, and a followed redirect is a request to an address
    /// nothing checked. A `307` from an oMLX that someone allowed over plain
    /// HTTP would have carried the transcript to whatever `Location` named —
    /// off this Mac from a loopback setting, or to a second machine from a yes
    /// given for one. Ephemeral, so no model list or reply is cached on disk.
    static let session = URLSession(
        configuration: .ephemeral, delegate: OMLXEngine.refusal, delegateQueue: nil)

    /// The one refusal, shared by the session and by every task on it. Passed
    /// per task as well as held by the session, because a task delegate takes
    /// precedence over a session's and this way both answers are the same one.
    static let refusal = RefusesRedirects()

    /// Whether the session above really has the refusal attached. The wiring
    /// is the half worth asserting — the decision below is only ever reached
    /// through it.
    static var redirectsRefused: Bool { session.delegate is RefusesRedirects }

    /// The answer to every proposed redirect: nothing.
    ///
    /// No subset is worth allowing. Same-origin buys oMLX nothing, and every
    /// other kind — another host, another scheme, loopback to a network — is
    /// exactly the decision `mayTransmit()` was asked to make, made again by
    /// the server instead of by the user. So a 3xx ends the request and is
    /// reported as the wrong address it is.
    static func redirect(to proposed: URLRequest) -> URLRequest? { nil }

    /// Hands every redirect to `redirect(to:)`, which says no.
    final class RefusesRedirects: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
        func urlSession(
            _ session: URLSession, task: URLSessionTask,
            willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
            completionHandler: @escaping (URLRequest?) -> Void
        ) {
            completionHandler(OMLXEngine.redirect(to: request))
        }
    }
}
