import AppKit
import SwiftUI

/// The shared material language: graphite, satin silver, and a small amount of
/// warm colour.
///
/// Values are duplicated verbatim in holdfn rather than shared through a
/// package. Two small applications passing a handful of colours between them
/// do not justify a dependency; the art direction says to document identical
/// names and values first and share code only if a maintenance problem
/// actually appears.
enum Studio {
    /// The values behind the colours below, so their contrast can be
    /// checked as numbers (selftest) rather than hoped for.
    enum Tokens {
        static let canvas = Token(light: 0xF3F5F5, dark: 0x101315)
        // Light: one step darker than before, so white cards no longer glare
        // (the same as HoldFn). Increase Contrast keeps the lighter page,
        // where the control ink and the search mark need it.
        static let sidebar = Token(light: 0xE6EAEC, dark: 0x151A1D, lightHC: 0xE9EDEF)
        static let surface = Token(light: 0xF1F3F4, dark: 0x1D2326, lightHC: 0xF7F8F7)
        static let raised = Token(light: 0xFBFCFC, dark: 0x293237)
        static let textPrimary = Token(light: 0x1C2427, dark: 0xF4F6F5)
        static let textSecondary = Token(light: 0x53636B, dark: 0xB5BEC2, lightHC: 0x3A464C, darkHC: 0xD5DCDF)
        static let lineSubtle = Token(light: 0xCFD7DA, dark: 0x3C484E, lightHC: 0x56666F, darkHC: 0x95A6AE)
        static let controlBorder = Token(light: 0x687A84, dark: 0x80929B, lightHC: 0x56666F, darkHC: 0x95A6AE)

        /// The two sides of a call (palette C, "Sister pair"): your
        /// microphone amber, everyone else blue. The fills are for bars and
        /// tints; the inks, from the same hues, for text over them. With
        /// Increase Contrast each ink is at least 7:1 on its 14 % tint over
        /// the raised strip, and each fill at least 3:1 against it.
        static let trackYou = Token(light: 0xE08A00, dark: 0xFFB547, lightHC: 0xB86A00, darkHC: 0xFFC266)
        static let trackThem = Token(light: 0x2F5BFF, dark: 0x7FA2FF, lightHC: 0x2448D6, darkHC: 0x99B5FF)
        static let trackYouInk = Token(light: 0x8A4B00, dark: 0xFFC977, lightHC: 0x6B3A00, darkHC: 0xFFE2B3)
        static let trackThemInk = Token(light: 0x1F3FB8, dark: 0xADC2FF, lightHC: 0x16308C, darkHC: 0xD3DEFF)
    }

    // MARK: Surfaces

    static let canvas = Tokens.canvas.color
    static let sidebar = Tokens.sidebar.color
    static let surface = Tokens.surface.color
    static let raised = Tokens.raised.color

    // MARK: Text

    static let textPrimary = Tokens.textPrimary.color
    /// With Increase Contrast, at least 7:1 on every surface above.
    static let textSecondary = Tokens.textSecondary.color

    // MARK: Lines

    /// Decorative. Does not need to outline every block — except with
    /// Increase Contrast, where faint lines are the first to go, and it is
    /// the control-border ink.
    static let lineSubtle = Tokens.lineSubtle.color
    /// Essential boundaries and focus indicators, which need real contrast:
    /// with Increase Contrast, at least 5:1 on every surface.
    static let controlBorder = Tokens.controlBorder.color

    // MARK: Accents

    /// The accent, from whichever theme is current.
    ///
    /// Only the accent changes between themes. The surfaces above are the
    /// material language — graphite and satin silver — and swapping those
    /// would make four different apps rather than one app in four moods.
    static var accentInk: Color { dynamic(light: current.inkLight, dark: current.inkDark) }
    /// The fill is one colour in both appearances, under dark ink, unless the
    /// theme gives light mode a deeper fill of its own (Amber, under white).
    static var accentFill: Color { dynamic(light: current.fillLight ?? current.fill, dark: current.fill) }
    static var onAccentFill: Color { dynamic(light: current.onFillLight, dark: current.onFillDark) }
    /// The label of a prominent button, which macOS fills with the ink
    /// (`onAccentLabel`): white on the deep light-mode ink, the theme's dark
    /// ink on the pale dark-mode one. The system's white on #FFB547 was 1.76:1.
    static var onAccentInk: Color { onAccentInk(current).color }
    static func onAccentInk(_ theme: Theme) -> Token { Token(light: 0xFFFFFF, dark: theme.onFillDark) }

    /// Read at every colour lookup rather than captured once, so changing it
    /// in Settings repaints without relaunching.
    nonisolated(unsafe) static var current: Theme = Theme.named(Config.theme())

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

    /// A named accent.
    ///
    /// Three values, not a colour picker. A picker produces a window nobody
    /// else can read a screenshot of, and it was removed from here once
    /// already for that reason — the light value has to stay dark enough to
    /// read as text on paper, and the dark value light enough on graphite,
    /// which is a constraint a colour wheel does not know about.
    struct Theme: Equatable, Identifiable, Sendable {
        let id: String
        let label: String
        /// Ink on a light background — dark enough to read as body text.
        let inkLight: UInt32
        /// Ink on a dark background — light enough to read on graphite.
        let inkDark: UInt32
        /// A fill, under `onFillDark`; in light mode too unless `fillLight` is set.
        let fill: UInt32
        var fillLight: UInt32?
        var onFillLight: UInt32 = 0x171A1B
        var onFillDark: UInt32 = 0x171A1B

        /// The brand: palette C's amber, #B85A00 under white in light mode and
        /// #FFB547 under #14100A in dark. As text on the light surfaces it is
        /// the palette's deeper #8A4B00, since #B85A00 reads at only 4.0–4.4:1
        /// on the canvas, sidebar and surface.
        static let amber = Theme(
            id: "amber", label: "Amber", inkLight: 0x8A4B00, inkDark: 0xFFB547, fill: 0xFFB547,
            fillLight: 0xB85A00, onFillLight: 0xFFFFFF, onFillDark: 0x14100A)
        static let graphite = Theme(
            id: "graphite", label: "Graphite", inkLight: 0x3A464C, inkDark: 0xC3CED3,
            fill: 0xC3CED3)
        static let ocean = Theme(
            id: "ocean", label: "Ocean", inkLight: 0x1F4A80, inkDark: 0xB5D1FF, fill: 0xB5D1FF)
        static let moss = Theme(
            id: "moss", label: "Moss", inkLight: 0x2F5A3F, inkDark: 0xAFD6BC, fill: 0xAFD6BC)
        static let plum = Theme(
            id: "plum", label: "Plum", inkLight: 0x5E3A66, inkDark: 0xD9BCE0, fill: 0xD9BCE0)

        static let all = [amber, graphite, ocean, moss, plum]

        static func named(_ id: String?) -> Theme {
            guard let id, let found = all.first(where: { $0.id == id }) else { return amber }
            return found
        }
    }

    /// One colour that resolves per appearance, so a view never has to ask
    /// which mode it is in.
    private static func dynamic(light: UInt32, dark: UInt32) -> Color {
        Token(light: light, dark: dark).color
    }

    /// One colour's values: light, dark, and Increase Contrast's own where
    /// it has them. Opaque `0xRRGGBB`.
    struct Token: Sendable {
        let light: UInt32
        let dark: UInt32
        var lightHC: UInt32?
        var darkHC: UInt32?

        static let appearances: [NSAppearance.Name] = [
            .aqua, .darkAqua, .accessibilityHighContrastAqua, .accessibilityHighContrastDarkAqua,
        ]

        /// The value for the appearance AppKit matched among `appearances`.
        /// With Increase Contrast on, the effective appearance matches a
        /// high-contrast one; `NSAppearance(named:)` cannot make one, so
        /// this takes the name rather than the appearance.
        func value(for match: NSAppearance.Name?) -> UInt32 {
            switch match {
            case .accessibilityHighContrastAqua?: return lightHC ?? light
            case .accessibilityHighContrastDarkAqua?: return darkHC ?? dark
            case .darkAqua?: return dark
            default: return light
            }
        }

        var nsColor: NSColor {
            NSColor(name: nil) { NSColor(hex: value(for: $0.bestMatch(from: Token.appearances))) }
        }

        var color: Color { Color(nsColor: nsColor) }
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
