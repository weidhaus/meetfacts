import AppKit
import Foundation
import UserNotifications

/// User-visible notification.
///
/// A notification carries the icon of whatever posted it, so this is entirely
/// about identity. UserNotifications posts as quill and shows quill's feather;
/// the AppleScript fallback posts as Script Editor and shows its icon — the
/// blank badge that kept turning up.
enum Notifications {
    /// A real .app, not the bare binary.
    ///
    /// Deliberately not `Bundle.main.bundleIdentifier != nil`, which was the
    /// old test and is always true here: quill embeds its Info.plist into the
    /// executable via -sectcreate, so `Bundle.main` reports an identifier even
    /// for the loose binary. Launch Services does not agree, and Launch
    /// Services is who UserNotifications asks.
    static var isBundled: Bool { Bundle.main.bundlePath.hasSuffix(".app") }

    /// Presents banners while quill is running. Without a delegate returning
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
    }

    private static let presenter = Presenter()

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
        let center = UNUserNotificationCenter.current()
        center.delegate = presenter
        center.requestAuthorization(options: [.alert, .sound]) { granted, error in
            if let error {
                FileHandle.standardError.write(Data(
                    "notifications: authorization failed — \(error.localizedDescription)\n".utf8))
            } else if !granted {
                FileHandle.standardError.write(Data(
                    "notifications: not allowed — System Settings → Notifications → quill\n".utf8))
            }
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

func notifyUser(title: String, body: String) {
    guard Notifications.isBundled else {
        notifyViaAppleScript(title: title, body: body)
        return
    }
    let content = UNMutableNotificationContent()
    content.title = title
    content.body = body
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

/// Keeps notifications working for a terminal-launched quill. The icon is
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
