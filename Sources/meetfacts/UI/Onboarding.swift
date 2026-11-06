import AVFoundation
import AppKit
import SwiftUI

/// The first launch, one screen at a time: welcome, microphone, system
/// audio, speech models, where to find it. Each Continue does that screen's
/// one thing — the system prompt, or the download — and then moves on.
/// Shown once, at the first launch that finds the speech model missing;
/// after that the menu's "Speech models not installed" item and Settings ›
/// Models are the way back.
struct OnboardingView: View {
    enum Page: Int, CaseIterable { case welcome, microphone, systemAudio, models, ready }

    @State var page: Page = .welcome
    var onDone: () -> Void

    private var installer: ModelInstaller { .shared }
    @State private var asking = false
    /// Internal so a preview can open on the failed state.
    @State var systemAudioProblem: String?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        VStack(spacing: 0) {
            Spacer(minLength: Studio.Space.xxl)
            content
                .id(page)
                // Reduce Motion: the same change, without the slide.
                .transition(reduceMotion ? .opacity : .push(from: .trailing))
            Spacer(minLength: Studio.Space.l)
            footer
        }
        .padding(.horizontal, Studio.Space.xxl)
        .padding(.bottom, Studio.Space.xl)
        .frame(width: 560, height: 480)
        .background(Studio.canvas)
        // A finished download moves on by itself.
        .onChange(of: modelsInstalled) { _, installed in
            if installed, page == .models { advance() }
        }
        // Back from System Settings: the note described the last attempt, not
        // this one, and Continue should be "try again" rather than "open it".
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            if page == .systemAudio { systemAudioProblem = nil }
        }
    }

    // MARK: - Pages

    @ViewBuilder
    private var content: some View {
        switch page {
        case .welcome:
            screen(
                Image(decorative: BrandMark.icon(256), scale: 2).resizable().frame(width: 96, height: 96),
                "Welcome to Meetfacts",
                "Keep the conversation. Meetfacts records your meetings and turns them into searchable transcripts on your Mac.")
        case .microphone:
            screen(
                symbol("mic.fill"),
                "Hear your side",
                "Meetfacts records your microphone, so you are on the transcript too. macOS will ask you to allow it.",
                note: micDenied ? "Microphone access is off. Turn Meetfacts on in Privacy & Security." : nil)
        case .systemAudio:
            screen(
                symbol("speaker.wave.2.fill"),
                "Hear the call",
                "To record the other people on the call, Meetfacts listens to your Mac’s audio. Choose Allow when macOS asks.",
                note: systemAudioProblem)
        case .models:
            screen(
                symbol("waveform"),
                "Transcribe on this Mac",
                modelsInstalled
                    ? "The speech models are installed. Transcription runs offline."
                    : "Meetfacts needs its speech models, \(downloadSize). They download once from Hugging Face; after that, transcribing works offline.",
                note: modelProblem,
                progress: downloadProgress)
        case .ready:
            screen(
                menuBarHero,
                "You’re all set",
                "Meetfacts lives in the menu bar. Click the M and choose Start Recording. When you stop, the transcript appears in Open Meetfacts.")
        }
    }

    private func screen(
        _ hero: some View, _ title: String, _ body: String, note: String? = nil, progress: Double? = nil
    ) -> some View {
        VStack(spacing: Studio.Space.l) {
            hero.frame(height: 96).padding(.bottom, Studio.Space.s)
            Text(title)
                .font(.system(size: 26, weight: .semibold))
                .foregroundStyle(Studio.textPrimary)
                .accessibilityAddTraits(.isHeader)
            Text(body)
                .font(.system(size: 14))
                .foregroundStyle(Studio.textSecondary)
                .multilineTextAlignment(.center)
                .lineSpacing(2)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: 380)
            if let progress {
                ProgressView(value: progress).frame(width: 240).tint(Studio.accentFill)
            }
            if let note {
                Text(note)
                    .font(.system(size: 12))
                    .foregroundStyle(Studio.errorInk)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: 380)
            }
        }
    }

    private func symbol(_ name: String) -> some View {
        ZStack {
            Circle().fill(Studio.accentFill.opacity(0.18))
            Image(systemName: name)
                .font(.system(size: 40, weight: .medium))
                .foregroundStyle(Studio.accentInk)
        }
        .frame(width: 96, height: 96)
    }

    /// A strip of menu bar with the M in it, so "the menu bar" has a picture.
    private var menuBarHero: some View {
        HStack(spacing: 14) {
            Image(systemName: "wifi")
            Image(systemName: "battery.75percent")
            Image(nsImage: MenuBarController.glyph(.idle))
                .renderingMode(.template)
                .padding(5)
                .background(RoundedRectangle(cornerRadius: 5).fill(Studio.accentFill.opacity(0.35)))
            Text("Mon 9:41").font(.system(size: 13, weight: .medium))
        }
        .foregroundStyle(Studio.textPrimary)
        .padding(.horizontal, Studio.Space.l)
        .frame(height: 36)
        .background(Capsule().fill(Studio.raised))
        .overlay(Capsule().stroke(Studio.lineSubtle))
        .accessibilityHidden(true)
    }

    // MARK: - Footer

    private var footer: some View {
        VStack(spacing: Studio.Space.m) {
            HStack(spacing: 8) {
                ForEach(Page.allCases, id: \.self) { each in
                    Circle()
                        .fill(each == page ? Studio.accentInk : Studio.lineSubtle)
                        .frame(width: 6, height: 6)
                }
            }
            // One element, not five unlabelled dots: where you are is the
            // information, and VoiceOver should say it.
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Step \(page.rawValue + 1) of \(Page.allCases.count)")
            Button(primaryTitle, action: primary)
                .buttonStyle(PrimaryButtonStyle())
                .keyboardShortcut(.defaultAction)
            .disabled(asking || downloading)
            // Always there, so the button above never moves between screens.
            Button(secondaryTitle ?? " ") { advance() }
                .buttonStyle(.plain)
                .font(.system(size: 12))
                .foregroundStyle(Studio.textSecondary)
                .opacity(secondaryTitle == nil ? 0 : 1)
                .disabled(secondaryTitle == nil)
        }
    }

    private var primaryTitle: String {
        switch page {
        case .welcome: return "Get Started"
        case .microphone: return micDenied ? "Open System Settings" : "Continue"
        case .systemAudio:
            if asking { return "Waiting for macOS…" }
            return systemAudioProblem == nil ? "Continue" : "Open System Settings"
        case .models:
            if let progress = downloadProgress { return "Downloading… \(Int(progress * 100))%" }
            if modelsInstalled { return "Continue" }
            return modelProblem == nil ? "Download" : "Try Again"
        case .ready: return "Start Using Meetfacts"
        }
    }

    private var secondaryTitle: String? {
        switch page {
        case .microphone where micDenied: return "Continue Without Microphone"
        case .systemAudio where systemAudioProblem != nil: return "Continue Without System Audio"
        case .models where !modelsInstalled: return downloading ? "Continue While It Downloads" : "Not Now"
        default: return nil
        }
    }

    private func primary() {
        switch page {
        case .welcome, .ready:
            advance()
        case .microphone:
            if micDenied {
                if let url = DoctorReport.checkMicrophone().settingsURL.flatMap(URL.init(string:)) {
                    NSWorkspace.shared.open(url)
                }
                return
            }
            asking = true
            Task {
                _ = await AVCaptureDevice.requestAccess(for: .audio)
                asking = false
                // Denied: stay, and say how to turn it on.
                if !micDenied { advance() }
            }
        case .systemAudio:
            guard systemAudioProblem != nil else { return askForSystemAudio() }
            // The permission lives in System Settings, and macOS will not ask
            // twice. Coming back here clears the note, so Continue tries again.
            if let url = DoctorReport.checkSystemAudio().settingsURL.flatMap(URL.init(string:)) {
                NSWorkspace.shared.open(url)
            }
        case .models:
            if modelsInstalled { return advance() }
            for model in missingModels { installer.download(model) }
        }
    }

    private func advance() {
        guard let next = Page(rawValue: page.rawValue + 1) else { return onDone() }
        withAnimation(reduceMotion ? .easeOut(duration: 0.15) : .easeInOut(duration: 0.35)) { page = next }
    }

    // MARK: - System audio

    /// There is no call that only asks; opening the tap for a moment is what
    /// makes macOS show its prompt, which is what Sound Check does.
    private func askForSystemAudio() {
        asking = true
        systemAudioProblem = nil
        let check = SoundCheck()
        check.start(micUID: Config.inputDeviceUID(), scope: Config.systemAudioScope()) { opened in
            check.stop()
            Task { @MainActor in
                asking = false
                if case .failure(let failure) = opened.system {
                    systemAudioProblem = failure.text
                } else {
                    advance()
                }
            }
        }
    }

    // MARK: - State

    private var micDenied: Bool {
        let status = AVCaptureDevice.authorizationStatus(for: .audio)
        return status == .denied || status == .restricted
    }

    private var missingModels: [LocalModel] {
        let _ = installer.generation
        return ModelsCommand.wanted().filter { (try? LocalModelStore.standard.ready($0)) == nil }
    }

    private var modelsInstalled: Bool { missingModels.isEmpty }

    private var downloading: Bool { missingModels.contains { installer.isDownloading($0) } }

    private var downloadSize: String {
        let bytes = missingModels.reduce(Int64(0)) { $0 + LocalModelDownload.size(of: $1) }
        return ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
    }

    private var downloadProgress: Double? {
        guard downloading else { return nil }
        let total = missingModels.reduce(Int64(0)) { $0 + LocalModelDownload.size(of: $1) }
        let got = missingModels.reduce(Int64(0)) { $0 + (installer.received[$1] ?? 0) }
        return total > 0 ? Double(got) / Double(total) : 0
    }

    private var modelProblem: String? {
        missingModels.lazy.compactMap { installer.messages[$0] }.first { $0.isProblem }?.text
    }
}

/// The accent capsule, drawn rather than tinted: a tinted system button
/// greys out whenever the window is not key, and this one is the only
/// thing on the screen to press.
private struct PrimaryButtonStyle: ButtonStyle {
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 14, weight: .semibold))
            .foregroundStyle(Studio.onAccentFill)
            .frame(width: 240, height: 40)
            .background(Capsule().fill(Studio.accentFill))
            .opacity(isEnabled ? (configuration.isPressed ? 0.8 : 1) : 0.6)
            .contentShape(Capsule())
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
            contentRect: .zero, styleMask: [.titled, .closable, .fullSizeContentView],
            backing: .buffered, defer: false)
        window.titlebarAppearsTransparent = true
        window.titleVisibility = .hidden
        window.isMovableByWindowBackground = true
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
