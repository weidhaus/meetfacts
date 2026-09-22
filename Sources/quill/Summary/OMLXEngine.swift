import Foundation

/// Summarizes through a model served locally by oMLX.
///
/// oMLX is an Apache-2.0 inference server built on Apple's MLX, for Apple
/// Silicon only. It listens on loopback and the weights sit on your disk, so
/// the "nothing leaves the Mac" promise holds exactly as it did under Ollama —
/// and on the machines Quill is for it is the faster path, because MLX is what
/// the hardware actually wants.
///
/// Replaced Ollama rather than joining it. Two local engines is a maintenance
/// tax on a one-person product, and Ollama's generic runner has no advantage
/// on a Mac.
struct OMLXEngine: SummaryEngine {
    /// oMLX's default. Overridable for anyone who moved it.
    var host: URL = URL(string: "http://127.0.0.1:8000")!
    /// Whatever oMLX calls the model — a directory name or an alias someone
    /// set in its admin panel. There is no fixed catalogue to match against,
    /// which is why Quill lists what the server reports rather than shipping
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
    }

    func availability() async -> SummaryAvailability {
        let served: [String]
        do {
            served = try await models()
        } catch Trouble.needsKey {
            return .unavailable(
                "oMLX needs an API key — paste one in Settings, or turn off the key check for localhost in its dashboard")
        } catch {
            return .unavailable("oMLX is not running on this Mac")
        }
        guard !served.isEmpty else {
            return .unavailable("oMLX has no model — add one in its dashboard")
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

    /// The models oMLX is serving, by the name its API answers to.
    func models() async throws -> [String] {
        var request = URLRequest(url: host.appending(path: "/v1/models"))
        request.timeoutInterval = 5
        authorize(&request)
        let (data, response) = try await URLSession.shared.data(for: request)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        if status == 401 || status == 403 { throw Trouble.needsKey }
        guard status == 200,
            let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        else { throw SummaryError.badResponse("oMLX did not answer /v1/models") }
        let entries = object["data"] as? [[String: Any]] ?? []
        return entries.compactMap { $0["id"] as? String }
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
