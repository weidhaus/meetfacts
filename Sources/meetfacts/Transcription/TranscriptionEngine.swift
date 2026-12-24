import Foundation

/// One timed span of recognized speech from a single track, relative to that
/// track's own start.
struct TranscriptSegment: Sendable, Equatable {
    let start: TimeInterval
    let end: TimeInterval
    let text: String
    /// Each word's own timing, when the engine gives one (parakeet does, and
    /// oMLX does for the models that send timed tokens). Subtitles are cut on
    /// these (`WordTimings`), so a cue starts when its first word is said
    /// rather than at a guessed point.
    var words: [Word] = []
    /// Whether `start` and `end` say when this was said. False only for the
    /// one block an engine returns when it was given no timings at all (an
    /// older oMLX): a span that is the whole track places no voice in it.
    var timed = true

    struct Word: Sendable, Equatable {
        let text: String
        let start: TimeInterval
        let end: TimeInterval
    }

    /// Timed words grouped into readable segments: break on sentence-ending
    /// punctuation (parakeet emits punctuation), a silence gap, or a hard
    /// length cap so a run-on speaker still wraps. One rule for every engine
    /// that knows its words, so a transcript reads the same whichever ran.
    static func grouped(_ words: [Word]) -> [TranscriptSegment] {
        var out: [TranscriptSegment] = []
        var current: [Word] = []

        func flush() {
            guard let first = current.first, let last = current.last else { return }
            out.append(TranscriptSegment(
                start: first.start,
                end: last.end,
                text: current.map(\.text).joined(separator: " "),
                words: current
            ))
            current = []
        }

        for word in words {
            if let last = current.last, word.start - last.end > 1.0 {
                flush()
            }
            current.append(word)
            let endsSentence = word.text.hasSuffix(".")
                || word.text.hasSuffix("?")
                || word.text.hasSuffix("!")
            if endsSentence || current.count >= 60 {
                flush()
            }
        }
        flush()
        return out
    }
}

/// The speech engines that run on this Mac, by the name the config gives
/// them: the one place a configured name becomes a model and an engine.
/// "omlx" is a server, not one of these.
extension LocalModel {
    /// The speech model behind a configured engine name; nil for "omlx" and
    /// for names nobody knows, which callers warn about and run Parakeet v3 for.
    static func speech(forConfigured engine: String) -> LocalModel? {
        switch engine {
        case "parakeet": return .parakeetV3
        case "parakeet-v2": return .parakeetV2
        case "cohere-nano": return .cohereNano
        default: return nil
        }
    }

    /// The engine that transcribes with this speech model.
    func engine(store: LocalModelStore = .standard) -> TranscriptionEngine {
        switch self {
        case .parakeetV3, .parakeetV2: return ParakeetEngine(version: ParakeetEngine.version(for: self), store: store)
        case .cohereNano: return CohereEngine(store: store)
        case .diarization: preconditionFailure("the speaker models transcribe nothing")
        }
    }

    /// The model that writes the live transcript while a recording made with
    /// this one goes on, or nil for none. Parakeet re-reads the newest
    /// seconds about once a second, which Nano is too slow for, so Parakeet
    /// v3 does it beside Nano when it is installed; when it is not, there is
    /// no live transcript, and nothing to report: the final transcript is
    /// still Nano's. Pure, given `installed`.
    func live(installed: (LocalModel) -> Bool) -> LocalModel? {
        switch self {
        case .parakeetV3, .parakeetV2: return self
        case .cohereNano: return installed(.parakeetV3) ? .parakeetV3 : nil
        case .diarization: return nil
        }
    }
}

/// A speech-to-text engine meetfacts can run locally. Engines are prepared lazily
/// (model download + load) when the transcription queue has work and released
/// when it drains, so meetfacts never idles holding gigabytes of model weights.
protocol TranscriptionEngine: Sendable {
    /// Short engine identifier recorded as transcript.json provenance.
    var name: String { get }
    /// Concrete model identifier recorded as transcript.json provenance.
    var model: String { get }
    func prepare() async throws
    func transcribe(_ audio: URL) async throws -> [TranscriptSegment]
    func release() async
}
