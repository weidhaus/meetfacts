import Foundation

/// Round 7, privacy: what leaves the Mac, and what other apps can see.
extension SelfTest {
    func r7Privacy(_ c: Checks) throws {
        pushTransport(c)
        pushText(c)
        try privacyManifest(c)
        try sessionFolders(c)
        try leftovers(c)
        try attendees(c)
        try consentWording(c)
        print("\nWhat other code is told")
        c.expect([OMLXEngine.session, Push.session].map { $0.configuration.urlCache?.diskCapacity ?? 0 }, [0, 0],
                 "oMLX and ntfy sessions cache nothing on disk (ephemeral)")
        c.expect(Push.session.delegate is OMLXEngine.RefusesRedirects, true,
                 "and a push follows no redirect to an address the rule never saw")
        let calendar = Bundle.main.infoDictionary?["NSCalendarsFullAccessUsageDescription"] as? String ?? ""
        c.expect(!calendar.contains("nothing leaves this Mac") && calendar.contains("summary server"), true,
                 "the calendar prompt says the title and names go to a summary server on another computer")
    }

    /// HTTPS anywhere; plain HTTP only to this Mac, the LAN or Tailscale.
    private func pushTransport(_ c: Checks) {
        print("\nPush transport")
        let allowed = [
            "https://ntfy.sh/alerts", "http://127.0.0.1/t", "http://127.8.9.10/t", "http://localhost:8080/t",
            "http://[::1]:8080/t", "http://10.1.2.3/t", "http://172.16.0.1/t", "http://172.31.255.255/t",
            "http://192.168.178.20/t", "http://100.64.0.1/t", "http://100.127.255.254/t", "http://nas/t",
            "http://NAS.local/t", "http://nas.local./t", "http://box.tail1234.ts.net/t", "http://[fd7a:115c:a1e0::1]/t",
            "http://[fc00::1]/t", "http://[::ffff:192.168.1.2]/t", "http://010.0.0.1/t",
        ]
        let refused = [
            "http://ntfy.sh/alerts", "http://8.8.8.8/t", "http://172.32.0.1/t", "http://172.15.255.255/t",
            "http://100.128.0.1/t", "http://100.63.255.255/t", "http://192.169.0.1/t", "http://[2001:db8::1]/t",
            "http://[fe80::1]/t", "http://[::ffff:8.8.8.8]/t", "http://134744072/t", "http://ts.net/t",
            "http://nas.local.example.com/t", "http://nas%2Eexample%2Ecom/t", "ftp://nas/t",
            "http://012.0.0.1/t", "http://10.0.0.1%20.example.com/t",
        ]
        c.expect(allowed.filter { !Push.allows(URL(string: $0)!) }, [],
                 "allowed: HTTPS, loopback (v4, v6), 10/8, 172.16/12, 192.168/16, 100.64/10, ULA, .local, .ts.net, one label")
        c.expect(refused.filter { Push.allows(URL(string: $0)!) }, [],
                 "refused: plain HTTP to a public name or address, however it is written")
        let numbers = ["http://2130706433/t", "http://127.1/t", "http://0x7f000001/t", "http://0x0a000001/t"]
        c.expect(numbers.filter { Push.allows(URL(string: $0)!) }, [],
                 "refused: an address written as one number, in short or in hex, even one this Mac's")
        c.expect(Push.request(title: "t", body: "b", urgent: true, url: URL(string: "http://ntfy.sh/alerts")!, token: "tk")
                    == nil, true, "and no request is ever built for one")
        c.expect(Push.request(title: "t", body: "b", urgent: true, url: URL(string: "http://nas.local/alerts")!, token: nil)?
                    .url?.absoluteString, "http://nas.local/", "while a local ntfy keeps working over plain HTTP")
        c.expect(Push.refusal(URL(string: "http://ntfy.sh/alerts")!).contains("https://"), true,
                 "a refused address is said in words that name the fix")
    }

    /// The menu names the meeting and the mic; the phone hears only the kind of problem.
    private func pushText(_ c: Checks) {
        print("\nPush text")
        let alerts: [Health.Alert] = MainActor.assumeIsolated {
            var out: [Health.Alert] = []
            var clock = Date(timeIntervalSince1970: 1_800_000_000)
            let health = Health(deferring: { _ in false }, now: { clock }) { out.append($0) }
            health.report("rec.mic.stopped", "Jabra Evolve2 stopped sending audio — you’re not being recorded",
                          detail: "Nothing has come from Jabra Evolve2 for over 10 seconds.")
            health.report("doctor.recordings folder", "Recordings folder isn’t working",
                          detail: "~/Recordings/Board offsite is not writable.")
            clock.addTimeInterval(120)
            health.clear("rec.mic.stopped", resolved: "Jabra Evolve2 is recording again")
            return out
        }
        c.expect(alerts.map(\.push), [
            "Microphone not recording", "Check failed: recordings folder", "Resolved: Microphone not recording",
        ], "pushes carry the kind of problem")
        c.expect(alerts.filter { ($0.push + Push.title(urgent: $0.urgent)).contains("Jabra") || $0.push.contains("Board") },
                 [], "never the microphone's name or anything from the menu's text")
        c.expect(alerts.first?.title.contains("Jabra"), true, "while the Mac's own notification keeps its words")
        c.expect([Push.title(urgent: true), Push.title(urgent: false)], ["Meetfacts needs attention", "Meetfacts"],
                 "every push is titled Meetfacts")
    }

    private func privacyManifest(_ c: Checks) throws {
        print("\nPrivacyInfo.xcprivacy")
        let data = Install.privacyManifest ?? Data()
        let plist = (try? PropertyListSerialization.propertyList(from: data, format: nil)) as? [String: Any] ?? [:]
        c.expect(plist["NSPrivacyTracking"] as? Bool, false, "this build carries it: no tracking")
        c.expect((plist["NSPrivacyTrackingDomains"] as? [String])?.isEmpty, true, "and no tracking domains")
        let reasons = (plist["NSPrivacyAccessedAPITypes"] as? [[String: Any]] ?? []).reduce(into: [String: [String]]()) {
            $0[$1["NSPrivacyAccessedAPIType"] as? String ?? ""] = $1["NSPrivacyAccessedAPITypeReasons"] as? [String]
        }
        c.expect(reasons, [
            "NSPrivacyAccessedAPICategoryUserDefaults": ["CA92.1"],
            "NSPrivacyAccessedAPICategoryFileTimestamp": ["C617.1", "3B52.1"],
            "NSPrivacyAccessedAPICategorySystemBootTime": ["35F9.1"],
            "NSPrivacyAccessedAPICategoryDiskSpace": ["E174.1", "85F4.1"],
        ], "the required-reason APIs it uses, each with its reason")
        let resources = FileManager.default.temporaryDirectory.appendingPathComponent("meetfacts-r7-res-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: resources, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: resources) }
        c.expect(Install.writePrivacyManifest(into: resources), true, "the bundle step writes it")
        c.expect(try? Data(contentsOf: resources.appendingPathComponent("PrivacyInfo.xcprivacy")), data,
                 "into Resources, as the binary carries it")
    }

    /// Older session folders were 0755; listing or opening one makes it 0700.
    private func sessionFolders(_ c: Checks) throws {
        print("\nSession folders")
        let fm = FileManager.default
        let base = fm.temporaryDirectory.appendingPathComponent("meetfacts-r7-perm-\(UUID().uuidString)")
        let root = base.appendingPathComponent("Recordings"), outside = base.appendingPathComponent("outside")
        defer { try? fm.removeItem(at: base) }
        let old = root.appendingPathComponent("2026.03.04-0910"), other = root.appendingPathComponent("Notes")
        for dir in [root, old, other, outside] {
            try fm.createDirectory(at: dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o755])
        }
        try Data("{}".utf8).write(to: old.appendingPathComponent("meta.json"))
        try fm.createSymbolicLink(at: root.appendingPathComponent("2026.03.04-1000"), withDestinationURL: outside)
        func mode(_ url: URL) -> Int { (try? fm.attributesOfItem(atPath: url.path)[.posixPermissions] as? Int) ?? -1 }
        _ = SessionStore.list(root: root)
        c.expect(mode(old), 0o700, "an old session folder is owner-only once listed")
        c.expect([mode(root), mode(other), mode(outside)], [0o755, 0o755, 0o755],
                 "never the recordings folder, a folder that is no session, or what a link points at")
        try fm.setAttributes([.posixPermissions: 0o750], ofItemAtPath: old.path)
        _ = SessionStore.load(dir: old)
        c.expect(mode(old), 0o700, "and once opened")
    }

    /// licence.txt, unread since Polar decides Pro: gone at launch, and in Uninstall's plan.
    private func leftovers(_ c: Checks) throws {
        print("\nLeftovers")
        let fm = FileManager.default
        let scratch = fm.temporaryDirectory.appendingPathComponent("meetfacts-r7-home-\(UUID().uuidString)")
        try fm.createDirectory(at: scratch, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: scratch) }
        // Links resolved, as `Uninstall.live` resolves the real home.
        let home = URL(fileURLWithPath: Uninstall.real(scratch.path) ?? scratch.path, isDirectory: true)
        let support = home.appendingPathComponent("Library/Application Support/Meetfacts")
        try fm.createDirectory(at: support, withIntermediateDirectories: true)
        for name in ["licence.txt", "trial"] { try Data("x".utf8).write(to: support.appendingPathComponent(name)) }
        Uninstall.removeLeftovers(home: home)
        c.expect(["licence.txt", "trial"].map { fm.fileExists(atPath: support.appendingPathComponent($0).path) },
                 [false, true], "the old licence file goes at launch; the trial stays")
        let settings = home.appendingPathComponent(".config/meetfacts")
        try fm.createDirectory(at: settings, withIntermediateDirectories: true)
        let broken = settings.appendingPathComponent("config.json.broken-2026-11-07-120000")
        let voices = support.appendingPathComponent("speakers.json.corrupt-2026-11-07-120000")
        for url in [broken, voices] { try Data("x".utf8).write(to: url) }
        let plan = Uninstall.plan(home: home, uid: 501, app: nil, protected: [])
        let licence = home.path + "/Library/Application Support/Meetfacts/licence.txt"
        c.expect(plan.paths.contains(licence) && plan.allows(licence), true, "and Uninstall removes it too")
        c.expect([plan.paths.contains(broken.path) && plan.allows(broken.path), plan.allows(voices.path)], [true, false],
                 "a copy of settings that couldn’t be read goes, token and all; one of the voices stays, as they do")
        Uninstall.removeFiles(plan, fileManager: fm)
        c.expect([broken, voices].map { fm.fileExists(atPath: $0.path) }, [false, true], "and that is what Uninstall does")
        c.expect(Uninstall.kept(recordings: home.appendingPathComponent("Recordings"), earlier: 0, voiceNotes: nil,
                                licence: false, unreadableVoices: true).contains { $0.contains("couldn’t read") },
                 true, "the confirmation lists it under what stays")
    }

    /// New meeting.json files keep no email address; old ones still read.
    private func attendees(_ c: Checks) throws {
        print("\nAttendees")
        let encoded = try JSONEncoder().encode(MeetingContext.Attendee(name: "Jane Doe", isOrganizer: true))
        c.expect(String(decoding: encoded, as: UTF8.self).contains("email"), false, "no email address is written")
        let old = Data(#"{"name":"Jane Doe","email":"jane@example.com","isOrganizer":false}"#.utf8)
        c.expect(try? JSONDecoder().decode(MeetingContext.Attendee.self, from: old),
                 MeetingContext.Attendee(name: "Jane Doe", isOrganizer: false), "an older meeting.json still reads")
        c.expect(CalendarLookup.nameless(URL(string: "mailto:jane.doe@example.com")!), "jane.doe",
                 "an invitee without a name is labelled by what precedes the @")
    }

    private func consentWording(_ c: Checks) throws {
        print("\nConsent wording")
        let remote = Consent.Language.allCases.map { $0.question(elsewhere: true) }
        c.expect(remote.filter { $0.contains("niemanden") || $0.contains("isn’t shared") }, [],
                 "with a summary server elsewhere, nobody is told the recording goes nowhere")
        c.expect(remote.allSatisfy { $0.contains("Server") || $0.contains("server") }, true, "they are told where the transcript goes")
        c.expect(Consent.Language.allCases.map { $0.question(elsewhere: false) }, Consent.Language.allCases.map(\.question),
                 "on this Mac, the wording stays as it was")
        let record = Consent.Record(confirmedAt: Date(), language: .en, summaryElsewhere: true)
        c.expect(record.json["wording"], Consent.Language.en.question(elsewhere: true), "the record keeps what was asked")
        // Live once the data side reads a broken config.json as unreadable.
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("meetfacts-r7-cfg-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        try Data("{\"consent_enabled\": fal".utf8).write(to: dir.appendingPathComponent("config.json"))
        let restore = Self.setEnv("MEETFACTS_CONFIG", dir.appendingPathComponent("config.json").path)
        defer { restore() }
        c.expect([Config.isUnreadable(), Consent.isEnabled], [true, true], "settings that can't be read ask first (fails closed)")
    }
}
