import AppKit

/// The live level meter inside the menu's Sound Check submenu: one row per
/// source, a name over a bar. Only draws — whoever owns the audio feeds it
/// levels while the submenu is open.
@MainActor
final class SoundCheckView: NSView {
    private var labels: [NSTextField] = []
    private var bars: [NSLevelIndicator] = []
    /// What each bar shows, falling back slowly so a word reads as a swell
    /// rather than a flicker.
    private var shown: [Double] = []

    private static let rowHeight: CGFloat = 38, inset: CGFloat = 20

    init(rows: Int) {
        super.init(frame: NSRect(x: 0, y: 0, width: 260, height: Self.rowHeight * CGFloat(rows) + 8))
        // A menu wider than 260 pt, from a long item elsewhere in it,
        // stretches the rows with it rather than leaving them short on the left.
        autoresizingMask = [.width]
        for row in 0..<rows {
            let label = NSTextField(labelWithString: "")
            label.font = .menuFont(ofSize: NSFont.smallSystemFontSize)
            label.textColor = .secondaryLabelColor
            label.lineBreakMode = .byTruncatingTail
            // The bar below carries the row's name; read once, there. The
            // cell, not the field: a label field hands VoiceOver its cell,
            // and hiding the field alone left "Microphone" read twice.
            label.cell?.setAccessibilityElement(false)
            addSubview(label)

            let bar = NSLevelIndicator()
            bar.levelIndicatorStyle = .continuousCapacity
            bar.minValue = 0
            bar.maxValue = 1
            // The track's own colour while speaking (row 0 is always your
            // microphone, row 1 the call), the system's warning colour when
            // loud, red only near clipping.
            if rows == 2 { bar.fillColor = (row == 0 ? Studio.Tokens.trackYou : Studio.Tokens.trackThem).nsColor }
            bar.warningValue = 0.85
            bar.criticalValue = 0.97
            // Named rather than left to the indicator, whose defaults macOS
            // has changed before: yellow for loud, red only near clipping.
            bar.warningFillColor = .systemYellow
            bar.criticalFillColor = .systemRed
            bar.isEditable = false
            bar.setAccessibilityValueDescription(Self.levelDescription(0))
            addSubview(bar)

            labels.append(label)
            bars.append(bar)
            shown.append(0)
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not used") }

    /// The rows from the bounds as they are, the same inset both sides, the
    /// left one the menu titles' own. Not autoresizing: SwiftUI sizes the
    /// view to no width before its own, and the bars kept the lost inset,
    /// sticking out of their card in the welcome window.
    override func layout() {
        super.layout()
        let width = max(0, bounds.width - 2 * Self.inset)
        for row in labels.indices {
            let top = bounds.height - 4 - Self.rowHeight * CGFloat(row)
            labels[row].frame = NSRect(x: Self.inset, y: top - 16, width: width, height: 16)
            bars[row].frame = NSRect(x: Self.inset, y: top - 32, width: width, height: 12)
        }
    }

    /// The row's text, which is also its bar's name to VoiceOver: an
    /// unlabelled level indicator reads as "level indicator, 0.4".
    /// `warning`: the source would not open, said with the menu's warning
    /// sign in front, an SF Symbol rather than a "⚠" in the text.
    func setLabel(_ text: String, row: Int, warning: Bool = false) {
        let line = NSMutableAttributedString(string: text)
        if warning, let font = labels[row].font,
           let sign = NSImage(systemSymbolName: "exclamationmark.triangle.fill", accessibilityDescription: nil)?
               .withSymbolConfiguration(NSImage.SymbolConfiguration(pointSize: font.pointSize, weight: .regular)
                   .applying(.preferringMulticolor())) {
            let attachment = NSTextAttachment()
            attachment.image = sign
            // Centred on the capitals, as a symbol sits beside text.
            attachment.bounds = NSRect(
                x: 0, y: ((font.capHeight - sign.size.height) / 2).rounded(), width: sign.size.width, height: sign.size.height)
            line.insert(NSAttributedString(string: " "), at: 0)
            line.insert(NSAttributedString(attachment: attachment), at: 0)
        }
        line.addAttributes([.font: labels[row].font as Any, .foregroundColor: NSColor.secondaryLabelColor],
                           range: NSRange(location: 0, length: line.length))
        labels[row].attributedStringValue = line
        bars[row].setAccessibilityLabel(warning ? "Warning: \(text)" : text)
    }

    /// Feed one RMS reading (0…~1), or nil when there is no source to read.
    func setLevel(_ rms: Float?, row: Int) {
        let target = rms.map(Self.meterFraction) ?? 0
        shown[row] = target >= shown[row] ? target : max(target, shown[row] * 0.8)
        bars[row].doubleValue = shown[row]
        bars[row].setAccessibilityValueDescription(Self.levelDescription(shown[row]))
    }

    func reset() {
        for row in shown.indices {
            shown[row] = 0
            bars[row].doubleValue = 0
            bars[row].setAccessibilityValueDescription(Self.levelDescription(0))
        }
    }

    /// The bar's value in words, as VoiceOver reads it.
    nonisolated static func levelDescription(_ fraction: Double) -> String {
        fraction <= 0 ? "silent" : "\(Int((fraction * 100).rounded())) percent"
    }

    /// What VoiceOver is told about a row's bar, for selftest.
    func accessibility(row: Int) -> (label: String?, value: String?) {
        (bars[row].accessibilityLabel(), bars[row].accessibilityValueDescription())
    }

    /// RMS on a 60 dB scale. Linear RMS puts ordinary speech in the bottom
    /// tenth of the bar, which reads as "barely working" when it is fine.
    nonisolated static func meterFraction(_ rms: Float) -> Double {
        guard rms > 0 else { return 0 }
        let db = 20 * log10(Double(rms))
        return min(1, max(0, (db + 60) / 60))
    }
}
