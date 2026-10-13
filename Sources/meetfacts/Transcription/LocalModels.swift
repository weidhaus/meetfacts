import CryptoKit
import Foundation

/// The speech and speaker models Meetfacts loads, and where it loads them
/// from: a folder of its own that only `meetfacts models import` writes to.
///
/// Meetfacts used to let FluidAudio fetch these from Hugging Face the first
/// time they were needed. It no longer fetches them at all (WEI-410). The
/// person downloads the files themselves, points `meetfacts models import` at
/// the folder, and from then on the app reads its own copy and nothing else.
/// A model that is missing, half-copied or altered is an error with
/// instructions attached, never a reason to go and get another one.
///
/// Nothing in this file touches the network, FluidAudio or Core ML, which is
/// what lets `selftest` drive every refusal below with a few synthetic bytes.
enum LocalModel: String, CaseIterable, Sendable {
    case parakeetV3 = "parakeet-v3"
    case parakeetV2 = "parakeet-v2"
    case diarization

    /// The folder name FluidAudio's loaders look for. Also the name of the
    /// publisher's repository, which is what a download is usually called.
    var folder: String {
        switch self {
        case .parakeetV3: return "parakeet-tdt-0.6b-v3-coreml"
        case .parakeetV2: return "parakeet-tdt-0.6b-v2-coreml"
        case .diarization: return "speaker-diarization-coreml"
        }
    }

    var repository: String { "FluidInference/\(folder)" }

    var title: String {
        switch self {
        case .parakeetV3: return "Parakeet TDT 0.6B v3 speech model"
        case .parakeetV2: return "Parakeet TDT 0.6B v2 speech model"
        case .diarization: return "speaker diarization models"
        }
    }

    var approximateSize: String {
        switch self {
        case .parakeetV3: return "~480 MB"
        case .parakeetV2: return "~465 MB"
        case .diarization: return "~22 MB"
        }
    }

    /// The compiled Core ML models this one is made of.
    var bundles: [String] {
        switch self {
        case .parakeetV3:
            return ["Preprocessor.mlmodelc", "Encoder.mlmodelc", "Decoder.mlmodelc", "JointDecisionv3.mlmodelc"]
        case .parakeetV2:
            return ["Preprocessor.mlmodelc", "Encoder.mlmodelc", "Decoder.mlmodelc", "JointDecision.mlmodelc"]
        case .diarization:
            return ["Segmentation.mlmodelc", "FBank.mlmodelc", "Embedding.mlmodelc", "PldaRho.mlmodelc"]
        }
    }

    /// The one JSON file each model needs beside its compiled models.
    var parameters: String {
        self == .diarization ? "plda-parameters.json" : "parakeet_vocab.json"
    }

    /// The publisher's licence and attribution files, kept beside the copy
    /// when the download has them.
    var attribution: [String] {
        self == .diarization ? ["LICENSE", "NOTICE.md", "README.md"] : ["README.md"]
    }

    /// What a compiled ML Program cannot be loaded without.
    static let bundleRequired = ["coremldata.bin", "model.mil", "weights/weight.bin"]
    /// What the publisher ships in each one besides.
    static let bundleOptional = ["metadata.json", "analytics/coremldata.bin"]

    /// Every file that has to be there.
    var requiredPaths: [String] {
        bundles.flatMap { bundle in Self.bundleRequired.map { "\(bundle)/\($0)" } } + [parameters]
    }

    /// Files that are copied when present and not missed when absent.
    var optionalPaths: [String] {
        bundles.flatMap { bundle in Self.bundleOptional.map { "\(bundle)/\($0)" } } + attribution
    }

    /// Which model a downloaded folder holds, judged by what is in it. The v3
    /// repository also carries an older `JointDecision.mlmodelc`, so v3 is
    /// asked about first.
    static func detect(in directory: URL) -> LocalModel? {
        func has(_ name: String) -> Bool {
            FileManager.default.fileExists(atPath: directory.appendingPathComponent(name).path)
        }
        if has("Segmentation.mlmodelc") { return .diarization }
        if has("JointDecisionv3.mlmodelc") { return .parakeetV3 }
        if has("JointDecision.mlmodelc") { return .parakeetV2 }
        return nil
    }
}

/// One publisher revision, as a list of what its files hash to.
struct LocalModelPin: Sendable {
    struct File: Sendable {
        let path: String
        let size: Int64
        let sha256: String

        init(_ path: String, _ size: Int64, _ sha256: String) {
            self.path = path
            self.size = size
            self.sha256 = sha256
        }
    }

    let revision: String
    let files: [File]
}

/// Why a model cannot be imported or loaded. Every case ends in something the
/// person can do about it, because the alternative this replaced was the app
/// quietly doing something about it on their behalf.
enum LocalModelProblem: Error, Equatable, Sendable, CustomStringConvertible {
    case notInstalled(LocalModel)
    case notAFolder(String)
    case unrecognisedFolder(String)
    case missing(LocalModel, [String])
    case notARegularFile(LocalModel, String)
    case empty(LocalModel, String)
    case tooLarge(LocalModel, String)
    case malformed(LocalModel, String, String)
    case notThisRevision(LocalModel, [String])
    case changedSinceImport(LocalModel, [String])
    case copyFailed(LocalModel, String)
    case loadFailed(LocalModel, String)

    static let guide = "Run `meetfacts models guide` for the steps."

    var description: String {
        switch self {
        case .notInstalled(let model):
            return "the \(model.title) are not installed. Meetfacts does not download models; "
                + "you download them and run `meetfacts models import <folder>`. \(Self.guide) "
                + "Your recording is kept and is transcribed once the models are there."
        case .notAFolder(let path):
            return "\(path) is not a folder. Give `meetfacts models import` the folder the model files are in."
        case .unrecognisedFolder(let path):
            return "\(path) does not look like a supported model folder: it has none of "
                + "Segmentation.mlmodelc, JointDecisionv3.mlmodelc or JointDecision.mlmodelc. \(Self.guide)"
        case .missing(let model, let paths):
            return "the \(model.title) are incomplete. Missing: \(paths.joined(separator: ", ")). "
                + "Download \(model.repository) again in full, then import it again. \(Self.guide)"
        case .notARegularFile(let model, let path):
            return "\(path) in the \(model.title) is a link or not a plain file, and Meetfacts only "
                + "copies real files. Download with `--local-dir` so the files themselves are in the folder."
        case .empty(let model, let path):
            return "\(path) in the \(model.title) is empty — an interrupted download. Download it again."
        case .tooLarge(let model, let path):
            return "\(path) in the \(model.title) is larger than any supported model file. This is not "
                + "\(model.repository)."
        case .malformed(let model, let path, let why):
            return "\(path) in the \(model.title) cannot be used: \(why). Download \(model.repository) again."
        case .notThisRevision(let model, let paths):
            return "these are not the files of \(model.repository) at revision \(model.pin.revision): "
                + "\(paths.joined(separator: ", ")) differ. A damaged download looks like this, and so does "
                + "a different revision. Download that revision again, or pass `--allow-unpinned` to import "
                + "files Meetfacts cannot vouch for."
        case .changedSinceImport(let model, let paths):
            return "the installed \(model.title) have changed since they were imported "
                + "(\(paths.joined(separator: ", "))). Import them again: `meetfacts models import <folder>`."
        case .copyFailed(let model, let why):
            return "could not copy the \(model.title): \(why). Nothing was installed or replaced."
        case .loadFailed(let model, let why):
            return "the installed \(model.title) would not load: \(why). Meetfacts will not fetch "
                + "replacements. Run `meetfacts models verify`, and import the models again if it reports damage."
        }
    }
}

/// What was imported, written beside it. The load path trusts this file's
/// sizes on every load and its hashes when asked to `verify`.
struct LocalModelReceipt: Codable, Equatable, Sendable {
    struct Entry: Codable, Equatable, Sendable {
        let path: String
        let size: Int64
        let sha256: String
    }

    static let name = "meetfacts-import.json"

    let model: String
    /// The publisher revision every file matched, or nil when the files were
    /// imported with `--allow-unpinned` and match nothing this build knows.
    let revision: String?
    let importedAt: String
    let files: [Entry]
}

struct LocalModelStore: Sendable {
    /// Larger than the largest supported file (the 445 MB encoder weights)
    /// and small enough that a wrong folder cannot fill the disk.
    static let largestFile: Int64 = 1 << 30

    let root: URL

    /// `~/Library/Application Support/Meetfacts/Models`, or wherever
    /// `MEETFACTS_MODELS` says — the override is how a test or a second
    /// volume gets its own.
    static var standard: LocalModelStore {
        if let override = ProcessInfo.processInfo.environment["MEETFACTS_MODELS"], !override.isEmpty {
            return LocalModelStore(root: URL(fileURLWithPath: (override as NSString).expandingTildeInPath))
        }
        return LocalModelStore(
            root: FileManager.default.homeDirectoryForCurrentUser
                .appendingPathComponent("Library/Application Support/Meetfacts/Models", isDirectory: true))
    }

    func directory(for model: LocalModel) -> URL {
        root.appendingPathComponent(model.folder, isDirectory: true)
    }

    // MARK: - Reading files without following anything

    enum FileState: Equatable {
        case absent
        case irregular
        case regular(Int64)
    }

    /// What is at `path` under `directory`, refusing to look through a link.
    /// Every component below the folder is checked, so a linked
    /// `weights` directory is as much a refusal as a linked `weight.bin`.
    static func state(of path: String, in directory: URL) -> FileState {
        var current = directory
        let components = path.split(separator: "/").map(String.init)
        for (index, component) in components.enumerated() {
            current.appendPathComponent(component)
            var info = stat()
            guard lstat(current.path, &info) == 0 else { return .absent }
            let kind = info.st_mode & S_IFMT
            let last = index == components.count - 1
            if last {
                return kind == S_IFREG ? .regular(Int64(info.st_size)) : .irregular
            }
            guard kind == S_IFDIR else { return .irregular }
        }
        return .absent
    }

    /// The required files that are absent, then the first one that is there
    /// but unusable. Cheap: no file is opened.
    static func shape(of model: LocalModel, in directory: URL) throws {
        var missing: [String] = []
        for path in model.requiredPaths {
            switch state(of: path, in: directory) {
            case .absent: missing.append(path)
            case .irregular: throw LocalModelProblem.notARegularFile(model, path)
            case .regular(let size):
                if size == 0 { throw LocalModelProblem.empty(model, path) }
                if size > largestFile { throw LocalModelProblem.tooLarge(model, path) }
            }
        }
        guard missing.isEmpty else { throw LocalModelProblem.missing(model, missing) }
        for path in model.optionalPaths {
            switch state(of: path, in: directory) {
            case .absent: continue
            case .irregular: throw LocalModelProblem.notARegularFile(model, path)
            case .regular(let size):
                if size > largestFile { throw LocalModelProblem.tooLarge(model, path) }
            }
        }
    }

    static func sha256(of url: URL) throws -> String {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        var hasher = SHA256()
        while let chunk = try handle.read(upToCount: 1 << 20), !chunk.isEmpty {
            hasher.update(data: chunk)
        }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }

    // MARK: - Is it the right kind of thing

    /// The JSON beside the compiled models has to be the JSON that model
    /// needs. This is also what tells a v2 folder from a v3 one once the
    /// file names agree: the vocabularies are not the same size.
    static func checkParameters(of model: LocalModel, in directory: URL) throws {
        let path = model.parameters
        let url = directory.appendingPathComponent(path)
        guard let data = try? Data(contentsOf: url),
            let json = try? JSONSerialization.jsonObject(with: data)
        else { throw LocalModelProblem.malformed(model, path, "it is not JSON") }

        switch model {
        case .diarization:
            guard let root = json as? [String: Any],
                let tensors = root["tensors"] as? [String: Any],
                let psi = tensors["psi"] as? [String: Any],
                let encoded = psi["data_base64"] as? String,
                let decoded = Data(base64Encoded: encoded, options: [.ignoreUnknownCharacters]),
                decoded.count >= MemoryLayout<Float>.size
            else { throw LocalModelProblem.malformed(model, path, "it has no PLDA psi tensor") }
        case .parakeetV3, .parakeetV2:
            guard let vocabulary = json as? [String: String], !vocabulary.isEmpty,
                vocabulary.keys.allSatisfy({ Int($0) != nil })
            else { throw LocalModelProblem.malformed(model, path, "it is not a token vocabulary") }
            // v2 has about a thousand tokens and v3 about eight thousand.
            let multilingual = vocabulary.count >= 4096
            guard multilingual == (model == .parakeetV3) else {
                throw LocalModelProblem.malformed(
                    model, path,
                    "it is the \(multilingual ? "v3" : "v2") vocabulary, so this is not \(model.rawValue)")
            }
        }
    }

    // MARK: - Import

    /// Copy a downloaded folder into the store, or throw and change nothing.
    ///
    /// Only the files on the model's own list are copied — the folder is
    /// never enumerated, so nothing in it can name its own destination — and
    /// only plain files reached without following a link. They are hashed as
    /// they are copied into a staging folder, checked there, and moved into
    /// place in one rename. A copy that stops halfway leaves the previous
    /// model, or the previous absence of one, exactly as it was.
    @discardableResult
    func importModel(
        from source: URL, as wanted: LocalModel? = nil, allowUnpinned: Bool = false
    ) throws -> LocalModelReceipt {
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: source.path, isDirectory: &isDirectory),
            isDirectory.boolValue
        else { throw LocalModelProblem.notAFolder(source.path) }
        guard let model = wanted ?? LocalModel.detect(in: source) else {
            throw LocalModelProblem.unrecognisedFolder(source.path)
        }
        try Self.shape(of: model, in: source)

        let fm = FileManager.default
        let staging = root.appendingPathComponent(".staging-\(UUID().uuidString)", isDirectory: true)
        let staged = staging.appendingPathComponent(model.folder, isDirectory: true)
        defer { try? fm.removeItem(at: staging) }

        let entries: [LocalModelReceipt.Entry]
        do {
            try fm.createDirectory(at: staged, withIntermediateDirectories: true)
            entries = try Self.copy(model, from: source, to: staged)
        } catch let problem as LocalModelProblem {
            throw problem
        } catch {
            throw LocalModelProblem.copyFailed(model, error.localizedDescription)
        }
        try Self.checkParameters(of: model, in: staged)

        let differing = Self.differences(between: entries, and: model.pin)
        guard differing.isEmpty || allowUnpinned else {
            throw LocalModelProblem.notThisRevision(model, differing)
        }
        let receipt = LocalModelReceipt(
            model: model.rawValue,
            revision: differing.isEmpty ? model.pin.revision : nil,
            importedAt: ISO8601DateFormatter().string(from: Date()),
            files: entries)
        do {
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            try encoder.encode(receipt).write(to: staged.appendingPathComponent(LocalModelReceipt.name))
            try install(staged, as: model)
        } catch {
            throw LocalModelProblem.copyFailed(model, error.localizedDescription)
        }
        return receipt
    }

    /// Copy the listed files, hashing what is actually written.
    private static func copy(
        _ model: LocalModel, from source: URL, to staged: URL
    ) throws -> [LocalModelReceipt.Entry] {
        let fm = FileManager.default
        var entries: [LocalModelReceipt.Entry] = []
        for path in model.requiredPaths + model.optionalPaths {
            // Asked again at the moment of copying: the folder is somebody
            // else's, and it may not be what `shape` saw a moment ago.
            guard case .regular = state(of: path, in: source) else {
                if model.requiredPaths.contains(path) { throw LocalModelProblem.notARegularFile(model, path) }
                continue
            }
            let destination = staged.appendingPathComponent(path)
            try fm.createDirectory(
                at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
            let (size, digest) = try copyFile(
                model, path, from: source.appendingPathComponent(path), to: destination)
            entries.append(.init(path: path, size: size, sha256: digest))
        }
        return entries
    }

    private static func copyFile(
        _ model: LocalModel, _ path: String, from: URL, to: URL
    ) throws -> (Int64, String) {
        // O_NOFOLLOW closes the gap between checking the last component and
        // opening it.
        let descriptor = open(from.path, O_RDONLY | O_NOFOLLOW)
        guard descriptor >= 0 else { throw LocalModelProblem.notARegularFile(model, path) }
        let input = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        defer { try? input.close() }
        guard FileManager.default.createFile(atPath: to.path, contents: nil) else {
            throw LocalModelProblem.copyFailed(model, "cannot write \(to.path)")
        }
        let output = try FileHandle(forWritingTo: to)
        defer { try? output.close() }

        var hasher = SHA256()
        var size: Int64 = 0
        while let chunk = try input.read(upToCount: 1 << 20), !chunk.isEmpty {
            size += Int64(chunk.count)
            guard size <= largestFile else { throw LocalModelProblem.tooLarge(model, path) }
            hasher.update(data: chunk)
            try output.write(contentsOf: chunk)
        }
        return (size, hasher.finalize().map { String(format: "%02x", $0) }.joined())
    }

    /// The copied files that are not what the pinned revision says they are.
    /// A pinned file that was not copied only counts when it is a required
    /// one, and `shape` has already refused those.
    static func differences(between entries: [LocalModelReceipt.Entry], and pin: LocalModelPin) -> [String] {
        let pinned = Dictionary(uniqueKeysWithValues: pin.files.map { ($0.path, $0) })
        return entries.compactMap { entry in
            guard let expected = pinned[entry.path] else { return entry.path }
            return expected.size == entry.size && expected.sha256 == entry.sha256 ? nil : entry.path
        }
    }

    /// Swap the staged copy in. The model being replaced is moved aside
    /// first and put back if the swap fails.
    private func install(_ staged: URL, as model: LocalModel) throws {
        let fm = FileManager.default
        let destination = directory(for: model)
        let aside = root.appendingPathComponent(".replaced-\(UUID().uuidString)", isDirectory: true)
        let replacing = fm.fileExists(atPath: destination.path)
        if replacing { try fm.moveItem(at: destination, to: aside) }
        do {
            try fm.moveItem(at: staged, to: destination)
        } catch {
            if replacing { try? fm.moveItem(at: aside, to: destination) }
            throw error
        }
        if replacing { try? fm.removeItem(at: aside) }
    }

    // MARK: - Is it still what was imported

    func receipt(for model: LocalModel) -> LocalModelReceipt? {
        let url = directory(for: model).appendingPathComponent(LocalModelReceipt.name)
        guard case .regular = Self.state(of: LocalModelReceipt.name, in: directory(for: model)),
            let data = try? Data(contentsOf: url),
            let receipt = try? JSONDecoder().decode(LocalModelReceipt.self, from: data),
            receipt.model == model.rawValue
        else { return nil }
        return receipt
    }

    /// The check every load runs first. A model with no receipt was not put
    /// here by `import` and is treated as not installed, however complete it
    /// looks; one whose files no longer have the sizes that were imported is
    /// refused. Sizes only, so it costs a few `lstat` calls per meeting.
    @discardableResult
    func ready(_ model: LocalModel) throws -> LocalModelReceipt {
        guard let receipt = receipt(for: model) else { throw LocalModelProblem.notInstalled(model) }
        let recorded = Set(receipt.files.map(\.path))
        let unrecorded = model.requiredPaths.filter { !recorded.contains($0) }
        guard unrecorded.isEmpty else { throw LocalModelProblem.changedSinceImport(model, unrecorded) }
        let changed = receipt.files.filter {
            Self.state(of: $0.path, in: directory(for: model)) != .regular($0.size)
        }
        guard changed.isEmpty else {
            throw LocalModelProblem.changedSinceImport(model, changed.map(\.path))
        }
        return receipt
    }

    /// `ready`, and then every byte: the installed files are hashed again
    /// and compared with what was imported.
    @discardableResult
    func verify(_ model: LocalModel) throws -> LocalModelReceipt {
        let receipt = try ready(model)
        let changed = receipt.files.filter {
            let url = directory(for: model).appendingPathComponent($0.path)
            return (try? Self.sha256(of: url)) != $0.sha256
        }
        guard changed.isEmpty else {
            throw LocalModelProblem.changedSinceImport(model, changed.map(\.path))
        }
        return receipt
    }

    /// One line for `doctor` and `models status`.
    func summary(of model: LocalModel) -> (installed: Bool, line: String) {
        do {
            let receipt = try ready(model)
            let which = receipt.revision.map { "revision \($0.prefix(12))" }
                ?? "unpinned files, imported with --allow-unpinned"
            return (true, "\(model.repository) — \(which), imported \(receipt.importedAt)")
        } catch {
            return (false, "\(error)")
        }
    }
}
