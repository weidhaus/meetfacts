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
    /// Paid. Updates come with it for as long as there are any: no update
    /// year, no cut-off date (owner decision, round 6).
    case pro

    var allowsPro: Bool {
        switch self {
        case .trial, .pro: return true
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
///
/// **Two rules when you change these fields.** A record already on a customer's
/// Mac was written by an older build, and if this build cannot decode it the
/// record reads as absent: Pro off, pane says not activated, and re-activating
/// spends another activation against the key's limit.
///
/// 1. Every new field is `Optional`, or gets a default through a custom
///    `init(from:)`. `decode` throws `.keyNotFound` for an absent required key,
///    `LicenceEnvelope.open` swallows that and returns nil.
/// 2. Renames go through `CodingKeys`, keeping the old wire name. Renaming the
///    wire key itself is the same failure as adding a required one.
///
/// Sealing over the stored bytes (WEI-90) means the *checksum* no longer breaks
/// on any field change. The *decode* still does, for those two cases.
struct LicenceRecord: Codable, Equatable {
    /// The key the user pasted. Needed on every validate.
    var key: String
    /// Polar's activation id for this Mac, from the one-time activate call.
    var activationID: String
    /// The benefit the key grants, checked against `PolarConfig`.
    var benefitID: String
    var customerName: String
    var customerEmail: String

    /// The licence key's `created_at`, from Polar. Nothing reads it any more
    /// — it dated the update year, which is gone — but it stays: a build from
    /// before round 6 decodes it as required, so a record written without it
    /// would open as nil there, and a downgrade would cost Pro (rule 1 above).
    var licenceCreated: Date

    /// This Mac's clock at the moment Polar last answered `granted`. The grace
    /// window runs from here.
    ///
    /// Deliberately this Mac's clock and not Polar's `last_validated_at`. The
    /// grace window is a deadline, and an unauthenticated timestamp must never
    /// set one: a single response carrying a date far in the future would pin
    /// the window open forever, offline, surviving any later revocation.
    var lastValidated: Date

    /// When a validation was last *attempted*, successfully or not. Drives
    /// the seven-day cadence.
    var lastCheck: Date?

    /// The latest instant this Mac has ever observed.
    ///
    /// Winding the clock back would otherwise reset the grace window every
    /// time, so the window is measured against this rather than against
    /// `Date()`. It only ever moves forward while offline — but a successful
    /// validation *resets* it, which is the only thing that repairs a Mac whose
    /// clock jumped forward. Without that reset the gap between the anchor and
    /// the last validation is the size of the jump, forever, and no number of
    /// successful validations brings Pro back.
    var clockAnchor: Date

    /// This Mac's clock when Polar first refused, or nil if it has not.
    ///
    /// A refusal is believed, but not on the strength of one response — see
    /// `grantsPro`.
    var refusedSince: Date?

    /// Polar's `expires_at`, if it sent one.
    ///
    /// Never used to end the licence. The published terms are "yours to
    /// keep", so the benefit must be configured with no expiry; a date here
    /// is a misconfigured product on our side. It is surfaced as a
    /// diagnostic and changes nothing, because no Polar setting gets to
    /// silently end a perpetual licence somebody paid for.
    var expiresAt: Date?

    var lastOutcome: LicenceOutcome

    /// The device label this Mac actually sent when it activated.
    ///
    /// Stored rather than recomputed, because the activation field is editable:
    /// somebody who typed "Work laptop" has to be shown "Work laptop", not this
    /// Mac's real name — which is usually their own name, and which would make
    /// the one screen whose job is disclosure accuracy inaccurate.
    ///
    /// Optional so that a record written before this field existed still opens,
    /// per rule 1 above — and still load-bearing, for the decode rather than the
    /// seal. Make it a non-optional `String` and `decode` throws `.keyNotFound`
    /// on every record written before the field existed, `open` returns nil, and
    /// a paying customer lands on the free tier after an update. The pane falls
    /// back to this Mac's name when it is nil.
    var label: String?
}

// MARK: - The state machine

extension LicenceRecord {
    /// A fresh record for a licence that has just been activated and
    /// validated.
    static func make(
        key: String, activationID: String, validation: PolarValidation, label: String,
        now: Date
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
            refusedSince: nil,
            expiresAt: validation.expiresAt,
            lastOutcome: .granted,
            label: label)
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
            // Both anchored to this Mac's clock, and the anchor *reset* rather
            // than nudged forward. `observe` is monotonic, which is what stops
            // a rollback buying grace — but applying it here would leave a Mac
            // whose clock jumped forward stuck with the jump baked in and no
            // way out. A successful validation is the one moment we know the
            // licence is good, so it is the right moment to start over.
            lastValidated = now
            clockAnchor = now
            refusedSince = nil
            lastOutcome = .granted

        case .refused(.notFound):
            lastOutcome = .revoked
            if refusedSince == nil { refusedSince = now }

        case .refused(.forbidden):
            lastOutcome = .notActivated
            if refusedSince == nil { refusedSince = now }

        case .unreachable, .bug:
            // An outage does not undo a refusal we already had. Without this,
            // a revoked licence would come back the moment Polar went down.
            //
            // The reason is deliberately not kept. It used to be stored as
            // `lastError` "for the diagnostics list", which never read it — so
            // a URLSession string sat in the keychain indefinitely, one edit
            // away from being put on screen.
            if lastOutcome == .granted || lastOutcome == .unreachable {
                lastOutcome = .unreachable
            }
        }
    }

    /// Whether it is time to ask Polar again.
    ///
    /// Once a week for a working licence. Also whenever the cached state is
    /// no longer granting Pro — somebody who has just reconnected after a
    /// month offline, or who has re-bought after a refund, should not have to
    /// wait out the rest of the week to get their app back.
    ///
    /// Not every time for a licence that can only come back by Polar changing
    /// its mind — a refusal confirmed, a key this build does not take: once a
    /// day is enough, and Activate Again and Check Now ask at once anyway.
    func isDueForCheck(now: Date, every days: Int = PolarConfig.revalidateEveryDays) -> Bool {
        if !grantsPro(now: now) {
            guard !offOnlyForACheck(now: now), let lastCheck else { return true }
            return Elapsed.days(from: lastCheck, to: max(now, clockAnchor)) >= 1
        }
        // An unconfirmed refusal still grants Pro, so the rule above would let
        // it sit for a week. The whole point of the confirmation window is that
        // the next launch settles it.
        if refusedSince != nil { return true }
        guard let lastCheck else { return true }
        return Elapsed.days(from: lastCheck, to: max(now, clockAnchor)) >= days
    }

    /// Days since the grace window started running.
    func offlineDays(now: Date) -> Int {
        Elapsed.days(from: lastValidated, to: max(now, clockAnchor))
    }

    /// Hours since Polar first refused, or nil if it has not.
    func refusalAge(now: Date) -> Double? {
        guard let refusedSince else { return nil }
        return max(now, clockAnchor).timeIntervalSince(refusedSince) / 3_600
    }

    /// Whether the refusal has been seen for long enough to act on it.
    func refusalIsConfirmed(
        now: Date, within hours: Int = PolarConfig.refusalConfirmationHours
    ) -> Bool {
        guard let age = refusalAge(now: now) else { return false }
        return age >= Double(hours)
    }

    /// Off for want of a successful check alone: no refusal to believe, and a
    /// benefit this build takes. Check Now is the fix, not a key. Meaningful
    /// once `grantsPro` is false.
    func offOnlyForACheck(now: Date) -> Bool {
        !refusalIsConfirmed(now: now) && PolarConfig.acceptedBenefitIDs.contains(benefitID)
    }

    /// Whether this record, on its own, still buys Pro.
    func grantsPro(
        now: Date,
        accepted: Set<String> = PolarConfig.acceptedBenefitIDs,
        graceDays: Int = PolarConfig.graceDays
    ) -> Bool {
        guard accepted.contains(benefitID) else { return false }
        guard offlineDays(now: now) < graceDays else { return false }

        switch lastOutcome {
        case .granted, .unreachable:
            return true
        case .revoked, .notActivated:
            // A refusal removes Pro, but not on one response. A `403`/`404`
            // that got this far looked like Polar, and usually was — but the
            // cost of being wrong is asymmetric: a genuine revocation still
            // bites within `PolarConfig.refusalConfirmationHours`, while
            // wrongly believing a single bad answer takes Pro off somebody who
            // paid. `isDueForCheck` re-asks on the next launch, so confirming
            // it costs nothing.
            return !refusalIsConfirmed(now: now)
        }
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
        now: Date
    ) -> Entitlement {
        if let record, record.grantsPro(now: now, accepted: accepted, graceDays: graceDays) { return .pro }
        // A licence that has stopped granting Pro falls back to the trial,
        // which is almost always over by then. It is not a lockout either
        // way: the free tier keeps everything already made.
        guard let trialStarted else { return .free }
        let left = trialDays - Elapsed.days(from: trialStarted, to: now)
        return left > 0 ? .trial(daysLeft: left) : .free
    }
}

/// The one notification when Pro ends: on the first launch without it after
/// a run with it. Pure, so `selftest` can play a run of launches through it;
/// `LicenceStore.noteProEndedIfNeeded` keeps the one bit it needs between
/// launches.
enum ProEnded {
    /// The defaults key: whether the last launch ran with Pro. Absent on a
    /// first launch, and after an update from a build that did not keep it —
    /// which says nothing, rather than announcing a trial that ended months
    /// ago.
    static let ranWithPro = "ran_with_pro"

    struct Notice: Equatable {
        let title: String
        let body: String
    }

    /// What to post at launch, if anything. `switchedOn` is what the trial's
    /// notice names as stopped.
    static func atLaunch(
        hadPro: Bool?, runsPro: Bool, record: LicenceRecord?, trialStarted: Date?, now: Date,
        switchedOn: [ProFeature] = ProFeature.allCases.filter { $0.isActive(allowsPro: true) }
    ) -> Notice? {
        guard hadPro == true, !runsPro else { return nil }
        if let record {
            guard let why = LicenceMessage.whyOff(record, now: now) else { return nil }
            return Notice(
                title: LicenceStore.proIsOffTitle,
                body: why + " Recording and transcripts keep working. " + (record.offOnlyForACheck(now: now)
                    ? "Once this Mac is online, choose Check Now in Settings › Licence."
                    : "To turn Pro back on, open Settings › Licence: activate a key, or buy Pro."))
        }
        guard let trialStarted, now >= Trial.end(started: trialStarted) else { return nil }
        let ended = Trial.end(started: trialStarted)
        return Notice(
            title: "Your Meetfacts Pro trial has ended",
            body: "It ended on \(LicenceMessage.day(ended)). " + LicenceStore.trialEndedBody(switchedOn))
    }

    /// Whether the launch remembers its Pro now. Not with a notice macOS has
    /// not been asked or answered about yet: posted then, it is dropped, so
    /// the bit stays as it was and the next launch says it. Posted, or with
    /// notifications off — the menu row says it then — it is said once. Pure.
    static func remembers(_ notice: Notice?, undecided: Bool) -> Bool {
        notice == nil || !undecided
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
        + "already in use on ten Macs, which is the limit — if you have retired one, remove it "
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
        + "portal. Pro needs a working key activated here again."

    static let notActivated =
        "Polar will not accept this Mac's activation. If you removed it from your customer "
        + "portal, activate the key here again."

    /// A refusal that has arrived but is not old enough to act on. Pro is still
    /// on, and saying so is the point: the alternative is switching Pro off on
    /// one answer that may have come from a proxy rather than from Polar.
    /// Says "a day or two" rather than "tomorrow" because
    /// `PolarConfig.refusalConfirmationHours` is 48. The whole job of this
    /// sentence is to stop somebody filing a ticket, so it must not set a
    /// deadline the gate does not honour.
    static let refusalUnconfirmed =
        "Polar did not accept this licence on the last check. Pro keeps working while Meetfacts "
        + "confirms that — it re-checks every time it opens. If the answer is still the same "
        + "in a day or two, Pro will switch off and this will say why."

    /// The activation worked and the keychain write did not. Says that the
    /// activation has been spent, because the next thing this person does is
    /// retry, and Polar counts every attempt against their limit.
    static let couldNotSave =
        "Your licence was accepted, but it could not be saved on this Mac, so Pro would be off "
        + "again next time Meetfacts opens. That is usually a locked keychain — unlock it and "
        + "activate again. This attempt has already used one of the key's activations, so if it "
        + "keeps failing, remove this Mac from your Polar customer portal before retrying."

    /// The removal did not happen. Said rather than swallowed, because the
    /// person most likely to press Remove Licence is selling the Mac or handing
    /// it back, and they need to know the key and the name and email on it are
    /// still in its keychain. Names the status so a support email is
    /// actionable; never the record.
    static func couldNotRemove(status: Int32) -> String {
        "This licence could not be removed from this Mac, so the key and the name and email on "
            + "it are still stored here (keychain error \(status)). That is usually a locked "
            + "keychain — unlock it in Keychain Access and try again. Removing this Mac from your "
            + "Polar customer portal frees the activation either way."
    }

    /// Not "Pro comes back when this Mac is online": being online does
    /// nothing until a check succeeds, and that check is what turns it back on.
    /// Nor "Pro is off": the run that reads this may still have it (`RunPro`).
    static func graceExpired(lastGood: Date) -> String {
        "Meetfacts has not been able to reach Polar since \(day(lastGood)), so this licence no "
            + "longer turns Pro on. Nothing you have made is locked away, and one successful check "
            + "with Polar brings Pro back."
    }

    /// Why a stored licence no longer turns Pro on, in one short line, or nil
    /// while it does. The menu's row and the Pro-ended notice both say it.
    /// Checked in the order `diagnostics` reports them, so the three never
    /// give different reasons for the same record.
    static func whyOff(_ stored: LicenceRecord, now: Date = Date()) -> String? {
        guard !stored.grantsPro(now: now) else { return nil }
        if stored.refusalIsConfirmed(now: now) {
            switch stored.lastOutcome {
            case .notActivated: return "This Mac is no longer activated for the licence at Polar."
            case .revoked: return "Polar no longer recognises the licence: it was refunded, revoked or disabled."
            case .granted, .unreachable: break
            }
        }
        if stored.benefitID == PolarConfig.holdfnBenefitID { return "The licence is HoldFn’s, not Meetfacts’." }
        if !PolarConfig.acceptedBenefitIDs.contains(stored.benefitID) {
            return "The licence is for another app or version."
        }
        return "Meetfacts has not reached Polar since \(day(stored.lastValidated)), "
            + "more than \(PolarConfig.graceDays) days ago."
    }

    /// After Remove Licence: whether the key can now go on another Mac.
    static func removed(_ outcome: PolarDeactivateResult) -> String {
        switch outcome {
        case .deactivated:
            return "Licence removed. Its activation at Polar is freed, so the key is ready for another Mac."
        case .unreachable:
            return "Licence removed from this Mac, but Polar could not free its activation, so it may "
                + "still count against the key's limit. If you need the slot, remove this Mac in your "
                + "Polar customer portal."
        }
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
