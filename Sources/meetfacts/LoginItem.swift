import Foundation

/// The launch-at-login LaunchAgent, as a thing that can be switched on and off.
///
/// Extracted so the menu-bar toggle and `meetfacts install` write byte-identical
/// plists — the toggle existing only as a CLI flag meant a user who installed
/// by dragging the app out of a disk image had no way to reach it at all.
///
/// Enabling deliberately does NOT bootstrap, and disabling does NOT boot out.
/// Both would act on the running process: bootstrapping from a Finder-launched
/// copy starts a second one beside it, and booting out kills the very app whose
/// menu the user just clicked. Writing the plist is what "open at login" means,
/// and it is all this does. `install --launch-at-login` still loads it
/// immediately, because there the daemon is the thing being installed.
enum LoginItem {
    static let label = "com.meetfacts.Meetfacts"

    static var plistURL: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/LaunchAgents", isDirectory: true)
            .appendingPathComponent("\(label).plist")
    }

    static var isEnabled: Bool {
        FileManager.default.fileExists(atPath: plistURL.path)
    }

    /// Whether open at login starts this copy. `stale` carries the
    /// executable the plist starts instead, empty when it can't be read: the
    /// app moved or renamed, the next login starts nothing, or an old copy,
    /// while the plist is still there.
    enum Status: Equatable { case off, ok, stale(String) }

    static var status: Status { status(plist: plistURL, executable: Bundle.main.executablePath) }

    /// Pure but for reading `plist`. Paths are compared with links resolved,
    /// and regardless of case where the volume `executable` is on ignores it.
    static func status(plist: URL, executable: String?) -> Status {
        guard FileManager.default.fileExists(atPath: plist.path) else { return .off }
        let starts = program(in: plist) ?? ""
        guard let executable else { return .ok }
        let here = URL(fileURLWithPath: executable)
        let caseless = (try? here.resourceValues(forKeys: [.volumeSupportsCaseSensitiveNamesKey]))?
            .volumeSupportsCaseSensitiveNames == false
        func resolved(_ path: String) -> String {
            let path = URL(fileURLWithPath: path).resolvingSymlinksInPath().path
            return caseless ? path.lowercased() : path
        }
        return !starts.isEmpty && resolved(starts) == resolved(executable) ? .ok : .stale(starts)
    }

    /// The executable the plist at `url` starts, or nil when it can't be read.
    static func program(in url: URL) -> String? {
        (agent(at: url)?["ProgramArguments"] as? [String])?.first
    }

    private static func agent(at url: URL) -> [String: Any]? {
        (try? Data(contentsOf: url))
            .flatMap { try? PropertyListSerialization.propertyList(from: $0, format: nil) as? [String: Any] }
    }

    /// At launch: a plist that starts a copy that is gone now starts this
    /// one, and the log says so. Only from a real install — an app bundle,
    /// not on its disk image or translocated (`AppLocation`), not a bare
    /// binary, not under /Volumes — whose path is still there at the next
    /// login. A plist that starts another copy still there is left alone:
    /// any copy opened once, a second one in Downloads, took open at login
    /// over. Settings says so and offers to change it. True when it rewrote one.
    @discardableResult static func repairIfStale() -> Bool {
        repairIfStale(
            plist: plistURL, executable: Bundle.main.executablePath,
            installed: Bundle.main.bundlePath.hasSuffix(".app") && !AppLocation.isTemporary)
    }

    /// The rest of the plist is kept as it is; one that can't be read is
    /// written new.
    static func repairIfStale(plist url: URL, executable: String?, installed: Bool) -> Bool {
        guard installed, let executable,
            !URL(fileURLWithPath: executable).resolvingSymlinksInPath().path.hasPrefix("/Volumes/"),
            case .stale(let was) = status(plist: url, executable: executable),
            !FileManager.default.isExecutableFile(atPath: was)
        else { return false }
        do {
            var agent = agent(at: url) ?? [:]
            var arguments = agent["ProgramArguments"] as? [String] ?? []
            if agent.isEmpty {
                let logs = try logPaths()
                agent = plist(executable: executable, outLog: logs.out, errLog: logs.err)
            } else if arguments.isEmpty {
                agent["ProgramArguments"] = [executable, "run"]
            } else {
                arguments[0] = executable
                agent["ProgramArguments"] = arguments
            }
            try PropertyListSerialization.data(fromPropertyList: agent, format: .xml, options: 0)
                .write(to: url, options: .atomic)
        } catch {
            FileHandle.standardError.write(Data("open at login: couldn’t point \(url.path) at this copy: \(error)\n".utf8))
            return false
        }
        FileHandle.standardError.write(Data(
            "open at login started \(was.isEmpty ? "nothing that could be read" : was) — now \(executable)\n".utf8))
        return true
    }

    /// The agent definition. Shared with `install` so there is one source of
    /// truth for what the daemon is launched with.
    static func plist(executable: String, outLog: String, errLog: String) -> [String: Any] {
        [
            "Label": label,
            "ProgramArguments": [executable, "run"],
            "RunAtLoad": true,
            "KeepAlive": ["SuccessfulExit": false] as [String: Any],
            "ProcessType": "Interactive",
            "StandardOutPath": outLog,
            "StandardErrorPath": errLog,
        ]
    }

    static func logPaths() throws -> (out: String, err: String) {
        let dir = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Logs", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return (
            dir.appendingPathComponent("meetfacts.out.log").path,
            dir.appendingPathComponent("meetfacts.err.log").path
        )
    }

    /// The LaunchAgent's logs are cut back at launch once past `logLimit`,
    /// to their last `logKept`: nothing rotated them. About 0.3 MB a year,
    /// so this is for a run that goes wrong and logs in a loop.
    static let logLimit: UInt64 = 5 << 20
    static let logKept: UInt64 = 1 << 20

    /// Cut the log at `path` to its last `logKept`, from a line's start,
    /// once it is past `logLimit`. In place: launchd holds it open for
    /// appending, and a file renamed over it would be written to no more.
    /// True when it cut it, which the log then says.
    @discardableResult
    static func trimLog(at path: String, limit: UInt64 = logLimit, kept: UInt64 = logKept) -> Bool {
        guard let handle = FileHandle(forUpdatingAtPath: path) else { return false }
        defer { try? handle.close() }
        guard let size = try? handle.seekToEnd(), size > limit else { return false }
        do {
            try handle.seek(toOffset: size - kept)
            var tail = try handle.readToEnd() ?? Data()
            // ponytail: a line logged between this read and the cut is lost.
            if let newline = tail.firstIndex(of: 0x0A) { tail = tail[tail.index(after: newline)...] }
            try handle.truncate(atOffset: 0)
            try handle.write(contentsOf: tail)
        } catch {
            return false
        }
        FileHandle.standardError.write(Data(
            "cut \((path as NSString).lastPathComponent) from \(size >> 20) MB to its last \(kept >> 20) MB\n".utf8))
        return true
    }

    static func write(executable: String) throws {
        let logs = try logPaths()
        let url = plistURL
        try FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let data = try PropertyListSerialization.data(
            fromPropertyList: plist(executable: executable, outLog: logs.out, errLog: logs.err),
            format: .xml,
            options: 0)
        try data.write(to: url, options: .atomic)
    }

    /// Switch it on or off. One implementation, because the menu bar and the
    /// settings window both offer this and a toggle that disagrees with
    /// itself is worse than one that does not exist.
    ///
    /// Never for a copy running from its disk image (`AppLocation`): the
    /// path written would be gone by the next login.
    static func set(enabled: Bool) throws {
        if enabled {
            guard !AppLocation.isTemporary else { throw MoveFirst() }
            guard let executable = Bundle.main.executablePath else {
                throw CocoaError(.fileNoSuchFile)
            }
            try write(executable: executable)
        } else {
            try remove()
        }
    }

    struct MoveFirst: LocalizedError {
        var errorDescription: String? { "Move Meetfacts to Applications first, then turn this on." }
    }

    static func remove() throws {
        let url = plistURL
        guard FileManager.default.fileExists(atPath: url.path) else { return }
        try FileManager.default.removeItem(at: url)
    }
}
