import CoreAudio
import Foundation
import IOKit

/// Enumerate and resolve microphone input devices.
///
/// AVAudioEngine follows the system default input unless told otherwise, which
/// is wrong for anyone with a headset, an interface, or a virtual device they
/// do not want meetfacts listening through.
enum AudioDevices {
    struct Device: Equatable {
        let id: AudioDeviceID
        let uid: String
        let name: String
    }

    /// Every device with at least one input channel, in system order —
    /// except the ones no person ever meant to pick.
    static func inputs() -> [Device] {
        allDeviceIDs().compactMap { id in
            guard inputChannelCount(id) > 0 else { return nil }
            guard let name = stringProperty(id, kAudioObjectPropertyName),
                let uid = stringProperty(id, kAudioDevicePropertyDeviceUID),
                !isPlumbing(uid: uid, name: name)
            else { return nil }
            return Device(id: id, uid: uid, name: name)
        }
    }

    /// Aggregates macOS and meetfacts build for themselves.
    ///
    /// `CADefaultDeviceAggregate-38903-4` is CoreAudio's own wrapper around
    /// the default device; `meetfacts-tap` is the aggregate the system-audio tap
    /// runs on. Both appear as real input devices and neither is a microphone
    /// — choosing one records silence, or records meetfacts recording itself.
    ///
    /// Matched on the name as well as the uid because the private aggregate
    /// meetfacts creates gets a fresh UUID for a uid every time.
    static func isPlumbing(uid: String, name: String) -> Bool {
        let haystack = uid + " " + name
        return ["CADefaultDeviceAggregate", "meetfacts-tap", "holdfn-tap"]
            .contains { haystack.localizedCaseInsensitiveContains($0) }
    }

    /// A MacBook cuts its built-in microphone in hardware while the lid is
    /// shut, and the mic then sends exact zeros — on a desk with an external
    /// display, that is most of the time. Read from the power-management
    /// root; a Mac without a lid reads as open.
    static func isLidClosed() -> Bool {
        let root = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("IOPMrootDomain"))
        guard root != 0 else { return false }
        defer { IOObjectRelease(root) }
        let value = IORegistryEntryCreateCFProperty(
            root, "AppleClamshellState" as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue()
        return (value as? Bool) ?? false
    }

    static func defaultInput() -> Device? {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDefaultInputDevice,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain)
        var id = AudioDeviceID(0)
        var size = UInt32(MemoryLayout<AudioDeviceID>.size)
        guard
            AudioObjectGetPropertyData(
                AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size, &id) == noErr
        else { return nil }
        return inputs().first { $0.id == id }
    }

    /// Resolve a user-supplied string to a device.
    ///
    /// Matched in order of how specific the match is — an exact UID beats an
    /// exact name beats a prefix — so `--input-device "MacBook"` works without
    /// letting a vague substring silently outrank an exact match.
    static func find(_ query: String, in devices: [Device] = inputs()) -> Device? {
        let q = query.lowercased()
        return devices.first { $0.uid.lowercased() == q }
            ?? devices.first { $0.name.lowercased() == q }
            ?? devices.first { $0.name.lowercased().hasPrefix(q) }
            ?? devices.first { $0.name.lowercased().contains(q) }
    }

    // MARK: - CoreAudio plumbing

    private static func allDeviceIDs() -> [AudioDeviceID] {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDevices,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain)
        var size: UInt32 = 0
        guard
            AudioObjectGetPropertyDataSize(
                AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size) == noErr,
            size > 0
        else { return [] }
        var ids = [AudioDeviceID](repeating: 0, count: Int(size) / MemoryLayout<AudioDeviceID>.size)
        guard
            AudioObjectGetPropertyData(
                AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size, &ids) == noErr
        else { return [] }
        return ids
    }

    private static func inputChannelCount(_ id: AudioDeviceID) -> Int {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyStreamConfiguration,
            mScope: kAudioDevicePropertyScopeInput,
            mElement: kAudioObjectPropertyElementMain)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(id, &address, 0, nil, &size) == noErr, size > 0 else {
            return 0
        }
        let raw = UnsafeMutableRawPointer.allocate(
            byteCount: Int(size), alignment: MemoryLayout<AudioBufferList>.alignment)
        defer { raw.deallocate() }
        guard AudioObjectGetPropertyData(id, &address, 0, nil, &size, raw) == noErr else { return 0 }
        let list = UnsafeMutableAudioBufferListPointer(
            raw.assumingMemoryBound(to: AudioBufferList.self))
        return list.reduce(0) { $0 + Int($1.mNumberChannels) }
    }

    private static func stringProperty(
        _ id: AudioDeviceID, _ selector: AudioObjectPropertySelector
    ) -> String? {
        var address = AudioObjectPropertyAddress(
            mSelector: selector,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain)
        // Unmanaged, not CFString: CoreAudio hands back a +1 reference, and
        // pointing at an ARC-managed CFString variable is undefined.
        var value: Unmanaged<CFString>?
        var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        guard AudioObjectGetPropertyData(id, &address, 0, nil, &size, &value) == noErr,
            let cf = value?.takeRetainedValue()
        else { return nil }
        return cf as String
    }
}
