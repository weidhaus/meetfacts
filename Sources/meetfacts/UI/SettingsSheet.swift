import AppKit
import EventKit
import SwiftUI

/// Everything that is a preference rather than a thing you do: one pane of
/// the Settings window (`SettingsWindowController`), which puts the panes in
/// its toolbar and the pane's name in its title.
///
/// The menu bar used to carry all of this — models, acknowledgements, login
/// item, updates — alongside the two controls anyone actually reaches for
/// mid-call. A dropdown that long is slow to read while a meeting is
/// starting, which is the one moment it has to be fast. So the menu keeps
/// recording and devices, and everything you set once lives here.
/// The visible height of the screen the Settings window is on. Not
/// `NSScreen.main`, the screen with the keyboard focus: with two displays
/// that capped a pane by the other one, and a window on a laptop under a
/// tall display ran off its screen.
@MainActor
@Observable
final class SettingsScreen {
    var height: CGFloat?
}

struct SettingsSheet: View {
    enum Tab: String, CaseIterable, Identifiable {
        case general = "General"
        case meetings = "Meetings"
        case models = "Models"
        case summaries = "Summaries"
        case export = "Export"
        case agents = "Agents"
        case licence = "Licence"
        case about = "About"

        var id: String { rawValue }

        var symbol: String {
            switch self {
            case .general: return "gearshape"
            case .meetings: return "calendar"
            case .models: return "waveform"
            case .summaries: return "sparkles"
            case .export: return "square.and.arrow.up"
            case .agents: return "point.3.connected.trianglepath.dotted"
            case .licence: return "key"
            case .about: return "info.circle"
            }
        }
    }

    let tab: Tab
    /// The visible height of the screen the window is on, which caps the
    /// pane's (`SettingsWindowController`).
    let screen: SettingsScreen
    @Environment(SessionsModel.self) private var model
    /// The pane's own height, measured: the window is as tall as the pane
    /// in front (`SettingsTabs.fit`), rather than every pane being as tall
    /// as the longest one.
    @State private var contentHeight: CGFloat = 0

    var body: some View {
        ScrollView {
            pane
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(Studio.Space.xl)
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { contentHeight = $0 }
        }
        // A pane cut off by the screen shows its scroller as it opens, so
        // what is below the edge is seen to be there.
        .scrollIndicatorsFlash(onAppear: true)
        .frame(width: Self.width, height: Self.height(for: contentHeight, screen: screen.height))
        .background(Studio.surface)
        // Its own window, so nothing is inherited from the library: the
        // accent, the theme and light or dark are all set here.
        .tint(Studio.accentInk)
        .id(model.themeGeneration)
        .preferredColorScheme(model.appearance.colorScheme)
    }

    static let width: CGFloat = 600

    /// The pane's height, up to what fits on the window's screen (`screen`,
    /// its visible height) under the title and toolbar; a taller pane
    /// scrolls. Not measured yet, the old fixed height, so the window never
    /// opens as a sliver.
    static func height(for content: CGFloat, screen: CGFloat?) -> CGFloat {
        guard content > 0 else { return 560 }
        return min(content, max(400, (screen ?? 900) - 140)).rounded(.up)
    }

    @ViewBuilder
    private var pane: some View {
        switch tab {
        case .general: GeneralSettings()
        case .meetings: MeetingSettings()
        case .models: ModelsPane()
        case .summaries: SummarySettings()
        case .export: ExportSettings()
        case .agents: AgentsPane()
        case .licence: LicencePane()
        case .about: AboutPane()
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
    /// A save that failed, shown here when it belongs to this section.
    var failure: SettingFailure?
    @ViewBuilder var content: Content

    @Environment(\.colorSchemeContrast) private var contrast

    private var mine: SettingFailure? { failure?.section == title ? failure : nil }

    var body: some View {
        VStack(alignment: .leading, spacing: Studio.Space.s) {
            Text(title)
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(Studio.textSecondary)
                .accessibilityAddTraits(.isHeader)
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
        overlay {
            if contrast == .increased {
                RoundedRectangle(cornerRadius: Studio.Radius.card, style: .continuous)
                    .strokeBorder(Studio.controlBorder, lineWidth: 1)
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
        VStack(alignment: .leading, spacing: Studio.Space.xl) {
            SettingsSection(
                title: "Startup",
                note: AppLocation.isTemporary
                    ? "Meetfacts is running from its disk image. Move it to Applications first, then turn this on."
                    : "Meetfacts lives in the menu bar. Without this it only runs when you open it.",
                failure: failure
            ) {
                StartupControls(login: $login, failure: $failure)
            }

            SettingsSection(
                title: "Theme",
                note: "The colour of buttons, links and highlights. Backgrounds and text stay as they are, so everything reads the same in every theme.",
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
                title: "Closing", note: "Quitting stops the recorder too. ⌘W always just closes the window.",
                failure: failure
            ) {
                Picker(
                    "⌘Q",
                    selection: $commandQQuits.saving(in: "Closing", $failure) {
                        try Config.set("cmd_q_quits", to: $0)
                    }
                ) {
                    Text("Closes the window, Meetfacts keeps running").tag(false)
                    Text("Quits Meetfacts").tag(true)
                }
                .pickerStyle(.radioGroup)
                .labelsHidden()
            }

            SettingsSection(
                title: "Recordings",
                note: "Audio, transcripts and summaries, one folder per session, on this Mac.",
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
                note: "A session keeps its audio, its transcript and its summary. Once the transcript is written, the audio has become text — choose what happens to it.",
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
                Text(cleanupNote)
                    .font(.system(size: 12))
                    .foregroundStyle(Studio.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            SettingsSection(
                title: "Uninstall",
                note: "Removes Meetfacts, its speech models, caches and logs from this Mac. Your recordings, settings, licence and trial stay."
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

    static let folderNote = "The next recording goes to this folder. One already running finishes "
        + "where it started, and recordings already made stay where they are."

    /// What the chosen mode means. The picker's labels are short; the cost
    /// of each — what can no longer be done with the session — is what
    /// people get wrong, so it is said here rather than left to the label.
    private var cleanupNote: String {
        switch cleanupMode {
        case .off:
            return "Recordings stay on disk until you delete the session."
        case .afterTranscription:
            return "The tracks go as soon as the transcript is written. Deletion is permanent, "
                + "not the Trash: the session keeps its transcript, summary and name, but there "
                + "is nothing left to play back, re-transcribe or re-diarize."
        case .afterDays:
            return "Audio of transcribed sessions older than the days above is deleted at "
                + "launch and after each transcription. Permanent, not the Trash; transcripts "
                + "and summaries stay."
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
    /// Kept beside the toggle because the two can disagree: the preference
    /// lives in Meetfacts’ config and the permission lives with macOS, and
    /// removing the app takes the second away without touching the first.
    @State private var access = CalendarLookup.authorization
    @State private var problem: String?
    @State private var failure: SettingFailure?

    var body: some View {
        VStack(alignment: .leading, spacing: Studio.Space.xl) {
            SettingsSection(title: "Calendar") {
                if model.allowsPro {
                    calendarControls
                } else {
                    ProLocked(
                        feature: .calendar,
                        note: "Sessions are still named after their date, and you can name any of them yourself.")
                }
            }

            SettingsSection(title: "Consent", failure: failure) {
                Toggle(
                    "Ask for consent before recording",
                    isOn: $consent.saving(in: "Consent", $failure) {
                        try Config.set("consent_enabled", to: $0)
                    })
                note("Before each recording, Meetfacts asks whether everyone agreed to be recorded, and saves your answer with the recording.")
            }

            SettingsSection(title: "Stopping", failure: failure) {
                Toggle(
                    "Stop when the meeting seems over",
                    isOn: $autoStop.saving(in: "Stopping", $failure) {
                        try Config.set("auto_stop", to: $0)
                    })
                note(MeetingSettingsNote.text)
            }

            SettingsSection(title: "While recording", failure: failure) {
                Toggle(
                    "Show a live transcript",
                    isOn: $liveTranscript.saving(in: "While recording", $failure) {
                        try Config.set("live_transcript", to: $0)
                    })
                note("On the recording’s page in the library, a draft of what is said, a moment after it is said. It uses the speech model on this Mac, so it costs some battery. The full transcript is still written when you stop. From the next recording on.")
            }

            SettingsSection(title: "When a call starts", failure: failure) {
                if model.allowsPro {
                    Toggle(
                        "Notice a call and offer to record it",
                        isOn: $alerts.saving(in: "When a call starts", $failure) {
                            try Config.set("meeting_reminders", to: $0)
                        })
                    note("Meetfacts watches for a call making noise for a while, not for a single notification ding, and says so once. It never starts recording on its own — the notification has a button, and the press is still yours.")
                } else {
                    ProLocked(
                        feature: .meetingAlerts,
                        note: "Recording from the menu bar works exactly as it does with Pro.")
                }
            }

            SettingsSection(title: "After a meeting", failure: failure) {
                Toggle(
                    "Notify me when the transcript is ready",
                    isOn: $transcriptReady.saving(in: "After a meeting", $failure) {
                        try Config.set("notify_transcript_ready", to: $0)
                    })
                note("Opening the recording in the library takes the notification away again.")
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        // Granted or taken back in System Settings while this was open.
        .onReturn { access = CalendarLookup.authorization }
    }

    @ViewBuilder
    private var calendarControls: some View {
        Toggle("Read the calendar for meeting titles and attendees", isOn: $calendar)
            .onChange(of: calendar) { setCalendar() }
        note("Checked when a recording starts, and nothing is read at any other time. Attendee names come from nowhere else — not from the audio, not from a window title — so this is what lets Meetfacts suggest who a voice belongs to.")
        if calendar && access != .fullAccess {
            // On in config, not granted by macOS: Meetfacts reads nothing
            // and, without this, says nothing either — a switch in the on
            // position is a claim that it works.
            problemLine("Switched on, but macOS has not granted access — Meetfacts is reading nothing.")
            Button(canAsk ? "Grant Access…" : "Open System Settings") {
                if canAsk {
                    requestCalendar()
                } else {
                    openPrivacySettings()
                }
            }
        }
        if !calendar && access == .fullAccess {
            note("macOS still lists Meetfacts under Calendars. Turning this off stops Meetfacts looking; to take the permission back, use System Settings › Privacy & Security › Calendars.")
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
    @State private var showingAdvanced = false
    @State private var failure: SettingFailure?
    @State private var notesOnRecord = Config.notesOpenOnRecord()

    /// Which model writes them comes first: it decides what the rest costs
    /// and where the transcript goes. What is set once and rarely again
    /// waits under Advanced.
    var body: some View {
        VStack(alignment: .leading, spacing: Studio.Space.xl) {
            ModelList()

            TemplatesSection()

            SettingsSection(title: "Notes", failure: failure) {
                Toggle(
                    "Open Notes when a recording starts",
                    isOn: $notesOnRecord.saving(in: "Notes", $failure) { try Config.set("notes_on_record", to: $0) })
                note("Notes float over the call; type a few words as things happen and the summary reads each against what was being said. Otherwise open them from the menu bar: Take Notes… (⌘N).")
            }

            SettingsSection(title: "After a recording", failure: failure) {
                if model.allowsPro {
                    Toggle(
                        "Summarize automatically",
                        isOn: $automatic.saving(in: "After a recording", $failure) {
                            try Config.set("summary_enabled", to: $0)
                        })
                    note(SummarySettingsNotes.automatic(elsewhere: elsewhere))

                    Toggle(
                        "Name sessions from their summary",
                        isOn: $autoName.saving(in: "After a recording", $failure) {
                            try Config.set("auto_name", to: $0)
                        })
                    note("Only ever replaces a date. A calendar title, or a name you typed, is never overwritten.")
                } else {
                    // One lock for the pair: two locks one above the other
                    // put two Buy buttons in one box.
                    ProLocked(
                        headline: "Automatic summaries and naming are Pro features",
                        blurb: ProFeature.autoSummary.blurb + " " + ProFeature.autoName.blurb,
                        note: "You can name any session yourself, in its title.")
                }
            }

            SettingsSection(title: "Reminders", failure: failure) {
                if model.allowsPro {
                    remindersControls
                } else {
                    ProLocked(
                        headline: "Reminders needs Meetfacts Pro",
                        blurb: "Action items come from summaries, which are part of Pro. With it, each summary’s action items can go straight into Apple Reminders.")
                }
            }

            DisclosureGroup(isExpanded: $showingAdvanced) {
                SettingsSection(
                    title: "Long meetings",
                    note: "How much of a meeting the model reads in one go. A longer one is summarized in parts that are then joined: slower, but nothing at the end is cut off. Choose more only for a model made for long input.",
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
                        Text("The model’s default, " + SummarySettingsNotes.spokenLength(OMLXEngine.defaultContextChars)).tag(0)
                        ForEach([18_000, 40_000, 80_000, 200_000], id: \.self) { size in
                            Text(SummarySettingsNotes.spokenLength(size).prefix(1).uppercased() + SummarySettingsNotes.spokenLength(size).dropFirst())
                                .tag(size)
                        }
                    }
                    .pickerStyle(.menu)
                    .fixedSize()
                }
                .padding(.top, Studio.Space.s)
            } label: {
                // Drawn as the Model list's own disclosures are: one style
                // of "more" on the page.
                Text("Advanced")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(Studio.textSecondary)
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
        Toggle("Add action items to Apple Reminders", isOn: $reminders)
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
        note("Added once, when a summary is written. Ticking an item here ticks it there — Meetfacts never reads your reminders back, only the ones it made.")
        if reminders && remindersAccess != .fullAccess && remindersProblem == nil {
            problemLine("Switched on, but macOS has not granted access — no action items go to Reminders. System Settings › Privacy & Security › Reminders.")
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

private struct AboutPane: View {
    /// Sparkle's switches, as it keeps them (`Updater.automaticallyChecks`).
    @State private var checks = Updater.shared.automaticallyChecks
    @State private var installs = Updater.shared.automaticallyInstalls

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
                    note("Once a day, from updates.meetfacts.com.")
                    Toggle("Download and install updates automatically", isOn: $installs)
                        .onChange(of: installs) { Updater.shared.automaticallyInstalls = installs }
                        .disabled(!checks)
                    note("An update installs when Meetfacts next quits. With this off, Meetfacts asks first.")
                    Button {
                        Updater.shared.checkForUpdates()
                    } label: {
                        Label("Check for Updates…", systemImage: "arrow.down.circle")
                    }
                }
                .disabled(!Updater.shared.canCheck)

                SettingsSection(
                    title: "Acknowledgements",
                    note: "What Meetfacts is built from, and the obligations that come with it — including your own, when you record other people."
                ) {
                    Button {
                        let dir = FileManager.default.temporaryDirectory
                        if let url = try? Notices.write(to: dir) { NSWorkspace.shared.open(url) }
                    } label: {
                        Label("Open Acknowledgements", systemImage: "doc.text")
                    }
                }

                Text("Recordings and transcripts stay on this Mac. Meetfacts goes online only to activate a licence (Polar), check for updates (Sparkle) and download models (Hugging Face). A summary server you name under Summaries receives the transcripts it summarizes.")
                    .font(.system(size: 12))
                    .foregroundStyle(Studio.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}
