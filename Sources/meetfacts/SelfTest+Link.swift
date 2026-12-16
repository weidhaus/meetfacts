import AppKit
import Foundation
import SwiftUI

/// HoldFn Link, Meetfacts as the iPhone's Mac: the pairing code, the frames, and a real TLS-PSK round trip
/// on loopback (the right key gets a transcript, a wrong one never connects).
extension SelfTest {
    func link(_ c: Checks) throws {
        print("\nMacLink.Pairing")
        let pairing = MacLink.Pairing.make(app: .meetfacts, name: "Studio Mac", hosts: ["192.168.1.20", "100.84.1.2"], port: 47_111)
        c.expect(pairing.key.count, 32, "a 256-bit key")
        c.expect(pairing.id.count, 16, "a 16-digit id")
        c.expect(MacLink.Pairing(url: pairing.url), pairing, "the QR code's URL reads back as the same pairing")
        c.expect(MacLink.Pairing(text: "  \(pairing.url.absoluteString)\n"), pairing, "pasted text with spaces round it too")
        var short = URLComponents(url: pairing.url, resolvingAgainstBaseURL: false)!
        short.queryItems = short.queryItems!.map { $0.name == "k" ? URLQueryItem(name: "k", value: "AAAA") : $0 }
        c.expect(MacLink.Pairing(url: short.url!) == nil, true, "a key that isn't 32 bytes is refused")
        c.expect(MacLink.Pairing(text: "https://holdfn.com") == nil, true, "any other link is refused")
        var newer = URLComponents(url: pairing.url, resolvingAgainstBaseURL: false)!
        newer.queryItems = newer.queryItems!.map { $0.name == "v" ? URLQueryItem(name: "v", value: "99") : $0 }
        c.expect(MacLink.Pairing(url: newer.url!) == nil, true, "a newer version is refused, not misread")
        c.expect([LinkHost.isCGNAT("100.84.1.2"), LinkHost.isCGNAT("100.200.1.1"), LinkHost.isCGNAT("10.0.0.1")],
                 [true, false, false], "Tailscale's 100.64.0.0/10 and nothing else counts as a VPN address")
        let asked = Date()
        _ = (LinkHost.addresses(), LinkHost.computerName())
        c.expect(Date().timeIntervalSince(asked) < 1, true, "this Mac's addresses and name in under a second (no network name lookups)")
        func status(_ json: String) -> Tailscale { Tailscale.parse(Data(json.utf8)) }
        c.expect(status(#"{"BackendState":"Running","Self":{"DNSName":"studio.example.ts.net."}}"#),
                 .connected(name: "studio.example.ts.net"), "Tailscale running: this Mac's tailnet name, without the dot")
        c.expect(status(#"{"BackendState":"Stopped","Self":{"DNSName":"studio.example.ts.net."}}"#), .stopped,
                 "Tailscale stopped: no name")
        c.expect(status("not json"), .stopped, "Tailscale's answer unreadable: no name")

        print("\nMeetfactsLinkWork.phoneLabels")
        c.expect(MeetfactsLinkWork.phoneLabels(["them", "them"]), ["", ""], "one unknown voice: no labels")
        c.expect(MeetfactsLinkWork.phoneLabels(["them", "them 2", "them"]), ["Speaker 1", "Speaker 2", "Speaker 1"],
                 "two voices are numbered the way the iPhone numbers them")
        c.expect(MeetfactsLinkWork.phoneLabels(["Anna", "them 2"]), ["Anna", "Speaker 2"], "a known voice keeps its name")
        c.expect(MeetfactsLinkWork.phoneLabels(["Anna", "Anna"]), ["Anna", "Anna"], "even when it is the only one")

        print("\nMacLink frames")
        var header = MacLink.Header("progress")
        header.fraction = 0.5
        let frame = try MacLink.frame(header, bodyCount: 3)
        let length = Int(MacLink.uint32(frame.prefix(4)))
        c.expect(try JSONDecoder().decode(MacLink.Header.self, from: frame.dropFirst(4).prefix(length)), header, "a header reads back")
        c.expect(MacLink.uint64(frame.suffix(8)), 3, "the body's length follows it, big-endian")

        print("\nMacLink round trip (loopback, TLS-PSK)")
        let outcome = try runBlocking { try await Self.linkRoundTrip() }
        c.expect(outcome.welcome, "meetfacts [transcribe] Test Model", "the phone's hello gets the Mac's welcome")
        c.expect(outcome.transcript, "2 lines, 5 bytes in", "a recording goes up and comes back as lines")
        c.expect(outcome.progressed, true, "progress reaches the phone")
        c.expect(outcome.summary, "Meetfacts on your Mac doesn't write summaries.", "a Mac without a summary model is refused by name, before the transcript is sent")
        c.expect(outcome.wrongKey, true, "a phone with another key never connects")

        print("\nMacLink sync (loopback, a folder library)")
        c.expect([FolderLibrary.isMeeting("2026.12.16-1205"), FolderLibrary.isMeeting("2026.12.16-1205-2"),
                  FolderLibrary.isMeeting("../2026.12.16-1205"), FolderLibrary.isMeeting("2026.12.16-1205/..")],
                 [true, true, false, false], "only meeting folder names, never a path")
        c.expect([FolderLibrary.isAudio("mic.m4a"), FolderLibrary.isAudio("../mic.m4a"), FolderLibrary.isAudio("notes.txt")],
                 [true, false, false], "only audio tracks, never a path")
        let sync = try runBlocking { try await Self.linkSync() }
        c.expect(sync.listed, "2026.12.16-0900 [meta.json,transcript.json]", "the index lists finished meetings only, with their files")
        c.expect(sync.fetched, true, "a file comes down with its modification time")
        c.expect(sync.stored, "2026.12.16-1205 [meta.json,mic.m4a,transcript.json]", "files go up into a new meeting, times kept")
        c.expect(sync.escaped, true, "a path outside the library is refused")
    }

    private struct SyncOutcome: Sendable {
        var listed = "", stored = ""
        var fetched = false, escaped = false
    }

    private struct SyncWork: LinkWork {
        let root: URL
        func abilities() async -> ([MacLink.Ability], String) { ([.sync], "") }
        func transcribe(_ file: URL, speakers: Bool, language: String?,
                        progress: @escaping @Sendable (Double) -> Void) async throws -> MacLink.Transcript {
            throw MacLink.Failure("no")
        }
        func summarise(_ transcript: Data, language: String?, stage: @escaping @Sendable (String) -> Void) async throws -> (Data, String) {
            throw MacLink.Failure("no")
        }
        func library() async -> FolderLibrary? { FolderLibrary(root: root) }
    }

    private static func linkSync() async throws -> SyncOutcome {
        var outcome = SyncOutcome()
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("meetfacts-sync-\(UUID().uuidString)", isDirectory: true)
        let scratch = fm.temporaryDirectory.appendingPathComponent("meetfacts-sync-up-\(UUID().uuidString)", isDirectory: true)
        defer { try? fm.removeItem(at: root); try? fm.removeItem(at: scratch) }
        let done = root.appendingPathComponent("2026.12.16-0900"), live = root.appendingPathComponent("2026.12.16-1000")
        for dir in [done, live, scratch] { try fm.createDirectory(at: dir, withIntermediateDirectories: true) }
        try Data(#"{"started":"2026-12-16T09:00:00Z","ended":"2026-12-16T09:30:00Z"}"#.utf8).write(to: done.appendingPathComponent("meta.json"))
        try Data(#"{"segments":[]}"#.utf8).write(to: done.appendingPathComponent("transcript.json"))
        try Data("secret".utf8).write(to: done.appendingPathComponent("notes.txt"))
        try fm.setAttributes([.modificationDate: Date(timeIntervalSince1970: 1_800_000_000)],
                             ofItemAtPath: done.appendingPathComponent("transcript.json").path)
        try Data(#"{"started":"2026-12-16T10:00:00Z"}"#.utf8).write(to: live.appendingPathComponent("meta.json"))

        let served = MacLink.Pairing.make(app: .meetfacts, name: "Test", hosts: [], port: 0)
        let server = LinkServer(pairing: served, work: SyncWork(root: root), version: "test")
        try server.start()
        defer { server.stop() }
        for _ in 0..<50 where server.port == nil { try await Task.sleep(for: .milliseconds(100)) }
        guard let port = server.port else { throw MacLink.Failure("the server never listened") }
        var phone = served
        phone.hosts = ["127.0.0.1"]
        phone.port = port
        func describe(_ entries: [MacLink.Entry], _ id: String) -> String {
            guard let entry = entries.first(where: { $0.id == id }) else { return "\(entries.map(\.id)) without \(id)" }
            return "\(entries.count == 1 ? "" : "+\(entries.count - 1) ")\(id) [\(entry.files.keys.sorted().joined(separator: ","))]"
                .replacingOccurrences(of: "+1 ", with: "")
        }

        outcome.listed = describe(try await LinkClient.index(pairing: phone, device: "Test iPhone"), "2026.12.16-0900")
        let (data, modified) = try await LinkClient.get("2026.12.16-0900", "transcript.json", pairing: phone, device: "Test iPhone")
        outcome.fetched = data == Data(#"{"segments":[]}"#.utf8) && abs(modified - 1_800_000_000) < 1

        let up = scratch.appendingPathComponent("file")
        for (name, body) in [("transcript.json", #"{"segments":[]}"#), ("mic.m4a", "audio"),
                             ("meta.json", #"{"started":"2026-12-16T12:05:00Z","ended":"2026-12-16T12:35:00Z"}"#)] {
            try Data(body.utf8).write(to: up)
            try await LinkClient.put("2026.12.16-1205", name, from: up, modified: 1_800_000_100, pairing: phone, device: "Test iPhone")
        }
        let after = try await LinkClient.index(pairing: phone, device: "Test iPhone")
        let times = after.first { $0.id == "2026.12.16-1205" }?.files.values.allSatisfy { abs($0 - 1_800_000_100) < 1 } ?? false
        outcome.stored = describe(after.filter { $0.id != "2026.12.16-0900" }, "2026.12.16-1205") + (times ? "" : " (times lost)")

        var escapes = 0
        for (meeting, name) in [("../outside", "meta.json"), ("2026.12.16-1205", "../../outside.json")] {
            do { try await LinkClient.put(meeting, name, from: up, modified: 0, pairing: phone, device: "Test iPhone") } catch { escapes += 1 }
        }
        do { _ = try await LinkClient.get("2026.12.16-0900", "notes.txt", pairing: phone, device: "Test iPhone") } catch { escapes += 1 }
        outcome.escaped = escapes == 3 && !fm.fileExists(atPath: root.deletingLastPathComponent().appendingPathComponent("outside").path)
        return outcome
    }

    private struct LinkOutcome: Sendable {
        var welcome = "", transcript = "", summary = ""
        var progressed = false, wrongKey = false
    }

    private struct FakeWork: LinkWork {
        func abilities() async -> ([MacLink.Ability], String) { ([.transcribe], "Test Model") }
        func transcribe(_ file: URL, speakers: Bool, language: String?,
                        progress: @escaping @Sendable (Double) -> Void) async throws -> MacLink.Transcript {
            progress(0.5)
            try await Task.sleep(for: .milliseconds(100))
            let bytes = (try? Data(contentsOf: file).count) ?? -1
            return MacLink.Transcript(engine: "test", model: "Test Model", segments: [
                .init(speaker: "", start_ms: 0, end_ms: 1000, text: "Hello."),
                .init(speaker: "", start_ms: 1000, end_ms: 2000, text: "\(bytes) bytes"),
            ])
        }
        func summarise(_ transcript: Data, language: String?, stage: @escaping @Sendable (String) -> Void) async throws -> (Data, String) {
            throw MacLink.Failure("No summary model on this Mac.")
        }
    }

    private final class Flag: @unchecked Sendable {
        private let lock = NSLock()
        private var value = false
        func set() { lock.withLock { value = true } }
        var isSet: Bool { lock.withLock { value } }
    }

    private static func linkRoundTrip() async throws -> LinkOutcome {
        var outcome = LinkOutcome()
        let served = MacLink.Pairing.make(app: .meetfacts, name: "Test", hosts: [], port: 0)
        let server = LinkServer(pairing: served, work: FakeWork(), version: "test")
        try server.start()
        defer { server.stop() }
        for _ in 0..<50 where server.port == nil { try await Task.sleep(for: .milliseconds(100)) }
        guard let port = server.port else { throw MacLink.Failure("the server never listened") }
        var phone = served
        phone.hosts = ["127.0.0.1"]
        phone.port = port

        let welcome = try await LinkClient.check(phone, device: "Test iPhone")
        outcome.welcome = "\(welcome.app.rawValue) [\(welcome.can.map(\.rawValue).joined(separator: ","))] \(welcome.model)"

        let audio = FileManager.default.temporaryDirectory.appendingPathComponent("meetfacts-link-\(UUID().uuidString).m4a")
        try Data("audio".utf8).write(to: audio)
        defer { try? FileManager.default.removeItem(at: audio) }
        let progressed = Flag()
        let transcript = try await LinkClient.transcribe(audio, speakers: false, language: nil, pairing: phone, device: "Test iPhone") {
            if $0 > 0.2 && $0 < 1 { progressed.set() }
        }
        outcome.transcript = "\(transcript.segments.count) lines, \(transcript.segments.last?.text ?? "")"
        outcome.transcript = outcome.transcript.replacingOccurrences(of: " bytes", with: " bytes in")
        outcome.progressed = progressed.isSet
        do {
            _ = try await LinkClient.summarise(Data("{}".utf8), language: nil, pairing: phone, device: "Test iPhone") { _ in }
        } catch {
            outcome.summary = error.localizedDescription
        }

        var stranger = phone
        stranger.key = MacLink.random(32)
        do {
            _ = try await LinkClient.check(stranger, device: "Stranger")
        } catch {
            outcome.wrongKey = true
        }
        return outcome
    }

    /// Settings › iPhone drawn offscreen in both appearances, with a made-up
    /// pairing. Only with MEETFACTS_PREVIEW_DIR set; written there as PNGs.
    func linkPreviews(_ c: Checks) throws {
        guard let dir = ProcessInfo.processInfo.environment["MEETFACTS_PREVIEW_DIR"] else { return }
        print("\nSettings › iPhone previews")
        let folder = URL(fileURLWithPath: (dir as NSString).expandingTildeInPath, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let written: [Bool] = MainActor.assumeIsolated {
            _ = NSApplication.shared
            let looks: [(String, NSAppearance.Name, Tailscale)] = [
                ("light", .aqua, .connected(name: "studio.example.ts.net")),
                ("dark", .darkAqua, .connected(name: "studio.example.ts.net")),
                ("tailscale-off-light", .aqua, .stopped),
                ("no-tailscale-dark", .darkAqua, .notInstalled),
            ]
            return looks.map { name, look, tailscale in
                LinkHost.shared.showPreview(tailscale: tailscale)
                NSApp.appearance = NSAppearance(named: look)
                let page = IPhonePane()
                    .padding(32)
                    .frame(width: 760, alignment: .topLeading)
                    .background(Studio.surface)
                    .environment(\.colorScheme, look == .aqua ? .light : .dark)
                let view = NSHostingView(rootView: page)
                view.appearance = NSAppearance(named: look)
                let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 760, height: 900),
                                      styleMask: [.borderless], backing: .buffered, defer: false)
                window.appearance = NSAppearance(named: look)
                window.contentView = view
                RunLoop.main.run(until: Date().addingTimeInterval(0.5))
                let height = max(view.fittingSize.height, 200)
                window.setContentSize(NSSize(width: 760, height: height))
                view.layoutSubtreeIfNeeded()
                RunLoop.main.run(until: Date().addingTimeInterval(0.3))
                guard let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return false }
                view.cacheDisplay(in: view.bounds, to: rep)
                guard let png = rep.representation(using: .png, properties: [:]) else { return false }
                return (try? png.write(to: folder.appendingPathComponent("iphone-pane-\(name).png"))) != nil
            }
        }
        c.expect(written, [true, true, true, true], "Settings › iPhone drawn in light and dark, each Tailscale state")
    }
}
