import AppKit
import EventKit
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

    @State var tab: Tab = .general
    /// Light or dark for the window behind this sheet. A binding rather than
    /// a config read, so the change is visible while the sheet is still open
    /// — an appearance you cannot see until you close the dialog is one you
    /// end up setting twice.
    @Binding var appearance: AppearanceMode
    /// Repaint the window behind this sheet.
    var onThemeChange: () -> Void = {}

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 0) {
                sidebar
                Divider().overlay(Studio.lineSubtle)
                content
            }
            Divider().overlay(Studio.lineSubtle)
            footer
        }
        .frame(width: 660, height: 560)
        .background(Studio.surface)
        // Sheets do not inherit the window's tint, and a settings pane in the
        // system blue while the app around it is amber reads as another app.
        .tint(Studio.accentInk)
    }

    /// A source list, the same shape as the window behind it.
    ///
    /// A segmented strip across the top is the other native answer, and it is
    /// the one that made this pane look like a system dialog that had wandered
    /// in. Meetfacts's whole layout is a list on the left and a document on the
    /// right; settings are not an exception to that.
    ///
    /// A real selectable List, like the sessions list behind it, rather than
    /// a column of buttons: one selection look across the window, arrow keys
    /// that move through the tabs, and VoiceOver told which tab is selected.
    private var sidebar: some View {
        List(selection: Binding<Tab?>(get: { tab }, set: { if let next = $0 { tab = next } })) {
            ForEach(Tab.allCases) { item in
                TabRow(tab: item, selected: tab == item).tag(item)
            }
        }
        .listStyle(.sidebar)
        .scrollContentBackground(.hidden)
        .frame(width: 168)
        .frame(maxHeight: .infinity)
        .background(Studio.sidebar)
    }

    private var content: some View {
        ZStack {
            pane
                // A new scroll view per tab, so a pane does not open halfway
                // down because the last one was scrolled — and a 120 ms
                // crossfade between them, which Reduce Motion keeps: an
                // opacity change is not movement.
                .id(tab)
                .transition(.opacity)
        }
        .animation(Motion.crossfade, value: tab)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var pane: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: Studio.Space.xl) {
                // About opens with the product's own name and version, which
                // is the same heading twice if the pane title is drawn too.
                if tab != .about {
                    Text(tab.rawValue)
                        .font(.system(size: 20, weight: .semibold))
                        .foregroundStyle(Studio.textPrimary)
                }
                switch tab {
                case .general:
                    GeneralSettings(appearance: $appearance, onThemeChange: onThemeChange)
                case .meetings: MeetingSettings()
                case .models: ModelsPane()
                case .summaries: SummarySettings()
                case .licence: LicencePane()
                case .about: AboutPane()
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(Studio.Space.xl)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var footer: some View {
        HStack {
            Text("Stored on this Mac")
                .font(.system(size: 12))
                .foregroundStyle(Studio.textSecondary)
            Spacer()
            Button("Done") { dismiss() }
                .keyboardShortcut(.cancelAction)
        }
        .padding(Studio.Space.l)
    }
}

/// One tab in the settings list, in the same inks as the sessions list.
private struct TabRow: View {
    let tab: SettingsSheet.Tab
    let selected: Bool
    /// Raised when macOS fills the selected row with the accent colour; the
    /// text then takes the system's inverted ink instead of Studio's.
    @Environment(\.backgroundProminence) private var prominence

    var body: some View {
        let inverted = prominence == .increased
        Label {
            Text(tab.rawValue)
                .font(.system(size: 13, weight: selected ? .semibold : .regular))
                .foregroundStyle(inverted ? AnyShapeStyle(.primary) : AnyShapeStyle(Studio.textPrimary))
        } icon: {
            Image(systemName: tab.symbol)
                .foregroundStyle(
                    inverted ? AnyShapeStyle(.primary)
                        : AnyShapeStyle(selected ? Studio.accentInk : Studio.textSecondary))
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

/// A labelled block, so every settings pane has the same rhythm.
struct SettingsSection<Content: View>: View {
    let title: String
    var note: String?
    @ViewBuilder var content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: Studio.Space.s) {
            Text(title)
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(Studio.textSecondary)
            VStack(alignment: .leading, spacing: Studio.Space.s) {
                content
                if let note {
                    Text(note)
                        .font(.system(size: 12))
                        .foregroundStyle(Studio.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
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
    @Binding var appearance: AppearanceMode
    /// Studio's colours are read at each lookup, so the window only repaints
    /// when something tells it to. This is that something.
    let onThemeChange: () -> Void

    @State private var theme = Config.theme() ?? Studio.Theme.amber.id

    @State private var launchAtLogin = LoginItem.isEnabled
    @State private var commandQQuits = Config.commandQQuits()
    @State private var failure: String?

    var body: some View {
        VStack(alignment: .leading, spacing: Studio.Space.xl) {
                SettingsSection(
                    title: "Startup",
                    note: "Meetfacts lives in the menu bar. Without this it only runs when you open it."
                ) {
                    Toggle("Open Meetfacts at login", isOn: $launchAtLogin)
                        .onChange(of: launchAtLogin) { setLoginItem() }
                }

                SettingsSection(
                    title: "Theme",
                    note: "The colour of buttons, links and highlights. Backgrounds and text stay as they are, so everything reads the same in every theme."
                ) {
                    Picker("Theme", selection: $theme) {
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
                    .onChange(of: theme) {
                        Studio.current = Studio.Theme.named(theme)
                        try? Config.set("theme", to: theme)
                        onThemeChange()
                    }
                }

                SettingsSection(title: "Appearance") {
                    Picker("Appearance", selection: $appearance) {
                        ForEach(AppearanceMode.allCases) { mode in
                            Label(mode.label, systemImage: mode.symbol).tag(mode)
                        }
                    }
                    .pickerStyle(.inline)
                    .labelsHidden()
                    .onChange(of: appearance) {
                        try? Config.set("appearance", to: appearance.rawValue)
                    }
                }

                SettingsSection(title: "Closing") {
                    Picker("⌘Q", selection: $commandQQuits) {
                        Text("Closes this window, Meetfacts keeps running").tag(false)
                        Text("Quits Meetfacts").tag(true)
                    }
                    .pickerStyle(.radioGroup)
                    .labelsHidden()
                    .onChange(of: commandQQuits) {
                        try? Config.set("cmd_q_quits", to: commandQQuits)
                    }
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

                if let failure {
                    Label(failure, systemImage: "exclamationmark.triangle")
                        .font(.system(size: 12))
                        .foregroundStyle(Studio.errorInk)
                }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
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

// MARK: - Meetings

/// The calendar, and the nudge when a call starts.
///
/// Both existed with nowhere to set them. Calendar access could only be
/// granted from a menu item that hid itself the moment it worked, so there was
/// no way to see it was on and no way to turn it off again; meeting alerts
/// were on by default and mentioned nowhere at all.
private struct MeetingSettings: View {
    @State private var calendar = Config.calendarEnabled()
    @State private var alerts = Config.meetingRemindersEnabled()
    /// Off unless someone turns it on: the owner switched the step off on
    /// 2026-10-10 (e46389b), and this only makes it a choice again.
    @State private var consent = Config.load()?["consent_enabled"] as? Bool ?? false
    /// Kept beside the toggle because the two can disagree: the preference
    /// lives in Meetfacts's config and the permission lives with macOS, and
    /// removing the app takes the second away without touching the first.
    @State private var access = CalendarLookup.authorization
    @State private var problem: String?

    var body: some View {
        VStack(alignment: .leading, spacing: Studio.Space.xl) {
            SettingsSection(title: "Calendar") {
                if LicenceStore.allowsPro {
                    Toggle("Read the calendar for meeting titles and attendees", isOn: $calendar)
                        .onChange(of: calendar) { setCalendar() }
                    note("Checked when a recording starts, and nothing is read at any other time. Attendee names come from nowhere else — not from the audio, not from a window title — so this is what lets Meetfacts suggest who a voice belongs to.")
                    if calendar && access != .fullAccess {
                        // On in config, not granted by macOS: Meetfacts reads
                        // nothing and, without this, says nothing either — a
                        // switch in the on position is a claim that it works.
                        Label(
                            "Switched on, but macOS has not granted access — Meetfacts is reading nothing.",
                            systemImage: "exclamationmark.triangle")
                            .font(.system(size: 12))
                            .foregroundStyle(Studio.errorInk)
                            .fixedSize(horizontal: false, vertical: true)
                        Button(canAsk ? "Grant Access…" : "Open System Settings") {
                            if canAsk {
                                requestCalendar()
                            } else {
                                openPrivacySettings()
                            }
                        }
                    }
                    if !calendar && access == .fullAccess {
                        note("macOS still lists Meetfacts under Calendars. Turning this off stops Meetfacts looking; taking the permission back is System Settings → Privacy & Security → Calendars.")
                    }
                    if let problem {
                        Label(problem, systemImage: "exclamationmark.triangle")
                            .font(.system(size: 12))
                            .foregroundStyle(Studio.errorInk)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                } else {
                    ProLocked(
                        feature: .calendar,
                        note: "Sessions are still named after their date, and you can name any of them yourself.")
                }
            }

            SettingsSection(title: "Consent") {
                Toggle("Ask for consent before recording", isOn: $consent)
                    .onChange(of: consent) {
                        try? Config.set("consent_enabled", to: consent)
                    }
                note("Before each recording, Meetfacts asks whether everyone agreed to be recorded, and saves your answer with the recording.")
            }

            SettingsSection(title: "When a call starts") {
                if LicenceStore.allowsPro {
                    Toggle("Notice a call and offer to record it", isOn: $alerts)
                        .onChange(of: alerts) {
                            try? Config.set("meeting_reminders", to: alerts)
                        }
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

    /// Asking for access is the moment the toggle is switched on, not app
    /// launch — the same rule as Reminders, and for the same reason: a
    /// recorder that demands your calendar before you have asked it for
    /// anything is a recorder people say no to.
    private func setCalendar() {
        guard calendar else {
            try? Config.set("calendar_enabled", to: false)
            problem = nil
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
                try? Config.set("calendar_enabled", to: true)
                problem = nil
            } else {
                // macOS never prompts twice, so saying "try again" would be a
                // lie — the only way back is System Settings.
                calendar = false
                try? Config.set("calendar_enabled", to: false)
                problem =
                    "Meetfacts does not have access to your calendar. System Settings → Privacy & Security → Calendars."
            }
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
    /// Asking for access is the moment the toggle is switched on, not app
    /// launch: a recorder that demands your reminders before you have asked
    /// for anything is a recorder people say no to.
    private func setReminders() {
        guard reminders else {
            try? Config.set("reminders_enabled", to: false)
            remindersProblem = nil
            return
        }
        Task {
            let granted = await RemindersExport.requestAccess()
            if granted {
                try? Config.set("reminders_enabled", to: true)
                lists = RemindersExport.lists()
                remindersProblem = nil
            } else {
                // macOS never prompts twice, so saying "try again" would be a
                // lie — the only way back is System Settings.
                reminders = false
                try? Config.set("reminders_enabled", to: false)
                remindersProblem =
                    "Meetfacts does not have access to Reminders. System Settings → Privacy & Security → Reminders."
            }
        }
    }

    @State private var automatic = Config.summaryEnabled()
    @State private var autoName = Config.autoNameSessions()
    @State private var context = Config.summaryContext() ?? 0
    @State private var reminders = Config.remindersEnabled()
    @State private var remindersList = Config.remindersList() ?? ""
    @State private var lists: [String] = RemindersExport.lists()
    @State private var remindersProblem: String?

    var body: some View {
        VStack(alignment: .leading, spacing: Studio.Space.xl) {
                SettingsSection(title: "After a recording") {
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

                SettingsSection(title: "Reminders") {
                    if LicenceStore.allowsPro {
                        Toggle("Add action items to Apple Reminders", isOn: $reminders)
                            .onChange(of: reminders) { setReminders() }
                        if reminders {
                            Picker("List", selection: $remindersList) {
                                Text("Default list").tag("")
                                ForEach(lists, id: \.self) { name in
                                    Text(name).tag(name)
                                }
                            }
                            .pickerStyle(.menu)
                            .labelsHidden()
                            .fixedSize()
                            .onChange(of: remindersList) {
                                if remindersList.isEmpty {
                                    try? Config.remove("reminders_list")
                                } else {
                                    try? Config.set("reminders_list", to: remindersList)
                                }
                            }
                        }
                        note("Added once, when a summary is written. Ticking an item here ticks it there — Meetfacts never reads your reminders back, only the ones it made.")
                        if let remindersProblem {
                            Label(remindersProblem, systemImage: "exclamationmark.triangle")
                                .font(.system(size: 12))
                                .foregroundStyle(Studio.errorInk)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    } else {
                        ProLocked(
                            feature: .autoSummary,
                            note: "Action items still live in Meetfacts's own list, which nothing gates.")
                    }
                }

                Divider().overlay(Studio.lineSubtle)

                ModelList()

                SettingsSection(
                    title: "Context size",
                    note: "How much transcript goes into one request. oMLX does not report a model's context length, so this is a conservative default: a long meeting is summarized in pieces and stitched back together, which is slower but loses far less than having the end cut off."
                ) {
                    Picker("Characters per request", selection: $context) {
                        Text("Default (\(OMLXEngine.defaultContextChars.formatted()))").tag(0)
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
        .frame(maxWidth: .infinity, alignment: .leading)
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
