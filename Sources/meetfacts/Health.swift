import Foundation

/// What is wrong with meetfacts right now, and the one way the user hears of it.
///
/// Finding out after the meeting that nothing was recorded is the failure this
/// exists to prevent, so nothing here waits for the menu to be opened. Each
/// problem, keyed by id ("rec.mic.stopped", "doctor.microphone", …), shows in
/// the menu and on the menu-bar mark for as long as it lasts, and alerts — a
/// notification, and a push to the phone when `alerts_ntfy_url` is set — by
/// one policy, the same as holdfn's:
///
/// - It alerts when raised, unless `deferring` says not now for that id (the
///   welcome window is up, which never holds a recording's own problems, or
///   macOS has not yet asked about notifications). Then it alerts once that
///   ends, if it is still there.
/// - It comes back quietly — menu and mark, no alert — only within ten
///   minutes of the clear of an occurrence that was announced and whose end
///   was not. Quiet returns in between neither extend nor end that window,
///   so a flapping headset alerts once per ten minutes. After a "resolved",
///   or when nobody was ever told, its return is news.
/// - A quiet return that lasts a minute is announced after all: it is no
///   longer a flap, and the user's last word must not stay "all clear".
/// - "Resolved" is said only for a problem that was announced and lasted a
///   minute; one that came and went in seconds was never worth a second banner.
@MainActor
final class Health {
    /// "You are not being recorded" outranks everything else: it sorts first
    /// in the menu and fills the badge on the mark; a warning only rings it.
    enum Severity: Int, Comparable, Sendable {
        case critical, warning
        static func < (a: Severity, b: Severity) -> Bool { a.rawValue < b.rawValue }
    }

    struct Problem: Equatable {
        let id: String
        var text: String
        /// The second line in the menu, and the notification's body.
        var detail: String?
        /// What clicking it opens: a System Settings URL, or one of `AppLink`'s.
        var settingsURL: String?
        var raisedAt: Date
        /// Its alert went out, so its end may be announced too.
        var announced = false
        /// Came back inside the cooldown: shown, never alerted.
        var quiet = false
        var severity: Severity { Health.severity(of: id) }
    }

    struct Alert: Equatable {
        let title: String
        let body: String
        let urgent: Bool
        /// What the notification opens when clicked.
        let link: String?
    }

    static let resolvedAfter: TimeInterval = 60
    static let cooldown: TimeInterval = 600

    /// The problems that mean the meeting is going, or will go, unrecorded.
    /// "No sound from the other side yet" is a recording's, but a lobby
    /// says it too (`OneSideMissing.words`), so it only warns.
    nonisolated static func severity(of id: String) -> Severity {
        (id.hasPrefix("rec.") && id != "rec.system.quiet") || id == "doctor.microphone" || id == "doctor.recordings folder"
            ? .critical : .warning
    }

    /// Active problems, most severe first and oldest first within that; the
    /// menu lists them in this order and the mark names the first.
    private(set) var problems: [Problem] = []
    var onChange: (() -> Void)?
    /// When an announced occurrence of each id cleared without a "resolved":
    /// its returns are quiet for `cooldown` after. Set only by that clear,
    /// removed only by one that says "resolved".
    private var cleared: [String: Date] = [:]
    /// Whether to hold back the alert for this problem id now.
    private let deferring: (_ id: String) -> Bool
    private let now: () -> Date
    private let post: (Alert) -> Void

    init(
        deferring: @escaping (_ id: String) -> Bool, now: @escaping () -> Date = Date.init,
        post: @escaping (Alert) -> Void
    ) {
        self.deferring = deferring
        self.now = now
        self.post = post
    }

    /// Alerts as (title, body, urgent), never deferred.
    convenience init(alert: @escaping (String, String, Bool) -> Void) {
        self.init(deferring: { _ in false }) { alert($0.title, $0.body, $0.urgent) }
    }

    /// Raise `id`, or update what it says without alerting again.
    func report(_ id: String, _ text: String, detail: String? = nil, settingsURL: String? = nil) {
        if let i = problems.firstIndex(where: { $0.id == id }) {
            guard problems[i].text != text || problems[i].detail != detail || problems[i].settingsURL != settingsURL
            else { return }
            problems[i].text = text
            problems[i].detail = detail
            problems[i].settingsURL = settingsURL
        } else {
            let at = now()
            var problem = Problem(id: id, text: text, detail: detail, settingsURL: settingsURL, raisedAt: at)
            problem.quiet = cleared[id].map { at.timeIntervalSince($0) < Self.cooldown } ?? false
            FileHandle.standardError.write(Data(
                "\(Self.stamp(at)) problem: \(text)\(problem.quiet ? " (again, quietly)" : "")\n".utf8))
            if !problem.quiet, !deferring(id) { announce(&problem) }
            let slot = problems.firstIndex { $0.severity > problem.severity } ?? problems.endIndex
            problems.insert(problem, at: slot)
        }
        onChange?()
    }

    /// Drop `id`. `resolved`, when given, tells the user it is over — if they
    /// were told it began and it lasted long enough to matter.
    func clear(_ id: String, resolved: String? = nil) {
        guard let gone = drop(id) else { return }
        let at = now()
        if let resolved, gone.announced, at.timeIntervalSince(gone.raisedAt) >= Self.resolvedAfter {
            post(Alert(title: "Meetfacts — \(resolved)", body: "Was: \(gone.text)", urgent: false, link: nil))
            cleared[id] = nil
        } else if gone.announced {
            cleared[id] = at
        }
        // Never announced (quiet, or held back): the window, if any, stands as it was.
        onChange?()
    }

    /// Drop every problem under `prefix` silently — a recording's own, once it
    /// stops. Not a recovery, so no cooldown: the next recording's trouble is news.
    func clearAll(_ prefix: String) {
        cleared = cleared.filter { !$0.key.hasPrefix(prefix) }
        let ids = problems.map(\.id).filter { $0.hasPrefix(prefix) }
        guard !ids.isEmpty else { return }
        for id in ids { drop(id) }
        onChange?()
    }

    /// On the minute timer and when a deferral ends: alert what was held back
    /// and is still here, and a quiet return that has outlasted a flap.
    /// `onChange` when it alerts: VoiceOver hears what was alerted (`MenuAnnouncer`).
    func releaseDeferred() {
        let at = now()
        var released = false
        for i in problems.indices where !problems[i].announced && !deferring(problems[i].id) {
            guard !problems[i].quiet || at.timeIntervalSince(problems[i].raisedAt) >= Self.resolvedAfter else { continue }
            announce(&problems[i])
            released = true
        }
        if released { onChange?() }
    }

    /// Pushed as urgent only while the meeting is going unrecorded: a warning
    /// — a lobby's "no sound yet", a full disk ahead — is news, not an alarm.
    private func announce(_ problem: inout Problem) {
        problem.announced = true
        post(Alert(title: "Meetfacts — \(problem.text)", body: problem.detail ?? problem.text,
                   urgent: problem.severity == .critical, link: problem.settingsURL ?? AppLink.menu))
    }

    @discardableResult
    private func drop(_ id: String) -> Problem? {
        guard let i = problems.firstIndex(where: { $0.id == id }) else { return nil }
        let gone = problems.remove(at: i)
        FileHandle.standardError.write(Data("\(Self.stamp(now())) resolved: \(gone.text)\n".utf8))
        return gone
    }

    /// The err.log had no timestamps, so "when did the mic stop" had no answer.
    nonisolated static func stamp(_ date: Date = Date()) -> String {
        date.formatted(Date.ISO8601FormatStyle(timeZone: .current))
    }
}

/// What a problem or a notification opens, besides a System Settings URL.
/// Strings, so one field carries either and a notification's userInfo can hold it.
enum AppLink {
    static let microphone = "meetfacts:microphone"
    static let soundCheck = "meetfacts:sound-check"
    static let models = "meetfacts:settings/models"
    static let licence = "meetfacts:settings/licence"
    static let update = "meetfacts:update"
    /// This menu, where every problem is listed with its fix.
    static let menu = "meetfacts:menu"
    /// The auto-stop countdown's: keep the recording going.
    static let keepRecording = "meetfacts:keep-recording"
}

/// A notification on the Mac and, when `alerts_ntfy_url` is configured, a
/// push to the phone — for the moments the user is not looking at the Mac.
/// `category`, `id` and `userInfo` as for `notifyUser`; the push carries the words only.
func alertUser(
    title: String, body: String, urgent: Bool = true, category: String? = nil, id: String? = nil,
    userInfo: [String: String] = [:]
) {
    notifyUser(title: title, body: body, category: category, id: id, userInfo: userInfo)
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

    /// Not once Uninstall has removed it: every caller — the minute's beat,
    /// a quit — would put it back.
    static func write(_ beat: Beat, to url: URL = url) {
        guard !Uninstall.done else { return }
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
