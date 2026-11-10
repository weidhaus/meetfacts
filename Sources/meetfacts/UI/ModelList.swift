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
    @State private var insecureOptIn = Config.omlxInsecureOptIn()
    @State private var showingServer = false
    @Environment(\.colorSchemeContrast) private var contrast

    /// oMLX's own admin panel, wherever the server actually is.
    private var dashboard: URL { host.appending(path: "/admin") }

    /// Whether oMLX is this machine. Several sentences on this page are
    /// promises that are only true while it is.
    private var onThisMac: Bool { OMLXEngine.isLoopback(host.host()) }

    /// Whether the address would put everything in the clear on a network.
    private var insecureRemote: Bool { OMLXEngine.isInsecureRemote(host) }

    /// Whether this exact address has been allowed over plain HTTP.
    private var allowsInsecure: Bool { insecureOptIn == host.absoluteString }

    var body: some View {
        VStack(alignment: .leading, spacing: Studio.Space.m) {
            header
            explainer
            VStack(spacing: 0) {
                automaticRow
                Rule()
                appleRow
                if serverRunning {
                    ForEach(served, id: \.self) { model in
                        Rule()
                        row(model)
                    }
                }
            }
            .background(Studio.raised, in: RoundedRectangle(cornerRadius: Studio.Radius.card, style: .continuous))
            .raisedCardEdge(contrast)

            serverSettings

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
                ? "Nothing downloads on its own, and the transcript stays on this Mac. This is for summaries only: transcription uses the speech models under Settings › Models."
                : "Nothing downloads on its own. The transcript text is sent to the server you named. This is for summaries only: transcription uses the speech models under Settings › Models.")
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
                .accessibilityAddTraits(.isHeader)
            Text(onThisMac
                ? "Summaries are written on this Mac, and the transcript stays here. Once a model is on this Mac, summarizing needs no account and no internet connection. This machine has \(Hardware.ramLabel)."
                : "Summaries are written by the oMLX server you named below, not on this Mac: the transcript text, the meeting title and the attendees' names are sent to it. Meetfacts cannot tell where that server is or who runs it.")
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
                step(1, "Apple’s on-device model is built into macOS. It needs nothing installed, and it is what Meetfacts uses unless you choose otherwise.")
                step(2, "A larger model reads more of a long meeting at once. Those run under oMLX, an app for Apple Silicon that keeps the models on your disk and answers Meetfacts on this Mac — it is not a service and it has no account.")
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
                Text("Apple’s on-device model when it is available, otherwise whatever oMLX is serving.")
                    .font(.system(size: 12))
                    .foregroundStyle(Studio.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
            if chosen != nil {
                Button("Use") { choose(nil) }
                    .accessibilityLabel("Use Automatic")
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
                    .accessibilityLabel("Use Apple Intelligence")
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
                    .accessibilityLabel("Use \(model)")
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

    /// Where oMLX is and its key: set once, if ever, so folded away — except
    /// when the server is another machine, or over plain HTTP, which is
    /// something to see rather than to find.
    private var serverSettings: some View {
        DisclosureGroup(isExpanded: $showingServer) {
            VStack(alignment: .leading, spacing: Studio.Space.m) {
                serverRow
                keyRow
            }
            .padding(.top, Studio.Space.s)
        } label: {
            Text(onThisMac ? "oMLX server on this Mac" : "oMLX server on \(host.host() ?? "another machine")")
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(Studio.textSecondary)
        }
        .onChange(of: onThisMac, initial: true) { if !onThisMac { showingServer = true } }
        .onChange(of: insecureRemote, initial: true) { if insecureRemote { showingServer = true } }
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
            Text("Using the API key from oMLX’s own settings.")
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
                : "Summaries are written on \(host.host() ?? "that server"), not on this Mac. The transcript is sent there.")
                .font(.system(size: 12))
                .foregroundStyle(Studio.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
            if insecureRemote { insecureWarning }
        }
    }

    /// The plain-HTTP decision, asked rather than assumed.
    ///
    /// A bare address now becomes `https://`, so getting here takes typing
    /// `http://` in front of another machine. That is allowed — a Mac Studio
    /// under the desk running oMLX has no certificate — but it is a disclosure
    /// and it is made once, deliberately, instead of silently on every
    /// summary.
    private var insecureWarning: some View {
        VStack(alignment: .leading, spacing: Studio.Space.xs) {
            Label(
                "\(host.host() ?? "That server") is addressed over plain http://. The transcript, the "
                    + "meeting title, the attendees' names and your oMLX API key would cross the network "
                    + "unencrypted, readable by anything between the two machines.",
                systemImage: "exclamationmark.triangle")
                .font(.system(size: 12))
                .foregroundStyle(Studio.errorInk)
                .fixedSize(horizontal: false, vertical: true)
            if allowsInsecure {
                Button("Stop Sending Over Plain HTTP") { allowInsecure(false) }
            } else {
                Text("Nothing is sent to it until you allow this. An https:// address is the better fix.")
                    .font(.system(size: 12))
                    .foregroundStyle(Studio.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
                Button("Send Over Plain HTTP Anyway") { allowInsecure(true) }
            }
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
            // A plain-HTTP yes was given for one machine. Pointing the field
            // somewhere else withdraws it rather than carrying it over, and
            // coming back to the old address asks again.
            if Config.omlxInsecureOptIn() != OMLXEngine.address(wanted)?.absoluteString {
                try Config.remove("omlx_insecure_ok")
            }
            failure = nil
            Task { await refresh() }
        } catch {
            failure = "Meetfacts could not save the server address, so it is still \(host.host() ?? "the one before"). Try again."
        }
    }

    private func allowInsecure(_ allow: Bool) {
        do {
            if allow {
                try Config.set("omlx_insecure_ok", to: host.absoluteString)
            } else {
                try Config.remove("omlx_insecure_ok")
            }
            failure = nil
            Task { await refresh() }
        } catch {
            failure = "Meetfacts could not save that choice, so nothing changed. Try again."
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
            failure = "Meetfacts could not save the model choice, so the one marked In use still writes the summaries. Try again."
        }
    }

    private func refresh() async {
        // Rebuilt rather than held: the address can change from the field
        // above, and an engine captured once would keep asking the old one.
        let engine = OMLXEngine(model: "")
        host = engine.host
        keySource = OMLXKey.source
        typedHost = Config.omlxHost()?.absoluteString ?? ""
        insecureOptIn = Config.omlxInsecureOptIn()
        served = (try? await engine.models()) ?? []
        serverRunning = await engine.serverRunning()
        loaded = true
    }
}
