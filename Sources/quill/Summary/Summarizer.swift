import Foundation

/// Turns a session's transcript into a summary, picking an engine and dealing
/// with transcripts too long to summarize in one request.
enum Summarizer {
    /// Engines in preference order.
    ///
    /// Apple's costs nothing to run and needs no download, so it leads when
    /// nothing has been chosen. A model named in the config is a decision
    /// someone made — and often a multi-gigabyte download they went and
    /// fetched — so it takes the lead instead, with Apple's as the fallback.
    ///
    /// Takes the choice rather than reading it, so the rule can be tested
    /// without a config file and on a Mac of either vintage.
    static func engines(choice: OllamaEngine.Model? = Config.summaryModelChoice())
        -> [SummaryEngine]
    {
        let ollama = OllamaEngine(model: choice ?? Config.summaryModel())
        guard #available(macOS 26.0, *) else { return [ollama] }
        return choice == nil ? [AppleSummaryEngine(), ollama] : [ollama, AppleSummaryEngine()]
    }

    enum Resolution {
        case engine(SummaryEngine)
        /// Every engine's reason, so the user is told what to fix rather than
        /// just that nothing worked.
        case none(reasons: String)
    }

    /// The first engine that can actually run, or every reason none could.
    static func resolveEngine() async -> Resolution {
        var reasons: [String] = []
        for engine in engines() {
            switch await engine.availability() {
            case .available: return .engine(engine)
            case .unavailable(let why): reasons.append("  \(engine.name): \(why)")
            }
        }
        return .none(reasons: reasons.joined(separator: "\n"))
    }

    /// Summarize a finished session in place, writing summary.md and
    /// summary.json beside the transcript.
    @discardableResult
    static func summarize(session dir: URL) async throws -> MeetingSummary {
        let transcript = try Transcript.read(from: dir)
        let text = transcript.rendered(title: dir.lastPathComponent)

        let engine: SummaryEngine
        switch await resolveEngine() {
        case .engine(let resolved): engine = resolved
        case .none(let reasons): throw SummaryError.unavailable("\n" + reasons)
        }

        let meeting = loadMeeting(in: dir)
        let summary = try await summarize(text: text, context: meeting, engine: engine)
        try summary.write(to: dir, title: SessionStore.summaryTitle(in: dir))
        return summary
    }

    /// Summarize text, condensing first when it cannot fit in one request.
    static func summarize(text: String, context: MeetingContext?, engine: SummaryEngine)
        async throws -> MeetingSummary
    {
        guard text.count > engine.contextBudget else {
            return try await engine.summarize(text, context: context)
        }
        // An hour of conversation does not fit in a 7B model's window.
        // Condensing each part first loses far less than truncating, which is
        // the obvious alternative and silently discards the end of the meeting.
        guard let ollama = engine as? OllamaEngine else {
            // Engines without a condense pass get as much as they can hold.
            return try await engine.summarize(
                String(text.prefix(engine.contextBudget)), context: context)
        }
        var notes: [String] = []
        for chunk in chunks(of: text, size: engine.contextBudget) {
            notes.append(try await ollama.condense(chunk))
        }
        return try await engine.summarize(notes.joined(separator: "\n\n"), context: context)
    }

    /// Split on speaker-line boundaries so a turn is never cut in half.
    static func chunks(of text: String, size: Int) -> [String] {
        guard size > 0 else { return [text] }
        var chunks: [String] = []
        var current = ""
        for line in text.split(separator: "\n", omittingEmptySubsequences: false) {
            if current.count + line.count + 1 > size, !current.isEmpty {
                chunks.append(current)
                current = ""
            }
            current += line + "\n"
        }
        if !current.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            chunks.append(current)
        }
        return chunks
    }

    static func loadMeeting(in dir: URL) -> MeetingContext? {
        guard let data = try? Data(contentsOf: dir.appendingPathComponent("meeting.json"))
        else { return nil }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try? decoder.decode(MeetingContext.self, from: data)
    }
}
