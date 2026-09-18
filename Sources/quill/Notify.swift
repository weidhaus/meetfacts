import Foundation
import UserNotifications

/// User-visible notification.
///
/// Uses UserNotifications when quill is running from its .app wrapper, so the
/// alert carries quill's own icon. Falls back to osascript otherwise — running
/// the bare binary from a terminal has no bundle identity, and UNUserNotification
/// simply refuses to post, which would mean no notification at all rather than
/// an ugly one.
func notifyUser(title: String, body: String) {
    if Bundle.main.bundleIdentifier != nil {
        // Built inside the callback, and the center fetched there too: neither
        // is Sendable, and this closure runs off the calling thread.
        UNUserNotificationCenter.current()
            .requestAuthorization(options: [.alert, .sound]) { granted, _ in
                guard granted else {
                    notifyViaAppleScript(title: title, body: body)
                    return
                }
                let content = UNMutableNotificationContent()
                content.title = title
                content.body = body
                UNUserNotificationCenter.current().add(
                    UNNotificationRequest(
                        identifier: UUID().uuidString, content: content, trigger: nil))
            }
        return
    }
    notifyViaAppleScript(title: title, body: body)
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
    task.launchPath = "/usr/bin/osascript"
    task.arguments = ["-e", script]
    try? task.run()
}
