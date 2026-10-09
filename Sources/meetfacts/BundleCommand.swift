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
            Signing identity (SHA-1 or name). Defaults to the team's one Developer ID \
            (DEVELOPER_ID_SHA1 picks among several), else meetfacts-dev, else ad-hoc.
            """)
    var identity: String?

    func run() throws {
        let fm = FileManager.default
        let directory = URL(
            fileURLWithPath: (output as NSString).expandingTildeInPath, isDirectory: true)
        try fm.createDirectory(at: directory, withIntermediateDirectories: true)

        let binary = Bundle.main.executablePath ?? CommandLine.arguments[0]
        let destination = directory.appendingPathComponent("meetfacts.app", isDirectory: true)

        let installer = Install()
        let identity = try self.identity.map { Install.SigningIdentity(id: $0, name: $0) }
            ?? installer.defaultSigningIdentity()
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
