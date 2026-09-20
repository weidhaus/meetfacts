import ArgumentParser
import Foundation

/// Manage quill's LaunchAgent so the daemon starts at login.
///
/// Logs go to ~/Library/Logs, never /tmp: /tmp is world-readable and
/// world-writable, so a predictable path there leaks whatever the daemon
/// prints and lets anyone pre-create the file as a symlink before first run.
///
/// We deliberately do NOT use SMAppService.mainApp here — that requires a full
/// .app bundle. Since quill ships as a single binary in /usr/local/bin, a
/// plain LaunchAgent plist is the simpler, more honest mechanism.
struct Install: ParsableCommand {
    static let configuration = CommandConfiguration(
        abstract: "Install or remove the launch-at-login LaunchAgent."
    )

    @Option(name: .long, help: "Where recordings are saved. Written to the config file, not baked into the agent.")
    var out: String?

    @Flag(name: .long, help: "Register quill to start at login.")
    var launchAtLogin: Bool = false

    @Flag(name: .long, help: "Remove the launch-at-login agent.")
    var uninstall: Bool = false

    func run() throws {
        if launchAtLogin == uninstall {
            FileHandle.standardError.write(Data(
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

    private static let label = "com.patronum.quill"
    /// Earlier installs used this label. Boot it out so the old job cannot
    /// keep a stale binary alive next to the new one.
    private static let formerLabels = ["com.digimata.quill"]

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
        // without one UserNotifications refuses to post — which is why quill's
        // notifications carried the blank osascript badge.
        let bundled = try installAppBundle(binary: binary)
        if retireFormerAgents() {
            print("✓ retired the previous com.digimata.quill agent")
        }

        // Settings go in the config file rather than the plist, so changing
        // one means editing a file and restarting — not reinstalling.
        if let out {
            let url = URL(
                fileURLWithPath: (out as NSString).expandingTildeInPath, isDirectory: true)
            try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
            try Config.set("recordings_dir", to: out)
        }

        let logDir = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Logs", isDirectory: true)
        try FileManager.default.createDirectory(at: logDir, withIntermediateDirectories: true)
        let outLog = logDir.appendingPathComponent("quill.out.log").path
        let errLog = logDir.appendingPathComponent("quill.err.log").path

        let plist: [String: Any] = [
            "Label": Self.label,
            "ProgramArguments": [bundled, "run"],
            "RunAtLoad": true,
            "KeepAlive": ["SuccessfulExit": false] as [String: Any],
            "ProcessType": "Interactive",
            "StandardOutPath": outLog,
            "StandardErrorPath": errLog,
        ]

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
            FileHandle.standardError.write(Data(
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
    }

    private func resolveBinaryPath() throws -> String {
        // /usr/local/bin/quill is the canonical install path. Honor a real
        // location if running from elsewhere (e.g. dev).
        let candidate = "/usr/local/bin/quill"
        if FileManager.default.isExecutableFile(atPath: candidate) {
            return candidate
        }
        // Fall back to the running executable's resolved path.
        let argv0 = CommandLine.arguments.first ?? "quill"
        if argv0.hasPrefix("/"), FileManager.default.isExecutableFile(atPath: argv0) {
            FileHandle.standardError.write(Data(
                "note: /usr/local/bin/quill not found; using \(argv0)\n".utf8
            ))
            return argv0
        }
        FileHandle.standardError.write(Data(
            "couldn't locate the quill binary. install it to /usr/local/bin/quill first.\n".utf8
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
        URL(fileURLWithPath: "/Applications/quill.app", isDirectory: true)
    }

    /// Where the bundle used to live. /Applications is group-writable by admin
    /// users, so putting it there costs no privilege the installer did not
    /// already need for /usr/local/bin — and it is where an install dragged
    /// from a disk image would land, which is where this is headed.
    private var legacyAppBundleURL: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Applications", isDirectory: true)
            .appendingPathComponent("quill.app", isDirectory: true)
    }

    /// Wrap the binary in a minimal .app and return the path to run.
    ///
    /// Two reasons, both about identity. Launch Services ignores the embedded
    /// __TEXT,__info_plist and reports CFBundleIdentifier=NULL for a bare
    /// executable, so UserNotifications refuses to post and quill's alerts come
    /// out wearing the blank osascript badge. And an identifier-pinned
    /// signature gives the running process a code identity that survives
    /// reinstalls, rather than one keyed to the code itself.
    /// Whether this identity can be timestamped. Ad-hoc ("-") cannot, and a
    /// self-signed development certificate should not — only a real one needs
    /// the countersignature that notarization checks for.
    static func usesTimestamp(identity: String) -> Bool {
        identity != "-" && !identity.hasSuffix("-dev")
    }

    /// Install the wrapper the LaunchAgent runs, signed for this machine.
    func installAppBundle(binary: String) throws -> String {
        let exe = appBundleURL.appendingPathComponent("Contents/MacOS/quill")
        guard URL(fileURLWithPath: binary).standardizedFileURL != exe.standardizedFileURL else {
            return exe.path
        }
        try makeAppBundle(binary: binary, destination: appBundleURL, identity: signingIdentity())
        return exe.path
    }

    /// Build a signed .app at `destination`.
    ///
    /// Split out of the installer so `quill bundle` can produce the same
    /// wrapper somewhere else, signed with a Developer ID, for a disk image.
    /// A release artifact has to be the bundle the daemon actually runs —
    /// rebuilding it in a shell script is how the two drift apart.
    @discardableResult
    func makeAppBundle(binary: String, destination: URL, identity: String) throws -> URL {

        let fm = FileManager.default
        let staging = destination
            .deletingLastPathComponent()
            .appendingPathComponent(".quill.app.staging", isDirectory: true)
        if fm.fileExists(atPath: staging.path) { try fm.removeItem(at: staging) }
        try fm.createDirectory(
            at: staging.appendingPathComponent("Contents/MacOS", isDirectory: true),
            withIntermediateDirectories: true)
        let resources = staging.appendingPathComponent("Contents/Resources", isDirectory: true)
        try fm.createDirectory(at: resources, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: staging) }

        try fm.copyItem(
            at: URL(fileURLWithPath: binary),
            to: staging.appendingPathComponent("Contents/MacOS/quill"))

        var info = Bundle.main.infoDictionary ?? [:]
        info["CFBundleIdentifier"] = Self.label
        info["CFBundleExecutable"] = "quill"
        info["CFBundlePackageType"] = "APPL"
        info["LSUIElement"] = true
        // Generated from the same feather as the menu bar, so there is still no
        // resource to ship alongside the binary.
        if let icon = AppIcon.write(into: resources) {
            info["CFBundleIconFile"] = icon
        }

        let plist = try PropertyListSerialization.data(
            fromPropertyList: info, format: .xml, options: 0)
        try plist.write(to: staging.appendingPathComponent("Contents/Info.plist"), options: .atomic)

        // Prefer the same certificate the installer signs with; fall back to
        // ad-hoc. Either way the designated requirement is pinned to the
        // identifier, so a reinstall is not "new code" to TCC.
        // --options runtime is not optional here. Notarization rejects a
        // bundle without the hardened runtime, and this one had flags=0x0
        // while the bare binary the installer signs had 0x10000 — so the
        // .app was quietly the one artifact that could never be notarized.
        //
        // --timestamp needs Apple's timestamp authority. A self-signed
        // identity has no business contacting it and would just stall; a real
        // Developer ID needs it, because notarization requires a secure
        // timestamp.
        var arguments = [
            "--force",
            "--options", "runtime",
            "--sign", identity,
            "--identifier", Self.label,
            "--requirements", "=designated => identifier \"\(Self.label)\"",
        ]
        arguments.append(Self.usesTimestamp(identity: identity) ? "--timestamp" : "--timestamp=none")
        arguments.append(staging.path)
        let signed = run("/usr/bin/codesign", arguments)
        guard signed.status == 0 else {
            FileHandle.standardError.write(Data(
                "codesign exited \(signed.status):\n\(signed.stderr)\n".utf8))
            throw ExitCode(1)
        }
        guard run("/usr/bin/codesign", ["--verify", "--strict", staging.path]).status == 0,
            Bundle(url: staging)?.bundleIdentifier == Self.label
        else {
            FileHandle.standardError.write(Data("staged bundle failed verification\n".utf8))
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
        // Only ever remove a bundle this installer owns: `quill.app` under
        // ~/Applications is a plausible thing to have put there by hand.
        if fm.fileExists(atPath: legacyAppBundleURL.path),
            Bundle(url: legacyAppBundleURL)?.bundleIdentifier == Self.label
        {
            try? fm.removeItem(at: legacyAppBundleURL)
        }
        return destination
    }

    /// The self-signed identity if present, else ad-hoc.
    func defaultSigningIdentity() -> String { signingIdentity() }

    private func signingIdentity() -> String {
        let found = run("/usr/bin/security", ["find-certificate", "-c", "quill-dev"])
        return found.status == 0 ? "quill-dev" : "-"
    }
}
