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

    private var selected: Session? { sessions.first { $0.id == selectedID } }

    var body: some View {
        NavigationSplitView {
            sidebar
        } detail: {
            detail
        }
        .navigationSplitViewStyle(.balanced)
        .onAppear {
            if selectedID == nil { selectedID = sessions.first?.id }
        }
    }

    private var sidebar: some View {
        List(selection: $selectedID) {
            ForEach(SessionStore.groupedByMonth(sessions)) { group in
                Section(group.title) {
                    ForEach(group.sessions) { session in
                        SessionRow(session: session).tag(session.id)
                    }
                }
            }
        }
        .listStyle(.sidebar)
        .navigationSplitViewColumnWidth(min: 240, ideal: 280, max: 360)
    }

    @ViewBuilder
    private var detail: some View {
        if let session = selected {
            SessionDetail(session: session, pane: $pane, onChanged: reload)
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

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(session.listTitle)
                .lineLimit(1)
            Text(subtitle)
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .lineLimit(1)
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

    var body: some View {
        Group {
            switch pane {
            case .transcript: TranscriptPane(session: session)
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
                Button {
                    NSWorkspace.shared.activateFileViewerSelecting([session.dir])
                } label: {
                    Label("Show in Finder", systemImage: "folder")
                }
                .help("Show this recording in Finder")
            }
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

    /// Read once into state, never from `body`. A transcript is hundreds of
    /// kilobytes of JSON and SwiftUI re-evaluates `body` freely — reading the
    /// file there parses it again on every scroll and resize.
    @State private var blocks: [TranscriptBlock] = []
    @State private var loaded = false

    var body: some View {
        Group {
            if !blocks.isEmpty {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 20) {
                        ForEach(blocks) { block in
                            BlockView(block: block)
                        }
                    }
                    .padding(.horizontal, 24)
                    .padding(.vertical, 20)
                    .frame(maxWidth: 760, alignment: .leading)
                    .frame(maxWidth: .infinity, alignment: .center)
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
}

private struct BlockView: View {
    let block: TranscriptBlock

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                Text(block.speaker)
                    .font(.headline)
                    .foregroundStyle(isMe ? Color.accentColor : .primary)
                Text(Format.clock(block.startMs))
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.tertiary)
            }
            Text(block.text)
                .font(.body)
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var isMe: Bool { block.speaker.lowercased() == "me" }
}

// MARK: - Summary

private struct SummaryPane: View {
    let session: Session

    @State private var summary: MeetingSummary?
    @State private var loaded = false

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
            } else {
                Empty(
                    title: loaded ? "No Summary" : "Loading…",
                    symbol: "doc.text",
                    message: loaded ? "Run `quill summarize` for this recording." : nil)
            }
        }
        .onAppear {
            guard !loaded else { return }
            summary = SessionStore.summary(in: session.dir)
            loaded = true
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
                    VStack(alignment: .leading, spacing: 1) {
                        Text(label).font(.headline)
                        if !sample.isEmpty {
                            Text("“\(sample)”")
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                                .lineLimit(2)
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

private struct Empty: View {
    let title: String
    let symbol: String
    var message: String?

    var body: some View {
        ContentUnavailableView {
            Label(title, systemImage: symbol)
        } description: {
            if let message { Text(message) }
        }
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
