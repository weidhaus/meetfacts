import AppKit
import CoreImage
import Darwin
import Foundation
import Observation
import SystemConfiguration

/// Meetfacts' side of HoldFn Link (`MacLink.swift`): Settings › iPhone's
/// switch, the pairing it shows as a QR code, and the server while it is on.
///
/// Off until the owner turns it on (`iphone_server` in the settings file).
/// The pairing (its id and key) is kept in `iphone-link.json` beside the
/// settings file, readable by this user only, and made again by Reset
/// Pairing, which shuts out every phone paired before. HoldFn on the same Mac
/// has its own pairing and port: the phone can pair with either or both.
@MainActor @Observable
final class LinkHost {
    static let shared = LinkHost()

    private(set) var isOn = Config.load()?[LinkHost.configKey] as? Bool ?? false
    private(set) var pairing: MacLink.Pairing?
    /// The last phone, and what it last did.
    private(set) var seen: LinkServer.Seen?
    /// Why the server isn't listening, in a sentence.
    private(set) var problem: String?
    /// The addresses in the QR code now.
    private(set) var hosts: [String] = []
    /// Tailscale on this Mac: its tailnet name goes into the QR code too.
    private(set) var tailscale: Tailscale = .notInstalled
    /// Looking up the addresses and Tailscale, off the main thread.
    private(set) var starting = false
    /// The other app's server on this Mac, while on: the QR code pairs it too.
    private(set) var sibling: MacLink.Pairing?

    @ObservationIgnored private var server: LinkServer?
    /// Bumped by every start and stop, so a lookup that ends late is dropped.
    @ObservationIgnored private var generation = 0

    static let configKey = "iphone_server"
    nonisolated static let syncKey = "iphone_sync"

    /// Settings › iPhone › Sync Meetings: off until the owner turns it on.
    private(set) var syncsMeetings = Config.load()?[LinkHost.syncKey] as? Bool ?? false

    /// Read by the server off the main actor, from the settings file.
    nonisolated static var syncAllowed: Bool { Config.load()?[syncKey] as? Bool ?? false }

    func set(sync: Bool) {
        syncsMeetings = sync
        try? Config.set(Self.syncKey, to: sync)
    }

    /// At launch: the server, if it was on.
    func startIfOn() {
        if isOn { start() }
    }

    func set(on: Bool) {
        isOn = on
        try? Config.set(Self.configKey, to: on)
        if on { start() } else { stop() }
    }

    /// Again, after Tailscale was turned on or the network changed.
    func refresh() {
        if isOn { start() }
    }

    /// A new id and key: every phone paired before is shut out.
    func resetPairing() {
        stop()
        try? FileManager.default.removeItem(at: Self.file)
        pairing = nil
        seen = nil
        if isOn { start() }
    }

    /// Settings › iPhone as a screenshot shows it: on, with a made-up pairing,
    /// addresses and phone, never this Mac's. Nothing listens.
    func showPreview(tailscale: Tailscale = .connected(name: "studio.example.ts.net")) {
        isOn = true
        syncsMeetings = true
        problem = nil
        pairing = MacLink.Pairing.make(app: .meetfacts, name: "Studio", hosts: [], port: MacLink.App.meetfacts.defaultPort)
        self.tailscale = tailscale
        hosts = ["192.168.1.20", "100.84.1.2", "studio.local"] + (tailscale.name.map { [$0] } ?? [])
        seen = LinkServer.Seen(device: "iPhone", at: Date().addingTimeInterval(-300), job: "Transcribed a recording")
    }

    /// The QR code: the pairing with the addresses this Mac has now.
    var qrURL: URL? {
        guard var pairing else { return nil }
        pairing.hosts = hosts
        pairing.port = server?.port ?? pairing.port
        var other = sibling
        other?.hosts = hosts
        return pairing.url(with: other)
    }

    private func start() {
        stop()
        // Asked each time the server starts (Tailscale can be turned on since),
        // off the main thread: the Tailscale command can take seconds.
        let started = generation
        starting = true
        problem = nil
        Task {
            let (tailscale, addresses, name, sibling) = await Task.detached {
                (Tailscale.current(), Self.addresses(), Self.computerName(), MacLink.sibling(of: .meetfacts))
            }.value
            guard started == generation, isOn else { return }
            starting = false
            self.sibling = sibling
            listen(tailscale: tailscale, addresses: addresses, name: name)
        }
    }

    private func listen(tailscale: Tailscale, addresses: [String], name: String) {
        self.tailscale = tailscale
        hosts = addresses + (tailscale.name.map { [$0] } ?? [])
        let pairing = Self.loadPairing() ?? Self.save(MacLink.Pairing.make(
            app: .meetfacts, name: name, hosts: hosts, port: MacLink.App.meetfacts.defaultPort))
        self.pairing = pairing
        var current = pairing
        current.hosts = hosts
        let server = LinkServer(pairing: current, work: MeetfactsLinkWork(),
                                version: Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "dev")
        server.onChange = { [weak self, weak server] in
            MainActor.assumeIsolated { self?.seen = server?.seen }
        }
        do {
            try server.start()
            self.server = server
            problem = nil
        } catch {
            problem = "Meetfacts couldn't listen for your iPhone: \(error.localizedDescription)"
        }
    }

    private func stop() {
        generation += 1
        starting = false
        server?.stop()
        server = nil
    }

    // MARK: The pairing file

    static var file: URL { Config.path.deletingLastPathComponent().appendingPathComponent("iphone-link.json") }

    private static func loadPairing() -> MacLink.Pairing? {
        guard let data = try? Data(contentsOf: file) else { return nil }
        return try? JSONDecoder().decode(MacLink.Pairing.self, from: data)
    }

    private static func save(_ pairing: MacLink.Pairing) -> MacLink.Pairing {
        do {
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            let data = try JSONEncoder().encode(pairing)
            FileManager.default.createFile(atPath: file.path, contents: data, attributes: [.posixPermissions: 0o600])
            try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
        } catch {
            logError(Data("iPhone pairing not saved: \(error.localizedDescription)\n".utf8))
        }
        return pairing
    }

    // MARK: Addresses

    /// IPv4 addresses a phone could reach: the LAN's (en*, bridge*) and a
    /// VPN's such as Tailscale (utun*, 100.64.0.0/10), and the `.local` name.
    /// Never loopback or link-local.
    nonisolated static func addresses() -> [String] {
        var found: [String] = []
        var list: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&list) == 0, let first = list else { return found }
        defer { freeifaddrs(list) }
        for pointer in sequence(first: first, next: { $0.pointee.ifa_next }) {
            let entry = pointer.pointee
            guard let address = entry.ifa_addr, address.pointee.sa_family == UInt8(AF_INET),
                  entry.ifa_flags & UInt32(IFF_UP) != 0, entry.ifa_flags & UInt32(IFF_LOOPBACK) == 0 else { continue }
            let name = String(cString: entry.ifa_name)
            guard ["en", "bridge", "utun"].contains(where: name.hasPrefix) else { continue }
            var host = [CChar](repeating: 0, count: Int(NI_MAXHOST))
            guard getnameinfo(address, socklen_t(address.pointee.sa_len), &host, socklen_t(host.count), nil, 0, NI_NUMERICHOST) == 0 else { continue }
            let ip = String(cString: host)
            if ip.hasPrefix("169.254.") { continue }
            if name.hasPrefix("utun") && !isCGNAT(ip) { continue }
            if !found.contains(ip) { found.append(ip) }
        }
        // SystemConfiguration, not Host.current().names: that one resolves
        // every name over the network and can stall for many seconds.
        if let local = SCDynamicStoreCopyLocalHostName(nil) as String?, !local.isEmpty { found.append("\(local).local") }
        return Array(found.prefix(5))
    }

    /// "Constantin's Mac Studio", as Sharing in System Settings names it.
    nonisolated static func computerName() -> String {
        (SCDynamicStoreCopyComputerName(nil, nil) as String?).flatMap { $0.isEmpty ? nil : $0 } ?? "Mac"
    }

    /// Tailscale's range, 100.64.0.0/10.
    nonisolated static func isCGNAT(_ ip: String) -> Bool {
        let parts = ip.split(separator: ".").compactMap { Int($0) }
        return parts.count == 4 && parts[0] == 100 && (64...127).contains(parts[1])
    }

    // MARK: QR code

    /// Black on white, as scanners expect, scaled without smoothing.
    static func qrImage(_ url: URL, points: CGFloat) -> NSImage? {
        guard let filter = CIFilter(name: "CIQRCodeGenerator") else { return nil }
        filter.setValue(Data(url.absoluteString.utf8), forKey: "inputMessage")
        filter.setValue("M", forKey: "inputCorrectionLevel")
        guard let output = filter.outputImage else { return nil }
        let scale = (points * 2) / output.extent.width
        let scaled = output.transformed(by: CGAffineTransform(scaleX: scale, y: scale))
        let rep = NSCIImageRep(ciImage: scaled)
        let image = NSImage(size: NSSize(width: points, height: points))
        image.addRepresentation(rep)
        return image
    }
}

/// What Meetfacts does for a phone: its speech engine (Parakeet or oMLX, as
/// chosen in Settings › Models), speakers told apart with the voices it
/// knows named, and summaries by its summary engine. Nothing is kept: the
/// upload is deleted when the job ends, and nothing joins the library.
struct MeetfactsLinkWork: LinkWork {
    func abilities() async -> ([MacLink.Ability], String) {
        let sync: [MacLink.Ability] = LinkHost.syncAllowed ? [.sync] : []
        guard Config.transcriptionEnabled() else { return (sync, "") }
        var can: [MacLink.Ability] = [.transcribe] + sync
        if Config.diarizationEnabled() { can.append(.speakers) }
        if case .engine = await Summarizer.resolveEngine() { can.append(.summarise) }
        let engine = Config.transcriptionEngine()
        let local = engine == "cohere-nano" ? "Cohere 2 Nano" : "Parakeet v3"
        return (can, engine == "omlx" ? "oMLX \(Config.transcriptionModel() ?? "")".trimmingCharacters(in: .whitespaces) : local)
    }

    /// The recordings folder, while Settings › iPhone › Sync Meetings is on.
    func library() async -> FolderLibrary? {
        LinkHost.syncAllowed ? FolderLibrary(root: Config.resolveRoot(cliOverride: nil)) : nil
    }

    func transcribe(_ file: URL, speakers: Bool, language: String?,
                    progress: @escaping @Sendable (Double) -> Void) async throws -> MacLink.Transcript {
        guard Config.transcriptionEnabled() else { throw MacLink.Failure("Transcription is off in Meetfacts on your Mac.") }
        let engine: TranscriptionEngine = Config.transcriptionEngine() == "omlx"
            ? OMLXSpeechEngine(requested: Config.transcriptionModel() ?? "")
            : (LocalModel.speech(forConfigured: Config.transcriptionEngine()) ?? .parakeetV3).engine()
        try await engine.prepare()
        progress(0.1)
        let segments: [TranscriptSegment]
        do {
            segments = try await engine.transcribe(file)
        } catch {
            await engine.release()
            throw error
        }
        await engine.release()
        progress(0.8)
        var labels = segments.map { _ in "" }
        var separated = false
        if speakers, Config.diarizationEnabled(), segments.contains(where: \.timed) {
            do {
                let result = try await SpeakerDiarizer(threshold: Config.diarizationThreshold() ?? SpeakerDiarizer.meetingThreshold)
                    .diarize(file)
                labels = await MainActor.run {
                    let labeler = SpeakerLabeler(result: result, registry: SpeakerRegistry())
                    return Self.phoneLabels(segments.map { $0.timed ? labeler.label(start: $0.start, end: $0.end) ?? "" : "" })
                }
                separated = true
            } catch {
                logError(Data("iPhone: speakers not told apart: \(error)\n".utf8))
            }
        }
        progress(1)
        return MacLink.Transcript(
            engine: "meetfacts-mac", model: engine.name == "omlx" ? "oMLX \(engine.model)" : "Parakeet v3",
            segments: zip(segments, labels).map { segment, label in
                .init(speaker: label, start_ms: Int(segment.start * 1000), end_ms: Int(segment.end * 1000), text: segment.text)
            },
            speakers: separated)
    }

    /// Meetfacts' "them", "them 2" as the iPhone writes them: "Speaker 1",
    /// "Speaker 2", none when only one voice was heard; known voices by name.
    static func phoneLabels(_ labels: [String]) -> [String] {
        let voices = Set(labels.filter { !$0.isEmpty })
        if voices.count <= 1, voices.allSatisfy({ $0 == "them" }) { return labels.map { _ in "" } }
        return labels.map { label in
            if label == "them" { return "Speaker 1" }
            if label.hasPrefix("them "), let n = Int(label.dropFirst(5)) { return "Speaker \(n)" }
            return label
        }
    }

    func summarise(_ transcript: Data, language: String?, stage: @escaping @Sendable (String) -> Void) async throws -> (Data, String) {
        let decoded: Transcript
        do {
            decoded = try JSONDecoder().decode(Transcript.self, from: transcript)
        } catch {
            throw MacLink.Failure("Meetfacts couldn't read the transcript. Update HoldFn on your iPhone.")
        }
        guard case .engine(let engine, _) = await Summarizer.resolveEngine() else {
            throw MacLink.Failure("Meetfacts on your Mac has no summary model available. Settings › Summaries on the Mac.")
        }
        let summary = try await Summarizer.summarize(decoded, context: nil, engine: engine) { step in
            stage(step == .writing ? "writing" : "starting")
        }
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        return (try encoder.encode(summary), engine.name)
    }
}
