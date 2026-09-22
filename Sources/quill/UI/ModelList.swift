import AppKit
import SwiftUI

/// The summary models on this Mac: which is in use, what is downloaded, what
/// is arriving, and what can go.
///
/// Weights are the largest thing quill ever puts on a disk — eighteen
/// gigabytes for the big one — and until now the only way to see them was
/// `ollama list`. Downloads stay an explicit press: nothing here starts on
/// its own, because several gigabytes should never be a side effect of
/// opening a window.
struct ModelList: View {
    /// Name → size on disk, as Ollama reports it.
    @State private var installed: [String: Int64] = [:]
    /// Model id → progress line, while a pull is running.
    @State private var pulling: [String: String] = [:]
    /// nil when nothing is named in the config, which means Apple's engine
    /// leads and Ollama is the fallback.
    @State private var chosen: String? = Config.summaryModelChoice()?.id
    @State private var removing: OllamaEngine.Model?
    @State private var serverRunning = true
    @State private var failure: String?
    /// Expanded until there is a model on the disk, then collapsed.
    @State private var showingSetup = false

    var body: some View {
        VStack(alignment: .leading, spacing: Studio.Space.m) {
            header
            explainer
            if serverRunning {
                VStack(spacing: 0) {
                    automaticRow
                    Divider().overlay(Studio.lineSubtle)
                    ForEach(OllamaEngine.Model.all, id: \.id) { model in
                        row(model)
                        Divider().overlay(Studio.lineSubtle)
                    }
                }
                .background(Studio.raised, in: RoundedRectangle(cornerRadius: 8))
                if !strays.isEmpty { straySection }
            } else {
                Text("Ollama is not running on this Mac, so these cannot be managed from here. Apple's on-device model needs nothing installed and keeps working without it.")
                    .font(.system(size: 12))
                    .foregroundStyle(Studio.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if let failure {
                Label(failure, systemImage: "exclamationmark.triangle")
                    .font(.system(size: 12))
                    .foregroundStyle(Studio.errorInk)
            }
            Text("Nothing downloads on its own, and nothing is uploaded at all.")
                .font(.system(size: 12))
                .foregroundStyle(Studio.textSecondary)
        }
        .task { await refresh() }
        .confirmationDialog(
            removing.map { "Remove \($0.label)?" } ?? "",
            isPresented: Binding(
                get: { removing != nil }, set: { if !$0 { removing = nil } }),
            titleVisibility: .visible
        ) {
            Button("Remove", role: .destructive) {
                if let model = removing { remove(model) }
                removing = nil
            }
            Button("Cancel", role: .cancel) { removing = nil }
        } message: {
            Text("It comes back only by downloading it again.")
        }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: Studio.Space.xs) {
            Text("Model")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(Studio.textSecondary)
            Text("Every one of these runs on this Mac. Nothing is sent anywhere, and none of it needs an account or an internet connection once the weights are here. This machine has \(Hardware.ramLabel).")
                .font(.system(size: 12))
                .foregroundStyle(Studio.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    /// How to get a downloaded model working, in the place where someone
    /// discovers they need one.
    ///
    /// Collapsed once Ollama is running and holding something, because at
    /// that point the instructions are answering a question nobody is asking
    /// any more.
    @ViewBuilder
    private var explainer: some View {
        let ready = serverRunning && !installed.isEmpty
        DisclosureGroup(isExpanded: $showingSetup) {
            VStack(alignment: .leading, spacing: Studio.Space.s) {
                step(1, "Apple's on-device model is built into macOS. It needs nothing installed, and it is what quill uses unless you choose otherwise.")
                step(2, "A larger model reads more of a long meeting at once. Those run under Ollama, a small program that keeps model weights on your disk and answers quill over loopback — it is not a service and it has no account.")
                step(3, "Install Ollama and leave it running, then pick a model below and press Download. The weights are fetched once, and after that summarizing works with the Wi-Fi off.")
                HStack(spacing: Studio.Space.s) {
                    Button("Get Ollama") {
                        if let url = URL(string: "https://ollama.com/download") {
                            NSWorkspace.shared.open(url)
                        }
                    }
                    Text("or `brew install ollama`")
                        .font(.system(size: 12).monospaced())
                        .foregroundStyle(Studio.textSecondary)
                        .textSelection(.enabled)
                }
                .padding(.top, Studio.Space.xs)
            }
            .padding(.top, Studio.Space.s)
            .frame(maxWidth: .infinity, alignment: .leading)
        } label: {
            Text(ready ? "How local models work" : "How to use a downloaded model")
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(Studio.textSecondary)
        }
        .onAppear { showingSetup = !ready }
    }

    private func step(_ number: Int, _ text: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: Studio.Space.s) {
            Text("\(number).")
                .font(.system(size: 12, weight: .medium).monospacedDigit())
                .foregroundStyle(Studio.accentInk)
            Text(text)
                .font(.system(size: 12))
                .foregroundStyle(Studio.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    /// No model named at all.
    ///
    /// Not a model in the list, because it is not one: it is the absence of a
    /// choice, which is what lets Apple's engine lead. Naming this explicitly
    /// is the only way back from a choice once one is made.
    private var automaticRow: some View {
        HStack(alignment: .firstTextBaseline, spacing: Studio.Space.m) {
            VStack(alignment: .leading, spacing: 3) {
                label("Automatic", chosen: chosen == nil)
                Text("Apple's on-device model when it is available, otherwise the largest downloaded model.")
                    .font(.system(size: 12))
                    .foregroundStyle(Studio.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
            if chosen != nil {
                Button("Use") { choose(nil) }
                    .buttonStyle(.accessoryBar)
            }
        }
        .padding(Studio.Space.m)
    }

    private func label(_ text: String, chosen isChosen: Bool) -> some View {
        HStack(spacing: Studio.Space.s) {
            Text(text)
                .font(.system(size: 14, weight: .medium))
                .foregroundStyle(Studio.textPrimary)
            if isChosen {
                Text("In use")
                    .font(.system(size: 10, weight: .medium))
                    .foregroundStyle(Studio.accentInk)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(Studio.accentInk.opacity(0.12), in: Capsule())
            }
        }
    }

    private func row(_ model: OllamaEngine.Model) -> some View {
        let onDisk = installedBytes(model)
        let status = pulling[model.id]
        return HStack(alignment: .firstTextBaseline, spacing: Studio.Space.m) {
            VStack(alignment: .leading, spacing: 3) {
                label(model.label, chosen: model.id == chosen)
                Text(detail(model, onDisk: onDisk, status: status))
                    .font(.system(size: 12))
                    .foregroundStyle(
                        Hardware.ramGB < model.minimumRAMGB && onDisk == nil
                            ? Studio.errorInk : Studio.textSecondary)
            }
            Spacer(minLength: 0)
            if status != nil {
                ProgressView().controlSize(.small)
            } else {
                // Choosing a model quill cannot run yet is allowed: it is how
                // you say what you want before the download finishes, and the
                // summary window says plainly what ran instead meanwhile.
                if model.id != chosen {
                    Button("Use") { choose(model.id) }
                        .buttonStyle(.accessoryBar)
                }
                if onDisk != nil {
                    Button("Remove", role: .destructive) { removing = model }
                        .buttonStyle(.accessoryBar)
                } else {
                    Button("Download") { download(model) }
                        .buttonStyle(.accessoryBar)
                }
            }
        }
        .padding(Studio.Space.m)
    }

    private func detail(_ model: OllamaEngine.Model, onDisk: Int64?, status: String?) -> String {
        if let status { return status }
        if let onDisk { return "Downloaded · \(size(onDisk))" }
        // The memory bar matters most before the download, not after: this is
        // the moment to say eighteen gigabytes will not run well here.
        if Hardware.ramGB < model.minimumRAMGB {
            return String(
                format: "~%.0f GB · needs %.0f GB of memory", model.approximateGB,
                model.minimumRAMGB)
        }
        return String(format: "Not downloaded · ~%.0f GB", model.approximateGB)
    }

    /// Models on disk that quill does not offer — pulled by hand, or left
    /// over from another tool. Listed so the space they take is visible, and
    /// removable for the same reason.
    private var strays: [String] {
        installed.keys
            .filter { name in !OllamaEngine.Model.all.contains { $0.matches(tag: name) } }
            .sorted()
    }

    private var straySection: some View {
        VStack(alignment: .leading, spacing: Studio.Space.s) {
            Text("Also on this Mac")
                .font(.system(size: 11, weight: .medium))
                .tracking(0.6)
                .foregroundStyle(Studio.textSecondary)
            ForEach(strays, id: \.self) { name in
                HStack(spacing: Studio.Space.m) {
                    Text(name)
                        .font(.system(size: 13))
                        .foregroundStyle(Studio.textPrimary)
                    Text(size(installed[name] ?? 0))
                        .font(.system(size: 12))
                        .foregroundStyle(Studio.textSecondary)
                    Spacer(minLength: 0)
                    Button("Remove", role: .destructive) { removeByName(name) }
                        .buttonStyle(.accessoryBar)
                }
            }
        }
    }

    // MARK: -

    private func installedBytes(_ model: OllamaEngine.Model) -> Int64? {
        installed.first { model.matches(tag: $0.key) }?.value
    }

    private func size(_ bytes: Int64) -> String {
        String(format: "%.1f GB", Double(bytes) / 1_073_741_824)
    }

    private func choose(_ id: String?) {
        do {
            if let id {
                try Config.set("summary_model", to: id)
            } else {
                try Config.remove("summary_model")
            }
            chosen = id
            failure = nil
        } catch {
            failure = "\(error.localizedDescription)"
        }
    }

    private func refresh() async {
        let engine = OllamaEngine()
        serverRunning = await engine.serverRunning()
        installed = Dictionary(
            uniqueKeysWithValues: await engine.installed().map { ($0.name, $0.bytes) })
    }

    private func download(_ model: OllamaEngine.Model) {
        pulling[model.id] = "starting…"
        failure = nil
        Task {
            do {
                try await OllamaEngine(model: model).download { line in
                    Task { @MainActor in pulling[model.id] = line }
                }
            } catch {
                failure = "\(error)"
            }
            pulling[model.id] = nil
            await refresh()
        }
    }

    private func remove(_ model: OllamaEngine.Model) {
        guard let name = installed.keys.first(where: { model.matches(tag: $0) }) else { return }
        removeByName(name)
    }

    private func removeByName(_ name: String) {
        failure = nil
        Task {
            do {
                try await OllamaEngine().delete(name)
            } catch {
                failure = "\(error)"
            }
            await refresh()
        }
    }
}
