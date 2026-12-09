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
    /// Answers every delete as a locked keychain does.
    private let refuses: Bool

    init(_ record: LicenceRecord? = nil, refuses: Bool = false) {
        stored = record
        self.refuses = refuses
    }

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
        guard !refuses else { return .failed(status: -25308) }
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
        keyInTheField(c)
        backFromCheckout(c)
        theOtherAppsKey(c)
        deactivation(c)
        uninstallFrees(c)
        quietRefresh(c)
        noUpdateCutoff(c)
    }

    private func quietRefresh(_ c: Checks) {
        print("\nrefreshIfDue: no keychain write, and no request, that is not needed")
        let t0 = SelfTest.r6t0, hour: TimeInterval = 3_600
        func refresh(_ record: LicenceRecord, at now: Date) -> (writes: Int, asked: [String]) {
            let vault = StubVault(record)
            let sent = SentBodies()
            _ = try? runBlocking {
                await LicenceStore.refreshIfDue(
                    transport: LicenceStub(answers: [:], sent: sent), vault: vault, now: now, trialStarted: nil)
            }
            return (vault.writes, sent.endpoints)
        }
        let good = SelfTest.r6record()
        c.expect(refresh(good, at: t0 + hour).writes, 0, "a working licence an hour on: the clock alone is not written")
        c.expect(refresh(good, at: t0 + 2 * SelfTest.r6day).writes, 1, "two days on, the anchor is kept")
        var revoked = good
        revoked.apply(.refused(.notFound), now: t0)
        revoked.apply(.refused(.notFound), now: t0 + 3 * SelfTest.r6day)
        let refusedAt = t0 + 3 * SelfTest.r6day
        c.expect(refresh(revoked, at: refusedAt + hour).asked, [],
                 "a confirmed revocation an hour after its last check: Polar is not asked again")
        c.expect(refresh(revoked, at: refusedAt + 25 * hour).asked, ["validate"], "a day on, it is")
        let holdfns = SelfTest.r6state("HoldFn's key").record!
        c.expect(refresh(holdfns, at: t0 + hour).asked, [], "nor, within the day, for a key this build does not take")
        let outOfGrace = SelfTest.r6state("offline too long")
        c.expect(refresh(outOfGrace.record!, at: outOfGrace.now).asked, ["validate"],
                 "out of grace, every chance is taken, so reconnecting fixes it")
    }

    private func keyInTheField(_ c: Checks) {
        print("\nLicenceKey: the key out of what was pasted, and only what is clearly no key refused")
        let uuid = SelfTest.r6uuid
        let order = "9F8E7D6C-5B4A-4321-8765-0FEDCBA98765"
        let email = """
            Thank you for buying Meetfacts Pro! Order \(order).

            Your licence key: MEETFACTS-\(uuid).
            Keep this email — the key is also in your customer portal.
            """
        c.expect(LicenceKey.extract(from: email), "MEETFACTS-\(uuid)",
                 "the key out of the email paragraph, not the order's UUID before it")
        c.expect(LicenceKey.extract(from: "  MEETFACTS-\(uuid)\n"), "MEETFACTS-\(uuid)", "on its own, trimmed")
        c.expect(LicenceKey.extract(from: "(aviary-\(uuid.lowercased()))"), "aviary-\(uuid.lowercased())",
                 "a bundle key in brackets, any case")
        c.expect(LicenceKey.extract(from: " \(uuid) "), uuid, "a bare UUID that is the whole paste")
        c.expect(LicenceKey.extract(from: "Order \(order) is paid"), nil, "but not one inside a sentence")
        c.expect(LicenceKey.extract(from: "Key: HOLDFN-\(uuid)"), nil, "the UUID inside a HoldFn key is not taken for a bare one")
        c.expect(LicenceKey.notAKey("HOLDFN-\(uuid)"), LicenceKey.holdfn, "a HoldFn key is named for what it is")
        c.expect(LicenceKey.notAKey("Your key: holdfn-\(uuid)."), LicenceKey.holdfn, "in an email, any case")
        c.expect(LicenceKey.notAKey(" \n ")?.hasPrefix("Paste the licence key"), true, "nothing pasted: said plainly")
        c.expect([LicenceKey.notAKey("MEETFACTS-NEW-SHAPE-2027"), LicenceKey.notAKey(email)], [nil, nil],
                 "a key in a shape Polar has not issued yet still goes to Polar")

        let sent = SentBodies()
        let refused = try? runBlocking {
            await LicenceStore.activate(
                key: "HOLDFN-\(uuid)", label: "Ada's MacBook", version: "0.0.0",
                transport: LicenceStub(answers: [:], sent: sent), vault: StubVault(), configured: true)
        }
        c.expect(refused, .failure(.refused(LicenceKey.holdfn)), "activating a HoldFn key: the audit's sentence")
        c.expect(sent.endpoints, [], "without a call to Polar")
        let pasted = SentBodies()
        _ = try? runBlocking {
            await LicenceStore.activate(
                key: email, label: "Ada's MacBook", version: "0.0.0",
                transport: LicenceStub(answers: [:], sent: pasted), vault: StubVault(), configured: true)
        }
        c.expect(pasted.value("activate", "key"), "MEETFACTS-\(uuid)", "a pasted email sends the key alone, not the email")
    }

    private func backFromCheckout(_ c: Checks) {
        print("\nClipboardKey: the key from the email, offered after Buy")
        let seen: [String?] = MainActor.assumeIsolated {
            // A pasteboard of this run's own: the real clipboard is never read.
            let board = NSPasteboard(name: NSPasteboard.Name("meetfacts.selftest.\(UUID().uuidString)"))
            defer { board.releaseGlobally() }
            let saved = ClipboardKey.boughtAt
            defer { ClipboardKey.boughtAt = saved }
            let unasked = board.accessBehavior != .alwaysAllow
            let key = "Your licence key: MEETFACTS-\(SelfTest.r6uuid)."
            func copy(_ text: String) {
                board.clearContents()
                board.setString(text, forType: .string)
            }
            let bought = Date()
            board.clearContents()
            ClipboardKey.boughtAt = (board.changeCount, bought)
            let unchanged = ClipboardKey.peek(from: board)
            copy("Order 9F8E7D6C-5B4A-4321-8765-0FEDCBA98765")
            let other = ClipboardKey.peek(from: board)
            let kept = ClipboardKey.boughtAt == nil ? "used up" : "kept"
            let again = unasked ? ClipboardKey.peek(from: board) : nil
            copy(key)
            let copied = ClipboardKey.peek(from: board, now: bought + 600)
            let taken = ClipboardKey.boughtAt == nil ? nil : "kept"
            copy(key)
            let notAsked = unasked ? ClipboardKey.peek(from: board) : nil
            ClipboardKey.boughtAt = (board.changeCount, bought)
            copy("Order 9F8E7D6C-5B4A-4321-8765-0FEDCBA98765")
            _ = ClipboardKey.peek(from: board, now: bought + ClipboardKey.patience + 60)
            let gone = ClipboardKey.boughtAt == nil ? nil : "kept"
            return [unchanged, other, kept, again, copied, taken, notAsked, gone]
        }
        c.expect(seen, [nil, nil, "kept", nil, "MEETFACTS-\(SelfTest.r6uuid)", nil, nil, nil],
                 "nothing new copied since Buy: not read; something else copied first: no key, and the watch kept, "
                    + "without reading it twice; the email copied: its key offered, once; never read unasked, which "
                    + "would raise macOS's paste alert; half an hour on, given up")
    }

    private func theOtherAppsKey(_ c: Checks) {
        print("\nA key Polar activates for another app is given straight back")
        for (benefit, sentence, label) in [
            (PolarConfig.holdfnBenefitID, LicenceKey.holdfn, "HoldFn's"),
            ("some-other-benefit", LicenceMessage.unrecognisedBenefit, "another product's"),
        ] {
            let sent = SentBodies()
            let vault = StubVault()
            let validate = SelfTest.r6json(200, [
                "status": "granted", "benefit_id": benefit, "created_at": "2026-11-07T10:00:00Z",
                "customer": ["name": "Ada", "email": "ada@example.com"],
            ])
            let result = try? runBlocking {
                await LicenceStore.activate(
                    key: "AVIARY-\(SelfTest.r6uuid)", label: "Ada's MacBook", version: "0.0.0",
                    transport: LicenceStub(answers: [
                        "activate": SelfTest.r6json(200, ["id": "ACT-7"]), "validate": validate,
                        "deactivate": .http(status: 204, contentType: nil, body: Data()),
                    ], sent: sent),
                    vault: vault, configured: true)
            }
            c.expect(result, .failure(.refused(sentence)), "\(label) key: refused, saying whose it is")
            c.expect(sent.endpoints, ["activate", "deactivate", "validate"], "\(label) key: and deactivated at once")
            c.expect(sent.value("deactivate", "activation_id"), "ACT-7", "\(label) key: the activation just made")
            c.expect(vault.read() == nil, true, "\(label) key: nothing stored")
        }
    }

    private func deactivation(_ c: Checks) {
        print("\nRemove Licence frees the activation at Polar")
        let stored = SelfTest.r6record()
        func remove(_ answer: PolarResponse?, sent: SentBodies? = nil) -> (PolarDeactivateResult?, Bool) {
            let vault = StubVault(stored)
            let stub = LicenceStub(answers: answer.map { ["deactivate": $0] } ?? [:], sent: sent)
            let outcome = try? runBlocking {
                let result = await LicenceStore.deactivate(stored, transport: stub)
                _ = LicenceStore.remove(in: vault)
                return result
            }
            return (outcome, vault.read() == nil)
        }
        let sent = SentBodies()
        let online = remove(.http(status: 204, contentType: nil, body: Data()), sent: sent)
        c.expect(online.0, .deactivated, "204: the activation is freed")
        c.expect(online.1, true, "and the licence is gone from this Mac")
        c.expect(sent.fields("deactivate"), ["activation_id", "key", "organization_id"],
                 "sending the key, the organisation and this Mac's activation, nothing else")
        c.expect(remove(SelfTest.r6json(404, ["error": "ResourceNotFound", "detail": "Not found"])).0, .deactivated,
                 "Polar's 404: nothing left to free, which is what was asked for")
        let offline = remove(nil)
        c.expect(offline.0, .unreachable("no stub for deactivate"), "offline: not freed")
        c.expect(offline.1, true, "and removed from this Mac anyway")
        c.expect(remove(.html(404)).0, .unreachable("Polar answered 404"), "a proxy's 404 is not Polar's, so the slot may still be held")
        c.expect(remove(SelfTest.r6json(403, ["error": "NotPermitted", "detail": "No"])).0,
                 .unreachable("Polar answered 403"), "a 403 frees nothing")
        c.expect(remove(SelfTest.r6json(200, [:])).0, .unreachable("Polar answered 200"), "nor anything but a 204")
        c.expect(remove(.json(500, Data())).0, .unreachable("Polar answered 500"), "nor an outage")
        c.expect(LicenceMessage.removed(.deactivated).contains("ready for another Mac"), true,
                 "freed: the pane says the key can move")
        c.expect(LicenceMessage.removed(.unreachable("offline")).contains("may still count against the key's limit"),
                 true, "not freed: it says the slot may still be in use")
    }

    private func uninstallFrees(_ c: Checks) {
        print("\nUninstall's “Also free this Mac’s activation”, as Remove Licence does it")
        let stored = SelfTest.r6record()
        // In a run of this check's own, with defaults of its own: the next
        // launch must have no Pro lost to announce.
        func free(_ answer: PolarResponse?, refuses: Bool = false) -> (why: String?, gone: Bool, ranWithPro: Bool?) {
            let vault = StubVault(stored, refuses: refuses)
            nonisolated(unsafe) let defaults = SelfTest.scratchDefaults()
            defaults.set(true, forKey: ProEnded.ranWithPro)
            RunPro.start(true)
            defer { RunPro.start(nil) }
            let stub = LicenceStub(answers: answer.map { ["deactivate": $0] } ?? [:])
            let why = try? runBlocking {
                await Uninstall.freeActivation(stored, transport: stub, vault: vault, defaults: defaults)
            }
            return (why, vault.read() == nil, defaults.object(forKey: ProEnded.ranWithPro) as? Bool)
        }
        let freed = free(.http(status: 204, contentType: nil, body: Data()))
        c.expect(freed.why, nil, "freed: Uninstall goes ahead")
        c.expect(freed.gone, true, "with the licence gone from this Mac")
        c.expect(freed.ranWithPro, false,
                 "and remembered as removed on purpose, so a reinstall is not told its trial ended months ago")
        let locked = free(.http(status: 204, contentType: nil, body: Data()), refuses: true)
        c.expect(locked.why?.contains("couldn’t remove the licence from this Mac (keychain error -25308)"), true,
                 "freed, but the keychain kept the licence: said, with the status")
        c.expect(locked.why?.contains("Nothing was uninstalled"), true, "and nothing is uninstalled, so it can be retried")
        c.expect([locked.gone ? "gone" : "kept", "\(locked.ranWithPro ?? false)"], ["kept", "true"],
                 "the record stays, and so does the run's Pro")
        let offline = free(nil)
        c.expect(offline.why?.hasPrefix("Meetfacts couldn’t free this Mac’s activation (no stub for deactivate)"), true,
                 "Polar not reached: nothing freed, the reason without its own full stop")
        c.expect([offline.gone ? "gone" : "kept", "\(offline.ranWithPro ?? false)"], ["kept", "true"],
                 "and nothing removed or forgotten")
        c.expect(RunPro.isRun, false, "the check's run is over again")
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
        let reasons = SelfTest.r6states.flatMap { LicenceStore.diagnostics(for: $0.record, now: $0.now) }
        c.expect(reasons.filter { $0.contains("Pro is off") }, [],
                 "no reason in the pane says Pro is off: the run reading it may still have Pro until it restarts")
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
        c.expect(row(36.5, runsPro: true)?.first, "Your trial has ended", "said for the week")
        c.expect(row(45, runsPro: true), nil,
                 "then not: a run with Pro and no licence a week on is a licence removed, not news of the trial")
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

        // The bit is kept only once the notice is said: macOS still
        // undecided about notifications would drop it.
        var bit: Bool? = true
        func launch(undecided: Bool) -> String? {
            let notice = ProEnded.atLaunch(hadPro: bit, runsPro: false, record: nil, trialStarted: start, now: ended)
            guard ProEnded.remembers(notice, undecided: undecided) else { return "unsaid" }
            bit = false
            return notice?.title
        }
        c.expect([launch(undecided: true), launch(undecided: true), launch(undecided: false), launch(undecided: false)],
                 ["unsaid", "unsaid", "Your Meetfacts Pro trial has ended", nil],
                 "macOS not yet answered: the notice is kept for a launch that can post it, then said once")
        c.expect(ProEnded.remembers(nil, undecided: true), true, "nothing to say is remembered whatever macOS says")
    }

    private func proForThisRun(_ c: Checks) {
        print("\nRunPro outside the menu-bar app, and in a run")
        // Defaults of the check's own: a regression here must never write
        // the person's `ran_with_pro`.
        let defaults = SelfTest.scratchDefaults()
        RunPro.turnOn(true, defaults)
        RunPro.forget(defaults)
        c.expect([RunPro.isRun, RunPro.latched], [false, false],
                 "selftest and the CLI have no run: Pro is the licence as it stands, as before")
        c.expect(defaults.object(forKey: ProEnded.ranWithPro) as? Bool, nil,
                 "and turning Pro on or forgetting it there writes nothing to the defaults")

        RunPro.start(false)
        defer { RunPro.start(nil) }
        var remembered: [Bool?] = []
        func note() { remembered.append(defaults.object(forKey: ProEnded.ranWithPro) as? Bool) }
        RunPro.turnOn(false, defaults)
        note()
        RunPro.turnOn(true, defaults)
        note()
        RunPro.forget(defaults)
        note()
        RunPro.turnOn(true, defaults)
        note()
        c.expect(remembered, [nil, true, false, true],
                 "a run: nothing granted, nothing written; a key activated, remembered; Remove, forgotten; "
                    + "a key activated again in the same run, remembered again")
        c.expect(RunPro.latched, true, "and Pro stays on for the run throughout")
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
            LicenceMessage.removed(.deactivated), LicenceMessage.removed(.unreachable("offline")), LicenceKey.holdfn,
            LicenceKey.notAKey("") ?? "",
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
