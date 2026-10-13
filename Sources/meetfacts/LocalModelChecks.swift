import Foundation

/// `selftest` checks for the local model store (WEI-410): what
/// `meetfacts models import` accepts, what it refuses, and what the load path
/// refuses afterwards. Synthetic bytes in a temporary folder — no models, no
/// Core ML, no network.
///
/// The checks that need FluidAudio itself, and a listener to prove nothing
/// was asked of the network, are in `ModelFetchChecks`.
enum LocalModelChecks {
    /// A folder shaped like a download of `model`, filled with bytes that
    /// are nobody's model.
    static func synthetic(_ model: LocalModel, in parent: URL, tokens: Int? = nil) -> URL {
        let fm = FileManager.default
        let folder = parent.appendingPathComponent("\(model.folder)-\(UUID().uuidString)")
        for path in model.requiredPaths + model.optionalPaths {
            let url = folder.appendingPathComponent(path)
            try? fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try? Data("synthetic \(path)".utf8).write(to: url)
        }
        let parameters: Data
        if model == .diarization {
            let psi = Data(repeating: 0x3f, count: 16).base64EncodedString()
            parameters = Data(#"{"tensors":{"psi":{"data_base64":"\#(psi)"}}}"#.utf8)
        } else {
            let count = tokens ?? (model == .parakeetV3 ? 8192 : 1024)
            let pairs = (0..<count).map { "\"\($0)\":\"t\($0)\"" }.joined(separator: ",")
            parameters = Data("{\(pairs)}".utf8)
        }
        try? parameters.write(to: folder.appendingPathComponent(model.parameters))
        return folder
    }

    private static func problem(_ body: () throws -> Void) -> LocalModelProblem? {
        do {
            try body()
            return nil
        } catch let problem as LocalModelProblem {
            return problem
        } catch {
            return .copyFailed(.parakeetV3, "unexpected error: \(error)")
        }
    }

    private static func contents(_ url: URL) -> [String] {
        ((try? FileManager.default.contentsOfDirectory(atPath: url.path)) ?? []).sorted()
    }

    static func store(_ c: Checks) {
        print("\nLocalModelStore")
        let fm = FileManager.default
        let tmp = fm.temporaryDirectory.appendingPathComponent("meetfacts-models-\(UUID().uuidString)")
        defer { try? fm.removeItem(at: tmp) }
        let store = LocalModelStore(root: tmp.appendingPathComponent("store"))
        let downloads = tmp.appendingPathComponent("downloads")
        try? fm.createDirectory(at: downloads, withIntermediateDirectories: true)

        pins(c)
        absent(c, store: store, downloads: downloads)
        refusals(c, store: store, downloads: downloads)
        links(c, store: store, downloads: downloads)
        c.expect(contents(store.root), [], "every refused import left the store empty, staging included")
        accepted(c, store: store, downloads: downloads)
        damage(c, store: store, downloads: downloads)
    }

    /// The pinned list has to cover the files the loader needs, or a folder
    /// could match the pin and still be short of a model.
    private static func pins(_ c: Checks) {
        for model in LocalModel.allCases {
            let pinned = Set(model.pin.files.map(\.path))
            c.expect(model.requiredPaths.filter { !pinned.contains($0) }, [],
                     "\(model.rawValue): every required file is pinned")
            c.expect(model.pin.revision.count, 40, "\(model.rawValue): pinned to a full commit, not a branch")
            c.expect(model.pin.files.allSatisfy { $0.sha256.count == 64 && $0.size > 0 }, true,
                     "\(model.rawValue): every pinned file has a SHA-256 and a size")
            let exact = model.pin.files.map { LocalModelReceipt.Entry(path: $0.path, size: $0.size, sha256: $0.sha256) }
            c.expect(LocalModelStore.differences(between: exact, and: model.pin), [],
                     "\(model.rawValue): the pinned revision's own files match it")
            var altered = exact
            altered[0] = .init(path: exact[0].path, size: exact[0].size, sha256: String(repeating: "0", count: 64))
            c.expect(LocalModelStore.differences(between: altered, and: model.pin), [exact[0].path],
                     "\(model.rawValue): one altered file is named")
        }
    }

    private static func absent(_ c: Checks, store: LocalModelStore, downloads: URL) {
        for model in LocalModel.allCases {
            c.expect(problem { try store.ready(model) }, .notInstalled(model),
                     "\(model.rawValue): an empty store is 'not installed'")
        }
        let said = "\(LocalModelProblem.notInstalled(.parakeetV3))"
        c.expect(said.contains("does not download") && said.contains("meetfacts models import")
                     && said.contains("recording is kept"), true,
                 "'not installed' says nothing is downloaded, what to run, and that the recording is kept")

        // Files that look complete but that `import` did not put there: an
        // old cache, or something dropped in by hand.
        let planted = synthetic(.diarization, in: downloads)
        try? FileManager.default.createDirectory(at: store.root, withIntermediateDirectories: true)
        try? FileManager.default.copyItem(at: planted, to: store.directory(for: .diarization))
        c.expect(problem { try store.ready(.diarization) }, .notInstalled(.diarization),
                 "a complete-looking folder with no import receipt is not adopted")
        try? FileManager.default.removeItem(at: store.directory(for: .diarization))
    }

    private static func refusals(_ c: Checks, store: LocalModelStore, downloads: URL) {
        let fm = FileManager.default
        c.expect(problem { try store.importModel(from: downloads.appendingPathComponent("nowhere")) },
                 .notAFolder(downloads.appendingPathComponent("nowhere").path),
                 "a path that is not a folder is refused")
        let other = downloads.appendingPathComponent("holiday-photos")
        try? fm.createDirectory(at: other, withIntermediateDirectories: true)
        c.expect(problem { try store.importModel(from: other) }, .unrecognisedFolder(other.path),
                 "a folder with no model in it is refused")

        let partial = synthetic(.parakeetV3, in: downloads)
        try? fm.removeItem(at: partial.appendingPathComponent("Encoder.mlmodelc/weights/weight.bin"))
        try? fm.removeItem(at: partial.appendingPathComponent("parakeet_vocab.json"))
        c.expect(problem { try store.importModel(from: partial) },
                 .missing(.parakeetV3, ["Encoder.mlmodelc/weights/weight.bin", "parakeet_vocab.json"]),
                 "a partial download is refused, and every missing file is named")

        let interrupted = synthetic(.parakeetV2, in: downloads)
        try? Data().write(to: interrupted.appendingPathComponent("Decoder.mlmodelc/model.mil"))
        c.expect(problem { try store.importModel(from: interrupted) },
                 .empty(.parakeetV2, "Decoder.mlmodelc/model.mil"), "a zero-byte file is refused")

        let garbled = synthetic(.diarization, in: downloads)
        try? Data("<html>rate limited</html>".utf8).write(to: garbled.appendingPathComponent("plda-parameters.json"))
        c.expect(problem { try store.importModel(from: garbled, allowUnpinned: true) },
                 .malformed(.diarization, "plda-parameters.json", "it is not JSON"),
                 "an error page saved as plda-parameters.json is refused")

        let wrongVersion = synthetic(.parakeetV3, in: downloads, tokens: 1024)
        c.expect(problem { try store.importModel(from: wrongVersion, allowUnpinned: true) },
                 .malformed(.parakeetV3, "parakeet_vocab.json", "it is the v2 vocabulary, so this is not parakeet-v3"),
                 "a v2 vocabulary in a v3 folder is refused")

        // Right shape, right names, wrong bytes: what corruption looks like.
        let corrupt = synthetic(.parakeetV3, in: downloads)
        let refused = problem { try store.importModel(from: corrupt) }
        var named: [String] = []
        if case .notThisRevision(_, let paths)? = refused { named = paths }
        c.expect(named.contains("Encoder.mlmodelc/weights/weight.bin"), true,
                 "files that do not hash to the pinned revision are refused by default")
    }

    private static func links(_ c: Checks, store: LocalModelStore, downloads: URL) {
        let fm = FileManager.default
        let secret = downloads.appendingPathComponent("outside.bin")
        try? Data("not part of any model".utf8).write(to: secret)

        let linkedFile = synthetic(.diarization, in: downloads)
        let weight = linkedFile.appendingPathComponent("FBank.mlmodelc/weights/weight.bin")
        try? fm.removeItem(at: weight)
        try? fm.createSymbolicLink(at: weight, withDestinationURL: secret)
        c.expect(problem { try store.importModel(from: linkedFile, allowUnpinned: true) },
                 .notARegularFile(.diarization, "FBank.mlmodelc/weights/weight.bin"),
                 "a symlinked model file is refused, not followed")

        let linkedDirectory = synthetic(.diarization, in: downloads)
        let weights = linkedDirectory.appendingPathComponent("Embedding.mlmodelc/weights")
        let elsewhere = downloads.appendingPathComponent("elsewhere")
        try? fm.moveItem(at: weights, to: elsewhere)
        try? fm.createSymbolicLink(at: weights, withDestinationURL: elsewhere)
        c.expect(problem { try store.importModel(from: linkedDirectory, allowUnpinned: true) },
                 .notARegularFile(.diarization, "Embedding.mlmodelc/weights/weight.bin"),
                 "a symlinked directory inside a model is refused, not followed")

        let linkedNotice = synthetic(.diarization, in: downloads)
        try? fm.removeItem(at: linkedNotice.appendingPathComponent("NOTICE.md"))
        try? fm.createSymbolicLink(at: linkedNotice.appendingPathComponent("NOTICE.md"), withDestinationURL: secret)
        c.expect(problem { try store.importModel(from: linkedNotice, allowUnpinned: true) },
                 .notARegularFile(.diarization, "NOTICE.md"),
                 "a symlinked optional file is refused too")
    }

    private static func accepted(_ c: Checks, store: LocalModelStore, downloads: URL) {
        let fm = FileManager.default
        let good = synthetic(.diarization, in: downloads)
        try? Data("#!/bin/sh\n".utf8).write(to: good.appendingPathComponent("install.sh"))
        try? fm.createDirectory(at: good.appendingPathComponent("wespeaker.mlmodelc"), withIntermediateDirectories: true)
        try? Data("legacy".utf8).write(to: good.appendingPathComponent("wespeaker.mlmodelc/model.mil"))

        let receipt = try? store.importModel(from: good, allowUnpinned: true)
        c.expect(receipt?.revision, nil, "unpinned files are recorded as unpinned, never as a revision")
        c.expect(problem { try store.ready(.diarization) }, nil, "an imported model is ready")
        c.expect(problem { try store.verify(.diarization) }, nil, "and verifies byte for byte")
        c.expect(contents(store.root), [LocalModel.diarization.folder],
                 "the store holds the model and no staging leftovers")
        c.expect(contents(store.directory(for: .diarization)),
                 (LocalModel.diarization.bundles
                     + ["LICENSE", "NOTICE.md", "README.md", LocalModelReceipt.name, "plda-parameters.json"]).sorted(),
                 "only listed files were copied: no script, no unlisted model, licence and notice kept")
        c.expect(store.summary(of: .diarization).line.contains("unpinned"), true,
                 "status says the files are unpinned")

        // A failed re-import must not cost the copy that works.
        let partial = synthetic(.diarization, in: downloads)
        try? fm.removeItem(at: partial.appendingPathComponent("PldaRho.mlmodelc/coremldata.bin"))
        c.expect(problem { try store.importModel(from: partial, allowUnpinned: true) },
                 .missing(.diarization, ["PldaRho.mlmodelc/coremldata.bin"]), "a partial re-import is refused")
        c.expect(problem { try store.verify(.diarization) }, nil,
                 "and the model that was already installed is untouched")
        c.expect(store.receipt(for: .diarization), receipt, "with its original receipt")
    }

    private static func damage(_ c: Checks, store: LocalModelStore, downloads: URL) {
        let installed = store.directory(for: .diarization)
        let weight = installed.appendingPathComponent("Segmentation.mlmodelc/weights/weight.bin")
        let original = (try? Data(contentsOf: weight)) ?? Data()

        var flipped = original
        flipped[0] ^= 0xff
        try? flipped.write(to: weight)
        c.expect(problem { try store.ready(.diarization) }, nil,
                 "same-size damage passes the cheap check (sizes only)…")
        c.expect(problem { try store.verify(.diarization) },
                 .changedSinceImport(.diarization, ["Segmentation.mlmodelc/weights/weight.bin"]),
                 "…and is caught by verify, which names the file")

        try? original.prefix(4).write(to: weight)
        c.expect(problem { try store.ready(.diarization) },
                 .changedSinceImport(.diarization, ["Segmentation.mlmodelc/weights/weight.bin"]),
                 "a truncated installed file is refused before anything is loaded")

        try? FileManager.default.removeItem(at: weight)
        c.expect(problem { try store.ready(.diarization) },
                 .changedSinceImport(.diarization, ["Segmentation.mlmodelc/weights/weight.bin"]),
                 "a deleted installed file is refused")

        try? FileManager.default.createSymbolicLink(
            at: weight, withDestinationURL: downloads.appendingPathComponent("outside.bin"))
        c.expect(problem { try store.ready(.diarization) },
                 .changedSinceImport(.diarization, ["Segmentation.mlmodelc/weights/weight.bin"]),
                 "an installed file swapped for a symlink is refused")

        try? FileManager.default.removeItem(at: installed.appendingPathComponent(LocalModelReceipt.name))
        c.expect(problem { try store.ready(.diarization) }, .notInstalled(.diarization),
                 "without its receipt the model is not installed")
    }

    /// The instructions have to name what `import` checks against, and must
    /// not promise what the app no longer does.
    static func guide(_ c: Checks) {
        print("\nLocalModelGuide")
        let text = LocalModelGuide.text
        for model in [LocalModel.parakeetV3, .diarization] {
            let command = LocalModelGuide.downloadCommand(for: model)
            c.expect(text.contains(command), true, "\(model.rawValue): the guide carries its download command")
            c.expect(command.contains("--revision \(model.pin.revision)"), true,
                     "\(model.rawValue): the command names the revision import checks against")
            c.expect(command.contains("--local-dir ~/Downloads/\(model.folder)"), true,
                     "\(model.rawValue): the command downloads real files into a folder of their own")
            c.expect(command.components(separatedBy: "--include ").count - 1,
                     model.bundles.count + 1 + model.attribution.count,
                     "\(model.rawValue): one --include per pattern, covering every file import copies")
            c.expect(text.contains("meetfacts models import ~/Downloads/\(model.folder)"), true,
                     "\(model.rawValue): the guide says how to import it")
        }
        c.expect(text.contains("does not download them"), true, "the guide says Meetfacts does not download models")
        c.expect(text.contains("Hugging Face") && text.contains("under its own terms and"), true,
                 "the guide says the download is the person's own request to Hugging Face")
        c.expect(text.contains("meetfacts models check") && text.contains("Turn Wi-Fi off"), true,
                 "the guide has the offline test")
        c.expect(text.contains("It does not transcribe and it does not label speakers"), true,
                 "the guide says oMLX is for summaries, not speech")
        c.expect(text.contains("the transcript text") && text.contains("are sent to that"), true,
                 "the guide says a remote oMLX receives the transcript")
        for banned in ["automatically", "first use", "on first transcription"] {
            c.expect(text.contains(banned), false, "the guide does not say \"\(banned)\"")
        }
    }
}
