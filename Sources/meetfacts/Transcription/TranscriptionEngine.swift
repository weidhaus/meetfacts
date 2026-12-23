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

    /// The same segment, `offset` seconds later on the clock.
    func shifted(by offset: TimeInterval) -> TranscriptSegment {
        TranscriptSegment(
            start: start + offset, end: end + offset, text: text,
            words: words.map { Word(text: $0.text, start: $0.start + offset, end: $0.end + offset) },
            timed: timed)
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
