import Foundation

/// Tailscale on this Mac, if it is there: its name on the tailnet
/// (`mac-studio.example.ts.net`) goes into the pairing code, so an iPhone
/// with Tailscale on reaches this Mac from anywhere. HoldFn sets nothing up
/// in Tailscale; it only asks the Tailscale app's own command line.
/// Shared byte for byte by HoldFn and Meetfacts.
enum Tailscale: Equatable, Sendable {
    case notInstalled
    /// Installed, but not connected (or its state couldn't be read).
    case stopped
    case connected(name: String)

    static let download = URL(string: "https://tailscale.com/download/mac")!
    /// Tailscale for iPhone in the App Store.
    static let iPhoneApp = URL(string: "https://apps.apple.com/app/tailscale/id1470499037")!
    /// The Tailscale app, where it signs in and connects; nil with only the command line.
    static var app: URL? {
        let url = URL(fileURLWithPath: "/Applications/Tailscale.app")
        return FileManager.default.fileExists(atPath: url.path) ? url : nil
    }

    /// The command lines the Tailscale apps install, in order.
    private static let commands = [
        "/Applications/Tailscale.app/Contents/MacOS/Tailscale",
        "/opt/homebrew/bin/tailscale",
        "/usr/local/bin/tailscale",
    ]

    var name: String? {
        if case .connected(let name) = self { return name }
        return nil
    }

    /// Asks `tailscale status --json`, giving up after two seconds.
    static func current() -> Tailscale {
        guard let path = commands.first(where: { FileManager.default.isExecutableFile(atPath: $0) }) else {
            return .notInstalled
        }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: path)
        process.arguments = ["status", "--json", "--peers=false"]
        let output = Pipe()
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        do { try process.run() } catch { return .stopped }
        let deadline = Date().addingTimeInterval(2)
        while process.isRunning && Date() < deadline { usleep(20_000) }
        if process.isRunning {
            process.terminate()
            return .stopped
        }
        return parse(output.fileHandleForReading.readDataToEndOfFile())
    }

    /// The status JSON: connected only when the backend runs and this Mac has a name.
    static func parse(_ data: Data) -> Tailscale {
        guard let status = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              status["BackendState"] as? String == "Running",
              let me = status["Self"] as? [String: Any],
              let dns = me["DNSName"] as? String
        else { return .stopped }
        let name = dns.hasSuffix(".") ? String(dns.dropLast()) : dns
        return name.isEmpty ? .stopped : .connected(name: name)
    }
}
