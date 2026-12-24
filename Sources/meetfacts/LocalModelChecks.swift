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
    /// are nobody's model. Each `model.mil` is shaped like a program that
    /// loads its weights, because FluidAudio calls a bundle without one
    /// "missing" before Core ML sees it, and the checks need Core ML to be
    /// the one that refuses.
    static func synthetic(_ model: LocalModel, in parent: URL, tokens: Int? = nil) -> URL {
        let fm = FileManager.default
        let folder = parent.appendingPathComponent("\(model.folder)-\(UUID().uuidString)")
        for path in model.requiredPaths + model.optionalPaths {
            let url = folder.appendingPathComponent(path)
            try? fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            let program = "program(1.0)\n{\n  synthetic \"@model_path/weights/weight.bin\"\n}\n"
            try? Data(path.hasSuffix("/model.mil") ? program.utf8 : "synthetic \(path)".utf8).write(to: url)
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
        strayParameters(c, store: store)
        receipts(c, store: store)
        damage(c, store: store, downloads: downloads)
        vocabulary(c, tmp: tmp, downloads: downloads)
        nano(c, tmp: tmp, downloads: downloads)
        linkedStore(c, tmp: tmp, downloads: downloads)
        replacing(c, tmp: tmp, downloads: downloads)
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
        c.expect(said.contains("only downloads models when you ask") && said.contains("Settings › Models")
                     && said.contains("recording is kept"), true,
                 "'not installed' says nothing downloads unasked, where to install, and that the recording is kept")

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

        // The folder handed over, and a folder above the file swapped for a
        // link after it was looked at, are the two places a link used to get
        // through (WEI-411).
        let real = synthetic(.diarization, in: downloads)
        let alias = downloads.appendingPathComponent("alias-\(UUID().uuidString)")
        try? fm.createSymbolicLink(at: alias, withDestinationURL: real)
        c.expect(problem { try store.importModel(from: alias, allowUnpinned: true) }, .linkedFolder(alias.path),
                 "a link to the model folder is refused, not followed")
        if let held = HeldFolder(real) {
            let bundle = real.appendingPathComponent("PldaRho.mlmodelc")
            c.expect(held.state(of: "PldaRho.mlmodelc/model.mil") != .absent, true, "a held folder reads its files")
            try? fm.moveItem(at: bundle, to: downloads.appendingPathComponent("moved-\(UUID().uuidString)"))
            try? fm.createSymbolicLink(at: bundle, withDestinationURL: elsewhere)
            c.expect(held.state(of: "PldaRho.mlmodelc/model.mil"), .irregular,
                     "a folder swapped for a link after the first look is refused at the next one")
            try? fm.moveItem(at: real, to: downloads.appendingPathComponent("gone-\(UUID().uuidString)"))
            try? fm.createSymbolicLink(at: real, withDestinationURL: elsewhere)
            c.expect(held.state(of: "Segmentation.mlmodelc/model.mil") != .absent, true,
                     "and re-pointing the folder's own path does not move a folder that is held")
        } else {
            c.expect(false, true, "a real model folder can be held open")
        }
        for unsafe in ["../outside.bin", "FBank.mlmodelc/../../outside.bin", "/etc/hosts", ""] {
            c.expect(HeldFolder(downloads)?.state(of: unsafe), .irregular, "the path \"\(unsafe)\" is never walked")
        }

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

        let again = try? store.importModel(from: good, allowUnpinned: true)
        c.expect(again?.files, receipt?.files, "importing over an installed model replaces it")
        c.expect(contents(store.root), [LocalModel.diarization.folder],
                 "and leaves nothing beside it: no staging folder, no set-aside copy")
        c.expect(problem { try store.verify(.diarization) }, nil, "the replacement verifies")
    }

    /// FluidAudio's loader takes `plda-parameters.json` from beside the
    /// model folder in preference to the one inside it. Nothing imports or
    /// checks that file, so Meetfacts must not let it be the one used.
    private static func strayParameters(_ c: Checks, store: LocalModelStore) {
        let imported = [Double](repeating: Double(Float(bitPattern: 0x3f3f_3f3f)), count: 4)
        c.expect((try? store.pldaPsi()) ?? [], imported, "the PLDA parameters are read from the imported copy")
        let stray = store.root.appendingPathComponent("plda-parameters.json")
        let other = Data(repeating: 0x40, count: 16).base64EncodedString()
        try? Data(#"{"tensors":{"psi":{"data_base64":"\#(other)"}}}"#.utf8).write(to: stray)
        c.expect((try? store.pldaPsi()) ?? [], imported,
                 "a different plda-parameters.json beside the model folder is not the one used")
        try? Data("not JSON at all".utf8).write(to: stray)
        c.expect((try? store.pldaPsi()) ?? [], imported, "and an unreadable one there changes nothing either")
        c.expect(problem { try store.verify(.diarization) }, nil, "the imported model still verifies beside it")
        try? FileManager.default.removeItem(at: stray)
    }

    /// The receipt is a file like any other: it can be rewritten. It must
    /// not be able to name files outside the model, or vouch for a revision
    /// the files are not.
    private static func receipts(_ c: Checks, store: LocalModelStore) {
        let url = store.directory(for: .diarization).appendingPathComponent(LocalModelReceipt.name)
        guard let original = try? Data(contentsOf: url), let receipt = store.receipt(for: .diarization) else {
            c.expect(false, true, "the installed model has a receipt to rewrite")
            return
        }
        func rewrite(revision: String?, extra: [LocalModelReceipt.Entry] = []) {
            let forged = LocalModelReceipt(
                model: receipt.model, revision: revision, importedAt: receipt.importedAt,
                files: receipt.files + extra)
            try? JSONEncoder().encode(forged).write(to: url)
        }
        rewrite(revision: nil, extra: [.init(path: "../plda-parameters.json", size: 1, sha256: "")])
        c.expect(problem { try store.ready(.diarization) },
                 .changedSinceImport(.diarization, ["../plda-parameters.json"]),
                 "a receipt naming a file outside the model is refused before that file is looked at")

        rewrite(revision: LocalModel.diarization.pin.revision)
        c.expect(problem { try store.ready(.diarization) }, nil,
                 "a receipt rewritten to claim the pinned revision still looks installed…")
        var named: [String] = []
        if case .changedSinceImport(_, let paths)? = problem({ try store.verify(.diarization) }) { named = paths }
        c.expect(named.contains("Segmentation.mlmodelc/weights/weight.bin"), true,
                 "…and is refused at load: the files are not what this build has pinned")

        rewrite(revision: String(repeating: "0", count: 40))
        c.expect(problem { try store.verify(.diarization) },
                 .anotherRevision(.diarization, String(repeating: "0", count: 40)),
                 "a receipt for a revision this build does not load is refused at load")
        try? original.write(to: url)
        c.expect(problem { try store.verify(.diarization) }, nil, "the untouched receipt verifies again")
    }

    private static func damage(_ c: Checks, store: LocalModelStore, downloads: URL) {
        let installed = store.directory(for: .diarization)
        let weight = installed.appendingPathComponent("Segmentation.mlmodelc/weights/weight.bin")
        let original = (try? Data(contentsOf: weight)) ?? Data()

        var flipped = original
        flipped[0] ^= 0xff
        try? flipped.write(to: weight)
        c.expect(problem { try store.ready(.diarization) }, nil,
                 "same-size damage still looks installed to status, which reads no file…")
        c.expect(problem { try store.verify(.diarization) },
                 .changedSinceImport(.diarization, ["Segmentation.mlmodelc/weights/weight.bin"]),
                 "…and is refused by the check every load runs, which names the file")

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

    /// An altered vocabulary of the same length is still a valid vocabulary:
    /// it would load, and write a different transcript. Only the hash says no.
    private static func vocabulary(_ c: Checks, tmp: URL, downloads: URL) {
        let store = LocalModelStore(root: tmp.appendingPathComponent("speech"))
        _ = try? store.importModel(from: synthetic(.parakeetV3, in: downloads), allowUnpinned: true)
        c.expect(problem { try store.verify(.parakeetV3) }, nil, "an imported speech model passes the load check")
        let url = store.directory(for: .parakeetV3).appendingPathComponent("parakeet_vocab.json")
        let before = (try? String(contentsOf: url, encoding: .utf8)) ?? ""
        let after = before.replacingOccurrences(of: "\"7\":\"t7\"", with: "\"7\":\"x7\"")
        try? Data(after.utf8).write(to: url)
        c.expect(after != before && after.utf8.count == before.utf8.count, true,
                 "one token of the installed vocabulary is changed, length kept")
        c.expect((try? JSONSerialization.jsonObject(with: Data(after.utf8))) != nil, true, "it is still valid JSON")
        c.expect(problem { try store.verify(.parakeetV3) },
                 .changedSinceImport(.parakeetV3, ["parakeet_vocab.json"]),
                 "and the load check refuses it, naming the file")
    }

    /// Nano is told from the other models by what its folder holds, and its
    /// word timing tokenizer is as required as its compiled models.
    private static func nano(_ c: Checks, tmp: URL, downloads: URL) {
        let store = LocalModelStore(root: tmp.appendingPathComponent("nano"))
        let receipt = try? store.importModel(from: synthetic(.cohereNano, in: downloads), allowUnpinned: true)
        c.expect(receipt?.model, LocalModel.cohereNano.rawValue, "a Nano download is recognised by what is in it")
        c.expect(problem { try store.verify(.cohereNano) }, nil, "and passes the load check once imported")
        let partial = synthetic(.cohereNano, in: downloads)
        try? FileManager.default.removeItem(at: partial.appendingPathComponent("alignment_tokenizer.json"))
        c.expect(problem { try store.importModel(from: partial, allowUnpinned: true) },
                 .missing(.cohereNano, ["alignment_tokenizer.json"]),
                 "a Nano download without its word timing tokenizer is incomplete")
    }

    /// The store folder and the installed model folder are not looked
    /// through either.
    private static func linkedStore(_ c: Checks, tmp: URL, downloads: URL) {
        let fm = FileManager.default
        let store = LocalModelStore(root: tmp.appendingPathComponent("relinked"))
        let good = synthetic(.diarization, in: downloads)
        _ = try? store.importModel(from: good, allowUnpinned: true)
        let installed = store.directory(for: .diarization)
        let moved = tmp.appendingPathComponent("moved-model")
        try? fm.moveItem(at: installed, to: moved)
        try? fm.createSymbolicLink(at: installed, withDestinationURL: moved)
        c.expect(problem { try store.verify(.diarization) }, .notInstalled(.diarization),
                 "an installed model folder swapped for a link is not installed")
        c.expect(problem { _ = try store.pldaPsi() },
                 .changedSinceImport(.diarization, ["plda-parameters.json"]),
                 "and its parameters are not read through the link")
        c.expect(problem { try store.importModel(from: good, allowUnpinned: true) }, nil,
                 "importing again replaces the link with a real folder")
        c.expect(problem { try store.verify(.diarization) }, nil, "which verifies")
        c.expect(contents(moved).isEmpty, false, "and what the link pointed at was not written to")

        let linkedRoot = LocalModelStore(root: tmp.appendingPathComponent("linked-root"))
        try? fm.createSymbolicLink(at: linkedRoot.root, withDestinationURL: store.root)
        c.expect(problem { try linkedRoot.verify(.diarization) }, .notInstalled(.diarization),
                 "a store folder that is itself a link holds no installed models")
        var refused = false
        if case .copyFailed? = problem({ try linkedRoot.importModel(from: good, allowUnpinned: true) }) {
            refused = true
        }
        c.expect(refused, true, "and nothing is imported through it")
    }

    /// Replacing an installed model, with the moves it is made of failing in
    /// turn. Only a volume that cannot exchange gets the two-step, and every
    /// other failure has to leave the installed copy where it was.
    private static func replacing(_ c: Checks, tmp: URL, downloads: URL) {
        let fm = FileManager.default
        var store = LocalModelStore(root: tmp.appendingPathComponent("replacing"))
        let good = synthetic(.diarization, in: downloads)
        let folder = LocalModel.diarization.folder
        let first = try? store.importModel(from: good, allowUnpinned: true)
        let real = LocalModelStore.Moves.real
        func failure(_ moves: LocalModelStore.Moves) -> LocalModelProblem? {
            store.moves = moves
            defer { store.moves = real }
            return problem { try store.importModel(from: good, allowUnpinned: true) }
        }
        func untouched(_ what: String) {
            c.expect(store.receipt(for: .diarization), first, "\(what): the installed receipt is the original")
            c.expect(problem { try store.verify(.diarization) }, nil, "\(what): the installed copy still verifies")
            c.expect(contents(store.root), [folder], "\(what): nothing is left beside it")
        }

        // An exchange that fails for a reason other than "this volume cannot"
        // must not fall through to moving the installed copy aside.
        var refused = false
        if case .copyFailed? = failure(.init(exchange: { _, _ in EIO }, rename: real.rename)) { refused = true }
        c.expect(refused, true, "an exchange that fails with an I/O error fails the import")
        untouched("after a failed exchange")

        // A volume that cannot exchange: the two-step, which works.
        let unsupported: @Sendable (URL, URL) -> Int32 = { _, _ in ENOTSUP }
        c.expect(failure(.init(exchange: unsupported, rename: real.rename)), nil,
                 "a volume that cannot exchange gets the two-step replacement")
        c.expect(problem { try store.verify(.diarization) }, nil, "which verifies")
        c.expect(contents(store.root), [folder], "and leaves no set-aside copy")
        let second = store.receipt(for: .diarization)

        // The old copy cannot be moved aside: nothing has happened yet.
        let stuck = failure(.init(exchange: unsupported, rename: { from, to in
            to.lastPathComponent.hasPrefix(".replaced-") ? EACCES : real.rename(from, to)
        }))
        refused = false
        if case .copyFailed? = stuck { refused = true }
        c.expect(refused, true, "an old copy that cannot be moved aside fails the import")
        c.expect(store.receipt(for: .diarization), second, "and stays installed")
        c.expect(contents(store.root), [folder], "with nothing beside it")

        // The new copy does not go in: the old one is put back.
        let rolledBack = failure(.init(exchange: unsupported, rename: { from, to in
            from.path.contains("/.staging-") ? EIO : real.rename(from, to)
        }))
        refused = false
        if case .copyFailed? = rolledBack { refused = true }
        c.expect(refused, true, "a new copy that does not go in fails the import")
        c.expect(store.receipt(for: .diarization), second, "and the old copy is put back")
        c.expect(problem { try store.verify(.diarization) }, nil, "where it still verifies")
        c.expect(contents(store.root), [folder], "with no set-aside copy left")

        // Nor can the old one be put back: the same state a crash between
        // the two moves leaves. It has to be said, not reported as untouched.
        let stranded = failure(.init(exchange: unsupported, rename: { from, to in
            from.path.contains("/.staging-") || from.lastPathComponent.hasPrefix(".replaced-")
                ? EIO : real.rename(from, to)
        }))
        var aside: String?
        if case .setAside(.diarization, let path, _)? = stranded { aside = path }
        let left = contents(store.root)
        c.expect(aside.map { ($0 as NSString).lastPathComponent }, left.first,
                 "a copy that could not be put back is reported with where it now is")
        c.expect(left.count, 1, "and it is the only thing in the store")
        c.expect(stranded?.description.contains("Nothing was installed or replaced"), false,
                 "without the message claiming nothing was replaced")
        c.expect(problem { try store.verify(.diarization) }, .notInstalled(.diarization),
                 "the model then counts as not installed")
        c.expect(aside.map { contents(URL(fileURLWithPath: $0)).contains(LocalModelReceipt.name) }, true,
                 "the set-aside folder holds the old copy, receipt included")
        c.expect(failure(real), nil, "importing again repairs it")
        c.expect(problem { try store.verify(.diarization) }, nil, "and the repaired copy verifies")

        // Something that is not a folder where the model belongs.
        let plain = LocalModelStore(root: tmp.appendingPathComponent("plain-file"))
        try? fm.createDirectory(at: plain.root, withIntermediateDirectories: true)
        try? Data("not a model".utf8).write(to: plain.directory(for: .diarization))
        c.expect(problem { try plain.verify(.diarization) }, .notInstalled(.diarization),
                 "a plain file where the model folder belongs is not an installed model")
        c.expect(problem { try plain.importModel(from: good, allowUnpinned: true) }, nil,
                 "importing replaces it with the model")
        c.expect(problem { try plain.verify(.diarization) }, nil, "which verifies")
        c.expect(contents(plain.root), [folder], "and the file is gone, with nothing set aside")
    }

    /// Settings › Models' Download and Remove, against a listener on
    /// loopback instead of Hugging Face: what is asked for, and that every
    /// way a download can go wrong installs nothing and leaves nothing.
    /// The real download is not run here — `selftest` needs no network.
    static func download(_ c: Checks) {
        print("\nLocalModelDownload")
        let model = LocalModel.diarization
        let first = model.pin.files[0]
        c.expect(
            LocalModelDownload().url(of: model, first.path).absoluteString,
            "https://huggingface.co/\(model.repository)/resolve/\(model.pin.revision)/\(first.path)",
            "a file is asked for at the pinned revision, by path, over https")
        c.expect(LocalModelDownload.size(of: .parakeetV3) > 450_000_000, true,
                 "the size shown for the speech model is its pinned files' total")
        let nano = "\(LocalModel.cohereNano.repository)/resolve/\(LocalModel.cohereNano.pin.revision)"
        c.expect(["vocab.json", "README.md"].map { LocalModelDownload().url(of: .cohereNano, $0).path },
                 ["/\(nano)/f16/vocab.json", "/\(nano)/README.md"],
                 "Nano's files are asked for in the f16 folder, its README at the top of the repository")

        guard let server = LoopbackHTTP.start(answering: LoopbackHTTP.Reply(status: 404)) else {
            c.expect(false, true, "a loopback listener could be opened")
            return
        }
        defer { server.stop() }
        let fm = FileManager.default
        let tmp = fm.temporaryDirectory.appendingPathComponent("meetfacts-download-\(UUID().uuidString)")
        defer { try? fm.removeItem(at: tmp) }
        let store = LocalModelStore(root: tmp)
        let loopback = LocalModelDownload(base: URL(string: server.base)!, nearby: nil)
        func attempt() -> Error? {
            do {
                _ = try runBlocking { try await loopback.install(model, into: store) }
                return nil
            } catch {
                return error
            }
        }
        func refused(_ said: String, _ label: String) {
            let error = attempt()
            c.expect(error.map { "\($0)".contains(said) } ?? false, true, label)
            c.expect(problem { try store.ready(model) }, .notInstalled(model), "\(label): nothing is installed")
            c.expect(contents(tmp), [], "\(label): no download folder is left behind")
        }

        refused("HTTP 404", "a file the server does not have stops the download")
        c.expect(server.taken().first?.path, "/\(model.repository)/resolve/\(model.pin.revision)/\(first.path)",
                 "the listener was asked for the first pinned file")
        server.plan(LoopbackHTTP.Reply(status: 200, body: String(repeating: "x", count: Int(first.size) + 1)))
        refused("sent more than", "a file larger than the pinned one is refused")
        server.plan(LoopbackHTTP.Reply(status: 200, body: "{}"))
        refused("cannot be used", "files that are not the model's are checked by the import, and refused")

        // A copy already on this Mac (HoldFn's, in FluidAudio's folder) is
        // installed only when it is the pinned revision. These synthetic
        // files are not, so nothing comes of them and the download goes ahead.
        let nearby = tmp.deletingLastPathComponent().appendingPathComponent("meetfacts-nearby-\(UUID().uuidString)")
        defer { try? fm.removeItem(at: nearby) }
        try? fm.createDirectory(at: nearby, withIntermediateDirectories: true)
        try? fm.moveItem(at: synthetic(model, in: nearby), to: nearby.appendingPathComponent(model.folder))
        let beside = LocalModelDownload(base: URL(string: server.base)!, nearby: nearby)
        c.expect(beside.reuse(model, into: store) == nil, true, "a copy nearby that is not the pinned revision is refused")
        c.expect(problem { try store.ready(model) }, .notInstalled(model), "and nothing is installed from it")
        server.plan(LoopbackHTTP.Reply(status: 404))
        let went: Error? = {
            do { _ = try runBlocking { try await beside.install(model, into: store) }; return nil } catch { return error }
        }()
        c.expect(went.map { "\($0)".contains("HTTP 404") } ?? false, true, "so the download goes ahead")
        c.expect(contents(tmp), [], "leaving nothing in the store")

        // Remove: put a model in, take it out.
        let folder = synthetic(model, in: tmp.deletingLastPathComponent())
        defer { try? fm.removeItem(at: folder) }
        c.expect(problem { try store.importModel(from: folder, allowUnpinned: true) }, nil, "a model to remove")
        c.expect(problem { try store.remove(model) }, nil, "remove succeeds")
        c.expect(problem { try store.ready(model) }, .notInstalled(model), "and the model is not installed")
        c.expect(contents(tmp), [], "with nothing set aside")
        c.expect(problem { try store.remove(model) }, nil, "removing what is not there is not an error")
    }

    /// The instructions have to name what `import` checks against, and must
    /// not promise what the app no longer does.
    static func guide(_ c: Checks) {
        print("\nLocalModelGuide")
        let text = LocalModelGuide.text
        for model in [LocalModel.parakeetV3, .cohereNano, .diarization] {
            let command = LocalModelGuide.downloadCommand(for: model)
            c.expect(text.contains(command), true, "\(model.rawValue): the guide carries its download command")
            c.expect(command.contains("--revision \(model.pin.revision)"), true,
                     "\(model.rawValue): the command names the revision import checks against")
            c.expect(command.contains("--local-dir ~/Downloads/\(model.folder)"), true,
                     "\(model.rawValue): the command downloads real files into a folder of their own")
            c.expect(command.components(separatedBy: "--include ").count - 1,
                     model.bundles.count + 1 + model.extraFiles.count + model.attribution.count,
                     "\(model.rawValue): one --include per pattern, covering every file import copies")
            c.expect(text.contains("meetfacts models import \(LocalModelGuide.importFolder(for: model))"), true,
                     "\(model.rawValue): the guide says how to import it")
        }
        c.expect(text.contains("downloads them only when you ask it to") && text.contains("meetfacts models download"),
                 true, "the guide says Meetfacts downloads models only when asked, and how")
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
