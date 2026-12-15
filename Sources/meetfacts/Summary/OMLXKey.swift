import Foundation

/// The API key oMLX wants, if it wants one.
///
/// oMLX generates a key on first run and checks it even on loopback unless
/// that check is switched off in its dashboard. Asking every user to copy a
/// secret between two apps on the same Mac would be friction for nothing, so
/// the key is read from oMLX's own settings file when it is there.
///
/// A key typed into Meetfacts still wins: someone running oMLX on another machine,
/// or with a key that is not in that file, needs a way to say so. That one
/// goes in the keychain rather than the config file — config.json is plain
/// text people paste into support mails.
///
/// The settings-file key is this Mac's own oMLX server's secret, so it is only
/// offered to a loopback host. A server on another machine gets a typed key or
/// none: its operator has no business holding the key to this one.
enum OMLXKey {
    enum Source: Equatable {
        case typed
        case omlxSettings
        case none
    }

    static var service: String {
        ProcessInfo.processInfo.environment["MEETFACTS_OMLX_SERVICE"] ?? "com.meetfacts.Meetfacts.omlx"
    }

    /// oMLX's settings file. Read-only, and never written to — it is another
    /// application's, and Meetfacts has no business editing it.
    static var settingsURL: URL {
        if let override = ProcessInfo.processInfo.environment["MEETFACTS_OMLX_SETTINGS"],
            !override.isEmpty
        {
            return URL(fileURLWithPath: (override as NSString).expandingTildeInPath)
        }
        return FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".omlx/settings.json")
    }

    /// The key for the configured host.
    static var current: String? { current(for: configuredHost) }

    /// The key to offer `host`: a typed one, else oMLX's own when `host` is
    /// this Mac.
    static func current(for host: URL) -> String? { typed() ?? settingsKey(for: host) }

    /// oMLX's settings-file key, but only for a loopback `host`.
    static func settingsKey(for host: URL) -> String? {
        OMLXEngine.isLoopback(host.host()) ? fromSettings() : nil
    }

    private static var configuredHost: URL { Config.omlxHost() ?? OMLXEngine.defaultHost }

    // MARK: - Lookup audit

    /// How many times `typed()` or `fromSettings()` has been called — a
    /// keychain query, or a read of oMLX's settings file — counted whether or
    /// not a key was found.
    ///
    /// Nothing in the app reads this. It exists so that a check which sends a
    /// real request can show it never reached for anybody's actual key: an
    /// `OMLXEngine.Credential.fixed` source must leave this number alone.
    /// Counting the attempt rather than the hit is deliberate — a lookup that
    /// found nothing still read the keychain.
    ///
    /// Read it for exactly what it measures, which is these two entry points
    /// and nothing wider. It is not an OS credential audit and not a sandbox:
    /// it says that Meetfacts' own oMLX key source was not consulted, not that
    /// no credential store was touched by anything in the process. Foundation
    /// has its own ambient credentials — `URLCredentialStorage` on the default
    /// session configuration, and the cached credentials it may offer in answer
    /// to an HTTP or proxy authentication challenge — and none of those pass
    /// through here, so none of them would move this number. Establishing
    /// *that* would need the session configured to carry no credential storage
    /// and to refuse every non-server-trust challenge, which is a wider
    /// transport policy than this counter claims.
    private static let auditLock = NSLock()
    nonisolated(unsafe) private static var lookupCount = 0

    static var lookups: Int { auditLock.withLock { lookupCount } }

    private static func countLookup() {
        auditLock.withLock { lookupCount += 1 }
    }

    static var source: Source {
        if typed() != nil { return .typed }
        return settingsKey(for: configuredHost) != nil ? .omlxSettings : .none
    }

    /// The key as oMLX has it, or nil when there is no file, no key in it, or
    /// the file is not the shape this expects. Every one of those is a reason
    /// to fall back quietly rather than to fail: the server may not want a key
    /// at all.
    static func fromSettings() -> String? {
        countLookup()
        guard let data = try? Data(contentsOf: settingsURL),
            let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
            let auth = object["auth"] as? [String: Any],
            let key = auth["api_key"] as? String,
            !key.isEmpty
        else { return nil }
        return key
    }

    // MARK: - Keychain

    private static func query() -> [String: Any] { Keychain.scoped(item()) }

    private static func item() -> [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: "api-key",
        ]
    }

    static func typed() -> String? {
        countLookup()
        var lookup = query()
        lookup[kSecReturnData as String] = true
        lookup[kSecMatchLimit as String] = kSecMatchLimitOne
        var item: CFTypeRef?
        guard SecItemCopyMatching(lookup as CFDictionary, &item) == errSecSuccess,
            let data = item as? Data, let text = String(data: data, encoding: .utf8),
            !text.isEmpty
        else { return nil }
        return text
    }

    /// Store a key, or clear it by passing nil or an empty string.
    static func store(_ key: String?) {
        Keychain.delete(item())
        guard let key, !key.isEmpty else { return }
        var item = query()
        item[kSecValueData as String] = Data(key.utf8)
        item[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlock
        SecItemAdd(item as CFDictionary, nil)
    }
}
