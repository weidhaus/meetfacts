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
            guard let number = Int(part), part.count <= 3 else { return false }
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
        guard let url = URL(string: text), let host = url.host(), !host.isEmpty,
            let scheme = url.scheme?.lowercased(), allowedSchemes.contains(scheme)
        else { return nil }
        return url
    }

    /// The address the user deliberately agreed to use over plain HTTP, if
    /// any. Held as a whole address rather than a flag so the decision cannot
    /// follow the setting somewhere else: a yes for one server is not a yes
    /// for the next one typed into the same field.
    var insecureOptIn: String? = Config.omlxInsecureOptIn()

    /// Whether anything at all may be sent to `host`.
    ///
    /// False only for plain HTTP to another machine that has not been
    /// explicitly allowed — and false there for every request, so the refusal
    /// cannot be stepped around by whichever endpoint is asked first.
    var mayTransmit: Bool {
        guard Self.isInsecureRemote(host) else { return true }
        return insecureOptIn == host.absoluteString
    }

    /// Whatever oMLX calls the model — a directory name or an alias someone
    /// set in its admin panel. There is no fixed catalogue to match against,
    /// which is why Meetfacts lists what the server reports rather than shipping
    /// a list of its own.
    var model: String

    var name: String { "oMLX (\(model))" }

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
    enum Trouble: Error, Equatable {
        case unreachable
        case needsKey
        case insecureTransport
    }

    func availability() async -> SummaryAvailability {
        let served: [String]
        do {
            served = try await models()
        } catch Trouble.insecureTransport {
            return .unavailable(
                "\(host.host() ?? "that server") is an http:// address on another machine — use https://, "
                    + "or allow plain HTTP for it in Settings → Model")
        } catch Trouble.needsKey {
            return .unavailable(
                "oMLX needs an API key — paste one in Settings, or turn off the key check for localhost in its dashboard")
        } catch {
            return .unavailable("oMLX is not running on this Mac")
        }
        guard !served.isEmpty else {
            return .unavailable("oMLX is serving no text model — add one in its dashboard")
        }
        guard model.isEmpty || served.contains(model) else {
            return .unavailable("\(model) is not one of oMLX's models")
        }
        return .available
    }

    /// Whether the server is reachable at all, separate from having a model.
    func serverRunning() async -> Bool {
        (try? await models()) != nil
    }

    /// The models oMLX is serving that can actually write a summary.
    ///
    /// Filtered by the type oMLX reports. It serves speech-to-text models
    /// from the same list, and offering one here is a choice that can only
    /// fail — Meetfacts does its own transcription and never asks oMLX for it.
    func models() async throws -> [String] {
        if let status = try await fetch("/v1/models/status"),
            let models = status["models"] as? [[String: Any]]
        {
            return models.compactMap {
                ($0["model_type"] as? String) == "llm" ? $0["id"] as? String : nil
            }
        }
        // An oMLX without /v1/models/status reports no types, so everything
        // it serves is offered rather than nothing.
        guard let list = try await fetch("/v1/models") else {
            throw SummaryError.badResponse("oMLX did not answer /v1/models")
        }
        let entries = list["data"] as? [[String: Any]] ?? []
        return entries.compactMap { $0["id"] as? String }
    }

    /// GET a JSON endpoint. nil means the server answered something other
    /// than 200 — a path it does not have, typically — which is a different
    /// thing from the server not being there, and only the caller knows
    /// whether that matters.
    private func fetch(_ path: String) async throws -> [String: Any]? {
        guard mayTransmit else { throw Trouble.insecureTransport }
        var request = URLRequest(url: host.appending(path: path))
        request.timeoutInterval = 5
        authorize(&request)
        let (data, response) = try await URLSession.shared.data(for: request)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        if status == 401 || status == 403 { throw Trouble.needsKey }
        guard status == 200 else { return nil }
        return try? JSONSerialization.jsonObject(with: data) as? [String: Any]
    }

    /// Bearer, which is what an OpenAI-compatible server expects. Omitted
    /// entirely when there is no key, because oMLX can be told not to want one.
    private func authorize(_ request: inout URLRequest) {
        guard let key = OMLXKey.current else { return }
        request.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
    }

    func summarize(_ text: String, context: MeetingContext?) async throws -> MeetingSummary {
        let reply = try await chat(prompt: SummaryPrompt.build(transcript: text, context: context))
        var summary = try SummaryPrompt.parse(reply)
        summary.engine = name
        return summary
    }

    /// Condense one chunk of a long transcript into plain notes, for the
    /// second pass to summarize.
    func condense(_ text: String) async throws -> String {
        try await chat(prompt: SummaryPrompt.condense(chunk: text))
    }

    // MARK: - HTTP

    private func chat(prompt: String) async throws -> String {
        // Before the body is built, not after: the transcript, the meeting
        // title, the attendees' names and the Authorization header all live in
        // this request, and none of them may be assembled for a host that is
        // not allowed to receive them.
        guard mayTransmit else { throw Trouble.insecureTransport }
        var request = URLRequest(url: host.appending(path: "/v1/chat/completions"))
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        // Generous: a 27B model on a long transcript is minutes, not seconds,
        // and a timeout here throws away work that was nearly done.
        request.timeoutInterval = 900
        authorize(&request)
        request.httpBody = try JSONSerialization.data(withJSONObject: [
            "model": model,
            "messages": [["role": "user", "content": prompt]],
            "stream": false,
            "temperature": 0.2,
        ])

        let (data, response) = try await URLSession.shared.data(for: request)
        guard let http = response as? HTTPURLResponse else {
            throw SummaryError.badResponse("no response from oMLX")
        }
        if http.statusCode == 401 || http.statusCode == 403 { throw Trouble.needsKey }
        guard http.statusCode == 200 else {
            // oMLX returns an OpenAI-shaped error; its message is the useful
            // half and is worth showing rather than a status code.
            let detail = (try? JSONSerialization.jsonObject(with: data) as? [String: Any])
                .flatMap { ($0?["error"] as? [String: Any])?["message"] as? String }
            throw SummaryError.badResponse(detail ?? "oMLX returned \(http.statusCode)")
        }
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
            let choices = object["choices"] as? [[String: Any]],
            let message = choices.first?["message"] as? [String: Any],
            let content = message["content"] as? String
        else { throw SummaryError.badResponse("oMLX's reply had no message content") }
        return content
    }
}
