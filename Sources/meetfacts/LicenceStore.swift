import CryptoKit
import Foundation

/// Where a licence lives on this Mac, and what it entitles right now.
///
/// The one place that answers "can this machine use Pro features?", so the
/// answer cannot drift between the places that ask. Everything it does is
/// local: a file, a keychain item, and a signature check against a key
/// compiled into the binary.
enum LicenceStore {
    /// The product this build is. A bundle licence lists both, and each app
    /// ignores the entry it does not recognise.
    static let product = "meetfacts"

    /// The public half of the licence signing key.
    ///
    /// Optional rather than force-unwrapped: a mistyped constant is a build
    /// mistake, and the right response is a selftest failure and every install
    /// falling back to the free tier — not a crash on a customer's Mac.
    static let publicKey: Curve25519.Signing.PublicKey? = {
        guard let raw = Data(base64Encoded: "o6sPfzZc+sCC4d9142SW4NNnsaN/uawJoT828NjoXGA=")
        else { return nil }
        return try? Curve25519.Signing.PublicKey(rawRepresentation: raw)
    }()

    static var url: URL {
        if let override = ProcessInfo.processInfo.environment["MEETFACTS_LICENCE"], !override.isEmpty {
            return URL(fileURLWithPath: (override as NSString).expandingTildeInPath)
        }
        return FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/Meetfacts/licence.txt")
    }

    /// The stored licence, if there is a valid one. A file that fails
    /// verification is treated as absent rather than as an error: it is read
    /// on every launch, and a corrupt one must not stop the app.
    ///
    /// `verifiedBy` exists only so the selftest can exercise this round-trip
    /// against a throwaway keypair. It defaults to the embedded key, so no
    /// caller in the app passes it, and `publicKey` stays a `let`: a licence
    /// signed by the real key must never be compiled into this binary, and
    /// nor must a seam that lets anything reassign the key it is checked
    /// against.
    static func licence(verifiedBy verifier: Curve25519.Signing.PublicKey? = publicKey) -> Licence? {
        guard let verifier,
            let text = try? String(contentsOf: url, encoding: .utf8)
        else { return nil }
        return try? Licence.verify(text, publicKey: verifier)
    }

    /// Verify and store a licence someone pasted in. Throws what was wrong
    /// with it, because "that did not work" is not a useful thing to be told
    /// about a key you were emailed.
    @discardableResult
    static func save(
        _ text: String, verifiedBy verifier: Curve25519.Signing.PublicKey? = publicKey
    ) throws -> Licence {
        guard let verifier else { throw LicenceError.malformed }
        let licence = try Licence.verify(text, publicKey: verifier)
        try FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(text.utf8).write(to: url, options: .atomic)
        return licence
    }

    static func remove() throws {
        if FileManager.default.fileExists(atPath: url.path) {
            try FileManager.default.removeItem(at: url)
        }
    }

    /// What this Mac may do right now.
    static func entitlement(
        now: Date = Date(), verifiedBy verifier: Curve25519.Signing.PublicKey? = publicKey
    ) -> Entitlement {
        Licence.entitlement(
            licence: licence(verifiedBy: verifier), product: product,
            trialStarted: Trial.started(), trialDays: Trial.days, now: now)
    }

    /// May an update published on this date be installed?
    ///
    /// Security fixes are always allowed, for every version and every
    /// entitlement, for as long as the app is supported. A machine left on a
    /// known-vulnerable build helps nobody, least of all us.
    static func mayInstall(
        publishedOn date: Date, securityFix: Bool,
        verifiedBy verifier: Curve25519.Signing.PublicKey? = publicKey
    ) -> Bool {
        if securityFix { return true }
        guard let licence = licence(verifiedBy: verifier), licence.covers(product) else {
            // No licence: the free tier tracks the newest build. Nothing is
            // being withheld from someone who has not bought an update year.
            return true
        }
        return licence.mayInstall(publishedOn: date, securityFix: false)
    }
}
