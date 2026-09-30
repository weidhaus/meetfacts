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
    @discardableResult func write(_ record: LicenceRecord) -> Bool
    func clear()
}

/// The record, plus a checksum over it.
///
/// Tamper-*evident*: it catches a truncated write and a casual edit, and it
/// would not survive five minutes against somebody willing to find the salt
/// below in the binary. That is the right amount to spend. Nothing stored on
/// a machine the user controls is a defence — the defence is that Polar gets
/// asked again every week.
enum LicenceEnvelope {
    private struct Sealed: Codable {
        let record: LicenceRecord
        let check: String
    }

    private static let saltedKey = SymmetricKey(
        data: SHA256.hash(data: Data("meetfacts licence cache v1".utf8)))

    static func seal(_ record: LicenceRecord) -> Data? {
        guard let check = checksum(record) else { return nil }
        return try? encoder.encode(Sealed(record: record, check: check))
    }

    static func open(_ data: Data) -> LicenceRecord? {
        guard let sealed = try? decoder.decode(Sealed.self, from: data),
            let expected = checksum(sealed.record),
            expected == sealed.check
        else { return nil }
        return sealed.record
    }

    private static func checksum(_ record: LicenceRecord) -> String? {
        guard let body = try? encoder.encode(record) else { return nil }
        return Data(HMAC<SHA256>.authenticationCode(for: body, using: saltedKey))
            .map { String(format: "%02x", $0) }.joined()
    }

    /// Sorted keys so the same record always encodes to the same bytes —
    /// without that the checksum would depend on dictionary ordering and
    /// fail at random.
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
    var service: String = ProcessInfo.processInfo.environment["MEETFACTS_LICENCE_SERVICE"]
        ?? "com.meetfacts.Meetfacts.licence"

    func read() -> LicenceRecord? {
        var lookup = query
        lookup[kSecReturnData as String] = true
        lookup[kSecMatchLimit as String] = kSecMatchLimitOne
        var item: CFTypeRef?
        guard SecItemCopyMatching(lookup as CFDictionary, &item) == errSecSuccess,
            let data = item as? Data
        else { return nil }
        return LicenceEnvelope.open(data)
    }

    @discardableResult
    func write(_ record: LicenceRecord) -> Bool {
        guard let sealed = LicenceEnvelope.seal(record) else { return false }
        // Delete first: SecItemAdd fails with errSecDuplicateItem rather than
        // replacing, and an update-or-add dance is two more failure modes.
        SecItemDelete(query as CFDictionary)
        var item = query
        item[kSecValueData as String] = sealed
        // Not synchronised to iCloud, and readable only while the Mac is
        // unlocked. An activation belongs to this Mac.
        item[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlock
        return SecItemAdd(item as CFDictionary, nil) == errSecSuccess
    }

    func clear() {
        SecItemDelete(query as CFDictionary)
    }

    private var query: [String: Any] {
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

    /// What this Mac may do right now. Never blocks, never calls out.
    static func entitlement(now: Date = Date(), in vault: LicenceVault = keychain) -> Entitlement {
        Entitlement.resolve(record: vault.read(), trialStarted: Trial.started(), now: now)
    }

    /// May an update published on this date be installed?
    ///
    /// Security fixes are always allowed, for every version and every
    /// entitlement, for as long as the app is supported. A machine left on a
    /// known-vulnerable build helps nobody, least of all us.
    static func mayInstall(
        publishedOn date: Date, securityFix: Bool, now: Date = Date(),
        in vault: LicenceVault = keychain
    ) -> Bool {
        if securityFix { return true }
        guard let stored = vault.read(), stored.grantsPro(now: now) else {
            // No working licence: the free tier tracks the newest build.
            // Nothing is being withheld from somebody who has not bought an
            // update year.
            return true
        }
        return Elapsed.days(from: stored.licenceCreated, to: date) < PolarConfig.updateYearDays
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
        case .revoked: lines.append(LicenceMessage.revoked)
        case .notActivated: lines.append(LicenceMessage.notActivated)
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

    // MARK: - Writing

    @discardableResult
    static func save(_ stored: LicenceRecord, in vault: LicenceVault = keychain) -> Bool {
        vault.write(stored)
    }

    static func remove(in vault: LicenceVault = keychain) {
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
        let key = rawKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !key.isEmpty else { return .failure(.refused(LicenceMessage.keyNotFound)) }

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
            let stored = LicenceRecord.make(
                key: key, activationID: activationID, validation: validation, now: now)
            guard PolarConfig.acceptedBenefitIDs.contains(stored.benefitID) else {
                return .failure(.refused(LicenceMessage.unrecognisedBenefit))
            }
            vault.write(stored)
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
    @discardableResult
    static func refreshIfDue(
        transport: PolarTransport = PolarURLSessionTransport(),
        vault: LicenceVault = keychain,
        now: Date = Date(),
        force: Bool = false
    ) async -> Entitlement {
        guard var stored = vault.read() else {
            return Entitlement.resolve(record: nil, trialStarted: Trial.started(), now: now)
        }

        // The anchor moves whether or not a check happens, so a Mac simply
        // switched off for a month still spends that month of grace.
        stored.observe(now)
        if force || stored.isDueForCheck(now: now) {
            let client = PolarClient(transport: transport)
            let result = await client.validate(key: stored.key, activationID: stored.activationID)
            stored.apply(result, now: now)
        }
        vault.write(stored)
        return Entitlement.resolve(record: stored, trialStarted: Trial.started(), now: now)
    }

    /// Kick a re-check off without waiting for it.
    ///
    /// The UI renders the cached entitlement immediately and this updates it
    /// underneath; nothing the user can press waits on the network.
    static func refreshInBackground() {
        Task.detached(priority: .utility) { _ = await refreshIfDue() }
    }

    static func couldNotReach(_ why: String) -> String {
        "Could not reach Polar (\(why)). Nothing has changed — try again when this Mac is online."
    }
}
