import AppKit
import SwiftUI

/// Everything that is a preference rather than a thing you do.
///
/// The menu bar used to carry all of this — models, acknowledgements, login
/// item, updates — alongside the two controls anyone actually reaches for
/// mid-call. A dropdown that long is slow to read while a meeting is
/// starting, which is the one moment it has to be fast. So the menu keeps
/// recording and devices, and everything you set once lives here.
struct SettingsSheet: View {
    @Environment(\.dismiss) private var dismiss

    enum Tab: String, CaseIterable, Identifiable {
        case general = "General"
        case summaries = "Summaries"
        case about = "About"

        var id: String { rawValue }

        var symbol: String {
            switch self {
            case .general: return "gearshape"
            case .summaries: return "sparkles"
            case .about: return "info.circle"
            }
        }
    }

    @State var tab: Tab = .general

    var body: some View {
        VStack(spacing: 0) {
            TabView(selection: $tab) {
                ForEach(Tab.allCases) { tab in
                    Group {
                        switch tab {
                        case .general: GeneralSettings()
                        case .summaries: SummarySettings()
                        case .about: AboutPane()
                        }
                    }
                    .tabItem { Label(tab.rawValue, systemImage: tab.symbol) }
                    .tag(tab)
                }
            }
            Divider().overlay(Studio.lineSubtle)
            HStack {
                Spacer()
                Button("Done") { dismiss() }
                    .keyboardShortcut(.cancelAction)
            }
            .padding(Studio.Space.l)
        }
        .frame(width: 580, height: 560)
        .background(Studio.surface)
    }
}

/// An explanation of the control above it, indented to sit under its label.
@ViewBuilder
private func note(_ text: String) -> some View {
    Text(text)
        .font(.system(size: 12))
        .foregroundStyle(Studio.textSecondary)
        .fixedSize(horizontal: false, vertical: true)
        .padding(.leading, 20)
        .padding(.bottom, Studio.Space.xs)
}

/// A labelled block, so every settings pane has the same rhythm.
private struct Section<Content: View>: View {
    let title: String
    var note: String?
    @ViewBuilder var content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: Studio.Space.s) {
            Text(title)
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(Studio.textSecondary)
            content
            if let note {
                Text(note)
                    .font(.system(size: 12))
                    .foregroundStyle(Studio.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

// MARK: - General

private struct GeneralSettings: View {
    @State private var launchAtLogin = LoginItem.isEnabled
    @State private var commandQQuits = Config.commandQQuits()
    @State private var failure: String?

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: Studio.Space.xl) {
                Section(
                    title: "Startup",
                    note: "Quill lives in the menu bar. Without this it only runs when you open it."
                ) {
                    Toggle("Open Quill at login", isOn: $launchAtLogin)
                        .onChange(of: launchAtLogin) { setLoginItem() }
                }

                Section(title: "Closing") {
                    Picker("⌘Q", selection: $commandQQuits) {
                        Text("Closes this window, Quill keeps running").tag(false)
                        Text("Quits Quill").tag(true)
                    }
                    .pickerStyle(.radioGroup)
                    .labelsHidden()
                    .onChange(of: commandQQuits) {
                        try? Config.set("cmd_q_quits", to: commandQQuits)
                    }
                    note("Quitting stops the recorder too. ⌘W always just closes the window.")
                }

                Section(
                    title: "Recordings",
                    note: "Audio, transcripts and summaries, one folder per session. Nothing is sent anywhere."
                ) {
                    HStack(spacing: Studio.Space.s) {
                        Text(Config.resolveRoot(cliOverride: nil).path)
                            .font(.system(size: 12).monospaced())
                            .foregroundStyle(Studio.textSecondary)
                            .lineLimit(1)
                            .truncationMode(.head)
                            .textSelection(.enabled)
                        Spacer(minLength: Studio.Space.s)
                        Button("Show in Finder") {
                            NSWorkspace.shared.activateFileViewerSelecting(
                                [Config.resolveRoot(cliOverride: nil)])
                        }
                    }
                }

                if let failure {
                    Label(failure, systemImage: "exclamationmark.triangle")
                        .font(.system(size: 12))
                        .foregroundStyle(Studio.errorInk)
                }
            }
            .padding(Studio.Space.xl)
        }
    }

    private func setLoginItem() {
        do {
            try LoginItem.set(enabled: launchAtLogin)
            failure = nil
        } catch {
            // Put the switch back: a toggle that stays on after the write
            // failed is a promise the app cannot keep.
            launchAtLogin = LoginItem.isEnabled
            failure = "\(error.localizedDescription)"
        }
    }
}

// MARK: - Summaries

private struct SummarySettings: View {
    @State private var automatic = Config.summaryEnabled()
    @State private var autoName = Config.autoNameSessions()
    @State private var context = Config.summaryContext() ?? 0

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: Studio.Space.xl) {
                Section(title: "After a recording") {
                    Toggle("Summarize automatically", isOn: $automatic)
                        .onChange(of: automatic) {
                            try? Config.set("summary_enabled", to: automatic)
                        }
                    note("Runs a language model on this Mac. It costs time and battery, which is why it is a choice rather than a default.")

                    Toggle("Name sessions from their summary", isOn: $autoName)
                        .onChange(of: autoName) {
                            try? Config.set("auto_name", to: autoName)
                        }
                    note("Only ever replaces a date. A calendar title, or a name you typed, is never overwritten.")
                }

                Divider().overlay(Studio.lineSubtle)

                ModelList()

                Section(
                    title: "Context size",
                    note: "How much transcript goes into one request. Below the model's own figure a long meeting is summarized in pieces and stitched back together — slower, but it loses far less than cutting the end off."
                ) {
                    Picker("Characters per request", selection: $context) {
                        Text("Model default (\(Config.summaryModel().contextChars.formatted()))")
                            .tag(0)
                        ForEach([18_000, 40_000, 80_000, 200_000], id: \.self) { size in
                            Text("\(size.formatted()) characters").tag(size)
                        }
                    }
                    .pickerStyle(.menu)
                    .labelsHidden()
                    .fixedSize()
                    .onChange(of: context) {
                        // Zero means "follow the model", which is a removal
                        // rather than a value — otherwise changing models
                        // would keep the old model's number.
                        if context == 0 {
                            try? Config.remove("summary_context")
                        } else {
                            try? Config.set("summary_context", to: context)
                        }
                    }
                }
            }
            .padding(Studio.Space.xl)
        }
    }
}

// MARK: - About

private struct AboutPane: View {
    @State private var checking = false

    private var version: String {
        let info = Bundle.main.infoDictionary
        let short = info?["CFBundleShortVersionString"] as? String ?? "—"
        let build = info?["CFBundleVersion"] as? String
        return build.map { "\(short) (\($0))" } ?? short
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: Studio.Space.xl) {
                HStack(spacing: Studio.Space.m) {
                    if let feather = MenuBarController.featherImage() {
                        Image(nsImage: feather)
                            .renderingMode(.template)
                            .resizable()
                            .frame(width: 34, height: 34)
                            .foregroundStyle(Studio.accentInk)
                    }
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Quill")
                            .font(.system(size: 22, weight: .semibold))
                            .foregroundStyle(Studio.textPrimary)
                        Text("Version \(version)")
                            .font(.system(size: 12))
                            .foregroundStyle(Studio.textSecondary)
                            .textSelection(.enabled)
                    }
                }

                Section(title: "Updates") {
                    Button {
                        checking = true
                        Updater.shared.checkForUpdates()
                        checking = false
                    } label: {
                        Label("Check for Updates…", systemImage: "arrow.down.circle")
                    }
                    .disabled(checking)
                }

                Section(
                    title: "Acknowledgements",
                    note: "What Quill is built from, and the obligations that come with it — including your own, when you record other people."
                ) {
                    Button {
                        let dir = FileManager.default.temporaryDirectory
                        if let url = try? Notices.write(to: dir) { NSWorkspace.shared.open(url) }
                    } label: {
                        Label("Open Acknowledgements", systemImage: "doc.text")
                    }
                }

                Text("Everything Quill records stays on this Mac.")
                    .font(.system(size: 12))
                    .foregroundStyle(Studio.textSecondary)
            }
            .padding(Studio.Space.xl)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}
