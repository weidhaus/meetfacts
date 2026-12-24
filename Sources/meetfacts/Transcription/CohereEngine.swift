import FluidAudio
import Foundation

/// Cohere Transcribe 2.0 Nano via FluidAudio's Core ML port: 14 languages,
/// detected per window, so a meeting that moves between German and English
/// is written in both. Slower than Parakeet and more accurate. The models are
/// loaded from Meetfacts' own model folder, which only an install
/// (`importModel`) fills (see LocalModels.swift); nothing here fetches them.
actor CohereEngine: TranscriptionEngine {
    nonisolated let name = "cohere-nano"
    nonisolated let model = "cohere-transcribe-2.0-nano-coreml/f16"

    /// How much of a track is read at once: ten minutes, 38 MB of samples,
    /// however long the recording.
    static let section = 600 * CohereAsrConfig.sampleRate
    /// Where in a section's last seconds its end is looked for.
    static let search = 10 * CohereAsrConfig.sampleRate

    private let store: LocalModelStore
    private let pipeline = CoherePipeline()
    private var models: CoherePipeline.LoadedModels?

    init(store: LocalModelStore = .standard) {
        self.store = store
    }

    func prepare() async throws {
        guard models == nil else { return }
        try store.verify(.cohereNano)
        ModelFetch.forbid()
        let folder = store.directory(for: .cohereNano)
        do {
            // The decoder named, so a missing file is an error rather than
            // FluidAudio's quiet fallback to an older one.
            models = try await CoherePipeline.loadModels(
                encoderDir: folder, decoderDir: folder, vocabDir: folder,
                model: .transcribe2Nano, decoderVariant: .v5)
        } catch {
            throw LocalModelProblem.loadFailed(.cohereNano, error.localizedDescription)
        }
    }

    func transcribe(_ audio: URL) async throws -> [TranscriptSegment] {
        guard let models else { throw ParakeetEngine.EngineError.notPrepared }
        // The same files bring FluidAudio's resampler down here as there.
        try ParakeetEngine.probe(audio)
        // Mapped or converted to a file on disk, and read a section at a time.
        let (source, _) = try AudioSourceFactory().makeDiskBackedSource(
            from: audio, targetSampleRate: CohereAsrConfig.sampleRate)
        defer { source.cleanup() }
        let rate = Double(CohereAsrConfig.sampleRate)
        var segments: [TranscriptSegment] = []
        var start = 0
        while start < source.sampleCount {
            try Task.checkCancellation()
            var samples = [Float](repeating: 0, count: min(Self.section, source.sampleCount - start))
            try samples.withUnsafeMutableBufferPointer {
                try source.copySamples(into: $0.baseAddress!, offset: start, count: $0.count)
            }
            if start + samples.count < source.sampleCount {
                samples.removeSubrange(Self.quietCut(in: samples)...)
            }
            // Pause-aligned chunks of at most 20 s: a 35 s sliding window of
            // fast two-person speech can fill the decoder's 251 tokens before
            // it ends, and what is left of that window is dropped.
            let result = try await pipeline.transcribeLong(
                audio: samples, models: models, language: nil, transcriptMode: .verbatim,
                chunking: .pauseAligned())
            if result.cappedWindows > 0 {
                logError(Data((
                    "cohere-nano: \(result.cappedWindows) window(s) of \(audio.lastPathComponent) ran out of decode "
                        + "budget and lost their last words\n").utf8))
            }
            if let trouble = result.alignmentError {
                logError(Data((
                    "cohere-nano: word timings in \(audio.lastPathComponent): \(trouble) "
                        + "The words it could not time are kept, timed between their neighbours.\n").utf8))
            }
            segments += Self.segments(
                result.wordTimings ?? [], text: result.text,
                from: Double(start) / rate, to: Double(start + samples.count) / rate)
            start += samples.count
        }
        return segments
    }

    /// One section's words, timed on the track's clock, grouped as every
    /// engine's are. Pure.
    static func segments(
        _ timings: [WordTiming], text: String, from start: TimeInterval, to end: TimeInterval
    ) -> [TranscriptSegment] {
        TranscriptSegment.grouped(words(timings, text: text, from: start, to: end))
    }

    /// Every word of `text`, once and in order, with its time. The text is
    /// the transcript; the timings only place it. FluidAudio leaves out the
    /// words its aligner could not time (punctuation, a window it gave up
    /// on), so each timed word is found in the text after the one before it,
    /// and the untimed words between are spread evenly over the gap between
    /// their timed neighbours, or the section's edges. A timing whose word is
    /// not found places nothing, and its word is timed as an untimed one.
    static func words(
        _ timings: [WordTiming], text: String, from start: TimeInterval, to end: TimeInterval
    ) -> [TranscriptSegment.Word] {
        let chars = Array(text)
        var out: [TranscriptSegment.Word] = []
        var cursor = 0
        var after = start
        func untimed(upTo index: Int, until: TimeInterval) {
            let pieces = String(chars[cursor..<index]).split(whereSeparator: \.isWhitespace)
            let step = (max(until, after) - after) / Double(max(pieces.count, 1))
            for (i, piece) in pieces.enumerated() {
                out.append(.init(text: String(piece), start: after + step * Double(i), end: after + step * Double(i + 1)))
            }
        }
        for timing in timings {
            guard let found = find(Array(timing.word.trimmingCharacters(in: .whitespaces)), in: chars, from: cursor)
            else { continue }
            untimed(upTo: found.lowerBound, until: start + timing.startTime)
            out.append(.init(text: String(chars[found]), start: start + timing.startTime, end: start + timing.endTime))
            cursor = found.upperBound
            after = start + timing.endTime
        }
        untimed(upTo: chars.count, until: end)
        return out
    }

    /// Where `word` is next in `chars` from `cursor`, widened over the
    /// punctuation the text has around it, so it is never found inside
    /// another word. Japanese and Chinese are timed per piece and written
    /// without spaces, so beside those scripts any place is a word's edge.
    private static func find(_ word: [Character], in chars: [Character], from cursor: Int) -> Range<Int>? {
        guard !word.isEmpty, chars.count - cursor >= word.count else { return nil }
        func spaceless(_ char: Character) -> Bool {
            char.unicodeScalars.first.map {
                $0.properties.isIdeographic || (0x3040...0x30FF).contains($0.value) || (0xFF66...0xFF9F).contains($0.value)
            } ?? false
        }
        func edge(_ index: Int) -> Bool {
            index == 0 || index == chars.count
                || [chars[index - 1], chars[index]].contains { $0.isWhitespace || spaceless($0) }
        }
        func mark(_ char: Character) -> Bool { char.isPunctuation || char.isSymbol }
        for at in cursor...(chars.count - word.count) where chars[at..<(at + word.count)].elementsEqual(word) {
            var low = at, high = at + word.count
            while low > cursor, mark(chars[low - 1]) { low -= 1 }
            while high < chars.count, mark(chars[high]) { high += 1 }
            if edge(low) && edge(high) { return low..<high }
        }
        return nil
    }

    /// Where a section that the track goes on after should end: in the middle
    /// of the quietest 100 ms of its last `search` samples, so the cut falls
    /// between words, as FluidAudio cuts its own pause-aligned chunks. Pure.
    static func quietCut(in samples: [Float], search: Int = CohereEngine.search) -> Int {
        let window = CohereAsrConfig.sampleRate / 10
        guard samples.count >= window else { return samples.count }
        var best = samples.count - window
        var quietest = Float.infinity
        var at = max(0, samples.count - search)
        while at + window <= samples.count {
            let energy = samples[at..<(at + window)].reduce(0) { $0 + $1 * $1 }
            if energy < quietest {
                quietest = energy
                best = at
            }
            at += window
        }
        return best + window / 2
    }

    func release() async {
        models = nil
    }
}
