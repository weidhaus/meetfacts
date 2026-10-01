import Darwin
import Foundation

/// Who macOS holds responsible for this process's permission requests.
///
/// TCC does not record the process that called — it records the *responsible*
/// process, which for a binary launched from a terminal is the terminal app
/// that owns the session. Not the shell in between: naming `zsh` in a message
/// about permissions is useless, because `zsh` is not what appears in the
/// Privacy panes and not what the grant attaches to.
///
/// This is the whole reason meetfacts's permissions kept landing on the wrong
/// identity — grants made from a terminal attach to iTerm, while the daemon
/// runs as meetfacts.app and stays blocked.
enum Responsible {
    /// The nearest ancestor living inside a .app bundle, by bundle name
    /// (`iTerm.app`), or nil when there is none — which is the case under
    /// launchd, where meetfacts is responsible for itself.
    static func appName() -> String? {
        var pid = getppid()
        // Bounded: a corrupt or cyclic parent chain must not spin here.
        for _ in 0..<12 {
            guard pid > 1 else { return nil }
            if let path = path(of: pid), let app = appName(fromExecutablePath: path) {
                return app
            }
            guard let parent = parentPID(of: pid) else { return nil }
            pid = parent
        }
        return nil
    }

    /// The app a bundle executable belongs to, or nil for a loose binary.
    ///
    /// The *outermost* .app in the path, not the innermost. Apps nest helper
    /// bundles inside themselves — "Claude.app/Contents/Frameworks/Claude
    /// Helper.app" — and macOS holds the containing app responsible, not the
    /// helper. Naming the helper is no better than naming `zsh`: it is not
    /// what the grant attaches to and not what the Privacy pane lists.
    ///
    /// Same collapse AudioProcesses.rootBundleID does for Chrome and Slack
    /// helpers, one directory level up.
    static func appName(fromExecutablePath path: String) -> String? {
        // Require a bundle executable, so a stray ".app" in some unrelated
        // directory name cannot masquerade as one.
        guard path.contains(".app/Contents/MacOS/") else { return nil }
        return (path as NSString).pathComponents.first { $0.hasSuffix(".app") }
    }

    /// Name for the identity a request made now would be recorded against.
    static func describe() -> String {
        appName() ?? "this process"
    }

    /// True when nothing above us is an app — i.e. we are running under
    /// launchd, as the agent, and are responsible for ourselves.
    static var isSelfResponsible: Bool { appName() == nil }

    private static func path(of pid: pid_t) -> String? {
        var buffer = [CChar](repeating: 0, count: Int(4 * MAXPATHLEN))
        guard proc_pidpath(pid, &buffer, UInt32(buffer.count)) > 0 else { return nil }
        let bytes = buffer.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }
        return String(decoding: bytes, as: UTF8.self)
    }

    private static func parentPID(of pid: pid_t) -> pid_t? {
        var info = kinfo_proc()
        var size = MemoryLayout<kinfo_proc>.stride
        var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_PID, pid]
        guard sysctl(&mib, 4, &info, &size, nil, 0) == 0, size > 0 else { return nil }
        let parent = info.kp_eproc.e_ppid
        return parent > 0 ? parent : nil
    }
}
