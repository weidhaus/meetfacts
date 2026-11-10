import AppKit
import SwiftUI

/// Asking the others before recording them.
///
/// Recording someone's private words without their agreement is an offence
/// in Germany (§ 201 StGB), and for work conversations the GDPR wants consent
/// asked for before recording starts and given actively. So, with the step
/// on, every recording starts here (D12): Meetfacts shows the question, the
/// owner reads it out, and the microphone opens only after "Everyone
/// Agreed". The others' yes is then in the first seconds of the recording;
/// the session keeps a record of the owner's tap. Wording from the HoldFn
/// spec, §4.
enum Consent {
    /// Opt-in, off by default: the owner switched the step off on 2026-10-10
    /// (e46389b), and it comes back only for whoever turns it on in Settings
    /// (`consent_enabled`). Read at each start, so the switch applies to the
    /// next recording without a restart. On while the settings file cannot be
    /// read: whether the step was wanted is then unknown, so it is asked.
    static var isEnabled: Bool { Config.isUnreadable() || Config.consentEnabled() }

    enum Language: String, CaseIterable, Identifiable, Sendable {
        case deSie = "de-Sie"
        case deDu = "de-du"
        case en

        var id: String { rawValue }

        var label: String {
            switch self {
            case .deSie: return "Deutsch, Sie"
            case .deDu: return "Deutsch, du"
            case .en: return "English"
            }
        }

        /// What the owner reads out before starting.
        var question: String { question(elsewhere: false) }

        /// `elsewhere`: summaries are written on another machine
        /// (`SessionStore.summaryHost`), which then gets the transcript, so
        /// "isn't shared with anyone" would be untrue.
        func question(elsewhere: Bool) -> String {
            let german =
                "Bevor wir anfangen: Ich würde unser Gespräch gern aufnehmen, damit ich es später "
                + "als Text und Zusammenfassung nachlesen kann. "
                + (elsewhere
                    ? "Die Aufnahme bleibt bei mir; das Transkript geht zum Zusammenfassen an einen Server, "
                        + "den ich dafür nutze. "
                    : "Die Aufnahme bleibt bei mir und geht an niemanden weiter. ")
            switch self {
            case .deSie: return german + "Sind Sie damit einverstanden?"
            case .deDu: return german + "Bist du einverstanden?"
            case .en:
                return "Before we start: I’d like to record this conversation so I can read it back "
                    + "later as text and a summary. "
                    + (elsewhere
                        ? "The recording stays with me; the transcript goes to a server I use to write the summary. "
                        : "The recording stays with me and isn’t shared with anyone. ")
                    + "Is that all right with you?"
            }
        }

        /// Asked again once the recording runs, so the yes is on it.
        var afterStart: String {
            self == .en
                ? "We’re recording now – is everyone OK with that?"
                : "Die Aufnahme läuft – sind alle einverstanden?"
        }

        func quoted(_ text: String) -> String {
            self == .en ? "“\(text)”" : "„\(text)“"
        }

        /// Meetfacts has no recording language (Parakeet detects it), so the
        /// first of the Mac's languages it has wording for; formal German,
        /// because the people on a call are more often Sie than du.
        static func preferred(_ languages: [String] = Locale.preferredLanguages) -> Language {
            let code = languages.lazy
                .compactMap { Locale(identifier: $0).language.languageCode?.identifier }
                .first { $0 == "de" || $0 == "en" }
            return code == "de" ? .deSie : .en
        }
    }

    /// The owner's tap on "Everyone Agreed". Required to start a recording
    /// while `Consent.isEnabled`; `askThenStart` passes nil only when the step is off.
    struct Record: Sendable {
        let confirmedAt: Date
        let language: Language
        /// The question asked was the one for a summary server elsewhere.
        var summaryElsewhere = false

        var json: [String: String] {
            [
                "confirmed_at": ISO8601DateFormatter().string(from: confirmedAt),
                "language": language.rawValue,
                "wording": language.question(elsewhere: summaryElsewhere),
            ]
        }
    }

    /// Written into the session folder before any audio, so a recording that
    /// is interrupted, and has its meta.json rebuilt, still carries the record.
    static let fileName = "consent.json"

    static func stored(in dir: URL) -> Any? {
        guard let data = try? Data(contentsOf: dir.appendingPathComponent(fileName)) else {
            return nil
        }
        return try? JSONSerialization.jsonObject(with: data)
    }
}

/// The question, then — once the recording runs — the question again.
@MainActor
@Observable
final class ConsentModel {
    enum Phase { case asking, starting, recording }

    var phase = Phase.asking
    var language = Consent.Language.preferred()
    /// Summaries are written on another machine (`Language.question(elsewhere:)`).
    var summaryElsewhere = false
    /// The settings file can't be read, which is why this is asked (`Consent.isEnabled`).
    var settingsUnreadable = false
    var onAgreed: (Consent.Record) -> Void = { _ in }
    var onClose: () -> Void = {}
}

struct ConsentView: View {
    @Bindable var model: ConsentModel
    /// The question's height, which the later phases keep, so the panel
    /// does not jump from the question to "Starting…" to the second ask.
    @State private var askingHeight: CGFloat = 0

    var body: some View {
        // On top of each other, not one under the other, while one fades
        // out and the next in.
        ZStack(alignment: .topLeading) {
            if model.phase == .asking {
                asking.transition(.opacity)
            } else {
                afterStart.transition(.opacity)
            }
        }
        .padding(Studio.Space.xl)
        .frame(width: 440)
        .onGeometryChange(for: CGFloat.self, of: \.size.height) { height in
            if model.phase == .asking { askingHeight = height }
        }
        .frame(minHeight: askingHeight, alignment: .top)
        // An opacity change, which Reduce Motion keeps (`Motion`).
        .animation(Motion.crossfade, value: model.phase)
        .background(Studio.surface)
    }

    private var asking: some View {
        VStack(alignment: .leading, spacing: Studio.Space.m) {
            VStack(alignment: .leading, spacing: Studio.Space.xs) {
                Text("Meetfacts isn’t recording yet.").font(.headline)
                    .accessibilityAddTraits(.isHeader)
                Text("In Germany, recording someone without their agreement is an offence (§ 201 StGB). Ask first.")
                    .foregroundStyle(Studio.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
                if model.settingsUnreadable {
                    Text(ConsentView.unreadableNote)
                        .foregroundStyle(Studio.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Text("Ask").font(.headline).padding(.top, Studio.Space.s)
                .accessibilityAddTraits(.isHeader)
            Picker("Language", selection: $model.language) {
                ForEach(Consent.Language.allCases) { Text($0.label).tag($0) }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            question(model.language.question(elsewhere: model.summaryElsewhere))
            Text("If anyone says no, don’t record.")
                .font(.callout)
                .foregroundStyle(Studio.textSecondary)
            HStack {
                Spacer()
                Button("Cancel", role: .cancel) { model.onClose() }
                    .keyboardShortcut(.cancelAction)
                Button("Everyone Agreed") {
                    // A second press before the view changes must not start a second session.
                    guard model.phase == .asking else { return }
                    model.phase = .starting
                    model.onAgreed(Consent.Record(
                        confirmedAt: Date(), language: model.language, summaryElsewhere: model.summaryElsewhere))
                }
                .keyboardShortcut(.defaultAction)
            }
            .padding(.top, Studio.Space.s)
        }
    }

    private var afterStart: some View {
        VStack(alignment: .leading, spacing: Studio.Space.m) {
            if model.phase == .recording {
                Label {
                    Text("Meetfacts is recording.")
                } icon: {
                    Image(systemName: "circle.fill").imageScale(.small).foregroundStyle(Studio.recordingDot)
                }
                .font(.headline)
                .accessibilityAddTraits(.isHeader)
                Text("Ask:").font(.headline).padding(.top, Studio.Space.s)
                    .accessibilityAddTraits(.isHeader)
                question(model.language.afterStart)
                Text("Wait for the yes.")
                    .font(.callout)
                    .foregroundStyle(Studio.textSecondary)
            } else {
                // No question yet: it says the recording runs, and opening the
                // devices has stalled for seconds before; asked now, the yes
                // would land before the file starts.
                Text("Starting…").font(.headline)
                    .accessibilityAddTraits(.isHeader)
            }
            Spacer(minLength: 0)
            HStack {
                Spacer()
                // Dismisses, doesn't confirm: a second Return after "Everyone
                // Agreed" must not hide the question before it is shown.
                Button("Close") { model.onClose() }
                    .keyboardShortcut(.cancelAction)
            }
            .padding(.top, Studio.Space.s)
        }
    }

    static let unreadableNote =
        "Meetfacts can’t read its settings file, so it asks before every recording until that’s fixed."

    private func question(_ text: String) -> some View {
        Text(model.language.quoted(text))
            .font(.body)
            .textSelection(.enabled)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// A small floating panel rather than a sheet: Meetfacts is a menu-bar agent
/// with no window to hang a sheet from.
@MainActor
final class ConsentPanel {
    private let model = ConsentModel()
    private var panel: NSPanel?
    private var autoClose: Task<Void, Never>?

    /// Show the question; `onAgreed` runs on "Everyone Agreed", never on
    /// Cancel or on closing the panel. Asking again while it is open only
    /// brings it forward.
    func ask(onAgreed: @escaping (Consent.Record) -> Void) {
        autoClose?.cancel()
        model.onAgreed = onAgreed
        model.onClose = { [weak self] in self?.close() }
        let panel = self.panel ?? makePanel()
        self.panel = panel
        if !panel.isVisible || model.phase != .asking {
            model.phase = .asking
            model.language = .preferred()
            model.summaryElsewhere = SessionStore.summaryHost() != nil
            model.settingsUnreadable = Config.isUnreadable()
            // Rebuilt per ask so a change of appearance in Settings applies.
            let host = NSHostingView(
                rootView: ConsentView(model: model)
                    .preferredColorScheme(AppearanceMode.named(Config.appearanceMode()).colorScheme))
            panel.contentView = host
            // Sized now, not on the next layout pass, or it centres a zero rect.
            panel.setContentSize(host.fittingSize)
            panel.center()
        }
        NSApp.activate(ignoringOtherApps: true)
        panel.makeKeyAndOrderFront(nil)
    }

    /// The recording runs: ask once more, on the record, then get out of the
    /// way (`autoCloseDelay`). The change said aloud, as under VoiceOver it
    /// is otherwise silent; its going needs no word, since with VoiceOver on
    /// it stays until Close.
    func recordingStarted() {
        guard let panel, panel.isVisible else { return }
        model.phase = .recording
        Self.say(Self.recordingAnnouncement(model.language), on: panel)
        guard let delay = Self.autoCloseDelay(voiceOver: NSWorkspace.shared.isVoiceOverEnabled) else { return }
        autoClose = Task { [weak self] in
            try? await Task.sleep(for: delay)
            guard !Task.isCancelled else { return }
            self?.close()
        }
    }

    /// Ten seconds is enough to read the question, not to find it with
    /// VoiceOver and read it out: then it stays until Close.
    nonisolated static func autoCloseDelay(voiceOver: Bool) -> Duration? {
        voiceOver ? nil : .seconds(10)
    }

    nonisolated static func recordingAnnouncement(_ language: Consent.Language) -> String {
        "Meetfacts is recording. Ask: \(language.afterStart)"
    }

    /// Medium: queued behind the menu bar's own "Recording", not cutting it off.
    private static func say(_ text: String, on element: Any) {
        NSAccessibility.post(
            element: element, notification: .announcementRequested,
            userInfo: [.announcement: text, .priority: NSAccessibilityPriorityLevel.medium.rawValue])
    }

    func close() {
        autoClose?.cancel()
        panel?.orderOut(nil)
    }

    private func makePanel() -> NSPanel {
        let panel = NSPanel(
            contentRect: .zero, styleMask: [.titled, .closable], backing: .buffered, defer: false)
        // Neutral: the same panel stays up once the recording runs.
        panel.title = "Recording Consent"
        panel.isFloatingPanel = true
        // Stays up while the owner clicks back into the call to read it out.
        panel.hidesOnDeactivate = false
        // And over a full-screen call, which is where it is needed.
        panel.collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary]
        panel.isReleasedWhenClosed = false
        return panel
    }
}
