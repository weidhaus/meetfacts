import CryptoKit
import Foundation
import Security
import Synchronization

/// The secrets a destination needs, in the keychain: never in config.json.
enum ExportSecrets {
    enum Slot: String {
        /// A Slack hook URL or a webhook's: whoever holds it can post.
        case url
        /// The key a webhook's body is signed with.
        case signingSecret
        /// A Notion integration's token.
        case token
    }

    static var service: String {
        ProcessInfo.processInfo.environment["MEETFACTS_EXPORT_SERVICE"] ?? "com.meetfacts.Meetfacts.export"
    }

    private static func query(_ id: String, _ slot: Slot) -> [String: Any] { Keychain.scoped(item(id, slot)) }

    private static func item(_ id: String, _ slot: Slot) -> [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: "\(id).\(slot.rawValue)",
        ]
    }

    /// `selftest` keeps secrets in memory instead: a runner with no
    /// unlocked login keychain can't store any, and a check must never
    /// leave items in the person's keychain.
    private static var inMemory: Bool { ProcessInfo.processInfo.environment["MEETFACTS_EXPORT_SECRETS"] == "memory" }
    private static let memory = Mutex<[String: String]>([:])

    static func read(_ id: String, _ slot: Slot) -> String? {
        if inMemory { return memory.withLock { $0["\(id).\(slot.rawValue)"] } }
        var lookup = query(id, slot)
        lookup[kSecReturnData as String] = true
        lookup[kSecMatchLimit as String] = kSecMatchLimitOne
        var item: CFTypeRef?
        guard SecItemCopyMatching(lookup as CFDictionary, &item) == errSecSuccess,
            let data = item as? Data, let text = String(data: data, encoding: .utf8), !text.isEmpty
        else { return nil }
        return text
    }

    /// Store, or clear with nil or "".
    static func store(_ value: String?, _ id: String, _ slot: Slot) {
        if inMemory {
            let kept = value?.trimmingCharacters(in: .whitespacesAndNewlines)
            memory.withLock { $0["\(id).\(slot.rawValue)"] = kept?.isEmpty == false ? kept : nil }
            return
        }
        Keychain.delete(item(id, slot))
        guard let value = value?.trimmingCharacters(in: .whitespacesAndNewlines), !value.isEmpty else { return }
        var item = query(id, slot)
        item[kSecValueData as String] = Data(value.utf8)
        item[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlock
        SecItemAdd(item as CFDictionary, nil)
    }

    static func forget(_ id: String) {
        for slot in [Slot.url, .signingSecret, .token] { store(nil, id, slot) }
    }
}

/// What happened the last time a session went to a destination, kept in the
/// session folder (exports.json) so it travels with the recording, and so an
/// automatic send never posts the same meeting to a channel twice.
struct ExportDelivery: Codable, Equatable {
    var at: Date
    var ok: Bool
    /// The file written, the page made, or why it failed.
    var detail: String
    /// SHA-256 of a file written, so a note edited since is never overwritten.
    var fingerprint: String?
    var manual = false

    static func fileURL(in dir: URL) -> URL { dir.appendingPathComponent("exports.json") }

    static func all(in dir: URL) -> [String: ExportDelivery] {
        guard let data = try? Data(contentsOf: fileURL(in: dir)) else { return [:] }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return (try? decoder.decode([String: ExportDelivery].self, from: data)) ?? [:]
    }

    static func record(_ delivery: ExportDelivery, for id: String, in dir: URL) {
        var all = all(in: dir)
        all[id] = delivery
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        try? encoder.encode(all).write(to: fileURL(in: dir), options: .atomic)
    }
}

enum ExportError: LocalizedError, Equatable {
    case notSetUp(String)
    case needsPro
    case refused(Int, String)
    case unreachable(String)
    case badAddress(String)

    var errorDescription: String? {
        switch self {
        case .notSetUp(let what): return "Not set up yet: \(what)."
        case .needsPro: return "Sending outside this Mac is part of Meetfacts Pro."
        case .refused(let status, let said):
            return "Refused (HTTP \(status))" + (said.isEmpty ? "." : ": \(said)")
        case .unreachable(let why): return "Couldn’t reach it: \(why)"
        case .badAddress(let why): return why
        }
    }
}

/// Sending. Automatic sends happen after a meeting's summary (or transcript,
/// with summaries off); manual ones from the session's Send menu.
enum Exports {
    // MARK: When

    /// After a meeting is done. Each automatic destination that takes this
    /// meeting gets it once; a folder is written again when the note changed
    /// and nobody edited it.
    static func automatic(_ dir: URL, allowsPro: Bool = LicenceStore.allowsPro) async {
        let destinations = Config.exportDestinations().filter { $0.enabled && $0.trigger == .automatic }
        guard !destinations.isEmpty, FileManager.default.fileExists(atPath: dir.path) else { return }
        let session = SessionStore.load(dir: dir)
        guard session.hasTranscript, !session.nothingSaid else { return }
        let meeting = ExportMeeting.load(session)
        let past = ExportDelivery.all(in: dir)
        for destination in destinations {
            if destination.kind.needsPro, !allowsPro { continue }
            if let why = destination.rules.refusal(for: meeting) {
                TranscriptionCoordinator.appendLog(dir, "export to \(destination.displayName) skipped: \(why)")
                continue
            }
            if destination.kind != .folder, past[destination.id]?.ok == true { continue }
            let delivery = await deliver(meeting, to: destination, in: dir, manual: false)
            if !delivery.ok {
                notifyUser(
                    title: "Meetfacts — Couldn’t send to \(destination.displayName)",
                    body: "\(session.title): \(delivery.detail)", id: "export-\(destination.id)-\(session.id)",
                    userInfo: [Notifications.sessionKey: dir.path])
            }
        }
    }

    /// After a summary written by hand: notes already in a folder catch up.
    /// Nothing is posted anywhere it was not posted before.
    static func refreshFolders(_ dir: URL) async {
        let past = ExportDelivery.all(in: dir)
        let folders = Config.exportDestinations().filter {
            $0.enabled && $0.kind == .folder && past[$0.id]?.ok == true
        }
        guard !folders.isEmpty else { return }
        let meeting = ExportMeeting.load(SessionStore.load(dir: dir))
        for destination in folders where destination.rules.refusal(for: meeting) == nil {
            _ = await deliver(meeting, to: destination, in: dir, manual: false)
        }
    }

    /// From the Send menu: what was asked for, rules or not.
    @discardableResult
    static func send(_ session: Session, to destination: ExportDestination) async -> ExportDelivery {
        let meeting = ExportMeeting.load(session)
        if destination.kind.needsPro, !LicenceStore.allowsPro {
            return failed(ExportError.needsPro, destination, session.dir, manual: true)
        }
        return await deliver(meeting, to: destination, in: session.dir, manual: true)
    }

    // MARK: How

    private static func deliver(
        _ meeting: ExportMeeting, to destination: ExportDestination, in dir: URL, manual: Bool
    ) async -> ExportDelivery {
        do {
            let delivery: ExportDelivery
            switch destination.kind {
            case .folder: delivery = try writeFile(meeting, destination, dir: dir, manual: manual)
            case .slack: delivery = try await postSlack(meeting, destination)
            case .webhook: delivery = try await postWebhook(meeting, destination)
            case .notion: delivery = try await NotionExport.create(meeting, destination)
            }
            var recorded = delivery
            recorded.manual = manual
            ExportDelivery.record(recorded, for: destination.id, in: dir)
            TranscriptionCoordinator.appendLog(dir, "exported to \(destination.displayName): \(delivery.detail)")
            return recorded
        } catch {
            return failed(error, destination, dir, manual: manual)
        }
    }

    private static func failed(_ error: Error, _ d: ExportDestination, _ dir: URL, manual: Bool) -> ExportDelivery {
        let why = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
        let delivery = ExportDelivery(at: Date(), ok: false, detail: why, manual: manual)
        ExportDelivery.record(delivery, for: d.id, in: dir)
        TranscriptionCoordinator.appendLog(dir, "export to \(d.displayName) failed: \(why)")
        return delivery
    }

    // MARK: Folder

    static func folderURL(_ d: ExportDestination) -> URL? {
        guard let folder = d.folder, !folder.isEmpty else { return nil }
        return URL(fileURLWithPath: (folder as NSString).expandingTildeInPath, isDirectory: true)
    }

    static func sha(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    /// Write the note. A note someone has edited since Meetfacts wrote it is
    /// theirs: an automatic run leaves it alone, a manual one writes a copy.
    static func writeFile(
        _ meeting: ExportMeeting, _ d: ExportDestination, dir: URL, manual: Bool
    ) throws -> ExportDelivery {
        guard let root = folderURL(d) else { throw ExportError.notSetUp("choose a folder") }
        guard FileManager.default.fileExists(atPath: root.path) else {
            throw ExportError.badAddress("The folder \(root.path) is not there. Is the drive connected?")
        }
        let data = Data(ExportRender.markdown(meeting, d).utf8)
        let fingerprint = sha(data)
        var target = root.appendingPathComponent(ExportRender.relativePath(meeting, d))
        let previous = ExportDelivery.all(in: dir)[d.id]
        let fm = FileManager.default

        func ours(_ url: URL) -> Bool {
            guard let existing = try? Data(contentsOf: url) else { return true }
            return sha(existing) == previous?.fingerprint || existing == data
        }

        // Renamed since (a new title or pattern): the old note goes, if it is
        // still exactly what Meetfacts wrote.
        if let old = previous?.detail, previous?.ok == true, old != target.path,
            fm.fileExists(atPath: old), ours(URL(fileURLWithPath: old)),
            old.hasPrefix(root.path)
        {
            try? fm.removeItem(atPath: old)
        }
        if fm.fileExists(atPath: target.path), !ours(target) {
            guard manual else {
                return ExportDelivery(
                    at: Date(), ok: true, detail: target.path, fingerprint: previous?.fingerprint)
            }
            target = freeName(near: target)
        }
        try fm.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: target, options: .atomic)
        return ExportDelivery(at: Date(), ok: true, detail: target.path, fingerprint: fingerprint)
    }

    private static func freeName(near url: URL) -> URL {
        let base = url.deletingPathExtension().lastPathComponent
        let folder = url.deletingLastPathComponent()
        var n = 2
        while true {
            let candidate = folder.appendingPathComponent("\(base) \(n).md")
            if !FileManager.default.fileExists(atPath: candidate.path) { return candidate }
            n += 1
        }
    }

    // MARK: HTTP

    /// HTTPS, or plain HTTP only to this Mac (n8n or a script on localhost).
    static func checkedURL(_ text: String?, what: String) throws -> URL {
        guard let text = text?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty else {
            throw ExportError.notSetUp("add the \(what)")
        }
        guard let url = URL(string: text), let scheme = url.scheme?.lowercased(), url.host() != nil else {
            throw ExportError.badAddress("That \(what) isn’t a web address.")
        }
        let local = OMLXEngine.isLoopback(url.host())
        guard scheme == "https" || (scheme == "http" && local) else {
            throw ExportError.badAddress("The \(what) has to start with https:// (http:// only to this Mac).")
        }
        return url
    }

    private static let session: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 30
        config.urlCredentialStorage = nil
        config.httpCookieStorage = nil
        return URLSession(configuration: config)
    }()

    static var userAgent: String {
        "Meetfacts/\(Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "dev")"
    }

    /// Send, trying again after a server error, a rate limit or a dropped
    /// connection — never after a 4xx, which will only be refused again.
    static func perform(_ request: URLRequest, attempts: Int = 3) async throws -> (Data, HTTPURLResponse) {
        var lastError: Error = ExportError.unreachable("no answer")
        for attempt in 0..<attempts {
            if attempt > 0 { try? await Task.sleep(for: .seconds(attempt == 1 ? 2 : 8)) }
            do {
                let (data, response) = try await session.data(for: request)
                guard let http = response as? HTTPURLResponse else { throw ExportError.unreachable("no HTTP answer") }
                if (200..<300).contains(http.statusCode) { return (data, http) }
                let said = String(decoding: data.prefix(300), as: UTF8.self)
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                lastError = ExportError.refused(http.statusCode, said)
                if http.statusCode != 429, http.statusCode < 500 { throw lastError }
            } catch let error as ExportError {
                if case .refused(let status, _) = error, status != 429, status < 500 { throw error }
                lastError = error
            } catch {
                lastError = ExportError.unreachable(error.localizedDescription)
            }
        }
        throw lastError
    }

    static func postSlack(_ m: ExportMeeting, _ d: ExportDestination) async throws -> ExportDelivery {
        let url = try checkedURL(ExportSecrets.read(d.id, .url), what: "Slack webhook URL")
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue(userAgent, forHTTPHeaderField: "User-Agent")
        request.httpBody = ExportRender.jsonData([
            "text": ExportRender.slack(m, d), "unfurl_links": false, "unfurl_media": false,
        ])
        _ = try await perform(request)
        return ExportDelivery(at: Date(), ok: true, detail: "Posted to Slack")
    }

    static func postWebhook(_ m: ExportMeeting, _ d: ExportDestination) async throws -> ExportDelivery {
        let url = try checkedURL(ExportSecrets.read(d.id, .url), what: "webhook URL")
        let body = ExportRender.jsonData(ExportRender.json(m, d))
        let request = signedRequest(url: url, body: body, secret: ExportSecrets.read(d.id, .signingSecret))
        let (_, response) = try await perform(request)
        return ExportDelivery(at: Date(), ok: true, detail: "Delivered (HTTP \(response.statusCode))")
    }

    /// `X-Meetfacts-Signature: sha256=<hex HMAC-SHA256 of "<timestamp>.<body>">`
    /// with the destination's secret; the timestamp is sent too, so a
    /// receiver can refuse a replay of an old delivery.
    static func signedRequest(url: URL, body: Data, secret: String?, now: Date = Date(), delivery: String = UUID().uuidString) -> URLRequest {
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.httpBody = body
        let timestamp = String(Int(now.timeIntervalSince1970))
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue(userAgent, forHTTPHeaderField: "User-Agent")
        request.setValue("meeting.exported", forHTTPHeaderField: "X-Meetfacts-Event")
        request.setValue(delivery, forHTTPHeaderField: "X-Meetfacts-Delivery")
        request.setValue(timestamp, forHTTPHeaderField: "X-Meetfacts-Timestamp")
        if let secret, !secret.isEmpty {
            request.setValue("sha256=" + signature(body: body, timestamp: timestamp, secret: secret),
                forHTTPHeaderField: "X-Meetfacts-Signature")
        }
        return request
    }

    static func signature(body: Data, timestamp: String, secret: String) -> String {
        var signed = Data("\(timestamp).".utf8)
        signed.append(body)
        let mac = HMAC<SHA256>.authenticationCode(for: signed, using: SymmetricKey(data: Data(secret.utf8)))
        return mac.map { String(format: "%02x", $0) }.joined()
    }
}

/// A page in a Notion database, through Notion's API with an integration's
/// token. The database must be shared with that integration in Notion.
enum NotionExport {
    /// Overridable so `selftest` can stand a loopback server in for Notion.
    static var api: URL {
        if let override = ProcessInfo.processInfo.environment["MEETFACTS_NOTION_API"], let url = URL(string: override) {
            return url
        }
        return URL(string: "https://api.notion.com/v1/")!
    }
    static let version = "2025-09-03"
    static let blocksPerRequest = 100

    /// The database id from an id or any Notion link to it.
    static func databaseID(_ text: String?) -> String? {
        guard let text else { return nil }
        let path = text.split(separator: "?").first.map(String.init) ?? text
        let hex = path.replacingOccurrences(of: "-", with: "")
        guard let match = hex.range(of: "[0-9a-fA-F]{32}", options: [.regularExpression, .backwards]) else {
            return nil
        }
        return String(hex[match]).lowercased()
    }

    static func create(_ m: ExportMeeting, _ d: ExportDestination) async throws -> ExportDelivery {
        guard let token = ExportSecrets.read(d.id, .token) else { throw ExportError.notSetUp("add the Notion token") }
        guard let database = databaseID(d.notionDatabase) else {
            throw ExportError.notSetUp("paste the Notion database link")
        }
        // Since 2025-09-03 a database holds data sources, and pages go into
        // one of those: the first, which is the only one most databases have.
        let (data, _) = try await Exports.perform(request("databases/\(database)", token: token))
        let sources = (try? JSONSerialization.jsonObject(with: data) as? [String: Any])?["data_sources"] as? [[String: Any]]
        guard let source = sources?.first?["id"] as? String else {
            throw ExportError.badAddress("That link isn’t a Notion database this token can read.")
        }
        let (described, _) = try await Exports.perform(request("data_sources/\(source)", token: token))
        let schema = (try? JSONSerialization.jsonObject(with: described) as? [String: Any])?["properties"] as? [String: Any] ?? [:]
        var properties: [String: Any] = [:]
        for (name, value) in schema {
            guard let type = (value as? [String: Any])?["type"] as? String else { continue }
            switch type {
            case "title": properties[name] = ["title": ExportRender.richText(m.title)]
            case "date" where m.date != nil:
                properties[name] = ["date": ["start": ISO8601DateFormatter().string(from: m.date!)]]
            default: break
            }
        }
        guard !properties.isEmpty else {
            throw ExportError.badAddress("That link isn’t a Notion database this token can read.")
        }
        let blocks = ExportRender.notionBlocks(m, d)
        let first = Array(blocks.prefix(blocksPerRequest))
        let body: [String: Any] = ["parent": ["type": "data_source_id", "data_source_id": source], "properties": properties, "children": first]
        let (created, _) = try await Exports.perform(request("pages", token: token, method: "POST", body: body))
        let page = (try? JSONSerialization.jsonObject(with: created) as? [String: Any]) ?? [:]
        guard let pageID = page["id"] as? String else { throw ExportError.unreachable("Notion sent no page") }
        var rest = Array(blocks.dropFirst(blocksPerRequest))
        while !rest.isEmpty {
            let batch = Array(rest.prefix(blocksPerRequest))
            rest.removeFirst(batch.count)
            _ = try await Exports.perform(
                request("blocks/\(pageID)/children", token: token, method: "PATCH", body: ["children": batch]))
        }
        return ExportDelivery(at: Date(), ok: true, detail: page["url"] as? String ?? "Notion page \(pageID)")
    }

    static func request(_ path: String, token: String, method: String = "GET", body: [String: Any]? = nil) -> URLRequest {
        var request = URLRequest(url: api.appendingPathComponent(path))
        request.httpMethod = method
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        request.setValue(version, forHTTPHeaderField: "Notion-Version")
        request.setValue(Exports.userAgent, forHTTPHeaderField: "User-Agent")
        if let body {
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.httpBody = ExportRender.jsonData(body)
        }
        return request
    }
}
