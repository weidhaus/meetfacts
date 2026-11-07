import AVFoundation
import ArgumentParser
import Foundation
import Security

/// Tiny assertion accumulator: prints one line per check and remembers how
/// many failed, so `run()` can set the exit code.
final class Checks {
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

    /// Run only the sections whose name contains this.
    ///
    /// Some sections below ask CoreAudio about real hardware, and the
    /// keychain one blocks where there is no login keychain. Without a way to
    /// pick, the pure checks after them cannot be run at all in those places.
    @Option(name: .long, help: "Run only sections whose name contains this (debug).")
    var only: String?

    /// Also run the checks that read and write this Mac's real keychain.
    ///
    /// Off by default, and `--only` does not imply it. Where there is no login
    /// keychain — a headless runner, a non-GUI shell, an unsigned `.build`
    /// binary — `SecItemAdd` does not fail, it blocks forever behind a
    /// "Keychain Not Found" modal offering to reset the keychain to defaults.
    /// A plain `selftest` must never be able to put that on somebody's screen,
    /// so the keychain is opt-in and skipped out loud otherwise.
    @Flag(name: .long, help: "Also run the checks that touch the real keychain (debug).")
    var keychain = false

    /// Announce a skipped keychain block, or say it may run.
    private func keychainOptIn(_ what: String) -> Bool {
        if keychain { return true }
        print("\(what) — skipped: needs --keychain, because SecItemAdd blocks forever")
        print("  where there is no login keychain and puts a modal on the screen.")
        return false
    }

    /// Set `name` for one check; the closure returned puts back what the run
    /// was started with. A bare `unsetenv` sent every later section to the
    /// real config, voice registry and recordings folder.
    static func setEnv(_ name: String, _ value: String) -> () -> Void {
        let previous = getenv(name).map { String(cString: $0) }
        setenv(name, value, 1)
        return { if let previous { setenv(name, previous, 1) } else { unsetenv(name) } }
    }

    /// The defaults suites this run made, and the folder they are kept in.
    nonisolated(unsafe) private(set) static var scratchSuites: [String] = []
    static let scratchPreferences = FileManager.default.temporaryDirectory
        .appendingPathComponent("meetfacts-selftest-defaults-\(UUID().uuidString)", isDirectory: true)

    /// A defaults suite of its own for one check, kept in a folder of the
    /// run's own that goes when the run ends, failed or not (`run()`).
    ///
    /// Every run used to leave a domain in `defaults domains`. A suite named
    /// like a domain lives in ~/Library/Preferences, and cfprefsd writes an
    /// emptied domain back there some seconds after `removePersistentDomain`,
    /// whether or not the file was deleted meanwhile. A suite named by a path
    /// lives at that path, so removing the folder removes it for good.
    static func scratchDefaults() -> UserDefaults {
        try? FileManager.default.createDirectory(at: scratchPreferences, withIntermediateDirectories: true)
        let suite = scratchPreferences.appendingPathComponent("meetfacts.selftest.\(UUID().uuidString)").path
        scratchSuites.append(suite)
        return UserDefaults(suiteName: suite)!
    }

    static func removeScratchDefaults() {
        for suite in scratchSuites { UserDefaults.standard.removePersistentDomain(forName: suite) }
        scratchSuites = []
        try? FileManager.default.removeItem(at: scratchPreferences)
    }

    private var sections: [(String, (Checks) throws -> Void)] {
        [
            ("cosine", cosine),
            ("labelling", labelling),
            ("transcode", transcode),
            ("soundCheck", soundCheck),
            ("micRestart", micRestart),
            ("health", health),
            ("uxShell", uxShell),
            ("uxWindow", uxWindow),
            ("summaryParsing", summaryParsing),
            ("meetingDetection", meetingDetection),
            ("audioProcesses", audioProcesses),
            ("systemAudioScope", systemAudioScope),
            ("crashRecovery", crashRecovery),
            ("sessionMeta", sessionMeta),
            ("consent", consent),
            ("speakerEditing", speakerEditing),
            ("transcriptRendering", transcriptRendering),
            ("speakerNaming", speakerNaming),
            ("sessionPresentation", sessionPresentation),
            ("sessionTools", sessionTools),
            ("responsibleProcess", responsibleProcess),
            ("installerOutput", installerOutput),
            ("codeSigning", codeSigning),
            ("releaseGate", releaseGate),
            ("arm64Only", arm64Only),
            ("loginItemPlist", loginItemPlist),
            ("licence", licenceGate),
            ("licenceRemoval", licenceRemoval),
            ("keychainVault", keychainVault),
            ("brandMark", brandMark),
            ("updaterRelaunchOwnership", updaterRelaunchOwnership),
            ("speakerMigration", speakerMigration),
            ("sessionNaming", sessionNaming),
            ("speakerRegistryEditing", speakerRegistryEditing),
            ("actionItems", actionItems),
            ("trial", trial),
            ("omlxAddress", omlxAddress),
            ("omlxTransport", omlxTransport),
            ("omlxRedirects", omlxRedirects),
            ("omlxRedirectsLive", omlxRedirectsLive),
            ("omlxCredentialSource", omlxCredentialSource),
            ("omlxPermissionLifetime", omlxPermissionLifetime),
            ("localModels", LocalModelChecks.store),
            ("localModelGuide", LocalModelChecks.guide),
            ("localModelDownload", LocalModelChecks.download),
            ("modelFetch", ModelFetchChecks.noFetch),
            ("voiceNoteInbox", VoiceNoteChecks.inbox),
            ("voiceNoteOgg", VoiceNoteOggChecks.systemReadsOgg),
            ("voiceNoteOverlay", VoiceNoteOverlayChecks.render),
            ("r6Life", r6Life),
        ]
    }

    func run() throws {
        // No section reads or writes the person's own settings, voices or
        // recordings: the run has a config, a speaker registry and a
        // recordings folder of its own. A section that wants a config of its
        // own still sets one, and puts this back (`setEnv`).
        let own = FileManager.default.temporaryDirectory
            .appendingPathComponent("meetfacts-selftest-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: own, withIntermediateDirectories: true)
        try JSONSerialization.data(withJSONObject: ["recordings_dir": own.appendingPathComponent("Recordings").path])
            .write(to: own.appendingPathComponent("config.json"))
        let restoreConfig = Self.setEnv("MEETFACTS_CONFIG", own.appendingPathComponent("config.json").path)
        let restoreSpeakers = Self.setEnv("MEETFACTS_SPEAKERS", own.appendingPathComponent("speakers.json").path)
        defer {
            restoreConfig()
            restoreSpeakers()
            try? FileManager.default.removeItem(at: own)
            Self.removeScratchDefaults()
        }
        let c = Checks()
        var ran = 0
        for (name, body) in sections {
            if let only, !name.localizedCaseInsensitiveContains(only) { continue }
            try body(c)
            ran += 1
        }

        print()
        if ran == 0 {
            print("✗ no section matched \(only ?? "")")
            throw ExitCode(1)
        }
        if c.failures > 0 {
            print("✗ \(c.failures) check(s) failed")
            throw ExitCode(1)
        }
        print("✓ all checks passed")
    }

    /// The address field takes what people actually type, which is rarely a
    /// URL. Getting this wrong points summaries at nowhere and reports the
    /// server as down — or, as it did until WEI-334, fills the missing scheme
    /// in with `http` and sends the meeting across the network in the clear.
    private func omlxAddress(_ c: Checks) {
        print("\nOMLXEngine.address")
        func text(_ typed: String) -> String { OMLXEngine.address(typed)?.absoluteString ?? "nil" }
        c.expect(text("192.168.1.5:8000"), "https://192.168.1.5:8000",
                 "a bare address somewhere else gains https, not http")
        c.expect(text("mac-studio.local:8000"), "https://mac-studio.local:8000",
                 "a bonjour name is somewhere else too")
        c.expect(text("https://box.example:443"), "https://box.example:443", "an explicit scheme is kept")
        c.expect(text("http://box.example:8000"), "http://box.example:8000",
                 "including a deliberate http — allowed to be set, gated before it is used")
        c.expect(text("  127.0.0.1:8000  "), "http://127.0.0.1:8000",
                 "loopback keeps http, where oMLX serves it and there is no wire")
        c.expect(text("127.1.2.3:8000"), "http://127.1.2.3:8000", "all of 127.0.0.0/8 is this machine")
        c.expect(text("localhost:8000"), "http://localhost:8000", "by name as well")
        c.expect(text("[::1]:8000"), "http://[::1]:8000", "and over IPv6")
        c.expect(text("127.0.0.1.example.com:8000"), "https://127.0.0.1.example.com:8000",
                 "a name that merely starts like loopback is not loopback")
        c.expect(text("0.0.0.0:8000"), "https://0.0.0.0:8000",
                 "every interface is not this machine — it is reachable from the network")
        c.expect(text("localhost.:8000"), "https://localhost.:8000",
                 "a trailing dot is not the loopback name; asking again is the safe way to be wrong")
        c.expect(text("127.0.0.01:8000"), "http://127.0.0.01:8000", "a padded octet still is loopback")

        // The predicate itself, where a bad octet can be put in front of it
        // without having to also be a URL the parser accepts.
        c.expect(OMLXEngine.isLoopback("127.0.0.1"), true, "the address itself")
        c.expect(OMLXEngine.isLoopback("127.+1.0.1"), false,
                 "a signed octet is not a number here, though Int(_:) reads one")
        c.expect(OMLXEngine.isLoopback("127.-1.0.1"), false, "negative likewise")
        c.expect(OMLXEngine.isLoopback("127.0.0.١"), false, "nor is an Arabic-Indic digit an octet")
        c.expect(OMLXEngine.isLoopback("127.0.0.0001"), false, "four digits is not an octet")
        c.expect(OMLXEngine.isLoopback("127.0.0."), false, "nor is a missing one")
        c.expect(OMLXEngine.isLoopback("127.0.0.256"), false, "nor one out of range")
        c.expect(OMLXEngine.isLoopback("0.0.0.0"), false, "and every interface stays outside the exemption")
        c.expect(OMLXEngine.isLoopback("localhost."), false, "as does the trailing-dot name")
        c.expect(OMLXEngine.isLoopback("LOCALHOST"), true, "case is not a different machine")
        c.expect(OMLXEngine.isLoopback("::1"), true, "and IPv6 loopback is this machine")
        c.expect(OMLXEngine.isLoopback("0:0:0:0:0:0:0:1"), false,
                 "written out it is not matched — refusing is the safe way to be wrong")
        c.expect(OMLXEngine.isLoopback(nil), false, "no host at all is not loopback")
        c.expect(text("ftp://box.example:8000"), "nil", "only http and https can reach oMLX")
        c.expect(text("file:///etc/passwd"), "nil", "a local file is not a server")
        c.expect(text(""), "nil", "empty is not an address")
        c.expect(text("   "), "nil", "blank is not an address")
        c.expect(text(":8000"), "nil", "a port with no host is not an address")
    }

    /// Whether anything may be sent at all, which is a separate question from
    /// where. Plain HTTP to another machine discloses the transcript, the
    /// meeting title, the attendees' names and the oMLX API key, so it waits
    /// for a deliberate yes — and the yes is for one address, not forever.
    private func omlxTransport(_ c: Checks) {
        print("\nOMLXEngine transport")

        func mayTransmit(_ typed: String, allowing optIn: String? = nil) -> Bool {
            guard let url = OMLXEngine.address(typed) else { return false }
            return OMLXEngine(host: url, permission: .fixed(optIn), model: "").mayTransmit()
        }

        c.expect(mayTransmit("192.168.1.5:8000"), true, "https to another machine needs no permission")
        c.expect(mayTransmit("127.0.0.1:8000"), true, "nor does loopback over http")
        c.expect(mayTransmit("localhost:8000"), true, "by name")
        c.expect(mayTransmit("[::1]:8000"), true, "or over IPv6")
        c.expect(mayTransmit("http://box.example:8000"), false,
                 "plain http elsewhere sends nothing until it is allowed")
        c.expect(mayTransmit("http://box.example:8000", allowing: "http://box.example:8000"), true,
                 "and sends once it is")
        c.expect(mayTransmit("http://box.example:8000", allowing: "http://other.example:8000"), false,
                 "a yes for one server is not a yes for another")
        c.expect(mayTransmit("http://box.example:9000", allowing: "http://box.example:8000"), false,
                 "nor for another port on the same one")

        // The gate is in the request paths, not only in the predicate: both
        // the model list and the summary itself must refuse before any socket
        // is opened, which is why these cases need no network to run.
        func reaching(_ typed: String, allowing optIn: String? = nil) -> String {
            guard let url = OMLXEngine.address(typed) else { return "not an address" }
            let engine = OMLXEngine(host: url, permission: .fixed(optIn), model: "")
            do {
                _ = try runBlocking { try await engine.condense("a sentence from the meeting") }
                return "sent"
            } catch OMLXEngine.Trouble.insecureTransport {
                return "refused"
            } catch {
                return "sent"
            }
        }

        func listing(_ typed: String, allowing optIn: String? = nil) -> String {
            guard let url = OMLXEngine.address(typed) else { return "not an address" }
            let engine = OMLXEngine(host: url, permission: .fixed(optIn), model: "")
            do {
                _ = try runBlocking { try await engine.models() }
                return "asked"
            } catch OMLXEngine.Trouble.insecureTransport {
                return "refused"
            } catch {
                return "asked"
            }
        }

        c.expect(reaching("http://box.example:8000"), "refused",
                 "no transcript crosses the network in the clear")
        c.expect(listing("http://box.example:8000"), "refused",
                 "and the Authorization header is not offered to it either")
    }

    /// A redirect is a second address, chosen by the server rather than by the
    /// user. `URLSession.shared` follows one by itself, which would have taken
    /// the transcript past every check in `omlxTransport` above — so neither
    /// path may use it, and every 3xx is an error rather than a hop.
    private func omlxRedirects(_ c: Checks) {
        print("\nOMLXEngine redirects")

        c.expect(OMLXEngine.redirectsRefused, true,
                 "the session both paths use has the refusal attached, not Foundation's default")
        c.expect(OMLXEngine.session !== URLSession.shared, true,
                 "and it is not the shared session, which follows redirects on its own")

        func followed(_ target: String) -> Bool {
            guard let url = URL(string: target) else { return false }
            return OMLXEngine.redirect(to: URLRequest(url: url)) != nil
        }

        c.expect(followed("https://elsewhere.example:8000/v1/chat/completions"), false,
                 "a body-preserving redirect to another origin is refused")
        c.expect(followed("http://box.example:8000/v1/chat/completions"), false,
                 "including one to a machine on the network, which a loopback setting would reach")
        c.expect(followed("http://127.0.0.1:8000/v1/chat/completions"), false,
                 "and one down from https to plain http")
        c.expect(followed("https://127.0.0.1:8000/v1/models"), false,
                 "and so is same-origin, because oMLX has no use for one")

        // What the refusal then reports. A 3xx left as "oMLX is not running"
        // sends someone to reinstall a server that answered.
        c.expect(OMLXEngine.Answer.of(307, location: "https://elsewhere.example/v1"),
                 .redirected(to: "https://elsewhere.example/v1"),
                 "a 307 is the address being wrong, named as that")
        c.expect(OMLXEngine.Answer.of(302), .redirected(to: nil), "with or without a Location")
        c.expect(OMLXEngine.Answer.of(200), .ok, "200 is still the answer")
        c.expect(OMLXEngine.Answer.of(401), .needsKey, "401 is still the key")
        c.expect(OMLXEngine.Answer.of(403), .needsKey, "so is 403")
        c.expect(OMLXEngine.Answer.of(404), .other(404), "and a missing path is still the caller's call")
    }

    /// The same refusal, through Foundation rather than asserted about it.
    ///
    /// `omlxRedirects` above checks the decision and the wiring, which is as
    /// far as reading the code gets you: whether `URLSession` actually asks a
    /// task delegate before following a `3xx` on a `.default` session is
    /// Foundation's behaviour, not ours. So this stands up two throwaway
    /// servers on loopback, points the engine at one, has it answer with a
    /// redirect to the other, and looks at who received what. The destination
    /// is the whole assertion: a redirect that was followed would be a
    /// request there — the transcript, the meeting title, the attendees'
    /// names — to an address `mayTransmit()` never saw.
    ///
    /// Synthetic content only, loopback only, ports the kernel picks, and a
    /// `.fixed` credential: the engine here is built with a bearer this check
    /// made up, so nothing in it calls `OMLXKey.typed()` or
    /// `OMLXKey.fromSettings()`, and `OMLXKey.lookups` is asserted not to have
    /// moved. A check that sends a real request to a throwaway listener has no
    /// business carrying somebody's actual key to it — and asserting the
    /// header is only worth anything when the value is one this check chose.
    /// Those two entry points are the whole of what the counter covers: it is
    /// evidence about Meetfacts' own oMLX key source, not about Foundation's
    /// ambient credentials, which never pass through it.
    ///
    /// The last check drives the identical redirect through
    /// `URLSession.shared` — the transport this code used to use — and
    /// requires it to be followed, so the section proves it can still fail:
    /// if the engine ever goes back to the shared session, the "received
    /// nothing" checks break rather than quietly passing.
    ///
    /// What "received nothing" means, exactly: `taken()` records complete
    /// HTTP messages. A connection opened and dropped before its headers
    /// finish, or TLS bytes arriving at this plain-HTTP listener, leave no
    /// record — so these checks establish that no HTTP request was received
    /// there, not that no TCP connection was ever made. Where that
    /// distinction bites is noted at the case it affects.
    ///
    /// One gap, deliberately not papered over: every case here is HTTP, so a
    /// redirect *down* from a TLS endpoint to plain `http` is not exercised
    /// live. That would need a certificate the test harness trusts; doing it
    /// without weakening the trust the app relies on is possible but is more
    /// machinery than this buys. What covers it instead is that
    /// `redirect(to:)` has no scheme branch at all — it returns nil for
    /// everything — plus the scheme-changing case below.
    private func omlxRedirectsLive(_ c: Checks) {
        print("\nOMLXEngine redirects, through Foundation")
        guard let destination = LoopbackHTTP.start(), let origin = LoopbackHTTP.start() else {
            c.expect(false, true, "two loopback listeners could be opened")
            return
        }
        defer {
            origin.stop()
            destination.stop()
        }

        let marker = "WEI-334 synthetic transcript — not a real meeting"
        // Made up here, and the only key this section can possibly send.
        let bearer = "WEI-334-synthetic-bearer-not-a-real-key"
        let lookupsBefore = OMLXKey.lookups
        let engine = OMLXEngine(
            host: URL(string: origin.base)!, permission: .liveConfig,
            credential: .fixed(bearer), model: "a-model")
        let elsewhereChat = "\(destination.base)/v1/chat/completions"
        let elsewhereModels = "\(destination.base)/v1/models/status"

        func outcome(_ work: @escaping @Sendable () async throws -> Void) -> String {
            do {
                try runBlocking { try await work() }
                return "answered"
            } catch OMLXEngine.Trouble.redirected(let named) {
                return "refused: \(named ?? "no Location")"
            } catch {
                return "\(error)"
            }
        }

        // Both production request paths, as the app reaches them: condense()
        // is the transcript, models() is the one that carries the key.
        func condensing() -> String {
            outcome { _ = try await engine.condense(marker) }
        }
        func listing() -> String {
            outcome { _ = try await engine.models() }
        }

        /// One case: the configured address answers `status`, and the address
        /// it names must receive nothing.
        func refused(
            _ status: Int, to location: String?, by request: () -> String, _ label: String
        ) {
            // A 301 is cacheable, and Foundation will answer the next
            // identical GET out of its own cache without going to the server
            // at all — harmless (nothing is sent either way) but it would
            // make "asked once" below a lie. Cleared so each case is a real
            // round trip; the case after these deliberately does not.
            URLCache.shared.removeAllCachedResponses()
            OMLXEngine.session.configuration.urlCache?.removeAllCachedResponses()
            origin.plan(LoopbackHTTP.Reply(status: status, location: location))
            let answer = request()
            let asked = origin.taken()
            let leaked = destination.taken()
            c.expect(answer, "refused: \(location ?? "no Location")", label)
            c.expect(asked.count, 1, "  \(status): the configured address was asked once")
            // The request that was refused a second hop really was carrying
            // the key, so "no Authorization reached the other server" below is
            // about a header that existed rather than one never set.
            c.expect(asked.first?.headers["authorization"] ?? "none", "Bearer \(bearer)",
                     "  \(status): and it carried the key, as the app's would")
            c.expect(leaked.count, 0,
                     "  \(status): while the address it named received no request")
            c.expect(leaked.contains { $0.body.contains(marker) }, false,
                     "  \(status): no transcript reached it")
            c.expect(leaked.contains { $0.headers["authorization"] != nil }, false,
                     "  \(status): nor any Authorization header")
        }

        refused(307, to: elsewhereChat, by: condensing,
                "a 307 on the summary POST is refused — the body-preserving one")
        refused(308, to: elsewhereChat, by: condensing, "and a 308")
        refused(302, to: elsewhereChat, by: condensing, "and a 302, which would become a GET")
        refused(303, to: elsewhereChat, by: condensing, "and a 303")
        refused(301, to: elsewhereModels, by: listing, "a 301 on the model list is refused too")

        // The same model-list request again, with the cache left alone. The
        // 301 above is still in it, so this one may never reach oMLX — and
        // whether it does is Foundation's business, not this check's, so the
        // count is printed rather than asserted. What is asserted is that
        // either way it is refused, and either way the address the server
        // named receives nothing: a redirect that comes back out of a cache
        // is not followed by whoever remembered it.
        //
        // For this one request, answering from the cache sends less than
        // asking again would. That is not a general claim about caching: a
        // remembered 3xx can outlive the configuration that produced it and
        // go on reporting a wrong address after the server has been fixed,
        // which is a freshness problem rather than a disclosure one, and is
        // why production is left on Foundation's default policy here.
        origin.plan(LoopbackHTTP.Reply(status: 302, location: elsewhereModels))
        let again = listing()
        let asked = origin.taken().count
        c.expect(again, "refused: \(elsewhereModels)",
                 "a repeat is refused whether it comes from the server or from the cache")
        c.expect(destination.taken().count, 0, "and still reaches nothing")
        print("    (the server was asked \(asked)× for that one — 0 means Foundation had it cached)")

        // Scheme-changing, and the one case where "received nothing" is the
        // weaker reading: the destination speaks plain HTTP, so TLS bytes sent
        // to it would not parse into a request to record. What this
        // establishes is that the outcome is the refusal — classified as a
        // redirect, by the same path as every other — and not that no
        // connection was attempted.
        refused(307, to: "https://127.0.0.1:\(destination.port)/v1/chat/completions", by: condensing,
                "a redirect that changes scheme is the same refusal, not a different path")
        refused(307, to: "\(origin.base)/v2/chat/completions", by: condensing,
                "same-origin is refused as well, because oMLX has no use for one")
        refused(302, to: nil, by: condensing, "a 3xx with no Location is still the wrong address")

        // The harness can let a request through, so "refused" above is a
        // decision rather than everything failing: this is the same engine,
        // the same session, and a 200.
        origin.plan(LoopbackHTTP.Reply(
            status: 200, body: #"{"choices":[{"message":{"content":"notes"}}]}"#))
        c.expect(condensing(), "answered", "a 200 from the configured address still answers")
        let delivered = origin.taken()
        c.expect(delivered.count, 1, "having actually been sent")
        c.expect(delivered.first?.method, "POST", "as a POST")
        c.expect(delivered.first?.body.contains(marker), true, "carrying the transcript")
        c.expect(delivered.first?.headers["authorization"] ?? "none", "Bearer \(bearer)",
                 "and the key this check made up, not one belonging to whoever ran it")

        // The other request path, allowed through: the model list is a GET,
        // and it is the one that offers the key without a body to go with it.
        URLCache.shared.removeAllCachedResponses()
        OMLXEngine.session.configuration.urlCache?.removeAllCachedResponses()
        origin.plan(LoopbackHTTP.Reply(
            status: 200, body: #"{"models":[{"id":"a-model","model_type":"llm"}]}"#))
        c.expect(listing(), "answered", "and the model list is answered too")
        let listed = origin.taken()
        c.expect(listed.count, 1, "having been sent")
        c.expect(listed.first?.method, "GET", "as a GET")
        c.expect(listed.first?.headers["authorization"] ?? "none", "Bearer \(bearer)",
                 "with the same made-up key")
        c.expect(destination.taken().count, 0, "and neither of those reached the other server")

        // Sensitivity. The identical 307, driven through URLSession.shared —
        // what both paths used before WEI-334. Foundation follows it on its
        // own, so the destination gets the request and answers it, and the
        // status that comes back is the *destination's*. This is the
        // regression demonstrated rather than argued from source, and it is
        // what makes the checks above capable of failing.
        origin.plan(LoopbackHTTP.Reply(status: 307, location: elsewhereChat))
        let originChat = "\(origin.base)/v1/chat/completions"
        let status = (try? runBlocking { () async throws -> Int in
            var probe = URLRequest(url: URL(string: originChat)!)
            probe.httpMethod = "POST"
            probe.timeoutInterval = 10
            probe.httpBody = Data(marker.utf8)
            let (_, response) = try await URLSession.shared.data(for: probe)
            return (response as? HTTPURLResponse)?.statusCode ?? 0
        }) ?? 0
        _ = origin.taken()
        let followed = destination.taken()
        c.expect(status, 200, "the shared session follows the redirect through to the other server")
        c.expect(followed.count, 1, "which receives the request the engine refuses to send")
        c.expect(followed.first?.body, marker, "with the body it was carrying")

        // Everything above sent real requests, and none of it called the app's
        // key source to find something to send with them — no `typed()`
        // keychain query, no `fromSettings()` read, not even one that found
        // nothing. Those two calls are what this establishes; `URLSession`'s
        // own credential storage is outside it.
        c.expect(OMLXKey.lookups, lookupsBefore,
                 "and the whole section called neither OMLXKey.typed() nor fromSettings()")
    }

    /// Where the oMLX key comes from, and what that means for the checks that
    /// send a real request.
    ///
    /// The app reads the keychain and then oMLX's settings file. A check that
    /// stands up a throwaway listener and points the engine at it must not do
    /// that: it would pick up the key of whoever ran `selftest` and offer it
    /// to a synthetic fixture, which no check here needs and which is a real
    /// secret in a place it has no reason to be. So the credential is a source
    /// the engine is given, `.live` by default and `.fixed` only when asked
    /// for by name — and this section establishes both halves: that the app
    /// still gets the live source, and that a fixed one calls neither
    /// `OMLXKey.typed()` nor `OMLXKey.fromSettings()`. That pair of calls is
    /// the claim, precisely: this is regression evidence that the app's own
    /// oMLX key source was not consulted, not an audit of the OS credential
    /// stores, and `URLSession`'s ambient credentials would not show up in it.
    private func omlxCredentialSource(_ c: Checks) throws {
        print("\nOMLXEngine credential source")

        // The app's engines, built the way the app builds them.
        c.expect(OMLXEngine(model: "").credential, .live,
                 "the app's engine reads the real key, as it always did")
        c.expect(OMLXEngine(host: OMLXEngine.defaultHost, permission: .liveConfig, model: "")
                     .credential, .live,
                 "and so does one built with an address but no credential named")

        let dir = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("meetfacts-omlx-key-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let settings = dir.appendingPathComponent("settings.json")
        try Data(#"{"auth":{"api_key":"from-a-synthetic-settings-file"}}"#.utf8).write(to: settings)
        // Both overrides point the live source at this directory and at a
        // service name of this check's own, so nothing below can read — or
        // write — what the person running it actually has. oMLX's real
        // settings file is never written to in any case.
        let restoreSettings = Self.setEnv("MEETFACTS_OMLX_SETTINGS", settings.path)
        let restoreService = Self.setEnv("MEETFACTS_OMLX_SERVICE", "com.meetfacts.Meetfacts.omlx.selftest")
        defer {
            restoreSettings()
            restoreService()
        }

        // `OMLXKey.lookups` is what "reached for nothing" is asserted with
        // below, so first: it moves when a real lookup happens. Without this
        // the isolation checks would pass against a counter that never counts.
        let settingsRead = OMLXKey.lookups
        c.expect(OMLXKey.fromSettings(), "from-a-synthetic-settings-file",
                 "the live source reads oMLX's settings file")
        c.expect(OMLXKey.lookups, settingsRead + 1, "and that read is counted")

        // That key is this Mac's oMLX server's, so only a loopback host gets it.
        for host in ["http://127.0.0.1:8000", "http://localhost:8000", "http://[::1]:8000"] {
            c.expect(OMLXKey.settingsKey(for: URL(string: host)!), "from-a-synthetic-settings-file",
                     "\(host) is offered the settings-file key")
        }
        for host in ["https://mac-studio.local:8000", "http://192.168.1.5:8000", "https://box.example"] {
            c.expect(OMLXKey.settingsKey(for: URL(string: host)!), nil,
                     "\(host) is not offered the settings-file key")
        }

        guard let server = LoopbackHTTP.start() else {
            c.expect(false, true, "a loopback listener could be opened")
            return
        }
        defer { server.stop() }

        /// Drive one real request with this credential source and report the
        /// `Authorization` header the server actually received, plus how many
        /// times a real key was looked for while it was in flight.
        func offered(_ credential: OMLXEngine.Credential, method: String = "POST")
            -> (header: String?, lookups: Int)
        {
            URLCache.shared.removeAllCachedResponses()
            OMLXEngine.session.configuration.urlCache?.removeAllCachedResponses()
            let engine = OMLXEngine(
                host: URL(string: server.base)!, permission: .liveConfig,
                credential: credential, model: "a-model")
            server.plan(LoopbackHTTP.Reply(
                status: 200,
                body: method == "GET"
                    ? #"{"models":[{"id":"a-model","model_type":"llm"}]}"#
                    : #"{"choices":[{"message":{"content":"notes"}}]}"#))
            let before = OMLXKey.lookups
            _ = try? runBlocking { () async throws -> Void in
                if method == "GET" {
                    _ = try await engine.models()
                } else {
                    _ = try await engine.condense("a sentence from the meeting")
                }
            }
            let asked = server.taken()
            c.expect(asked.first?.method ?? "nothing", method, "  a \(method) was received")
            return (asked.first?.headers["authorization"], OMLXKey.lookups - before)
        }

        let post = offered(.fixed("a-key-this-check-made-up"))
        c.expect(post.header ?? "none", "Bearer a-key-this-check-made-up",
                 "a fixed key is the one that goes out on the summary POST")
        c.expect(post.lookups, 0,
                 "and sending it called neither OMLXKey.typed() nor fromSettings()")

        let get = offered(.fixed("a-key-this-check-made-up"), method: "GET")
        c.expect(get.header ?? "none", "Bearer a-key-this-check-made-up",
                 "the model-list GET offers the same fixed key")
        c.expect(get.lookups, 0, "having called neither of those either")

        // The settings file next to this check has a key in it. A fixed source
        // must not be reading that one — it is standing in for the real
        // user's, and the point is that it is never consulted.
        c.expect(post.header?.contains("from-a-synthetic-settings-file"), false,
                 "and what went out was not what the live source would have found")

        let none = offered(.fixed(nil))
        c.expect(none.header, nil, "a fixed source with no key sends no Authorization at all")
        c.expect(none.lookups, 0, "rather than falling back to the real one")

        let empty = offered(.fixed(""))
        c.expect(empty.header, nil, "and an empty string is no key, not a blank bearer")
        c.expect(empty.lookups, 0, "with nothing looked up to replace it")

        // The live source, end to end. Behind the keychain flag because
        // `.live` queries the keychain before it reads the file, and that call
        // is the one that puts a modal on the screen where there is no login
        // keychain — the same reason the `OMLXKey` section is gated. So this
        // case does *not* run in CI, and neither does that section: what CI
        // establishes is the isolation direction and the settings parsing,
        // while the live wiring above is established by the two `.credential`
        // checks and by reading `bearer()`. Nothing here stores or deletes a
        // keychain item.
        if keychainOptIn("  the live source over the wire") {
            let live = offered(.live)
            c.expect(live.header ?? "none", "Bearer from-a-synthetic-settings-file",
                     "the live source sends what it finds")
            c.expect(live.lookups >= 1, true, "having actually gone and looked")
        }
    }

    /// The plain-HTTP yes is read per request, not held. Summarizing an hour
    /// of transcript is a dozen requests over several minutes, and **Stop
    /// Sending Over Plain HTTP** has to stop the next one — not the next
    /// summary.
    private func omlxPermissionLifetime(_ c: Checks) throws {
        print("\nOMLXEngine permission lifetime")
        let dir = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("meetfacts-omlx-config-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let restoreConfig = Self.setEnv("MEETFACTS_CONFIG", dir.appendingPathComponent("config.json").path)
        defer { restoreConfig() }

        try Config.set("omlx_host", to: "http://box.example:8000")
        try Config.set("omlx_insecure_ok", to: "http://box.example:8000")

        // Built the way the app builds it: both halves from the config file.
        let engine = OMLXEngine(model: "")
        c.expect(engine.host.absoluteString, "http://box.example:8000", "the engine is at the allowed address")
        c.expect(engine.mayTransmit(), true, "which it may use, because the file still names it")

        func refusal(_ work: @escaping @Sendable (OMLXEngine) async throws -> Void) -> String {
            do {
                try runBlocking { try await work(engine) }
                return "sent"
            } catch OMLXEngine.Trouble.insecureTransport {
                return "refused"
            } catch {
                return "sent"
            }
        }

        // The user presses Stop Sending Over Plain HTTP between two chunks.
        // The engine Summarizer is holding is this one.
        try Config.remove("omlx_insecure_ok")
        c.expect(engine.mayTransmit(), false, "withdrawing the permission stops the held engine")
        c.expect(refusal { _ = try await $0.condense("a sentence from the meeting") }, "refused",
                 "so the next chunk of a part-written summary is not sent")
        c.expect(refusal { _ = try await $0.models() }, "refused",
                 "nor is the Authorization header offered to it again")

        // Given back, and then given for somewhere else: the held engine is
        // only allowed while the file still names its own address.
        try Config.set("omlx_insecure_ok", to: "http://box.example:8000")
        c.expect(engine.mayTransmit(), true, "restored, it may send again")
        try Config.set("omlx_insecure_ok", to: "http://other.example:8000")
        c.expect(engine.mayTransmit(), false, "a permission moved to another server is not this one's")

        // The address itself moving on is the same question. An engine built
        // for the old one must not keep sending there.
        try Config.set("omlx_insecure_ok", to: "http://box.example:8000")
        try Config.set("omlx_host", to: "http://other.example:8000")
        c.expect(engine.mayTransmit(), false, "nor may it send after the address changed under it")

        // A malformed file is a refusal, not a fallback to the last good answer.
        try Data("{ not json".utf8).write(to: Config.path)
        c.expect(engine.mayTransmit(), false, "an unreadable config sends nothing")

        c.expect(OMLXEngine(host: OMLXEngine.defaultHost, permission: .liveConfig, model: "").mayTransmit(),
                 true, "none of which stops oMLX on this Mac, where there is no wire")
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
        print("\nUpdater.shouldHandOff")
        // Sparkle 2 cancels the whole installation when this delegate method
        // returns false, so "Install and Relaunch" did nothing while launchd ran
        // the app. Sparkle relaunches; the relaunched copy hands over instead.
        c.expect(
            Updater.instancesRespond(to: NSSelectorFromString("updaterShouldRelaunchApplication:")), false,
            "Updater never implements updaterShouldRelaunchApplication")
        // Sparkle quits the app with a quit Apple event, which AppKit refuses
        // while a sheet is up; updaterWillRelaunchApplication takes them down.
        c.expect(
            Updater.instancesRespond(to: NSSelectorFromString("updaterWillRelaunchApplication:")), true,
            "Updater ends open sheets before Sparkle quits the app")

        // Whether a copy hands over to launchd decides who supervises it after
        // an update. Getting it wrong is silent: two copies, or none.
        let exe = "/Applications/meetfacts.app/Contents/MacOS/meetfacts"
        let running = """
            gui/501/com.meetfacts.Meetfacts = {
            \tactive count = 1
            \tpath = /Users/x/Library/LaunchAgents/com.meetfacts.Meetfacts.plist
            \tstate = running
            \tprogram = \(exe)
            \tpid = 4242
            \tpid-local endpoints = {
            \t\t"com.apple.tsm.portname" = {
            \t\t\tstate = active
            \t\t}
            \t}
            }
            """
        let stopped = running.replacingOccurrences(of: "\tpid = 4242\n", with: "")
            .replacingOccurrences(of: "state = running", with: "state = not running")
        c.expect(Updater.value(of: "program", in: running), exe, "reads the agent's program")
        c.expect(Updater.value(of: "pid", in: running), "4242", "and its pid, not pid-local endpoints")
        c.expect(Updater.shouldHandOff(agent: running, pid: 4242, executable: exe), false,
                 "launchd's own copy stays")
        c.expect(Updater.shouldHandOff(agent: stopped, pid: 99, executable: exe), true,
                 "agent loaded but not running — Sparkle's relaunch or a Finder open hands over")
        c.expect(Updater.shouldHandOff(agent: stopped, pid: 99, executable: "/x/.build/release/meetfacts"), false,
                 "a build from a checkout keeps running")
        c.expect(Updater.shouldHandOff(agent: nil, pid: 99, executable: exe), false,
                 "no agent loaded — a drag install keeps running")
        c.expect(Updater.shouldHandOff(agent: stopped, pid: 99, executable: nil), false,
                 "no executable path")
    }

    private func brandMark(_ c: Checks) {
        print("\nBrandMark")
        // The glyph is drawn, not loaded, so nothing fails loudly if a change
        // to the geometry pushes it out of its 18 pt box or closes the M's
        // cuts onto the dot — the mark simply stops being the mark.
        for state in BrandMark.State.allCases {
            let mark = BrandMark.glyph(state)
            let box = mark.lines.union(mark.dotPath).boundingBoxOfPath
            c.expect(CGRect(x: 0, y: 0, width: 18, height: 18).contains(box), true, "\(state) glyph inside 18 pt")
            let image = MenuBarController.glyph(state)
            c.expect(image.isTemplate && image.size == NSSize(width: 18, height: 18), true,
                     "\(state) glyph is an 18 pt template, so the menu bar tints it light and dark")
        }
        c.expect(BrandMark.master.slit >= 5.5, true, "the master's cuts stay open")
        for (name, mark) in [("master", BrandMark.master), ("16 px", BrandMark.small)]
            + BrandMark.State.allCases.map({ ("\($0) glyph", BrandMark.glyph($0)) }) {
            c.expect(mark.lines.intersection(mark.dotPath).isEmpty, true, "\(name): the cuts never touch the dot")
        }
        // Recording has to read without its red: heavier, and the M opens wider.
        let idle = BrandMark.glyph(.idle), recording = BrandMark.glyph(.recording)
        c.expect(recording.stem > idle.stem && recording.slit > idle.slit, true, "recording is heavier and opens wider than idle")
        c.expect(BrandMark.State(recording: false, transcribing: false), .idle, "nothing running: idle")
        c.expect(BrandMark.State(recording: false, transcribing: true), .transcribing, "transcribing")
        c.expect(BrandMark.State(recording: true, transcribing: false), .recording, "recording")
        c.expect(BrandMark.State(recording: true, transcribing: true), .recording, "recording wins over transcribing")
        c.expect(Set(BrandMark.State.allCases.map { MenuBarController.glyph($0).accessibilityDescription }).count,
                 BrandMark.State.allCases.count, "each glyph tells VoiceOver its state")

        // The bundle's Info.plist names what was written: the .icns always, and
        // Assets.car exactly when actool made one (from this checkout, with Xcode).
        let fm = FileManager.default
        let resources = fm.temporaryDirectory.appendingPathComponent("meetfacts-selftest-\(UUID().uuidString)")
        try? fm.createDirectory(at: resources, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: resources) }
        let keys = AppIcon.bundle(into: resources, binary: Bundle.main.executablePath ?? CommandLine.arguments[0],
                                  minimumSystem: Bundle.main.infoDictionary?["LSMinimumSystemVersion"] as? String ?? "26.0")
        c.expect(keys["CFBundleIconFile"], "meetfacts.icns", "the bundle names its .icns")
        c.expect(fm.fileExists(atPath: resources.appendingPathComponent("meetfacts.icns").path), true, "and carries it")
        c.expect(keys["CFBundleIconName"] == "Meetfacts",
                 fm.fileExists(atPath: resources.appendingPathComponent("Assets.car").path),
                 "it names the layered icon exactly when it carries Assets.car (\(keys["CFBundleIconName"] == nil ? "not here" : "here"))")
    }

    // MARK: - The licence gate

    /// A transport that answers from a script and remembers what it was
    /// asked, so every branch of the gate is reachable with no network, no
    /// Polar account and no real key. Keyed by the endpoint's last path
    /// component — "activate" or "validate".
    private struct Stub: PolarTransport {
        var answers: [String: PolarResponse]
        var recorder: Recorder? = nil

        func post(_ url: URL, body: Data) async -> PolarResponse {
            let name = url.lastPathComponent
            recorder?.store(name, body)
            return answers[name] ?? .unreachable("no stub for \(name)")
        }
    }

    /// A stub that lets something else happen mid-request, which is the only
    /// way to reach the window `refreshIfDue` spends on the network.
    private struct RacingStub: PolarTransport {
        var answers: [String: PolarResponse]
        let duringCall: @Sendable () -> Void

        func post(_ url: URL, body: Data) async -> PolarResponse {
            duringCall()
            return answers[url.lastPathComponent] ?? .unreachable("no stub")
        }
    }

    /// What actually went on the wire. The point of this is requirement 9:
    /// the key, the organisation, the activation, the app and a device label,
    /// and demonstrably nothing else.
    private final class Recorder: @unchecked Sendable {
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
            guard let data = bodies[name],
                let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
            else { return [] }
            return object.keys.sorted()
        }

        func meta(_ name: String) -> [String] {
            lock.lock()
            defer { lock.unlock() }
            guard let data = bodies[name],
                let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                let meta = object["meta"] as? [String: Any]
            else { return [] }
            return meta.keys.sorted()
        }
    }

    /// The vault, without the keychain.
    ///
    /// `SecItemAdd` blocks forever wherever there is no login keychain — a
    /// CI runner, a sandboxed shell, an unsigned `.build/debug` invocation —
    /// so the gate is checked against this, and the keychain round trip is
    /// checked once, separately, where it can be skipped.
    private final class MemoryVault: LicenceVault, @unchecked Sendable {
        private let lock = NSLock()
        private var stored: Data?

        func read() -> LicenceRecord? {
            lock.lock()
            defer { lock.unlock() }
            return stored.flatMap(LicenceEnvelope.open)
        }

        @discardableResult
        func write(_ record: LicenceRecord) -> Bool {
            lock.lock()
            defer { lock.unlock() }
            stored = LicenceEnvelope.seal(record)
            return stored != nil
        }

        func clear() -> LicenceRemoval {
            lock.lock()
            defer { lock.unlock() }
            stored = nil
            return .removed
        }
    }

    /// Every sentence the gate tried to put in front of the user.
    ///
    /// Stands in for the real Notification Center, which a check has no business
    /// posting to — and counting is the point: the failure being guarded against
    /// is both "said nothing" and "said it on every launch from now on".
    private final class Spoken: @unchecked Sendable {
        private let lock = NSLock()
        private var lines: [String] = []

        func say(_ line: String) {
            lock.lock()
            defer { lock.unlock() }
            lines.append(line)
        }

        var all: [String] {
            lock.lock()
            defer { lock.unlock() }
            return lines
        }
    }

    private static let t0 = Date(timeIntervalSince1970: 1_790_000_000)
    private static let aDay: TimeInterval = 86_400
    private static let testKey = "TEST-KEY-0001-0001"

    private static func stamp(_ date: Date) -> String {
        ISO8601DateFormatter().string(from: date)
    }

    private static func activatedBody(_ id: String = "ACT-0001") -> PolarResponse {
        let object: [String: Any] = [
            "id": id, "license_key_id": "LK-1", "label": "Test Mac",
            "created_at": stamp(t0), "meta": ["app": "meetfacts", "version": "0.0.0"],
        ]
        return .json(200, json(object))
    }

    private static func grantedBody(
        benefit: String = PolarConfig.meetfactsBenefitID,
        created: Date = t0,
        expires: Date? = nil,
        lastValidatedAt: Date? = nil
    ) -> PolarResponse {
        var object: [String: Any] = [
            "status": "granted",
            "benefit_id": benefit,
            "created_at": stamp(created),
            "customer": ["name": "Test Buyer", "email": "test@example.com"],
        ]
        if let expires { object["expires_at"] = stamp(expires) }
        if let lastValidatedAt { object["last_validated_at"] = stamp(lastValidatedAt) }
        return .json(200, json(object))
    }

    /// A refusal shaped the way Polar actually shapes one: JSON, with an error
    /// object in it. Anything that does not look like this is a middlebox.
    private static func refusalBody(_ status: Int) -> PolarResponse {
        .json(status, json(["error": "ResourceNotFound", "detail": "License key not found."]))
    }

    /// A vault that will not keep anything, and remembers what was already in it.
    ///
    /// `SecItemAdd` fails for reasons that have nothing to do with the licence —
    /// a locked keychain, a declined prompt — and every one of them used to be
    /// reported to the user as a successful activation.
    private final class FailingVault: LicenceVault, @unchecked Sendable {
        private let lock = NSLock()
        private var stored: LicenceRecord?

        init(holding record: LicenceRecord? = nil) { stored = record }

        func read() -> LicenceRecord? {
            lock.lock()
            defer { lock.unlock() }
            return stored
        }

        @discardableResult
        func write(_ record: LicenceRecord) -> Bool { false }

        func clear() -> LicenceRemoval {
            lock.lock()
            defer { lock.unlock() }
            stored = nil
            return .removed
        }
    }

    /// A vault holding a record that will not delete.
    ///
    /// Stands in for `SecItemDelete` answering anything other than success or
    /// `errSecItemNotFound` — a locked keychain, a declined prompt. That status
    /// used to be discarded, so the removal UI reported a removal that had not
    /// happened and left the key, name and email in the keychain.
    private final class UndeletableVault: LicenceVault, @unchecked Sendable {
        /// The status a keychain that will not let go actually returns.
        static let refusal = errSecInteractionNotAllowed

        private let lock = NSLock()
        private var stored: LicenceRecord?

        init(holding record: LicenceRecord?) { stored = record }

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
            return true
        }

        /// Refuses, and keeps the record. Both halves matter: the caller has to
        /// hear the failure *and* still find the licence where it was.
        func clear() -> LicenceRemoval { .failed(status: Self.refusal) }
    }

    private static func json(_ object: [String: Any]) -> Data {
        (try? JSONSerialization.data(withJSONObject: object)) ?? Data()
    }

    private func activateWithStub(
        _ answers: [String: PolarResponse], into vault: LicenceVault,
        recorder: Recorder? = nil, now: Date = SelfTest.t0
    ) -> Result<LicenceRecord, LicenceStore.ActivationFailure> {
        let stub = Stub(answers: answers, recorder: recorder)
        let key = SelfTest.testKey
        let outcome = try? runBlocking {
            await LicenceStore.activate(
                key: key, label: "Test Mac", version: "0.0.0",
                transport: stub, vault: vault, configured: true, now: now)
        }
        return outcome ?? .failure(.unreachable("the activation never returned"))
    }

    private func validateWithStub(_ response: PolarResponse, recorder: Recorder? = nil)
        -> PolarValidateResult
    {
        let stub = Stub(answers: ["validate": response], recorder: recorder)
        let key = SelfTest.testKey
        let outcome = try? runBlocking {
            await PolarClient(transport: stub).validate(key: key, activationID: "ACT-0001")
        }
        return outcome ?? .unreachable("the validation never returned")
    }

    /// A record in the state a working, freshly activated licence leaves.
    private func grantedRecord(
        benefit: String = PolarConfig.meetfactsBenefitID, created: Date = SelfTest.t0,
        expires: Date? = nil, now: Date = SelfTest.t0
    ) -> LicenceRecord {
        let validation = PolarClient.validation(
            from: {
                guard case .http(_, _, let body) = SelfTest.grantedBody(
                    benefit: benefit, created: created, expires: expires)
                else { return Data() }
                return body
            }())!
        return LicenceRecord.make(
            key: SelfTest.testKey, activationID: "ACT-0001", validation: validation,
            label: "Test Mac", now: now)
    }

    // MARK: - The release gate

    /// The two refusals `bundle` makes in a Release build.
    ///
    /// These run in every configuration, even though the gate in
    /// `BundleCommand.run()` is behind `#if !DEBUG` — which is the whole
    /// reason `releaseBlocker` is a plain static instead of inline code. WEI-88
    /// closed as done with the gate written and nothing calling it, and the bug
    /// in its title (`bundle --identity -` exiting 0) stayed live on the
    /// integration branch for weeks. Every check below fails loudly if one of
    /// the refusals stops refusing.
    ///
    /// What this cannot prove: that `run()` still consults the predicate in a
    /// Release build. Nothing inside `#if !DEBUG` is reachable from here. That
    /// one needs `swift build -c release` and
    /// `meetfacts bundle --identity - ; echo $?` on a Mac — see README,
    /// "Shipping a release".
    private func releaseGate(_ c: Checks) {
        // A synthetic fingerprint, as everywhere else in this file: the gate
        // only cares that it is neither "-" nor a "-dev" name.
        let real = Install.SigningIdentity(
            id: String(repeating: "A", count: 40),
            name: "Developer ID Application: Someone (5SB3S8ESR3)")

        func identity(_ id: String) -> Install.SigningIdentity {
            Install.SigningIdentity(id: id, name: id)
        }

        /// The first stderr line, or "allowed" when the build may ship.
        func refusal(_ id: Install.SigningIdentity, unset: [String] = []) -> String {
            guard
                let blocker = BundleCommand.releaseBlocker(
                    identity: id, polarIdentifiersUnset: unset)
            else { return "allowed" }
            return String(blocker.split(separator: "\n")[0])
        }

        /// The second stderr line — the one that has to name the problem.
        func detail(_ id: Install.SigningIdentity, unset: [String] = []) -> String {
            let lines =
                BundleCommand.releaseBlocker(identity: id, polarIdentifiersUnset: unset)?
                .split(separator: "\n") ?? []
            return lines.count > 1 ? String(lines[1]) : "no second line"
        }

        print("\nBundleCommand.releaseBlocker — the signing identity")
        c.expect(
            refusal(identity("-")), "✗ refusing to bundle a release build: - cannot be notarized",
            "ad-hoc signing is refused, not warned about — the WEI-88 bug itself")
        c.expect(
            refusal(identity("meetfacts-dev")),
            "✗ refusing to bundle a release build: meetfacts-dev cannot be notarized",
            "and so is the self-signed development certificate")
        c.expect(refusal(real), "allowed", "a real Developer ID is what the gate is holding out for")
        c.expect(
            detail(identity("-")), "  need a Developer ID Application identity — pass --identity",
            "and the refusal says what to do about it")
        // The id decides and the name is quoted. Swapping the two would read
        // identically for a --identity argument, where both are the same
        // string, and then misreport every identity resolved from the keychain.
        c.expect(
            refusal(Install.SigningIdentity(id: "-", name: "ad-hoc")),
            "✗ refusing to bundle a release build: ad-hoc cannot be notarized",
            "the certificate is judged by its id and named by its name, not the other way round")

        print("\nBundleCommand.releaseBlocker — placeholder Polar ids")
        c.expect(
            refusal(real, unset: ["organizationID"]),
            "✗ refusing to bundle a release build: PolarConfig.isConfigured is false",
            "a perfect certificate does not excuse an unfilled product id")
        c.expect(
            detail(real, unset: ["bundleBenefitID", "organizationID"]),
            "  still a placeholder: bundleBenefitID, organizationID",
            "and the refusal names every id, so nobody has to go and diff PolarConfig")
        c.expect(
            refusal(identity("-"), unset: ["organizationID"]),
            "✗ refusing to bundle a release build: PolarConfig.isConfigured is false",
            "both wrong at once reports the id first — the one a retry cannot fix")

        print("\nBundleCommand.releaseBlocker — against this build's own config")
        // Deliberately phrased as an equivalence, not "today it refuses":
        // this check has to keep passing on the day the real Polar ids land.
        c.expect(
            BundleCommand.releaseBlocker(
                identity: real, polarIdentifiersUnset: PolarConfig.unconfiguredIdentifierNames)
                == nil,
            PolarConfig.isConfigured,
            "the shipped config decides, and decides the same way isConfigured does")
        c.expect(
            PolarConfig.unconfiguredIdentifierNames.isEmpty, PolarConfig.isConfigured,
            "which holds only because the name list is empty exactly when configured")

        // Everything above only asks whether an id is *still a placeholder*,
        // so it passes on any four distinct uuids. That is not a hypothetical
        // gap: a direct commit to main (meetfacts f054670, holdfn ec7d6b1)
        // filled these constants with Polar's three *product* ids, the gate
        // said configured, and HoldFn 1.2.1 shipped and was published with
        // them. A licence key's `benefit_id` is never a product id, so every
        // activation and every revalidation would have failed shut.
        //
        // Shape checks cannot separate the two — product ids are also
        // distinct, lowercase, canonical uuids. Only the values themselves
        // can, so the values are pinned here. They are read live from Polar
        // and recorded on WEI-330's `polar-ids` document, and the bundle id
        // is independently corroborated: the owner's real licence key
        // (WEI-50) carries exactly this `benefit_id`.
        //
        // These are account facts, not configuration. If Polar ever remints a
        // benefit, this check is the thing that must be updated deliberately —
        // which is the point. Changing an id should cost a conversation.
        print("\nPolarConfig — the ids are the benefit ids, not the product ids")
        c.expect(
            PolarConfig.organizationID, "68af9b98-96d5-4910-b446-5ee0973559ac",
            "the Weidhaus Polar organisation")
        c.expect(
            PolarConfig.holdfnBenefitID, "72c5ab63-cf67-4e45-985e-f8d8c43f5c2d",
            "HoldFn's licence-key benefit, prefix HOLDFN — not this app's, "
                + "which is the swap the API's reverse ordering invites")
        c.expect(
            PolarConfig.meetfactsBenefitID, "0c024f3a-c6ea-4e1d-a028-7a7c7b049591",
            "this app's licence-key benefit, Polar key prefix MEETFACTS")
        c.expect(
            PolarConfig.bundleBenefitID, "cb807c53-3b2d-445d-a5ca-7dd6ecf8dc7b",
            "the two-app bundle benefit, prefix AVIARY — the id on the owner's own key")

        // The bundle must unlock this app too. This is the one line of the
        // four-id edit that is per-app rather than shared, so it is the one a
        // copy-paste between the two repos silently gets wrong.
        c.expect(
            PolarConfig.acceptedBenefitIDs,
            [PolarConfig.meetfactsBenefitID, PolarConfig.bundleBenefitID],
            "Meetfacts accepts its own benefit and the bundle, and nothing else")
    }

    // MARK: - The licence gate

    /// Activation, validation and everything either of them can answer.
    ///
    /// The whole gate is exercised against a stubbed transport, because the
    /// cases that matter — a revocation, an activation limit, Polar being
    /// down, a body that will not parse, a clock somebody wound back — are
    /// exactly the ones nobody can produce on demand against the real API.
    private func licenceGate(_ c: Checks) {
        let t0 = SelfTest.t0
        let day = SelfTest.aDay
        let vault = MemoryVault()

        print("\nPolar activation")
        let recorder = Recorder()
        switch activateWithStub(
            ["activate": SelfTest.activatedBody(), "validate": SelfTest.grantedBody()],
            into: vault, recorder: recorder)
        {
        case .success(let record):
            c.expect(record.activationID, "ACT-0001", "the activation id Polar returned is stored")
            c.expect(record.customerEmail, "test@example.com", "the customer comes from validate")
            c.expect(record.customerName, "Test Buyer", "name and email are what the app shows")
            c.expect(record.lastOutcome, .granted, "and the licence is granted")
            c.expect(
                record.label, "Test Mac",
                "the label this Mac sent is stored, so the pane can show what Polar was told")
            c.expect(
                Entitlement.resolve(record: record, trialStarted: nil, now: t0), .pro,
                "a granted key is Pro")
        case .failure(let problem):
            c.expect(problem.message, "a granted licence", "a granted key activates")
        }

        // Requirement 9, checked rather than asserted in a comment.
        c.expect(recorder.endpoints, ["activate", "validate"], "two calls, and only two")
        c.expect(
            recorder.fields("activate"), ["key", "label", "meta", "organization_id"],
            "activate sends the key, a device label, the organisation and meta — nothing else")
        c.expect(
            recorder.meta("activate"), ["app", "version"],
            "and meta is the app name and version, nothing else")
        c.expect(
            recorder.fields("validate"), ["activation_id", "key", "organization_id"],
            "validate sends the key, the organisation and the activation — nothing else")
        c.expect(
            recorder.fields("validate").contains("increment_usage"), false,
            "and never a usage increment")

        print("\nPolar refusals")
        switch activateWithStub(["activate": SelfTest.refusalBody(403)], into: vault) {
        case .success: c.expect("activated", "refused", "a 403 on activate is refused")
        case .failure(let problem):
            c.expect(
                problem, .refused(LicenceMessage.activationRefused),
                "a 403 on activate is a refusal, not an outage")
            c.expect(
                problem.message.contains("ten Macs, which is the limit"), true,
                "and the message names the ten-Mac limit, which is the likely case")
            c.expect(
                problem.message.contains("Polar does not say which"), true,
                "without asserting a cause a 403 cannot tell us")
        }

        switch activateWithStub(["activate": SelfTest.refusalBody(404)], into: vault) {
        case .success: c.expect("activated", "refused", "a 404 on activate is refused")
        case .failure(let problem):
            c.expect(
                problem.message.contains("does not recognise that key"), true,
                "a 404 on activate says the key is not known, not that it is used up")
        }

        print("\nA refusal has to be Polar's")
        // api.polar.sh is behind Cloudflare, which answers 403 with an HTML
        // block page for WAF rules, rate limiting and IP reputation — and a
        // TLS-inspecting corporate proxy answers 403 or 404 for "not on the
        // allowlist". A status code is not authenticated, so none of those is
        // Polar saying anything about a licence.
        for status in [403, 404] {
            switch activateWithStub(["activate": .html(status)], into: vault) {
            case .success:
                c.expect("activated", "an outage", "an HTML \(status) is not an activation")
            case .failure(let problem):
                c.expect(
                    problem, .unreachable(
                        LicenceStore.couldNotReach(PolarClient.notFromPolar(status))),
                    "an HTML \(status) on activate is an outage, not a refusal")
            }
        }
        c.expect(
            PolarClient.isPolarRefusal(
                contentType: "application/json",
                body: Data(#"{"error":"NotPermitted"}"#.utf8)), true,
            "a JSON body with an error object is Polar refusing")
        c.expect(
            PolarClient.isPolarRefusal(
                contentType: "text/html", body: Data("<html>error 1020</html>".utf8)), false,
            "a Cloudflare block page is not")
        c.expect(
            PolarClient.isPolarRefusal(contentType: "application/json", body: Data()), false,
            "and neither is a JSON content type with nothing in it")

        switch activateWithStub(
            ["activate": .unreachable("nodename nor servname provided")], into: vault)
        {
        case .success: c.expect("activated", "refused", "an unreachable Polar does not activate")
        case .failure(let problem):
            c.expect(
                problem, .unreachable(
                    LicenceStore.couldNotReach("nodename nor servname provided")),
                "a DNS failure on activate is an outage, not a bad key")
            c.expect(
                problem.message.contains("Nothing has changed"), true,
                "and says so")
        }

        let unconfigured = try? runBlocking {
            await LicenceStore.activate(
                key: SelfTest.testKey, transport: Stub(answers: [:]), vault: vault,
                configured: false)
        }
        c.expect(
            unconfigured == .failure(.refused(LicenceMessage.notConfigured)), true,
            "a build with placeholder Polar ids refuses locally instead of blaming the key")

        print("\nRevocation")
        let confirmed = t0 + 3 * day  // past PolarConfig.refusalConfirmationHours
        var revoked = grantedRecord()
        revoked.apply(validateWithStub(SelfTest.refusalBody(404)), now: t0)
        c.expect(revoked.lastOutcome, .revoked, "a 404 on validate is a revocation")
        c.expect(
            Entitlement.resolve(record: revoked, trialStarted: nil, now: confirmed), .free,
            "and Pro is removed once it has been seen for longer than an hour of bad networking")
        c.expect(
            LicenceStore.diagnostics(for: revoked, now: confirmed).first?.contains("revoked")
                ?? false, true,
            "the message names revocation")
        c.expect(
            LicenceStore.diagnostics(for: revoked, now: confirmed).first?
                .contains("activation was removed") ?? false, true,
            "and the other thing a 404 means, since one code covers both")

        // The other half of the same fix. One bad answer must not be enough,
        // because the answer may not have come from Polar at all.
        c.expect(
            Entitlement.resolve(record: revoked, trialStarted: nil, now: t0 + 3_600), .pro,
            "an hour after a single refusal Pro is still on, pending confirmation")
        c.expect(
            LicenceStore.diagnostics(for: revoked, now: t0 + 3_600).first?
                .contains("keeps working while") ?? false, true,
            "and the message says that rather than announcing a revocation it cannot be sure of")
        c.expect(
            revoked.isDueForCheck(now: t0 + 3_600), true,
            "an outstanding refusal is re-checked at the next launch, not next week")
        var recovered = revoked
        recovered.apply(validateWithStub(SelfTest.grantedBody()), now: t0 + 3_600)
        c.expect(recovered.refusedSince, nil, "a good answer clears the refusal outright")
        c.expect(
            Entitlement.resolve(record: recovered, trialStarted: nil, now: t0 + 3_600), .pro,
            "so a false refusal costs nothing at all")

        var afterOutage = revoked
        afterOutage.apply(validateWithStub(.unreachable("offline")), now: t0 + 2 * day)
        c.expect(
            afterOutage.lastOutcome, .revoked,
            "an outage after a revocation does not hand Pro back")
        c.expect(
            Entitlement.resolve(record: afterOutage, trialStarted: nil, now: confirmed), .free,
            "and cannot stretch the confirmation window either")

        var forbidden = grantedRecord()
        forbidden.apply(validateWithStub(SelfTest.refusalBody(403)), now: t0)
        c.expect(forbidden.lastOutcome, .notActivated, "a 403 on validate is a lost activation")
        c.expect(
            Entitlement.resolve(record: forbidden, trialStarted: nil, now: confirmed), .free,
            "and Pro is removed")

        print("\nFail soft")
        // Requirement 3. Only an explicit 404 or 403 revokes Pro: an outage
        // at Polar must never take Pro away from somebody who paid.
        let outages: [(String, PolarResponse)] = [
            ("a 500", .json(500, Data("upstream boom".utf8))),
            ("a 502", .json(502, Data())),
            ("a timeout", .unreachable("The request timed out.")),
            ("a DNS failure", .unreachable("A server with the specified hostname could not be found.")),
            ("a malformed body", .json(200, Data("{not json".utf8))),
            ("an empty body", .json(200, Data())),
            ("a 400 we should never see", .json(400, Data())),
            // The ones that used to revoke Pro on a single response.
            ("a Cloudflare 403 block page", .html(403, Data("error 1020".utf8))),
            ("a proxy's HTML 404", .html(404)),
            ("a 403 with no content type at all", .http(status: 403, contentType: nil, body: Data())),
            ("a 403 carrying JSON that is not an error", .json(403, Data(#"{"ok":true}"#.utf8))),
        ]
        let good = grantedRecord()
        for (label, response) in outages {
            var record = good
            record.apply(validateWithStub(response), now: t0 + day)
            c.expect(
                Entitlement.resolve(record: record, trialStarted: nil, now: t0 + day), .pro,
                "\(label) leaves the entitlement alone")
            c.expect(
                record.lastValidated, good.lastValidated,
                "\(label) does not move the last-good date")
            // Asserted separately from the entitlement, because the refusal
            // confirmation window would otherwise hide a wrong answer here: a
            // response recorded as a refusal still grants Pro for 48 hours, so
            // checking only the entitlement cannot tell "treated as an outage"
            // apart from "treated as a refusal we have not acted on yet".
            c.expect(
                record.refusedSince, nil,
                "\(label) is not recorded as a refusal at all")
        }
        c.expect(
            validateWithStub(.json(400, Data())),
            .bug("Polar rejected the request body (400). We send no usage increment."),
            "a 400 is reported as our bug, because we never send increment_usage")

        print("\nOffline grace")
        var offline = good
        offline.apply(validateWithStub(.unreachable("offline")), now: t0 + day)
        c.expect(
            Entitlement.resolve(record: offline, trialStarted: nil, now: t0 + 7 * day), .pro,
            "no network and a valid cached licence is still Pro")
        c.expect(
            Entitlement.resolve(record: offline, trialStarted: nil, now: t0 + 29 * day), .pro,
            "29 days after the last successful check, still Pro")
        c.expect(
            Entitlement.resolve(record: offline, trialStarted: nil, now: t0 + 31 * day), .free,
            "31 days after it, not")
        c.expect(
            LicenceStore.diagnostics(for: offline, now: t0 + 31 * day).first?
                .contains(LicenceMessage.day(offline.lastValidated)) ?? false, true,
            "and the message names the date of the last successful check, rather than going quiet")
        c.expect(
            LicenceStore.diagnostics(for: offline, now: t0 + 20 * day).first?
                .contains("another 10 days") ?? false, true,
            "inside the window it says how much is left")

        print("\nThe cliff is visible before it arrives")
        // The pane says how many days are left to anybody who opens it. This is
        // for the menu bar, which is where somebody with no reason to open the
        // pane will see it.
        c.expect(
            LicenceStore.offlineWarning(for: offline, now: t0 + 22 * day), nil,
            "eight days out, the menu bar says nothing")
        c.expect(
            LicenceStore.offlineWarning(for: offline, now: t0 + 24 * day)?
                .contains("another 6 days") ?? false, true,
            "six days out, it says how long is left")
        c.expect(
            LicenceStore.offlineWarning(for: offline, now: t0 + 31 * day), nil,
            "and past the cliff there is nothing to warn about — Pro is already off")
        c.expect(
            LicenceStore.offlineWarning(for: good, now: t0), nil,
            "a licence checked today is not a warning")

        print("\nDegrading loudly")
        // Pro must not switch off in silence. Losing vocabulary, filler removal
        // and sticky hold with nothing on screen reads as "the app broke", and
        // the explanation only ever existed in Settings → Licence.
        //
        // This record is one day inside the grace window when it is last seen,
        // and two days past it when the app next opens.
        let cliff = MemoryVault()
        var nearlyOut = good
        nearlyOut.apply(validateWithStub(.unreachable("offline")), now: t0 + 29 * day)
        cliff.write(nearlyOut)
        let said = Spoken()
        let fellOut = try? runBlocking {
            await LicenceStore.refreshIfDue(
                transport: Stub(answers: ["validate": .unreachable("still offline")]),
                vault: cliff, now: t0 + 31 * day, trialStarted: nil,
                announce: { said.say($0) })
        }
        c.expect(fellOut, .free, "falling out of grace does take Pro off")
        c.expect(said.all.count, 1, "and says so, exactly once")
        c.expect(
            said.all.first?.contains("not been able to reach Polar") ?? false, true,
            "with the sentence that already explains it, rather than new copy")

        // The next launch, a day later. Nothing about the state has changed, so
        // there is nothing to announce — a notification every launch from here
        // would be worse than the silence it replaced.
        _ = try? runBlocking {
            await LicenceStore.refreshIfDue(
                transport: Stub(answers: ["validate": .unreachable("still offline")]),
                vault: cliff, now: t0 + 32 * day, trialStarted: nil,
                announce: { said.say($0) })
        }
        c.expect(
            said.all.count, 1,
            "a record already out of grace on the previous launch says nothing more")

        // The same transition by the other route: a refusal that becomes
        // confirmed between launches. It has to name the actual reason, not the
        // grace window.
        let losing = MemoryVault()
        losing.write(revoked)
        let onRevocation = Spoken()
        _ = try? runBlocking {
            await LicenceStore.refreshIfDue(
                transport: Stub(answers: ["validate": SelfTest.refusalBody(404)]),
                vault: losing, now: confirmed, trialStarted: nil,
                announce: { onRevocation.say($0) })
        }
        c.expect(onRevocation.all.count, 1, "a refusal that gets confirmed is announced too")
        c.expect(
            onRevocation.all.first?.contains("no longer recognises") ?? false, true,
            "and says the licence was revoked, not that the network is down")

        let steady = MemoryVault()
        steady.write(good)
        let quietRefresh = Spoken()
        _ = try? runBlocking {
            await LicenceStore.refreshIfDue(
                transport: Stub(answers: ["validate": SelfTest.grantedBody()]),
                vault: steady, now: t0 + 7 * day, trialStarted: nil,
                announce: { quietRefresh.say($0) })
        }
        c.expect(quietRefresh.all, [], "a licence that is still good is not announced at all")

        print("\nClock handling")
        var wound = offline
        wound.observe(t0 + 31 * day)
        c.expect(wound.offlineDays(now: t0 - 60 * day), 31, "the anchor remembers the furthest point reached")
        c.expect(
            Entitlement.resolve(record: wound, trialStarted: nil, now: t0 - 60 * day), .free,
            "winding the clock back 60 days does not extend the grace window")
        var early = offline
        early.observe(t0 + 10 * day)
        c.expect(
            Entitlement.resolve(record: early, trialStarted: nil, now: t0 - 60 * day), .pro,
            "and a Mac inside the window keeps Pro whatever its clock says")
        c.expect(
            Elapsed.days(from: t0, to: t0 + 30 * day), 30,
            "days are counted in real time, so a span across a DST change is not a day out")
        // The check above is a real-time span, so it reads 30 whatever the
        // timezone is — it cannot actually fail if `Elapsed.days` regressed to
        // counting day boundaries. This pair can. Berlin's clocks go back on
        // 2025-10-26, so 29 x 24h from a 14:00 local start lands at 13:00
        // local: 28 whole calendar days plus 23 hours. Counting boundaries
        // therefore reports "2 days left" where the truth is 1, which is the
        // number the licence pane was showing (WEI-46).
        //
        // The zone is pinned rather than inherited so this fails on a build
        // machine in any timezone on any date, and it lives here rather than in
        // the trial section because that one returns early in a release build
        // and without a login keychain — where `make test` runs, it would never
        // have executed. Nothing here touches storage, so it always runs.
        // HoldFn asserts the same pair; the two must not drift apart again.
        // Scoped in a `do` so the `defer` restores the zone here rather than at
        // the end of this function, which would leave every later check in it
        // running in Berlin.
        do {
            let zone = NSTimeZone.default
            NSTimeZone.default = TimeZone(identifier: "Europe/Berlin") ?? zone
            defer { NSTimeZone.default = zone }
            // 2025-10-25T12:00:00Z, the day before Berlin's clocks go back.
            let acrossDST = Date(timeIntervalSince1970: 1_761_393_600)
            let readAt = acrossDST.addingTimeInterval(29 * 86_400)
            c.expect(
                Trial.daysLeft(from: acrossDST, now: readAt), 1,
                "a trial spanning a DST change still counts real days")
            c.expect(
                Entitlement.resolve(record: nil, trialStarted: acrossDST, now: readAt),
                .trial(daysLeft: 1), "and the entitlement agrees, not just the counter")
        }

        // The forward direction, which is the one that used to be unrepairable:
        // the anchor only ever moved up, so a dead RTC battery or a restored VM
        // snapshot left the gap between the anchor and the last validation stuck
        // at the size of the jump, and no number of successful validations
        // brought Pro back.
        let threeYears = 1_095 * day
        var jumped = good
        jumped.observe(t0 + threeYears)
        c.expect(
            jumped.grantsPro(now: t0 + threeYears), false,
            "a clock three years ahead does end the grace window")
        jumped.apply(validateWithStub(SelfTest.grantedBody()), now: t0 + 10 * day)
        c.expect(
            jumped.clockAnchor, jumped.lastValidated,
            "but one successful validation resets the anchor rather than nudging it")
        c.expect(
            jumped.grantsPro(now: t0 + 10 * day), true,
            "so the licence comes back, which is what this file has always claimed")
        c.expect(
            Entitlement.resolve(record: jumped, trialStarted: nil, now: t0 + 10 * day), .pro,
            "and Pro with it")

        // And the mirror image: Polar's own `last_validated_at` is not read,
        // because it is unauthenticated and the grace window is a deadline. One
        // response dated far in the future used to pin the window open forever,
        // offline, surviving revocation.
        var forged = grantedRecord()
        forged.apply(
            validateWithStub(SelfTest.grantedBody(lastValidatedAt: t0 + 36_500 * day)),
            now: t0)
        c.expect(
            forged.lastValidated, t0,
            "a last_validated_at a hundred years out does not become the last-good date")
        c.expect(
            forged.grantsPro(now: t0 + 31 * day), false,
            "so the grace window still ends on schedule")
        c.expect(
            Entitlement.resolve(record: forged, trialStarted: nil, now: t0 + 3_650 * day), .free,
            "and ten years offline is not Pro, however the response was dated")

        print("\nWhich benefits count")
        c.expect(
            Entitlement.resolve(record: grantedRecord(benefit: PolarConfig.bundleBenefitID),
                trialStarted: nil, now: t0), .pro,
            "the bundle benefit is Pro in this app too")
        c.expect(
            Entitlement.resolve(record: grantedRecord(benefit: "some-other-products-benefit"),
                trialStarted: nil, now: t0), .free,
            "a benefit this build does not accept is not Pro")
        c.expect(
            PolarConfig.acceptedBenefitIDs.contains(PolarConfig.holdfnBenefitID), false,
            "and the other app's own benefit is not accepted here")
        c.expect(
            LicenceStore.product, "meetfacts",
            "this build asks about itself, not about the other app")

        print("\nThe update year")
        var old = grantedRecord()
        old.lastValidated = t0 + 400 * day
        old.clockAnchor = t0 + 400 * day
        c.expect(
            Entitlement.resolve(record: old, trialStarted: nil, now: t0 + 400 * day), .lapsed,
            "past the update year the licence lapses")
        c.expect(Entitlement.lapsed.allowsPro, true, "which still allows every Pro feature")
        let licensed = MemoryVault()
        licensed.write(good)
        c.expect(
            LicenceStore.mayInstall(
                publishedOn: t0 + 400 * day, securityFix: false, now: t0, in: licensed),
            false, "a release published after the update year is not offered")
        c.expect(
            LicenceStore.mayInstall(
                publishedOn: t0 + 400 * day, securityFix: true, now: t0, in: licensed), true,
            "but a security fix always is")
        c.expect(
            LicenceStore.mayInstall(
                publishedOn: t0 + 400 * day, securityFix: false, now: t0, in: MemoryVault()),
            true, "and the free tier tracks the newest build, since it bought no update year")

        print("\nPolar's expires_at")
        // Never used as the licence end. The terms say "yours to keep", so a
        // date here is a misconfigured product on our side.
        let dated = grantedRecord(expires: t0 + 200 * day)
        c.expect(dated.expiresAt != nil, true, "it is read")
        c.expect(
            Entitlement.resolve(record: dated, trialStarted: nil, now: t0 + 10 * day), .pro,
            "and changes nothing about the entitlement")
        c.expect(
            LicenceStore.diagnostics(for: dated, now: t0 + 10 * day)
                .contains { $0.contains("expiry") }, true,
            "but it is surfaced as a diagnostic, because it is our mistake to fix")

        print("\nThe local cache")
        let box = MemoryVault()
        c.expect(LicenceStore.record(in: box) == nil, true, "nothing stored is no licence")
        LicenceStore.save(good, in: box)
        c.expect(
            LicenceStore.record(in: box)?.activationID, good.activationID,
            "a stored record comes back out")
        c.expect(LicenceStore.remove(in: box), .removed, "and removing it reports success")
        c.expect(LicenceStore.record(in: box) == nil, true, "and takes it away")

        if let sealed = LicenceEnvelope.seal(good),
            let text = String(data: sealed, encoding: .utf8)
        {
            c.expect(LicenceEnvelope.open(Data(text.utf8))?.key, good.key, "a sealed record opens")
            let edited = text.replacingOccurrences(
                of: good.benefitID, with: PolarConfig.bundleBenefitID)
            c.expect(
                LicenceEnvelope.open(Data(edited.utf8)) == nil, true,
                "and one edited by hand fails its checksum and is ignored — tamper-evident, "
                    + "which is all a file on somebody's own Mac can ever be")
        } else {
            c.expect("no bytes", "sealed bytes", "a record can be sealed")
        }

        print("\nA record written by an older build")
        // The check that would have caught WEI-90. The seal used to be verified
        // by re-encoding the decoded record, so it was a seal over the model as
        // *this* build encodes it — and removing a field (`lastError`, in
        // WEI-77) broke every record that had it set. That is the ordinary
        // offline case: Pro off, pane says not activated, and re-activating
        // spends another activation against the key's limit.
        // The envelope's own encoder settings, so the body below is shaped the
        // way a real stored record is.
        let asStored = JSONEncoder()
        asStored.outputFormatting = [.sortedKeys]
        asStored.dateEncodingStrategy = .secondsSince1970
        if let body = try? asStored.encode(good),
            var legacy = try? JSONSerialization.jsonObject(with: body) as? [String: Any]
        {
            legacy["lastError"] = "The Internet connection appears to be offline."
            if let bytes = try? JSONSerialization.data(
                withJSONObject: legacy, options: [.sortedKeys]),
                let envelope = LicenceEnvelope.seal(body: bytes)
            {
                c.expect(
                    LicenceEnvelope.open(envelope)?.activationID, good.activationID,
                    "a record carrying a field this build no longer knows about still opens, "
                        + "because the seal is over the bytes that were stored and not over "
                        + "what this build would re-encode")
                // Still tamper-evident with the unknown key present: the point
                // of sealing the stored bytes is forwards compatibility, not a
                // hole a hand edit can walk through.
                if let text = String(data: envelope, encoding: .utf8) {
                    let picked = text.replacingOccurrences(
                        of: good.benefitID, with: PolarConfig.bundleBenefitID)
                    c.expect(
                        LicenceEnvelope.open(Data(picked.utf8)) == nil, true,
                        "and editing that one by hand still fails the checksum")
                }

                appendedKeyBreaksTheSeal(c, envelope: envelope)
            } else {
                c.expect("no bytes", "sealed bytes", "a legacy body can be sealed")
            }

            // The direction sealing the stored bytes does *not* fix, pinned so
            // it is visible rather than a surprise. The checksum survives any
            // field change; the decode still throws `.keyNotFound` for a key
            // this build requires, and `open` swallows that into nil — the same
            // customer outcome as a broken seal. This is why every new field on
            // `LicenceRecord` has to be Optional.
            if var missing = try? JSONSerialization.jsonObject(with: body) as? [String: Any] {
                missing.removeValue(forKey: "lastOutcome")
                if let bytes = try? JSONSerialization.data(
                    withJSONObject: missing, options: [.sortedKeys]),
                    let envelope = LicenceEnvelope.seal(body: bytes)
                {
                    c.expect(
                        LicenceEnvelope.open(envelope) == nil, true,
                        "but one missing a field this build requires still reads as absent — "
                            + "the seal holds and the decode does not, so every new field is "
                            + "Optional or carries a default")
                }
            }

            // `seal(body:)` is the arbitrary-bytes door, and what it stores is
            // the string, not the bytes. `String(data:encoding:.utf8)` strips a
            // leading BOM on Darwin, so sealing these anyway would MAC bytes
            // nobody stored: writes clean, opens nil, Pro off, another
            // activation spent. Refused instead.
            c.expect(
                LicenceEnvelope.seal(body: Data([0xEF, 0xBB, 0xBF]) + body) == nil, true,
                "and bytes that do not survive the round trip through a string are refused "
                    + "rather than sealed into an envelope that can never be opened")
        } else {
            c.expect("no body", "an encoded record", "a record can be encoded for the probe")
        }

        print("\nA licence that cannot be stored")
        // Activation used to report success on a write that failed, so the pane
        // said "activated", nothing was stored, and the activation had already
        // been spent against the key's limit at Polar.
        switch activateWithStub(
            ["activate": SelfTest.activatedBody(), "validate": SelfTest.grantedBody()],
            into: FailingVault())
        {
        case .success:
            c.expect("activated", "a failure", "a licence that cannot be saved is not activated")
        case .failure(let problem):
            c.expect(
                problem, .refused(LicenceMessage.couldNotSave),
                "a keychain write that fails is reported, not swallowed")
            c.expect(
                problem.message.contains("already used one of the key's activations"), true,
                "and says the attempt was spent, so retrying is an informed choice")
        }
        let holding = FailingVault(holding: good)
        _ = activateWithStub(
            ["activate": SelfTest.activatedBody("ACT-0002"),
             "validate": SelfTest.grantedBody()],
            into: holding)
        c.expect(
            holding.read()?.activationID, good.activationID,
            "and a failed write leaves the licence that was already there alone")

        print("\nTwo writers")
        // refreshInBackground spends up to ten seconds on the network, then
        // writes what it read at the start. A key activated in that window used
        // to be overwritten by the record that was current before it existed —
        // including a revoked one, straight over a licence just put right.
        let raced = MemoryVault()
        raced.write(revoked)
        let fresh: LicenceRecord = {
            var record = grantedRecord()
            record.activationID = "ACT-0002"
            return record
        }()
        // The activation lands while the refresh is on the network — which is
        // exactly where the ten-second window is.
        let racing = RacingStub(answers: ["validate": SelfTest.refusalBody(404)]) {
            raced.write(fresh)
        }
        // A day on, so the refresh really does have something to write back —
        // at t0 nothing about the old record moves, and "only write when changed"
        // would mask the race rather than the guard fixing it.
        // `trialStarted: nil` here and below, as in every other call in this
        // section: left out, the default reads this Mac's own trial from the
        // keychain, and a freshly built binary waits on a keychain prompt
        // nobody is there to answer.
        let after = try? runBlocking {
            await LicenceStore.refreshIfDue(transport: racing, vault: raced, now: t0 + day, trialStarted: nil)
        }
        c.expect(
            raced.read()?.activationID, "ACT-0002",
            "a refresh that started before an activation does not write over it")
        c.expect(after, .pro, "and reports the licence that is actually stored")

        print("\nNo licence, no calls")
        let quiet = Recorder()
        _ = try? runBlocking {
            await LicenceStore.refreshIfDue(
                transport: Stub(answers: [:], recorder: quiet), vault: MemoryVault(), now: t0, trialStarted: nil)
        }
        c.expect(
            quiet.endpoints, [],
            "with nothing activated, nothing is sent to Polar at all")

        print("\nWhen to re-check")
        c.expect(good.isDueForCheck(now: t0 + 6 * day), false, "a working licence is left alone")
        c.expect(good.isDueForCheck(now: t0 + 7 * day), true, "and asked about once a week")
        c.expect(
            offline.isDueForCheck(now: t0 + 31 * day), true,
            "a licence that has fallen out of grace is asked at the next opportunity, "
                + "so reconnecting fixes it")

        print("\nEntitlement without a licence")
        // Requirement 6: the trial is untouched by any of this, and works
        // with no network and no key. The trial's own storage is checked in
        // the `trial` section; this is the decision it feeds.
        let started = t0
        c.expect(
            Entitlement.resolve(record: nil, trialStarted: started, now: started + day),
            .trial(daysLeft: 29), "a fresh install with no key and no network is on the trial")
        c.expect(
            Entitlement.resolve(record: nil, trialStarted: started, now: started + 40 * day),
            .free, "and after it, the free tier — not a lockout")
        c.expect(
            Entitlement.resolve(record: nil, trialStarted: nil, now: started), .free,
            "and a Mac with no trial and no licence is simply free")

        print("\nProFeature")
        c.expect(
            ProFeature.allCases.allSatisfy { !$0.label.isEmpty && !$0.blurb.isEmpty }, true,
            "every Pro feature can say what it is, since the licence pane lists them")
    }

    /// Whether this session has a login keychain a write could land in.
    ///
    /// Asked through `/usr/bin/security` rather than through the Security
    /// framework because every framework call that would answer it is either
    /// deprecated (`SecKeychainCopyDefault`) or the very thing that hangs
    /// (`SecItemAdd`). The CLI returns in milliseconds with a non-zero status
    /// where there is no default keychain, which is exactly the question.
    private static func hasLoginKeychain() -> Bool {
        let task = Process()
        task.executableURL = URL(fileURLWithPath: "/usr/bin/security")
        task.arguments = ["default-keychain"]
        task.standardOutput = FileHandle.nullDevice
        task.standardError = FileHandle.nullDevice
        do { try task.run() } catch { return false }
        task.waitUntilExit()
        return task.terminationStatus == 0
    }

    /// The keychain half of the vault, on its own.
    ///
    /// Its own section because `SecItemAdd` blocks forever where there is no
    /// login keychain, and a hang in the middle of the suite takes every
    /// later check with it. Run it with
    /// `selftest --keychain --only keychainVault` on a Mac with a real login
    /// keychain — `--only` alone still skips it, since naming a section is not
    /// a statement about the machine it is running on.

    /// The unknown-key-after-sealing edit, pulled out of `licenceGate` so that
    /// function stays inside swiftlint's cyclomatic-complexity limit.
    private func appendedKeyBreaksTheSeal(_ c: Checks, envelope: Data) {
        // The edit the ticket describes literally: not a value changed
        // in place, but a key that was not there when the MAC was
        // taken, appended afterwards with the old check kept. That is
        // the shape a future field has, and it is a different edit from
        // the one above, so pin it rather than assume the MAC covers it.
        if let outer = try? JSONSerialization.jsonObject(with: envelope)
            as? [String: Any],
            let storedBody = outer["body"] as? String,
            let check = outer["check"] as? String,
            var grown = try? JSONSerialization.jsonObject(
                with: Data(storedBody.utf8)) as? [String: Any]
        {
            grown["seatCount"] = 25
            if let bytes = try? JSONSerialization.data(
                withJSONObject: grown, options: [.sortedKeys]),
                let text = String(data: bytes, encoding: .utf8),
                let forged = try? JSONSerialization.data(
                    withJSONObject: ["body": text, "check": check],
                    options: [.sortedKeys])
            {
                c.expect(
                    LicenceEnvelope.open(forged) == nil, true,
                    "and a key appended after sealing fails the checksum as well — "
                        + "the MAC is over the bytes that were stored, so growing them "
                        + "breaks it even though the decode would have coped")
            }
        }
    }

    /// Removing a licence, and what happens when the keychain refuses.
    ///
    /// The failure this guards (WEI-404): `clear()` discarded `SecItemDelete`'s
    /// status, so the removal UI cleared its error line and reported a removal
    /// that had not happened. The stored record — key, licensee name, licensee
    /// email — was still on the Mac, and came back at the next launch. No
    /// keychain here: the refusal is injected, which is the only way to reach
    /// the path at all on a runner with no login keychain.
    private func licenceRemoval(_ c: Checks) {
        print("\nRemoving a licence")
        let record = grantedRecord()

        let box = MemoryVault()
        box.write(record)
        c.expect(LicenceStore.remove(in: box), .removed, "a stored record is removed")
        c.expect(LicenceStore.record(in: box) == nil, true, "and is gone afterwards")
        c.expect(
            LicenceStore.remove(in: box), .removed,
            "removing nothing is a removal, not a failure — an absent record is the state asked for")

        print("\nA removal the keychain refuses")
        let stuck = UndeletableVault(holding: record)
        let outcome = LicenceStore.remove(in: stuck)
        c.expect(
            outcome, .failed(status: UndeletableVault.refusal),
            "a delete that fails is reported as a failure, with the status that caused it")
        c.expect(outcome.isRemoved, false, "and is not a removal")
        // The half that makes it a data-deletion bug rather than a cosmetic
        // one: the licence is still there, so anything that reported success
        // reported personal data as deleted while it was not.
        c.expect(
            LicenceStore.record(in: stuck)?.activationID, record.activationID,
            "and the record is still stored, which is what the pane now keeps saying")

        keychainDeleteStatuses(c)

        print("\nThe sentence shown when it fails")
        guard case .failed(let status) = outcome else {
            c.expect("no failure", "a failure", "the refusal produced a status to report")
            return
        }
        let sentence = LicenceMessage.couldNotRemove(status: status)
        c.expect(sentence.contains("\(status)"), true, "names the keychain status, so it is reportable")
        // Never the record. This sentence goes on screen and into support
        // email, and a licence key or an email address in it would be a second
        // disclosure caused by reporting the first.
        c.expect(sentence.contains(record.key), false, "and never the licence key")
        c.expect(sentence.contains(record.customerEmail), false, "nor the licensee's email")
        c.expect(sentence.contains(record.customerName), false, "nor their name")
    }

    /// `KeychainVault.clear()` itself, against each status the keychain can
    /// answer a delete with.
    ///
    /// The checks above go through `UndeletableVault`, which returns `.failed`
    /// by itself — they hold `LicenceStore` and the sentence to account, and
    /// nothing about the real vault. Review proved it: with the failure branch
    /// of `clear()` replaced by `.removed`, every one of them still passed.
    /// These replace only the `SecItemDelete` call and leave the handling of
    /// its answer as shipped, so that mutation fails here. Still no keychain:
    /// the injected delete is the only Security call `clear()` makes.
    private func keychainDeleteStatuses(_ c: Checks) {
        print("\nWhat KeychainVault makes of the keychain's answer")
        func cleared(_ status: OSStatus) -> LicenceRemoval {
            KeychainVault(
                service: "com.meetfacts.Meetfacts.selftest.licence",
                deleteItem: { _ in status }
            ).clear()
        }
        c.expect(cleared(errSecSuccess), .removed, "a delete that succeeds is a removal")
        c.expect(
            cleared(errSecItemNotFound), .removed,
            "a delete that finds nothing is a removal too — it is the state asked for")
        c.expect(
            cleared(errSecInteractionNotAllowed),
            .failed(status: errSecInteractionNotAllowed),
            "a delete the keychain will not perform is a failure, carrying that status")
        // A second, unrelated status: the rule is "everything else fails", not
        // "this one status fails", and one example cannot tell those apart.
        c.expect(
            cleared(errSecAuthFailed), .failed(status: errSecAuthFailed),
            "and so is any other status — a declined prompt is not a removal either")

        // The store on top of the real vault, so the whole path the pane calls
        // is covered with nothing standing in for either half.
        let refusing = KeychainVault(
            service: "com.meetfacts.Meetfacts.selftest.licence",
            deleteItem: { _ in errSecInteractionNotAllowed })
        c.expect(
            LicenceStore.remove(in: refusing),
            .failed(status: errSecInteractionNotAllowed),
            "and the store hands the real vault's failure on unchanged")
    }

    private func keychainVault(_ c: Checks) {
        // Two separate gates, and both are needed. The flag stops a plain
        // `selftest` reaching SecItemAdd at all; the keychain check stops an
        // opted-in run failing four times on a session that has no login
        // keychain to write to.
        guard keychainOptIn("\nKeychainVault") else { return }
        guard SelfTest.hasLoginKeychain() else {
            // Skipped rather than failed. A session with no login keychain
            // cannot write one either — so these four checks used to report
            // four failures on every headless `make test`, and a suite that is
            // always red is a suite people stop reading.
            print("\nKeychainVault — skipped: needs a login keychain, and this session has none.")
            print("  Run it on a Mac with one: meetfacts selftest --keychain --only keychainVault")
            return
        }
        print("\nKeychainVault")
        let vault = KeychainVault(service: "com.meetfacts.Meetfacts.selftest.licence")
        _ = vault.clear()
        defer { _ = vault.clear() }

        let record = grantedRecord()
        c.expect(vault.read() == nil, true, "nothing stored is no licence")
        c.expect(vault.write(record), true, "a record is written")
        c.expect(vault.read()?.activationID, record.activationID, "and comes back out")

        // The update-in-place branch. `write` used to delete and then add, which
        // meant a failed add left nothing behind at all; the happy path looks
        // identical either way, so this only proves the replacement works — the
        // data-loss path needs an injected keychain error and is covered
        // structurally instead, by never deleting before the replacement lands.
        var second = record
        second.activationID = "ACT-0002"
        c.expect(vault.write(second), true, "an existing record is replaced")
        c.expect(vault.read()?.activationID, "ACT-0002", "with the new one")

        c.expect(vault.clear(), .removed, "removing it reports success")
        c.expect(vault.read() == nil, true, "and takes it away")
        // The status that is not an error. A second delete finds nothing, which
        // is the state the caller asked for — reporting it as a failure would
        // put a keychain error in front of somebody whose licence is gone.
        c.expect(vault.clear(), .removed, "and removing it again is still a removal, not an error")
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

    /// The bundle step refuses an Intel slice anywhere. A system tool ships
    /// universal, so it stands in for a Sparkle that was copied unthinned.
    private func arm64Only(_ c: Checks) throws {
        print("\nInstall.nonArm64Binaries")
        let tmp = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("meetfacts-arch-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmp) }
        try Data("<plist/>".utf8).write(to: tmp.appendingPathComponent("Info.plist"))
        c.expect(Install.nonArm64Binaries(in: tmp), [], "a file that is not Mach-O is skipped")
        // This binary is built for the host, so on Apple silicon it is arm64 alone.
        try FileManager.default.copyItem(
            at: URL(fileURLWithPath: Bundle.main.executablePath ?? CommandLine.arguments[0]),
            to: tmp.appendingPathComponent("meetfacts"))
        c.expect(Install.nonArm64Binaries(in: tmp), [], "an arm64-only binary passes")
        try FileManager.default.copyItem(
            at: URL(fileURLWithPath: "/usr/bin/true"), to: tmp.appendingPathComponent("true"))
        c.expect(Install.nonArm64Binaries(in: tmp).count, 1, "a binary that is not arm64 alone is refused")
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

        try SessionStore.setActionItem(at: 1, task: "Book the room", done: true, in: dir)
        c.expect(
            SessionStore.summary(in: dir)?.actionItems.map(\.done), [true, true],
            "ticking one leaves the other alone")
        try SessionStore.setActionItem(at: 0, task: "Send the deck", done: false, in: dir)
        c.expect(
            SessionStore.summary(in: dir)?.actionItems.map(\.done), [false, true],
            "and a tick can be taken back")
        // What a stale list hands you once the summary is written again: an
        // index past the end, or another item at the same place. Neither may
        // rewrite the file, and both say so, for the list to be read again.
        let written = try Data(contentsOf: dir.appendingPathComponent("summary.json"))
        func refused(_ index: Int, _ task: String) -> Bool {
            do {
                try SessionStore.setActionItem(at: index, task: task, done: true, in: dir)
                return false
            } catch {
                return error is SessionStore.ActionItemChanged
            }
        }
        c.expect(
            [refused(9, "Book the room"), refused(0, "Book the room")], [true, true],
            "a stale tick — an index that no longer exists, or another item there now — is refused")
        c.expect(
            try Data(contentsOf: dir.appendingPathComponent("summary.json")) == written, true,
            "and changes nothing")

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
        let pinned = Summarizer.engines(choice: Summarizer.appleChoice)
        c.expect(pinned.count, 1, "pinned means pinned — no second engine to fall through to")
        c.expect(
            pinned.first?.name, AppleSummaryEngine().name,
            "and the one engine is Apple's")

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
        c.expect(
            Summarizer.engines(choice: nil).first?.name, AppleSummaryEngine().name,
            "with nothing chosen, the engine that needs no download leads")
        c.expect(
            Summarizer.engines(choice: "mlx-community/Qwen3-8B").count, 2,
            "and the other is still a fallback rather than being dropped")
    }

    /// The trial clock and the licence on disk.
    ///
    /// Both write real files and a real keychain item, so both are pointed at
    /// disposable ones. Clobbering the live trial would silently hand this Mac
    /// another thirty days, or take them away.
    private func trial(_ c: Checks) throws {
        #if DEBUG
            try trialOnDisposableStorage(c)
        #else
            // The storage overrides this section relies on are DEBUG-only now,
            // so in a release build it would write to this Mac's real trial —
            // silently handing it another thirty days, or taking them away.
            print("\nTrial — skipped: needs a debug build, because the storage overrides it")
            print("  points at disposable files are compiled out of release builds.")
        #endif
    }

    private func trialOnDisposableStorage(_ c: Checks) throws {
        // The same probe `keychainVault` uses, and for the same reason: the
        // trial clock writes a keychain item too, so `SecItemAdd` raises the
        // login-auth UI and blocks forever where there is no GUI to answer it.
        // Guarded on the probe rather than on the build configuration, because
        // the question is "can this session write a keychain item without a
        // prompt", not "is this a release build" — `make test` runs release and
        // so never saw this, but `swift build && swift run meetfacts selftest`,
        // which is what a person types, wedged here indefinitely.
        guard SelfTest.hasLoginKeychain() else {
            print("\nTrial — skipped: needs a login keychain, and this session has none.")
            print("  Run it on a Mac with one: meetfacts selftest --only trial")
            return
        }
        let dir = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("meetfacts-licence-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        print("\nTrial")
        let trialFile = dir.appendingPathComponent("trial")
        let restoreTrial = Self.setEnv("MEETFACTS_TRIAL", trialFile.path)
        let restoreService = Self.setEnv("MEETFACTS_TRIAL_SERVICE", "com.meetfacts.Meetfacts.selftest")
        defer {
            if keychain { Trial.erase() }
            restoreTrial()
            restoreService()
        }
        // Everything in here goes through the keychain: `Trial` writes the start
        // date to a keychain item as well as a file, which is the point of it.
        var begun: Date?
        if keychainOptIn("Trial storage") {
            Trial.erase()
            c.expect(Trial.started(), nil, "a Mac that has never run meetfacts has no trial")

            let started = Trial.startIfNeeded()
            begun = started
            c.expect(Trial.started() != nil, true, "opening the app starts it")
            c.expect(
                Trial.startIfNeeded(now: started.addingTimeInterval(86_400)), started,
                "and opening it again does not restart it")

            // The whole point of the keychain half: deleting the app takes the
            // support file with it and must not buy another thirty days.
            try? FileManager.default.removeItem(at: trialFile)
            c.expect(
                Trial.started(), started,
                "deleting the app leaves the keychain record, so a reinstall is not a fresh trial")
            c.expect(Trial.startIfNeeded(), started, "and the file is written back from it")
        }

        // The arithmetic needs no storage at all, so it runs either way, from a
        // fixed start rather than whatever `startIfNeeded` just wrote.
        let start = Date(timeIntervalSince1970: 1_700_000_000)
        c.expect(Trial.daysLeft(from: start, now: start), 30, "day zero has the whole trial")
        c.expect(
            Trial.daysLeft(from: start, now: start.addingTimeInterval(29 * 86_400)), 1,
            "the last day has one left")
        c.expect(
            Trial.daysLeft(from: start, now: start.addingTimeInterval(45 * 86_400)), 0,
            "and it floors at zero rather than counting backwards")

        print("\nEntitlement")
        // The licence side of this is checked against a stubbed Polar in the
        // `licence` section; here it is only the trial's half of the same
        // decision.
        c.expect(
            Entitlement.resolve(
                record: nil, trialStarted: start, now: start.addingTimeInterval(86_400)),
            .trial(daysLeft: 29), "inside the trial, with the days left")
        c.expect(
            Entitlement.resolve(
                record: nil, trialStarted: start, now: start.addingTimeInterval(40 * 86_400)),
            .free, "after it, the free tier — not a lockout")
        c.expect(
            Entitlement.resolve(
                record: grantedRecord(), trialStarted: start, now: SelfTest.t0),
            .pro, "a licence outranks an expired trial")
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

        // `OMLXKey.store` is a keychain item too — that is how a typed key
        // outranks the one in oMLX's own settings file.
        if keychainOptIn("\nOMLXKey") {
            print("\nOMLXKey")
            let omlxDir = URL(fileURLWithPath: NSTemporaryDirectory())
                .appendingPathComponent("meetfacts-omlx-\(UUID().uuidString)", isDirectory: true)
            try FileManager.default.createDirectory(at: omlxDir, withIntermediateDirectories: true)
            defer { try? FileManager.default.removeItem(at: omlxDir) }
            let settings = omlxDir.appendingPathComponent("settings.json")
            let restoreSettings = Self.setEnv("MEETFACTS_OMLX_SETTINGS", settings.path)
            let restoreService = Self.setEnv("MEETFACTS_OMLX_SERVICE", "com.meetfacts.Meetfacts.omlx.selftest")
            // No config file, so the host is the loopback default whatever
            // omlx_host the person running this has set.
            let restoreConfig = Self.setEnv("MEETFACTS_CONFIG", omlxDir.appendingPathComponent("config.json").path)
            defer {
                OMLXKey.store(nil)
                restoreSettings()
                restoreService()
                restoreConfig()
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
            c.expect(
                OMLXKey.current, "from-settings", "clearing it falls back rather than to nothing")

            // Every one of these is a reason to fall back quietly: the server may
            // not want a key at all, and failing here would break a working setup.
            try Data(#"{"auth":{}}"#.utf8).write(to: settings)
            c.expect(OMLXKey.current, nil, "a settings file with no key is not an error")
            try Data("not json".utf8).write(to: settings)
            c.expect(OMLXKey.current, nil, "and neither is one that does not parse")
        }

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
        // The update year now runs 365 days from the licence key's created_at,
        // computed here rather than read off a signed field.
        let licensed = MemoryVault()
        licensed.write(grantedRecord())
        let after = SelfTest.t0.addingTimeInterval(400 * 86_400)
        c.expect(
            LicenceStore.mayInstall(
                publishedOn: after, securityFix: false, now: SelfTest.t0, in: licensed),
            false, "a feature release past the update year is not offered")
        c.expect(
            LicenceStore.mayInstall(
                publishedOn: after, securityFix: true, now: SelfTest.t0, in: licensed),
            true, "a security fix always is")
        c.expect(
            LicenceStore.mayInstall(
                publishedOn: after, securityFix: false, now: SelfTest.t0, in: MemoryVault()),
            true, "and with no licence at all the free tier tracks the newest build")

        print("\nGates")
        // Every Pro feature routes through one predicate. Checking it here is
        // what makes "it is gated" a fact rather than a claim about call sites
        // nobody re-reads. Runs last, because it leaves this Mac unlicensed.
        //
        // `LicenceStore.entitlement` defaults to the keychain vault and reads
        // `Trial.started()`, so it needs both the keychain and the disposable
        // trial the storage block above wrote. The same decision is asserted
        // purely under `Entitlement` either way.
        if let begun {
            c.expect(
                LicenceStore.entitlement(now: begun.addingTimeInterval(40 * 86_400)), .free,
                "past the trial with no licence, this Mac is free")
            // Through the entitlement, because allowsPro reads the real clock and
            // this Mac is inside its trial right now — which is the correct
            // answer today and the wrong one to assert against.
            c.expect(
                LicenceStore.entitlement(now: begun.addingTimeInterval(40 * 86_400)).allowsPro,
                false, "and Pro is refused there")
        } else {
            print("LicenceStore.entitlement — skipped with Trial storage above, same reason.")
        }
        c.expect(
            ProFeature.allCases.map(\.rawValue).sorted(),
            ["autoName", "autoSummary", "calendar", "meetingAlerts", "summaries"],
            "the Pro list names the five things gated, as the app names them")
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
        // Read before the override is in place. The legacy copy is not read
        // at all: under an override nothing migrates from it (below), so
        // there is nothing a check needs from somebody's old voice prints.
        let live = SpeakerRegistry.url
        let before = try? Data(contentsOf: live)

        let path = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("meetfacts-registry-\(UUID().uuidString).json")
        let restoreSpeakers = Self.setEnv("MEETFACTS_SPEAKERS", path.path)
        defer {
            restoreSpeakers()
            try? FileManager.default.removeItem(at: path)
        }
        c.expect(SpeakerRegistry.migrationSource(), nil,
                 "a registry pointed elsewhere never copies the real voice prints into it")
        // An empty registry, written before the first read, as a second guard:
        // should `init()` ever migrate under an override again, it finds a
        // registry here and copies nothing.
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

        c.expect((try? Data(contentsOf: live)) == before, true, "the real registry is untouched")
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

    /// The meter's arithmetic. The recorders' taps are not reachable without
    /// a device; what they hand `AudioLevel` and how the bar scales it are.
    private func soundCheck(_ c: Checks) {
        print("\nAudioLevel")
        let format = AVAudioFormat(standardFormatWithSampleRate: 48_000, channels: 1)!
        let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 480)!
        buffer.frameLength = 480
        for i in 0..<480 { buffer.floatChannelData![0][i] = i.isMultiple(of: 2) ? 0.5 : -0.5 }
        let level = AudioLevel()
        c.expect(level.value, 0, "nothing measured reads as silence")
        level.push(buffer)
        c.expect(level.value, 0.5, "RMS of a ±0.5 square wave is 0.5")
        level.reset()
        c.expect(level.value, 0, "and a stopped recorder does not leave the last level showing")

        // A muted headset delivers exact zeros; a live mic never does.
        let zeros = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 480)!
        zeros.frameLength = 480
        for i in 0..<480 { zeros.floatChannelData![0][i] = 0 }
        level.push(zeros)
        c.expect(level.heardSignal, false, "digital zeros are not signal")
        zeros.floatChannelData![0][479] = 0.0001
        level.push(zeros)
        c.expect(level.heardSignal, true, "one sample of noise floor is")
        for i in 0..<480 { zeros.floatChannelData![0][i] = 0 }
        level.push(zeros)
        c.expect(level.heardSignal, true, "and stays heard when the mic goes quiet again")
        level.reset()
        c.expect(level.heardSignal, false, "until the recorder stops")

        print("\nSoundCheckView.meterFraction")
        c.expect(SoundCheckView.meterFraction(1), 1, "full scale fills the bar")
        c.expect(SoundCheckView.meterFraction(0), 0, "silence is an empty bar, not a crash on log(0)")
        c.expect(SoundCheckView.meterFraction(0.0005), 0, "below -60 dB stays empty")
        c.expect(
            SoundCheckView.meterFraction(0.05) > 0.5, true,
            "ordinary speech already shows past half the bar")
    }

    /// A mic restart keeps writing the same track: whatever device it lands on
    /// is converted to the track's format, and the time nothing was captured
    /// becomes silence so the rest still lines up with the system track.
    private func micRestart(_ c: Checks) throws {
        print("\nMicRecorder.convert")
        let track = AVAudioFormat(
            commonFormat: .pcmFormatFloat32, sampleRate: 48_000, channels: 1, interleaved: false)!
        let stereo = AVAudioFormat(
            commonFormat: .pcmFormatFloat32, sampleRate: 48_000, channels: 2, interleaved: false)!
        let input = AVAudioPCMBuffer(pcmFormat: stereo, frameCapacity: 4096)!
        input.frameLength = 4096
        for ch in 0..<2 {
            for i in 0..<4096 { input.floatChannelData![ch][i] = sin(Float(i) / 10) * 0.5 }
        }
        let oneShot = AVAudioPCMBuffer(pcmFormat: track, frameCapacity: 4096)!
        try AVAudioConverter(from: stereo, to: track)!.convert(to: oneShot, from: input)
        let block = try MicRecorder.convert(input, with: AVAudioConverter(from: stereo, to: track)!)!
        c.expect(block.frameLength, oneShot.frameLength, "same rate: as many frames as the old one-shot downmix")
        var maxDiff: Float = 0
        for i in 0..<Int(min(block.frameLength, oneShot.frameLength)) {
            maxDiff = max(maxDiff, abs(block.floatChannelData![0][i] - oneShot.floatChannelData![0][i]))
        }
        c.expect(maxDiff < 1e-6, true, "and the same samples")

        // A Bluetooth headset in call mode runs at 16–24 kHz; the track stays 48.
        let headset = AVAudioFormat(
            commonFormat: .pcmFormatFloat32, sampleRate: 24_000, channels: 1, interleaved: false)!
        let resampler = AVAudioConverter(from: headset, to: track)!
        let chunk = AVAudioPCMBuffer(pcmFormat: headset, frameCapacity: 1024)!
        chunk.frameLength = 1024
        for i in 0..<1024 { chunk.floatChannelData![0][i] = sin(Float(i) / 10) * 0.5 }
        var resampled: AVAudioFrameCount = 0
        for _ in 0..<20 { resampled += try MicRecorder.convert(chunk, with: resampler)?.frameLength ?? 0 }
        c.expect(
            abs(Int(resampled) - 40_960) < 256, true,
            "24 kHz device onto a 48 kHz track: twice the frames (got \(resampled) of 40960)")

        print("\nMicRecorder.padSilence")
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("meetfacts-pad-\(UUID().uuidString).caf")
        defer { try? FileManager.default.removeItem(at: url) }
        do {
            let file = try AVAudioFile(
                forWriting: url,
                settings: [
                    AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: 48_000.0,
                    AVNumberOfChannelsKey: 1, AVLinearPCMBitDepthKey: 16,
                    AVLinearPCMIsFloatKey: false, AVLinearPCMIsBigEndianKey: false,
                ],
                commonFormat: .pcmFormatFloat32, interleaved: false)
            let half = AVAudioPCMBuffer(pcmFormat: track, frameCapacity: 24_000)!
            half.frameLength = 24_000
            for i in 0..<24_000 { half.floatChannelData![0][i] = 0.25 }
            try file.write(from: half)
            c.expect(file.length, 24_000, "length counts the frames written so far")
            try MicRecorder.padSilence(file, to: 0.2)
            c.expect(file.length, 24_000, "padding to before the end writes nothing")
            try MicRecorder.padSilence(file, to: 2.5)
            c.expect(file.length, 120_000, "a 2 s gap becomes 2 s of silence, in 1 s chunks")
            try file.write(from: half)
        }
        let read = try AVAudioFile(forReading: url)
        c.expect(read.length, 144_000, "and the audio after it lands at 2.5 s")
        let back = AVAudioPCMBuffer(pcmFormat: read.processingFormat, frameCapacity: 144_000)!
        try read.read(into: back)
        c.expect(back.floatChannelData![0][60_000], 0, "the gap is silence")
        c.expect(abs(back.floatChannelData![0][130_000] - 0.25) < 0.001, true, "the audio after it is intact")
    }

    /// The monitor that tells the user, while it still matters, that a
    /// meeting is going unrecorded — and does not cry wolf doing it.
    private func health(_ c: Checks) throws {
        print("\nHealth")
        // Steps run on the main actor; the checks are made outside it.
        let steps: [(String, String, String)] = MainActor.assumeIsolated {
            nonisolated(unsafe) var alerts: [String] = []
            var out: [(String, String, String)] = []
            func note(_ actual: Any?, _ expected: Any?, _ label: String) {
                out.append(("\(actual.map { "\($0)" } ?? "nil")", "\(expected.map { "\($0)" } ?? "nil")", label))
            }
            let health = Health { title, _, urgent in alerts.append((urgent ? "!" : "✓") + title) }
            health.report("rec.mic.zeros", "Jabra is sending no signal")
            note(alerts, ["!Meetfacts — Jabra is sending no signal"], "a new problem alerts once")
            health.report("rec.mic.zeros", "Jabra is sending no signal")
            health.report("rec.mic.zeros", "Jabra Link 390 is sending no signal")
            note(alerts.count, 1, "the same problem again, even reworded, does not alert again")
            note(health.problems.first?.text, "Jabra Link 390 is sending no signal", "but the menu shows the new text")
            health.report("doctor.microphone", "microphone: denied")
            health.clear("rec.mic.zeros", resolved: "Jabra is sending sound again")
            health.clear("rec.mic.zeros", resolved: "again")
            note(alerts.count, 2, "clearing what is not raised says nothing")
            health.report("rec.system.stopped", "other apps' audio stopped recording")
            health.clearAll("rec.")
            note(health.problems.map(\.id), ["doctor.microphone"], "a stopped recording drops only its own problems")
            note(alerts.count, 3, "and does so silently")
            return out
        }
        for (actual, expected, label) in steps { c.expect(actual, expected, label) }

        print("\nPush.request")
        let topic = URL(string: "https://ntfy.example.org/monitoring")!
        let request = Push.request(title: "Meetfacts — mic", body: "läuft nicht", urgent: true, url: topic, token: "tk_1")!
        c.expect(request.url?.absoluteString, "https://ntfy.example.org/", "published as JSON to the server root")
        c.expect(request.value(forHTTPHeaderField: "Authorization"), "Bearer tk_1", "with the token as a bearer token")
        let json = try JSONSerialization.jsonObject(with: request.httpBody!) as? [String: Any]
        c.expect(json?["topic"] as? String, "monitoring", "the topic is the URL's last path component")
        c.expect(json?["title"] as? String, "Meetfacts — mic", "a title with a dash survives, unlike in a header")
        c.expect(Push.request(title: "", body: "", urgent: true, url: URL(string: "https://ntfy.example.org/")!, token: nil) == nil, true, "a URL without a topic is refused")

        print("\nHeartbeat")
        let beatURL = FileManager.default.temporaryDirectory.appendingPathComponent("meetfacts-beat-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: beatURL) }
        let at = Date(timeIntervalSince1970: 1_793_900_000)
        Heartbeat.write(.init(at: at, clean: false, recording: "2026.11.05-1402"), to: beatURL)
        let read = Heartbeat.read(from: beatURL)
        c.expect(read?.recording, "2026.11.05-1402", "a beat reads back")
        c.expect(Heartbeat.uncleanExit(read)?.contains("2026.11.05-1402"), true, "an unclean exit names the recording it cut")
        c.expect(Heartbeat.uncleanExit(.init(at: at, clean: true, recording: nil)), nil, "an orderly quit says nothing")
        c.expect(Heartbeat.uncleanExit(nil), nil, "nor does a first launch")

        print("\nRecordingSession.shortfalls")
        func shortfalls(_ d: TimeInterval, micHeard: Bool = true, missing: TimeInterval = 0, system: Bool = true, write: String? = nil) -> [String] {
            RecordingSession.shortfalls(duration: d, micHeard: micHeard, micMissing: missing, systemHeard: system, writeError: write)
        }
        c.expect(shortfalls(4337), [], "a whole meeting says nothing")
        c.expect(shortfalls(4337, micHeard: false).first?.contains("missing entirely"), true, "11.05: no mic at all is said plainly")
        c.expect(shortfalls(4733, missing: 1660).first, "Your side is missing for about 28 of 79 min.", "10.30: a mic that went to zeros mid-call")
        c.expect(shortfalls(4337, missing: 20), [], "a 20 s headset reconnect is not worth an alarm")
        c.expect(shortfalls(3377, system: false).count, 1, "09.24: the other side missing is said")
        c.expect(shortfalls(20, micHeard: false), [], "a recording stopped straight away says nothing")

        print("\nAudioLevel.zeroSeconds")
        let mono = AVAudioFormat(standardFormatWithSampleRate: 48_000, channels: 1)!
        let silent = AVAudioPCMBuffer(pcmFormat: mono, frameCapacity: 24_000)!
        silent.frameLength = 24_000
        silent.floatChannelData![0].update(repeating: 0, count: 24_000)
        let level = AudioLevel()
        level.push(silent)
        level.push(silent)
        c.expect(level.zeroSeconds, 1, "two half-second buffers of exact zeros count a second")
        c.expect(level.lastSignalUptime == nil, true, "and no signal yet")
        silent.floatChannelData![0][5] = 0.001
        level.push(silent)
        c.expect(level.lastSignalUptime != nil, true, "one sample of noise floor is signal")
        c.expect(level.zeroSeconds, 1, "and is not counted as zeros")

        print("\nMicRecorder.retryInterval")
        c.expect((0..<6).map { MicRecorder.retryInterval(afterFailures: $0) }, [3, 6, 12, 24, 30, 30], "a dead device is retried less and less often, never more than 30 s apart")

        print("\nMicRecorder.padSilence on the stereo system track")
        let stereoURL = FileManager.default.temporaryDirectory.appendingPathComponent("meetfacts-pad2-\(UUID().uuidString).caf")
        defer { try? FileManager.default.removeItem(at: stereoURL) }
        let interleaved = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 48_000, channels: 2, interleaved: true)!
        do {
            let file = try AVAudioFile(
                forWriting: stereoURL,
                settings: [AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: 48_000.0, AVNumberOfChannelsKey: 2,
                           AVLinearPCMBitDepthKey: 16, AVLinearPCMIsFloatKey: false, AVLinearPCMIsBigEndianKey: false],
                commonFormat: .pcmFormatFloat32, interleaved: true)
            let padded = try MicRecorder.padSilence(file, to: 1.5)
            c.expect(padded, 72_000, "pads the interleaved stereo format the tap delivers")
        }
        let back = try AVAudioFile(forReading: stereoURL, commonFormat: .pcmFormatFloat32, interleaved: true)
        let samples = AVAudioPCMBuffer(pcmFormat: interleaved, frameCapacity: 72_000)!
        try back.read(into: samples)
        var peak: Float = 0
        for i in 0..<144_000 { peak = max(peak, abs(samples.floatChannelData![0][i])) }
        c.expect(peak, 0, "and both channels are silence, not leftover memory")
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
        let restoreConfig = Self.setEnv("MEETFACTS_CONFIG", sandbox.appendingPathComponent("config.json").path)
        defer {
            restoreConfig()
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

    /// The consent record has to reach meta.json from both writers: the clean
    /// stop, and the rebuild after a crash, which knows only what is on disk.
    private func consent(_ c: Checks) throws {
        print("\nConsent")
        c.expect(Consent.Language.preferred(["de-DE", "en-GB"]), .deSie, "a German Mac asks in Sie")
        c.expect(Consent.Language.preferred(["fr-FR", "de-AT"]), .deSie, "the first language with wording wins")
        c.expect(Consent.Language.preferred(["fr-FR", "ja"]), .en, "otherwise English")
        // §4 word for word, so an accidental edit fails here; a deliberate one
        // (D11) changes both.
        let opening =
            "Bevor wir anfangen: Ich würde unser Gespräch gern aufnehmen, damit ich es später als Text "
            + "und Zusammenfassung nachlesen kann. Die Aufnahme bleibt bei mir und geht an niemanden weiter. "
        c.expect(Consent.Language.deSie.question, opening + "Sind Sie damit einverstanden?", "wording: Sie")
        c.expect(Consent.Language.deDu.question, opening + "Bist du einverstanden?", "wording: du")
        c.expect(
            Consent.Language.en.question,
            "Before we start: I’d like to record this conversation so I can read it back later as text "
                + "and a summary. The recording stays with me and isn’t shared with anyone. "
                + "Is that all right with you?",
            "wording: English")
        c.expect(Consent.Language.deSie.afterStart, "Die Aufnahme läuft – sind alle einverstanden?", "wording: after start, Sie")
        c.expect(Consent.Language.deDu.afterStart, "Die Aufnahme läuft – sind alle einverstanden?", "wording: after start, du")
        c.expect(Consent.Language.en.afterStart, "We’re recording now – is everyone OK with that?", "wording: after start, English")

        let root = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("meetfacts-consent-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let agreed = Date(timeIntervalSince1970: 1_790_000_000)
        let record = Consent.Record(confirmedAt: agreed, language: .deSie)

        // Never started, so no device is opened; stop() still writes meta.json.
        let session = try RecordingSession(root: root, consent: record)
        c.expect(
            FileManager.default.fileExists(
                atPath: session.dir.appendingPathComponent(Consent.fileName).path), true,
            "the record is on disk before any audio")
        let mode = try FileManager.default.attributesOfItem(atPath: session.dir.path)[.posixPermissions]
        c.expect((mode as? NSNumber)?.intValue, 0o700, "a session folder is readable by its owner only")
        session.stop()
        func consentIn(_ dir: URL) throws -> [String: String]? {
            let meta = try JSONSerialization.jsonObject(
                with: Data(contentsOf: dir.appendingPathComponent("meta.json"))) as? [String: Any]
            return meta?["consent"] as? [String: String]
        }
        let written = try consentIn(session.dir)
        c.expect(
            written?["confirmed_at"], ISO8601DateFormatter().string(from: agreed),
            "meta.json: consent.confirmed_at")
        c.expect(written?["language"], "de-Sie", "meta.json: consent.language")
        c.expect(written?["wording"], Consent.Language.deSie.question, "meta.json: consent.wording")

        // Interrupted mid-recording: audio, the record, no meta.json.
        try FileManager.default.removeItem(at: session.dir.appendingPathComponent("meta.json"))
        try Data(repeating: 7, count: 4096).write(to: session.dir.appendingPathComponent("mic.caf"))
        TranscriptionCoordinator.recoverMeta(in: session.dir)
        c.expect(try consentIn(session.dir), written, "a rebuilt meta.json keeps the consent")

        // Switched off (owner, 2026-10-10): every start path passes no record,
        // so no consent.json, and meta.json has no consent field from either writer.
        let plain = try RecordingSession(root: root, consent: nil)
        c.expect(
            FileManager.default.fileExists(
                atPath: plain.dir.appendingPathComponent(Consent.fileName).path), false,
            "off: a session starts without a consent record")
        plain.stop()
        func metaHasConsent(_ dir: URL) throws -> Bool? {
            let meta = try JSONSerialization.jsonObject(
                with: Data(contentsOf: dir.appendingPathComponent("meta.json"))) as? [String: Any]
            return meta.map { $0["consent"] != nil }
        }
        c.expect(try metaHasConsent(plain.dir), false, "off: meta.json has no consent field")
        try FileManager.default.removeItem(at: plain.dir.appendingPathComponent("meta.json"))
        try Data(repeating: 7, count: 4096).write(to: plain.dir.appendingPathComponent("mic.caf"))
        TranscriptionCoordinator.recoverMeta(in: plain.dir)
        c.expect(try metaHasConsent(plain.dir), false, "off: a rebuilt meta.json has no consent field")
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

        try SessionStore.rename(SessionStore.load(dir: dir), to: "Weekly Check-in")
        let loaded = SessionStore.load(dir: dir)
        let copied = SessionStore.transcriptMarkdown(for: loaded) ?? ""
        c.expect(
            copied.hasPrefix("# Weekly Check-in\n"), true,
            "copied transcript markdown uses the session's current title")
        c.expect(
            copied.contains("**[0:01] me:** hello"), true,
            "copied transcript markdown carries the speaker-labelled turns")
    }
}
