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
            "ProgramArguments": [binary, "run"],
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
        print("  binary: \(binary)")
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
        let task = Process()
        task.launchPath = "/bin/launchctl"
        task.arguments = args
        let errPipe = Pipe()
        task.standardError = errPipe
        task.standardOutput = Pipe()
        do {
            try task.run()
        } catch {
            return (-1, "\(error)")
        }
        task.waitUntilExit()
        let err = String(
            data: errPipe.fileHandleForReading.readDataToEndOfFile(),
            encoding: .utf8
        ) ?? ""
        return (task.terminationStatus, err)
    }
}
