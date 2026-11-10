import AVFoundation
import AppKit
import SwiftUI

/// The first launch, one screen at a time: welcome, microphone, system
/// audio, speech models, notifications, and a Sound Check to finish. Each
/// Continue does that screen's one thing — the system prompt, the download,
/// the test — and then moves on.
/// Shown at the first launch that finds the speech model missing, and
/// closed before its end, again — where it was left — at the next launch and
/// from Finish Setting Up Meetfacts… in the menu. Only its last button
/// finishes it.
struct OnboardingView: View {
    enum Page: Int, CaseIterable {
        case welcome, microphone, systemAudio, models, notifications, tryIt

        /// What the config keeps for a window left unfinished: a name, which
        /// survives pages being added or moved in a later version.
        var key: String { String(describing: self) }

        static func named(_ key: String?) -> Page? { allCases.first { $0.key == key } }
    }

    @State var page: Page = .welcome
    var onDone: () -> Void
    /// Told each page as it opens, so a window closed before its end opens
    /// there again (`OnboardingWindow.reached`).
    var onPage: (Page) -> Void = { _ in }
    /// The trial's days left, for the welcome; nil once it is not running.
    var trialDaysLeft: Int?
    /// Pro is on: the last page offers summaries.
    var showsSummaries = false
    /// The last page offers to open Meetfacts at login
    /// (`OnboardingWindow.offersLogin`).
    var offersLogin = false
    /// Where recordings are saved, as the last page says it.
    var recordingsFolder = (Config.resolveRoot(cliOverride: nil).path as NSString).abbreviatingWithTildeInPath
    /// Why nothing here is kept, finishing included, said on the welcome
    /// (`settingsProblem`); nil while the settings read.
    var settingsProblem: String?

    private var installer: ModelInstaller { .shared }
    @State private var asking = false
    @State private var askedForNotifications = false
    /// Internal so a preview can open on the failed state.
    @State var systemAudioProblem: String?
    @State private var autoSummary = Config.summaryEnabled()
    @State private var summaryFailure: SettingFailure?
    /// The closing Sound Check: owned here so it stops when the window does.
    @State private var check = OnboardingSoundCheck()
    /// The last page's "Open Meetfacts when you log in", applied by `finish`.
    @State private var openAtLogin = true
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// VoiceOver on the new page's title once it slides in: the button it
    /// was on stays put, and would otherwise be all it said.
    @AccessibilityFocusState private var titleFocused: Bool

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
        // Tall enough for the last page with its verdict, the summaries
        // choice and open at login, so nothing there is squeezed.
        .frame(width: 560, height: 640)
        .background(Studio.canvas)
        .onDisappear { check.stop() }
        .onAppear { onPage(page) }
        .onChange(of: page) { _, new in onPage(new) }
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
                "Keep the conversation. Meetfacts records your meetings and turns them into searchable transcripts on your Mac."
                    + (Self.trialLine(trialDaysLeft).map { " " + $0 } ?? ""),
                note: settingsProblem)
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
        case .notifications:
            screen(
                symbol("bell.badge"),
                "Know when it’s ready",
                "Meetfacts tells you when a transcript is ready, and when something needs you — a microphone that went quiet, a recording that ran long. macOS will ask you to allow notifications.")
        case .tryIt:
            tryIt
        }
    }

    /// The last screen is a test, not a congratulation: five seconds of the
    /// same meter the menu's Sound Check shows, so the first recording is
    /// not also the first time anyone finds out whether the call is heard.
    private var tryIt: some View {
        VStack(spacing: Studio.Space.l) {
            Text("Try a Sound Check")
                .font(.system(size: 26, weight: .semibold))
                .foregroundStyle(Studio.textPrimary)
                .accessibilityAddTraits(.isHeader)
                .accessibilityFocused($titleFocused)
            Text("Say something while a little sound plays on your Mac — a video will do. Both bars should move.")
                .font(.system(size: 14))
                .foregroundStyle(Studio.textSecondary)
                .multilineTextAlignment(.center)
                .lineSpacing(2)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: 380)
            SoundCheckMeter(view: check.meter)
                .frame(width: 260, height: 84)
                .padding(.vertical, Studio.Space.s)
                .padding(.horizontal, Studio.Space.s)
                .floatingSurface()
                // Each bar is its own element, named after its row and read
                // as a level (`SoundCheckView`); the verdict is read below.
                .accessibilityElement(children: .contain)
                .accessibilityLabel("Sound Check levels")
            if check.phase == .done {
                Label(check.verdict.text, systemImage: check.verdict.ok ? "checkmark.circle" : "exclamationmark.triangle")
                    .font(.system(size: 12))
                    .foregroundStyle(check.verdict.ok ? Studio.textPrimary : Studio.errorInk)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: 400)
            }
            if showsSummaries { summariesChoice }
            VStack(spacing: Studio.Space.xs) {
                Text("To record, click the M in the menu bar and choose Start Recording. Your recordings, transcripts and summaries are under Open Meetfacts… in the same menu.")
                Text("Recordings are saved in \(recordingsFolder) on this Mac. Settings › General changes the folder.")
                // No-break spaces: the path wrapped after "›" at this width.
                Text("Recordings stop on their own once a meeting seems over. In Settings\u{00A0}›\u{00A0}Meetings, you can turn on a consent question before each recording.")
            }
            .font(.system(size: 12))
            .foregroundStyle(Studio.textSecondary)
            .multilineTextAlignment(.center)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: 420)
            if offersLogin {
                Toggle("Open Meetfacts when you log in", isOn: $openAtLogin)
                    .toggleStyle(.checkbox)
                    .font(.system(size: 13))
                    .foregroundStyle(Studio.textPrimary)
            }
        }
    }

    /// What the welcome says while the settings file can't be read: that
    /// this window, finished or not, opens again at every launch until it
    /// can, rather than coming back without a word. Pure.
    nonisolated static func settingsProblem(unreadable: Bool) -> String? {
        unreadable ? Config.Unreadable().description + " Until then, this window opens at every launch." : nil
    }

    /// The welcome's word on the trial, while it runs. Pure.
    nonisolated static func trialLine(_ daysLeft: Int?) -> String? {
        guard let daysLeft, daysLeft > 0 else { return nil }
        return daysLeft >= Trial.days
            ? "Pro features are free for \(Trial.days) days."
            : "Pro features are free for \(daysLeft) more \(daysLeft == 1 ? "day" : "days")."
    }

    /// The trial's main work, offered where it starts rather than left in
    /// Settings for someone to find after the trial has run out.
    private var summariesChoice: some View {
        VStack(spacing: 2) {
            Toggle(
                "Summarize each meeting when its transcript is ready",
                isOn: $autoSummary.saving(in: "Summaries", $summaryFailure) {
                    try Config.set("summary_enabled", to: $0)
                })
                .toggleStyle(.checkbox)
                .font(.system(size: 13))
                .foregroundStyle(Studio.textPrimary)
                .id(summaryFailure?.serial ?? 0)
            Text(summaryFailure?.text ?? "Part of Pro, free during your trial. Change it any time in Settings › Summaries.")
                .font(.system(size: 12))
                .foregroundStyle(summaryFailure == nil ? Studio.textSecondary : Studio.errorInk)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: 420)
        }
    }

    private func screen(
        _ hero: some View, _ title: String, _ body: String, note: String? = nil, progress: Double? = nil
    ) -> some View {
        VStack(spacing: Studio.Space.l) {
            hero.frame(height: 96).padding(.bottom, Studio.Space.s)
                // The picture says what the title says; read once.
                .accessibilityHidden(true)
            Text(title)
                .font(.system(size: 26, weight: .semibold))
                .foregroundStyle(Studio.textPrimary)
                .accessibilityAddTraits(.isHeader)
                .accessibilityFocused($titleFocused)
            Text(body)
                .font(.system(size: 14))
                .foregroundStyle(Studio.textSecondary)
                .multilineTextAlignment(.center)
                .lineSpacing(2)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: 380)
                // Room for the longest, Notifications' four lines, on every
                // page: the pages are centred, and a page with more to say
                // stood its picture and title higher than the rest, so they
                // jumped as you paged.
                .frame(minHeight: Self.bodyHeight, alignment: .top)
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

    /// Four lines of the 14 pt body with its 2 pt spacing.
    private static let bodyHeight = 4 * ((ReadingSize.naturalLine[14] ?? 17) + 2) - 2

    private func symbol(_ name: String) -> some View {
        ZStack {
            Circle().fill(Studio.accentFill.opacity(0.18))
            Image(systemName: name)
                .font(.system(size: 40, weight: .medium))
                .foregroundStyle(Studio.accentInk)
        }
        .frame(width: 96, height: 96)
    }

    // MARK: - Footer

    private var footer: some View {
        VStack(spacing: Studio.Space.m) {
            HStack(spacing: 8) {
                // The others in the control ink, 3:1 and more on the canvas:
                // in the decorative line colour they were 1.3:1.
                ForEach(Page.allCases, id: \.self) { each in
                    Circle()
                        .fill(each == page ? Studio.accentInk : Studio.controlBorder)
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
                .disabled(asking || downloading || check.isListening)
            // Always there, so the button above never moves between screens.
            // Esc where it means "not now" — the download, the test — and
            // nowhere it would start a test again or give up a permission.
            Button(secondaryTitle ?? " ", action: secondary)
                .keyboardShortcut(Self.escapes(secondaryTitle) ? .cancelAction : nil)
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
        case .notifications: return asking ? "Waiting for macOS…" : "Continue"
        case .tryIt:
            switch check.phase {
            case .idle: return "Start Sound Check"
            case .listening(let left): return "Listening… \(left)"
            case .done: return "Start Using Meetfacts"
            }
        }
    }

    /// The secondary buttons Esc presses.
    nonisolated static func escapes(_ title: String?) -> Bool {
        title == "Not Now" || title == "Skip the Test"
    }

    private var secondaryTitle: String? {
        switch page {
        case .microphone where micDenied: return "Continue Without Microphone"
        case .systemAudio where systemAudioProblem != nil: return "Continue Without System Audio"
        case .models where !modelsInstalled: return downloading ? "Continue While It Downloads" : "Not Now"
        // Always a way on: macOS may never show its prompt (asked before,
        // or Focus holding it back), and the answer is not needed to continue.
        case .notifications: return "Not Now"
        case .tryIt where check.phase == .idle: return "Skip the Test"
        case .tryIt where check.phase == .done: return "Test Again"
        default: return nil
        }
    }

    private func secondary() {
        switch page {
        case .tryIt where check.phase == .done: check.start()
        case .tryIt: finish()
        default: advance()
        }
    }

    private func finish() {
        check.stop()
        if offersLogin, openAtLogin {
            do {
                try LoginItem.set(enabled: true)
            } catch {
                FileHandle.standardError.write(Data("open at login was not set up: \(error.localizedDescription)\n".utf8))
            }
        }
        onDone()
    }

    private func primary() {
        switch page {
        case .welcome:
            advance()
        case .notifications:
            // Asked here, where what they are for has just been said, rather
            // than at launch before anything has happened. Pressed again
            // after the wait below, it moves on without asking twice.
            guard !askedForNotifications else { return advance() }
            askedForNotifications = true
            asking = true
            Notifications.ask { _ in
                guard page == .notifications else { return }
                asking = false
                advance()
            }
            // Whatever macOS does, Continue works again after a few seconds.
            Task {
                try? await Task.sleep(for: .seconds(4))
                if page == .notifications { asking = false }
            }
        case .tryIt:
            if check.phase == .done { finish() } else { check.start() }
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
            for model in missingModels { installer.download(model, retryWhenOnline: true) }
        }
    }

    private func advance() {
        guard let next = Page(rawValue: page.rawValue + 1) else { return finish() }
        withAnimation(Self.paging(reduceMotion)) { page = next }
        AccessibilityNotification.Announcement("Step \(next.rawValue + 1) of \(Page.allCases.count)").post()
        DispatchQueue.main.asyncAfter(deadline: .now() + (reduceMotion ? 0.2 : 0.4)) { titleFocused = true }
    }

    /// The art direction's ease-out for entrances (§6), or with Reduce
    /// Motion a short fade, the push being dropped (`transition`).
    nonisolated static func paging(_ reduceMotion: Bool) -> Animation {
        reduceMotion ? .easeOut(duration: 0.15) : .timingCurve(0.16, 1, 0.3, 1, duration: 0.35)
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

/// The closing Sound Check: the same two recorders the menu's Sound Check
/// opens, for five seconds, on the same meter view.
@MainActor
@Observable
final class OnboardingSoundCheck {
    enum Phase: Equatable {
        case idle
        case listening(Int)
        case done
    }

    static let seconds = 5

    /// The verdict is said as it appears: the bars stop and the text below
    /// them changes, and neither is where VoiceOver is.
    private(set) var phase = Phase.idle {
        didSet {
            if phase == .done, oldValue != .done { AccessibilityNotification.Announcement(verdict.text).post() }
        }
    }
    private(set) var verdict = Verdict(text: "", ok: false)
    var isListening: Bool { if case .listening = phase { return true } else { return false } }

    @ObservationIgnored let meter = SoundCheckView(rows: 2)
    @ObservationIgnored private var check: SoundCheck?
    @ObservationIgnored private var timer: Timer?
    @ObservationIgnored private var micPeak = 0.0
    @ObservationIgnored private var systemPeak = 0.0
    @ObservationIgnored private var micFailure: String?
    @ObservationIgnored private var systemFailure: String?
    @ObservationIgnored private var activityObserver: NSObjectProtocol?

    /// Whether Meetfacts is recording. The check opens the same microphone
    /// and tap a recording does, and two of each at once is asking for the
    /// stall RecordingSession.start works around. Swappable for selftest.
    @ObservationIgnored var recording: () -> Bool = {
        guard let activity = SessionsWindowController.shared.activity else { return false }
        return SessionStore.list().contains { activity($0.dir) == .recording }
    }

    nonisolated static let recordingStarted = Verdict(
        text: "Stopped for the recording that just started. Test again once it has ended.", ok: false)

    init() {
        meter.setLabel("Microphone", row: 0)
        meter.setLabel("System audio", row: 1)
    }

    struct Verdict: Equatable, Sendable {
        let text: String
        let ok: Bool
    }

    func start() {
        stop()
        guard !recording() else {
            verdict = Self.recordingStarted
            phase = .done
            return
        }
        micPeak = 0
        systemPeak = 0
        micFailure = nil
        systemFailure = nil
        meter.reset()
        meter.setLabel("Microphone · opening…", row: 0)
        meter.setLabel("System audio · opening…", row: 1)
        let check = SoundCheck()
        self.check = check
        check.start(micUID: Config.inputDeviceUID(), scope: Config.systemAudioScope()) { [weak self] opened in
            Task { @MainActor in self?.opened(opened, by: check) }
        }
        // Held at the full count until the devices are open: opening the
        // tap can take a second or two, and those are not listening.
        phase = .listening(Self.seconds)
        activityObserver = NotificationCenter.default.addObserver(
            forName: .sessionActivityChanged, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.stopIfRecording() }
        }
    }

    func stop() {
        timer?.invalidate()
        timer = nil
        check?.stop()
        check = nil
        if let activityObserver { NotificationCenter.default.removeObserver(activityObserver) }
        activityObserver = nil
    }

    /// A recording started from the menu mid-check gets the devices.
    private func stopIfRecording() {
        guard check != nil, recording() else { return }
        stop()
        verdict = Self.recordingStarted
        phase = .done
    }

    private func opened(_ opened: SoundCheck.Opened, by opener: SoundCheck) {
        // Stopped while the devices were opening.
        guard check === opener else { return }
        let began = Date()
        timer = Timer.scheduledTimer(withTimeInterval: 1.0 / 20, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick(since: began) }
        }
        switch opened.mic {
        case .success(let name): meter.setLabel("Microphone · \(name)", row: 0)
        case .failure(let failure):
            micFailure = failure.text
            meter.setLabel("⚠ \(failure.text)", row: 0) // R8-shell: warning: true
        }
        switch opened.system {
        case .success: meter.setLabel("System audio", row: 1)
        case .failure(let failure):
            systemFailure = failure.text
            meter.setLabel("⚠ \(failure.text)", row: 1) // R8-shell: warning: true
        }
    }

    private func tick(since began: Date) {
        guard let check else { return }
        let mic = check.micLevel
        let system = check.systemLevel
        meter.setLevel(mic, row: 0)
        meter.setLevel(system, row: 1)
        micPeak = max(micPeak, SoundCheckView.meterFraction(mic))
        systemPeak = max(systemPeak, SoundCheckView.meterFraction(system))
        let left = Self.seconds - Int(Date().timeIntervalSince(began))
        guard left <= 0 else {
            if phase != .listening(left) { phase = .listening(left) }
            return
        }
        stop()
        verdict = Self.verdict(
            micPeak: micPeak, systemPeak: systemPeak, micFailure: micFailure, systemFailure: systemFailure)
        phase = .done
    }

    /// A bar "moved" past about -40 dB: ordinary speech is well over it, a
    /// quiet room well under.
    nonisolated static let heard = 0.35

    /// What the five seconds showed, and the one thing to do about it.
    nonisolated static func verdict(
        micPeak: Double, systemPeak: Double, micFailure: String?, systemFailure: String?
    ) -> Verdict {
        if let micFailure {
            return Verdict(
                text: "The microphone did not open (\(micFailure.lowercased())). Choose another under "
                    + "Microphone in the M menu, then test again.",
                ok: false)
        }
        guard micPeak >= heard else {
            return Verdict(
                text: "The microphone bar stayed still. Check that it is on and not muted, or choose "
                    + "another under Microphone in the M menu.",
                ok: false)
        }
        if let systemFailure {
            return Verdict(
                text: "Your microphone came through, but system audio did not open "
                    + "(\(systemFailure.lowercased())). The call side would not be recorded.",
                ok: false)
        }
        guard systemPeak >= heard else {
            return Verdict(
                text: "Your microphone came through. The system bar stayed still — fine if nothing "
                    + "was playing; play something and test again to hear the call side.",
                ok: true)
        }
        return Verdict(text: "Both bars moved: Meetfacts hears you and your Mac. You’re ready.", ok: true)
    }
}

/// The menu's level meter, in a SwiftUI page.
private struct SoundCheckMeter: NSViewRepresentable {
    let view: SoundCheckView

    func makeNSView(context: Context) -> SoundCheckView { view }
    func updateNSView(_ nsView: SoundCheckView, context: Context) {}
}

/// The accent capsule, drawn rather than tinted: a tinted system button
/// greys out whenever the window is not key, and this one is the only
/// thing on the screen to press.
///
/// It is disabled only while busy, and then it carries the news —
/// "Downloading… 42%", "Listening… 5" — so it stays opaque and only stops
/// taking clicks: faded to 60%, that text was 2.4:1.
struct PrimaryButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 14, weight: .semibold))
            .foregroundStyle(Studio.onAccentFill)
            .frame(width: 240, height: 40)
            .background(Capsule().fill(Studio.accentFill))
            .opacity(configuration.isPressed ? 0.8 : 1)
            .contentShape(Capsule())
    }
}

/// A plain window rather than a sheet: Meetfacts is a menu-bar agent with no
/// window to hang one from.
@MainActor
final class OnboardingWindow {
    static let shared = OnboardingWindow()
    private var window: NSWindow?
    /// What the app was before onboarding made it a regular one.
    private var previousPolicy: NSApplication.ActivationPolicy?
    private var closeObserver: NSObjectProtocol?

    var isOpen: Bool { window?.isVisible ?? false }

    /// The config key for the page an unfinished window was left on.
    nonisolated static let stepKey = "onboarding_step"

    /// The page it was last on, while it is unfinished.
    static var reached: OnboardingView.Page? {
        OnboardingView.Page.named(Config.load()?[stepKey] as? String)
    }

    /// Never finished, and the speech model is missing — or it was begun and
    /// left before its end (`reached`). An install that works and never saw
    /// this window is left alone after an update.
    static var isNeeded: Bool {
        guard !Config.onboarded() else { return false }
        return reached != nil || (try? LocalModelStore.standard.ready(ModelsCommand.wanted()[0])) == nil
    }

    /// The last page offers to open at login: not set up already, an app
    /// bundle, and not one running from its disk image (`AppLocation`).
    static var offersLogin: Bool {
        !LoginItem.isEnabled && !AppLocation.isTemporary && Bundle.main.bundlePath.hasSuffix(".app")
    }

    func showIfNeeded() {
        guard Self.isNeeded else { return }
        show()
    }

    /// Open, where it was left. Done finishes it; closed, it is still needed.
    func show() {
        if let window, window.isVisible {
            NSApp.activate(ignoringOtherApps: true)
            return window.makeKeyAndOrderFront(nil)
        }
        let window = self.window ?? NSWindow(
            contentRect: .zero, styleMask: [.titled, .closable, .fullSizeContentView],
            backing: .buffered, defer: false)
        window.titlebarAppearsTransparent = true
        window.titleVisibility = .hidden
        window.isMovableByWindowBackground = true
        window.isReleasedWhenClosed = false
        let entitlement = LicenceCache.shared.entitlement()
        let view = OnboardingView(
            page: Self.reached ?? .welcome,
            onDone: { [weak window] in
                try? Config.set("onboarded", to: true)
                try? Config.remove(Self.stepKey)
                window?.close()
            },
            onPage: { try? Config.set(Self.stepKey, to: $0.key) },
            trialDaysLeft: { if case .trial(let left) = entitlement { return left } else { return nil } }(),
            showsSummaries: entitlement.allowsPro, offersLogin: Self.offersLogin,
            settingsProblem: OnboardingView.settingsProblem(unreadable: Config.isUnreadable()))
        let host = NSHostingView(
            rootView: view.preferredColorScheme(AppearanceMode.named(Config.appearanceMode()).colorScheme))
        window.contentView = host
        window.setContentSize(host.fittingSize)
        window.center()
        self.window = window
        becomeRegular(while: window)
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
    }

    /// A Dock tile and a ⌘-Tab entry while onboarding is open. Three of its
    /// pages send you to System Settings, and as a menu-bar agent the window
    /// was then lost behind it with no way back. The library and Settings
    /// windows do the same for themselves; this hands the policy back to
    /// whatever it was when it closes, unless one of them still needs it.
    private func becomeRegular(while window: NSWindow) {
        if previousPolicy == nil { previousPolicy = NSApp.activationPolicy() }
        NSApp.setActivationPolicy(.regular)
        // ⌘W, ⌘Q and the Edit menu, as in any window.
        SessionsWindowController.shared.installMainMenu()
        if let closeObserver { NotificationCenter.default.removeObserver(closeObserver) }
        closeObserver = NotificationCenter.default.addObserver(
            forName: NSWindow.willCloseNotification, object: window, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.closed() }
        }
    }

    private func closed() {
        if let previousPolicy {
            NSApp.setActivationPolicy(Self.policyAfterClosing(
                previous: previousPolicy, othersOpen: SessionsWindowController.shared.hasOpenWindow))
        }
        previousPolicy = nil
        if let closeObserver { NotificationCenter.default.removeObserver(closeObserver) }
        closeObserver = nil
    }

    /// Back to what it was — unless the library or Settings opened in the
    /// meantime, which keeps its Dock tile until it closes.
    nonisolated static func policyAfterClosing(
        previous: NSApplication.ActivationPolicy, othersOpen: Bool
    ) -> NSApplication.ActivationPolicy {
        othersOpen ? .regular : previous
    }
}
