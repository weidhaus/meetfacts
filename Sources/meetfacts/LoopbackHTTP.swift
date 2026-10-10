import Darwin
import Foundation

/// A throwaway HTTP server on loopback, for `selftest` only.
///
/// It exists for one question that cannot be answered by reading the code:
/// whether Foundation really asks `OMLXEngine.RefusesRedirects` before it
/// follows a `3xx`. The rest of the redirect checks assert the decision and
/// the wiring — that `redirect(to:)` returns nil and that the session both
/// request paths use is the one holding the refusal — and that is exactly as
/// far as source gets you. Whether `URLSession` consults a task delegate for
/// a redirect on a plain `.default` session is Foundation's behaviour, not
/// ours, so the only honest way to know is to redirect a real request and
/// look at who received it.
///
/// Deliberately small: no TLS, no concurrency, no keep-alive, one request at
/// a time, and it answers whatever the test last asked it to answer. It
/// listens on 127.0.0.1 on a port the kernel picks, so two of these can be
/// stood up in any environment without arranging anything, and nothing it
/// does is reachable from off the machine.
///
/// Not used by the app. It ships in the binary for the same reason `SelfTest`
/// does: XCTest comes with Xcode rather than the Command Line Tools, so the
/// checks that have to run everywhere the binary runs live in the binary.
final class LoopbackHTTP: @unchecked Sendable {
    /// What a client asked for, as much of it as the checks care about.
    struct Request: Sendable {
        var method = ""
        var path = ""
        var headers: [String: String] = [:]
        var body = ""
    }

    /// What this server says next. One reply, not a handler, because every
    /// case here is "answer the one request with this and tell me who got
    /// asked".
    struct Reply: Sendable {
        var status: Int
        var location: String?
        var body: String

        init(status: Int, location: String? = nil, body: String = "{}") {
            self.status = status
            self.location = location
            self.body = body
        }
    }

    private let listener: Int32
    private let lock = NSLock()
    private var planned: Reply
    private var seen: [Request] = []

    /// The port the kernel gave us.
    let port: UInt16

    /// The address to point an engine at.
    var base: String { "http://127.0.0.1:\(port)" }

    /// nil when a loopback listener cannot be opened at all, which the caller
    /// must report as a failure rather than skip: a harness that silently did
    /// not run looks exactly like one that passed.
    static func start(answering first: Reply = Reply(status: 200)) -> LoopbackHTTP? {
        guard let opened = listening() else { return nil }
        let server = LoopbackHTTP(listener: opened.descriptor, port: opened.port, answering: first)
        server.accepting()
        return server
    }

    private init(listener: Int32, port: UInt16, answering first: Reply) {
        self.listener = listener
        self.port = port
        self.planned = first
    }

    /// A listening socket on loopback, on a port the kernel picks.
    private static func listening() -> (descriptor: Int32, port: UInt16)? {
        let descriptor = socket(AF_INET, SOCK_STREAM, 0)
        guard descriptor >= 0 else { return nil }
        var reuse: Int32 = 1
        setsockopt(descriptor, SOL_SOCKET, SO_REUSEADDR, &reuse, socklen_t(MemoryLayout<Int32>.size))

        var wanted = sockaddr_in()
        wanted.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        wanted.sin_family = sa_family_t(AF_INET)
        // Port 0 asks the kernel for a free one, so nothing here can collide
        // with a real oMLX, or with the other listener in the same check.
        wanted.sin_port = 0
        wanted.sin_addr = in_addr(s_addr: UInt32(0x7f00_0001).bigEndian)
        let bound = withUnsafePointer(to: &wanted) { address in
            address.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                bind(descriptor, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        guard bound == 0, listen(descriptor, 8) == 0 else {
            close(descriptor)
            return nil
        }

        var actual = sockaddr_in()
        var length = socklen_t(MemoryLayout<sockaddr_in>.size)
        let named = withUnsafeMutablePointer(to: &actual) { address in
            address.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                getsockname(descriptor, $0, &length)
            }
        }
        guard named == 0 else {
            close(descriptor)
            return nil
        }
        return (descriptor, UInt16(bigEndian: actual.sin_port))
    }

    private func accepting() {
        DispatchQueue.global(qos: .userInitiated).async { [self] in serve() }
    }

    /// What to answer the next request with.
    func plan(_ reply: Reply) {
        lock.lock()
        planned = reply
        lock.unlock()
    }

    /// Everything received since the last call, and forget it — so each check
    /// reads only its own traffic.
    ///
    /// "Received" means a complete HTTP message, parsed. A connection that is
    /// opened and dropped before its headers finish, and anything that is not
    /// HTTP at all — TLS bytes arriving at this plain-HTTP listener — leave
    /// nothing here. So an empty result is evidence that no HTTP request was
    /// received, which is not the same claim as no connection having been
    /// made. Anything that needs the stronger claim would have to count
    /// accepted connections, which nothing here does.
    func taken() -> [Request] {
        lock.lock()
        defer {
            seen = []
            lock.unlock()
        }
        return seen
    }

    /// Stops the accept loop. `accept` fails once the descriptor is gone,
    /// which is how the background thread finds out.
    func stop() {
        shutdown(listener, SHUT_RDWR)
        close(listener)
    }

    private func serve() {
        while true {
            let client = accept(listener, nil, nil)
            guard client >= 0 else { return }
            // SIGPIPE would take the whole process down if a client hangs up
            // mid-reply, and a refused redirect is a client losing interest
            // early by design.
            var on: Int32 = 1
            setsockopt(client, SOL_SOCKET, SO_NOSIGPIPE, &on, socklen_t(MemoryLayout<Int32>.size))
            // A client that opens a connection and says nothing must not hold
            // the self-check open; five seconds is far more than loopback
            // needs.
            var patience = timeval(tv_sec: 5, tv_usec: 0)
            setsockopt(
                client, SOL_SOCKET, SO_RCVTIMEO, &patience,
                socklen_t(MemoryLayout<timeval>.size))
            if let request = received(from: client) {
                lock.lock()
                seen.append(request)
                let reply = planned
                lock.unlock()
                respond(with: response(reply), to: client)
            }
            close(client)
        }
    }

    private func received(from client: Int32) -> Request? {
        var raw = Data()
        var buffer = [UInt8](repeating: 0, count: 8192)
        let blank = Data("\r\n\r\n".utf8)
        var head: Range<Data.Index>?
        while head == nil {
            let count = buffer.withUnsafeMutableBytes { recv(client, $0.baseAddress, $0.count, 0) }
            guard count > 0 else { return nil }
            raw.append(contentsOf: buffer[0..<count])
            head = raw.range(of: blank)
        }
        guard let head else { return nil }

        var request = Self.parse(String(decoding: raw[..<head.lowerBound], as: UTF8.self))
        let expected = Int(request.headers["content-length"] ?? "") ?? 0
        var body = Data(raw[head.upperBound...])
        while body.count < expected {
            let count = buffer.withUnsafeMutableBytes { recv(client, $0.baseAddress, $0.count, 0) }
            guard count > 0 else { break }
            body.append(contentsOf: buffer[0..<count])
        }
        request.body = String(decoding: body, as: UTF8.self)
        return request
    }

    private static func parse(_ head: String) -> Request {
        var request = Request()
        var lines = head.components(separatedBy: "\r\n")
        guard !lines.isEmpty else { return request }
        let start = lines.removeFirst().split(separator: " ")
        if start.count > 0 { request.method = String(start[0]) }
        if start.count > 1 { request.path = String(start[1]) }
        for line in lines {
            guard let colon = line.firstIndex(of: ":") else { continue }
            let name = line[..<colon].trimmingCharacters(in: .whitespaces).lowercased()
            let value = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
            request.headers[name] = value
        }
        return request
    }

    private func response(_ reply: Reply) -> String {
        var head = "HTTP/1.1 \(reply.status) \(Self.reason(reply.status))\r\n"
        if let location = reply.location {
            head += "Location: \(location)\r\n"
        }
        head += "Content-Type: application/json\r\n"
        head += "Content-Length: \(reply.body.utf8.count)\r\n"
        // One request per connection: nothing here needs keep-alive, and
        // closing is what tells the client the body is complete.
        head += "Connection: close\r\n\r\n"
        return head + reply.body
    }

    private func respond(with text: String, to client: Int32) {
        let bytes = Array(text.utf8)
        bytes.withUnsafeBufferPointer { buffer in
            guard let start = buffer.baseAddress else { return }
            var offset = 0
            while offset < buffer.count {
                let written = send(client, start + offset, buffer.count - offset, 0)
                guard written > 0 else { return }
                offset += written
            }
        }
    }

    /// Enough reason phrases to be a well-formed response. The status line's
    /// text means nothing to URLSession, but a server that sends a bare code
    /// is one more thing to wonder about when a check fails.
    private static func reason(_ status: Int) -> String {
        switch status {
        case 200: return "OK"
        case 301: return "Moved Permanently"
        case 302: return "Found"
        case 303: return "See Other"
        case 307: return "Temporary Redirect"
        case 308: return "Permanent Redirect"
        case 401: return "Unauthorized"
        default: return "Status"
        }
    }
}
