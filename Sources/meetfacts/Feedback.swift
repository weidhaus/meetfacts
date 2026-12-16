import Foundation

/// Where About › Feedback points: a new GitHub issue with the facts a bug
/// report needs filled in, the contributing guide, and the iPhone beta.
///
/// The issue only carries what is shown here: app version, macOS version and
/// the Mac's model identifier (like "Mac16,10"). Never transcripts,
/// recordings, notes, settings or the Mac's name. The user reads and edits all of it
/// in the browser before anything is sent.
enum Feedback {
    static let repo = "https://github.com/weidhaus/meetfacts"

    /// The public TestFlight link for HoldFn for iPhone, which syncs meetings
    /// with Meetfacts (holdfn `Feedback.testFlight`, same link). Nil hides the row:
    /// set it once App Store Connect has an external group with a public link.
    static let testFlight: URL? = nil

    static var contributing: URL { URL(string: "\(repo)/blob/main/CONTRIBUTING.md")! }

    /// The new-issue page with the bug form (`.github/ISSUE_TEMPLATE/bug.yml`)
    /// and its fields filled in. Field names match the form's `id:` keys.
    static func issue(version: String, macOS: String, mac: String) -> URL {
        var parts = URLComponents(string: "\(repo)/issues/new")!
        parts.queryItems = [
            URLQueryItem(name: "template", value: "bug.yml"),
            URLQueryItem(name: "version", value: version),
            URLQueryItem(name: "macos", value: macOS),
            URLQueryItem(name: "mac", value: mac),
        ]
        return parts.url!
    }

    /// This copy of the app, as the form wants it: "1.3.3 (41)".
    static var appVersion: String {
        let info = Bundle.main.infoDictionary
        let short = info?["CFBundleShortVersionString"] as? String ?? "—"
        let build = info?["CFBundleVersion"] as? String
        return build.map { "\(short) (\($0))" } ?? short
    }

    /// "26.1 (25B78)", from the system itself.
    static var macOS: String {
        let v = ProcessInfo.processInfo.operatingSystemVersion
        let short = v.patchVersion == 0 ? "\(v.majorVersion).\(v.minorVersion)"
                                        : "\(v.majorVersion).\(v.minorVersion).\(v.patchVersion)"
        let full = ProcessInfo.processInfo.operatingSystemVersionString
        guard let open = full.range(of: "(Build "),
              let close = full.range(of: ")", range: open.upperBound..<full.endIndex) else { return short }
        return "\(short) (\(full[open.upperBound..<close.lowerBound]))"
    }

    /// The model identifier ("Mac16,10"): which Mac, not whose.
    static var mac: String {
        var size = 0
        guard sysctlbyname("hw.model", nil, &size, nil, 0) == 0, size > 0 else { return "—" }
        var bytes = [CChar](repeating: 0, count: size)
        guard sysctlbyname("hw.model", &bytes, &size, nil, 0) == 0 else { return "—" }
        return String(cString: bytes)
    }

    static var currentIssue: URL { issue(version: appVersion, macOS: macOS, mac: mac) }
}
