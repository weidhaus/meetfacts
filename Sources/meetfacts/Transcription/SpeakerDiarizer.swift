import FluidAudio
import Foundation

/// Offline speaker diarization via FluidAudio. The models are loaded from
/// Meetfacts' own model folder, which only `meetfacts models import` fills
/// (see LocalModels.swift); nothing here fetches them. Returned turns carry
/// per-speaker embeddings, which SpeakerRegistry matches against named voice
/// profiles saved from earlier meetings.
///
/// @unchecked Sendable: only the coordinator's serial drain loop touches the
/// manager, one diarize at a time (same contract as MicRecorder).
final class SpeakerDiarizer: @unchecked Sendable {
    struct SpeakerTurn: Sendable {
        let speakerId: String
        let start: TimeInterval
        let end: TimeInterval
    }

    struct Result: Sendable {
        let turns: [SpeakerTurn]
        /// Diarizer cluster id -> representative voice embedding.
        let embeddings: [String: [Float]]
    }

    /// Meeting audio flattens voice differences (one codec, aggressive AGC),
    /// so the library's clean-audio default of 0.6 merges distinct remote
    /// voices. Calibrated against real recordings: a 3-person meeting must
    /// split into two remote voices while a solo AMA stays one speaker.
    static let meetingThreshold: Double = 0.5

    private let threshold: Double
    /// Exact speaker count when the user knows it (`speakers redo`); nil
    /// lets the clusterer estimate.
    private let numSpeakers: Int?
    private let store: LocalModelStore
    private var manager: OfflineDiarizerManager?

    init(
        threshold: Double = SpeakerDiarizer.meetingThreshold,
        numSpeakers: Int? = nil,
        store: LocalModelStore = .standard
    ) {
        self.threshold = threshold
        self.numSpeakers = numSpeakers
        self.store = store
    }

    func diarize(_ audio: URL) async throws -> Result {
        let manager: OfflineDiarizerManager
        if let existing = self.manager {
            manager = existing
        } else {
            var config = OfflineDiarizerConfig.default
            config.clustering.threshold = threshold
            config.clustering.numSpeakers = numSpeakers
            manager = OfflineDiarizerManager(config: config)
            // Not `prepareModels()`: when a load fails, that deletes the
            // model folder and downloads another. Loading the models here
            // and handing them over means the manager never has a reason to.
            try store.ready(.diarization)
            ModelFetch.forbid()
            do {
                let models = try await OfflineDiarizerModels.load(from: store.root)
                manager.initialize(models: models)
            } catch {
                throw LocalModelProblem.loadFailed(.diarization, error.localizedDescription)
            }
            self.manager = manager
        }

        let result = try await manager.process(audio)
        let turns = result.segments.map {
            SpeakerTurn(
                speakerId: $0.speakerId,
                start: TimeInterval($0.startTimeSeconds),
                end: TimeInterval($0.endTimeSeconds)
            )
        }

        var embeddings = result.speakerDatabase ?? [:]
        if embeddings.isEmpty {
            // Fall back to averaging segment embeddings per cluster.
            var sums: [String: (acc: [Float], n: Int)] = [:]
            for seg in result.segments where !seg.embedding.isEmpty {
                var entry = sums[seg.speakerId]
                    ?? (Array(repeating: 0, count: seg.embedding.count), 0)
                for i in 0..<min(entry.acc.count, seg.embedding.count) {
                    entry.acc[i] += seg.embedding[i]
                }
                entry.n += 1
                sums[seg.speakerId] = entry
            }
            embeddings = sums.mapValues { entry in entry.acc.map { $0 / Float(entry.n) } }
        }
        return Result(turns: turns, embeddings: embeddings)
    }

    func release() {
        manager = nil
    }
}