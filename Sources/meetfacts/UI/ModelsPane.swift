import AppKit
import SwiftUI

/// What Settings › Models starts: downloads, imports, checks and removals.
///
/// Owned by the app rather than by the sheet, so a download keeps going —
/// and keeps its progress bar — when Settings is closed and opened again,
/// and a second press cannot start a second copy of the same download.
@MainActor
@Observable
final class ModelInstaller {
    static let shared = ModelInstaller()

    struct Message {
        let text: String
        let isProblem: Bool
    }

    /// Told after a model is installed, so recordings that were waiting for
    /// it are transcribed now rather than at the next launch.
    @ObservationIgnored var onInstalled: () -> Void = {}

    private(set) var received: [LocalModel: Int64] = [:]
    private(set) var busy: Set<LocalModel> = []
    private(set) var messages: [LocalModel: Message] = [:]
    /// The last download of these failed: their button says Try Again.
    private(set) var failedDownloads: Set<LocalModel> = []
    private(set) var testLines: [String] = []
    private(set) var testing = false
    /// Bumped whenever the files on disk may have changed, so rows re-read them.
    private(set) var generation = 0
    @ObservationIgnored private var downloads: [LocalModel: Task<Result<String?, Error>, Never>] = [:]
    /// Downloads the welcome window started, which go again by themselves —
    /// once — when cut off by the network (`waitsForNetwork`).
    @ObservationIgnored private var retryWhenOnline: Set<LocalModel> = []
    @ObservationIgnored private var waitingForNetwork: Set<LocalModel> = []
    @ObservationIgnored private var retried: Set<LocalModel> = []
    @ObservationIgnored private lazy var networkReturn = DownloadRetry()

    private let store = LocalModelStore.standard

    /// `downloading` only for the selftest, which downloads nothing.
    init(downloading: [LocalModel: Int64] = [:]) {
        received = downloading
    }

    func isDownloading(_ model: LocalModel) -> Bool { received[model] != nil }

    /// `retryWhenOnline`: the welcome window's, which goes again once by
    /// itself if the network cuts it off; any other download of the model
    /// does not. A download that cannot fit is not started: it would fail
    /// minutes in, with the disk full for everything else as well. Nothing
    /// starts after Uninstall, which removed the models' folder.
    func download(_ model: LocalModel, retryWhenOnline: Bool = false) {
        guard downloads[model] == nil, !Uninstall.done else { return }
        waitingForNetwork.remove(model)
        failedDownloads.remove(model)
        if retryWhenOnline { self.retryWhenOnline.insert(model) } else { self.retryWhenOnline.remove(model) }
        if let available = Self.availableSpace(at: store.root), !DownloadTrouble.fits(model, available: available) {
            generation += 1
            failedDownloads.insert(model)
            messages[model] = Message(text: Self.sentence(LocalModelProblem.cannotDownload(model, .diskFull)), isProblem: true)
            return
        }
        messages[model] = nil
        received[model] = 0
        let store = store
        // Detached, and kept: cancelling a task does not reach a detached
        // one started inside it, so this is the one Cancel has to cancel.
        let work = Task.detached { () -> Result<String?, Error> in
            do {
                try await LocalModelDownload().install(model, into: store) { got, _ in
                    Task { @MainActor in ModelInstaller.shared.advance(model, to: got) }
                }
                return .success(nil)
            } catch {
                return .failure(error)
            }
        }
        downloads[model] = work
        Task {
            let outcome = await work.value
            downloads[model] = nil
            downloadEnded(model, outcome)
        }
    }

    /// Finished, and `onInstalled` told, while the model still counts as
    /// downloading; only then not. The other way round, a library row
    /// waiting for it read "Needs speech model" until the library next
    /// re-read whether the model was in.
    func downloadEnded(_ model: LocalModel, _ outcome: Result<String?, Error>) {
        finish(model, outcome, cancelled: "Download cancelled. Nothing was installed.")
        if case .failure(let error) = outcome, !(error is CancellationError) { failedDownloads.insert(model) }
        if case .failure(let error) = outcome,
            Self.waitsForNetwork(error, asked: retryWhenOnline.contains(model), retried: retried.contains(model)) {
            waitingForNetwork.insert(model)
            messages[model] = Message(text: Self.waitingText, isProblem: true)
            networkReturn.start { [weak self] in self?.backOnline() }
        }
        received[model] = nil
    }

    static let waitingText = "This Mac is offline. Meetfacts downloads them as soon as it is back online, or press Try Again."

    /// Whether a failed download goes again by itself when the Mac is back
    /// online: the network cut it off, the welcome window started it, and it
    /// has not gone again already. Pure.
    nonisolated static func waitsForNetwork(_ error: Error, asked: Bool, retried: Bool) -> Bool {
        guard asked, !retried, case .cannotDownload(_, .offline)? = error as? LocalModelProblem else { return false }
        return true
    }

    private func backOnline() {
        let models = waitingForNetwork
        waitingForNetwork = []
        for model in models where downloads[model] == nil {
            logError(Data("back online — downloading the \(model.title) again\n".utf8))
            retried.insert(model)
            download(model)
        }
    }

    /// Free space for `folder`, or the nearest folder above it that is there.
    /// Important usage counts what macOS would purge to make room.
    static func availableSpace(at folder: URL) -> Int64? {
        var url = folder
        while !FileManager.default.fileExists(atPath: url.path), url.path != "/" { url.deleteLastPathComponent() }
        return (try? url.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]))?
            .volumeAvailableCapacityForImportantUsage
    }

    /// Cancelled on purpose: it does not go again by itself either.
    func cancel(_ model: LocalModel) {
        retryWhenOnline.remove(model)
        waitingForNetwork.remove(model)
        downloads[model]?.cancel()
    }

    /// Progress arrives far more often than a bar can show; a megabyte at a
    /// time is plenty.
    private func advance(_ model: LocalModel, to got: Int64) {
        guard let shown = received[model], got - shown >= 1 << 20 else { return }
        received[model] = got
    }

    func importFolder(_ folder: URL, as model: LocalModel) {
        let store = store
        run(model) {
            try store.importModel(from: folder, as: model)
            return nil
        }
    }

    func verify(_ model: LocalModel) {
        let store = store
        run(model) {
            let receipt = try store.verify(model)
            return "Checked: all \(receipt.files.count) files are unchanged since they were installed."
        }
    }

    func remove(_ model: LocalModel) {
        let store = store
        run(model) {
            try store.remove(model)
            return "Removed."
        }
    }

    /// The same check as `meetfacts models check`: the macOS voice reads a
    /// sentence, and the installed models transcribe it.
    func runTest() {
        guard !testing else { return }
        testing = true
        testLines = []
        Task {
            let outcome: Result<[String], Error> = await Task.detached {
                do {
                    let clip = try ModelsCommand.Check.spoken()
                    defer { try? FileManager.default.removeItem(at: clip) }
                    return .success(try await ModelsCommand.Check.exercise(clip))
                } catch {
                    return .failure(error)
                }
            }.value
            testing = false
            switch outcome {
            case .success(let lines): testLines = lines
            case .failure(let error): testLines = ["✗ " + Self.sentence(error)]
            }
        }
    }

    /// `work` answers what to say, or nil for "installed".
    private func run(_ model: LocalModel, _ work: @escaping @Sendable () throws -> String?) {
        guard !busy.contains(model), downloads[model] == nil else { return }
        busy.insert(model)
        messages[model] = nil
        Task {
            let outcome: Result<String?, Error> = await Task.detached {
                Result { try work() }
            }.value
            busy.remove(model)
            finish(model, outcome, cancelled: nil)
        }
    }

    private func finish(_ model: LocalModel, _ outcome: Result<String?, Error>, cancelled: String?) {
        generation += 1
        switch outcome {
        case .success(let said?):
            messages[model] = Message(text: said, isProblem: false)
        case .success(nil):
            messages[model] = Message(text: "Installed. Every file matches the pinned revision.", isProblem: false)
            onInstalled()
        case .failure(let error) where error is CancellationError:
            messages[model] = cancelled.map { Message(text: $0, isProblem: false) }
        case .failure(let error):
            messages[model] = Message(text: Self.sentence(error), isProblem: true)
        }
    }

    /// A sentence the error carries, else the store's message, which starts
    /// in lower case to follow "✗ name:" in Terminal.
    nonisolated static func sentence(_ error: Error) -> String {
        let text = (error as? LocalizedError)?.errorDescription ?? "\(error)"
        return text.prefix(1).uppercased() + text.dropFirst()
    }
}

/// Settings › Models: which speech and speaker models are installed, and
/// the buttons that install, check and remove them — what `meetfacts models`
/// does in Terminal.
struct ModelsPane: View {
    private var installer: ModelInstaller { .shared }
    @State private var engine = Config.transcriptionEngine()
    @State private var diarization = Config.diarizationEnabled()
    @State private var removing: LocalModel?
    @State private var failure: SettingFailure?
    @State private var speechModels: [String] = []
    @State private var speechModel = Config.transcriptionModel() ?? ""
    @State private var speechStatus: String?
    @State private var speechLoading = false

    var body: some View {
        SettingsColumns {
            SettingsSection(title: "Speech", help: Self.speechHelp, failure: failure) {
                Picker(
                    "Speech model",
                    selection: $engine.saving(in: "Speech", $failure) {
                        try Config.setTranscription("engine", to: $0)
                    }
                ) {
                    Text("Fast · Parakeet v3, 25 European languages").tag("parakeet")
                    Text("Quality · Cohere 2 Nano, 14 languages").tag("cohere-nano")
                    Text("Parakeet v2 · English only").tag("parakeet-v2")
                    Text("oMLX server · other models and languages").tag("omlx")
                }
                .pickerStyle(.radioGroup)
                .labelsHidden()
                if engine == "cohere-nano" {
                    note("Slower than Parakeet, and more accurate. It recognises the language as it goes, so a meeting "
                        + "that switches language is written in both. The live transcript while you record comes from "
                        + "Parakeet v3 if it is installed; the transcript after you stop is Cohere’s.")
                }
                if engine == "omlx" {
                    Rule()
                    if speechLoading {
                        HStack(spacing: Studio.Space.s) {
                            ProgressView().controlSize(.small)
                            Text("Asking oMLX which speech models it serves…")
                                .font(.system(size: 12))
                                .foregroundStyle(Studio.textSecondary)
                        }
                    } else if let speechStatus {
                        Text(speechStatus)
                            .font(.system(size: 12))
                            .foregroundStyle(Studio.errorInk)
                            .fixedSize(horizontal: false, vertical: true)
                        Button("Try Again") { Task { await refreshSpeechModels() } }
                    } else if speechModels.isEmpty {
                        Text("oMLX serves no speech model. Add one in its dashboard.")
                            .font(.system(size: 12))
                            .foregroundStyle(Studio.textSecondary)
                            .fixedSize(horizontal: false, vertical: true)
                        Button("Try Again") { Task { await refreshSpeechModels() } }
                    } else {
                        Picker(
                            "Speech model on oMLX",
                            selection: Binding(get: { speechModel }, set: { saveSpeechModel($0) })
                        ) {
                            Text("Automatic — the one oMLX serves").tag("")
                            ForEach(speechModels, id: \.self) { Text($0).tag($0) }
                        }
                        .pickerStyle(.radioGroup)
                        .labelsHidden()
                    }
                    note("Audio goes to the oMLX server under Summaries; speakers are told apart on this Mac. "
                        + "Before oMLX 0.8.6, speaker turns and timings are estimated, so Parakeet is more precise.")
                }
                Rule()
                row(.parakeetV3)
                Rule()
                row(.cohereNano)
                Rule()
                row(.parakeetV2)
            }

        } trailing: {
            SettingsSection(
                title: "Speakers",
                help: "Optional. Remote voices are labelled them 1, them 2, … Without these models every remote voice is “them”.",
                failure: failure
            ) {
                Toggle(
                    "Tell remote voices apart",
                    isOn: $diarization.saving(in: "Speakers", $failure) {
                        try Config.setTranscription("diarization", to: $0)
                    })
                Rule()
                row(.diarization)
            }

            SettingsSection(
                title: "Offline test",
                help: "Speaks a sentence with the macOS voice, transcribes it, and runs the speaker models over it. Turn Wi-Fi off first to see that nothing needs the network. No recording of yours is used."
            ) {
                HStack(spacing: Studio.Space.s) {
                    Button("Run Test") { installer.runTest() }
                        .disabled(installer.testing)
                    if installer.testing { ProgressView().controlSize(.small) }
                }
                ForEach(installer.testLines, id: \.self) { line in
                    Text(line)
                        .font(.system(size: 12))
                        .foregroundStyle(line.hasPrefix("✗") ? Studio.errorInk : Studio.textPrimary)
                        .fixedSize(horizontal: false, vertical: true)
                        .textSelection(.enabled)
                }
            }

        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .task(id: engine) { if engine == "omlx" { await refreshSpeechModels() } }
        .confirmationDialog(
            "Remove the \(removing?.title ?? "models")?",
            isPresented: Binding(get: { removing != nil }, set: { if !$0 { removing = nil } })
        ) {
            Button("Remove", role: .destructive) {
                if let removing { installer.remove(removing) }
            }
        } message: {
            Text("Transcription needs them; you can download them again.")
        }
    }

    static let speechHelp = "Parakeet and Cohere run on this Mac. They are not included with Meetfacts, and nothing downloads until "
        + "you press Download; after that, transcribing needs no network. Only the model chosen here is needed. "
        + "An oMLX model runs on your oMLX server instead: recordings travel there.\n\nDownloading asks Hugging Face "
        + "for the files, so it sees your IP address and which files, under its own terms. Nothing about you or "
        + "your recordings is sent. Each model’s licence is on its page; attribution is under About › Acknowledgements."

    private func refreshSpeechModels() async {
        speechLoading = true
        defer { speechLoading = false }
        do {
            speechModels = try await OMLXSpeech().speechModels()
            speechStatus = nil
        } catch {
            speechModels = []
            speechStatus = "\(error)"
        }
    }

    private func saveSpeechModel(_ model: String) {
        do {
            try Config.setTranscription("model", to: model)
            speechModel = model
        } catch {
            speechStatus = "Meetfacts could not save the model choice, so oMLX still transcribes with the one marked Automatic. Try again."
        }
    }

    private static func name(_ model: LocalModel) -> String {
        switch model {
        case .parakeetV3: return "Parakeet TDT 0.6B v3"
        case .parakeetV2: return "Parakeet TDT 0.6B v2"
        case .cohereNano: return "Cohere Transcribe 2.0 Nano"
        case .diarization: return "Speaker diarization"
        }
    }

    /// Installed or not, and in what words — from the receipt and the file
    /// sizes, which is cheap enough to read on every draw.
    private static func state(_ model: LocalModel) -> (installed: Bool, text: String) {
        do {
            let receipt = try LocalModelStore.standard.ready(model)
            return (true, receipt.revision.map { "Installed · revision \($0.prefix(12))" } ?? "Installed · unpinned files")
        } catch LocalModelProblem.notInstalled {
            return (false, "Not installed")
        } catch LocalModelProblem.missing {
            return (false, "Incomplete")
        } catch LocalModelProblem.changedSinceImport {
            return (false, "Changed since it was installed")
        } catch {
            return (false, "Damaged")
        }
    }

    private static func megabytes(_ bytes: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
    }

    @ViewBuilder
    private func row(_ model: LocalModel) -> some View {
        let _ = installer.generation
        let state = Self.state(model)
        let total = LocalModelDownload.size(of: model)
        HStack(alignment: .top, spacing: Studio.Space.m) {
            VStack(alignment: .leading, spacing: 3) {
                Text(Self.name(model))
                    .font(.system(size: 13))
                    .foregroundStyle(Studio.textPrimary)
                HStack(spacing: 4) {
                    Text("\(state.text) ·")
                    Link(model.licence, destination: URL(string: "https://huggingface.co/\(model.repository)")!)
                }
                .font(.system(size: 12))
                .foregroundStyle(Studio.textSecondary)
                if let got = installer.received[model] {
                    ProgressView(value: Double(got), total: Double(total))
                    Text("\(Self.megabytes(got)) of \(Self.megabytes(total))")
                        .font(.system(size: 11).monospacedDigit())
                        .foregroundStyle(Studio.textSecondary)
                }
                if let message = installer.messages[model] {
                    Text(message.text)
                        .font(.system(size: 12))
                        .foregroundStyle(message.isProblem ? Studio.errorInk : Studio.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                        .textSelection(.enabled)
                }
            }
            Spacer(minLength: Studio.Space.s)
            actions(model, installed: state.installed, notInstalled: state.text == "Not installed")
        }
    }

    /// The row's button and its More menu, centred on each other: in the
    /// row's top-aligned stack the borderless menu sat 4 pt above the button.
    @ViewBuilder
    private func actions(_ model: LocalModel, installed: Bool, notInstalled: Bool) -> some View {
        HStack(spacing: Studio.Space.s) {
            if installer.isDownloading(model) {
                Button("Cancel") { installer.cancel(model) }
            } else if installer.busy.contains(model) {
                ProgressView().controlSize(.small)
            } else {
                if installed {
                    Button("Verify") { installer.verify(model) }
                        .accessibilityLabel("Verify \(Self.name(model))")
                } else if installer.failedDownloads.contains(model) {
                    Button("Try Again") { installer.download(model) }
                        .accessibilityLabel("Download \(Self.name(model)) again")
                } else {
                    Button("Download (\(model.approximateSize.replacingOccurrences(of: "~", with: "")))") {
                        installer.download(model)
                    }
                }
                Menu {
                    Button("Import Folder…") { chooseFolder(for: model) }
                    if installed {
                        Button("Download Again") { installer.download(model) }
                    }
                    Button("Remove…") { removing = model }
                        .disabled(notInstalled)
                } label: {
                    Image(systemName: "ellipsis.circle")
                }
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .fixedSize()
                // The control ink, as the buttons beside it: in the accent
                // it read as the row's main action.
                .tint(Studio.textSecondary)
                .accessibilityLabel("More for \(Self.name(model))")
            }
        }
    }

    /// For a folder downloaded some other way, as `meetfacts models import` takes it.
    private func chooseFolder(for model: LocalModel) {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.message = "Choose the folder the \(Self.name(model)) files were downloaded to (\(model.folder))."
        panel.prompt = "Import"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        installer.importFolder(url, as: model)
    }
}
