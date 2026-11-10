import AppKit
import Sparkle
import SwiftUI

/// An update the last copy began installing, as `Updater` wrote it down just
/// before Sparkle quit it, or as it quit with one staged to install.
///
/// The installer runs after Meetfacts has gone, so when it fails nothing
/// reaches the old app, and the old app is what comes back. The copy that
/// starts next compares itself with this (`verdict`): still older, within the
/// day — it says so once, and keeps a menu row with the download until it is
/// clicked. The new build instead shows what is new in it, from the notes
/// written down here, and forgets the attempt.
struct UpdateAttempt: Codable, Equatable {
    /// "1.2.14", as people read it.
    var version: String
    /// CFBundleVersion, which is what is compared.
    var build: String
    /// The appcast item's file: the update, to install by hand.
    var download: URL?
    /// The appcast item's description, and its format ("html", "markdown" or
    /// "plain-text"), for What's New.
    var notes: String?
    var notesFormat: String?
    var at: Date
    /// The notification has gone out; the row is all that is left to show.
    var announced = false

    /// How long a failed attempt is news. A Mac asleep for longer than this
    /// after it is not told at all; the update is offered again either way.
    static let freshFor: TimeInterval = 24 * 3_600

    static var url: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Caches/\(LoginItem.label)/update-attempt.json")
    }

    /// What a notification about a failed update, and its menu row, open.
    static let link = "meetfacts:update-failed"

    /// With the notes of every version after the running one up to `item`,
    /// from the appcast last loaded (`loaded`): a Mac that skipped versions
    /// showed only the newest one's.
    @MainActor
    init(_ item: SUAppcastItem, at: Date, running: String = Self.runningBuild) {
        let notes = Self.notes(
            through: Note(item), among: Self.loaded.map(Note.init), after: running)
        self.init(
            version: item.displayVersionString, build: item.versionString, download: item.fileURL,
            notes: notes.text, notesFormat: notes.format, at: at)
    }

    /// The appcast's items, as Sparkle last loaded them.
    @MainActor static var loaded: [SUAppcastItem] = []

    static var runningBuild: String { Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "0" }

    /// One appcast item's notes.
    struct Note: Equatable {
        var version: String
        var build: String
        var text: String?
        var format: String?

        init(version: String, build: String, text: String?, format: String? = nil) {
            (self.version, self.build, self.text, self.format) = (version, build, text, format)
        }

        init(_ item: SUAppcastItem) {
            self.init(version: item.displayVersionString, build: item.versionString,
                      text: item.itemDescription, format: item.itemDescriptionFormat)
        }
    }

    /// `newest`'s notes alone, as they are; with versions between `running`
    /// and it in `items`, every one's as plain text under its version,
    /// newest first. Pure.
    static func notes(through newest: Note, among items: [Note], after running: String) -> (text: String?, format: String?) {
        let compare = SUStandardVersionComparator.default
        let between = items.filter {
            compare.compareVersion($0.build, toVersion: running) == .orderedDescending
                && compare.compareVersion($0.build, toVersion: newest.build) == .orderedAscending
        }
        .sorted { compare.compareVersion($0.build, toVersion: $1.build) == .orderedDescending }
        let sections = ([newest] + between).compactMap { note -> String? in
            let plain = whatsNew(note.text, format: note.format)
            return plain.isEmpty ? nil : "Meetfacts \(note.version)\n\(plain)"
        }
        guard !between.isEmpty, !sections.isEmpty else { return (newest.text, newest.format) }
        return (sections.joined(separator: "\n\n"), "plain-text")
    }

    init(
        version: String, build: String, download: URL?, notes: String? = nil, notesFormat: String? = nil, at: Date
    ) {
        self.version = version
        self.build = build
        self.download = download
        self.notes = notes
        self.notesFormat = notesFormat
        self.at = at
    }

    /// What the copy starting now does about it.
    enum Verdict: Equatable {
        /// Nothing was attempted.
        case none
        /// Old news, or a build past it: forget it.
        case clear
        /// It failed: the notification, and the menu row.
        case announce
        /// It failed and was said: the menu row only.
        case show
        /// This is the build it installed: What's New, then forget it.
        case whatsNew
    }

    /// Pure. Failed means this build is still older than the one being
    /// installed, and the attempt is under `freshFor` old. The very build it
    /// installed shows its notes, however long ago, when there are any.
    static func verdict(_ attempt: UpdateAttempt?, runningBuild: String, now: Date) -> Verdict {
        guard let attempt else { return .none }
        switch SUStandardVersionComparator.default.compareVersion(runningBuild, toVersion: attempt.build) {
        case .orderedSame:
            return whatsNew(attempt.notes, format: attempt.notesFormat).isEmpty ? .clear : .whatsNew
        case .orderedDescending:
            return .clear
        case .orderedAscending:
            let age = now.timeIntervalSince(attempt.at)
            guard age >= 0, age < freshFor else { return .clear }
            return attempt.announced ? .show : .announce
        }
    }

    /// The update to fetch by hand: only an https file from the appcast.
    /// Anything else — a file that was edited on disk, say — is not opened.
    var safeDownload: URL? {
        guard let download, download.scheme?.lowercased() == "https", download.host != nil else { return nil }
        return download
    }

    /// The notification's title, and the menu row's.
    var title: String { "Meetfacts couldn’t install \(version)" }

    /// The notification's body, and the menu row's second line.
    var detail: String {
        safeDownload == nil
            ? "Something on this Mac stopped the update. Click to try again."
            : "Something on this Mac stopped the update. Click to download it, then drag Meetfacts into Applications."
    }

    /// The notes as plain paragraphs. Tags are dropped rather than rendered:
    /// HTML import would fetch whatever images the notes name. Pure.
    static func whatsNew(_ notes: String?, format: String?) -> String {
        guard var text = notes else { return "" }
        if format == nil || format == "html" {
            for (pattern, with) in [
                (#"(?i)<li[^>]*>"#, "\n• "), (#"(?i)<br\s*/?>"#, "\n"), (#"(?i)</(p|h[1-6]|ul|ol|div)>"#, "\n\n"),
                (#"<[^>]+>"#, ""),
            ] {
                text = text.replacingOccurrences(of: pattern, with: with, options: .regularExpression)
            }
            for (entity, char) in [("&lt;", "<"), ("&gt;", ">"), ("&quot;", "\""), ("&#39;", "'"), ("&apos;", "'"), ("&nbsp;", " "), ("&amp;", "&")] {
                text = text.replacingOccurrences(of: entity, with: char)
            }
        } else if format == "markdown" {
            text = text.replacingOccurrences(of: #"(?m)^[ \t]*[-*][ \t]+"#, with: "• ", options: .regularExpression)
                .replacingOccurrences(of: #"(?m)^#+[ \t]*"#, with: "", options: .regularExpression)
                .replacingOccurrences(of: "**", with: "")
        }
        let lines = text.components(separatedBy: .newlines).map { $0.trimmingCharacters(in: .whitespaces) }
        return lines.joined(separator: "\n")
            .replacingOccurrences(of: #"\n{3,}"#, with: "\n\n", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static func read(at url: URL = url) -> UpdateAttempt? {
        guard let data = try? Data(contentsOf: url) else { return nil }
        return try? JSONDecoder().decode(UpdateAttempt.self, from: data)
    }

    /// Not once Uninstall has run: it would leave a trace of what it removed.
    func write(to url: URL = Self.url) {
        guard !Uninstall.done else { return }
        try? FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        guard let data = try? JSONEncoder().encode(self) else { return }
        try? data.write(to: url, options: .atomic)
    }

    static func clear(at url: URL = url) {
        try? FileManager.default.removeItem(at: url)
    }
}

/// What's new in the version that just installed itself: its notes from the
/// appcast, once, in a small window of their own.
struct WhatsNewView: View {
    let version: String
    let notes: String
    let onClose: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: Studio.Space.m) {
            HStack(spacing: Studio.Space.s) {
                Image(nsImage: AppIcon.image(points: 32))
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    Text("What’s new in Meetfacts \(version)")
                        .font(.system(size: 17, weight: .semibold))
                        .foregroundStyle(Studio.textPrimary)
                        .accessibilityAddTraits(.isHeader)
                    Text("Meetfacts is up to date.")
                        .font(.system(size: 12))
                        .foregroundStyle(Studio.textSecondary)
                }
            }
            ScrollView {
                Text(notes)
                    .font(.system(size: 13))
                    .foregroundStyle(Studio.textPrimary)
                    .lineSpacing(2)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(Studio.Space.m)
            }
            .frame(maxHeight: 320)
            .fixedSize(horizontal: false, vertical: true)
            .background(Studio.raised, in: RoundedRectangle(cornerRadius: 8))
            .overlay(RoundedRectangle(cornerRadius: 8).stroke(Studio.lineSubtle))
            HStack {
                Spacer()
                Button("OK", action: onClose)
                    .keyboardShortcut(.defaultAction)
            }
        }
        .padding(Studio.Space.l)
        .frame(width: 460)
        .background(Studio.surface)
    }
}

@MainActor
final class WhatsNewWindow {
    static let shared = WhatsNewWindow()
    private var window: NSWindow?

    /// Nothing when the notes say nothing.
    func show(_ attempt: UpdateAttempt) {
        let notes = UpdateAttempt.whatsNew(attempt.notes, format: attempt.notesFormat)
        guard !notes.isEmpty else { return }
        window?.close()
        let window = NSWindow(
            contentRect: .zero, styleMask: [.titled, .closable], backing: .buffered, defer: false)
        window.title = "What’s New"
        window.isReleasedWhenClosed = false
        let host = NSHostingView(
            rootView: WhatsNewView(version: attempt.version, notes: notes) { [weak window] in window?.close() }
                .preferredColorScheme(AppearanceMode.named(Config.appearanceMode()).colorScheme))
        window.contentView = host
        window.setContentSize(host.fittingSize)
        window.center()
        self.window = window
        // In front, never focused: it turns up after an update, in the
        // middle of whatever was being typed.
        window.orderFrontRegardless()
    }
}

extension Updater {
    /// Every item, for What's New after skipped versions (`UpdateAttempt.loaded`).
    func updater(_ updater: SPUUpdater, didFinishLoading appcast: SUAppcast) {
        UpdateAttempt.loaded = appcast.items
    }
}
