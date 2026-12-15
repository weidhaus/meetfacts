import AppKit
import SwiftUI

/// The drop overlay's card, drawn offscreen in every mode and both
/// appearances: it has to lay out at its width and draw at all. With
/// MEETFACTS_PREVIEW_DIR set, the stills are also written there as PNGs, and
/// one loop of the animation as numbered frames, for a person to look at.
enum VoiceNoteOverlayChecks {
    static func render(_ c: Checks) throws {
        print("\nVoice-note drop overlay")
        let previews = ProcessInfo.processInfo.environment["MEETFACTS_PREVIEW_DIR"].map {
            URL(fileURLWithPath: ($0 as NSString).expandingTildeInPath, isDirectory: true)
        }
        if let previews {
            try FileManager.default.createDirectory(at: previews, withIntermediateDirectories: true)
        }

        let rendered: [(name: String, width: Int?, png: Data?)] = MainActor.assumeIsolated {
            let one = VoiceNoteDropSummary(audio: ["WhatsApp Audio 2026-10-26 at 13.16.42.opus"], seconds: 192)
            let several = VoiceNoteDropSummary(
                audio: ["Interview Lisa.m4a", "Screen Recording 2026-12-15 at 10.02.11.mov"], skipped: 1, seconds: 431)
            let refused = VoiceNoteDropSummary(skipped: 1)
            let added = VoiceNoteDropSummary.added(1)
            let cards: [(String, VoiceNoteDropOverlayModel.Mode, String, [String])] = [
                ("incoming-one", .incoming, one.title, one.details),
                ("incoming-several", .incoming, several.title, several.details),
                ("refused", .refused, refused.title, refused.details),
                ("added", .added, added.title, added.details),
            ]
            var out: [(name: String, width: Int?, png: Data?)] = []
            for (look, appearance) in [("dark", NSAppearance.Name.darkAqua), ("light", .aqua)] {
                for (name, mode, title, details) in cards {
                    let card = VoiceNoteDropCard(mode: mode, title: title, details: details, phase: 0.55)
                    let image = still(card, appearance)
                    out.append(("\(name)-\(look)", image.map { Int($0.size.width.rounded()) }, image.flatMap(png)))
                }
            }
            if previews != nil {
                let frames = Int(VoiceNoteDropTile.period * 25)
                for i in 0..<frames {
                    let card = VoiceNoteDropCard(
                        mode: .incoming, title: one.title, details: one.details,
                        phase: Double(i) / Double(frames))
                    let image = still(card, .darkAqua)
                    out.append((String(format: "frame-%03d", i), nil, image.flatMap(png)))
                }
            }
            return out
        }

        for card in rendered where !card.name.hasPrefix("frame-") {
            c.expect(card.width, 360, "\(card.name): draws, 360 points wide")
        }
        guard let previews else { return }
        for card in rendered {
            try card.png?.write(to: previews.appendingPathComponent("\(card.name).png"))
        }
        print("  (written to \(previews.path))")
    }

    @MainActor
    private static func still(_ card: VoiceNoteDropCard, _ appearance: NSAppearance.Name) -> NSImage? {
        var image: NSImage?
        NSAppearance(named: appearance)?.performAsCurrentDrawingAppearance {
            let renderer = ImageRenderer(
                content: card.environment(\.colorScheme, appearance == .darkAqua ? .dark : .light))
            renderer.scale = 2
            image = renderer.nsImage
        }
        return image
    }

    private static func png(_ image: NSImage) -> Data? {
        guard let tiff = image.tiffRepresentation, let bitmap = NSBitmapImageRep(data: tiff) else {
            return nil
        }
        return bitmap.representation(using: .png, properties: [:])
    }
}
