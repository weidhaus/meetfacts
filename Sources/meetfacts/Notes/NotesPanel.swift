import AppKit
import SwiftUI

/// The notes being typed for one session, saved as they are typed.
@MainActor
@Observable
final class NotesModel {
    private(set) var dir: URL?
    var title = ""
    var notes = MeetingNotes()
    var draft = "" {
        didSet {
            // Stamped from the first key of a note, not from Return: a note is
            // typed while the thing it is about is being said, and a long one
            // would otherwise point a minute past it.
            if oldValue.isEmpty, !draft.isEmpty { draftStartedAt = elapsed?() }
            if draft.isEmpty { draftStartedAt = nil }
        }
    }
    private var draftStartedAt: TimeInterval?
    /// How far into the recording it is, while this session is recording.
    var elapsed: (() -> TimeInterval?)?
    var templates: [SummaryTemplate] = []
    /// The session's own choice; nil lets the rules pick.
    var choice: String?
    /// What the rules would pick, and why, for "Automatic (…)".
    var automatic: (name: String, why: String?) = ("General", nil)
    var saveFailure: String?

    var recording: Bool { elapsed != nil }

    func open(dir: URL, title: String, elapsed: (() -> TimeInterval?)?) {
        if self.dir != dir {
            self.dir = dir
            notes = MeetingNotes.load(in: dir)
            draft = ""
            saveFailure = nil
        }
        self.title = title
        self.elapsed = elapsed
        refreshTemplates()
    }

    func refreshTemplates() {
        guard let dir else { return }
        templates = SummaryTemplate.all()
        choice = SummaryTemplate.choice(in: dir)
        let session = SessionStore.load(dir: dir)
        let picked = SummaryTemplate.resolve(
            chosen: nil, title: session.meeting?.title ?? session.name, templates: templates)
        automatic = (picked.template.name, picked.reason.sentence)
    }

    func add() {
        let text = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        let at = (draftStartedAt ?? elapsed?()).map { Int($0) }
        notes.notes.append(.init(at: at, text: text))
        draft = ""
        save()
    }

    func update(_ id: UUID, to text: String) {
        guard let index = notes.notes.firstIndex(where: { $0.id == id }) else { return }
        notes.notes[index].text = text
        save()
    }

    func remove(_ id: UUID) {
        notes.notes.removeAll { $0.id == id }
        save()
    }

    func choose(_ id: String?) {
        guard let dir else { return }
        do {
            try SummaryTemplate.setChoice(id, in: dir)
            choice = id
        } catch {
            saveFailure = "The template couldn’t be saved: \(error.localizedDescription)"
        }
    }

    /// Every change, at once: a note is on disk the moment it exists.
    private func save() {
        guard let dir else { return }
        do {
            try notes.save(in: dir)
            saveFailure = nil
        } catch {
            saveFailure = "Your notes couldn’t be saved: \(error.localizedDescription). They are still here; copy them before closing."
        }
    }
}

/// A small floating panel for notes during a meeting, over the call.
///
/// Floating and non-activating: it stays above the call's window, in full
/// screen too, and typing in it does not take the call out of the front.
/// Opened from the menu bar's Take Notes… while recording, by itself when a
/// recording starts if that is switched on, or from a session's summary.
@MainActor
final class NotesPanel {
    static let shared = NotesPanel()

    let model = NotesModel()
    private var panel: NSPanel?

    func show(session dir: URL, title: String, elapsed: (() -> TimeInterval?)?) {
        model.open(dir: dir, title: title, elapsed: elapsed)
        let panel = self.panel ?? makePanel()
        self.panel = panel
        panel.title = "Notes"
        if !panel.isVisible {
            panel.contentView = NSHostingView(
                rootView: NotesView(model: model)
                    .preferredColorScheme(AppearanceMode.named(Config.appearanceMode()).colorScheme))
            if !panel.setFrameUsingName(Self.frameName) { place(panel) }
        }
        NSApp.activate(ignoringOtherApps: true)
        panel.makeKeyAndOrderFront(nil)
    }

    /// The recording ended: notes added from now on are "after the meeting".
    func recordingStopped(_ dir: URL) {
        if model.dir == dir { model.elapsed = nil }
    }

    var isShowing: Bool { panel?.isVisible ?? false }

    private static let frameName = "MeetfactsNotes"

    private func makePanel() -> NSPanel {
        let panel = NSPanel(
            contentRect: NSRect(x: 0, y: 0, width: 340, height: 460),
            styleMask: [.titled, .closable, .resizable, .utilityWindow, .nonactivatingPanel],
            backing: .buffered, defer: false)
        panel.isFloatingPanel = true
        panel.level = .floating
        panel.hidesOnDeactivate = false
        panel.becomesKeyOnlyIfNeeded = false
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        panel.isReleasedWhenClosed = false
        panel.minSize = NSSize(width: 280, height: 260)
        panel.setFrameAutosaveName(Self.frameName)
        return panel
    }

    /// Top right, under the menu bar, where it covers the least of a call.
    private func place(_ panel: NSPanel) {
        guard let screen = NSScreen.main?.visibleFrame else { return panel.center() }
        panel.setFrameOrigin(NSPoint(x: screen.maxX - panel.frame.width - 24, y: screen.maxY - panel.frame.height - 24))
    }
}

struct NotesView: View {
    @Bindable var model: NotesModel
    @FocusState private var typing: Bool
    @State private var hovered: UUID?

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()
            if model.notes.notes.isEmpty {
                empty
            } else {
                list
            }
            Divider()
            composer
        }
        .frame(minWidth: 280, minHeight: 260)
        .background(Studio.canvas)
        .onAppear { typing = true }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                if model.recording {
                    Circle().fill(Studio.recordingInk).frame(width: 7, height: 7).accessibilityHidden(true)
                    TimelineView(.periodic(from: .now, by: 1)) { _ in
                        Text("Recording · " + MeetingNotes.stamp(Int(model.elapsed?() ?? 0)))
                            .font(.system(size: 11, weight: .medium).monospacedDigit())
                            .foregroundStyle(Studio.recordingInk)
                    }
                } else {
                    Text("After the meeting")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(Studio.textSecondary)
                }
                Spacer(minLength: 0)
                templateMenu
            }
            Text(model.title)
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(Studio.textPrimary)
                .lineLimit(1)
                .truncationMode(.tail)
        }
        .padding(.horizontal, Studio.Space.m)
        .padding(.vertical, Studio.Space.s)
    }

    /// Which template the summary will use. Knowing in the meeting that it
    /// is a sales call is the best time to say so.
    private var templateMenu: some View {
        Menu {
            Button {
                model.choose(nil)
            } label: {
                if model.choice == nil { Image(systemName: "checkmark") }
                Text("Automatic (\(model.automatic.name))")
            }
            Divider()
            ForEach(model.templates) { template in
                Button {
                    model.choose(template.id)
                } label: {
                    if model.choice == template.id { Image(systemName: "checkmark") }
                    Text(template.name)
                }
            }
        } label: {
            Label(
                model.templates.first { $0.id == model.choice }?.name ?? model.automatic.name,
                systemImage: "doc.text.below.ecg")
                .font(.system(size: 11))
        }
        .menuStyle(.borderlessButton)
        .controlSize(.small)
        .fixedSize()
        .help("The template the summary is written with. Automatic picks one from the meeting’s title.")
    }

    private var empty: some View {
        VStack(alignment: .leading, spacing: Studio.Space.s) {
            Text("Type what matters as it happens. A few words are enough: Meetfacts reads each note against what was being said when you typed it.")
                .font(.system(size: 12))
                .foregroundStyle(Studio.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
            legendRow("exclamationmark", "! budget", "Important: always in the summary")
            legendRow("questionmark", "? who signs off", "A question: answered from the meeting, or marked open")
            legendRow("checklist", "[] send the deck", "Your to-do: an action item for you")
            Spacer(minLength: 0)
        }
        .padding(Studio.Space.m)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    private func legendRow(_ symbol: String, _ example: String, _ meaning: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: Studio.Space.s) {
            Image(systemName: symbol).frame(width: 14).foregroundStyle(Studio.accentInk).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 1) {
                Text(example).font(.system(size: 12, design: .monospaced)).foregroundStyle(Studio.textPrimary)
                Text(meaning).font(.system(size: 11)).foregroundStyle(Studio.textSecondary)
            }
        }
    }

    private var list: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 2) {
                    ForEach(model.notes.notes) { note in
                        row(note).id(note.id)
                    }
                }
                .padding(.vertical, Studio.Space.xs)
            }
            .onChange(of: model.notes.notes.count) {
                if let last = model.notes.notes.last { withAnimation { proxy.scrollTo(last.id, anchor: .bottom) } }
            }
        }
    }

    private func row(_ note: MeetingNotes.Note) -> some View {
        let (mark, _) = note.parsed
        return HStack(alignment: .firstTextBaseline, spacing: Studio.Space.s) {
            Text(note.at.map(MeetingNotes.stamp) ?? "after")
                .font(.system(size: 11).monospacedDigit())
                .foregroundStyle(Studio.textSecondary)
                .frame(width: 44, alignment: .trailing)
            Self.markView(mark)
            // The mark is the icon, so the text is shown without it, and an
            // edit keeps it.
            TextField("", text: Binding(
                get: { note.parsed.body },
                set: { model.update(note.id, to: Self.prefix(mark) + $0) }), axis: .vertical)
                .textFieldStyle(.plain)
                .font(.system(size: 13))
                .foregroundStyle(Studio.textPrimary)
            Button {
                model.remove(note.id)
            } label: {
                Image(systemName: "xmark.circle.fill").foregroundStyle(Studio.textSecondary)
            }
            .buttonStyle(.borderless)
            .opacity(hovered == note.id ? 1 : 0)
            .help("Delete note")
            .accessibilityLabel("Delete note")
        }
        .padding(.horizontal, Studio.Space.s)
        .padding(.vertical, 3)
        .onHover { hovered = $0 ? note.id : (hovered == note.id ? nil : hovered) }
    }

    /// A small dot for a plain note, the mark's symbol for the others.
    @ViewBuilder
    static func markView(_ mark: MeetingNotes.Note.Mark) -> some View {
        Group {
            if mark == .plain {
                Circle().fill(Studio.textSecondary.opacity(0.45)).frame(width: 4, height: 4)
            } else {
                Image(systemName: symbol(mark))
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(Studio.accentInk)
            }
        }
        .frame(width: 12)
        .accessibilityLabel(spoken(mark))
    }

    static func prefix(_ mark: MeetingNotes.Note.Mark) -> String {
        switch mark {
        case .plain: return ""
        case .important: return "! "
        case .question: return "? "
        case .todo: return "[] "
        }
    }

    static func symbol(_ mark: MeetingNotes.Note.Mark) -> String {
        switch mark {
        case .plain: return "circle.fill"
        case .important: return "exclamationmark"
        case .question: return "questionmark"
        case .todo: return "checklist"
        }
    }

    static func spoken(_ mark: MeetingNotes.Note.Mark) -> String {
        switch mark {
        case .plain: return "Note"
        case .important: return "Important"
        case .question: return "Question"
        case .todo: return "To-do"
        }
    }

    private var composer: some View {
        VStack(alignment: .leading, spacing: 6) {
            if let failure = model.saveFailure {
                Label(failure, systemImage: "exclamationmark.triangle")
                    .font(.system(size: 11))
                    .foregroundStyle(Studio.errorInk)
                    .fixedSize(horizontal: false, vertical: true)
            }
            TextField(model.recording ? "Type a note, press Return" : "Add a note, press Return", text: $model.draft)
                .textFieldStyle(.roundedBorder)
                .focused($typing)
                .onSubmit { model.add(); typing = true }
            HStack(spacing: Studio.Space.s) {
                ForEach([("!", "Important"), ("?", "Question"), ("[]", "To-do")], id: \.0) { prefix, name in
                    Button {
                        if !model.draft.hasPrefix(prefix) { model.draft = prefix + " " + model.draft }
                        typing = true
                    } label: {
                        Text("\(prefix) \(name)").font(.system(size: 11))
                    }
                    .buttonStyle(.accessoryBar)
                    .help("Start the note with \(prefix)")
                }
                Spacer(minLength: 0)
            }
        }
        .padding(Studio.Space.m)
    }
}
