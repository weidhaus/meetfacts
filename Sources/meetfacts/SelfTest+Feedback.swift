import AppKit
import Foundation
import SwiftUI

/// About › Feedback: the new-issue link carries the version facts and
/// nothing private; the iPhone beta row only shows with a link.
extension SelfTest {
    func feedback(_ c: Checks) throws {
        print("\nFeedback.issue")
        let url = Feedback.issue(version: "1.2.3 (45)", macOS: "26.1 (25B78)", mac: "Mac16,10")
        let parts = URLComponents(url: url, resolvingAgainstBaseURL: false)
        c.expect(parts?.host, "github.com", "opens on github.com")
        c.expect(parts?.path, "/weidhaus/meetfacts/issues/new", "a new issue in the meetfacts repo")
        c.expect(parts?.queryItems?.map(\.name), ["template", "version", "macos", "mac"], "the bug form, and only the version facts")
        c.expect(parts?.queryItems?.first { $0.name == "version" }?.value, "1.2.3 (45)", "spaces and brackets survive the URL")
        c.expect(url.absoluteString.contains("1.2.3%20(45)"), true, "the version is percent-encoded")
        // Only the query: the repo path has the owner's name in it.
        let values = (URLComponents(url: Feedback.currentIssue, resolvingAgainstBaseURL: false)?.queryItems ?? [])
            .compactMap(\.value).joined(separator: " ")
        let personal = [Host.current().localizedName ?? "", NSUserName(), NSFullUserName()].filter { $0.count > 2 }
        c.expect(personal.filter { values.contains($0) }, [], "never the Mac's name or the user's")
        c.expect(Feedback.contributing.absoluteString.hasSuffix("/CONTRIBUTING.md"), true, "Contribute opens the guide")
    }

    /// About drawn offscreen, light and dark, with and without the iPhone
    /// beta row. Only with MEETFACTS_PREVIEW_DIR set; written there as PNGs.
    func feedbackPreviews(_ c: Checks) throws {
        guard let dir = ProcessInfo.processInfo.environment["MEETFACTS_PREVIEW_DIR"] else { return }
        print("\nAbout previews")
        let folder = URL(fileURLWithPath: (dir as NSString).expandingTildeInPath, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let beta = URL(string: "https://testflight.apple.com/join/EXAMPLE")
        let shots: [(String, NSAppearance.Name, URL?)] = [
            ("about-light", .aqua, nil), ("about-dark", .darkAqua, nil),
            ("about-beta-light", .aqua, beta), ("about-beta-dark", .darkAqua, beta),
        ]
        let written: [Bool] = MainActor.assumeIsolated {
            _ = NSApplication.shared
            return shots.map { name, look, link in
                NSApp.appearance = NSAppearance(named: look)
                let page = AboutPane(beta: link)
                    .padding(32)
                    .frame(width: 760, alignment: .topLeading)
                    .background(Studio.surface)
                    .environment(\.colorScheme, look == .aqua ? .light : .dark)
                let view = NSHostingView(rootView: page)
                view.appearance = NSAppearance(named: look)
                let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 760, height: 900),
                                      styleMask: [.borderless], backing: .buffered, defer: false)
                window.appearance = NSAppearance(named: look)
                window.contentView = view
                RunLoop.main.run(until: Date().addingTimeInterval(0.5))
                window.setContentSize(NSSize(width: 760, height: max(view.fittingSize.height, 200)))
                view.layoutSubtreeIfNeeded()
                RunLoop.main.run(until: Date().addingTimeInterval(0.3))
                guard let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return false }
                view.cacheDisplay(in: view.bounds, to: rep)
                guard let png = rep.representation(using: .png, properties: [:]) else { return false }
                return (try? png.write(to: folder.appendingPathComponent("\(name).png"))) != nil
            }
        }
        c.expect(written, [true, true, true, true], "About drawn in light and dark, with and without the beta row")
    }
}
