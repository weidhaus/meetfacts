@preconcurrency import CoreML
import FluidAudio
import Foundation

/// Offline speaker diarization via FluidAudio. The models are loaded from
/// Meetfacts' own model folder, which only an install (`importModel`) fills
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
    ///
    /// A cosine similarity, the scale FluidAudio used when this was
    /// calibrated and the one `diarization_threshold` in the config is
    /// written in. FluidAudio now takes a distance (`cutDistance`).
    static let meetingThreshold: Double = 0.5

    /// FluidAudio's clustering threshold for a similarity on Meetfacts'
    /// scale. Since FluidAudio #801 the threshold is the Euclidean distance
    /// the dendrogram is cut at; a cosine similarity s between unit vectors
    /// is the distance sqrt(2 − 2s), the conversion FluidAudio did itself
    /// before. So 0.5 still cuts at 1.0, as it did when it was calibrated.
    static func cutDistance(_ similarity: Double) -> Double {
        (2 - 2 * min(max(similarity, -1), 1)).squareRoot()
    }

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
            config.clustering.threshold = Self.cutDistance(threshold)
            config.clustering.numSpeakers = numSpeakers
            // One speaker at a time, as FluidAudio gave before 0.18: a
            // transcript segment takes the voice it overlaps most
            // (`SpeakerLabeler`), and overlapping turns would let a second
            // voice's backchannel claim a stretch the first one is speaking.
            config.postProcessing.exclusiveSegments = true
            manager = OfflineDiarizerManager(config: config)
            // Not `prepareModels()`: when a load fails, that deletes the
            // model folder and downloads another. Loading the models here
            // and handing them over means the manager never has a reason to.
            try store.verify(.diarization)
            let psi = try store.pldaPsi()
            ModelFetch.forbid()
            do {
                manager.initialize(models: try await Self.load(from: store, psi: psi))
            } catch {
                throw LocalModelProblem.loadFailed(.diarization, error.localizedDescription)
            }
            self.manager = manager
        }

        // FluidAudio resamples the file as the engine's does, and falls over
        // the same way on no frames or a 0 Hz header (`ParakeetEngine.probe`).
        // The system track is diarized before it is transcribed, so the
        // engine's own check came too late for it.
        try ParakeetEngine.probe(audio)
        // What `process(audio)` does, but with the resampler it used before
        // 0.18. The new default took 2.6 s longer on a 36-minute track.
        let (source, seconds) = try AudioSourceFactory().makeDiskBackedSource(
            from: audio, targetSampleRate: OfflineDiarizerConfig.default.segmentation.sampleRate,
            resamplerQuality: .fast)
        defer { source.cleanup() }
        let result = try await manager.process(audioSource: source, audioLoadingSeconds: seconds)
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

    /// What `OfflineDiarizerModels.load(from:)` does, without FluidAudio's
    /// model cache. That cache searches beside the model folder for
    /// `plda-parameters.json` before it looks inside it, and since 0.18 it
    /// counts a pinned model as missing unless the folder holds its own
    /// revision marker, which an import never writes. The receipt check
    /// (`LocalModelStore.verify`) is what says these are the right files, so
    /// Core ML is handed the imported compiled models directly, and the
    /// parameters are the ones the store just read from the same folder.
    private static func load(from store: LocalModelStore, psi: [Double]) async throws -> OfflineDiarizerModels {
        typealias Names = ModelNames.OfflineDiarizer
        let folder = store.directory(for: .diarization)
        func model(_ name: String, on units: MLComputeUnits) async throws -> MLModel {
            let config = MLModelConfiguration()
            config.computeUnits = units
            config.allowLowPrecisionAccumulationOnGPU = true
            return try await MLModel.load(contentsOf: folder.appendingPathComponent(name), configuration: config)
        }
        let started = Date()
        let segmentation = try await model(Names.segmentationPath, on: .all)
        let embedding = try await model(Names.embeddingPath, on: .all)
        let rho = try await model(Names.pldaRhoPath, on: .all)
        // FBank on the CPU, as the library loads it.
        let filterbank = try await model(Names.fbankPath, on: .cpuOnly)
        return OfflineDiarizerModels(
            segmentationModel: segmentation, fbankModel: filterbank, embeddingModel: embedding,
            pldaRhoModel: rho, pldaPsi: psi, compilationDuration: Date().timeIntervalSince(started))
    }

    func release() {
        manager = nil
    }
}