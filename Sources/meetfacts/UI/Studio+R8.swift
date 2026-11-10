import SwiftUI

// UX round 8 contract. The shell half fills these in; the window half calls them.
extension Studio {
    /// Three corner radii, each nested inside the next with the padding
    /// between them (concentric, as macOS 26 draws its own): an inline mark
    /// or field, a card in a page, and a surface floating over the page.
    enum Radius {
        /// Chips, fields, a highlighted line, an inline editor.
        static let inline: CGFloat = 6
        /// Settings cards, the model list, a sheet's list box.
        static let card: CGFloat = 10
        /// The player, a banner or a hero floating over the page
        /// (`floatingSurface`). A capsule passes its height.
        static let floating: CGFloat = 12
    }

    /// The dot that says "recording", wherever it is drawn: the system red
    /// the menu-bar glyph turns, with its own dark and Increase Contrast
    /// values. `recordingInk` is for text only.
    static let recordingDot = Color(nsColor: .systemRed)
}

extension View {
    /// The label of a `.borderedProminent` button tinted with `Studio.accentInk`:
    /// `Studio.onAccentInk` while it is enabled in an active window, the
    /// system's own label otherwise — disabled, or in a window in the
    /// background, macOS draws the button grey, and a forced white or dark
    /// label vanishes on it.
    func onAccentLabel() -> some View { modifier(OnAccentLabel()) }

    /// A raised card that floats on the page, and the one shadow recipe:
    /// light mode a soft drop shadow; dark mode a hairline of light along
    /// the top edge instead, since a shadow on graphite barely shows; with
    /// Increase Contrast a control-border edge all round, since raised on
    /// the surface is only 1.07:1.
    func floatingSurface(cornerRadius: CGFloat = Studio.Radius.floating) -> some View {
        modifier(FloatingSurface(cornerRadius: cornerRadius))
    }
}

private struct OnAccentLabel: ViewModifier {
    @Environment(\.isEnabled) private var enabled
    @Environment(\.appearsActive) private var active

    func body(content: Content) -> some View {
        if enabled && active { content.foregroundStyle(Studio.onAccentInk) } else { content }
    }
}

private struct FloatingSurface: ViewModifier {
    let cornerRadius: CGFloat
    @Environment(\.colorScheme) private var scheme
    @Environment(\.colorSchemeContrast) private var contrast

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        content
            .background(Studio.raised, in: shape)
            .overlay {
                if contrast == .increased {
                    shape.strokeBorder(Studio.controlBorder, lineWidth: 1)
                } else if scheme == .dark {
                    shape.strokeBorder(
                        LinearGradient(colors: [.white.opacity(0.14), .clear], startPoint: .top, endPoint: .center),
                        lineWidth: 1)
                }
            }
            .shadow(color: .black.opacity(scheme == .dark ? 0 : 0.08), radius: 12, y: 3)
    }
}
