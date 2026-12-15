import CryptoKit
import Foundation

/// Where the licence record is kept.
///
/// A protocol rather than a direct keychain call so the gate can be checked
/// without one. `SecItemAdd` blocks indefinitely wherever there is no login
/// keychain — a CI runner, a sandboxed shell — and a check that hangs is
/// worse than a check nobody wrote.
protocol LicenceVault: Sendable {
    func read() -> LicenceRecord?
    /// `read`, told apart from a read that failed: nil when the vault could
    /// not be asked — a locked keychain, a declined prompt,
    /// `errSecInteractionNotAllowed` — and `.some(nil)` when nothing is stored.
    func lookup() -> LicenceRecord??
    @discardableResult func write(_ record: LicenceRecord) -> Bool
    /// Remove the stored record, and say whether it is actually gone.
    ///
    /// Deliberately not `@discardableResult`: a removal whose answer is thrown
    /// away is the bug this return value exists to stop.
    func clear() -> LicenceRemoval
}

extension LicenceVault {
    /// A vault whose reads always answer.
    func lookup() -> LicenceRecord?? { .some(read()) }
}

/// What happened when the stored licence was asked to go away.
///
/// A `Bool` would be enough to stop the lie, but not enough to act on it: the
/// Security framework status is the only thing that tells a locked keychain
/// apart from a declined prompt, and it is what makes the one sentence the
/// pane can show worth sending to us. It carries nothing about the licence —
/// not the key, not the name, not the email.
enum LicenceRemoval: Equatable, Sendable {
    /// Nothing is stored any more. An absent record lands here too: that is
    /// the state the caller asked for, not a failure.
    case removed
    /// The record is still there, and the status that says so.
    case failed(status: Int32)

    var isRemoved: Bool { self == .removed }
}

/// The encoded record, plus a checksum over the bytes as stored.
///
/// Tamper-*evident*: it catches a truncated write and a casual edit, and it
/// would not survive five minutes against somebody willing to find the salt
/// below in the binary. That is the right amount to spend. Nothing stored on
/// a machine the user controls is a defence — the defence is that Polar gets
/// asked again every week.
enum LicenceEnvelope {
    private struct Sealed: Codable {
        /// The encoded record as a string, so the checksum is over the exact
        /// bytes that were stored. Verifying a re-encoded model instead makes
        /// every added, removed or renamed field a seal break: the recomputed
        /// body stops matching, `open` returns nil, and a paying customer
        /// silently lands on the free tier after an update.
        let body: String
        let check: String
    }

    private static let saltedKey = SymmetricKey(
        data: SHA256.hash(data: Data("meetfacts licence cache v1".utf8)))

    static func seal(_ record: LicenceRecord) -> Data? {
        guard let body = try? encoder.encode(record) else { return nil }
        return seal(body: body)
    }

    /// Seal bytes that are not necessarily what this build encodes.
    ///
    /// Exists for the selftest, which has to be able to build an envelope this
    /// build's `LicenceRecord` would never produce — one written by an older
    /// version, carrying a field since removed — to prove that opening it still
    /// works.
    ///
    /// Refuses anything that does not survive the `Data` -> `String` -> `Data`
    /// round trip, rather than sealing it anyway. What gets stored is `text`,
    /// so a MAC over `body` is only the right MAC while the two agree — and
    /// Foundation's `String(data:encoding:.utf8)` strips a leading UTF-8 BOM on
    /// Darwin, which is exactly what any byte source that is not `JSONEncoder`
    /// tends to hand you. Sealing it would write cleanly and then open as nil:
    /// Pro off, another activation spent. Fail closed instead.
    static func seal(body: Data) -> Data? {
        guard let text = String(data: body, encoding: .utf8), Data(text.utf8) == body
        else { return nil }
        return try? encoder.encode(Sealed(body: text, check: mac(body)))
    }

    static func open(_ data: Data) -> LicenceRecord? {
        guard let sealed = try? decoder.decode(Sealed.self, from: data) else { return nil }
        let body = Data(sealed.body.utf8)
        guard mac(body) == sealed.check else { return nil }
        return try? decoder.decode(LicenceRecord.self, from: body)
    }

    private static func mac(_ body: Data) -> String {
        Data(HMAC<SHA256>.authenticationCode(for: body, using: saltedKey))
            .map { String(format: "%02x", $0) }.joined()
    }

    /// Sorted keys so the same record always encodes to the same bytes. The
    /// checksum no longer depends on it — that is taken over whatever was
    /// stored, whatever order it is in — but a deterministic envelope is what
    /// makes the stored bytes comparable by eye and by a check, so keep it.
    private static var encoder: JSONEncoder {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        encoder.dateEncodingStrategy = .secondsSince1970
        return encoder
    }

    private static var decoder: JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .secondsSince1970
        return decoder
    }
}

/// The real vault: one keychain item, sealed.
struct KeychainVault: LicenceVault {
    /// Overridable so nothing in a test can reach the real licence.
    ///
    /// DEBUG only. An environment variable that redirects where the licence is
    /// read from and written to has no business in a shipped build: it is
    /// harmless while this is a plain user-level app, and stops being harmless
    /// the day one gains a login item or a privileged helper.
    var service: String = {
        #if DEBUG
            if let override = ProcessInfo.processInfo.environment["MEETFACTS_LICENCE_SERVICE"],
                !override.isEmpty
            {
                return override
            }
        #endif
        return "com.meetfacts.Meetfacts.licence"
    }()

    /// The delete itself, as a value, so the status handling in `clear()` can
    /// be checked against statuses no test can make a real keychain return.
    ///
    /// A stand-in vault that returns `.failed` on its own says nothing about
    /// this type: swap the failure branch below for `.removed` and such a test
    /// still passes, which is how the first WEI-404 guard was shown to be no
    /// guard at all. Unlike `service` this is not reachable from the
    /// environment — only code that builds the vault can replace it — so it
    /// does not need to be DEBUG only.
    /// Given the item unscoped: `Keychain.delete` clears it from both
    /// keychains (holdfn#82).
    var deleteItem: @Sendable (CFDictionary) -> OSStatus = { Keychain.delete(($0 as NSDictionary) as? [String: Any] ?? [:]) }

    /// The read itself, as a value, for the same reason as `deleteItem`.
    var copyItem: @Sendable (CFDictionary, UnsafeMutablePointer<CFTypeRef?>) -> OSStatus = { SecItemCopyMatching($0, $1) }

    func read() -> LicenceRecord? { lookup() ?? nil }

    func lookup() -> LicenceRecord?? {
        var ask = query
        ask[kSecReturnData as String] = true
        ask[kSecMatchLimit as String] = kSecMatchLimitOne
        var item: CFTypeRef?
        switch copyItem(ask as CFDictionary, &item) {
        case errSecSuccess: return .some((item as? Data).flatMap(LicenceEnvelope.open))
        case errSecItemNotFound: return .some(nil)
        default: return nil
        }
    }

    @discardableResult
    func write(_ record: LicenceRecord) -> Bool {
        defer { LicenceCache.shared.invalidate() }
        guard let sealed = LicenceEnvelope.seal(record) else { return false }
        // Update in place, and add only when there is nothing to update.
        //
        // This used to delete and then add, which destroyed the licence
        // outright whenever the add failed — a locked keychain, a declined
        // prompt, errSecInteractionNotAllowed. The record was already gone by
        // then, so the user landed on the free tier with no key stored and
        // nothing on screen explaining why. Never delete a record you have not
        // replaced.
        let updated = SecItemUpdate(
            query as CFDictionary, [kSecValueData as String: sealed] as CFDictionary)
        if updated == errSecSuccess { return true }
        guard updated == errSecItemNotFound else { return false }

        var item = query
        item[kSecValueData as String] = sealed
        // Not synchronised to iCloud: an activation is a fact about *this* Mac,
        // and syncing it to a second one would make validate 404 on both.
        //
        // `kSecAttrAccessible` is set for intent, but note that macOS only
        // honours it for data-protection keychain items — without
        // `kSecUseDataProtectionKeychain` (which needs the keychain-access-group
        // entitlement and hides existing items) this lands in the legacy
        // keychain and the attribute is inert. A release signed with the
        // provisioning profile does use the data-protection keychain
        // (`Keychain`, holdfn#82), and there it holds.
        item[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlock
        return SecItemAdd(item as CFDictionary, nil) == errSecSuccess
    }

    /// Delete the one keychain item, and report what the keychain said.
    ///
    /// The status used to be discarded, so every way a delete can fail — a
    /// locked keychain, a declined prompt, `errSecInteractionNotAllowed` under
    /// an unsigned or re-signed binary — looked exactly like a successful
    /// removal. The pane then forgot the licence on screen while the record
    /// stayed in the keychain, key and licensee name and email with it, and
    /// came back at the next launch. Somebody removing a licence because they
    /// are handing the Mac on has to be told when that did not happen.
    ///
    /// `errSecItemNotFound` is success: there is nothing stored, which is what
    /// was asked for. Removing a licence twice is not an error.
    func clear() -> LicenceRemoval {
        defer { LicenceCache.shared.invalidate() }
        let status = deleteItem(item as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else {
            return .failed(status: status)
        }
        return .removed
    }

    private var query: [String: Any] { Keychain.scoped(item) }

    private var item: [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: "record",
        ]
    }
}

/// Where a licence lives on this Mac, and what it entitles right now.
///
/// The one place that answers "can this machine use Pro features?", so the
/// answer cannot drift between the places that ask. Reading it never touches
/// the network: the cached record decides, and the network only ever updates
/// the cache, on a background task, at most once a week.
enum LicenceStore {
    /// The product this build is, sent in the activation's `meta` so an
    /// entry in the customer portal says which app claimed it.
    static let product = "meetfacts"

    static let keychain: LicenceVault = KeychainVault()

    // MARK: - Reading

    /// The stored record, or nil if there is none or it has been edited.
    ///
    /// A record that fails its checksum is treated as absent rather than as
    /// an error: it is read on every launch, and a mangled one must not stop
    /// the app.
    static func record(in vault: LicenceVault = keychain) -> LicenceRecord? {
        vault.read()
    }

    /// Whether Pro has ended, for a run that holds it (`RunPro`): asked of
    /// `vault` itself, not the cache, and only when it answers — the record
    /// in it, or nothing stored. A read that failed is no answer, and ends
    /// nothing: a locked keychain read as no licence at all, and switched
    /// off a Pro that was paid for.
    static func proEnded(in vault: LicenceVault = keychain, trialStarted: Date? = Trial.started(), now: Date = Date()) -> Bool {
        guard let record = vault.lookup() else { return false }
        return !Entitlement.resolve(record: record, trialStarted: trialStarted, now: now).allowsPro
    }

    /// What this Mac may do right now. Never blocks, never calls out.
    static func entitlement(now: Date = Date(), in vault: LicenceVault = keychain) -> Entitlement {
        Entitlement.resolve(record: vault.read(), trialStarted: Trial.started(), now: now)
    }

    /// Everything worth saying about the current state, in the order a
    /// support email would want it. Empty when there is nothing wrong.
    static func diagnostics(now: Date = Date(), in vault: LicenceVault = keychain) -> [String] {
        diagnostics(for: vault.read(), now: now)
    }

    /// Split out from the accessor above so the whole message matrix can be
    /// exercised without a keychain.
    static func diagnostics(for stored: LicenceRecord?, now: Date = Date()) -> [String] {
        guard let stored else {
            return PolarConfig.isConfigured ? [] : [LicenceMessage.notConfigured]
        }
        var lines: [String] = []

        switch stored.lastOutcome {
        case .revoked, .notActivated:
            // While the refusal is unconfirmed Pro is still on, so saying it was
            // revoked would be both alarming and possibly wrong.
            if !stored.refusalIsConfirmed(now: now) {
                lines.append(LicenceMessage.refusalUnconfirmed)
            } else {
                lines.append(
                    stored.lastOutcome == .revoked
                        ? LicenceMessage.revoked : LicenceMessage.notActivated)
            }
        case .granted, .unreachable:
            if !PolarConfig.acceptedBenefitIDs.contains(stored.benefitID) {
                lines.append(LicenceMessage.unrecognisedBenefit)
            } else {
                let offline = stored.offlineDays(now: now)
                if offline >= PolarConfig.graceDays {
                    lines.append(LicenceMessage.graceExpired(lastGood: stored.lastValidated))
                } else if stored.lastOutcome == .unreachable {
                    lines.append(
                        LicenceMessage.offline(
                            lastGood: stored.lastValidated,
                            daysLeft: PolarConfig.graceDays - offline))
                }
            }
        }

        // Always reported, whatever else is true: a perpetual licence with an
        // expiry date on it is our configuration mistake, and we want to hear
        // about it rather than quietly work around it.
        if let expires = stored.expiresAt {
            lines.append(LicenceMessage.expiryMisconfigured(expires))
        }
        return lines
    }

    /// The offline sentence, but only once the grace cliff is close enough to be
    /// worth interrupting somebody about. Nil the rest of the time.
    ///
    /// The pane already says how many days are left to anybody who opens it.
    /// This is for the menu bar, which is where somebody with no reason to open
    /// the pane will see it — the point being that the cliff is visible *before*
    /// Pro goes off rather than explained afterwards.
    static func offlineWarning(now: Date = Date(), in vault: LicenceVault = keychain) -> String? {
        offlineWarning(for: vault.read(), now: now)
    }

    /// Split out from the accessor above for the same reason `diagnostics` is:
    /// so the boundary can be checked without a keychain.
    static func offlineWarning(for stored: LicenceRecord?, now: Date = Date()) -> String? {
        // Only while Pro is still on. Once it is off the record has fallen out
        // of grace and `diagnostics` has a sentence that says so instead.
        guard let stored, stored.grantsPro(now: now) else { return nil }
        let left = PolarConfig.graceDays - stored.offlineDays(now: now)
        guard left <= PolarConfig.graceWarningDays else { return nil }
        return LicenceMessage.offline(lastGood: stored.lastValidated, daysLeft: left)
    }

    // MARK: - Writing

    @discardableResult
    static func save(_ stored: LicenceRecord, in vault: LicenceVault = keychain) -> Bool {
        vault.write(stored)
    }

    /// Forget the licence on this Mac, and say whether it worked.
    ///
    /// Checked by every caller. The removal UI used to clear its own error line
    /// and re-read the vault, so a failed delete left the licence on screen
    /// with nothing explaining why it was still there.
    static func remove(in vault: LicenceVault = keychain) -> LicenceRemoval {
        vault.clear()
    }

    // MARK: - Talking to Polar

    enum ActivationFailure: Error, Equatable {
        /// Polar said no. The message says what that probably means.
        case refused(String)
        /// Polar said nothing. Nothing has changed on this Mac.
        case unreachable(String)

        var message: String {
            switch self {
            case .refused(let text), .unreachable(let text): return text
            }
        }
    }

    /// Activate a key on this Mac, then immediately validate it.
    ///
    /// Two calls rather than one because every field the app shows — the
    /// benefit, the customer's name and email, the licence's creation date —
    /// is defined by the validate response. Filling the record from one place
    /// means one parser to get right instead of two that can disagree.
    static func activate(
        key rawKey: String,
        label: String = PolarConfig.deviceLabel,
        version: String = PolarConfig.appVersion,
        transport: PolarTransport = PolarURLSessionTransport(),
        vault: LicenceVault = keychain,
        configured: Bool = PolarConfig.isConfigured,
        now: Date = Date()
    ) async -> Result<LicenceRecord, ActivationFailure> {
        // Refused here rather than by sending a request that can only fail:
        // reporting Polar's answer about an organisation that does not exist
        // would read as though the user had mistyped something.
        guard configured else { return .failure(.refused(LicenceMessage.notConfigured)) }
        // Said here, before any request: an empty field, and HoldFn's key,
        // which Polar would activate — spending one of its activations — only
        // for this build to refuse it.
        if let why = LicenceKey.notAKey(rawKey) { return .failure(.refused(why)) }
        let key = LicenceKey.extract(from: rawKey) ?? rawKey.trimmingCharacters(in: .whitespacesAndNewlines)

        let client = PolarClient(transport: transport)
        let activationID: String
        switch await client.activate(key: key, label: label, app: product, version: version) {
        case .activated(let id): activationID = id
        case .refused(.forbidden): return .failure(.refused(LicenceMessage.activationRefused))
        case .refused(.notFound): return .failure(.refused(LicenceMessage.keyNotFound))
        case .unreachable(let why): return .failure(.unreachable(couldNotReach(why)))
        }

        switch await client.validate(key: key, activationID: activationID) {
        case .granted(let validation):
            // The label as sent, not `PolarConfig.deviceLabel` as read back
            // later: the field is editable, and the pane has to be able to show
            // what the customer portal will actually say.
            let stored = LicenceRecord.make(
                key: key, activationID: activationID, validation: validation, label: label,
                now: now)
            guard PolarConfig.acceptedBenefitIDs.contains(stored.benefitID) else {
                // Polar took a key this build will not: give the activation
                // straight back, rather than leave it counting against a key
                // that belongs on another app.
                _ = await client.deactivate(key: key, activationID: activationID)
                return .failure(.refused(
                    stored.benefitID == PolarConfig.holdfnBenefitID ? LicenceKey.holdfn : LicenceMessage.unrecognisedBenefit))
            }
            // Checked, not discarded. Reporting success on a write that failed
            // told the user they were activated while storing nothing — and the
            // activation had already been spent against their limit, so the
            // obvious response of pasting the key again burned another one.
            guard vault.write(stored) else {
                return .failure(.refused(LicenceMessage.couldNotSave))
            }
            return .success(stored)
        case .refused(.notFound): return .failure(.refused(LicenceMessage.revoked))
        case .refused(.forbidden): return .failure(.refused(LicenceMessage.notActivated))
        case .unreachable(let why), .bug(let why):
            return .failure(.unreachable(couldNotReach(why)))
        }
    }

    /// Re-check the stored licence if it is time to, and record the answer.
    ///
    /// Returns the entitlement afterwards. Safe to call on every launch: with
    /// a working licence it makes at most one request a week, and with no
    /// licence at all it makes none.
    ///
    /// Says nothing when Pro goes off. Pro is held per run, so it goes off at
    /// the next launch, and `noteProEndedIfNeeded` says so then, once — this
    /// used to post "Pro is off" at launch, before macOS had answered about
    /// notifications, so the banner was dropped, and over a run that still had
    /// Pro.
    @discardableResult
    static func refreshIfDue(
        transport: PolarTransport = PolarURLSessionTransport(),
        vault: LicenceVault = keychain,
        now: Date = Date(),
        force: Bool = false,
        // Injectable, so a check does not depend on whether the machine
        // running it happens to have a live trial of its own.
        trialStarted: Date? = Trial.started()
    ) async -> Entitlement {
        guard let before = vault.read() else {
            return Entitlement.resolve(record: nil, trialStarted: trialStarted, now: now)
        }
        var stored = before

        // The anchor moves whether or not a check happens, so a Mac simply
        // switched off for a month still spends that month of grace.
        stored.observe(now)
        let checks = force || stored.isDueForCheck(now: now)
        if checks {
            let client = PolarClient(transport: transport)
            let result = await client.validate(key: stored.key, activationID: stored.activationID)
            stored.apply(result, now: now)
        }

        // Re-read before writing. This function can spend ten seconds on the
        // network, and `activate` may have stored a different licence in that
        // window — a background refresh that wrote `before` back on top of it
        // would undo the activation the user just performed, revoked state and
        // all. One narrow check rather than a lock, because these are the only
        // two writers; if a third ever appears, put them behind one gate.
        let current = vault.read()
        guard current?.activationID == before.activationID else {
            return Entitlement.resolve(record: current, trialStarted: trialStarted, now: now)
        }
        // Only write when something actually moved: a keychain write that does
        // not need to happen is a failure mode that does not need to exist.
        // The anchor moves on every call, so on its own it is kept only once
        // it has moved a day — a clock wound back then buys a day at most.
        let anchorMoved = stored.clockAnchor.timeIntervalSince(before.clockAnchor) > 86_400
        if stored != before, checks || anchorMoved { vault.write(stored) }
        return Entitlement.resolve(record: stored, trialStarted: trialStarted, now: now)
    }

    /// Kick a re-check off without waiting for it.
    ///
    /// The UI renders the cached entitlement immediately and this updates it
    /// underneath; nothing the user can press waits on the network. A check
    /// that finds the licence good again turns Pro on for this run when it
    /// lands, however late.
    @MainActor
    static func refreshInBackground() {
        launchCheckRunning = true
        Task.detached(priority: .utility) {
            let after = await refreshIfDue()
            await MainActor.run {
                launchCheckRunning = false
                RunPro.turnOn(after.allowsPro)
            }
        }
    }

    /// The launch's re-check is still out, for `noteProEndedIfNeeded`.
    @MainActor private static var launchCheckRunning = false

    /// The title on the notification the licence path posts and on the menu's
    /// row. Names what happened rather than the app, because the body is the
    /// explanation and a notification is read title-first.
    static let proIsOffTitle = "Meetfacts Pro is off"

    /// The reason comes from URLSession with its own full stop, which the
    /// brackets used to keep: "(…offline.).".
    static func couldNotReach(_ why: String) -> String {
        let reason = why.hasSuffix(".") ? String(why.dropLast()) : why
        return "Could not reach Polar (\(reason)). Nothing has changed — try again when this Mac is online."
    }
}

/// A licence key as pasted: from Polar's email, with the sentence around it,
/// or on its own.
///
/// Deliberately not a format check. Polar's keys are a prefix and a UUID
/// today — MEETFACTS, or AVIARY for the bundle — but a key in a shape Polar
/// has not issued yet must still reach Polar, so only what is clearly no
/// Meetfacts key is refused here.
enum LicenceKey {
    nonisolated(unsafe) private static let ours = try? Regex(
        "(?:MEETFACTS|AVIARY)-[0-9A-F]{8}-[0-9A-F]{4}-[0-9A-F]{4}-[0-9A-F]{4}-[0-9A-F]{12}"
    ).ignoresCase()
    nonisolated(unsafe) private static let bare = try? Regex(
        "[0-9A-F]{8}-[0-9A-F]{4}-[0-9A-F]{4}-[0-9A-F]{4}-[0-9A-F]{12}"
    ).ignoresCase()

    static let holdfn =
        "That is a HoldFn key. Meetfacts takes the key from a Meetfacts or bundle purchase, "
        + "starting MEETFACTS- or AVIARY-."

    /// The key in `text`: a Meetfacts or bundle key anywhere in it — the
    /// purchase email's paragraph, an order number before it and all — or a
    /// bare UUID that is the whole of it. A UUID inside a longer paste is an
    /// order or checkout id as often as a key, so it is not taken. Nil when
    /// there is no such key; what was typed is then sent as it is.
    static func extract(from text: String) -> String? {
        if let ours, let key = words(text).first(where: { (try? ours.wholeMatch(in: $0)) != nil }) {
            return String(key)
        }
        let whole = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let bare, (try? bare.wholeMatch(in: whole)) != nil else { return nil }
        return whole
    }

    /// Why `text` is not sent to Polar, or nil to send it.
    static func notAKey(_ text: String) -> String? {
        guard extract(from: text) == nil else { return nil }
        let words = words(text)
        if words.isEmpty {
            return "Paste the licence key from your purchase email. It starts MEETFACTS- or AVIARY-."
        }
        if words.contains(where: { $0.uppercased().hasPrefix("HOLDFN-") }) { return holdfn }
        return nil
    }

    /// Split on anything a key cannot hold, so the UUID inside a HoldFn key
    /// is never taken for a bare one, nor a trailing full stop for part of it.
    private static func words(_ text: String) -> [Substring] {
        text.split { !($0.isLetter || $0.isNumber || $0 == "-") }
    }
}

/// One licence row for the menu.
struct LicenceMenuRow: Equatable {
    let title: String
    let detail: String?
    let trial: Bool
}

extension LicenceStore {
    /// Free this Mac's activation at Polar, so the key can go on another Mac
    /// without this one counting against its limit. Remove Licence calls it
    /// before clearing the record, and clears it whatever the answer.
    static func deactivate(
        _ stored: LicenceRecord, transport: PolarTransport = PolarURLSessionTransport()
    ) async -> PolarDeactivateResult {
        await PolarClient(transport: transport).deactivate(key: stored.key, activationID: stored.activationID)
    }

    /// The menu's licence row, or none: the offline warning while Pro still
    /// works; why Pro is off once a licence stops granting it; the trial's
    /// last three days; and its end, for a week after it. A revoked licence,
    /// one past the offline limit and a trial that had ended used to say
    /// nothing in the menu at all.
    ///
    /// A run that started with Pro keeps it until it ends (`RunPro`), so
    /// while it does the row says that rather than "off" over features that
    /// still work.
    static func menuRow(
        record: LicenceRecord?, trialStarted: Date?, now: Date = Date(), runsPro: Bool = RunPro.latched
    ) -> LicenceMenuRow? {
        if let warning = offlineWarning(for: record, now: now) {
            return LicenceMenuRow(title: "Pro needs to reach Polar soon", detail: warning, trial: false)
        }
        let entitlement = Entitlement.resolve(record: record, trialStarted: trialStarted, now: now)
        if let hint = trialHint(entitlement) {
            return LicenceMenuRow(title: hint, detail: trialHintDetail, trial: true)
        }
        guard !entitlement.allowsPro else { return nil }
        if let record, let why = LicenceMessage.whyOff(record, now: now) {
            return LicenceMenuRow(
                title: runsPro ? "Pro stays on until Meetfacts restarts" : proIsOffTitle, detail: why, trial: false)
        }
        guard record == nil, let trialStarted else { return nil }
        let ended = Trial.end(started: trialStarted)
        // For a week after the trial ends. Past that, a run with Pro and no
        // licence is one whose licence was removed, and the trial is old news.
        guard now.timeIntervalSince(ended) < 7 * 86_400 else { return nil }
        if runsPro {
            return LicenceMenuRow(title: "Your trial has ended", detail: "Pro stays on until Meetfacts restarts.", trial: false)
        }
        return LicenceMenuRow(
            title: "Pro trial ended on \(LicenceMessage.day(ended))",
            detail: "Recording and transcripts keep working. Buy Pro to turn summaries, meeting alerts and "
                + "calendar titles back on.",
            trial: false)
    }

    /// Under the trial's countdown: what stops when it ends.
    static let trialHintDetail =
        "Then summaries, meeting alerts and calendar titles stop. Recording and transcripts stay free."

    /// The menu's line in the trial's last three days, nil before them; a
    /// trial that has ended, or a licence, says nothing here.
    static func trialHint(_ entitlement: Entitlement) -> String? {
        guard case .trial(let left) = entitlement, left <= 3 else { return nil }
        return left == 1 ? "Trial ends within a day" : "Trial ends in \(left) days"
    }

    /// Called once, two seconds after launch: one notification on the first
    /// launch without Pro after a run with it — the trial over, or the licence
    /// no longer granting it. Remembered once said, so the next launch says
    /// nothing more (`ProEnded.remembers`); a first launch after an update
    /// has nothing remembered and says nothing; Remove Licence remembers no
    /// Pro (`RunPro.forget`).
    ///
    /// Waits for the launch's re-check first: a Mac back online after a month
    /// gets Pro back from it, and must not be told Pro is off a second before.
    /// Then for macOS's answer on notifications: posted before it, the banner
    /// is dropped. Neither for longer than `Notifications.undecidedLimit`.
    @MainActor
    static func noteProEndedIfNeeded() {
        guard RunPro.isRun else { return }
        Task { @MainActor in
            let asked = Date()
            while launchCheckRunning || Notifications.isUndecided,
                Date().timeIntervalSince(asked) < Notifications.undecidedLimit
            {
                try? await Task.sleep(for: .seconds(1))
            }
            let runsPro = RunPro.latched
            let defaults = UserDefaults.standard
            let hadPro = defaults.object(forKey: ProEnded.ranWithPro) as? Bool
            let notice = ProEnded.atLaunch(
                hadPro: hadPro, runsPro: runsPro, record: record(), trialStarted: Trial.started(), now: Date())
            guard ProEnded.remembers(notice, undecided: Notifications.neverAnswered) else { return }
            defaults.set(runsPro, forKey: ProEnded.ranWithPro)
            guard let notice else { return }
            notifyUser(title: notice.title, body: notice.body, userInfo: [Notifications.linkKey: AppLink.licence])
        }
    }

    /// "Summaries, calendar titles and meeting alerts have stopped." — the
    /// features that were switched on, by what you would notice missing.
    static func trialEndedBody(_ on: [ProFeature]) -> String {
        let names = on.compactMap { feature -> String? in
            switch feature {
            case .autoSummary: "automatic summaries"
            case .calendar: "calendar titles"
            case .meetingAlerts: "meeting alerts"
            // Stops with automatic summaries, which already says so.
            case .autoName: nil
            }
        }
        let list = names.count < 2 ? names.joined() : names.dropLast().joined(separator: ", ") + " and " + names.last!
        return list.prefix(1).uppercased() + list.dropFirst()
            + " have stopped. Recording and transcripts carry on, free; Pro turns the rest back on."
    }

}
