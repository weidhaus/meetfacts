import AppKit
import CoreAudio
import Darwin
import Foundation

/// Enumerate the processes Core Audio knows are playing audio.
///
/// A global tap records everything the Mac plays — notification chimes, music,
/// a video in another tab — and all of it lands in the meeting transcript.
/// Core Audio can scope a tap to specific processes instead, so this resolves
/// the audio process objects into something a person can choose from.
enum AudioProcesses {
    struct Process: Equatable {
        /// The Core Audio object id — what CATapDescription wants.
        let objectID: AudioObjectID
        let pid: pid_t
        /// Display name, e.g. "Google Chrome". Falls back to the bundle id or
        /// pid for processes with no running application (helpers, daemons).
        let name: String
        /// Bundle identifier, when the process has one. Stable across launches,
        /// unlike the pid, so this is what gets written to config.
        let bundleID: String?
    }

    /// Chrome, Slack, Discord and every other Electron app play audio through a
    /// *helper* process, not the main one — `com.google.Chrome.helper`, never
    /// `com.google.Chrome`, which does not appear in the process list at all.
    /// Selecting the app people recognise therefore has to match its helpers
    /// too, or the tap captures silence.
    static func rootBundleID(_ bundleID: String) -> String {
        guard let range = bundleID.range(of: ".helper", options: .caseInsensitive) else {
            return bundleID
        }
        return String(bundleID[bundleID.startIndex..<range.lowerBound])
    }

    /// The apps a person could sensibly choose, collapsed to one entry each.
    ///
    /// Processes with no bundle id — daemons like `corespeechd`, and meetfacts and
    /// holdfn themselves — are omitted: they cannot be matched reliably across
    /// launches, and nobody would pick them.
    static func all() -> [Process] {
        var byRoot: [String: Process] = [:]
        for id in processObjectIDs() {
            guard let pid = pid(of: id),
                let bundleID = NSRunningApplication(processIdentifier: pid)?.bundleIdentifier
            else { continue }
            let root = rootBundleID(bundleID)
            if byRoot[root] != nil { continue }
            byRoot[root] = Process(
                objectID: id, pid: pid, name: displayName(forRoot: root, fallbackPID: pid),
                bundleID: root)
        }
        return byRoot.values.sorted {
            $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending
        }
    }

    /// Prefer the parent app's own name ("Google Chrome") over the helper's
    /// ("Google Chrome Helper"), which is what the audio process reports.
    private static func displayName(forRoot root: String, fallbackPID: pid_t) -> String {
        if let parent = NSRunningApplication.runningApplications(withBundleIdentifier: root).first,
            let name = parent.localizedName
        {
            return name
        }
        let raw = NSRunningApplication(processIdentifier: fallbackPID)?.localizedName
            ?? processName(fallbackPID) ?? root
        // Strip a trailing " Helper" so the list reads like the Dock does.
        return raw.replacingOccurrences(
            of: " Helper", with: "", options: [.caseInsensitive, .backwards])
    }

    /// Every Core Audio object id belonging to `bundleIDs`.
    ///
    /// Resolved at record start, not when the choice is made: Chrome spawns and
    /// retires renderer processes constantly, so ids captured earlier would be
    /// stale by the time a meeting begins.
    static func objectIDs(forBundleIDs bundleIDs: [String]) -> [AudioObjectID] {
        guard !bundleIDs.isEmpty else { return [] }
        let wanted = Set(bundleIDs.map(rootBundleID))
        return processObjectIDs().filter { id in
            guard let pid = pid(of: id),
                let bundle = NSRunningApplication(processIdentifier: pid)?.bundleIdentifier
            else { return false }
            // Match the app and every helper it plays audio through.
            return wanted.contains(rootBundleID(bundle))
        }
    }

    /// meetfacts and holdfn capture the microphone themselves — holdfn holds it
    /// open for its whole idle window — so their own capture must never be
    /// mistaken for a meeting.
    static let ownBundleIDs: Set<String> = ["com.meetfacts.Meetfacts", "com.holdfn.HoldFn"]

    /// Bundle ids of processes currently capturing microphone input, excluding
    /// our own.
    ///
    /// Far sharper than asking whether the input device is busy: that says only
    /// that *something* is recording, which holdfn satisfies most of the time.
    /// This says which app, so a call can be told apart from our own recording.
    static func capturingBundleIDs() -> Set<String> {
        var result = Set<String>()
        for id in processObjectIDs() {
            guard isRunningInput(id), let pid = pid(of: id) else { continue }
            guard let bundle = bundleID(forPID: pid) else { continue }
            let root = rootBundleID(bundle)
            if !ownBundleIDs.contains(root) { result.insert(root) }
        }
        return result
    }

    /// A helper process has no NSRunningApplication of its own — Chrome's audio
    /// helper reports no bundle id at all — so fall back to its parent, which
    /// is the app people would name.
    private static func bundleID(forPID pid: pid_t) -> String? {
        if let direct = NSRunningApplication(processIdentifier: pid)?.bundleIdentifier {
            return direct
        }
        var info = kinfo_proc()
        var size = MemoryLayout<kinfo_proc>.size
        var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_PID, pid]
        guard sysctl(&mib, 4, &info, &size, nil, 0) == 0 else { return nil }
        let parent = info.kp_eproc.e_ppid
        guard parent > 1 else { return nil }
        return NSRunningApplication(processIdentifier: parent)?.bundleIdentifier
    }

    private static func isRunningInput(_ objectID: AudioObjectID) -> Bool {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioProcessPropertyIsRunningInput,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain)
        var value: UInt32 = 0
        var size = UInt32(MemoryLayout<UInt32>.size)
        guard AudioObjectGetPropertyData(objectID, &address, 0, nil, &size, &value) == noErr
        else { return false }
        return value != 0
    }

    // MARK: - CoreAudio plumbing

    private static func processObjectIDs() -> [AudioObjectID] {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyProcessObjectList,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain)
        var size: UInt32 = 0
        guard
            AudioObjectGetPropertyDataSize(
                AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size) == noErr,
            size > 0
        else { return [] }
        var ids = [AudioObjectID](repeating: 0, count: Int(size) / MemoryLayout<AudioObjectID>.size)
        guard
            AudioObjectGetPropertyData(
                AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size, &ids) == noErr
        else { return [] }
        return ids
    }

    private static func pid(of objectID: AudioObjectID) -> pid_t? {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioProcessPropertyPID,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain)
        var value: pid_t = 0
        var size = UInt32(MemoryLayout<pid_t>.size)
        guard AudioObjectGetPropertyData(objectID, &address, 0, nil, &size, &value) == noErr,
            value > 0
        else { return nil }
        return value
    }

    /// Last-resort name for a process with no NSRunningApplication.
    private static func processName(_ pid: pid_t) -> String? {
        var buffer = [CChar](repeating: 0, count: 256)
        guard proc_name(pid, &buffer, UInt32(buffer.count)) > 0 else { return nil }
        let bytes = buffer.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }
        return String(decoding: bytes, as: UTF8.self)
    }
}
