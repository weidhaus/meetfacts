import SwiftUI

// UX round 8 contract. The shell half fills these in; the window half calls them.
extension Studio {
    enum Radius {
        static let inline: CGFloat = 6
        static let card: CGFloat = 10
        static let floating: CGFloat = 12
    }

    static let recordingDot = Color(nsColor: .systemRed)
}

extension View {
    /// The label of a `.borderedProminent` button tinted with `Studio.accentInk`.
    func onAccentLabel() -> some View { self }

    /// A raised card that floats on the page.
    func floatingSurface(cornerRadius: CGFloat = Studio.Radius.floating) -> some View {
        background(Studio.raised, in: RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
    }
}
