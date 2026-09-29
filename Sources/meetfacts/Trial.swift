import Foundation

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
    static var supportURL: URL {
        if let override = ProcessInfo.processInfo.environment["MEETFACTS_TRIAL"], !override.isEmpty {
            return URL(fileURLWithPath: (override as NSString).expandingTildeInPath)
        }
        return FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/Meetfacts/trial")
    }

    static var keychainService: String {
        ProcessInfo.processInfo.environment["MEETFACTS_TRIAL_SERVICE"] ?? "com.meetfacts.Meetfacts.trial"
    }

    /// When the trial began, or nil if it never has.
    ///
    /// The earlier of the two records: a reinstall writes a new file beside a
    /// keychain item that remembers the first run, and the older date is the
    /// true one.
    static func started() -> Date? {
        let dates = [fileDate(), keychainDate()].compactMap { $0 }
        return dates.min()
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
        let begin = started() ?? Date(timeIntervalSince1970: now.timeIntervalSince1970.rounded(.down))
        if fileDate() != begin { writeFile(begin) }
        if keychainDate() != begin { writeKeychain(begin) }
        return begin
    }

    /// Whole days elapsed between two instants, measured as real time rather
    /// than local calendar days.
    ///
    /// `Calendar.dateComponents([.day],…)` counts day boundaries in the
    /// device's timezone, so a span that crosses a DST change is off by one:
    /// the repeated (or missing) wall-clock hour swallows a boundary. The
    /// trial begins whenever the app first opened — an arbitrary instant, not
    /// midnight — so calendar days were never the intent here, and 30 × 24h of
    /// real time is what the user was promised.
    static func elapsedDays(from start: Date, to now: Date) -> Int {
        Int((now.timeIntervalSince(start) / 86_400).rounded(.down))
    }

    /// Whole days left, floored at zero. Never negative: "−4 days left" is not
    /// a thing anyone needs to read.
    static func daysLeft(from start: Date, now: Date = Date()) -> Int {
        max(0, days - elapsedDays(from: start, to: now))
    }

    // MARK: - Application Support

    private static func fileDate() -> Date? {
        guard let text = try? String(contentsOf: supportURL, encoding: .utf8) else { return nil }
        return ISO8601DateFormatter().date(from: text.trimmingCharacters(in: .whitespacesAndNewlines))
    }

    private static func writeFile(_ date: Date) {
        let url = supportURL
        try? FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? Data(ISO8601DateFormatter().string(from: date).utf8).write(to: url, options: .atomic)
    }

    // MARK: - Keychain

    private static func query() -> [String: Any] {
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
        let value = Data(ISO8601DateFormatter().string(from: date).utf8)
        // Delete first: SecItemAdd fails with errSecDuplicateItem rather than
        // replacing, and an update-or-add dance is two more failure modes for
        // no benefit on an item this small.
        SecItemDelete(query() as CFDictionary)
        var item = query()
        item[kSecValueData as String] = value
        // Not synchronised to iCloud, and readable only while the Mac is
        // unlocked: it is a date, but it is this Mac's date.
        item[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlock
        SecItemAdd(item as CFDictionary, nil)
    }

    /// Only for tests and for `meetfacts licence --reset-trial-for-testing`.
    static func erase() {
        try? FileManager.default.removeItem(at: supportURL)
        SecItemDelete(query() as CFDictionary)
    }
}
