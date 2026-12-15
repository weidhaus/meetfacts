import AVFoundation
import FluidAudio
import Foundation

/// Parakeet TDT 0.6B via FluidAudio's Core ML port — v3 (multilingual) by
/// default, v2 (English-only) via config. The models are loaded from
/// Meetfacts' own model folder, which only an install (`importModel`) fills
/// (see LocalModels.swift); this engine never fetches them, and a model that
/// is absent or damaged is an error for the person to act on. Transcription
/// runs entirely on-device at roughly 20 seconds per hour of audio on Apple
/// Silicon.
actor ParakeetEngine: TranscriptionEngine {
    enum EngineError: Error, CustomStringConvertible {
        case notPrepared
        case unreadableAudio(URL, Error?)

        var description: String {
            switch self {
            case .notPrepared: return "parakeet engine used before prepare()"
            case .unreadableAudio(let url, let e):
                return "unreadable or empty audio \(url.lastPathComponent)"
                    + (e.map { ": \($0)" } ?? "")
            }
        }
    }

    nonisolated let name = "parakeet"
    nonisolated let model: String

    private let version: AsrModelVersion
    private let store: LocalModelStore
    private var manager: AsrManager?
    private var models: AsrModels?

    /// Map a configured engine string to a Parakeet version; nil for unknown
    /// names (callers warn and fall back to the default).
    static func version(forConfigured engine: String) -> AsrModelVersion? {
        switch engine {
        case "parakeet": return .v3
        case "parakeet-v2": return .v2
        default: return nil
        }
    }

    /// Which imported model a Parakeet version is loaded from.
    static func localModel(for version: AsrModelVersion) -> LocalModel {
        version == .v2 ? .parakeetV2 : .parakeetV3
    }

    init(version: AsrModelVersion = .v3, store: LocalModelStore = .standard) {
        self.version = version
        self.store = store
        self.model = version == .v2
            ? "parakeet-tdt-0.6b-v2-coreml"
            : "parakeet-tdt-0.6b-v3-coreml"
    }

    func prepare() async throws {
        guard manager == nil else { return }
        // Refuse before FluidAudio is asked anything: its loaders treat a
        // missing or unloadable file as a reason to download, and the
        // receipt check is what keeps that question from coming up. Every
        // byte is hashed, because an altered vocabulary of the same length
        // loads perfectly well and writes a different transcript.
        let local = Self.localModel(for: version)
        try store.verify(local)
        ModelFetch.forbid()
        let models: AsrModels
        let manager = AsrManager()
        do {
            models = try await AsrModels.load(from: store.directory(for: local), version: version)
            try await manager.loadModels(models)
        } catch {
            throw LocalModelProblem.loadFailed(local, error.localizedDescription)
        }
        self.models = models
        self.manager = manager
    }

    func transcribe(_ audio: URL) async throws -> [TranscriptSegment] {
        guard let manager else { throw EngineError.notPrepared }
        try Self.probe(audio)

        var state = try TdtDecoderState(
            decoderLayers: (models?.version ?? version).decoderLayers
        )
        let result = try await manager.transcribe(audio, decoderState: &state)

        let words = buildWordTimings(from: result.tokenTimings ?? [])
        guard !words.isEmpty else {
            let text = result.text.trimmingCharacters(in: .whitespacesAndNewlines)
            return text.isEmpty
                ? []
                : [TranscriptSegment(start: 0, end: result.duration, text: text)]
        }
        return Self.segments(from: words)
    }

    /// Each word in 16 kHz mono `samples`, timed from their start: one pass
    /// of the live transcript (`WindowedLiveTranscriber`).
    func words(in samples: [Float]) async throws -> [TranscriptSegment] {
        guard let manager else { throw EngineError.notPrepared }
        var state = try TdtDecoderState(
            decoderLayers: (models?.version ?? version).decoderLayers
        )
        let result = try await manager.transcribe(samples, decoderState: &state)
        return buildWordTimings(from: result.tokenTimings ?? []).map {
            TranscriptSegment(start: $0.startTime, end: $0.endTime, text: $0.word)
        }
    }

    /// Throw `unreadableAudio` for a file FluidAudio would bring the daemon
    /// down on, before it is asked to read it. A track with no frames
    /// (recorder died before its first buffer) makes AVFoundation raise an
    /// ObjC exception deep inside the resampler, uncatchable from Swift; a
    /// header that says 0 Hz opens fine and then traps on `Int(length *
    /// 16000 / 0)`. A voice note is transcribed while it still sits in the
    /// Inbox, so either one crashed every launch after it too.
    static func probe(_ audio: URL) throws {
        let file: AVAudioFile
        do {
            file = try AVAudioFile(forReading: audio)
        } catch {
            throw EngineError.unreadableAudio(audio, error)
        }
        guard file.holdsAudio else { throw EngineError.unreadableAudio(audio, nil) }
    }

    func release() async {
        if let manager { await manager.cleanup() }
        manager = nil
    }

    /// Group word timings into readable segments: break on sentence-ending
    /// punctuation (parakeet emits punctuation), a silence gap, or a hard
    /// length cap so a run-on speaker still wraps.
    private static func segments(from words: [WordTiming]) -> [TranscriptSegment] {
        var out: [TranscriptSegment] = []
        var current: [WordTiming] = []

        func flush() {
            guard let first = current.first, let last = current.last else { return }
            out.append(TranscriptSegment(
                start: first.startTime,
                end: last.endTime,
                text: current.map(\.word).joined(separator: " "),
                words: current.map { TranscriptSegment.Word(text: $0.word, start: $0.startTime, end: $0.endTime) }
            ))
            current = []
        }

        for word in words {
            if let last = current.last, word.startTime - last.endTime > 1.0 {
                flush()
            }
            current.append(word)
            let endsSentence = word.word.hasSuffix(".")
                || word.word.hasSuffix("?")
                || word.word.hasSuffix("!")
            if endsSentence || current.count >= 60 {
                flush()
            }
        }
        flush()
        return out
    }
}
