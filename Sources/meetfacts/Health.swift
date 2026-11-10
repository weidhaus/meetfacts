import Foundation

/// What is wrong with meetfacts right now, and the one way the user hears of it.
///
/// Finding out after the meeting that nothing was recorded is the failure this
/// exists to prevent, so nothing here waits for the menu to be opened. Each
/// problem, keyed by id ("rec.mic.stopped", "doctor.microphone", …), shows in
/// the menu and on the menu-bar mark for as long as it lasts, and alerts — a
/// notification — by one policy, the same as holdfn's:
///
/// - It alerts when raised, unless `deferring` says not now for that id (the
///   welcome window is up, which never holds a recording's own problems, or
///   macOS has not yet asked about notifications). Then it alerts once that
///   ends, if it is still there.
/// - It comes back quietly — menu and mark, no alert — until it has stayed
///   clear for five minutes since an occurrence that was announced or came
///   back quietly. Each quiet return's clear starts those five minutes again,
///   so a headset flapping all meeting alerts at its start, not every flap.
///   When nobody was ever told, or the last word was "resolved", which must
///   not stay the last word, its return is news.
/// - A quiet return that lasts five minutes is announced after all: it is
///   no longer a flap. One that means the meeting goes unrecorded
///   (`Severity.critical`) is announced after a minute: waiting five for a
///   mic that really failed lost five minutes of the meeting.
/// - "Resolved" is said only for a problem that was announced and lasted a
///   minute, and once per problem until a recording starts, pauses or ends
///   (`clearAll`): a flaky mic said it every flap, 72 banners an hour.
/// - Each problem's notification has one id (`noticeID`): its "resolved"
///   replaces it, and it is withdrawn (`withdraw`) when the problem clears
///   without one, or with the recording it belonged to.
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
        /// What the notification opens when clicked.
        let link: String?
        /// A stable notification id, so the alert can be withdrawn when its problem clears.
        var id: String? = nil
    }

    static let resolvedAfter: TimeInterval = 60
    /// How long a problem stays clear before its return is news again.
    static let cooldown: TimeInterval = 300

    /// The notification id of problem `id`, its alert and its "resolved" alike.
    nonisolated static func noticeID(_ id: String) -> String { "meetfacts.health.\(id)" }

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
    /// Withdraws a delivered notification by its id (`noticeID`).
    var withdraw: ((String) -> Void)?
    /// When each id last cleared after it was announced or came back
    /// quietly: its returns are quiet until `cooldown` after.
    private var cleared: [String: Date] = [:]
    /// Ids whose "resolved" has been said since `clearAll`.
    private var resolvedSaid: Set<String> = []
    /// What each id's notification says, while one is delivered.
    private var shown: [String: Shown] = [:]
    private enum Shown { case problem, resolved }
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

    /// Alerts as (title, body), never deferred.
    convenience init(alert: @escaping (String, String) -> Void) {
        self.init(deferring: { _ in false }) { alert($0.title, $0.body) }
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
            problem.quiet = shown[id] != .resolved && cleared[id].map { at.timeIntervalSince($0) < Self.cooldown } ?? false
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
        if let resolved, gone.announced, at.timeIntervalSince(gone.raisedAt) >= Self.resolvedAfter,
           resolvedSaid.insert(id).inserted {
            post(Alert(title: "Meetfacts — \(resolved)", body: "Was: \(gone.text)", link: nil, id: Self.noticeID(id)))
            shown[id] = .resolved
        } else if shown[id] == .problem {
            unshow(id)
        }
        // Held back and never announced: the cooldown, if any, stands as it was.
        if gone.announced || gone.quiet { cleared[id] = at }
        onChange?()
    }

    /// Drop every problem under `prefix` silently — a recording's own, once it
    /// stops — and withdraw what was said about them. Not a recovery, so no
    /// cooldown: the next recording's trouble is news, and its "resolved" too.
    func clearAll(_ prefix: String) {
        cleared = cleared.filter { !$0.key.hasPrefix(prefix) }
        resolvedSaid = []
        for id in shown.keys where id.hasPrefix(prefix) { unshow(id) }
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
            let after = problems[i].severity == .critical ? Self.resolvedAfter : Self.cooldown
            guard !problems[i].quiet || at.timeIntervalSince(problems[i].raisedAt) >= after else { continue }
            announce(&problems[i])
            released = true
        }
        if released { onChange?() }
    }

    private func announce(_ problem: inout Problem) {
        problem.announced = true
        shown[problem.id] = .problem
        post(Alert(title: "Meetfacts — \(problem.text)", body: problem.detail ?? problem.text,
                   link: problem.settingsURL ?? AppLink.menu, id: Self.noticeID(problem.id)))
    }

    private func unshow(_ id: String) {
        shown[id] = nil
        withdraw?(Self.noticeID(id))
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
        /// That recording was paused. Absent, as from an older copy: not paused.
        var paused: Bool?
        /// Unclean exits in a row before this run, each within `loopWithin`
        /// of the one before. Absent, as from an older copy: none counted.
        var unclean: Int? = nil
        /// When the last of them was.
        var uncleanAt: Date? = nil
    }

    static let url = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent("Library/Application Support/meetfacts/heartbeat.json")

    /// Exits closer together than this are one crash loop.
    static let loopWithin: TimeInterval = 15 * 60
    /// The unclean exit that says "keeps stopping"; those after it say nothing.
    static let loopAfter = 3

    /// This run's place in a run of unclean exits (`launched`), written into
    /// every beat until it quits in order, so the next launch can count on.
    nonisolated(unsafe) static var streak: (count: Int, at: Date)?

    /// What a launch says about the run before it, and the run of unclean
    /// exits it continues. Pure.
    ///
    /// KeepAlive relaunches a crashing app every ten seconds, and every
    /// launch said "Stopped unexpectedly". Now the first two do, the third
    /// says it keeps stopping, and the rest say nothing — unless one cut a
    /// recording short, which is always said.
    static func launched(after beat: Beat?) -> (notice: (title: String, body: String)?, streak: (count: Int, at: Date)?) {
        guard let beat, let gone = uncleanExit(beat) else { return (nil, nil) }
        let onward = beat.uncleanAt.map { beat.at.timeIntervalSince($0) < loopWithin } ?? false
        let count = onward ? (beat.unclean ?? 0) + 1 : 1
        let streak = (count, beat.at)
        if count < loopAfter { return (("Meetfacts — Stopped unexpectedly", gone), streak) }
        guard count == loopAfter || beat.recording != nil else { return (nil, streak) }
        return (("Meetfacts — Keeps stopping", "It has stopped \(count) times in a row, minutes apart. \(gone)"), streak)
    }

    /// Not once Uninstall has removed it: every caller — the minute's beat,
    /// a quit — would put it back.
    static func write(_ beat: Beat, to url: URL = url) {
        guard !Uninstall.done else { return }
        var beat = beat
        if !beat.clean, beat.unclean == nil, let streak {
            beat.unclean = streak.count
            beat.uncleanAt = streak.at
        }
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
        if beat.paused == true { return "It was last seen at \(when), with \(recording) paused — that recording ends there." }
        return "It was last seen at \(when), while recording \(recording) — that recording ends there."
    }
}
