import Foundation

/// Whole days between two instants, measured as real elapsed time.
///
/// `Calendar.dateComponents([.day],…)` counts day boundaries in the device's
/// timezone, so any span crossing a DST change is off by one: the repeated or
/// missing wall-clock hour swallows a boundary. Neither thing this counts —
/// the trial, which begins whenever the app first opened, and the offline
/// grace window, which begins whenever Polar last answered — starts at
/// midnight, so calendar days were never the intent. 24 hours of real time is
/// what the user was promised in both cases.
///
/// One function, used by both, because two copies of date arithmetic is how
/// the trial and the grace window end up disagreeing by a day.
enum Elapsed {
    static func days(from start: Date, to end: Date) -> Int {
        Int((end.timeIntervalSince(start) / 86_400).rounded(.down))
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

/// What Polar last said about this Mac's licence.
enum LicenceOutcome: String, Codable, Equatable {
    /// A validation Polar answered `granted`.
    case granted
    /// A `404` on validate. The key is gone, revoked, disabled or expired —
    /// or the stored activation no longer matches. Sticky: only a successful
    /// validation clears it, so an outage after a revocation cannot hand Pro
    /// back.
    case revoked
    /// A `403`. This Mac is not an accepted activation.
    case notActivated
    /// No answer, an answer we could not read, a `5xx`, or a `400` that
    /// should be unreachable. Never a licence failure: the entitlement stands
    /// until the grace window runs out.
    case unreachable
}

/// What this Mac remembers about its Polar licence between launches.
///
/// Kept in the keychain, sealed with a checksum. That is tamper-*evident*,
/// not tamper-proof, and deliberately so: nothing stored on a machine
/// somebody owns is a defence, and the one worth having is the server check.
/// Spending more here would buy nothing and cost a support burden.
struct LicenceRecord: Codable, Equatable {
    /// The key the user pasted. Needed on every validate.
    var key: String
    /// Polar's activation id for this Mac, from the one-time activate call.
    var activationID: String
    /// The benefit the key grants, checked against `PolarConfig`.
    var benefitID: String
    var customerName: String
    var customerEmail: String

    /// The licence key's `created_at`, from Polar. The update year runs 365
    /// days from here, computed on this Mac.
    var licenceCreated: Date

    /// When Polar last answered `granted`. The grace window runs from here.
    var lastValidated: Date

    /// When a validation was last *attempted*, successfully or not. Drives
    /// the seven-day cadence.
    var lastCheck: Date?

    /// The latest instant this Mac has ever observed, never decreasing.
    ///
    /// Winding the clock back would otherwise reset the grace window every
    /// time, so the window is measured against this rather than against
    /// `Date()`. A successful validation resets it to Polar's clock, which is
    /// how a Mac whose clock was badly wrong gets back to normal.
    var clockAnchor: Date

    /// Polar's `expires_at`, if it sent one.
    ///
    /// Never used to end the licence. The published terms are "yours to
    /// keep", so the benefit must be configured with no expiry; a date here
    /// is a misconfigured product on our side. It is surfaced as a
    /// diagnostic and changes nothing, because no Polar setting gets to
    /// silently end a perpetual licence somebody paid for.
    var expiresAt: Date?

    var lastOutcome: LicenceOutcome
    /// The last transport or protocol complaint, for the diagnostics list.
    var lastError: String?
}

// MARK: - The state machine

extension LicenceRecord {
    /// A fresh record for a licence that has just been activated and
    /// validated.
    static func make(
        key: String, activationID: String, validation: PolarValidation, now: Date
    ) -> LicenceRecord {
        var record = LicenceRecord(
            key: key,
            activationID: activationID,
            benefitID: validation.benefitID,
            customerName: validation.customerName,
            customerEmail: validation.customerEmail,
            licenceCreated: validation.licenceCreated,
            lastValidated: now,
            lastCheck: now,
            clockAnchor: now,
            expiresAt: validation.expiresAt,
            lastOutcome: .granted,
            lastError: nil)
        record.apply(.granted(validation), now: now)
        return record
    }

    /// Note the passage of time without asking Polar anything.
    ///
    /// Called on every launch. Only ever moves the anchor forward.
    mutating func observe(_ now: Date) {
        if now > clockAnchor { clockAnchor = now }
    }

    /// Fold Polar's answer into what this Mac remembers.
    mutating func apply(_ result: PolarValidateResult, now: Date) {
        observe(now)
        lastCheck = now

        switch result {
        case .granted(let validation):
            benefitID = validation.benefitID
            customerName = validation.customerName
            customerEmail = validation.customerEmail
            licenceCreated = validation.licenceCreated
            expiresAt = validation.expiresAt
            // Polar's clock in preference to this Mac's. It is the reason a
            // Mac whose own clock is months out still gets a sane window.
            lastValidated = validation.lastValidatedAt ?? now
            observe(lastValidated)
            lastOutcome = .granted
            lastError = nil

        case .refused(.notFound):
            lastOutcome = .revoked
            lastError = nil

        case .refused(.forbidden):
            lastOutcome = .notActivated
            lastError = nil

        case .unreachable(let why), .bug(let why):
            // An outage does not undo a refusal we already had. Without this,
            // a revoked licence would come back the moment Polar went down.
            if lastOutcome == .granted || lastOutcome == .unreachable {
                lastOutcome = .unreachable
            }
            lastError = why
        }
    }

    /// Whether it is time to ask Polar again.
    ///
    /// Once a week for a working licence. Also whenever the cached state is
    /// no longer granting Pro — somebody who has just reconnected after a
    /// month offline, or who has re-bought after a refund, should not have to
    /// wait out the rest of the week to get their app back.
    func isDueForCheck(now: Date, every days: Int = PolarConfig.revalidateEveryDays) -> Bool {
        if !grantsPro(now: now) { return true }
        guard let lastCheck else { return true }
        return Elapsed.days(from: lastCheck, to: max(now, clockAnchor)) >= days
    }

    /// Days since the grace window started running.
    func offlineDays(now: Date) -> Int {
        Elapsed.days(from: lastValidated, to: max(now, clockAnchor))
    }

    /// Whether this record, on its own, still buys Pro.
    func grantsPro(
        now: Date,
        accepted: Set<String> = PolarConfig.acceptedBenefitIDs,
        graceDays: Int = PolarConfig.graceDays
    ) -> Bool {
        guard lastOutcome == .granted || lastOutcome == .unreachable else { return false }
        guard accepted.contains(benefitID) else { return false }
        return offlineDays(now: now) < graceDays
    }
}

// MARK: - Resolution

extension Entitlement {
    /// Resolve what is permitted, from the cached licence (if any) and the
    /// trial start.
    ///
    /// Pure, so every case in the matrix — revoked, out of grace, a benefit
    /// from another product, a clock wound backwards — can be decided in a
    /// test without a keychain, a network or a real clock.
    static func resolve(
        record: LicenceRecord?,
        accepted: Set<String> = PolarConfig.acceptedBenefitIDs,
        trialStarted: Date?,
        trialDays: Int = Trial.days,
        graceDays: Int = PolarConfig.graceDays,
        updateYearDays: Int = PolarConfig.updateYearDays,
        now: Date
    ) -> Entitlement {
        if let record, record.grantsPro(now: now, accepted: accepted, graceDays: graceDays) {
            let age = Elapsed.days(from: record.licenceCreated, to: max(now, record.clockAnchor))
            return age < updateYearDays ? .pro : .lapsed
        }
        // A licence that has stopped granting Pro falls back to the trial,
        // which is almost always over by then. It is not a lockout either
        // way: the free tier keeps everything already made.
        guard let trialStarted else { return .free }
        let left = trialDays - Elapsed.days(from: trialStarted, to: now)
        return left > 0 ? .trial(daysLeft: left) : .free
    }
}

// MARK: - What to tell the user

/// Every sentence the licence gate can put in front of somebody.
///
/// Collected here because these are the lines that decide whether a refusal
/// produces a support email or a shrug, and because the same sentence has to
/// come out of the pane and out of `doctor`.
enum LicenceMessage {
    static let notConfigured =
        "This build has no Polar product ids in it yet, so it cannot check a licence. "
        + "That is our mistake, not yours — the trial and the free tier are unaffected."

    /// A `403` on activate. Polar will not say which of five reasons it is,
    /// so this must cover the likely one without asserting any of them.
    static let activationRefused =
        "Polar would not activate this key on this Mac. The usual reason is that the key is "
        + "already in use on the maximum number of Macs — if you have retired one, remove it "
        + "from your customer portal and try again. It can also mean the key has been revoked "
        + "or disabled. Polar does not say which, so neither can we."

    static let keyNotFound =
        "Polar does not recognise that key. Check it against your purchase email or your "
        + "customer portal — it is the whole line, including the dashes."

    /// A `404` on validate: revocation *and* a stale activation share this
    /// code, so the sentence has to hold for both.
    static let revoked =
        "Polar no longer recognises this licence. That normally means it was refunded, revoked "
        + "or disabled — it can also mean this Mac's activation was removed from your customer "
        + "portal. Pro is off until a working key is activated here again."

    static let notActivated =
        "Polar will not accept this Mac's activation. If you removed it from your customer "
        + "portal, activate the key here again."

    static func graceExpired(lastGood: Date) -> String {
        "Pro is off because Meetfacts has not been able to reach Polar since "
            + "\(day(lastGood)). Nothing you have made is locked away, and Pro comes straight "
            + "back the next time this Mac is online."
    }

    static func offline(lastGood: Date, daysLeft: Int) -> String {
        "Last checked with Polar on \(day(lastGood)). Pro keeps working offline for another "
            + "\(daysLeft) day\(daysLeft == 1 ? "" : "s")."
    }

    /// Surfaced, never acted on.
    static func expiryMisconfigured(_ date: Date) -> String {
        "Polar reports an expiry of \(day(date)) on this licence. Your licence is yours to "
            + "keep, so this is a configuration mistake on our side and nothing about your Pro "
            + "features has changed. Please tell us about it."
    }

    static let unrecognisedBenefit =
        "This licence is valid, but it is not for this app or this major version. If you bought "
        + "an upgrade, use the key from that order."

    static func day(_ date: Date) -> String {
        date.formatted(date: .abbreviated, time: .omitted)
    }
}
