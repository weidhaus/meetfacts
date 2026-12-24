import CryptoKit
import Foundation

/// The speech and speaker models Meetfacts loads, and where it loads them
/// from: a folder of its own that only `importModel` writes to.
///
/// Meetfacts used to let FluidAudio fetch these from Hugging Face the first
/// time they were needed. It no longer does (WEI-410). The person either
/// presses Download in Settings › Models (`LocalModelDownload`), or
/// downloads the files themselves and imports the folder; both end in
/// `importModel`, and from then on the app reads its own copy and nothing
/// else. A model that is missing, half-copied or altered is an error with
/// instructions attached, never a reason to go and get another one.
///
/// Nothing in this file touches the network, FluidAudio or Core ML, which is
/// what lets `selftest` drive every refusal below with a few synthetic bytes.
enum LocalModel: String, CaseIterable, Sendable {
    case parakeetV3 = "parakeet-v3"
    case parakeetV2 = "parakeet-v2"
    case cohereNano = "cohere-nano"
    case diarization

    /// The folder name FluidAudio's loaders look for: the publisher's
    /// repository name without its "-coreml" suffix.
    var folder: String {
        switch self {
        case .parakeetV3: return "parakeet-tdt-0.6b-v3"
        case .parakeetV2: return "parakeet-tdt-0.6b-v2"
        case .cohereNano: return "cohere-transcribe-2.0-nano"
        case .diarization: return "speaker-diarization"
        }
    }

    var repository: String { "FluidInference/\(folder)-coreml" }

    /// Where the files are in the repository, when not at its top: Nano's
    /// publisher keeps an INT8 and an FP16 export side by side, and this is
    /// the FP16 one. Its README stays at the top.
    var subfolder: String? { self == .cohereNano ? "f16" : nil }

    /// `path`, one of this model's files, as the repository names it.
    func remotePath(_ path: String) -> String {
        guard let subfolder, !attribution.contains(path) else { return path }
        return "\(subfolder)/\(path)"
    }

    var title: String {
        switch self {
        case .parakeetV3: return "Parakeet TDT 0.6B v3 speech models"
        case .parakeetV2: return "Parakeet TDT 0.6B v2 speech models"
        case .cohereNano: return "Cohere Transcribe 2.0 Nano speech models"
        case .diarization: return "speaker diarization models"
        }
    }

    var approximateSize: String {
        switch self {
        case .parakeetV3: return "~480 MB"
        case .parakeetV2: return "~465 MB"
        case .cohereNano: return "~943 MB"
        case .diarization: return "~22 MB"
        }
    }

    var licence: String { self == .cohereNano ? "Apache 2.0" : "CC BY 4.0" }

    /// The compiled Core ML models this one is made of.
    var bundles: [String] {
        switch self {
        case .parakeetV3:
            return ["Preprocessor.mlmodelc", "Encoder.mlmodelc", "Decoder.mlmodelc", "JointDecisionv3.mlmodelc"]
        case .parakeetV2:
            return ["Preprocessor.mlmodelc", "Encoder.mlmodelc", "Decoder.mlmodelc", "JointDecision.mlmodelc"]
        case .cohereNano:
            // The decoder that takes the cross-attention K/V from
            // `cohere_cross_kv`, and the word timing heads beside an encoder
            // that feeds them.
            return ["cohere_encoder_v3.mlmodelc", "cohere_decoder_cache_external_v5.mlmodelc",
                    "cohere_cross_kv.mlmodelc", "cohere_alignment_head.mlmodelc"]
        case .diarization:
            return ["Segmentation.mlmodelc", "FBank.mlmodelc", "Embedding.mlmodelc", "PldaRho.mlmodelc"]
        }
    }

    /// The JSON file each model needs beside its compiled models, and that
    /// says what kind of model it is (`checkParameters`).
    var parameters: String {
        switch self {
        case .parakeetV3, .parakeetV2: return "parakeet_vocab.json"
        case .cohereNano: return "vocab.json"
        case .diarization: return "plda-parameters.json"
        }
    }

    /// Other plain files it cannot load without: Nano's word timing heads
    /// read the transcript through a tokenizer of their own.
    var extraFiles: [String] { self == .cohereNano ? ["alignment_tokenizer.json"] : [] }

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
        bundles.flatMap { bundle in Self.bundleRequired.map { "\(bundle)/\($0)" } } + [parameters] + extraFiles
    }

    /// Files that are copied when present and not missed when absent.
    var optionalPaths: [String] {
        bundles.flatMap { bundle in Self.bundleOptional.map { "\(bundle)/\($0)" } } + attribution
    }

    /// Which model a downloaded folder holds, judged by what is in it. The v3
    /// repository also carries an older `JointDecision.mlmodelc`, so v3 is
    /// asked about first.
    static func detect(in folder: HeldFolder) -> LocalModel? {
        if folder.hasFolder("Segmentation.mlmodelc") { return .diarization }
        if folder.hasFolder("cohere_decoder_cache_external_v5.mlmodelc") { return .cohereNano }
        if folder.hasFolder("JointDecisionv3.mlmodelc") { return .parakeetV3 }
        if folder.hasFolder("JointDecision.mlmodelc") { return .parakeetV2 }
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
    case linkedFolder(String)
    case unrecognisedFolder(String)
    case missing(LocalModel, [String])
    case notARegularFile(LocalModel, String)
    case empty(LocalModel, String)
    case tooLarge(LocalModel, String)
    case malformed(LocalModel, String, String)
    case notThisRevision(LocalModel, [String])
    case changedSinceImport(LocalModel, [String])
    case anotherRevision(LocalModel, String)
    case copyFailed(LocalModel, String)
    case setAside(LocalModel, String, String)
    case loadFailed(LocalModel, String)
    case downloadFailed(LocalModel, String)
    /// A download stopped for something the person can fix (`DownloadTrouble`).
    case cannotDownload(LocalModel, DownloadTrouble)

    /// Where the person goes next, in the app or in Terminal.
    static let guide = "Download them in Meetfacts under Settings › Models, or run `meetfacts models guide` for the steps."

    var description: String {
        switch self {
        case .notInstalled(let model):
            return "the \(model.title) are not installed. Meetfacts only downloads models when you ask it to. "
                + "\(Self.guide) Your recording is kept and is transcribed once the models are there."
        case .notAFolder(let path):
            return "\(path) is not a folder. Give `meetfacts models import` the folder the model files are in."
        case .linkedFolder(let path):
            return "\(path) is a link to a folder, and Meetfacts does not look through links. "
                + "Give `meetfacts models import` the folder itself."
        case .unrecognisedFolder(let path):
            return "\(path) does not look like a supported model folder: it has none of Segmentation.mlmodelc, "
                + "cohere_decoder_cache_external_v5.mlmodelc, JointDecisionv3.mlmodelc or JointDecision.mlmodelc. "
                + "\(Self.guide)"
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
                + "(\(paths.joined(separator: ", "))). Download or import them again. \(Self.guide)"
        case .anotherRevision(let model, let revision):
            return "the installed \(model.title) were imported as revision \(revision.prefix(12)), and this "
                + "version of Meetfacts loads revision \(model.pin.revision.prefix(12)). Download that "
                + "revision again. \(Self.guide)"
        case .copyFailed(let model, let why):
            return "could not copy the \(model.title): \(why). Nothing was installed or replaced."
        case .setAside(let model, let path, let why):
            return "could not replace the \(model.title): \(why). The copy that was installed could not be "
                + "put back and is now in \(path), so the models count as not installed. Install them again; "
                + "after that the set-aside folder can be deleted."
        case .loadFailed(let model, let why):
            return "the installed \(model.title) would not load: \(why). Meetfacts will not fetch "
                + "replacements on its own. Verify them under Settings › Models (or `meetfacts models verify`), "
                + "and download them again if it reports damage."
        case .downloadFailed(let model, let why):
            return "could not download the \(model.title) from Hugging Face: \(why). "
                + "Nothing was installed or replaced."
        case .cannotDownload(_, .offline):
            return "this Mac is offline. Connect it to the internet, then try again."
        case .cannotDownload(_, .noAnswer):
            return "Hugging Face didn’t answer. Try again in a moment."
        case .cannotDownload(let model, .diskFull):
            return "there is not enough free space on this Mac for the \(model.title): they need about "
                + "\(ByteCountFormatter.string(fromByteCount: DownloadTrouble.room(for: model), countStyle: .file)) "
                + "while they install. Free some up, then try again."
        case .cannotDownload(let model, .notAllowed):
            return "Meetfacts isn’t allowed to save the \(model.title) in "
                + "~/Library/Application Support/Meetfacts. Check that you can write to that folder, then try again."
        }
    }
}

/// What was imported, written beside it. Every load hashes the installed
/// files and compares them with this, and a receipt that names a revision is
/// compared with the list compiled into the app as well. It is a record, not
/// a signature: whoever can rewrite the models can rewrite this file too, and
/// only the compiled list stands against that — which is the difference
/// between a pinned import and an `--allow-unpinned` one.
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
    /// Larger than the largest supported file (Nano's 717 MB encoder weights)
    /// and small enough that a wrong folder cannot fill the disk.
    static let largestFile: Int64 = 1 << 30

    let root: URL
    /// How `install` moves folders; only a check passes anything else.
    var moves = Moves.real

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

    /// The required files that are absent, then the first one that is there
    /// but unusable. Cheap: nothing is read.
    static func shape(of model: LocalModel, in folder: HeldFolder) throws {
        var missing: [String] = []
        for path in model.requiredPaths {
            switch folder.state(of: path) {
            case .absent: missing.append(path)
            case .irregular: throw LocalModelProblem.notARegularFile(model, path)
            case .regular(let size):
                if size == 0 { throw LocalModelProblem.empty(model, path) }
                if size > largestFile { throw LocalModelProblem.tooLarge(model, path) }
            }
        }
        guard missing.isEmpty else { throw LocalModelProblem.missing(model, missing) }
        for path in model.optionalPaths {
            switch folder.state(of: path) {
            case .absent: continue
            case .irregular: throw LocalModelProblem.notARegularFile(model, path)
            case .regular(let size):
                if size > largestFile { throw LocalModelProblem.tooLarge(model, path) }
            }
        }
    }

    static func sha256(of path: String, in folder: HeldFolder) -> String? {
        guard let handle = folder.file(path).handle else { return nil }
        defer { try? handle.close() }
        var hasher = SHA256()
        // A pool per chunk: `read(upToCount:)` hands back autoreleased
        // buffers, so on a thread whose pool is not drained meanwhile (a
        // command's main thread) hashing the speech model kept all 480 MB of
        // it alive, beside the model the hash was checking.
        while let chunk = autoreleasepool(invoking: { try? handle.read(upToCount: 1 << 20) }), !chunk.isEmpty {
            hasher.update(data: chunk)
        }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }

    // MARK: - Is it the right kind of thing

    /// The JSON beside the compiled models has to be the JSON that model
    /// needs. This is also what tells a v2 folder from a v3 one once the
    /// file names agree: the vocabularies are not the same size.
    static func checkParameters(of model: LocalModel, in folder: HeldFolder) throws {
        let path = model.parameters
        guard let data = folder.contents(of: path),
            let json = try? JSONSerialization.jsonObject(with: data)
        else { throw LocalModelProblem.malformed(model, path, "it is not JSON") }

        switch model {
        case .diarization:
            guard psi(in: json) != nil else {
                throw LocalModelProblem.malformed(model, path, "it has no PLDA psi tensor")
            }
        case .parakeetV3, .parakeetV2, .cohereNano:
            guard let vocabulary = json as? [String: String], !vocabulary.isEmpty,
                vocabulary.keys.allSatisfy({ Int($0) != nil })
            else { throw LocalModelProblem.malformed(model, path, "it is not a token vocabulary") }
            guard model != .cohereNano else { return }
            // v2 has about a thousand tokens and v3 about eight thousand.
            let multilingual = vocabulary.count >= 4096
            guard multilingual == (model == .parakeetV3) else {
                throw LocalModelProblem.malformed(
                    model, path,
                    "it is the \(multilingual ? "v3" : "v2") vocabulary, so this is not \(model.rawValue)")
            }
        }
    }

    /// The PLDA psi vector in a decoded `plda-parameters.json`: little-endian
    /// 32-bit floats, base64 — the layout FluidAudio's own loader reads.
    private static func psi(in json: Any) -> [Double]? {
        guard let root = json as? [String: Any],
            let tensors = root["tensors"] as? [String: Any],
            let psi = tensors["psi"] as? [String: Any],
            let encoded = psi["data_base64"] as? String,
            let decoded = Data(base64Encoded: encoded, options: [.ignoreUnknownCharacters])
        else { return nil }
        let count = decoded.count / MemoryLayout<Float>.size
        guard count > 0 else { return nil }
        var floats = [Float](repeating: 0, count: count)
        _ = floats.withUnsafeMutableBytes { decoded.copyBytes(to: $0) }
        return floats.map(Double.init)
    }

    /// The speaker models' PLDA parameters, read from the imported copy and
    /// from nowhere else. FluidAudio's own loader looks beside the model
    /// folder first, at a file `import` never wrote and nothing checks; the
    /// diarizer is handed this instead, so that file is never opened.
    func pldaPsi() throws -> [Double] {
        let model = LocalModel.diarization
        guard let held = HeldFolder(root),
            let data = held.contents(of: "\(model.folder)/\(model.parameters)"),
            let json = try? JSONSerialization.jsonObject(with: data),
            let psi = Self.psi(in: json)
        else { throw LocalModelProblem.changedSinceImport(model, [model.parameters]) }
        return psi
    }

    // MARK: - Import

    /// Copy a downloaded folder into the store, or throw and change nothing.
    ///
    /// Only the files on the model's own list are copied — the folder is
    /// never enumerated, so nothing in it can name its own destination — and
    /// only plain files reached without following a link. The folder is
    /// opened once and held, so what is checked and what is copied are the
    /// same folder even if its path is pointed somewhere else meanwhile. The
    /// files are hashed as they are copied into a private staging folder,
    /// checked there, and put in place in one step. A copy that stops
    /// halfway leaves the previous model, or the previous absence of one,
    /// exactly as it was.
    @discardableResult
    func importModel(
        from source: URL, as wanted: LocalModel? = nil, allowUnpinned: Bool = false
    ) throws -> LocalModelReceipt {
        var info = stat()
        guard lstat(source.path, &info) == 0 else { throw LocalModelProblem.notAFolder(source.path) }
        guard info.st_mode & S_IFMT != S_IFLNK else { throw LocalModelProblem.linkedFolder(source.path) }
        guard let held = HeldFolder(source) else { throw LocalModelProblem.notAFolder(source.path) }
        guard let model = wanted ?? LocalModel.detect(in: held) else {
            throw LocalModelProblem.unrecognisedFolder(source.path)
        }
        try Self.shape(of: model, in: held)

        let fm = FileManager.default
        try? fm.createDirectory(at: root, withIntermediateDirectories: true)
        // One import at a time, by a lock on the store folder itself.
        guard let lock = HeldFolder(root), lock.lock() else {
            throw LocalModelProblem.copyFailed(
                model, "\(root.path) is not a folder Meetfacts can use to keep models in (a link is refused)")
        }
        defer { lock.unlock() }
        let staging = root.appendingPathComponent(".staging-\(UUID().uuidString)", isDirectory: true)
        let staged = staging.appendingPathComponent(model.folder, isDirectory: true)
        defer { try? fm.removeItem(at: staging) }

        let entries: [LocalModelReceipt.Entry]
        do {
            try fm.createDirectory(
                at: staging, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
            try fm.createDirectory(at: staged, withIntermediateDirectories: false)
            entries = try Self.copy(model, from: held, to: staged)
        } catch let problem as LocalModelProblem {
            throw problem
        } catch {
            throw LocalModelProblem.copyFailed(model, error.localizedDescription)
        }
        guard let copied = HeldFolder(staged) else {
            throw LocalModelProblem.copyFailed(model, "the staged copy went missing")
        }
        try Self.checkParameters(of: model, in: copied)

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
        } catch let problem as LocalModelProblem {
            throw problem
        } catch {
            throw LocalModelProblem.copyFailed(model, error.localizedDescription)
        }
        return receipt
    }

    /// Copy the listed files, hashing what is actually written.
    private static func copy(
        _ model: LocalModel, from source: HeldFolder, to staged: URL
    ) throws -> [LocalModelReceipt.Entry] {
        let fm = FileManager.default
        var entries: [LocalModelReceipt.Entry] = []
        for path in model.requiredPaths + model.optionalPaths {
            // Opened, not asked about and then opened: the descriptor is the
            // file that was found to be a plain one.
            guard let input = source.file(path).handle else {
                if model.requiredPaths.contains(path) { throw LocalModelProblem.notARegularFile(model, path) }
                continue
            }
            defer { try? input.close() }
            let destination = staged.appendingPathComponent(path)
            try fm.createDirectory(
                at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
            let (size, digest) = try copyFile(model, path, from: input, to: destination)
            entries.append(.init(path: path, size: size, sha256: digest))
        }
        return entries
    }

    /// One file, as a clone where the volume can make one (APFS, the same
    /// volume): HoldFn's 480 MB copy then shares its blocks rather than
    /// existing twice. Hashed as read back from the clone, which is what is
    /// installed; anywhere else, copied and hashed as written. `clone` is
    /// false only in a check.
    static func copyFile(
        _ model: LocalModel, _ path: String, from input: FileHandle, to: URL, clone: Bool = true
    ) throws -> (Int64, String) {
        var info = stat()
        if fstat(input.fileDescriptor, &info) == 0, Int64(info.st_size) > largestFile {
            throw LocalModelProblem.tooLarge(model, path)
        }
        if clone, Self.clone(input, to: to) {
            guard let copy = FileHandle(forReadingAtPath: to.path) else {
                throw LocalModelProblem.copyFailed(model, "cannot read \(to.path)")
            }
            defer { try? copy.close() }
            // Its own mode, not the source's: the source may be anyone's.
            fchmod(copy.fileDescriptor, 0o644)
            return try digest(model, path, reading: copy, writing: nil)
        }
        // A new file or nothing: never written through something already there.
        let descriptor = open(to.path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW, 0o644)
        guard descriptor >= 0 else { throw LocalModelProblem.copyFailed(model, "cannot write \(to.path)") }
        let output = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        defer { try? output.close() }
        return try digest(model, path, reading: input, writing: output)
    }

    /// Clone the file `input` is open on to `to`, a new file — never over
    /// one already there. False where the volume can't.
    static func clone(_ input: FileHandle, to: URL) -> Bool {
        fclonefileat(input.fileDescriptor, AT_FDCWD, to.path, UInt32(CLONE_NOFOLLOW)) == 0
    }

    /// Size and SHA-256 of what `input` holds, written on to `output` if given.
    private static func digest(
        _ model: LocalModel, _ path: String, reading input: FileHandle, writing output: FileHandle?
    ) throws -> (Int64, String) {
        var hasher = SHA256()
        var size: Int64 = 0
        // A pool per chunk, as in `sha256(of:in:)`.
        while let chunk = try autoreleasepool(invoking: { try input.read(upToCount: 1 << 20) }), !chunk.isEmpty {
            size += Int64(chunk.count)
            guard size <= largestFile else { throw LocalModelProblem.tooLarge(model, path) }
            hasher.update(data: chunk)
            try output?.write(contentsOf: chunk)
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

    /// The two moves `install` is made of, each answering 0 or the `errno`
    /// it failed with, so a check can make either of them fail.
    struct Moves: Sendable {
        var exchange: @Sendable (_ one: URL, _ other: URL) -> Int32
        var rename: @Sendable (_ from: URL, _ to: URL) -> Int32

        static let real = Moves(
            exchange: { one, other in
                #if canImport(Darwin)
                return renamex_np(one.path, other.path, UInt32(RENAME_SWAP)) == 0 ? 0 : errno
                #else
                return ENOTSUP
                #endif
            },
            rename: { from, to in
                Foundation.rename(from.path, to.path) == 0 ? 0 : errno
            })
    }

    /// What `exchange` fails with on a volume that cannot do it at all.
    /// Nothing else is taken to mean that.
    private static func cannotExchange(_ code: Int32) -> Bool {
        code == ENOTSUP || code == EOPNOTSUPP
    }

    private static func reason(_ code: Int32) -> String {
        String(cString: strerror(code))
    }

    /// Put the staged copy in place. When a model is being replaced the two
    /// folders change places in one step, so there is no moment at which the
    /// model is absent; the old one leaves with the staging folder.
    private func install(_ staged: URL, as model: LocalModel) throws {
        let destination = directory(for: model)
        let exchanged = moves.exchange(staged, destination)
        if exchanged == 0 { return }
        var info = stat()
        guard lstat(destination.path, &info) == 0 else {
            // Nothing to replace.
            let moved = moves.rename(staged, destination)
            guard moved == 0 else { throw LocalModelProblem.copyFailed(model, Self.reason(moved)) }
            return
        }
        // Any other failure is left as a failure: what is installed stays.
        guard Self.cannotExchange(exchanged) else {
            throw LocalModelProblem.copyFailed(
                model, "the installed copy could not be exchanged for the new one (\(Self.reason(exchanged)))")
        }
        // A volume that cannot exchange two folders (not APFS): move the old
        // one aside and put it back if the new one does not go in. This is
        // not atomic. A crash between the two moves, or a failure to put the
        // old one back, leaves the model "not installed" and the old copy
        // in `.replaced-…`; importing again repairs it.
        let aside = root.appendingPathComponent(".replaced-\(UUID().uuidString)", isDirectory: true)
        let away = moves.rename(destination, aside)
        guard away == 0 else { throw LocalModelProblem.copyFailed(model, Self.reason(away)) }
        let moved = moves.rename(staged, destination)
        guard moved == 0 else {
            guard moves.rename(aside, destination) == 0 else {
                throw LocalModelProblem.setAside(model, aside.path, Self.reason(moved))
            }
            throw LocalModelProblem.copyFailed(model, Self.reason(moved))
        }
        try? FileManager.default.removeItem(at: aside)
    }

    /// Delete an installed model, under the import lock so it cannot land
    /// in the middle of an import's swap. Moved aside in one step first, so
    /// a delete that stops halfway leaves "not installed", not a model with
    /// some of its files gone.
    func remove(_ model: LocalModel) throws {
        guard let lock = HeldFolder(root), lock.lock() else { return }
        defer { lock.unlock() }
        let aside = root.appendingPathComponent(".removed-\(UUID().uuidString)", isDirectory: true)
        guard Foundation.rename(directory(for: model).path, aside.path) == 0 else {
            let code = errno
            if code == ENOENT { return }
            throw POSIXError(POSIXErrorCode(rawValue: code) ?? .EIO)
        }
        try FileManager.default.removeItem(at: aside)
    }

    /// The leftovers of this store's own work, removed at launch: an
    /// import's `.staging-…`, a replace's `.replaced-…` and a delete's
    /// `.removed-…`, each in use only under the store's lock, and a
    /// download's `.download-…` untouched for a day. Up to 460 MB each, and
    /// nothing removed them. Only these names, only real folders, and
    /// nothing while an import or a delete holds the lock, in this process
    /// or another. A `.replaced-…` goes only once the model in it is
    /// installed and whole (`ready`): a replace that stopped between its two
    /// moves left it the model's only copy. Returns what it removed, and logs it.
    @discardableResult
    func sweepLeftovers(now: Date = Date()) -> [String] {
        guard let lock = HeldFolder(root), lock.tryLock() else { return [] }
        defer { lock.unlock() }
        let fm = FileManager.default
        var removed: [String] = []
        for name in (try? fm.contentsOfDirectory(atPath: root.path)) ?? [] {
            let entry = root.appendingPathComponent(name, isDirectory: true)
            var info = stat()
            guard lstat(entry.path, &info) == 0, info.st_mode & S_IFMT == S_IFDIR else { continue }
            let locked = [".staging-", ".removed-"].contains { name.hasPrefix($0) }
                || (name.hasPrefix(".replaced-") && HeldFolder(entry).flatMap(LocalModel.detect(in:)).map { (try? ready($0)) != nil } == true)
            let stale = name.hasPrefix(".download-") && Self.newest(in: entry).map { now.timeIntervalSince($0) > 86_400 } == true
            guard locked || stale, (try? fm.removeItem(at: entry)) != nil else { continue }
            removed.append(name)
        }
        if !removed.isEmpty {
            logError(Data(
                "models: removed what imports and downloads left in \(root.path): \(removed.joined(separator: ", "))\n".utf8))
        }
        return removed
    }

    /// The latest change to `folder` or anything in it.
    private static func newest(in folder: URL) -> Date? {
        let key = URLResourceKey.contentModificationDateKey
        let inside = FileManager.default.enumerator(at: folder, includingPropertiesForKeys: [key])?.allObjects as? [URL] ?? []
        return ([folder] + inside).compactMap { try? $0.resourceValues(forKeys: [key]).contentModificationDate }.max()
    }

    // MARK: - Is it still what was imported

    private func receipt(for model: LocalModel, in held: HeldFolder) -> LocalModelReceipt? {
        guard let data = held.contents(of: "\(model.folder)/\(LocalModelReceipt.name)"),
            let receipt = try? JSONDecoder().decode(LocalModelReceipt.self, from: data),
            receipt.model == model.rawValue
        else { return nil }
        return receipt
    }

    func receipt(for model: LocalModel) -> LocalModelReceipt? {
        HeldFolder(root).flatMap { receipt(for: model, in: $0) }
    }

    /// A model with no receipt was not put here by `import` and is treated as
    /// not installed, however complete it looks. One whose receipt names a
    /// file outside the model's own list, or whose files no longer have the
    /// sizes that were imported, is refused. The store folder and the model
    /// folder are opened without following a link, like everything in them.
    private func sized(_ model: LocalModel, in held: HeldFolder) throws -> LocalModelReceipt {
        guard let receipt = receipt(for: model, in: held) else { throw LocalModelProblem.notInstalled(model) }
        let listed = Set(model.requiredPaths + model.optionalPaths)
        let recorded = receipt.files.map(\.path)
        let unlisted = recorded.filter { !listed.contains($0) }
        guard unlisted.isEmpty, Set(recorded).count == recorded.count else {
            throw LocalModelProblem.changedSinceImport(model, unlisted.isEmpty ? [LocalModelReceipt.name] : unlisted)
        }
        let unrecorded = model.requiredPaths.filter { !recorded.contains($0) }
        guard unrecorded.isEmpty else { throw LocalModelProblem.changedSinceImport(model, unrecorded) }
        let changed = receipt.files.filter { held.state(of: "\(model.folder)/\($0.path)") != .regular($0.size) }
        guard changed.isEmpty else {
            throw LocalModelProblem.changedSinceImport(model, changed.map(\.path))
        }
        return receipt
    }

    /// Is a model installed, by receipt and file sizes. For `doctor` and
    /// `models status`, which are asked often and load nothing; it is not
    /// what a load relies on.
    @discardableResult
    func ready(_ model: LocalModel) throws -> LocalModelReceipt {
        guard let held = HeldFolder(root) else { throw LocalModelProblem.notInstalled(model) }
        return try sized(model, in: held)
    }

    /// The check every load runs first, and `models verify`: `ready`, and
    /// then every byte. The installed files are hashed and compared with
    /// the receipt, and when the receipt names a revision, with the revision
    /// compiled into this build as well. About a second for the speech model.
    ///
    /// No receipt is authenticated. It sits beside the files, and it is the
    /// receipt that says whether an import was pinned, so this catches files
    /// that changed under an unchanged receipt and nothing more: whoever can
    /// rewrite both, including rewriting a pinned receipt as an unpinned
    /// one, gets past it.
    ///
    /// Core ML then opens the files by path, so this is a statement about
    /// the files a moment before the load, not about the load itself.
    @discardableResult
    func verify(_ model: LocalModel) throws -> LocalModelReceipt {
        guard let held = HeldFolder(root) else { throw LocalModelProblem.notInstalled(model) }
        let receipt = try sized(model, in: held)
        let changed = receipt.files.filter {
            Self.sha256(of: "\(model.folder)/\($0.path)", in: held) != $0.sha256
        }
        guard changed.isEmpty else {
            throw LocalModelProblem.changedSinceImport(model, changed.map(\.path))
        }
        if let revision = receipt.revision {
            guard revision == model.pin.revision else {
                throw LocalModelProblem.anotherRevision(model, revision)
            }
            let differing = Self.differences(between: receipt.files, and: model.pin)
            guard differing.isEmpty else { throw LocalModelProblem.changedSinceImport(model, differing) }
        }
        return receipt
    }

    /// One line for `doctor` and `models status`.
    func summary(of model: LocalModel) -> (installed: Bool, line: String) {
        do {
            let receipt = try ready(model)
            let which = receipt.revision.map { "revision \($0.prefix(12))" }
                ?? "unpinned files: the import record names no revision"
            return (true, "\(model.repository) — \(which), imported \(receipt.importedAt)")
        } catch {
            return (false, "\(error)")
        }
    }
}

/// A folder held open. Everything below it is reached one name at a time,
/// each opened relative to the last and never through a link, so a path
/// cannot be redirected by swapping a folder above the file for a link —
/// neither inside the folder nor, once it is held, above it. The folder
/// itself must not be a link either. Links further up the path it was opened
/// by are the system's own (`/tmp`, `/var`) and are followed, once.
final class HeldFolder {
    /// Receipts and parameter files are read whole; nothing read whole is
    /// expected to be larger than this.
    private static let largestWhole: Int64 = 16 << 20

    private let descriptor: Int32

    init?(_ url: URL) {
        let opened = open(url.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard opened >= 0 else { return nil }
        descriptor = opened
    }

    deinit { close(descriptor) }

    /// Wait for, and take, the right to change this folder.
    func lock() -> Bool {
        flock(descriptor, LOCK_EX) == 0
    }

    func unlock() {
        _ = flock(descriptor, LOCK_UN)
    }

    /// Take it only if nobody holds it now.
    func tryLock() -> Bool {
        flock(descriptor, LOCK_EX | LOCK_NB) == 0
    }

    /// Open the last name in `path` with `flags`, having walked to it.
    private func reach(_ path: String, _ flags: Int32) -> (state: LocalModelStore.FileState, descriptor: Int32) {
        let names = path.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
        guard let last = names.last, !names.contains(where: { $0.isEmpty || $0 == "." || $0 == ".." }) else {
            return (.irregular, -1)
        }
        var current = descriptor
        func step(_ name: String, _ flags: Int32) -> Int32 {
            let next = openat(current, name, flags | O_NOFOLLOW | O_CLOEXEC)
            let failure = errno
            if current != descriptor { close(current) }
            current = descriptor
            errno = failure
            return next
        }
        for name in names.dropLast() {
            let next = step(name, O_RDONLY | O_DIRECTORY)
            guard next >= 0 else { return (errno == ENOENT ? .absent : .irregular, -1) }
            current = next
        }
        let opened = step(last, flags)
        guard opened >= 0 else { return (errno == ENOENT ? .absent : .irregular, -1) }
        return (.regular(0), opened)
    }

    /// The plain file at `path`, open for reading, or why there is none.
    /// The size and kind are the opened file's own, not a second look at
    /// the name.
    func file(_ path: String) -> (state: LocalModelStore.FileState, handle: FileHandle?) {
        // O_NONBLOCK so that a pipe left where a file should be is refused
        // below instead of waited on.
        let reached = reach(path, O_RDONLY | O_NONBLOCK)
        guard reached.descriptor >= 0 else { return (reached.state, nil) }
        var info = stat()
        guard fstat(reached.descriptor, &info) == 0, info.st_mode & S_IFMT == S_IFREG else {
            close(reached.descriptor)
            return (.irregular, nil)
        }
        return (.regular(Int64(info.st_size)), FileHandle(fileDescriptor: reached.descriptor, closeOnDealloc: true))
    }

    func state(of path: String) -> LocalModelStore.FileState {
        let found = file(path)
        try? found.handle?.close()
        return found.state
    }

    func hasFolder(_ path: String) -> Bool {
        let reached = reach(path, O_RDONLY | O_DIRECTORY)
        guard reached.descriptor >= 0 else { return false }
        close(reached.descriptor)
        return true
    }

    func contents(of path: String) -> Data? {
        let found = file(path)
        guard let handle = found.handle, case .regular(let size) = found.state, size <= Self.largestWhole
        else { return nil }
        defer { try? handle.close() }
        return try? handle.readToEnd()
    }
}
