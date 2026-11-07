import Foundation

/// Round 7, privacy: what leaves the Mac, and what other apps can see.
extension SelfTest {
    func r7Privacy(_ c: Checks) throws {
        try privacyManifest(c)
        try sessionFolders(c)
        try leftovers(c)
        try attendees(c)
        try consentWording(c)
        print("\nWhat other code is told")
        c.expect(OMLXEngine.session.configuration.urlCache?.diskCapacity ?? 0, 0,
                 "the oMLX session caches nothing on disk (ephemeral)")
        let calendar = Bundle.main.infoDictionary?["NSCalendarsFullAccessUsageDescription"] as? String ?? ""
        c.expect(!calendar.contains("nothing leaves this Mac") && calendar.contains("summary server"), true,
                 "the calendar prompt says the title and names go to a summary server on another computer")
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
                 "a copy of settings that couldn’t be read goes; one of the voices stays, as they do")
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
