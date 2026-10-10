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

    func run() throws {
        let installer = Install()
        let identity = try self.identity.map { Install.SigningIdentity(id: $0, name: $0) }
            ?? installer.defaultSigningIdentity()

        // A release build shipped with placeholder Polar ids takes a
        // customer's money and then refuses their licence key. Debug builds
        // are for local development, where placeholders are expected, so the
        // gate only applies once `#if DEBUG` is compiled out — the same
        // signal `swift build -c release` already leaves in the binary.
        #if !DEBUG
            if !PolarConfig.isConfigured {
                let unset = PolarConfig.unconfiguredIdentifierNames.joined(separator: ", ")
                FileHandle.standardError.write(
                    Data(
                        "✗ refusing to bundle a release build: PolarConfig.isConfigured is false\n"
                            .utf8))
                FileHandle.standardError.write(Data("  still a placeholder: \(unset)\n".utf8))
                throw ExitCode(1)
            }

            // Ad-hoc ("-") and self-signed identities produce a bundle that
            // cannot be notarized, and Gatekeeper refuses an un-notarized app
            // on a customer's Mac. Signing anyway and printing a warning makes
            // exit 0 mean "built", not "shippable", which is the same trap the
            // placeholder check above closes. Same predicate the signer uses to
            // decide on a timestamp: only a real Developer ID gets one.
            if !Install.usesTimestamp(identity: identity.id) {
                FileHandle.standardError.write(
                    Data(
                        "✗ refusing to bundle a release build: \(identity.name) cannot be notarized\n"
                            .utf8))
                FileHandle.standardError.write(
                    Data("  need a Developer ID Application identity — pass --identity\n".utf8))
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
            binary: binary, destination: destination, identity: identity.id)
        let info = NSDictionary(contentsOf: destination.appendingPathComponent("Contents/Info.plist"))

        // Without Assets.car the .app carries meetfacts.icns alone, which
        // macOS 26 draws inside the grey legacy container. Fine for a local
        // install, not for a release (AppIcon.bundle says why it is missing).
        #if !DEBUG
            if info?["CFBundleIconName"] == nil {
                try? fm.removeItem(at: destination)
                FileHandle.standardError.write(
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
        if !Install.usesTimestamp(identity: identity.id) {
            print("  ! not timestamped — notarization needs a Developer ID identity")
        }
    }
}
