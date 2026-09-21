import AppKit
import SwiftUI

/// The shared material language: graphite, satin silver, and a small amount of
/// warm colour.
///
/// Values are duplicated verbatim in parrot rather than shared through a
/// package. Two small applications passing a handful of colours between them
/// do not justify a dependency; the art direction says to document identical
/// names and values first and share code only if a maintenance problem
/// actually appears.
enum Studio {
    // MARK: Surfaces

    static let canvas = dynamic(light: 0xF3F5F5, dark: 0x101315)
    static let sidebar = dynamic(light: 0xE9EDEF, dark: 0x151A1D)
    static let surface = dynamic(light: 0xF7F8F7, dark: 0x1D2326)
    static let raised = dynamic(light: 0xFFFFFF, dark: 0x293237)

    // MARK: Text

    static let textPrimary = dynamic(light: 0x1C2427, dark: 0xF4F6F5)
    static let textSecondary = dynamic(light: 0x53636B, dark: 0xB5BEC2)

    // MARK: Lines

    /// Decorative. Does not need to outline every block.
    static let lineSubtle = dynamic(light: 0xCFD7DA, dark: 0x3C484E)
    /// Essential boundaries and focus indicators, which need real contrast.
    static let controlBorder = dynamic(light: 0x687A84, dark: 0x80929B)

    // MARK: Accents

    /// quill's warm amber, as *ink* — legible as text on each appearance.
    static let accentInk = dynamic(light: 0x805019, dark: 0xE6BA85)
    /// The fill is one colour in both appearances, so text over it is always
    /// the same dark ink.
    static let accentFill = Color(hex: 0xE6BA85)
    static let onAccentFill = Color(hex: 0x171A1B)

    /// Recording and errors stay independent of the brand accent: a state that
    /// changes colour with a preference is not a state.
    static let recordingInk = dynamic(light: 0x9A2D25, dark: 0xFFB3AA)
    static let errorInk = dynamic(light: 0x9A2D25, dark: 0xFFB3AA)

    // MARK: Spacing

    /// 4-point base. Native control metrics win where the platform defines
    /// them; these are for the space between things.
    enum Space {
        static let xs: CGFloat = 4
        static let s: CGFloat = 8
        static let m: CGFloat = 12
        static let l: CGFloat = 16
        static let xl: CGFloat = 24
        static let xxl: CGFloat = 32
    }

    /// The transcript is a reading surface, so its measure is capped rather
    /// than filling whatever width the window happens to have.
    static let readingMeasure: CGFloat = 680

    // MARK: -

    /// One colour that resolves per appearance, so a view never has to ask
    /// which mode it is in.
    private static func dynamic(light: UInt32, dark: UInt32) -> Color {
        Color(
            nsColor: NSColor(name: nil) { appearance in
                appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
                    ? NSColor(hex: dark) : NSColor(hex: light)
            })
    }
}

extension Color {
    init(hex: UInt32) {
        self.init(nsColor: NSColor(hex: hex))
    }
}

extension NSColor {
    /// 0xRRGGBB. sRGB rather than the generic calibrated space, so a token
    /// renders as the value written in the art direction.
    convenience init(hex: UInt32) {
        self.init(
            srgbRed: CGFloat((hex >> 16) & 0xFF) / 255,
            green: CGFloat((hex >> 8) & 0xFF) / 255,
            blue: CGFloat(hex & 0xFF) / 255,
            alpha: 1)
    }
}
