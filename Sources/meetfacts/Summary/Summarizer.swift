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
    /// The choice that pins Apple's engine rather than merely preferring it.
    ///
    /// Not a model name — Apple's model has none, and a sentinel is honest
    /// about that. Without it there was no way to say "always this one" once
    /// oMLX was running: Automatic prefers Apple but falls through, and every
    /// other choice puts oMLX first.
    static let appleChoice = "apple"

    /// Takes the choice rather than reading it, so the rule can be tested
    /// without a config file.
    static func engines(choice: String? = Config.summaryModelChoice()) -> [SummaryEngine] {
        // Pinned means pinned: no fallback. If Apple Intelligence is off, the
        // reason says so rather than a different model quietly answering.
        if choice == appleChoice { return [AppleSummaryEngine()] }
        let omlx = OMLXEngine(model: choice ?? "")
        return choice == nil ? [AppleSummaryEngine(), omlx] : [omlx, AppleSummaryEngine()]
    }

    /// Where a summary has got to.
    ///
    /// A local model on an hour of transcript is minutes, not seconds, and
    /// with an old summary still on screen there was nothing at all to say it
    /// was working — which is how someone presses the button a second time and
    /// starts it over.
    ///
    /// The condensing stage is the honest one: it is the only part whose
    /// length is known in advance, because the chunks are counted before the
    /// first request goes out.
    enum Stage: Equatable, Sendable {
        case starting
        case condensing(part: Int, of: Int)
        case writing

        var label: String {
            switch self {
            case .starting: return "Reading the transcript…"
            case .condensing(let part, let total):
                return "Condensing part \(part) of \(total)…"
            case .writing: return "Writing the summary…"
            }
        }
    }

    enum Resolution {
        /// The engine that will run, and why anything preferred to it was
        /// passed over. A silent fallback is indistinguishable from the
        /// choice being honoured — which is how someone ends up believing a
        /// model they never downloaded is writing their summaries.
        case engine(SummaryEngine, skipped: [Skip])
        /// Every engine's reason, so the user is told what to fix rather than
        /// just that nothing worked.
        case none(skipped: [Skip])
    }

    /// An engine that was passed over, and why.
    ///
    /// The two are kept apart because the window shows only the reason — the
    /// engine that did run is already named in the line above it — while
    /// "no engine can run" has no such line and names both (`noEngine`).
    struct Skip: Sendable, Equatable {
        let engine: String
        let reason: String
    }

    /// The first engine that can actually run, or every reason none could.
    static func resolveEngine() async -> Resolution {
        var skipped: [Skip] = []
        for engine in engines() {
            switch await engine.availability() {
            case .available: return .engine(engine, skipped: skipped)
            case .unavailable(let why):
                skipped.append(Skip(engine: engine.name, reason: why))
            }
        }
        return .none(skipped: skipped)
    }

    /// Why no engine can write a summary, and where to fix it, in sentences:
    /// what the window shows above the button and what a failed run says.
    static func noEngine(_ skipped: [Skip]) -> String {
        (["No model can write a summary on this Mac right now."]
            + skipped.map { "\($0.engine): \($0.reason)." }
            + ["You can choose a model under Settings › Summaries."]).joined(separator: "\n")
    }

    /// What the window says above an unsummarized session: which engine will
    /// write it, and what it is standing in for.
    ///
    /// Worded so that naming a model cannot be read as naming a service. A
    /// line like "Qwen 27B is not downloaded" next to a Generate button
    /// invites the reading that pressing it will reach out to something —
    /// which is the one thing this app never does.
    static func plan() async -> String {
        switch await resolveEngine() {
        case .engine(let engine, let skipped):
            let head = "\(engine.name) will write it — on this Mac, offline."
            // Only the first: a second skip means nothing could run, which is
            // the other branch entirely.
            guard let first = skipped.first else { return head }
            return head + "\n" + first.reason + "."
        case .none(let skipped):
            return noEngine(skipped)
        }
    }

    /// Why a preferred engine was passed over, if one was. Shown beside a
    /// finished summary, where "why does this say Apple?" is the question.
    static func skippedEngines() async -> [String] {
        if case .engine(_, let skipped) = await resolveEngine() {
            return skipped.map(\.reason)
        }
        return []
    }

    /// Summarize a finished session in place, writing summary.md and
    /// summary.json beside the transcript.
    @discardableResult
    static func summarize(
        session dir: URL, onProgress: (@Sendable (Stage) -> Void)? = nil
    ) async throws -> MeetingSummary {
        // Pro, however it was asked for. Summarizing is the whole of what
        // Meetfacts adds on top of a recorder, so gating only the automatic half
        // would have been a gate anyone could walk around by pressing a
        // button. Recording, transcripts, speakers and search stay free.
        guard LicenceStore.allowsPro else { throw SummaryError.needsPro }
        onProgress?(.starting)
        let transcript = try Transcript.read(from: dir)

        let engine: SummaryEngine
        switch await resolveEngine() {
        case .engine(let resolved, _): engine = resolved
        case .none(let skipped): throw SummaryError.unavailable(noEngine(skipped))
        }

        let meeting = loadMeeting(in: dir)
        var summary = try await summarize(
            transcript, title: dir.lastPathComponent, context: meeting, engine: engine, onProgress: onProgress)
        // Re-summarizing must not lose what was already ticked off, nor strand
        // the reminders those ticks were linked to.
        if let old = SessionStore.summary(in: dir) {
            summary = summary.carryingProgress(from: old)
        }
        // Before the write, so summary.md is headed with the name the session
        // is about to have rather than the date it is about to stop being.
        nameIfUnnamed(dir, from: summary)
        let pushed = pushToReminders(summary, dir: dir) ?? summary
        try pushed.write(to: dir, title: SessionStore.summaryTitle(in: dir))
        return pushed
    }

    /// Give an unnamed session the name the model suggested.
    ///
    /// Only where there is nothing better. A calendar title, or a name someone
    /// typed, always wins: a model's guess is a good label for "Sep 11, 2026
    /// at 14:03" and a poor replacement for anything a person chose. Never
    /// from a summary of part of the meeting: that names its first minutes.
    static func nameIfUnnamed(_ dir: URL, from summary: MeetingSummary) {
        guard summary.coverage == nil, ProFeature.autoName.isActive(),
            let suggested = summary.title
        else { return }
        let session = SessionStore.load(dir: dir)
        guard session.name == nil, session.meetingName == nil else { return }
        try? SessionStore.rename(session, to: suggested)
    }

    /// Put the action items in Reminders, if that was asked for.
    ///
    /// Returns the summary carrying the reminder ids, so the write that
    /// follows records them — without that a re-summarized session would push
    /// the same tasks again and fill somebody's list twice.
    ///
    /// Best-effort: a meeting's transcript and summary must not be lost
    /// because a reminders list was renamed.
    static func pushToReminders(_ summary: MeetingSummary, dir: URL) -> MeetingSummary? {
        guard Config.remindersEnabled(), LicenceStore.allowsPro else { return nil }
        do {
            return try RemindersExport.push(
                summary, session: SessionStore.load(dir: dir),
                listName: Config.remindersList())
        } catch {
            FileHandle.standardError.write(Data(
                "could not add reminders for \(dir.lastPathComponent): \(error)\n".utf8))
            return nil
        }
    }

    /// How many condensing passes are tried before falling back to the
    /// transcript's opening. Each shrinks the text several times over; two
    /// fit a long afternoon even into Apple's small window.
    static let condenseRounds = 4

    /// Summarize a transcript, condensing it first — again and again, for
    /// every engine — while it cannot fit in one request.
    ///
    /// An hour of conversation fits neither a 7B model's window nor Apple's,
    /// which holds roughly the first ten minutes. Condensing each part loses
    /// far less than truncating, which silently drops the rest of the meeting
    /// under a page that looks complete. Only if condensing stops shrinking
    /// the text is the start read verbatim, and the summary then says how
    /// much of the meeting that was (`coverage`).
    static func summarize(
        _ transcript: Transcript, title: String, context: MeetingContext?, engine: SummaryEngine,
        onProgress: (@Sendable (Stage) -> Void)? = nil
    ) async throws -> MeetingSummary {
        let budget = engine.contextBudget
        var text = transcript.rendered(title: title)
        for _ in 0..<condenseRounds where text.count > budget {
            let parts = chunks(of: text, size: budget)
            var notes: [String] = []
            for (index, chunk) in parts.enumerated() {
                onProgress?(.condensing(part: index + 1, of: parts.count))
                notes.append(try await engine.condense(chunk))
            }
            let condensed = notes.joined(separator: "\n\n")
            guard condensed.count < text.count else { break }
            text = condensed
        }
        onProgress?(.writing)
        guard text.count > budget else { return try await engine.summarize(text, context: context) }
        let head = head(of: transcript, title: title, fitting: budget)
        var summary = try await engine.summarize(head.text, context: context)
        summary.coverage = head.coverage
        return summary
    }

    /// The opening of the transcript that fits in `budget` characters, cut
    /// between turns, and how much of the meeting it covers.
    static func head(of transcript: Transcript, title: String, fitting budget: Int)
        -> (text: String, coverage: MeetingSummary.Coverage)
    {
        // The most segments whose rendering fits: a binary search, rendering
        // a few prefixes rather than every one.
        var part = transcript
        var low = 0, high = transcript.segments.count
        while low < high {
            let mid = (low + high + 1) / 2
            part.segments = Array(transcript.segments.prefix(mid))
            if part.rendered(title: title).count <= budget { low = mid } else { high = mid - 1 }
        }
        part.segments = Array(transcript.segments.prefix(low))
        let end = { (segments: [Transcript.Segment]) in (segments.map(\.end_ms).max() ?? 0) / 1000 }
        return (part.rendered(title: title),
                .init(coveredSeconds: end(part.segments), totalSeconds: end(transcript.segments)))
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
