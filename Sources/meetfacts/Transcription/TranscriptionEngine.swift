import Foundation

/// One timed span of recognized speech from a single track, relative to that
/// track's own start.
struct TranscriptSegment: Sendable, Equatable {
    let start: TimeInterval
    let end: TimeInterval
    let text: String
    /// Each word's own timing, when the engine gives one (parakeet does,
    /// oMLX does not). Subtitles are cut on these (`WordTimings`), so a cue
    /// starts when its first word is said rather than at a guessed point.
    var words: [Word] = []

    struct Word: Sendable, Equatable {
        let text: String
        let start: TimeInterval
        let end: TimeInterval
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
