import Foundation

/// quill was renamed Meetfacts, under a new bundle identifier and a new feed.
/// This feed cannot deliver it — Sparkle only installs a bundle carrying
/// quill's own name or identifier — so the last quill release says where to
/// go instead. It installs and deletes nothing: Meetfacts' first launch moves
/// the settings and speaker profiles itself.
enum MeetfactsNotice {
    /// Meetfacts' own site rather than a release or a disk image, so the link
    /// never names a version that later stops being the current one. It was
    /// the releases page of `weidhaus/downloads`, which is private and so a
    /// 404 to everyone this notice is for (WEI-303).
    static let downloadPage = URL(string: "https://meetfacts.com/")!

    /// Where Meetfacts installs itself, and where its disk image puts it.
    static let installedApp = URL(fileURLWithPath: "/Applications/meetfacts.app")

    /// Meetfacts takes quill's settings on its first launch and records the
    /// same microphone and system audio, so once it is installed quill should
    /// not start beside it.
    static var isInstalled: Bool {
        Bundle(url: installedApp)?.bundleIdentifier == "com.meetfacts.Meetfacts"
    }

    /// Once, ever. A notification is a moment; the menu item stays. Kept in
    /// quill's own defaults rather than the settings folder Meetfacts moves.
    static func postOnce() {
        let key = "meetfactsNoticeShown"
        guard !UserDefaults.standard.bool(forKey: key) else { return }
        UserDefaults.standard.set(true, forKey: key)
        notifyUser(
            title: "Quill is now Meetfacts",
            body: "This is the last Quill update. Choose “Meetfacts replaces Quill — Download…” "
                + "in the Quill menu. Meetfacts keeps your recordings and settings; macOS asks "
                + "for its permissions again. Once Meetfacts is in Applications, Quill no longer starts.")
    }
}
