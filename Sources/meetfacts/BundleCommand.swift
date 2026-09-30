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

    func run() throws {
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
        #endif

        let fm = FileManager.default
        let directory = URL(
            fileURLWithPath: (output as NSString).expandingTildeInPath, isDirectory: true)
        try fm.createDirectory(at: directory, withIntermediateDirectories: true)

        let binary = Bundle.main.executablePath ?? CommandLine.arguments[0]
        let destination = directory.appendingPathComponent("meetfacts.app", isDirectory: true)

        let installer = Install()
        let identity = self.identity ?? installer.defaultSigningIdentity()
        _ = try installer.makeAppBundle(
            binary: binary, destination: destination, identity: identity)

        print("✓ \(destination.path)")
        print("  signed by: \(identity)")
        if !Install.usesTimestamp(identity: identity) {
            print("  ! not timestamped — notarization needs a Developer ID identity")
        }
    }
}
