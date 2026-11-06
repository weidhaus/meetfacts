import AppKit
import SwiftUI

/// Colours for the people in a transcript.
///
/// Six muted pairs drawn from the Studio material (amber, sage, slate, mauve,
/// sea, clay), handed out in the order people first speak in a session — so
/// the first four voices of any meeting are always four different colours,
/// which a hash of the label could not promise (three of four came out brown).
/// Renaming a voice leaves its place in the conversation, and so its colour,
/// alone. Past six the pairs repeat; the initials and the name still differ.
///
/// Every value is opaque and fixed, so the contrast of each pair can be
/// checked once, in the selftest, rather than hoped for: the ink on the
/// reading surface, and the ink on its own tint, both at least 4.5:1 in both
/// appearances.
enum SpeakerPalette {
    struct Pair: Equatable {
        let name: String
        /// Name and initials, on the light reading surface and on `tintLight`.
        let inkLight: UInt32
        let inkDark: UInt32
        /// The avatar disc behind the initials.
        let tintLight: UInt32
        let tintDark: UInt32
    }

    static let pairs: [Pair] = [
        Pair(name: "amber", inkLight: 0x805019, inkDark: 0xE6BA85, tintLight: 0xF3E2CC, tintDark: 0x4A3826),
        Pair(name: "sage", inkLight: 0x355B47, inkDark: 0xB9D8C5, tintLight: 0xDCEBE1, tintDark: 0x2E4538),
        Pair(name: "slate", inkLight: 0x3B5577, inkDark: 0xB3C7E6, tintLight: 0xDEE5EE, tintDark: 0x2F3C52),
        Pair(name: "mauve", inkLight: 0x6B4566, inkDark: 0xDDB8D6, tintLight: 0xEEDFEB, tintDark: 0x47334A),
        Pair(name: "sea", inkLight: 0x2E5E63, inkDark: 0xA6D4D6, tintLight: 0xD9EBEC, tintDark: 0x24413F),
        Pair(name: "clay", inkLight: 0x8A4A3A, inkDark: 0xE8B4A6, tintLight: 0xF3DFD9, tintDark: 0x4A3029),
    ]

    /// For a name with no session around it — an action item's owner, a
    /// voice in the registry. A per-session colour there would promise an
    /// identity across meetings that nothing backs up.
    static let neutral = Pair(
        name: "neutral", inkLight: 0x53636B, inkDark: 0xB5BEC2, tintLight: 0xE3E8EA, tintDark: 0x2F383C)

    /// Each speaker's slot, by order of first appearance. `speakers` is
    /// already in reading order (`SessionStore.speakerOrder`).
    static func slots(for speakers: [String]) -> [String: Int] {
        var out: [String: Int] = [:]
        for speaker in speakers where out[speaker] == nil {
            out[speaker] = out.count % pairs.count
        }
        return out
    }

    /// An action item's owner, in the colour that person has in the same
    /// session's transcript: one mapping per session, so "Ada" on the
    /// summary page is the Ada of the transcript. Matched loosely because a
    /// model writes "Me" or "ada"; a name that never spoke stays neutral.
    static func slot(forOwner owner: String, in slots: [String: Int]) -> Int? {
        if let exact = slots[owner] { return exact }
        let wanted = owner.trimmingCharacters(in: .whitespaces).lowercased()
        return slots.first { $0.key.lowercased() == wanted }?.value
    }

    static func pair(_ slot: Int?) -> Pair {
        slot.map { pairs[$0 % pairs.count] } ?? neutral
    }

    static func ink(_ slot: Int?) -> Color {
        let p = pair(slot)
        return .dynamic(light: p.inkLight, dark: p.inkDark)
    }

    static func tint(_ slot: Int?) -> Color {
        let p = pair(slot)
        return .dynamic(light: p.tintLight, dark: p.tintDark)
    }
}

/// A speaker, as a coloured disc with their initials.
///
/// The initials carry the identification; the colour only makes the same
/// person easy to follow down a page. Colour is never the only cue — the name
/// is always beside it, and the initials are legible without it.
struct SpeakerAvatar: View {
    let name: String
    /// From `SpeakerPalette.slots`; nil outside a transcript.
    var slot: Int?
    var size: CGFloat = 24

    /// First letters of the first two words, so "Jane Smith" reads JS and
    /// "them 2" reads T2 — the label diarization produced is still the label
    /// you are matching against on screen.
    nonisolated static func initials(of name: String) -> String {
        let words = name.split(separator: " ").prefix(2)
        let letters = words.compactMap { $0.first }.map(String.init).joined()
        return letters.isEmpty ? "?" : letters.uppercased()
    }

    var body: some View {
        Text(Self.initials(of: name))
            .font(.system(size: size * 0.40, weight: .semibold))
            .foregroundStyle(SpeakerPalette.ink(slot))
            .frame(width: size, height: size)
            .background(SpeakerPalette.tint(slot), in: Circle())
            // Always drawn beside the name, so VoiceOver reading the
            // initials too said every name twice.
            .accessibilityHidden(true)
    }
}

/// Room around the reading surface, from the window's width (art
/// direction §4): 16 pt at the minimum window, 24 by default, and on a
/// wide window more room and the 28 pt title.
struct ReadingLayout: Equatable {
    var padding: CGFloat
    var titleSize: CGFloat

    static let regular = ReadingLayout(padding: Studio.Space.xl, titleSize: 24)

    static func forWindow(width: CGFloat) -> ReadingLayout {
        if width >= 1280 { return ReadingLayout(padding: Studio.Space.xxl, titleSize: 28) }
        if width < 880 { return ReadingLayout(padding: Studio.Space.l, titleSize: 24) }
        return .regular
    }
}

extension EnvironmentValues {
    @Entry var readingLayout = ReadingLayout.regular
    @Entry var readingSize = ReadingSize.standard
}

/// The size transcripts and summaries are read at: 14, 15, 17 or 19 pt
/// (art direction §3, spec §9), from View › Bigger, Smaller and Actual
/// Size. Only the reading text; controls and the sidebar stay as they are.
enum ReadingSize {
    static let sizes: [CGFloat] = [14, 15, 17, 19]
    static let standard: CGFloat = 15
    static let defaultsKey = "meetfacts.readingSize"

    /// 23 pt lines for 15 pt text (art direction §3), and the same
    /// proportion at the other sizes.
    static func lineHeight(_ size: CGFloat) -> CGFloat { (size * 23 / 15).rounded() }

    /// The line height SwiftUI gives the system font at each size with no
    /// spacing added, measured: 15 pt is 19, not the font's 17.7 or
    /// AppKit's 18, so neither can be used to work it out.
    /// ponytail: measured on macOS 26; the selftest measures the result at
    /// every size and fails if a release changes it.
    static let naturalLine: [CGFloat: CGFloat] = [14: 17, 15: 19, 17: 20, 19: 23]

    /// What `.lineSpacing` adds to reach `lineHeight`. SwiftUI puts it on
    /// top of the natural line height, which is why `23 - 15` measured
    /// 27 pt lines.
    static func lineSpacing(_ size: CGFloat) -> CGFloat {
        lineHeight(size) - (naturalLine[size] ?? (size * 1.25).rounded())
    }

    /// One step up or down the list, stopping at either end.
    static func step(_ size: CGFloat, by delta: Int) -> CGFloat {
        let index = sizes.firstIndex(of: size) ?? 1
        return sizes[min(max(index + delta, 0), sizes.count - 1)]
    }

    static func stored(_ defaults: UserDefaults = .standard) -> CGFloat {
        let saved = CGFloat(defaults.double(forKey: defaultsKey))
        return sizes.contains(saved) ? saved : standard
    }

    static func store(_ size: CGFloat, _ defaults: UserDefaults = .standard) {
        defaults.set(Double(size), forKey: defaultsKey)
    }
}

extension View {
    /// Transcript and summary prose: the reading size, on its line height.
    func readingText(_ size: CGFloat) -> some View {
        font(.system(size: size)).lineSpacing(ReadingSize.lineSpacing(size))
    }
}

/// A horizontal rule: decorative at ordinary contrast, the control-border
/// ink with Increase Contrast on, where faint lines are the first to go.
struct Rule: View {
    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        Rectangle()
            .fill(contrast == .increased ? Studio.controlBorder : Studio.lineSubtle)
            .frame(height: 1)
            .accessibilityHidden(true)
    }
}

/// The marked occurrences of a search term in a transcript.
///
/// Opaque and set per appearance, so the text over it can be checked: dark
/// ink on pale yellow in light mode, light ink on deep ochre in dark mode.
/// Yellow at 45% over graphite left the light text at about 4.3:1.
enum SearchHighlight {
    static let light: UInt32 = 0xFFE08A
    static let dark: UInt32 = 0x6B5312
    static let fill = Color.dynamic(light: light, dark: dark)
}

/// The window's motion, in one place so Reduce Motion is honoured everywhere.
///
/// Content changes are a short crossfade, which Reduce Motion keeps: an
/// opacity change is not movement. Anything that moves — the spring on
/// selection and the player, a scroll to a search match — is dropped when
/// Reduce Motion is on, and the state simply changes.
enum Motion {
    /// Session and pane switches (art direction §6: 100–140 ms; 120 for panes).
    static let crossfade = Animation.easeOut(duration: 0.12)

    /// Selection and the player: settles without overshoot.
    static func spring(_ reduceMotion: Bool) -> Animation? {
        reduceMotion ? nil : .spring(duration: 0.3, bounce: 0)
    }

    /// Scrolling to a search match.
    static func scroll(_ reduceMotion: Bool) -> Animation? {
        reduceMotion ? nil : .spring(duration: 0.35, bounce: 0)
    }
}

/// WCAG 2 contrast between two opaque sRGB colours, as `0xRRGGBB`.
enum Contrast {
    static func ratio(_ a: UInt32, _ b: UInt32) -> Double {
        let (la, lb) = (luminance(a), luminance(b))
        return (max(la, lb) + 0.05) / (min(la, lb) + 0.05)
    }

    static func luminance(_ hex: UInt32) -> Double {
        func channel(_ shift: UInt32) -> Double {
            let c = Double((hex >> shift) & 0xFF) / 255
            return c <= 0.040_45 ? c / 12.92 : pow((c + 0.055) / 1.055, 2.4)
        }
        return 0.2126 * channel(16) + 0.7152 * channel(8) + 0.0722 * channel(0)
    }
}

extension Color {
    /// One colour that resolves per appearance. Studio keeps its own helper
    /// private; this is the same thing for the tokens defined here.
    static func dynamic(light: UInt32, dark: UInt32) -> Color {
        Color(
            nsColor: NSColor(name: nil) { appearance in
                appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
                    ? NSColor(hex: dark) : NSColor(hex: light)
            })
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
