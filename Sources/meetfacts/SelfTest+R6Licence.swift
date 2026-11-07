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
        noUpdateCutoff(c)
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
        }
        return said
    }
}
