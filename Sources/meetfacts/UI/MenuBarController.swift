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

    var onToggle: (() -> Void)?
    private var problemSettingsURL: String?
    /// Drives the feather while recording; nil when still.
    private var writeTimer: Timer?
    private var writeFrame = 0
    /// Re-applied on every frame swap. Assigning a new image to the button
    /// drops contentTintColor, so the animation turned the recording feather
    /// from red back to plain template white — the state was still in the
    /// menu, but the glance the animation was added for said nothing.
    private var iconTint: NSColor?
    var onQuit: (() -> Void)?
    /// Re-run the startup checks; a permission can be granted while meetfacts runs.
    var onMenuOpen: (() -> Void)?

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

        menu.addItem(calendarItem)
        menu.addItem(notificationsItem)
        menu.addItem(problemItem)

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

        for item in [toggleItem, calendarItem, notificationsItem, problemItem, updateItem, sessions, settings, quit] {
            item.target = self
        }

        statusItem.menu = menu
        menu.delegate = self
        rebuildAudioMenus()

        if let button = statusItem.button {
            button.image = Self.featherImage()
            button.imagePosition = .imageLeft
        }
    }

    /// Reflect recording state in the icon tint and menu item titles. The
    /// menu bar shows only the feather (red while recording); the elapsed
    /// counter lives in the menu's state label. Call once a second while
    /// recording.
    /// Opening the devices can take a moment, and a menu that still says
    /// "Start recording" after you pressed it reads as a press that was lost.
    func updateStarting(_ starting: Bool) {
        guard starting else { return }
        stateLabel.title = "starting…"
        toggleItem.title = "Starting…"
        toggleItem.isEnabled = false
    }

    func update(recording: Bool, elapsed: String?) {
        toggleItem.isEnabled = true
        stateLabel.title = recording ? "● recording · \(elapsed ?? "0:00")" : "idle"
        toggleItem.title = recording ? "Stop recording" : "Start recording"
        iconTint = recording ? .systemRed : nil
        statusItem.button?.contentTintColor = iconTint
        setWriting(recording)
    }

    /// Animate the feather while recording, so the state is readable from the
    /// menu bar at a glance rather than only after opening the menu.
    ///
    /// Called once a second by the elapsed-time ticker, so it must be cheap
    /// and idempotent — starting a second timer every tick would animate at
    /// increasing speed and never stop.
    private func setWriting(_ writing: Bool) {
        guard writing else {
            writeTimer?.invalidate()
            writeTimer = nil
            writeFrame = 0
            statusItem.button?.image = Self.featherImage()
            statusItem.button?.contentTintColor = iconTint
            return
        }
        guard writeTimer == nil else { return }

        // Reduce Motion is a real preference, not a suggestion: the red tint
        // already says "recording", so honouring it costs no information.
        guard !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion,
            !Self.writingFrames.isEmpty
        else { return }

        // .common, not the default mode: a status-item menu puts the run loop
        // into event tracking, and a default-mode timer stops dead the moment
        // the menu opens — exactly when someone is looking at it.
        let timer = Timer(timeInterval: 0.09, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.writeFrame = (self.writeFrame + 1) % Self.writingFrames.count
                self.statusItem.button?.image = Self.writingFrames[self.writeFrame]
                self.statusItem.button?.contentTintColor = self.iconTint
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        writeTimer = timer
    }

    /// Show transcription progress/failure as a second status line in the
    /// menu; nil hides it. Independent of recording state — a new recording
    /// can run while the last one transcribes.
    func updateTranscription(_ text: String?) {
        transcriptionLabel.title = text ?? ""
        transcriptionLabel.isHidden = text == nil
    }

    // Inlined Lucide feather SVG. Keeping it in source means the executable
    // has no separate resource bundle to install alongside it — true
    // single-binary.
    private static let featherPaths = """
    <path d="M12.67 19a2 2 0 0 0 1.416-.588l6.154-6.172a6 6 0 0 0-8.49-8.49L5.586 9.914A2 2 0 0 0 5 11.328V18a1 1 0 0 0 1 1z"/>\
    <path d="M16 8 2 22"/>\
    <path d="M17.5 15H9"/>
    """

    /// The feather, optionally tipped a few degrees about its nib.
    ///
    /// The pivot is the writing tip rather than the centre: a meetfacts rotating
    /// around its middle looks like it is being waved, one rotating about the
    /// nib looks like it is being written with.
    static func featherSVG(rotation: Double = 0) -> String {
        let body =
            rotation == 0
            ? featherPaths
            : "<g transform=\"rotate(\(String(format: "%.2f", rotation)) 3 21)\">"
                + featherPaths + "</g>"
        return """
            <svg xmlns="http://www.w3.org/2000/svg" width="24" height="24" \
            viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="1.5" \
            stroke-linecap="round" stroke-linejoin="round">\(body)</svg>
            """
    }

    static func featherImage(rotation: Double = 0) -> NSImage? {
        guard let data = featherSVG(rotation: rotation).data(using: .utf8),
              let image = NSImage(data: data)
        else { return nil }
        // Menu-bar status icons are nominally 18pt tall; size the SVG to match.
        image.size = NSSize(width: 16, height: 16)
        image.isTemplate = true
        return image
    }

    /// One writing stroke, as frames.
    ///
    /// Rasterised once and reused: swapping a prepared NSImage costs nothing,
    /// while re-rendering the SVG several times a second would not be free for
    /// something that runs for the length of a meeting. A sine gives the sweep
    /// an ease at both ends, so it reads as a stroke rather than a twitch.
    static let writingFrames: [NSImage] = {
        let count = 12
        return (0..<count).compactMap { i in
            let phase = Double(i) / Double(count) * 2 * .pi
            return featherImage(rotation: sin(phase) * 7)
        }
    }()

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

    /// Attribution has to reach the user — Apache-2.0 and CC-BY-4.0 both
    /// require it — so it is a menu item, not a file in the repository.
    @objc private func openProblemSettings() {
        guard let string = problemSettingsURL, let url = URL(string: string) else { return }
        NSWorkspace.shared.open(url)
    }

    /// Force the frames to exist, and to have been drawn once.
    ///
    /// Building the NSImages is cheap; rasterising them is not, and NSImage
    /// defers that until first draw — so touching the array is not enough.
    static func warmWritingFrames() {
        for frame in writingFrames {
            _ = frame.cgImage(forProposedRect: nil, context: nil, hints: nil)
        }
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

    @objc private func quitClicked() { onQuit?() }
}

// MARK: - Audio selection

extension MenuBarController: NSMenuDelegate {
    /// Rebuilt every time the menu opens: microphones are plugged and unplugged,
    /// and the list of apps playing audio changes second to second.
    func menuWillOpen(_ menu: NSMenu) {
        onMenuOpen?()
        rebuildAudioMenus()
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
