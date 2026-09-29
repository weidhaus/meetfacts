import AppKit
import SwiftUI

/// Which model writes the summaries.
///
/// There is no catalogue here any more. oMLX serves whatever is in its model
/// directory, under whatever name it was given, and it has no API for adding
/// one — that happens in its own dashboard. So this lists what the server
/// reports and gets out of the way, rather than shipping a list of models
/// Meetfacts would then have to keep in step with somebody else's.
struct ModelList: View {
    @State private var served: [String] = []
    @State private var chosen: String? = Config.summaryModelChoice()
    @State private var serverRunning = true
    @State private var loaded = false
    @State private var failure: String?
    @State private var showingSetup = false
    @State private var typedKey = ""
    @State private var keySource = OMLXKey.source
    @State private var typedHost = Config.omlxHost()?.absoluteString ?? ""
    @State private var host = OMLXEngine(model: "").host

    /// oMLX's own admin panel, wherever the server actually is.
    private var dashboard: URL { host.appending(path: "/admin") }

    /// Whether oMLX is this machine. Several sentences on this page are
    /// promises that are only true while it is.
    private var onThisMac: Bool { host.host() == "127.0.0.1" || host.host() == "localhost" }

    var body: some View {
        VStack(alignment: .leading, spacing: Studio.Space.m) {
            header
            explainer
            VStack(spacing: 0) {
                automaticRow
                Divider().overlay(Studio.lineSubtle)
                appleRow
                if serverRunning {
                    ForEach(served, id: \.self) { model in
                        Divider().overlay(Studio.lineSubtle)
                        row(model)
                    }
                }
            }
            .background(Studio.raised, in: RoundedRectangle(cornerRadius: 8))

            serverRow
            keyRow

            if serverRunning && served.isEmpty && loaded {
                Text("oMLX is running but serving no text model. Add one from its dashboard.")
                    .font(.system(size: 12))
                    .foregroundStyle(Studio.textSecondary)
            }
            if let failure {
                Label(failure, systemImage: "exclamationmark.triangle")
                    .font(.system(size: 12))
                    .foregroundStyle(Studio.errorInk)
            }
            Text(onThisMac
                ? "Nothing downloads on its own, and nothing is uploaded at all."
                : "Nothing downloads on its own, and nothing leaves your own network.")
                .font(.system(size: 12))
                .foregroundStyle(Studio.textSecondary)
        }
        .task { await refresh() }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: Studio.Space.xs) {
            Text("Model")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(Studio.textSecondary)
            Text(onThisMac
                ? "Summaries are written on this Mac. Nothing is sent anywhere, and none of it needs an account or an internet connection once the weights are here. This machine has \(Hardware.ramLabel)."
                : "Summaries are written by the oMLX server you named below. Nothing goes to a company or over the internet, and none of it needs an account.")
                .font(.system(size: 12))
                .foregroundStyle(Studio.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    /// Collapsed once oMLX is running with something loaded, because at that
    /// point the instructions answer a question nobody is asking any more.
    @ViewBuilder
    private var explainer: some View {
        let ready = serverRunning && !served.isEmpty
        DisclosureGroup(isExpanded: $showingSetup) {
            VStack(alignment: .leading, spacing: Studio.Space.s) {
                step(1, "Apple's on-device model is built into macOS. It needs nothing installed, and it is what Meetfacts uses unless you choose otherwise.")
                step(2, "A larger model reads more of a long meeting at once. Those run under oMLX, an inference server for Apple Silicon that keeps model weights on your disk and answers Meetfacts over loopback — it is not a service and it has no account.")
                step(3, "Install oMLX, start it, and add a model from its dashboard. Meetfacts lists whatever it is serving. After that summarizing works with the Wi-Fi off.")
                HStack(spacing: Studio.Space.s) {
                    Button("Get oMLX") {
                        if let url = URL(string: "https://github.com/jundot/omlx") {
                            NSWorkspace.shared.open(url)
                        }
                    }
                    Button("Open oMLX Dashboard") { NSWorkspace.shared.open(dashboard) }
                        .disabled(!serverRunning)
                }
                .padding(.top, Studio.Space.xs)
            }
            .padding(.top, Studio.Space.s)
            .frame(maxWidth: .infinity, alignment: .leading)
        } label: {
            Text(ready ? "How local models work" : "How to use a larger model")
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

    /// No model named at all — the absence of a choice, which is what lets
    /// Apple's engine lead. Naming it is the only way back from a choice.
    private var automaticRow: some View {
        HStack(alignment: .firstTextBaseline, spacing: Studio.Space.m) {
            VStack(alignment: .leading, spacing: 3) {
                label("Automatic", chosen: chosen == nil)
                Text("Apple's on-device model when it is available, otherwise whatever oMLX is serving.")
                    .font(.system(size: 12))
                    .foregroundStyle(Studio.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
            if chosen != nil {
                Button("Use") { choose(nil) }
            }
        }
        .padding(Studio.Space.m)
    }

    /// Apple's engine, chosen outright rather than merely preferred.
    private var appleRow: some View {
        HStack(alignment: .firstTextBaseline, spacing: Studio.Space.m) {
            VStack(alignment: .leading, spacing: 3) {
                label("Apple Intelligence", chosen: chosen == Summarizer.appleChoice)
                Text("Always the on-device model built into macOS, even when oMLX is running. Nothing to install.")
                    .font(.system(size: 12))
                    .foregroundStyle(Studio.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
            if chosen != Summarizer.appleChoice {
                Button("Use") { choose(Summarizer.appleChoice) }
            }
        }
        .padding(Studio.Space.m)
    }

    private func row(_ model: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: Studio.Space.m) {
            label(model, chosen: model == chosen)
            Spacer(minLength: 0)
            if model != chosen {
                Button("Use") { choose(model) }
            }
        }
        .padding(Studio.Space.m)
    }

    private func label(_ text: String, chosen isChosen: Bool) -> some View {
        HStack(spacing: Studio.Space.s) {
            Text(text)
                .font(.system(size: 14, weight: .medium))
                .foregroundStyle(Studio.textPrimary)
                .lineLimit(1)
                .truncationMode(.middle)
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

    /// Only shown when it is needed or already in use. oMLX writes a key into
    /// its own settings and Meetfacts reads it from there, so for most people this
    /// row never appears — asking everyone to copy a secret between two apps
    /// on the same Mac would be friction for nothing.
    @ViewBuilder
    private var keyRow: some View {
        if keySource != .omlxSettings || !typedKey.isEmpty {
            HStack(spacing: Studio.Space.s) {
                SecureField("oMLX API key", text: $typedKey)
                    .textFieldStyle(.roundedBorder)
                    .frame(maxWidth: 260)
                Button("Save") {
                    OMLXKey.store(typedKey)
                    keySource = OMLXKey.source
                    Task { await refresh() }
                }
                .disabled(typedKey.isEmpty)
                if keySource == .typed {
                    Button("Clear") {
                        OMLXKey.store(nil)
                        typedKey = ""
                        keySource = OMLXKey.source
                        Task { await refresh() }
                    }
                }
                Spacer(minLength: 0)
            }
        } else {
            Text("Using the API key from oMLX's own settings.")
                .font(.system(size: 12))
                .foregroundStyle(Studio.textSecondary)
        }
    }

    /// Where oMLX is. Below the list because for nearly everyone the answer
    /// is "here" and the field is a question they never need to read — but
    /// oMLX on the Mac Studio, serving the laptop, is a real setup and there
    /// is no way to guess the address.
    private var serverRow: some View {
        VStack(alignment: .leading, spacing: Studio.Space.xs) {
            HStack(spacing: Studio.Space.s) {
                TextField(OMLXEngine.defaultHost.absoluteString, text: $typedHost)
                    .textFieldStyle(.roundedBorder)
                    .frame(maxWidth: 260)
                    .onSubmit(saveHost)
                Button("Connect", action: saveHost)
                    .disabled(typedHost == (Config.omlxHost()?.absoluteString ?? ""))
                if Config.omlxHost() != nil {
                    Button("Use This Mac") {
                        typedHost = ""
                        saveHost()
                    }
                }
                Spacer(minLength: 0)
            }
            Text(onThisMac
                ? "oMLX server address. Leave it as it is unless you moved the port."
                : "Summaries are written on \(host.host() ?? "that server"), not on this Mac. The transcript is sent there over your network.")
                .font(.system(size: 12))
                .foregroundStyle(Studio.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    // MARK: -

    private func saveHost() {
        let wanted = typedHost.trimmingCharacters(in: .whitespaces)
        do {
            if wanted.isEmpty {
                try Config.remove("omlx_host")
            } else {
                guard OMLXEngine.address(wanted) != nil else {
                    failure = "\(wanted) is not an address oMLX could be at"
                    return
                }
                try Config.set("omlx_host", to: wanted)
            }
            failure = nil
            Task { await refresh() }
        } catch {
            failure = "\(error.localizedDescription)"
        }
    }

    private func choose(_ model: String?) {
        do {
            if let model {
                try Config.set("summary_model", to: model)
            } else {
                try Config.remove("summary_model")
            }
            chosen = model
            failure = nil
        } catch {
            failure = "\(error.localizedDescription)"
        }
    }

    private func refresh() async {
        // Rebuilt rather than held: the address can change from the field
        // above, and an engine captured once would keep asking the old one.
        let engine = OMLXEngine(model: "")
        host = engine.host
        typedHost = Config.omlxHost()?.absoluteString ?? ""
        served = (try? await engine.models()) ?? []
        serverRunning = await engine.serverRunning()
        loaded = true
    }
}
