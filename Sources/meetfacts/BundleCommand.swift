import ArgumentParser
import Foundation

/// Build a distributable .app, without installing anything.
///
/// The same wrapper the installer makes — same Info.plist, same generated
/// icon, same designated requirement — put somewhere of your choosing and
/// signed with whatever identity you name. A release artifact has
/// to be the bundle the daemon actually runs; rebuilding an approximation of
/// it in a shell script is how the two quietly drift apart.
struct BundleCommand: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "bundle",
        abstract: "Build a signed meetfacts.app for distribution."
    )

    @Option(name: .long, help: "Directory to write meetfacts.app into.")
    var output: String

    @Option(
        name: .long,
        help: """
            Signing identity (SHA-1 or name). Defaults to the team's newest Developer ID \
            (DEVELOPER_ID_SHA1 overrides), else meetfacts-dev, else ad-hoc.
            """)
    var identity: String?

    @Option(
        name: .customLong("provisioning-profile"),
        help: "Developer ID provisioning profile for com.meetfacts.Meetfacts: the keychain items move to the data-protection keychain.")
    var provisioningProfile: String?

    /// Why this build must not be bundled for release, or `nil` if it may be.
    ///
    /// Both refusals used to sit inline in `run()`'s `#if !DEBUG` block, where
    /// nothing could reach them: a Debug build does not compile that block, and
    /// a Release build has no test target to call into. That is how WEI-88
    /// shipped a release gate and still closed with the bug in its own title
    /// live — `bundle --identity -` exiting 0. Out here the predicate compiles
    /// in *both* configurations, so `selftest` drives it and `run()` only
    /// decides whether to consult it.
    ///
    /// The returned string is the exact bytes for stderr, newline-terminated.
    ///
    /// Takes the whole `SigningIdentity` because the two halves are not
    /// interchangeable: the certificate is judged by its `id`, and the message
    /// quotes its `name`, which is the part a release manager recognises.
    ///
    /// `polarIdentifiersUnset` is passed in rather than read from `PolarConfig`
    /// so the checks can reach every branch without a build that has real ids
    /// in it. `PolarConfig.unconfiguredIdentifierNames` is empty exactly when
    /// `isConfigured` is true, which is what makes testing the emptiness of
    /// this list the same test as the old `!isConfigured` — the selftest
    /// asserts that equivalence rather than trusting it.
    static func releaseBlocker(
        identity: Install.SigningIdentity, polarIdentifiersUnset: [String]
    ) -> String? {
        // A release build shipped with placeholder Polar ids takes a
        // customer's money and then refuses their licence key. Checked first
        // because it is the refusal a release manager cannot argue with from
        // the command line: a wrong --identity is one retry away, an unfilled
        // product id needs somebody to go and create the product.
        if !polarIdentifiersUnset.isEmpty {
            let unset = polarIdentifiersUnset.joined(separator: ", ")
            return "✗ refusing to bundle a release build: PolarConfig.isConfigured is false\n"
                + "  still a placeholder: \(unset)\n"
        }

        // Ad-hoc ("-") and self-signed identities produce a bundle that cannot
        // be notarized, and Gatekeeper refuses an un-notarized app on a
        // customer's Mac. Signing anyway and printing a warning makes exit 0
        // mean "built", not "shippable", which is the same trap the
        // placeholder check above closes. Same predicate the signer uses to
        // decide on a timestamp: only a real Developer ID gets one.
        if !Install.usesTimestamp(identity: identity.id) {
            return "✗ refusing to bundle a release build: \(identity.name) cannot be notarized\n"
                + "  need a Developer ID Application identity — pass --identity\n"
        }

        return nil
    }

    func run() throws {
        let installer = Install()
        let identity = try self.identity.map { Install.SigningIdentity(id: $0, name: $0) }
            ?? installer.defaultSigningIdentity()

        // Debug builds are for local development, where a placeholder Polar id
        // and a self-signed certificate are both expected, so the gate only
        // applies once `#if DEBUG` is compiled out — the same signal
        // `swift build -c release` already leaves in the binary. What it
        // refuses, and why, is `releaseBlocker`.
        #if !DEBUG
            if let blocker = Self.releaseBlocker(
                identity: identity,
                polarIdentifiersUnset: PolarConfig.unconfiguredIdentifierNames)
            {
                logError(Data(blocker.utf8))
                throw ExitCode(1)
            }
        #endif

        let fm = FileManager.default
        let directory = URL(
            fileURLWithPath: (output as NSString).expandingTildeInPath, isDirectory: true)
        try fm.createDirectory(at: directory, withIntermediateDirectories: true)

        let binary = Bundle.main.executablePath ?? CommandLine.arguments[0]
        let destination = directory.appendingPathComponent("meetfacts.app", isDirectory: true)

        _ = try installer.makeAppBundle(
            binary: binary, destination: destination, identity: identity.id,
            profile: provisioningProfile.map { URL(fileURLWithPath: ($0 as NSString).expandingTildeInPath) })
        let info = NSDictionary(contentsOf: destination.appendingPathComponent("Contents/Info.plist"))

        // Without Assets.car the .app carries meetfacts.icns alone, which
        // macOS 26 draws inside the grey legacy container. Fine for a local
        // install, not for a release (AppIcon.bundle says why it is missing).
        #if !DEBUG
            if info?["CFBundleIconName"] == nil {
                try? fm.removeItem(at: destination)
                logError(
                    Data(
                        "✗ refusing to bundle a release build: no Assets.car (Branding/Meetfacts.icon + Xcode actool needed)\n"
                            .utf8))
                throw ExitCode(1)
            }
        #endif

        print("✓ \(destination.path)")
        print("  signed by: \(identity.name)")
        if identity.id != identity.name { print("  sha-1:     \(identity.id)") }
        print("  requires:  \(Install.designatedRequirement(identity: identity.id))")
        print(info?["CFBundleIconName"] == nil
            ? "  ! icon: meetfacts.icns only, no Assets.car (see above)"
            : "  icon: Assets.car (\(info?["CFBundleIconName"] ?? "")) + \(info?["CFBundleIconFile"] ?? "")")
        print(provisioningProfile == nil
            ? "  keychain: login keychain (no --provisioning-profile)"
            : "  keychain: data-protection keychain, profile embedded")
        if !Install.usesTimestamp(identity: identity.id) {
            print("  ! not timestamped — notarization needs a Developer ID identity")
        }
    }
}
