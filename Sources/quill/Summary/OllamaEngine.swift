import Foundation

/// Summarizes through a model running locally under Ollama.
///
/// Still entirely on this machine — Ollama listens on loopback and the weights
/// sit on your disk — so the "nothing leaves the machine" promise holds. The
/// trade against Apple's on-device model is a multi-gigabyte download, which is
/// why quill never starts one without being asked.
struct OllamaEngine: SummaryEngine {
    /// Models quill knows how to offer. Both Apache-2.0, so neither drags a
    /// bespoke licence into a product that is being sold.
    struct Model: Equatable, Sendable {
        let id: String
        let label: String
        let approximateGB: Double

        static let qwen = Model(id: "qwen2.5:7b", label: "Qwen2.5 7B", approximateGB: 4.7)
        static let mistral = Model(id: "mistral:7b", label: "Mistral 7B", approximateGB: 4.1)
        static let all = [qwen, mistral]

        static func named(_ id: String) -> Model? {
            all.first { $0.id == id || $0.id.hasPrefix(id + ":") }
        }
    }

    var host: URL = URL(string: "http://127.0.0.1:11434")!
    var model: Model = .qwen

    var name: String { "Ollama (\(model.label))" }

    /// 7B models here run an 8k window; ~3.5 chars per token, held well under
    /// so the prompt and reply both fit.
    var contextBudget: Int { 18_000 }

    func availability() async -> SummaryAvailability {
        guard let tags = try? await get("/api/tags") else {
            return .unavailable("Ollama is not running — start it, or `brew install ollama`")
        }
        let models = (tags["models"] as? [[String: Any]])?.compactMap { $0["name"] as? String } ?? []
        guard models.contains(where: { $0 == model.id || $0.hasPrefix(model.id) }) else {
            return .unavailable("\(model.label) is not downloaded — `quill summarize --download`")
        }
        return .available
    }

    /// Whether the daemon is reachable at all, separate from having a model.
    func serverRunning() async -> Bool {
        (try? await get("/api/tags")) != nil
    }

    func installedModels() async -> [String] {
        guard let tags = try? await get("/api/tags") else { return [] }
        return (tags["models"] as? [[String: Any]])?.compactMap { $0["name"] as? String } ?? []
    }

    /// Pull the model, reporting progress. Never called without consent —
    /// several gigabytes should not start downloading on their own.
    func download(progress: @escaping @Sendable (String) -> Void) async throws {
        var request = URLRequest(url: host.appending(path: "/api/pull"))
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONSerialization.data(withJSONObject: ["model": model.id])
        request.timeoutInterval = 3600

        let (bytes, response) = try await URLSession.shared.bytes(for: request)
        guard (response as? HTTPURLResponse)?.statusCode == 200 else {
            throw SummaryError.unavailable("Ollama refused the pull request")
        }
        // Newline-delimited JSON, one object per progress update.
        for try await line in bytes.lines {
            guard let data = line.data(using: .utf8),
                let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
            else { continue }
            if let error = object["error"] as? String {
                throw SummaryError.unavailable(error)
            }
            if let status = object["status"] as? String {
                if let completed = object["completed"] as? Double,
                    let total = object["total"] as? Double, total > 0
                {
                    progress(String(format: "%@ %.0f%%", status, completed / total * 100))
                } else {
                    progress(status)
                }
            }
        }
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
        try await chat(prompt: SummaryPrompt.condense(chunk: text), json: false)
    }

    // MARK: - HTTP

    private func get(_ path: String) async throws -> [String: Any] {
        var request = URLRequest(url: host.appending(path: path))
        request.timeoutInterval = 5
        let (data, _) = try await URLSession.shared.data(for: request)
        guard let object = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw SummaryError.badResponse("not a JSON object")
        }
        return object
    }

    private func chat(prompt: String, json: Bool = true) async throws -> String {
        var body: [String: Any] = [
            "model": model.id,
            "prompt": prompt,
            "stream": false,
            "options": ["temperature": 0.2],
        ]
        if json { body["format"] = "json" }

        var request = URLRequest(url: host.appending(path: "/api/generate"))
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONSerialization.data(withJSONObject: body)
        // A long transcript on a 7B model is minutes, not seconds.
        request.timeoutInterval = 900

        let (data, response) = try await URLSession.shared.data(for: request)
        guard (response as? HTTPURLResponse)?.statusCode == 200 else {
            throw SummaryError.badResponse("Ollama returned a non-200 response")
        }
        guard let object = try JSONSerialization.jsonObject(with: data) as? [String: Any],
            let reply = object["response"] as? String
        else { throw SummaryError.badResponse("no response field") }
        return reply
    }
}
