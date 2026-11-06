import AppKit
import SwiftUI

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
    /// Titled when the menu opens, because what it does is a setting.
    private let commandQItem = NSMenuItem(
        title: "Quit Meetfacts", action: #selector(commandQ), keyEquivalent: "q")

    /// Set by `meetfacts sessions`, which has nothing to do once the window is
    /// gone. The daemon leaves this nil — closing the window there must not
    /// take the menu bar with it.
    var onClose: (() -> Void)?

    /// How to stop Meetfacts altogether. The daemon points this at its own
    /// shutdown so a recording is finalized rather than cut off; without one,
    /// terminating is all there is to do.
    var onQuit: (() -> Void)?

    func windowWillClose(_ notification: Notification) {
        // Back to a menu-bar agent: a Dock tile for a recorder that has no
        // window open is clutter, and it is not what meetfacts is.
        if onClose == nil {
            NSApp.setActivationPolicy(.accessory)
        }
        onClose?()
    }

    /// Open the window on one session, by its folder name — a notification's
    /// default action lands here. Selecting it is the window's job.
    func show(session: String) {
        show()
    }

    /// Open the window, optionally straight into Settings at `tab`.
    func show(settings: Bool = false, tab: SettingsSheet.Tab = .general) {
        if let window {
            // Rebuilt on every open: sessions are written by the daemon while
            // this window sits closed, and a stale list is worse than none.
            window.contentView = NSHostingView(rootView: SessionsView(openSettings: settings, openOnTab: tab))
            present(window)
            return
        }

        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 1000, height: 640),
            styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
            backing: .buffered,
            defer: false)
        window.title = "Meetfacts"
        // The sidebar runs under the title bar, as it does in Mail and Notes.
        window.titlebarAppearsTransparent = false
        window.titleVisibility = .visible
        window.contentView = NSHostingView(rootView: SessionsView(openSettings: settings, openOnTab: tab))
        window.setFrameAutosaveName("meetfacts.sessions")
        window.isReleasedWhenClosed = false
        window.minSize = NSSize(width: 760, height: 460)
        window.delegate = self
        self.window = window
        present(window)
    }

    private func present(_ window: NSWindow) {
        if window.frameAutosaveName.isEmpty || !window.setFrameUsingName("meetfacts.sessions") {
            window.center()
        }
        // .accessory means no Dock tile, no ⌘-Tab entry and no menu bar — and
        // no menu bar means no Edit menu, which is where ⌘C lives. A window
        // you cannot switch to and cannot copy out of is not much of a window,
        // so meetfacts becomes a regular app for as long as one is open, and goes
        // back to being a menu-bar agent when it closes.
        NSApp.setActivationPolicy(.regular)
        installMainMenu()
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
    }

    /// The standard Edit menu, plus the two ways out.
    ///
    /// ⌘Q used to be bound to nothing at all, on the reasoning that quitting
    /// from here would take the recorder down with the window. That is a real
    /// hazard and a dead keystroke is not the answer to it: the shortcut does
    /// what the setting says, and the menu item says which.
    private func installMainMenu() {
        guard NSApp.mainMenu == nil else { return }
        let main = NSMenu()

        let appItem = NSMenuItem()
        let appMenu = NSMenu()
        appMenu.delegate = self
        let settings = NSMenuItem(
            title: "Settings…", action: #selector(openSettings), keyEquivalent: ",")
        settings.target = self
        appMenu.addItem(settings)
        appMenu.addItem(.separator())
        appMenu.addItem(
            withTitle: "Hide Meetfacts", action: #selector(NSApplication.hide(_:)), keyEquivalent: "h")
        appMenu.addItem(.separator())
        appMenu.addItem(
            withTitle: "Close Window", action: #selector(NSWindow.performClose(_:)),
            keyEquivalent: "w")
        commandQItem.target = self
        appMenu.addItem(commandQItem)
        appItem.submenu = appMenu
        main.addItem(appItem)

        let editItem = NSMenuItem()
        let edit = NSMenu(title: "Edit")
        // Selector(("undo:")) rather than a typed selector: the responders are
        // AppKit's, and the text views SwiftUI builds answer these by name.
        edit.addItem(withTitle: "Undo", action: Selector(("undo:")), keyEquivalent: "z")
        edit.addItem(withTitle: "Redo", action: Selector(("redo:")), keyEquivalent: "Z")
        edit.addItem(.separator())
        edit.addItem(withTitle: "Cut", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        edit.addItem(withTitle: "Copy", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        edit.addItem(withTitle: "Paste", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        edit.addItem(
            withTitle: "Select All", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        editItem.submenu = edit
        main.addItem(editItem)

        NSApp.mainMenu = main
    }

    @objc private func openSettings() { show(settings: true) }

    /// ⌘Q. Quits, or closes the window and leaves Meetfacts in the menu bar.
    @objc private func commandQ() {
        if Config.commandQQuits() {
            if let onQuit { onQuit() } else { NSApp.terminate(nil) }
        } else {
            window?.performClose(nil)
        }
    }
}

extension SessionsWindowController: NSMenuDelegate {
    /// Retitle ⌘Q as the menu opens.
    ///
    /// The setting can be changed in this very window, so the title is read
    /// at the moment it is shown rather than when the menu was built — an
    /// item that says "Quit" and closes a window is worse than no item.
    func menuNeedsUpdate(_ menu: NSMenu) {
        commandQItem.title = Config.commandQQuits()
            ? "Quit Meetfacts" : "Close Window, Keep Recording"
    }
}

// MARK: - Root

private enum Pane: String, CaseIterable, Identifiable {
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

private struct SessionsView: View {
    /// Set when the window was opened by "Settings…" rather than by name.
    var openSettings = false
    var openOnTab: SettingsSheet.Tab = .general

    @State private var sessions: [Session] = SessionStore.list()
    /// A set, not one id: the list supports shift- and command-click so a
    /// run of old sessions can be cleared in one go.
    @State private var selection: Set<Session.ID> = []
    @State private var pane: Pane = .transcript

    @State private var sort: SessionSort = .init(rawValue: Config.sessionSort() ?? "") ?? .newest
    @State private var appearance: AppearanceMode = AppearanceMode.named(Config.appearanceMode())

    /// Set by the sidebar's Rename command; the detail pane takes it as a cue
    /// to put the cursor in the title and clears it.
    @State private var renameRequest = false
    @State private var showingSpeakers = false
    @State private var showingActions = false
    @State private var showingSettings = false
    /// Bumped when the theme changes. Studio's colours are static lookups
    /// rather than observable state, so nothing else would tell SwiftUI that
    /// every accent in the window is now a different colour.
    @State private var themeGeneration = 0
    /// Which tab to open on. The menu bar can ask for a specific one, so
    /// "Settings…" and a future "Models…" both land where they should.
    @State private var settingsTab: SettingsSheet.Tab = .general

    @State private var query = ""
    /// The session the user asked to delete, held until they confirm.
    /// The sessions the user asked to delete, held until they confirm.
    @State private var pendingDelete: [Session] = []
    @State private var deleteFailure: String?
    @State private var hits: [Session.ID: Int] = [:]
    @State private var searching = false
    private let search = TranscriptSearch()

    private var ordered: [Session] { SessionStore.sorted(sessions, by: sort) }

    /// While searching, the list is the result set. Sessions whose transcript
    /// does not contain the term are gone rather than greyed: a sidebar that
    /// still shows everything has not answered the question.
    private var visible: [Session] {
        guard !query.trimmingCharacters(in: .whitespaces).isEmpty else { return ordered }
        return ordered.filter { hits[$0.id] != nil }
    }

    /// The detail pane shows a session only when exactly one is selected;
    /// with several chosen the question "which one?" has no answer.
    private var selected: Session? {
        guard selection.count == 1, let id = selection.first else { return nil }
        return sessions.first { $0.id == id }
    }

    private var selectedSessions: [Session] { ordered.filter { selection.contains($0.id) } }

    private var deletePrompt: String {
        switch pendingDelete.count {
        case 0: return ""
        case 1: return "Move “\(pendingDelete[0].listTitle)” to the Trash?"
        default: return "Move \(pendingDelete.count) sessions to the Trash?"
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

        sessions.removeAll { removed.contains($0.id) }
        for id in removed { hits[id] = nil }

        let remaining = ordered
        selection = remaining.isEmpty
            ? []
            : [remaining[min(firstIndex, remaining.count - 1)].id]

        if !failed.isEmpty {
            deleteFailure = failed.count == 1
                ? "“\(failed[0])” could not be moved to the Trash."
                : "\(failed.count) sessions could not be moved to the Trash: "
                    + failed.joined(separator: ", ")
        }
    }

    /// Name a session, or clear the name back to the meeting or the date.
    private func rename(_ session: Session, to name: String) {
        do {
            try SessionStore.rename(session, to: name)
            reload()
        } catch {
            deleteFailure = "Could not rename this session: \(error.localizedDescription)"
        }
    }

    var body: some View {
        NavigationSplitView {
            sidebar
        } detail: {
            detail
        }
        .navigationSplitViewStyle(.balanced)
        // One brand accent for controls, not a preference. It deliberately
        // does not reach the sidebar's selection: macOS draws that from the
        // accent colour in System Settings and ignores .tint, and a row that
        // wore its own amber under the system's blue read as two selections.
        .tint(Studio.accentInk)
        .id(themeGeneration)
        .preferredColorScheme(appearance.colorScheme)
        .searchable(text: $query, placement: .sidebar, prompt: "Search all transcripts")
        .task(id: query) { await runSearch() }
        .confirmationDialog(
            deletePrompt,
            isPresented: Binding(
                get: { !pendingDelete.isEmpty },
                set: { if !$0 { pendingDelete = [] } }),
            titleVisibility: .visible
        ) {
            Button(
                pendingDelete.count == 1
                    ? "Move to Trash" : "Move \(pendingDelete.count) Sessions to Trash",
                role: .destructive
            ) {
                delete(pendingDelete)
                pendingDelete = []
            }
            Button("Cancel", role: .cancel) { pendingDelete = [] }
        } message: {
            Text(
                "The audio, transcripts and summaries go with them. "
                    + "You can put them back from the Trash.")
        }
        .alert(
            "Could not move the session to the Trash",
            isPresented: Binding(get: { deleteFailure != nil }, set: { if !$0 { deleteFailure = nil } })
        ) {
            Button("OK") { deleteFailure = nil }
        } message: {
            Text(deleteFailure ?? "")
        }
        .sheet(isPresented: $showingSpeakers) {
            SpeakerManager { reload() }
        }
        .sheet(isPresented: $showingSettings) {
            SettingsSheet(
                tab: settingsTab, appearance: $appearance,
                onThemeChange: { themeGeneration += 1 })
        }
        .sheet(isPresented: $showingActions) {
            ActionItems(sessions: ordered) { id in
                showingActions = false
                selection = [id]
                pane = .summary
            }
        }
        .onAppear {
            if selection.isEmpty, let first = ordered.first?.id { selection = [first] }
            if openSettings {
                settingsTab = openOnTab
                showingSettings = true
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
        .padding(.horizontal, Studio.Space.m)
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
        HStack(spacing: 2) {
            Menu {
                Picker("Sort", selection: sortBinding) {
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

            Button {
                showingSettings = true
            } label: {
                Image(systemName: "gearshape")
            }
            .buttonStyle(.borderless)
            .help("Settings")

            Spacer(minLength: Studio.Space.s)

            Text("Stored on this Mac")
                .font(.system(size: 12))
                .foregroundStyle(Studio.textSecondary)
        }
        .foregroundStyle(Studio.textSecondary)
        .padding(.horizontal, Studio.Space.m)
        .padding(.vertical, Studio.Space.s)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var sortBinding: Binding<SessionSort> {
        Binding(get: { sort }, set: persist(sort:))
    }

    private var sidebar: some View {
        List(selection: $selection) {
            if !query.isEmpty && visible.isEmpty && !searching {
                // A ContentUnavailableView inside a List sits oddly; a plain
                // row reads as part of the list, which is what it is.
                Text(query.count < 2 ? "Keep typing…" : "No matches")
                    .foregroundStyle(.secondary)
            }
            ForEach(SessionStore.groupedByMonth(visible)) { group in
                Section {
                    ForEach(group.sessions) { session in
                        SessionRow(
                            session: session, matches: hits[session.id],
                            isSelected: selection.contains(session.id)
                        )
                        .tag(session.id)
                    }
                } header: {
                    // The one place uppercase microtext is permitted: a month
                    // label. Dates, durations and state stay readable text.
                    Text(group.title.uppercased())
                        .font(.system(size: 11, weight: .medium))
                        .tracking(0.6)
                        .foregroundStyle(Studio.textSecondary)
                }
            }
        }
        // On the List rather than the row: a right-click inside a selection has
        // to act on all of it. A per-row menu silently operates on one session
        // while several look chosen, which is exactly how the wrong thing gets
        // deleted.
        .contextMenu(forSelectionType: Session.ID.self) { ids in
            let targets = ordered.filter { ids.contains($0.id) }
            if targets.count == 1, let one = targets.first {
                // Renaming happens in the title at the top of the session,
                // where the name is. This only selects it and puts the
                // cursor there — two places to type one name is one too many.
                Button("Rename") {
                    selection = [one.id]
                    renameRequest = true
                }
                if one.hasTranscript {
                    Button("Copy Transcript Markdown") {
                        SessionDetail.copyTranscript(of: one)
                    }
                }
                Button("Show in Finder") {
                    NSWorkspace.shared.activateFileViewerSelecting([one.dir])
                }
                Divider()
            }
            Button(
                targets.count > 1 ? "Move \(targets.count) Sessions to Trash…" : "Move to Trash…",
                role: .destructive
            ) {
                pendingDelete = targets
            }
        }
        // The Delete key is what people reach for before they find a menu.
        .onDeleteCommand {
            let targets = selectedSessions
            if !targets.isEmpty { pendingDelete = targets }
        }
        .listStyle(.sidebar)
        .scrollContentBackground(.hidden)
        .background(Studio.sidebar)
        .safeAreaInset(edge: .top, spacing: 0) { libraryHeader }
        .safeAreaInset(edge: .bottom, spacing: 0) { libraryFooter }
        .navigationSplitViewColumnWidth(min: 240, ideal: 260, max: 320)
        .overlay(alignment: .bottom) {
            if searching {
                ProgressView().controlSize(.small).padding(8)
            }
        }
    }

    private func runSearch() async {
        let term = query.trimmingCharacters(in: .whitespaces)
        guard term.count >= 2 else {
            hits = [:]
            return
        }
        searching = true
        // .task(id:) cancels the previous run when the text changes, so this
        // debounce costs nothing on the keystrokes it never reaches.
        try? await Task.sleep(for: .milliseconds(200))
        guard !Task.isCancelled else { return }
        let found = await search.hits(for: term, in: sessions)
        guard !Task.isCancelled else { return }
        hits = found
        searching = false
        // Keep a selection that is still in the results; otherwise take the
        // first match rather than showing a session the search excluded.
        selection = selection.filter { hits[$0] != nil }
        if selection.isEmpty, let first = visible.first?.id { selection = [first] }
    }

    private func persist(sort newSort: SessionSort) {
        sort = newSort
        try? Config.set("session_sort", to: newSort.rawValue)
    }

    @ViewBuilder
    private var detail: some View {
        if let session = selected {
            SessionDetail(
                session: session, pane: $pane, onChanged: reload, query: query,
                renameRequest: $renameRequest,
                onRename: { rename(session, to: $0) },
                onSpeakers: { showingSpeakers = true },
                onActions: { showingActions = true }
            )
            .id(session.id)
        } else if selection.count > 1 {
            // Not "nothing selected" — several are, and saying otherwise
            // reads as though the click failed.
            ContentUnavailableView {
                Label("\(selection.count) Sessions Selected", systemImage: "checklist")
            } description: {
                Text("Choose one to read it, or move them all to the Trash.")
            } actions: {
                Button("Move \(selection.count) Sessions to Trash…", role: .destructive) {
                    pendingDelete = selectedSessions
                }
            }
        } else if sessions.isEmpty {
            ContentUnavailableView(
                "No Recordings",
                systemImage: "waveform",
                description: Text("Start one from the M in the menu bar."))
        } else {
            ContentUnavailableView(
                "No Session Selected",
                systemImage: "sidebar.left",
                description: Text("Choose a recording from the list."))
        }
    }

    private func reload() {
        sessions = SessionStore.list()
    }
}

// MARK: - Sidebar

private struct SessionRow: View {
    let session: Session
    var matches: Int?
    var isSelected = false

    var body: some View {
        HStack(spacing: Studio.Space.s) {
            VStack(alignment: .leading, spacing: 2) {
                Text(session.listTitle)
                    .font(.system(size: 13, weight: isSelected ? .semibold : .medium))
                    .foregroundStyle(Studio.textPrimary)
                    .lineLimit(1)
                Text(subtitle)
                    .font(.system(size: 12))
                    .foregroundStyle(Studio.textSecondary)
                    .lineLimit(1)
            }
            Spacer(minLength: 0)
            if let matches {
                Text("\(matches)")
                    .font(.system(size: 11).monospacedDigit())
                    .foregroundStyle(Studio.textSecondary)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(.quaternary, in: Capsule())
                    .help("\(matches) matches in this transcript")
            }
        }
        .padding(.vertical, Studio.Space.s)
        .padding(.horizontal, Studio.Space.xs)
        .frame(minHeight: 52)
    }

    private var subtitle: String {
        var parts: [String] = []
        if let d = session.duration { parts.append(Format.duration(d)) }
        if !session.hasTranscript { parts.append("not transcribed") }
        if parts.isEmpty, let date = session.date {
            parts.append(date.formatted(date: .omitted, time: .shortened))
        }
        return parts.joined(separator: " · ")
    }
}

// MARK: - Detail

private struct SessionDetail: View {
    let session: Session
    @Binding var pane: Pane
    let onChanged: () -> Void
    let query: String
    @Binding var renameRequest: Bool
    let onRename: @MainActor (String) -> Void
    let onSpeakers: @MainActor () -> Void
    let onActions: @MainActor () -> Void

    /// nil while the title is just a title. Non-nil is the text being typed.
    @State private var titleDraft: String?
    @FocusState private var titleFocused: Bool
    /// Owned here rather than by the transcript pane: the audio belongs to
    /// the session, and it should not stop because you switched to Summary.
    @StateObject private var player = SessionPlayer()
    @State private var copiedTranscript = false

    /// Document identity, once, in the content area. Date, duration and
    /// organizer sit beneath it as one readable metadata line — not uppercase
    /// microtext, because this is information rather than decoration.
    private var documentHeader: some View {
        VStack(alignment: .leading, spacing: Studio.Space.xs) {
            titleField
            Text(subtitle)
                .font(.system(size: 13))
                .foregroundStyle(Studio.textSecondary)
        }
        .frame(maxWidth: Studio.readingMeasure + 56, alignment: .leading)
        .frame(maxWidth: .infinity, alignment: .center)
        .padding(.horizontal, Studio.Space.xl)
        .padding(.top, Studio.Space.xl)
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
            .font(.system(size: 24, weight: .semibold))
            .foregroundStyle(Studio.textPrimary)
            .focused($titleFocused)
            .onSubmit(commitTitle)
            // Clicking away is a commit, not a discard: nobody expects a name
            // they typed to vanish because they clicked the transcript.
            .onChange(of: titleFocused) { if !titleFocused { commitTitle() } }
            .onExitCommand { titleDraft = nil }
        } else {
            Text(session.title)
                .font(.system(size: 24, weight: .semibold))
                .foregroundStyle(Studio.textPrimary)
                .lineLimit(2)
                .onTapGesture(perform: beginRename)
                .help("Click to name this session")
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

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            documentHeader
            PlayerBar(player: player)
            Divider().overlay(Studio.lineSubtle)
            Group {
                switch pane {
                case .transcript:
                    TranscriptPane(
                        session: session, query: query, onChanged: onChanged,
                        onSeek: player.seek(toMs:))
                case .summary: SummaryPane(session: session)
                }
            }
            // Without this the pane shrinks to its content, and an empty
            // state — which is small — ends up as a band across the middle
            // with the window's own background above and below it.
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(Studio.surface)
        // Title and subtitle belong in the title bar, not stacked on top of
        // the content as another heading competing with the one below it.
        // The title lives in the content header now, not duplicated as a
        // competing toolbar headline. The window keeps its accessible
        // identity through the navigation title, which macOS still uses.
        .navigationTitle(session.title)
        .navigationSubtitle(subtitle)
        // Both, because Rename on an already-selected session leaves this view
        // in place (onChange fires) while Rename on another rebuilds it
        // (onAppear fires and onChange never sees a transition).
        // Keyed on the session rather than onAppear: switching sessions in a
        // split view reuses this view, and without the key the second session
        // would play the first one's audio.
        .task(id: session.id) { player.load(session.dir) }
        .onDisappear { player.stop() }
        .onAppear { if renameRequest { renameRequest = false; beginRename() } }
        .onChange(of: renameRequest) {
            if renameRequest { renameRequest = false; beginRename() }
        }
        .toolbarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .principal) {
                Picker("View", selection: $pane) {
                    ForEach(Pane.allCases) { pane in
                        Label(pane.rawValue, systemImage: pane.symbol).tag(pane)
                    }
                }
                .pickerStyle(.segmented)
                .labelStyle(.titleAndIcon)
                // Segmented controls size to their content; stretched edge to
                // edge they read as a tab bar, which this is not.
                .fixedSize()
            }
            ToolbarItem {
                Button(action: onActions) {
                    Label("Action Items", systemImage: "checklist")
                }
                .help("Everything still open, across every recording")
            }
            ToolbarItem {
                Button(action: onSpeakers) {
                    Label("Speakers", systemImage: "person.2")
                }
                .help("Every voice Meetfacts recognises")
            }
            ToolbarItem {
                Button(action: copyTranscript) {
                    Label(
                        copiedTranscript ? "Copied" : "Copy Transcript Markdown",
                        systemImage: copiedTranscript ? "checkmark" : "doc.on.doc")
                }
                .disabled(!session.hasTranscript)
                .help(copiedTranscript ? "Copied to clipboard" : "Copy transcript Markdown")
            }
            ToolbarItem {
                Button {
                    NSWorkspace.shared.activateFileViewerSelecting([session.dir])
                } label: {
                    Label("Show in Finder", systemImage: "folder")
                }
                .help("Show this recording in Finder")
            }
        }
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

    private func copyTranscript() {
        guard Self.copyTranscript(of: session) else { return }
        copiedTranscript = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
            copiedTranscript = false
        }
    }

    private var subtitle: String {
        var parts: [String] = []
        if let date = session.date {
            parts.append(date.formatted(date: .abbreviated, time: .shortened))
        }
        if let d = session.duration { parts.append(Format.duration(d)) }
        if let organizer = session.meeting?.organizer, !organizer.isEmpty {
            parts.append(organizer)
        }
        return parts.joined(separator: " · ")
    }
}

// MARK: - Transcript

private struct TranscriptPane: View {
    let session: Session
    var query: String = ""
    var onChanged: () -> Void = {}
    /// Play from this point. The timestamps were always the right control for
    /// it; until there was a player they had nothing to do.
    var onSeek: (Int) -> Void = { _ in }

    /// Read once into state, never from `body`. A transcript is hundreds of
    /// kilobytes of JSON and SwiftUI re-evaluates `body` freely — reading the
    /// file there parses it again on every scroll and resize.
    @State private var blocks: [TranscriptBlock] = []
    @State private var loaded = false
    @State private var current = 0

    /// Blocks containing the search term, in reading order. Jumping between
    /// blocks rather than individual matches: a block is what is actually
    /// scrolled to and read, and two hits in one paragraph are one place to
    /// look, not two.
    private var matches: [TranscriptBlock] {
        guard query.trimmingCharacters(in: .whitespaces).count >= 2 else { return [] }
        return blocks.filter { SessionStore.occurrences(of: query, in: $0.text) > 0 }
    }

    var body: some View {
        Group {
            if !blocks.isEmpty {
                ScrollViewReader { proxy in
                    ScrollView { column }
                    .safeAreaInset(edge: .top, spacing: 0) { header(proxy) }
                    .onChange(of: query) {
                        current = 0
                        jump(proxy)
                    }
                }
            } else {
                Empty(
                    title: loaded ? "No Transcript" : "Loading…",
                    symbol: "text.alignleft",
                    message: loaded
                        ? "This recording has not been transcribed yet." : nil)
            }
        }
        .onAppear {
            guard !loaded else { return }
            blocks = SessionStore.blocks(from: SessionStore.transcript(in: session.dir)?.segments ?? [])
            loaded = true
        }
    }

    /// Also split out of `body`. BlockView gained an editing branch and a
    /// correction callback, and inlined here the whole expression went past
    /// the type-checker's budget.
    private var column: some View {
        LazyVStack(alignment: .leading, spacing: 20) {
            ForEach(blocks) { block in
                BlockView(
                    block: block,
                    query: query,
                    isCurrentMatch: isCurrentMatch(block),
                    onCorrect: { correct(block, to: $0) },
                    onSeek: { onSeek(block.startMs) }
                )
                .id(block.id)
            }
        }
        .padding(.horizontal, Studio.Space.xl)
        .padding(.vertical, Studio.Space.xl)
        .frame(maxWidth: Studio.readingMeasure + 56, alignment: .leading)
        .frame(maxWidth: .infinity, alignment: .center)
    }

    private func isCurrentMatch(_ block: TranscriptBlock) -> Bool {
        matches.indices.contains(current) && matches[current].id == block.id
    }

    /// Split out of `body`: inlined, the nested conditionals inside
    /// safeAreaInset pushed the type-checker past its budget.
    @ViewBuilder
    private func header(_ proxy: ScrollViewProxy) -> some View {
        VStack(spacing: 0) {
            // Above the transcript rather than behind a tab: naming a voice is
            // something you do while reading what they said.
            SpeakerBar(session: session, speakers: speakerOrder, onRenamed: reload)
            if !matches.isEmpty {
                matchBar(proxy)
            }
        }
    }

    private var speakerOrder: [String] { SessionStore.speakerOrder(in: blocks) }

    private func reload() {
        blocks = SessionStore.blocks(from: SessionStore.transcript(in: session.dir)?.segments ?? [])
        onChanged()
    }

    private func correct(_ block: TranscriptBlock, to text: String) {
        try? SessionStore.correct(block, to: text, in: session.dir)
        reload()
    }

    /// Finding the session is only half of finding the text, so this is the
    /// other half: where you are, and how to get to the next one.
    private func matchBar(_ proxy: ScrollViewProxy) -> some View {
        HStack(spacing: 10) {
            Text("\(current + 1) of \(matches.count)")
                .font(.callout.monospacedDigit())
                .foregroundStyle(.secondary)
            Spacer()
            Button { step(-1, proxy) } label: { Image(systemName: "chevron.up") }
                .keyboardShortcut("g", modifiers: [.command, .shift])
                .help("Previous match (⇧⌘G)")
            Button { step(1, proxy) } label: { Image(systemName: "chevron.down") }
                .keyboardShortcut("g", modifiers: .command)
                .help("Next match (⌘G)")
        }
        .buttonStyle(.accessoryBar)
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
        .background(.bar)
    }

    private func step(_ delta: Int, _ proxy: ScrollViewProxy) {
        guard !matches.isEmpty else { return }
        // Wraps, like every find bar: reaching the end and stopping dead is
        // how you lose track of where you were.
        current = (current + delta + matches.count) % matches.count
        jump(proxy)
    }

    private func jump(_ proxy: ScrollViewProxy) {
        guard matches.indices.contains(current) else { return }
        withAnimation(.easeInOut(duration: 0.2)) {
            proxy.scrollTo(matches[current].id, anchor: .center)
        }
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
    let onRenamed: () -> Void

    var body: some View {
        if !speakers.isEmpty {
            ScrollView(.horizontal) {
                HStack(spacing: 8) {
                    ForEach(speakers, id: \.self) { speaker in
                        SpeakerChip(
                            session: session, speaker: speaker, others: speakers.filter { $0 != speaker },
                            onRenamed: onRenamed)
                    }
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 7)
            }
            .scrollIndicators(.never)
            .background(.bar)
        }
    }
}

private struct SpeakerChip: View {
    let session: Session
    let speaker: String
    /// The other voices in this recording, so one can be folded into another.
    let others: [String]
    let onRenamed: () -> Void

    @State private var editing = false
    @State private var typed = ""
    @State private var failure: String?

    private var named: Bool { SessionStore.isNamed(speaker) }
    private var color: Color {
        SpeakerPalette.color(for: SessionStore.colorIndex(for: speaker))
    }

    var body: some View {
        Button {
            typed = named ? speaker : ""
            editing = true
        } label: {
            HStack(spacing: 6) {
                SpeakerAvatar(name: speaker, size: 20)
                Text(speaker)
                    .font(.system(size: 13))
                    .foregroundStyle(Studio.textPrimary)
                if !named {
                    Image(systemName: "pencil")
                        .font(.caption2)
                        .foregroundStyle(Studio.textSecondary)
                }
            }
            .padding(.leading, 4)
            .padding(.trailing, 10)
            .padding(.vertical, 3)
            .background(.quaternary, in: Capsule())
        }
        .buttonStyle(.plain)
        .help(named ? "Rename \(speaker)" : "Name this speaker")
        .popover(isPresented: $editing, arrowEdge: .bottom) {
            VStack(alignment: .leading, spacing: 10) {
                Text(named ? "Rename \(speaker)" : "Who is \(speaker)?")
                    .font(.headline)
                Text("Also remembers the voice, so later meetings label them automatically.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: 260, alignment: .leading)

                TextField("Name", text: $typed)
                    .textFieldStyle(.roundedBorder)
                    .frame(width: 240)
                    .onSubmit { rename(typed) }

                if !session.speakerCandidates.isEmpty {
                    Divider()
                    Text("From the invite").font(.caption).foregroundStyle(.secondary)
                    ForEach(session.speakerCandidates, id: \.self) { candidate in
                        Button(candidate) { rename(candidate) }
                            .buttonStyle(.link)
                    }
                }

                if !others.isEmpty {
                    Divider()
                    // Diarization splits one person into several voices on
                    // compressed call audio more often than it merges two
                    // people. Until now the only remedy was re-diarizing the
                    // whole session with a speaker count you had to guess.
                    Text("Same person as…").font(.caption).foregroundStyle(.secondary)
                    ForEach(others, id: \.self) { other in
                        Button("Merge into \(other)") { merge(into: other) }
                            .buttonStyle(.link)
                    }
                }

                if let failure {
                    Text(failure).font(.caption).foregroundStyle(.red)
                        .frame(maxWidth: 260, alignment: .leading)
                }

                HStack {
                    Spacer()
                    Button("Save") { rename(typed) }
                        .keyboardShortcut(.defaultAction)
                        .disabled(typed.trimmingCharacters(in: .whitespaces).isEmpty)
                }
            }
            .padding(14)
        }
    }

    private func merge(into target: String) {
        do {
            try SpeakerNaming.merge(speaker, into: target, in: session.dir)
            editing = false
            failure = nil
            onRenamed()
        } catch {
            failure = "\(error)"
        }
    }

    private func rename(_ name: String) {
        let wanted = name.trimmingCharacters(in: .whitespaces)
        guard !wanted.isEmpty else { return }
        do {
            try SpeakerNaming.rename(speaker, to: wanted, in: session.dir)
            editing = false
            failure = nil
            onRenamed()
        } catch {
            failure = "\(error)"
        }
    }
}

private struct BlockView: View {
    let block: TranscriptBlock
    var query: String = ""
    var isCurrentMatch = false
    var onCorrect: (String) -> Void = { _ in }
    var onSeek: () -> Void = {}

    @State private var editing = false
    @State private var draft = ""
    @FocusState private var focused: Bool

    var body: some View {
        // A shared gutter so timestamps align down the page and the text
        // forms one column, rather than every turn starting at its own
        // indent.
        HStack(alignment: .top, spacing: Studio.Space.m) {
            Button(action: onSeek) {
                Text(Format.clock(block.startMs))
                    .font(.system(size: 11).monospacedDigit())
                    .foregroundStyle(Studio.textSecondary)
                    .frame(width: 44, alignment: .trailing)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .padding(.top, 3)
            .help("Play from here")
            .accessibilityLabel("Play from \(Format.clock(block.startMs))")

            turn
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var turn: some View {
        VStack(alignment: .leading, spacing: 6) {
            header
            if editing {
                editor
            } else {
                Text(highlightedText)
                    .font(.system(size: 15))
                    .lineSpacing(23 - 15)
                    .foregroundStyle(Studio.textPrimary)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
                    // Double-click, because the obvious gesture for "that word
                    // is wrong" is to click on it. A visible Edit control on
                    // every paragraph would be hundreds of controls.
                    .onTapGesture(count: 2) {
                        draft = block.text
                        editing = true
                    }
                    .help("Double-click to correct this")
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 8)
        .padding(.vertical, 6)
        .background(
            // The block you were sent to, marked so it is obvious which of the
            // highlighted paragraphs is the one you just jumped to.
            isCurrentMatch ? AnyShapeStyle(.quaternary) : AnyShapeStyle(.clear),
            in: RoundedRectangle(cornerRadius: 6))
    }

    private var highlightedText: AttributedString {
        guard query.trimmingCharacters(in: .whitespaces).count >= 2 else {
            return AttributedString(block.text)
        }
        return SessionStore.highlighted(
            block.text, matching: query, tint: .yellow.opacity(0.45))
    }

    private var header: some View {
        HStack(spacing: Studio.Space.s) {
            // Colour is never the only speaker identification: the initials
            // are in the disc and the name is always beside it.
            SpeakerAvatar(name: block.speaker, size: 22)
            Text(block.speaker)
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(speakerColor)
            Spacer(minLength: 0)
            if editing {
                Button("Cancel") { editing = false }
                    .buttonStyle(.accessoryBar)
                Button("Save") { save() }
                    .buttonStyle(.accessoryBar)
                    .keyboardShortcut(.defaultAction)
            }
        }
    }

    private var editor: some View {
        TextEditor(text: $draft)
            .font(.body)
            .focused($focused)
            .frame(minHeight: 72)
            .scrollContentBackground(.hidden)
            .padding(6)
            .background(.quinary, in: RoundedRectangle(cornerRadius: 6))
            .onAppear { focused = true }
    }

    private var speakerColor: Color {
        SpeakerPalette.color(for: SessionStore.colorIndex(for: block.speaker))
    }

    private func save() {
        let text = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        editing = false
        // An empty correction would silently delete the paragraph, which is
        // not what an accidental select-all-then-delete meant.
        guard !text.isEmpty, text != block.text else { return }
        onCorrect(text)
    }
}

// MARK: - Summary

private struct SummaryPane: View {
    let session: Session

    @State private var summary: MeetingSummary?
    @State private var loaded = false
    @State private var generating = false
    @State private var failure: String?
    /// Engines that were preferred to the one that ran, and why they could
    /// not. Empty when the chosen engine is the one doing the work.
    @State private var skipped: [String] = []
    /// What would run if Generate were pressed now.
    @State private var plan: String?
    /// Held until confirmed: a re-summary replaces what is on screen, and a
    /// model reworded item loses its tick.
    @State private var regenerating = false
    @State private var stage: Summarizer.Stage = .starting
    @State private var startedAt: Date?

    var body: some View {
        Group {
            if let summary, !summary.isEmpty {
                ScrollView { page(summary) }
                    // The old summary stays readable underneath, because it is
                    // still the current one until the new one lands — and if
                    // this fails, nothing was lost.
                    .overlay(alignment: .top) { if generating { working } }
            } else if generating {
                Empty(
                    title: "Summarizing…",
                    symbol: "sparkles",
                    // The live stage rather than a fixed sentence, so the
                    // first-time case says as much as the re-summary does.
                    message: stage.label + " On this machine, so a long meeting takes minutes.",
                    progress: true)
            } else {
                Empty(
                    title: loaded ? "No Summary" : "Loading…",
                    symbol: "doc.text",
                    message: loaded ? summaryMessage : nil
                ) {
                    if loaded, session.hasTranscript, !LicenceStore.allowsPro {
                        ProLocked(
                            feature: .autoSummary,
                            note: "The recording, its transcript and the speakers stay yours either way.")
                    } else if loaded && session.hasTranscript {
                        Button {
                            generate()
                        } label: {
                            Label("Generate Summary", systemImage: "sparkles")
                        }
                        .buttonStyle(.borderedProminent)
                        if let failure {
                            Text(failure)
                                .font(.caption)
                                .foregroundStyle(.red)
                                .multilineTextAlignment(.center)
                                .frame(maxWidth: 420)
                                .textSelection(.enabled)
                        }
                    }
                }
            }
        }
        .onAppear {
            guard !loaded else { return }
            summary = SessionStore.summary(in: session.dir)
            loaded = true
        }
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
        .task {
            // Cheap: one loopback request to oMLX, or nothing at all when it
            // is not running.
            skipped = await Summarizer.skippedEngines()
            plan = await Summarizer.plan()
        }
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
            .background(Studio.raised, in: Capsule())
            .overlay(Capsule().stroke(Studio.lineSubtle, lineWidth: 1))
            .shadow(color: .black.opacity(0.12), radius: 8, y: 2)
            .padding(.top, Studio.Space.m)
        }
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
            try SessionStore.setActionItem(at: index, done: now, in: session.dir)
            current.actionItems[index].done = now
            summary = current
        } catch {
            failure = "Could not save that: \(error.localizedDescription)"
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
                pill(summary.engine)
                // The pill names what actually ran. When that is not what was
                // asked for, the reason belongs directly under it — otherwise
                // the only symptom is a model you chose never appearing.
                ForEach(skipped, id: \.self) { reason in
                    Label(reason, systemImage: "arrow.turn.down.right")
                        .font(.system(size: 12))
                        .foregroundStyle(Studio.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }

            if !summary.overview.isEmpty {
                Text(summary.overview)
                    .font(.system(size: 16))
                    .lineSpacing(26 - 16)
                    .foregroundStyle(Studio.textPrimary)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
            }

            list("Decisions", summary.decisions)
            actions(summary.actionItems)
            list("Notes", summary.keyPoints)

            Divider().overlay(Studio.lineSubtle)
            HStack(alignment: .firstTextBaseline, spacing: Studio.Space.m) {
                Text("Summaries can be wrong. The transcript is the record — check anything that matters against it.")
                    .font(.system(size: 12))
                    .foregroundStyle(Studio.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
                if LicenceStore.allowsPro {
                    Button("Summarize Again") { regenerating = true }
                        .buttonStyle(.accessoryBar)
                        .disabled(generating)
                }
            }
        }
        .padding(.horizontal, Studio.Space.xl)
        .padding(.vertical, Studio.Space.xl)
        .frame(maxWidth: Studio.readingMeasure + 56, alignment: .leading)
        .frame(maxWidth: .infinity, alignment: .center)
    }

    /// Which model wrote this, and where it ran. Both matter, and the second
    /// one is the whole product — so it is on the page, not in a footnote.
    private func pill(_ engine: String) -> some View {
        HStack(spacing: 5) {
            Image(systemName: "sparkles").font(.system(size: 10))
            Text(engine.isEmpty ? "Local summary" : "Local summary · \(engine)")
                .font(.system(size: 11, weight: .medium))
        }
        .foregroundStyle(Studio.accentInk)
        .padding(.horizontal, 9)
        .padding(.vertical, 4)
        .background(Studio.accentInk.opacity(0.12), in: Capsule())
    }

    private func heading(_ title: String) -> some View {
        Text(title)
            .font(.system(size: 13, weight: .semibold))
            .foregroundStyle(Studio.textSecondary)
    }

    @ViewBuilder
    private func list(_ title: String, _ items: [String]) -> some View {
        if !items.isEmpty {
            VStack(alignment: .leading, spacing: Studio.Space.s) {
                heading(title)
                ForEach(Array(items.enumerated()), id: \.offset) { _, item in
                    HStack(alignment: .firstTextBaseline, spacing: Studio.Space.s) {
                        Text("•").foregroundStyle(Studio.accentInk)
                        Text(item)
                            .font(.system(size: 15))
                            .lineSpacing(23 - 15)
                            .foregroundStyle(Studio.textPrimary)
                            .textSelection(.enabled)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    @ViewBuilder
    private func actions(_ items: [MeetingSummary.ActionItem]) -> some View {
        if !items.isEmpty {
            VStack(alignment: .leading, spacing: Studio.Space.s) {
                heading("Action Items")
                ForEach(Array(items.enumerated()), id: \.offset) { index, item in
                    ActionRow(item: item) { toggle(index) }
                }
                if let failure {
                    Label(failure, systemImage: "exclamationmark.triangle")
                        .font(.system(size: 12))
                        .foregroundStyle(Studio.errorInk)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private var summaryMessage: String {
        guard session.hasTranscript else { return "There is no transcript to summarize yet." }
        // Which engine, and what it is standing in for, in the description —
        // a paragraph placed among the actions is laid out beside the button
        // rather than above it.
        return plan ?? "Summarized on this machine — nothing is sent anywhere."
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
            } catch {
                // Engine unavailability is the common case (no oMLX model
                // pulled, no Apple Intelligence) and its message already says
                // what to do, so it is shown verbatim rather than flattened.
                failure = "\(error)"
            }
            generating = false
            startedAt = nil
        }
    }

}

// MARK: - Action items

/// One action item with its checkbox.
///
/// Shared by the summary page and the cross-session list so a tick looks and
/// behaves the same in both — two drawings of one control is how they drift.
private struct ActionRow: View {
    let item: MeetingSummary.ActionItem
    let onToggle: () -> Void

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: Studio.Space.s) {
            Button(action: onToggle) {
                Image(systemName: item.done ? "checkmark.square.fill" : "square")
                    .font(.system(size: 14))
                    .foregroundStyle(item.done ? Studio.accentInk : Studio.textSecondary)
            }
            .buttonStyle(.plain)
            .help(item.done ? "Mark as still open" : "Mark as done")

            Text(item.task)
                .font(.system(size: 15))
                .lineSpacing(23 - 15)
                .strikethrough(item.done)
                .foregroundStyle(item.done ? Studio.textSecondary : Studio.textPrimary)
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)

            // The owner as the person, not as a tag: an action item with a
            // name on it is the only kind that moves.
            if let owner = item.owner, !owner.isEmpty {
                SpeakerAvatar(name: owner, size: 18)
                Text(owner)
                    .font(.system(size: 12))
                    .foregroundStyle(Studio.textSecondary)
            }
        }
    }
}

/// Everything still open, across every recording.
///
/// A meeting's decisions are only worth writing down if they can be found
/// again afterwards, and they are spread across one summary per session. This
/// is the one place that reads like a list of things to do — ticking an item
/// writes through to the session it came from, and it leaves this list.
private struct ActionItems: View {
    let sessions: [Session]
    /// Open the recording an item came out of, so the line can be read in
    /// the context that produced it.
    let onOpen: (Session.ID) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var items: [SessionStore.TrackedAction] = []
    @State private var showingDone = false
    @State private var failure: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
            Divider().overlay(Studio.lineSubtle)
            content
            Divider().overlay(Studio.lineSubtle)
            footer
        }
        .frame(width: 560, height: 520)
        .background(Studio.surface)
        .onAppear(perform: load)
        .onChange(of: showingDone) { load() }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: Studio.Space.xs) {
            Text("Action Items")
                .font(.system(size: 20, weight: .semibold))
                .foregroundStyle(Studio.textPrimary)
            Text("Everything still open, across every recording.")
                .font(.system(size: 13))
                .foregroundStyle(Studio.textSecondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(Studio.Space.l)
    }

    @ViewBuilder
    private var content: some View {
        if items.isEmpty {
            Empty(
                title: showingDone ? "Nothing Yet" : "Nothing Open",
                symbol: "checkmark.circle",
                message: showingDone
                    ? "Summaries have not turned up any action items."
                    : "Everything from your summaries is ticked off.")
                .frame(maxHeight: .infinity)
        } else {
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(items) { tracked in
                        row(tracked)
                        if tracked.id != items.last?.id {
                            Divider().overlay(Studio.lineSubtle)
                        }
                    }
                }
            }
        }
    }

    private func row(_ tracked: SessionStore.TrackedAction) -> some View {
        VStack(alignment: .leading, spacing: Studio.Space.xs) {
            ActionRow(item: tracked.item) { toggle(tracked) }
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
            .padding(.leading, 26)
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
            }
            Spacer(minLength: Studio.Space.m)
            Button("Done") { dismiss() }
                .keyboardShortcut(.cancelAction)
        }
        .padding(Studio.Space.l)
    }

    private func load() {
        items = SessionStore.actionItems(in: sessions, includingDone: showingDone)
    }

    private func toggle(_ tracked: SessionStore.TrackedAction) {
        do {
            try SessionStore.setActionItem(
                at: tracked.index, done: !tracked.item.done, in: tracked.session.dir)
            failure = nil
            load()
        } catch {
            failure = "Could not save that: \(error.localizedDescription)"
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
private struct SpeakerManager: View {
    /// So the sessions list can pick up names that changed underneath it.
    let onChanged: () -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var names: [String] = []
    @State private var renaming: String?
    @State private var typed = ""
    @State private var forgetting: String?
    @State private var failure: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
            Divider().overlay(Studio.lineSubtle)
            content
            Divider().overlay(Studio.lineSubtle)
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
            Text("Voices Meetfacts recognises, so it can label them without being asked again.")
                .font(.system(size: 13))
                .foregroundStyle(Studio.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(Studio.Space.l)
    }

    @ViewBuilder
    private var content: some View {
        if names.isEmpty {
            Empty(
                title: "No Voices Yet",
                symbol: "person.2",
                message: "Name a speaker above a transcript and the voice is remembered here.")
                .frame(maxHeight: .infinity)
        } else {
            ScrollView {
                VStack(spacing: 0) {
                    ForEach(names, id: \.self) { name in
                        row(name)
                        if name != names.last { Divider().overlay(Studio.lineSubtle) }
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
                Text(name)
                    .font(.system(size: 14))
                    .foregroundStyle(Studio.textPrimary)
                Spacer(minLength: 0)
                Button("Rename") {
                    typed = name
                    renaming = name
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
        names = SpeakerRegistry().profiles.map(\.name)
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
            var registry = SpeakerRegistry()
            try change(&registry)
            failure = nil
            load()
            onChanged()
        } catch {
            failure = "\(error.localizedDescription)"
        }
    }
}

// MARK: -

private struct Empty<Actions: View>: View {
    let title: String
    let symbol: String
    var message: String?
    var progress: Bool = false
    @ViewBuilder var actions: Actions

    var body: some View {
        ContentUnavailableView {
            Label(title, systemImage: symbol)
        } description: {
            if let message { Text(message) }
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

/// Internal rather than file-private: the player strip formats the same
/// clock, and two copies of it would drift apart.
enum Format {
    static func duration(_ seconds: TimeInterval) -> String {
        let total = Int(seconds)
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
