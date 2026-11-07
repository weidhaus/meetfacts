import AppKit
import Foundation

// MARK: - Round 6: the licence and Pro

/// Polar, answered from a script: keyed by the endpoint's last path
/// component, remembering what was sent. No check may reach Polar.
private struct LicenceStub: PolarTransport {
    var answers: [String: PolarResponse]
    var sent: SentBodies?

    func post(_ url: URL, body: Data) async -> PolarResponse {
        sent?.store(url.lastPathComponent, body)
        return answers[url.lastPathComponent] ?? .unreachable("no stub for \(url.lastPathComponent)")
    }
}

private final class SentBodies: @unchecked Sendable {
    private let lock = NSLock()
    private var bodies: [String: Data] = [:]

    func store(_ name: String, _ data: Data) {
        lock.lock()
        defer { lock.unlock() }
        bodies[name] = data
    }

    var endpoints: [String] {
        lock.lock()
        defer { lock.unlock() }
        return bodies.keys.sorted()
    }

    func fields(_ name: String) -> [String] {
        lock.lock()
        defer { lock.unlock() }
        guard let data = bodies[name], let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        else { return [] }
        return object.keys.sorted()
    }

    func value(_ name: String, _ field: String) -> String? {
        lock.lock()
        defer { lock.unlock() }
        guard let data = bodies[name], let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        else { return nil }
        return object[field] as? String
    }
}

/// The vault, without the keychain: the real licence is never read or written.
private final class StubVault: LicenceVault, @unchecked Sendable {
    private let lock = NSLock()
    private var stored: LicenceRecord?
    private(set) var writes = 0

    init(_ record: LicenceRecord? = nil) { stored = record }

    func read() -> LicenceRecord? {
        lock.lock()
        defer { lock.unlock() }
        return stored
    }

    @discardableResult
    func write(_ record: LicenceRecord) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        stored = record
        writes += 1
        return true
    }

    func clear() -> LicenceRemoval {
        lock.lock()
        defer { lock.unlock() }
        stored = nil
        return .removed
    }
}

extension SelfTest {
    fileprivate static let r6t0 = Date(timeIntervalSince1970: 1_790_000_000)
    fileprivate static let r6day: TimeInterval = 86_400
    fileprivate static let r6uuid = "1A2B3C4D-5E6F-4A1B-8C2D-3E4F5A6B7C8D"

    fileprivate static func r6record(benefit: String = PolarConfig.meetfactsBenefitID, created: Date = r6t0)
        -> LicenceRecord
    {
        LicenceRecord.make(
            key: "MEETFACTS-\(r6uuid)", activationID: "ACT-1",
            validation: PolarValidation(
                benefitID: benefit, customerName: "Ada Example", customerEmail: "ada@example.com",
                licenceCreated: created, expiresAt: nil),
            label: "Ada's MacBook", now: r6t0)
    }

    fileprivate static func r6json(_ status: Int, _ object: [String: Any]) -> PolarResponse {
        .json(status, (try? JSONSerialization.data(withJSONObject: object)) ?? Data())
    }

    /// Every licence state the menu, the pane and the Pro-ended notice tell
    /// apart, with the instant to read it at.
    fileprivate static var r6states: [(name: String, record: LicenceRecord?, now: Date)] {
        let t0 = r6t0, day = r6day
        let good = r6record()
        var offline = good
        offline.apply(.unreachable("offline"), now: t0 + day)
        var revoked = good
        revoked.apply(.refused(.notFound), now: t0)
        var notActivated = good
        notActivated.apply(.refused(.forbidden), now: t0)
        return [
            ("none", nil, t0),
            ("active", good, t0 + day),
            ("offline warning", offline, t0 + 24 * day),
            ("offline too long", offline, t0 + 31 * day),
            ("refusal unconfirmed", revoked, t0 + 3_600),
            ("revoked", revoked, t0 + 3 * day),
            ("not activated", notActivated, t0 + 3 * day),
            ("HoldFn's key", r6record(benefit: PolarConfig.holdfnBenefitID), t0),
            ("another product's key", r6record(benefit: "some-other-benefit"), t0),
        ]
    }

    fileprivate static func r6state(_ name: String) -> (record: LicenceRecord?, now: Date) {
        let found = r6states.first { $0.name == name }!
        return (found.record, found.now)
    }

    func roundSixLicence(_ c: Checks) {
        menuRow(c)
        trialRows(c)
        proEndedOnce(c)
        proForThisRun(c)
        noUpdateCutoff(c)
    }

    private func menuRow(_ c: Checks) {
        print("\nLicenceStore.menuRow, every licence state")
        func row(_ state: String, runsPro: Bool = false, trialStarted: Date? = nil) -> [String?]? {
            let found = SelfTest.r6state(state)
            return LicenceStore.menuRow(record: found.record, trialStarted: trialStarted, now: found.now, runsPro: runsPro)
                .map { [$0.title, $0.detail, $0.trial ? "trial" : nil] }
        }
        c.expect(row("none"), nil, "no licence, no trial: no row")
        c.expect(row("active"), nil, "a working licence: none")
        c.expect(row("offline warning")?.first, "Pro needs to reach Polar soon",
                 "six days from the offline limit: the warning")
        c.expect(row("offline warning")?[1]?.contains("another 6 days"), true, "saying how long is left")
        c.expect(row("refusal unconfirmed"), nil, "a refusal not yet confirmed: Pro is still on, so no row")
        c.expect(row("revoked"), [LicenceStore.proIsOffTitle,
                                  "Polar no longer recognises the licence: it was refunded, revoked or disabled.", nil],
                 "revoked: Meetfacts Pro is off, and why")
        c.expect(row("not activated")?[1], "This Mac is no longer activated for the licence at Polar.",
                 "not activated on this Mac")
        c.expect(row("offline too long")?[1]?.hasPrefix("Meetfacts has not reached Polar since"), true,
                 "past the offline limit: Polar has not been reached")
        c.expect(row("HoldFn's key")?[1], "The licence is HoldFn’s, not Meetfacts’.", "the other app's key")
        c.expect(row("another product's key")?[1], "The licence is for another app or version.",
                 "a key this build does not take")
        c.expect(row("revoked", runsPro: true)?.first, "Pro stays on until Meetfacts restarts",
                 "while this run still has Pro, the row says so instead of “off”")
        let revoked = SelfTest.r6state("revoked")
        c.expect(LicenceStore.menuRow(record: revoked.record, trialStarted: nil, now: revoked.now)?.title,
                 LicenceStore.proIsOffTitle, "outside the menu-bar app's run, no run Pro is read")
        c.expect(row("revoked", trialStarted: revoked.now - 10 * SelfTest.r6day), nil,
                 "a trial still running gives Pro, so a refused licence is not news in the menu yet")
        let expired = SelfTest.r6state("offline too long")
        let sentence = LicenceStore.diagnostics(for: expired.record, now: expired.now).first ?? ""
        c.expect(sentence.contains("straight back"), false, "the pane no longer promises Pro the moment the Mac is online")
        c.expect(sentence.contains("one successful check"), true, "it says a successful check brings it back")
        c.expect(LicenceStore.couldNotReach("The Internet connection appears to be offline."),
                 "Could not reach Polar (The Internet connection appears to be offline). Nothing has changed — try "
                    + "again when this Mac is online.", "the reason's own full stop is not doubled")
    }

    private func trialRows(_ c: Checks) {
        print("\nLicenceStore.menuRow, the trial")
        let start = SelfTest.r6t0
        func row(_ daysIn: Double, runsPro: Bool = false) -> [String?]? {
            LicenceStore.menuRow(record: nil, trialStarted: start, now: start + daysIn * SelfTest.r6day, runsPro: runsPro)
                .map { [$0.title, $0.detail, $0.trial ? "trial" : nil] }
        }
        let ended = LicenceMessage.day(Trial.end(started: start))
        c.expect(row(1), nil, "day one: nothing in the menu")
        c.expect(row(28), ["Trial ends in 2 days", LicenceStore.trialHintDetail, "trial"], "the last three days: counting down")
        c.expect(row(29.5)?.first, "Trial ends within a day", "the last day")
        c.expect(row(30.5)?.first, "Pro trial ended on \(ended)", "ended: the date it ended")
        c.expect(row(30.5)?[1]?.hasPrefix("Recording and transcripts keep working. Buy Pro"), true,
                 "with what still works, and Buy")
        c.expect(row(30.5, runsPro: true), ["Your trial has ended", "Pro stays on until Meetfacts restarts.", nil],
                 "ended with Pro still on in this run: no “buy to turn it back on” over working features")
        c.expect(row(45, runsPro: true)?.first, "Your trial has ended", "said for as long as the run lasts")
        c.expect(row(37.5), nil, "and, off, let go after a week")
        c.expect(LicenceStore.menuRow(
            record: SelfTest.r6record(), trialStarted: start - 31 * SelfTest.r6day, now: start + SelfTest.r6day),
                 nil, "a licence after the trial: nothing")
    }

    private func proEndedOnce(_ c: Checks) {
        print("\nProEnded: one notice, on the first launch without Pro")
        let start = SelfTest.r6t0
        let ended = start + 31 * SelfTest.r6day
        // A run of launches, with the one remembered bit carried between them
        // as `noteProEndedIfNeeded` keeps it in the defaults.
        var remembered: Bool?
        func launch(runsPro: Bool, record: LicenceRecord? = nil, now: Date = ended) -> ProEnded.Notice? {
            defer { remembered = runsPro }
            return ProEnded.atLaunch(
                hadPro: remembered, runsPro: runsPro, record: record, trialStarted: start, now: now,
                switchedOn: ProFeature.allCases)
        }
        c.expect(launch(runsPro: false, now: start), nil, "nothing remembered (a first launch, or the first after this update): nothing")
        c.expect(launch(runsPro: true, now: start), nil, "a launch in the trial: nothing")
        let trialOver = launch(runsPro: false)
        c.expect(trialOver?.title, "Your Meetfacts Pro trial has ended", "the first launch without Pro: the trial ended")
        c.expect(trialOver?.body, "It ended on \(LicenceMessage.day(Trial.end(started: start))). "
                    + LicenceStore.trialEndedBody(ProFeature.allCases), "naming the day and what stopped")
        c.expect(launch(runsPro: false), nil, "the next launch says nothing more")
        c.expect(launch(runsPro: false), nil, "nor the one after")
        c.expect(
            ProEnded.atLaunch(hadPro: true, runsPro: false, record: nil, trialStarted: start, now: start + SelfTest.r6day),
            nil, "a trial still running is never announced as ended")
        c.expect(ProEnded.atLaunch(hadPro: false, runsPro: false, record: nil, trialStarted: start, now: ended), nil,
                 "a launch after Remove Licence (remembered as no Pro): nothing")

        func lost(_ state: String) -> ProEnded.Notice? {
            let found = SelfTest.r6state(state)
            return ProEnded.atLaunch(hadPro: true, runsPro: false, record: found.record, trialStarted: start, now: found.now)
        }
        c.expect(lost("revoked")?.title, LicenceStore.proIsOffTitle, "a licence revoked since the last run: Pro is off")
        c.expect(lost("revoked")?.body.hasPrefix("Polar no longer recognises the licence"), true, "naming the revocation")
        c.expect(lost("revoked")?.body.hasSuffix("activate a key, or buy Pro."), true, "and the way back")
        c.expect(lost("offline too long")?.body.contains("choose Check Now in Settings › Licence"), true,
                 "past the offline limit, the way back is a check, not a key")
        c.expect(lost("not activated")?.body.hasPrefix("This Mac is no longer activated"), true, "an activation removed")
        c.expect(lost("active"), nil, "a licence that still grants Pro is not announced")
        let fixed = SelfTest.r6state("offline too long")
        c.expect(ProEnded.atLaunch(hadPro: true, runsPro: true, record: fixed.record, trialStarted: start, now: fixed.now),
                 nil, "the launch's re-check put the licence right and Pro on: nothing to say")
    }

    private func proForThisRun(_ c: Checks) {
        print("\nRunPro outside the menu-bar app")
        let before = UserDefaults.standard.object(forKey: ProEnded.ranWithPro) as? Bool
        RunPro.turnOn(true)
        RunPro.forget()
        c.expect([RunPro.isRun, RunPro.latched], [false, false],
                 "selftest and the CLI have no run: Pro is the licence as it stands, as before")
        c.expect(UserDefaults.standard.object(forKey: ProEnded.ranWithPro) as? Bool, before,
                 "and turning Pro on or forgetting it there writes nothing to the defaults")
    }

    private func noUpdateCutoff(_ c: Checks) {
        print("\nNo update cut-off")
        let t0 = SelfTest.r6t0, day = SelfTest.r6day
        for (age, label) in [(400.0, "more than a year"), (1_100.0, "three years")] {
            var old = SelfTest.r6record(created: t0 - age * day)
            old.apply(.granted(PolarValidation(
                benefitID: PolarConfig.meetfactsBenefitID, customerName: "", customerEmail: "",
                licenceCreated: t0 - age * day, expiresAt: nil)), now: t0)
            c.expect(Entitlement.resolve(record: old, trialStarted: nil, now: t0), .pro,
                     "a licence bought \(label) ago is Pro, with nothing about updates ending")
            c.expect(LicenceStore.diagnostics(for: old, now: t0), [], "and has nothing to report")
        }
        let said = SelfTest.everythingSaid()
        let cutoff = said.filter {
            $0.localizedCaseInsensitiveContains("update") || $0.localizedCaseInsensitiveContains("year")
        }
        c.expect(cutoff, [], "no licence or trial sentence mentions updates or a year (\(said.count) checked)")
    }

    /// Every sentence the licence and the trial can put in front of somebody,
    /// in every state above.
    fileprivate static func everythingSaid() -> [String] {
        let t0 = r6t0
        var said: [String] = [
            LicenceMessage.revoked, LicenceMessage.notActivated, LicenceMessage.refusalUnconfirmed,
            LicenceMessage.activationRefused, LicenceMessage.keyNotFound, LicenceMessage.couldNotSave,
            LicenceMessage.unrecognisedBenefit, LicenceMessage.graceExpired(lastGood: t0),
            LicenceMessage.offline(lastGood: t0, daysLeft: 3), LicenceMessage.couldNotRemove(status: -25308),
        ]
        for state in r6states {
            said += LicenceStore.diagnostics(for: state.record, now: state.now)
            for runsPro in [true, false] {
                if let row = LicenceStore.menuRow(record: state.record, trialStarted: nil, now: state.now, runsPro: runsPro) {
                    said += [row.title, row.detail].compactMap { $0 }
                }
            }
            if let notice = ProEnded.atLaunch(
                hadPro: true, runsPro: false, record: state.record, trialStarted: t0, now: state.now)
            {
                said += [notice.title, notice.body]
            }
        }
        for days in [1.0, 28, 29.5, 30.5, 45] {
            let now = t0 + days * r6day
            for runsPro in [true, false] {
                if let row = LicenceStore.menuRow(record: nil, trialStarted: t0, now: now, runsPro: runsPro) {
                    said += [row.title, row.detail].compactMap { $0 }
                }
            }
            if let notice = ProEnded.atLaunch(hadPro: true, runsPro: false, record: nil, trialStarted: t0, now: now) {
                said += [notice.title, notice.body]
            }
        }
        return said
    }
}
