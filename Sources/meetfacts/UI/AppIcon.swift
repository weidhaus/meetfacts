import AppKit
import Foundation

/// Builds meetfacts's application icon at install time from the mark in
/// `BrandMark`, the same drawing as Branding/AppIcon.icns.
///
/// Generated rather than shipped so the binary stays self-contained — there is
/// no resource bundle to install alongside it. The icon matters because a
/// notification shows the icon of whatever posted it: without a bundle and an
/// icon, meetfacts's notifications carry the blank osascript badge.
enum AppIcon {
    /// Sizes macOS expects in an iconset, as (filename, pixel size).
    private static let sizes: [(String, Int)] = [
        ("icon_16x16.png", 16), ("icon_16x16@2x.png", 32),
        ("icon_32x32.png", 32), ("icon_32x32@2x.png", 64),
        ("icon_128x128.png", 128), ("icon_128x128@2x.png", 256),
        ("icon_256x256.png", 256), ("icon_256x256@2x.png", 512),
        ("icon_512x512.png", 512), ("icon_512x512@2x.png", 1024),
    ]

    /// Render the icon into `directory` as meetfacts.icns. Returns its filename, or
    /// nil if anything went wrong — an app without an icon is worse-looking,
    /// not broken, so this never throws into the install path.
    static func write(into directory: URL) -> String? {
        let fm = FileManager.default
        let iconset = directory.appendingPathComponent("meetfacts.iconset", isDirectory: true)
        try? fm.removeItem(at: iconset)
        guard (try? fm.createDirectory(at: iconset, withIntermediateDirectories: true)) != nil
        else { return nil }
        defer { try? fm.removeItem(at: iconset) }

        for (filename, pixels) in sizes {
            let png = NSBitmapImageRep(cgImage: BrandMark.icon(pixels)).representation(using: .png, properties: [:])
            guard let png, (try? png.write(to: iconset.appendingPathComponent(filename))) != nil else {
                return nil
            }
        }

        let icns = directory.appendingPathComponent("meetfacts.icns")
        let task = Process()
        task.executableURL = URL(fileURLWithPath: "/usr/bin/iconutil")
        task.arguments = ["-c", "icns", iconset.path, "-o", icns.path]
        task.standardError = Pipe()
        guard (try? task.run()) != nil else { return nil }
        task.waitUntilExit()
        guard task.terminationStatus == 0, fm.fileExists(atPath: icns.path) else { return nil }
        return "meetfacts.icns"
    }

    /// The icon `points` wide, for the lockup beside the name (About, the
    /// library header). Drawn at whatever scale the screen has, and never the
    /// bare mark: an M right before "Meetfacts" reads "M Meetfacts".
    /// The handler is `@Sendable` because AppKit calls it on whatever thread
    /// draws the image; otherwise Swift 6 pins it to the main actor and traps.
    static func image(points: CGFloat) -> NSImage {
        NSImage(size: NSSize(width: points, height: points), flipped: false) { @Sendable rect in
            guard let ctx = NSGraphicsContext.current?.cgContext else { return false }
            BrandMark.drawIcon(ctx, in: rect)
            return true
        }
    }
}
