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
    private let toggleItem: NSMenuItem
    private let micMenu = NSMenu()
    private let systemAudioMenu = NSMenu()
    private let summaryMenu = NSMenu()
    private let contextMenu = NSMenu()
    /// Only shown while access is missing. Asking from here matters: a request
    /// made by a binary run from a terminal is attributed to the terminal, not
    /// to quill, so `quill meeting --enable-calendar` can be refused on behalf
    /// of something that is not quill. The daemon runs as quill.app, so a
    /// request from this menu is unambiguously quill asking.
    private let calendarItem: NSMenuItem
    /// Shown only while notifications are switched off for quill. macOS does
    /// not prompt twice: once the answer is no, the request returns "not
    /// allowed" forever and nothing appears. Without a line here, the only
    /// symptom is silence — which is indistinguishable from quill not having
    /// anything to say.
    private let notificationsItem: NSMenuItem
    private let problemItem: NSMenuItem
    private let loginItem: NSMenuItem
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
    var onOpenFolder: (() -> Void)?
    var onQuit: (() -> Void)?
    /// Re-run the startup checks; a permission can be granted while quill runs.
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

        loginItem = NSMenuItem(
            title: "Open at Login",
            action: #selector(loginItemToggled),
            keyEquivalent: ""
        )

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

        let summaryItem = NSMenuItem(title: "Summary", action: nil, keyEquivalent: "")
        summaryItem.submenu = summaryMenu
        menu.addItem(summaryItem)

        menu.addItem(calendarItem)
        menu.addItem(notificationsItem)
        menu.addItem(problemItem)

        menu.addItem(.separator())

        let sessions = NSMenuItem(
            title: "Sessions…",
            action: #selector(sessionsClicked),
            keyEquivalent: "s"
        )
        menu.addItem(sessions)

        menu.addItem(updateItem)
        menu.addItem(loginItem)

        let updates = NSMenuItem(
            title: "Check for Updates…",
            action: #selector(checkForUpdatesClicked),
            keyEquivalent: ""
        )
        menu.addItem(updates)

        let notices = NSMenuItem(
            title: "Acknowledgements…",
            action: #selector(showNoticesClicked),
            keyEquivalent: ""
        )
        menu.addItem(notices)

        let openFolder = NSMenuItem(
            title: "Open recordings folder",
            action: #selector(openFolderClicked),
            keyEquivalent: "o"
        )
        menu.addItem(openFolder)

        menu.addItem(.separator())

        let quit = NSMenuItem(
            title: "Quit quill",
            action: #selector(quitClicked),
            keyEquivalent: "q"
        )
        menu.addItem(quit)

        for item in [toggleItem, calendarItem, notificationsItem, problemItem, loginItem, updateItem, notices, sessions, updates, openFolder, quit] {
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
    /// The pivot is the writing tip rather than the centre: a quill rotating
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

    /// Ask for calendar access as quill itself, then remember it.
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
    @objc private func showNoticesClicked() {
        let dir = FileManager.default.temporaryDirectory
        guard let url = try? Notices.write(to: dir) else { return }
        NSWorkspace.shared.open(url)
    }

    @objc private func openProblemSettings() {
        guard let string = problemSettingsURL, let url = URL(string: string) else { return }
        NSWorkspace.shared.open(url)
    }

    /// Start at login, as a checkbox rather than a command-line flag.
    ///
    /// Writing the plist is the whole operation — see LoginItem for why this
    /// deliberately does not load or unload the running agent.
    @objc private func loginItemToggled() {
        do {
            if LoginItem.isEnabled {
                try LoginItem.remove()
            } else {
                guard let executable = Bundle.main.executablePath else { return }
                try LoginItem.write(executable: executable)
            }
        } catch {
            FileHandle.standardError.write(Data(
                "could not change the login item: \(error)\n".utf8))
        }
        refreshLoginItem()
    }

    private func refreshLoginItem() {
        loginItem.state = LoginItem.isEnabled ? .on : .off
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

    @objc private func summaryAutoToggled() {
        try? Config.set("summary_enabled", to: !Config.summaryEnabled())
        rebuildSummaryMenu()
    }

    @objc private func summaryModelPicked(_ sender: NSMenuItem) {
        guard let id = sender.representedObject as? String else { return }
        try? Config.set("summary_model", to: id)
        rebuildSummaryMenu()
    }

    @objc private func contextPicked(_ sender: NSMenuItem) {
        guard let size = sender.representedObject as? Int else { return }
        // Zero means "follow the model", which is a removal rather than a
        // value — otherwise switching models would keep an old model's number.
        if size == 0 {
            try? Config.remove("summary_context")
        } else {
            try? Config.set("summary_context", to: size)
        }
        rebuildSummaryMenu()
    }

    @objc private func toggleClicked() { onToggle?() }
    /// Opened here rather than behind a callback: the window reads the
    /// recordings directory itself and needs nothing from the daemon, so
    /// routing it through Quill.swift would only add a hop.
    @objc private func checkForUpdatesClicked() {
        Updater.shared.checkForUpdates()
    }

    @objc private func sessionsClicked() {
        SessionsWindowController.shared.show()
    }

    @objc private func openFolderClicked() { onOpenFolder?() }
    @objc private func quitClicked() { onQuit?() }
}

// MARK: - Audio selection

extension MenuBarController: NSMenuDelegate {
    /// Rebuilt every time the menu opens: microphones are plugged and unplugged,
    /// and the list of apps playing audio changes second to second.
    func menuWillOpen(_ menu: NSMenu) {
        onMenuOpen?()
        refreshLoginItem()
        rebuildAudioMenus()
        rebuildSummaryMenu()
        // Access can be granted or revoked in System Settings while quill is
        // running, so this is only true at the moment the menu opens.
        calendarItem.isHidden = CalendarLookup.authorization == .fullAccess
        // Asked again on every open, since this is switched in System Settings
        // rather than here. The answer arrives asynchronously, so this menu
        // shows the previous one and the next open is current — which beats
        // blocking the menu on a round trip.
        notificationsItem.isHidden = !Notifications.isBundled || Notifications.isAuthorized
        Notifications.refresh()
    }

    /// Which model writes the summaries, and whether they happen on their own.
    ///
    /// The choice existed in the config file and nowhere else, so the only way
    /// to change models was to know the key name. Both models are Apache-2.0;
    /// the size is shown because picking one is really a decision about a
    /// multi-gigabyte download.
    func rebuildSummaryMenu() {
        summaryMenu.removeAllItems()

        let auto = NSMenuItem(
            title: "Summarize automatically",
            action: #selector(summaryAutoToggled),
            keyEquivalent: "")
        auto.target = self
        auto.state = Config.summaryEnabled() ? .on : .off
        summaryMenu.addItem(auto)

        summaryMenu.addItem(.separator())

        let heading = NSMenuItem(title: "Model", action: nil, keyEquivalent: "")
        heading.isEnabled = false
        summaryMenu.addItem(heading)

        let current = Config.summaryModel()
        let suggested = OllamaEngine.Model.recommended(forRAMGB: Hardware.ramGB)
        for model in OllamaEngine.Model.all {
            // Size always, because every one of these is a download decision.
            var title = "\(model.label)  ·  \(String(format: "%.1f", model.approximateGB)) GB"
            if model == suggested { title += "  ·  recommended" }
            let item = NSMenuItem(
                title: title, action: #selector(summaryModelPicked(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = model.id
            item.state = model.id == current.id ? .on : .off
            // Not disabled, just marked: someone with 16 GB may still want to
            // try the big one, and refusing to let them is not our call.
            if Hardware.ramGB < model.minimumRAMGB {
                item.toolTip = "Wants \(Int(model.minimumRAMGB)) GB; this Mac has \(Hardware.ramLabel)"
            }
            summaryMenu.addItem(item)
        }

        let note = NSMenuItem(
            title: "Recommended for this Mac (\(Hardware.ramLabel)): \(suggested.label)",
            action: nil, keyEquivalent: "")
        note.isEnabled = false
        summaryMenu.addItem(note)

        summaryMenu.addItem(.separator())

        let contextItem = NSMenuItem(title: "Context size", action: nil, keyEquivalent: "")
        contextItem.submenu = contextMenu
        summaryMenu.addItem(contextItem)
        rebuildContextMenu(model: current)

        summaryMenu.addItem(.separator())
        // Downloading several gigabytes stays an explicit decision, so this
        // says where to do it rather than offering to start.
        let download = NSMenuItem(
            title: "Download with `quill summarize --download`", action: nil, keyEquivalent: "")
        download.isEnabled = false
        summaryMenu.addItem(download)
    }

    /// How much transcript goes into one request. Above the model's own figure
    /// it will be truncated by Ollama; below it, a long meeting is summarized
    /// in pieces and stitched. Adjustable because the right answer depends on
    /// how long you are willing to wait.
    private func rebuildContextMenu(model: OllamaEngine.Model) {
        contextMenu.removeAllItems()

        let override = Config.summaryContext()
        let auto = NSMenuItem(
            title: "Model default (\(Self.thousands(model.contextChars)) characters)",
            action: #selector(contextPicked(_:)), keyEquivalent: "")
        auto.target = self
        auto.representedObject = 0
        auto.state = override == nil ? .on : .off
        contextMenu.addItem(auto)
        contextMenu.addItem(.separator())

        for size in [18_000, 40_000, 80_000, 200_000] {
            let item = NSMenuItem(
                title: "\(Self.thousands(size)) characters",
                action: #selector(contextPicked(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = size
            item.state = override == size ? .on : .off
            if size > model.contextChars {
                item.toolTip = "Larger than \(model.label) is configured for"
            }
            contextMenu.addItem(item)
        }
    }

    private static func thousands(_ value: Int) -> String {
        let formatter = NumberFormatter()
        formatter.numberStyle = .decimal
        return formatter.string(from: NSNumber(value: value)) ?? "\(value)"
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

        let apps = AudioProcesses.all()
        if apps.isEmpty {
            systemAudioMenu.addItem(.separator())
            let none = NSMenuItem(
                title: "no apps are playing audio right now", action: nil, keyEquivalent: "")
            none.isEnabled = false
            systemAudioMenu.addItem(none)
            return
        }

        systemAudioMenu.addItem(.separator())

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

        let heading = NSMenuItem(
            title: excluding ? "Everything except:" : "Only these:", action: nil, keyEquivalent: "")
        heading.isEnabled = false
        systemAudioMenu.addItem(heading)

        for app in apps {
            guard let bundleID = app.bundleID else { continue }
            let item = NSMenuItem(
                title: app.name, action: #selector(systemAudioPicked(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = bundleID
            item.state = selected.contains(bundleID) ? .on : .off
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
