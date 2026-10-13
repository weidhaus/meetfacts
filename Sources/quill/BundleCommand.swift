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
        abstract: "Build a signed quill.app for distribution."
    )

    @Option(name: .long, help: "Directory to write quill.app into.")
    var output: String

    @Option(
        name: .long,
        help: """
            Signing identity (SHA-1 or name). Defaults to the team's newest Developer ID \
            (DEVELOPER_ID_SHA1 overrides), else quill-dev, else ad-hoc.
            """)
    var identity: String?

    /// Why this build must not be bundled for release, or `nil` if it may be.
    ///
    /// A plain static rather than inline in `run()`'s `#if !DEBUG` block so
    /// that it compiles in both configurations and `selftest` can drive it:
    /// a Debug build does not compile that block, and a Release build has no
    /// test target to call into. Same shape as the gate in meetfacts
    /// (WEI-235), minus its Polar check — quill has no Polar ids to leave
    /// unfilled.
    ///
    /// The returned string is the exact bytes for stderr, newline-terminated.
    static func releaseBlocker(identity: String) -> String? {
        // Ad-hoc ("-") and self-signed identities produce a bundle that cannot
        // be notarized, and Gatekeeper refuses an un-notarized app on a
        // customer's Mac. Signing anyway and printing a warning makes exit 0
        // mean "built", not "shippable". Same predicate the signer uses to
        // decide on a timestamp: only a real Developer ID gets one.
        if !Install.usesTimestamp(identity: identity) {
            return "✗ refusing to bundle a release build: \(identity) cannot be notarized\n"
                + "  need a Developer ID Application identity — pass --identity\n"
        }

        return nil
    }

    func run() throws {
        let installer = Install()
        let identity = try self.identity.map { Install.SigningIdentity(id: $0, name: $0) }
            ?? installer.defaultSigningIdentity()

        // Debug builds are for local development, where a self-signed
        // certificate is expected, so the gate only applies once `#if DEBUG`
        // is compiled out. What it refuses, and why, is `releaseBlocker`.
        #if !DEBUG
            if let blocker = Self.releaseBlocker(identity: identity.id) {
                FileHandle.standardError.write(Data(blocker.utf8))
                throw ExitCode(1)
            }
        #endif

        let fm = FileManager.default
        let directory = URL(
            fileURLWithPath: (output as NSString).expandingTildeInPath, isDirectory: true)
        try fm.createDirectory(at: directory, withIntermediateDirectories: true)

        let binary = Bundle.main.executablePath ?? CommandLine.arguments[0]
        let destination = directory.appendingPathComponent("quill.app", isDirectory: true)

        _ = try installer.makeAppBundle(
            binary: binary, destination: destination, identity: identity.id)

        print("✓ \(destination.path)")
        print("  signed by: \(identity.name)")
        if identity.id != identity.name { print("  sha-1:     \(identity.id)") }
        print("  requires:  \(Install.designatedRequirement(identity: identity.id))")
        if !Install.usesTimestamp(identity: identity.id) {
            print("  ! not timestamped — notarization needs a Developer ID identity")
        }
    }
}
