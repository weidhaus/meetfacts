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

    /// Write the bundle's icon into `resources` and return the Info.plist keys
    /// that name it. meetfacts.icns always (CFBundleIconFile), so a bare binary
    /// anywhere still wraps itself with the right icon. Assets.car as well
    /// (CFBundleIconName), when this is the checkout `binary` was built in and
    /// Xcode's actool compiles Branding/Meetfacts.icon: the layered icon macOS
    /// 26 lights with its own glass. Without it, says why and ships the .icns.
    /// The same Assets.car carries the app's accent (NSAccentColorName), from
    /// Branding/Assets.xcassets: the amber AppKit draws selection, checkboxes,
    /// focus rings and default buttons in, where the system's blue was.
    static func bundle(into resources: URL, binary: String, minimumSystem: String) -> [String: String] {
        var keys: [String: String] = [:]
        if let icns = write(into: resources) { keys["CFBundleIconFile"] = icns }
        let fm = FileManager.default
        // Only inside a checkout: there the Command Line Tools are installed,
        // so xcrun answers rather than offering to install them.
        var dir = URL(fileURLWithPath: binary).resolvingSymlinksInPath().deletingLastPathComponent()
        var source: URL?
        while source == nil, dir.pathComponents.count > 1 {
            let icon = dir.appendingPathComponent("Branding/Meetfacts.icon", isDirectory: true)
            if fm.fileExists(atPath: icon.appendingPathComponent("icon.json").path) { source = icon }
            dir.deleteLastPathComponent()
        }
        guard let source else {
            note("Branding/Meetfacts.icon is not beside this build")
            return keys
        }
        let out = fm.temporaryDirectory.appendingPathComponent("meetfacts-icon-\(UUID().uuidString)", isDirectory: true)
        defer { try? fm.removeItem(at: out) }
        // Every path absolute: actool hands the job to a shared ibtoold daemon,
        // which resolves relative paths against its own working directory.
        try? fm.createDirectory(at: out, withIntermediateDirectories: true)
        let catalog = source.deletingLastPathComponent().appendingPathComponent("Assets.xcassets", isDirectory: true)
        let accent = fm.fileExists(atPath: catalog.appendingPathComponent("AccentColor.colorset/Contents.json").path)
        let actool = Install().run("/usr/bin/xcrun", ["actool", source.path] + (accent ? [catalog.path] : []) + [
            "--compile", out.path, "--platform", "macosx",
            "--minimum-deployment-target", minimumSystem, "--app-icon", "Meetfacts",
        ] + (accent ? ["--accent-color", "AccentColor"] : []) + [
            "--output-partial-info-plist", out.appendingPathComponent("partial.plist").path,
        ])
        guard actool.status == 0 else {
            note("xcrun actool exited \(actool.status) on \(source.path): \(actool.stderr.trimmingCharacters(in: .whitespacesAndNewlines))")
            return keys
        }
        // actool reports most errors on stdout and still exits 0.
        guard (try? fm.copyItem(at: out.appendingPathComponent("Assets.car"),
                                to: resources.appendingPathComponent("Assets.car"))) != nil
        else {
            note("xcrun actool made no Assets.car from \(source.path); run it by hand to see why (Branding/brand.md)")
            return keys
        }
        keys["CFBundleIconName"] = "Meetfacts"
        if accent { keys["NSAccentColorName"] = "AccentColor" }
        return keys
    }

    private static func note(_ why: String) {
        FileHandle.standardError.write(Data("! no Assets.car, the icon is meetfacts.icns alone: \(why)\n".utf8))
    }

    /// The icon's tile `points` wide, for the lockup beside the name (About,
    /// the library header). The canvas's transparent margin (100 of 1024 a
    /// side) falls outside the image, so the tile's edge is the image's edge
    /// and lines up with the text beside and below it. Drawn at whatever scale
    /// the screen has, and never the bare mark: an M right before "Meetfacts"
    /// reads "M Meetfacts".
    /// The handler is `@Sendable` because AppKit calls it on whatever thread
    /// draws the image; otherwise Swift 6 pins it to the main actor and traps.
    /// A hairline of light round the tile's edge, as the system's glass gives
    /// the icon: the warm dark tile is 1.11:1 on the dark sidebar, and
    /// without it the M floated with no tile around it.
    static func image(points: CGFloat) -> NSImage {
        NSImage(size: NSSize(width: points, height: points), flipped: false) { @Sendable rect in
            guard let ctx = NSGraphicsContext.current?.cgContext else { return false }
            let margin = rect.width * 100 / 824
            BrandMark.drawIcon(ctx, in: rect.insetBy(dx: -margin, dy: -margin))
            let rim = rect.insetBy(dx: 0.5, dy: 0.5)
            ctx.addPath(BrandMark.squircle(rim, radius: rim.width * 0.225))
            ctx.setStrokeColor(BrandMark.color(0xFFFFFF, 0.22))
            ctx.setLineWidth(1)
            ctx.strokePath()
            return true
        }
    }
}
