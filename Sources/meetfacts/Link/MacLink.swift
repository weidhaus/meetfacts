import Foundation
import Network
import Security

// HoldFn Link: an iPhone uses HoldFn or Meetfacts on the owner's Mac as its
// transcription and summary server.
//
// THIS FILE IS SHARED, BYTE FOR BYTE: holdfn/Sources/holdfn/Link/MacLink.swift,
// holdfn/iOS/Shared/MacLink.swift and meetfacts/Sources/meetfacts/Link/MacLink.swift.
// Change all three together (`make link-check` in holdfn compares the two
// copies it has).
//
// The wire, version 1:
// - TCP with TLS 1.2 and a pre-shared key (TLS_PSK_WITH_AES_128_GCM_SHA256,
//   Network.framework). The key is 32 random bytes the Mac makes when the
//   owner turns the server on; it reaches the iPhone only in the pairing QR
//   code. A peer without it never finishes the handshake, so nothing below is
//   readable or writable without the key. The PSK identity is the pairing id.
// - Frames: a 4-byte big-endian header length, the header (JSON, `MacLink.Header`),
//   an 8-byte big-endian body length, the body (bytes, may be empty).
// - One connection per job: hello → welcome, then one request, its progress
//   frames, and one result or error.
// - Sync (Meetfacts only, when its owner allows it): `index` lists the
//   meeting folders and their files' modification times; `get` and `put`
//   move one file. The phone decides what moves (`LibrarySync`); the Mac
//   only answers, and only for folder names and file names `FolderLibrary`
//   accepts.
// - The Mac listens only while the owner has the server switched on, and
//   advertises `_holdfn-link._tcp` on Bonjour with the pairing id in its TXT
//   record (never the key).
enum MacLink {
    static let version = 1
    static let serviceType = "_holdfn-link._tcp"
    /// The QR code's scheme: the system Camera opens HoldFn on the iPhone with it.
    static let scheme = "holdfn"
    /// Larger bodies are refused before a byte of them is read: 8 hours of
    /// HoldFn's AAC is about 230 MB.
    static let maxBody: UInt64 = 2_000_000_000
    static let maxHeader: UInt32 = 1_000_000

    /// The two servers. Each has its own port, so both can run on one Mac.
    enum App: String, Codable, Sendable, CaseIterable {
        case holdfn, meetfacts

        var name: String { self == .holdfn ? "HoldFn" : "Meetfacts" }
        var defaultPort: UInt16 { self == .holdfn ? 47_110 : 47_111 }
    }

    /// What a server can do for the phone.
    enum Ability: String, Codable, Sendable {
        /// Audio in, timed lines out.
        case transcribe
        /// "Speaker 1", "Speaker 2" on a conversation's lines.
        case speakers
        /// Transcript in, a Meetfacts summary (JSON) out.
        case summarise
        /// Its meeting library, both ways: index, get, put.
        case sync
    }

    // MARK: Pairing

    /// Everything the phone needs to find and trust one Mac server: the QR
    /// code's payload. `holdfn://pair?v=1&app=meetfacts&id=…&k=…&n=Studio&h=192.168.1.20,100.84.1.2&p=47111`
    struct Pairing: Codable, Equatable, Sendable, Identifiable {
        /// Random, 16 hex digits; the Bonjour TXT `id` and the PSK identity.
        var id: String
        /// 32 random bytes.
        var key: Data
        var app: App
        /// The Mac's name, for the phone's settings.
        var name: String
        /// Addresses to try when Bonjour finds nothing: the Mac's LAN and VPN
        /// (Tailscale) addresses at the time of pairing, or one the owner typed.
        var hosts: [String]
        var port: UInt16

        static func make(app: App, name: String, hosts: [String], port: UInt16) -> Pairing {
            Pairing(id: MacLink.random(8).map { String(format: "%02x", $0) }.joined(),
                    key: MacLink.random(32), app: app, name: name, hosts: hosts, port: port)
        }

        var url: URL {
            var parts = URLComponents()
            parts.scheme = MacLink.scheme
            parts.host = "pair"
            parts.queryItems = [
                URLQueryItem(name: "v", value: String(MacLink.version)),
                URLQueryItem(name: "app", value: app.rawValue),
                URLQueryItem(name: "id", value: id),
                URLQueryItem(name: "k", value: MacLink.base64url(key)),
                URLQueryItem(name: "n", value: name),
                URLQueryItem(name: "h", value: hosts.joined(separator: ",")),
                URLQueryItem(name: "p", value: String(port)),
            ]
            return parts.url!
        }

        /// The QR code's URL, or the same text pasted. nil for anything else,
        /// a newer version, or a key that isn't 32 bytes.
        init?(url: URL) {
            guard url.scheme == MacLink.scheme, url.host == "pair",
                  let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems else { return nil }
            func value(_ name: String) -> String? { items.first { $0.name == name }?.value }
            guard let v = value("v").flatMap(Int.init), v <= MacLink.version,
                  let app = value("app").flatMap(App.init(rawValue:)),
                  let id = value("id"), id.count == 16, id.allSatisfy(\.isHexDigit),
                  let key = value("k").flatMap(MacLink.data(base64url:)), key.count == 32,
                  let port = value("p").flatMap(UInt16.init), port > 0 else { return nil }
            self.init(id: id, key: key, app: app, name: value("n").flatMap { $0.isEmpty ? nil : $0 } ?? "Mac",
                      hosts: (value("h") ?? "").split(separator: ",").map(String.init).filter { !$0.isEmpty },
                      port: port)
        }

        init?(text: String) {
            guard let url = URL(string: text.trimmingCharacters(in: .whitespacesAndNewlines)) else { return nil }
            self.init(url: url)
        }

        /// The code with the other Mac app on the same Mac in it too (`a2`,
        /// `i2`, `k2`, `p2`), so one scan pairs the phone with both.
        func url(with sibling: Pairing?) -> URL {
            guard let sibling, sibling.app != app,
                  var parts = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return url }
            parts.queryItems = (parts.queryItems ?? []) + [
                URLQueryItem(name: "a2", value: sibling.app.rawValue),
                URLQueryItem(name: "i2", value: sibling.id),
                URLQueryItem(name: "k2", value: MacLink.base64url(sibling.key)),
                URLQueryItem(name: "p2", value: String(sibling.port)),
            ]
            return parts.url ?? url
        }

        /// Every pairing a code carries: its own, and the other app's on the
        /// same Mac when it has one. Empty for anything else.
        static func all(text: String) -> [Pairing] {
            guard let url = URL(string: text.trimmingCharacters(in: .whitespacesAndNewlines)),
                  let first = Pairing(url: url) else { return [] }
            let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
            func value(_ name: String) -> String? { items.first { $0.name == name }?.value }
            guard let app = value("a2").flatMap(App.init(rawValue:)), app != first.app,
                  let id = value("i2"), id.count == 16, id.allSatisfy(\.isHexDigit), id != first.id,
                  let key = value("k2").flatMap(MacLink.data(base64url:)), key.count == 32,
                  let port = value("p2").flatMap(UInt16.init), port > 0 else { return [first] }
            return [first, Pairing(id: id, key: key, app: app, name: first.name, hosts: first.hosts, port: port)]
        }

        init(id: String, key: Data, app: App, name: String, hosts: [String], port: UInt16) {
            self.id = id
            self.key = key
            self.app = app
            self.name = name
            self.hosts = hosts
            self.port = port
        }
    }

    // MARK: Messages

    /// Every frame's header. `type` says which fields mean something:
    /// - hello (phone): v, device
    /// - welcome (Mac): v, app, name, version, can, model, hosts
    /// - transcribe (phone): id, ext, speakers, language; body: the audio
    /// - progress (Mac): id, fraction (0…1) or stage
    /// - transcript (Mac): id; body: `MacLink.Transcript` JSON
    /// - summarise (phone): id, language; body: the transcript, Meetfacts'
    ///   `transcript.json` (`MacLink.Transcript`'s keys and `created_at`)
    /// - summary (Mac): id, model; body: a Meetfacts `MeetingSummary` JSON,
    ///   dates in ISO 8601
    /// - error (Mac): id, message (one sentence for the owner)
    struct Header: Codable, Sendable, Equatable {
        var type: String
        var v: Int?
        var id: String?
        var device: String?
        var app: App?
        var name: String?
        var version: String?
        var can: [Ability]?
        var model: String?
        var ext: String?
        var speakers: Bool?
        var language: String?
        var fraction: Double?
        var stage: String?
        var message: String?
        /// welcome: the Mac's addresses now, for the phone to keep.
        var hosts: [String]?
        /// Sync: the meeting folder, the file in it, and its modification
        /// time (seconds since 1970).
        var meeting: String?
        var file: String?
        var modified: Double?

        init(_ type: String) { self.type = type }
    }

    /// What a server says about itself after hello.
    struct Welcome: Sendable, Equatable {
        var app: App
        var name: String
        var version: String
        var can: [Ability]
        /// "Parakeet v3", the speech model it transcribes with.
        var model: String
        /// Its addresses now (LAN, VPN): the phone keeps them for next time.
        var hosts: [String]
    }

    /// Meetfacts' transcript shape (`Transcript.Segment`'s keys), so both
    /// apps' files read it as they are.
    struct Transcript: Codable, Sendable, Equatable {
        struct Segment: Codable, Sendable, Equatable {
            var speaker: String
            var start_ms: Int
            var end_ms: Int
            var text: String
        }

        var engine: String
        var model: String
        var segments: [Segment]
        /// The Mac labelled the speakers (Meetfacts); nil or false: it didn't try.
        var speakers: Bool? = nil
    }

    /// No way to the Mac worked: not on this network, asleep, the server
    /// off, or a key it no longer takes.
    struct Unreachable: LocalizedError, Equatable {
        let name: String
        var errorDescription: String? { "\(name) can't be reached." }
    }

    /// Sync: one meeting folder, its files and their modification times
    /// (seconds since 1970).
    struct Entry: Codable, Sendable, Equatable {
        var id: String
        var files: [String: Double]
    }

    struct Failure: LocalizedError, Equatable {
        let message: String
        var errorDescription: String? { message }
        init(_ message: String) { self.message = message }
    }

    // MARK: Frames

    static func frame(_ header: Header, bodyCount: UInt64) throws -> Data {
        let json = try JSONEncoder().encode(header)
        var data = Data()
        data.append(contentsOf: withUnsafeBytes(of: UInt32(json.count).bigEndian, Array.init))
        data.append(json)
        data.append(contentsOf: withUnsafeBytes(of: bodyCount.bigEndian, Array.init))
        return data
    }

    static func uint32(_ data: Data) -> UInt32 { data.reduce(0) { $0 << 8 | UInt32($1) } }
    static func uint64(_ data: Data) -> UInt64 { data.reduce(0) { $0 << 8 | UInt64($1) } }

    // MARK: TLS

    /// TLS 1.2 with the pairing's key; Network.framework has no TLS 1.3 PSK.
    static func parameters(_ pairing: Pairing) -> NWParameters {
        let tls = NWProtocolTLS.Options()
        let key = pairing.key.withUnsafeBytes { DispatchData(bytes: $0) }
        let identity = Data(pairing.id.utf8).withUnsafeBytes { DispatchData(bytes: $0) }
        sec_protocol_options_add_pre_shared_key(tls.securityProtocolOptions, key as __DispatchData, identity as __DispatchData)
        if let suite = tls_ciphersuite_t(rawValue: UInt16(TLS_PSK_WITH_AES_128_GCM_SHA256)) {
            sec_protocol_options_append_tls_ciphersuite(tls.securityProtocolOptions, suite)
        }
        sec_protocol_options_set_min_tls_protocol_version(tls.securityProtocolOptions, .TLSv12)
        sec_protocol_options_set_max_tls_protocol_version(tls.securityProtocolOptions, .TLSv12)
        let tcp = NWProtocolTCP.Options()
        tcp.enableKeepalive = true
        tcp.keepaliveIdle = 15
        tcp.connectionTimeout = 6
        let parameters = NWParameters(tls: tls, tcp: tcp)
        parameters.includePeerToPeer = false
        return parameters
    }

    // MARK: Helpers

    static func random(_ count: Int) -> Data {
        var bytes = [UInt8](repeating: 0, count: count)
        let status = SecRandomCopyBytes(kSecRandomDefault, count, &bytes)
        precondition(status == errSecSuccess, "no random bytes")
        return Data(bytes)
    }

    static func base64url(_ data: Data) -> String {
        data.base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }

    static func data(base64url text: String) -> Data? {
        var s = text.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        while s.count % 4 != 0 { s += "=" }
        return Data(base64Encoded: s)
    }
}

// MARK: - Channel

/// One connection, as async calls: open, send a frame, read a frame. Not
/// reentrant: one job per connection, sent and read in turn.
final class LinkChannel: @unchecked Sendable {
    let connection: NWConnection
    private let queue = DispatchQueue(label: "holdfn.link.channel")

    init(_ connection: NWConnection) { self.connection = connection }

    /// Waits until TLS is up. A wrong key shows as a failure or as `.waiting`
    /// with a TLS error; Bonjour endpoints can stay preparing (FB13548312),
    /// hence the timeout.
    func open(timeout: TimeInterval = 6) async throws {
        try await withTaskCancellationHandler {
            try await opening(timeout: timeout)
        } onCancel: { [connection] in
            connection.cancel()
        }
    }

    private func opening(timeout: TimeInterval) async throws {
        try await withCheckedThrowingContinuation { (done: CheckedContinuation<Void, Error>) in
            let once = Once(done)
            connection.stateUpdateHandler = { [connection] state in
                switch state {
                case .ready: once.resume(.success(()))
                case .failed(let error): once.resume(.failure(error))
                case .waiting(let error):
                    if case .tls = error { once.resume(.failure(error)); connection.cancel() }
                case .cancelled: once.resume(.failure(MacLink.Failure("The connection closed.")))
                default: break
                }
            }
            connection.start(queue: queue)
            queue.asyncAfter(deadline: .now() + timeout) { [connection] in
                if once.resume(.failure(MacLink.Failure("The Mac didn't answer."))) { connection.cancel() }
            }
        }
    }

    func close() { connection.cancel() }

    func send(_ header: MacLink.Header, body: Data = Data()) async throws {
        var data = try MacLink.frame(header, bodyCount: UInt64(body.count))
        data.append(body)
        try await write(data)
    }

    /// A frame whose body is a file, sent in 1 MB pieces.
    func send(_ header: MacLink.Header, file: URL, progress: (@Sendable (Double) -> Void)? = nil) async throws {
        let handle = try FileHandle(forReadingFrom: file)
        defer { try? handle.close() }
        let size = try handle.seekToEnd()
        try handle.seek(toOffset: 0)
        try await write(try MacLink.frame(header, bodyCount: size))
        var sent: UInt64 = 0
        while sent < size {
            guard let piece = try handle.read(upToCount: 1 << 20), !piece.isEmpty else { break }
            try await write(piece)
            sent += UInt64(piece.count)
            progress?(Double(sent) / Double(max(size, 1)))
        }
        guard sent == size else { throw MacLink.Failure("The recording changed while it was being sent.") }
    }

    /// The next frame, its body in memory.
    func receive(maxBody: UInt64 = 50_000_000) async throws -> (MacLink.Header, Data) {
        let (header, count) = try await receiveHeader(maxBody: maxBody)
        return (header, count == 0 ? Data() : try await read(Int(count)))
    }

    /// The next frame's header and the size of the body that follows it,
    /// which `receiveBody` must then read.
    func receiveHeader(maxBody: UInt64 = MacLink.maxBody) async throws -> (MacLink.Header, UInt64) {
        let length = MacLink.uint32(try await read(4))
        guard length > 0, length <= MacLink.maxHeader else { throw MacLink.Failure("The other side sent something HoldFn can't read.") }
        let header = try JSONDecoder().decode(MacLink.Header.self, from: try await read(Int(length)))
        let count = MacLink.uint64(try await read(8))
        guard count <= maxBody else { throw MacLink.Failure("That is too large to send.") }
        return (header, count)
    }

    /// A body of `count` bytes into `file`, a piece at a time.
    func receiveBody(_ count: UInt64, to file: URL) async throws {
        FileManager.default.createFile(atPath: file.path, contents: nil)
        let handle = try FileHandle(forWritingTo: file)
        defer { try? handle.close() }
        var left = count
        while left > 0 {
            let piece = try await read(Int(min(left, 1 << 20)))
            try handle.write(contentsOf: piece)
            left -= UInt64(piece.count)
        }
    }

    func receiveBody(_ count: UInt64) async throws -> Data { count == 0 ? Data() : try await read(Int(count)) }

    private func write(_ data: Data) async throws {
        try await withCheckedThrowingContinuation { (done: CheckedContinuation<Void, Error>) in
            connection.send(content: data, completion: .contentProcessed { error in
                if let error { done.resume(throwing: error) } else { done.resume() }
            })
        }
    }

    private func read(_ count: Int) async throws -> Data {
        var data = Data()
        while data.count < count {
            let piece: Data = try await withCheckedThrowingContinuation { done in
                connection.receive(minimumIncompleteLength: 1, maximumLength: count - data.count) { content, _, complete, error in
                    if let error { done.resume(throwing: error) } else if let content, !content.isEmpty {
                        done.resume(returning: content)
                    } else if complete {
                        done.resume(throwing: MacLink.Failure("The connection closed."))
                    } else {
                        done.resume(returning: Data())
                    }
                }
            }
            data.append(piece)
        }
        return data
    }

    /// Resumes a continuation once, from whichever callback comes first.
    private final class Once: @unchecked Sendable {
        private var continuation: CheckedContinuation<Void, Error>?
        private let lock = NSLock()

        init(_ continuation: CheckedContinuation<Void, Error>) { self.continuation = continuation }

        @discardableResult
        func resume(_ result: Result<Void, Error>) -> Bool {
            lock.lock()
            let c = continuation
            continuation = nil
            lock.unlock()
            c?.resume(with: result)
            return c != nil
        }
    }
}

// MARK: - Client (the iPhone)

/// Finds a paired Mac and runs one job on it.
enum LinkClient {
    /// Every way to reach the Mac, tried at once; the first TLS handshake to
    /// finish wins, which also proves the key. Bonjour first on the same
    /// network, then the addresses from pairing (LAN, Tailscale, typed).
    static func connect(_ pairing: MacLink.Pairing, timeout: TimeInterval = 5) async throws -> LinkChannel {
        var endpoints: [NWEndpoint] = [.service(name: pairing.id, type: MacLink.serviceType, domain: "local.", interface: nil)]
        for host in pairing.hosts {
            if let port = NWEndpoint.Port(rawValue: pairing.port) {
                endpoints.append(.hostPort(host: NWEndpoint.Host(host), port: port))
            }
        }
        return try await withThrowingTaskGroup(of: LinkChannel?.self) { group in
            for endpoint in endpoints {
                group.addTask {
                    let channel = LinkChannel(NWConnection(to: endpoint, using: MacLink.parameters(pairing)))
                    do {
                        try await channel.open(timeout: timeout)
                        if Task.isCancelled { channel.close(); return nil }
                        return channel
                    } catch {
                        channel.close()
                        return nil
                    }
                }
            }
            var winner: LinkChannel?
            for try await channel in group {
                guard let channel else { continue }
                winner = channel
                group.cancelAll()
                break
            }
            guard let winner else { throw MacLink.Unreachable(name: pairing.name) }
            return winner
        }
    }

    /// Opens, says hello, and returns the channel with the Mac's welcome.
    static func start(_ pairing: MacLink.Pairing, device: String) async throws -> (LinkChannel, MacLink.Welcome) {
        let channel = try await connect(pairing)
        do {
            var hello = MacLink.Header("hello")
            hello.v = MacLink.version
            hello.device = device
            try await channel.send(hello)
            let (reply, _) = try await channel.receive()
            if reply.type == "error" { throw MacLink.Failure(reply.message ?? "Your Mac refused.") }
            guard reply.type == "welcome", let app = reply.app else { throw MacLink.Failure("Your Mac answered something HoldFn can't read.") }
            // The other app on the same Mac: never this pairing's server.
            guard app == pairing.app else { throw MacLink.Unreachable(name: pairing.name) }
            return (channel, MacLink.Welcome(app: app, name: reply.name ?? pairing.name, version: reply.version ?? "",
                                          can: reply.can ?? [], model: reply.model ?? "", hosts: reply.hosts ?? pairing.hosts))
        } catch {
            channel.close()
            throw error
        }
    }

    /// Is it there, and what can it do.
    static func check(_ pairing: MacLink.Pairing, device: String) async throws -> MacLink.Welcome {
        let (channel, welcome) = try await start(pairing, device: device)
        channel.close()
        return welcome
    }

    /// The audio file in, its lines out. `progress` is the upload's first
    /// fifth, then the Mac's own.
    static func transcribe(_ file: URL, speakers: Bool, language: String?, pairing: MacLink.Pairing, device: String,
                           progress: @escaping @Sendable (Double) -> Void) async throws -> MacLink.Transcript {
        let (channel, welcome) = try await start(pairing, device: device)
        defer { channel.close() }
        guard welcome.can.contains(.transcribe) else { throw MacLink.Failure("\(welcome.app.name) on your Mac doesn't transcribe.") }
        var request = MacLink.Header("transcribe")
        request.id = UUID().uuidString
        request.ext = file.pathExtension.lowercased()
        request.speakers = speakers && welcome.can.contains(.speakers)
        request.language = language
        try await channel.send(request, file: file) { progress($0 * 0.2) }
        while true {
            let (header, body) = try await channel.receive()
            switch header.type {
            case "progress": if let f = header.fraction { progress(0.2 + 0.8 * min(max(f, 0), 1)) }
            case "transcript": return try JSONDecoder().decode(MacLink.Transcript.self, from: body)
            case "error": throw MacLink.Failure(header.message ?? "Your Mac couldn't transcribe it.")
            default: throw MacLink.Failure("Your Mac answered something HoldFn can't read.")
            }
        }
    }

    /// A transcript's JSON in, a Meetfacts summary's JSON out, and the model that wrote it.
    static func summarise(_ transcript: Data, language: String?, pairing: MacLink.Pairing, device: String,
                          stage: @escaping @Sendable (String) -> Void) async throws -> (Data, String) {
        let (channel, welcome) = try await start(pairing, device: device)
        defer { channel.close() }
        guard welcome.can.contains(.summarise) else { throw MacLink.Failure("\(welcome.app.name) on your Mac doesn't write summaries.") }
        var request = MacLink.Header("summarise")
        request.id = UUID().uuidString
        request.language = language
        try await channel.send(request, body: transcript)
        while true {
            let (header, body) = try await channel.receive()
            switch header.type {
            case "progress": if let s = header.stage { stage(s) }
            case "summary": return (body, header.model ?? welcome.app.name)
            case "error": throw MacLink.Failure(header.message ?? "Your Mac couldn't write the summary.")
            default: throw MacLink.Failure("Your Mac answered something HoldFn can't read.")
            }
        }
    }
}

extension LinkClient {
    /// A sync request on its own connection; the Mac's reply header and body.
    private static func ask(_ request: MacLink.Header, file: URL? = nil, pairing: MacLink.Pairing,
                            device: String) async throws -> (MacLink.Header, Data) {
        let (channel, welcome) = try await start(pairing, device: device)
        defer { channel.close() }
        guard welcome.can.contains(.sync) else { throw MacLink.Failure("\(welcome.app.name) on your Mac doesn't sync.") }
        if let file { try await channel.send(request, file: file) } else { try await channel.send(request) }
        let (header, body) = try await channel.receive(maxBody: 100_000_000)
        if header.type == "error" { throw MacLink.Failure(header.message ?? "Your Mac couldn't sync.") }
        return (header, body)
    }

    /// The Mac's meeting folders and their files.
    static func index(pairing: MacLink.Pairing, device: String) async throws -> [MacLink.Entry] {
        let (header, body) = try await ask(MacLink.Header("index"), pairing: pairing, device: device)
        guard header.type == "index" else { throw MacLink.Failure("Your Mac answered something HoldFn can't read.") }
        return try JSONDecoder().decode([MacLink.Entry].self, from: body)
    }

    /// One file of one meeting, and its modification time on the Mac.
    static func get(_ meeting: String, _ file: String, pairing: MacLink.Pairing, device: String) async throws -> (Data, Double) {
        var request = MacLink.Header("get")
        request.meeting = meeting
        request.file = file
        let (header, body) = try await ask(request, pairing: pairing, device: device)
        guard header.type == "file" else { throw MacLink.Failure("Your Mac answered something HoldFn can't read.") }
        return (body, header.modified ?? Date().timeIntervalSince1970)
    }

    /// One file into one meeting on the Mac, keeping its modification time.
    static func put(_ meeting: String, _ file: String, from url: URL, modified: Double,
                    pairing: MacLink.Pairing, device: String) async throws {
        var request = MacLink.Header("put")
        request.meeting = meeting
        request.file = file
        request.modified = modified
        let (header, _) = try await ask(request, file: url, pairing: pairing, device: device)
        guard header.type == "ok" else { throw MacLink.Failure("Your Mac answered something HoldFn can't read.") }
    }
}

// MARK: - A folder library (sync)

/// A folder of meeting folders, as both apps keep them
/// (`2026.12.16-1205/meta.json`, `transcript.json`, …): what sync lists,
/// reads and writes, and nothing outside it.
struct FolderLibrary: Sendable {
    let root: URL

    /// The text sync moves both ways; audio (`isAudio`) goes up from the phone only.
    static let text = ["meta.json", "transcript.json", "summary.json", "name.txt"]

    /// `2026.12.16-1205`, or with `-2` after a clash.
    static func isMeeting(_ id: String) -> Bool {
        id.wholeMatch(of: /[0-9]{4}\.[0-9]{2}\.[0-9]{2}-[0-9]{4}(-[0-9]{1,3})?/) != nil
    }

    /// `mic.m4a`, `system.caf`: a track, never a path.
    static func isAudio(_ name: String) -> Bool {
        name.wholeMatch(of: /[a-z][a-z0-9_]{0,15}\.(caf|m4a|wav)/) != nil
    }

    static func isSynced(_ name: String) -> Bool { text.contains(name) || isAudio(name) }

    /// Finished meetings only (meta.json has `ended`): one still recording is left alone.
    func index() -> [MacLink.Entry] {
        let fm = FileManager.default
        let dirs = (try? fm.contentsOfDirectory(at: root, includingPropertiesForKeys: [.isDirectoryKey], options: [.skipsHiddenFiles])) ?? []
        return dirs.compactMap { dir in
            let id = dir.lastPathComponent
            guard Self.isMeeting(id), (try? dir.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true,
                  let meta = try? Data(contentsOf: dir.appendingPathComponent("meta.json")),
                  let object = try? JSONSerialization.jsonObject(with: meta) as? [String: Any], object["ended"] != nil
            else { return nil }
            var files: [String: Double] = [:]
            for name in (try? fm.contentsOfDirectory(atPath: dir.path)) ?? [] where Self.isSynced(name) {
                let url = dir.appendingPathComponent(name)
                if let date = try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate {
                    files[name] = date.timeIntervalSince1970
                }
            }
            return MacLink.Entry(id: id, files: files)
        }
        .sorted { $0.id > $1.id }
    }

    /// The file, if the names are ones sync takes and it is there.
    func url(_ meeting: String, _ name: String) throws -> URL {
        guard Self.isMeeting(meeting), Self.isSynced(name) else { throw MacLink.Failure("Not a meeting file.") }
        let url = root.appendingPathComponent(meeting, isDirectory: true).appendingPathComponent(name)
        guard FileManager.default.fileExists(atPath: url.path) else { throw MacLink.Failure("That file isn't there.") }
        return url
    }

    /// Writes the file into the meeting (made if new, readable by this user
    /// only), replacing what was there, with the given modification time.
    func put(_ meeting: String, _ name: String, from source: URL, modified: Double) throws {
        guard Self.isMeeting(meeting), Self.isSynced(name) else { throw MacLink.Failure("Not a meeting file.") }
        let fm = FileManager.default
        let dir = root.appendingPathComponent(meeting, isDirectory: true)
        if !fm.fileExists(atPath: dir.path) {
            try fm.createDirectory(at: dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        }
        let target = dir.appendingPathComponent(name)
        let staged = dir.appendingPathComponent(".\(name).sync-\(UUID().uuidString)")
        try fm.copyItem(at: source, to: staged)
        try fm.setAttributes([.modificationDate: Date(timeIntervalSince1970: modified)], ofItemAtPath: staged.path)
        if fm.fileExists(atPath: target.path) {
            _ = try fm.replaceItemAt(target, withItemAt: staged)
        } else {
            try fm.moveItem(at: staged, to: target)
        }
        try? fm.setAttributes([.modificationDate: Date(timeIntervalSince1970: modified)], ofItemAtPath: target.path)
    }
}

// MARK: - Server (the Mac)

/// What one Mac app does for the phone.
protocol LinkWork: Sendable {
    /// What it can do now, and with which speech model.
    func abilities() async -> ([MacLink.Ability], String)
    func transcribe(_ file: URL, speakers: Bool, language: String?,
                    progress: @escaping @Sendable (Double) -> Void) async throws -> MacLink.Transcript
    /// A transcript.json in; the summary's JSON and the model that wrote it out.
    func summarise(_ transcript: Data, language: String?, stage: @escaping @Sendable (String) -> Void) async throws -> (Data, String)
    /// The meeting library sync reads and writes, while its owner allows it; nil: none.
    func library() async -> FolderLibrary?
}

extension LinkWork {
    func library() async -> FolderLibrary? { nil }
}

/// The listener: only while the owner has it on. One job at a time across
/// all connections (the models are the Mac's, and one at a time is what they
/// are sized for); a second phone waits its turn.
final class LinkServer: @unchecked Sendable {
    /// For the settings page: the last phone that connected, and when.
    struct Seen: Sendable, Equatable {
        var device: String
        var at: Date
        var job: String
    }

    let pairing: MacLink.Pairing
    private let work: LinkWork
    private let version: String
    private let queue = DispatchQueue(label: "holdfn.link.server")
    private var listener: NWListener?
    private let turn = Turn()
    private let lock = NSLock()
    private var _seen: Seen?
    /// Called on the main queue when a phone connects or a job ends.
    var onChange: (@Sendable () -> Void)?

    var seen: Seen? { lock.withLock { _seen } }
    /// The port it listens on, once ready.
    private(set) var port: UInt16?

    init(pairing: MacLink.Pairing, work: LinkWork, version: String) {
        self.pairing = pairing
        self.work = work
        self.version = version
    }

    /// Listens on the pairing's port, or any free one if that is taken (the
    /// phone then finds it on Bonjour only), and advertises it.
    func start() throws {
        let parameters = MacLink.parameters(pairing)
        parameters.allowLocalEndpointReuse = true
        let listener: NWListener
        if let port = NWEndpoint.Port(rawValue: pairing.port), let fixed = try? NWListener(using: parameters, on: port) {
            listener = fixed
        } else {
            listener = try NWListener(using: parameters)
        }
        listener.service = NWListener.Service(name: pairing.id, type: MacLink.serviceType, domain: nil,
                                              txtRecord: NWTXTRecord(["id": pairing.id, "app": pairing.app.rawValue, "v": String(MacLink.version)]))
        listener.stateUpdateHandler = { [weak self, weak listener] state in
            if case .ready = state { self?.port = listener?.port?.rawValue }
        }
        listener.newConnectionHandler = { [weak self] connection in
            guard let self else { connection.cancel(); return }
            Task { await self.serve(LinkChannel(connection)) }
        }
        listener.start(queue: queue)
        self.listener = listener
    }

    func stop() {
        listener?.cancel()
        listener = nil
    }

    private func serve(_ channel: LinkChannel) async {
        defer { channel.close() }
        do {
            try await channel.open(timeout: 10)
            // A phone that opens and says nothing is let go.
            let watchdog = Task {
                try await Task.sleep(for: .seconds(15))
                channel.close()
            }
            let (hello, _) = try await channel.receive(maxBody: 0)
            watchdog.cancel()
            guard hello.type == "hello" else { return }
            let (can, model) = await work.abilities()
            var welcome = MacLink.Header("welcome")
            welcome.v = MacLink.version
            welcome.app = pairing.app
            welcome.name = pairing.name
            welcome.version = version
            welcome.can = can
            welcome.model = model
            welcome.hosts = pairing.hosts
            try await channel.send(welcome)
            let device = String((hello.device ?? "iPhone").prefix(60))
            note(device, job: "Connected")

            let (request, count) = try await channel.receiveHeader()
            let folder = FileManager.default.temporaryDirectory.appendingPathComponent("holdfn-link", isDirectory: true)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let ext = (request.ext ?? "m4a").filter { $0.isLetter || $0.isNumber }.prefix(8)
            let upload = folder.appendingPathComponent(UUID().uuidString).appendingPathExtension(ext.isEmpty ? "m4a" : String(ext))
            defer { try? FileManager.default.removeItem(at: upload) }
            let body: Data
            if request.type == "transcribe" || request.type == "put" {
                try await channel.receiveBody(count, to: upload)
                body = Data()
            } else {
                guard count <= 50_000_000 else { return }
                body = try await channel.receiveBody(count)
            }
            if ["index", "get", "put"].contains(request.type) {
                // Files, not models: never behind a transcription.
                try await answer(request, body: body, upload: upload, channel: channel, device: device)
            } else {
                try await turn.run {
                    try await self.answer(request, body: body, upload: upload, channel: channel, device: device)
                }
            }
        } catch {
            // A phone that went away, or the wrong key: nothing to tell anyone.
        }
    }

    private func answer(_ request: MacLink.Header, body: Data, upload: URL, channel: LinkChannel, device: String) async throws {
        let id = request.id
        func fail(_ message: String) async throws {
            var error = MacLink.Header("error")
            error.id = id
            error.message = message
            try await channel.send(error)
        }
        do {
            switch request.type {
            case "transcribe":
                note(device, job: "Transcribing")
                let transcript = try await work.transcribe(upload, speakers: request.speakers ?? false, language: request.language) { fraction in
                    var p = MacLink.Header("progress")
                    p.id = id
                    p.fraction = fraction
                    Task { try? await channel.send(p) }
                }
                var reply = MacLink.Header("transcript")
                reply.id = id
                try await channel.send(reply, body: try JSONEncoder().encode(transcript))
                note(device, job: "Transcribed a recording")
            case "summarise":
                note(device, job: "Summarising")
                let (json, model) = try await work.summarise(body, language: request.language) { stage in
                    var p = MacLink.Header("progress")
                    p.id = id
                    p.stage = stage
                    Task { try? await channel.send(p) }
                }
                var reply = MacLink.Header("summary")
                reply.id = id
                reply.model = model
                try await channel.send(reply, body: json)
                note(device, job: "Summarised a recording")
            case "index", "get", "put":
                guard let library = await work.library() else {
                    try await fail("Sync is off in \(pairing.app.name) on your Mac (Settings › iPhone).")
                    return
                }
                switch request.type {
                case "index":
                    var reply = MacLink.Header("index")
                    reply.id = id
                    try await channel.send(reply, body: try JSONEncoder().encode(library.index()))
                case "get":
                    let url = try library.url(request.meeting ?? "", request.file ?? "")
                    var reply = MacLink.Header("file")
                    reply.id = id
                    reply.modified = (try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate)?
                        .timeIntervalSince1970
                    try await channel.send(reply, body: try Data(contentsOf: url))
                default:
                    try library.put(request.meeting ?? "", request.file ?? "", from: upload,
                                    modified: request.modified ?? Date().timeIntervalSince1970)
                    var reply = MacLink.Header("ok")
                    reply.id = id
                    try await channel.send(reply)
                }
                note(device, job: "Synced meetings")
            default:
                try await fail("This Mac doesn't know that request. Update \(pairing.app.name) on your Mac.")
            }
        } catch let failure as MacLink.Failure {
            try await fail(failure.message)
        } catch {
            try await fail(error.localizedDescription)
        }
    }

    private func note(_ device: String, job: String) {
        lock.withLock { _seen = Seen(device: device, at: .now, job: job) }
        if let onChange { DispatchQueue.main.async(execute: onChange) }
    }

    /// One job at a time.
    private actor Turn {
        private var busy = false
        private var waiting: [CheckedContinuation<Void, Never>] = []

        func run(_ job: @Sendable () async throws -> Void) async throws {
            if busy { await withCheckedContinuation { waiting.append($0) } }
            busy = true
            defer {
                if waiting.isEmpty { busy = false } else { waiting.removeFirst().resume() }
            }
            try await job()
        }
    }
}

#if os(macOS)
extension MacLink {
    /// The other Mac app's server on this Mac, while it is on (`iphone_server`
    /// in its settings): its pairing, for the QR code, so one scan pairs the
    /// phone with HoldFn and Meetfacts both. nil when it isn't installed or is off.
    static func sibling(of app: App) -> Pairing? {
        let other: App = app == .holdfn ? .meetfacts : .holdfn
        let dir = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".config/\(other.rawValue)", isDirectory: true)
        guard let config = try? Data(contentsOf: dir.appendingPathComponent("config.json")),
              let settings = try? JSONSerialization.jsonObject(with: config) as? [String: Any],
              settings["iphone_server"] as? Bool == true,
              let data = try? Data(contentsOf: dir.appendingPathComponent("iphone-link.json")),
              let pairing = try? JSONDecoder().decode(Pairing.self, from: data), pairing.app == other
        else { return nil }
        return pairing
    }
}
#endif
