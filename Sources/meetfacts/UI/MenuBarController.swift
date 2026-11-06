import AppKit
import EventKit

/// Status bar item in the top-right of the menu bar. Shows recording state at
/// a glance and provides the only persistent control surface for the daemon
/// (since we run as `.accessory` — no dock icon, no main window).
@MainActor
final class MenuBarController: NSObject {
    private let statusItem: NSStatusItem
    private let stateLabel: NSMenuItem
    private let transcriptionLabel: NSMenuItem
    /// Says the offline grace window is running out, while there is still time
    /// to do something about it. Hidden until it is — see
    /// `LicenceStore.offlineWarning`. In the menu rather than only in the
    /// licence pane because somebody whose Mac has been off the network for
    /// three weeks has no reason to open the pane, and the alternative is Pro
    /// going off with nothing having said it was going to.
    private let licenceHint: NSMenuItem
    private let toggleItem: NSMenuItem
    private let micMenu = NSMenu()
    private let systemAudioMenu = NSMenu()
    /// Only shown while access is missing. Asking from here matters: a request
    /// made by a binary run from a terminal is attributed to the terminal, not
    /// to meetfacts, so `meetfacts meeting --enable-calendar` can be refused on behalf
    /// of something that is not meetfacts. The daemon runs as meetfacts.app, so a
    /// request from this menu is unambiguously meetfacts asking.
    private let calendarItem: NSMenuItem
    /// Shown only while notifications are switched off for meetfacts. macOS does
    /// not prompt twice: once the answer is no, the request returns "not
    /// allowed" forever and nothing appears. Without a line here, the only
    /// symptom is silence — which is indistinguishable from meetfacts not having
    /// anything to say.
    private let notificationsItem: NSMenuItem
    private let problemItem: NSMenuItem
    private let updateItem: NSMenuItem
    /// Shown while the speech model the config uses is not installed, so the
    /// way to install it is one click from where you start a recording.
    private let modelsItem: NSMenuItem

    var onToggle: (() -> Void)?
    private var problemSettingsURL: String?
    /// What the menu-bar glyph shows (`BrandMark.State(recording:transcribing:)`).
    private var recording = false
    private var transcribing = false
    var onQuit: (() -> Void)?
    /// Re-run the startup checks; a permission can be granted while meetfacts runs.
    var onMenuOpen: (() -> Void)?

    /// Sound Check: live levels for the microphone and the system audio
    /// meetfacts would record. The app controller owns the devices, so it
    /// opens them and reports back through `soundCheckOpened`; the menu only
    /// asks and draws.
    var onSoundCheckStart: (() -> Void)?
    var onSoundCheckStop: (() -> Void)?
    var soundCheckLevels: (() -> (mic: Float, system: Float))?
    private let soundCheckMenu = NSMenu()
    private let soundCheckView = SoundCheckView(rows: 2)
    private var soundCheckTimer: Timer?
    /// Takes audio dropped on the icon, while voice notes are on.
    private var dropTarget: VoiceNoteDropTarget?
    /// Voice notes: the drop folder's settings, applied as soon as they change.
    private let voiceNotesMenu = NSMenu()
    private let voiceNotesFolderLabel = NSMenuItem(title: "", action: nil, keyEquivalent: "")
    private let voiceNotesToggle = NSMenuItem(
        title: "Transcribe dropped audio", action: #selector(MenuBarController.voiceNotesToggled), keyEquivalent: "")
    private let voiceNotesMarkdown = NSMenuItem(
        title: "Write Markdown with a date header", action: #selector(MenuBarController.voiceNotesMarkdownToggled),
        keyEquivalent: "")
    private let voiceNotesShow = NSMenuItem(
        title: "Show folder in Finder", action: #selector(MenuBarController.showVoiceNotesFolder), keyEquivalent: "")
    private let voiceNotesMove = NSMenuItem(
        title: "Change folder…", action: #selector(MenuBarController.changeVoiceNotesFolder), keyEquivalent: "")
    /// Voice notes were switched on or off, or their folder moved.
    var onVoiceNotesChanged: (() -> Void)?
    /// A microphone was chosen in the menu — applied to a recording in progress too.
    var onMicPicked: (() -> Void)?

    override init() {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)

        let menu = NSMenu()
        menu.autoenablesItems = false

        stateLabel = NSMenuItem(title: "idle", action: nil, keyEquivalent: "")
        stateLabel.isEnabled = false
        menu.addItem(stateLabel)

        transcriptionLabel = NSMenuItem(title: "", action: nil, keyEquivalent: "")
        transcriptionLabel.isEnabled = false
        transcriptionLabel.isHidden = true
        menu.addItem(transcriptionLabel)

        licenceHint = NSMenuItem(title: "", action: nil, keyEquivalent: "")
        licenceHint.isEnabled = false
        licenceHint.isHidden = true
        menu.addItem(licenceHint)

        menu.addItem(.separator())

        toggleItem = NSMenuItem(
            title: "Start recording",
            action: #selector(toggleClicked),
            keyEquivalent: "r"
        )

        calendarItem = NSMenuItem(
            title: "Enable calendar access…",
            action: #selector(enableCalendarClicked),
            keyEquivalent: ""
        )

        notificationsItem = NSMenuItem(
            title: "⚠ Notifications are off — Open Settings…",
            action: #selector(openNotificationSettings),
            keyEquivalent: ""
        )

        // A failing startup check used to exit the process, which for an
        // LSUIElement app means vanishing without a word. It is reported here
        // instead, where it can be read and acted on.
        problemItem = NSMenuItem(
            title: "",
            action: #selector(openProblemSettings),
            keyEquivalent: ""
        )
        problemItem.isHidden = true

        modelsItem = NSMenuItem(
            title: "⚠ Speech models not installed — Set Up…",
            action: #selector(modelsClicked),
            keyEquivalent: ""
        )
        modelsItem.isHidden = true

        updateItem = NSMenuItem(
            title: "",
            action: #selector(checkForUpdatesClicked),
            keyEquivalent: ""
        )
        updateItem.isHidden = true

        // Every stored property is set; the items below take `self` as their
        // target and delegate, which is only legal after super.init.
        super.init()

        menu.addItem(toggleItem)

        let micItem = NSMenuItem(title: "Microphone", action: nil, keyEquivalent: "")
        micItem.submenu = micMenu
        menu.addItem(micItem)

        let systemItem = NSMenuItem(title: "Record system audio from", action: nil, keyEquivalent: "")
        systemItem.submenu = systemAudioMenu
        menu.addItem(systemItem)

        // A submenu, so the devices open only while someone is pointing at
        // the meter — not on every glance at the menu, which would light the
        // microphone and system-audio indicators for nothing.
        let soundCheckItem = NSMenuItem(title: "Sound Check", action: nil, keyEquivalent: "")
        soundCheckItem.submenu = soundCheckMenu
        let meter = NSMenuItem()
        meter.view = soundCheckView
        soundCheckMenu.addItem(meter)
        soundCheckMenu.delegate = self
        menu.addItem(soundCheckItem)

        menu.addItem(calendarItem)
        menu.addItem(notificationsItem)
        menu.addItem(problemItem)
        menu.addItem(modelsItem)

        menu.addItem(.separator())

        // Everything below this line is "open the app" or "leave". What sits
        // above it is what someone reaches for with a meeting already
        // starting, which is the one moment this menu has to be fast to read.
        let sessions = NSMenuItem(
            title: "Open Meetfacts…",
            action: #selector(sessionsClicked),
            keyEquivalent: "o"
        )
        menu.addItem(sessions)

        // Still here rather than only in Settings: an available update is
        // news, and news belongs where it will be seen.
        menu.addItem(updateItem)

        voiceNotesFolderLabel.isEnabled = false
        for item in [voiceNotesFolderLabel, voiceNotesToggle, voiceNotesMarkdown] {
            voiceNotesMenu.addItem(item)
        }
        voiceNotesMenu.addItem(.separator())
        voiceNotesMenu.addItem(voiceNotesShow)
        voiceNotesMenu.addItem(voiceNotesMove)
        voiceNotesMenu.autoenablesItems = false
        let voiceNotesItem = NSMenuItem(title: "Voice notes", action: nil, keyEquivalent: "")
        voiceNotesItem.submenu = voiceNotesMenu
        menu.addItem(voiceNotesItem)

        let settings = NSMenuItem(
            title: "Settings…",
            action: #selector(settingsClicked),
            keyEquivalent: ","
        )
        menu.addItem(settings)

        menu.addItem(.separator())

        let quit = NSMenuItem(
            title: "Quit Meetfacts",
            action: #selector(quitClicked),
            keyEquivalent: "q"
        )
        menu.addItem(quit)

        for item in [
            toggleItem, calendarItem, notificationsItem, problemItem, modelsItem, updateItem, sessions, settings, quit,
            voiceNotesToggle, voiceNotesMarkdown, voiceNotesShow, voiceNotesMove,
        ] {
            item.target = self
        }

        statusItem.menu = menu
        menu.delegate = self
        rebuildAudioMenus()

        if let button = statusItem.button {
            button.image = Self.glyphs[.idle]
            button.imagePosition = .imageLeft
        }
    }

    /// Copy audio dropped on the icon into the voice-note Inbox
    /// (VoiceNoteDrop.swift); nil stops taking drops.
    func acceptVoiceNoteDrops(into folders: VoiceNoteFolders?) {
        dropTarget?.detach()
        dropTarget = nil
        guard let folders, let button = statusItem.button else { return }
        dropTarget = VoiceNoteDropTarget(button: button, folders: folders)
    }

    /// Read back from the config each time the menu opens, so a change made
    /// with `meetfacts config` shows too.
    private func refreshVoiceNotes() {
        let on = Config.voiceNotesEnabled()
        voiceNotesFolderLabel.title = (Config.voiceNotesFolder().path as NSString).abbreviatingWithTildeInPath
        voiceNotesToggle.state = on ? .on : .off
        voiceNotesMarkdown.state = Config.voiceNotesMarkdown() ? .on : .off
    }

    @objc private func voiceNotesToggled() {
        let on = !Config.voiceNotesEnabled()
        do {
            if on { try VoiceNoteFolders(root: Config.voiceNotesFolder()).create() }
            try Config.setVoiceNotes("enabled", to: on)
        } catch {
            notifyUser(
                title: "Meetfacts — voice notes not switched \(on ? "on" : "off")",
                body: error.localizedDescription)
            return
        }
        onVoiceNotesChanged?()
    }

    /// Read when each note is written, so nothing needs restarting.
    @objc private func voiceNotesMarkdownToggled() {
        try? Config.setVoiceNotes("markdown", to: !Config.voiceNotesMarkdown())
    }

    @objc private func showVoiceNotesFolder() {
        let folders = VoiceNoteFolders(root: Config.voiceNotesFolder())
        try? folders.create()
        NSWorkspace.shared.open(folders.root)
    }

    @objc private func changeVoiceNotesFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.allowsMultipleSelection = false
        panel.prompt = "Use This Folder"
        panel.message = "Inbox, Output and Done are made inside the folder you choose."
        panel.directoryURL = Config.voiceNotesFolder()
        // A menu-bar app is not frontmost; without this the panel opens behind
        // whatever is.
        NSApp.activate()
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            try VoiceNoteFolders(root: url).create()
            // With a tilde, like recordings_dir, so it survives a moved home.
            try Config.setVoiceNotes("folder", to: (url.path as NSString).abbreviatingWithTildeInPath)
        } catch {
            notifyUser(title: "Meetfacts — folder not changed", body: error.localizedDescription)
            return
        }
        onVoiceNotesChanged?()
    }

    /// Opening the devices can take a moment, and a menu that still says
    /// "Start recording" after you pressed it reads as a press that was lost.
    func updateStarting(_ starting: Bool) {
        guard starting else { return }
        stateLabel.title = "starting…"
        toggleItem.title = "Starting…"
        toggleItem.isEnabled = false
    }

    /// Reflect recording state in the glyph and menu item titles. The menu
    /// bar shows only the mark (heavy and red while recording); the elapsed
    /// counter lives in the menu's state label. Call once a second while
    /// recording.
    func update(recording: Bool, elapsed: String?) {
        toggleItem.isEnabled = true
        stateLabel.title = recording ? "● recording · \(elapsed ?? "0:00")" : "idle"
        toggleItem.title = recording ? "Stop recording" : "Start recording"
        self.recording = recording
        showState()
    }

    /// Show transcription progress/failure as a second status line in the
    /// menu; nil hides it. `transcribing` is whether a transcript is being
    /// made (the model loading counts; a failure does not), which the glyph
    /// shows. Independent of recording state — a new recording can run while
    /// the last one transcribes.
    func updateTranscription(_ text: String?, transcribing: Bool) {
        transcriptionLabel.title = text ?? ""
        transcriptionLabel.isHidden = text == nil
        self.transcribing = transcribing
        showState()
    }

    /// Static glyphs, no animation: the shape says the state at a glance, and
    /// red adds to it while recording. The image is set before the tint
    /// because assigning an image drops contentTintColor.
    private func showState() {
        statusItem.button?.image = Self.glyphs[BrandMark.State(recording: recording, transcribing: transcribing)]
        statusItem.button?.contentTintColor = recording ? .systemRed : nil
    }

    /// Each state's glyph, drawn once.
    private static let glyphs = Dictionary(uniqueKeysWithValues: BrandMark.State.allCases.map { ($0, glyph($0)) })

    /// 18 pt template image for the menu bar, an optical redraw of the mark
    /// (`BrandMark.glyph`): idle a thin M, recording heavy with the cuts open
    /// and a big dot, transcribing the thin M round a hollow ring. A
    /// different shape and weight, so the state reads without colour, at 1x too.
    /// The handler is `@Sendable` because AppKit calls it on whatever thread
    /// draws the image; otherwise Swift 6 pins it to the main actor and traps.
    nonisolated static func glyph(_ state: BrandMark.State) -> NSImage {
        let mark = BrandMark.glyph(state)
        let image = NSImage(size: NSSize(width: 18, height: 18), flipped: false) { @Sendable _ in
            guard let ctx = NSGraphicsContext.current?.cgContext else { return false }
            ctx.addPath(mark.lines)
            ctx.addPath(mark.dotPath)
            ctx.setFillColor(.black)
            ctx.fillPath()
            return true
        }
        image.isTemplate = true
        image.accessibilityDescription = switch state {
        case .idle: "Meetfacts"
        case .recording: "Meetfacts, recording"
        case .transcribing: "Meetfacts, transcribing"
        }
        return image
    }

    /// Ask for calendar access as meetfacts itself, then remember it.
    /// macOS will not re-prompt once notifications are denied, so this opens
    /// the pane rather than asking again and appearing to do nothing.
    @objc private func openNotificationSettings() {
        if let url = URL(
            string: "x-apple.systempreferences:com.apple.Notifications-Settings.extension")
        {
            NSWorkspace.shared.open(url)
        }
    }

    /// Show a failing startup check, with the pane that fixes it.
    func setProblem(_ text: String, settingsURL: String?) {
        problemSettingsURL = settingsURL
        problemItem.title = settingsURL == nil ? "⚠ \(text)" : "⚠ \(text) — Open Settings…"
        problemItem.isEnabled = settingsURL != nil
        problemItem.isHidden = false
    }

    func clearProblem() {
        problemSettingsURL = nil
        problemItem.isHidden = true
    }

    /// A ⚠ beside the mark while anything is wrong, so a problem stays in
    /// sight after its notification is gone.
    func setAlerting(_ alerting: Bool) {
        statusItem.button?.title = alerting ? "⚠" : ""
        statusItem.button?.imagePosition = alerting ? .imageLeading : .imageOnly
    }

    /// Attribution has to reach the user — Apache-2.0 and CC-BY-4.0 both
    /// require it — so it is a menu item, not a file in the repository.
    @objc private func openProblemSettings() {
        guard let string = problemSettingsURL, let url = URL(string: string) else { return }
        NSWorkspace.shared.open(url)
    }

    /// Show that an update is waiting. The menu is where it stays visible —
    /// a notification is a moment, this is a state.
    func setUpdateAvailable(_ version: String) {
        updateItem.title = "Update to \(version) — Install…"
        updateItem.isHidden = false
    }

    @objc private func enableCalendarClicked() {
        Task { @MainActor in
            if await CalendarLookup.requestAccess() {
                try? Config.set("calendar_enabled", to: true)
                calendarItem.isHidden = true
                return
            }
            // A recorded denial means macOS will never prompt again, so there
            // is nothing to retry — Settings is the only way back.
            if let url = URL(
                string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Calendars")
            {
                NSWorkspace.shared.open(url)
            }
        }
    }

    @objc private func toggleClicked() { onToggle?() }
    /// Opened here rather than behind a callback: the window reads the
    /// recordings directory itself and needs nothing from the daemon, so
    /// routing it through Meetfacts.swift would only add a hop.
    @objc private func checkForUpdatesClicked() {
        Updater.shared.checkForUpdates()
    }

    @objc private func sessionsClicked() {
        SessionsWindowController.shared.show()
    }

    @objc private func settingsClicked() {
        SessionsWindowController.shared.show(settings: true)
    }

    func setModelsNeeded(_ needed: Bool) {
        modelsItem.isHidden = !needed
    }

    @objc private func modelsClicked() {
        SessionsWindowController.shared.show(settings: true, tab: .models)
    }

    @objc private func quitClicked() { onQuit?() }

    // MARK: - Sound Check

    /// What opened, once it has. Ignored if the submenu closed first.
    func soundCheckOpened(_ opened: SoundCheck.Opened) {
        guard soundCheckTimer != nil else { return }
        switch opened.mic {
        case .success(let name): soundCheckView.setLabel("Microphone · \(name)", row: 0)
        case .failure(let failure): soundCheckView.setLabel("⚠ \(failure.text)", row: 0)
        }
        switch opened.system {
        case .success: soundCheckView.setLabel("System audio", row: 1)
        case .failure(let failure): soundCheckView.setLabel("⚠ \(failure.text)", row: 1)
        }
    }

    private func startSoundCheck() {
        soundCheckView.reset()
        soundCheckView.setLabel("Microphone · opening…", row: 0)
        soundCheckView.setLabel("System audio · opening…", row: 1)
        // Common modes: a menu being tracked runs the loop in event-tracking
        // mode, where a default-mode timer never fires.
        let timer = Timer(timeInterval: 1.0 / 20, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                let levels = self.soundCheckLevels?()
                self.soundCheckView.setLevel(levels?.mic, row: 0)
                self.soundCheckView.setLevel(levels?.system, row: 1)
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        soundCheckTimer = timer
        onSoundCheckStart?()
    }

    private func stopSoundCheck() {
        guard let timer = soundCheckTimer else { return }
        timer.invalidate()
        soundCheckTimer = nil
        onSoundCheckStop?()
    }
}

// MARK: - Audio selection

extension MenuBarController: NSMenuDelegate {
    /// Rebuilt every time the menu opens: microphones are plugged and unplugged,
    /// and the list of apps playing audio changes second to second.
    func menuWillOpen(_ menu: NSMenu) {
        if menu === soundCheckMenu {
            startSoundCheck()
            return
        }
        onMenuOpen?()
        rebuildAudioMenus()
        refreshVoiceNotes()
        // Access can be granted or revoked in System Settings while meetfacts is
        // running, so this is only true at the moment the menu opens.
        calendarItem.isHidden = CalendarLookup.authorization == .fullAccess
        // Asked again on every open, since this is switched in System Settings
        // rather than here. The answer arrives asynchronously, so this menu
        // shows the previous one and the next open is current — which beats
        // blocking the menu on a round trip.
        notificationsItem.isHidden = !Notifications.isBundled || Notifications.isAuthorized
        Notifications.refresh()
        refreshLicenceHint()
    }

    /// The meter stops reading — and devices it opened close — the moment
    /// the submenu does.
    func menuDidClose(_ menu: NSMenu) {
        if menu === soundCheckMenu { stopSoundCheck() }
    }

    /// Say the grace window is nearly up, or say nothing. Read from the cached
    /// record on every open, which is exactly when it can have gone stale.
    private func refreshLicenceHint() {
        guard let warning = LicenceStore.offlineWarning() else {
            licenceHint.isHidden = true
            return
        }
        licenceHint.isHidden = false
        licenceHint.title = "⚠ \(warning)"
    }

    func rebuildAudioMenus() {
        let configuredMic = Config.inputDeviceUID()
        micMenu.removeAllItems()
        let systemDefault = NSMenuItem(
            title: "System default", action: #selector(micPicked(_:)), keyEquivalent: "")
        systemDefault.target = self
        systemDefault.representedObject = ""
        systemDefault.state = configuredMic == nil ? .on : .off
        micMenu.addItem(systemDefault)
        micMenu.addItem(.separator())
        let mics = AudioDevices.inputs()
        for device in mics {
            let item = NSMenuItem(
                title: device.name, action: #selector(micPicked(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = device.uid
            item.state = device.uid == configuredMic ? .on : .off
            micMenu.addItem(item)
        }
        if let uid = configuredMic, !mics.contains(where: { $0.uid == uid }) {
            micMenu.addItem(.separator())
            let missing = NSMenuItem(
                title: "⚠ chosen microphone not connected", action: nil, keyEquivalent: "")
            missing.isEnabled = false
            micMenu.addItem(missing)
        }

        systemAudioMenu.removeAllItems()
        let scope = Config.systemAudioScope()
        let everything = NSMenuItem(
            title: "Everything", action: #selector(systemAudioPicked(_:)), keyEquivalent: "")
        everything.target = self
        everything.representedObject = ""
        everything.state = scope == .everything ? .on : .off
        systemAudioMenu.addItem(everything)

        // Both modes are reachable here. Excluding is the better default for
        // "keep Spotify out", because a scoped tap only captures apps that
        // were already playing when recording started.
        let excluding: Bool
        let selected: Set<String>
        switch scope {
        case .only(let ids): excluding = false; selected = Set(ids)
        case .excluding(let ids): excluding = true; selected = Set(ids)
        case .everything: excluding = false; selected = []
        }

        // Anything playing now, plus anything already chosen. Without the
        // second half the default exclusions would be invisible until Spotify
        // happened to be running — a setting you cannot see is one nobody
        // knows is there.
        var rows: [(id: String, name: String)] = []
        var seen = Set<String>()
        for app in AudioProcesses.all() {
            guard let bundleID = app.bundleID, seen.insert(bundleID).inserted else { continue }
            rows.append((bundleID, app.name))
        }
        for bundleID in selected.sorted() where seen.insert(bundleID).inserted {
            rows.append((bundleID, Self.appName(for: bundleID)))
        }

        if rows.isEmpty {
            systemAudioMenu.addItem(.separator())
            let none = NSMenuItem(
                title: "no apps are playing audio right now", action: nil, keyEquivalent: "")
            none.isEnabled = false
            systemAudioMenu.addItem(none)
            return
        }

        systemAudioMenu.addItem(.separator())

        let heading = NSMenuItem(
            title: excluding ? "Everything except:" : "Only these:", action: nil, keyEquivalent: "")
        heading.isEnabled = false
        systemAudioMenu.addItem(heading)

        for row in rows {
            let item = NSMenuItem(
                title: row.name, action: #selector(systemAudioPicked(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = row.id
            item.state = selected.contains(row.id) ? .on : .off
            systemAudioMenu.addItem(item)
        }

        systemAudioMenu.addItem(.separator())
        let flip = NSMenuItem(
            title: excluding ? "Switch to: only these" : "Switch to: everything except these",
            action: #selector(systemAudioModeFlipped), keyEquivalent: "")
        flip.target = self
        // Nothing chosen means nothing to invert.
        flip.isEnabled = !selected.isEmpty
        systemAudioMenu.addItem(flip)
    }

    /// A readable name for an app that is not currently playing anything.
    ///
    /// Falls back to the bundle id, which is ugly but true — better than
    /// hiding an exclusion because the app happens to be closed.
    private static func appName(for bundleID: String) -> String {
        guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID)
        else { return bundleID }
        return FileManager.default.displayName(atPath: url.path)
            .replacingOccurrences(of: ".app", with: "")
    }

    /// Keep the chosen apps, invert what they mean.
    @objc private func systemAudioModeFlipped() {
        let apps: [String]
        let mode: String
        switch Config.systemAudioScope() {
        case .only(let ids): apps = ids; mode = "exclude"
        case .excluding(let ids): apps = ids; mode = "only"
        case .everything: return
        }
        do {
            try Config.set("system_audio", to: ["mode": mode, "apps": apps.sorted()])
        } catch {
            FileHandle.standardError.write(Data("could not save system audio: \(error)\n".utf8))
        }
        rebuildAudioMenus()
    }

    @objc private func micPicked(_ sender: NSMenuItem) {
        guard let uid = sender.representedObject as? String else { return }
        do {
            if uid.isEmpty {
                try Config.remove("input_device")
            } else {
                // Store the uid: names are not unique and change with the port.
                try Config.set("input_device", to: uid)
            }
        } catch {
            FileHandle.standardError.write(Data("could not save microphone: \(error)\n".utf8))
        }
        rebuildAudioMenus()
        onMicPicked?()
    }

    @objc private func systemAudioPicked(_ sender: NSMenuItem) {
        guard let bundleID = sender.representedObject as? String else { return }
        var selected: Set<String>
        var mode = "only"
        switch Config.systemAudioScope() {
        case .only(let ids): selected = Set(ids)
        case .excluding(let ids): selected = Set(ids); mode = "exclude"
        case .everything: selected = []
        }

        if bundleID.isEmpty {
            selected.removeAll()
        } else if selected.contains(bundleID) {
            selected.remove(bundleID)
        } else {
            selected.insert(bundleID)
        }

        do {
            if selected.isEmpty {
                try Config.remove("system_audio")
            } else {
                try Config.set("system_audio", to: ["mode": mode, "apps": Array(selected).sorted()])
            }
        } catch {
            FileHandle.standardError.write(Data("could not save system audio: \(error)\n".utf8))
        }
        rebuildAudioMenus()
    }
}
