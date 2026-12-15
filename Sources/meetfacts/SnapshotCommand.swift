import AppKit
import ArgumentParser
import SwiftUI

/// TEMPORARY: renders Settings › Agents offscreen for review screenshots.
struct SnapshotCommand: ParsableCommand {
    static let configuration = CommandConfiguration(commandName: "snapshot-agents", shouldDisplay: false)

    @Option var out: String = "snapshots"

    func run() throws {
        MainActor.assumeIsolated {
            let app = NSApplication.shared
            app.setActivationPolicy(.accessory)
            try? FileManager.default.createDirectory(atPath: out, withIntermediateDirectories: true)
            for (name, appearance) in [("light", NSAppearance.Name.aqua), ("dark", .darkAqua)] {
                let model = SessionsModel(licence: { true })
                let view = SettingsSheet(tab: .agents).environment(model)
                    .environment(\.colorScheme, name == "dark" ? .dark : .light)
                let host = NSHostingView(rootView: view)
                host.appearance = NSAppearance(named: appearance)
                let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 600, height: 900),
                                      styleMask: [.titled], backing: .buffered, defer: false)
                window.appearance = NSAppearance(named: appearance)
                window.contentView = host
                host.frame = NSRect(x: 0, y: 0, width: 600, height: 900)
                for _ in 0..<20 { RunLoop.main.run(until: Date().addingTimeInterval(0.05)) }
                let size = host.fittingSize
                host.frame = NSRect(x: 0, y: 0, width: 600, height: max(400, size.height))
                window.setContentSize(host.frame.size)
                for _ in 0..<20 { RunLoop.main.run(until: Date().addingTimeInterval(0.05)) }
                guard let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds) else { continue }
                host.cacheDisplay(in: host.bounds, to: rep)
                let png = rep.representation(using: .png, properties: [:])
                try? png?.write(to: URL(fileURLWithPath: "\(out)/agents-\(name).png"))
                print("wrote \(out)/agents-\(name).png \(host.bounds.size)")
            }
        }
    }
}
