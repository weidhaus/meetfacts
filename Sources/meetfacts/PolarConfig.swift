import Foundation

/// The Polar products this build accepts, and the numbers behind the gate.
///
/// One file, so changing the grace window, the re-check cadence or the set of
/// benefits a major version honours is a one-line edit somebody can make
/// without reading the state machine.
enum PolarConfig {
    // MARK: - Identifiers

    /// Placeholder ids are marked so `isConfigured` can spot them.
    static let placeholderPrefix = "REPLACE-ME-"

    /// The Polar organisation the three products live in. Minted on WEI-221,
    /// read back from the live Polar API on WEI-78, recorded on WEI-81.
    static let organizationID = "68af9b98-96d5-4910-b446-5ee0973559ac"

    /// The benefit attached to the HoldFn product, v1. Polar key prefix `HOLDFN`.
    ///
    /// The three benefit ids below are identified by their own
    /// `properties.prefix`, not by their position in Polar's API response —
    /// `GET /v1/benefits/` returns them newest-first (bundle, Meetfacts,
    /// HoldFn), so reading that list top-down swaps the two single-app ids.
    /// A swap here is silent: the app accepts the other product's keys and
    /// refuses its own, and correcting it costs a rebuild, a re-sign, a
    /// re-notarise and a new appcast entry. Check the prefix, not the order.
    static let holdfnBenefitID = "72c5ab63-cf67-4e45-985e-f8d8c43f5c2d"

    /// The benefit attached to the Meetfacts product, v1. Polar key prefix `MEETFACTS`.
    static let meetfactsBenefitID = "0c024f3a-c6ea-4e1d-a028-7a7c7b049591"

    /// The benefit attached to the two-app bundle, v1. Polar key prefix `AVIARY`.
    static let bundleBenefitID = "cb807c53-3b2d-445d-a5ca-7dd6ecf8dc7b"

    /// The benefits this build treats as Pro.
    ///
    /// This is where the old licence's `majorVersion` field went. A major
    /// version is a new set of Polar products with new benefits, and the build
    /// for that version ships a different set here — so a v1 key cannot
    /// silently unlock v2 and nobody has to compare version numbers at
    /// runtime. The bundle is in every app's set: owning both has never meant
    /// having to install both.
    static let acceptedBenefitIDs: Set<String> = [meetfactsBenefitID, bundleBenefitID]

    /// Whether the ids above have been filled in. Activation refuses locally
    /// when they have not, rather than sending a request that can only fail
    /// and reporting Polar's answer as if the user had mistyped something.
    static var isConfigured: Bool {
        ![organizationID, holdfnBenefitID, meetfactsBenefitID, bundleBenefitID]
            .contains { $0.hasPrefix(placeholderPrefix) }
    }

    /// The names of whichever identifiers above are still a placeholder.
    /// Empty exactly when `isConfigured` is true. Lets the release gate say
    /// which id is missing instead of a bare "not configured".
    static var unconfiguredIdentifierNames: [String] {
        [
            ("organizationID", organizationID),
            ("holdfnBenefitID", holdfnBenefitID),
            ("meetfactsBenefitID", meetfactsBenefitID),
            ("bundleBenefitID", bundleBenefitID),
        ].filter { $0.1.hasPrefix(placeholderPrefix) }.map(\.0)
    }

    // MARK: - Endpoints

    /// Both endpoints are unauthenticated and documented by Polar as safe for
    /// a public desktop client. No API secret ships in this binary, and none
    /// should ever be added here — anything in this file is readable with
    /// `strings` by anyone who downloads the free build.
    static let activateURL = URL(
        string: "https://api.polar.sh/v1/customer-portal/license-keys/activate")!
    static let validateURL = URL(
        string: "https://api.polar.sh/v1/customer-portal/license-keys/validate")!

    // MARK: - Numbers

    /// How long a licence keeps working with no successful validation.
    ///
    /// Pending the owner's answer on the card on WEI-2. Deliberately one
    /// constant so that answer is a one-line change.
    static let graceDays = 30

    /// How close to the end of the grace window the menu bar starts saying so.
    ///
    /// Nothing mentions the grace window for weeks and then Pro goes off.
    /// Saying "another 6 days" while there is still time to get this Mac online
    /// turns a cliff into a deadline somebody can act on, which is the
    /// difference between a support email and a refund request.
    static let graceWarningDays = 7

    /// How often a working licence is re-checked. Never per feature use.
    static let revalidateEveryDays = 7

    /// How long a refusal has to persist before Pro actually goes off.
    ///
    /// A `403`/`404` that looks like Polar usually is Polar — but the cost of
    /// being wrong is lopsided. Believing one bad answer takes Pro from
    /// somebody who paid; waiting a day to believe it costs a refunded customer
    /// one more day of an app they have stopped paying for. The re-check runs on
    /// every launch while a refusal is outstanding, so this is a ceiling, not a
    /// delay.
    static let refusalConfirmationHours = 48

    /// Updates are included for a year from the licence key's `created_at`,
    /// computed on this Mac. Not Polar's `expires_at` — see `LicenceRecord`.
    static let updateYearDays = 365

    /// Long enough for a slow hotel network, short enough that nothing waits
    /// on it. Validation never runs on the path to the UI anyway.
    static let timeout: TimeInterval = 10

    // MARK: - What this Mac calls itself

    /// The label sent with an activation: the name the user sees in System
    /// Settings, so the entry in their Polar customer portal is one they can
    /// recognise and deactivate.
    static var deviceLabel: String {
        let name = Host.current().localizedName ?? ProcessInfo.processInfo.hostName
        return name.isEmpty ? "a Mac" : name
    }

    /// This build's marketing version, for the activation's `meta`.
    static var appVersion: String {
        Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "unknown"
    }
}
