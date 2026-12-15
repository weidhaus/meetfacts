import Foundation
import Synchronization

/// The 30-day trial, stored in two places.
///
/// No account, no email, no sign-up: the trial starts because the app opened.
/// That is a deliberate product decision, and it means the start date is the
/// only thing standing between a fresh install and unlimited Pro — so it is
/// written both to Application Support and to the keychain, and the *earlier*
/// of the two wins. Dragging the app to the Trash takes the first with it and
/// leaves the second.
///
/// A determined person can still clear both. That is accepted: every offline
/// scheme has this property, the alternative is a server, and the people who
/// would bother were never going to pay.
enum Trial {
    static let days = 30

    /// Overridable so tests never touch the real trial — clobbering it would
    /// silently hand this Mac another thirty days, or take them away.
    ///
    /// DEBUG only, and this one matters more than the service names below: it is
    /// an arbitrary filesystem path the app then reads *and writes*. Nobody can
    /// set the environment of a process they do not already own, so the realistic
    /// impact today is nil — but an env-controlled write path is exactly the
    /// thing that stops being harmless the day this app gains a helper.
    static var supportURL: URL {
        #if DEBUG
            if let override = ProcessInfo.processInfo.environment["MEETFACTS_TRIAL"],
                !override.isEmpty
            {
                return URL(fileURLWithPath: (override as NSString).expandingTildeInPath)
            }
        #endif
        return FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/Meetfacts/trial")
    }

    static var keychainService: String {
        #if DEBUG
            if let override = ProcessInfo.processInfo.environment["MEETFACTS_TRIAL_SERVICE"],
                !override.isEmpty
            {
                return override
            }
        #endif
        return "com.meetfacts.Meetfacts.trial"
    }

    /// When the trial began, as the clock reads time now, or nil if it never
    /// has: the stored start (`stored`), moved back by however far the clock
    /// is behind the latest time it has been seen at (`latest`), so setting
    /// it back does not lengthen the trial.
    static func started() -> Date? {
        guard let start = stored() else { return nil }
        let clock = Date()
        return started(start, clock: clock, latest: latest(clock))
    }

    /// The earlier of the two records: a reinstall writes a new file beside a
    /// keychain item that remembers the first run, and the older date is the
    /// true one.
    static func stored() -> Date? {
        [fileDate(), keychainDate()].compactMap { $0 }.min()
    }

    /// `start`, moved back by however far `clock` is behind `latest`. Pure.
    static func started(_ start: Date, clock: Date, latest: Date) -> Date {
        start.addingTimeInterval(-max(0, latest.timeIntervalSince(clock)))
    }

    /// Begin the trial if it has not begun, and repair a half-missing record.
    ///
    /// Idempotent, and safe to call on every launch. Writing both sides every
    /// time is what puts the keychain item back after the app was deleted and
    /// reinstalled — without it, the second install would start over.
    @discardableResult
    static func startIfNeeded(now: Date = Date()) -> Date {
        // Whole seconds, because that is all the stored form keeps. Returning
        // the sub-second `now` would hand back a date that never equals what
        // the next read produces.
        let begin = stored() ?? Date(timeIntervalSince1970: now.timeIntervalSince1970.rounded(.down))
        let file = fileDate() != begin, keychain = keychainDate() != begin
        if file { writeFile(begin) }
        if keychain { writeKeychain(begin) }
        if file || keychain {
            let to = [file ? supportURL.path : nil, keychain ? "the keychain" : nil].compactMap { $0 }
            logError(Data(
                "trial: wrote its start, \(ISO8601DateFormatter().string(from: begin)), to \(to.joined(separator: " and "))\n".utf8))
        }
        return begin
    }

    /// Whole days left, floored at zero. Never negative: "−4 days left" is not
    /// a thing anyone needs to read.
    ///
    /// Counted in real elapsed time by `Elapsed.days`, not in local calendar
    /// days — see the note there for why a trial crossing a DST change used
    /// to be a day out. The same function measures the licence's offline
    /// grace window, so the two can no longer disagree.
    static func daysLeft(from start: Date, now: Date = Date()) -> Int {
        max(0, days - Elapsed.days(from: start, to: now))
    }

    /// When a trial begun at `start` ends.
    static func end(started start: Date) -> Date {
        start.addingTimeInterval(Double(days) * 86_400)
    }

    // MARK: - The clock set back

    /// The latest time the clock has been seen at, kept beside the trial
    /// file by the menu-bar app (`keepSeen`).
    static var seenURL: URL { supportURL.appendingPathExtension("seen") }

    /// How often `seenURL` is written while the app runs: a clock set back
    /// by less than this, across a relaunch, gains at most that much.
    static let seenEvery: TimeInterval = 6 * 3600

    /// How far past the continuous clock's count the latest time seen may
    /// move within a run, for the wall clock's own corrections.
    static let slack: TimeInterval = 600

    private struct Seen {
        var keeping = false
        /// The first look of this run, and `MicRecorder.continuous` then.
        var first: (latest: Date, tick: TimeInterval)?
        var written: Date?
    }

    private static let seen = Mutex(Seen())

    /// The menu-bar app keeps the latest time seen (`Run`). The CLI and
    /// selftest neither read nor write it: they take the clock as it is.
    static func keepSeen() { seen.withLock { $0.keeping = true } }

    /// The latest time this Mac has been seen at: `clock`, or — set back
    /// since — the latest before, moved on by the time this process has run.
    /// Only a launch's first look takes the clock as far forward as it
    /// reads; after it, the clock counts only as far as the continuous clock
    /// has run (`latest(clock:tick:first:)`).
    /// ponytail: across a relaunch, time while the app was not running is
    /// not counted; a forward jump seen at a launch stays until the clock passes it.
    static func latest(_ clock: Date = Date()) -> Date {
        seen.withLock { state in
            guard state.keeping else { return clock }
            let tick = MicRecorder.continuous
            if state.first == nil {
                let kept = (try? String(contentsOf: seenURL, encoding: .utf8))
                    .flatMap { ISO8601DateFormatter().date(from: $0.trimmingCharacters(in: .whitespacesAndNewlines)) }
                state.written = kept
                state.first = (max(clock, kept ?? clock), tick)
            }
            let latest = latest(clock: clock, tick: tick, first: state.first)
            if state.written.map({ latest.timeIntervalSince($0) < seenEvery }) != true {
                state.written = latest
                let text = ISO8601DateFormatter().string(from: latest)
                try? FileManager.default.createDirectory(
                    at: seenURL.deletingLastPathComponent(), withIntermediateDirectories: true)
                try? Data(text.utf8).write(to: seenURL, options: .atomic)
                logError(Data("trial: noted the time, \(text), in \(seenURL.path)\n".utf8))
            }
            return latest
        }
    }

    /// The later of `clock` and the first look of this run moved on by the
    /// continuous clock since (`tick`) — but `clock` no more than `slack`
    /// past that. Taken as it read, a clock set 45 days ahead for a minute
    /// moved the latest time seen 45 days on for good, and the trial was
    /// over once the clock was put right. Pure.
    static func latest(clock: Date, tick: TimeInterval, first: (latest: Date, tick: TimeInterval)?) -> Date {
        guard let first else { return clock }
        let counted = first.latest.addingTimeInterval(max(0, tick - first.tick))
        return max(counted, min(clock, counted.addingTimeInterval(slack)))
    }

    // MARK: - Application Support

    private static func fileDate() -> Date? {
        guard let text = try? String(contentsOf: supportURL, encoding: .utf8) else { return nil }
        return ISO8601DateFormatter().date(from: text.trimmingCharacters(in: .whitespacesAndNewlines))
    }

    private static func writeFile(_ date: Date) {
        defer { LicenceCache.shared.invalidate() }
        let url = supportURL
        try? FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? Data(ISO8601DateFormatter().string(from: date).utf8).write(to: url, options: .atomic)
    }

    // MARK: - Keychain

    private static func query() -> [String: Any] { Keychain.scoped(item()) }

    private static func item() -> [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: keychainService,
            kSecAttrAccount as String: "start",
        ]
    }

    private static func keychainDate() -> Date? {
        var lookup = query()
        lookup[kSecReturnData as String] = true
        lookup[kSecMatchLimit as String] = kSecMatchLimitOne
        var item: CFTypeRef?
        guard SecItemCopyMatching(lookup as CFDictionary, &item) == errSecSuccess,
            let data = item as? Data, let text = String(data: data, encoding: .utf8)
        else { return nil }
        return ISO8601DateFormatter().date(from: text)
    }

    private static func writeKeychain(_ date: Date) {
        defer { LicenceCache.shared.invalidate() }
        let value = Data(ISO8601DateFormatter().string(from: date).utf8)
        // Update in place, add only if there is nothing there. Same reasoning as
        // `KeychainVault.write`: deleting first means a failed add leaves nothing
        // behind, and here that silently restarts somebody's trial.
        let updated = SecItemUpdate(
            query() as CFDictionary, [kSecValueData as String: value] as CFDictionary)
        guard updated == errSecItemNotFound else { return }
        var item = query()
        item[kSecValueData as String] = value
        // Not synchronised to iCloud: it is a date, but it is this Mac's date.
        // On `kSecAttrAccessible` being inert in the legacy keychain, see the
        // note in `KeychainVault.write`.
        item[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlock
        SecItemAdd(item as CFDictionary, nil)
    }

    /// Only for tests and for `meetfacts licence --reset-trial-for-testing`.
    static func erase() {
        defer { LicenceCache.shared.invalidate() }
        try? FileManager.default.removeItem(at: supportURL)
        Keychain.delete(item())
    }
}
