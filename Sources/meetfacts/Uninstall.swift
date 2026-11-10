import AppKit

/// Uninstall Meetfacts…, in Settings › General: what Meetfacts put on this
/// Mac, then the app itself to the Trash, then quit.
///
/// Kept, on purpose, and named in the confirmation: every recordings folder,
/// current and past, and the voice-notes folder; the trial file and its
/// keychain item, so a reinstall does not start a fresh trial; the licence,
/// so it keeps Pro; the speaker names, any copy of them Meetfacts couldn't
/// read (`speakers.json.corrupt-…`) and the older copy set aside beside them
/// (`speakers.json.legacy-…`), voice prints like them; the
/// settings and the preferences, which say where the recordings are — only
/// "onboarded" is taken out, so a reinstall gets the welcome and the model
/// download again. A copy of a settings file it couldn't read
/// (`config.json.broken-…`) goes: nothing reads it, and it is still a
/// settings file. Never touched:
/// FluidAudio's folder and the Hub's ~/Documents/huggingface, which HoldFn
/// shares, and anything in Downloads.
///
/// The plan is pure — paths and launchctl commands from the roots it is
/// given — and `allows` is the one gate every removal passes. `selftest`
/// checks it, and runs it, against a scratch home only. Losing a recording
/// here would be the worst thing Meetfacts could do, so the gate refuses
/// anything it is not sure of, and a refusal only leaves something behind.
enum Uninstall {
    /// One line of the confirmation: what it is, and where.
    struct Item: Equatable {
        let title: String
        let paths: [String]
    }

    struct Plan: Equatable {
        /// The home it was made for, symlinks resolved.
        let home: String
        let items: [Item]
        /// The app bundle, for the Trash; nil for a bare binary.
        let app: String?
        /// The settings file `onboarded` is taken out of.
        let config: String
        /// launchctl's arguments, after the files, in order; the last stops
        /// the LaunchAgent, and with it this process.
        let launchctl: [[String]]
        /// Never removed, nor anything holding them, nor anything inside them.
        let protected: [String]
        /// Folders other things live in. Never removed whole.
        let shared: [String]

        var paths: [String] { items.flatMap(\.paths) }

        /// Whether `path` may be removed: one this plan names, written plainly
        /// (no `..`, no trailing slash), inside a home that is not the root,
        /// neither a shared folder nor one that holds, or is held by, anything
        /// protected. Compared without case, as APFS does. Pure.
        func allows(_ path: String) -> Bool {
            guard Uninstall.inside(path, home), paths.contains(path),
                URL(fileURLWithPath: path).standardized.path == path,
                !shared.contains(where: { Uninstall.same($0, path) })
            else { return false }
            return !protected.contains { Uninstall.overlap($0, path) }
        }

        /// Whether the app at `app` may go to the Trash: a bundle, written
        /// plainly, holding no shared folder, nothing protected in it or
        /// around it. Ownership is the bundle's own to say (`Install.owns`). Pure.
        func allowsTrash(_ app: String) -> Bool {
            guard app.hasSuffix(".app"), app.count > 5, URL(fileURLWithPath: app).standardized.path == app,
                !Uninstall.same(app, home), !shared.contains(where: { Uninstall.same($0, app) || Uninstall.inside($0, app) })
            else { return false }
            return !protected.contains { Uninstall.overlap($0, app) }
        }
    }

    /// How the confirmation's Uninstall went.
    enum Outcome: Equatable {
        /// Everything, the app included: quit.
        case gone
        /// Everything but the app, which did not go to the Trash.
        case stuck
        /// Nothing was removed, and the sentence says why: a recording is
        /// running, or the activation was asked to be freed and was not.
        case refused(String)
    }

    /// Whether a recording is running now. Asked as Uninstall is pressed and
    /// again as it quits, not as the sheet opened: one can start from the
    /// menu bar, a Shortcut or a meeting notification while the sheet is up.
    @MainActor
    static var recordingNow: Bool { SessionsWindowController.shared.isRecording?() ?? false }

    static let recordingRefusal = "A recording is running. Stop it first, then uninstall."

    /// The confirmation's Uninstall: refused while a recording runs; then the
    /// activation freed first when asked — stopping there, with nothing
    /// removed, if that did not work — then everything else (`perform`, a
    /// check's own).
    @MainActor
    static func start(
        _ plan: Plan, freeActivation: Bool, recording: () -> Bool = { recordingNow },
        perform: @escaping @MainActor (Plan, @escaping @MainActor (Bool) -> Void) -> Void = {
            Uninstall.perform($0, finished: $1)
        },
        answer: @escaping @MainActor (Outcome) -> Void
    ) {
        guard !recording() else { return answer(.refused(recordingRefusal)) }
        Task { @MainActor in
            if freeActivation, let record = LicenceStore.record(), let why = await Uninstall.freeActivation(record) {
                return answer(.refused(why))
            }
            perform(plan) { answer($0 ? .gone : .stuck) }
        }
    }

    /// "Also free this Mac's activation", as Remove Licence does it: freed at
    /// Polar, then out of the keychain, then remembered as removed on purpose
    /// (`RunPro.forget`), so a reinstall announces no Pro lost. Nil once all
    /// of that happened; otherwise why not, and nothing is uninstalled.
    static func freeActivation(
        _ record: LicenceRecord, transport: PolarTransport = PolarURLSessionTransport(),
        vault: LicenceVault = LicenceStore.keychain, defaults: UserDefaults = .standard
    ) async -> String? {
        switch await LicenceStore.deactivate(record, transport: transport) {
        case .unreachable(let why):
            let reason = why.hasSuffix(".") ? String(why.dropLast()) : why
            return "Meetfacts couldn’t free this Mac’s activation (\(reason)). Nothing was removed. "
                + "Try again, or untick it to uninstall anyway."
        case .deactivated:
            switch LicenceStore.remove(in: vault) {
            case .removed:
                RunPro.forget(defaults)
                return nil
            case .failed(let status):
                return "This Mac’s activation is freed, but Meetfacts couldn’t remove the licence from this Mac "
                    + "(keychain error \(status)). Nothing was uninstalled. Unlock the keychain in Keychain Access, "
                    + "then try again."
            }
        }
    }

    /// What stays, in the confirmation's words, recordings first.
    /// `unreadableVoices`: copies of the speaker names Meetfacts couldn't
    /// read are kept beside them; `olderVoices`, an older copy of them
    /// (`SpeakerRegistry.retireLegacy`). Pure.
    static func kept(
        recordings: URL, earlier: Int, voiceNotes: URL?, licence: Bool, unreadableVoices: Bool = false,
        olderVoices: Bool = false
    ) -> [String] {
        func place(_ url: URL) -> String { (url.path as NSString).abbreviatingWithTildeInPath }
        let before = earlier == 0 ? "" : earlier == 1 ? ", and in the folder you used before" : ", and in the \(earlier) folders you used before"
        return ["Your recordings, transcripts and summaries, in \(place(recordings))\(before)"]
            + (voiceNotes.map { ["Your voice notes, in \(place($0))"] } ?? [])
            + ["Speaker names and settings, so a reinstall finds your recordings"]
            + (unreadableVoices ? ["Copies of your speaker names Meetfacts couldn’t read, beside them"] : [])
            + (olderVoices ? ["An older copy of your speaker names, beside them"] : [])
            + [
                licence ? "Your licence and your trial" : "Your trial",
                "Permissions you gave Meetfacts, until you remove them in System Settings › Privacy & Security",
            ]
    }

    /// `kept`, for this Mac.
    @MainActor
    static func keptHere(licence: Bool) -> [String] {
        let current = Config.resolveRoot(cliOverride: nil)
        let voice = Config.voiceNotesFolder()
        return kept(
            recordings: current, earlier: Config.recordingRoots(current: current).count - 1,
            voiceNotes: FileManager.default.fileExists(atPath: voice.path) ? voice : nil, licence: licence,
            unreadableVoices: !SetAside.kept(SpeakerRegistry.url, "corrupt").isEmpty,
            olderVoices: !SetAside.kept(SpeakerRegistry.url, "legacy").isEmpty)
    }

    /// Set once removal begins, so nothing quitting writes any of it back
    /// (`Heartbeat.write`, `UpdateAttempt.write`).
    nonisolated(unsafe) static var done = false

    /// Everything, from `home`. `protected` are the recordings and voice-notes
    /// folders, as written and as resolved (`live`). Pure, but for listing
    /// the copies of files Meetfacts couldn't read (`SetAside`).
    static func plan(home: URL, uid: uid_t, app: URL?, protected extra: [String]) -> Plan {
        let root = home.standardized.path
        func at(_ relative: String) -> String { root + "/" + relative }
        func setAside(_ folder: String, _ file: String, _ label: String) -> [String] {
            SetAside.kept(URL(fileURLWithPath: at("\(folder)/\(file)")), label).map { at("\(folder)/\($0.lastPathComponent)") }
        }
        let id = LoginItem.label
        let items = [
            Item(
                title: "Open at login (Meetfacts’ LaunchAgent)",
                paths: ([id] + Install.formerLabels).map { at("Library/LaunchAgents/\($0).plist") }),
            Item(title: "Speech and speaker models", paths: [at("Library/Application Support/Meetfacts/Models")]),
            Item(title: "Caches", paths: [
                at("Library/Caches/\(id)"), at("Library/HTTPStorages/\(id)"),
                at("Library/HTTPStorages/\(id).binarycookies"), at("Library/WebKit/\(id)"),
                at("Library/Saved Application State/\(id).savedState"),
            ]),
            Item(title: "Logs", paths: [
                at("Library/Logs/meetfacts.out.log"), at("Library/Logs/meetfacts.err.log"),
                at("Library/Application Support/meetfacts/heartbeat.json"),
            ]),
            Item(title: "Copies of a settings file Meetfacts couldn’t read",
                 paths: setAside(".config/meetfacts", "config.json", "broken")),
            Item(title: "A licence file Meetfacts no longer uses", paths: leftovers.map(at)),
        ]
        let kept = [
            "Library/Application Support/Meetfacts/trial", "Library/Application Support/Meetfacts/speakers.json",
            ".config/meetfacts/config.json", "Library/Preferences/\(id).plist",
            "Library/Application Support/FluidAudio", "Documents/huggingface", "Downloads", "Recordings", "Transcribe",
        ].map(at) + setAside("Library/Application Support/Meetfacts", "speakers.json", "corrupt")
            + setAside("Library/Application Support/Meetfacts", "speakers.json", "legacy")
        let shared = [
            "", "Library", "Library/Application Support", "Library/Application Support/Meetfacts",
            "Library/Application Support/meetfacts", "Library/Caches", "Library/HTTPStorages", "Library/WebKit",
            "Library/Saved Application State", "Library/Logs", "Library/LaunchAgents", "Library/Preferences",
            ".config", ".config/meetfacts", "Documents", "Applications",
        ].map { $0.isEmpty ? root : at($0) }
        let bundle = app.map(\.standardized.path).flatMap { $0.hasSuffix(".app") ? $0 : nil }
        return Plan(
            home: root, items: items, app: bundle, config: at(".config/meetfacts/config.json"),
            launchctl: [["remove", Updater.comebackJob]]
                + (Install.formerLabels + [id]).map { ["bootout", "gui/\(uid)/\($0)"] },
            protected: kept + extra, shared: shared)
    }

    /// What older versions left that nothing reads any more, from the home:
    /// the Ed25519-era licence, unread since Polar decides Pro (e6a9761).
    /// Removed at launch (`removeLeftovers`) and by Uninstall.
    static let leftovers = ["Library/Application Support/Meetfacts/licence.txt"]

    static func removeLeftovers(home: URL = FileManager.default.homeDirectoryForCurrentUser) {
        for path in leftovers where (try? FileManager.default.removeItem(at: home.appendingPathComponent(path))) != nil {
            FileHandle.standardError.write(Data("removed \(path), which nothing reads any more\n".utf8))
        }
    }

    // MARK: - Paths

    /// Compared as APFS compares names: without case, and canonically composed.
    static func key(_ path: String) -> String {
        path.precomposedStringWithCanonicalMapping.lowercased()
    }

    static func same(_ a: String, _ b: String) -> Bool { key(a) == key(b) }

    /// `path` is strictly inside `folder`, which is neither empty nor the root.
    static func inside(_ path: String, _ folder: String) -> Bool {
        guard folder.hasPrefix("/"), folder.count > 1, !folder.hasSuffix("/") else { return false }
        return key(path).hasPrefix(key(folder) + "/")
    }

    /// One is the other, or holds it.
    static func overlap(_ a: String, _ b: String) -> Bool {
        same(a, b) || inside(a, b) || inside(b, a)
    }

    /// The path with every link resolved, or nil when nothing is there.
    static func real(_ path: String) -> String? {
        guard let resolved = realpath(path, nil) else { return nil }
        defer { free(resolved) }
        return String(cString: resolved)
    }

    /// A link anywhere along `path`: a link at its end, or a folder on the
    /// way that is one. Refused, wherever it points. Not there: no link.
    static func throughLink(_ path: String) -> Bool {
        guard let attributes = try? FileManager.default.attributesOfItem(atPath: path) else { return false }
        if attributes[.type] as? FileAttributeType == .typeSymbolicLink { return true }
        return real(path).map { !same($0, path) } ?? true
    }

    /// Something in `path` looks like a recording, a transcript or a voice
    /// note: a folder made for a recordings folder no setting remembers any
    /// more would otherwise go with whatever holds it. Links are not followed.
    static func holdsRecording(_ path: String) -> Bool {
        func looksLike(_ name: String) -> Bool {
            let lower = name.lowercased()
            return ["meeting.json", "transcript.md", "transcript.txt"].contains(lower)
                || recordingExtensions.contains((lower as NSString).pathExtension)
        }
        if looksLike((path as NSString).lastPathComponent) { return true }
        guard let files = FileManager.default.enumerator(atPath: path) else { return false }
        for case let file as String in files where looksLike((file as NSString).lastPathComponent) { return true }
        return false
    }

    static let recordingExtensions: Set<String> = ["caf", "m4a", "wav", "mp3", "aac", "aiff", "ogg", "opus", "flac"]

    /// What the file system says against removing `path`, beyond the plan:
    /// a link on the way, or a recording inside.
    static func refusesOnDisk(_ path: String) -> Bool {
        throughLink(path) || holdsRecording(path)
    }

    // MARK: - Carrying it out

    /// The confirmation's lines: the app, then each item there is something
    /// of, with its size on disk. Only what the gate lets go is counted.
    static func present(_ plan: Plan, fileManager: FileManager) -> [(title: String, bytes: Int64)] {
        var rows: [(title: String, bytes: Int64)] = []
        if let app = plan.app, plan.allowsTrash(app), let bytes = size(of: app, fileManager: fileManager) {
            rows.append(("Meetfacts itself, moved to the Trash", bytes))
        }
        for item in plan.items {
            let sizes = item.paths.filter(plan.allows).filter { !refusesOnDisk($0) }
                .compactMap { size(of: $0, fileManager: fileManager) }
            if !sizes.isEmpty { rows.append((item.title, sizes.reduce(0, +))) }
        }
        return rows
    }

    /// Bytes on disk at `path`, a file or a folder; nil when nothing is
    /// there. A link counts as nothing, and links inside are not followed.
    static func size(of path: String, fileManager: FileManager) -> Int64? {
        guard let attributes = try? fileManager.attributesOfItem(atPath: path),
            attributes[.type] as? FileAttributeType != .typeSymbolicLink
        else { return nil }
        let keys: Set<URLResourceKey> = [.totalFileAllocatedSizeKey, .fileAllocatedSizeKey]
        func bytes(_ url: URL) -> Int64 {
            let values = try? url.resourceValues(forKeys: keys)
            return Int64(values?.totalFileAllocatedSize ?? values?.fileAllocatedSize ?? 0)
        }
        let url = URL(fileURLWithPath: path)
        guard attributes[.type] as? FileAttributeType == .typeDirectory else { return bytes(url) }
        var total: Int64 = 0
        for case let file as URL in fileManager.enumerator(at: url, includingPropertiesForKeys: Array(keys)) ?? .init() {
            total += bytes(file)
        }
        return total
    }

    /// Remove what is there of each planned path the gate allows, that no
    /// link leads to and that holds no recording. Returns what was left:
    /// refused, or failed.
    @discardableResult
    static func removeFiles(_ plan: Plan, fileManager: FileManager) -> [String] {
        var left: [String] = []
        for path in plan.paths where (try? fileManager.attributesOfItem(atPath: path)) != nil {
            guard plan.allows(path), !refusesOnDisk(path) else {
                left.append(path)
                continue
            }
            do {
                try fileManager.removeItem(atPath: path)
            } catch {
                left.append(path)
            }
        }
        return left
    }

    /// Take `onboarded` out of the settings, so a reinstall gets the welcome
    /// and the model download again; everything else in it stays. Written to
    /// the file a link points at, so a linked settings file stays linked.
    static func clearOnboarded(_ plan: Plan) {
        guard inside(plan.config, plan.home), let file = real(plan.config), inside(file, plan.home),
            let data = try? Data(contentsOf: URL(fileURLWithPath: file)),
            var json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
            json["onboarded"] != nil || json[OnboardingWindow.stepKey] != nil
        else { return }
        json["onboarded"] = nil
        json[OnboardingWindow.stepKey] = nil
        guard let out = try? JSONSerialization.data(withJSONObject: json, options: [.prettyPrinted, .sortedKeys])
        else { return }
        try? out.write(to: URL(fileURLWithPath: file), options: .atomic)
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file)
    }

    /// The comeback job and the old agents, each waited for; then this app's
    /// LaunchAgent, last, because booting it out ends this very process when
    /// launchd started it — waited for `lastWait` at most, as it may be
    /// waiting on us.
    static func stopAgent(_ plan: Plan, run: (_ arguments: [String], _ wait: TimeInterval?) -> Void) {
        for (i, arguments) in plan.launchctl.enumerated() {
            run(arguments, i == plan.launchctl.count - 1 ? lastWait : nil)
        }
    }

    static let lastWait: TimeInterval = 2

    // MARK: - On this Mac

    /// The recordings folders — the current one, those made before it, the
    /// default — and the voice-notes folder, each as written and as its links
    /// resolve.
    static func protectedFolders() -> [String] {
        let current = Config.resolveRoot(cliOverride: nil)
        let folders = Config.recordingRoots(current: current) + [Config.defaultRoot, Config.voiceNotesFolder()]
        return folders.flatMap { url -> [String] in
            let path = url.standardized.path
            return [path] + (real(path).map { [$0] } ?? [])
        }
    }

    @MainActor
    static func live() -> Plan {
        let home = FileManager.default.homeDirectoryForCurrentUser.standardized.path
        let bundle = Bundle.main.bundleURL
        return plan(
            home: URL(fileURLWithPath: real(home) ?? home, isDirectory: true), uid: getuid(),
            app: bundle.pathExtension == "app" ? bundle : nil, protected: protectedFolders())
    }

    /// The files, off the main thread, then the app bundle to the Trash.
    /// `finished` gets false when the bundle could not go (an
    /// endpoint-security tool, or a disk image): everything else is gone by
    /// then. `recycle` is NSWorkspace's; a check passes its own.
    @MainActor
    static func perform(
        _ plan: Plan,
        recycle: @escaping @MainActor (URL, @escaping @MainActor (Bool) -> Void) -> Void = Uninstall.recycle,
        finished: @escaping @MainActor (Bool) -> Void
    ) {
        done = true
        // A download would write its folder back into the models' folder.
        for model in LocalModel.allCases { ModelInstaller.shared.cancel(model) }
        Task.detached(priority: .userInitiated) {
            let left = removeFiles(plan, fileManager: FileManager())
            clearOnboarded(plan)
            if !left.isEmpty {
                FileHandle.standardError.write(Data("uninstall: left \(left.joined(separator: ", "))\n".utf8))
            }
            await MainActor.run {
                guard let app = plan.app else { return finished(true) }
                let url = URL(fileURLWithPath: app, isDirectory: true)
                guard plan.allowsTrash(app), Install.owns(bundleAt: url) else { return finished(false) }
                recycle(url, finished)
            }
        }
    }

    @MainActor
    static func recycle(_ url: URL, _ done: @escaping @MainActor (Bool) -> Void) {
        NSWorkspace.shared.recycle([url]) { _, error in
            if let error {
                FileHandle.standardError.write(Data(
                    "uninstall: the app could not go to the Trash: \(error.localizedDescription)\n".utf8))
            }
            DispatchQueue.main.async { MainActor.assumeIsolated { done(error == nil) } }
        }
    }

    /// Stop the LaunchAgent and quit — false, and nothing done, while a
    /// recording runs, which quitting would end. Windows are told not to
    /// save their state, which would write Saved Application State back, and
    /// sheets go, which AppKit would not quit under.
    @MainActor
    @discardableResult
    static func quit(_ plan: Plan, recording: () -> Bool = { recordingNow }) -> Bool {
        guard !recording() else { return false }
        for window in NSApp.windows {
            window.isRestorable = false
            if let sheet = window.attachedSheet { window.endSheet(sheet) }
        }
        Task.detached {
            stopAgent(plan) { arguments, wait in
                guard let wait else {
                    Updater.launchctl(arguments)
                    return
                }
                let task = Process()
                task.executableURL = URL(fileURLWithPath: "/bin/launchctl")
                task.arguments = arguments
                task.standardOutput = FileHandle.nullDevice
                task.standardError = FileHandle.nullDevice
                guard (try? task.run()) != nil else { return }
                let deadline = Date().addingTimeInterval(wait)
                while task.isRunning, Date() < deadline { usleep(50_000) }
            }
            await MainActor.run { NSApp.terminate(nil) }
        }
        return true
    }
}
