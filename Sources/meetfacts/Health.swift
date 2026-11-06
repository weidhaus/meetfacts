import Foundation

/// What is wrong with meetfacts right now, and the one way the user hears of it.
///
/// Finding out after the meeting that nothing was recorded is the failure this
/// exists to prevent, so nothing here waits for the menu to be opened. Each
/// problem, keyed by id ("mic.stopped", "doctor.microphone", …), alerts once
/// when it appears — a notification, a push to the phone when
/// `alerts_ntfy_url` is set, and a ⚠ beside the menu-bar mark that stays
/// until it clears — and, when the caller says so, once more when it clears.
@MainActor
final class Health {
    struct Problem: Equatable {
        let id: String
        var text: String
        var settingsURL: String?
    }

    /// Active problems, oldest first; the menu shows the first.
    private(set) var problems: [Problem] = []
    var onChange: (() -> Void)?
    private let alert: (_ title: String, _ body: String, _ urgent: Bool) -> Void

    init(alert: @escaping (String, String, Bool) -> Void = alertUser) {
        self.alert = alert
    }

    /// Raise `id`, or update its text without alerting again.
    func report(_ id: String, _ text: String, detail: String? = nil, settingsURL: String? = nil) {
        if let i = problems.firstIndex(where: { $0.id == id }) {
            guard problems[i].text != text || problems[i].settingsURL != settingsURL else { return }
            problems[i].text = text
            problems[i].settingsURL = settingsURL
        } else {
            problems.append(Problem(id: id, text: text, settingsURL: settingsURL))
            FileHandle.standardError.write(Data("\(Self.stamp()) problem: \(text)\n".utf8))
            alert("Meetfacts — \(text)", detail ?? text, true)
        }
        onChange?()
    }

    /// Drop `id`. `resolved`, when given, tells the user it is over.
    func clear(_ id: String, resolved: String? = nil) {
        guard let i = problems.firstIndex(where: { $0.id == id }) else { return }
        let gone = problems.remove(at: i)
        FileHandle.standardError.write(Data("\(Self.stamp()) resolved: \(gone.text)\n".utf8))
        if let resolved { alert("Meetfacts — \(resolved)", "Was: \(gone.text)", false) }
        onChange?()
    }

    /// Drop every problem under `prefix` silently — a recording's own, once it stops.
    func clearAll(_ prefix: String) {
        for problem in problems where problem.id.hasPrefix(prefix) { clear(problem.id) }
    }

    /// The err.log had no timestamps, so "when did the mic stop" had no answer.
    nonisolated static func stamp(_ date: Date = Date()) -> String {
        date.formatted(Date.ISO8601FormatStyle(timeZone: .current))
    }
}

/// A notification on the Mac and, when `alerts_ntfy_url` is configured, a
/// push to the phone — for the moments the user is not looking at the Mac.
func alertUser(title: String, body: String, urgent: Bool = true) {
    notifyUser(title: title, body: body)
    Push.send(title: title, body: body, urgent: urgent)
}

/// ntfy push. `alerts_ntfy_url` is the topic URL (https://host/topic);
/// `alerts_ntfy_token`, if set, is an ntfy access token sent as a bearer
/// token. Published as JSON to the server root, because ntfy's Title header
/// cannot carry "—" or umlauts.
enum Push {
    static func request(title: String, body: String, urgent: Bool, url: URL, token: String?) -> URLRequest? {
        let topic = url.lastPathComponent
        guard url.scheme == "https" || url.scheme == "http", !topic.isEmpty, topic != "/" else { return nil }
        var request = URLRequest(url: url.deletingLastPathComponent(), timeoutInterval: 15)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        if let token, !token.isEmpty {
            request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        }
        let message: [String: Any] = [
            "topic": topic, "title": title, "message": body,
            "priority": urgent ? 4 : 3, "tags": [urgent ? "warning" : "white_check_mark"],
        ]
        request.httpBody = try? JSONSerialization.data(withJSONObject: message)
        return request
    }

    static func send(title: String, body: String, urgent: Bool) {
        guard let url = Config.alertsNtfyURL(),
              let request = request(
                title: title, body: body, urgent: urgent, url: url, token: Config.alertsNtfyToken())
        else { return }
        URLSession.shared.dataTask(with: request) { _, response, error in
            let status = (response as? HTTPURLResponse)?.statusCode ?? 0
            guard error != nil || !(200..<300).contains(status) else { return }
            FileHandle.standardError.write(Data(
                "push failed: \(error.map { "\($0)" } ?? "HTTP \(status)") — \(title)\n".utf8))
        }.resume()
    }
}

/// Proof of life on disk, so a launch can say meetfacts was gone.
///
/// Rewritten every minute and marked clean on every orderly quit — the menu,
/// Sparkle and logout all go through `NSApp.terminate`. A launch that finds it
/// unclean means the last run crashed or was killed: the user hears when it
/// stopped and which recording it cut short, at the next start rather than never.
enum Heartbeat {
    struct Beat: Codable, Equatable {
        var at: Date
        var clean: Bool
        var recording: String?
    }

    static let url = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent("Library/Application Support/meetfacts/heartbeat.json")

    static func write(_ beat: Beat, to url: URL = url) {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        do {
            try FileManager.default.createDirectory(
                at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try encoder.encode(beat).write(to: url, options: .atomic)
        } catch {
            FileHandle.standardError.write(Data("heartbeat write failed: \(error)\n".utf8))
        }
    }

    static func read(from url: URL = url) -> Beat? {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return (try? Data(contentsOf: url)).flatMap { try? decoder.decode(Beat.self, from: $0) }
    }

    /// What to tell the user about the previous run, or nil if it ended in order.
    static func uncleanExit(_ beat: Beat?) -> String? {
        guard let beat, !beat.clean else { return nil }
        let when = beat.at.formatted(.dateTime.weekday().hour().minute())
        guard let recording = beat.recording else { return "It was last seen running at \(when)." }
        return "It was last seen at \(when), while recording \(recording) — that recording ends there."
    }
}
