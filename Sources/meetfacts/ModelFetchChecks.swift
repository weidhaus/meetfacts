import FluidAudio
import Foundation

/// `selftest` checks that nothing asks the network for a model (WEI-410).
///
/// Reading the code says Meetfacts no longer calls a FluidAudio downloader.
/// It cannot say what FluidAudio does once it is handed a folder it dislikes,
/// because that is FluidAudio's behaviour: at the pinned 0.18.8 every loader
/// downloads what is missing, and deletes and re-downloads what will not
/// load. So this points FluidAudio's registry at a throwaway listener on
/// loopback, drives each way a load can go wrong, and requires the listener
/// to have heard nothing — then turns the switch off once, as a control, to
/// show the listener does hear the old call when it is allowed to make it.
enum ModelFetchChecks {
    private static func failure(_ operation: @escaping @Sendable () async throws -> Void) -> Error? {
        do {
            try runBlocking(operation)
            return nil
        } catch {
            return error
        }
    }

    /// "Would not load" because Core ML was handed the files and refused
    /// them — not because FluidAudio looked in a folder of another name and
    /// found nothing, which is the same error from further away and is what
    /// this check passed on before the folder names were fixed.
    private static func loadFailed(_ error: Error?, _ model: LocalModel) -> Bool {
        guard case .loadFailed(let which, let why)? = error as? LocalModelProblem else { return false }
        return which == model && !why.contains("models missing") && !why.contains("Model file not found")
    }

    private static func changed(_ error: Error?, _ model: LocalModel, _ path: String) -> Bool {
        (error as? LocalModelProblem) == .changedSinceImport(model, [path])
    }

    static func noFetch(_ c: Checks) {
        print("\nModelFetch — nothing asks the network for a model")
        guard let spy = LoopbackHTTP.start(answering: LoopbackHTTP.Reply(status: 404)) else {
            c.expect(false, true, "a loopback listener could be opened")
            return
        }
        defer { spy.stop() }
        let fm = FileManager.default
        let tmp = fm.temporaryDirectory.appendingPathComponent("meetfacts-fetch-\(UUID().uuidString)")
        try? fm.createDirectory(at: tmp, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: tmp) }

        // From here every URL FluidAudio builds names the listener, so a
        // fetch that got past the switch would be heard instead of reaching
        // Hugging Face. Checked rather than assumed, because the control at
        // the end is only safe if it is true.
        let before = ModelRegistry.baseURL
        ModelRegistry.baseURL = spy.base
        defer { ModelRegistry.baseURL = before }
        let listing = try? ModelRegistry.apiModels(LocalModel.parakeetV3.repository, "tree/main")
        let file = try? ModelRegistry.resolveModel(LocalModel.parakeetV3.repository, "parakeet_vocab.json")
        let aimed = [listing, file].allSatisfy { $0?.host == "127.0.0.1" && $0?.port == Int(spy.port) }
        c.expect(aimed, true, "FluidAudio's registry is aimed at the loopback listener for this check")
        guard aimed else { return }
        c.expect(ModelFetch.isForbidden, true, "model fetches are forbidden from the moment the process starts")
        // A model stored under any other name is "missing" to FluidAudio,
        // however intact its receipt says it is.
        let named: [(LocalModel, Repo)] = [
            (.parakeetV3, .parakeetV3), (.parakeetV2, .parakeetV2), (.diarization, .diarizer)
        ]
        c.expect(named.allSatisfy { $0.folder == $1.folderName && $0.repository == $1.rawValue }, true,
                 "each model is stored under the folder name FluidAudio loads from")

        cold(c, spy: spy, tmp: tmp)
        unloadable(c, spy: spy, tmp: tmp)
        altered(c, spy: spy, tmp: tmp)
        oldCalls(c, spy: spy, tmp: tmp)
    }

    /// First run: nothing imported.
    private static func cold(_ c: Checks, spy: LoopbackHTTP, tmp: URL) {
        let store = LocalModelStore(root: tmp.appendingPathComponent("cold"))
        let clip = tmp.appendingPathComponent("no-such-clip.caf")
        let v3 = failure { try await ParakeetEngine(version: .v3, store: store).prepare() }
        c.expect(v3 as? LocalModelProblem, .notInstalled(.parakeetV3),
                 "cold store: the v3 engine refuses with 'not installed'")
        let v2 = failure { try await ParakeetEngine(version: .v2, store: store).prepare() }
        c.expect(v2 as? LocalModelProblem, .notInstalled(.parakeetV2),
                 "cold store: the v2 engine refuses with 'not installed'")
        let nano = failure { try await CohereEngine(store: store).prepare() }
        c.expect(nano as? LocalModelProblem, .notInstalled(.cohereNano),
                 "cold store: the Cohere engine refuses with 'not installed'")
        let speakers = failure { _ = try await SpeakerDiarizer(store: store).diarize(clip) }
        c.expect(speakers as? LocalModelProblem, .notInstalled(.diarization),
                 "cold store: the diarizer refuses with 'not installed'")
        // Asked twice, because a retry is what a second meeting is.
        let again = failure { try await ParakeetEngine(version: .v3, store: store).prepare() }
        c.expect(again as? LocalModelProblem, .notInstalled(.parakeetV3), "cold store: a retry refuses the same way")
        c.expect(spy.taken().count, 0, "cold store: none of them asked the network for anything")
        c.expect(FileManager.default.fileExists(atPath: store.root.path), false,
                 "cold store: and nothing was created where the models would go")
    }

    /// Imported, intact by its receipt, and not a model Core ML can load —
    /// the case FluidAudio answers by deleting the folder and downloading.
    private static func unloadable(_ c: Checks, spy: LoopbackHTTP, tmp: URL) {
        let store = LocalModelStore(root: tmp.appendingPathComponent("unloadable"))
        for model in LocalModel.allCases {
            let folder = LocalModelChecks.synthetic(model, in: tmp)
            _ = try? store.importModel(from: folder, allowUnpinned: true)
        }
        let clip = tmp.appendingPathComponent("no-such-clip.caf")
        let v3 = failure { try await ParakeetEngine(version: .v3, store: store).prepare() }
        c.expect(loadFailed(v3, .parakeetV3), true, "unloadable v3 model: 'would not load', with what to do")
        let v2 = failure { try await ParakeetEngine(version: .v2, store: store).prepare() }
        c.expect(loadFailed(v2, .parakeetV2), true, "unloadable v2 model: 'would not load'")
        let nano = failure { try await CohereEngine(store: store).prepare() }
        c.expect(loadFailed(nano, .cohereNano), true, "unloadable Cohere model: 'would not load'")
        let speakers = failure { _ = try await SpeakerDiarizer(store: store).diarize(clip) }
        c.expect(loadFailed(speakers, .diarization), true, "unloadable diarization models: 'would not load'")
        c.expect(spy.taken().count, 0, "unloadable models: no replacement was asked for")
        let intact = LocalModel.allCases.allSatisfy { (try? store.verify($0)) != nil }
        c.expect(intact, true, "unloadable models: and nothing was deleted to make room for one")
    }

    /// Imported, then altered without changing a single size: the engines
    /// themselves must refuse, before FluidAudio is asked, and without
    /// treating it as a reason to fetch.
    private static func altered(_ c: Checks, spy: LoopbackHTTP, tmp: URL) {
        let store = LocalModelStore(root: tmp.appendingPathComponent("altered"))
        for model in LocalModel.allCases {
            _ = try? store.importModel(from: LocalModelChecks.synthetic(model, in: tmp), allowUnpinned: true)
        }
        func flip(_ model: LocalModel, _ path: String, fromEnd: Int) {
            let url = store.directory(for: model).appendingPathComponent(path)
            guard var bytes = try? Data(contentsOf: url), bytes.count > fromEnd else { return }
            bytes[bytes.count - fromEnd] ^= 0x01
            try? bytes.write(to: url)
        }
        // Three bytes from the end of the vocabulary is the last character
        // of its final token, so the file stays valid JSON of the same
        // length: a vocabulary that would load and transcribe differently.
        flip(.parakeetV3, "parakeet_vocab.json", fromEnd: 3)
        flip(.parakeetV2, "Encoder.mlmodelc/weights/weight.bin", fromEnd: 1)
        flip(.diarization, "plda-parameters.json", fromEnd: 8)
        let clip = tmp.appendingPathComponent("no-such-clip.caf")
        let v3 = failure { try await ParakeetEngine(version: .v3, store: store).prepare() }
        c.expect(changed(v3, .parakeetV3, "parakeet_vocab.json"), true,
                 "altered vocabulary, same length: the v3 engine refuses to load it")
        let v2 = failure { try await ParakeetEngine(version: .v2, store: store).prepare() }
        c.expect(changed(v2, .parakeetV2, "Encoder.mlmodelc/weights/weight.bin"), true,
                 "altered weights, same length: the v2 engine refuses to load them")
        let speakers = failure { _ = try await SpeakerDiarizer(store: store).diarize(clip) }
        c.expect(changed(speakers, .diarization, "plda-parameters.json"), true,
                 "altered PLDA parameters, same length: the diarizer refuses to load them")
        c.expect(spy.taken().count, 0, "altered models: no replacement was asked for")
        c.expect(LocalModel.allCases.allSatisfy { (try? store.ready($0)) != nil }, true,
                 "altered models: and nothing was deleted")
    }

    /// The calls Meetfacts used to make, made directly. They must fail
    /// without a request while the switch is on, and must be heard by the
    /// listener when it is off — which is what proves the silence above
    /// means something.
    private static func oldCalls(_ c: Checks, spy: LoopbackHTTP, tmp: URL) {
        let cache = tmp.appendingPathComponent("fluidaudio-cache")
        let speech = cache.appendingPathComponent(LocalModel.parakeetV3.folder)
        let old = failure { _ = try await AsrModels.downloadAndLoad(to: speech, version: .v3) }
        c.expect(old != nil, true, "the old speech call, AsrModels.downloadAndLoad, throws on an empty cache")
        let oldSpeakers = failure { try await OfflineDiarizerManager().prepareModels(directory: cache) }
        c.expect(oldSpeakers != nil, true, "the old speaker call, prepareModels, throws on an empty cache")
        c.expect(spy.taken().count, 0, "and neither reached the network")

        ModelHub.offlineMode = false
        _ = failure { _ = try await AsrModels.downloadAndLoad(to: speech, version: .v3) }
        ModelFetch.forbid()
        let heard = spy.taken()
        c.expect(heard.isEmpty, false,
                 "control: with fetches allowed, that same call does ask — so the listener would have heard one")
        c.expect(heard.contains { $0.path.contains(LocalModel.parakeetV3.folder) }, true,
                 "control: and what it asks for is the speech model")
        c.expect(ModelFetch.isForbidden, true, "fetches are forbidden again after the control")
    }
}
