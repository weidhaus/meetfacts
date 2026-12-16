import AppKit
import EventKit
import SwiftUI

/// Everything that is a preference rather than a thing you do: one page of
/// the Settings window (`SettingsWindowController`), which lists the pages in
/// its sidebar.
///
/// The menu bar used to carry all of this — models, acknowledgements, login
/// item, updates — alongside the two controls anyone actually reaches for
/// mid-call. A dropdown that long is slow to read while a meeting is
/// starting, which is the one moment it has to be fast. So the menu keeps
/// recording and devices, and everything you set once lives here.
///
/// Short labels and at most a line under a control: the longer story is
/// behind an ⓘ (`SettingsHelp`).
struct SettingsSheet: View {
    enum Tab: String, CaseIterable, Identifiable {
        case home = "Home"
        case meetings = "Meetings"
        case models = "Models"
        case iphone = "iPhone"
        case summaries = "Summaries"
        case templates = "Templates"
        case export = "Export"
        case agents = "Agents"
        case general = "General"
        case licence = "Licence"
        case about = "About"

        var id: String { rawValue }

        var symbol: String {
            switch self {
            case .home: return "house"
            case .general: return "gearshape"
            case .meetings: return "calendar"
            case .models: return "waveform"
            case .summaries: return "sparkles"
            case .templates: return "list.bullet.rectangle"
            case .export: return "square.and.arrow.up"
            case .agents: return "point.3.connected.trianglepath.dotted"
            case .iphone: return "iphone"
            case .licence: return "key"
            case .about: return "info.circle"
            }
        }

        /// The sidebar's groups, in order; Home stands above them.
        enum Group: String, CaseIterable {
            case recording = "Recording"
            case after = "After the Meeting"
            case app = "Meetfacts"
        }

        var group: Group? {
            switch self {
            case .home: return nil
            case .meetings, .models, .iphone: return .recording
            case .summaries, .templates, .export, .agents: return .after
            case .general, .licence, .about: return .app
            }
        }

        /// One line under the page's title and on its Home tile.
        var summary: String {
            switch self {
            case .home: return "Meetfacts at a glance."
            case .meetings: return "Calendar, consent, stopping and alerts."
            case .models: return "The speech models that write transcripts."
            case .summaries: return "Which model summarizes, and what happens after."
            case .templates: return "The shape of a summary for each kind of meeting."
            case .export: return "Send finished meetings to a folder, Slack or Notion."
            case .agents: return "Let AI apps search your meetings."
            case .iphone: return "Let HoldFn on your iPhone use this Mac."
            case .general: return "Login, theme, recordings folder, audio."
            case .licence: return "Your plan, your key, and what Pro adds."
            case .about: return "Version, updates and acknowledgements."
            }
        }

        /// How wide the page's column may grow. Two-column pages and Home use
        /// a wide window's width; a list reads best narrower.
        var measure: CGFloat {
            switch self {
            case .home, .general, .meetings, .models, .summaries, .agents, .licence, .export: return 1040
            default: return SettingsSheet.width
            }
        }
    }

    let tab: Tab
    /// Opens another page: Home's tiles.
    var choose: (Tab) -> Void = { _ in }
    /// The page's content in place of the real one, for a snapshot that must
    /// not show the person's own licence or settings.
    var page: AnyView?
    @Environment(SessionsModel.self) private var model

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: Studio.Space.xl) {
                if tab != .home { title }
                if let page { page } else { pane }
            }
            .frame(maxWidth: tab.measure, alignment: .leading)
            .padding(.horizontal, Studio.Space.xxl)
            .padding(.top, 28)
            .padding(.bottom, Studio.Space.xxl)
            // The column centred in a wide window, rather than a strip down
            // its left with the rest empty.
            .frame(maxWidth: .infinity)
        }
        // A page cut off by the window shows its scroller as it opens, so
        // what is below the edge is seen to be there.
        .scrollIndicatorsFlash(onAppear: true)
        .frame(minWidth: Self.minWidth, maxWidth: .infinity, minHeight: 360, maxHeight: .infinity)
        .background(Studio.surface)
        // Its own window, so nothing is inherited from the library: the
        // accent, the theme and light or dark are all set here.
        .tint(Studio.accentInk)
        .id(model.themeGeneration)
        .preferredColorScheme(model.appearance.colorScheme)
    }

    /// The column of a one-column page.
    static let width: CGFloat = 680
    /// The narrowest the page gets as the window shrinks.
    static let minWidth: CGFloat = 560

    /// The page's name and what it is for.
    private var title: some View {
        VStack(alignment: .leading, spacing: Studio.Space.xs) {
            Text(tab.rawValue)
                .font(.system(size: 26, weight: .bold))
                .kerning(-0.4)
                .foregroundStyle(Studio.textPrimary)
                .accessibilityAddTraits(.isHeader)
            Text(tab.summary)
                .font(.system(size: 13))
                .foregroundStyle(Studio.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    @ViewBuilder
    private var pane: some View {
        switch tab {
        case .home: HomePane(choose: choose)
        case .general: GeneralSettings()
        case .meetings: MeetingSettings()
        case .models: ModelsPane()
        case .summaries: SummarySettings()
        case .templates: TemplatesSection()
        case .export: ExportSettings()
        case .agents: AgentsPane()
        case .iphone: IPhonePane()
        case .licence: LicencePane()
        case .about: AboutPane()
        }
    }
}

/// Two columns of sections side by side in a wide window, one under the
/// other in a narrow one. Each column keeps its own order, so what belongs
/// together stays together whichever way it is laid out.
struct SettingsColumns<Leading: View, Trailing: View>: View {
    @ViewBuilder var leading: Leading
    @ViewBuilder var trailing: Trailing

    /// Two cards of at least this width, and the gap between them.
    static var twoColumns: CGFloat { 2 * 360 + Studio.Space.xl }

    var body: some View {
        // A layout, not a width read after the fact: the first frame is
        // already right, so nothing reflows (and a narrow pane never draws
        // as two squeezed columns first).
        ColumnsLayout(minimum: Self.twoColumns, gap: Studio.Space.xl) {
            VStack(alignment: .leading, spacing: Studio.Space.xl) { leading }
            VStack(alignment: .leading, spacing: Studio.Space.xl) { trailing }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// Two subviews side by side, each half the width, from `minimum` up;
/// below it, one above the other at the full width.
private struct ColumnsLayout: Layout {
    let minimum: CGFloat
    let gap: CGFloat

    private func frames(_ width: CGFloat, _ subviews: Subviews) -> [CGRect] {
        guard subviews.count == 2 else {
            var y: CGFloat = 0
            return subviews.map { view in
                let h = view.sizeThatFits(ProposedViewSize(width: width, height: nil)).height
                defer { y += h + gap }
                return CGRect(x: 0, y: y, width: width, height: h)
            }
        }
        if width >= minimum {
            let column = (width - gap) / 2
            return subviews.enumerated().map { index, view in
                let h = view.sizeThatFits(ProposedViewSize(width: column, height: nil)).height
                return CGRect(x: CGFloat(index) * (column + gap), y: 0, width: column, height: h)
            }
        }
        let top = subviews[0].sizeThatFits(ProposedViewSize(width: width, height: nil)).height
        let bottom = subviews[1].sizeThatFits(ProposedViewSize(width: width, height: nil)).height
        return [CGRect(x: 0, y: 0, width: width, height: top),
                CGRect(x: 0, y: top + gap, width: width, height: bottom)]
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.width ?? minimum
        let height = frames(width, subviews).map(\.maxY).max() ?? 0
        return CGSize(width: width, height: height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        for (view, frame) in zip(subviews, frames(bounds.width, subviews)) {
            view.place(at: CGPoint(x: bounds.minX + frame.minX, y: bounds.minY + frame.minY),
                       proposal: ProposedViewSize(width: frame.width, height: frame.height))
        }
    }
}

/// An ⓘ that shows the longer story in a popover, so a page shows only its
/// controls. Hovering shows the same text as a tooltip.
struct SettingsHelp: View {
    let text: String
    @State private var shown = false

    var body: some View {
        Button { shown.toggle() } label: {
            Image(systemName: "info.circle")
                .font(.system(size: 12))
                .foregroundStyle(Studio.textSecondary)
        }
        .buttonStyle(.borderless)
        .help(text)
        .accessibilityLabel("More information")
        .accessibilityHint(text)
        .popover(isPresented: $shown, arrowEdge: .bottom) {
            Text(text)
                .font(.system(size: 12))
                .frame(width: 300, alignment: .leading)
                .fixedSize(horizontal: false, vertical: true)
                .padding(Studio.Space.m)
        }
    }
}

extension View {
    /// This view with an ⓘ after it that explains it.
    func settingsHelp(_ text: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            self
            SettingsHelp(text: text)
        }
    }
}

/// A save in one settings section that did not land, and a serial so the
/// same failure twice still redraws the section.
struct SettingFailure: Equatable {
    let section: String
    let text: String
    let serial: Int
}

/// Writing one setting, for every control in Settings.
///
/// The write comes first, and the control moves only once it has landed.
/// These used to be `try?` after the fact: a consent switch whose write
/// failed showed "on" while recordings started without asking.
enum SettingSave {
    static var failed: String {
        Config.isUnreadable()
            ? Config.Unreadable().description
            : "Meetfacts could not save this, so it is back as it was. Try again in a moment."
    }

    /// Write `value`, then hand it to `commit`. A write that throws commits
    /// nothing and returns false.
    @discardableResult
    static func attempt<T>(_ value: T, write: (T) throws -> Void, commit: (T) -> Void) -> Bool {
        do {
            try write(value)
        } catch {
            return false
        }
        commit(value)
        return true
    }
}

extension Binding {
    /// This control, saved through `write`. A failed write leaves the value
    /// where it was, and `failure` says so in `section`, which redraws the
    /// control from the value that is actually saved.
    @MainActor
    func saving(
        in section: String, _ failure: Binding<SettingFailure?>,
        write: @escaping (Value) throws -> Void
    ) -> Binding<Value> {
        Binding(
            get: { wrappedValue },
            set: { new in
                if SettingSave.attempt(new, write: write, commit: { wrappedValue = $0 }) {
                    if failure.wrappedValue?.section == section { failure.wrappedValue = nil }
                } else {
                    failure.wrappedValue = SettingFailure(
                        section: section, text: SettingSave.failed,
                        serial: (failure.wrappedValue?.serial ?? 0) + 1)
                    AccessibilityNotification.Announcement(SettingSave.failed).post()
                }
            })
    }
}

extension View {
    /// `refresh` when the pane appears, and whenever Meetfacts comes back to
    /// the front — usually from System Settings, where permissions and login
    /// items change. The window lives as long as the app, so read-once state
    /// would go stale.
    func onReturn(_ refresh: @escaping () -> Void) -> some View {
        onAppear(perform: refresh)
            .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
                refresh()
            }
    }
}

/// An explanation of the control above it, indented to sit under its label.
@ViewBuilder
func note(_ text: String) -> some View {
    Text(text)
        .font(.system(size: 12))
        .foregroundStyle(Studio.textSecondary)
        .fixedSize(horizontal: false, vertical: true)
        .padding(.leading, 20)
        .padding(.bottom, Studio.Space.xs)
}

/// A line in error ink, where the thing that failed is.
func problemLine(_ text: String) -> some View {
    Label(text, systemImage: "exclamationmark.triangle")
        .font(.system(size: 12))
        .foregroundStyle(Studio.errorInk)
        .fixedSize(horizontal: false, vertical: true)
}

/// A labelled block, so every settings pane has the same rhythm.
struct SettingsSection<Content: View>: View {
    let title: String
    var note: String?
    /// The longer story, behind an ⓘ by the title.
    var help: String?
    /// A save that failed, shown here when it belongs to this section.
    var failure: SettingFailure?
    @ViewBuilder var content: Content

    @Environment(\.colorSchemeContrast) private var contrast

    private var mine: SettingFailure? { failure?.section == title ? failure : nil }

    var body: some View {
        VStack(alignment: .leading, spacing: Studio.Space.s) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text(title)
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(Studio.textSecondary)
                    .accessibilityAddTraits(.isHeader)
                if let help { SettingsHelp(text: help) }
            }
            VStack(alignment: .leading, spacing: Studio.Space.s) {
                content
                    // Rebuilt after a refused write: a switch the click had
                    // already flipped is drawn again from the saved value.
                    .id(mine?.serial ?? 0)
                if let note {
                    Text(note)
                        .font(.system(size: 12))
                        .foregroundStyle(Studio.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if let mine { problemLine(mine.text) }
            }
            .padding(Studio.Space.m)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Studio.raised, in: RoundedRectangle(cornerRadius: Studio.Radius.card, style: .continuous))
            .raisedCardEdge(contrast)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

extension View {
    /// With Increase Contrast, a raised card's edge in the control ink: the
    /// raised grey alone is 1.07:1 against the page there. Cards that float
    /// (`floatingSurface`) draw their own.
    func raisedCardEdge(_ contrast: ColorSchemeContrast) -> some View {
        modifier(RaisedCardEdge(contrast: contrast))
    }
}

/// The card's edge. In light mode the fills alone part at about 1.1:1, so a
/// 1 pt lineSubtle rule draws the edge (the same as HoldFn); Increase
/// Contrast swaps it for the control ink, in both appearances.
private struct RaisedCardEdge: ViewModifier {
    let contrast: ColorSchemeContrast
    @Environment(\.colorScheme) private var scheme

    func body(content: Content) -> some View {
        content.overlay {
            if contrast == .increased || scheme == .light {
                RoundedRectangle(cornerRadius: Studio.Radius.card, style: .continuous)
                    .strokeBorder(contrast == .increased ? Studio.controlBorder : Studio.lineSubtle, lineWidth: 1)
            }
        }
    }
}

// MARK: - General

private struct GeneralSettings: View {
    @Environment(SessionsModel.self) private var model

    @State private var theme = Config.theme() ?? Studio.Theme.amber.id
    @State private var login = LoginItem.status
    @State private var commandQQuits = Config.commandQQuits()
    @State private var folder = Config.resolveRoot(cliOverride: nil)
    /// A folder chosen here: the next recording goes there.
    @State private var folderChanged = false
    @State private var cleanupMode = Config.audioCleanupMode()
    @State private var cleanupDays = Config.audioCleanupDays()
    @State private var failure: SettingFailure?
    /// Uninstall Meetfacts…'s confirmation, while it is up.
    @State private var uninstall: Uninstall.Plan?
    /// What goes, measured off the main thread; nil while it is.
    @State private var uninstallRows: [(title: String, bytes: Int64)]?
    @State private var hasLicence = false

    var body: some View {
        @Bindable var model = model
        SettingsColumns {
            SettingsSection(
                title: "Startup",
                note: AppLocation.isTemporary ? "Move Meetfacts to Applications first." : nil,
                help: "Meetfacts lives in the menu bar. Without this it only runs when you open it.",
                failure: failure
            ) {
                StartupControls(login: $login, failure: $failure)
            }

            SettingsSection(
                title: "Theme",
                help: "The colour of buttons, links and highlights. Backgrounds and text stay as they are.",
                failure: failure
            ) {
                Picker(
                    "Theme",
                    selection: $theme.saving(in: "Theme", $failure) { picked in
                        try Config.set("theme", to: picked)
                        Studio.current = Studio.Theme.named(picked)
                        model.themeGeneration += 1
                    }
                ) {
                    ForEach(Studio.Theme.all) { option in
                        Label {
                            Text(option.label)
                        } icon: {
                            // The theme's ink, which is drawn on these
                            // surfaces: four of the fills were 1.6:1 on white.
                            Image(systemName: "circle.fill")
                                .foregroundStyle(Studio.Token(light: option.inkLight, dark: option.inkDark).color)
                        }
                        .tag(option.id)
                    }
                }
                .pickerStyle(.inline)
                .labelsHidden()
            }

            SettingsSection(title: "Appearance", failure: failure) {
                Picker(
                    "Appearance",
                    selection: $model.appearance.saving(in: "Appearance", $failure) {
                        try Config.set("appearance", to: $0.rawValue)
                    }
                ) {
                    ForEach(AppearanceMode.allCases) { mode in
                        Label(mode.label, systemImage: mode.symbol).tag(mode)
                    }
                }
                .pickerStyle(.inline)
                .labelsHidden()
            }

            SettingsSection(
                title: "⌘Q", help: "Quitting stops the recorder too. ⌘W always just closes the window.",
                failure: failure
            ) {
                Picker(
                    "⌘Q",
                    selection: $commandQQuits.saving(in: "Closing", $failure) {
                        try Config.set("cmd_q_quits", to: $0)
                    }
                ) {
                    Text("Closes the window").tag(false)
                    Text("Quits Meetfacts").tag(true)
                }
                .pickerStyle(.radioGroup)
                .labelsHidden()
            }
        } trailing: {
            SettingsSection(
                title: "Recordings folder",
                help: "Audio, transcripts and summaries, one folder per session, on this Mac.",
                failure: failure
            ) {
                HStack(spacing: Studio.Space.s) {
                    Text((folder.path as NSString).abbreviatingWithTildeInPath)
                        .font(.system(size: 12).monospaced())
                        .foregroundStyle(Studio.textSecondary)
                        .lineLimit(1)
                        .truncationMode(.head)
                        .textSelection(.enabled)
                    Spacer(minLength: Studio.Space.s)
                    Button("Change…", action: chooseFolder)
                    Button("Show in Finder") {
                        NSWorkspace.shared.activateFileViewerSelecting([folder])
                    }
                }
                if folderChanged {
                    Text(Self.folderNote)
                        .font(.system(size: 12))
                        .foregroundStyle(Studio.textPrimary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }

            SettingsSection(
                title: "Recorded audio",
                help: "A session keeps its audio, transcript and summary. Once the transcript is written, choose what happens to the audio. Deleting is permanent, not the Trash: there is nothing left to play back, re-transcribe or re-diarize. Transcripts and summaries stay.",
                failure: failure
            ) {
                Picker(
                    "Audio",
                    selection: $cleanupMode.saving(in: "Recorded audio", $failure) { mode in
                        try Config.setAudioCleanup("mode", to: mode.rawValue)
                    }
                ) {
                    ForEach(AudioCleanupMode.allCases) { mode in
                        Text(mode.label).tag(mode)
                    }
                }
                .pickerStyle(.radioGroup)
                .labelsHidden()
                if cleanupMode == .afterDays {
                    Stepper(
                        "Delete audio older than \(cleanupDays) \(cleanupDays == 1 ? "day" : "days")",
                        value: $cleanupDays.saving(in: "Recorded audio", $failure) {
                            try Config.setAudioCleanup("days", to: $0)
                        },
                        in: AudioCleanup.daysRange
                    )
                }
                if let cleanupNote {
                    Text(cleanupNote)
                        .font(.system(size: 12))
                        .foregroundStyle(Studio.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }

            SettingsSection(
                title: "Uninstall",
                help: "Removes Meetfacts, its speech models, caches and logs from this Mac. Your recordings, settings, licence and trial stay."
            ) {
                Button("Uninstall Meetfacts…") {
                    let plan = Uninstall.live()
                    uninstallRows = nil
                    hasLicence = LicenceStore.record() != nil
                    uninstall = plan
                    // Gigabytes of models, walked file by file.
                    Task {
                        let rows = await Task.detached { Uninstall.present(plan, fileManager: FileManager()) }.value
                        if uninstall == plan { uninstallRows = rows }
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        // macOS is the record for the login item, not this switch.
        .onReturn { login = LoginItem.status }
        .sheet(isPresented: Binding(get: { uninstall != nil }, set: { if !$0 { uninstall = nil } })) {
            if let plan = uninstall {
                UninstallSheet(
                    rows: uninstallRows, kept: { Uninstall.keptHere(licence: $0) }, hasLicence: hasLicence,
                    recording: SessionsWindowController.shared.isRecording?() ?? false,
                    onCancel: { uninstall = nil },
                    onUninstall: { free, answer in Uninstall.start(plan, freeActivation: free, answer: answer) },
                    onQuit: {
                        // Not under a recording that started since.
                        guard !Uninstall.recordingNow else { return false }
                        // The sheet down first: AppKit will not quit under one.
                        uninstall = nil
                        DispatchQueue.main.async { Uninstall.quit(plan) }
                        return true
                    })
            }
        }
    }

    static let folderNote = "New recordings go here. Earlier ones stay where they are."

    /// The cost of a deleting mode, in one line: what people get wrong is
    /// that it is permanent. The rest is behind the section's ⓘ.
    private var cleanupNote: String? {
        switch cleanupMode {
        case .off: return nil
        case .afterTranscription, .afterDays: return "Permanent, not the Trash. Transcripts and summaries stay."
        }
    }

    /// A folder for new recordings: an existing one, or one made here.
    private func chooseFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.allowsMultipleSelection = false
        panel.directoryURL = folder
        panel.prompt = "Use This Folder"
        panel.message = "Choose where Meetfacts keeps new recordings, one folder per session."
        let chosen: (NSApplication.ModalResponse) -> Void = { response in
            guard response == .OK, let url = panel.url else { return }
            useFolder(url)
        }
        if let window = NSApp.keyWindow {
            panel.beginSheetModal(for: window, completionHandler: chosen)
        } else {
            panel.begin(completionHandler: chosen)
        }
    }

    /// Through the same save as every other setting: the path shown is the
    /// one in the config, or a failure says it is not.
    private func useFolder(_ url: URL) {
        let wanted = url.standardizedFileURL
        guard wanted.path != folder.standardizedFileURL.path else { return }
        let saved = $folder.saving(in: "Recordings", $failure) { try Config.set("recordings_dir", to: $0.path) }
        saved.wrappedValue = wanted
        guard folder == wanted else { return }
        folderChanged = true
        // The library lists this folder from now on, as the recorder does.
        model.reload()
    }
}

/// Open at login, and which copy of Meetfacts that opens when it isn't
/// this one: moved or renamed, the app left the switch on while the next
/// login started nothing, or an old copy.
struct StartupControls: View {
    @Binding var login: LoginItem.Status
    @Binding var failure: SettingFailure?

    var body: some View {
        let on = Binding(get: { login != .off }, set: { _ in login = LoginItem.status })
            .saving(in: "Startup", $failure) { try LoginItem.set(enabled: $0) }
        Toggle("Open Meetfacts at login", isOn: on)
            .disabled(AppLocation.isTemporary && login == .off)
        if case .stale(let path) = login {
            problemLine(Self.staleText(path))
            if !AppLocation.isTemporary {
                // The same write as switching it on: this copy's path.
                Button("Open This Copy at Login") { on.wrappedValue = true }
                    .padding(.leading, 20)
            }
        }
    }

    /// The other copy, as the app it is rather than the binary inside it. Pure.
    nonisolated static func staleText(_ path: String, exists: (String) -> Bool = FileManager.default.fileExists) -> String {
        let app = path.range(of: ".app/").map { String(path[..<$0.lowerBound]) + ".app" } ?? path
        let shown = (app as NSString).abbreviatingWithTildeInPath
        return exists(path)
            ? "At login, macOS opens \(shown), not this copy."
            : "Nothing opens at login: it was set for \(shown), which isn’t there any more."
    }
}

// MARK: - Meetings

/// The auto-stop rule as `AutoStop` applies it, in its own numbers, so the
/// help under the switch cannot drift from what the recorder does.
enum MeetingSettingsNote {
    static var text: String {
        let call = Int(AutoStop.quietAfterCall / 60)
        let room = Int(AutoStop.quietWithoutCall / 60)
        return "After \(call) minutes of quiet once the call app lets go of the microphone, or \(room) minutes "
            + "otherwise, Meetfacts says it is about to stop. It stops a minute later unless you keep recording. "
            + "It never stops while anyone is talking."
    }
}

/// The calendar, consent, stopping, and the nudge when a call starts.
///
/// Both of the first existed with nowhere to set them. Calendar access could
/// only be granted from a menu item that hid itself the moment it worked, so
/// there was no way to see it was on and no way to turn it off again; meeting
/// alerts were on by default and mentioned nowhere at all.
struct MeetingSettings: View {
    @Environment(SessionsModel.self) private var model
    @State private var calendar = Config.calendarEnabled()
    @State private var alerts = Config.meetingRemindersEnabled()
    /// Off unless someone turns it on: the owner switched the step off on
    /// 2026-10-10 (e46389b), and this only makes it a choice again.
    @State private var consent = Config.consentEnabled()
    /// On unless someone turns it off (`auto_stop`).
    @State private var autoStop = Config.load()?["auto_stop"] as? Bool ?? true
    /// On unless someone turns it off (`notify_transcript_ready`).
    @State private var transcriptReady = Config.notifyTranscriptReady()
    /// On unless someone turns it off (`live_transcript`).
    @State private var liveTranscript = Config.liveTranscriptEnabled()
    /// "Ask" unless someone picks "auto" (`speaker_names`).
    @State private var speakerNamesAuto = Config.speakerNamesAutomatic()
    /// Your name for your own track (`your_name`), as typed; saved on Return
    /// or when the field is left.
    @State private var yourName = Config.yourName() ?? ""
    @State private var savedName = Config.yourName() ?? ""
    @FocusState private var nameFocused: Bool
    /// Kept beside the toggle because the two can disagree: the preference
    /// lives in Meetfacts’ config and the permission lives with macOS, and
    /// removing the app takes the second away without touching the first.
    @State private var access = CalendarLookup.authorization
    @State private var problem: String?
    @State private var failure: SettingFailure?

    var body: some View {
        SettingsColumns {
            SettingsSection(
                title: "Calendar",
                help: "Checked when a recording starts, and at no other time. Attendee names come only from here, so this is what lets Meetfacts suggest who a voice belongs to."
            ) {
                if model.allowsPro {
                    calendarControls
                } else {
                    ProLocked(feature: .calendar)
                }
            }

            SettingsSection(
                title: "Speakers",
                help: "Your name is shown instead of “me” in every recording, old and new. Meetfacts suggests who the other voices are from the voices it remembers, the summary and the invite. Automatically, it names a voice only when two of those agree, and you can still undo it.",
                failure: failure
            ) {
                HStack(spacing: Studio.Space.s) {
                    Text("Your name")
                    TextField("Your name", text: $yourName, prompt: Text("me"))
                        .textFieldStyle(.roundedBorder)
                        .labelsHidden()
                        .frame(maxWidth: 220)
                        .focused($nameFocused)
                        .onSubmit(saveName)
                        .onChange(of: nameFocused) { if !nameFocused { saveName() } }
                }
                note("Shown instead of “me” in every recording.")
                Text("Names for the other voices")
                    .padding(.top, Studio.Space.xs)
                Picker(
                    "Suggested names",
                    selection: $speakerNamesAuto.saving(in: "Speakers", $failure) {
                        try Config.set("speaker_names", to: $0 ? "auto" : "ask")
                    }
                ) {
                    Text("Ask me to approve each one").tag(false)
                    Text("Approve automatically when two signals agree").tag(true)
                }
                .pickerStyle(.radioGroup)
                .labelsHidden()
            }

            SettingsSection(
                title: "Consent",
                help: "Before each recording, Meetfacts asks whether everyone agreed to be recorded, and saves your answer with the recording.",
                failure: failure
            ) {
                Toggle(
                    "Ask for consent before recording",
                    isOn: $consent.saving(in: "Consent", $failure) {
                        try Config.set("consent_enabled", to: $0)
                    })
            }

            SettingsSection(title: "Stopping", help: MeetingSettingsNote.text, failure: failure) {
                Toggle(
                    "Stop when the meeting seems over",
                    isOn: $autoStop.saving(in: "Stopping", $failure) {
                        try Config.set("auto_stop", to: $0)
                    })
            }
        } trailing: {
            SettingsSection(
                title: "While recording",
                help: "A draft of what is said, on the recording’s page in the library, a moment after it is said. Uses the speech model on this Mac, so it costs some battery. The full transcript is still written when you stop.",
                failure: failure
            ) {
                Toggle(
                    "Show a live transcript",
                    isOn: $liveTranscript.saving(in: "While recording", $failure) {
                        try Config.set("live_transcript", to: $0)
                    })
            }

            SettingsSection(
                title: "When a call starts",
                help: "Meetfacts notices a call making noise for a while, not a single ding, and says so once. It never starts recording on its own: the press is yours.",
                failure: failure
            ) {
                if model.allowsPro {
                    Toggle(
                        "Offer to record a call",
                        isOn: $alerts.saving(in: "When a call starts", $failure) {
                            try Config.set("meeting_reminders", to: $0)
                        })
                } else {
                    ProLocked(feature: .meetingAlerts)
                }
            }

            SettingsSection(title: "After a meeting", failure: failure) {
                Toggle(
                    "Notify me when the transcript is ready",
                    isOn: $transcriptReady.saving(in: "After a meeting", $failure) {
                        try Config.set("notify_transcript_ready", to: $0)
                    })
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        // Granted or taken back in System Settings while this was open.
        .onReturn { access = CalendarLookup.authorization }
    }

    /// Your name, in the setting and in every transcript still under "me"
    /// or the old name — in the background, then the library reads again.
    private func saveName() {
        let wanted = yourName.trimmingCharacters(in: .whitespaces)
        guard wanted != savedName else { return }
        let previous = savedName.isEmpty ? nil : savedName
        do {
            try Config.set("your_name", to: wanted)
        } catch {
            failure = SettingFailure(section: "Speakers", text: SettingSave.failed, serial: (failure?.serial ?? 0) + 1)
            return
        }
        savedName = wanted
        let dirs = model.sessions.map(\.dir)
        Task {
            await Task.detached(priority: .utility) {
                YourName.apply(wanted, replacing: previous, in: dirs)
            }.value
            model.reload()
        }
    }

    @ViewBuilder
    private var calendarControls: some View {
        Toggle("Name meetings and attendees from the calendar", isOn: $calendar)
            .onChange(of: calendar) { setCalendar() }
        if calendar && access != .fullAccess {
            // On in config, not granted by macOS: Meetfacts reads nothing
            // and, without this, says nothing either — a switch in the on
            // position is a claim that it works.
            problemLine("On, but macOS has not granted access.")
            Button(canAsk ? "Grant Access…" : "Open System Settings") {
                if canAsk {
                    requestCalendar()
                } else {
                    openPrivacySettings()
                }
            }
        }
        if !calendar && access == .fullAccess {
            note("Still allowed in System Settings › Privacy & Security › Calendars.")
        }
        if let problem { problemLine(problem) }
    }

    /// Asking for access is the moment the toggle is switched on, not app
    /// launch — the same rule as Reminders, and for the same reason: a
    /// recorder that demands your calendar before you have asked it for
    /// anything is a recorder people say no to.
    private func setCalendar() {
        guard calendar else {
            save(false)
            return
        }
        requestCalendar()
    }

    /// Whether macOS would still show a prompt. Once a refusal is on record it
    /// returns immediately without asking, so offering "Grant Access…" then
    /// would be a button that does nothing.
    private var canAsk: Bool { access != .denied && access != .restricted }

    private func requestCalendar() {
        Task {
            let granted = await CalendarLookup.requestAccess()
            access = CalendarLookup.authorization
            if granted {
                calendar = true
                save(true)
            } else {
                // macOS never prompts twice, so saying "try again" would be a
                // lie — the only way back is System Settings.
                calendar = false
                save(false)
                problem =
                    "Meetfacts does not have access to your calendar. System Settings › Privacy & Security › Calendars."
            }
        }
    }

    /// The switch follows what is saved: a write that fails puts it back.
    private func save(_ on: Bool) {
        do {
            try Config.set("calendar_enabled", to: on)
            problem = nil
        } catch {
            calendar = Config.calendarEnabled()
            problem = SettingSave.failed
        }
    }

    private func openPrivacySettings() {
        guard let url = URL(
            string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Calendars")
        else { return }
        NSWorkspace.shared.open(url)
    }
}

// MARK: - Summaries

/// The Summaries pane's wording that depends on something, apart from the
/// view so it can be checked.
enum SummarySettingsNotes {
    /// Where the automatic summary runs, from the same address Settings ›
    /// Summaries names below: "on this Mac" only while it is.
    static func automatic(elsewhere: String?) -> String {
        guard let elsewhere else {
            return "Runs a language model on this Mac. It costs time and battery, which is why it is a choice rather than a default."
        }
        return "Sends each transcript to \(elsewhere), where the model you chose writes the summary. It is a choice rather than a default because the transcript leaves this Mac."
    }

    /// Characters as minutes of conversation, about 900 a minute: "about 45
    /// minutes of talk". A number of characters means nothing to anyone
    /// choosing how much of a meeting gets read.
    static func spokenLength(_ characters: Int) -> String {
        let minutes = Double(characters) / 900
        guard minutes >= 57.5 else {
            return "about \(max(5, Int((minutes / 5).rounded()) * 5)) minutes of talk"
        }
        let halves = Int((minutes / 30).rounded())
        let hours = halves / 2
        let text = halves % 2 == 0 ? "\(hours)" : "\(hours)½"
        return "about \(text) \(halves == 2 ? "hour" : "hours") of talk"
    }
}

private struct SummarySettings: View {
    /// "about 55 min" for the menu, where "minutes of talk" ran past the card.
    static func short(_ chars: Int) -> String {
        SummarySettingsNotes.spokenLength(chars)
            .replacingOccurrences(of: " minutes of talk", with: " min").replacingOccurrences(of: " of talk", with: "")
    }

    @Environment(SessionsModel.self) private var model
    @State private var automatic = Config.summaryEnabled()
    @State private var autoName = Config.autoNameSessions()
    @State private var context = Config.summaryContext() ?? 0
    @State private var reminders = Config.remindersEnabled()
    @State private var remindersList = Config.remindersList() ?? ""
    @State private var lists: [String] = RemindersExport.lists()
    /// Kept beside the switch, as Calendar's is: the preference is
    /// Meetfacts', the permission is macOS's, and the two can disagree.
    @State private var remindersAccess = RemindersExport.authorization
    @State private var remindersProblem: String?
    /// Where summaries are sent when it is not this Mac, for the notes that
    /// would otherwise promise "on this Mac".
    @State private var elsewhere = SessionStore.summaryHost()
    @State private var failure: SettingFailure?
    @State private var notesOnRecord = Config.notesOpenOnRecord()

    /// Which model writes them comes first: it decides what the rest costs
    /// and where the transcript goes. What is set once and rarely again
    /// waits under Advanced.
    var body: some View {
        SettingsColumns {
            ModelList()
        } trailing: {
            SettingsSection(
                title: "After a recording",
                help: SummarySettingsNotes.automatic(elsewhere: elsewhere)
                    + " Naming only ever replaces a date: a calendar title, or a name you typed, is never overwritten.",
                failure: failure
            ) {
                if model.allowsPro {
                    Toggle(
                        "Summarize automatically",
                        isOn: $automatic.saving(in: "After a recording", $failure) {
                            try Config.set("summary_enabled", to: $0)
                        })
                    if elsewhere != nil {
                        note("Transcripts go to \(elsewhere ?? "") for this.")
                    }

                    Toggle(
                        "Name sessions from their summary",
                        isOn: $autoName.saving(in: "After a recording", $failure) {
                            try Config.set("auto_name", to: $0)
                        })
                } else {
                    // One lock for the pair: two locks one above the other
                    // put two Buy buttons in one box.
                    ProLocked(
                        headline: "Automatic summaries and naming are Pro features",
                        blurb: ProFeature.autoSummary.blurb + " " + ProFeature.autoName.blurb)
                }
            }

            SettingsSection(
                title: "Notes",
                help: "Notes float over the call. Type a few words as things happen, and the summary reads each against what was being said. Or open them from the menu bar: Take Notes… (⌘N).",
                failure: failure
            ) {
                Toggle(
                    "Open Notes when a recording starts",
                    isOn: $notesOnRecord.saving(in: "Notes", $failure) { try Config.set("notes_on_record", to: $0) })
            }

            SettingsSection(
                title: "Reminders",
                help: "Action items are added once, when a summary is written. Ticking one here ticks it there. Meetfacts never reads your reminders back, only the ones it made.",
                failure: failure
            ) {
                if model.allowsPro {
                    remindersControls
                } else {
                    ProLocked(
                        headline: "Reminders needs Meetfacts Pro",
                        blurb: "Send each summary’s action items to Apple Reminders.")
                }
            }

            SettingsSection(
                title: "Long meetings",
                help: "How much of a meeting the model reads in one go. A longer one is summarized in parts that are then joined: slower, but nothing at the end is cut off. Choose more only for a model made for long input.",
                failure: failure
            ) {
                    Picker(
                        "Reads at once",
                        selection: $context.saving(in: "Long meetings", $failure) { size in
                            // Zero means "follow the model", which is a removal
                            // rather than a value — otherwise changing models
                            // would keep the old model's number.
                            if size == 0 {
                                try Config.remove("summary_context")
                            } else {
                                try Config.set("summary_context", to: size)
                            }
                        }
                    ) {
                        Text("Default · " + Self.short(OMLXEngine.defaultContextChars)).tag(0)
                        ForEach([18_000, 40_000, 80_000, 200_000], id: \.self) { size in
                            Text(Self.short(size).prefix(1).uppercased() + Self.short(size).dropFirst())
                                .tag(size)
                        }
                    }
                    .pickerStyle(.menu)
                    // No fixedSize: in a narrow card the menu truncates rather
                    // than running past the card's edge.
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .onReturn {
            remindersAccess = RemindersExport.authorization
            lists = RemindersExport.lists()
            elsewhere = SessionStore.summaryHost()
        }
    }

    @ViewBuilder
    private var remindersControls: some View {
        Toggle("Add action items to Reminders", isOn: $reminders)
            .onChange(of: reminders) { setReminders() }
        if reminders {
            Picker(
                "List",
                selection: $remindersList.saving(in: "Reminders", $failure) { name in
                    if name.isEmpty {
                        try Config.remove("reminders_list")
                    } else {
                        try Config.set("reminders_list", to: name)
                    }
                }
            ) {
                Text("Default list").tag("")
                ForEach(lists, id: \.self) { name in
                    Text(name).tag(name)
                }
            }
            .pickerStyle(.menu)
            .labelsHidden()
            .fixedSize()
        }
        if reminders && remindersAccess != .fullAccess && remindersProblem == nil {
            problemLine("On, but macOS has not granted access. System Settings › Privacy & Security › Reminders.")
        }
        if let remindersProblem { problemLine(remindersProblem) }
    }

    /// Asking for access is the moment the toggle is switched on, not app
    /// launch: a recorder that demands your reminders before you have asked
    /// for anything is a recorder people say no to.
    private func setReminders() {
        guard reminders else {
            saveReminders(false)
            return
        }
        Task {
            let granted = await RemindersExport.requestAccess()
            remindersAccess = RemindersExport.authorization
            if granted {
                saveReminders(true)
                lists = RemindersExport.lists()
            } else {
                // macOS never prompts twice, so saying "try again" would be a
                // lie — the only way back is System Settings.
                reminders = false
                saveReminders(false)
                remindersProblem =
                    "Meetfacts does not have access to Reminders. System Settings › Privacy & Security › Reminders."
            }
        }
    }

    /// The switch follows what is saved: a write that fails puts it back.
    private func saveReminders(_ on: Bool) {
        do {
            try Config.set("reminders_enabled", to: on)
            remindersProblem = nil
        } catch {
            reminders = Config.remindersEnabled()
            remindersProblem = SettingSave.failed
        }
    }
}

// MARK: - About

struct AboutPane: View {
    nonisolated static let feedbackHelp = "Meetfacts is source-available on GitHub. Report an Issue opens a new issue with the app version, macOS version and Mac model filled in, and nothing else. You see it all before you send it; GitHub needs an account. Contribute shows how to send a fix."

    /// Sparkle's switches, as it keeps them (`Updater.automaticallyChecks`).
    @State private var checks = Updater.shared.automaticallyChecks
    @State private var installs = Updater.shared.automaticallyInstalls
    /// The iPhone beta link; nil hides the row (`Feedback.testFlight`).
    var beta: URL? = Feedback.testFlight

    private var version: String {
        let info = Bundle.main.infoDictionary
        let short = info?["CFBundleShortVersionString"] as? String ?? "—"
        let build = info?["CFBundleVersion"] as? String
        return build.map { "\(short) (\($0))" } ?? short
    }

    var body: some View {
        VStack(alignment: .leading, spacing: Studio.Space.xl) {
                // The tile about twice the cap height, half the cap height
                // from the name (Branding/brand.md).
                HStack(spacing: 6) {
                    Image(nsImage: AppIcon.image(points: 32))
                        .accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Meetfacts")
                            .font(.system(size: 22, weight: .semibold))
                            .kerning(-0.3)
                            .foregroundStyle(Studio.textPrimary)
                        Text("Version \(version)")
                            .font(.system(size: 12))
                            .foregroundStyle(Studio.textSecondary)
                            .textSelection(.enabled)
                    }
                }

                SettingsSection(title: "Updates") {
                    Toggle("Check for updates automatically", isOn: $checks)
                        .onChange(of: checks) {
                            Updater.shared.automaticallyChecks = checks
                            installs = Updater.shared.automaticallyInstalls
                        }
                        .settingsHelp("Once a day, from updates.meetfacts.com.")
                    Toggle("Install updates automatically", isOn: $installs)
                        .onChange(of: installs) { Updater.shared.automaticallyInstalls = installs }
                        .disabled(!checks)
                        .settingsHelp("An update installs when Meetfacts next quits. With this off, Meetfacts asks first.")
                    Button {
                        Updater.shared.checkForUpdates()
                    } label: {
                        Label("Check for Updates…", systemImage: "arrow.down.circle")
                    }
                }
                .disabled(!Updater.shared.canCheck)

                SettingsSection(title: "Feedback", help: Self.feedbackHelp) {
                    HStack(spacing: Studio.Space.s) {
                        Button {
                            NSWorkspace.shared.open(Feedback.currentIssue)
                        } label: {
                            Label("Report an Issue…", systemImage: "exclamationmark.bubble")
                        }
                        Button {
                            NSWorkspace.shared.open(Feedback.contributing)
                        } label: {
                            Label("Contribute", systemImage: "chevron.left.forwardslash.chevron.right")
                        }
                    }
                    if let beta {
                        Button {
                            NSWorkspace.shared.open(beta)
                        } label: {
                            Label("Try HoldFn for iPhone", systemImage: "iphone")
                        }
                        .settingsHelp("Join the beta on TestFlight. HoldFn for iPhone can sync meetings with Meetfacts.")
                    }
                }

                SettingsSection(
                    title: "Acknowledgements",
                    help: "What Meetfacts is built from, and the obligations that come with it, including your own when you record other people."
                ) {
                    Button {
                        let dir = FileManager.default.temporaryDirectory
                        if let url = try? Notices.write(to: dir) { NSWorkspace.shared.open(url) }
                    } label: {
                        Label("Open Acknowledgements", systemImage: "doc.text")
                    }
                }

                Text("Recordings and transcripts stay on this Mac.")
                    .font(.system(size: 12))
                    .foregroundStyle(Studio.textSecondary)
                    .settingsHelp("Meetfacts goes online only to activate a licence (Polar), check for updates (Sparkle) and download models (Hugging Face). A summary server you name under Summaries receives the transcripts it summarizes.")
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}
