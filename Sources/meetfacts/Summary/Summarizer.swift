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
    static func plan() async -> String { plan(for: await resolveEngine()) }

    /// `plan()` for an engine already resolved. An oMLX server elsewhere is
    /// named as the place the transcript goes, never as "this Mac".
    static func plan(for resolution: Resolution) -> String {
        switch resolution {
        case .engine(let engine, let skipped):
            let head = (engine as? OMLXEngine)?.ranOn.map {
                "\(engine.name) on \($0) will write it — the transcript is sent there."
            } ?? "\(engine.name) will write it — on this Mac, offline."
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
    ///
    /// Every way in — the automatic one after a transcript, the window's
    /// button, the command line — comes through here, so here is where the
    /// outcome is kept for the window (`SummaryFailure`): why it failed, in
    /// its words, or nothing once a summary lands.
    @discardableResult
    ///
    /// `template` is a template's id, chosen for this run (the window's menu,
    /// `--template`); nil lets the session's own choice and the rules decide
    /// (`SummaryTemplate.resolve`).
    ///
    /// `automatic`: written on its own after the transcript, which is Pro;
    /// one asked for by hand is free (`allowed`).
    static func summarize(
        session dir: URL, template: String? = nil, automatic: Bool = false,
        onProgress: (@Sendable (Stage) -> Void)? = nil
    ) async throws -> MeetingSummary {
        let summary = try await keepingOutcome(in: dir) {
            try await write(session: dir, template: template, automatic: automatic, onProgress: onProgress)
        }
        // Notes already exported to a folder take the new summary in.
        await Exports.refreshFolders(dir)
        return summary
    }

    /// Run `work`, keeping why it failed beside the session in the window's
    /// words (`SessionStore.summaryFailure`), or clearing that once it worked.
    static func keepingOutcome(
        in dir: URL, _ work: () async throws -> MeetingSummary
    ) async throws -> MeetingSummary {
        do {
            let summary = try await work()
            SummaryFailure.clear(in: dir)
            return summary
        } catch {
            SummaryFailure.save(SessionStore.summaryFailure(error), in: dir)
            throw error
        }
    }

    /// Whether a summary may be written: by hand always, as meetfacts.com
    /// promises; on its own after every recording only with Pro. Pure.
    static func allowed(automatic: Bool, allowsPro: Bool) -> Bool {
        !automatic || allowsPro
    }

    private static func write(
        session dir: URL, template chosen: String?, automatic: Bool, onProgress: (@Sendable (Stage) -> Void)?
    ) async throws -> MeetingSummary {
        guard allowed(automatic: automatic, allowsPro: LicenceStore.allowsPro) else { throw SummaryError.needsPro }
        onProgress?(.starting)
        let transcript = try Transcript.read(from: dir)

        let engine: SummaryEngine
        switch await resolveEngine() {
        case .engine(let resolved, _): engine = resolved
        case .none(let skipped): throw SummaryError.unavailable(noEngine(skipped))
        }

        let meeting = loadMeeting(in: dir)
        let template = SummaryTemplate.resolve(session: dir, chosen: chosen).template
        let notes = MeetingNotes.load(in: dir)
        var summary = try await summarize(
            transcript, context: meeting, engine: engine, template: template,
            notes: notes.isEmpty ? nil : notes, onProgress: onProgress)
        summary.template = template.id
        summary.templateName = template.name
        // Re-summarizing must not lose what was already ticked off, nor strand
        // the reminders those ticks were linked to.
        if let old = SessionStore.summary(in: dir) {
            summary = summary.carryingProgress(from: old)
        }
        // Before the write, so summary.md is headed with the name the session
        // is about to have rather than the date it is about to stop being.
        nameIfUnnamed(dir, from: summary)
        // Names the summary and the invite agree on, given to the voices now
        // when that is switched on, and the owners with them.
        summary = SpeakerSuggestions.applyAutomatic(in: dir, summary: summary) ?? summary
        let pushed = pushToReminders(summary, dir: dir) ?? summary
        try pushed.write(to: dir, title: SessionStore.summaryTitle(in: dir), notes: notes)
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
            logError(Data(
                "could not add reminders for \(dir.lastPathComponent): \(error)\n".utf8))
            return nil
        }
    }

    /// How many condensing passes are tried before the notes are cut to fit.
    /// Each shrinks the text several times over; two fit a long afternoon
    /// even into Apple's small window.
    static let condenseRounds = 4

    /// Text for the model, and how far into the meeting it reaches, in seconds.
    struct Piece: Equatable {
        var text: String
        var reach: Int
    }

    /// Summarize a transcript, condensing it first — again and again, for
    /// every engine — while it cannot fit in one request.
    ///
    /// An hour of conversation fits neither a 7B model's window nor Apple's,
    /// which holds roughly the first ten minutes. Condensing each part loses
    /// far less than truncating, which silently drops the rest of the meeting
    /// under a page that looks complete. Only if the notes still do not fit
    /// after `condenseRounds`, or condensing stops shrinking them, are they
    /// cut between parts, and the summary then says how much of the meeting
    /// they reach (`coverage`).
    static func summarize(
        _ transcript: Transcript, context: MeetingContext?, engine: SummaryEngine,
        template: SummaryTemplate = .general, notes: MeetingNotes? = nil,
        onProgress: (@Sendable (Stage) -> Void)? = nil
    ) async throws -> MeetingSummary {
        let budget = engine.contextBudget
        var pieces = turns(of: transcript)
        for _ in 0..<condenseRounds where joined(pieces).count > budget {
            let parts = groups(pieces, size: budget)
            var condensed: [Piece] = []
            var from = 0
            for (index, part) in parts.enumerated() {
                onProgress?(.condensing(part: index + 1, of: parts.count))
                let to = part.last?.reach ?? from
                // Only the notes typed while this part was said: each part
                // is condensed on its own, and a note about minute 40 means
                // nothing to the part that ends at minute 10.
                let during = notes?.during(from: from, to: to)
                from = to
                // Notes cut off at the reply limit throw (`OMLXEngine.reply`),
                // and the summary fails saying the model ran out of room:
                // never a summary of the part's start, counted as all of it.
                condensed.append(Piece(
                    text: try await engine.condense(joined(part), notes: during?.isEmpty == false ? during : nil),
                    reach: part.last?.reach ?? 0))
            }
            guard joined(condensed).count < joined(pieces).count else { break }
            pieces = condensed
        }
        onProgress?(.writing)
        var used = -1
        var kept = pieces.prefix { used += $0.text.count + 1; return used <= budget }
        // ponytail: one part bigger than the whole window is cut mid-part and
        // counted whole; a part that size means condensing failed outright.
        if kept.isEmpty, let first = pieces.first {
            kept = [Piece(text: String(first.text.prefix(budget)), reach: first.reach)]
        }
        var summary = try await engine.summarize(
            joined(Array(kept)), context: context, template: template, notes: notes)
        if kept.count < pieces.count {
            summary.coverage = .init(coveredSeconds: kept.last?.reach ?? 0, totalSeconds: pieces.last?.reach ?? 0)
        }
        return summary
    }

    /// Each turn as the model reads it — `Transcript.rendered`'s line for it —
    /// with how far into the meeting the transcript has reached by then.
    static func turns(of transcript: Transcript) -> [Piece] {
        var reach = 0
        return transcript.segments.map { segment in
            reach = max(reach, segment.end_ms / 1000)
            let alone = Transcript(engine: "", model: "", created_at: "", segments: [segment])
            let line = alone.rendered(title: "").split(separator: "\n").last.map(String.init) ?? segment.text
            return Piece(text: line, reach: reach)
        }
    }

    static func joined(_ pieces: [Piece]) -> String { pieces.map(\.text).joined(separator: "\n") }

    /// Consecutive pieces, as many as fit in `size` characters each, so a
    /// turn — or a part's notes — is never cut in half.
    static func groups(_ pieces: [Piece], size: Int) -> [[Piece]] {
        var out: [[Piece]] = [], current: [Piece] = [], used = 0
        for piece in pieces {
            if used + piece.text.count + 1 > size, !current.isEmpty {
                out.append(current)
                current = []
                used = 0
            }
            current.append(piece)
            used += piece.text.count + 1
        }
        if !current.isEmpty { out.append(current) }
        return out
    }

    /// Split on speaker-line boundaries so a turn is never cut in half.
    static func chunks(of text: String, size: Int) -> [String] {
        guard size > 0 else { return [text] }
        let lines = text.split(separator: "\n", omittingEmptySubsequences: false).map { Piece(text: String($0), reach: 0) }
        var out = groups(lines, size: size).map { $0.map { $0.text + "\n" }.joined() }
        if out.last?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == true { out.removeLast() }
        return out
    }

    static func loadMeeting(in dir: URL) -> MeetingContext? {
        guard let data = try? Data(contentsOf: dir.appendingPathComponent("meeting.json"))
        else { return nil }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try? decoder.decode(MeetingContext.self, from: data)
    }
}
