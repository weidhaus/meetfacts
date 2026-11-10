import AppKit
import Foundation
import SwiftUI

/// UX round 8, shell half: the menu, Sound Check, the glyph, consent, the
/// accent, and two clean-ups (retired settings, a corrupt pauses.json).
extension SelfTest {
    func r8Shell(_ c: Checks) throws {
        print("\nUX · shell, round 8")
        menuStateLine(c)
        soundCheckRows(c)
        glyphPixels(c)
        consentHeight(c)
        accentAsset(c)
        try retiredSettings(c)
        try linkedSettings(c)
        try corruptPauses(c)
    }

    private func menuStateLine(_ c: Checks) {
        let (state, widths, stopping) = MainActor.assumeIsolated {
            let bar = MenuBarController(statusBar: nil)
            bar.update(recording: true, elapsed: "12:34", title: "Standup")
            let line = bar.menu.items[0]
            let state = "\(line.title)|\(line.isEnabled)|\(line.action != nil && line.target != nil)"
            bar.updateResuming()
            bar.updateStopping()
            let stopping = [line.title] + bar.menu.items.dropFirst()
                .filter { $0.title == "Stopping…" || $0.title.hasPrefix("Resum") }
                .map { "\($0.title)|\($0.isEnabled)|\($0.isHidden)" }
            // One width for every figure: the elapsed time ticks in place.
            let font = bar.menu.font
            let widths = ["0", "1", "7"].map { NSAttributedString(string: $0, attributes: [.font: font as Any]).size().width }
            return (state, widths, stopping)
        }
        c.expect(state, "Recording · 12:34|true|true",
                 "menu: the state line is enabled, so not dimmed like an unavailable command, and opens the window")
        c.expect(Set(widths).count, 1, "menu: its figures are one width, so the clock ticks in place (\(widths))")
        c.expect(stopping, ["Stopping…", "Stopping…|false|false", "Resuming…|false|true"],
                 "menu: Stop during a resume says Stopping…, greys the toggle and hides Resume")
    }

    private func soundCheckRows(_ c: Checks) {
        let rows: [String] = MainActor.assumeIsolated {
            let view = SoundCheckView(rows: 2)
            view.setLabel("System audio could not be opened", row: 1, warning: true)
            view.frame.size.width = 320
            view.layoutSubtreeIfNeeded()
            let fields = view.subviews.compactMap { $0 as? NSTextField }
            let bars = view.subviews.compactMap { $0 as? NSLevelIndicator }
            let insets = (fields + bars).map { "\($0.frame.minX)/\(view.bounds.width - $0.frame.maxX)" }
            let line = fields[1].attributedStringValue
            var attached = false
            line.enumerateAttribute(.attachment, in: NSRange(location: 0, length: line.length)) { value, _, _ in
                if value != nil { attached = true }
            }
            return [Set(insets).sorted().joined(separator: " "), "\(attached)|\(line.string.contains("⚠"))",
                    view.accessibility(row: 1).label ?? "",
                    "\(bars[0].warningFillColor == .systemYellow)|\(bars[0].criticalFillColor == .systemRed)"]
        }
        c.expect(rows[0], "20.0/20.0", "Sound Check: 20 pt each side, and still once the menu widens it")
        c.expect(rows[1], "true|false", "Sound Check: a source that would not open has the SF Symbol, not a ⚠ in the text")
        c.expect(rows[2], "Warning: System audio could not be opened", "VoiceOver hears it as a warning")
        c.expect(rows[3], "true|true", "Sound Check: loud is the system's yellow, red only near clipping")
    }

    /// The paused bars and the badge on whole points, so 1x draws them in
    /// whole pixels: inked pixels are either full or empty.
    private func glyphPixels(_ c: Checks) {
        let bars = BrandMark.glyph(.paused).dotPath.boundingBoxOfPath
        c.expect([bars.minX, bars.maxX, bars.minY, bars.maxY].allSatisfy { abs($0 - $0.rounded()) < 0.001 }, true,
                 "paused glyph: the pause sign's edges are whole points (\(bars))")
        c.expect(abs(bars.height - 4) < 0.001 && abs(bars.width - 4) < 0.001, true, "and it is 4 pt square, not two specks")
        let ring = BrandMark.badgePath(.warning).boundingBoxOfPath
        c.expect([ring.minX, ring.maxX, ring.minY, ring.maxY].allSatisfy { abs($0 - $0.rounded()) < 0.001 }, true,
                 "the warning ring's edges are whole points (\(ring))")
        // At 1x, the pause bars' columns: every pixel inside is solid.
        let ctx = CGContext(data: nil, width: 18, height: 18, bitsPerComponent: 8, bytesPerRow: 18,
                            space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue)!
        ctx.addPath(BrandMark.glyph(.paused).dotPath)
        ctx.setFillColor(gray: 1, alpha: 1)
        ctx.fillPath()
        let pixels = ctx.data!.assumingMemoryBound(to: UInt8.self)
        // Rows 6…7 from the bottom (y up), columns 7 and 10: inside both bars, clear of the round ends.
        let inside = [(7, 6), (7, 7), (10, 6), (10, 7)].map { x, y in pixels[(17 - y) * 18 + x] }
        let gap = [(8, 6), (9, 6)].map { x, y in pixels[(17 - y) * 18 + x] }
        c.expect(inside.allSatisfy { $0 == 255 } && gap.allSatisfy { $0 == 0 }, true,
                 "at 1x the bars are solid pixels with a clear 2 px gap (\(inside), \(gap))")
    }

    /// The panel keeps the question's height through "Starting…" and the
    /// second ask, rather than jumping twice — settled, and halfway through
    /// the fade, while the outgoing phase is still drawn beside the incoming.
    private func consentHeight(_ c: Checks) {
        let (heights, fading): ([CGFloat], [CGFloat]) = MainActor.assumeIsolated {
            let model = ConsentModel()
            model.language = .deSie
            let host = NSHostingView(rootView: ConsentView(model: model))
            @MainActor func settle(_ seconds: TimeInterval = 0.3) -> CGFloat {
                let end = Date().addingTimeInterval(seconds)
                while Date() < end { RunLoop.main.run(until: Date().addingTimeInterval(0.01)) }
                host.layoutSubtreeIfNeeded()
                return host.fittingSize.height
            }
            var out = [settle()], fading: [CGFloat] = []
            for phase in [ConsentModel.Phase.starting, .recording] {
                model.phase = phase
                fading.append(settle(0.05))
                out.append(settle())
            }
            return (out, fading)
        }
        c.expect(heights[0] > 200 && heights.allSatisfy { abs($0 - heights[0]) < 1 }, true,
                 "consent: asking, starting and recording are one height (\(heights.map { Int($0) }))")
        c.expect(fading.allSatisfy { abs($0 - heights[0]) < 1 }, true,
                 "consent: and the same height mid-fade, the two phases on top of each other (\(fading.map { Int($0) }))")
    }

    /// The accent AppKit draws selection, checkboxes and focus rings in:
    /// Assets.car carries palette C's amber, and Info.plist names it.
    private func accentAsset(_ c: Checks) {
        let fm = FileManager.default
        let bundle = fm.temporaryDirectory.appendingPathComponent("meetfacts-r8-\(UUID().uuidString).bundle")
        let resources = bundle.appendingPathComponent("Contents/Resources", isDirectory: true)
        try? fm.createDirectory(at: resources, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: bundle) }
        let keys = AppIcon.bundle(into: resources, binary: Bundle.main.executablePath ?? CommandLine.arguments[0],
                                  minimumSystem: "26.0")
        let car = fm.fileExists(atPath: resources.appendingPathComponent("Assets.car").path)
        c.expect(keys["NSAccentColorName"] == "AccentColor", car,
                 "the bundle names its accent exactly when it carries Assets.car (\(car ? "here" : "not here"))")
        guard car else { return }
        // A catalog is looked up by its bundle's identifier.
        let info: [String: Any] = ["CFBundleIdentifier": "com.meetfacts.selftest.\(UUID().uuidString)"]
        try? PropertyListSerialization.data(fromPropertyList: info, format: .xml, options: 0)
            .write(to: bundle.appendingPathComponent("Contents/Info.plist"))
        let color = NSColor(named: "AccentColor", bundle: Bundle(url: bundle)) ?? .clear
        c.expect(color != .clear, true, "Assets.car has a colour named AccentColor")
        func hex(_ name: NSAppearance.Name) -> UInt32 {
            var out: UInt32 = 0
            NSAppearance(named: name)?.performAsCurrentDrawingAppearance {
                let rgb = color.usingColorSpace(.sRGB) ?? .black
                out = [rgb.redComponent, rgb.greenComponent, rgb.blueComponent]
                    .reduce(0) { $0 << 8 | UInt32(($1 * 255).rounded()) }
            }
            return out
        }
        let amber = Studio.Theme.amber
        c.expect([hex(.aqua), hex(.darkAqua)], [amber.fillLight!, amber.fillLight!],
                 "the accent is the amber fill #B85A00 in both appearances, under white at 4.67:1")
    }

    /// The ntfy settings 1.2.16 stopped using come out of the file once.
    private func retiredSettings(_ c: Checks) throws {
        let fm = FileManager.default
        let dir = fm.temporaryDirectory.appendingPathComponent("meetfacts-r8-config-\(UUID().uuidString)")
        try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: dir) }
        let file = dir.appendingPathComponent("config.json")
        let restore = Self.setEnv("MEETFACTS_CONFIG", file.path)
        defer { restore() }
        func stamp() -> String {
            let a = try? fm.attributesOfItem(atPath: file.path)
            return "\((a?[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0)|\(a?[.systemFileNumber] ?? 0)"
        }

        try JSONSerialization.data(withJSONObject: [
            "recordings_dir": "~/Elsewhere", "alerts_ntfy_url": "https://ntfy.example/topic",
            "alerts_ntfy_token": "tk_invented", "theme": "ocean",
        ]).write(to: file)
        Config.dropRetiredKeys()
        let object = (try? JSONSerialization.jsonObject(with: Data(contentsOf: file))) as? [String: Any] ?? [:]
        c.expect(object.keys.sorted(), ["recordings_dir", "theme"], "config: the ntfy address and token are gone, the rest kept")
        c.expect((try? fm.attributesOfItem(atPath: file.path))?[.posixPermissions] as? Int, 0o600, "config: still owner-only")
        let once = stamp()
        Config.dropRetiredKeys()
        c.expect(stamp(), once, "config: with nothing to remove, the file is not written again")

        let broken = Data("{\"recordings_dir\": \"~/Elsewhere\", \"alerts_ntfy_token\": \"tk_inv".utf8)
        try broken.write(to: file)
        let before = stamp()
        Config.dropRetiredKeys()
        c.expect(try Data(contentsOf: file) == broken && stamp() == before, true,
                 "config: a file that can't be read is left exactly as it is")
        c.expect(SetAside.kept(file, "broken").isEmpty, false, "and a copy is kept beside it, as before")
    }

    /// A config.json that is a link, as dotfiles keep it, stays a link:
    /// `remove`, which every upgrade launch runs, and `set` write the file
    /// it names, owner-only.
    private func linkedSettings(_ c: Checks) throws {
        let fm = FileManager.default
        let dir = fm.temporaryDirectory.appendingPathComponent("meetfacts-r8-link-\(UUID().uuidString)")
        try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: dir) }
        let target = dir.appendingPathComponent("dotfiles-config.json")
        let link = dir.appendingPathComponent("config.json")
        try JSONSerialization.data(withJSONObject: ["theme": "ocean", "alerts_ntfy_token": "tk_invented"]).write(to: target)
        try fm.createSymbolicLink(at: link, withDestinationURL: target)
        let restore = Self.setEnv("MEETFACTS_CONFIG", link.path)
        defer { restore() }

        Config.dropRetiredKeys()
        try Config.set("auto_stop", to: false)
        c.expect(try? fm.destinationOfSymbolicLink(atPath: link.path), target.path,
                 "config: a linked config.json is still the link after remove and set")
        let object = (try? JSONSerialization.jsonObject(with: Data(contentsOf: target))) as? [String: Any] ?? [:]
        c.expect(object.keys.sorted(), ["auto_stop", "theme"], "config: and the file it names has both changes")
        c.expect((try? fm.attributesOfItem(atPath: target.path))?[.posixPermissions] as? Int, 0o600,
                 "config: that file owner-only")
    }

    /// A pauses.json with lengths no recording has: the rebuilt length is
    /// clamped, not a trap.
    private func corruptPauses(_ c: Checks) throws {
        typealias P = Transcript.Pause
        c.expect(TranscriptionCoordinator.pausedSeconds([P(at_ms: 0, wall_seconds: 30), P(at_ms: 0, wall_seconds: 60)]), 90,
                 "pauses: an ordinary total")
        c.expect(TranscriptionCoordinator.pausedSeconds([P(at_ms: 0, wall_seconds: .max), P(at_ms: 0, wall_seconds: .max)]),
                 .max, "pauses: two at Int.max saturate instead of overflowing")
        c.expect(TranscriptionCoordinator.pausedSeconds([P(at_ms: 0, wall_seconds: -40), P(at_ms: 0, wall_seconds: 10)]), 10,
                 "pauses: a negative length counts as none")

        let fm = FileManager.default
        let dir = fm.temporaryDirectory.appendingPathComponent("meetfacts-r8-pauses-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: dir) }
        try Data(repeating: 7, count: 4096).write(to: dir.appendingPathComponent("mic.caf"))
        try Data("[{\"at_ms\":0,\"wall_seconds\":9223372036854775807},{\"at_ms\":5,\"wall_seconds\":9223372036854775807}]".utf8)
            .write(to: dir.appendingPathComponent(RecordingSession.pausesFile))
        TranscriptionCoordinator.recoverMeta(in: dir)
        let meta = (try? Data(contentsOf: dir.appendingPathComponent("meta.json")))
            .flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }
        c.expect(meta?["duration_seconds"] as? Int, 0, "pauses: a corrupt pauses.json rebuilds meta.json, its length 0")
    }
}
