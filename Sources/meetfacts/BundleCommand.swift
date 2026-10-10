import ArgumentParser
import Foundation

/// Build a distributable .app, without installing anything.
///
/// The same wrapper the installer makes — same Info.plist, same generated
/// icon, same identifier-pinned designated requirement — put somewhere of your
/// choosing and signed with whatever identity you name. A release artifact has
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
        help: "Signing identity. Defaults to the local development certificate.")
    var identity: String?

    /// Why this build must not be shipped, or nil if it may be.
    ///
    /// Both refusals are about the same trap: exiting 0 after producing an
    /// artifact nobody can sell. A release build with placeholder Polar ids
    /// takes a customer's money and then refuses their licence key, and an
    /// ad-hoc or self-signed bundle cannot be notarized, so Gatekeeper
    /// refuses it on a customer's Mac. `run()` only consults this under
    /// `#if !DEBUG` — local dev builds sign with a development certificate on
    /// purpose — but it is compiled, and checked by `selftest`, in both
    /// configurations. That is deliberate: behind the `#if` the gate is
    /// unreachable from a test, which is how WEI-88 shipped broken.
    ///
    /// Kept byte-identical to holdfn's copy so the two apps cannot drift into
    /// disagreeing about what is shippable.
    static func releaseBlocker(identity: String, polarIdentifiersUnset: [String]) -> String? {
        if !polarIdentifiersUnset.isEmpty {
            let unset = polarIdentifiersUnset.joined(separator: ", ")
            return """
                ✗ refusing to bundle a release build: PolarConfig.isConfigured is false
                  still a placeholder: \(unset)
                """
        }
        // Same predicate the signer uses to decide on a timestamp: only a
        // real Developer ID gets one.
        if !Install.usesTimestamp(identity: identity) {
            return """
                ✗ refusing to bundle a release build: \(identity) cannot be notarized
                  need a Developer ID Application identity — pass --identity
                """
        }
        return nil
    }

    func run() throws {
        let installer = Install()
        let identity = self.identity ?? installer.defaultSigningIdentity()

        #if !DEBUG
            // `PolarConfig` has not landed in this repo yet — the Polar port is
            // WEI-202 — so there is no set of identifiers to check and nothing
            // to pass but empty. The parameter stays in the signature so
            // landing the port is a one-line change here, and so the refusal
            // itself is already written and covered.
            if let blocker = Self.releaseBlocker(identity: identity, polarIdentifiersUnset: [])
            {
                FileHandle.standardError.write(Data("\(blocker)\n".utf8))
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
            binary: binary, destination: destination, identity: identity)

        print("✓ \(destination.path)")
        print("  signed by: \(identity)")
        if !Install.usesTimestamp(identity: identity) {
            print("  ! not timestamped — notarization needs a Developer ID identity")
        }
    }
}
