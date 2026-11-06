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
struct SettingsSheet: View {
    enum Tab: String, CaseIterable, Identifiable {
        case general = "General"
        case meetings = "Meetings"
        case models = "Models"
        case summaries = "Summaries"
        case licence = "Licence"
        case about = "About"

        var id: String { rawValue }

        var symbol: String {
            switch self {
            case .general: return "gearshape"
            case .meetings: return "calendar"
            case .models: return "waveform"
            case .summaries: return "sparkles"
            case .licence: return "key"
            case .about: return "info.circle"
            }
        }
    }

    let tab: Tab
    @Environment(SessionsModel.self) private var model

    var body: some View {
        ScrollView {
            pane
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(Studio.Space.xl)
        }
        .frame(width: 600, height: 560)
        .background(Studio.surface)
        // Its own window, so nothing is inherited from the library: the
        // accent, the theme and light or dark are all set here.
        .tint(Studio.accentInk)
        .id(model.themeGeneration)
        .preferredColorScheme(model.appearance.colorScheme)
    }

    @ViewBuilder
    private var pane: some View {
        switch tab {
        case .general: GeneralSettings()
        case .meetings: MeetingSettings()
        case .models: ModelsPane()
        case .summaries: SummarySettings()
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
    static let failed = "Meetfacts could not save this, so it is back as it was. Try again in a moment."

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
            .background(Studio.raised, in: RoundedRectangle(cornerRadius: 8))
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

// MARK: - General

private struct GeneralSettings: View {
    @Environment(SessionsModel.self) private var model

    @State private var theme = Config.theme() ?? Studio.Theme.amber.id
    @State private var launchAtLogin = LoginItem.isEnabled
    @State private var commandQQuits = Config.commandQQuits()
    @State private var failure: SettingFailure?

    var body: some View {
        @Bindable var model = model
        VStack(alignment: .leading, spacing: Studio.Space.xl) {
            SettingsSection(
                title: "Startup",
                note: "Meetfacts lives in the menu bar. Without this it only runs when you open it.",
                failure: failure
            ) {
                Toggle(
                    "Open Meetfacts at login",
                    isOn: $launchAtLogin.saving(in: "Startup", $failure) {
                        try LoginItem.set(enabled: $0)
                    })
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
                            Image(systemName: "circle.fill")
                                .foregroundStyle(Color(hex: option.fill))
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

            SettingsSection(title: "Closing", failure: failure) {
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
                note("Quitting stops the recorder too. ⌘W always just closes the window.")
            }

            SettingsSection(
                title: "Recordings",
                note: "Audio, transcripts and summaries, one folder per session, on this Mac."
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
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        // macOS is the record for the login item, not this switch.
        .onAppear { launchAtLogin = LoginItem.isEnabled }
    }
}

// MARK: - Meetings

/// The auto-stop rule as `AutoStop` applies it, in its own numbers, so the
/// help under the switch cannot drift from what the recorder does.
enum MeetingSettingsNote {
    static var text: String {
        let call = Int(AutoStop.quietAfterCall / 60)
        let room = Int(AutoStop.quietWithoutCall / 60)
        return "After \(call) minutes of quiet once the call app lets go of the microphone — "
            + "otherwise after \(room) minutes of quiet — Meetfacts says it is about to stop, and "
            + "stops a minute later unless you keep recording. It never stops while anyone is talking."
    }
}

/// The calendar, consent, stopping, and the nudge when a call starts.
///
/// Both of the first existed with nowhere to set them. Calendar access could
/// only be granted from a menu item that hid itself the moment it worked, so
/// there was no way to see it was on and no way to turn it off again; meeting
/// alerts were on by default and mentioned nowhere at all.
private struct MeetingSettings: View {
    @Environment(SessionsModel.self) private var model
    @State private var calendar = Config.calendarEnabled()
    @State private var alerts = Config.meetingRemindersEnabled()
    /// Off unless someone turns it on: the owner switched the step off on
    /// 2026-10-10 (e46389b), and this only makes it a choice again.
    @State private var consent = Config.consentEnabled()
    /// On unless someone turns it off (`auto_stop`).
    @State private var autoStop = Config.load()?["auto_stop"] as? Bool ?? true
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
        }
        .frame(maxWidth: .infinity, alignment: .leading)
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
            note("macOS still lists Meetfacts under Calendars. Turning this off stops Meetfacts looking; taking the permission back is System Settings › Privacy & Security › Calendars.")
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

private struct SummarySettings: View {
    @Environment(SessionsModel.self) private var model
    @State private var automatic = Config.summaryEnabled()
    @State private var autoName = Config.autoNameSessions()
    @State private var context = Config.summaryContext() ?? 0
    @State private var reminders = Config.remindersEnabled()
    @State private var remindersList = Config.remindersList() ?? ""
    @State private var lists: [String] = RemindersExport.lists()
    @State private var remindersProblem: String?
    @State private var failure: SettingFailure?

    var body: some View {
        VStack(alignment: .leading, spacing: Studio.Space.xl) {
            SettingsSection(title: "After a recording", failure: failure) {
                if model.allowsPro {
                    Toggle(
                        "Summarize automatically",
                        isOn: $automatic.saving(in: "After a recording", $failure) {
                            try Config.set("summary_enabled", to: $0)
                        })
                    note("Runs a language model on this Mac. It costs time and battery, which is why it is a choice rather than a default.")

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

            Rule()

            ModelList()

            SettingsSection(
                title: "Long meetings",
                note: "How much of the transcript the model reads at once. A meeting longer than this is summarized in parts and joined back together: slower, but nothing at the end is cut off. Raise it only for a model made for long input.",
                failure: failure
            ) {
                Picker(
                    "Characters per request",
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
                    Text("Default (\(OMLXEngine.defaultContextChars.formatted()))").tag(0)
                    ForEach([18_000, 40_000, 80_000, 200_000], id: \.self) { size in
                        Text("\(size.formatted()) characters").tag(size)
                    }
                }
                .pickerStyle(.menu)
                .labelsHidden()
                .fixedSize()
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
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
    @State private var checking = false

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
                    Button {
                        checking = true
                        Updater.shared.checkForUpdates()
                        checking = false
                    } label: {
                        Label("Check for Updates…", systemImage: "arrow.down.circle")
                    }
                    .disabled(checking)
                }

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

                Text("Recordings and transcripts stay on this Mac. Meetfacts goes online only to activate a licence (Polar), check for updates (Sparkle), download models (Hugging Face) and send alerts you set up (ntfy). A summary server you name under Summaries receives the transcripts it summarizes.")
                    .font(.system(size: 12))
                    .foregroundStyle(Studio.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}
