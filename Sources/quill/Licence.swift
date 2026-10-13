import CryptoKit
import Foundation

/// A signed, offline licence.
///
/// Verified entirely on this Mac against a public key compiled into the
/// binary. There is no licence server to ask, which is the point: an app that
/// promises nothing leaves the machine cannot make an exception for the code
/// that decides whether you paid.
///
/// See `docs/licence-format.md` for the wire format and the reasoning.
struct Licence: Equatable {
    let version: Int
    let id: String
    let name: String
    let email: String
    let products: [String]
    let edition: String
    let issued: Date
    let updatesUntil: Date
    let majorVersion: Int

    /// The only format this build understands. A licence from the future is
    /// refused with a message telling the user to update, rather than being
    /// parsed on a guess about what its fields now mean.
    static let supportedVersion = 1
}

enum LicenceError: Error, Equatable {
    case malformed
    case badSignature
    case unsupportedVersion(Int)
}

extension Licence {
    /// Check a licence and return what it says.
    ///
    /// Order matters: the signature is checked over the exact bytes carried in
    /// the file, *before* the JSON is parsed. Verifying a re-serialised object
    /// instead is how signature checks quietly start failing — key order,
    /// spacing and escapes all differ between encoders, and the first failure
    /// would be on a customer's machine rather than ours.
    static func verify(_ text: String, publicKey: Curve25519.Signing.PublicKey) throws -> Licence {
        let body = text
            .split(separator: "\n")
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty && !$0.hasPrefix("-----") }
            .joined()

        let parts = body.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 2,
            let payload = base64URLDecode(String(parts[0])),
            let signature = base64URLDecode(String(parts[1]))
        else { throw LicenceError.malformed }

        guard publicKey.isValidSignature(signature, for: payload) else {
            throw LicenceError.badSignature
        }

        guard let object = try? JSONSerialization.jsonObject(with: payload) as? [String: Any],
            let version = object["v"] as? Int
        else { throw LicenceError.malformed }

        guard version == supportedVersion else { throw LicenceError.unsupportedVersion(version) }

        guard let id = object["id"] as? String,
            let email = object["email"] as? String,
            let products = object["products"] as? [String],
            let edition = object["edition"] as? String,
            let issuedText = object["issued"] as? String,
            let untilText = object["updatesUntil"] as? String,
            let majorVersion = object["majorVersion"] as? Int,
            let issued = day(issuedText),
            let updatesUntil = day(untilText)
        else { throw LicenceError.malformed }

        return Licence(
            version: version,
            id: id,
            name: object["name"] as? String ?? "",
            email: email,
            products: products,
            edition: edition,
            issued: issued,
            updatesUntil: updatesUntil,
            majorVersion: majorVersion)
    }

    /// Does this licence cover the given app?
    ///
    /// Unknown entries are ignored rather than rejected, so a bundle licence
    /// works in an app that has never heard of the other product — owning both
    /// must never be a reason to have to install both.
    func covers(_ product: String) -> Bool {
        products.contains(product)
    }

    /// May an update published on this date be installed?
    ///
    /// A security fix is always allowed. Support for the version someone
    /// bought does not end because their update year did, and a machine left
    /// on a known-vulnerable build helps nobody.
    func mayInstall(publishedOn date: Date, securityFix: Bool = false) -> Bool {
        securityFix || date <= updatesUntil
    }

    /// The end of the given day in UTC.
    ///
    /// Deliberately not local midnight: a licence must not expire an hour
    /// early because its owner got on a plane.
    static func day(_ text: String) -> Date? {
        var calendar = Calendar(identifier: .gregorian)
        guard let utc = TimeZone(identifier: "UTC") else { return nil }
        calendar.timeZone = utc
        let parts = text.split(separator: "-").compactMap { Int($0) }
        guard parts.count == 3 else { return nil }
        var components = DateComponents()
        components.year = parts[0]
        components.month = parts[1]
        components.day = parts[2]
        components.hour = 23
        components.minute = 59
        components.second = 59
        components.timeZone = utc
        return calendar.date(from: components)
    }

    /// Base64url, tolerant of the padding an email client may have eaten.
    static func base64URLDecode(_ text: String) -> Data? {
        var s = text.replacingOccurrences(of: "-", with: "+")
            .replacingOccurrences(of: "_", with: "/")
        if s.count % 4 != 0 { s += String(repeating: "=", count: 4 - s.count % 4) }
        return Data(base64Encoded: s)
    }
}

/// What the app is allowed to do right now.
enum Entitlement: Equatable {
    /// No licence, no trial left. Everything the free tier permits still works.
    case free
    /// Inside the 30-day trial. Pro features, and how long is left.
    case trial(daysLeft: Int)
    /// Paid, and within the update year.
    case pro
    /// Paid, update year over. Pro features keep working — this only affects
    /// whether new releases are offered.
    case lapsed

    var allowsPro: Bool {
        switch self {
        case .trial, .pro, .lapsed: return true
        case .free: return false
        }
    }
}

extension Licence {
    /// Resolve what is permitted, from a licence (if any) and a trial start.
    ///
    /// Pure, so the decision can be tested without a keychain, a clock or a
    /// file on disk.
    static func entitlement(
        licence: Licence?,
        product: String,
        trialStarted: Date?,
        trialDays: Int = 30,
        now: Date
    ) -> Entitlement {
        if let licence, licence.covers(product) {
            return now <= licence.updatesUntil ? .pro : .lapsed
        }
        guard let trialStarted else { return .free }
        // Whole 24-hour periods, not calendar days: a calendar count in the
        // local time zone comes up a day short across a clock change.
        let elapsed = Int((now.timeIntervalSince(trialStarted) / 86_400).rounded(.down))
        let left = trialDays - elapsed
        return left > 0 ? .trial(daysLeft: left) : .free
    }
}
