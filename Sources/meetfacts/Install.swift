import ArgumentParser
import CryptoKit
import Foundation
import MachO
import Security

/// Manage meetfacts's LaunchAgent so the daemon starts at login.
///
/// Logs go to ~/Library/Logs, never /tmp: /tmp is world-readable and
/// world-writable, so a predictable path there leaks whatever the daemon
/// prints and lets anyone pre-create the file as a symlink before first run.
///
/// We deliberately do NOT use SMAppService.mainApp here — that requires a full
/// .app bundle. Since meetfacts ships as a single binary in /usr/local/bin, a
/// plain LaunchAgent plist is the simpler, more honest mechanism.
struct Install: ParsableCommand {
    static let configuration = CommandConfiguration(
        abstract: "Install or remove the launch-at-login LaunchAgent."
    )

    @Option(name: .long, help: "Where recordings are saved. Written to the config file, not baked into the agent.")
    var out: String?

    @Flag(name: .long, help: "Register meetfacts to start at login.")
    var launchAtLogin: Bool = false

    @Flag(name: .long, help: "Remove the launch-at-login agent.")
    var uninstall: Bool = false

    func run() throws {
        if launchAtLogin == uninstall {
            logError(Data(
                "specify exactly one of --launch-at-login or --uninstall\n".utf8
            ))
            throw ExitCode(64)
        }

        if uninstall {
            try removeAgent()
        } else {
            try writeAgent()
        }
    }

    // MARK: -

    private static let label = "com.meetfacts.Meetfacts"
    /// Earlier installs used this label. Boot it out so the old job cannot
    /// keep a stale binary alive next to the new one.
    static let formerLabels = ["com.digimata.quill", "com.patronum.quill"]

    /// Whether the bundle at `url` is ours to delete: this app's identifier,
    /// or one it had before. The guard every removal of a bundle goes through.
    static func owns(bundleAt url: URL) -> Bool {
        let id = Bundle(url: url)?.bundleIdentifier
        return id == label || formerLabels.contains(id ?? "")
    }

    private var plistURL: URL { agentPlist(for: Self.label) }

    private func agentPlist(for label: String) -> URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/LaunchAgents", isDirectory: true)
            .appendingPathComponent("\(label).plist")
    }

    /// Remove agents installed under a previous label, so an old job cannot
    /// keep a stale binary running alongside the new one.
    @discardableResult
    private func retireFormerAgents() -> Bool {
        var retired = false
        for former in Self.formerLabels {
            let url = agentPlist(for: former)
            if FileManager.default.fileExists(atPath: url.path) {
                _ = runLaunchctl(["bootout", "gui/\(uid())", url.path])
                try? FileManager.default.removeItem(at: url)
                retired = true
            } else if runLaunchctl(["print", "gui/\(uid())/\(former)"]).status == 0 {
                _ = runLaunchctl(["bootout", "gui/\(uid())/\(former)"])
                retired = true
            }
        }
        return retired
    }

    private func writeAgent() throws {
        let binary = try resolveBinaryPath()
        // The agent runs out of the .app wrapper, not the bare binary: Launch
        // Services will not give a loose executable a bundle identifier, and
        // without one UserNotifications refuses to post — which is why meetfacts's
        // notifications carried the blank osascript badge.
        let bundled = try installAppBundle(binary: binary)
        if retireFormerAgents() {
            print("✓ retired an agent running under a previous label")
        }

        // Settings go in the config file rather than the plist, so changing
        // one means editing a file and restarting — not reinstalling.
        if let out {
            let url = URL(
                fileURLWithPath: (out as NSString).expandingTildeInPath, isDirectory: true)
            try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
            try Config.set("recordings_dir", to: out)
        }

        let logs = try LoginItem.logPaths()
        let (outLog, errLog) = (logs.out, logs.err)
        let plist = LoginItem.plist(executable: bundled, outLog: outLog, errLog: errLog)

        let url = plistURL
        try FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        let data = try PropertyListSerialization.data(
            fromPropertyList: plist,
            format: .xml,
            options: 0
        )
        try data.write(to: url, options: .atomic)

        // Best-effort bootstrap; ignore failure if already loaded.
        _ = runLaunchctl(["bootout", "gui/\(uid())", url.path])
        let result = runLaunchctl(["bootstrap", "gui/\(uid())", url.path])
        if result.status != 0 {
            logError(Data(
                "warning: launchctl bootstrap exited \(result.status):\n\(result.stderr)\n".utf8
            ))
        }

        print("✓ launch-at-login installed")
        print("  plist:  \(url.path)")
        print("  binary: \(bundled)")
        print("  logs:   \(outLog), \(errLog)")
        print("  config: \(Config.path.path)")
        print("  saves:  \(Config.recordingsDir()?.path ?? Config.defaultRoot.path)")
    }

    private func removeAgent() throws {
        let url = plistURL
        if FileManager.default.fileExists(atPath: url.path) {
            _ = runLaunchctl(["bootout", "gui/\(uid())", url.path])
            try FileManager.default.removeItem(at: url)
            print("✓ launch-at-login removed")
        } else {
            print("nothing to remove (no agent at \(url.path))")
        }

        // holdfn's uninstall removed its bundle and meetfacts's did not, which
        // left /Applications/meetfacts.app behind with nothing to remove it and
        // no menu item to notice. Same ownership guard as holdfn: only ever
        // delete a bundle this installer made.
        if FileManager.default.fileExists(atPath: appBundleURL.path) {
            if Self.owns(bundleAt: appBundleURL) {
                try FileManager.default.removeItem(at: appBundleURL)
                print("✓ removed \(appBundleURL.path)")
            } else {
                print("left \(appBundleURL.path) alone (not ours)")
            }
        }

        // The symlink scripts/install-local.sh creates points into the bundle
        // just deleted. Say so rather than leaving a broken link on $PATH —
        // removing it needs a privilege this process does not have.
        let cli = URL(fileURLWithPath: "/usr/local/bin/meetfacts")
        if let target = try? FileManager.default.destinationOfSymbolicLink(atPath: cli.path),
            target.hasPrefix(appBundleURL.path)
        {
            print("  /usr/local/bin/meetfacts now dangles — remove it with:")
            print("    sudo rm /usr/local/bin/meetfacts")
        }
    }

    private func resolveBinaryPath() throws -> String {
        // /usr/local/bin/meetfacts is the canonical install path. Honor a real
        // location if running from elsewhere (e.g. dev).
        let candidate = "/usr/local/bin/meetfacts"
        if FileManager.default.isExecutableFile(atPath: candidate) {
            return candidate
        }
        // Fall back to the running executable's resolved path.
        let argv0 = CommandLine.arguments.first ?? "meetfacts"
        if argv0.hasPrefix("/"), FileManager.default.isExecutableFile(atPath: argv0) {
            logError(Data(
                "note: /usr/local/bin/meetfacts not found; using \(argv0)\n".utf8
            ))
            return argv0
        }
        logError(Data(
            "couldn't locate the meetfacts binary. install it to /usr/local/bin/meetfacts first.\n".utf8
        ))
        throw ExitCode(1)
    }

    private func uid() -> uid_t { getuid() }

    private func runLaunchctl(_ args: [String]) -> (status: Int32, stderr: String) {
        run("/bin/launchctl", args)
    }

    /// Run a tool and collect its exit status and stderr.
    func run(_ path: String, _ args: [String]) -> (status: Int32, stderr: String) {
        let task = Process()
        task.executableURL = URL(fileURLWithPath: path)
        task.arguments = args
        let errPipe = Pipe()
        task.standardError = errPipe
        task.standardOutput = FileHandle.nullDevice
        do {
            try task.run()
        } catch {
            return (-1, "\(error)")
        }
        // Drain while the child runs so a full pipe cannot block its exit.
        let err = String(
            data: errPipe.fileHandleForReading.readDataToEndOfFile(),
            encoding: .utf8
        ) ?? ""
        task.waitUntilExit()
        return (task.terminationStatus, err)
    }
}

// MARK: - App bundle

extension Install {
    /// Where the LSUIElement wrapper lives.
    var appBundleURL: URL {
        URL(fileURLWithPath: "/Applications/meetfacts.app", isDirectory: true)
    }

    /// Where the bundle used to live. /Applications is group-writable by admin
    /// users, so putting it there costs no privilege the installer did not
    /// already need for /usr/local/bin — and it is where an install dragged
    /// from a disk image would land, which is where this is headed.
    private var legacyAppBundleURL: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Applications", isDirectory: true)
            .appendingPathComponent("meetfacts.app", isDirectory: true)
    }

    /// Wrap the binary in a minimal .app and return the path to run.
    ///
    /// Two reasons, both about identity. Launch Services ignores the embedded
    /// __TEXT,__info_plist and reports CFBundleIdentifier=NULL for a bare
    /// executable, so UserNotifications refuses to post and meetfacts's alerts come
    /// out wearing the blank osascript badge. And an identifier-pinned
    /// signature gives the running process a code identity that survives
    /// reinstalls, rather than one keyed to the code itself.
    /// Whether this identity can be timestamped. Ad-hoc ("-") cannot, and a
    /// self-signed development certificate should not — only a real one needs
    /// the countersignature that notarization checks for.
    static func usesTimestamp(identity: String) -> Bool {
        identity != "-" && !identity.hasSuffix("-dev")
    }

    /// Our Apple team. Every certificate Apple issues us carries it as the
    /// leaf's OU, whatever name the certificate is under.
    static let teamID = "5SB3S8ESR3"

    /// The designated requirement a bundle signed with `identity` gets.
    ///
    /// The identifier alone only for ad-hoc and the self-signed "-dev"
    /// certificate — the same split as `usesTimestamp`: neither has an Apple
    /// certificate to pin, and a development build needs its Privacy grants to
    /// survive a rebuild. A real certificate also pins Apple's anchor and our
    /// team. Without that, any code that merely claims this identifier
    /// satisfies the requirement — and the requirement is what Sparkle checks
    /// an update against and what TCC keys the Microphone grant on. An install
    /// signed with the identifier alone still accepts this: same identifier,
    /// which is all its requirement asks for.
    ///
    /// The real-certificate form is codesign's own Developer ID requirement,
    /// the one the nested Sparkle code gets by default: the two marker fields
    /// keep out the team's Apple Development certificates, which also carry
    /// our OU and are far easier to come by than the Developer ID key.
    static func designatedRequirement(identity: String) -> String {
        let pinned = "identifier \"\(label)\""
        guard usesTimestamp(identity: identity) else { return pinned }
        return "\(pinned) and anchor apple generic"
            + " and certificate 1[field.1.2.840.113635.100.6.2.6] exists"
            + " and certificate leaf[field.1.2.840.113635.100.6.1.13] exists"
            + " and certificate leaf[subject.OU] = \"\(teamID)\""
    }

    /// Install the wrapper the LaunchAgent runs, signed for this machine.
    func installAppBundle(binary: String) throws -> String {
        let exe = appBundleURL.appendingPathComponent("Contents/MacOS/meetfacts")
        guard URL(fileURLWithPath: binary).standardizedFileURL != exe.standardizedFileURL else {
            return exe.path
        }
        try makeAppBundle(binary: binary, destination: appBundleURL, identity: signingIdentity().id)
        return exe.path
    }

    /// Put Sparkle.framework in Contents/Frameworks and add the rpath that
    /// finds it.
    ///
    /// The framework is taken from beside the built executable, where SwiftPM
    /// leaves it, falling back to the framework already inside the installed
    /// wrapper when this copy has none beside it.
    private func embedFrameworks(into staging: URL, identity: String) throws {
        let fm = FileManager.default
        let built = URL(fileURLWithPath: CommandLine.arguments[0])
            .resolvingSymlinksInPath()
            .deletingLastPathComponent()
        // Beside the built executable first, where SwiftPM leaves it, so a
        // bundle normally carries the framework it was built against. The
        // installed wrapper is the fallback: a copy in /usr/local/bin has no
        // framework beside it, and running `install` from there by hand is a
        // path this command documents and must keep working.
        let candidates = [
            built.appendingPathComponent("Sparkle.framework", isDirectory: true),
            appBundleURL.appendingPathComponent(
                "Contents/Frameworks/Sparkle.framework", isDirectory: true),
        ]
        guard let source = candidates.first(where: { fm.fileExists(atPath: $0.path) }) else {
            // Nowhere to take it from. Say so rather than producing a bundle
            // that only fails at launch.
            let where_ = "beside \(built.path) or in \(appBundleURL.path)"
            logError(Data(
                "Sparkle.framework not found \(where_)\n".utf8))
            throw ExitCode(1)
        }

        let frameworks = staging.appendingPathComponent("Contents/Frameworks", isDirectory: true)
        try fm.createDirectory(at: frameworks, withIntermediateDirectories: true)
        let destination = frameworks.appendingPathComponent("Sparkle.framework", isDirectory: true)
        if fm.fileExists(atPath: destination.path) { try fm.removeItem(at: destination) }
        // Sparkle ships universal; ditto keeps the framework's symlinks and
        // drops the Intel slices, before anything below signs it. Resolve a
        // top-level SwiftPM symlink first so ditto copies the framework rather
        // than the link, then thin any remaining universal Mach-O via lipo.
        let copied = run(
            "/usr/bin/ditto",
            ["--arch", "arm64", source.resolvingSymlinksInPath().path, destination.path])
        guard copied.status == 0 else {
            logError(Data(
                "ditto could not copy Sparkle.framework:\n\(copied.stderr)\n".utf8))
            throw ExitCode(1)
        }
        try thinToArm64(in: destination)

        // @executable_path rather than @loader_path: the executable is what
        // moves into Contents/MacOS, and Frameworks is its sibling.
        let exe = staging.appendingPathComponent("Contents/MacOS/meetfacts")
        let added = run(
            "/usr/bin/install_name_tool",
            ["-add_rpath", "@executable_path/../Frameworks", exe.path])
        if added.status != 0, !added.stderr.contains("would duplicate path") {
            logError(Data(
                "install_name_tool failed:\n\(added.stderr)\n".utf8))
            throw ExitCode(1)
        }

        // Re-sign the framework with our identity. It arrives carrying
        // Sparkle's own signature, and under the hardened runtime a process
        // will not map a library whose Team ID differs from its own — dyld
        // refuses it with "different Team IDs" and the app dies at launch.
        //
        // Inside out, and explicitly rather than with --deep: Sparkle ships
        // helper executables of its own, and each is code that has to be
        // signed before the bundle enclosing it.
        //
        // The XPC services are discovered rather than named. A hardcoded list
        // of Updater.app and Autoupdate missed Downloader.xpc and
        // Installer.xpc entirely, and Apple rejected the notarization for it
        // — "not signed with a valid Developer ID certificate". Anything
        // Sparkle adds later is now covered without this list being edited.
        let versioned = destination.appendingPathComponent("Versions/B", isDirectory: true)
        let xpc = (try? fm.contentsOfDirectory(
            at: versioned.appendingPathComponent("XPCServices", isDirectory: true),
            includingPropertiesForKeys: nil))?
            .filter { $0.pathExtension == "xpc" } ?? []
        let nested =
            xpc + [
                versioned.appendingPathComponent("Updater.app"),
                versioned.appendingPathComponent("Autoupdate"),
                versioned,
            ]
        for item in nested where fm.fileExists(atPath: item.path) {
            try sign(item, identity: identity, label: item.lastPathComponent)
        }
    }

    /// Strip non-arm64 slices from any universal Mach-O inside `directory`.
    private func thinToArm64(in directory: URL) throws {
        for entry in Self.nonArm64Binaries(in: directory) {
            guard let colon = entry.range(of: ": ") else { continue }
            let path = String(entry[..<colon.lowerBound])
            let thinned = run("/usr/bin/lipo", [path, "-thin", "arm64", "-output", path])
            guard thinned.status == 0 else {
                logError(Data(
                    "lipo -thin arm64 failed for \(path):\n\(thinned.stderr)\n".utf8))
                throw ExitCode(1)
            }
        }
    }

    /// One signing call, with the arguments every piece of this bundle needs:
    /// hardened runtime always, a timestamp only where the identity supports
    /// one.
    private func sign(_ url: URL, identity: String, label: String) throws {
        var arguments = ["--force", "--options", "runtime", "--sign", identity]
        arguments.append(Self.usesTimestamp(identity: identity) ? "--timestamp" : "--timestamp=none")
        arguments.append(url.path)
        let result = run("/usr/bin/codesign", arguments)
        guard result.status == 0 else {
            logError(Data(
                "codesign failed for \(label):\n\(result.stderr)\n".utf8))
            throw ExitCode(1)
        }
    }

    /// PrivacyInfo.xcprivacy as this binary carries it (Package.swift,
    /// `-sectcreate __TEXT __privacy_info`): there whatever directory the
    /// build is bundled from. Nil for a build without it.
    static var privacyManifest: Data? {
        var size: UInt = 0
        let header = #dsohandle.assumingMemoryBound(to: mach_header_64.self)
        guard let bytes = getsectiondata(header, "__TEXT", "__privacy_info", &size), size > 0 else { return nil }
        return Data(bytes: bytes, count: Int(size))
    }

    /// Into the bundle's Resources, where macOS looks for it. False if this build has none.
    static func writePrivacyManifest(into resources: URL) -> Bool {
        guard let data = privacyManifest else { return false }
        return (try? data.write(to: resources.appendingPathComponent("PrivacyInfo.xcprivacy"))) != nil
    }

    /// Build a signed .app at `destination`.
    ///
    /// Split out of the installer so `meetfacts bundle` can produce the same
    /// wrapper somewhere else, signed with a Developer ID, for a disk image.
    /// A release artifact has to be the bundle the daemon actually runs —
    /// rebuilding it in a shell script is how the two drift apart.
    @discardableResult
    func makeAppBundle(binary: String, destination: URL, identity: String, profile: URL? = nil) throws -> URL {

        let fm = FileManager.default
        let staging = destination
            .deletingLastPathComponent()
            .appendingPathComponent(".meetfacts.app.staging", isDirectory: true)
        if fm.fileExists(atPath: staging.path) { try fm.removeItem(at: staging) }
        try fm.createDirectory(
            at: staging.appendingPathComponent("Contents/MacOS", isDirectory: true),
            withIntermediateDirectories: true)
        let resources = staging.appendingPathComponent("Contents/Resources", isDirectory: true)
        try fm.createDirectory(at: resources, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: staging) }

        try fm.copyItem(
            at: URL(fileURLWithPath: binary),
            to: staging.appendingPathComponent("Contents/MacOS/meetfacts"))

        // Sparkle is a dynamic framework, so the executable carries an
        // @rpath reference to it. A loose binary has nothing to resolve that
        // against and dies with "Library not loaded" before main() — which is
        // exactly what shipping it without this did. Copy the framework in and
        // point the executable at it.
        try embedFrameworks(into: staging, identity: identity)

        var info = Bundle.main.infoDictionary ?? [:]
        info["CFBundleIdentifier"] = Self.label
        info["CFBundleExecutable"] = "meetfacts"
        info["CFBundlePackageType"] = "APPL"
        info["LSUIElement"] = true
        // Drawn from the same mark as the menu bar (BrandMark), so a bare binary
        // needs no resource beside it; built from a checkout, the layered
        // Assets.car comes too.
        info.merge(AppIcon.bundle(into: resources, binary: binary,
                                  minimumSystem: info["LSMinimumSystemVersion"] as? String ?? "26.0")) { $1 }
        // Start/Stop Recording for Shortcuts and Siri; before signing, so it is sealed.
        IntentsMetadata.write(into: resources, binary: binary,
                              minimumSystem: info["LSMinimumSystemVersion"] as? String ?? "26.0")
        // Also before signing. Never a bundle without it.
        guard Self.writePrivacyManifest(into: resources) else {
            logError(Data("this build carries no PrivacyInfo.xcprivacy\n".utf8))
            throw ExitCode(1)
        }

        let plist = try PropertyListSerialization.data(
            fromPropertyList: info, format: .xml, options: 0)
        try plist.write(to: staging.appendingPathComponent("Contents/Info.plist"), options: .atomic)

        // The designated requirement always pins the identifier, so a
        // reinstall is not "new code" to TCC; a real certificate also pins our
        // team (see designatedRequirement).
        // --options runtime is not optional here. Notarization rejects a
        // bundle without the hardened runtime, and this one had flags=0x0
        // while the bare binary the installer signs had 0x10000 — so the
        // .app was quietly the one artifact that could never be notarized.
        //
        // --timestamp needs Apple's timestamp authority. A self-signed
        // identity has no business contacting it and would just stall; a real
        // Developer ID needs it, because notarization requires a secure
        // timestamp.
        // Hardened-runtime clients need these entitlements in the signature
        // as well as the usage descriptions in Info.plist. Without the
        // calendar one, TCC refuses to display the calendar prompt. Without
        // audio-input, there is no microphone prompt either and no error:
        // the mic opens and delivers zeros, so every meeting is recorded
        // without you in it.
        let entitlementsURL = fm.temporaryDirectory
            .appendingPathComponent("meetfacts-entitlements-\(UUID().uuidString).plist")
        defer { try? fm.removeItem(at: entitlementsURL) }
        //
        // With a provisioning profile (a release), the keychain entitlements
        // it authorises go in too, and the profile beside them in the bundle,
        // sealed by this signature: the items then live in the
        // data-protection keychain, and no build is prompted (holdfn#82).
        if let profile {
            let decoded = try Self.decodeProfile(profile)
            if let problem = Self.profileProblem(decoded, now: Date()) {
                logError(Data("✗ \(profile.lastPathComponent): \(problem)\n".utf8))
                throw ExitCode(1)
            }
            try fm.copyItem(at: profile, to: staging.appendingPathComponent("Contents/embedded.provisionprofile"))
        }
        let entitlements = try PropertyListSerialization.data(
            fromPropertyList: Self.entitlements(profiled: profile != nil),
            format: .xml, options: 0)
        try entitlements.write(to: entitlementsURL, options: .atomic)

        var arguments = [
            "--force",
            "--options", "runtime",
            "--entitlements", entitlementsURL.path,
            "--sign", identity,
            "--identifier", Self.label,
            "--requirements", "=designated => \(Self.designatedRequirement(identity: identity))",
        ]
        arguments.append(Self.usesTimestamp(identity: identity) ? "--timestamp" : "--timestamp=none")
        arguments.append(staging.path)
        let signed = run("/usr/bin/codesign", arguments)
        guard signed.status == 0 else {
            logError(Data(
                "codesign exited \(signed.status):\n\(signed.stderr)\n".utf8))
            throw ExitCode(1)
        }
        guard run("/usr/bin/codesign", ["--verify", "--strict", staging.path]).status == 0,
            Bundle(url: staging)?.bundleIdentifier == Self.label
        else {
            logError(Data("staged bundle failed verification\n".utf8))
            throw ExitCode(1)
        }
        // Apple silicon only: one Intel slice anywhere and Finder calls the
        // app Universal and offers to open it using Rosetta.
        let foreign = Self.nonArm64Binaries(in: staging)
        guard foreign.isEmpty else {
            logError(Data(
                "not arm64 only:\n\(foreign.joined(separator: "\n"))\n".utf8))
            throw ExitCode(1)
        }

        if fm.fileExists(atPath: destination.path) {
            _ = try fm.replaceItemAt(destination, withItemAt: staging)
        } else {
            try fm.moveItem(at: staging, to: destination)
        }
        // Two bundles sharing one identifier is worse than the wrong one:
        // Launch Services resolves to whichever it indexed last, so the
        // LaunchAgent and the notification badge could disagree about which
        // copy is running.
        // Only ever remove a bundle this installer owns: `meetfacts.app` under
        // ~/Applications is a plausible thing to have put there by hand.
        if fm.fileExists(atPath: legacyAppBundleURL.path),
            Bundle(url: legacyAppBundleURL)?.bundleIdentifier == Self.label
        {
            try? fm.removeItem(at: legacyAppBundleURL)
        }
        return destination
    }

    /// What codesign is given — a SHA-1, a name or "-" — and what a person
    /// reads in the output.
    struct SigningIdentity: Equatable {
        let id: String
        let name: String
    }

    /// The bundle's entitlements: the calendar and the microphone always
    /// (see `makeAppBundle`), and with a profile the keychain access group
    /// it authorises. Pure.
    static func entitlements(profiled: Bool) -> [String: Any] {
        var entitlements: [String: Any] = [
            "com.apple.security.personal-information.calendars": true,
            "com.apple.security.device.audio-input": true,
        ]
        guard profiled else { return entitlements }
        entitlements["com.apple.application-identifier"] = "\(teamID).\(label)"
        entitlements["com.apple.developer.team-identifier"] = teamID
        entitlements["keychain-access-groups"] = ["\(teamID).\(label)"]
        return entitlements
    }

    /// Why `profile` (decoded) cannot carry this bundle's entitlements, or
    /// nil. A profile that does not match keeps the app from launching at
    /// all, so the build stops here instead. Pure.
    static func profileProblem(_ profile: [String: Any], now: Date) -> String? {
        let granted = profile["Entitlements"] as? [String: Any] ?? [:]
        let appID = "\(teamID).\(label)"
        guard (profile["TeamIdentifier"] as? [String] ?? []).contains(teamID) else { return "not team \(teamID)'s profile" }
        guard granted["com.apple.application-identifier"] as? String == appID else {
            return "for \(granted["com.apple.application-identifier"] as? String ?? "no app"), not \(appID)"
        }
        guard profile["ProvisionsAllDevices"] as? Bool == true else { return "not a Developer ID profile" }
        guard let expires = profile["ExpirationDate"] as? Date, expires > now else { return "expired" }
        let groups = granted["keychain-access-groups"] as? [String] ?? []
        guard groups.contains(appID) || groups.contains("\(teamID).*") else { return "grants no keychain access group \(appID)" }
        return nil
    }

    /// A .provisionprofile's property list, out of its CMS envelope.
    static func decodeProfile(_ url: URL) throws -> [String: Any] {
        let task = Process()
        task.executableURL = URL(fileURLWithPath: "/usr/bin/security")
        task.arguments = ["cms", "-D", "-i", url.path]
        let pipe = Pipe()
        task.standardOutput = pipe
        task.standardError = FileHandle.nullDevice
        try task.run()
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        task.waitUntilExit()
        guard task.terminationStatus == 0,
            let plist = try PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any]
        else {
            logError(Data("✗ \(url.path) is not a provisioning profile\n".utf8))
            throw ExitCode(1)
        }
        return plist
    }

    /// Every Mach-O under `directory` that is anything but arm64 alone, as
    /// "path: archs". Files lipo cannot read are not Mach-O and are skipped.
    static func nonArm64Binaries(in directory: URL) -> [String] {
        let files = FileManager.default.enumerator(
            at: directory, includingPropertiesForKeys: [.isRegularFileKey])
        var foreign: [String] = []
        while let file = files?.nextObject() as? URL {
            guard (try? file.resourceValues(forKeys: [.isRegularFileKey]))?.isRegularFile == true
            else { continue }
            let lipo = Process()
            lipo.executableURL = URL(fileURLWithPath: "/usr/bin/lipo")
            lipo.arguments = ["-archs", file.path]
            let out = Pipe()
            lipo.standardOutput = out
            lipo.standardError = FileHandle.nullDevice
            guard (try? lipo.run()) != nil else { return ["\(file.path): lipo did not start"] }
            let archs = String(decoding: out.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            lipo.waitUntilExit()
            if lipo.terminationStatus == 0, archs != "arm64" { foreign.append("\(file.path): \(archs)") }
        }
        return foreign
    }

    struct SigningError: Error, CustomStringConvertible {
        let description: String
    }

    /// Our newest Developer ID, else the self-signed identity, else ad-hoc.
    func defaultSigningIdentity() throws -> SigningIdentity { try signingIdentity() }

    private func signingIdentity() throws -> SigningIdentity {
        // A Developer ID first, and not merely for tidiness. The bundle
        // embeds Sparkle.framework, and the hardened runtime's library
        // validation refuses to load a framework whose Team ID differs from
        // the process's. A self-signed certificate has no Team ID at all, so
        // a bundle signed with one cannot load its own framework — dyld
        // rejects it with "different Team IDs" before main() runs.
        if let identity = try Self.chooseDeveloperID(
            Self.developerIDs(in: Self.findIdentities()),
            override: ProcessInfo.processInfo.environment["DEVELOPER_ID_SHA1"])
        {
            return identity
        }
        let found = run("/usr/bin/security", ["find-certificate", "-c", "meetfacts-dev"])
        return found.status == 0
            ? SigningIdentity(id: "meetfacts-dev", name: "meetfacts-dev")
            : SigningIdentity(id: "-", name: "ad-hoc")
    }

    /// `security find-identity -v -p codesigning`, or "" if it cannot run.
    private static func findIdentities() -> String {
        let task = Process()
        task.executableURL = URL(fileURLWithPath: "/usr/bin/security")
        task.arguments = ["find-identity", "-v", "-p", "codesigning"]
        let pipe = Pipe()
        task.standardOutput = pipe
        task.standardError = FileHandle.nullDevice
        guard (try? task.run()) != nil else { return "" }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        task.waitUntilExit()
        return String(data: data, encoding: .utf8) ?? ""
    }

    /// Our team's Developer ID Application identities in `find-identity`
    /// output, once per certificate.
    ///
    /// Once per certificate, not per line: the same certificate in two
    /// keychains (login and System) is listed twice. Keyed and signed by
    /// SHA-1, not by name: a name stops naming one certificate the day a
    /// second is issued, and taking the first match would quietly sign with
    /// whichever the keychain happened to list first.
    static func developerIDs(in output: String) -> [SigningIdentity] {
        var found: [SigningIdentity] = []
        for line in output.split(separator: "\n") {
            guard
                let match = line.wholeMatch(
                    of: /\s*\d+\) ([0-9A-F]{40}) "(Developer ID Application: .+)"/),
                match.2.hasSuffix("(\(teamID))"),
                !found.contains(where: { $0.id == match.1 })
            else { continue }
            found.append(SigningIdentity(id: String(match.1), name: String(match.2)))
        }
        return found
    }

    /// The Developer ID to sign with: the only one there is, else the one
    /// `override` (DEVELOPER_ID_SHA1) names, else the newest certificate
    /// (latest notBefore) — several are all our team's, a renewal or a new
    /// name. nil when there is none, so the caller falls back to a
    /// development identity. Dates that cannot be read or that do not single
    /// out the newest are an error rather than a guess — a guess is how the
    /// wrong certificate ships.
    static func chooseDeveloperID(
        _ found: [SigningIdentity], override: String?,
        notBefore: (String) -> Date? = certificateStart(sha1:)
    ) throws -> SigningIdentity? {
        let listing = found.isEmpty
            ? "  (none)" : found.map { "  \($0.id)  \($0.name)" }.joined(separator: "\n")
        if let override, !override.isEmpty {
            guard let chosen = found.first(where: { $0.id == override.uppercased() }) else {
                throw SigningError(description: """
                    DEVELOPER_ID_SHA1=\(override) is not a Developer ID of team \(teamID) \
                    in the keychain. Found:
                    \(listing)
                    """)
            }
            return chosen
        }
        guard found.count > 1 else { return found.first }
        let starts = found.map { notBefore($0.id) }
        guard !starts.contains(nil), let newest = starts.compactMap({ $0 }).max(),
            starts.filter({ $0 == newest }).count == 1,
            let index = starts.firstIndex(of: newest)
        else {
            throw SigningError(description: """
                \(found.count) Developer ID identities of team \(teamID) in the keychain \
                and their dates do not tell them apart; set DEVELOPER_ID_SHA1 to the one to sign with:
                \(listing)
                """)
        }
        let chosen = found[index]
        logError(Data("""
            using the newest of \(found.count) Developer ID identities: \(chosen.id) \(chosen.name) \
            (set DEVELOPER_ID_SHA1 to choose another)

            """.utf8))
        return chosen
    }

    /// notBefore of the keychain certificate with this SHA-1, or nil when it
    /// cannot be read.
    static func certificateStart(sha1: String) -> Date? {
        let query: [CFString: Any] = [
            kSecClass: kSecClassCertificate, kSecMatchLimit: kSecMatchLimitAll, kSecReturnRef: true,
        ]
        var result: CFTypeRef?
        let oid = kSecOIDX509V1ValidityNotBefore
        guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess,
            let certificate = (result as? [SecCertificate])?.first(where: {
                Insecure.SHA1.hash(data: SecCertificateCopyData($0) as Data)
                    .map { String(format: "%02X", $0) }.joined() == sha1
            }),
            let values = SecCertificateCopyValues(certificate, [oid] as CFArray, nil) as? [CFString: Any],
            let field = values[oid] as? [CFString: Any],
            let seconds = field[kSecPropertyKeyValue] as? NSNumber
        else { return nil }
        return Date(timeIntervalSinceReferenceDate: seconds.doubleValue)
    }
}
