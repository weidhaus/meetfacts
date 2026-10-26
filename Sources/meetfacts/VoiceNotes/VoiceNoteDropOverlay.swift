import AppKit
import SwiftUI

/// What the drop overlay is showing.
@MainActor
@Observable
final class VoiceNoteDropOverlayModel {
    enum Mode: Equatable, Sendable {
        /// Audio is over the icon: says what letting go will do.
        case incoming
        /// Something is over the icon that will not be taken.
        case refused
        /// Let go: the notes are queued.
        case added
    }

    var mode = Mode.incoming
    var title = ""
    var details: [String] = []
    var visible = false
}

/// The card under the menu-bar icon while audio is dragged over it.
///
/// A borderless, nonactivating panel: it never takes focus from the app the
/// files come from. It is a drop target too (`VoiceNoteDropTarget` is its
/// window delegate), so the 22-point icon is not the only place to let go.
/// Shown and hidden only by drag events; with no drag there is no panel and
/// nothing drawing.
@MainActor
final class VoiceNoteDropOverlay {
    let model = VoiceNoteDropOverlayModel()
    private(set) lazy var panel: NSPanel = makePanel()
    /// Bumped by every show and hide, so a hide scheduled before a later show
    /// does nothing when it comes due.
    private var generation = 0

    func show(_ summary: VoiceNoteDropSummary, below anchor: NSWindow?) {
        generation += 1
        model.mode = summary.count > 0 ? .incoming : .refused
        model.title = summary.title
        model.details = summary.details
        let appearing = !panel.isVisible || !model.visible
        place(below: anchor)
        if appearing {
            panel.orderFrontRegardless()
            NSAccessibility.post(
                element: panel, notification: .announcementRequested,
                userInfo: [.announcement: summary.title, .priority: NSAccessibilityPriorityLevel.medium.rawValue])
        }
        model.visible = true
    }

    /// The drop happened: say so, then go.
    func showAdded(_ count: Int, below anchor: NSWindow?) {
        generation += 1
        let added = VoiceNoteDropSummary.added(count)
        model.mode = .added
        model.title = added.title
        model.details = added.details
        place(below: anchor)
        hide(after: 1.6)
    }

    func hide(after delay: TimeInterval = 0) {
        generation += 1
        let due = generation
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
            MainActor.assumeIsolated {
                guard let self, self.generation == due else { return }
                self.model.visible = false
                // Out of the window list once the fade has run.
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.14) { [weak self] in
                    MainActor.assumeIsolated {
                        guard let self, self.generation == due else { return }
                        self.panel.orderOut(nil)
                    }
                }
            }
        }
    }

    /// Centred under the icon, kept on screen, 6 points below the menu bar.
    private func place(below anchor: NSWindow?) {
        guard let host = panel.contentView else { return }
        host.layoutSubtreeIfNeeded()
        let size = host.fittingSize
        guard let anchor, let screen = anchor.screen ?? NSScreen.main else { return }
        let usable = screen.visibleFrame
        var x = anchor.frame.midX - size.width / 2
        x = min(max(x, usable.minX + 8), usable.maxX - size.width - 8)
        let y = min(anchor.frame.minY, usable.maxY) - 6 - size.height
        panel.setFrame(NSRect(x: x, y: y, width: size.width, height: size.height), display: true)
        panel.invalidateShadow()
    }

    private func makePanel() -> NSPanel {
        let panel = NSPanel(
            contentRect: NSRect(x: 0, y: 0, width: VoiceNoteDropCard.width, height: 96),
            styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.level = .statusBar
        panel.isFloatingPanel = true
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient, .ignoresCycle]
        panel.contentView = NSHostingView(rootView: VoiceNoteDropOverlayView(model: model))
        return panel
    }
}

/// Fades in with a 4-point settle and out with a short fade (art direction,
/// §6); with Reduce Motion, the fade only.
struct VoiceNoteDropOverlayView: View {
    let model: VoiceNoteDropOverlayModel
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        VoiceNoteDropCard(mode: model.mode, title: model.title, details: model.details)
            .opacity(model.visible ? 1 : 0)
            .offset(y: model.visible || reduceMotion ? 0 : -4)
            .animation(
                model.visible ? .timingCurve(0.16, 1, 0.3, 1, duration: 0.16) : .easeOut(duration: 0.12),
                value: model.visible)
            .animation(.easeOut(duration: 0.12), value: model.mode)
    }
}

/// The card: the animated tile, then what will happen in words. Apart from
/// the showing and hiding so a still of it can be rendered (selftest).
struct VoiceNoteDropCard: View {
    /// Wide enough that every line but a long file name fits untruncated;
    /// a file name truncates in the middle, keeping its date and type.
    static let width: CGFloat = 360

    let mode: VoiceNoteDropOverlayModel.Mode
    let title: String
    let details: [String]
    /// A fixed point in the animation, for a still; nil runs it.
    var phase: Double?

    var body: some View {
        HStack(alignment: .center, spacing: Studio.Space.m) {
            tile.frame(width: 72, height: 72)
            VStack(alignment: .leading, spacing: 3) {
                Text(title)
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(Studio.textPrimary)
                ForEach(Array(details.enumerated()), id: \.offset) { _, line in
                    Text(line)
                        .font(.system(size: 11))
                        .foregroundStyle(Studio.textSecondary)
                }
            }
            .lineLimit(1)
            .truncationMode(.middle)
            Spacer(minLength: 0)
        }
        .padding(Studio.Space.m)
        .frame(width: Self.width)
        .background(RoundedRectangle(cornerRadius: 16, style: .continuous).fill(Studio.surface))
        .overlay(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .strokeBorder(Studio.lineSubtle, lineWidth: 1))
        .accessibilityElement(children: .combine)
    }

    @ViewBuilder private var tile: some View {
        if let phase {
            VoiceNoteDropTile(mode: mode, phase: phase)
        } else {
            // Runs only while audio is over the icon: refused and added are
            // stills, and a hidden panel draws nothing.
            TimelineView(.animation(paused: mode != .incoming)) { context in
                VoiceNoteDropTile(
                    mode: mode, phase: context.date.timeIntervalSinceReferenceDate / VoiceNoteDropTile.period)
            }
        }
    }
}

/// Sound becomes text at the meeting point: rings close in on the mark's
/// amber dot, and lines of text write themselves out beneath it, on a
/// 2.4-second loop. The rings pass over the mark rather than behind it: the
/// M fades back a little as each one crosses it, each ring takes on the
/// dot's colour as it closes, and the dot swells slightly as it arrives, so
/// what reads is sound landing on the dot rather than ripples behind a logo.
///
/// An illustration of what the drop will do, not a measurement: the rings do
/// not follow the audio and the lines do not follow transcription, which has
/// not started (interaction spec: decorative activity must never imply
/// measured audio or progress). Refused and added are stills; Reduce Motion
/// makes incoming one too.
struct VoiceNoteDropTile: View {
    static let period: Double = 2.4

    let mode: VoiceNoteDropOverlayModel.Mode
    /// Loops every whole number.
    let phase: Double
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private static let mark = BrandMark.master
    /// Small enough to leave the rings room to be seen closing in.
    private static let scale: CGFloat = 0.72
    private static let top: CGFloat = 10
    private static let lineTop: CGFloat = 48
    private static let lineWidths: [CGFloat] = [44, 32, 38]

    var body: some View {
        Canvas { context, size in draw(&context, size) }
            .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Studio.canvas))
            .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
            .accessibilityHidden(true)
    }

    /// 1 at `centre`, falling to 0 at `width` either side.
    private static func bump(_ p: Double, at centre: Double, width: Double) -> Double {
        let d = abs(p - centre) / width
        return d >= 1 ? 0 : (1 + cos(.pi * d)) / 2
    }

    private func draw(_ context: inout GraphicsContext, _ size: CGSize) {
        let mark = Self.mark, s = Self.scale
        let still = reduceMotion || mode != .incoming
        let t = phase - phase.rounded(.down)
        // The 64-unit grid, y up, onto the tile: centred, 10 points from the top.
        let place = CGAffineTransform(
            a: s, b: 0, c: 0, d: -s, tx: size.width / 2 - mark.axis * s, ty: Self.top + 50 * s)
        let dot = CGPoint(x: size.width / 2, y: Self.top + (50 - mark.vertex) * s)

        // Three rings a third of a loop apart, accelerating into the dot. A
        // still keeps one, part way in.
        let rings: [Double] =
            mode != .incoming ? [] : still ? [0.6] : (0..<3).map { k in
                let p = t + Double(k) / 3
                return p - p.rounded(.down)
            }
        // A ring is over the M at about p 0.87 and reaches the dot at 1.
        let crossing = still ? 0 : rings.map { Self.bump($0, at: 0.87, width: 0.12) }.max() ?? 0
        // Arrival straddles the wrap from 1 back to 0.
        let arriving = still ? 0 : rings.map {
            max(Self.bump($0, at: 1, width: 0.08), Self.bump($0, at: 0, width: 0.08))
        }.max() ?? 0

        let refused = mode == .refused
        context.fill(
            Path(mark.lines).applying(place),
            with: .color(Studio.textPrimary.opacity(refused ? 0.35 : 1 - 0.35 * crossing)))
        let swell = 1 + 0.2 * CGFloat(arriving)
        let aroundDot = CGAffineTransform(translationX: -dot.x, y: -dot.y)
            .concatenating(CGAffineTransform(scaleX: swell, y: swell))
            .concatenating(CGAffineTransform(translationX: dot.x, y: dot.y))
        context.fill(
            Path(mark.dotPath).applying(place).applying(aroundDot),
            with: .color(refused ? Studio.textSecondary.opacity(0.5) : Studio.accentFill))

        let outer: CGFloat = 36, inner = mark.dot * s / 2
        for p in rings {
            let r = outer - (outer - inner) * CGFloat(p * p)
            let circle = Path(ellipseIn: CGRect(x: dot.x - r, y: dot.y - r, width: 2 * r, height: 2 * r))
            let ink = Studio.textSecondary.mix(with: Studio.accentFill, by: p * p)
            context.stroke(circle, with: .color(ink.opacity(0.6 * sin(.pi * p))), lineWidth: 1.2)
        }
        guard !refused else { return }

        // Lines write out one after another, hold, and clear for the next loop.
        let fade = still || t < 0.85 ? 1 : 1 - (t - 0.85) / 0.15
        let ink = mode == .added ? Studio.accentInk : Studio.textSecondary
        for (i, full) in Self.lineWidths.enumerated() {
            let grow = still ? 1 : min(1, max(0, (t - 0.2 - Double(i) * 0.16) / 0.3))
            let eased = 1 - pow(1 - grow, 3)
            let width = full * CGFloat(eased)
            guard width > 0.5 else { continue }
            let rect = CGRect(
                x: size.width / 2 - 22, y: Self.lineTop + CGFloat(i) * 6, width: width, height: 3)
            context.fill(Path(roundedRect: rect, cornerRadius: 1.5), with: .color(ink.opacity(fade)))
        }
    }
}
