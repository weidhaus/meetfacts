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

    /// Called on the main actor when a notification button is tapped, with the
    /// action identifier. Set once at startup.
    nonisolated(unsafe) private static var actionHandler: ((String) -> Void)?

    static func onAction(_ handler: @escaping (String) -> Void) {
        lock.lock()
        actionHandler = handler
        lock.unlock()
    }

    fileprivate static func dispatch(_ identifier: String) {
        lock.lock()
        let handler = actionHandler
        lock.unlock()
        guard let handler else { return }
        DispatchQueue.main.async { handler(identifier) }
    }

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
            Notifications.dispatch(response.actionIdentifier)
        }
    }

    private static let presenter = Presenter()

    /// Whether the system actually let us in. Read on every post, written from
    /// the authorization callback, so it lives behind a lock.
    private static let lock = NSLock()
    nonisolated(unsafe) private static var granted = false

    static var isAuthorized: Bool {
        lock.lock()
        defer { lock.unlock() }
        return granted
    }

    private static func setAuthorized(_ value: Bool) {
        lock.lock()
        granted = value
        lock.unlock()
    }

    /// Ask once, at startup, and say what happened.
    ///
    /// The old code requested authorization inside every post, on a background
    /// thread, and quietly fell back to AppleScript whenever the answer was
    /// anything but yes. An unanswered request is not a denial — but it took
    /// the same branch, so every notification came out wearing Script Editor's
    /// icon and nothing ever said why.
    static func prepare() {
        guard isBundled else {
            FileHandle.standardError.write(Data(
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
            center.requestAuthorization(options: [.alert, .sound]) { ok, error in
                setAuthorized(ok)
                if let error {
                    FileHandle.standardError.write(Data(
                        "notifications: authorization failed — \(error.localizedDescription) — falling back to the generic script icon\n"
                            .utf8))
                } else if !ok {
                    FileHandle.standardError.write(Data(
                        "notifications: not allowed — System Settings → Notifications → meetfacts\n".utf8
                    ))
                }
            }
        }
    }

    /// The same request, synchronously, for the CLI — which has no run loop
    /// for `prepare()` to defer onto and exits before any callback could fire.
    /// Semaphores here for the same reason they are elsewhere in this
    /// codebase: see RunBlocking.swift.
    @discardableResult
    /// Registered before anything is posted: a notification naming a category
    /// the system has never seen shows up with no button at all. Both entry
    /// points call this, so the CLI's test notification carries the same
    /// button as the daemon's real one.
    private static func registerCategories(on center: UNUserNotificationCenter) {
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
                options: [])
        ])
    }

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
        setAuthorized(box.value)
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
            setAuthorized(settings.authorizationStatus == .authorized)
        }
    }

    /// Current authorization, for diagnostics.
    static func status(_ completion: @escaping @Sendable (UNAuthorizationStatus) -> Void) {
        guard isBundled else { return completion(.notDetermined) }
        UNUserNotificationCenter.current().getNotificationSettings { settings in
            completion(settings.authorizationStatus)
        }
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

func notifyUser(title: String, body: String, category: String? = nil) {
    // Both conditions, not just the bundle. Posting through
    // UserNotifications without authorization does not fail — the request is
    // accepted and silently never shown, so the previous version traded a
    // notification with the wrong icon for no notification at all.
    guard Notifications.isBundled, Notifications.isAuthorized else {
        notifyViaAppleScript(title: title, body: body)
        return
    }
    let content = UNMutableNotificationContent()
    content.title = title
    content.body = body
    // Only the UserNotifications path can carry a button; the AppleScript
    // fallback above cannot, which is why the body still says what to do.
    if let category { content.categoryIdentifier = category }
    UNUserNotificationCenter.current().add(
        UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil)
    ) { error in
        // Only on a real failure to post. Falling back merely because
        // authorization had not been granted *yet* is what made the icon
        // wrong every time.
        if let error {
            FileHandle.standardError.write(Data(
                "notification failed (\(error.localizedDescription)) — falling back\n".utf8))
            notifyViaAppleScript(title: title, body: body)
        }
    }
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
