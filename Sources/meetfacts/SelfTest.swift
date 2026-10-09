import AVFoundation
import ArgumentParser
import CryptoKit
import Foundation
import Security

/// Tiny assertion accumulator: prints one line per check and remembers how
/// many failed, so `run()` can set the exit code.
private final class Checks {
    private(set) var failures = 0

    func expect<T: Equatable>(_ actual: T, _ expected: T, _ label: String) {
        let ok = actual == expected
        if !ok { failures += 1 }
        print("\(ok ? "✓" : "✗") \(label)")
        if !ok { print("    expected: \(expected)\n    actual:   \(actual)") }
    }
}

/// Hidden self-check for the pure post-recording logic: voice matching,
/// diarized-speaker labelling, and transcript rendering. No audio devices, no
/// models, no network — these are the parts that silently mislabel or mis-time
/// a finished transcript.
///
/// A SwiftPM test target would be the usual home for this, but XCTest and
/// swift-testing ship with Xcode, not the Command Line Tools, so a subcommand
/// is what actually runs everywhere the binary does.
struct SelfTest: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "selftest",
        abstract: "Check labelling and transcript rendering against known cases (debug).",
        shouldDisplay: false
    )

    func run() throws {
        let c = Checks()
        cosine(c)
        labelling(c)
        try transcode(c)
        summaryParsing(c)
        meetingDetection(c)
        audioProcesses(c)
        try systemAudioScope(c)
        try crashRecovery(c)
        try sessionMeta(c)
        try speakerEditing(c)
        try transcriptRendering(c)
        speakerNaming(c)
        sessionPresentation(c)
        sessionTools(c)
        responsibleProcess(c)
        installerOutput(c)
        codeSigning(c)
        loginItemPlist(c)
        licenceVerification(c)
        featherFrames(c)
        updaterRelaunchOwnership(c)
        try speakerMigration(c)
        try sessionNaming(c)
        try speakerRegistryEditing(c)
        try actionItems(c)
        try trialAndLicence(c)
        omlxAddress(c)

        print()
        if c.failures > 0 {
            print("✗ \(c.failures) check(s) failed")
            throw ExitCode(1)
        }
        print("✓ all checks passed")
    }

    /// The address field takes what people actually type, which is rarely a
    /// URL. Getting this wrong points summaries at nowhere and reports the
    /// server as down.
    private func omlxAddress(_ c: Checks) {
        print("\nOMLXEngine.address")
        func text(_ typed: String) -> String { OMLXEngine.address(typed)?.absoluteString ?? "nil" }
        c.expect(text("192.168.1.5:8000"), "http://192.168.1.5:8000", "bare host and port gains a scheme")
        c.expect(text("mac-studio.local:8000"), "http://mac-studio.local:8000", "bonjour name")
        c.expect(text("https://box.example:443"), "https://box.example:443", "an explicit scheme is kept")
        c.expect(text("  127.0.0.1:8000  "), "http://127.0.0.1:8000", "surrounding space is trimmed")
        c.expect(text(""), "nil", "empty is not an address")
        c.expect(text("   "), "nil", "blank is not an address")
        c.expect(text(":8000"), "nil", "a port with no host is not an address")
    }

    private func speakerMigration(_ c: Checks) throws {
        print("\nSpeakerRegistry.migrate")
        let tmp = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("meetfacts-migrate-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmp) }

        let legacy = tmp.appendingPathComponent("old/speakers.json")
        let current = tmp.appendingPathComponent("new/speakers.json")
        try FileManager.default.createDirectory(
            at: legacy.deletingLastPathComponent(), withIntermediateDirectories: true)
        let payload = Data(#"[{"name":"Ada","embedding":[0.5,0.5]}]"#.utf8)
        try payload.write(to: legacy)

        c.expect(SpeakerRegistry.migrate(from: legacy, to: current), true, "copies the old file")
        c.expect(try? Data(contentsOf: current), payload, "byte for byte")
        c.expect(FileManager.default.fileExists(atPath: legacy.path), true,
                 "leaves the original alone — embeddings cannot be recaptured")

        // Second run must not clobber a registry that has moved on since.
        let newer = Data(#"[{"name":"Grace","embedding":[0.1,0.9]}]"#.utf8)
        try newer.write(to: current)
        c.expect(SpeakerRegistry.migrate(from: legacy, to: current), false, "does not run twice")
        c.expect(try? Data(contentsOf: current), newer, "leaves the live registry untouched")

        c.expect(
            SpeakerRegistry.migrate(from: tmp.appendingPathComponent("absent.json"),
                                    to: tmp.appendingPathComponent("also-absent.json")),
            false, "no legacy file is not an error")
    }

    private func updaterRelaunchOwnership(_ c: Checks) {
        print("\nUpdater.ownsPID")
        // Whether launchd owns this process decides who relaunches it after an
        // update. Getting it wrong is silent: the app installs, quits, and
        // never returns.
        let loaded = """
            com.meetfacts.Meetfacts = {
                    active count = 1
                    path = /Users/x/Library/LaunchAgents/com.meetfacts.Meetfacts.plist
                    state = running
                    pid = 4242
                    program = /Applications/meetfacts.app/Contents/MacOS/meetfacts
            }
            """
        c.expect(Updater.ownsPID(loaded, pid: 4242), true, "our pid — launchd owns us")
        c.expect(Updater.ownsPID(loaded, pid: 99), false,
                 "job loaded but a different pid — a second copy is not the managed one")
        c.expect(Updater.ownsPID("Could not find service", pid: 4242), false,
                 "no job at all — a drag install, Sparkle must relaunch it")
        c.expect(Updater.ownsPID("", pid: 4242), false, "empty output")
    }

    private func featherFrames(_ c: Checks) {
        print("\nMenuBar.writingFrames")
        // The failure this guards against is silent: a malformed SVG makes
        // NSImage(data:) return nil, the frame list comes out empty, and the
        // recording animation simply never happens with nothing logged.
        //
        // Only Sendable answers cross back out of the main actor — Checks is a
        // plain class and stays on this side of the hop.
        struct Frames: Sendable {
            var still: Bool
            var rotated: Bool
            var count: Int
            var allValid: Bool
            var allTemplate: Bool
            var stillHasTransform: Bool
            var pivotsAtNib: Bool
        }
        let f = MainActor.assumeIsolated {
            Frames(
                still: MenuBarController.featherImage() != nil,
                rotated: MenuBarController.featherImage(rotation: 7) != nil,
                count: MenuBarController.writingFrames.count,
                allValid: MenuBarController.writingFrames.allSatisfy { $0.isValid },
                allTemplate: MenuBarController.writingFrames.allSatisfy { $0.isTemplate },
                stillHasTransform: MenuBarController.featherSVG(rotation: 0).contains("rotate"),
                pivotsAtNib: MenuBarController.featherSVG(rotation: 7)
                    .contains("rotate(7.00 3 21)"))
        }
        c.expect(f.still, true, "static feather renders")
        c.expect(f.rotated, true, "rotated feather renders")
        c.expect(f.count, 12, "a full stroke of frames")
        c.expect(f.allValid, true, "all valid")
        c.expect(f.allTemplate, true, "template, so the menu bar tints them light and dark")
        c.expect(f.stillHasTransform, false, "no transform when still")
        // Pivot at the nib, not the centre — a meetfacts turning about its middle
        // reads as waving rather than writing.
        c.expect(f.pivotsAtNib, true, "rotates about the nib")
    }

    /// Wrap a payload in the licence armour, signed with the given key.
    ///
    /// Every licence fixture in this file is built here, at runtime, from a
    /// throwaway keypair. A licence signed by the *real* key must never appear
    /// in this source: `SelfTest` has no `#if DEBUG` guard, so anything written
    /// here is compiled into the shipped binary, where `strings` would hand it
    /// to whoever downloaded the free build.
    private func armour(_ json: String, signedBy signer: Curve25519.Signing.PrivateKey) -> String {
        let payload = Data(json.utf8)
        let signature = try! signer.signature(for: payload)
        func b64(_ d: Data) -> String {
            d.base64EncodedString()
                .replacingOccurrences(of: "+", with: "-")
                .replacingOccurrences(of: "/", with: "_")
                .replacingOccurrences(of: "=", with: "")
        }
        return "----- BEGIN PATRONUM LICENCE -----\n\(b64(payload))\n.\n\(b64(signature))\n----- END PATRONUM LICENCE -----"
    }

    private func licenceVerification(_ c: Checks) {
        print("\nLicence.verify")
        // Signed here with a throwaway key: a verifier only ever run against
        // valid input has not been tested. Every case below is one a real
        // licence file can arrive in.
        let key = Curve25519.Signing.PrivateKey()
        let other = Curve25519.Signing.PrivateKey()

        let json = """
            {"v":1,"id":"PQ-TEST","name":"A Tester","email":"a@example.com",\
            "products":["meetfacts","holdfn"],"edition":"pro","issued":"2026-09-22",\
            "updatesUntil":"2027-09-22","majorVersion":1}
            """
        let good = armour(json, signedBy: key)

        let licence = try? Licence.verify(good, publicKey: key.publicKey)
        c.expect(licence?.id, "PQ-TEST", "a good licence verifies")
        c.expect(licence?.covers("meetfacts"), true, "covers the product it names")
        c.expect(licence?.covers("holdfn"), true, "one bundle licence covers both apps")
        c.expect(licence?.covers("something-else"), false, "and nothing it does not name")

        // Tamper with one character of the payload.
        var flipped = Array(good)
        if let i = flipped.firstIndex(of: "\n").map({ flipped.index(after: $0) }) {
            flipped[i] = flipped[i] == "A" ? "B" : "A"
        }
        c.expect(
            (try? Licence.verify(String(flipped), publicKey: key.publicKey)) == nil, true,
            "a payload edited by one character is refused")

        c.expect(
            (try? Licence.verify(armour(json, signedBy: other), publicKey: key.publicKey)) == nil,
            true, "a licence signed with the wrong key is refused")

        for junk in ["", "not a licence", "aaaa.bbbb", "-----BEGIN-----\n.\n-----END-----"] {
            c.expect(
                (try? Licence.verify(junk, publicKey: key.publicKey)) == nil, true,
                "refuses junk without crashing: \"\(junk.prefix(16))\"")
        }

        // A licence from a future format must not be parsed on a guess.
        let future = json.replacingOccurrences(of: "\"v\":1", with: "\"v\":99")
        do {
            _ = try Licence.verify(armour(future, signedBy: key), publicKey: key.publicKey)
            c.expect("parsed", "refused", "a newer format version is refused")
        } catch LicenceError.unsupportedVersion(let v) {
            c.expect(v, 99, "a newer format version is named, not guessed at")
        } catch {
            c.expect("\(error)", "unsupportedVersion(99)", "a newer format version is named")
        }

        // Update entitlement, and the security-fix exemption.
        guard let licence else { return }
        let inYear = Licence.day("2027-01-01")!
        let afterYear = Licence.day("2028-01-01")!
        c.expect(licence.mayInstall(publishedOn: inYear), true, "updates inside the year")
        c.expect(licence.mayInstall(publishedOn: afterYear), false, "not after it")
        c.expect(
            licence.mayInstall(publishedOn: afterYear, securityFix: true), true,
            "a security fix always installs — support does not end with the update year")

        // Entitlement resolution.
        let now = Licence.day("2026-10-01")!
        c.expect(
            Licence.entitlement(licence: licence, product: "meetfacts", trialStarted: nil, now: now),
            .pro, "a current licence is pro")
        c.expect(
            Licence.entitlement(licence: licence, product: "meetfacts", trialStarted: nil, now: afterYear),
            .lapsed, "past the update year it lapses, it does not revert to free")
        c.expect(
            Licence.entitlement(
                licence: nil, product: "meetfacts",
                trialStarted: Licence.day("2026-09-20"), now: now),
            .trial(daysLeft: 19), "a running trial counts down")
        c.expect(
            Licence.entitlement(
                licence: nil, product: "meetfacts",
                trialStarted: Licence.day("2026-01-01"), now: now),
            .free, "an expired trial falls back to free, never to nothing")
        c.expect(
            Licence.entitlement(licence: nil, product: "meetfacts", trialStarted: nil, now: now),
            .free, "no licence and no trial is free, not blocked")
    }

    private func loginItemPlist(_ c: Checks) {
        print("\nLoginItem.plist")
        // Pure: builds the dictionary, touches no disk. The menu-bar toggle and
        // `install --launch-at-login` both go through this, so a drift here
        // would silently give the two paths different agents.
        let exe = "/Applications/meetfacts.app/Contents/MacOS/meetfacts"
        let plist = LoginItem.plist(executable: exe, outLog: "/tmp/o", errLog: "/tmp/e")
        c.expect(plist["Label"] as? String, LoginItem.label, "label")
        c.expect(plist["ProgramArguments"] as? [String], [exe, "run"], "runs the daemon")
        c.expect(plist["RunAtLoad"] as? Bool, true, "runs at load")
        c.expect((plist["KeepAlive"] as? [String: Any])?["SuccessfulExit"] as? Bool, false,
                 "restarts on a crash, not on a clean exit")
    }

    private func installerOutput(_ c: Checks) {
        print("\nInstall.run")
        let installer = Install()
        for stream in ["stdout", "stderr"] {
            let redirect = stream == "stderr" ? " >&2" : ""
            // The watchdog makes a full-pipe deadlock fail instead of hanging CI.
            let script = """
                (sleep 3; kill -TERM $$ 2>/dev/null) &
                watchdog=$!
                i=0
                while [ "$i" -lt 8192 ]; do
                    printf 'installer-output-buffer-test\\n'\(redirect)
                    i=$((i + 1))
                done
                exec 2>/dev/null
                kill "$watchdog" 2>/dev/null
                wait "$watchdog" 2>/dev/null
                exit 7
                """
            let result = installer.run("/bin/sh", ["-c", script])
            c.expect(result.status, 7, "drains \(stream) before waiting for exit")
            c.expect(result.stderr.count, stream == "stderr" ? 237_568 : 0,
                     "captures stderr and discards stdout")
        }
        c.expect(installer.run("/nonexistent-meetfacts-test", []).status, -1,
                 "reports failure to launch a tool")
    }

    /// What a signed bundle demands of whatever claims to be its next version,
    /// and which certificate signs it. Sparkle installs an update whose
    /// signature satisfies the installed copy's designated requirement, and
    /// TCC keys the Microphone grant on it, so an identifier-only requirement
    /// on a release build hands both to any code that claims the identifier.
    private func codeSigning(_ c: Checks) {
        print("\nInstall.designatedRequirement")
        let identifier = "identifier \"com.meetfacts.Meetfacts\""
        // Developer ID markers too: OU alone also admits the team's Apple
        // Development certificates.
        let team = "anchor apple generic"
            + " and certificate 1[field.1.2.840.113635.100.6.2.6] exists"
            + " and certificate leaf[field.1.2.840.113635.100.6.1.13] exists"
            + " and certificate leaf[subject.OU] = \"5SB3S8ESR3\""
        let sha1 = String(repeating: "A", count: 40)
        // A SHA-1 is what a Developer ID is signed by; a name is what
        // `bundle --identity` may still be handed.
        for (identity, what) in [(sha1, "by SHA-1"), ("Developer ID Application: X (5SB3S8ESR3)", "by name")] {
            let requirement = Install.designatedRequirement(identity: identity)
            c.expect(requirement, "\(identifier) and \(team)",
                     "a Developer ID \(what) pins the identifier, Developer ID and the team")
            var compiled: SecRequirement?
            c.expect(SecRequirementCreateWithString(requirement as CFString, [], &compiled), errSecSuccess,
                     "and the requirement compiles")
        }
        c.expect(Install.designatedRequirement(identity: "meetfacts-dev"), identifier,
                 "the self-signed dev certificate pins the identifier only, so grants survive rebuilds")
        c.expect(Install.designatedRequirement(identity: "-"), identifier, "and so does ad-hoc")

        print("\nInstall.developerIDs")
        let old = String(repeating: "A", count: 40), new = String(repeating: "B", count: 40)
        let duplicate = """
              1) \(old) "Developer ID Application: Old Name (5SB3S8ESR3)"
              2) \(old) "Developer ID Application: Old Name (5SB3S8ESR3)"
            """
        let listing = duplicate + """

              3) \(new) "Developer ID Application: New Name (5SB3S8ESR3)"
              4) \(String(repeating: "C", count: 40)) "Apple Development: Someone (RP4AXPC5H3)"
              5) \(String(repeating: "D", count: 40)) "Developer ID Application: Other (OTHERTEAM1)"
                 5 valid identities found
            """
        let found = Install.developerIDs(in: listing)
        c.expect(found.map(\.id), [old, new], "one entry per certificate, our team's Developer IDs only")
        c.expect(found.first?.name, "Developer ID Application: Old Name (5SB3S8ESR3)", "keeps the name for logs")

        // Stands in for the keychain: old 2026-09-20, new 2026-10-09, and
        // two that share a day. Anything else has no readable date.
        let sameDay = Date(timeIntervalSince1970: 1_700_000_000)
        let starts = [
            old: Date(timeIntervalSince1970: 1_789_912_963), new: Date(timeIntervalSince1970: 1_791_533_783),
            "E": sameDay, "F": sameDay,
        ]
        func choose(_ ids: [Install.SigningIdentity], _ override: String? = nil) -> String {
            do {
                return try Install.chooseDeveloperID(ids, override: override, notBefore: { starts[$0] })?.id
                    ?? "fallback"
            } catch {
                return "error: \(error)"
            }
        }
        func stops(_ result: String, listing ids: [Install.SigningIdentity]) -> Bool {
            result.hasPrefix("error:") && ids.allSatisfy { result.contains($0.id) }
        }
        func identity(_ id: String) -> Install.SigningIdentity { .init(id: id, name: id) }
        c.expect(choose(Install.developerIDs(in: duplicate)), old,
                 "one certificate in two keychains is one identity, not an ambiguity")
        c.expect(choose([]), "fallback", "none falls back to the development identity")
        c.expect(choose(found), new, "of two distinct certificates the newest wins")
        c.expect(choose(found.reversed()), new, "whatever order the keychain lists them in")
        let undated = found + [identity("G")]
        c.expect(stops(choose(undated), listing: undated), true,
                 "a date that cannot be read stops and lists them rather than guess")
        let tied = [identity("E"), identity("F")]
        c.expect(stops(choose(tied), listing: tied), true, "so do two sharing the newest date")
        c.expect(choose(tied + [found[0]]), old, "a shared date below the newest does not matter")
        c.expect(choose(found, old.lowercased()), old, "DEVELOPER_ID_SHA1 picks one, in any case, even the older")
        c.expect(choose(found, String(repeating: "D", count: 40)).hasPrefix("error:"), true,
                 "DEVELOPER_ID_SHA1 of another team's certificate is an error")
        c.expect(choose([found[0]], new).hasPrefix("error:"), true,
                 "and so is one that is not in the keychain")
    }

    // MARK: -

    /// The two pieces of pure logic the sessions window leans on. Both are
    /// small and both decide something a user sees: which label gets renamed,
    /// and whether a speaker still needs naming at all.
    private func speakerNaming(_ c: Checks) {
        print("\nInstall.usesTimestamp")
        c.expect(
            Install.usesTimestamp(identity: "Developer ID Application: Someone (TEAMID)"), true,
            "a real certificate gets the secure timestamp notarization requires")
        c.expect(
            Install.usesTimestamp(identity: "meetfacts-dev"), false,
            "a self-signed development certificate does not")
        c.expect(
            Install.usesTimestamp(identity: "-"), false,
            "and ad-hoc signing cannot be timestamped at all")

        print("\nSpeakerNaming.canonical")
        c.expect(SpeakerNaming.canonical("2"), "them 2", "a bare number means a remote speaker")
        c.expect(SpeakerNaming.canonical(" 3 "), "them 3", "surrounding space is not part of it")
        c.expect(SpeakerNaming.canonical("them 1"), "them 1", "a full label passes through")
        c.expect(SpeakerNaming.canonical("Andre"), "Andre", "a name is already canonical")

        print("\nSessionStore.colorIndex")
        c.expect(SessionStore.colorIndex(for: "me"), nil, "\"me\" takes the accent, not a palette slot")
        c.expect(SessionStore.colorIndex(for: "Me"), nil, "and case does not change that")
        c.expect(
            SessionStore.colorIndex(for: "them 1") == SessionStore.colorIndex(for: "them 1"), true,
            "a speaker keeps the same colour across calls")
        c.expect(
            SessionStore.colorIndex(for: "them 1") != SessionStore.colorIndex(for: "them 2"), true,
            "different speakers get different colours")
        c.expect(
            (0..<SessionStore.speakerPalette).contains(
                SessionStore.colorIndex(for: "Andre") ?? -1), true,
            "a named speaker still lands inside the palette")

        print("\nSessionStore.isNamed")
        c.expect(SessionStore.isNamed("them 2"), false, "a diarized label is not a name")
        c.expect(SessionStore.isNamed("them"), false, "the bare prefix is not a name either")
        c.expect(SessionStore.isNamed("me"), false, "\"me\" is the local speaker, not a name")
        c.expect(SessionStore.isNamed("Andre"), true, "a real name is a name")
        c.expect(
            SessionStore.isNamed("Themba"), true,
            "a name that merely starts with \"them\" is still a name")
    }

    /// The two bits of pure logic behind how the sessions list and transcript
    /// read. Both decide something visible and neither needs a window.
    private func sessionPresentation(_ c: Checks) {
        print("\nSessionStore.blocks")
        let segments = [
            Transcript.Segment(speaker: "them 1", start_ms: 0, end_ms: 1000, text: "Hallo."),
            Transcript.Segment(speaker: "them 1", start_ms: 1000, end_ms: 2000, text: "Wie geht es?"),
            Transcript.Segment(speaker: "me", start_ms: 2000, end_ms: 3000, text: "Gut."),
            Transcript.Segment(speaker: "them 1", start_ms: 3000, end_ms: 4000, text: "Schön."),
        ]
        let blocks = SessionStore.blocks(from: segments)
        c.expect(blocks.count, 3, "consecutive turns by one speaker merge into a block")
        c.expect(blocks.first?.text, "Hallo. Wie geht es?", "merged lines are joined")
        c.expect(blocks.first?.startMs, 0, "a block keeps the start of its first line")
        c.expect(
            blocks.last?.speaker, "them 1",
            "the same speaker returning later starts a new block, not a merge")
        c.expect(
            SessionStore.blocks(from: [
                Transcript.Segment(speaker: "me", start_ms: 0, end_ms: 1, text: "   ")
            ]).isEmpty, true, "a blank segment contributes nothing")

        print("\nSessionStore.correct")
        let corrigible = [
            Transcript.Segment(speaker: "them 1", start_ms: 0, end_ms: 1000, text: "Mietli"),
            Transcript.Segment(speaker: "them 1", start_ms: 1000, end_ms: 2500, text: "oder von was"),
            Transcript.Segment(speaker: "me", start_ms: 2500, end_ms: 3000, text: "Ja."),
        ]
        let merged = SessionStore.blocks(from: corrigible)
        c.expect(merged.first?.segments, 0..<2, "a block records which segments it merged")
        c.expect(merged.last?.segments, 2..<3, "and the next block starts where it left off")
        // The write itself needs a session on disk; what matters here is that
        // the range a correction would replace covers exactly the right
        // segments and keeps the block's own span.
        c.expect(merged.first?.startMs, 0, "a corrected block would keep the first start")
        c.expect(
            corrigible[(merged.first?.segments.upperBound ?? 1) - 1].end_ms, 2500,
            "and the last end, so the replacement covers the same span")

        print("\nSessionStore.speakerOrder")
        c.expect(
            SessionStore.speakerOrder(in: merged), ["them 1", "me"],
            "speakers come back in the order they first talk, without repeats")

        print("\nSessionStore.date(fromFolderName:)")
        c.expect(
            SessionStore.date(fromFolderName: "2026.09.15-1432") != nil, true,
            "a session folder name is a timestamp")
        c.expect(
            SessionStore.date(fromFolderName: "2026.09.15-1432-2") != nil, true,
            "a same-minute collision suffix still parses")
        c.expect(
            SessionStore.date(fromFolderName: "not-a-session"), nil,
            "anything else is undated rather than wrong")
    }

    /// Ticking action items off, and which summary engine leads.
    private func actionItems(_ c: Checks) throws {
        print("\nMeetingSummary.ActionItem decoding")
        let decoder = JSONDecoder()
        let legacy = Data(#"{"task":"Send the deck","owner":"Kai"}"#.utf8)
        let old = try decoder.decode(MeetingSummary.ActionItem.self, from: legacy)
        c.expect(old.done, false, "a summary written before ticks existed still reads")
        c.expect(old.task, "Send the deck", "and keeps its task")
        let ticked = try decoder.decode(
            MeetingSummary.ActionItem.self,
            from: Data(#"{"task":"Send the deck","owner":null,"done":true}"#.utf8))
        c.expect(ticked.done, true, "a tick round-trips")
        c.expect(ticked.owner, nil, "an absent owner is absent, not empty")

        print("\nMeetingSummary.rendered")
        var summary = MeetingSummary(overview: "Short one.")
        summary.actionItems = [
            .init(task: "Send the deck", owner: "Kai", done: true),
            .init(task: "Book the room", owner: nil),
        ]
        let markdown = summary.rendered(title: "Jour-Fixe")
        c.expect(markdown.contains("- [x] Send the deck"), true, "a done item renders ticked")
        c.expect(markdown.contains("- [ ] Book the room"), true, "an open one does not")

        print("\nSummarizer.Stage")
        c.expect(
            Summarizer.Stage.condensing(part: 2, of: 5).label, "Condensing part 2 of 5…",
            "the one stage whose length is known in advance says so")
        c.expect(Summarizer.Stage.starting.label.isEmpty, false, "and every stage has a label")
        c.expect(Summarizer.Stage.writing.label.isEmpty, false, "including the last one")

        print("\nMeetingSummary.carryingProgress")
        var before = MeetingSummary(overview: "First pass.")
        before.actionItems = [
            .init(task: "Send the deck", owner: "Kai", done: true, reminderID: "rem-1"),
            .init(task: "Book the room", owner: nil, done: false),
        ]
        var after = MeetingSummary(overview: "Second pass, different words.")
        after.actionItems = [
            .init(task: "Send the deck", owner: "Kai"),
            .init(task: "Reserve a meeting room", owner: nil),
        ]
        let merged = after.carryingProgress(from: before)
        c.expect(
            merged.actionItems[0].done, true,
            "an item whose wording survived is the same commitment and keeps its tick")
        c.expect(
            merged.actionItems[0].reminderID, "rem-1",
            "and keeps its reminder, so a re-summary does not orphan one and make a second")
        c.expect(
            merged.actionItems[1].done, false,
            "a reworded item starts fresh — matching loosely would tick off something nobody did")
        c.expect(
            merged.overview, "Second pass, different words.",
            "and the new summary is the one kept")

        print("\nSessionStore.setActionItem")
        let dir = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("meetfacts-actions-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        try summary.write(to: dir, title: "Jour-Fixe")

        try SessionStore.setActionItem(at: 1, done: true, in: dir)
        c.expect(
            SessionStore.summary(in: dir)?.actionItems.map(\.done), [true, true],
            "ticking one leaves the other alone")
        try SessionStore.setActionItem(at: 0, done: false, in: dir)
        c.expect(
            SessionStore.summary(in: dir)?.actionItems.map(\.done), [false, true],
            "and a tick can be taken back")
        // An index past the end is what a stale list hands you; it must not
        // throw or rewrite the file.
        try SessionStore.setActionItem(at: 9, done: true, in: dir)
        c.expect(
            SessionStore.summary(in: dir)?.actionItems.count, 2,
            "an index that no longer exists changes nothing")

        print("\nSessionStore.actionItems")
        let session = SessionStore.load(dir: dir)
        c.expect(
            SessionStore.actionItems(in: [session]).map(\.item.task), ["Send the deck"],
            "the open list leaves out what is done")
        c.expect(
            SessionStore.actionItems(in: [session], includingDone: true).count, 2,
            "and shows everything when asked")
        c.expect(
            SessionStore.actionItems(in: [session]).first?.index, 0,
            "each item carries its position, since the text is not unique")

        print("\nSummaryPrompt.title")
        c.expect(SummaryPrompt.title("Budget review"), "Budget review", "a clean title passes through")
        c.expect(
            SummaryPrompt.title("\"Q4 planning\""), "Q4 planning",
            "models quote it however firmly they are asked not to")
        c.expect(
            SummaryPrompt.title("Meeting: Pipeline security"), "Pipeline security",
            "and prefix it with the word they were told to leave out")
        c.expect(
            SummaryPrompt.title("Recorder integration."), "Recorder integration",
            "a trailing full stop is not part of a name")
        c.expect(SummaryPrompt.title("   "), nil, "whitespace is not a title")
        c.expect(SummaryPrompt.title(nil), nil, "neither is a missing field")
        c.expect(
            SummaryPrompt.title(String(repeating: "long ", count: 20)), nil,
            "a paragraph means the model answered the wrong question — better a date")
        c.expect(
            SummaryPrompt.title("Two\nlines"), nil,
            "and a name does not have a second line")

        print("\nSummaryPrompt.parse carries the title")
        let parsed = try SummaryPrompt.parse(
            #"{"title":"Pipeline security","overview":"Talked it through.","keyPoints":[]}"#)
        c.expect(parsed.title, "Pipeline security", "the title comes back with the summary")
        let untitled = try SummaryPrompt.parse(#"{"overview":"Talked it through."}"#)
        c.expect(untitled.title, nil, "a reply without one still parses")

        print("\nSummarizer.engines — pinning Apple")
        if #available(macOS 26.0, *) {
            let pinned = Summarizer.engines(choice: Summarizer.appleChoice)
            c.expect(pinned.count, 1, "pinned means pinned — no second engine to fall through to")
            c.expect(
                pinned.first?.name, AppleSummaryEngine().name,
                "and the one engine is Apple's")
        }

        print("\nMeetingSummary.ActionItem reminderID")
        let withReminder = try JSONDecoder().decode(
            MeetingSummary.ActionItem.self,
            from: Data(#"{"task":"Send the deck","owner":null,"reminderID":"x-apple-reminder:1"}"#.utf8))
        c.expect(
            withReminder.reminderID, "x-apple-reminder:1",
            "a pushed item remembers where it went, so a second push cannot duplicate it")
        let never = try JSONDecoder().decode(
            MeetingSummary.ActionItem.self, from: Data(#"{"task":"Book the room"}"#.utf8))
        c.expect(never.reminderID, nil, "and one written before this existed still reads")

        print("\nSummarizer.engines")
        c.expect(
            Summarizer.engines(choice: "mlx-community/Qwen3-8B").first?.name.hasPrefix("oMLX"),
            true, "a model named in the config leads")
        if #available(macOS 26.0, *) {
            c.expect(
                Summarizer.engines(choice: nil).first?.name, AppleSummaryEngine().name,
                "with nothing chosen, the engine that needs no download leads")
            c.expect(
                Summarizer.engines(choice: "mlx-community/Qwen3-8B").count, 2,
                "and the other is still a fallback rather than being dropped")
        }
    }

    /// The trial clock and the licence on disk.
    ///
    /// Both write real files and a real keychain item, so both are pointed at
    /// disposable ones. Clobbering the live trial would silently hand this Mac
    /// another thirty days, or take them away.
    private func trialAndLicence(_ c: Checks) throws {
        print("\nLicenceStore.publicKey")
        c.expect(
            LicenceStore.publicKey != nil, true,
            "the embedded key parses — a mistyped constant fails here, not on a customer's Mac")
        // Pinning the *public* half is what catches a build picking up the
        // wrong key, and the public half is not a secret. A licence signed by
        // the private half would prove the same thing and hand every free
        // download a working Pro key, so it is not in this file.
        c.expect(
            LicenceStore.publicKey?.rawRepresentation.base64EncodedString(),
            "HRdxeOwl7mJdvqNStpPtNUI0gk2kXUP0Fye2XneywlA=",
            "and it is the key this build is meant to ship")

        // A throwaway keypair, with LicenceStore pointed at its public half for
        // the round-trip below. This exercises save/licence/remove against a
        // licence it accepts without compiling one signed by the real key into
        // the binary.
        let key = Curve25519.Signing.PrivateKey()
        let verifier = key.publicKey
        let fixture = armour(
            """
            {"v":1,"id":"PQ-TEST-0001-0001","name":"Test Buyer","email":"test@example.com",\
            "products":["meetfacts","holdfn"],"edition":"pro","issued":"2026-09-22",\
            "updatesUntil":"2027-09-22","majorVersion":1}
            """, signedBy: key)

        print("\nLicenceStore.save")
        let dir = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("meetfacts-licence-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        setenv("MEETFACTS_LICENCE", dir.appendingPathComponent("licence.txt").path, 1)
        defer { unsetenv("MEETFACTS_LICENCE") }

        c.expect(
            LicenceStore.licence(verifiedBy: verifier), nil, "nothing stored is no licence")
        let saved = try LicenceStore.save(fixture, verifiedBy: verifier)
        c.expect(saved.id, "PQ-TEST-0001-0001", "a licence it accepts is stored and returned")
        c.expect(saved.covers("meetfacts"), true, "and covers this product")
        c.expect(saved.covers("holdfn"), true, "and the other half of the bundle")
        c.expect(
            LicenceStore.licence(verifiedBy: verifier)?.id, saved.id,
            "it comes back on the next read")

        // The embedded key is the one that decides in a shipped build, and it
        // must refuse a licence signed by anything else.
        c.expect(
            (try? LicenceStore.save(fixture)) == nil, true,
            "a licence signed by some other key is refused by the shipped key")

        var tampered = Array(fixture)
        // Flip a character inside the payload, not the armour.
        if let index = tampered.firstIndex(of: "e") { tampered[index] = "f" }
        c.expect(
            (try? LicenceStore.save(String(tampered), verifiedBy: verifier)) == nil, true,
            "one altered character is refused")
        c.expect(
            LicenceStore.licence(verifiedBy: verifier)?.id, saved.id,
            "and the refusal left the stored licence alone")

        try LicenceStore.remove()
        c.expect(LicenceStore.licence(verifiedBy: verifier), nil, "removing it takes it away")

        print("\nTrial")
        let trialFile = dir.appendingPathComponent("trial")
        setenv("MEETFACTS_TRIAL", trialFile.path, 1)
        setenv("MEETFACTS_TRIAL_SERVICE", "com.meetfacts.Meetfacts.selftest", 1)
        defer {
            Trial.erase()
            unsetenv("MEETFACTS_TRIAL")
            unsetenv("MEETFACTS_TRIAL_SERVICE")
        }
        Trial.erase()
        c.expect(Trial.started(), nil, "a Mac that has never run meetfacts has no trial")

        let start = Trial.startIfNeeded()
        c.expect(Trial.started() != nil, true, "opening the app starts it")
        c.expect(
            Trial.startIfNeeded(now: start.addingTimeInterval(86_400)), start,
            "and opening it again does not restart it")

        // The whole point of the keychain half: deleting the app takes the
        // support file with it and must not buy another thirty days.
        try? FileManager.default.removeItem(at: trialFile)
        c.expect(
            Trial.started(), start,
            "deleting the app leaves the keychain record, so a reinstall is not a fresh trial")
        c.expect(Trial.startIfNeeded(), start, "and the file is written back from it")

        c.expect(Trial.daysLeft(from: start, now: start), 30, "day zero has the whole trial")
        c.expect(
            Trial.daysLeft(from: start, now: start.addingTimeInterval(29 * 86_400)), 1,
            "the last day has one left")
        c.expect(
            Trial.daysLeft(from: start, now: start.addingTimeInterval(45 * 86_400)), 0,
            "and it floors at zero rather than counting backwards")

        // Counting day *boundaries* in the local timezone loses a day to the
        // repeated hour when DST ends, so a 29-day-old trial read as "2 days
        // left". The zone is pinned rather than inherited so this fails on a
        // build machine in any timezone on any date — the checks above only
        // straddle a transition by luck, and stop catching it next week.
        let zone = NSTimeZone.default
        NSTimeZone.default = TimeZone(identifier: "Europe/Berlin") ?? zone
        // 2025-10-25T12:00:00Z, the day before Berlin's clocks go back.
        let acrossDST = Date(timeIntervalSince1970: 1_761_393_600)
        c.expect(
            Trial.daysLeft(from: acrossDST, now: acrossDST.addingTimeInterval(29 * 86_400)), 1,
            "a trial spanning a DST change still counts real days")
        c.expect(
            Licence.entitlement(
                licence: nil, product: "meetfacts", trialStarted: acrossDST,
                now: acrossDST.addingTimeInterval(29 * 86_400)),
            .trial(daysLeft: 1), "and the entitlement agrees, not just the counter")
        NSTimeZone.default = zone

        print("\nLicenceStore.entitlement")
        c.expect(
            LicenceStore.entitlement(now: start.addingTimeInterval(86_400), verifiedBy: verifier),
            .trial(daysLeft: 29), "inside the trial, with the days left")
        c.expect(
            LicenceStore.entitlement(
                now: start.addingTimeInterval(40 * 86_400), verifiedBy: verifier), .free,
            "after it, the free tier — not a lockout")
        try LicenceStore.save(fixture, verifiedBy: verifier)
        c.expect(
            LicenceStore.entitlement(
                now: start.addingTimeInterval(40 * 86_400), verifiedBy: verifier), .pro,
            "a licence outranks an expired trial")
        c.expect(
            LicenceStore.entitlement(
                now: saved.updatesUntil.addingTimeInterval(86_400), verifiedBy: verifier), .lapsed,
            "past the update year it lapses, which still allows Pro features")
        c.expect(Entitlement.lapsed.allowsPro, true, "because lapsed is not revoked")

        print("\nAudioDevices.isPlumbing")
        c.expect(
            AudioDevices.isPlumbing(uid: "CADefaultDeviceAggregate-38903-4", name: "CADefaultDeviceAggregate-38903-4"),
            true, "CoreAudio's own wrapper is not a microphone anyone meant to pick")
        c.expect(
            AudioDevices.isPlumbing(uid: "F1B2-...", name: "meetfacts-tap"), true,
            "and neither is the aggregate the system tap runs on")
        c.expect(
            AudioDevices.isPlumbing(uid: "BuiltInMicrophoneDevice", name: "MacBook Pro Microphone"),
            false, "a real microphone is left alone")
        c.expect(
            AudioDevices.isPlumbing(uid: "AppleUSBAudioEngine:Logitech", name: "Logitech StreamCam"),
            false, "so is a USB one")

        print("\nOMLXKey")
        let omlxDir = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("meetfacts-omlx-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: omlxDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: omlxDir) }
        let settings = omlxDir.appendingPathComponent("settings.json")
        setenv("MEETFACTS_OMLX_SETTINGS", settings.path, 1)
        setenv("MEETFACTS_OMLX_SERVICE", "com.meetfacts.Meetfacts.omlx.selftest", 1)
        defer {
            OMLXKey.store(nil)
            unsetenv("MEETFACTS_OMLX_SETTINGS")
            unsetenv("MEETFACTS_OMLX_SERVICE")
        }
        OMLXKey.store(nil)

        c.expect(OMLXKey.current, nil, "no file and no typed key is no key at all")
        c.expect(OMLXKey.source, .none, "and nothing claims to be the source")

        try Data(#"{"auth":{"api_key":"from-settings"}}"#.utf8).write(to: settings)
        c.expect(OMLXKey.current, "from-settings", "oMLX's own settings supply it")
        c.expect(OMLXKey.source, .omlxSettings, "and say so, since that is worth showing")

        OMLXKey.store("typed-by-hand")
        c.expect(
            OMLXKey.current, "typed-by-hand",
            "a key typed into Meetfacts wins — someone running oMLX elsewhere needs a way to say so")
        c.expect(OMLXKey.source, .typed, "and that is reported as the source")
        OMLXKey.store(nil)
        c.expect(OMLXKey.current, "from-settings", "clearing it falls back rather than to nothing")

        // Every one of these is a reason to fall back quietly: the server may
        // not want a key at all, and failing here would break a working setup.
        try Data(#"{"auth":{}}"#.utf8).write(to: settings)
        c.expect(OMLXKey.current, nil, "a settings file with no key is not an error")
        try Data("not json".utf8).write(to: settings)
        c.expect(OMLXKey.current, nil, "and neither is one that does not parse")

        print("\nStudio.Theme")
        c.expect(Studio.Theme.named(nil).id, "amber", "no theme stored is the brand one")
        c.expect(Studio.Theme.named("banana").id, "amber", "and so is a name that no longer exists")
        c.expect(Studio.Theme.named("ocean").id, "ocean", "a stored one is honoured")
        c.expect(
            Set(Studio.Theme.all.map(\.id)).count, Studio.Theme.all.count,
            "every theme has a distinct id, since the id is what is stored")
        // The pair of constraints a colour picker cannot know about: the light
        // ink has to read as text on paper, the dark ink on graphite.
        func luminance(_ hex: UInt32) -> Double {
            let r = Double((hex >> 16) & 0xFF) / 255
            let g = Double((hex >> 8) & 0xFF) / 255
            let b = Double(hex & 0xFF) / 255
            return 0.2126 * r + 0.7152 * g + 0.0722 * b
        }
        c.expect(
            Studio.Theme.all.allSatisfy { luminance($0.inkLight) < 0.4 }, true,
            "every light-mode ink is dark enough to read on a pale surface")
        c.expect(
            Studio.Theme.all.allSatisfy { luminance($0.inkDark) > 0.6 }, true,
            "and every dark-mode ink is light enough to read on graphite")

        print("\nConfig.systemAudioScope")
        // Opinionated by default: music players are never what you meant to
        // record into a meeting.
        if case .excluding(let muted) = Config.systemAudioScope() {
            c.expect(
                muted.contains("com.spotify.client"), true,
                "with nothing configured, Spotify is excluded rather than captured")
        } else {
            c.expect("everything", "excluding", "the default scope should exclude the players")
        }
        c.expect(
            Config.defaultMuted.contains("com.google.Chrome"), false,
            "a browser is never muted by default — every call happens in one")

        print("\nLicenceStore.mayInstall")
        let after = saved.updatesUntil.addingTimeInterval(86_400)
        c.expect(
            LicenceStore.mayInstall(publishedOn: after, securityFix: false, verifiedBy: verifier),
            false, "a feature release past the update year is not offered")
        c.expect(
            LicenceStore.mayInstall(publishedOn: after, securityFix: true, verifiedBy: verifier),
            true, "a security fix always is")
        try LicenceStore.remove()
        c.expect(
            LicenceStore.mayInstall(publishedOn: after, securityFix: false, verifiedBy: verifier),
            true, "and with no licence at all the free tier tracks the newest build")

        print("\nGates")
        // Every Pro feature routes through one predicate. Checking it here is
        // what makes "it is gated" a fact rather than a claim about call sites
        // nobody re-reads. Runs last, because it leaves this Mac unlicensed.
        c.expect(
            LicenceStore.entitlement(now: start.addingTimeInterval(40 * 86_400)), .free,
            "past the trial with no licence, this Mac is free")
        // Through the entitlement, because allowsPro reads the real clock and
        // this Mac is inside its trial right now — which is the correct
        // answer today and the wrong one to assert against.
        c.expect(
            LicenceStore.entitlement(now: start.addingTimeInterval(40 * 86_400)).allowsPro,
            false, "and Pro is refused there")
        c.expect(
            ProFeature.allCases.map(\.rawValue).sorted(),
            ["autoName", "autoSummary", "calendar", "meetingAlerts"],
            "the Pro list names the four things gated, as the app names them")
        c.expect(
            ProFeature.allCases.allSatisfy { !$0.label.isEmpty && !$0.blurb.isEmpty }, true,
            "and each can say what it is, since the licence pane lists them")
    }

    /// Naming a session, and the initials on a speaker's disc.
    ///
    /// The name lives in a file beside the audio, so this writes real files —
    /// in a temp directory, never in the recordings folder.
    private func sessionNaming(_ c: Checks) throws {
        print("\nSessionStore.rename")
        let dir = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("meetfacts-name-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        func session() -> Session { SessionStore.load(dir: dir) }

        c.expect(session().name, nil, "a session with no name.txt has no name")
        c.expect(
            session().title, session().derivedTitle,
            "and it is titled after its meeting or its date")

        try SessionStore.rename(session(), to: "  Board review  ")
        c.expect(session().name, "Board review", "a typed name is stored trimmed")
        c.expect(session().title, "Board review", "and it wins over the derived title")
        c.expect(session().listTitle, "Board review", "in the sidebar too")

        try SessionStore.rename(session(), to: "   ")
        c.expect(session().name, nil, "clearing the name removes the file")
        c.expect(
            session().title, session().derivedTitle,
            "so the session goes back to its derived title rather than a blank one")
        c.expect(
            FileManager.default.fileExists(atPath: SessionStore.nameURL(in: dir).path), false,
            "and nothing empty is left behind on disk")
        // Clearing a name that was never set must not throw on the missing file.
        try SessionStore.rename(session(), to: "")

        print("\nSpeakerAvatar.initials")
        c.expect(SpeakerAvatar.initials(of: "Jane Smith"), "JS", "two words give two letters")
        c.expect(SpeakerAvatar.initials(of: "them 2"), "T2", "a diarized label reads as itself")
        c.expect(SpeakerAvatar.initials(of: "me"), "M", "one word gives one letter")
        c.expect(
            SpeakerAvatar.initials(of: "Ada Byron Lovelace"), "AB",
            "a third word does not make a third letter")
        c.expect(SpeakerAvatar.initials(of: "   "), "?", "and nothing at all still renders")
    }

    /// Renaming and forgetting a remembered voice.
    ///
    /// Pointed at a disposable registry through MEETFACTS_SPEAKERS: these write,
    /// and the live registry holds embeddings that cannot be recaptured
    /// without the original audio.
    private func speakerRegistryEditing(_ c: Checks) throws {
        print("\nSpeakerRegistry.rename / forget")
        // Both paths, read before the override is in place. The real profiles
        // may still be sitting at the legacy path — `init()` migrates them on
        // first use, and the first use on a given Mac could well be a test.
        let live = SpeakerRegistry.url
        let legacy = SpeakerRegistry.legacyURL
        let before = (try? Data(contentsOf: live), try? Data(contentsOf: legacy))

        let path = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("meetfacts-registry-\(UUID().uuidString).json")
        setenv("MEETFACTS_SPEAKERS", path.path, 1)
        defer {
            unsetenv("MEETFACTS_SPEAKERS")
            try? FileManager.default.removeItem(at: path)
        }
        // An empty registry, written before the first read: `init()` migrates
        // ~/.config/meetfacts/speakers.json into whatever path is current, so
        // pointing somewhere disposable is not on its own enough to start
        // from nothing.
        try Data("[]".utf8).write(to: path)

        var registry = SpeakerRegistry()
        try registry.learn(name: "them 2", embedding: [1, 0, 0])
        try registry.learn(name: "Kai", embedding: [0, 1, 0])

        try registry.rename("them 2", to: "Andres")
        c.expect(
            SpeakerRegistry().profiles.map(\.name).sorted(), ["Andres", "Kai"],
            "a renamed voice keeps its place and loses its old name")
        c.expect(
            SpeakerRegistry().bestMatch(for: [1, 0, 0]), "Andres",
            "and is still recognised by the embedding it was learned from")

        // Renaming onto an existing name is a merge, which is the same
        // operation as folding two voices together inside a session.
        try registry.rename("Andres", to: "Kai")
        c.expect(SpeakerRegistry().profiles.count, 1, "renaming onto an existing name merges")
        c.expect(
            SpeakerRegistry().bestMatch(for: [1, 1, 0]), "Kai",
            "and the blend answers to both voices")

        try registry.forget("Kai")
        c.expect(SpeakerRegistry().profiles.isEmpty, true, "forgetting removes the profile")
        try registry.forget("nobody")
        c.expect(SpeakerRegistry().profiles.isEmpty, true, "forgetting an unknown name is a no-op")

        c.expect((try? Data(contentsOf: live)) == before.0, true, "the real registry is untouched")
        c.expect(
            (try? Data(contentsOf: legacy)) == before.1, true,
            "and so is the copy it may not have migrated from yet")
    }

    /// Sorting and search counting. Both are pure, and both are wrong in ways
    /// that look plausible on screen — a miscount reads as a working search.
    private func sessionTools(_ c: Checks) {
        print("\nSessionStore.sorted")
        func session(_ name: String, _ duration: TimeInterval?) -> Session {
            Session(
                dir: URL(fileURLWithPath: "/tmp/\(name)"), started: nil, duration: duration,
                meeting: nil, hasTranscript: true, hasSummary: false, hasSpeakers: false)
        }
        let items = [
            session("2026.09.11-1403", 2640),
            session("2026.09.15-1432", 3660),
            session("2026.09.07-1002", nil),
        ]
        c.expect(
            SessionStore.sorted(items, by: .newest).first?.id, "2026.09.15-1432",
            "newest first is the most recent folder")
        c.expect(
            SessionStore.sorted(items, by: .oldest).first?.id, "2026.09.07-1002",
            "oldest first is the other end")
        c.expect(
            SessionStore.sorted(items, by: .longest).first?.id, "2026.09.15-1432",
            "longest first is the longest recording")
        c.expect(
            SessionStore.sorted(items, by: .longest).last?.id, "2026.09.07-1002",
            "a session with no duration sorts last, not as zero length")

        print("\nSessionStore.occurrences")
        c.expect(SessionStore.occurrences(of: "deal", in: "deal Deal DEAL"), 3, "matching ignores case")
        c.expect(
            SessionStore.occurrences(of: "aa", in: "aaaa"), 2,
            "matches do not overlap, so counting cannot run away")
        c.expect(SessionStore.occurrences(of: "nope", in: "hello"), 0, "no match counts zero")
        c.expect(SessionStore.occurrences(of: "", in: "hello"), 0, "an empty term matches nothing")

        print("\nSessionStore.ranges")
        let text = "Deal, deal and DEAL."
        let found = SessionStore.ranges(of: "deal", in: text)
        c.expect(found.count, 3, "every match is returned, not just counted")
        c.expect(
            found.map { text.distance(from: text.startIndex, to: $0.lowerBound) }, [0, 6, 15],
            "matches come back in reading order, at the right offsets")
        c.expect(
            SessionStore.ranges(of: "x", in: "hello").isEmpty, true,
            "no match yields no ranges rather than an empty range")
    }

    /// Whose permissions a message is about. Getting this wrong is not
    /// cosmetic: it sends someone to toggle the wrong row in a Privacy pane.
    private func responsibleProcess(_ c: Checks) {
        print("\nResponsible.appName(fromExecutablePath:)")
        c.expect(
            Responsible.appName(fromExecutablePath: "/Applications/iTerm.app/Contents/MacOS/iTerm2"),
            "iTerm.app", "a plain app is itself")
        c.expect(
            Responsible.appName(
                fromExecutablePath:
                    "/Applications/Claude.app/Contents/Frameworks/Claude Helper.app/Contents/MacOS/Claude Helper"),
            "Claude.app",
            "a nested helper collapses to the app macOS actually holds responsible")
        c.expect(
            Responsible.appName(fromExecutablePath: "/bin/zsh"), nil,
            "a shell is not an app, and naming it helps nobody")
        c.expect(
            Responsible.appName(fromExecutablePath: "/usr/local/bin/meetfacts"), nil,
            "neither is our own bare binary")
        c.expect(
            Responsible.appName(fromExecutablePath: "/Users/me/My.app.backup/bin/tool"), nil,
            "a directory that merely ends in .app is not a bundle")
    }

    private func near(_ a: Float, _ b: Float) -> Bool { abs(a - b) < 1e-6 }

    private func cosine(_ c: Checks) {
        print("SpeakerRegistry.cosine")
        c.expect(near(SpeakerRegistry.cosine([1, 2, 3], [1, 2, 3]), 1), true, "identical vectors match")
        c.expect(
            near(SpeakerRegistry.cosine([1, 2, 3], [10, 20, 30]), 1), true,
            "similarity is scale-invariant")
        c.expect(
            near(SpeakerRegistry.cosine([1, 0], [0, 1]), 0), true, "orthogonal vectors score zero")
        // Degenerate inputs must land on -1, never NaN — NaN loses every
        // comparison in bestMatch and would silently drop a known speaker.
        c.expect(SpeakerRegistry.cosine([1, 2], [1, 2, 3]), Float(-1), "length mismatch scores -1")
        c.expect(SpeakerRegistry.cosine([], []), Float(-1), "empty vectors score -1")
        c.expect(SpeakerRegistry.cosine([0, 0], [1, 1]), Float(-1), "a zero vector scores -1")
    }

    private func labeler(
        _ turns: [(String, TimeInterval, TimeInterval)],
        embeddings: [String: [Float]] = [:],
        profiles: [SpeakerRegistry.Profile] = []
    ) -> SpeakerLabeler {
        SpeakerLabeler(
            result: SpeakerDiarizer.Result(
                turns: turns.map {
                    SpeakerDiarizer.SpeakerTurn(speakerId: $0.0, start: $0.1, end: $0.2)
                },
                embeddings: embeddings
            ),
            registry: SpeakerRegistry(profiles: profiles)
        )
    }

    private func labelling(_ c: Checks) {
        print("\nSpeakerLabeler")
        c.expect(
            labeler([("s1", 0, 10)]).label(start: 1, end: 2), "them",
            "a single remote voice stays plain \"them\"")

        let two = labeler([("s1", 0, 5), ("s2", 5, 10)])
        c.expect(two.label(start: 1, end: 2), "them 1", "voices are numbered by first appearance")
        c.expect(two.label(start: 6, end: 7), "them 2", "the second voice gets the second number")
        // 4.5–9.5 overlaps s1 by 0.5s and s2 by 4.5s.
        c.expect(
            two.label(start: 4.5, end: 9.5), "them 2",
            "a straddling segment goes to the most-overlapping voice")

        c.expect(
            labeler([("s1", 0, 5), ("s2", 20, 25)]).label(start: 6, end: 6.5), "them 1",
            "a segment in a coverage gap snaps to a turn within 2s")
        c.expect(
            labeler([("s1", 0, 5)]).label(start: 60, end: 61), String?.none,
            "a segment far from every turn is left unlabelled")

        let known = [SpeakerRegistry.Profile(name: "Andres", embedding: [1, 0, 0])]
        c.expect(
            labeler([("s1", 0, 5)], embeddings: ["s1": [1, 0, 0]], profiles: known)
                .label(start: 1, end: 2), "Andres",
            "a registered voice is named, not numbered")
        c.expect(
            labeler([("s1", 0, 5)], embeddings: ["s1": [0, 1, 0]], profiles: known)
                .label(start: 1, end: 2), "them",
            "an unfamiliar voice is not matched to a registered one")

        // Numbering counts unnamed voices only — with Andres identified there
        // is just one anonymous speaker left, so it is "them", not "them 1".
        let mixed = labeler(
            [("s1", 0, 5), ("s2", 5, 10)],
            embeddings: ["s1": [1, 0, 0], "s2": [0, 1, 0]], profiles: known)
        c.expect(mixed.label(start: 1, end: 2), "Andres", "the known voice keeps its name")
        c.expect(
            mixed.label(start: 6, end: 7), "them",
            "the lone remaining stranger is not numbered")
    }

    private func transcode(_ c: Checks) throws {
        print("\nTranscode")
        let dir = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("meetfacts-transcode-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let url = dir.appendingPathComponent("track.caf")
        let format = AVAudioFormat(standardFormatWithSampleRate: 24000, channels: 1)!
        let settings: [String: Any] = [
            AVFormatIDKey: kAudioFormatLinearPCM,
            AVSampleRateKey: 24000.0,
            AVNumberOfChannelsKey: 1,
            AVLinearPCMBitDepthKey: 16,
            AVLinearPCMIsFloatKey: false,
            AVLinearPCMIsBigEndianKey: false,
        ]

        // Scoped so the writer closes before anything reads the file back.
        do {
            let file = try AVAudioFile(
                forWriting: url, settings: settings,
                commonFormat: .pcmFormatFloat32, interleaved: false)
            for block in 0..<100 {
                let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 1024)!
                buffer.frameLength = 1024
                let channel = buffer.floatChannelData![0]
                for n in 0..<1024 {
                    let t = Double(block * 1024 + n) / 24000.0
                    channel[n] = Float(0.25 * sin(2.0 * Double.pi * 440.0 * t))
                }
                try file.write(from: buffer)
            }
        }

        let lpcmSize = try FileManager.default
            .attributesOfItem(atPath: url.path)[.size] as! Int
        let lpcmFrames = try AVAudioFile(forReading: url).length
        c.expect(lpcmFrames, 102_400, "the LPCM track holds every frame written")

        c.expect(Transcode.toAAC(url), true, "compression succeeds")

        let compressed = try AVAudioFile(forReading: url)
        let formatID = compressed.fileFormat.streamDescription.pointee.mFormatID
        c.expect(formatID, kAudioFormatMPEG4AAC, "the track is AAC afterwards")

        // The encoder pads, so exact frame equality is the wrong assertion —
        // what matters is that no audio was dropped.
        let drift = abs(Double(compressed.length - lpcmFrames)) / 24000.0
        c.expect(drift < 0.15, true, "duration survives the round trip (drift \(drift)s)")

        let aacSize = try FileManager.default
            .attributesOfItem(atPath: url.path)[.size] as! Int
        c.expect(aacSize < lpcmSize / 4, true, "compression actually shrinks it")

        // A failed compression must leave the original usable, never a stub.
        let bogus = dir.appendingPathComponent("empty.caf")
        try Data().write(to: bogus)
        c.expect(Transcode.toAAC(bogus), false, "an unreadable track fails cleanly")
        c.expect(
            FileManager.default.fileExists(atPath: bogus.path), true,
            "and leaves the original in place")
    }

    private func summaryParsing(_ c: Checks) {
        print("\nSummaryPrompt.parse")
        let good = """
            {"overview": "We agreed the pipeline changes.",
             "keyPoints": ["lead routing", "automation"],
             "decisions": ["switch to the new pipeline"],
             "actionItems": [{"task": "wire up routing", "owner": "Andres"},
                             {"task": "check the numbers", "owner": null}]}
            """
        let parsed = try? SummaryPrompt.parse(good)
        c.expect(parsed?.decisions.count, 1, "decisions are read")
        c.expect(parsed?.actionItems.count, 2, "action items are read")
        c.expect(parsed?.actionItems.first?.owner, "Andres", "an owner is kept")
        c.expect(
            parsed?.actionItems.last?.owner == nil, true,
            "a null owner stays nil rather than becoming \"null\"")

        // Models wrap JSON in prose and code fences however firmly they are
        // told not to, so the object has to be found rather than assumed.
        let fenced = "Sure! Here is the summary:\n```json\n" + good + "\n```\nHope that helps."
        c.expect(
            (try? SummaryPrompt.parse(fenced))?.decisions.count, 1,
            "JSON is extracted from a fenced, chatty reply")

        // Braces inside strings must not end the object early.
        let braces = #"{"overview": "he said {done} twice", "decisions": ["ship it"]}"#
        c.expect(
            (try? SummaryPrompt.parse(braces))?.overview, "he said {done} twice",
            "braces inside a string do not truncate the object")

        var threw = false
        do { _ = try SummaryPrompt.parse("I could not find anything to summarize.") } catch {
            threw = true
        }
        c.expect(threw, true, "a reply with no JSON is an error, not an empty summary")

        threw = false
        do { _ = try SummaryPrompt.parse(#"{"overview": "", "decisions": []}"#) } catch {
            threw = true
        }
        c.expect(threw, true, "an entirely empty summary is an error too")

        print("\nSummarizer.chunks")
        let lines = (1...50).map { "them: line \($0) of the conversation" }.joined(separator: "\n")
        let chunks = Summarizer.chunks(of: lines, size: 200)
        c.expect(chunks.count > 1, true, "a long transcript is split")
        c.expect(
            chunks.allSatisfy { $0.count <= 260 }, true,
            "no chunk runs far past the budget")
        // Splitting mid-turn would attribute half a sentence to the wrong
        // speaker in the condensed notes.
        c.expect(
            chunks.allSatisfy { !$0.hasPrefix("line") }, true,
            "chunks start on a speaker line, never mid-turn")
        c.expect(
            chunks.joined().replacingOccurrences(of: "\n", with: "").count,
            lines.replacingOccurrences(of: "\n", with: "").count,
            "no content is lost in the split")
    }

    private func meetingDetection(_ c: Checks) {
        print("\nMeetingDetector.signal")
        var meeting = MeetingContext()
        meeting.title = "Weekly sync"
        meeting.platform = "Google Meet"

        c.expect(
            MeetingDetector.signal(audibleBundleIDs: [], calendarMeeting: nil) == nil, true,
            "silence and no calendar is not a meeting")

        c.expect(
            MeetingDetector.signal(audibleBundleIDs: ["us.zoom.xos"], calendarMeeting: nil),
            .meetingApp("us.zoom.xos"),
            "a dedicated meeting app is enough on its own")

        // The signal that catches Meet in a browser with no calendar at all.
        c.expect(
            MeetingDetector.signal(
                audibleBundleIDs: ["com.google.Chrome"], calendarMeeting: nil,
                capturingBundleIDs: ["com.google.Chrome"]),
            .callInProgress("com.google.Chrome"),
            "a browser capturing the microphone is a call, calendar or not")

        // holdfn holds the microphone open for its whole idle window, so its
        // capture must never read as a meeting — this is why the check asks
        // which app is capturing rather than whether the device is busy.
        c.expect(
            MeetingDetector.signal(
                audibleBundleIDs: [], calendarMeeting: nil,
                capturingBundleIDs: ["com.holdfn.HoldFn"]) == nil,
            true, "holdfn capturing the microphone is not a meeting")
        c.expect(
            AudioProcesses.ownBundleIDs.contains("com.holdfn.HoldFn"), true,
            "holdfn is excluded at the source too")
        c.expect(
            AudioProcesses.ownBundleIDs.contains("com.meetfacts.Meetfacts"), true,
            "and so is meetfacts itself")

        // The whole reason browsers are treated separately: Chrome playing
        // audio is far more often a video than a call.
        c.expect(
            MeetingDetector.signal(
                audibleBundleIDs: ["com.google.Chrome"], calendarMeeting: nil) == nil, true,
            "a browser alone is not a meeting")
        c.expect(
            MeetingDetector.signal(
                audibleBundleIDs: ["com.google.Chrome"], calendarMeeting: meeting),
            .browserDuringEvent("com.google.Chrome"),
            "a browser during a call-shaped calendar event is")

        var noLink = MeetingContext()
        noLink.title = "Focus time"
        c.expect(
            MeetingDetector.signal(
                audibleBundleIDs: ["com.google.Chrome"], calendarMeeting: noLink) == nil, true,
            "a calendar event with no call link does not promote a browser")

        c.expect(
            MeetingDetector.signal(audibleBundleIDs: [], calendarMeeting: meeting),
            .calendarOnly, "a call-shaped event alone is a weak signal, not nothing")

        print("\nCalendarLookup.platform")
        c.expect(
            CalendarLookup.platform(inText: "join at https://meet.google.com/abc-defg-hij"),
            "Google Meet", "a Meet link is recognised")
        c.expect(
            CalendarLookup.platform(inText: "https://acme.zoom.us/j/123"), "Zoom",
            "a Zoom link on a vanity domain is recognised")
        c.expect(
            CalendarLookup.platform(inText: "Room 3, second floor") == nil, true,
            "a physical location is not a platform")
    }

    private func audioProcesses(_ c: Checks) {
        print("\nAudioProcesses.rootBundleID")
        // Electron apps play audio from a helper process, never the main one.
        // If this collapsing is wrong, picking "Google Chrome" scopes the tap
        // to nothing and the meeting records silence — the whole feature hangs
        // on it.
        c.expect(
            AudioProcesses.rootBundleID("com.google.Chrome.helper"), "com.google.Chrome",
            "a Chrome helper resolves to Chrome")
        c.expect(
            AudioProcesses.rootBundleID("com.google.Chrome.helper.renderer"), "com.google.Chrome",
            "a nested renderer helper resolves to Chrome too")
        c.expect(
            AudioProcesses.rootBundleID("com.tinyspeck.slackmacgap.helper"),
            "com.tinyspeck.slackmacgap", "a Slack helper resolves to Slack")
        c.expect(
            AudioProcesses.rootBundleID("com.google.Chrome"), "com.google.Chrome",
            "a plain bundle id is unchanged")
        c.expect(
            AudioProcesses.rootBundleID("net.whatsapp.WhatsApp"), "net.whatsapp.WhatsApp",
            "an app with no helper is unchanged")
        // ".helperton" must not be mistaken for a helper suffix boundary we
        // care about — but a case difference must still match.
        c.expect(
            AudioProcesses.rootBundleID("com.example.App.Helper"), "com.example.App",
            "matching is case-insensitive")
    }

    private func systemAudioScope(_ c: Checks) throws {
        print("\nConfig.systemAudioScope")
        // Against a throwaway file, never the real one. This used to overwrite
        // the user's own settings and restore a copy afterwards, which held
        // right up until something crashed in between.
        let sandbox = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("meetfacts-selftest-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: sandbox, withIntermediateDirectories: true)
        setenv("MEETFACTS_CONFIG", sandbox.appendingPathComponent("config.json").path, 1)
        defer {
            unsetenv("MEETFACTS_CONFIG")
            try? FileManager.default.removeItem(at: sandbox)
        }
        func write(_ section: Any?) throws {
            var object: [String: Any] = [:]
            if let section { object["system_audio"] = section }
            try FileManager.default.createDirectory(
                at: Config.path.deletingLastPathComponent(), withIntermediateDirectories: true)
            try JSONSerialization.data(withJSONObject: object).write(to: Config.path)
        }

        try write(nil)
        // Changed deliberately: with nothing configured the scope is no longer
        // everything, it is everything except the music players. A meeting
        // recording with someone's playlist mixed into it is worse than
        // useless.
        c.expect(
            Config.systemAudioScope(), .excluding(Config.defaultMuted),
            "no config excludes the players rather than capturing them")

        try write(["mode": "only", "apps": ["com.google.Chrome"]])
        c.expect(
            Config.systemAudioScope(), .only(["com.google.Chrome"]), "only-mode is parsed")

        try write(["mode": "exclude", "apps": ["com.spotify.client"]])
        c.expect(
            Config.systemAudioScope(), .excluding(["com.spotify.client"]),
            "exclude-mode is parsed")

        // A mode with no apps would scope the tap to nothing and silently
        // record an empty meeting, so it must fall back to everything.
        try write(["mode": "only", "apps": [String]()])
        c.expect(
            Config.systemAudioScope(), .everything, "only-mode with no apps records everything")

        try write(["mode": "nonsense", "apps": ["com.google.Chrome"]])
        c.expect(
            Config.systemAudioScope(), .everything, "an unknown mode records everything")
    }

    private func crashRecovery(_ c: Checks) throws {
        print("\nCrash recovery")
        let dir = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("meetfacts-recover-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let metaPath = dir.appendingPathComponent("meta.json")

        // Nothing recorded: there is no session to rebuild.
        TranscriptionCoordinator.recoverMeta(in: dir)
        c.expect(
            FileManager.default.fileExists(atPath: metaPath.path), false,
            "an empty folder is left alone")

        // A zero-byte track means capture never started — also not a session.
        try Data().write(to: dir.appendingPathComponent("mic.caf"))
        TranscriptionCoordinator.recoverMeta(in: dir)
        c.expect(
            FileManager.default.fileExists(atPath: metaPath.path), false,
            "a zero-byte track is not treated as a recording")

        // Real audio with no meta.json is exactly the interrupted-meeting case.
        try Data(repeating: 7, count: 4096).write(to: dir.appendingPathComponent("mic.caf"))
        TranscriptionCoordinator.recoverMeta(in: dir)
        let meta = try SessionMeta.read(from: dir)
        c.expect(meta.tracks.count, 1, "the surviving track is recovered")
        c.expect(meta.tracks.first?.speaker, "me", "and keeps its speaker role")

        let raw =
            try JSONSerialization.jsonObject(with: Data(contentsOf: metaPath)) as? [String: Any]
        c.expect(raw?["recovered"] as? Bool, true, "the session is marked as recovered")
    }

    /// Renaming and merging, against a session with no speakers.json.
    ///
    /// Deliberately without one: an entry there would send `learn` into
    /// ~/.config/meetfacts/speakers.json and a test would edit the user's real
    /// voice profiles. It did exactly that to me once before this was written.
    private func speakerEditing(_ c: Checks) throws {
        print("\nSpeakerNaming")
        let dir = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("meetfacts-speakers-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let transcript = Transcript(
            engine: "test", model: "test", created_at: "now",
            segments: [
                .init(speaker: "me", start_ms: 0, end_ms: 1000, text: "Ja, bitte."),
                .init(speaker: "them 1", start_ms: 1000, end_ms: 2000, text: "Hallo."),
                .init(speaker: "them 2", start_ms: 2000, end_ms: 3000, text: "Auch hallo."),
                .init(speaker: "them", start_ms: 3000, end_ms: 4000, text: "Unattributed."),
            ])
        try transcript.write(to: dir)

        // The bug: "me" is not in speakers.json, because only the system track
        // is diarized, so naming yourself failed outright.
        let renamed = try SpeakerNaming.rename("me", to: "Constantin", in: dir)
        c.expect(renamed.previous, "me", "\"me\" can be renamed even with no voice profile")
        c.expect(
            renamed.voiceLearned, false,
            "and it does not claim to have learned a voice it never had")
        c.expect(
            try Transcript.read(from: dir).segments.first?.speaker, "Constantin",
            "the transcript carries the new name")

        // Over-splitting is the common diarization failure, and the bare
        // "them" bucket is audio it could not attribute at all.
        try SpeakerNaming.merge("them", into: "them 1", in: dir)
        let after = try Transcript.read(from: dir).segments
        c.expect(
            after.filter { $0.speaker == "them 1" }.count, 2,
            "a merged speaker absorbs the other's lines")
        c.expect(
            after.contains { $0.speaker == "them" }, false,
            "and the folded label is gone")

        var threw = false
        do {
            try SpeakerNaming.merge("them 9", into: "them 1", in: dir)
        } catch {
            threw = true
        }
        c.expect(threw, true, "merging a label that is not there is an error, not a no-op")
    }

    private func sessionMeta(_ c: Checks) throws {
        print("\nSessionMeta")
        let dir = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("meetfacts-selftest-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        func writeMeta(_ files: [String: String]) throws {
            let data = try JSONSerialization.data(withJSONObject: ["files": files])
            try data.write(to: dir.appendingPathComponent("meta.json"))
        }

        try writeMeta(["mic": "mic.caf", "system": "system.caf"])
        let ok = try SessionMeta.read(from: dir)
        c.expect(ok.tracks.count, 2, "a well-formed meta.json yields both tracks")
        c.expect(ok.tracks.first?.speaker, "me", "the mic track is \"me\"")

        // resumePending adopts any folder holding a meta.json, so a track name
        // that escapes the session directory has to be refused, not joined.
        for bad in ["../../../etc/passwd", "sub/dir.caf", "..", ""] {
            try writeMeta(["mic": bad])
            var refused = false
            do { _ = try SessionMeta.read(from: dir) } catch { refused = true }
            c.expect(refused, true, "refuses a track named \"\(bad)\"")
        }
    }

    private func transcriptRendering(_ c: Checks) throws {
        print("\nTranscript")
        let dir = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("meetfacts-selftest-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        try Transcript(
            engine: "parakeet",
            model: "parakeet-tdt-0.6b-v3-coreml",
            created_at: "2026-01-01T00:00:00Z",
            segments: [
                .init(speaker: "me", start_ms: 1_000, end_ms: 2_000, text: "hello"),
                .init(speaker: "Andres", start_ms: 3_725_000, end_ms: 3_726_000, text: "still here"),
            ]
        ).write(to: dir)

        let reread = try Transcript.read(from: dir)
        c.expect(reread.segments.count, 2, "transcript.json round-trips")
        c.expect(reread.segments[0].speaker, "me", "speaker labels survive the round-trip")

        let md = try String(contentsOf: dir.appendingPathComponent("transcript.md"), encoding: .utf8)
        c.expect(md.contains("**[0:01] me:** hello"), true, "markdown renders a sub-minute timestamp")
        // Past an hour the clock has to grow a third field, or 1:02:05 reads as 1:02.
        c.expect(
            md.contains("**[1:02:05] Andres:** still here"), true,
            "markdown renders an hour-plus timestamp")
    }
}
