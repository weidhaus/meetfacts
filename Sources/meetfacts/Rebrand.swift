import Foundation

/// One-time move of the state the rebrand renamed.
///
/// The app was called quill until 2026-09-29. It kept settings in
/// `~/.config/quill` and the licence, trial stamp and speaker profiles in
/// `~/Library/Application Support/quill`. Meetfacts reads the new names, so
/// without this an existing install comes up with default settings, no named
/// speakers and a trial that looks like it never started.
///
/// Moved rather than copied, and only when the new location does not exist
/// yet: that makes it a no-op from the second launch onwards, and it cannot
/// overwrite state the new name already has. The cost of the move is that a
/// pre-rebrand build left on the same Mac stops seeing its own settings —
/// accepted, because the two are the same product and only one should run.
///
/// Recordings are not touched: they live under `~/Recordings` (or wherever
/// `recordings_dir` points), neither of which carries the product name.
///
/// Not migrated: the trial start date duplicated in the keychain, under
/// service `com.patronum.quill.trial`. The file half moves with the directory
/// above, so the start date survives; the keychain half exists to outlive
/// deleting the app, and a fresh Meetfacts install therefore gets a new thirty
/// days. With no licences sold yet that costs nothing.
enum Rebrand {
    static func migrateStateDirectories() {
        let home = FileManager.default.homeDirectoryForCurrentUser
        move(
            home.appendingPathComponent(".config/quill", isDirectory: true),
            to: home.appendingPathComponent(".config/meetfacts", isDirectory: true))
        move(
            home.appendingPathComponent("Library/Application Support/quill", isDirectory: true),
            to: home.appendingPathComponent(
                "Library/Application Support/Meetfacts", isDirectory: true))
    }

    /// Best-effort throughout: a failed migration must leave the app starting
    /// on defaults, not refusing to start.
    private static func move(_ old: URL, to new: URL) {
        let fm = FileManager.default
        guard fm.fileExists(atPath: old.path), !fm.fileExists(atPath: new.path) else { return }
        try? fm.createDirectory(
            at: new.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? fm.moveItem(at: old, to: new)
    }
}
