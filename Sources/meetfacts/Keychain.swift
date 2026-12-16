import Foundation
import Security

/// Which keychain Meetfacts' items live in (holdfn#82, for Meetfacts too).
///
/// The file-based login keychain checks every item against the app that
/// wrote it (its access list), so a build signed any other way, an older
/// signature or a local build, made macOS ask "Meetfacts wants to use your
/// confidential information". A build signed with a provisioning profile
/// that grants `keychain-access-groups` uses the data-protection keychain
/// instead. There an item belongs to the team's access group, and no build
/// of Meetfacts is asked about it. Every item's query goes through `scoped`
/// and every delete through `delete`; `migrate` copies the old items over.
enum Keychain {
    /// This process carries `keychain-access-groups`, which only an embedded
    /// profile can authorise: the data-protection keychain will answer. A
    /// build without it (a local build, CI) keeps to the login keychain.
    static let modern: Bool = {
        guard let task = SecTaskCreateFromSelf(nil) else { return false }
        return SecTaskCopyValueForEntitlement(task, "keychain-access-groups" as CFString, nil) != nil
    }()

    /// The team this process is signed by: nil for an ad-hoc or unsigned
    /// build (`swift build`, a self-test, CI, an agent's scratch build).
    static let signingTeam: String? = {
        var code: SecCode?
        guard SecCodeCopySelf([], &code) == errSecSuccess, let code else { return nil }
        var staticCode: SecStaticCode?
        guard SecCodeCopyStaticCode(code, [], &staticCode) == errSecSuccess, let staticCode else { return nil }
        var info: CFDictionary?
        guard SecCodeCopySigningInformation(staticCode, SecCSFlags(rawValue: kSecCSSigningInformation), &info)
            == errSecSuccess
        else { return nil }
        return (info as? [String: Any])?[kSecCodeInfoTeamIdentifier as String] as? String
    }()

    /// Only a build signed by our team may ask for the keychain password.
    /// Every ad-hoc build has a signature of its own, so the login keychain
    /// asked about each one, and "Always Allow" only ever added that one
    /// build to the item's list (holdfn#82). Pure.
    static func mayPrompt(team: String?) -> Bool { team == Install.teamID }

    /// First thing in every run: a build that is not ours never shows a
    /// keychain prompt. It reads a real item as "not allowed", and so behaves
    /// as a Mac without a licence or trial, instead of asking for the
    /// password. The legacy switch is the one that covers the file-based
    /// login keychain, where those prompts come from.
    static func quietUnlessReleased(team: String? = signingTeam) {
        guard !mayPrompt(team: team) else { return }
        SecKeychainSetUserInteractionAllowed(false)
    }

    /// `query` aimed at the keychain this build uses. Pure.
    static func scoped(_ query: [String: Any], modern: Bool = modern) -> [String: Any] {
        guard modern else { return query }
        var scoped = query
        scoped[kSecUseDataProtectionKeychain as String] = true
        return scoped
    }

    /// The item gone from both keychains: the login keychain's copy that
    /// `migrate` keeps would otherwise outlive a licence removed or a key
    /// cleared. Success when either held it; "not found" when neither did.
    @discardableResult
    static func delete(_ query: [String: Any], modern: Bool = modern) -> OSStatus {
        let current = SecItemDelete(scoped(query, modern: modern) as CFDictionary)
        guard modern else { return current }
        return combined(current, SecItemDelete(query as CFDictionary))
    }

    /// Two deletes' statuses as one. Pure.
    static func combined(_ current: OSStatus, _ legacy: OSStatus) -> OSStatus {
        if current == errSecSuccess || legacy == errSecSuccess { return errSecSuccess }
        if current != errSecItemNotFound { return current }
        return legacy
    }

    /// Every generic password of `services` in the login keychain, copied
    /// into the data-protection keychain where that one has none by the
    /// same service and account yet. The login keychain's copy stays: a
    /// build without the profile still finds it. Reading it is the last
    /// time the login keychain could ask, and only about an item an older,
    /// differently signed build wrote. At launch, before anything reads.
    /// Returns how many items were copied.
    @discardableResult
    static func migrate(services: [String], modern: Bool = modern) -> Int {
        guard modern else { return 0 }
        var copied = 0
        for service in services {
            for account in legacyAccounts(service: service) {
                let item: [String: Any] = [
                    kSecClass as String: kSecClassGenericPassword,
                    kSecAttrService as String: service,
                    kSecAttrAccount as String: account,
                ]
                let present = SecItemCopyMatching(scoped(item, modern: true) as CFDictionary, nil)
                guard present == errSecItemNotFound else {
                    if present != errSecSuccess {
                        logError(Data("keychain: could not look for \(service) in the data-protection keychain (\(present))\n".utf8))
                    }
                    continue
                }
                var lookup = item
                lookup[kSecReturnData as String] = true
                lookup[kSecMatchLimit as String] = kSecMatchLimitOne
                var found: CFTypeRef?
                let read = SecItemCopyMatching(lookup as CFDictionary, &found)
                guard read == errSecSuccess, let data = found as? Data else {
                    logError(Data("keychain: could not read \(service) from the login keychain (\(read))\n".utf8))
                    continue
                }
                var add = scoped(item, modern: true)
                add[kSecValueData as String] = data
                add[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlock
                let status = SecItemAdd(add as CFDictionary, nil)
                if status == errSecSuccess {
                    copied += 1
                } else {
                    logError(Data("keychain: could not move \(service) to the data-protection keychain (\(status))\n".utf8))
                }
            }
        }
        logError(Data("keychain: moved \(copied) item(s) to the data-protection keychain\n".utf8))
        return copied
    }

    /// The accounts the login keychain holds under `service`, read by their
    /// attributes alone: listing never asks for a secret, so never prompts.
    private static func legacyAccounts(service: String) -> [String] {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecReturnAttributes as String: true,
            kSecMatchLimit as String: kSecMatchLimitAll,
        ]
        var found: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &found)
        guard status == errSecSuccess, let items = found as? [[String: Any]] else {
            if status != errSecItemNotFound {
                logError(Data("keychain: could not list \(service) in the login keychain (\(status))\n".utf8))
            }
            return []
        }
        return items.compactMap { $0[kSecAttrAccount as String] as? String }
    }
}
