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
        // quill runs as .accessory, so it has no menu bar of its own and does
        // not come forward on its own. Without this the window opens behind
        // whatever you were using and looks like nothing happened.
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
    }
}

// MARK: - Root

private enum Pane: String, CaseIterable, Identifiable {
    case transcript = "Transcript"
    case summary = "Summary"
    case speakers = "Speakers"

    var id: String { rawValue }

    var symbol: String {
        switch self {
        case .transcript: return "text.alignleft"
        case .summary: return "doc.text"
        case .speakers: return "person.2"
        }
    }
}

private struct SessionsView: View {
    @State private var sessions: [Session] = SessionStore.list()
    @State private var selectedID: Session.ID?
    @State private var pane: Pane = .transcript

    @State private var sort: SessionSort = .init(rawValue: Config.sessionSort() ?? "") ?? .newest
    @State private var accent: Accent = Accent.named(Config.accent())

    @State private var query = ""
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

    private var selected: Session? { sessions.first { $0.id == selectedID } }

    var body: some View {
        NavigationSplitView {
            sidebar
        } detail: {
            detail
        }
        .navigationSplitViewStyle(.balanced)
        .tint(accent.color)
        .searchable(text: $query, placement: .sidebar, prompt: "Search all transcripts")
        .task(id: query) { await runSearch() }
        .onAppear {
            if selectedID == nil { selectedID = ordered.first?.id }
        }
    }

    private var sidebar: some View {
        List(selection: $selectedID) {
            if !query.isEmpty && visible.isEmpty && !searching {
                // A ContentUnavailableView inside a List sits oddly; a plain
                // row reads as part of the list, which is what it is.
                Text(query.count < 2 ? "Keep typing…" : "No matches")
                    .foregroundStyle(.secondary)
            }
            ForEach(SessionStore.groupedByMonth(visible)) { group in
                Section(group.title) {
                    ForEach(group.sessions) { session in
                        SessionRow(session: session, matches: hits[session.id]).tag(session.id)
                    }
                }
            }
        }
        .listStyle(.sidebar)
        .navigationSplitViewColumnWidth(min: 240, ideal: 280, max: 360)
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
        if let selectedID, hits[selectedID] == nil {
            self.selectedID = visible.first?.id
        }
    }

    private func persist(sort newSort: SessionSort) {
        sort = newSort
        try? Config.set("session_sort", to: newSort.rawValue)
    }

    private func persist(accent newAccent: Accent) {
        accent = newAccent
        try? Config.set("accent", to: newAccent.rawValue)
    }

    @ViewBuilder
    private var detail: some View {
        if let session = selected {
            SessionDetail(
                session: session, pane: $pane, onChanged: reload, query: query,
                sort: sort, onSort: persist(sort:),
                accent: accent, onAccent: persist(accent:)
            )
            .id(session.id)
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

    var body: some View {
        HStack(spacing: 8) {
            VStack(alignment: .leading, spacing: 2) {
                Text(session.listTitle)
                    .lineLimit(1)
                Text(subtitle)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            Spacer(minLength: 0)
            if let matches {
                Text("\(matches)")
                    .font(.caption.monospacedDigit())
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(.quaternary, in: Capsule())
                    .help("\(matches) matches in this transcript")
            }
        }
        .padding(.vertical, 3)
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

    var body: some View {
        Group {
            switch pane {
            case .transcript: TranscriptPane(session: session, query: query)
            case .summary: SummaryPane(session: session)
            case .speakers: SpeakersPane(session: session, onChanged: onChanged)
            }
        }
        // Title and subtitle belong in the title bar, not stacked on top of
        // the content as another heading competing with the one below it.
        .navigationTitle(session.title)
        .navigationSubtitle(subtitle)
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
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 20) {
                            ForEach(blocks) { block in
                                BlockView(
                                    block: block, query: query,
                                    isCurrentMatch: matches.indices.contains(current)
                                        && matches[current].id == block.id)
                                .id(block.id)
                            }
                        }
                        .padding(.horizontal, 24)
                        .padding(.vertical, 20)
                        .frame(maxWidth: 760, alignment: .leading)
                        .frame(maxWidth: .infinity, alignment: .center)
                    }
                    .safeAreaInset(edge: .top) {
                        if !matches.isEmpty { matchBar(proxy) }
                    }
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

private struct BlockView: View {
    let block: TranscriptBlock
    var query: String = ""
    var isCurrentMatch = false

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                Text(block.speaker)
                    .font(.headline)
                    .foregroundStyle(speakerColor)
                Text(Format.clock(block.startMs))
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.tertiary)
            }
            Text(highlightedText)
                .font(.body)
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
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

    private var speakerColor: Color {
        SpeakerPalette.color(for: SessionStore.colorIndex(for: block.speaker))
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
