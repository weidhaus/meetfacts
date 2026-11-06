import SwiftUI

/// Colours for the people in a transcript.
///
/// Chosen for separation at a glance and for surviving both themes — system
/// colours rather than invented ones, so they shift with appearance the way
/// everything else in the window does. Six, because a meeting with more than
/// six distinct voices is not one anybody skims by colour anyway.
enum SpeakerPalette {
    private static let colors: [Color] = [
        .orange, .purple, .teal, .pink, .indigo, .brown,
    ]

    /// `nil` index means "me", which takes the brand accent — you are not one
    /// of the others, and you are the one label guaranteed to be present.
    static func color(for index: Int?) -> Color {
        guard let index else { return Studio.accentInk }
        return colors[index % colors.count]
    }
}

/// A speaker, as a coloured disc with their initials.
///
/// The initials carry the identification; the colour only makes the same
/// person easy to follow down a page. Colour is never the only cue — the name
/// is always beside it, and the initials are legible without it.
struct SpeakerAvatar: View {
    let name: String
    var size: CGFloat = 24

    private var color: Color {
        SpeakerPalette.color(for: SessionStore.colorIndex(for: name))
    }

    /// First letters of the first two words, so "Jane Smith" reads JS and
    /// "them 2" reads T2 — the label diarization produced is still the label
    /// you are matching against on screen.
    nonisolated static func initials(of name: String) -> String {
        let words = name.split(separator: " ").prefix(2)
        let letters = words.compactMap { $0.first }.map(String.init).joined()
        return letters.isEmpty ? "?" : letters.uppercased()
    }

    /// Ink on a tint of the same colour, not white on a fill. The palette has
    /// to survive both appearances, and a fixed white label is unreadable on
    /// the lighter half of it in either one.
    var body: some View {
        Text(Self.initials(of: name))
            .font(.system(size: size * 0.40, weight: .semibold))
            .foregroundStyle(color)
            .frame(width: size, height: size)
            .background(color.opacity(0.18), in: Circle())
            .accessibilityLabel(name)
    }
}

/// Light, dark, or whatever the system is doing.
///
/// The one window preference left. The highlight-colour picker that used to
/// sit beside it is gone: the window has a brand accent now, and offering to
/// override it was a setting nobody asked for.
enum AppearanceMode: String, CaseIterable, Identifiable {
    case system, light, dark

    var id: String { rawValue }

    var label: String {
        switch self {
        case .system: return "Match System"
        case .light: return "Light"
        case .dark: return "Dark"
        }
    }

    var symbol: String {
        switch self {
        case .system: return "circle.lefthalf.filled"
        case .light: return "sun.max"
        case .dark: return "moon"
        }
    }

    /// nil means "do not override", which is what following the system means.
    var colorScheme: ColorScheme? {
        switch self {
        case .system: return nil
        case .light: return .light
        case .dark: return .dark
        }
    }

    static func named(_ raw: String?) -> AppearanceMode {
        guard let raw, let found = AppearanceMode(rawValue: raw) else { return .system }
        return found
    }
}
