import SwiftUI

/// The window's highlight colour.
///
/// macOS has a system accent and most apps should simply follow it, which is
/// why "Match System" is the default and stays first. The named choices are
/// for the case the system colour is not to your taste in this particular
/// window — a preference worth honouring, not worth inventing a palette for,
/// so these are system colours rather than brand ones.
enum Accent: String, CaseIterable, Identifiable {
    case system, blue, purple, graphite

    var id: String { rawValue }

    var label: String {
        switch self {
        case .system: return "Match System"
        case .blue: return "Blue"
        case .purple: return "Purple"
        case .graphite: return "Graphite"
        }
    }

    /// nil means "do not tint" — SwiftUI then uses the system accent, which is
    /// what following the system actually means.
    var color: Color? {
        switch self {
        case .system: return nil
        case .blue: return .blue
        case .purple: return .purple
        case .graphite: return Color(nsColor: .systemGray)
        }
    }

    /// What to show in the picker, where "no colour" still needs a swatch.
    var swatch: Color {
        color ?? .accentColor
    }

    static func named(_ raw: String?) -> Accent {
        guard let raw, let found = Accent(rawValue: raw) else { return .system }
        return found
    }
}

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

    /// `nil` index means "me", which takes the window's own accent.
    static func color(for index: Int?) -> Color {
        guard let index else { return .accentColor }
        return colors[index % colors.count]
    }
}
