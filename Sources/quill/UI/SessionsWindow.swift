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

    /// Set by `quill sessions`, which has nothing to do once the window is
    /// gone. The daemon leaves this nil — closing the window there must not
    /// take the menu bar with it.
    var onClose: (() -> Void)?

    func windowWillClose(_ notification: Notification) {
        // Back to a menu-bar agent: a Dock tile for a recorder that has no
        // window open is clutter, and it is not what quill is.
        if onClose == nil {
            NSApp.setActivationPolicy(.accessory)
        }
        onClose?()
    }

    func show() {
        if let window {
            // Rebuilt on every open: sessions are written by the daemon while
            // this window sits closed, and a stale list is worse than none.
            window.contentView = NSHostingView(rootView: SessionsView())
            present(window)
            return
        }

        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 1000, height: 640),
            styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
            backing: .buffered,
            defer: false)
        window.title = "Sessions"
        // The sidebar runs under the title bar, as it does in Mail and Notes.
        window.titlebarAppearsTransparent = false
        window.titleVisibility = .visible
        window.contentView = NSHostingView(rootView: SessionsView())
        window.setFrameAutosaveName("quill.sessions")
        window.isReleasedWhenClosed = false
        window.minSize = NSSize(width: 760, height: 460)
        window.delegate = self
        self.window = window
        present(window)
    }

    private func present(_ window: NSWindow) {
        if window.frameAutosaveName.isEmpty || !window.setFrameUsingName("quill.sessions") {
            window.center()
        }
        // .accessory means no Dock tile, no ⌘-Tab entry and no menu bar — and
        // no menu bar means no Edit menu, which is where ⌘C lives. A window
        // you cannot switch to and cannot copy out of is not much of a window,
        // so quill becomes a regular app for as long as one is open, and goes
        // back to being a menu-bar agent when it closes.
        NSApp.setActivationPolicy(.regular)
        installMainMenu()
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
    }

    /// The standard Edit menu, and nothing else.
    ///
    /// Deliberately no Quit: ⌘Q here would take the recorder down with the
    /// window, and quitting quill is what the menu bar item is for.
    private func installMainMenu() {
        guard NSApp.mainMenu == nil else { return }
        let main = NSMenu()

        let appItem = NSMenuItem()
        let appMenu = NSMenu()
        appMenu.addItem(
            withTitle: "Hide quill", action: #selector(NSApplication.hide(_:)), keyEquivalent: "h")
        appMenu.addItem(.separator())
        appMenu.addItem(
            withTitle: "Close Window", action: #selector(NSWindow.performClose(_:)),
            keyEquivalent: "w")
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
    @State private var sessions: [Session] = SessionStore.list()
    /// A set, not one id: the list supports shift- and command-click so a
    /// run of old sessions can be cleared in one go.
    @State private var selection: Set<Session.ID> = []
    @State private var pane: Pane = .transcript

    @State private var sort: SessionSort = .init(rawValue: Config.sessionSort() ?? "") ?? .newest
    @State private var accent: Accent = Accent.named(Config.accent())
    @State private var appearance: AppearanceMode = AppearanceMode.named(Config.appearanceMode())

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

    var body: some View {
        NavigationSplitView {
            sidebar
        } detail: {
            detail
        }
        .navigationSplitViewStyle(.balanced)
        .tint(accent.color)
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
        .onAppear {
            if selection.isEmpty, let first = ordered.first?.id { selection = [first] }
        }
    }

    /// A small flat mark and the product name, above search. The art
    /// direction is explicit that large logo artwork does not belong behind
    /// conversation text — this is the one place identity appears.
    private var libraryHeader: some View {
        HStack(spacing: Studio.Space.s) {
            Image(systemName: "feather")
                .font(.system(size: 17, weight: .medium))
                .foregroundStyle(Studio.accentInk)
            Text("Quill")
                .font(.system(size: 17, weight: .semibold))
                .foregroundStyle(Studio.textPrimary)
        }
        .padding(.horizontal, Studio.Space.m)
        .padding(.top, Studio.Space.s)
        .padding(.bottom, Studio.Space.xs)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    /// Where the files are, and nothing more. Deliberately not a claim about
    /// encryption, certification, or the network.
    private var libraryFooter: some View {
        Text("Stored on this Mac")
            .font(.system(size: 12))
            .foregroundStyle(Studio.textSecondary)
            .padding(.horizontal, Studio.Space.m)
            .padding(.vertical, Studio.Space.s)
            .frame(maxWidth: .infinity, alignment: .leading)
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

    private func persist(accent newAccent: Accent) {
        accent = newAccent
        try? Config.set("accent", to: newAccent.rawValue)
    }

    private func persist(appearance newAppearance: AppearanceMode) {
        appearance = newAppearance
        try? Config.set("appearance", to: newAppearance.rawValue)
    }

    @ViewBuilder
    private var detail: some View {
        if let session = selected {
            SessionDetail(
                session: session, pane: $pane, onChanged: reload, query: query,
                sort: sort, onSort: persist(sort:),
                accent: accent, onAccent: persist(accent:),
                appearance: appearance, onAppearance: persist(appearance:)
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
                description: Text("Start one from the feather in the menu bar."))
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
            // A 3pt leading indicator rather than a saturated block. Selection
            // has to be legible without depending on tint alone, and a filled
            // row this size competes with the transcript for attention.
            RoundedRectangle(cornerRadius: 1.5)
                .fill(isSelected ? Studio.accentFill : .clear)
                .frame(width: 3)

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
        .padding(.trailing, Studio.Space.s)
        .frame(minHeight: 56)
        .background(
            RoundedRectangle(cornerRadius: 8)
                .fill(isSelected ? Studio.accentFill.opacity(0.12) : .clear))
        .animation(.easeOut(duration: 0.1), value: isSelected)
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
    let sort: SessionSort
    let onSort: @MainActor (SessionSort) -> Void
    let accent: Accent
    let onAccent: @MainActor (Accent) -> Void
    let appearance: AppearanceMode
    let onAppearance: @MainActor (AppearanceMode) -> Void

    /// Document identity, once, in the content area. Date, duration and
    /// organizer sit beneath it as one readable metadata line — not uppercase
    /// microtext, because this is information rather than decoration.
    private var documentHeader: some View {
        VStack(alignment: .leading, spacing: Studio.Space.xs) {
            Text(session.title)
                .font(.system(size: 24, weight: .semibold))
                .foregroundStyle(Studio.textPrimary)
                .lineLimit(2)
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

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            documentHeader
            Divider().overlay(Studio.lineSubtle)
            Group {
                switch pane {
                case .transcript:
                    TranscriptPane(session: session, query: query, onChanged: onChanged)
                case .summary: SummaryPane(session: session)
                }
            }
        }
        .background(Studio.surface)
        // Title and subtitle belong in the title bar, not stacked on top of
        // the content as another heading competing with the one below it.
        // The title lives in the content header now, not duplicated as a
        // competing toolbar headline. The window keeps its accessible
        // identity through the navigation title, which macOS still uses.
        .navigationTitle(session.title)
        .navigationSubtitle(subtitle)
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
                Menu {
                    Picker("Sort", selection: sortBinding) {
                        ForEach(SessionSort.allCases) { order in
                            Label(order.label, systemImage: order.symbol).tag(order)
                        }
                    }
                    .pickerStyle(.inline)

                    Divider()

                    Picker("Appearance", selection: appearanceBinding) {
                        ForEach(AppearanceMode.allCases) { mode in
                            Label(mode.label, systemImage: mode.symbol).tag(mode)
                        }
                    }
                    .pickerStyle(.inline)

                    Divider()

                    Picker("Highlight", selection: accentBinding) {
                        ForEach(Accent.allCases) { option in
                            Label {
                                Text(option.label)
                            } icon: {
                                Image(systemName: "circle.fill").foregroundStyle(option.swatch)
                            }
                            .tag(option)
                        }
                    }
                    .pickerStyle(.inline)
                } label: {
                    Label("View Options", systemImage: "slider.horizontal.3")
                }
                .help("Sort order and highlight colour")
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

    /// Menu pickers need a Binding; the state lives a level up so the choice
    /// can be written to the config file in one place.
    private var sortBinding: Binding<SessionSort> {
        Binding(get: { sort }, set: onSort)
    }

    private var accentBinding: Binding<Accent> {
        Binding(get: { accent }, set: onAccent)
    }

    private var appearanceBinding: Binding<AppearanceMode> {
        Binding(get: { appearance }, set: onAppearance)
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
                    onCorrect: { correct(block, to: $0) }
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
            HStack(spacing: 5) {
                Circle().fill(color).frame(width: 8, height: 8)
                Text(speaker).font(.subheadline)
                if !named {
                    Image(systemName: "pencil")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
            }
            .padding(.horizontal, 9)
            .padding(.vertical, 4)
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

    @State private var editing = false
    @State private var draft = ""
    @FocusState private var focused: Bool

    var body: some View {
        // A shared gutter so timestamps align down the page and the text
        // forms one column, rather than every turn starting at its own
        // indent.
        HStack(alignment: .top, spacing: Studio.Space.m) {
            Text(Format.clock(block.startMs))
                .font(.system(size: 11).monospacedDigit())
                .foregroundStyle(Studio.textSecondary)
                .frame(width: 44, alignment: .trailing)
                .padding(.top, 3)
                .accessibilityLabel("at \(Format.clock(block.startMs))")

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
            // Colour is never the only speaker identification: the name is
            // always present beside it.
            Circle()
                .fill(speakerColor)
                .frame(width: 8, height: 8)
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

    var body: some View {
        Group {
            if let summary, !summary.isEmpty {
                ScrollView {
                    VStack(alignment: .leading, spacing: 24) {
                        if !summary.overview.isEmpty {
                            Text(summary.overview)
                                .font(.body)
                                .textSelection(.enabled)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        list("Key Points", "list.bullet", summary.keyPoints)
                        list("Decisions", "checkmark.seal", summary.decisions)
                        if !summary.actionItems.isEmpty {
                            Section(title: "Action Items", symbol: "checklist") {
                                ForEach(Array(summary.actionItems.enumerated()), id: \.offset) {
                                    _, item in
                                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                                        Text(item.task).textSelection(.enabled)
                                        if let owner = item.owner, !owner.isEmpty {
                                            Text(owner)
                                                .font(.caption)
                                                .padding(.horizontal, 6)
                                                .padding(.vertical, 2)
                                                .background(.quaternary, in: Capsule())
                                        }
                                    }
                                }
                            }
                        }
                        if !summary.engine.isEmpty {
                            Text("Generated by \(summary.engine)")
                                .font(.footnote)
                                .foregroundStyle(.secondary)
                        }
                    }
                    .padding(.horizontal, 24)
                    .padding(.vertical, 20)
                    .frame(maxWidth: 760, alignment: .leading)
                    .frame(maxWidth: .infinity, alignment: .center)
                }
            } else if generating {
                Empty(
                    title: "Summarizing…",
                    symbol: "sparkles",
                    message: "Reading the transcript on this machine. This can take a minute.",
                    progress: true)
            } else {
                Empty(
                    title: loaded ? "No Summary" : "Loading…",
                    symbol: "doc.text",
                    message: loaded ? summaryMessage : nil
                ) {
                    if loaded && session.hasTranscript {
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
    }

    private var summaryMessage: String {
        session.hasTranscript
            ? "Summarized on this machine — nothing is sent anywhere."
            : "There is no transcript to summarize yet."
    }

    /// Runs the same path `quill summarize` runs, which also writes summary.md
    /// and summary.json — so a summary made here is the same artefact on disk,
    /// not a UI-only copy.
    private func generate() {
        generating = true
        failure = nil
        Task {
            do {
                summary = try await Summarizer.summarize(session: session.dir)
            } catch {
                // Engine unavailability is the common case (no Ollama model
                // pulled, no Apple Intelligence) and its message already says
                // what to do, so it is shown verbatim rather than flattened.
                failure = "\(error)"
            }
            generating = false
        }
    }

    @ViewBuilder
    private func list(_ title: String, _ symbol: String, _ items: [String]) -> some View {
        if !items.isEmpty {
            Section(title: title, symbol: symbol) {
                ForEach(Array(items.enumerated()), id: \.offset) { _, item in
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Text("•").foregroundStyle(.tertiary)
                        Text(item).textSelection(.enabled)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
        }
    }

    private struct Section<Content: View>: View {
        let title: String
        let symbol: String
        @ViewBuilder var content: Content

        var body: some View {
            VStack(alignment: .leading, spacing: 8) {
                Label(title, systemImage: symbol)
                    .font(.headline)
                    .foregroundStyle(.secondary)
                VStack(alignment: .leading, spacing: 6) { content }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

// MARK: - Speakers

private struct SpeakersPane: View {
    let session: Session
    let onChanged: () -> Void

    @State private var rows: [(label: String, sample: String)] = []
    @State private var loaded = false

    var body: some View {
        Group {
            if rows.isEmpty {
                Empty(
                    title: loaded ? "No Speaker Data" : "Loading…",
                    symbol: "person.2",
                    message: loaded
                        ? "This recording predates speaker detection, or it is turned off." : nil)
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 12) {
                        Text(
                            "Naming a voice updates this transcript and remembers the voice, so later meetings label the same person automatically."
                        )
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.bottom, 4)

                        ForEach(rows, id: \.label) { row in
                            SpeakerCard(
                                session: session,
                                label: row.label,
                                sample: row.sample,
                                onRenamed: refresh)
                        }
                    }
                    .padding(.horizontal, 24)
                    .padding(.vertical, 20)
                    .frame(maxWidth: 680, alignment: .leading)
                    .frame(maxWidth: .infinity, alignment: .center)
                }
            }
        }
        .onAppear {
            guard !loaded else { return }
            refresh()
            loaded = true
        }
    }

    private func refresh() {
        rows = SessionStore.speakers(in: session.dir)
        onChanged()
    }
}

private struct SpeakerCard: View {
    let session: Session
    let label: String
    let sample: String
    let onRenamed: () -> Void

    @State private var typed = ""
    @State private var failure: String?
    @FocusState private var focused: Bool

    private var named: Bool { SessionStore.isNamed(label) }
    private var trimmed: String { typed.trimmingCharacters(in: .whitespaces) }

    var body: some View {
        GroupBox {
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 8) {
                    Image(systemName: named ? "person.crop.circle.badge.checkmark" : "person.crop.circle")
                        .font(.title2)
                        .foregroundStyle(named ? Color.accentColor : .secondary)
                    VStack(alignment: .leading, spacing: 3) {
                        Text(label).font(.headline)
                        if !sample.isEmpty {
                            // Body size, not caption: this line is the only
                            // way to tell "them 2" from "them 3", so it is the
                            // content of the card rather than a footnote. It
                            // scrolls instead of truncating — an ellipsis in
                            // the middle of the sentence you are trying to
                            // recognise is the one place it cannot go.
                            ScrollView(.vertical) {
                                Text("“\(sample)”")
                                    .font(.body)
                                    .foregroundStyle(.secondary)
                                    .textSelection(.enabled)
                                    .fixedSize(horizontal: false, vertical: true)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                            }
                            .scrollIndicators(.never)
                            .frame(maxHeight: 76)
                        }
                    }
                    Spacer(minLength: 0)
                }

                HStack(spacing: 8) {
                    TextField(named ? "Rename" : "Name this speaker", text: $typed)
                        .textFieldStyle(.roundedBorder)
                        .focused($focused)
                        .onSubmit { rename(to: typed) }
                        .frame(maxWidth: 240)
                    Button("Save") { rename(to: typed) }
                        .disabled(trimmed.isEmpty)
                        .keyboardShortcut(.defaultAction)
                    // Only when the calendar gave us attendees. Typing every
                    // name is the fallback, not the intended path.
                    if !session.speakerCandidates.isEmpty {
                        Menu {
                            ForEach(session.speakerCandidates, id: \.self) { candidate in
                                Button(candidate) { rename(to: candidate) }
                            }
                        } label: {
                            Label("From Invite", systemImage: "person.crop.circle.badge.plus")
                        }
                        .menuStyle(.borderlessButton)
                        .fixedSize()
                    }
                    Spacer(minLength: 0)
                }

                if let failure {
                    Label(failure, systemImage: "exclamationmark.triangle")
                        .font(.caption)
                        .foregroundStyle(.red)
                }
            }
            .padding(4)
        }
    }

    private func rename(to name: String) {
        let wanted = name.trimmingCharacters(in: .whitespaces)
        guard !wanted.isEmpty else { return }
        do {
            try SpeakerNaming.rename(label, to: wanted, in: session.dir)
            typed = ""
            failure = nil
            onRenamed()
        } catch {
            failure = "\(error)"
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

private enum Format {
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
