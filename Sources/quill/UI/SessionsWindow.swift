import AppKit
import SwiftUI

/// The sessions window: past recordings, what was said, what it amounted to,
/// and who was speaking.
///
/// A window rather than a deeper menu. The menu bar keeps doing what it does —
/// record, pick devices, show state — and this is the surface for the things a
/// menu is bad at: reading a transcript, and naming voices.
///
/// SwiftUI, hosted in a plain NSWindow. The menu bar stays AppKit because a
/// status item is AppKit, but a list/detail view with editable rows is most of
/// what SwiftUI exists for, and writing it as NSTableView delegates would be
/// several times the code for the same window.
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
            contentRect: NSRect(x: 0, y: 0, width: 940, height: 580),
            styleMask: [.titled, .closable, .miniaturizable, .resizable],
            backing: .buffered,
            defer: false)
        window.title = "quill — Sessions"
        window.contentView = NSHostingView(rootView: SessionsView())
        window.setFrameAutosaveName("quill.sessions")
        window.isReleasedWhenClosed = false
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

// MARK: - Views

private struct SessionsView: View {
    @State private var sessions: [Session] = SessionStore.list()
    @State private var selectedID: Session.ID?

    var body: some View {
        NavigationSplitView {
            List(sessions, selection: $selectedID) { session in
                VStack(alignment: .leading, spacing: 2) {
                    Text(session.title).lineLimit(1)
                    Text(subtitle(session))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                .padding(.vertical, 2)
                .tag(session.id)
            }
            .navigationSplitViewColumnWidth(min: 220, ideal: 260, max: 340)
        } detail: {
            if let session = sessions.first(where: { $0.id == selectedID }) {
                SessionDetail(session: session, onChanged: reload)
                    .id(session.id)
            } else if sessions.isEmpty {
                ContentUnavailableView(
                    "No recordings yet",
                    systemImage: "waveform",
                    description: Text("Start one from the feather in the menu bar."))
            } else {
                ContentUnavailableView(
                    "Select a session", systemImage: "list.bullet.rectangle")
            }
        }
        .onAppear {
            if selectedID == nil { selectedID = sessions.first?.id }
        }
    }

    private func reload() {
        sessions = SessionStore.list()
    }

    private func subtitle(_ session: Session) -> String {
        var parts: [String] = []
        if let started = session.started {
            parts.append(started.formatted(date: .abbreviated, time: .shortened))
        } else {
            parts.append(session.dir.lastPathComponent)
        }
        if let d = session.duration { parts.append(duration(d)) }
        if !session.hasTranscript { parts.append("not transcribed") }
        return parts.joined(separator: " · ")
    }

    private func duration(_ seconds: TimeInterval) -> String {
        let total = Int(seconds)
        let h = total / 3600, m = (total % 3600) / 60
        return h > 0 ? "\(h)h \(m)m" : "\(m)m"
    }
}

private struct SessionDetail: View {
    let session: Session
    let onChanged: () -> Void

    private enum Tab: String, CaseIterable, Identifiable {
        case transcript = "Transcript"
        case summary = "Summary"
        case speakers = "Speakers"
        var id: String { rawValue }
    }

    @State private var tab: Tab = .transcript

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
            Divider()
            Picker("", selection: $tab) {
                ForEach(Tab.allCases) { Text($0.rawValue).tag($0) }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .padding(12)

            switch tab {
            case .transcript: TranscriptPane(session: session)
            case .summary: SummaryPane(session: session)
            case .speakers: SpeakersPane(session: session, onChanged: onChanged)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(session.title).font(.title2).bold().lineLimit(1)
            HStack(spacing: 8) {
                if let started = session.started {
                    Text(started.formatted(date: .complete, time: .shortened))
                }
                if let organizer = session.meeting?.organizer, !organizer.isEmpty {
                    Text("· organised by \(organizer)")
                }
                Spacer()
                Button("Show in Finder") {
                    NSWorkspace.shared.activateFileViewerSelecting([session.dir])
                }
                .buttonStyle(.link)
            }
            .font(.caption)
            .foregroundStyle(.secondary)
        }
        .padding(.horizontal, 12)
        .padding(.top, 12)
    }
}

private struct TranscriptPane: View {
    let session: Session

    /// Read once into state, never from `body`. A transcript is hundreds of
    /// kilobytes of JSON and SwiftUI re-evaluates `body` freely — reading the
    /// file there parses it again on every scroll and resize.
    @State private var transcript: Transcript?
    @State private var loaded = false

    var body: some View {
        Group {
            if let transcript, !transcript.segments.isEmpty {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 10) {
                    ForEach(Array(transcript.segments.enumerated()), id: \.offset) { _, segment in
                        VStack(alignment: .leading, spacing: 2) {
                            Text("\(clock(segment.start_ms))  \(segment.speaker)")
                                .font(.caption.monospaced())
                                .foregroundStyle(.secondary)
                            Text(segment.text).textSelection(.enabled)
                        }
                    }
                }
                .padding(12)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            } else {
                empty(loaded ? "No transcript for this session" : "Loading…")
            }
        }
        .onAppear {
            guard !loaded else { return }
            transcript = SessionStore.transcript(in: session.dir)
            loaded = true
        }
    }

    private func clock(_ ms: Int) -> String {
        let total = ms / 1000
        return String(format: "%02d:%02d:%02d", total / 3600, (total % 3600) / 60, total % 60)
    }
}

private struct SummaryPane: View {
    let session: Session

    /// Same reason as TranscriptPane: loaded once, not from `body`.
    @State private var summary: MeetingSummary?
    @State private var loaded = false

    var body: some View {
        Group {
            if let summary, !summary.isEmpty {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    if !summary.overview.isEmpty {
                        Text(summary.overview).textSelection(.enabled)
                    }
                    section("Key points", summary.keyPoints)
                    section("Decisions", summary.decisions)
                    if !summary.actionItems.isEmpty {
                        VStack(alignment: .leading, spacing: 6) {
                            Text("Action items").font(.headline)
                            ForEach(Array(summary.actionItems.enumerated()), id: \.offset) { _, a in
                                Text("• \(a.task)" + (a.owner.map { " — \($0)" } ?? ""))
                                    .textSelection(.enabled)
                            }
                        }
                    }
                    if !summary.engine.isEmpty {
                        Text("generated by \(summary.engine)")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
                .padding(12)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            } else {
                empty(loaded ? "No summary for this session" : "Loading…")
            }
        }
        .onAppear {
            guard !loaded else { return }
            summary = SessionStore.summary(in: session.dir)
            loaded = true
        }
    }

    @ViewBuilder
    private func section(_ title: String, _ items: [String]) -> some View {
        if !items.isEmpty {
            VStack(alignment: .leading, spacing: 6) {
                Text(title).font(.headline)
                ForEach(Array(items.enumerated()), id: \.offset) { _, item in
                    Text("• \(item)").textSelection(.enabled)
                }
            }
        }
    }
}

private struct SpeakersPane: View {
    let session: Session
    let onChanged: () -> Void

    @State private var rows: [(label: String, sample: String)] = []
    @State private var problem: String?

    var body: some View {
        Group {
            if rows.isEmpty {
                empty("No speaker data — this session predates diarization, or it is disabled")
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 18) {
                        Text(
                            "Naming a voice rewrites this transcript and remembers the voice, so later meetings label the same person automatically."
                        )
                        .font(.caption)
                        .foregroundStyle(.secondary)

                        ForEach(rows, id: \.label) { row in
                            SpeakerRow(
                                session: session,
                                label: row.label,
                                sample: row.sample,
                                onRenamed: refresh)
                        }

                        if let problem {
                            Text(problem).font(.caption).foregroundStyle(.red)
                        }
                    }
                    .padding(12)
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
        }
        .onAppear(perform: refresh)
    }

    private func refresh() {
        rows = SessionStore.speakers(in: session.dir)
        onChanged()
    }
}

private struct SpeakerRow: View {
    let session: Session
    let label: String
    let sample: String
    let onRenamed: () -> Void

    @State private var typed = ""
    @State private var failure: String?

    private var named: Bool { SessionStore.isNamed(label) }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Text(label).font(.headline)
                if named {
                    Image(systemName: "checkmark.circle.fill")
                        .foregroundStyle(.green)
                        .help("Named — the voice is saved")
                }
            }
            if !sample.isEmpty {
                Text("“\(sample)”")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
            }
            HStack(spacing: 8) {
                // Only when the calendar gave us attendees. Typing every name
                // by hand is the fallback, not the intended path.
                if !session.speakerCandidates.isEmpty {
                    Menu("From invite") {
                        ForEach(session.speakerCandidates, id: \.self) { candidate in
                            Button(candidate) { rename(to: candidate) }
                        }
                    }
                    .fixedSize()
                }
                TextField(named ? "Rename" : "Name", text: $typed)
                    .textFieldStyle(.roundedBorder)
                    .frame(maxWidth: 220)
                    .onSubmit { rename(to: typed) }
                Button("Save") { rename(to: typed) }
                    .disabled(trimmed.isEmpty)
            }
            if let failure {
                Text(failure).font(.caption).foregroundStyle(.red)
            }
        }
        .padding(10)
        .background(.quaternary.opacity(0.4), in: RoundedRectangle(cornerRadius: 8))
    }

    private var trimmed: String { typed.trimmingCharacters(in: .whitespaces) }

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

private func empty(_ message: String) -> some View {
    VStack {
        Spacer()
        Text(message).foregroundStyle(.secondary)
        Spacer()
    }
    .frame(maxWidth: .infinity)
}
