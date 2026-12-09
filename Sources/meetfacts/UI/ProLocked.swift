import AppKit
import SwiftUI

/// Stands in for a control that Pro would have.
///
/// Shown in the control's place rather than as a greyed-out copy of it: a
/// disabled switch invites clicking and says nothing about why it will not
/// move. This says what the feature does, and what happens without it — the
/// second half matters, because the free tier is meant to be worth using
/// rather than a demo with the lights off. And it says how to get it: a lock
/// with no way to open it is a dead end.
struct ProLocked: View {
    let headline: String
    let blurb: String
    /// What still works without it.
    var note: String?

    init(feature: ProFeature, note: String? = nil) {
        headline = "\(feature.label) \(feature.isPlural ? "are" : "is") a Pro feature"
        blurb = feature.blurb
        self.note = note
    }

    /// For a control that needs Pro without being a feature of its own —
    /// Reminders gets its action items from summaries, which are.
    init(headline: String, blurb: String, note: String? = nil) {
        self.headline = headline
        self.blurb = blurb
        self.note = note
    }

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: Studio.Space.s) {
            Image(systemName: "lock")
                .font(.system(size: 11))
                .foregroundStyle(Studio.textSecondary)
            VStack(alignment: .leading, spacing: 2) {
                Text(headline)
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(Studio.textPrimary)
                Text(blurb)
                    .font(.system(size: 12))
                    .foregroundStyle(Studio.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
                if let note {
                    Text(note)
                        .font(.system(size: 12))
                        .foregroundStyle(Studio.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                BuyPro(bundle: false)
                    .padding(.top, Studio.Space.xs)
            }
        }
    }
}

extension ProFeature {
    /// "Automatic summaries are", "Calendar is".
    var isPlural: Bool {
        switch self {
        case .summaries, .autoSummary, .meetingAlerts: return true
        case .autoName, .calendar: return false
        }
    }
}

/// Where Pro is bought: Polar's hosted checkout, in the browser.
enum Purchase {
    static let pro = "https://buy.polar.sh/polar_cl_w2YPPOxi0BtRwjFWA8bEOkjhY2l1d0EevTmWC1dWGT8"
    static let bundle = "https://buy.polar.sh/polar_cl_RSwLYMVnvF0ECCj4mCmNPny3xAdC1yITpM36c2bi32y"

    /// The checkout in German when that is the language the person reads
    /// first; Polar's default otherwise. Only the first preference counts —
    /// German listed second means they would rather read something else.
    static func url(_ base: String, languages: [String] = Locale.preferredLanguages) -> URL {
        let first = languages.first.map { Locale(identifier: $0).language.languageCode }
        let german = first == .german
        // Both bases are constants above, so this cannot be nil.
        return URL(string: german ? base + "?locale=de" : base)!
    }
}

/// "Buy Meetfacts Pro…", the way in for a key already bought, and
/// optionally the bundle with HoldFn.
struct BuyPro: View {
    /// The bundle offer is for the licence pane, where the buying decision
    /// is made; repeating it under every lock is a sales page.
    var bundle = true
    /// Off in the licence pane, where the key field is right there. Under a
    /// lock, someone who has already paid needs a way past it that is not
    /// paying again.
    var enterKey = true

    var body: some View {
        HStack(spacing: Studio.Space.m) {
            Button("Buy Meetfacts Pro…") { buy(Purchase.pro) }
                .help("Opens Polar’s checkout in your browser")
            if enterKey {
                Button("Enter Licence Key…") {
                    SessionsWindowController.shared.show(settings: true, tab: .licence)
                }
                .help("Settings › Licence")
            }
            if bundle {
                Button("Bundle with HoldFn…") { buy(Purchase.bundle) }
                    .buttonStyle(.link)
                    // The window's accent rather than the system link blue,
                    // which reads as a different app's control.
                    .foregroundStyle(Studio.accentInk)
                    .help("Meetfacts Pro and HoldFn together, from Polar’s checkout in your browser")
            }
        }
    }

    /// The checkout, and a look at the clipboard once something new is
    /// copied: the way back to the licence pane with the key from the email.
    private func buy(_ base: String) {
        ClipboardKey.boughtAt = (NSPasteboard.general.changeCount, Date())
        NSWorkspace.shared.open(Purchase.url(base))
    }
}
