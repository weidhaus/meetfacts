import AppKit
import SwiftUI
import UniformTypeIdentifiers

/// The sessions window: past recordings, what was said, what it amounted to,
/// and who was speaking.
///
/// A separate window opened from the menu, not a replacement for it. The menu
/// bar keeps recording, devices and state; this takes the things a menu is bad
/// at — reading a transcript, and naming voices.
///
/// Laid out the way AppKit apps of this shape are: source list on the left,
/// content on the right, the record's identity in the title bar and its
/// actions in the toolbar. Nothing here is a custom control where a standard
/// one exists.
@MainActor
final class SessionsWindowController: NSObject, NSWindowDelegate {
    static let shared = SessionsWindowController()
    private var window: NSWindow?
    /// What the window is showing. Owned here rather than by the view, and
    /// the view itself is built once: closing and reopening the window keeps
    /// the selection, the search, the scroll position, the player and any
    /// half-typed correction (interaction spec §8). Reopening re-reads the
    /// sessions into this, rather than replacing the view to do it.
    let model: SessionsModel
    /// Settings, in its own window: it no longer blocks the library, and a
    /// deep link reaches it whatever sheet the library has open.
    private(set) lazy var settings = SettingsWindowController(model: model) { [weak self] closing in
        self?.windowClosed(closing)
    }
    /// Titled when the menu opens, because what it does is a setting.
    private let commandQItem = NSMenuItem(
        title: "Quit Meetfacts", action: #selector(commandQ), keyEquivalent: "q")
    /// Controls › Start Recording, there only while something can record.
    private let recordItem = NSMenuItem(
        title: "Start Recording", action: #selector(toggleRecording), keyEquivalent: "r")
    /// Controls › Pause Recording or Resume Recording, ⇧⌘P.
    private let pauseItem = NSMenuItem(
        title: "Pause Recording", action: #selector(togglePause), keyEquivalent: "P")
    /// The File and Controls menus' delegate: ⌘←, ⌘→ and ⌘⌫ go to text.
    private let lineKeys = LineEditingKeys()
    /// File › Import Audio or Video…, there only where something can import.
    private let importItem = NSMenuItem(
        title: "Import Audio or Video…", action: #selector(importMedia), keyEquivalent: "o")

    /// Set by `meetfacts sessions`, which has nothing to do once the window is
    /// gone. The daemon leaves this nil — closing the window there must not
    /// take the menu bar with it.
    var onClose: (() -> Void)?

    /// How to stop Meetfacts altogether. The daemon points this at its own
    /// shutdown so a recording is finalized rather than cut off; without one,
    /// terminating is all there is to do.
    var onQuit: (() -> Void)?

    /// Put a session back in the transcription queue. The daemon owns the
    /// queue and sets this; `meetfacts sessions` has no queue, so it stays
    /// nil and the window says when the recording will be tried again instead
    /// of offering a button that cannot work.
    var onRetryTranscription: ((URL) -> Void)?
    /// Make sessions of audio or video files (`SessionImporter`): File ›
    /// Import…, and files dropped on the window. Set by the daemon; nil in
    /// `meetfacts sessions`, which has no queue, and the item is left out.
    var onImport: (([URL]) -> Void)? {
        didSet { importItem.isHidden = onImport == nil }
    }
    /// What the app is doing with a session folder right now (`SessionActivity`).
    /// Nil in `meetfacts sessions`, which has no app behind it: everything is idle.
    var activity: ((URL) -> SessionActivity)?
    /// Start or stop a recording from the window's own menus (Controls ›
    /// Start/Stop Recording, ⌘R). The daemon sets both; nil in `meetfacts
    /// sessions`, which cannot record, and the item is then left out.
    var onToggleRecording: (() -> Void)? {
        didSet { recordItem.isHidden = onToggleRecording == nil }
    }
    var isRecording: (() -> Bool)?
    /// Pause (true) or resume (false) the recording: Controls › Pause or
    /// Resume Recording, the intents. Set by the daemon, with `phase`.
    var onSetPaused: ((Bool) -> Void)? {
        didSet { pauseItem.isHidden = onSetPaused == nil }
    }
    var phase: (() -> AppController.Phase)?
    /// A Stop pressed while a resume opens the devices, waiting for them
    /// (`AppController.stopSession`). Set by the daemon; nil, nothing waits.
    var isStopping: (() -> Bool)?

    /// `model` for the selftest, one that never reads the licence.
    init(model: SessionsModel = SessionsModel()) {
        self.model = model
    }

    func windowWillClose(_ notification: Notification) {
        // Nothing to see it by and nothing to stop it with: audio carrying on
        // behind a closed window is a sound with no source. Its files let go
        // of, not the session, so reopening the window finds it where it was.
        model.player.release()
        // Tens of megabytes at a thousand meetings, for a window nobody is
        // looking at. Searching again reads the transcripts again.
        Task { [search = model.search] in await search.clear() }
        if let window { windowClosed(window) }
        onClose?()
    }

    /// Whether the library is open and not in the Dock, which is when the
    /// app's activity changes are worth re-reading the sessions for.
    var isOnScreen: Bool { window?.isVisible ?? false }

    /// The library or Settings is open: the app is a regular one for them.
    var hasOpenWindow: Bool { isOnScreen || settings.window?.isVisible == true }

    /// Changes while it was in the Dock were not read; read them now.
    func windowDidDeminiaturize(_ notification: Notification) {
        model.reload()
    }

    /// A licence activated in Settings unlocks the summary behind it, and
    /// another speech model chosen there changes the marks, the moment the
    /// library is in front again.
    func windowDidBecomeKey(_ notification: Notification) {
        model.refreshFlags()
    }

    /// Back to a menu-bar agent once neither window is open: a Dock tile for
    /// a recorder that has no window is clutter, and it is not what
    /// meetfacts is.
    private func windowClosed(_ closing: NSWindow) {
        model.allowsPro = LicenceStore.allowsPro
        let open = [window, settings.window].contains { $0 != nil && $0 !== closing && $0!.isVisible }
        // Onboarding keeps its own Dock tile, and hands it back when it closes.
        if !open, onClose == nil, !OnboardingWindow.shared.isOpen { NSApp.setActivationPolicy(.accessory) }
    }

    /// Open the window on one session, by its folder name — a notification's
    /// default action lands here.
    func show(session: String) {
        open { $0.reveal(session) }
    }

    /// The library window is on screen.
    var isShowing: Bool { window?.isVisible == true }

    /// Open the window, or with `settings` the Settings window at `tab`.
    func show(settings: Bool = false, tab: SettingsSheet.Tab = .general) {
        if settings {
            becomeRegular()
            self.settings.show(tab)
            return
        }
        open()
    }

    /// Sessions are written by the daemon while this window sits closed,
    /// and a stale list is worse than none: read again, then `select` and,
    /// failing that, the top of the list. The window opens at once, on the
    /// list it last showed.
    private func open(select: @escaping @MainActor (SessionsModel) -> Void = { _ in }) {
        model.reload { [model] in
            select(model)
            model.selectFirstIfNone()
        }
        // The audio the closed window let go of, before its first frame.
        if let dir = model.player.dir { model.player.open(dir) }
        present(window ?? makeWindow())
    }

    private func makeWindow() -> NSWindow {
        let window = SessionsWindow(
            contentRect: NSRect(x: 0, y: 0, width: 1000, height: 640),
            styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
            backing: .buffered,
            defer: false)
        window.title = "Meetfacts"
        window.onSpace = { [weak self] in self?.spacePlays() ?? false }
        // The sidebar runs under the title bar, as it does in Mail and Notes.
        // Transparent, or the bar draws its own white material over it.
        window.titlebarAppearsTransparent = true
        window.titleVisibility = .visible
        // The page's own colour under the toolbar, not the system's white:
        // a pure white band sat above the off-white page.
        window.backgroundColor = Studio.Tokens.surface.nsColor
        window.contentView = NSHostingView(rootView: SessionsView(model: model))
        window.setFrameAutosaveName("meetfacts.sessions")
        window.isReleasedWhenClosed = false
        window.minSize = NSSize(width: 760, height: 460)
        window.delegate = self
        if window.frameAutosaveName.isEmpty || !window.setFrameUsingName("meetfacts.sessions") {
            window.center()
        }
        self.window = window
        return window
    }

    private func present(_ window: NSWindow) {
        becomeRegular()
        window.makeKeyAndOrderFront(nil)
    }

    /// .accessory means no Dock tile, no ⌘-Tab entry and no menu bar — and
    /// no menu bar means no Edit menu, which is where ⌘C lives. A window
    /// you cannot switch to and cannot copy out of is not much of a window,
    /// so meetfacts becomes a regular app for as long as one is open, and
    /// goes back to being a menu-bar agent when the last one closes.
    private func becomeRegular() {
        NSApp.setActivationPolicy(.regular)
        installMainMenu()
        NSApp.activate(ignoringOtherApps: true)
    }

    // MARK: - Menu bar

    /// The app's menus while a window is open (HIG, The menu bar): every
    /// command the window offers is in here too — the sheets, Generate and
    /// Retry, naming a speaker, playing — with its shortcut where it has
    /// one, so it can be found and learned, and reached from the keyboard
    /// and by Voice Control where Tab does not go: without Full Keyboard
    /// Access, Tab stops at the search field and the list. A paragraph's
    /// own timestamp and Edit buttons are the one exception; those are the
    /// paragraph's accessibility actions, and Edit › Edit Paragraph.
    ///
    /// ⌘Q used to be bound to nothing at all, on the reasoning that quitting
    /// from here would take the recorder down with the window. That is a real
    /// hazard and a dead keystroke is not the answer to it: the shortcut does
    /// what the setting says, and the menu item says which.
    func installMainMenu() {
        guard NSApp.mainMenu == nil else { return }
        NSApp.mainMenu = mainMenu()
    }

    func mainMenu() -> NSMenu {
        let main = NSMenu()
        for menu in [appMenu(), fileMenu(), editMenu(), viewMenu(), controlsMenu(), windowMenu()] {
            let item = NSMenuItem()
            item.submenu = menu
            main.addItem(item)
        }
        return main
    }

    /// An item aimed at this controller. A capital letter for `key` means
    /// Shift as well, AppKit's convention: "R" is ⇧⌘R.
    private func item(
        _ title: String, _ action: Selector, _ key: String = "",
        _ modifiers: NSEvent.ModifierFlags = .command
    ) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: key)
        item.keyEquivalentModifierMask = modifiers
        item.target = self
        return item
    }

    private static func key(_ code: Int) -> String { String(Character(UnicodeScalar(code)!)) }

    private func appMenu() -> NSMenu {
        let menu = NSMenu(title: "Meetfacts")
        menu.delegate = self
        menu.addItem(item("About Meetfacts", #selector(about)))
        menu.addItem(.separator())
        menu.addItem(item("Settings…", #selector(openSettings), ","))
        menu.addItem(item("Check for Updates…", #selector(checkForUpdates)))
        menu.addItem(.separator())
        menu.addItem(withTitle: "Hide Meetfacts", action: #selector(NSApplication.hide(_:)), keyEquivalent: "h")
        let others = menu.addItem(
            withTitle: "Hide Others", action: #selector(NSApplication.hideOtherApplications(_:)),
            keyEquivalent: "h")
        others.keyEquivalentModifierMask = [.command, .option]
        menu.addItem(
            withTitle: "Show All", action: #selector(NSApplication.unhideAllApplications(_:)),
            keyEquivalent: "")
        menu.addItem(.separator())
        commandQItem.target = self
        menu.addItem(commandQItem)
        return menu
    }

    private func fileMenu() -> NSMenu {
        let menu = NSMenu(title: "File")
        menu.delegate = lineKeys
        importItem.target = self
        importItem.isHidden = onImport == nil
        menu.addItem(importItem)
        menu.addItem(.separator())
        menu.addItem(item("Rename…", #selector(renameSession)))
        menu.addItem(item("Copy Transcript", #selector(copyTranscript), "c", [.command, .option]))
        menu.addItem(item("Export Transcript…", #selector(exportTranscripts), "E"))
        menu.addItem(item("Show in Finder", #selector(showInFinder), "R"))
        menu.addItem(.separator())
        // Retitled from what the pane would do now (`PaneCommand`).
        menu.addItem(item("Transcribe Now", #selector(transcriptionCommand)))
        menu.addItem(item("Generate Summary", #selector(summaryCommand)))
        menu.addItem(.separator())
        menu.addItem(item("Move to Trash", #selector(moveToTrash), Self.key(NSBackspaceCharacter)))
        menu.addItem(.separator())
        menu.addItem(
            withTitle: "Close Window", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
        return menu
    }

    private func editMenu() -> NSMenu {
        let menu = NSMenu(title: "Edit")
        // Selector(("undo:")) rather than a typed selector: the responders are
        // AppKit's, and the text views SwiftUI builds answer these by name.
        menu.addItem(withTitle: "Undo", action: Selector(("undo:")), keyEquivalent: "z")
        menu.addItem(withTitle: "Redo", action: Selector(("redo:")), keyEquivalent: "Z")
        menu.addItem(.separator())
        menu.addItem(withTitle: "Cut", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        menu.addItem(withTitle: "Copy", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        menu.addItem(withTitle: "Paste", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        menu.addItem(withTitle: "Select All", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        menu.addItem(.separator())
        let find = NSMenu(title: "Find")
        find.addItem(item("Find…", #selector(focusSearch), "f"))
        find.addItem(item("Find Next", #selector(findNext), "g"))
        find.addItem(item("Find Previous", #selector(findPrevious), "G"))
        let findItem = NSMenuItem(title: "Find", action: nil, keyEquivalent: "")
        findItem.submenu = find
        menu.addItem(findItem)
        menu.addItem(.separator())
        menu.addItem(item("Edit Paragraph", #selector(editParagraph), "e"))
        // The chips above the transcript, one item each: the same popover.
        let speakers = NSMenu(title: "Name Speaker")
        speakers.delegate = self
        let speakersItem = NSMenuItem(title: "Name Speaker", action: nil, keyEquivalent: "")
        speakersItem.submenu = speakers
        menu.addItem(speakersItem)
        return menu
    }

    private func viewMenu() -> NSMenu {
        let menu = NSMenu(title: "View")
        menu.addItem(item("Transcript", #selector(showTranscript), "1"))
        menu.addItem(item("Summary", #selector(showSummary), "2"))
        menu.addItem(.separator())
        menu.addItem(item("Hide Sidebar", #selector(toggleSidebar), "s", [.command, .control]))
        menu.addItem(item("Only Recordings That Need Attention", #selector(toggleAttention)))
        // No key: ⌘R is Start Recording, and ⇧⌘R is Show in Finder.
        menu.addItem(item("Refresh", #selector(refresh)))
        menu.addItem(.separator())
        // The reading size (art direction §3): transcript and summary text
        // only, never the controls or the sidebar.
        menu.addItem(item("Actual Size", #selector(actualSize), "0"))
        menu.addItem(item("Bigger", #selector(bigger), "+"))
        // ⌘= as well, the unshifted key ⌘+ is on.
        let equals = item("Bigger", #selector(bigger), "=")
        equals.isHidden = true
        equals.allowsKeyEquivalentWhenHidden = true
        menu.addItem(equals)
        menu.addItem(item("Smaller", #selector(smaller), "-"))
        menu.addItem(.separator())
        menu.addItem(
            withTitle: "Enter Full Screen", action: #selector(NSWindow.toggleFullScreen(_:)),
            keyEquivalent: "f"
        ).keyEquivalentModifierMask = [.command, .control]
        return menu
    }

    private func controlsMenu() -> NSMenu {
        let menu = NSMenu(title: "Controls")
        menu.delegate = lineKeys
        // No key here: Space plays, from the window itself
        // (`SessionsWindow.keyDown`), as a menu key without ⌘ is matched with
        // Shift too and taken from every text field, even greyed out. ⌥⌘P,
        // which it had, sat beside ⇧⌘P, Pause Recording: replaying an old
        // session could pause the one being recorded.
        menu.addItem(item("Play", #selector(playPause)))
        menu.addItem(item("Back 15 Seconds", #selector(skipBack), Self.key(NSLeftArrowFunctionKey)))
        menu.addItem(item("Forward 15 Seconds", #selector(skipForward), Self.key(NSRightArrowFunctionKey)))
        menu.addItem(.separator())
        menu.addItem(item("Mute Me", #selector(muteMe)))
        menu.addItem(item("Mute Them", #selector(muteThem)))
        menu.addItem(.separator())
        recordItem.target = self
        recordItem.isHidden = onToggleRecording == nil
        menu.addItem(recordItem)
        pauseItem.target = self
        pauseItem.isHidden = onSetPaused == nil
        menu.addItem(pauseItem)
        return menu
    }

    private func windowMenu() -> NSMenu {
        let menu = NSMenu(title: "Window")
        menu.addItem(
            withTitle: "Minimize", action: #selector(NSWindow.performMiniaturize(_:)), keyEquivalent: "m")
        menu.addItem(withTitle: "Zoom", action: #selector(NSWindow.performZoom(_:)), keyEquivalent: "")
        menu.addItem(.separator())
        menu.addItem(item("Action Items…", #selector(showActionItems)))
        menu.addItem(item("Speakers…", #selector(showSpeakers)))
        menu.addItem(.separator())
        menu.addItem(
            withTitle: "Bring All to Front", action: #selector(NSApplication.arrangeInFront(_:)),
            keyEquivalent: "")
        // So AppKit lists the open windows in it, as every Window menu does.
        NSApp.windowsMenu = menu
        return menu
    }

    // MARK: - Menu actions

    @objc private func about() {
        NSApp.activate(ignoringOtherApps: true)
        // The icon drawn rather than looked up, so it is there out of .build too.
        NSApp.orderFrontStandardAboutPanel(options: [.applicationIcon: AppIcon.image(points: 128)])
    }

    @objc private func openSettings() { model.openSettings() }
    @objc private func checkForUpdates() { Updater.shared.checkForUpdates() }
    @objc private func focusSearch() { model.searchFocusRequests += 1 }
    @objc private func editParagraph() { model.editRequests += 1 }
    @objc private func findNext() { model.find(1) }
    @objc private func findPrevious() { model.find(-1) }
    @objc private func renameSession() { model.renameRequest = true }
    @objc private func refresh() { model.reload() }
    @objc private func showTranscript() { model.pane = .transcript }
    @objc private func showSummary() { model.pane = .summary }
    @objc private func toggleSidebar() {
        model.columns = model.columns == .detailOnly ? .all : .detailOnly
    }
    @objc private func toggleAttention() { model.attentionOnly.toggle() }
    @objc private func actualSize() { model.readingSize = ReadingSize.standard }
    @objc private func bigger() { model.readingSize = ReadingSize.step(model.readingSize, by: 1) }
    @objc private func smaller() { model.readingSize = ReadingSize.step(model.readingSize, by: -1) }
    @objc private func playPause() { model.player.toggle() }
    @objc private func skipBack() { model.player.skip(-15) }
    @objc private func skipForward() { model.player.skip(15) }
    @objc private func muteMe() { model.player.youOn.toggle() }
    @objc private func muteThem() { model.player.themOn.toggle() }
    @objc private func toggleRecording() { onToggleRecording?() }
    @objc private func togglePause() { onSetPaused?(phase?() != .paused) }
    @objc private func showActionItems() { model.showingActions = true }
    @objc private func showSpeakers() { model.showingSpeakers = true }

    @objc private func transcriptionCommand() {
        guard let id = model.selected?.id else { return }
        model.pane = .transcript
        model.transcriptionRequest = id
    }

    @objc private func summaryCommand() {
        guard let id = model.selected?.id else { return }
        model.pane = .summary
        model.summaryRequest = id
    }

    @objc private func nameSpeaker(_ sender: NSMenuItem) {
        guard let id = model.selected?.id, let speaker = sender.representedObject as? String else { return }
        model.pane = .transcript
        model.namingRequest = .init(session: id, speaker: speaker)
    }

    /// Space that reached the library window with nothing on the way
    /// wanting it: play or pause, if there is anything to play.
    private func spacePlays() -> Bool {
        guard model.selected != nil, !model.player.isEmpty else { return false }
        model.player.toggle()
        return true
    }

    @objc private func copyTranscript() {
        if let session = model.selected, SessionDetail.copyTranscript(of: session) {
            AccessibilityNotification.Announcement("Transcript copied").post()
        }
    }

    /// Choose audio or video files to make sessions of.
    @objc private func importMedia() {
        guard let onImport else { return }
        let panel = NSOpenPanel()
        panel.title = "Import Audio or Video"
        panel.message = "Each file becomes a session: transcribed on this Mac, speakers told apart. The files stay where they are."
        panel.prompt = "Import"
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = true
        panel.allowedContentTypes = [.audio, .movie]
        let done: @MainActor (NSApplication.ModalResponse) -> Void = { response in
            guard response == .OK, !panel.urls.isEmpty else { return }
            onImport(panel.urls)
        }
        if let window { panel.beginSheetModal(for: window, completionHandler: done) } else { done(panel.runModal()) }
    }

    /// The selected sessions' transcripts as files (`ExportPanel`).
    @objc private func exportTranscripts() {
        ExportPanel.run(for: model.selectedSessions, over: window) { [weak self] title, message in
            self?.model.failure = .init(title: title, message: message)
        }
    }

    @objc private func showInFinder() {
        let dirs = model.selectedSessions.map(\.dir)
        if !dirs.isEmpty { NSWorkspace.shared.activateFileViewerSelecting(dirs) }
    }

    @objc private func moveToTrash() { model.requestTrash(model.selectedSessions) }

    /// ⌘Q. Quits, or closes the window and leaves Meetfacts in the menu bar.
    @objc private func commandQ() {
        if Config.commandQQuits() {
            if let onQuit { onQuit() } else { NSApp.terminate(nil) }
        } else {
            window?.performClose(nil)
            settings.window?.performClose(nil)
        }
    }
}

extension SessionsWindowController: NSMenuDelegate, NSMenuItemValidation {
    /// Retitle ⌘Q as the menu opens.
    ///
    /// The setting can be changed in Settings, so the title is read at the
    /// moment it is shown rather than when the menu was built — an item that
    /// says "Quit" and closes a window is worse than no item.
    func menuNeedsUpdate(_ menu: NSMenu) {
        if menu.title == "Name Speaker" { return speakerItems(menu) }
        commandQItem.title = Config.commandQQuits()
            ? "Quit Meetfacts" : "Close Window, Keep Recording"
    }

    /// Edit › Name Speaker: the voices of the transcript on screen, in the
    /// order of the chips.
    private func speakerItems(_ menu: NSMenu) {
        menu.removeAllItems()
        let speakers = model.speakerMenu.flatMap { $0.session == model.selected?.id ? $0.speakers : nil } ?? []
        guard !speakers.isEmpty else {
            menu.addItem(NSMenuItem(title: "No Speakers", action: nil, keyEquivalent: ""))
            return
        }
        for speaker in speakers {
            let entry = item(SessionStore.isNamed(speaker) ? "Rename \(speaker)…" : "Name \(speaker)…", #selector(nameSpeaker))
            entry.representedObject = speaker
            menu.addItem(entry)
        }
    }

    /// Every item stays in its menu and greys out when it cannot act (HIG:
    /// always show the same set of menu items), and the items that are
    /// states say which one is on.
    func validateMenuItem(_ item: NSMenuItem) -> Bool {
        // The library in front, not Settings or a sheet over it. No key
        // window is not the library either: after ⌘M, or once the last
        // window closes, Meetfacts can still be the active app, and Play
        // would then sound a meeting nobody can see, into a call perhaps.
        let inLibrary = NSApp.keyWindow is SessionsWindow
        let session = inLibrary ? model.selected : nil
        let player = model.player
        let audio = inLibrary && session != nil && !player.isEmpty
        switch item.action {
        case #selector(renameSession): return session != nil
        case #selector(showTranscript), #selector(showSummary):
            let pane: Pane = item.action == #selector(showSummary) ? .summary : .transcript
            item.state = model.pane == pane ? .on : .off
            return session != nil
        case #selector(copyTranscript): return session.map { $0.hasTranscript && !$0.nothingSaid } ?? false
        case #selector(exportTranscripts):
            let count = inLibrary ? model.selectedSessions.filter { $0.hasTranscript && !$0.nothingSaid }.count : 0
            item.title = count > 1 ? "Export \(count) Transcripts…" : "Export Transcript…"
            return count > 0
        case #selector(importMedia): return onImport != nil
        case #selector(showInFinder): return inLibrary && !model.selectedSessions.isEmpty
        case #selector(moveToTrash): return inLibrary && !model.selectedSessions.isEmpty
        case #selector(editParagraph):
            return session.map { $0.hasTranscript && !$0.nothingSaid } == true && model.pane == .transcript
        case #selector(findNext), #selector(findPrevious):
            return session != nil && model.pane == .transcript && model.searchTerm.count >= 2
        case #selector(focusSearch), #selector(refresh): return inLibrary
        case #selector(toggleSidebar):
            item.title = model.columns == .detailOnly ? "Show Sidebar" : "Hide Sidebar"
            return inLibrary
        case #selector(toggleAttention):
            item.state = model.attentionOnly ? .on : .off
            return inLibrary
        case #selector(actualSize): return inLibrary && model.readingSize != ReadingSize.standard
        case #selector(bigger): return inLibrary && model.readingSize < ReadingSize.sizes.last!
        case #selector(smaller): return inLibrary && model.readingSize > ReadingSize.sizes.first!
        case #selector(playPause), #selector(skipBack), #selector(skipForward), #selector(muteMe), #selector(muteThem):
            return validatePlayerItem(item, player: player, audio: audio)
        case #selector(checkForUpdates): return Updater.shared.canCheck
        default: return validateSessionItem(item, session: session, inLibrary: inLibrary)
        }
    }

    /// The player's items: on while a session with audio is in front.
    private func validatePlayerItem(_ item: NSMenuItem, player: SessionPlayer, audio: Bool) -> Bool {
        switch item.action {
        case #selector(playPause):
            item.title = player.playing ? "Pause" : "Play"
            return audio
        case #selector(muteMe):
            item.state = player.youOn ? .off : .on
            return audio && player.hasYou
        case #selector(muteThem):
            item.state = player.themOn ? .off : .on
            return audio && player.hasThem
        default: return audio
        }
    }

    /// The items added in round 4: recording, the sheets, and the commands
    /// the session's panes offer (`PaneCommand`), titled as they would act.
    private func validateSessionItem(_ item: NSMenuItem, session: Session?, inLibrary: Bool) -> Bool {
        switch item.action {
        case #selector(toggleRecording):
            let shown = Self.recordingItems(phase?() ?? .idle, stopping: isStopping?() == true).record
            item.isHidden = onToggleRecording == nil
            item.title = shown.title
            return onToggleRecording != nil && shown.enabled
        case #selector(togglePause):
            let shown = Self.recordingItems(phase?() ?? .idle, stopping: isStopping?() == true).pause
            item.isHidden = onSetPaused == nil
            item.title = shown.title
            return shown.enabled
        case #selector(showActionItems), #selector(showSpeakers): return inLibrary
        case #selector(transcriptionCommand):
            let command = session.flatMap { model.transcriptionCommand?.for($0) }
            item.title = command?.title ?? "Transcribe Now"
            return command?.enabled ?? false
        case #selector(summaryCommand):
            let command = session.map {
                model.summaryCommand?.for($0) ?? PaneCommand.summary(of: $0)
            }
            item.title = command?.title ?? "Generate Summary"
            return command?.enabled ?? false
        case #selector(nameSpeaker):
            guard let session, let menu = model.speakerMenu, menu.session == session.id else { return false }
            return !menu.locked
        default: return true
        }
    }
}

extension SessionsWindowController {
    struct MenuItemState: Equatable {
        let title: String
        let enabled: Bool
    }

    /// Controls › Start/Stop Recording and Pause/Resume Recording, saying
    /// what the status menu says. While a resume opens the devices, Resume
    /// is "Resuming…" and greyed out there and here; a Stop pressed then
    /// waits for them, as "Stopping…". During a start this already says
    /// Stop Recording: the press is kept until the recording runs
    /// (`AppController.toggling`).
    nonisolated static func recordingItems(
        _ phase: AppController.Phase, stopping: Bool
    ) -> (record: MenuItemState, pause: MenuItemState) {
        let record = stopping
            ? MenuItemState(title: "Stopping…", enabled: false)
            : MenuItemState(title: phase.busy ? "Stop Recording" : "Start Recording", enabled: true)
        let pause = phase == .resuming
            ? MenuItemState(title: "Resuming…", enabled: false)
            : MenuItemState(
                title: MenuBarController.pauseTitle(paused: phase == .paused),
                enabled: phase.acts(pausing: phase != .paused))
        return (record, pause)
    }
}

/// The library's window. Its own class so the menus can tell it from
/// Settings and the sheets over it. Not final: the selftest stands in a key
/// one, which a window kept off the screen cannot be.
class SessionsWindow: NSWindow {
    /// Space that went the whole way up the responder chain unclaimed: no
    /// text, button or other control with focus wanted it. True if it played.
    var onSpace: () -> Bool = { false }

    override func keyDown(with event: NSEvent) {
        // Held down, once: not play, pause, play at the key-repeat rate.
        if Self.isPlayKey(event, isKey: isKeyWindow, focus: firstResponder), event.isARepeat || onSpace() { return }
        super.keyDown(with: event)
    }

    /// Plain Space, in this window while it has the keyboard, and nothing
    /// that types has focus. Not a menu key, which would be matched before
    /// any of that is known; and not Shift-Space, which a text field types.
    static func isPlayKey(_ event: NSEvent, isKey: Bool, focus: NSResponder?) -> Bool {
        let modifiers = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
            .subtracting([.numericPad, .function, .capsLock])
        return isKey && event.type == .keyDown && modifiers.isEmpty && event.charactersIgnoringModifiers == " "
            && !isTextInput(focus)
    }

    /// A field editor, a text view or TextEditor taking typing, or anything
    /// an input method is composing in.
    static func isTextInput(_ responder: NSResponder?) -> Bool {
        (responder as? NSText)?.isEditable == true || (responder as? NSTextInputClient)?.hasMarkedText() == true
    }
}

/// ⌘←, ⌘→ and ⌘⌫ belong to the text being typed, in any window.
///
/// They are Back, Forward and Move to Trash in the menu bar, and in a text
/// field they move to the start or end of the line and delete to its start.
/// A menu key equivalent wins over a text field — even greyed out, it
/// swallows the keystroke — so the File and Controls menus hand these three
/// to an editable text with focus: a session's title, a speaker's name, the
/// licence key, the oMLX address.
@MainActor
final class LineEditingKeys: NSObject, NSMenuDelegate {
    /// The editable text with keyboard focus. Swappable for selftest.
    var focusedText: () -> NSText? = {
        guard let text = NSApp.keyWindow?.firstResponder as? NSText, text.isEditable else { return nil }
        return text
    }
    private var pending: (text: NSText, event: NSEvent)?

    /// Claims the keystroke and sends it on. Answering false is not enough:
    /// AppKit then searches the menu's items itself and the item takes it.
    func menuHasKeyEquivalent(
        _ menu: NSMenu, for event: NSEvent, target: AutoreleasingUnsafeMutablePointer<AnyObject?>,
        action: UnsafeMutablePointer<Selector?>
    ) -> Bool {
        guard Self.isLineEditingKey(event), let text = focusedText() else { return false }
        pending = (text, event)
        target.pointee = self
        action.pointee = #selector(forward)
        return true
    }

    @objc private func forward(_ sender: Any?) {
        guard let (text, event) = pending else { return }
        pending = nil
        text.keyDown(with: event)
    }

    nonisolated static func isLineEditingKey(_ event: NSEvent) -> Bool {
        let modifiers = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
            .subtracting([.numericPad, .function, .capsLock])
        guard modifiers == .command, let key = event.charactersIgnoringModifiers?.unicodeScalars.first
        else { return false }
        return [NSLeftArrowFunctionKey, NSRightArrowFunctionKey, NSBackspaceCharacter, NSDeleteCharacter]
            .contains(Int(key.value))
    }
}

/// The window's state, outside any view so it outlives closing the window,
/// and so the controller and its menus can act on it: select a session from
/// a notification, open Settings, rename or trash from the File menu, pause
/// the player on close.
@MainActor
@Observable
final class SessionsModel {
    var sessions: [Session] = [] {
        didSet {
            libraryInputs &+= 1
            edits &+= 1
        }
    }
    /// A set, not one id: the list supports shift- and command-click so a
    /// run of old sessions can be cleared in one go.
    ///
    /// The player follows it here, before any view sees the change: opened
    /// from the pane's own task, the new page drew a frame with the last
    /// session's times, then slid when its bar came or went.
    var selection: Set<Session.ID> = [] {
        didSet {
            guard selection != oldValue else { return }
            if let selected { player.open(selected.dir) } else { player.stop() }
            // Opened: its "Transcript ready" or "Transcription failed" has
            // done its job, and would sit in Notification Center for good.
            if let dir = selected?.dir {
                withdraw(NoticeID.transcriptReady(dir))
                withdraw(TranscriptionCoordinator.failureNotice(dir))
            }
        }
    }
    var query = ""
    var hits: [Session.ID: Int] = [:] { didSet { libraryInputs &+= 1 } }
    /// The sidebar's order, remembered between launches.
    var sort = SessionSort(rawValue: Config.sessionSort() ?? "") ?? .newest
    var pane: Pane = .transcript
    /// The sidebar, shown or hidden from View › Hide Sidebar.
    var columns: NavigationSplitViewVisibility = .all
    /// Re-read with the sessions, and when a window comes to the front, so a
    /// licence activated in Settings unlocks the summary without a restart.
    var allowsPro: Bool
    /// Light or dark for both windows. Here rather than read from the config
    /// in each, so a change in Settings shows at once in the library too.
    var appearance = AppearanceMode.named(Config.appearanceMode())
    /// Bumped when the theme changes. Studio's colours are static lookups
    /// rather than observable state, so nothing else would tell SwiftUI that
    /// every accent in the window is now a different colour.
    var themeGeneration = 0
    /// Bumped by Edit › Find… (⌘F) and Edit › Edit Paragraph (⌘E); the views
    /// that own the field and the paragraphs act on the change.
    var searchFocusRequests = 0
    var editRequests = 0
    /// Edit › Find Next and Find Previous: which way, and a serial so the
    /// same direction twice is still a change.
    private(set) var findRequest = FindRequest(step: 0, serial: 0)
    /// File › Rename…, and the list's Rename: the detail pane puts the cursor
    /// in the title and clears it.
    var renameRequest = false
    /// The two sheets, from the toolbar and from Window › Action Items… and
    /// Speakers….
    var showingActions = false
    var showingSpeakers = false
    /// What File › Transcribe Now and Generate Summary say for the session
    /// on screen, as its panes last worked it out (`PaneCommand`).
    var transcriptionCommand: PaneCommand?
    var summaryCommand: PaneCommand?
    /// Those two items, chosen: the session they were chosen for. The pane
    /// showing it acts and clears the request.
    var transcriptionRequest: Session.ID?
    var summaryRequest: Session.ID?
    /// Edit › Name Speaker: the voices above the transcript on screen, and
    /// whether a correction has them locked; and the one chosen.
    var speakerMenu: SpeakerMenu?
    var namingRequest: NamingRequest?
    /// The sessions the user asked to delete, held until they confirm.
    var pendingDelete: [Session] = []
    /// A file operation that did not happen, with a title saying which one.
    var failure: Failure?
    /// A session the list should scroll to, set when one is opened from
    /// outside the window.
    var revealRequest: Session.ID?
    /// What the app is doing with each session, from the activity hook.
    /// Idle sessions are absent.
    private(set) var activities: [Session.ID: SessionActivity] = [:] { didSet { libraryInputs &+= 1 } }
    /// Counts re-reads, so a pane showing "no transcript yet" can look again.
    private(set) var reloads = 0
    /// The sessions have been read at least once. Until then an empty list
    /// is not an empty library, and the window says nothing rather than
    /// offer to start the first recording.
    private(set) var listed = false
    /// Read with the sessions, for the rows' marks: whether the speech
    /// model is installed, and whether transcription is on at all.
    private(set) var modelsReady = true
    private(set) var transcriptionOn = true
    /// The speech model this Mac is set to use, as of the last re-read.
    private(set) var speechModel: LocalModel?
    /// The library's Needs Attention filter.
    var attentionOnly = false
    /// A recording runs or is starting, as the daemon last said: the empty
    /// library's Start Recording waits for it.
    var recording = false
    /// That recording is paused.
    var paused = false
    /// Transcript and summary text size (View › Bigger, Smaller, Actual
    /// Size), remembered between launches.
    var readingSize = ReadingSize.stored() {
        didSet { ReadingSize.store(readingSize) }
    }
    /// The audio of the selected session. One per window, because it belongs
    /// to the window's selection rather than to whichever pane is showing.
    @ObservationIgnored let player = SessionPlayer()
    /// Search across every transcript, with what it has read so far.
    @ObservationIgnored let search = TranscriptSearch()
    /// Withdraws a delivered notification; the selftest watches instead.
    @ObservationIgnored var withdraw: (String) -> Void = Notifications.withdraw
    /// How the licence is read: the keychain, except in the selftest.
    @ObservationIgnored private let licence: @MainActor () -> Bool
    /// Where what the app is doing is asked: the window controller's
    /// `activity`. The selftest answers itself rather than build the shared
    /// controller, whose own model reads the licence.
    @ObservationIgnored var activityLookup: @MainActor () -> ((URL) -> SessionActivity)? = {
        SessionsWindowController.shared.activity
    }
    /// Moves whenever the sessions, the search results or what the app is
    /// doing with a session change: the other inputs of `library` are
    /// compared directly.
    @ObservationIgnored private var libraryInputs = 0
    /// Full reads started, the last one shown, and the changes to the list
    /// made here or held back for a read under way (`land`).
    @ObservationIgnored private var scans = 0
    @ObservationIgnored private var landed = 0
    @ObservationIgnored private var edits = 0
    /// What waits for the read under way: the selection, when the window opens.
    @ObservationIgnored private var afterScan: [@MainActor () -> Void] = []
    @ObservationIgnored private var memo: (key: LibraryKey, value: Library)?
    /// How many times `library` has been worked out, for the selftest.
    @ObservationIgnored private(set) var libraryBuilds = 0

    struct FindRequest: Equatable {
        let step: Int
        let serial: Int
    }

    struct SpeakerMenu: Equatable {
        let session: Session.ID
        let speakers: [String]
        let locked: Bool
    }

    struct NamingRequest: Equatable {
        let session: Session.ID
        let speaker: String
    }

    struct Failure: Sendable {
        let title: String
        let message: String
    }

    /// One full read: which, and the list's edits when it began.
    struct Scan {
        let number: Int
        let edits: Int
    }

    /// `licence` given only by the selftest, which must not read the keychain.
    init(licence: @escaping @MainActor () -> Bool = { LicenceStore.allowsPro }) {
        self.licence = licence
        self.allowsPro = licence()
        // A recording that stops, a transcript that lands, a summary that is
        // written: each re-reads the list, so the pane that was waiting for
        // it fills in without the window being reopened. Only while the
        // window is on screen; opening it, or bringing it back from the
        // Dock, re-reads anyway.
        NotificationCenter.default.addObserver(
            forName: .sessionActivityChanged, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                if SessionsWindowController.shared.isOnScreen { self?.activityChanged() }
            }
        }
    }

    /// Every session folder read again: opening the window, Refresh, and
    /// a change of recordings folder. Other processes add and remove
    /// folders, and only a full read sees that.
    ///
    /// Off the main thread: a thousand folders on a NAS took seconds, and
    /// the window — opening, coming back from the Dock — waited for them.
    /// The list on screen stays until the new one lands; `then` runs once
    /// it has, so a selection made on opening is made against it.
    func reload(then: (@MainActor () -> Void)? = nil) {
        refreshFlags()
        if let then { afterScan.append(then) }
        let scan = startScan()
        let root = Config.resolveRoot(cliOverride: nil)
        Task { [weak self] in
            let read = await Task.detached(priority: .userInitiated) { SessionStore.list(root: root) }.value
            self?.land(read, from: scan)
        }
    }

    /// What the rows' marks, the Needs Attention count and the summary read
    /// besides the sessions: whether the speech model is installed, which
    /// one this Mac uses, whether transcription is on, and the licence. A
    /// few small reads, made again whenever Settings may have changed one.
    func refreshFlags() {
        // Each only when it changed: setting a value, even the same one,
        // redraws whatever reads it, and the list is three thousand rows.
        let ready = SessionStore.NoTranscript.speechModelReady()
        if ready != modelsReady { modelsReady = ready }
        let wanted = ModelsCommand.wanted().first
        if wanted != speechModel { speechModel = wanted }
        let on = Config.transcriptionEnabled()
        if on != transcriptionOn { transcriptionOn = on }
        let pro = licence()
        if pro != allowsPro { allowsPro = pro }
    }

    /// A full read is under way, and its list not shown yet.
    var scanning: Bool { landed != scans }

    /// Number a full read before it starts; only the latest one lands.
    func startScan() -> Scan {
        scans += 1
        return Scan(number: scans, edits: edits)
    }

    /// A full read finished. Dropped when a later one has begun. Read again
    /// when the list was changed here meanwhile — a rename, a trash, an
    /// activity change — since this read may predate it and would undo it.
    func land(_ read: [Session], from scan: Scan) {
        guard scan.number == scans else { return }
        guard scan.edits == edits else { return reload() }
        landed = scan.number
        if read != sessions { sessions = read }
        if !listed { listed = true }
        reloads += 1
        forgetGone()
        refreshActivities()
        let waiting = afterScan
        afterScan = []
        for then in waiting { then() }
    }

    /// One session read again, after an edit made here: a rename, a
    /// correction, a speaker named or merged. Only its folder changed.
    func reload(_ id: Session.ID) {
        guard let index = sessions.firstIndex(where: { $0.id == id }) else { return reload() }
        // A correction or a speaker named leaves the row as it was, and the
        // list is not touched.
        let read = SessionStore.load(dir: sessions[index].dir)
        if read != sessions[index] { sessions[index] = read }
        reloads += 1
    }

    /// The app started or finished something. What it is doing with each
    /// session, then only the folders that changed with it — a recording
    /// that stopped, a transcript or summary that landed — and any that came
    /// or went: a recording starting is a new folder. Listing the folder is
    /// cheap; reading every session again for this took a fifth of a second
    /// at a thousand.
    func activityChanged() {
        // An engine, a model or a licence changed in Settings changes the
        // marks too.
        refreshFlags()
        // A full read under way may have read the folders before this
        // change: it reads again when it lands (`land`), rather than every
        // folder being read here, on the main thread, against a list that
        // is not there yet.
        guard !scanning else {
            edits &+= 1
            return refreshActivities()
        }
        let before = activities
        refreshActivities()
        var changed = Set(before.keys).union(activities.keys).filter { before[$0] != activities[$0] }
        let dirs = SessionStore.folders(in: Config.resolveRoot(cliOverride: nil))
        let known = Dictionary(sessions.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let present = Set(dirs.map(\.lastPathComponent))
        changed.formUnion(present.subtracting(known.keys))
        if !changed.isEmpty || present.count != known.count {
            sessions = dirs.map { dir in
                let id = dir.lastPathComponent
                if let session = known[id], !changed.contains(id) { return session }
                return SessionStore.load(dir: dir)
            }
            .sorted { $0.id > $1.id }
            forgetGone()
            refreshActivities()
        }
        reloads += 1
    }

    /// Gone from disk: not selected any more.
    private func forgetGone() {
        let ids = Set(sessions.map(\.id))
        let kept = selection.filter(ids.contains)
        if kept != selection { selection = kept }
    }

    func refreshActivities() {
        guard let lookup = activityLookup() else {
            if !activities.isEmpty { activities = [:] }
            return
        }
        var found: [Session.ID: SessionActivity] = [:]
        for session in sessions {
            let now = lookup(session.dir)
            if now != .idle { found[session.id] = now }
        }
        if found != activities { activities = found }
    }

    /// The sidebar's lists, worked out once for what they depend on rather
    /// than on every redraw: a click in the list used to sort, filter and
    /// group every session again, and at three thousand that was most of it.
    struct Library {
        /// Every session, in the chosen order.
        let ordered: [Session]
        /// What the list shows: the search's results, or only what needs
        /// attention, when either is on.
        let visible: [Session]
        let groups: [SessionGroup]
        let marks: [Session.ID: SessionMark]
        /// Sessions whose mark needs something done, filtered or not.
        let attentionCount: Int
    }

    private struct LibraryKey: Equatable {
        let inputs: Int
        let sort: SessionSort
        let searching: Bool
        let attentionOnly: Bool
        let modelsReady: Bool
        let transcriptionOn: Bool
        let downloading: Bool
    }

    var library: Library {
        // Read here so a view showing the lists is redrawn when they change.
        _ = (sessions, hits, activities)
        let key = LibraryKey(
            inputs: libraryInputs, sort: sort, searching: !searchTerm.isEmpty, attentionOnly: attentionOnly,
            modelsReady: modelsReady, transcriptionOn: transcriptionOn,
            downloading: speechModel.map(ModelInstaller.shared.isDownloading) ?? false)
        if let memo, memo.key == key { return memo.value }
        libraryBuilds += 1
        let ordered = SessionStore.sorted(sessions, by: sort)
        var marks: [Session.ID: SessionMark] = [:]
        for session in ordered { marks[session.id] = mark(of: session) }
        var visible = ordered
        if key.searching { visible = visible.filter { hits[$0.id] != nil } }
        if attentionOnly { visible = visible.filter { marks[$0.id]?.needsAttention == true } }
        let built = Library(
            ordered: ordered, visible: visible, groups: SessionStore.groupedByMonth(visible), marks: marks,
            attentionCount: marks.values.filter(\.needsAttention).count)
        memo = (key, built)
        return built
    }

    /// The top of the list, when nothing is selected: the window opens on
    /// a session rather than on "No Session Selected".
    func selectFirstIfNone() {
        if selection.isEmpty, let first = library.visible.first?.id { selection = [first] }
    }

    /// Nil when there is no app to ask (`meetfacts sessions`).
    func activity(of session: Session) -> SessionActivity? {
        activityLookup() == nil ? nil : activities[session.id] ?? .idle
    }

    /// The row's status mark (`Session.mark`). Whether the speech model is
    /// downloading is read live, from the installer that is doing it, so
    /// the marks and the Needs Attention count change as a download starts
    /// and ends rather than at the next re-read.
    func mark(of session: Session) -> SessionMark? {
        session.mark(
            activity: activity(of: session) ?? .idle, modelsReady: modelsReady,
            modelDownloading: speechModel.map(ModelInstaller.shared.isDownloading) ?? false,
            transcriptionOn: transcriptionOn)
    }

    /// The one session the detail pane is showing, if exactly one is chosen.
    var selected: Session? {
        guard selection.count == 1, let id = selection.first else { return nil }
        return sessions.first { $0.id == id }
    }

    var selectedSessions: [Session] { sessions.filter { selection.contains($0.id) } }

    var searchTerm: String { query.trimmingCharacters(in: .whitespaces) }

    func find(_ step: Int) {
        findRequest = FindRequest(step: step, serial: findRequest.serial + 1)
    }

    /// Ask before trashing — or refuse, for a session the app is still
    /// working on: recorded, waiting to be transcribed, transcribed or
    /// summarized. Its folder is open for writing or about to be, and the
    /// Trash would take the files out from under the app.
    func requestTrash(_ targets: [Session]) {
        guard !targets.isEmpty else { return }
        if let refusal = Self.trashRefusal(targets, activities: activities) {
            failure = refusal
            return
        }
        pendingDelete = targets
    }

    nonisolated static func trashRefusal(
        _ targets: [Session], activities: [Session.ID: SessionActivity]
    ) -> Failure? {
        if let live = targets.first(where: { activities[$0.id] == .recording }) {
            return Failure(
                title: "Stop the recording first",
                message: "“\(live.listTitle)” is still being recorded. Stop it from the M in the "
                    + "menu bar, then move it to the Trash.")
        }
        if let busy = targets.first(where: { activities[$0.id] == .transcribing }) {
            return Failure(
                title: "Wait for the transcript to finish",
                message: "“\(busy.listTitle)” is being transcribed. Move it to the Trash once its "
                    + "transcript is ready.")
        }
        if let waiting = targets.first(where: { activities[$0.id] == .queued }) {
            return Failure(
                title: "Wait for the transcript to finish",
                message: "“\(waiting.listTitle)” is waiting to be transcribed. Move it to the Trash "
                    + "once its transcript is ready.")
        }
        if let busy = targets.first(where: { activities[$0.id] == .summarizing }) {
            return Failure(
                title: "Wait for the summary to finish",
                message: "“\(busy.listTitle)” is being summarized. Move it to the Trash once its "
                    + "summary is written.")
        }
        return nil
    }

    /// Select one session by folder name, clearing a search that would hide
    /// it from the list.
    func reveal(_ id: Session.ID) {
        guard sessions.contains(where: { $0.id == id }) else { return }
        if !query.isEmpty, hits[id] == nil { query = "" }
        selection = [id]
        revealRequest = id
    }

    /// Settings on `tab`, or with none on the pane it was last left on, as
    /// ⌘, opens it.
    func openSettings(on tab: SettingsSheet.Tab? = nil) {
        SessionsWindowController.shared.show(settings: true, tab: SettingsWindowController.reopening(tab))
    }
}

// MARK: - Root

enum Pane: String, CaseIterable, Identifiable {
    case transcript = "Transcript"
    case summary = "Summary"

    var id: String { rawValue }

    var symbol: String {
        switch self {
        case .transcript: return "text.alignleft"
        case .summary: return "doc.text"
        }
    }
}

/// The window's root. It reads neither the selection nor the lists, so a
/// click in the sidebar redraws the rows and the detail column, not this.
struct SessionsView: View {
    @Bindable var model: SessionsModel

    @State private var searching = false
    /// Audio or video is being dragged over the window.
    @State private var dropping = false
    /// The window's width, which sets the reading surface's padding and the
    /// title size (`ReadingLayout`).
    @State private var width: CGFloat = 1000

    /// While searching, the list is the result set. Sessions whose transcript
    /// does not contain the term are gone rather than greyed: a sidebar that
    /// still shows everything has not answered the question.
    private var visible: [Session] { model.library.visible }

    private var ordered: [Session] { model.library.ordered }

    private var deletePrompt: String {
        switch model.pendingDelete.count {
        case 0: return ""
        case 1: return "Move “\(model.pendingDelete[0].listTitle)” to the Trash?"
        default: return "Move \(model.pendingDelete.count) sessions to the Trash?"
        }
    }

    /// Move the chosen sessions to the Trash, then select what is left
    /// nearest to where they were — so the detail pane is never showing
    /// something that is gone, and the list does not jump to the top.
    ///
    /// Each is attempted independently. One failure part-way through a
    /// selection must not silently abandon the rest, and the ones that did go
    /// have already gone — so the survivors are reported by name.
    private func delete(_ targets: [Session]) {
        guard !targets.isEmpty else { return }
        // Asked again: a recording can have started, or a session been
        // queued, between the question and the answer.
        model.refreshActivities()
        if SessionsModel.trashRefusal(targets, activities: model.activities) != nil {
            return model.requestTrash(targets)
        }
        let order = ordered
        let firstIndex = order.firstIndex { targets.contains($0) } ?? 0

        var failed: [String] = []
        var removed: Set<Session.ID> = []
        for session in targets {
            do {
                try SessionStore.trash(session)
                removed.insert(session.id)
            } catch {
                failed.append(session.listTitle)
            }
        }

        model.sessions.removeAll { removed.contains($0.id) }
        for id in removed { model.hits[id] = nil }

        let remaining = ordered
        model.selection = remaining.isEmpty
            ? []
            : [remaining[min(firstIndex, remaining.count - 1)].id]

        if !failed.isEmpty {
            model.failure = .init(
                title: failed.count == 1
                    ? "Could not move the session to the Trash"
                    : "Could not move \(failed.count) sessions to the Trash",
                message: failed.count == 1
                    ? "“\(failed[0])” is still in the list, and nothing in it was changed."
                    : "These are still in the list, and nothing in them was changed: "
                        + failed.joined(separator: ", "))
        }
    }

    /// Name a session, or clear the name back to the meeting or the date.
    private func rename(_ session: Session, to name: String) {
        do {
            try SessionStore.rename(session, to: name)
            model.reload(session.id)
        } catch {
            model.failure = .init(
                title: "Could not rename the session",
                message: "“\(session.listTitle)” keeps its old name. Meetfacts could not write "
                    + "the new one into the session’s folder; check that the folder still "
                    + "exists and that you can write to it.")
        }
    }

    var body: some View {
        NavigationSplitView(columnVisibility: $model.columns) {
            sidebar
        } detail: {
            detail
        }
        .navigationSplitViewStyle(.balanced)
        // Audio or video dropped anywhere on the window becomes sessions
        // (`SessionImporter`); only where the app can import.
        .dropDestination(for: URL.self) { urls, _ in
            guard let onImport = SessionsWindowController.shared.onImport else { return false }
            let files = urls.filter { $0.isFileURL && MediaImport.accepts($0) }
            guard !files.isEmpty else { return false }
            onImport(files)
            return true
        } isTargeted: { dropping = $0 && SessionsWindowController.shared.onImport != nil }
        .overlay {
            if dropping { ImportDropHint() }
        }
        // One brand accent for controls, not a preference. It deliberately
        // does not reach the sidebar's selection: macOS draws that from the
        // accent colour in System Settings and ignores .tint, and a row that
        // wore its own amber under the system's blue read as two selections.
        .tint(Studio.accentInk)
        .id(model.themeGeneration)
        .preferredColorScheme(model.appearance.colorScheme)
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
        .environment(\.readingLayout, .forWindow(width: width))
        .environment(\.readingSize, model.readingSize)
        .task(id: model.query) { await runSearch() }
        .confirmationDialog(
            deletePrompt,
            isPresented: Binding(
                get: { !model.pendingDelete.isEmpty },
                set: { if !$0 { model.pendingDelete = [] } }),
            titleVisibility: .visible
        ) {
            Button(
                model.pendingDelete.count == 1
                    ? "Move to Trash" : "Move \(model.pendingDelete.count) Sessions to Trash",
                role: .destructive
            ) {
                let targets = model.pendingDelete
                model.pendingDelete = []
                delete(targets)
            }
            Button("Cancel", role: .cancel) { model.pendingDelete = [] }
        } message: {
            Text(
                "The audio, transcripts and summaries go with them. "
                    + "You can put them back from the Trash.")
        }
        .alert(
            model.failure?.title ?? "",
            isPresented: Binding(get: { model.failure != nil }, set: { if !$0 { model.failure = nil } })
        ) {
            Button("OK") { model.failure = nil }
        } message: {
            Text(model.failure?.message ?? "")
        }
        .sheet(isPresented: $model.showingSpeakers) {
            SpeakerManager { model.reload() }
        }
        .sheet(isPresented: $model.showingActions) {
            ActionItems(sessions: ordered) { id in
                model.showingActions = false
                model.selection = [id]
                model.pane = .summary
            }
        }
        // The controller selects once the list it opened on is read; this
        // is for a window opened any other way.
        .onAppear { model.selectFirstIfNone() }
        // Filtered down: a selection the list no longer shows gives way to
        // the first one it does, as a search does.
        .onChange(of: model.attentionOnly) {
            let shown = Set(visible.map(\.id))
            if !model.selection.contains(where: shown.contains), let first = visible.first?.id {
                model.selection = [first]
            }
        }
        .environment(model)
    }

    private var sidebar: some View {
        LibrarySidebar(searching: searching)
            .navigationSplitViewColumnWidth(min: 240, ideal: 260, max: 320)
    }

    private func runSearch() async {
        // Every way out of here puts the spinner away — the short-query
        // branch, a finished search — except being cancelled, which only
        // happens because the next run has started and owns it now.
        defer { if !Task.isCancelled { searching = false } }
        let term = model.searchTerm
        guard term.count >= 2 else {
            if !model.hits.isEmpty { model.hits = [:] }
            return
        }
        searching = true
        // .task(id:) cancels the previous run when the text changes, so this
        // debounce costs nothing on the keystrokes it never reaches.
        try? await Task.sleep(for: .milliseconds(200))
        guard !Task.isCancelled else { return }
        let found = await model.search.hits(for: term, in: model.sessions)
        guard !Task.isCancelled else { return }
        model.hits = found
        AccessibilityNotification.Announcement(TranscriptSearch.announcement(for: found)).post()
        // Keep a selection that is still in the results; otherwise take the
        // first match rather than showing a session the search excluded.
        model.selection = model.selection.filter { found[$0] != nil }
        if model.selection.isEmpty, let first = visible.first?.id { model.selection = [first] }
    }

    private var detail: some View {
        DetailColumn(onRename: rename(_:to:))
    }
}

/// What is selected: one session, several, or none. Its own view because it
/// reads the selection, and the view that builds the list must not.
private struct DetailColumn: View {
    let onRename: @MainActor (Session, String) -> Void

    @Environment(SessionsModel.self) private var model

    /// The detail pane shows a session only when exactly one is selected;
    /// with several chosen the question "which one?" has no answer.
    private var selected: Session? { model.selected }

    /// A 120 ms crossfade between sessions, on a layout that stays put: the
    /// header, the player and the pane all land at once rather than one
    /// paragraph at a time.
    var body: some View {
        @Bindable var model = model
        ZStack {
            content
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        // One page colour behind every state of the column, up under the
        // toolbar: the empty, loading and several-selected states sat on
        // the window's own grey, and the page changed hue on selection.
        .background(Studio.surface)
        // macOS 26's soft scroll edge washed the top of the page to white
        // under the toolbar: the band he saw. The page colour stays instead.
        .scrollEdgeEffectHidden(true, for: .top)
        // The page's colour behind the toolbar too: hidden, the bar showed
        // the system's pure white above the off-white page.
        .toolbarBackground(Studio.surface, for: .windowToolbar)
        .toolbarBackgroundVisibility(.visible, for: .windowToolbar)
        .animation(Motion.crossfade, value: selected?.id)
        // The title is in the content header, once. The toolbar does not
        // repeat it; the window keeps it as its accessible name and in the
        // Window menu through the navigation title.
        .navigationTitle(selected?.title ?? "Meetfacts")
        .toolbar(removing: .title)
        .toolbarTitleDisplayMode(.inline)
        // Here rather than on the session's own view, which is rebuilt for
        // every session: rebuilding the toolbar with it was half the time a
        // click in the list took.
        .toolbar { SessionToolbar(session: selected, pane: $model.pane) }
    }

    @ViewBuilder
    private var content: some View {
        if let session = selected {
            SessionDetail(
                session: session, pane: model.pane, query: model.searchTerm,
                onRename: { onRename(session, $0) }
            )
            .id(session.id)
            .transition(.opacity)
        } else if model.selection.count > 1 {
            // Not "nothing selected" — several are, and saying otherwise
            // reads as though the click failed.
            Empty(
                title: "\(model.selection.count) Sessions Selected", symbol: "rectangle.stack",
                message: "Choose one to read it, or move them all to the Trash."
            ) {
                Button("Move \(model.selection.count) Sessions to Trash…", role: .destructive) {
                    model.requestTrash(model.library.ordered.filter { model.selection.contains($0.id) })
                }
            }
        } else if model.sessions.isEmpty && !model.listed {
            // The first read, still under way: quiet, never "No Recordings".
            ProgressView()
                .controlSize(.small)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .accessibilityLabel("Reading the recordings")
        } else if model.sessions.isEmpty {
            emptyLibrary
        } else {
            Empty(
                title: "No Session Selected", symbol: "sidebar.left",
                message: "Choose a recording from the list.")
        }
    }

    /// No recordings yet. Where the app can record, the way to start is
    /// right here (⌘R, Controls › Start Recording); `meetfacts sessions`
    /// cannot, and points at the menu bar instead.
    ///
    /// Start only, never the menu's toggle: while the first press waits on
    /// the microphone prompt or a slow headset the list is still empty, and
    /// a second press must not stop the meeting as it starts. Greyed out
    /// until the start has gone one way or the other.
    @ViewBuilder
    private var emptyLibrary: some View {
        if SessionsWindowController.shared.onToggleRecording != nil {
            Empty(
                title: "No Recordings", symbol: "record.circle",
                message: "Start one here, or from the M in the menu bar."
            ) {
                Button {
                    try? RecordingIntents.press(start: true)
                } label: {
                    Text(model.paused ? "Recording Paused" : model.recording ? "Starting…" : "Start Recording")
                        .onAccentLabel()
                }
                .buttonStyle(.borderedProminent)
                .disabled(model.recording)
                .help("Start Recording (⌘R)")
            }
        } else {
            Empty(
                title: "No Recordings", symbol: "record.circle",
                message: "Start one from the M in the menu bar.")
        }
    }
}

/// The detail column's toolbar: Transcript or Summary, and what acts on the
/// session shown. Greyed out with none.
private struct SessionToolbar: ToolbarContent {
    let session: Session?
    @Binding var pane: Pane

    @Environment(SessionsModel.self) private var model
    /// The session whose transcript was just copied, for a moment.
    @State private var copied: Session.ID?

    var body: some ToolbarContent {
        ToolbarItem(placement: .principal) {
            Picker("View", selection: $pane) {
                ForEach(Pane.allCases) { pane in
                    Text(pane.rawValue).tag(pane)
                }
            }
            .pickerStyle(.segmented)
            // Segmented controls size to their content; stretched edge to
            // edge they read as a tab bar, which this is not.
            .fixedSize()
            .disabled(session == nil)
            .help("Transcript (⌘1) or Summary (⌘2)")
            .accessibilityLabel("View")
        }
        // Three things, so the bar stays calm and fits a narrow window: the
        // switch, Send as the one action, and the rest behind •••. The
        // menus carry every item with its key as well.
        ToolbarItem(placement: .primaryAction) {
            SendMenu(session: session)
        }
        ToolbarItem(placement: .primaryAction) {
            Menu {
                Button(showsCopied ? "Copied" : "Copy Transcript", action: copyTranscript)
                    .disabled(!(session.map { $0.hasTranscript && !$0.nothingSaid } ?? false))
                Button("Show in Finder") {
                    if let session { NSWorkspace.shared.activateFileViewerSelecting([session.dir]) }
                }
                .disabled(session == nil)
                Divider()
                Button("Action Items…") { model.showingActions = true }
                Button("Speakers…") { model.showingSpeakers = true }
            } label: {
                Label("More", systemImage: showsCopied ? "checkmark" : "ellipsis")
            }
            .menuIndicator(.hidden)
            .help("Copy, Finder, Action Items and Speakers")
        }
    }

    private var showsCopied: Bool { copied != nil && copied == session?.id }

    private func copyTranscript() {
        guard let session, SessionDetail.copyTranscript(of: session) else { return }
        AccessibilityNotification.Announcement("Transcript copied").post()
        copied = session.id
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
            if copied == session.id { copied = nil }
        }
    }
}

// MARK: - Sidebar

/// The library column: the lockup, search, the sessions by month, and what
/// acts on the list.
///
/// In the order the art direction gives (§4): the compact lockup first, then
/// search, then the list. `.searchable` put its field above everything in the
/// column, the lockup underneath it, so search is a native NSSearchField here
/// instead, placed where it belongs.
struct LibrarySidebar: View {
    var searching: Bool

    @Environment(SessionsModel.self) private var model

    private var visible: [Session] { model.library.visible }

    private var selectedSessions: [Session] { model.library.ordered.filter { model.selection.contains($0.id) } }

    /// The order is applied either way; it is only remembered if it saves.
    private var sort: Binding<SessionSort> {
        Binding(
            get: { model.sort },
            set: {
                model.sort = $0
                try? Config.set("session_sort", to: $0.rawValue)
            })
    }

    var body: some View {
        ScrollViewReader { proxy in
            sessionList
                // Opened from a notification: the row it selected may be
                // anywhere in a long list.
                .onChange(of: model.revealRequest) {
                    guard let id = model.revealRequest else { return }
                    model.revealRequest = nil
                    proxy.scrollTo(id, anchor: .center)
                }
        }
        .safeAreaInset(edge: .top, spacing: 0) {
            VStack(alignment: .leading, spacing: Studio.Space.s) {
                libraryHeader
                SearchField(
                    text: Binding(get: { model.query }, set: { model.query = $0 }),
                    prompt: "Search all transcripts",
                    focusRequests: model.searchFocusRequests)
                    .padding(.horizontal, Studio.Space.l)
            }
            .padding(.bottom, Studio.Space.s)
            // The list scrolls on under both bars: without a ground of their
            // own its rows showed through the lockup, the search field and
            // the footer. A ShapeStyle background also fills the safe area
            // above, under the title bar.
            .background(Studio.sidebar)
        }
        .safeAreaInset(edge: .bottom, spacing: 0) { libraryFooter.background(Studio.sidebar) }
        .overlay(alignment: .bottom) {
            if searching {
                ProgressView().controlSize(.small).padding(8)
                    .padding(.bottom, 32)
                    .accessibilityLabel("Searching")
            }
        }
    }

    /// Drawn once: the header is rebuilt on every keystroke in search.
    private static let headerIcon = AppIcon.image(points: 22)

    /// The small lockup, the icon tile and the product name, above search.
    /// The art direction is explicit that large logo artwork does not belong
    /// behind conversation text — this is the one place identity appears.
    private var libraryHeader: some View {
        HStack(spacing: 6) {
            // Drawn from BrandMark rather than looked up in a bundle, so it
            // renders whether this runs as meetfacts.app or straight out of
            // .build. The tile, not the bare mark: an M right before the name
            // reads "M Meetfacts" (Branding/brand.md). Half the cap height apart.
            Image(nsImage: Self.headerIcon)
                .accessibilityHidden(true)
            Text("Meetfacts")
                .font(.system(size: 20, weight: .semibold))
                .kerning(-0.3)
                .foregroundStyle(Studio.textPrimary)
        }
        // The sidebar's one leading edge, 16 pt: the lockup, search, the
        // month headers, the rows and the footer's first glyph.
        .padding(.horizontal, Studio.Space.l)
        .padding(.top, Studio.Space.s)
        .padding(.bottom, Studio.Space.s)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    /// What acts on the list, under the list — and where the files are.
    ///
    /// Sort lived in the toolbar on the right, three feet from the sidebar it
    /// reorders, next to controls that act on the open session. A control
    /// belongs beside the thing it changes. Settings came down with it: it is
    /// the app's own drawer, not something you do to a transcript.
    ///
    /// The line about storage is deliberately not a claim about encryption,
    /// certification, or the network.
    private var libraryFooter: some View {
        HStack(spacing: Studio.Space.s) {
            Menu {
                Picker("Sort", selection: sort) {
                    ForEach(SessionSort.allCases) { order in
                        Label(order.label, systemImage: order.symbol).tag(order)
                    }
                }
                .pickerStyle(.inline)
            } label: {
                Image(systemName: "arrow.up.arrow.down")
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
            .help("Sort the list")
            .accessibilityLabel("Sort")

            Button {
                // The pane it was left on, as ⌘, does.
                model.openSettings()
            } label: {
                Image(systemName: "gearshape")
            }
            .buttonStyle(.borderless)
            .help("Settings (⌘,)")
            .accessibilityLabel("Settings")

            attentionFilter

            Spacer(minLength: Studio.Space.s)

            Text("Stored on this Mac")
                .font(.system(size: 12))
                .foregroundStyle(Studio.textSecondary)
        }
        .foregroundStyle(Studio.textSecondary)
        // 12, not 16: a borderless control draws its glyph 4 pt inside its
        // frame, which puts the first one on the sidebar's 16 pt edge.
        .padding(.horizontal, Studio.Space.m)
        .padding(.vertical, Studio.Space.s)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    /// Needs Attention: the list down to the recordings with a mark, and
    /// how many there are — failed, waiting for the speech model, never
    /// queued, or with nothing said in them — so the library tells the
    /// truth at a glance.
    private var attentionFilter: some View {
        let count = model.library.attentionCount
        return Button {
            model.attentionOnly.toggle()
        } label: {
            HStack(spacing: 3) {
                Image(systemName: model.attentionOnly
                    ? "line.3.horizontal.decrease.circle.fill" : "line.3.horizontal.decrease.circle")
                if count > 0 {
                    Text("\(count)").font(.system(size: 11).monospacedDigit())
                }
            }
            .foregroundStyle(model.attentionOnly ? Studio.accentInk : Studio.textSecondary)
        }
        .buttonStyle(.borderless)
        .help(model.attentionOnly
            ? "Show every recording"
            : "Show only recordings that need attention (\(count))")
        .accessibilityLabel("Only recordings that need attention")
        .accessibilityValue(model.attentionOnly ? "On, \(count) shown" : "Off, \(count) need attention")
    }

    private var sessionList: some View {
        @Bindable var model = model
        let library = model.library
        return List(selection: $model.selection) {
            if !model.query.isEmpty && visible.isEmpty && !searching {
                // A ContentUnavailableView inside a List sits oddly; a plain
                // row reads as part of the list, which is what it is.
                Text(model.searchTerm.count < 2 ? "Keep typing…" : "No matches")
                    .foregroundStyle(Studio.textSecondary)
            } else if model.attentionOnly && visible.isEmpty {
                Text("Nothing needs attention")
                    .foregroundStyle(Studio.textSecondary)
            }
            ForEach(library.groups) { group in
                Section {
                    ForEach(group.sessions) { session in
                        SessionRow(
                            session: session, matches: model.hits[session.id],
                            activity: model.activity(of: session) ?? .idle,
                            mark: library.marks[session.id]
                        )
                        .tag(session.id)
                        .id(session.id)
                    }
                } header: {
                    // The one place uppercase microtext is permitted: a month
                    // label. Dates, durations and state stay readable text.
                    Text(group.title.uppercased())
                        .font(.system(size: 11, weight: .medium))
                        .tracking(0.6)
                        .foregroundStyle(Studio.textSecondary)
                        // The list sets headers 2 pt left of its rows; this
                        // puts them on the sidebar's one 16 pt edge.
                        .padding(.leading, 2)
                }
            }
        }
        // On the List rather than the row: a right-click inside a selection has
        // to act on all of it. A per-row menu silently operates on one session
        // while several look chosen, which is exactly how the wrong thing gets
        // deleted.
        .contextMenu(forSelectionType: Session.ID.self) { ids in
            let targets = model.library.ordered.filter { ids.contains($0.id) }
            if targets.count == 1, let one = targets.first {
                // Renaming happens in the title at the top of the session,
                // where the name is. This only selects it and puts the
                // cursor there — two places to type one name is one too many.
                Button("Rename…") {
                    model.selection = [one.id]
                    model.renameRequest = true
                }
                if one.hasTranscript {
                    Button("Copy Transcript") {
                        SessionDetail.copyTranscript(of: one)
                    }
                }
                Button("Show in Finder") {
                    NSWorkspace.shared.activateFileViewerSelecting([one.dir])
                }
                Divider()
            }
            // Read now, as the menu opens: the marker is a file in the
            // folder, which the menu may be the first to look at.
            let hidden = !targets.isEmpty && targets.allSatisfy { AgentAccess.isHidden($0.dir) }
            Button(hidden ? "Show to AI Agents" : "Hide from AI Agents") {
                for target in targets { try? AgentAccess.setHidden(!hidden, target.dir) }
            }
            Divider()
            Button(
                targets.count > 1 ? "Move \(targets.count) Sessions to Trash…" : "Move to Trash…",
                role: .destructive
            ) {
                model.requestTrash(targets)
            }
        }
        // The Delete key is what people reach for before they find a menu.
        .onDeleteCommand { model.requestTrash(selectedSessions) }
        .listStyle(.sidebar)
        .scrollContentBackground(.hidden)
        .background(Studio.sidebar)
    }
}

/// The system search field, for the sidebar.
///
/// AppKit's own control rather than a drawn one: the magnifier, the clear
/// button, Escape to clear and VoiceOver's "search field" all come with it.
/// `focusRequests` going up is ⌘F (Edit › Find…).
struct SearchField: NSViewRepresentable {
    @Binding var text: String
    var prompt: String
    var focusRequests: Int

    func makeNSView(context: Context) -> NSSearchField {
        let field = NSSearchField()
        field.placeholderString = prompt
        field.delegate = context.coordinator
        field.sendsSearchStringImmediately = true
        // The clear button changes the text without a text-change
        // notification, so the action is wired too.
        field.target = context.coordinator
        field.action = #selector(Coordinator.changed(_:))
        field.setAccessibilityLabel(prompt)
        return field
    }

    func updateNSView(_ field: NSSearchField, context: Context) {
        context.coordinator.text = $text
        if field.stringValue != text { field.stringValue = text }
        if context.coordinator.focusRequests != focusRequests {
            context.coordinator.focusRequests = focusRequests
            field.window?.makeFirstResponder(field)
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator(text: $text, focusRequests: focusRequests) }

    @MainActor
    final class Coordinator: NSObject, NSSearchFieldDelegate {
        var text: Binding<String>
        var focusRequests: Int

        init(text: Binding<String>, focusRequests: Int) {
            self.text = text
            self.focusRequests = focusRequests
        }

        func controlTextDidChange(_ note: Notification) {
            guard let field = note.object as? NSSearchField else { return }
            changed(field)
        }

        @objc func changed(_ field: NSSearchField) {
            if text.wrappedValue != field.stringValue { text.wrappedValue = field.stringValue }
        }
    }
}

private struct SessionRow: View {
    let session: Session
    var matches: Int?
    var activity: SessionActivity = .idle
    var mark: SessionMark?

    /// Read by the row itself, so a click redraws the rows on screen rather
    /// than the list that holds them all.
    @Environment(SessionsModel.self) private var model
    private var isSelected: Bool { model.selection.contains(session.id) }

    /// Raised when macOS draws the row as selected in the accent colour, and
    /// then the text has to follow the system's inverted ink: the Studio
    /// greys are dark text on a light page, unreadable on a blue fill.
    @Environment(\.backgroundProminence) private var prominence
    @Environment(\.colorSchemeContrast) private var contrast

    private var inverted: Bool { prominence == .increased }

    private var primary: AnyShapeStyle {
        inverted ? AnyShapeStyle(.primary) : AnyShapeStyle(Studio.textPrimary)
    }

    private var secondary: AnyShapeStyle {
        inverted ? AnyShapeStyle(.secondary) : AnyShapeStyle(Studio.textSecondary)
    }

    /// Recording keeps its own red, and a failure the error ink, each with
    /// the word beside it: a state that is only a colour is not a state.
    /// The dot is the recording red every surface shares; the word beside
    /// it is the recording ink, which reads as text.
    private var status: AnyShapeStyle {
        guard !inverted else { return secondary }
        if activity == .recording { return AnyShapeStyle(Studio.recordingInk) }
        if mark == .failed { return AnyShapeStyle(Studio.errorInk) }
        return secondary
    }

    /// The state as a shape beside its word (spec §4, §8): the recording
    /// dot, an honest spinner only while the app is working on it, an
    /// hourglass in the queue, and the mark's symbol once it is idle. All in
    /// one 12 pt slot and one symbol size, so every subtitle with a state
    /// starts at the same place.
    @ViewBuilder
    private var statusShape: some View {
        switch activity {
        case .recording where model.paused:
            statusSymbol("pause.fill")
        case .recording:
            Circle().fill(inverted ? secondary : AnyShapeStyle(Studio.recordingDot)).frame(width: 7, height: 7)
                .frame(width: Self.statusSlot, height: Self.statusSlot)
        case .transcribing, .summarizing:
            ProgressView().controlSize(.mini).scaleEffect(0.6)
                .frame(width: Self.statusSlot, height: Self.statusSlot)
                .accessibilityHidden(true)
        case .queued:
            statusSymbol("hourglass")
        case .idle:
            if let mark { statusSymbol(mark.symbol) }
        }
    }

    private static let statusSlot: CGFloat = 12

    private func statusSymbol(_ name: String) -> some View {
        Image(systemName: name)
            .font(.system(size: 10, weight: .medium))
            .foregroundStyle(status)
            .frame(width: Self.statusSlot, height: Self.statusSlot)
            .accessibilityHidden(true)
    }

    var body: some View {
        HStack(spacing: Studio.Space.s) {
            VStack(alignment: .leading, spacing: 2) {
                Text(session.listTitle)
                    .font(.system(size: 13, weight: isSelected ? .semibold : .medium))
                    .foregroundStyle(primary)
                    .lineLimit(1)
                HStack(spacing: 4) {
                    statusShape
                    Text(activity == .recording && model.paused
                        ? "Paused" : session.rowSubtitle(activity: activity, mark: mark))
                        .font(.system(size: 12))
                        .foregroundStyle(status)
                        .lineLimit(1)
                }
            }
            Spacer(minLength: 0)
            if let matches {
                Text("\(matches)")
                    .font(.system(size: 11).monospacedDigit())
                    .foregroundStyle(secondary)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    // Opaque, so the count is read against a known colour
                    // (6.2:1 light, 6.9:1 dark) rather than a translucent fill.
                    .background(inverted ? AnyShapeStyle(.quaternary) : AnyShapeStyle(Studio.raised), in: Capsule())
                    .help(matches == 1 ? "1 match in this transcript" : "\(matches) matches in this transcript")
                    // Occurrences, where the match bar counts paragraphs.
                    .accessibilityLabel(matches == 1 ? "1 occurrence" : "\(matches) occurrences")
            }
        }
        .padding(.vertical, Studio.Space.s)
        .frame(minHeight: 52)
        // Increase Contrast: a selection that is more than a fill.
        .overlay {
            if contrast == .increased && isSelected {
                RoundedRectangle(cornerRadius: Studio.Radius.inline).strokeBorder(primary, lineWidth: 2)
                    .padding(-Studio.Space.xs)
            }
        }
    }
}

// MARK: - Detail

extension ReadingLayout {
    /// The session's title over reading text of `size`: the window's own
    /// size, or a fifth larger than the text once that is bigger. At 30 pt
    /// the body outranked a 24 pt title.
    func titleSize(reading size: CGFloat) -> CGFloat { max(titleSize, (size * 1.2).rounded()) }
}

private struct SessionDetail: View {
    let session: Session
    /// A value, not a binding: the toolbar sets it. A binding here was
    /// counted as changed on every frame of a scroll, and redrew the whole
    /// session — the transcript with it — sixty times a second.
    let pane: Pane
    let query: String
    let onRename: @MainActor (String) -> Void

    @Environment(SessionsModel.self) private var model
    @Environment(\.readingLayout) private var layout
    @Environment(\.readingSize) private var readingSize
    /// nil while the title is just a title. Non-nil is the text being typed.
    @State private var titleDraft: String?
    @FocusState private var titleFocused: Bool
    /// The summary pane is built the first time it is asked for and kept
    /// after that, so switching back and forth is a crossfade between two
    /// live panes — the transcript keeps its scroll and any open edit.
    @State private var summaryOpened = false

    /// Document identity, once, in the content area. Date, duration and
    /// organizer sit beneath it as one readable metadata line — not uppercase
    /// microtext, because this is information rather than decoration.
    private var documentHeader: some View {
        VStack(alignment: .leading, spacing: Studio.Space.xs) {
            titleField
            Text(session.detailSubtitle)
                .font(.system(size: 13))
                .foregroundStyle(Studio.textSecondary)
        }
        .readingColumn()
        .padding(.top, layout.padding)
        .padding(.bottom, Studio.Space.m)
    }

    /// The title, which is also where you name the session.
    ///
    /// Editable in place rather than behind a dialog: the name belongs to the
    /// document, and this is the document's title. Emptying it is how you get
    /// the meeting name or the date back, which is why the placeholder is
    /// exactly what you would get.
    @ViewBuilder
    private var titleField: some View {
        if titleDraft != nil {
            TextField(
                session.derivedTitle,
                text: Binding(get: { titleDraft ?? "" }, set: { titleDraft = $0 })
            )
            .textFieldStyle(.plain)
            .font(.system(size: layout.titleSize(reading: readingSize), weight: .semibold))
            .foregroundStyle(Studio.textPrimary)
            .focused($titleFocused)
            .onSubmit(commitTitle)
            // Clicking away is a commit, not a discard: nobody expects a name
            // they typed to vanish because they clicked the transcript.
            .onChange(of: titleFocused) { if !titleFocused { commitTitle() } }
            .onExitCommand { titleDraft = nil }
        } else {
            Text(session.title)
                .font(.system(size: layout.titleSize(reading: readingSize), weight: .semibold))
                .foregroundStyle(Studio.textPrimary)
                .lineLimit(2)
                .onTapGesture(perform: beginRename)
                .help("Click to name this session (File › Rename…)")
                .accessibilityAddTraits(.isHeader)
                .accessibilityAction(named: "Rename") { beginRename() }
        }
    }

    private func beginRename() {
        titleDraft = session.name ?? ""
        titleFocused = true
    }

    private func commitTitle() {
        guard let draft = titleDraft else { return }
        titleDraft = nil
        guard draft.trimmingCharacters(in: .whitespacesAndNewlines) != (session.name ?? "") else {
            return
        }
        onRename(draft)
    }

    /// The timestamps' action: go there, and play.
    private func play(fromMs ms: Int) {
        model.player.seek(toMs: ms)
        if !model.player.playing { model.player.toggle() }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            documentHeader
            PlayerBar(player: model.player, dir: session.dir)
            Rule()
            panes
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(Studio.surface)
        // Keyed on the session: switching sessions must not play the last
        // one's audio. Loaded only when it is a different session, so
        // closing and reopening the window keeps the place in the recording.
        .task(id: session.id) { model.player.open(session.dir) }
        // Reopened, or the recording finished and its tracks were rewritten
        // (compressed, or still being recorded when it was first selected):
        // `open` reloads only if the files on disk are not the ones playing.
        .onChange(of: model.reloads) { model.player.open(session.dir) }
        .onChange(of: session.duration) { model.player.load(session.dir) }
        .onChange(of: pane) { if pane == .summary { summaryOpened = true } }
        // Both, because Rename on an already-selected session leaves this view
        // in place (onChange fires) while Rename on another rebuilds it
        // (onAppear fires and onChange never sees a transition).
        .onAppear {
            if pane == .summary { summaryOpened = true }
            if model.renameRequest { model.renameRequest = false; beginRename() }
        }
        .onChange(of: model.renameRequest) {
            if model.renameRequest { model.renameRequest = false; beginRename() }
        }
    }

    /// Both panes stay alive once opened, crossfading in 120 ms. The hidden
    /// one is disabled, so ⌘G and the like only reach the one you can see,
    /// and hidden from VoiceOver.
    private var panes: some View {
        ZStack {
            TranscriptPane(session: session, query: query, onSeek: play(fromMs:))
                .opacity(pane == .transcript ? 1 : 0)
                .disabled(pane != .transcript)
                .accessibilityHidden(pane != .transcript)
            if summaryOpened || pane == .summary {
                SummaryPane(session: session)
                    .opacity(pane == .summary ? 1 : 0)
                    .disabled(pane != .summary)
                    .accessibilityHidden(pane != .summary)
            }
        }
        .animation(Motion.crossfade, value: pane)
        // Without this the pane shrinks to its content, and an empty state —
        // which is small — ends up as a band across the middle with the
        // window's own background above and below it.
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    @discardableResult
    static func copyTranscript(of session: Session) -> Bool {
        guard let markdown = SessionStore.transcriptMarkdown(for: session), !markdown.isEmpty else {
            return false
        }
        let board = NSPasteboard.general
        board.clearContents()
        board.setString(markdown, forType: .string)
        return true
    }
}

// MARK: - Transcript

/// Which control inside the transcript has keyboard focus. Space plays
/// only when none does: a focused button keeps its own Space.
enum ReadingFocus: Hashable {
    case timestamp(Int)
    case edit(Int)
    case editor
    case editorButton

    /// The paragraph a timestamp or Edit button belongs to.
    var paragraph: Int? {
        switch self {
        case .timestamp(let id), .edit(let id): return id
        case .editor, .editorButton: return nil
        }
    }
}

private struct TranscriptPane: View {
    let session: Session
    var query: String = ""
    /// Play from this point. The timestamps were always the right control for
    /// it; until there was a player they had nothing to do.
    var onSeek: (Int) -> Void = { _ in }

    @Environment(SessionsModel.self) private var model
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.readingLayout) private var layout
    /// False while the Summary pane is in front: this one stays alive
    /// underneath it, and must not act on ⌘E meant for nobody.
    @Environment(\.isEnabled) private var isEnabled

    /// Read once into state, never from `body`. A transcript is hundreds of
    /// kilobytes of JSON and SwiftUI re-evaluates `body` freely — reading the
    /// file there parses it again on every scroll and resize.
    @State private var blocks: [TranscriptBlock] = []
    /// Pauses after the last paragraph, with nothing said after them.
    @State private var trailingPauses: [Transcript.Pause] = []
    /// Worked out from `blocks` when they are read, not in `body`, which
    /// runs on every frame of a fast scroll: a three-hour meeting is
    /// sixteen hundred turns to walk each time.
    @State private var speakerOrder: [String] = []
    @State private var slots: [String: Int] = [:]
    @State private var rotorLabels: [String] = []
    /// The paragraphs with a search match, by id, in reading order: found
    /// once per query and transcript. Asked for once per paragraph on
    /// screen, a ⌘G in a long transcript took eight seconds.
    @State private var matches: [Int] = []
    @State private var loaded = false
    @State private var current = 0
    @State private var noTranscript: SessionStore.NoTranscript = .waiting
    @State private var logTail: String?
    /// A transcript was written, with no words in it.
    @State private var nothingSaid = false
    /// Who the unnamed voices probably are, waiting for Approve; names
    /// given automatically, waiting for Keep or Undo (`SpeakerSuggestions`).
    @State private var suggested: [SpeakerSuggestions.Suggestion] = []
    @State private var given: [SpeakerSuggestions.Suggestion] = []
    /// Your own track's label: "me", or the name it was given.
    @State private var micLabel = "me"
    /// transcript.json as last read: a summary that named a voice rewrote it.
    @State private var transcriptStamp: Date?

    /// The paragraph being corrected — as it was when editing began, not
    /// its position, which a merge or rename renumbers — the text typed into
    /// it, and why the last save did not happen. Held here rather than in
    /// each paragraph: a LazyVStack lets go of rows scrolled far away, and an
    /// unsaved correction must not go with them.
    @State private var editing: TranscriptBlock?
    @State private var draft = ""
    @State private var editFailure: String?
    /// Where the pointer is, so ⌘E knows which paragraph is meant.
    @State private var hovered: Int?
    /// Paragraphs on screen now, for ⌘E with nothing else to go on.
    @State private var visible: Set<Int> = []
    @FocusState private var focus: ReadingFocus?
    @FocusState private var surfaceFocused: Bool
    /// The paragraph VoiceOver is sent to by Find Next and Find Previous.
    @AccessibilityFocusState private var spoken: Int?
    /// The Speakers rotor's targets: one per turn.
    @Namespace private var turns

    /// The speaker whose naming popover is open, from its chip or from a
    /// paragraph's Rename action; a rename or merge that failed, and for
    /// whom; and a merge waiting for its confirmation.
    @State private var naming: String?
    @State private var speakerFailure: SpeakerFailure?
    @State private var pendingMerge: Merge?

    struct SpeakerFailure: Equatable {
        let speaker: String
        let text: String
    }

    struct Merge: Equatable {
        let source: String
        let target: String
    }

    /// Blocks containing the search term, in reading order. Jumping between
    /// blocks rather than individual matches: a block is what is actually
    /// scrolled to and read, and two hits in one paragraph are one place to
    /// look, not two.
    private func findMatches() {
        guard query.trimmingCharacters(in: .whitespaces).count >= 2 else {
            if !matches.isEmpty { matches = [] }
            return
        }
        let pin = Array(SessionStore.searchFolded(query).utf8)
        matches = blocks.filter { SessionStore.count(folded: pin, in: Array(SessionStore.searchFolded($0.text).utf8)) > 0 }
            .map(\.id)
    }

    private var speakerMenu: SessionsModel.SpeakerMenu {
        .init(session: session.id, speakers: speakerOrder, locked: editing != nil)
    }

    var body: some View {
        Group {
            // Pauses and no words: the pause markers, and under them why
            // there is nothing else (`column`).
            if !blocks.isEmpty || !trailingPauses.isEmpty {
                ScrollViewReader { proxy in
                    reading(proxy)
                }
            } else if loaded && nothingSaid {
                // Not "Not Transcribed Yet": it was, and transcribing it
                // again would write the same empty file.
                nothingWasSaid
            } else if loaded {
                NoTranscriptView(
                    session: session, reason: noTranscript, logTail: logTail,
                    activity: model.activity(of: session))
            } else {
                Empty(title: "Loading…", symbol: "text.alignleft")
            }
        }
        .onAppear { if !loaded { load() } }
        // Transcribed, or failed, while the window was closed — or just now,
        // which the app's activity announces: a re-read of the list, and an
        // empty pane looks again rather than repeating what it said.
        .onChange(of: model.reloads) { if blocks.isEmpty || Self.stamp(session.dir) != transcriptStamp { load() } }
        .onChange(of: model.editRequests) {
            guard isEnabled else { return }
            beginEdit(paragraphToEdit)
        }
        .onChange(of: speakerMenu, initial: true) { model.speakerMenu = speakerMenu }
        .onDisappear { if model.speakerMenu?.session == session.id { model.speakerMenu = nil } }
        // Edit › Name Speaker: the chip's own popover.
        .onChange(of: model.namingRequest) {
            guard let request = model.namingRequest, request.session == session.id else { return }
            model.namingRequest = nil
            openNaming(request.speaker)
        }
        .confirmationDialog(
            mergeWording?.title ?? "",
            isPresented: Binding(get: { pendingMerge != nil }, set: { if !$0 { pendingMerge = nil } }),
            titleVisibility: .visible
        ) {
            Button(mergeWording?.button ?? "Merge") {
                if let pendingMerge { merge(pendingMerge) }
                pendingMerge = nil
            }
            Button("Cancel", role: .cancel) { pendingMerge = nil }
        } message: {
            Text(mergeWording?.message ?? "")
        }
    }

    /// The reading surface. Space plays and pauses here only when no control
    /// inside has focus, so a focused button, a field, or a correction being
    /// typed keeps its Space; elsewhere in the window, Space nothing took
    /// plays too (`SessionsWindow.keyDown`).
    private func reading(_ proxy: ScrollViewProxy) -> some View {
        ScrollView { column }
            // Turn by turn, for VoiceOver: a heading on every paragraph made
            // the headings rotor hundreds long, so the turns are a rotor of
            // their own.
            .accessibilityRotor("Speakers") {
                ForEach(blocks) { block in
                    AccessibilityRotorEntry(Text(rotorLabels[block.id]), id: block.id, in: turns)
                }
            }
            .focusable()
            // Not the system ring round the whole pane, which shouts; a
            // quiet line in the control ink, so it is still clear where
            // Space and Tab will go.
            .focusEffectDisabled()
            .focused($surfaceFocused)
            .overlay {
                RoundedRectangle(cornerRadius: Studio.Radius.inline)
                    .strokeBorder(Studio.controlBorder, lineWidth: 1)
                    .padding(2)
                    .opacity(surfaceFocused ? 1 : 0)
                    .allowsHitTesting(false)
            }
            // Once a press, not at the key-repeat rate, and plain Space only:
            // the window passes on the rest (`SessionsWindow.isPlayKey`).
            .onKeyPress(.space, phases: .down) { press in
                guard press.modifiers.subtracting(.capsLock).isEmpty,
                      focus == nil, !model.player.isEmpty else { return .ignored }
                model.player.toggle()
                return .handled
            }
            .onScrollTargetVisibilityChange(idType: Int.self, threshold: 0.3) { visible = Set($0) }
            .safeAreaInset(edge: .top, spacing: 0) { header(proxy) }
            .onChange(of: query) {
                findMatches()
                current = 0
                jump(proxy)
            }
            .onChange(of: model.findRequest) {
                guard isEnabled else { return }
                step(model.findRequest.step, proxy)
            }
            // ⌘E on a paragraph off screen: bring it to where the cursor is,
            // in one jump, as ⌘G does (`jump`).
            .onChange(of: editing?.id) {
                guard let id = editing?.id, !visible.contains(id) else { return }
                proxy.scrollTo(id, anchor: .center)
            }
    }

    /// Also split out of `body`. BlockView gained an editing branch and a
    /// correction callback, and inlined here the whole expression went past
    /// the type-checker's budget.
    private var column: some View {
        let match = currentMatch
        return LazyVStack(alignment: .leading, spacing: 20) {
            ForEach(blocks) { block in
                ForEach(block.pausesBefore, id: \.self) { PauseMarker(pause: $0) }
                BlockView(
                    block: block,
                    slot: slots[block.speaker],
                    query: query,
                    isCurrentMatch: match == block.id,
                    isEditing: isEditing(block),
                    canEdit: editing == nil,
                    draft: $draft,
                    focus: $focus,
                    failure: isEditing(block) ? editFailure : nil,
                    onEdit: { beginEdit(block.id) },
                    onCancel: cancelEdit,
                    onSave: save,
                    onSeek: { onSeek(block.startMs) },
                    onRename: { openNaming(block.speaker) },
                    onHover: { inside in
                        if inside { hovered = block.id } else if hovered == block.id { hovered = nil }
                    },
                    spoken: $spoken,
                    rotor: turns
                )
                .id(block.id)
            }
            ForEach(trailingPauses, id: \.self) { PauseMarker(pause: $0) }
            // Paused for all of it, and nothing about the microphone went
            // wrong. Recorded for longer with no words, it needs the advice.
            if blocks.isEmpty {
                if session.pausedThroughout { pausedThroughout } else { nothingWasSaid.frame(maxWidth: .infinity) }
            }
        }
        .scrollTargetLayout()
        .readingColumn()
        .padding(.vertical, layout.padding)
    }

    /// The paragraph ⌘G last went to.
    private var currentMatch: Int? {
        matches.indices.contains(current) ? matches[current] : nil
    }

    /// The paragraph ⌘E means (`SessionStore.paragraphToEdit`).
    private var paragraphToEdit: Int? {
        let player = model.player
        let started = !player.isEmpty && (player.playing || player.time > 0)
        return SessionStore.paragraphToEdit(
            in: blocks, focused: focus?.paragraph, hovered: hovered, match: currentMatch,
            playheadMs: started ? Int(player.time * 1000) : nil, visible: visible)
    }

    /// Split out of `body`: inlined, the nested conditionals inside
    /// safeAreaInset pushed the type-checker past its budget.
    @ViewBuilder
    private func header(_ proxy: ScrollViewProxy) -> some View {
        VStack(spacing: 0) {
            // Above the transcript rather than behind a tab: naming a voice is
            // something you do while reading what they said.
            SpeakerBar(
                session: session, speakers: speakerOrder, slots: slots, locked: editing != nil,
                naming: $naming, failure: speakerFailure,
                suggested: Dictionary(suggested.map { ($0.label, $0.name) }, uniquingKeysWith: { a, _ in a }),
                mic: micLabel,
                onRename: rename, onMerge: askToMerge)
            if !suggested.isEmpty || !given.isEmpty {
                SuggestionBar(
                    suggested: suggested, given: given, slots: slots, locked: editing != nil,
                    act: suggestionAction)
            }
            if !matches.isEmpty {
                matchBar(proxy)
            }
        }
    }

    private var nothingWasSaid: some View {
        Empty(
            title: "Nothing Was Said", symbol: "speaker.slash",
            message: "Meetfacts transcribed this recording and found no speech in it, so "
                + "there is nothing to read or summarize. If people were talking, test the "
                + "microphone and system audio with Sound Check in the M menu."
        ) {
            Button("Move to Trash…") { model.requestTrash([session]) }
        }
    }

    /// Under the pause markers of a recording with no words outside them.
    private var pausedThroughout: some View {
        VStack(spacing: Studio.Space.m) {
            Text("Nothing was said outside the pauses, so there is nothing to read or summarize.")
                .font(.system(size: 13))
                .foregroundStyle(Studio.textSecondary)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
            Button("Move to Trash…") { model.requestTrash([session]) }
        }
        .frame(maxWidth: .infinity)
        .padding(.top, Studio.Space.s)
    }

    private static func stamp(_ dir: URL) -> Date? {
        (try? dir.appendingPathComponent("transcript.json").resourceValues(forKeys: [.contentModificationDateKey]))?
            .contentModificationDate
    }

    private func load() {
        transcriptStamp = Self.stamp(session.dir)
        let transcript = SessionStore.transcript(in: session.dir)
        let pauses = transcript?.pauses ?? []
        blocks = SessionStore.blocks(from: transcript?.segments ?? [], pauses: pauses)
        trailingPauses = Array(pauses.dropFirst(blocks.map(\.pausesBefore.count).reduce(0, +)))
        speakerOrder = SessionStore.speakerOrder(in: blocks)
        slots = SpeakerPalette.slots(for: speakerOrder, mic: transcript?.mic)
        rotorLabels = blocks.map { "\($0.speaker), \(Format.clock($0.startMs))" }
        micLabel = transcript?.mic ?? "me"
        suggested = blocks.isEmpty ? [] : SpeakerSuggestions.suggestions(in: session.dir)
        given = SpeakerSuggestions.given(in: session.dir, labels: speakerOrder)
        findMatches()
        nothingSaid = transcript != nil && blocks.isEmpty
        if blocks.isEmpty {
            noTranscript = SessionStore.NoTranscript.reason(in: session.dir)
            logTail = SessionStore.NoTranscript.logTail(in: session.dir)
        }
        // The paragraph under an open editor is gone or reworded: there is
        // nothing left that the draft could correct.
        if editing != nil, !blocks.contains(where: isEditing) { cancelEdit() }
        loaded = true
    }

    /// The same paragraph as the one being edited: same words from the same
    /// speaker at the same place in the file. Not the id, which is only its
    /// position in this list.
    private func isEditing(_ block: TranscriptBlock) -> Bool {
        guard let editing else { return false }
        return block.segments == editing.segments && block.speaker == editing.speaker
            && block.text == editing.text
    }

    /// After a correction, or a speaker named or merged: this transcript,
    /// and this session's row, read again. Nothing else changed.
    private func reload() {
        load()
        model.reload(session.id)
    }

    /// One paragraph at a time. Another one's Edit is unavailable while a
    /// correction is open, so nothing typed is ever silently discarded.
    private func beginEdit(_ id: Int?) {
        guard editing == nil, let id, let block = blocks.first(where: { $0.id == id }) else { return }
        draft = block.text
        editFailure = nil
        editing = block
    }

    private func cancelEdit() {
        editing = nil
        editFailure = nil
        // Back to the page, so Space plays and Tab goes on without a click.
        // A turn later: in the same update that removes the editor, SwiftUI
        // moves focus off the editor afterwards and leaves it on the window.
        DispatchQueue.main.async { surfaceFocused = true }
    }

    /// Writes first, closes the editor only once the write is done. A failed
    /// write keeps the editor open with the text in it and says why, rather
    /// than showing the old wording as though the correction had been
    /// thrown away (interaction spec §5).
    private func save() {
        guard let block = editing else { return }
        let text = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        // An empty correction would silently delete the paragraph, which is
        // not what an accidental select-all-then-delete meant.
        guard !text.isEmpty, text != block.text else { return cancelEdit() }
        do {
            try SessionStore.correct(block, to: text, in: session.dir)
            cancelEdit()
            reload()
        } catch {
            let message = SessionStore.correctionFailure(error)
            editFailure = message
            AccessibilityNotification.Announcement(message).post()
        }
    }

    // MARK: Speakers

    private func openNaming(_ speaker: String) {
        guard editing == nil else { return }
        speakerFailure = nil
        naming = speaker
    }

    private func rename(_ speaker: String, to name: String, everywhere: Bool) {
        let wanted = name.trimmingCharacters(in: .whitespaces)
        guard !wanted.isEmpty else { return }
        do {
            try SpeakerNaming.rename(speaker, to: wanted, in: session.dir)
            // Your own track, named for every recording: the setting, and
            // every other transcript still under "me" or the old name.
            if everywhere {
                let previous = Config.yourName()
                try Config.set("your_name", to: wanted.lowercased() == "me" ? "" : wanted)
                let dirs = model.sessions.map(\.dir)
                Task {
                    await Task.detached(priority: .utility) {
                        YourName.apply(wanted, replacing: previous, in: dirs)
                    }.value
                    model.reload()
                }
            }
            naming = nil
            speakerFailure = nil
            reload()
        } catch {
            fail(speaker, SessionStore.speakerChangeFailure(error, speaker: speaker, merging: false))
        }
    }

    /// A merge is asked about first, in the window rather than the popover,
    /// so the popover closes before the question appears.
    private func askToMerge(_ source: String, into target: String) {
        naming = nil
        DispatchQueue.main.async { pendingMerge = Merge(source: source, target: target) }
    }

    private var mergeWording: (title: String, message: String, button: String)? {
        guard let pendingMerge else { return nil }
        return SpeakerNaming.mergeConfirmation(
            pendingMerge.source, into: pendingMerge.target,
            paragraphs: blocks.filter { $0.speaker == pendingMerge.source }.count,
            teachesVoice: SpeakerNaming.mergeTeachesVoice(
                pendingMerge.source, into: pendingMerge.target, in: session.dir))
    }

    private func suggestionAction(_ action: SuggestionBar.Action, _ found: SpeakerSuggestions.Suggestion) {
        do {
            switch action {
            case .approve: try SpeakerSuggestions.approve(found, in: session.dir)
            case .dismiss: SpeakerSuggestions.dismiss(found, in: session.dir)
            case .keep: try SpeakerSuggestions.keep(found, in: session.dir)
            case .undo: try SpeakerSuggestions.undo(found, in: session.dir)
            }
            speakerFailure = nil
            reload()
        } catch {
            fail(found.label, SessionStore.speakerChangeFailure(error, speaker: found.label, merging: false))
        }
    }

    private func merge(_ merge: Merge) {
        do {
            try SpeakerNaming.merge(merge.source, into: merge.target, in: session.dir)
            speakerFailure = nil
            reload()
        } catch {
            fail(merge.source, SessionStore.speakerChangeFailure(error, speaker: merge.source, merging: true))
        }
    }

    /// Said where it happened, and out loud: the popover opens again on the
    /// speaker with the reason in it, and the typed name stays put.
    private func fail(_ speaker: String, _ message: String) {
        speakerFailure = SpeakerFailure(speaker: speaker, text: message)
        naming = speaker
        AccessibilityNotification.Announcement(message).post()
    }

    // MARK: Search

    /// Finding the session is only half of finding the text, so this is the
    /// other half: where you are, and how to get to the next one.
    private func matchBar(_ proxy: ScrollViewProxy) -> some View {
        HStack(spacing: 10) {
            Text("\(current + 1) of \(matches.count)")
                .font(.callout.monospacedDigit())
                .foregroundStyle(Studio.textSecondary)
                // The bar counts paragraphs; the sidebar counts occurrences.
                .accessibilityLabel("Paragraph \(current + 1) of \(matches.count) with a match")
            Spacer()
            // ⌘G and ⇧⌘G are Edit › Find Next and Find Previous.
            Button { step(-1, proxy) } label: { Image(systemName: "chevron.up") }
                .help("Previous match (⇧⌘G)")
                .accessibilityLabel("Previous match")
            Button { step(1, proxy) } label: { Image(systemName: "chevron.down") }
                .help("Next match (⌘G)")
                .accessibilityLabel("Next match")
        }
        .buttonStyle(.accessoryBar)
        .readingColumn()
        .padding(.vertical, 6)
        .bandBackground()
    }

    private func step(_ delta: Int, _ proxy: ScrollViewProxy) {
        guard !matches.isEmpty else { return }
        // Wraps, like every find bar: reaching the end and stopping dead is
        // how you lose track of where you were.
        current = (current + delta + matches.count) % matches.count
        jump(proxy)
        // VoiceOver goes there too, once the scroll has brought it into
        // being: a lazy row far away does not exist until then.
        guard let target = currentMatch else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + (reduceMotion ? 0.05 : 0.4)) { spoken = target }
    }

    /// A short scroll to a paragraph already on screen. One further away is
    /// a jump: animated, every paragraph on the way was laid out to scroll
    /// past it, half a second in a long meeting, and the travel is movement
    /// nobody needs. With Reduce Motion it is always a jump.
    private func jump(_ proxy: ScrollViewProxy) {
        guard let target = currentMatch else { return }
        guard visible.contains(target) else { return proxy.scrollTo(target, anchor: .center) }
        withAnimation(Motion.scroll(reduceMotion)) {
            proxy.scrollTo(target, anchor: .center)
        }
    }
}

/// Why there is no transcript yet, and the one thing to do about it.
///
/// "No Transcript" on its own was a dead end that looked the same whether the
/// recording was next in the queue, stuck behind missing models, or had
/// failed — three situations with three different remedies. What is running
/// comes from the app (`SessionActivity`), not from guessing at files.
struct NoTranscriptView: View {
    let session: Session
    let reason: SessionStore.NoTranscript
    /// The last line of the session's log. A new one means something
    /// happened since Retry was pressed — usually that it failed again.
    var logTail: String?
    /// Nil when there is no app behind the window (`meetfacts sessions`).
    var activity: SessionActivity?

    @Environment(SessionsModel.self) private var model
    /// Retry pressed: it is back in the queue — until the app, the reason or
    /// the log says otherwise.
    @State private var retried = false
    @State private var problem: String?

    private var shown: SessionStore.NoTranscript.Shown {
        SessionStore.NoTranscript.shown(activity: activity, reason: reason, retried: retried)
    }

    private var retry: ((URL) -> Void)? { SessionsWindowController.shared.onRetryTranscription }

    /// File › Transcribe Now, Retry Transcription or Turn On Transcription.
    private var command: PaneCommand {
        .transcription(shown, canRetry: retry != nil, session: session.id)
    }

    var body: some View {
        content
            .onChange(of: reason) { retried = false }
            .onChange(of: logTail) { retried = false }
            .onChange(of: activity) { retried = false }
            .onChange(of: command, initial: true) { model.transcriptionCommand = command }
            .onDisappear {
                if model.transcriptionCommand?.session == session.id { model.transcriptionCommand = nil }
            }
            .onChange(of: model.transcriptionRequest, initial: true) {
                guard model.transcriptionRequest == session.id else { return }
                model.transcriptionRequest = nil
                guard command.enabled else { return }
                if shown == .off { turnOn() } else { requeue() }
            }
    }

    @ViewBuilder
    private var content: some View {
        switch shown {
        case .recording where model.paused:
            Empty(
                title: "Recording Paused", symbol: "pause.circle",
                message: "Nothing is being recorded until you resume, and it stays one recording. Its transcript "
                    + "starts when you stop it."
            ) {
                Button("Resume Recording") { SessionsWindowController.shared.onSetPaused?(false) }
                    .help("Resume Recording (⇧⌘P)")
            }
        case .recording where LiveTranscript.shared.shows(session.dir):
            LiveTranscriptView(live: LiveTranscript.shared)
        case .recording:
            Empty(
                title: "Recording…", symbol: "record.circle",
                message: "This session is still being recorded. Its transcript starts when you stop it.")
        case .queued:
            Empty(
                title: "Queued for Transcription", symbol: "hourglass",
                message: "Meetfacts transcribes recordings one at a time after they stop. This one "
                    + "is waiting its turn.")
        case .transcribing:
            Empty(
                title: "Transcribing…", symbol: "waveform",
                message: "This recording is being transcribed on this Mac now. The transcript "
                    + "appears here when it is done.",
                progress: true)
        case .off:
            Empty(
                title: "Not Transcribed", symbol: "text.alignleft",
                message: "Transcription is switched off, so this recording is kept as audio only."
            ) {
                Button { turnOn() } label: { Text("Turn On Transcription").onAccentLabel() }
                    .buttonStyle(.borderedProminent)
                if let problem { problemLine(problem) }
            }
        case .modelsMissing:
            Empty(
                title: "Speech Models Needed", symbol: "waveform",
                message: "The recording is kept. It is transcribed as soon as the speech models are "
                    + "installed."
            ) {
                Button { model.openSettings(on: .models) } label: { Text("Open Settings › Models").onAccentLabel() }
                    .buttonStyle(.borderedProminent)
            }
        case .failed:
            failed
        case .notQueued:
            Empty(
                title: "Not Transcribed Yet", symbol: "text.alignleft",
                message: "The recording is kept, but it is not waiting to be transcribed."
            ) {
                if retry != nil {
                    Button { requeue() } label: { Text("Transcribe Now").onAccentLabel() }
                        .buttonStyle(.borderedProminent)
                }
            }
        case .waitingForApp:
            Empty(
                title: "Waiting for the Transcript", symbol: "hourglass",
                message: "Meetfacts in the menu bar transcribes recordings after they stop. If it is "
                    + "running, this one is waiting its turn or being transcribed now."
            ) {
                Button("Check Again") { model.reload() }
            }
        }
    }

    /// What went wrong, from the line the coordinator logged
    /// (`failureReason`), rather than a pointer to the folder it is in.
    private var failedMessage: String {
        let why = SessionStore.NoTranscript.failureReason(logTail: logTail)
            .map { "It stopped with: \($0)" }
            ?? "Meetfacts noted no reason beyond that, in transcribe.log in the session’s folder."
        return retry == nil
            ? "The recording is kept, and Meetfacts tries again the next time it starts. \(why)"
            : "The recording is kept. \(why)"
    }

    private var failed: some View {
        Empty(
            title: "Transcription Failed",
            symbol: "exclamationmark.triangle",
            message: failedMessage
        ) {
            HStack {
                if retry != nil {
                    Button { requeue() } label: { Text("Retry").onAccentLabel() }
                        .buttonStyle(.borderedProminent)
                }
                Button("Show in Finder") {
                    NSWorkspace.shared.activateFileViewerSelecting([
                        session.dir.appendingPathComponent("transcribe.log")
                    ])
                }
            }
        }
    }

    private func requeue() {
        retry?(session.dir)
        retried = true
    }

    /// Transcription is a setting in the config with no switch anywhere
    /// else; this is the switch, and the recording that was skipped goes
    /// into the queue with it.
    private func turnOn() {
        do {
            try Config.setTranscription("enabled", to: true)
            problem = nil
            if retry != nil { requeue() }
            model.reload()
        } catch {
            problem = SettingSave.failed
        }
    }
}

/// Lays its children out in reading order and starts a new line when the
/// next one would not fit, so nobody in the speaker strip is pushed past the
/// edge of the window into a scroll nobody knows is there.
struct FlowLayout: Layout {
    var spacing: CGFloat = 8
    var lineSpacing: CGFloat = 8

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        arrange(subviews, width: proposal.width ?? .infinity).size
    }

    func placeSubviews(
        in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()
    ) {
        let frames = arrange(subviews, width: bounds.width).frames
        for (view, frame) in zip(subviews, frames) {
            view.place(
                at: CGPoint(x: bounds.minX + frame.minX, y: bounds.minY + frame.minY),
                proposal: ProposedViewSize(frame.size))
        }
    }

    private func arrange(_ subviews: Subviews, width: CGFloat) -> (frames: [CGRect], size: CGSize) {
        var frames: [CGRect] = []
        var x: CGFloat = 0
        var y: CGFloat = 0
        var line: CGFloat = 0
        var widest: CGFloat = 0
        for view in subviews {
            // Offered the full width, so one very long name truncates rather
            // than running off the edge on a line of its own.
            let size = view.sizeThatFits(ProposedViewSize(width: width, height: nil))
            if x > 0, x + size.width > width {
                x = 0
                y += line + lineSpacing
                line = 0
            }
            frames.append(CGRect(origin: CGPoint(x: x, y: y), size: size))
            x += size.width + spacing
            line = max(line, size.height)
            widest = max(widest, x - spacing)
        }
        return (frames, CGSize(width: widest, height: y + line))
    }
}

/// The people in this recording, above what they said.
///
/// Naming a voice belongs next to the voice. As its own tab it was a place you
/// had to remember to visit, and the sample line there was a poor substitute
/// for the conversation itself.
private struct SpeakerBar: View {
    let session: Session
    let speakers: [String]
    let slots: [String: Int]
    /// A correction is open: renaming or merging would renumber the
    /// paragraphs under it, so the chips wait until it is saved or cancelled.
    var locked = false
    @Binding var naming: String?
    var failure: TranscriptPane.SpeakerFailure?
    /// Label → the name suggested for it, shown on its chip.
    var suggested: [String: String] = [:]
    /// Your own track's label.
    var mic = "me"
    let onRename: (String, String, Bool) -> Void
    let onMerge: (String, String) -> Void

    var body: some View {
        if !speakers.isEmpty {
            FlowLayout(spacing: 8, lineSpacing: 6) {
                ForEach(speakers, id: \.self) { speaker in
                    SpeakerChip(
                        session: session, speaker: speaker, slot: slots[speaker],
                        others: speakers.filter { $0 != speaker },
                        locked: locked,
                        presented: Binding(
                            get: { naming == speaker },
                            set: { naming = $0 ? speaker : (naming == speaker ? nil : naming) }),
                        failure: failure?.speaker == speaker ? failure?.text : nil,
                        suggestion: suggested[speaker],
                        isMic: speaker.lowercased() == mic.lowercased(),
                        onRename: { onRename(speaker, $0, $1) },
                        onMerge: { onMerge(speaker, $0) })
                }
            }
            .readingColumn()
            .padding(.vertical, Studio.Space.s)
            .bandBackground()
        }
    }
}

private struct SpeakerChip: View {
    let session: Session
    let speaker: String
    let slot: Int?
    /// The other voices in this recording, so one can be folded into another.
    let others: [String]
    var locked = false
    @Binding var presented: Bool
    var failure: String?
    /// Who this voice probably is (`SpeakerSuggestions`), beside its label.
    var suggestion: String?
    /// Your own track: its name can be your name in every recording.
    var isMic = false
    /// The name, and whether it is your name everywhere.
    let onRename: (String, Bool) -> Void
    let onMerge: (String) -> Void

    @Environment(\.colorSchemeContrast) private var contrast
    @State private var typed = ""
    /// On by default: a name for yourself is the same name in every meeting.
    @State private var everywhere = true
    @FocusState private var fieldFocused: Bool

    private var named: Bool { SessionStore.isNamed(speaker) }

    var body: some View {
        Button {
            presented = true
        } label: {
            HStack(spacing: 6) {
                SpeakerAvatar(name: speaker, slot: slot, size: 20)
                // Capped, so one long name from an invite does not take a
                // row of its own and push the rest onto two more; the whole
                // name is in the help tag and the popover.
                Text(speaker)
                    .font(.system(size: 13))
                    .foregroundStyle(Studio.textPrimary)
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .frame(maxWidth: 160, alignment: .leading)
                    .fixedSize(horizontal: true, vertical: false)
                if let suggestion {
                    // Asked, not said: the name in the secondary ink with a
                    // question mark, as the voice is still its label.
                    Text("\(suggestion)?")
                        .font(.system(size: 13))
                        .foregroundStyle(Studio.textSecondary)
                        .lineLimit(1)
                        .frame(maxWidth: 120, alignment: .leading)
                        .fixedSize(horizontal: true, vertical: false)
                }
                if !named {
                    Image(systemName: "pencil")
                        .font(.caption2)
                        .foregroundStyle(Studio.textSecondary)
                }
            }
            .padding(.leading, 4)
            .padding(.trailing, 10)
            .padding(.vertical, 3)
            // With Increase Contrast an opaque fill and the control ink round
            // it: the quaternary fill turns a heavy grey there. Circular
            // ends: stroked, the continuous capsule drew a stub of outline
            // past each end.
            .background {
                if contrast == .increased {
                    Capsule(style: .circular).fill(Studio.raised).strokeBorder(Studio.controlBorder)
                } else {
                    Capsule().fill(.quaternary)
                }
            }
        }
        .buttonStyle(.plain)
        .disabled(locked)
        .help(locked ? "Save or cancel the correction first" : named ? "Rename \(speaker)" : "Name this speaker")
        .accessibilityLabel(VoiceControl.chip(speaker, named: named).label)
        .accessibilityInputLabels(VoiceControl.chip(speaker, named: named).said.map { Text($0) })
        .onChange(of: presented) {
            guard presented else { return }
            // A name that failed to save stays in the field.
            if failure == nil { typed = named ? speaker : "" }
        }
        .popover(isPresented: $presented, arrowEdge: .bottom) { popover }
    }

    private var invited: [String] { SpeakerNaming.inviteNames(session.speakerCandidates, for: speaker) }

    /// At most 280 points wide: a long name wraps to two lines and stops,
    /// rather than stretching the popover across the window.
    private var popover: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(named ? "Rename \(speaker)" : "Who is \(speaker)?")
                .font(.headline)
                .lineLimit(2)
                .fixedSize(horizontal: false, vertical: true)
            Text(isMic
                    ? "This is you: your microphone."
                    : "Also remembers the voice, so later meetings use this name automatically.")
                .font(.caption)
                .foregroundStyle(Studio.textSecondary)
                .fixedSize(horizontal: false, vertical: true)

            TextField(isMic ? "Your name" : "Name", text: $typed)
                .textFieldStyle(.roundedBorder)
                .frame(width: 240)
                .focused($fieldFocused)
                .onSubmit { onRename(typed, isMic && everywhere) }
                .onAppear { fieldFocused = true }

            if isMic {
                Toggle("Use in every recording", isOn: $everywhere)
                    .toggleStyle(.checkbox)
                    .font(.callout)
            }

            if let suggestion, !named {
                Divider()
                Text("Suggested").font(.caption).foregroundStyle(Studio.textSecondary)
                Button { onRename(suggestion, false) } label: { Text(suggestion).lineLimit(2) }
                    .buttonStyle(.link)
            }

            if !invited.isEmpty {
                Divider()
                Text("From the invite").font(.caption).foregroundStyle(Studio.textSecondary)
                ForEach(invited, id: \.self) { candidate in
                    Button { onRename(candidate, isMic && everywhere) } label: {
                        Text(candidate)
                            .lineLimit(2)
                            .multilineTextAlignment(.leading)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .buttonStyle(.link)
                }
            }

            if !others.isEmpty {
                Divider()
                // Diarization splits one person into several voices on
                // compressed call audio more often than it merges two
                // people. Until now the only remedy was re-diarizing the
                // whole session with a speaker count you had to guess.
                Text("Same person as…").font(.caption).foregroundStyle(Studio.textSecondary)
                ForEach(others, id: \.self) { other in
                    // Both names, so which way the merge goes is never a
                    // guess (interaction spec §6). It asks before it acts.
                    Button { onMerge(other) } label: {
                        // Two lines at most, cut in the middle: whatever
                        // gives, "into" and the other name stay.
                        Text("Merge “\(speaker)” into \(other)…")
                            .lineLimit(2)
                            .truncationMode(.middle)
                            .multilineTextAlignment(.leading)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .buttonStyle(.link)
                }
            }

            if let failure {
                Label(failure, systemImage: "exclamationmark.triangle")
                    .font(.caption)
                    .foregroundStyle(Studio.errorInk)
                    .fixedSize(horizontal: false, vertical: true)
            }

            HStack {
                Spacer()
                // The default button wears the accent, so its label is the
                // on-accent ink, as the prominent buttons' are.
                Button { onRename(typed, isMic && everywhere) } label: { Text("Save").onAccentLabel() }
                    .keyboardShortcut(.defaultAction)
                    .disabled(typed.trimmingCharacters(in: .whitespaces).isEmpty)
            }
        }
        .frame(maxWidth: 280, alignment: .leading)
        .padding(14)
    }
}

/// Under the speakers: who the unnamed voices probably are, each with
/// Approve and Dismiss, and the names given automatically, each with Keep
/// and Undo (`SpeakerSuggestions`). Says which signals agreed, so a name is
/// never a mystery.
struct SuggestionBar: View {
    enum Action { case approve, dismiss, keep, undo }

    let suggested: [SpeakerSuggestions.Suggestion]
    let given: [SpeakerSuggestions.Suggestion]
    let slots: [String: Int]
    var locked = false
    let act: (Action, SpeakerSuggestions.Suggestion) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            ForEach(given, id: \.label) { found in
                row(found, said: "\(found.label) is now \(found.name)", buttons: [(.keep, "Keep"), (.undo, "Undo")],
                    help: "Keep also remembers the voice, so later meetings name it too")
            }
            ForEach(suggested, id: \.label) { found in
                row(found, said: "\(found.label) might be \(found.name)",
                    buttons: [(.approve, "Approve"), (.dismiss, "Dismiss")],
                    help: "Approve names this voice and remembers it, as naming it yourself does")
            }
        }
        .readingColumn()
        .padding(.vertical, Studio.Space.s)
        .bandBackground()
    }

    private func row(
        _ found: SpeakerSuggestions.Suggestion, said: String, buttons: [(Action, String)], help: String
    ) -> some View {
        HStack(spacing: Studio.Space.s) {
            SpeakerAvatar(name: found.name, slot: slots[found.label], size: 20)
            VStack(alignment: .leading, spacing: 1) {
                Text(said)
                    .font(.system(size: 13))
                    .foregroundStyle(Studio.textPrimary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Text("From \(found.signals.words)")
                    .font(.system(size: 11))
                    .foregroundStyle(Studio.textSecondary)
            }
            Spacer(minLength: Studio.Space.s)
            ForEach(buttons, id: \.1) { action, title in
                Button(title) { act(action, found) }
                    .help(help)
            }
        }
        .buttonStyle(.accessoryBar)
        .disabled(locked)
        .accessibilityElement(children: .contain)
    }
}

/// "— paused 4 min —" where the recording was paused, between the paragraphs
/// either side of it: their timestamps run on without a gap there.
struct PauseMarker: View {
    let pause: Transcript.Pause

    @Environment(\.readingSize) private var readingSize

    var body: some View {
        Text(pause.marker)
            .font(.system(size: ReadingSize.scaled(12, at: readingSize)))
            .foregroundStyle(Studio.textSecondary)
            .frame(maxWidth: .infinity)
            .accessibilityLabel(pause.spoken)
    }
}

struct BlockView: View {
    let block: TranscriptBlock
    var slot: Int?
    var query: String = ""
    var isCurrentMatch = false
    var isEditing = false
    /// False while another paragraph is being corrected.
    var canEdit = true
    @Binding var draft: String
    var focus: FocusState<ReadingFocus?>.Binding
    var failure: String?
    var onEdit: () -> Void = {}
    var onCancel: () -> Void = {}
    var onSave: () -> Void = {}
    var onSeek: () -> Void = {}
    var onRename: () -> Void = {}
    var onHover: (Bool) -> Void = { _ in }
    /// Where Find Next sends VoiceOver, and the Speakers rotor this turn is
    /// an entry of.
    var spoken: AccessibilityFocusState<Int?>.Binding?
    var rotor: Namespace.ID?

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.readingSize) private var readingSize
    @State private var hovering = false

    private var clock: String { Format.clock(block.startMs) }

    /// The timestamps' column and the space after it, at the standard
    /// reading size: what the page's column (`readingColumn`) leaves room for.
    static let gutter: CGFloat = 44 + Studio.Space.m

    var body: some View {
        // A shared gutter so timestamps align down the page and the text
        // forms one column, rather than every turn starting at its own
        // indent. The timestamp sits on the speaker's name, baseline to
        // baseline, at every reading size.
        HStack(alignment: .speakerName, spacing: Studio.Space.m) {
            Button(action: onSeek) {
                Text(clock)
                    .font(.system(size: ReadingSize.scaled(11, at: readingSize)).monospacedDigit())
                    .foregroundStyle(Studio.textSecondary)
                    .frame(width: ReadingSize.scaled(44, at: readingSize), alignment: .trailing)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .focused(focus, equals: .timestamp(block.id))
            .help("Play from here")
            .accessibilityLabel("Play from \(clock)")

            turn
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .onHover { inside in
            hovering = inside
            onHover(inside)
        }
        .modifier(TurnAccessibility(
            id: block.id, isEditing: isEditing, speaker: block.speaker, clock: clock, text: block.text,
            canEdit: canEdit, onSeek: onSeek, onEdit: onEdit, onRename: onRename,
            spoken: spoken, rotor: rotor))
    }

    private var turn: some View {
        VStack(alignment: .leading, spacing: 6) {
            header
            if isEditing {
                editor
            } else {
                // Double-click selects a word again, as it does in any text.
                // Correcting is the Edit button, ⌘E, or the VoiceOver action.
                Text(highlightedText)
                    .readingText(readingSize)
                    .foregroundStyle(Studio.textPrimary)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 8)
        .padding(.vertical, 6)
        .background(
            // The block you were sent to: a quiet surface change and a
            // visible outline, so it is clear which of the highlighted
            // paragraphs is the one you just jumped to. With Increase
            // Contrast the surface is opaque and the outline heavier.
            RoundedRectangle(cornerRadius: Studio.Radius.inline)
                .fill(matchFill))
        .overlay(
            RoundedRectangle(cornerRadius: Studio.Radius.inline)
                .stroke(Studio.accentInk, lineWidth: contrast == .increased ? 2.5 : 1.5)
                .opacity(isCurrentMatch ? 1 : 0))
        .animation(Motion.spring(reduceMotion), value: isCurrentMatch)
    }

    private var matchFill: AnyShapeStyle {
        guard isCurrentMatch else { return AnyShapeStyle(.clear) }
        return contrast == .increased ? AnyShapeStyle(Studio.raised) : AnyShapeStyle(.quaternary)
    }

    private var highlightedText: AttributedString {
        guard query.trimmingCharacters(in: .whitespaces).count >= 2 else {
            return AttributedString(block.text)
        }
        return SessionStore.highlighted(block.text, matching: query, tint: SearchHighlight.fill)
    }

    private var header: some View {
        HStack(spacing: Studio.Space.s) {
            // Colour is never the only speaker identification: the initials
            // are in the disc and the name is always beside it.
            SpeakerAvatar(name: block.speaker, slot: slot, size: ReadingSize.scaled(22, at: readingSize))
            Text(block.speaker)
                .font(.system(size: ReadingSize.scaled(13, at: readingSize), weight: .semibold))
                .foregroundStyle(SpeakerPalette.ink(slot))
                .alignmentGuide(.speakerName) { $0[.firstTextBaseline] }
            Spacer(minLength: 0)
            if isEditing {
                Button("Cancel", action: onCancel)
                    .buttonStyle(.accessoryBar)
                    .keyboardShortcut(.cancelAction)
                    .focused(focus, equals: .editorButton)
                Button("Save", action: onSave)
                    .buttonStyle(.accessoryBar)
                    .keyboardShortcut(.return, modifiers: .command)
                    .focused(focus, equals: .editorButton)
            } else {
                // On hover, or when Tab reaches it: one quiet control per
                // paragraph, where hundreds of always-visible ones would be
                // noise.
                Button(action: onEdit) {
                    Label("Edit", systemImage: "pencil")
                        .font(.system(size: 12))
                }
                .buttonStyle(.accessoryBar)
                .focused(focus, equals: .edit(block.id))
                .disabled(!canEdit)
                .opacity(canEdit && (hovering || focus.wrappedValue == .edit(block.id)) ? 1 : 0)
                // Faded in and out rather than snapping: a fade is not
                // movement, so Reduce Motion keeps it.
                .animation(Motion.crossfade, value: hovering)
                .help("Correct this paragraph (⌘E)")
                .accessibilityLabel("Edit paragraph")
            }
        }
    }

    private var editor: some View {
        VStack(alignment: .leading, spacing: Studio.Space.xs) {
            TextEditor(text: $draft)
                .font(.system(size: readingSize))
                .focused(focus, equals: .editor)
                .accessibilityLabel(VoiceControl.correction(block.speaker, at: clock))
                .frame(minHeight: 72)
                .scrollContentBackground(.hidden)
                .padding(6)
                .background(Studio.raised, in: RoundedRectangle(cornerRadius: Studio.Radius.inline))
                .overlay(RoundedRectangle(cornerRadius: Studio.Radius.inline).stroke(Studio.controlBorder, lineWidth: 1))
                .onAppear { focus.wrappedValue = .editor }
                // Escape inside a text view asks for completions; here it
                // means "never mind".
                .onKeyPress(.escape) {
                    onCancel()
                    return .handled
                }
            if let failure {
                Label(failure, systemImage: "exclamationmark.triangle")
                    .font(.system(size: 12))
                    .foregroundStyle(Studio.errorInk)
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                Text("⌘Return saves · Esc cancels")
                    .font(.system(size: 11))
                    .foregroundStyle(Studio.textSecondary)
            }
        }
    }
}

extension VerticalAlignment {
    /// The baseline of the speaker's name over a turn, which the turn's
    /// timestamp sits on. Anything else in the row sits on its own first
    /// baseline.
    private enum SpeakerName: AlignmentID {
        static func defaultValue(in context: ViewDimensions) -> CGFloat { context[.firstTextBaseline] }
    }

    fileprivate static let speakerName = VerticalAlignment(SpeakerName.self)
}

/// A turn of the transcript, to VoiceOver: one element — who, when, and what
/// they said — with Play, Edit and Rename as its actions, and an entry in
/// the Speakers rotor. Pressing it plays from it, which is what Voice
/// Control's "click 0:18" and Switch Control do: the timestamp and Edit
/// buttons are folded into it. While it is being corrected it opens up
/// again, so the editor inside can be reached.
private struct TurnAccessibility: ViewModifier {
    let id: Int
    let isEditing: Bool
    let speaker: String
    let clock: String
    let text: String
    let canEdit: Bool
    let onSeek: () -> Void
    let onEdit: () -> Void
    let onRename: () -> Void
    var spoken: AccessibilityFocusState<Int?>.Binding?
    var rotor: Namespace.ID?

    func body(content: Content) -> some View {
        if isEditing {
            content.accessibilityElement(children: .contain)
        } else {
            let turn = content
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("\(speaker), \(clock)")
                .accessibilityValue(text)
                .accessibilityInputLabels(VoiceControl.turn(speaker, at: clock).map { Text($0) })
                .accessibilityAction(.default, onSeek)
                .accessibilityAction(named: "Play from Here", onSeek)
                .accessibilityAction(named: "Edit Paragraph") { if canEdit { onEdit() } }
                .accessibilityAction(named: "Rename \(speaker)", onRename)
            if let spoken, let rotor {
                turn.accessibilityFocused(spoken, equals: id).accessibilityRotorEntry(id: id, in: rotor)
            } else {
                turn
            }
        }
    }
}

/// The names Voice Control and VoiceOver are given where they differ from
/// the words on screen. Voice Control matches what is said against the input
/// labels, so the first is always what is printed there.
enum VoiceControl {
    /// A turn: its timestamp, or who and when ("click 0:18", "click Anna
    /// Weber 0:18").
    static func turn(_ speaker: String, at clock: String) -> [String] { [clock, "\(speaker) \(clock)"] }

    /// A speaker chip: what it does as its name, what it shows to say.
    static func chip(_ speaker: String, named: Bool) -> (label: String, said: [String]) {
        let label = named ? "Rename \(speaker)" : "Name \(speaker)"
        return (label, [speaker, label])
    }

    /// A player track: "Me" on the button, "Me track" to VoiceOver.
    static func track(_ name: String) -> (label: String, said: [String]) { ("\(name) track", [name, "\(name) track"]) }

    /// The correction editor, which has no visible label.
    static func correction(_ speaker: String, at clock: String) -> String { "Correction, \(speaker) at \(clock)" }
}

// MARK: - Summary

struct SummaryPane: View {
    let session: Session

    @Environment(SessionsModel.self) private var model
    @Environment(\.readingLayout) private var layout
    @Environment(\.readingSize) private var readingSize
    @State private var summary: MeetingSummary?
    @State private var loaded = false
    @State private var generating = false
    /// Why the last Generate or Summarize Again did not produce a summary,
    /// as a sentence. Shown in the slot the progress capsule uses, so a
    /// failure lands where the work was being reported.
    @State private var failure: String?
    /// A tick that did not save. Beside the action items, apart from the
    /// generation failure: the two have different remedies.
    @State private var saveFailure: String?
    /// Engines that were preferred to the one that ran, and why they could
    /// not. Empty when the chosen engine is the one doing the work.
    @State private var skipped: [String] = []
    /// What would run if Generate were pressed now.
    @State private var plan: String?
    /// No engine can run at all: Generate would only fail, so it is not
    /// offered; the way to an engine is.
    @State private var noEngine = false
    /// The server the engine that would run sends the transcript to, when
    /// it is not this Mac.
    @State private var elsewhere: String?
    /// Why the last summary, automatic or asked for, was not written
    /// (`SummaryFailure`), until one is.
    @State private var lastFailure: String?
    /// Held until confirmed: a re-summary replaces what is on screen, and a
    /// model reworded item loses its tick.
    @State private var regenerating = false
    @State private var stage: Summarizer.Stage = .starting
    @State private var startedAt: Date?
    /// Each speaker's colour in this session's transcript, so an action
    /// item's owner wears the colour they speak in.
    @State private var slots: [String: Int] = [:]
    /// summary.json and transcript.json as last read, by modification date.
    /// `reloads` moves on every activity change in the app, most of which
    /// touch neither file, and a long transcript is not free to parse.
    @State private var readStamps: [Date?] = []
    /// Every template, the one this session would get now, and why.
    @State private var templates: [SummaryTemplate] = []
    @State private var resolved: (template: SummaryTemplate, reason: SummaryTemplate.Reason)?
    /// A template picked from the menu over a summary, waiting on "again?".
    @State private var pendingTemplate: SummaryTemplate?
    @State private var notes = MeetingNotes()

    private static func stamps(_ dir: URL) -> [Date?] {
        ["summary.json", "transcript.json", SummaryFailure.fileName, MeetingNotes.fileName,
         "template.txt"].map {
            (try? dir.appendingPathComponent($0).resourceValues(forKeys: [.contentModificationDateKey]))?
                .contentModificationDate
        }
    }

    /// The app is writing this summary itself (automatic summaries).
    private var summarizingElsewhere: Bool {
        model.activity(of: session) == .summarizing && !generating
    }

    var body: some View {
        Group {
            if let summary, !summary.isEmpty {
                ScrollView { page(summary) }
            } else if generating || summarizingElsewhere {
                Empty(
                    title: "Summarizing…",
                    symbol: "sparkles",
                    // The live stage rather than a fixed sentence, so the
                    // first-time case says as much as the re-summary does.
                    message: (generating ? stage.label + " " : "")
                        + (elsewhere.map { "On \($0), so a long meeting can take minutes." }
                            ?? "On this Mac, so a long meeting takes minutes."),
                    progress: true)
            } else {
                let state = emptyState
                Empty(
                    title: loaded ? state.title : "Loading…",
                    symbol: state.action == .tryAgain ? "exclamationmark.triangle" : "doc.text",
                    message: loaded ? state.message : nil
                ) {
                    if loaded { emptyActions(state.action) }
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        // The old summary stays readable underneath, because it is still
        // the current one until the new one lands — and if this fails,
        // nothing was lost, which the banner says.
        .overlay(alignment: .top) {
            Group {
                if generating && summary?.isEmpty == false {
                    working
                } else if let failure, !generating, summary?.isEmpty == false {
                    // Over a summary that is still there. With none, the empty
                    // state below says it, with Try Again.
                    failureBanner(failure)
                }
            }
            // Faded, not snapped, in and out and from one to the other.
            .transition(.opacity)
            .animation(Motion.crossfade, value: generating)
            .animation(Motion.crossfade, value: failure)
        }
        .onAppear {
            guard !loaded else { return }
            reread()
            loaded = true
            takeRequest()
        }
        .onChange(of: command, initial: true) { model.summaryCommand = command }
        .onDisappear { if model.summaryCommand?.session == session.id { model.summaryCommand = nil } }
        .onChange(of: model.summaryRequest) { takeRequest() }
        // Summarized while the window was closed, or just now by the app:
        // the list is re-read either way.
        .onChange(of: session.hasSummary) { reread() }
        .onChange(of: model.reloads) { if !generating, Self.stamps(session.dir) != readStamps { reread() } }
        .confirmationDialog(
            "Summarize this meeting again?",
            isPresented: $regenerating, titleVisibility: .visible
        ) {
            Button("Summarize Again") {
                regenerating = false
                generate()
            }
            Button("Cancel", role: .cancel) { regenerating = false }
        } message: {
            Text("The transcript is untouched. Action items you have ticked stay ticked if their wording survives; anything the model rewords starts fresh.")
        }
        .confirmationDialog(
            "Summarize again as \(pendingTemplate?.name ?? "")?",
            isPresented: Binding(get: { pendingTemplate != nil }, set: { if !$0 { pendingTemplate = nil } }),
            titleVisibility: .visible
        ) {
            if let template = pendingTemplate {
                Button("Summarize Again") { use(template, remember: false) }
                // A recurring meeting gets the template chosen for it once.
                if let title = session.meeting?.title, !title.isEmpty {
                    Button("Summarize Again, and Use for Every “\(title)”") { use(template, remember: true) }
                }
                Button("Cancel", role: .cancel) { pendingTemplate = nil }
            }
        } message: {
            Text("The new summary replaces this one. The transcript and your notes are untouched.")
        }
        .task {
            // Cheap: one loopback request to oMLX, or nothing at all when it
            // is not running.
            switch await Summarizer.resolveEngine() {
            case .engine(let engine, let passedOver):
                skipped = passedOver.map(\.reason)
                elsewhere = engine is OMLXEngine ? SessionStore.summaryHost() : nil
                plan = await Summarizer.plan()
            case .none:
                noEngine = true
            }
        }
    }

    /// What File › Generate Summary says and does for this session.
    private var command: PaneCommand {
        let shown = summary?.isEmpty == false
        return .summary(
            session: session.id, hasSummary: shown, action: emptyState.action,
            canRegenerate: !noEngine, failed: failure != nil,
            busy: generating || summarizingElsewhere || !loaded)
    }

    /// The menu item chosen: what the pane's own button would do.
    private func takeRequest() {
        guard loaded, model.summaryRequest == session.id else { return }
        model.summaryRequest = nil
        guard command.enabled else { return }
        if summary?.isEmpty == false, failure == nil { regenerating = true } else { generate() }
    }

    private var emptyState: SummaryEmptyState {
        SummaryEmptyState(
            hasTranscript: session.hasTranscript, nothingSaid: session.nothingSaid,
            noEngine: noEngine, lastFailure: lastFailure, plan: plan)
    }

    @ViewBuilder
    private func emptyActions(_ action: SummaryEmptyState.Action) -> some View {
        switch action {
        case .none:
            EmptyView()
        case .openSettings:
            Button { model.openSettings(on: .summaries) } label: {
                Text("Open Settings › Summaries").onAccentLabel()
            }
            .buttonStyle(.borderedProminent)
        case .generate, .tryAgain:
            VStack(spacing: Studio.Space.m) {
                Button {
                    generate()
                } label: {
                    Label(action == .generate ? "Generate Summary" : "Try Again", systemImage: "sparkles")
                        .onAccentLabel()
                }
                .buttonStyle(.borderedProminent)
                templateLine(over: false)
                if !notes.isEmpty {
                    Text(notes.notes.count == 1 ? "Your note is read with the transcript." : "Your \(notes.notes.count) notes are read with the transcript.")
                        .font(.system(size: 12))
                        .foregroundStyle(Studio.textSecondary)
                }
            }
        }
    }

    private func reread() {
        readStamps = Self.stamps(session.dir)
        summary = SessionStore.summary(in: session.dir)
        lastFailure = SummaryFailure.load(in: session.dir)
        notes = MeetingNotes.load(in: session.dir)
        templates = SummaryTemplate.all()
        resolved = SummaryTemplate.resolve(session: session.dir)
        let transcript = SessionStore.transcript(in: session.dir)
        let blocks = SessionStore.blocks(from: transcript?.segments ?? [])
        slots = SpeakerPalette.slots(for: SessionStore.speakerOrder(in: blocks), mic: transcript?.mic)
    }

    /// What is happening, and for how long.
    ///
    /// The elapsed count is the part that matters. A stage label alone still
    /// looks stuck after ninety seconds; a number that keeps moving is the
    /// difference between waiting and pressing the button again.
    private var working: some View {
        TimelineView(.periodic(from: .now, by: 1)) { context in
            HStack(spacing: Studio.Space.s) {
                ProgressView().controlSize(.small)
                Text(stage.label)
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(Studio.textPrimary)
                if let startedAt {
                    Text(elapsed(since: startedAt, now: context.date))
                        .font(.system(size: 12).monospacedDigit())
                        .foregroundStyle(Studio.textSecondary)
                }
            }
            .padding(.horizontal, Studio.Space.m)
            .padding(.vertical, Studio.Space.s)
            // A capsule: any radius over half its height draws one.
            .floatingSurface(cornerRadius: 100)
            .overlay(Capsule().stroke(Studio.lineSubtle, lineWidth: 1))
            .padding(.top, Studio.Space.m)
        }
    }

    /// A summary that did not get written: what happened, that nothing was
    /// lost, and the way to try again — in the place the progress was.
    private func failureBanner(_ text: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: Studio.Space.s) {
            Image(systemName: "exclamationmark.triangle")
                .foregroundStyle(Studio.errorInk)
                .accessibilityHidden(true)
            Text(text)
                .font(.system(size: 13))
                .foregroundStyle(Studio.textPrimary)
                .fixedSize(horizontal: false, vertical: true)
                .textSelection(.enabled)
            Spacer(minLength: Studio.Space.s)
            // With no summary at all, Generate below is the retry.
            if !noEngine && summary?.isEmpty == false {
                Button("Retry") { generate() }
            }
            Button {
                failure = nil
            } label: {
                Image(systemName: "xmark")
            }
            .buttonStyle(.borderless)
            .help("Dismiss")
            .accessibilityLabel("Dismiss")
        }
        .padding(.horizontal, Studio.Space.m)
        .padding(.vertical, Studio.Space.s)
        .floatingSurface(cornerRadius: Studio.Radius.card)
        .overlay(
            RoundedRectangle(cornerRadius: Studio.Radius.card, style: .continuous)
                .strokeBorder(Studio.errorInk.opacity(0.6), lineWidth: 1))
        .readingColumn()
        .padding(.top, Studio.Space.m)
        .accessibilityElement(children: .contain)
    }

    private func elapsed(since start: Date, now: Date) -> String {
        let total = max(0, Int(now.timeIntervalSince(start)))
        return total < 60
            ? "\(total)s"
            : String(format: "%d:%02d", total / 60, total % 60)
    }

    /// Tick an action item off, or back on.
    ///
    /// Writes through to summary.json immediately rather than batching: this
    /// is a checkbox, and a checkbox that needs saving is a checkbox people
    /// lose work to.
    private func toggle(_ index: Int) {
        guard var current = summary, current.actionItems.indices.contains(index) else { return }
        let now = !current.actionItems[index].done
        do {
            try SessionStore.setActionItem(
                at: index, task: current.actionItems[index].task, done: now, in: session.dir)
            current.actionItems[index].done = now
            summary = current
            saveFailure = nil
        } catch {
            // Written again underneath this page, perhaps: show what is there.
            reread()
            saveFailure = ActionItems.tickFailure(error)
            AccessibilityNotification.Announcement(ActionItems.tickFailure(error)).post()
        }
    }

    /// The summary as a page rather than a form.
    ///
    /// Prose first at reading size, then the parts people act on. The pill and
    /// the closing line both say the same thing in different registers: this
    /// was written by a model on this Mac, and the transcript is the record.
    private func page(_ summary: MeetingSummary) -> some View {
        VStack(alignment: .leading, spacing: Studio.Space.xl) {
            VStack(alignment: .leading, spacing: Studio.Space.s) {
                pill(summary)
                // Read only part of the meeting: said under the pill, as a
                // fact about this summary rather than a warning.
                if let coverage = summary.coverage {
                    Label(SessionStore.coverageText(coverage), systemImage: "clock")
                        .font(.system(size: 12))
                        .foregroundStyle(Studio.textSecondary)
                }
                // The pill names what actually ran. When that is not what was
                // asked for, the reason belongs directly under it — otherwise
                // the only symptom is a model you chose never appearing.
                ForEach(skipped, id: \.self) { reason in
                    Label(reason, systemImage: "arrow.turn.down.right")
                        .font(.system(size: 12))
                        .foregroundStyle(Studio.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                templateLine(over: true)
            }

            if !summary.overview.isEmpty {
                VStack(alignment: .leading, spacing: Studio.Space.s) {
                    heading("Overview")
                    Text(summary.overview)
                        .readingText(readingSize)
                        .foregroundStyle(Studio.textPrimary)
                        .textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }

            // A rule between sections, as on a composed page: the headings
            // carry the structure, the rules only pace it. The sections and
            // their order are the template's.
            ForEach(Array(summary.parts.enumerated()), id: \.offset) { _, part in
                Rule()
                switch part {
                case .list(let title, let items): list(title, items)
                case .paragraph(let title, let text): paragraph(title, text)
                case .actions(let title): actions(summary.actionItems, title: title)
                }
            }
            if !summary.answers.isEmpty {
                Rule()
                answers(summary.answers)
            }
            if !notes.isEmpty {
                Rule()
                yourNotes
            }

            Rule()
            HStack(alignment: .firstTextBaseline, spacing: Studio.Space.m) {
                Text("Summaries can be wrong. The transcript is the record — check anything that matters against it.")
                    .font(.system(size: 12))
                    .foregroundStyle(Studio.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
                if !noEngine {
                    Button("Summarize Again") { regenerating = true }
                        .buttonStyle(.accessoryBar)
                        .disabled(generating || summarizingElsewhere)
                }
            }
        }
        .readingColumn()
        .padding(.vertical, layout.padding)
    }

    /// Which model wrote this, and where it ran. Both matter, and the second
    /// one is the whole product — so it is on the page, not in a footnote.
    private func pill(_ summary: MeetingSummary) -> some View {
        HStack(spacing: 5) {
            Image(systemName: "sparkles").font(.system(size: 10))
                .accessibilityHidden(true)
            Text(SessionStore.provenance(engine: summary.engine, ranOn: summary.ranOn))
                .font(.system(size: 11, weight: .medium))
        }
        .foregroundStyle(Studio.accentInk)
        .padding(.horizontal, 9)
        .padding(.vertical, 4)
        .background(Studio.accentInk.opacity(0.12), in: Capsule())
    }

    /// 17 pt semibold in the primary ink — two points over the reading
    /// size, whatever it is: the summary is a document, and its sections are
    /// headings, not form labels.
    private func heading(_ title: String) -> some View {
        Text(title)
            .font(.system(size: readingSize + 2, weight: .semibold))
            .foregroundStyle(Studio.textPrimary)
            .accessibilityAddTraits(.isHeader)
    }

    @ViewBuilder
    private func list(_ title: String, _ items: [String]) -> some View {
        if !items.isEmpty {
            VStack(alignment: .leading, spacing: Studio.Space.s) {
                heading(title)
                ForEach(Array(items.enumerated()), id: \.offset) { _, item in
                    HStack(alignment: .firstTextBaseline, spacing: Studio.Space.s) {
                        Text("•").foregroundStyle(Studio.accentInk)
                            .accessibilityHidden(true)
                        Text(item)
                            .readingText(readingSize)
                            .foregroundStyle(Studio.textPrimary)
                            .textSelection(.enabled)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func paragraph(_ title: String, _ text: String) -> some View {
        VStack(alignment: .leading, spacing: Studio.Space.s) {
            heading(title)
            Text(text)
                .readingText(readingSize)
                .foregroundStyle(Studio.textPrimary)
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    /// The "?" notes, each with the meeting's answer — or plainly not, which
    /// is the useful half: it is the question still to ask.
    private func answers(_ answers: [MeetingSummary.Answer]) -> some View {
        VStack(alignment: .leading, spacing: Studio.Space.m) {
            heading("Your Questions")
            ForEach(Array(answers.enumerated()), id: \.offset) { _, entry in
                VStack(alignment: .leading, spacing: 3) {
                    Label(entry.question, systemImage: "questionmark.circle")
                        .font(.system(size: readingSize, weight: .medium))
                        .foregroundStyle(Studio.textPrimary)
                        .textSelection(.enabled)
                    Text(entry.answer ?? "Not answered in the meeting.")
                        .readingText(readingSize)
                        .foregroundStyle(entry.answer == nil ? Studio.textSecondary : Studio.textPrimary)
                        .italic(entry.answer == nil)
                        .textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.leading, 22)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    /// What the person typed, as typed, with when: the summary above is the
    /// model's reading of them, and this is the record of what they said.
    private var yourNotes: some View {
        VStack(alignment: .leading, spacing: Studio.Space.s) {
            HStack(alignment: .firstTextBaseline) {
                heading("Your Notes")
                Spacer(minLength: 0)
                Button("Edit Notes…") {
                    NotesPanel.shared.show(session: session.dir, title: session.title, elapsed: nil)
                }
                .buttonStyle(.accessoryBar)
            }
            ForEach(notes.notes) { note in
                HStack(alignment: .firstTextBaseline, spacing: Studio.Space.s) {
                    Text(note.at.map(MeetingNotes.stamp) ?? "after")
                        .font(.system(size: 12).monospacedDigit())
                        .foregroundStyle(Studio.textSecondary)
                        .frame(width: 48, alignment: .trailing)
                    NotesView.markView(note.parsed.mark)
                    Text(note.parsed.body)
                        .readingText(readingSize)
                        .foregroundStyle(Studio.textPrimary)
                        .textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    /// The template, as a menu, and why it is the one. Over a summary,
    /// picking another asks before writing it again; before one, it is only
    /// the choice the summary will be written with. Free, like the summary
    /// asked for by hand: only summaries written on their own are Pro.
    @ViewBuilder
    private func templateLine(over: Bool) -> some View {
        if let resolved {
            let current = over ? (summary?.template.flatMap { id in templates.first { $0.id == id } } ?? resolved.template) : resolved.template
            HStack(spacing: Studio.Space.s) {
                Menu {
                    ForEach(templates) { template in
                        Button {
                            pick(template)
                        } label: {
                            if template.id == current.id { Image(systemName: "checkmark") }
                            Text(template.name)
                        }
                    }
                    Divider()
                    Button("Edit Templates…") { model.openSettings(on: .templates) }
                } label: {
                    Label("Template: \(over ? (summary?.templateName ?? current.name) : current.name)", systemImage: "doc.text.below.ecg")
                        .font(.system(size: 12))
                }
                .menuStyle(.borderlessButton)
                .fixedSize()
                .disabled(generating || summarizingElsewhere)
                .help("The sections this summary is written in. Choose another to write it again in that shape.")
                if let why = resolved.reason.sentence, current.id == resolved.template.id {
                    Text(why)
                        .font(.system(size: 12))
                        .foregroundStyle(Studio.textSecondary)
                        .lineLimit(1)
                }
            }
        }
    }

    private func pick(_ template: SummaryTemplate) {
        if summary?.isEmpty == false {
            pendingTemplate = template
        } else {
            try? SummaryTemplate.setChoice(template.id, in: session.dir)
            resolved = SummaryTemplate.resolve(session: session.dir)
        }
    }

    private func use(_ template: SummaryTemplate, remember: Bool) {
        pendingTemplate = nil
        try? SummaryTemplate.setChoice(template.id, in: session.dir)
        if remember, let title = session.meeting?.title { try? Config.rememberTemplate(template.id, forTitle: title) }
        resolved = SummaryTemplate.resolve(session: session.dir)
        generate()
    }

    @ViewBuilder
    private func actions(_ items: [MeetingSummary.ActionItem], title: String = "Action Items") -> some View {
        if !items.isEmpty {
            VStack(alignment: .leading, spacing: Studio.Space.s) {
                heading(title)
                ForEach(Array(items.enumerated()), id: \.offset) { index, item in
                    ActionRow(item: item, slots: slots) { toggle(index) }
                }
                if let saveFailure { problemLine(saveFailure) }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    /// Runs the same path `meetfacts summarize` runs, which also writes summary.md
    /// and summary.json — so a summary made here is the same artefact on disk,
    /// not a UI-only copy.
    private func generate() {
        generating = true
        failure = nil
        stage = .starting
        startedAt = Date()
        Task {
            do {
                summary = try await Summarizer.summarize(session: session.dir) { next in
                    Task { @MainActor in stage = next }
                }
                lastFailure = nil
                // The failure is said out loud; so is the success, which
                // otherwise lands silently in a pane VoiceOver is not on.
                AccessibilityNotification.Announcement("Summary written").post()
            } catch {
                let said = SessionStore.summaryFailure(error)
                failure = said
                // Shown by the empty state when there is no summary to keep.
                lastFailure = said
                AccessibilityNotification.Announcement(said).post()
            }
            generating = false
            startedAt = nil
        }
    }
}

/// A command one of a session's panes offers the menu bar: what the item
/// says, and whether it can run now. Kept with the session it is for, so a
/// pane on its way out cannot speak for the one replacing it.
struct PaneCommand: Equatable {
    let session: Session.ID
    let title: String
    let enabled: Bool

    func `for`(_ shown: Session) -> PaneCommand? { session == shown.id ? self : nil }

    /// File › Transcribe Now, from what the empty transcript pane says.
    static func transcription(
        _ shown: SessionStore.NoTranscript.Shown, canRetry: Bool, session: Session.ID
    ) -> PaneCommand {
        switch shown {
        case .off: return PaneCommand(session: session, title: "Turn On Transcription", enabled: true)
        case .failed: return PaneCommand(session: session, title: "Retry Transcription", enabled: canRetry)
        case .notQueued: return PaneCommand(session: session, title: "Transcribe Now", enabled: canRetry)
        default: return PaneCommand(session: session, title: "Transcribe Now", enabled: false)
        }
    }

    /// File › Generate Summary, from the Summary pane: Summarize Again… over
    /// a summary (it asks first), Try Summary Again after a failure,
    /// Generate Summary before there is one. Greyed out while one is being
    /// written, and wherever the pane offers no button.
    static func summary(
        session: Session.ID, hasSummary: Bool, action: SummaryEmptyState.Action, canRegenerate: Bool,
        failed: Bool, busy: Bool
    ) -> PaneCommand {
        let title: String
        let enabled: Bool
        if hasSummary {
            title = failed ? "Try Summary Again" : "Summarize Again…"
            enabled = canRegenerate
        } else {
            title = action == .tryAgain ? "Try Summary Again" : "Generate Summary"
            enabled = action == .generate || action == .tryAgain
        }
        return PaneCommand(session: session, title: title, enabled: enabled && !busy)
    }

    /// Before the Summary pane has been opened, from the files: chosen, it
    /// opens the pane, which then does what the pane would.
    static func summary(of session: Session) -> PaneCommand {
        let possible = session.hasTranscript && !session.nothingSaid
        return PaneCommand(
            session: session.id, title: session.hasSummary ? "Summarize Again…" : "Generate Summary",
            enabled: possible)
    }
}

/// What the Summary pane says when there is no summary to show, and the one
/// thing it offers. Worked out apart from the view so every case can be
/// checked.
struct SummaryEmptyState: Equatable {
    enum Action: Equatable { case none, openSettings, generate, tryAgain }

    let title: String
    let message: String
    let action: Action

    init(
        hasTranscript: Bool, nothingSaid: Bool, noEngine: Bool,
        lastFailure: String?, plan: String?
    ) {
        let (title, message, action): (String, String, Action) =
            if !hasTranscript {
                ("No Summary", "There is no transcript to summarize yet.", .none)
            } else if nothingSaid {
                // A transcript with no words: Generate would write an empty page.
                ("No Summary", "Nothing was said in this recording, so there is nothing to summarize.", .none)
            } else if let lastFailure {
                // The last attempt's reason, not a promise that a model "will
                // write it": an automatic summary that failed is not coming
                // on its own.
                ("Summary Not Written", lastFailure, noEngine ? .openSettings : .tryAgain)
            } else if noEngine {
                (
                    "No Summary",
                    "There is no summary model to write one. Turn on Apple Intelligence in System "
                        + "Settings, or choose a model in Settings › Summaries.", .openSettings)
            } else {
                // Which engine, and what it is standing in for, in the
                // description — a paragraph placed among the actions is laid
                // out beside the button rather than above it.
                ("No Summary", plan ?? "Checking which model would write it…", .generate)
            }
        self.title = title
        self.message = message
        self.action = action
    }
}

// MARK: - Action items

/// One action item with its checkbox.
///
/// Shared by the summary page and the cross-session list so a tick looks and
/// behaves the same in both — two drawings of one control is how they drift.
struct ActionRow: View {
    let item: MeetingSummary.ActionItem
    /// The session's speaker colours, so the owner is the same colour here
    /// as in the transcript.
    var slots: [String: Int] = [:]
    /// Where the cross-session list sends focus after a tick.
    var focus: Focus?
    let onToggle: () -> Void

    struct Focus {
        let id: String
        let spoken: AccessibilityFocusState<String?>.Binding
        let keyboard: FocusState<String?>.Binding
    }

    @Environment(\.readingSize) private var readingSize

    /// The checkbox's column, and the space after it: where the task text
    /// starts, so a line under it can start there too.
    static let checkboxWidth: CGFloat = 16
    static let textInset = checkboxWidth + Studio.Space.s

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: Studio.Space.s) {
            // A real checkbox, named after its task: VoiceOver reads "Send
            // the deck, checkbox, checked" rather than "button". The label is
            // hidden only visually, so the task text beside it stays
            // selectable rather than becoming the checkbox's click target.
            checkbox
                .frame(width: Self.checkboxWidth, alignment: .leading)

            Text(item.task)
                .readingText(readingSize)
                .strikethrough(item.done)
                .foregroundStyle(item.done ? Studio.textSecondary : Studio.textPrimary)
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
                // The owners in one column at the end, not wherever the
                // task's last word happened to stop.
                .frame(maxWidth: .infinity, alignment: .leading)

            // The owner as the person, not as a tag: an action item with a
            // name on it is the only kind that moves.
            if let owner = item.owner, !owner.isEmpty {
                let slot = SpeakerPalette.slot(forOwner: owner, in: slots)
                SpeakerAvatar(name: owner, slot: slot, size: 18)
                Text(owner)
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(SpeakerPalette.ink(slot))
                    .accessibilityLabel("Owner: \(owner)")
            }
        }
    }

    @ViewBuilder
    private var checkbox: some View {
        let toggle = Toggle(item.task, isOn: Binding(get: { item.done }, set: { _ in onToggle() }))
            .toggleStyle(.checkbox)
            .labelsHidden()
            .help(item.done ? "Mark as still open" : "Mark as done")
        if let focus {
            toggle.accessibilityFocused(focus.spoken, equals: focus.id).focused(focus.keyboard, equals: focus.id)
        } else {
            toggle
        }
    }
}

/// Everything still open, across every recording.
///
/// A meeting's decisions are only worth writing down if they can be found
/// again afterwards, and they are spread across one summary per session. This
/// is the one place that reads like a list of things to do — ticking an item
/// writes through to the session it came from, and it leaves this list.
struct ActionItems: View {
    let sessions: [Session]
    /// Open the recording an item came out of, so the line can be read in
    /// the context that produced it.
    let onOpen: (Session.ID) -> Void

    /// Why a tick did not save. Either way the list is read again.
    static func tickFailure(_ error: Error) -> String {
        error is SessionStore.ActionItemChanged
            ? "That summary was written again after this list was read, so nothing was ticked. "
                + "The list now matches the new summary."
            : "That tick could not be saved, and the item is as it was. "
                + "Check that the recording’s folder is still there, then try again."
    }

    @Environment(\.dismiss) private var dismiss
    @Environment(SessionsModel.self) private var model
    @State private var items: [SessionStore.TrackedAction] = []
    /// Every summary is read for this, off the main thread: at a thousand
    /// recordings that is over half a second, and the sheet opens at once.
    @State private var loading = true
    @State private var showingDone = false
    @State private var failure: String?
    /// Moves with every read started: a read that finishes after a later
    /// one began, or after a tick, is out of date and gives way.
    @State private var generation = 0
    /// Speaker colours per session, read as a row with an owner first shows.
    @State private var slots: [Session.ID: [String: Int]] = [:]
    /// The checkbox VoiceOver and the keyboard go to after a tick takes
    /// the one they were on out of the list.
    @AccessibilityFocusState private var spoken: String?
    @FocusState private var focused: String?

    /// "Done: Send the deck, 3 open", as the tick is said.
    nonisolated static func tickAnnouncement(task: String, done: Bool, open: Int) -> String {
        (done ? "Done: " : "Open again: ") + task + ", \(open) open"
    }

    /// The row to focus once `ticked` has been ticked: itself while it is
    /// still listed, else the next one that is, else the one before.
    nonisolated static func focusAfterTick(_ ticked: String, was: [String], now: [String]) -> String? {
        if now.contains(ticked) { return ticked }
        guard let index = was.firstIndex(of: ticked) else { return now.first }
        return was[(index + 1)...].first(where: now.contains) ?? was[..<index].last(where: now.contains)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
            Rule()
            content
            Rule()
            footer
        }
        .frame(width: 560, height: 520)
        .background(Studio.surface)
        .task(id: showingDone) { await load() }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: Studio.Space.xs) {
            Text("Action Items")
                .font(.system(size: 20, weight: .semibold))
                .foregroundStyle(Studio.textPrimary)
                .accessibilityAddTraits(.isHeader)
            Text("Everything still open, across every recording.")
                .font(.system(size: 13))
                .foregroundStyle(Studio.textSecondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(Studio.Space.l)
    }

    @ViewBuilder
    private var content: some View {
        if items.isEmpty && loading {
            // Quiet: most libraries read in well under a second.
            ProgressView()
                .controlSize(.small)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .accessibilityLabel("Reading the summaries")
        } else if items.isEmpty {
            emptyState.frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            ScrollView {
                // Lazy: a thousand recordings leave a couple of thousand
                // open items, and laying every one out before the first
                // could be seen took seconds.
                LazyVStack(alignment: .leading, spacing: 0) {
                    ForEach(items) { tracked in
                        row(tracked)
                        if tracked.id != items.last?.id { Rule() }
                    }
                }
            }
        }
    }

    /// Nothing to list. With no summaries at all that is not "everything is
    /// done" — there was never anything to do — and on the free tier there
    /// cannot be any, so it says what action items come from.
    @ViewBuilder
    private var emptyState: some View {
        if !sessions.contains(where: \.hasSummary) {
            Empty(
                title: "No Summaries Yet", symbol: "checklist",
                message: "Action items come from meeting summaries. Summarize a recording and what "
                    + "people agreed to do collects here."
            ) {
                EmptyView()
            }
        } else {
            Empty(
                title: showingDone ? "Nothing Yet" : "Nothing Open",
                symbol: "checkmark.circle",
                message: showingDone
                    ? "Your summaries have not turned up any action items."
                    : "Everything from your summaries is ticked off.")
        }
    }

    private func row(_ tracked: SessionStore.TrackedAction) -> some View {
        VStack(alignment: .leading, spacing: Studio.Space.xs) {
            ActionRow(
                item: tracked.item, slots: slots[tracked.session.id] ?? [:],
                focus: ActionRow.Focus(id: tracked.id, spoken: $spoken, keyboard: $focused)
            ) { toggle(tracked) }
                .task(id: tracked.session.id) { await colour(tracked) }
            // Which meeting said so. A task with no provenance is a task
            // nobody can check, so this is a link rather than a caption.
            Button {
                onOpen(tracked.session.id)
            } label: {
                Text(tracked.session.title + subtitle(tracked.session))
                    .font(.system(size: 12))
                    .foregroundStyle(Studio.accentInk)
            }
            .buttonStyle(.plain)
            .padding(.leading, ActionRow.textInset)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, Studio.Space.l)
        .padding(.vertical, Studio.Space.m)
    }

    private func subtitle(_ session: Session) -> String {
        guard let date = session.date else { return "" }
        return " · " + date.formatted(date: .abbreviated, time: .omitted)
    }

    private var footer: some View {
        HStack {
            Toggle("Show completed", isOn: $showingDone)
                .toggleStyle(.checkbox)
                .font(.system(size: 12))
            if let failure {
                Text(failure)
                    .font(.system(size: 12))
                    .foregroundStyle(Studio.errorInk)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: Studio.Space.m)
            Button("Done") { dismiss() }
                .keyboardShortcut(.cancelAction)
        }
        .padding(Studio.Space.l)
    }

    /// Every summary's items, read off the main thread. Summaries only: a
    /// transcript read per listed session for its colours took 1.7 s at
    /// 5,000 recordings (`colour`).
    private func load() async {
        generation += 1
        let mine = generation
        loading = true
        let sessions = sessions
        let done = showingDone
        let read = await Task.detached(priority: .userInitiated) {
            SessionStore.actionItems(in: sessions, includingDone: done)
        }.value
        guard !Task.isCancelled, mine == generation else { return }
        items = read
        loading = false
    }

    /// The speaker colours of the session a row came from, read when a row
    /// with an owner shows — the only thing they colour — once per session.
    private func colour(_ tracked: SessionStore.TrackedAction) async {
        let id = tracked.session.id, dir = tracked.session.dir
        guard tracked.item.owner?.isEmpty == false, slots[id] == nil else { return }
        slots[id] = [:]
        slots[id] = await Task.detached(priority: .userInitiated) { Self.slots(in: dir) }.value
    }

    /// Each speaker's colour in the session's transcript (`SpeakerPalette.slots`).
    nonisolated static func slots(in dir: URL) -> [String: Int] {
        let transcript = SessionStore.transcript(in: dir)
        let blocks = SessionStore.blocks(from: transcript?.segments ?? [])
        return SpeakerPalette.slots(for: SessionStore.speakerOrder(in: blocks), mic: transcript?.mic)
    }

    private func toggle(_ tracked: SessionStore.TrackedAction) {
        let was = items.map(\.id)
        do {
            try SessionStore.setActionItem(
                at: tracked.index, task: tracked.item.task, done: !tracked.item.done, in: tracked.session.dir)
            failure = nil
            // The session's Summary pane stays alive behind this sheet and
            // reads summary.json again only when `reloads` moves.
            model.reload(tracked.session.id)
            // A read still running (Show completed) began before this tick
            // and would put the item back as it was: read again instead.
            if loading { Task { await load() } }
            // The list as it now is on disk, without reading every summary
            // again: the tick leaves it, or with completed items shown,
            // changes in place.
            if let index = items.firstIndex(where: { $0.id == tracked.id }) {
                if showingDone {
                    var item = tracked.item
                    item.done.toggle()
                    items[index] = .init(session: tracked.session, index: tracked.index, item: item)
                } else {
                    items.remove(at: index)
                }
            }
            AccessibilityNotification.Announcement(Self.tickAnnouncement(
                task: tracked.item.task, done: !tracked.item.done,
                open: items.filter { !$0.item.done }.count)).post()
            // A turn later, once the row it was on has gone.
            let next = Self.focusAfterTick(tracked.id, was: was, now: items.map(\.id))
            DispatchQueue.main.async {
                spoken = next
                focused = next
            }
        } catch {
            failure = Self.tickFailure(error)
            AccessibilityNotification.Announcement(Self.tickFailure(error)).post()
            Task { await load() }
        }
    }
}

// MARK: - Speakers

/// Every voice meetfacts has been taught, in one place.
///
/// The registry is what makes "them 2" come back as a name in the next
/// meeting, and until now the only way to see inside it was to open a JSON
/// file. Renaming and forgetting are the two adjustments that matter; both
/// only affect what future recordings are labelled.
///
/// Replaces the per-session speakers pane, which the bar above the transcript
/// had already made redundant — naming a voice belongs next to the voice.
struct SpeakerManager: View {
    /// So the sessions list can pick up names that changed underneath it.
    let onChanged: () -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var names: [String] = []
    /// The names only an older copy of the voices holds
    /// (`SpeakerRegistry.olderOnly`): listed so they can be forgotten.
    @State private var older: Set<String> = []
    /// The search field's text: a registry of hundreds of voices is a long
    /// scroll for the one to rename.
    @State private var query = ""
    @State private var renaming: String?
    @State private var typed = ""
    @State private var forgetting: String?
    @State private var failure: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
            Rule()
            content
            Rule()
            footer
        }
        .frame(width: 460, height: 460)
        .background(Studio.surface)
        .onAppear(perform: load)
        .confirmationDialog(
            forgetting.map { "Forget \($0)’s voice?" } ?? "",
            isPresented: Binding(
                get: { forgetting != nil }, set: { if !$0 { forgetting = nil } }),
            titleVisibility: .visible
        ) {
            Button("Forget", role: .destructive) {
                if let name = forgetting { forget(name) }
                forgetting = nil
            }
            Button("Cancel", role: .cancel) { forgetting = nil }
        } message: {
            Text("Transcripts keep the name. Future recordings go back to “them”.")
        }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: Studio.Space.xs) {
            Text("Speakers")
                .font(.system(size: 20, weight: .semibold))
                .foregroundStyle(Studio.textPrimary)
                .accessibilityAddTraits(.isHeader)
            Text("Voices Meetfacts recognises, so it can label them without being asked again.")
                .font(.system(size: 13))
                .foregroundStyle(Studio.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
            if !names.isEmpty {
                SearchField(text: $query, prompt: "Search voices", focusRequests: 0)
                    .padding(.top, Studio.Space.s)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(Studio.Space.l)
    }

    /// The names whose letters include `query`, ignoring case and accents. Pure.
    nonisolated static func matching(_ names: [String], _ query: String) -> [String] {
        let wanted = query.trimmingCharacters(in: .whitespaces)
        return wanted.isEmpty ? names : names.filter { $0.localizedStandardContains(wanted) }
    }

    @ViewBuilder
    private var content: some View {
        let shown = Self.matching(names, query)
        if names.isEmpty {
            Empty(
                title: "No Voices Yet",
                symbol: "person.2",
                message: "Name a speaker above a transcript and the voice is remembered here.")
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if shown.isEmpty {
            Empty(title: "No Matches", symbol: "magnifyingglass", message: "No voice’s name contains “\(query)”.")
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            ScrollView {
                VStack(spacing: 0) {
                    ForEach(shown, id: \.self) { name in
                        row(name)
                        if name != shown.last { Rule() }
                    }
                }
            }
        }
    }

    @ViewBuilder
    private func row(_ name: String) -> some View {
        HStack(spacing: Studio.Space.m) {
            SpeakerAvatar(name: name, size: 30)
            if renaming == name {
                TextField("Name", text: $typed)
                    .textFieldStyle(.roundedBorder)
                    .onSubmit { commitRename(from: name) }
                Button("Save") { commitRename(from: name) }
                    .keyboardShortcut(.defaultAction)
                    .disabled(typed.trimmingCharacters(in: .whitespaces).isEmpty)
                Button("Cancel") { renaming = nil }
            } else {
                VStack(alignment: .leading, spacing: 2) {
                    Text(name)
                        .font(.system(size: 14))
                        .foregroundStyle(Studio.textPrimary)
                    if older.contains(name) {
                        Text("Older copy")
                            .font(.system(size: 12))
                            .foregroundStyle(Studio.textSecondary)
                    }
                }
                Spacer(minLength: 0)
                if !older.contains(name) {
                    Button("Rename") {
                        typed = name
                        renaming = name
                    }
                }
                Button("Forget", role: .destructive) { forgetting = name }
            }
        }
        .buttonStyle(.accessoryBar)
        .padding(.horizontal, Studio.Space.l)
        .padding(.vertical, Studio.Space.m)
    }

    private var footer: some View {
        HStack {
            Group {
                if let failure {
                    Label(failure, systemImage: "exclamationmark.triangle")
                        .foregroundStyle(Studio.errorInk)
                } else {
                    // Naming what a rename does and does not touch, because
                    // the obvious guess — that it rewrites old transcripts —
                    // is wrong and would be alarming to discover later.
                    Text("Changes apply to future recordings. Transcripts keep the names they have.")
                        .foregroundStyle(Studio.textSecondary)
                }
            }
            .font(.system(size: 12))
            .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: Studio.Space.m)
            Button("Done") { dismiss() }
                .keyboardShortcut(.cancelAction)
        }
        .padding(Studio.Space.l)
    }

    private func load() {
        let registry = SpeakerRegistry()
        older = Set(registry.olderOnly)
        names = (registry.profiles.map(\.name) + older)
            .sorted { $0.localizedCaseInsensitiveCompare($1) == .orderedAscending }
    }

    private func commitRename(from name: String) {
        let wanted = typed.trimmingCharacters(in: .whitespaces)
        renaming = nil
        guard !wanted.isEmpty, wanted != name else { return }
        act { try $0.rename(name, to: wanted) }
    }

    private func forget(_ name: String) {
        act { try $0.forget(name) }
    }

    /// Read, change, write — always through a freshly loaded registry, since
    /// a meeting recorded while this sheet is open may have added a voice.
    private func act(_ change: (inout SpeakerRegistry) throws -> Void) {
        do {
            try SpeakerStoreLock.with {
                var registry = SpeakerRegistry()
                try change(&registry)
            }
            failure = nil
            load()
            onChanged()
        } catch {
            failure = "The voice list could not be saved, so it is as it was. Try again."
            AccessibilityNotification.Announcement(failure ?? "").post()
        }
    }
}

// MARK: -

/// An empty state: what this is, why it is empty, what to do. The
/// explanation is in the secondary Studio ink (5.9:1 on the light page)
/// rather than the system's secondary label, which comes out at 3.9:1.
private struct Empty<Actions: View>: View {
    let title: String
    let symbol: String
    var message: String?
    var progress: Bool = false
    @ViewBuilder var actions: Actions

    var body: some View {
        ContentUnavailableView {
            // One heading, the title: the symbol only pictures it, and read
            // aloud on its own it was "Mute" or "waveform". Title 2, under
            // the session's own title, which it used to outrank.
            Label {
                Text(title).font(.title2.weight(.semibold))
            } icon: {
                Image(systemName: symbol)
            }
            .foregroundStyle(Studio.textPrimary)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(title)
            .accessibilityAddTraits(.isHeader)
        } description: {
            if let message {
                Text(message).foregroundStyle(Studio.textSecondary)
            }
        } actions: {
            if progress { ProgressView().controlSize(.small) }
            actions
        }
    }
}

extension Empty where Actions == EmptyView {
    init(title: String, symbol: String, message: String? = nil, progress: Bool = false) {
        self.init(
            title: title, symbol: symbol, message: message, progress: progress,
            actions: { EmptyView() })
    }
}

/// The column every block of a session's page sits in: its title, the
/// player, the speakers, the match bar, the transcript and the summary. One
/// modifier, so they share both edges at any width — the room round it, then
/// at most the measure and the timestamp gutter, centred. Bars put their
/// background on after it, so only the background runs the full width.
private struct ReadingColumn: ViewModifier {
    @Environment(\.readingLayout) private var layout

    func body(content: Content) -> some View {
        content
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, layout.padding)
            .frame(maxWidth: Studio.readingMeasure + BlockView.gutter + 2 * layout.padding)
            .frame(maxWidth: .infinity)
    }
}

extension View {
    func readingColumn() -> some View { modifier(ReadingColumn()) }

    /// A band across the page above the transcript — the speakers, the
    /// match bar: the page's own surface, so nothing changes colour there,
    /// and a rule under it.
    fileprivate func bandBackground() -> some View {
        background(Studio.surface).overlay(alignment: .bottom) { Rule() }
    }
}

/// Internal rather than file-private: the player strip formats the same
/// clock, and two copies of it would drift apart.
enum Format {
    /// Safe for any Double: NaN, infinite and negative are 0s, and anything
    /// past a billion seconds is capped there rather than trapping in `Int()`.
    static func duration(_ seconds: TimeInterval) -> String {
        let total = seconds.isFinite ? Int(min(max(seconds, 0), 1e9)) : 0
        let h = total / 3600, m = (total % 3600) / 60
        if h > 0 { return "\(h)h \(m)m" }
        if m > 0 { return "\(m)m" }
        return "\(total)s"
    }

    static func clock(_ ms: Int) -> String {
        let total = ms / 1000
        let h = total / 3600, m = (total % 3600) / 60, s = total % 60
        return h > 0
            ? String(format: "%d:%02d:%02d", h, m, s)
            : String(format: "%d:%02d", m, s)
    }
}
