import Foundation

#if canImport(FoundationModels)
    import FoundationModels
#endif

/// Summarizes with Apple's on-device model.
///
/// Preferred when available: no download, no dependency, no network, and
/// nothing to install. It is gated behind Apple Intelligence being switched on,
/// though, which plenty of people will not have — so it reports precisely why
/// it cannot run rather than failing vaguely, and quill falls back to Ollama.
@available(macOS 26.0, *)
struct AppleSummaryEngine: SummaryEngine {
    var name: String { "Apple on-device model" }

    /// Apple's model has a smaller window than a 7B served by Ollama.
    var contextBudget: Int { 8_000 }

    func availability() async -> SummaryAvailability {
        #if canImport(FoundationModels)
            switch SystemLanguageModel.default.availability {
            case .available:
                return .available
            case .unavailable(.appleIntelligenceNotEnabled):
                return .unavailable(
                    "Apple Intelligence is off — System Settings → Apple Intelligence & Siri")
            case .unavailable(.deviceNotEligible):
                return .unavailable("this Mac does not support Apple Intelligence")
            case .unavailable(.modelNotReady):
                return .unavailable("the model is still downloading — try again shortly")
            case .unavailable(let other):
                return .unavailable("unavailable (\(other))")
            @unknown default:
                return .unavailable("unavailable for an unknown reason")
            }
        #else
            return .unavailable("built without FoundationModels")
        #endif
    }

    func summarize(_ text: String, context: MeetingContext?) async throws -> MeetingSummary {
        #if canImport(FoundationModels)
            let session = LanguageModelSession()
            let reply = try await session.respond(
                to: SummaryPrompt.build(transcript: text, context: context))
            // Parsed the same way as Ollama's reply: one prompt, one parser,
            // so the two backends cannot drift apart in what they produce.
            var summary = try SummaryPrompt.parse(reply.content)
            summary.engine = name
            return summary
        #else
            throw SummaryError.unavailable("built without FoundationModels")
        #endif
    }
}
