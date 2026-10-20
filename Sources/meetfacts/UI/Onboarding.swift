import AVFoundation
import AppKit
import SwiftUI

/// What a new install needs before its first transcript, on one page: the
/// microphone, system audio, and the speech models. Shown once, at the first
/// launch that finds the speech model missing; after that the menu's
/// "Speech models not installed" item and Settings › Models are the way back.
struct OnboardingView: View {
    var onDone: () -> Void

    private var installer: ModelInstaller { .shared }
    @State private var mic = AVCaptureDevice.authorizationStatus(for: .audio)

    var body: some View {
        VStack(alignment: .leading, spacing: Studio.Space.l) {
            VStack(alignment: .leading, spacing: Studio.Space.xs) {
                Text("Welcome to Meetfacts")
                    .font(.title2.weight(.semibold))
                    .accessibilityAddTraits(.isHeader)
                Text("Keep the conversation.")
                    .foregroundStyle(Studio.textSecondary)
            }
            Text("Meetfacts records your microphone and the call’s audio as two tracks, then transcribes them on this Mac. Nothing you record leaves it.")
                .fixedSize(horizontal: false, vertical: true)

            step(
                "1. Microphone",
                "So you are on the recording, not only the people you are talking to."
            ) { micButton }

            step(
                "2. System audio",
                "macOS asks the first time you record. Choose Allow, or only your side is kept."
            ) { EmptyView() }

            step(
                "3. Speech models",
                "Downloaded once from Hugging Face. After that, transcription runs offline."
            ) {
                VStack(alignment: .trailing, spacing: Studio.Space.s) {
                    ForEach(ModelsCommand.wanted(), id: \.self) { modelRow($0) }
                }
            }

            step(
                "4. Record",
                "Click the M in the menu bar and choose Start Recording. When you stop, the transcript appears in Open Meetfacts…"
            ) { EmptyView() }

            HStack {
                Spacer()
                Button("Get Started", action: onDone)
                    .keyboardShortcut(.defaultAction)
            }
        }
        .padding(Studio.Space.xl)
        .frame(width: 520)
    }

    private func step(
        _ title: String, _ detail: String, @ViewBuilder trailing: () -> some View
    ) -> some View {
        HStack(alignment: .top, spacing: Studio.Space.m) {
            VStack(alignment: .leading, spacing: 3) {
                Text(title).font(.headline)
                Text(detail)
                    .font(.system(size: 12))
                    .foregroundStyle(Studio.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: Studio.Space.s)
            trailing()
        }
    }

    @ViewBuilder
    private var micButton: some View {
        switch mic {
        case .authorized:
            Label("Allowed", systemImage: "checkmark.circle.fill")
        case .notDetermined:
            Button("Allow…") {
                Task {
                    _ = await AVCaptureDevice.requestAccess(for: .audio)
                    mic = AVCaptureDevice.authorizationStatus(for: .audio)
                }
            }
        default:
            // macOS never asks twice; Settings is the only way back.
            Button("Open Settings…") {
                if let url = DoctorReport.checkMicrophone().settingsURL.flatMap(URL.init(string:)) {
                    NSWorkspace.shared.open(url)
                }
            }
        }
    }

    @ViewBuilder
    private func modelRow(_ model: LocalModel) -> some View {
        let _ = installer.generation
        let installed = (try? LocalModelStore.standard.ready(model)) != nil
        VStack(alignment: .trailing, spacing: 3) {
            if installed {
                Label(model.title, systemImage: "checkmark.circle.fill")
            } else if let got = installer.received[model] {
                ProgressView(value: Double(got), total: Double(LocalModelDownload.size(of: model)))
                    .frame(width: 180)
                Button("Cancel") { installer.cancel(model) }
            } else {
                Button("Download \(model.title) (\(model.approximateSize.replacingOccurrences(of: "~", with: "")))") {
                    installer.download(model)
                }
            }
            if let message = installer.messages[model], message.isProblem {
                Text(message.text)
                    .foregroundStyle(Studio.errorInk)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .font(.system(size: 12))
    }
}

/// A plain window rather than a sheet: Meetfacts is a menu-bar agent with no
/// window to hang one from.
@MainActor
final class OnboardingWindow {
    static let shared = OnboardingWindow()
    private var window: NSWindow?

    /// Once per install: marked as seen the moment it opens, so quitting
    /// halfway does not bring it back on every launch.
    func showIfNeeded() {
        guard !Config.onboarded(),
              (try? LocalModelStore.standard.ready(ModelsCommand.wanted()[0])) == nil
        else { return }
        try? Config.set("onboarded", to: true)
        show()
    }

    func show() {
        let window = self.window ?? NSWindow(
            contentRect: .zero, styleMask: [.titled, .closable], backing: .buffered, defer: false)
        window.title = "Meetfacts"
        window.isReleasedWhenClosed = false
        let host = NSHostingView(
            rootView: OnboardingView { [weak window] in window?.close() }
                .preferredColorScheme(AppearanceMode.named(Config.appearanceMode()).colorScheme))
        window.contentView = host
        window.setContentSize(host.fittingSize)
        window.center()
        self.window = window
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
    }
}
