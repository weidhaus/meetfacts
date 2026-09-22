import Foundation

/// Summarizes through a model running locally under Ollama.
///
/// Still entirely on this machine — Ollama listens on loopback and the weights
/// sit on your disk — so the "nothing leaves the machine" promise holds. The
/// trade against Apple's on-device model is a multi-gigabyte download, which is
/// why quill never starts one without being asked.
struct OllamaEngine: SummaryEngine {
    /// Models quill knows how to offer. Every one is Apache-2.0, so none drags
    /// a bespoke licence into a product that is being sold.
    struct Model: Equatable, Sendable {
        let id: String
        let label: String
        let approximateGB: Double
        /// Transcript characters to hand the model in one request. Roughly
        /// 3.5 characters per token, held well under the native window so the
        /// prompt and the reply both fit. This is the number that decides
        /// whether an hour-long meeting is summarized whole or in pieces.
        let contextChars: Int
        /// Installed memory below which this is a bad idea. The weights plus
        /// the KV cache plus everything else already running: about the file
        /// size again, doubled, and rounded to something honest.
        let minimumRAMGB: Double

        static let qwen25 = Model(
            id: "qwen2.5:7b", label: "Qwen2.5 7B", approximateGB: 4.7,
            contextChars: 18_000, minimumRAMGB: 8)
        static let mistral = Model(
            id: "mistral:7b", label: "Mistral 7B", approximateGB: 4.1,
            contextChars: 18_000, minimumRAMGB: 8)
        static let qwen3 = Model(
            id: "qwen3:8b", label: "Qwen3 8B", approximateGB: 5.2,
            contextChars: 60_000, minimumRAMGB: 16)
        static let qwen3_14b = Model(
            id: "qwen3:14b", label: "Qwen3 14B", approximateGB: 9.3,
            contextChars: 60_000, minimumRAMGB: 24)
        static let mistralSmall = Model(
            id: "mistral-small:24b", label: "Mistral Small 24B", approximateGB: 14,
            contextChars: 48_000, minimumRAMGB: 32)
        static let qwen38 = Model(
            id: "qwen3.8:27b", label: "Qwen3.8 27B", approximateGB: 18,
            // 262K native. Capped well short of it: the whole point is that an
            // hour of transcript arrives in one request, and the longest one
            // here is 58,000 characters.
            contextChars: 200_000, minimumRAMGB: 32)
        /// Same weights, built for this machine.
        ///
        /// Ollama's Apple Silicon backend runs on MLX since 0.19, and on M5
        /// chips it uses the GPU Neural Accelerators — so an MLX-built tag is
        /// not a different engine, it is the one already in use. `mtp` adds
        /// multi-token prediction: the model drafts several tokens and verifies
        /// them in one pass, which is most of the speed difference on a Mac.
        static let qwen38mtp = Model(
            id: "qwen3.8:27b-mtp-q4_K_M", label: "Qwen3.8 27B (MTP)", approximateGB: 18,
            contextChars: 200_000, minimumRAMGB: 32)

        /// Smallest first, so the menu reads as a ladder.
        static let all = [qwen25, mistral, qwen3, qwen3_14b, mistralSmall, qwen38, qwen38mtp]

        /// Whether an Ollama tag refers to this model.
        ///
        /// Ollama writes a bare pull as `name:latest`, so the tag on disk is
        /// not always the id that asked for it. Deliberately exact otherwise:
        /// `qwen3.8:27b` and `qwen3.8:27b-mtp-q4_K_M` are separate entries in
        /// the catalogue because the tag *is* the identity, and a prefix
        /// match would show one as downloaded because the other is.
        func matches(tag: String) -> Bool {
            tag == id || tag == id + ":latest"
        }

        static func named(_ id: String) -> Model? {
            all.first { $0.id == id || $0.id.hasPrefix(id + ":") }
        }

        /// The best model this machine should be asked to run.
        ///
        /// Largest that clears its memory bar — summarization happens after a
        /// recording rather than during one, so it is not competing with the
        /// transcriber for memory, but it still has to share the machine with
        /// everything else open.
        static func recommended(forRAMGB ram: Double) -> Model {
            all.last { ram >= $0.minimumRAMGB } ?? qwen25
        }
    }

    var host: URL = URL(string: "http://127.0.0.1:11434")!
    var model: Model = .qwen25

    var name: String { "Ollama (\(model.label))" }

    /// The model's own budget, unless the config file overrides it. A bigger
    /// window is the difference between summarizing a meeting and summarizing
    /// four quarters of one and stitching them together.
    var contextBudget: Int { Config.summaryContext() ?? model.contextChars }

    func availability() async -> SummaryAvailability {
        guard let tags = try? await get("/api/tags") else {
            return .unavailable("Ollama is not running — start it, or `brew install ollama`")
        }
        let models = (tags["models"] as? [[String: Any]])?.compactMap { $0["name"] as? String } ?? []
        guard models.contains(where: { model.matches(tag: $0) }) else {
            return .unavailable("\(model.label) is not downloaded — `quill summarize --download`")
        }
        return .available
    }

    /// Whether the daemon is reachable at all, separate from having a model.
    func serverRunning() async -> Bool {
        (try? await get("/api/tags")) != nil
    }

    func installedModels() async -> [String] {
        await installed().map(\.name)
    }

    /// One model on disk, as Ollama reports it.
    struct Installed: Equatable, Sendable {
        let name: String
        let bytes: Int64
    }

    func installed() async -> [Installed] {
        guard let tags = try? await get("/api/tags") else { return [] }
        return (tags["models"] as? [[String: Any]] ?? []).compactMap { entry in
            guard let name = entry["name"] as? String else { return nil }
            // Ollama sends this as a JSON number; which Swift type it lands in
            // depends on its magnitude, so both are read rather than guessed.
            let bytes = (entry["size"] as? Int64) ?? Int64((entry["size"] as? Double) ?? 0)
            return Installed(name: name, bytes: bytes)
        }
    }

    /// Delete a model from disk.
    ///
    /// Several gigabytes that only come back by downloading them again, so
    /// the caller confirms before this is reached.
    func delete(_ name: String) async throws {
        var request = URLRequest(url: host.appending(path: "/api/delete"))
        request.httpMethod = "DELETE"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONSerialization.data(withJSONObject: ["model": name])
        request.timeoutInterval = 30
        let (_, response) = try await URLSession.shared.data(for: request)
        guard (response as? HTTPURLResponse)?.statusCode == 200 else {
            throw SummaryError.unavailable("Ollama would not remove \(name)")
        }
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
        // Qwen3 reasons out loud unless told not to. format:json constrains
        // the output anyway, but spending a minute of thinking tokens before
        // the object is a minute of nothing useful.
        body["think"] = false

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
