import AppKit
import EventKit

/// Status bar item in the top-right of the menu bar. Shows recording state at
/// a glance and provides the only persistent control surface for the daemon
/// (since we run as `.accessory` — no dock icon, no main window).
@MainActor
final class MenuBarController: NSObject {
    /// Nil only in the selftest, which builds the menu without putting
    /// anything in the menu bar.
    private let statusItem: NSStatusItem?
    let menu = NSMenu()
    /// Above the rows that carry a sign — problems, notifications off, the
    /// licence hint — hidden while none shows (`showAlertsSection`). macOS 26
    /// indents every title in a section once one item in it has an image, so
    /// sharing the state line's section put the state, the countdown and the
    /// transcription rows over an empty icon column.
    private let alertsSeparator = NSMenuItem.separator()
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
    /// Pause Recording or Resume Recording, under Stop while there is a recording.
    private let pauseItem = NSMenuItem(
        title: "Pause Recording", action: #selector(MenuBarController.pauseClicked), keyEquivalent: "p")
    /// Take Notes…, under Pause while there is a recording (`NotesPanel`).
    private let notesItem = NSMenuItem(
        title: "Take Notes…", action: #selector(MenuBarController.notesClicked), keyEquivalent: "n")
    private let micMenu = NSMenu()
    private let systemAudioMenu = NSMenu()
    /// Only shown while calendar lookup is on (Pro, and switched on in
    /// Settings) and macOS has not granted access. Asking from here matters: a request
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
    /// Check for Updates…, the update a check found, or the one held back
    /// for the recording (`showUpdateItem`). Always there: an update is news,
    /// and checking is what people look for in this menu.
    private let updateItem: NSMenuItem
    private var availableVersion: String?
    private var postponedVersion: String?
    /// The welcome window was closed before its end (`OnboardingWindow.isNeeded`).
    private let setupItem = NSMenuItem(
        title: "Finish Setting Up Meetfacts…", action: #selector(MenuBarController.setupClicked), keyEquivalent: "")
    /// Finish Setting Up Meetfacts…: the welcome window again, where it was
    /// left. Set by the app; nil keeps the item hidden.
    var onFinishSetup: (() -> Void)?
    /// An update the last copy began installing and this one is not
    /// (`UpdateAttempt`): a row with its download, until it is clicked.
    private let failedUpdateItem = NSMenuItem(
        title: "", action: #selector(MenuBarController.takeFailedUpdate), keyEquivalent: "")
    private var failedUpdate: UpdateAttempt?
    /// Every active problem, one row each, straight under the state line:
    /// what is wrong as the title, what to do as the subtitle, and clicking
    /// it opens the fix (`open(link:)`). A failing startup check used to exit
    /// the process, which for an LSUIElement app means vanishing without a
    /// word; a missing speech model is one of these rows too.
    private var problemItems: [NSMenuItem] = []
    /// The microphone lists hanging off problem rows, refilled with the main one.
    private var problemMicMenus: [NSMenu] = []
    /// A second meter, for the problem row whose fix is to listen.
    private let problemSoundCheckMenu = NSMenu()
    private let problemSoundCheckView = SoundCheckView(rows: 2)
    /// Whichever meter is open.
    private var activeSoundCheck: SoundCheckView?
    /// Shown while a transcription has failed; queues it again.
    private let retryItem: NSMenuItem
    /// Shown while auto-stop counts down (`AutoStop`).
    private let keepRecordingItem: NSMenuItem
    /// While recording: both tracks' live levels under the state line, "You"
    /// and "Them". A silent recording is the failure this app exists to
    /// prevent; the problem rows say when capture is broken, these show it
    /// working. Fed only while the menu is open.
    private let liveMeterItem = NSMenuItem()
    private let liveMeter = SoundCheckView(rows: 2)
    private var liveMeterTimer: Timer?
    /// The menu is open, so the live meter runs while there is anything to meter.
    private var menuOpen = false
    /// What VoiceOver has been told, so it hears changes and never a tick.
    private var spoken = MenuAnnouncer()

    var onToggle: (() -> Void)?
    /// Pause Recording, or Resume Recording while paused.
    var onPause: (() -> Void)?
    var onTakeNotes: (() -> Void)?
    var onRetryTranscription: (() -> Void)?
    var onKeepRecording: (() -> Void)?
    /// A choice made in this menu was written to the config, or failed to be
    /// (`what` names it), so a failure is seen rather than left on stderr.
    var onSettingSaved: ((_ what: String, _ error: Error?) -> Void)?
    /// What the menu-bar glyph shows (`BrandMark.State(recording:transcribing:)`).
    private var recording = false
    private var paused = false
    private var transcribing = false
    /// The badge for the most severe problem, and the words for it.
    private var badge: BrandMark.Badge?
    private var alertText: String?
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
        title: "Watch Inbox Folder", action: #selector(MenuBarController.voiceNotesToggled), keyEquivalent: "")
    private let voiceNotesMarkdown = NSMenuItem(
        title: "Write Markdown with a Date Header", action: #selector(MenuBarController.voiceNotesMarkdownToggled),
        keyEquivalent: "")
    private let voiceNotesShow = NSMenuItem(
        title: "Show Folder in Finder", action: #selector(MenuBarController.showVoiceNotesFolder), keyEquivalent: "")
    private let voiceNotesMove = NSMenuItem(
        title: "Change Folder…", action: #selector(MenuBarController.changeVoiceNotesFolder), keyEquivalent: "")
    /// Voice notes were switched on or off, or their folder moved.
    var onVoiceNotesChanged: (() -> Void)?
    /// Transcribe File…: choose audio or video to make sessions of.
    var onTranscribeFile: (() -> Void)?
    private let transcribeFileItem = NSMenuItem(
        title: "Transcribe File…", action: #selector(MenuBarController.transcribeFileClicked), keyEquivalent: "")
    /// A microphone was chosen in the menu — applied to a recording in progress too.
    var onMicPicked: (() -> Void)?

    init(statusBar: NSStatusBar? = .system) {
        statusItem = statusBar?.statusItem(withLength: NSStatusItem.variableLength)

        let menu = menu
        menu.autoenablesItems = false
        // Figures of one width, so the elapsed time and the auto-stop
        // countdown tick in place rather than shuffle the line every second.
        menu.font = .monospacedDigitSystemFont(ofSize: NSFont.menuFont(ofSize: 0).pointSize, weight: .regular)

        // Enabled, so it reads at full contrast: a dimmed row says "can't do
        // this now" (HIG menus.md), and this one is the state, not a command.
        // Clicking it opens the window, where the recording is.
        stateLabel = NSMenuItem(title: "Idle", action: #selector(sessionsClicked), keyEquivalent: "")
        menu.addItem(stateLabel)

        liveMeterItem.view = liveMeter
        liveMeterItem.isHidden = true
        liveMeter.setLabel("Them · system audio", row: 1)
        menu.addItem(liveMeterItem)

        keepRecordingItem = NSMenuItem(
            title: "Keep Recording", action: #selector(keepRecordingClicked), keyEquivalent: "")
        keepRecordingItem.isHidden = true
        menu.addItem(keepRecordingItem)

        transcriptionLabel = NSMenuItem(title: "", action: nil, keyEquivalent: "")
        transcriptionLabel.isEnabled = false
        transcriptionLabel.isHidden = true
        menu.addItem(transcriptionLabel)

        retryItem = NSMenuItem(
            title: "Retry Transcription", action: #selector(retryClicked), keyEquivalent: "")
        retryItem.isHidden = true
        menu.addItem(retryItem)

        // Problem rows go in here, at the top of this section (`setProblems`).
        alertsSeparator.isHidden = true
        menu.addItem(alertsSeparator)

        setupItem.image = NSImage(systemSymbolName: "checklist", accessibilityDescription: nil)
        setupItem.isHidden = true
        menu.addItem(setupItem)

        notificationsItem = NSMenuItem(
            title: "Notifications are off",
            action: #selector(openNotificationSettings),
            keyEquivalent: ""
        )
        notificationsItem.subtitle = "Problems show only in this menu, not as they happen."
        notificationsItem.image = Self.warningImage(.warning)
        notificationsItem.isHidden = true
        menu.addItem(notificationsItem)

        licenceHint = NSMenuItem(title: "", action: #selector(licenceHintClicked), keyEquivalent: "")
        licenceHint.isHidden = true
        menu.addItem(licenceHint)

        failedUpdateItem.image = Self.warningImage(.warning)
        failedUpdateItem.isHidden = true
        menu.addItem(failedUpdateItem)

        menu.addItem(.separator())

        toggleItem = NSMenuItem(
            title: "Start Recording",
            action: #selector(toggleClicked),
            keyEquivalent: "r"
        )

        calendarItem = NSMenuItem(
            title: "Enable Calendar Access…",
            action: #selector(enableCalendarClicked),
            keyEquivalent: ""
        )

        updateItem = NSMenuItem(
            title: "Check for Updates…",
            action: #selector(checkForUpdatesClicked),
            keyEquivalent: ""
        )

        // Every stored property is set; the items below take `self` as their
        // target and delegate, which is only legal after super.init.
        super.init()

        menu.addItem(toggleItem)
        // ⇧⌘P, as in the window's Controls menu.
        pauseItem.keyEquivalentModifierMask = [.command, .shift]
        pauseItem.isHidden = true
        menu.addItem(pauseItem)
        notesItem.target = self
        notesItem.isHidden = true
        menu.addItem(notesItem)

        let micItem = NSMenuItem(title: "Microphone", action: nil, keyEquivalent: "")
        micItem.submenu = micMenu
        menu.addItem(micItem)

        let systemItem = NSMenuItem(title: "Record System Audio From", action: nil, keyEquivalent: "")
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
        let problemMeter = NSMenuItem()
        problemMeter.view = problemSoundCheckView
        problemSoundCheckMenu.addItem(problemMeter)
        problemSoundCheckMenu.delegate = self

        menu.addItem(calendarItem)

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
        menu.addItem(transcribeFileItem)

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
        let voiceNotesItem = NSMenuItem(title: "Voice Notes", action: nil, keyEquivalent: "")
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
            stateLabel, toggleItem, pauseItem, calendarItem, notificationsItem, retryItem, keepRecordingItem, updateItem, sessions, settings,
            quit, transcribeFileItem, voiceNotesToggle, voiceNotesMarkdown, voiceNotesShow, voiceNotesMove, licenceHint, setupItem,
            failedUpdateItem,
        ] {
            item.target = self
        }

        statusItem?.menu = menu
        menu.delegate = self
        rebuildAudioMenus()

        // Image only, always: the problem badge is drawn into the glyph, so
        // the item keeps one width and its neighbours never move.
        statusItem?.button?.imagePosition = .imageOnly
        showState()
    }

    /// Make sessions of audio and video dropped on the icon
    /// (VoiceNoteDrop.swift); nil stops taking drops.
    func acceptDrops(into importer: SessionImporter?) {
        dropTarget?.detach()
        dropTarget = nil
        guard let importer, let button = statusItem?.button else { return }
        dropTarget = VoiceNoteDropTarget(button: button, importer: importer)
    }

    @objc private func transcribeFileClicked() { onTranscribeFile?() }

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
                title: "Meetfacts — Voice notes weren’t switched \(on ? "on" : "off")",
                body: Self.sentence(for: error, writing: Config.voiceNotesFolder()))
            return
        }
        onVoiceNotesChanged?()
    }

    /// Read when each note is written, so nothing needs restarting.
    @objc private func voiceNotesMarkdownToggled() {
        save("voice-note format") { try Config.setVoiceNotes("markdown", to: !Config.voiceNotesMarkdown()) }
    }

    /// Write one choice, and say whether it stuck.
    private func save(_ what: String, _ write: () throws -> Void) {
        do {
            try write()
            onSettingSaved?(what, nil)
        } catch {
            logError(Data("could not save \(what): \(error)\n".utf8))
            onSettingSaved?(what, error)
        }
    }

    /// A file error as something to do about it, never the NSError text.
    static func sentence(for error: Error, writing folder: URL) -> String {
        if let unreadable = error as? Config.Unreadable { return unreadable.description }
        let place = (folder.path as NSString).abbreviatingWithTildeInPath
        switch (error as? CocoaError)?.code {
        case .fileWriteOutOfSpace?: return "The disk is full."
        case .fileWriteNoPermission?, .fileWriteVolumeReadOnly?: return "Meetfacts isn’t allowed to write to \(place)."
        default: return "Meetfacts couldn’t write to \(place)."
        }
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
            notifyUser(title: "Meetfacts — Folder not changed", body: Self.sentence(for: error, writing: url))
            return
        }
        onVoiceNotesChanged?()
    }

    /// Opening the devices can take a moment, and a menu that still says
    /// "Start Recording" after you pressed it reads as a press that was lost.
    func updateStarting(_ starting: Bool) {
        guard starting else { return }
        stateLabel.title = "Starting…"
        toggleItem.title = "Starting…"
        toggleItem.isEnabled = false
        say(spoken.phase(.starting))
    }

    /// Resume Recording pressed, the devices not open yet (`AppController.resume`):
    /// the state line says so, and Resume greys out. Stop stays.
    func updateResuming() {
        stateLabel.title = "Resuming…"
        pauseItem.title = "Resuming…"
        pauseItem.isEnabled = false
    }

    /// Stop pressed while Resume is still opening the devices, which can
    /// take up to 48 s with a Bluetooth headset: the stop waits for them
    /// (`AppController.stopSession`), and the menu says it is coming.
    func updateStopping() {
        stateLabel.title = "Stopping…"
        toggleItem.title = "Stopping…"
        toggleItem.isEnabled = false
        pauseItem.isHidden = true
    }

    /// Reflect recording state in the glyph and menu item titles. The menu
    /// bar shows only the mark (heavy and red while recording); the elapsed
    /// counter lives in the menu's state label. Call once a second while
    /// recording.
    /// `title` is the meeting's, shown under the state while recording, and
    /// `mic` the microphone's, over its meter. `lasted`, as a recording
    /// stops: how long it ran, which VoiceOver hears. `paused`: the
    /// recording is paused, and `elapsed` stands still.
    func update(
        recording: Bool, paused: Bool = false, elapsed: String?, title: String? = nil, mic: String? = nil,
        lasted: TimeInterval? = nil
    ) {
        say(spoken.phase(recording ? (paused ? .paused : .recording) : .idle, lasted: lasted))
        toggleItem.isEnabled = true
        stateLabel.title = recording ? Self.stateTitle(paused: paused, elapsed: elapsed ?? "0:00") : "Idle"
        stateLabel.subtitle = recording ? title : nil
        toggleItem.title = recording ? "Stop Recording" : "Start Recording"
        pauseItem.isHidden = !recording
        notesItem.isHidden = !recording
        pauseItem.title = Self.pauseTitle(paused: paused)
        pauseItem.isEnabled = true
        // Paused, nothing is captured, so there is nothing to meter; resumed
        // with the menu open, the meter runs again.
        liveMeterItem.isHidden = !recording || paused
        if paused { liveMeterTimer?.invalidate(); liveMeterTimer = nil }
        if let mic { liveMeter.setLabel("You · \(mic)", row: 0) }
        self.recording = recording
        self.paused = recording && paused
        if menuOpen { startLiveMeter() }
        showState()
    }

    /// The state line while there is a recording: "Recording · 12:34", or
    /// "Paused · 12:34" with the time recorded so far.
    nonisolated static func stateTitle(paused: Bool, elapsed: String) -> String {
        "\(paused ? "Paused" : "Recording") · \(elapsed)"
    }

    nonisolated static func pauseTitle(paused: Bool) -> String {
        paused ? "Resume Recording" : "Pause Recording"
    }

    /// Show transcription progress/failure as a second status line in the
    /// menu; nil hides it. `transcribing` is whether a transcript is being
    /// made (the model loading counts; a failure does not), which the glyph
    /// shows. Independent of recording state — a new recording can run while
    /// the last one transcribes.
    func updateTranscription(_ text: String?, transcribing: Bool, canRetry: Bool = false) {
        transcriptionLabel.title = text ?? ""
        transcriptionLabel.isHidden = text == nil
        retryItem.isHidden = !canRetry
        self.transcribing = transcribing
        showState()
    }

    /// Static glyphs, no animation: the shape says the state at a glance, and
    /// red adds to it while recording (`isRed`). The image is set before the
    /// tint because assigning an image drops contentTintColor.
    private func showState() {
        let state = BrandMark.State(recording: recording, paused: paused, transcribing: transcribing)
        guard var image = Self.glyphs[GlyphKey(state: state, badge: badge)] else { return }
        if let alertText, let named = image.copy() as? NSImage {
            named.accessibilityDescription = "\(image.accessibilityDescription ?? "Meetfacts"), \(alertText)"
            image = named
        }
        statusItem?.button?.image = image
        statusItem?.button?.toolTip = alertText.map { "Meetfacts — \($0)" }
        statusItem?.button?.contentTintColor = Self.isRed(recording: recording && !paused, badge: badge) ? .systemRed : nil
    }

    /// Red means you are being recorded, so it goes the moment you are not —
    /// paused, too, is not red: a critical problem while recording shows the heavy M in the menu bar's
    /// own colour with the filled badge. Left red, the badge was red on red
    /// and the failure differed from a working recording by a 3.8 pt dot.
    nonisolated static func isRed(recording: Bool, badge: BrandMark.Badge?) -> Bool {
        recording && badge != .critical
    }

    private struct GlyphKey: Hashable {
        let state: BrandMark.State
        let badge: BrandMark.Badge?
    }

    /// Each state's glyph, with and without each badge, drawn once.
    private static let glyphs: [GlyphKey: NSImage] = {
        var all: [GlyphKey: NSImage] = [:]
        for state in BrandMark.State.allCases {
            for badge in [nil] + BrandMark.Badge.allCases.map(Optional.some) {
                all[GlyphKey(state: state, badge: badge)] = glyph(state, badge: badge)
            }
        }
        return all
    }()

    /// 18 pt template image for the menu bar, an optical redraw of the mark
    /// (`BrandMark.glyph`): idle a thin M, recording heavy with the cuts open
    /// and a big dot, transcribing the thin M round a hollow ring. A
    /// different shape and weight, so the state reads without colour, at 1x too.
    /// The handler is `@Sendable` because AppKit calls it on whatever thread
    /// draws the image; otherwise Swift 6 pins it to the main actor and traps.
    /// With a `badge`, the alert variant (`BrandMark.glyphPath`): the same
    /// 18 pt box, so the status item never changes width.
    nonisolated static func glyph(_ state: BrandMark.State, badge: BrandMark.Badge? = nil) -> NSImage {
        let image = NSImage(size: NSSize(width: 18, height: 18), flipped: false) { @Sendable _ in
            guard let ctx = NSGraphicsContext.current?.cgContext else { return false }
            ctx.addPath(BrandMark.glyphPath(state, badge: badge))
            ctx.setFillColor(.black)
            ctx.fillPath()
            return true
        }
        image.isTemplate = true
        image.accessibilityDescription = switch state {
        case .idle: "Meetfacts"
        case .recording: "Meetfacts, recording"
        case .paused: "Meetfacts, recording paused"
        case .transcribing: "Meetfacts, transcribing"
        }
        return image
    }

    /// macOS will not re-prompt once notifications are denied, so this opens
    /// the pane rather than asking again and appearing to do nothing. Never
    /// asked yet (the welcome window was closed before its step), the pane
    /// has nothing to switch on, so this asks.
    @objc private func openNotificationSettings() {
        if Notifications.neverAnswered { return Notifications.ask { _ in } }
        if let url = URL(
            string: "x-apple.systempreferences:com.apple.Notifications-Settings.extension")
        {
            NSWorkspace.shared.open(url)
        }
    }

    /// One row per problem, in `Health`'s order, and the badge on the mark
    /// for the first: filled while you are not being recorded, a ring for a
    /// warning. Stays in sight after the notification is gone.
    func setProblems(_ problems: [Health.Problem]) {
        for item in problemItems {
            item.submenu = nil   // a menu has one supermenu; the meter's goes to the new row
            menu.removeItem(item)
        }
        problemMicMenus = []
        problemItems = problems.map(problemItem)
        var slot = menu.index(of: alertsSeparator) + 1
        for item in problemItems {
            menu.insertItem(item, at: slot)
            slot += 1
        }
        showAlertsSection()
        if !problemMicMenus.isEmpty {
            let mics = microphones, configured = Config.inputDeviceUID()
            for menu in problemMicMenus { fillMicMenu(menu, mics: mics, configured: configured) }
        }
        badge = problems.first.map { $0.severity == .critical ? .critical : .warning }
        alertText = problems.first.map { first in
            problems.count > 1 ? "\(first.text), and \(problems.count - 1) more" : first.text
        }
        showState()
        say(spoken.problems(problems))
    }

    /// Enabled, so it reads at full contrast and can be acted on. A problem
    /// fixed by choosing a microphone or listening carries that submenu; the
    /// rest open their pane, or the window.
    private func problemItem(_ problem: Health.Problem) -> NSMenuItem {
        let item = NSMenuItem(title: problem.text, action: #selector(problemClicked(_:)), keyEquivalent: "")
        item.target = self
        item.subtitle = problem.detail
        item.image = Self.warningImage(problem.severity)
        item.representedObject = problem.settingsURL
        if problem.settingsURL == AppLink.microphone {
            let mics = NSMenu()
            problemMicMenus.append(mics)
            item.submenu = mics
        } else if problem.settingsURL == AppLink.soundCheck, problemSoundCheckMenu.supermenu == nil {
            item.submenu = problemSoundCheckMenu
        }
        return item
    }

    @objc private func problemClicked(_ sender: NSMenuItem) {
        open(link: sender.representedObject as? String)
    }

    /// Open what a problem or a notification points at: a System Settings
    /// pane, Settings › Models, the update, or this menu for a fix that lives
    /// in it. Nothing more specific opens the window.
    func open(link: String?) {
        switch link {
        case nil: SessionsWindowController.shared.show()
        case AppLink.models?: SessionsWindowController.shared.show(settings: true, tab: .models)
        case AppLink.licence?: SessionsWindowController.shared.show(settings: true, tab: .licence)
        case AppLink.update?: Updater.shared.checkForUpdates()
        case UpdateAttempt.link?: takeFailedUpdate()
        case AppLink.menu?, AppLink.microphone?, AppLink.soundCheck?: statusItem?.button?.performClick(nil)
        case let string?: if let url = URL(string: string) { NSWorkspace.shared.open(url) }
        }
    }

    /// The alerts' section shows while any of its rows does.
    private func showAlertsSection() {
        alertsSeparator.isHidden = problemItems.isEmpty && notificationsItem.isHidden && licenceHint.isHidden
            && setupItem.isHidden && failedUpdateItem.isHidden
    }

    /// Visible titles of every section, in `menu` or any submenu, whose
    /// visible rows are a mix of with and without an image: macOS 26 lines
    /// up a section's titles once one row has an image, so the rest sit
    /// indented over nothing. A row drawn by its own view is left out.
    static func mixedSections(in menu: NSMenu) -> [[String]] {
        var sections: [[NSMenuItem]] = [[]]
        var mixed: [[String]] = []
        for item in menu.items where !item.isHidden {
            if item.isSeparatorItem {
                sections.append([])
                continue
            }
            if item.view == nil { sections[sections.count - 1].append(item) }
            if let submenu = item.submenu { mixed += mixedSections(in: submenu) }
        }
        for section in sections where Set(section.map { $0.image != nil }).count > 1 {
            mixed.append(section.map { "\($0.image == nil ? "" : "⚠ ")\($0.title)" })
        }
        return mixed
    }

    /// The menu's warning sign: red for "you are not being recorded", the
    /// system's yellow otherwise, so the order is not the only difference.
    static func warningImage(_ severity: Health.Severity) -> NSImage? {
        let critical = severity == .critical
        return NSImage(
            systemSymbolName: "exclamationmark.triangle.fill", accessibilityDescription: critical ? "Problem" : "Warning"
        )?.withSymbolConfiguration(
            critical ? NSImage.SymbolConfiguration(paletteColors: [.white, .systemRed]) : .preferringMulticolor())
    }

    /// Counting down to auto-stop: the seconds left, or nil to hide the row.
    func setAutoStop(_ secondsLeft: Int?) {
        keepRecordingItem.isHidden = secondsLeft == nil
        keepRecordingItem.title = "Keep Recording — Stopping in \(secondsLeft ?? 0) s"
        say(spoken.countdown(secondsLeft))
    }

    /// VoiceOver says it, whichever app is in front (`MenuAnnouncer`).
    private func say(_ text: String?) {
        guard let text, let button = statusItem?.button else { return }
        NSAccessibility.post(
            element: button, notification: .announcementRequested,
            userInfo: [.announcement: text, .priority: NSAccessibilityPriorityLevel.high.rawValue])
    }

    @objc private func keepRecordingClicked() { onKeepRecording?() }
    @objc private func licenceHintClicked() { open(link: AppLink.licence) }
    @objc private func retryClicked() { onRetryTranscription?() }

    /// Show that an update is waiting. The menu is where it stays visible —
    /// a notification is a moment, this is a state.
    func setUpdateAvailable(_ version: String) {
        availableVersion = version
        showUpdateItem()
    }

    /// An update ready to install, held back while this recording runs; nil
    /// once it goes ahead (`Updater.postpone`).
    func setUpdatePostponed(_ version: String?) {
        postponedVersion = version
        showUpdateItem()
    }

    /// A statement while it waits, not a button: clicking it could only open
    /// Sparkle's window on an install that is already decided.
    private func showUpdateItem() {
        if let postponedVersion {
            updateItem.title = Self.postponedTitle(postponedVersion)
            updateItem.isEnabled = false
        } else {
            updateItem.title = availableVersion.map { "Update to Meetfacts \($0)…" } ?? "Check for Updates…"
            updateItem.isEnabled = true
        }
    }

    nonisolated static func postponedTitle(_ version: String) -> String {
        version.isEmpty
            ? "The update installs when this recording stops" : "Meetfacts \(version) installs when this recording stops"
    }

    /// The last copy began installing an update that this one is not
    /// (`UpdateAttempt.verdict`). The row stays until it is clicked.
    func setUpdateFailed(_ attempt: UpdateAttempt?) {
        failedUpdate = attempt
        failedUpdateItem.isHidden = attempt == nil
        failedUpdateItem.title = attempt?.title ?? ""
        failedUpdateItem.subtitle = attempt?.detail
        showAlertsSection()
    }

    /// The failed update's download, from its row or its notification: only
    /// an https file from the appcast, else Sparkle's own check. Gone once
    /// taken: the download is in hand, and the next check offers the update
    /// again in any case.
    @objc func takeFailedUpdate() {
        if let url = (failedUpdate ?? UpdateAttempt.read())?.safeDownload {
            NSWorkspace.shared.open(url)
        } else {
            Updater.shared.checkForUpdates()
        }
        UpdateAttempt.clear()
        setUpdateFailed(nil)
    }

    @objc private func setupClicked() { onFinishSetup?() }

    /// Shown while the welcome window is unfinished and not on screen.
    private func refreshSetupItem() {
        setupItem.isHidden = onFinishSetup == nil || OnboardingWindow.shared.isOpen || !OnboardingWindow.isNeeded
        showAlertsSection()
    }

    @objc private func enableCalendarClicked() {
        Task { @MainActor in
            if await CalendarLookup.requestAccess() {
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
    @objc private func pauseClicked() { onPause?() }
    @objc private func notesClicked() { onTakeNotes?() }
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
        SessionsWindowController.shared.show(settings: true, tab: SessionsWindowController.shared.settings.lastTab)
    }

    @objc private func quitClicked() { onQuit?() }

    // MARK: - Sound Check

    /// What opened, once it has. Ignored if the submenu closed first.
    func soundCheckOpened(_ opened: SoundCheck.Opened) {
        guard soundCheckTimer != nil, let view = activeSoundCheck else { return }
        switch opened.mic {
        case .success(let name): view.setLabel("Microphone · \(name)", row: 0)
        case .failure(let failure): view.setLabel(failure.text, row: 0, warning: true)
        }
        switch opened.system {
        case .success: view.setLabel("System audio", row: 1)
        case .failure(let failure): view.setLabel(failure.text, row: 1, warning: true)
        }
    }

    private func startSoundCheck(_ view: SoundCheckView) {
        activeSoundCheck = view
        view.reset()
        view.setLabel("Microphone · opening…", row: 0)
        view.setLabel("System audio · opening…", row: 1)
        // Common modes: a menu being tracked runs the loop in event-tracking
        // mode, where a default-mode timer never fires.
        let timer = Timer(timeInterval: 1.0 / 20, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, let view = self.activeSoundCheck else { return }
                let levels = self.soundCheckLevels?()
                view.setLevel(levels?.mic, row: 0)
                view.setLevel(levels?.system, row: 1)
            }
        }
        timer.tolerance = 0.005
        RunLoop.main.add(timer, forMode: .common)
        soundCheckTimer = timer
        onSoundCheckStart?()
    }

    /// The recording's own levels, at the Sound Check's rate, while the menu is
    /// open on a recording. Reads the devices the recording already holds.
    private func startLiveMeter() {
        guard recording, !paused, liveMeterTimer == nil else { return }
        liveMeter.reset()
        let timer = Timer(timeInterval: 1.0 / 20, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, self.recording else { return }
                let levels = self.soundCheckLevels?()
                self.liveMeter.setLevel(levels?.mic, row: 0)
                self.liveMeter.setLevel(levels?.system, row: 1)
            }
        }
        timer.tolerance = 0.005
        RunLoop.main.add(timer, forMode: .common)
        liveMeterTimer = timer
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
        if menu === soundCheckMenu || menu === problemSoundCheckMenu {
            startSoundCheck(menu === soundCheckMenu ? soundCheckView : problemSoundCheckView)
            return
        }
        guard menu === self.menu else { return }
        menuOpen = true
        onMenuOpen?()
        refreshSetupItem()
        startLiveMeter()
        rebuildAudioMenus()
        refreshVoiceNotes()
        // Access can be granted or revoked in System Settings while meetfacts is
        // running, so this is only true at the moment the menu opens. Offered
        // only to someone whose calendar lookup is on: anyone else would be
        // granting access to a feature that then reads nothing.
        calendarItem.isHidden = !Config.calendarActive() || CalendarLookup.authorization == .fullAccess
        // Asked again on every open, since this is switched in System Settings
        // rather than here. The answer arrives asynchronously, so this menu
        // shows the previous one and the next open is current — which beats
        // blocking the menu on a round trip.
        showNotificationsOff(
            Notifications.isBundled && !Notifications.isAuthorized, neverAnswered: Notifications.neverAnswered)
        Notifications.refresh()
        refreshLicenceHint()
    }

    func showNotificationsOff(_ off: Bool, neverAnswered: Bool) {
        notificationsItem.isHidden = !off
        // Not off, only never asked (the welcome window closed before its
        // step): clicking asks, so the row says that.
        notificationsItem.title = neverAnswered ? "Notifications aren’t set up" : "Notifications are off"
        showAlertsSection()
    }

    /// The meter stops reading — and devices it opened close — the moment
    /// the submenu does.
    func menuDidClose(_ menu: NSMenu) {
        if menu === soundCheckMenu || menu === problemSoundCheckMenu { stopSoundCheck() }
        if menu === self.menu {
            menuOpen = false
            liveMeterTimer?.invalidate()
            liveMeterTimer = nil
        }
    }

    /// Say the grace window is nearly up, or that the trial is, or say
    /// nothing. Read from the cached record on every open, which is exactly
    /// when it can have gone stale. Either opens Settings › Licence.
    private func refreshLicenceHint() {
        let (record, trialStarted) = LicenceCache.shared.stored()
        show(LicenceStore.menuRow(record: record, trialStarted: trialStarted))
    }

    /// The licence row, or none for nil.
    func show(_ row: LicenceMenuRow?) {
        showLicenceHint(row?.title, trial: row?.trial ?? false)
        licenceHint.subtitle = row?.detail
    }

    /// The licence hint's row, or none for nil. A trial running out is
    /// news, not a fault: the trial's clock, as in Settings › Licence, not a
    /// warning sign — but a sign all the same, as it shares its section with
    /// the problem rows. (The hourglass is a session queued for transcription.)
    func showLicenceHint(_ text: String?, trial: Bool) {
        licenceHint.isHidden = text == nil
        licenceHint.title = text ?? ""
        licenceHint.image = trial
            ? NSImage(systemSymbolName: "clock", accessibilityDescription: "Trial")
            : Self.warningImage(.warning)
        showAlertsSection()
    }

    /// The microphones the menus list: none without a status item, the
    /// selftest's menu, which has no business asking CoreAudio about this
    /// Mac's devices.
    var microphones: [AudioDevices.Device] { statusItem == nil ? [] : AudioDevices.inputs() }

    func rebuildAudioMenus() {
        let configuredMic = Config.inputDeviceUID()
        let mics = microphones
        for menu in [micMenu] + problemMicMenus {
            fillMicMenu(menu, mics: mics, configured: configuredMic)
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
                title: "No apps are playing audio right now", action: nil, keyEquivalent: "")
            none.isEnabled = false
            systemAudioMenu.addItem(none)
            return
        }

        systemAudioMenu.addItem(.separator())

        let heading = NSMenuItem(
            title: excluding ? "Everything Except:" : "Only These:", action: nil, keyEquivalent: "")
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
            title: excluding ? "Switch to Only These" : "Switch to Everything Except These",
            action: #selector(systemAudioModeFlipped), keyEquivalent: "")
        flip.target = self
        // Nothing chosen means nothing to invert.
        flip.isEnabled = !selected.isEmpty
        systemAudioMenu.addItem(flip)
    }

    func fillMicMenu(_ menu: NSMenu, mics: [AudioDevices.Device], configured: String?) {
        menu.removeAllItems()
        let systemDefault = NSMenuItem(
            title: "System Default", action: #selector(micPicked(_:)), keyEquivalent: "")
        systemDefault.target = self
        systemDefault.representedObject = ""
        systemDefault.state = configured == nil ? .on : .off
        menu.addItem(systemDefault)
        menu.addItem(.separator())
        for device in mics {
            let item = NSMenuItem(
                title: device.name, action: #selector(micPicked(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = device.uid
            item.state = device.uid == configured ? .on : .off
            menu.addItem(item)
        }
        if let uid = configured, !mics.contains(where: { $0.uid == uid }) {
            menu.addItem(.separator())
            let missing = NSMenuItem(
                title: "Chosen microphone isn’t connected", action: nil, keyEquivalent: "")
            missing.image = Self.warningImage(.warning)
            missing.isEnabled = false
            menu.addItem(missing)
        }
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
        save("system audio") { try Config.set("system_audio", to: ["mode": mode, "apps": apps.sorted()]) }
        rebuildAudioMenus()
    }

    @objc private func micPicked(_ sender: NSMenuItem) {
        guard let uid = sender.representedObject as? String else { return }
        save("microphone") {
            if uid.isEmpty {
                try Config.remove("input_device")
            } else {
                // Store the uid: names are not unique and change with the port.
                try Config.set("input_device", to: uid)
            }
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

        save("system audio") {
            if selected.isEmpty {
                try Config.remove("system_audio")
            } else {
                try Config.set("system_audio", to: ["mode": mode, "apps": Array(selected).sorted()])
            }
        }
        rebuildAudioMenus()
    }
}

/// What VoiceOver hears from the menu bar: a recording starting and stopping,
/// auto-stop's countdown, a problem as it is alerted (`Health`'s policy, so a
/// flapping headset is said once). None of it was spoken before, and with
/// notifications off a problem was not said at all. Transitions only, and
/// short: the once-a-second updates in between say nothing, and whatever is
/// said can end up in the recording of the other side.
struct MenuAnnouncer {
    enum Phase { case idle, starting, recording, paused }

    private(set) var phase = Phase.idle
    private var countingDown = false
    /// The problems already said, by id.
    private var said: Set<String> = []

    /// A failed start says nothing here: its problem row says why.
    mutating func phase(_ new: Phase, lasted: TimeInterval? = nil) -> String? {
        defer { phase = new }
        guard new != phase else { return nil }
        switch new {
        case .starting: return "Starting recording"
        case .recording: return phase == .paused ? "Recording resumed" : "Recording"
        case .paused: return "Recording paused"
        case .idle:
            return phase == .recording || phase == .paused
                ? "Recording stopped" + (lasted.map { ", \(Self.spoken($0))" } ?? "") : nil
        }
    }

    mutating func countdown(_ secondsLeft: Int?) -> String? {
        defer { countingDown = secondsLeft != nil }
        guard let secondsLeft, !countingDown else { return nil }
        return "Meetfacts: the meeting seems over, recording stops in \(secondsLeft) seconds. "
            + "Choose Keep Recording to carry on."
    }

    mutating func problems(_ problems: [Health.Problem]) -> String? {
        let alerted = problems.filter(\.announced)
        defer { said = Set(alerted.map(\.id)) }
        let new = alerted.filter { !said.contains($0.id) }.map(\.text)
        return new.isEmpty ? nil : "Meetfacts: " + new.joined(separator: ". ")
    }

    /// "1 hour 5 minutes", "12 minutes", "40 seconds": a duration as words,
    /// where "12:34" would be read as a time of day.
    static func spoken(_ seconds: TimeInterval) -> String {
        let total = max(0, Int(seconds)), hours = total / 3600, minutes = total % 3600 / 60
        func count(_ n: Int, _ unit: String) -> String { "\(n) \(unit)\(n == 1 ? "" : "s")" }
        if hours > 0 { return minutes > 0 ? "\(count(hours, "hour")) \(count(minutes, "minute"))" : count(hours, "hour") }
        return minutes > 0 ? count(minutes, "minute") : count(total, "second")
    }
}
