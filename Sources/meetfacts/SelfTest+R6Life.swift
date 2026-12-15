import AppKit
import Foundation

/// Round 6, lifecycle: a failed update, the comeback, the disk-image copy,
/// the resumable welcome, the model download's words, and Uninstall — run
/// in a scratch home only, refusals included.
extension SelfTest {
    func r6Life(_ c: Checks) throws {
        print("\nRound 6 · lifecycle")
        updateAttempt(c)
        try updateAttemptFile(c)
        updaterDelegate(c)
        comeback(c)
        appLocation(c)
        try welcome(c)
        updateMenu(c)
        downloadWords(c)
        try uninstallPlan(c)
        try uninstallRun(c)
        try uninstallWhileRecording(c)
    }

    private func updateAttempt(_ c: Checks) {
        let now = Date(timeIntervalSince1970: 2_000_000_000)
        let attempt = UpdateAttempt(
            version: "1.2.14", build: "24", download: URL(string: "https://updates.meetfacts.com/Meetfacts-1.2.14.dmg"),
            notes: "<ul><li>Uninstall Meetfacts…</li><li>What&apos;s new &amp; more</li></ul>", notesFormat: nil, at: now)
        func verdict(_ a: UpdateAttempt?, _ build: String, after: TimeInterval = 60) -> UpdateAttempt.Verdict {
            UpdateAttempt.verdict(a, runningBuild: build, now: now.addingTimeInterval(after))
        }
        c.expect(verdict(nil, "23"), .none, "no attempt, nothing to say")
        c.expect(verdict(attempt, "23"), .announce, "still the old build a minute later: said once")
        var said = attempt
        said.announced = true
        c.expect(verdict(said, "23"), .show, "said already: the menu row only")
        c.expect(verdict(attempt, "23", after: UpdateAttempt.freshFor + 1), .clear, "a day on, old news")
        c.expect(verdict(attempt, "23", after: -60), .clear, "a clock set back is not news either")
        c.expect(verdict(attempt, "24"), .whatsNew, "the build it installed shows what is new")
        c.expect(verdict(attempt, "24", after: 30 * 86_400), .whatsNew, "however long after")
        var bare = attempt
        bare.notes = nil
        c.expect(verdict(bare, "24"), .clear, "with no notes there is nothing to show")
        c.expect(verdict(attempt, "25"), .clear, "a build past it forgets it")
        c.expect(verdict(attempt, "9"), .announce, "builds compare as numbers, not text")

        c.expect(UpdateAttempt.whatsNew(attempt.notes, format: nil), "• Uninstall Meetfacts…\n• What's new & more",
                 "HTML notes become plain lines, tags dropped rather than loaded")
        c.expect(UpdateAttempt.whatsNew("<h2>Fixed</h2><p>One<br>Two</p><img src=\"https://x/y.png\">", format: "html"),
                 "Fixed\n\nOne\nTwo", "headings, paragraphs and breaks; an image is never fetched")
        c.expect(UpdateAttempt.whatsNew("## Fixed\n\n- **One**\n- Two", format: "markdown"), "Fixed\n\n• One\n• Two",
                 "Markdown notes likewise")
        c.expect(UpdateAttempt.whatsNew("Just text.", format: "plain-text"), "Just text.", "plain text as it is")

        c.expect(attempt.safeDownload?.absoluteString, "https://updates.meetfacts.com/Meetfacts-1.2.14.dmg",
                 "the appcast's https download is offered")
        for unsafe in ["http://updates.meetfacts.com/M.dmg", "file:///Applications/Calculator.app", "https:relative"] {
            var edited = attempt
            edited.download = URL(string: unsafe)
            c.expect(edited.safeDownload, nil, "\(unsafe) is not opened")
            c.expect(edited.detail.contains("try again"), true, "and the row offers a check instead")
        }
        c.expect(attempt.title, "Meetfacts couldn’t install 1.2.14", "the notification's title")
        c.expect(attempt.detail,
                 "Something on this Mac stopped the update. Click to download it, then drag Meetfacts into Applications.",
                 "and what to do")

        // An update staged for the quit is written down as the quit happens.
        c.expect(Updater.attemptOnQuit(nil, now: now, uninstalled: false), nil, "nothing staged, nothing written")
        c.expect(Updater.attemptOnQuit(attempt, now: now.addingTimeInterval(9_000), uninstalled: false)?.at,
                 now.addingTimeInterval(9_000), "a staged update is stamped with the quit, when it installs")
        c.expect(Updater.attemptOnQuit(attempt, now: now, uninstalled: true), nil, "not after Uninstall")
        c.expect(Updater.attemptOnQuit(attempt, now: now, sessionEnding: true, uninstalled: false), nil,
                 "nor at a logout or shutdown, which may cut the installer off: Sparkle resumes it, and the next "
                    + "launch must not call that a failed update")
    }

    private func updateAttemptFile(_ c: Checks) throws {
        try scratchFolder("attempt") { dir in
            let url = dir.appendingPathComponent("Caches/update-attempt.json")
            let attempt = UpdateAttempt(version: "1.2.14", build: "24", download: nil, notes: "n", notesFormat: "plain-text",
                                        at: Date(timeIntervalSince1970: 2_000_000_000))
            attempt.write(to: url)
            c.expect(UpdateAttempt.read(at: url), attempt, "an attempt reads back as written")
            UpdateAttempt.clear(at: url)
            c.expect(UpdateAttempt.read(at: url), nil, "and is gone once cleared")
            Uninstall.done = true
            attempt.write(to: url)
            let beat = dir.appendingPathComponent("heartbeat.json")
            Heartbeat.write(.init(at: Date(), clean: true), to: beat)
            Uninstall.done = false
            c.expect(FileManager.default.fileExists(atPath: url.path), false, "after Uninstall no attempt is written")
            c.expect(FileManager.default.fileExists(atPath: beat.path), false,
                     "nor a heartbeat, whoever writes it — the minute's beat as much as the quit")
        }
        c.expect(UpdateAttempt.url.path.hasSuffix("Library/Caches/com.meetfacts.Meetfacts/update-attempt.json"), true,
                 "kept in the app's own Caches folder, which Uninstall removes")
    }

    private func updaterDelegate(_ c: Checks) {
        for selector in [
            "updater:willInstallUpdate:", "updater:willInstallUpdateOnQuit:immediateInstallationBlock:",
            "updater:shouldPostponeRelaunchForUpdate:untilInvokingBlock:", "supportsGentleScheduledUpdateReminders",
            "standardUserDriverShouldHandleShowingScheduledUpdate:andInImmediateFocus:",
            "standardUserDriverWillHandleShowingUpdate:forUpdate:state:",
            "standardUserDriverDidReceiveUserAttentionForUpdate:",
        ] {
            c.expect(Updater.instancesRespond(to: NSSelectorFromString(selector)), true, "Updater answers \(selector)")
        }
        let gentle = MainActor.assumeIsolated { Updater.shared.supportsGentleScheduledUpdateReminders }
        c.expect(gentle, true, "gentle reminders: a scheduled update's window never opens behind other windows")
        c.expect(Bundle.main.infoDictionary?["SUEnableAutomaticChecks"] as? Bool, true,
                 "automatic checks are on in Info.plist, so Sparkle never asks at the second launch")
    }

    /// The installer check, run for real: a process laid out as Sparkle 2
    /// starts `Autoupdate` (`<path>/Autoupdate <host bundle id> <home> <user>`),
    /// once for HoldFn and once for Meetfacts. Only Meetfacts' counts (meetfacts#74).
    private func installerMatch(_ c: Checks) {
        let fm = FileManager.default
        let dir = fm.temporaryDirectory.appendingPathComponent("meetfacts-autoupdate-\(UUID().uuidString)")
        defer { try? fm.removeItem(at: dir) }
        // A script named Autoupdate, run with Sparkle's arguments, so argv
        // reads "/bin/sh <dir>/Autoupdate <bundle id> <home> <user>".
        let fake = dir.appendingPathComponent("Autoupdate")
        guard (try? fm.createDirectory(at: dir, withIntermediateDirectories: true)) != nil,
            (try? "#!/bin/sh\n/bin/sleep 20\nexit 0\n".write(to: fake, atomically: true, encoding: .utf8)) != nil,
            (try? fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: fake.path)) != nil
        else { return c.expect(false, true, "a stand-in installer could be made") }
        var started: [Process] = []
        defer { started.forEach { $0.terminate() } }
        func installer(for id: String) {
            let task = Process()
            task.executableURL = fake
            task.arguments = [id, "/Users/x", "x"]
            if (try? task.run()) != nil { started.append(task) }
            Thread.sleep(forTimeInterval: 0.3)
        }
        // Made-up ids: a real installer waiting for its app to quit, as
        // Sparkle's does with an update pending, must not count here.
        let mine = "com.example.Mine"
        func found() -> Bool {
            let check = Process()
            check.executableURL = URL(fileURLWithPath: "/bin/sh")
            check.arguments = ["-c", "\(Updater.installerRunning(for: mine)) >/dev/null"]
            guard (try? check.run()) != nil else { return false }
            check.waitUntilExit()
            return check.terminationStatus == 0
        }
        var seen = [found()]
        installer(for: "com.example.Other")
        seen.append(found())
        installer(for: mine)
        seen.append(found())
        c.expect(seen, [false, false, true],
                 "no installer: none; HoldFn's installer is not Meetfacts'; Meetfacts' own is found")
    }

    private func comeback(_ c: Checks) {
        let handOff = Updater.comeback(agent: true, after: 2, waitForInstall: false, uid: 501, pid: 77,
                                       bundle: "/Applications/Meetfacts.app", build: "24")
        c.expect(handOff[2], #"/bin/sleep 2; i=0; while /bin/kill -0 "$1" 2>/dev/null && [ "$i" -lt 30 ]; do /bin/sleep 1; "#
                    + #"i=$((i+1)); done; /bin/kill -0 "$1" 2>/dev/null || { /bin/launchctl kickstart gui/501/com.meetfacts.Meetfacts; }; "#
                    + "/bin/launchctl remove com.meetfacts.Meetfacts.relaunch",
                 "a hand-off (Finder, a relaunched copy): a kickstart 2 s on, once this copy is gone — no install waited for")
        let agent = Updater.comeback(agent: true, after: 2, waitForInstall: true, uid: 501, pid: 77,
                                     bundle: "/Applications/Meetfacts.app", build: "24")
        c.expect(agent[2].hasPrefix("/bin/sleep 2; ") && agent[2].contains("/bin/launchctl kickstart gui/501/com.meetfacts.Meetfacts; }")
                 && !agent[2].contains("open -g"), true, "Sparkle's relaunch, with the agent: a kickstart, once the install is done")
        c.expect(agent[2].contains(#"/usr/bin/pgrep -f '[A]utoupdate com\.meetfacts\.Meetfacts ' >/dev/null"#)
                 && agent[2].contains(#"[ "$gone" -ge 2 ] && break"#),
                 true, "done means Meetfacts' own Sparkle installer is gone (seen twice), so a refused install is back in seconds")
        installerMatch(c)
        let odd = "/Users/x/My \"Apps\"; rm -rf ~/Meetfacts.app"
        let open = Updater.comeback(agent: false, after: 60, waitForInstall: true, uid: 501, pid: 77, bundle: odd,
                                    build: "24; reboot")
        c.expect(Array(open.suffix(4)), ["sh", "77", odd, "24; reboot"],
                 "without it: the pid, the bundle and this build are arguments")
        c.expect(open[2].contains(odd) || open[2].contains("rm -rf") || open[2].contains("reboot"), false,
                 "never part of the script")
        c.expect(open[2].contains(#"/usr/bin/open -g "$2""#), true, "it opens the bundle with Launch Services")
        c.expect(open[2].contains(#"[ "$i" -lt 30 ]"#), true, "after waiting 30 s at most for this copy to go")
        c.expect(open[2].contains(#"/bin/kill -0 "$1" 2>/dev/null || { /bin/sleep 3; gone=0; while"#), true,
                 "and opens nothing if it never went: a quit refused must not reopen after a quit meant")
        c.expect(open[2].contains(#"[ "$i" -lt 60 ]"#)
                 && open[2].contains(#"plutil -extract CFBundleVersion raw -o - "$2/Contents/Info.plist" 2>/dev/null) || v=;"#)
                 && open[2].contains(#"[ -n "$v" ] && [ "$v" != "$3" ] && break"#), true,
                 "nor while the install is still going: it waits for another build in the bundle, two minutes at most")
        c.expect(open[2].hasSuffix("/bin/launchctl remove com.meetfacts.Meetfacts.relaunch"), true,
                 "then removes itself")
    }

    private func appLocation(_ c: Checks) {
        c.expect(AppLocation.isTemporary(path: "/Volumes/Meetfacts/Meetfacts.app", readOnlyVolume: true), true,
                 "a copy on its disk image is temporary")
        c.expect(AppLocation.isTemporary(
            path: "/private/var/folders/x/T/AppTranslocation/ABC/d/Meetfacts.app", readOnlyVolume: false), true,
                 "so is a translocated one")
        c.expect(AppLocation.isTemporary(path: "/Applications/Meetfacts.app", readOnlyVolume: false), false,
                 "Applications is not")
        let buttons = MainActor.assumeIsolated { AppLocation.alert().buttons.map { $0.title } }
        c.expect(buttons, ["Quit Meetfacts", "Keep Running"], "the alert quits, or keeps it running")
        c.expect(LoginItem.MoveFirst().localizedDescription, "Move Meetfacts to Applications first, then turn this on.",
                 "and no login item is written for that copy")
    }

    private func welcome(_ c: Checks) throws {
        typealias Page = OnboardingView.Page
        c.expect(Page.allCases.allSatisfy { Page.named($0.key) == $0 }, true, "every page is kept by name")
        c.expect(Page.named("somewhere"), nil, "a name this version does not know starts over")
        c.expect(OnboardingView.trialLine(30), "Pro features are free for 30 days.", "the welcome names the trial")
        c.expect(OnboardingView.trialLine(12), "Pro features are free for 12 more days.", "and what is left of it")
        c.expect(OnboardingView.trialLine(1), "Pro features are free for 1 more day.", "one day")
        c.expect(OnboardingView.trialLine(nil), nil, "and nothing once it is over, or licensed")
        try scratchFolder("welcome") { dir in
            let restore = Self.setEnv("MEETFACTS_CONFIG", dir.appendingPathComponent("config.json").path)
            let models = Self.setEnv("MEETFACTS_MODELS", dir.appendingPathComponent("Models").path)
            defer {
                restore()
                models()
            }
            let needed = { MainActor.assumeIsolated { OnboardingWindow.isNeeded } }
            c.expect(needed(), true, "a first run without the speech model needs the welcome")
            try Config.set(OnboardingWindow.stepKey, to: Page.models.key)
            c.expect(MainActor.assumeIsolated { OnboardingWindow.reached }, .models, "left on a page, it opens there again")
            try Config.set("onboarded", to: true)
            c.expect(needed(), false, "only Done finishes it")
            try Config.remove("onboarded")
            c.expect(needed(), true, "closed before Done, it is still needed")
            c.expect(OnboardingView.settingsProblem(unreadable: Config.isUnreadable()), nil, "settings that read: the welcome says nothing of them")
            try Data("{\"onboarded\": tr".utf8).write(to: dir.appendingPathComponent("config.json"))
            let problem = OnboardingView.settingsProblem(unreadable: Config.isUnreadable()) ?? ""
            c.expect(problem.contains("can’t read its settings file") && problem.hasSuffix("opens at every launch."), true,
                     "settings that can't be read: the welcome says why it will open at every launch")
        }
    }

    private func updateMenu(_ c: Checks) {
        let rows: [String] = MainActor.assumeIsolated {
            let menu = MenuBarController(statusBar: nil)
            @MainActor func item(_ prefix: String) -> NSMenuItem? { menu.menu.items.first { $0.title.hasPrefix(prefix) } }
            var out: [String] = []
            out.append("\(item("Check for Updates")?.isHidden == false)")
            menu.setUpdateAvailable("1.2.14")
            out.append(item("Update to Meetfacts 1.2.14…")?.isEnabled == true ? "available" : "-")
            menu.setUpdatePostponed("1.2.14")
            let held = item("Meetfacts 1.2.14 installs")
            out.append(held.map { "\($0.title)|\($0.isEnabled)" } ?? "-")
            menu.setUpdatePostponed(nil)
            out.append(item("Update to Meetfacts 1.2.14…")?.isEnabled == true ? "available" : "-")
            out.append("\(item("Finish Setting Up")?.isHidden ?? false)")
            menu.setUpdateFailed(UpdateAttempt(
                version: "1.2.14", build: "24", download: URL(string: "https://u.example/M.dmg"), at: Date()))
            let failed = item("Meetfacts couldn’t install")
            out.append(failed.map { "\($0.isHidden)|\($0.subtitle ?? "")|\($0.image != nil)" } ?? "-")
            out.append("\(MenuBarController.mixedSections(in: menu.menu))")
            menu.setUpdateFailed(nil)
            out.append("\(menu.menu.items.contains { $0.title.hasPrefix("Meetfacts couldn’t install") && !$0.isHidden })")
            return out
        }
        c.expect(rows[0], "true", "Check for Updates… is always in the menu")
        c.expect(rows[1], "available", "an update found replaces it")
        c.expect(rows[2], "Meetfacts 1.2.14 installs when this recording stops|false",
                 "held for a recording, the menu says so instead of offering the install again")
        c.expect(rows[3], "available", "and goes back once the update goes ahead")
        c.expect(rows[4], "true", "Finish Setting Up Meetfacts… hides while nothing can open it")
        c.expect(rows[5], "false|Something on this Mac stopped the update. Click to download it, then drag Meetfacts "
                 + "into Applications.|true", "a failed update has its row, with what to do")
        c.expect(rows[6], "[]", "alongside the other alerts, every one with its sign")
        c.expect(rows[7], "false", "gone once taken")
        c.expect(MenuBarController.postponedTitle(""), "The update installs when this recording stops",
                 "without a version, still a sentence")
    }

    private func downloadWords(_ c: Checks) {
        func nested(_ inner: NSError) -> NSError {
            NSError(domain: NSURLErrorDomain, code: NSURLErrorUnknown, userInfo: [NSUnderlyingErrorKey: inner])
        }
        c.expect(DownloadTrouble.of(URLError(.notConnectedToInternet)), .offline, "offline is offline")
        c.expect(DownloadTrouble.of(URLError(.networkConnectionLost)), .offline, "so is a dropped connection")
        c.expect(DownloadTrouble.of(URLError(.dataNotAllowed)), .offline, "and data not allowed")
        for (code, name) in [(URLError.Code.timedOut, "a timeout"), (.cannotConnectToHost, "a refused connection"),
                             (.cannotFindHost, "a name not found")] {
            c.expect(DownloadTrouble.of(nested(URLError(code) as NSError)), .noAnswer,
                     "\(name) is Hugging Face not answering, not this Mac offline: no route change will come for it")
        }
        c.expect(DownloadTrouble.of(nested(NSError(domain: NSPOSIXErrorDomain, code: Int(ENOSPC)))), .diskFull,
                 "a full disk, under whatever wraps it")
        c.expect(DownloadTrouble.of(CocoaError(.fileWriteOutOfSpace)), .diskFull, "as the file manager says it")
        c.expect(DownloadTrouble.of(CocoaError(.fileWriteNoPermission)), .notAllowed, "a folder macOS will not write")
        c.expect(DownloadTrouble.of(URLError(.badServerResponse)), nil, "anything else keeps its own words")
        let model = LocalModel.parakeetV3
        let offline = ModelInstaller.sentence(LocalModelProblem.cannotDownload(model, .offline))
        c.expect(offline, "This Mac is offline. Connect it to the internet, then try again.",
                 "offline in one plain sentence, not the transfer's words")
        c.expect(ModelInstaller.sentence(LocalModelProblem.cannotDownload(model, .noAnswer)),
                 "Hugging Face didn’t answer. Try again in a moment.", "no answer: said as that")
        let full = ModelInstaller.sentence(LocalModelProblem.cannotDownload(model, .diskFull))
        c.expect(full.hasPrefix("There is not enough free space on this Mac for the Parakeet") && full.contains("GB"),
                 true, "a full disk says how much room it needs")
        c.expect(DownloadTrouble.fits(model, available: LocalModelDownload.size(of: model) * 3), true,
                 "room for the files and the import's copy fits")
        c.expect(DownloadTrouble.fits(model, available: LocalModelDownload.size(of: model) * 3 / 2), false,
                 "room for the files alone does not: the import copies them")

        let waits = { (error: Error, asked: Bool, retried: Bool) in
            ModelInstaller.waitsForNetwork(error, asked: asked, retried: retried)
        }
        let cut = LocalModelProblem.cannotDownload(model, .offline)
        c.expect(waits(cut, true, false), true, "the welcome window's download goes again once back online")
        c.expect(waits(cut, true, true), false, "once")
        c.expect(waits(cut, false, false), false, "one started in Settings is the person's to try again")
        c.expect(waits(LocalModelProblem.cannotDownload(model, .diskFull), true, false), false,
                 "a full disk is not fixed by the network")
        c.expect(waits(LocalModelProblem.cannotDownload(model, .noAnswer), true, false), false,
                 "nor a Hugging Face that did not answer, which no return online would retry")
        var network = NetworkReturn()
        c.expect([true, false, false, true, true].map { network.update(online: $0) }, [false, false, false, true, false],
                 "only a return from offline is news, not every change of route")

        // The real download, against a port nobody answers: the words above.
        guard let server = LoopbackHTTP.start() else { return c.expect(false, true, "a loopback listener") }
        let base = URL(string: server.base)!
        server.stop()
        let store = LocalModelStore(root: FileManager.default.temporaryDirectory
            .appendingPathComponent("meetfacts-offline-\(UUID().uuidString)"))
        defer { try? FileManager.default.removeItem(at: store.root) }
        let failed: Error? = {
            do {
                _ = try runBlocking { try await LocalModelDownload(base: base, nearby: nil).install(.diarization, into: store) }
                return nil
            } catch {
                return error
            }
        }()
        c.expect(failed as? LocalModelProblem, .cannotDownload(.diarization, .noAnswer),
                 "a server that cannot be reached, from a Mac that is online, is a server not answering")
    }

    // MARK: - Uninstall

    /// A home of its own, symlinks resolved, as `Uninstall.live` resolves the real one.
    private func scratchHome(_ body: (URL) throws -> Void) throws {
        try scratchFolder("home") { dir in
            let home = URL(fileURLWithPath: Uninstall.real(dir.path) ?? dir.path, isDirectory: true)
            try body(home)
        }
    }

    private func scratchFolder(_ name: String, _ body: (URL) throws -> Void) throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("meetfacts-r6-\(name)-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        try body(dir)
    }

    private func uninstallPlan(_ c: Checks) throws {
        try scratchHome { home in
            let h = home.path
            let plan = Uninstall.plan(home: home, uid: 501, app: URL(fileURLWithPath: "/Applications/Meetfacts.app"),
                                      protected: [h + "/Recordings"])
            c.expect(plan.paths.map { String($0.dropFirst(h.count + 1)) }, [
                "Library/LaunchAgents/com.meetfacts.Meetfacts.plist", "Library/LaunchAgents/com.digimata.quill.plist",
                "Library/LaunchAgents/com.patronum.quill.plist", "Library/Application Support/Meetfacts/Models",
                "Library/Caches/com.meetfacts.Meetfacts", "Library/HTTPStorages/com.meetfacts.Meetfacts",
                "Library/HTTPStorages/com.meetfacts.Meetfacts.binarycookies", "Library/WebKit/com.meetfacts.Meetfacts",
                "Library/Saved Application State/com.meetfacts.Meetfacts.savedState", "Library/Logs/meetfacts.out.log",
                "Library/Logs/meetfacts.err.log", "Library/Application Support/meetfacts/heartbeat.json",
                "Library/Application Support/Meetfacts/licence.txt",
            ], "the plan names exactly what Meetfacts put here")
            c.expect(plan.paths.allSatisfy(plan.allows), true, "and the gate lets each of them go")
            c.expect(plan.launchctl.first, ["remove", "com.meetfacts.Meetfacts.relaunch"], "the comeback job first")
            c.expect(plan.launchctl.last, ["bootout", "gui/501/com.meetfacts.Meetfacts"], "the LaunchAgent last")
            c.expect(plan.app, "/Applications/Meetfacts.app", "and the app to the Trash")

            for (path, why) in [
                (h + "/Recordings", "the recordings folder"),
                (h + "/Library/Application Support/Meetfacts/trial", "the trial"),
                (h + "/Library/Application Support/Meetfacts/speakers.json", "speaker names"),
                (h + "/Library/Application Support/Meetfacts", "the folder holding the trial"),
                (h + "/Library/Application Support/FluidAudio", "FluidAudio's shared models"),
                (h + "/Documents/huggingface", "the Hub's shared tree"),
                (h + "/Downloads/parakeet-tdt-0.6b-v3-coreml", "a model folder in Downloads"),
                (h + "/.config/meetfacts/config.json", "the settings"),
                (h + "/Library/Preferences/com.meetfacts.Meetfacts.plist", "the preferences"),
                (h, "the home itself"), (h + "/Library", "Library"), ("/Applications/Meetfacts.app", "outside home"),
                (h + "/Library/Logs/../Logs/meetfacts.err.log", "a path with .. in it"),
                (h + "/Library/Logs/meetfacts.err.log/", "a trailing slash"),
                ("/tmp/Library/Logs/meetfacts.err.log", "the same name in another home"),
            ] {
                c.expect(plan.allows(path), false, "refused: \(why)")
            }

            func refusedWith(_ recordings: String) -> [String] {
                let p = Uninstall.plan(home: home, uid: 501, app: nil, protected: [recordings])
                return p.paths.filter { !p.allows($0) }.map { String($0.dropFirst(h.count + 1)) }
            }
            c.expect(refusedWith(h + "/library/caches/COM.MEETFACTS.MEETFACTS/Meetings"),
                     ["Library/Caches/com.meetfacts.Meetfacts"],
                     "recordings inside a folder it would remove keep that folder, whatever the case")
            c.expect(refusedWith(h + "/Library/Logs"), ["Library/Logs/meetfacts.out.log", "Library/Logs/meetfacts.err.log"],
                     "a recordings folder that holds a log keeps the log")
            c.expect(refusedWith(h + "/Library/Application Support/Meetfacts/Models/rec"),
                     ["Library/Application Support/Meetfacts/Models"], "recordings among the models keep the models")
            c.expect(refusedWith(h + "/Library/Application Support/Meetfacts/Models".precomposedStringWithCanonicalMapping),
                     ["Library/Application Support/Meetfacts/Models"], "and a recordings folder that is the models")

            let root = Uninstall.plan(home: URL(fileURLWithPath: "/"), uid: 501, app: nil, protected: [])
            c.expect(root.paths.filter(root.allows), [], "a home of / allows nothing at all")
            c.expect(Uninstall.inside("/Users/x/a", "/"), false, "nothing is inside the root, as far as the gate knows")

            c.expect(plan.allowsTrash("/Applications/Meetfacts.app"), true, "the app in Applications may go")
            c.expect(plan.allowsTrash(h + "/Recordings/Meetfacts.app"), false, "not one inside the recordings")
            c.expect(plan.allowsTrash("/Applications"), false, "nor anything not an app")
            c.expect(plan.allowsTrash(h + "/Applications"), false, "nor a shared folder")
            c.expect(plan.allowsTrash(h + "/Applications/Meetfacts.app"), true, "one in the home's Applications may")
            c.expect(plan.allowsTrash(".app"), false, "nor a name with nothing in it")

            let kept = Uninstall.kept(recordings: URL(fileURLWithPath: h + "/Recordings"), earlier: 2,
                                      voiceNotes: nil, licence: true)
            c.expect(kept.first?.hasPrefix("Your recordings, transcripts and summaries, in "), true,
                     "the confirmation names the recordings first")
            c.expect(kept.first?.hasSuffix("and in the 2 folders you used before"), true, "and earlier folders")
            c.expect(kept.contains("Your licence and your trial"), true, "the licence and trial stay")
            let freeing = Uninstall.kept(recordings: URL(fileURLWithPath: h + "/Recordings"), earlier: 0,
                                         voiceNotes: nil, licence: false)
            c.expect(freeing.filter { $0.localizedCaseInsensitiveContains("licence") || $0.contains("trial") },
                     ["Your trial"], "with the activation to be freed, the licence is not said to stay")
        }
    }

    /// A recording can start from the menu bar, a Shortcut or a meeting
    /// notification while the sheet is up: asked again as Uninstall is
    /// pressed, and as it quits.
    private func uninstallWhileRecording(_ c: Checks) throws {
        try scratchHome { home in
            let plan = Uninstall.plan(home: home, uid: 501, app: nil, protected: [])
            func press(recording: Bool) -> (answer: Uninstall.Outcome?, performed: Int) {
                MainActor.assumeIsolated {
                    var answer: Uninstall.Outcome?
                    var performed = 0
                    // Never freeActivation here: that reads the keychain and asks Polar.
                    Uninstall.start(plan, freeActivation: false, recording: { recording },
                                    perform: { _, done in
                                        performed += 1
                                        done(true)
                                    }) { answer = $0 }
                    let deadline = Date().addingTimeInterval(5)
                    while answer == nil, Date() < deadline { RunLoop.main.run(until: Date().addingTimeInterval(0.02)) }
                    return (answer, performed)
                }
            }
            let refused = press(recording: true)
            c.expect(refused.answer, .refused("A recording is running. Stop it first, then uninstall."),
                     "a recording started since the sheet opened: Uninstall refuses, in a sentence")
            c.expect(refused.performed, 0, "and removes nothing")
            let quits = MainActor.assumeIsolated { Uninstall.quit(plan, recording: { true }) }
            c.expect(quits, false, "nor does it quit under a recording")
            let goes = press(recording: false)
            c.expect([goes.answer == .gone ? "gone" : "-", "\(goes.performed)"], ["gone", "1"],
                     "with none running, it goes ahead")
        }
    }

    private func uninstallRun(_ c: Checks) throws {
        try scratchHome { home in
            let fm = FileManager.default
            let h = home.path
            func put(_ relative: String, bytes: Int = 64) throws {
                let url = home.appendingPathComponent(relative)
                try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
                try Data(repeating: 7, count: bytes).write(to: url)
            }
            let planned = [
                "Library/LaunchAgents/com.meetfacts.Meetfacts.plist", "Library/LaunchAgents/com.patronum.quill.plist",
                "Library/Application Support/Meetfacts/Models/parakeet-tdt-0.6b-v3/Encoder.mlmodelc/weights.bin",
                "Library/Application Support/Meetfacts/Models/.download-speaker-diarization/x.bin",
                "Library/Caches/com.meetfacts.Meetfacts/update-attempt.json",
                "Library/HTTPStorages/com.meetfacts.Meetfacts/httpstorages.sqlite",
                "Library/Saved Application State/com.meetfacts.Meetfacts.savedState/windows.plist",
                "Library/Logs/meetfacts.out.log", "Library/Logs/meetfacts.err.log",
                "Library/Application Support/meetfacts/heartbeat.json",
            ]
            let keptFiles = [
                "Recordings/2026.11.05-1402/meeting.json", "Older Recordings/2026.10.01-0900/mic.m4a",
                "Transcribe/Inbox/note.m4a", "Library/Application Support/Meetfacts/trial",
                "Library/Application Support/Meetfacts/speakers.json", "Library/Preferences/com.meetfacts.Meetfacts.plist",
                "Library/Application Support/FluidAudio/Models/parakeet-tdt-0.6b-v3-coreml/x.bin",
                "Documents/huggingface/models/argmaxinc/whisperkit-coreml/x.bin",
                "Downloads/parakeet-tdt-0.6b-v3-coreml/Encoder.mlmodelc/weights.bin",
                "Library/Caches/com.other.App/keep.bin", "Library/Logs/holdfn.err.log",
                "dotfiles/meetfacts.json",
            ]
            for path in planned + keptFiles { try put(path) }
            // A link where Meetfacts' WebKit folder goes, to a folder outside
            // the home with a megabyte in it: refused, and never counted.
            let outside = home.deletingLastPathComponent().appendingPathComponent("outside-\(UUID().uuidString)")
            try fm.createDirectory(at: outside, withIntermediateDirectories: true)
            defer { try? fm.removeItem(at: outside) }
            try Data(repeating: 1, count: 1 << 20).write(to: outside.appendingPathComponent("precious.bin"))
            try fm.createDirectory(at: home.appendingPathComponent("Library/WebKit"), withIntermediateDirectories: true)
            try fm.createSymbolicLink(at: home.appendingPathComponent("Library/WebKit/com.meetfacts.Meetfacts"),
                                      withDestinationURL: outside)
            // The settings file is a link into dotfiles, as some keep it.
            try fm.createDirectory(at: home.appendingPathComponent(".config/meetfacts"), withIntermediateDirectories: true)
            let dotfile = home.appendingPathComponent("dotfiles/meetfacts.json")
            try JSONSerialization.data(withJSONObject: [
                "onboarded": true, "onboarding_step": "tryIt", "recordings_dir": h + "/Recordings",
            ]).write(to: dotfile)
            try fm.createSymbolicLink(at: home.appendingPathComponent(".config/meetfacts/config.json"),
                                      withDestinationURL: dotfile)
            // A fake app bundle of ours, and one that is not.
            let app = home.appendingPathComponent("Applications/Meetfacts.app")
            try fm.createDirectory(at: app.appendingPathComponent("Contents"), withIntermediateDirectories: true)
            try PropertyListSerialization.data(
                fromPropertyList: ["CFBundleIdentifier": LoginItem.label], format: .xml, options: 0)
                .write(to: app.appendingPathComponent("Contents/Info.plist"))

            let plan = Uninstall.plan(home: home, uid: 501, app: app, protected: [
                h + "/Recordings", h + "/Older Recordings", h + "/Transcribe",
            ])
            let shown = Uninstall.present(plan, fileManager: fm)
            c.expect(shown.first?.title, "Meetfacts itself, moved to the Trash", "the app is the first line")
            c.expect(shown.map(\.title).contains("Speech and speaker models"), true, "then what it put here")
            c.expect((shown.first { $0.title == "Caches" }?.bytes ?? 0) < 1 << 20, true,
                     "a linked folder's contents are not counted as Meetfacts'")

            let left = Uninstall.removeFiles(plan, fileManager: fm)
            c.expect(left, [h + "/Library/WebKit/com.meetfacts.Meetfacts"], "only the link is left, refused")
            c.expect(planned.filter { fm.fileExists(atPath: home.appendingPathComponent($0).path) }, [],
                     "everything planned is gone")
            c.expect(keptFiles.filter { !fm.fileExists(atPath: home.appendingPathComponent($0).path) }, [],
                     "recordings, voice notes, trial, speakers, preferences and the shared model trees all stay")
            c.expect(fm.fileExists(atPath: outside.appendingPathComponent("precious.bin").path), true,
                     "and what the link pointed at is untouched")
            c.expect(fm.fileExists(atPath: h + "/Library/Application Support/Meetfacts"), true,
                     "the folder that holds the trial stays")

            // A recordings folder no setting remembers, inside one it removes.
            try put("Library/Caches/com.meetfacts.Meetfacts/2025 meetings/2025.03.01-1000/mic.caf")
            try put("Library/Logs/meetfacts.err.log")
            c.expect(Uninstall.removeFiles(plan, fileManager: fm).map { String($0.dropFirst(h.count + 1)) }, [
                "Library/Caches/com.meetfacts.Meetfacts", "Library/WebKit/com.meetfacts.Meetfacts",
            ], "a folder with a recording in it stays, whatever the settings say")
            c.expect(fm.fileExists(atPath: h + "/Library/Caches/com.meetfacts.Meetfacts/2025 meetings/2025.03.01-1000/mic.caf"),
                     true, "and the recording with it")
            c.expect(fm.fileExists(atPath: h + "/Library/Logs/meetfacts.err.log"), false, "the rest still goes")
            c.expect(Uninstall.holdsRecording(h + "/Library/Application Support/FluidAudio"), false,
                     "model files are not mistaken for recordings")

            Uninstall.clearOnboarded(plan)
            let settings = (try? JSONSerialization.jsonObject(with: Data(contentsOf: dotfile))) as? [String: String]
            c.expect(settings, ["recordings_dir": h + "/Recordings"], "settings stay, without onboarded")
            c.expect((try? fm.destinationOfSymbolicLink(atPath: h + "/.config/meetfacts/config.json")) != nil, true,
                     "and a linked settings file is still a link")

            var calls: [String] = []
            Uninstall.stopAgent(plan) { arguments, wait in
                calls.append(arguments.joined(separator: " ") + (wait.map { " ≤\(Int($0))s" } ?? ""))
            }
            c.expect(calls, [
                "remove com.meetfacts.Meetfacts.relaunch", "bootout gui/501/com.digimata.quill",
                "bootout gui/501/com.patronum.quill", "bootout gui/501/com.meetfacts.Meetfacts ≤2s",
            ], "launchctl after the files, each waited for; booting the agent out last, two seconds at most")

            // Carried out, as the sheet does: files off the main thread, then
            // the Trash — refused here, so the sheet says to drag it there.
            func perform(_ plan: Uninstall.Plan) -> (finished: Bool?, recycled: [String]) {
                MainActor.assumeIsolated {
                    var finished: Bool?
                    var recycled: [String] = []
                    Uninstall.perform(plan, recycle: { url, done in
                        recycled.append(url.lastPathComponent)
                        done(false)
                    }, finished: { finished = $0 })
                    let deadline = Date().addingTimeInterval(10)
                    while finished == nil, Date() < deadline { RunLoop.main.run(until: Date().addingTimeInterval(0.02)) }
                    return (finished, recycled)
                }
            }
            defer { Uninstall.done = false }
            let refused = perform(plan)
            c.expect(refused.recycled, ["Meetfacts.app"], "the app goes to the Trash after the files")
            c.expect(refused.finished, false, "and a refused Trash is reported, for “Drag Meetfacts to the Trash”")
            // Elsewhere: Bundle keeps what it read of a path for the process.
            let other = home.appendingPathComponent("Applications/Other/Meetfacts.app")
            try fm.createDirectory(at: other.appendingPathComponent("Contents"), withIntermediateDirectories: true)
            try PropertyListSerialization.data(
                fromPropertyList: ["CFBundleIdentifier": "com.example.Other"], format: .xml, options: 0)
                .write(to: other.appendingPathComponent("Contents/Info.plist"))
            let foreign = perform(Uninstall.plan(home: home, uid: 501, app: other, protected: plan.protected))
            c.expect(foreign.recycled, [], "an app that is not Meetfacts is never sent to the Trash")
            c.expect(foreign.finished, false, "and the sheet says to do it by hand")
            c.expect(fm.fileExists(atPath: h + "/Recordings/2026.11.05-1402/meeting.json"), true,
                     "the recordings are still there at the end")
        }
    }
}
