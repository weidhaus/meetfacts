import AppKit
import Foundation
import UserNotifications

/// User-visible notification.
///
/// A notification carries the icon of whatever posted it, so this is entirely
/// about identity. UserNotifications posts as meetfacts and shows meetfacts's icon;
/// the AppleScript fallback posts as Script Editor and shows its icon — the
/// blank badge that kept turning up.
enum Notifications {
    /// A notification with a button on it. macOS shows the button when the
    /// banner is expanded (hover, or Alert style in System Settings), and the
    /// app has to be running to receive the tap — which a menu-bar daemon is.
    enum Meeting {
        static let category = "meetfacts.meeting"
        static let startRecording = "meetfacts.start-recording"
    }

    /// "Transcription failed", with a button that queues it again.
    enum TranscriptionFailed {
        static let category = "meetfacts.transcription-failed"
        static let retry = "meetfacts.retry-transcription"
    }

    /// "Meeting seems over", with the button that keeps it recording.
    enum AutoStop {
        static let category = "meetfacts.auto-stop"
        static let keepRecording = "meetfacts.keep-recording"
        /// One request id, so the countdown, and the notice that it stopped,
        /// replace each other rather than pile up.
        static let id = "meetfacts.auto-stop"
    }

    /// "Stopped unexpectedly" mid-recording, with the button that starts a
    /// new one — through the normal start, consent step included. Never by
    /// itself. Not "Resume Recording", which carries on a paused one.
    enum StoppedUnexpectedly {
        static let category = "meetfacts.stopped-unexpectedly"
        /// The identifier from when the button said Resume Recording.
        static let resumeRecording = "meetfacts.resume-recording"
        static let title = "Start New Recording"
        /// One request id, so a crash loop's notices replace each other.
        static let id = "meetfacts.stopped-unexpectedly"
    }

    /// userInfo keys: the session folder a notification is about (its full
    /// path, `AppController.sessionDir`), and a System Settings URL or
    /// `AppLink` it opens. A click with neither does nothing.
    static let sessionKey = "session"
    static let linkKey = "link"

    /// Called on the main actor when a notification or one of its buttons is
    /// tapped, with the action identifier (`UNNotificationDefaultActionIdentifier`
    /// for the notification itself) and its userInfo. Set once at startup.
    nonisolated(unsafe) private static var actionHandler: ((String, [String: String]) -> Void)?

    static func onAction(_ handler: @escaping (String, [String: String]) -> Void) {
        lock.lock()
        actionHandler = handler
        lock.unlock()
    }

    fileprivate static func dispatch(_ identifier: String, _ info: [String: String]) {
        lock.lock()
        let handler = actionHandler
        lock.unlock()
        guard let handler else { return }
        DispatchQueue.main.async { handler(identifier, info) }
    }

    /// Called on the main actor once macOS has an answer about notifications,
    /// so alerts held back while it had none can go out (`Health`).
    nonisolated(unsafe) static var onDecided: (() -> Void)?

    /// A real .app, not the bare binary.
    ///
    /// Deliberately not `Bundle.main.bundleIdentifier != nil`, which was the
    /// old test and is always true here: meetfacts embeds its Info.plist into the
    /// executable via -sectcreate, so `Bundle.main` reports an identifier even
    /// for the loose binary. Launch Services does not agree, and Launch
    /// Services is who UserNotifications asks.
    static var isBundled: Bool { Bundle.main.bundlePath.hasSuffix(".app") }

    /// Presents banners while meetfacts is running. Without a delegate returning
    /// `.banner`, a notification posted by the running app is handed to
    /// Notification Center and never shown, which looks exactly like not
    /// posting at all.
    /// Stateless, and every method is a pure answer to the system, so shared
    /// use across threads is safe by construction rather than by locking.
    private final class Presenter: NSObject, UNUserNotificationCenterDelegate, @unchecked Sendable
    {
        func userNotificationCenter(
            _ center: UNUserNotificationCenter,
            willPresent notification: UNNotification
        ) async -> UNNotificationPresentationOptions {
            [.banner, .sound]
        }

        /// The button. Without this the tap is delivered nowhere and the
        /// notification just dismisses, which looks like a dead control.
        func userNotificationCenter(
            _ center: UNUserNotificationCenter,
            didReceive response: UNNotificationResponse
        ) async {
            let info = response.notification.request.content.userInfo
            Notifications.dispatch(
                response.actionIdentifier, info.reduce(into: [:]) { out, pair in
                    if let key = pair.key as? String, let value = pair.value as? String { out[key] = value }
                })
        }
    }

    private static let presenter = Presenter()

    /// What the system last said. Read on every post, written from its
    /// callbacks, so it lives behind a lock.
    private static let lock = NSLock()
    nonisolated(unsafe) private static var current = UNAuthorizationStatus.notDetermined

    static var isAuthorized: Bool {
        lock.lock()
        defer { lock.unlock() }
        return current == .authorized || current == .provisional
    }

    /// When the question was last put, or launch when launch left it to the
    /// welcome window, in uptime seconds: `undecidedLimit` runs from here.
    nonisolated(unsafe) private static var askedAt: TimeInterval?
    /// How long an unanswered question holds alerts back, so a question
    /// nobody answers does not hold them for good.
    static let undecidedLimit: TimeInterval = 120

    /// macOS has not asked yet, or the question is still on screen. A post now
    /// is silently dropped, so problems wait for the answer (`Health`) — for
    /// `undecidedLimit` at most, from launch or from the question, whichever
    /// came last. The bare binary never gets asked; it posts through
    /// AppleScript instead.
    static var isUndecided: Bool {
        lock.lock()
        defer { lock.unlock() }
        guard isBundled, current == .notDetermined else { return false }
        return askedAt.map { ProcessInfo.processInfo.systemUptime - $0 < undecidedLimit } ?? true
    }

    /// Nobody has answered yet: there is nothing in System Settings to switch
    /// on, so the fix is to ask.
    static var neverAnswered: Bool {
        lock.lock()
        defer { lock.unlock() }
        return isBundled && current == .notDetermined
    }

    private static func setStatus(_ value: UNAuthorizationStatus) {
        lock.lock()
        let decided = current == .notDetermined && value != .notDetermined
        current = value
        lock.unlock()
        if decided { DispatchQueue.main.async { onDecided?() } }
    }

    /// Set up at startup, and ask then unless `ask` is false — while the
    /// welcome window is still to come, which asks at its own step.
    ///
    /// The old code requested authorization inside every post, on a background
    /// thread, and quietly fell back to AppleScript whenever the answer was
    /// anything but yes. An unanswered request is not a denial — but it took
    /// the same branch, so every notification came out wearing Script Editor's
    /// icon and nothing ever said why.
    static func prepare(ask: Bool = true) {
        guard isBundled else {
            logError(Data(
                "notifications: running outside the app bundle — alerts will use the generic script icon\n"
                    .utf8))
            return
        }
        // After the run loop is going, not before. UNUserNotificationCenter
        // answers "Notifications are not allowed for this application" when it
        // is asked by an app that has not finished launching — which is what
        // it did here, because this used to be called on the line above
        // NSApplication.run().
        DispatchQueue.main.async {
            let center = UNUserNotificationCenter.current()
            center.delegate = presenter
            registerCategories(on: center)
            withdrawLeftovers()
            if ask {
                request(nil)
            } else {
                // Not asked, but the clock still starts: alerts must not wait
                // forever on a question that is never put.
                lock.lock()
                askedAt = ProcessInfo.processInfo.systemUptime
                lock.unlock()
                refresh()
            }
        }
    }

    /// Ask macOS for permission now — from onboarding, in context. Calls back
    /// on the main queue with whether alerts may show. Answers at once, with
    /// no prompt, once the question has been answered before.
    static func ask(_ done: @escaping @MainActor (Bool) -> Void) {
        guard isBundled else {
            return DispatchQueue.main.async { MainActor.assumeIsolated { done(false) } }
        }
        DispatchQueue.main.async {
            UNUserNotificationCenter.current().delegate = presenter
            request { ok in DispatchQueue.main.async { MainActor.assumeIsolated { done(ok) } } }
        }
    }

    /// The one request, and what it said.
    private static func request(_ answered: (@Sendable (Bool) -> Void)?) {
        lock.lock()
        askedAt = ProcessInfo.processInfo.systemUptime
        lock.unlock()
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { ok, error in
            if let error {
                // A failed request is not a denial: read what the system holds.
                refresh()
                logError(Data(
                    "notifications: authorization failed — \(error.localizedDescription)\n".utf8))
            } else {
                // Now, not on the next refresh, so the menu and the alerts
                // held for this answer see it straight away.
                setStatus(ok ? .authorized : .denied)
                if !ok {
                    logError(Data(
                        "notifications: not allowed — System Settings › Notifications › Meetfacts\n".utf8))
                }
            }
            answered?(ok)
        }
    }

    /// Registered before anything is posted: a notification naming a category
    /// the system has never seen shows up with no button at all. Both entry
    /// points call this, so the CLI's test notification carries the same
    /// button as the daemon's real one.
    /// Again before each notification that starts a recording: whether its
    /// button brings Meetfacts forward follows the consent setting, which can
    /// change at any time.
    static func registerCategories(on center: UNUserNotificationCenter = .current()) {
        center.setNotificationCategories([
            UNNotificationCategory(
                identifier: Meeting.category,
                actions: [
                    UNNotificationAction(
                        identifier: Meeting.startRecording,
                        title: "Start Recording",
                        // When the consent step is on, brings Meetfacts forward,
                        // so the consent panel it opens is key and takes Return and Esc.
                        options: Consent.isEnabled ? [.foreground] : [])
                ],
                intentIdentifiers: [],
                options: []),
            UNNotificationCategory(
                identifier: TranscriptionFailed.category,
                actions: [UNNotificationAction(identifier: TranscriptionFailed.retry, title: "Retry", options: [])],
                intentIdentifiers: [], options: []),
            UNNotificationCategory(
                identifier: AutoStop.category,
                actions: [UNNotificationAction(identifier: AutoStop.keepRecording, title: "Keep Recording", options: [])],
                intentIdentifiers: [], options: []),
            UNNotificationCategory(
                identifier: StoppedUnexpectedly.category,
                actions: [
                    UNNotificationAction(
                        identifier: StoppedUnexpectedly.resumeRecording, title: StoppedUnexpectedly.title,
                        options: Consent.isEnabled ? [.foreground] : [])
                ],
                intentIdentifiers: [], options: []),
            StillPaused.notificationCategory,
        ])
    }

    /// The same request, synchronously, for the CLI — which has no run loop
    /// for `prepare()` to defer onto and exits before any callback could fire.
    /// Semaphores here for the same reason they are elsewhere in this
    /// codebase: see RunBlocking.swift.
    @discardableResult
    static func prepareBlocking() -> Bool {
        guard isBundled else { return false }
        let center = UNUserNotificationCenter.current()
        center.delegate = presenter
        registerCategories(on: center)
        let done = DispatchSemaphore(value: 0)
        let box = Box<Bool>(false)
        center.requestAuthorization(options: [.alert, .sound]) { ok, _ in
            box.value = ok
            done.signal()
        }
        done.wait()
        setStatus(box.value ? .authorized : .denied)
        return box.value
    }

    /// Read the system's answer without asking for anything, synchronously.
    static func statusBlocking() -> UNAuthorizationStatus {
        guard isBundled else { return .notDetermined }
        let done = DispatchSemaphore(value: 0)
        let box = Box<UNAuthorizationStatus>(.notDetermined)
        UNUserNotificationCenter.current().getNotificationSettings { settings in
            box.value = settings.authorizationStatus
            done.signal()
        }
        done.wait()
        return box.value
    }

    /// Post and wait for the system to take it. Without the wait the CLI is
    /// gone before the request is delivered and nothing ever appears.
    static func postBlocking(title: String, body: String, category: String? = nil) -> Error? {
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        if let category { content.categoryIdentifier = category }
        let done = DispatchSemaphore(value: 0)
        let box = Box<Error?>(nil)
        UNUserNotificationCenter.current().add(
            UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil)
        ) { error in
            box.value = error
            done.signal()
        }
        done.wait()
        return box.value
    }

    /// Somewhere for a callback to put its answer that Swift 6 will allow a
    /// @Sendable closure to write to.
    private final class Box<T>: @unchecked Sendable {
        var value: T
        init(_ value: T) { self.value = value }
    }

    /// Re-read the system's answer. Authorization can be switched on or off
    /// in System Settings at any time, so the startup result goes stale.
    static func refresh() {
        guard isBundled else { return }
        UNUserNotificationCenter.current().getNotificationSettings { settings in
            setStatus(settings.authorizationStatus)
        }
    }

    /// Current authorization, for diagnostics.
    static func status(_ completion: @escaping @Sendable (UNAuthorizationStatus) -> Void) {
        guard isBundled else { return completion(.notDetermined) }
        UNUserNotificationCenter.current().getNotificationSettings { settings in
            completion(settings.authorizationStatus)
        }
    }

    /// `withdrawNotification`, by the name `Health.withdraw` is set from.
    static func withdraw(_ id: String) { withdrawNotification(id) }

    /// The ids this run has posted under (`notifyUser`), never withdrawn as
    /// an earlier run's. Behind `lock`.
    nonisolated(unsafe) private static var posted: Set<String> = []

    static func posting(_ id: String) {
        lock.lock()
        posted.insert(id)
        lock.unlock()
    }

    /// At launch, from `prepare`, once the app has finished launching and
    /// before anything is asked: withdraw what a run before this one left
    /// delivered about a state that ended with it. Nothing in this run
    /// would: `Health` withdraws only what it said itself, so a crash, a
    /// quit or an update left "Only 1.8 GB left" up for good.
    private static func withdrawLeftovers() {
        UNUserNotificationCenter.current().getDeliveredNotifications { delivered in
            let ids = leftovers(delivered.map(\.request.identifier))
            if !ids.isEmpty { UNUserNotificationCenter.current().removeDeliveredNotifications(withIdentifiers: ids) }
        }
    }

    /// Of the ids delivered, those an earlier run left (`leftOver`), less
    /// any this run has posted under since: Health may say the same again.
    static func leftovers(_ delivered: [String]) -> [String] {
        lock.lock()
        defer { lock.unlock() }
        return delivered.filter { leftOver($0) && !posted.contains($0) }
    }

    /// The notices no relaunch keeps true: the health alerts, the meeting
    /// nudge or "Still paused", and the long pause's.
    static func leftOver(_ id: String) -> Bool {
        id.hasPrefix(Health.noticeID("")) || id == NoticeID.meetingNudge || id == NoticeID.longPause
    }

    static func name(of status: UNAuthorizationStatus) -> String {
        switch status {
        case .notDetermined: return "not determined"
        case .denied: return "denied"
        case .authorized: return "authorized"
        case .provisional: return "provisional"
        case .ephemeral: return "ephemeral"
        @unknown default: return "unknown"
        }
    }
}

/// `id` replaces an earlier notification posted with the same one; `userInfo`
/// says what a click opens (`Notifications.sessionKey`, `.linkKey`).
func notifyUser(
    title: String, body: String, category: String? = nil, id: String? = nil, userInfo: [String: String] = [:]
) {
    // A terminal-run binary is never asked about notifications, so it posts
    // through AppleScript, with osascript's icon.
    guard Notifications.isBundled else {
        notifyViaAppleScript(title: title, body: body)
        return
    }
    // Not allowed means not shown. It used to mean AppleScript, which put
    // the banner up anyway, wearing Script Editor's icon, for someone who had
    // switched Meetfacts' notifications off. The menu still carries every
    // problem.
    guard Notifications.isAuthorized else {
        // Not the title: it can be a meeting's, and the log is no place for one.
        logError(Data("notification not shown (not allowed)\n".utf8))
        return
    }
    let content = UNMutableNotificationContent()
    content.title = title
    content.body = body
    content.userInfo = userInfo
    if let category {
        content.categoryIdentifier = category
        if category == Notifications.Meeting.category || category == Notifications.StoppedUnexpectedly.category
            || category == StillPaused.category {
            Notifications.registerCategories()
        }
    }
    if let id { Notifications.posting(id) }
    UNUserNotificationCenter.current().add(
        UNNotificationRequest(identifier: id ?? UUID().uuidString, content: content, trigger: nil)
    ) { error in
        // Only on a real failure to post. Falling back merely because
        // authorization had not been granted *yet* is what made the icon
        // wrong every time.
        if let error {
            logError(Data(
                "notification failed (\(error.localizedDescription)) — falling back\n".utf8))
            notifyViaAppleScript(title: title, body: body)
        }
    }
}

/// Withdraw a notification posted with `id`, from the screen and Notification Center.
func withdrawNotification(_ id: String) {
    guard Notifications.isBundled else { return }
    let center = UNUserNotificationCenter.current()
    center.removeDeliveredNotifications(withIdentifiers: [id])
    center.removePendingNotificationRequests(withIdentifiers: [id])
}

/// Keeps notifications working for a terminal-launched meetfacts. The icon is
/// osascript's rather than ours, which is the cost of having no bundle.
private func notifyViaAppleScript(title: String, body: String) {
    func quoted(_ s: String) -> String {
        "\"" + s.replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"") + "\""
    }
    let script = "display notification \(quoted(body)) with title \(quoted(title))"
    let task = Process()
    task.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
    task.arguments = ["-e", script]
    try? task.run()
}

/// The fallback, reachable by name for `notify --test`, which needs to post one
/// deliberately rather than as a consequence of failure.
func notifyViaAppleScriptForTest() {
    notifyViaAppleScript(title: "Meetfacts — test", body: "Fallback notification.")
}

/// Stable notification ids, so a notice can be replaced or withdrawn: a
/// session's when it is opened in the window, the nudge when its call is
/// recorded or over.
enum NoticeID {
    static func transcriptReady(_ dir: URL) -> String { "meetfacts.transcript-ready.\(dir.lastPathComponent)" }
    static let meetingNudge = "meetfacts.meeting-nudge"
    /// "Meetfacts is still paused", 2 hours in: gone once it is resumed or stopped.
    static let longPause = "meetfacts.long-pause"
    /// "Speech model needed": gone once the model is installed.
    static let speechModelNeeded = "meetfacts.speech-model-needed"
}
