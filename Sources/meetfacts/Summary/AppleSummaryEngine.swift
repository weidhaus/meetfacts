import Foundation

#if canImport(FoundationModels)
    import FoundationModels
#endif

/// Summarizes with Apple's on-device model.
///
/// Preferred when available: no download, no dependency, no network, and
/// nothing to install. It is gated behind Apple Intelligence being switched on,
/// though, which plenty of people will not have — so it reports precisely why
/// it cannot run rather than failing vaguely, and Meetfacts falls back to oMLX.
struct AppleSummaryEngine: SummaryEngine {
    var name: String { "Apple on-device model" }

    /// Apple's model has a smaller window than a 7B served by oMLX: about
    /// ten minutes of talk, so most meetings are condensed first (`Summarizer`).
    var contextBudget: Int { 8_000 }

    func availability() async -> SummaryAvailability {
        #if canImport(FoundationModels)
            switch SystemLanguageModel.default.availability {
            case .available:
                return .available
            case .unavailable(.appleIntelligenceNotEnabled):
                return .unavailable(
                    "Apple Intelligence is off — turn it on in System Settings › Apple Intelligence & Siri")
            case .unavailable(.deviceNotEligible):
                return .unavailable("This Mac doesn’t support Apple Intelligence")
            case .unavailable(.modelNotReady):
                return .unavailable("Apple’s model is still downloading — try again shortly")
            case .unavailable(let other):
                return .unavailable("Apple’s model isn’t available (\(other))")
            @unknown default:
                return .unavailable("Apple’s model isn’t available right now")
            }
        #else
            return .unavailable("This copy of Meetfacts was built without Apple’s model")
        #endif
    }

    func summarize(
        _ text: String, context: MeetingContext?, template: SummaryTemplate, notes: MeetingNotes?
    ) async throws -> MeetingSummary {
        #if canImport(FoundationModels)
            let session = LanguageModelSession()
            let reply = try await session.respond(
                to: SummaryPrompt.build(transcript: text, context: context, template: template, notes: notes))
            // Parsed the same way as oMLX's reply: one prompt, one parser,
            // so the two backends cannot drift apart in what they produce.
            var summary = try SummaryPrompt.parse(reply.content, template: template, notes: notes)
            summary.engine = name
            return summary
        #else
            throw SummaryError.unavailable("This copy of Meetfacts was built without Apple’s model.")
        #endif
    }

    /// A fresh session per part, so no part's notes count against the next
    /// one's window.
    func condense(_ text: String, notes: MeetingNotes?) async throws -> String {
        #if canImport(FoundationModels)
            try await LanguageModelSession().respond(to: SummaryPrompt.condense(chunk: text, notes: notes)).content
        #else
            throw SummaryError.unavailable("This copy of Meetfacts was built without Apple’s model.")
        #endif
    }
}
