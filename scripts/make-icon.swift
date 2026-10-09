// Draws Meetfacts' mark and app icon with CoreGraphics.
//
//   make icon
//
// which compiles this file together with the app's own geometry and runs it:
//
//   swiftc -O -parse-as-library scripts/make-icon.swift Sources/meetfacts/UI/BrandMark.swift -o .build/make-icon
//   .build/make-icon Branding
//
// Writes into <dir>:
//   AppIcon.icns            every macOS iconset size, the same pixels the app installs (AppIcon.swift)
//   logo-1024.png           that macOS icon at 1024 px, for presentations and the README
//   mark.svg, logo.svg      the flat mark: one colour (currentColor), and in two colours for web pages
//   Meetfacts.icon/Assets/  m.svg and dot.svg, the Icon Composer layers (icon.json is edited by hand
//                           or in Icon Composer; this script never touches it)
//   brand-board.png         every size, the menu-bar glyph, the lockup and the colours on one board
//
// The mark, "Meeting point", is defined once, in Sources/meetfacts/UI/BrandMark.swift
// (`BrandMark.master`, `.small`, `.glyph`). This script only lays it out.

import AppKit
import UniformTypeIdentifiers

// MARK: - Colour

let sRGB = CGColorSpace(name: CGColorSpace.sRGB)!
func rgb(_ hex: UInt32, _ alpha: CGFloat = 1) -> CGColor { BrandMark.color(hex, alpha) }

enum Palette {
    static let amber: UInt32 = 0xD98E3A        // the dot, flat; the bottom of its gradient on the tile
    static let amberLight: UInt32 = 0xEBB06A   // top of the dot's soft light
    static let studioAmber: UInt32 = 0xE6BA85  // the app's UI accent (Studio.Theme.amber), not the mark's
    static let graphite: UInt32 = 0x1E1F22     // one-colour mark on light
    static let silver: UInt32 = 0xC9CCD1       // one-colour mark on dark
    static let markSilver: UInt32 = 0xD9DCE0   // bottom of the mark's gradient on the tile
}

/// WCAG contrast ratio of two sRGB colours.
func contrast(_ a: UInt32, _ b: UInt32) -> CGFloat {
    func linear(_ byte: UInt32) -> CGFloat {
        let v = CGFloat(byte & 0xFF) / 255
        return v <= 0.04045 ? v / 12.92 : pow((v + 0.055) / 1.055, 2.4)
    }
    func luminance(_ hex: UInt32) -> CGFloat { 0.2126 * linear(hex >> 16) + 0.7152 * linear(hex >> 8) + 0.0722 * linear(hex) }
    let (l1, l2) = (luminance(a), luminance(b))
    return (max(l1, l2) + 0.05) / (min(l1, l2) + 0.05)
}

// MARK: - Drawing

func context(_ width: Int, _ height: Int, opaque: Bool = false) -> CGContext {
    let info = opaque ? CGImageAlphaInfo.noneSkipLast : .premultipliedLast
    let ctx = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                        space: sRGB, bitmapInfo: info.rawValue)!
    ctx.interpolationQuality = .high
    return ctx
}

func transformed(_ path: CGPath, _ t: CGAffineTransform) -> CGPath {
    var t = t
    return path.copy(using: &t)!
}

/// The 64-unit grid mapped onto `rect`.
func grid(_ rect: CGRect) -> CGAffineTransform {
    CGAffineTransform(translationX: rect.minX, y: rect.minY).scaledBy(x: rect.width / 64, y: rect.height / 64)
}

func fill(_ ctx: CGContext, _ path: CGPath, _ color: CGColor) {
    ctx.addPath(path)
    ctx.setFillColor(color)
    ctx.fillPath()
}

/// Share of the tile the mark covers in a 1024 px icon (Chronato's C: 16.7 %).
func inkCover(_ image: CGImage) -> CGFloat {
    let n = 1024, ctx = context(n, n)
    ctx.draw(image, in: CGRect(x: 0, y: 0, width: n, height: n))
    let px = ctx.data!.bindMemory(to: UInt8.self, capacity: n * ctx.bytesPerRow)
    var count = 0
    for y in 130..<894 {   // inside the tile, clear of its edge light and corners
        for x in 130..<894 {
            let o = y * ctx.bytesPerRow + x * 4
            if max(px[o], px[o + 1], px[o + 2]) > 115 { count += 1 }
        }
    }
    return CGFloat(count) / (824 * 824)
}

// MARK: - SVG

/// SVG path data of a grid path: y flipped, `scale` units per grid unit.
func svgPath(_ path: CGPath, scale: CGFloat = 1) -> String {
    var d: [String] = []
    func p(_ q: CGPoint) -> String { String(format: "%.2f %.2f", q.x * scale, (64 - q.y) * scale) }
    path.applyWithBlock { element in
        let e = element.pointee, pts = e.points
        switch e.type {
        case .moveToPoint: d.append("M" + p(pts[0]))
        case .addLineToPoint: d.append("L" + p(pts[0]))
        case .addQuadCurveToPoint: d.append("Q" + p(pts[0]) + " " + p(pts[1]))
        case .addCurveToPoint: d.append("C" + p(pts[0]) + " " + p(pts[1]) + " " + p(pts[2]))
        case .closeSubpath: d.append("Z")
        @unknown default: break
        }
    }
    return d.joined()
}

func svgDot(_ scale: CGFloat = 1, fill: String) -> String {
    let m = BrandMark.master
    return String(format: "<circle cx=\"%.2f\" cy=\"%.2f\" r=\"%.2f\" fill=\"%@\"/>",
                  m.axis * scale, (64 - m.vertex) * scale, m.dot / 2 * scale, fill)
}

func geometryNote() -> String {
    let m = BrandMark.master, cut = m.dot / 2 + m.gap
    return String(format: """
        Meeting point, 64-unit grid, y down. Stems x %.0f / %.0f, weight %.1f, round ends centred at y %.1f and %.1f.
               The diagonals (%.1f) leave the apex rounds toward V (%.0f, %.1f) and stop in straight cuts %.1f from it,
               %.1f apart; the dot (d %.1f) sits on V, %.1f clear of each cut.
               Generated by scripts/make-icon.swift from Sources/meetfacts/UI/BrandMark.swift.
        """, m.axis - m.half, m.axis + m.half, m.stem, 64 - m.apex, 64 - m.foot, m.diagonal, m.axis, 64 - m.vertex,
        cut, m.slit, m.dot, m.gap)
}

func markSVG() -> String {
    """
    <svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 64 64" width="256" height="256" role="img" aria-label="Meetfacts">
      <!-- \(geometryNote())
           One colour: currentColor. -->
      <path d="\(svgPath(BrandMark.master.lines))" fill="currentColor"/>
      \(svgDot(fill: "currentColor"))
    </svg>

    """
}

func logoSVG() -> String {
    """
    <svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 64 64" width="256" height="256" role="img" aria-label="Meetfacts">
      <!-- \(geometryNote())
           The M is graphite on light backgrounds and silver on dark; the dot is always amber. -->
      <style>
        .m { fill: #1E1F22 }
        @media (prefers-color-scheme: dark) { .m { fill: #C9CCD1 } }
      </style>
      <path class="m" d="\(svgPath(BrandMark.master.lines))"/>
      \(svgDot(fill: "#D98E3A"))
    </svg>

    """
}

/// Icon Composer layers: the 1024-point canvas, flat colour. The system adds
/// the glass, the light and the shadow.
func layerSVG(_ body: String) -> String {
    """
    <svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 1024 1024" width="1024" height="1024">
      \(body)
    </svg>

    """
}

// MARK: - Board

@discardableResult
func text(_ ctx: CGContext, _ s: String, at p: CGPoint, size: CGFloat, weight: NSFont.Weight = .regular,
          color: UInt32 = 0x6B6E73, mono: Bool = false, kern: CGFloat = 0) -> CGFloat {
    let font = mono ? NSFont.monospacedDigitSystemFont(ofSize: size, weight: weight) : NSFont.systemFont(ofSize: size, weight: weight)
    let attrs: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: NSColor(cgColor: rgb(color))!, .kern: kern]
    let line = CTLineCreateWithAttributedString(NSAttributedString(string: s, attributes: attrs))
    ctx.textPosition = p
    CTLineDraw(line, ctx)
    return CTLineGetTypographicBounds(line, nil, nil, nil)
}

/// A menu-bar glyph at `origin` (px), `scale` px per pt.
func drawGlyph(_ ctx: CGContext, _ path: CGPath, at origin: CGPoint, scale: CGFloat, color: CGColor) {
    fill(ctx, transformed(path, CGAffineTransform(translationX: origin.x, y: origin.y).scaledBy(x: scale, y: scale)), color)
}

func glyph(_ state: BrandMark.State) -> CGPath {
    let g = BrandMark.glyph(state), p = CGMutablePath()
    p.addPath(g.lines)
    p.addPath(g.dotPath)
    return p
}

/// Chronato's idle glyph, for scale (chronato/scripts/make-icon.swift, `Mark.glyph(running: false)`):
/// a 1.5 pt track of radius 5.5 round (9, 9) with a 3.4 pt dot set into it at 42°.
let chronatoGlyph: CGPath = {
    let c = CGPoint(x: 9, y: 9), r: CGFloat = 5.5, w: CGFloat = 1.5, d: CGFloat = 3.4, a: CGFloat = 42 * .pi / 180
    let chord = { (x: CGFloat) in 2 * asin(x / (2 * r)) }
    let head = a + chord(d / 2 + 0.4), tail = a - chord(d / 2 + 0.4 + w / 2)
    let p = CGMutablePath()
    p.addArc(center: c, radius: r + w / 2, startAngle: head, endAngle: tail + 2 * .pi, clockwise: false)
    p.addArc(center: CGPoint(x: c.x + r * cos(tail), y: c.y + r * sin(tail)), radius: w / 2,
             startAngle: tail, endAngle: tail + .pi, clockwise: false)
    p.addArc(center: c, radius: r - w / 2, startAngle: tail + 2 * .pi, endAngle: head, clockwise: true)
    p.closeSubpath()
    p.addEllipse(in: CGRect(x: c.x + r * cos(a) - d / 2, y: c.y + r * sin(a) - d / 2, width: d, height: d))
    return p
}()

/// A menu-bar strip `width` pt wide at `origin` (px), `s` px per pt: idle,
/// recording as a shape, recording as shipped (systemRed), transcribing, then
/// Chronato's glyph and the clock.
func menuBar(_ ctx: CGContext, at origin: CGPoint, width: CGFloat, s: CGFloat, dark: Bool, clock: Bool = true) {
    ctx.setFillColor(rgb(dark ? 0x232427 : 0xEDEDEF))
    ctx.fill(CGRect(x: origin.x, y: origin.y, width: width * s, height: 24 * s))
    let ink: UInt32 = dark ? 0xFFFFFF : 0x000000, color = rgb(ink, dark ? 1 : 0.85), red = rgb(dark ? 0xFF453A : 0xFF3B30)
    let slots: [(CGPath, CGColor)] = [(glyph(.idle), color), (glyph(.recording), color), (glyph(.recording), red),
                                      (glyph(.transcribing), color), (chronatoGlyph, color)]
    for (i, (path, c)) in slots.enumerated() {
        let x = 12 + CGFloat(i) * 34 + (i == 4 ? 16 : 0)
        drawGlyph(ctx, path, at: CGPoint(x: origin.x + x * s, y: origin.y + 3 * s), scale: s, color: c)
    }
    guard clock else { return }
    let time = "Thu 9 Oct  14:05"
    let w = NSAttributedString(string: time, attributes: [.font: NSFont.systemFont(ofSize: 13 * s)]).size().width
    text(ctx, time, at: CGPoint(x: origin.x + width * s - 14 * s - w, y: origin.y + 7.5 * s), size: 13 * s, color: ink)
}

func drawBoard() -> CGImage {
    let W = 1600, H = 1120
    let ctx = context(W, H, opaque: true)
    ctx.setFillColor(rgb(0xE4E3DF))
    ctx.fill(CGRect(x: 0, y: 0, width: W, height: H))
    let ink: UInt32 = 0x1E1F22, cover = inkCover(BrandMark.icon(1024))
    let title = text(ctx, "MEETFACTS", at: CGPoint(x: 60, y: 1068), size: 15, weight: .semibold, color: ink, kern: 1.5)
    text(ctx, "Meeting point · the M's two halves stop just short of the amber dot, the fact the meeting lands on",
         at: CGPoint(x: 60 + title + 14, y: 1068), size: 15, weight: .medium)

    // Hero: the default icon as the system masks it.
    BrandMark.drawIcon(ctx, in: CGRect(x: 60, y: 530, width: 480, height: 480))
    text(ctx, "App icon · default: dark graphite tile", at: CGPoint(x: 100, y: 530), size: 14, weight: .medium)

    // Sizes, real pixels; the 16 px one is the pixel-grid redraw.
    var x: CGFloat = 620
    for px in [256, 128, 64, 32, 16] {
        ctx.draw(BrandMark.icon(px), in: CGRect(x: x, y: 760, width: CGFloat(px), height: CGFloat(px)))
        text(ctx, "\(px)", at: CGPoint(x: x + CGFloat(px) / 2 - 8, y: 736), size: 12)
        x += CGFloat(px) + 20
    }
    ctx.draw(BrandMark.icon(128, look: .light), in: CGRect(x: x + 20, y: 760, width: 128, height: 128))
    text(ctx, "Light variant", at: CGPoint(x: x + 44, y: 736), size: 12)

    // Lockup: the icon tile beside the wordmark, never the bare mark (it would read "M Meetfacts").
    for (i, dark) in [false, true].enumerated() {
        let box = CGRect(x: 620 + CGFloat(i) * 470, y: 580, width: 450, height: 120)
        ctx.setFillColor(rgb(dark ? 0x1C1D20 : 0xFFFFFF))
        ctx.fill(box)
        ctx.draw(BrandMark.icon(160), in: CGRect(x: box.minX + 22, y: box.minY + 20, width: 80, height: 80))
        text(ctx, "Meetfacts", at: CGPoint(x: box.minX + 112, y: box.minY + 44), size: 46, weight: .semibold,
             color: dark ? 0xF4F6F5 : ink, kern: -0.8)
    }
    text(ctx, "Lockup: the icon tile, then the wordmark in the system font. The bare mark stands alone.",
         at: CGPoint(x: 620, y: 556), size: 12)

    // Menu bar: Retina, then non-Retina with every pixel doubled.
    menuBar(ctx, at: CGPoint(x: 620, y: 460), width: 460, s: 2, dark: false)
    menuBar(ctx, at: CGPoint(x: 620, y: 404), width: 460, s: 2, dark: true)
    for (i, dark) in [false, true].enumerated() {
        let small = context(225, 24)
        menuBar(small, at: .zero, width: 225, s: 1, dark: dark, clock: false)
        ctx.saveGState()
        ctx.interpolationQuality = .none
        ctx.draw(small.makeImage()!, in: CGRect(x: 620 + CGFloat(i) * 470, y: 340, width: 450, height: 48))
        ctx.restoreGState()
    }
    text(ctx, "Menu bar, 18 pt template · idle · recording: the shape alone, then as shipped in systemRed · transcribing · "
         + "Chronato · top @2x, bottom @1x (pixels doubled)", at: CGPoint(x: 620, y: 316), size: 12)

    // The flat mark: two colours, then one colour on light and on dark.
    let m = BrandMark.master
    let marks: [(UInt32, UInt32, UInt32)] = [(0xFFFFFF, Palette.graphite, Palette.amber), (0xFFFFFF, Palette.graphite, Palette.graphite),
                                             (0x1C1D20, Palette.silver, Palette.amber), (0x1C1D20, Palette.silver, Palette.silver)]
    for (i, (bg, lines, dot)) in marks.enumerated() {
        let box = CGRect(x: 60 + CGFloat(i) * 122, y: 340, width: 110, height: 110)
        ctx.setFillColor(rgb(bg))
        ctx.fill(box)
        let t = grid(box.insetBy(dx: 12, dy: 12))
        fill(ctx, transformed(m.lines, t), rgb(lines))
        fill(ctx, transformed(m.dotPath, t), rgb(dot))
    }
    text(ctx, "Flat mark: graphite or silver, the dot amber or the same one colour", at: CGPoint(x: 60, y: 316), size: 12)

    // Construction: the master on its grid, its centre lines and the cuts' radius round V.
    let cbox = CGRect(x: 60, y: 60, width: 210, height: 210)
    ctx.setFillColor(rgb(0xFFFFFF))
    ctx.fill(cbox)
    let ct = grid(cbox)
    ctx.setStrokeColor(rgb(0x000000, 0.08))
    ctx.setLineWidth(1)
    for i in stride(from: 0, through: 64, by: 8) {
        let v = CGFloat(i) * cbox.width / 64
        ctx.move(to: CGPoint(x: cbox.minX + v, y: cbox.minY)); ctx.addLine(to: CGPoint(x: cbox.minX + v, y: cbox.maxY))
        ctx.move(to: CGPoint(x: cbox.minX, y: cbox.minY + v)); ctx.addLine(to: CGPoint(x: cbox.maxX, y: cbox.minY + v))
    }
    ctx.strokePath()
    fill(ctx, transformed(m.lines, ct), rgb(Palette.graphite, 0.85))
    fill(ctx, transformed(m.dotPath, ct), rgb(Palette.amber))
    let centres = CGMutablePath()
    for s: CGFloat in [-1, 1] {
        let h = m.side(s)
        centres.addLines(between: [h.foot, h.top])
        centres.addLines(between: [h.start, h.cut])
    }
    ctx.addPath(transformed(centres, ct))
    ctx.setStrokeColor(rgb(0x2F7DF6, 0.9))
    ctx.setLineWidth(1.2)
    ctx.strokePath()
    let r = m.dot / 2 + m.gap
    ctx.addPath(transformed(CGPath(ellipseIn: CGRect(x: m.axis - r, y: m.vertex - r, width: 2 * r, height: 2 * r), transform: nil), ct))
    ctx.setLineDash(phase: 0, lengths: [3, 3])
    ctx.strokePath()
    ctx.setLineDash(phase: 0, lengths: [])
    text(ctx, "Construction", at: CGPoint(x: 290, y: 254), size: 13, weight: .semibold, color: ink)
    let notes = [String(format: "Stems x %.0f / %.0f, weight %.1f, round ends", m.axis - m.half, m.axis + m.half, m.stem),
                 String(format: "Feet y %.1f, apexes y %.1f: box %.1f × %.0f, centred", m.foot, m.apex, 2 * m.half + m.stem,
                        m.apex - m.foot + m.stem),
                 String(format: "Diagonals %.1f, from the apex round toward V (%.0f, %.1f)", m.diagonal, m.axis, m.vertex),
                 String(format: "Straight cuts ⟂ the stroke, %.1f from V, %.1f apart", m.dot / 2 + m.gap, m.slit),
                 String(format: "Dot %.1f across, on V, %.1f clear of each cut", m.dot, m.gap),
                 String(format: "Ink %.2f %% of the grid, as Chronato's C (16.7 %%)", cover * 100),
                 "16 px: redrawn on whole pixels, dot 2.2 px at (8, 7)",
                 "Blue: the centre lines; dashed: the cuts' radius round V"]
    for (i, n) in notes.enumerated() { text(ctx, n, at: CGPoint(x: 290, y: 230 - CGFloat(i) * 20), size: 12) }

    // Colours, and the family's accent rule in numbers.
    let swatches: [(String, UInt32, Bool)] = [("Dot top", Palette.amberLight, false), ("Dot", Palette.amber, false),
                                              ("UI amber", Palette.studioAmber, false),
                                              ("Tile top", BrandMark.Look.dark.tile.0, true), ("Tile bottom", BrandMark.Look.dark.tile.1, true),
                                              ("Graphite", Palette.graphite, true), ("Silver", Palette.silver, false),
                                              ("Mark", Palette.markSilver, false), ("Paper", BrandMark.Look.light.tile.0, false)]
    x = 620
    for (name, hex, darkSwatch) in swatches {
        let r = CGRect(x: x, y: 60, width: 96, height: 150)
        ctx.addPath(CGPath(roundedRect: r, cornerWidth: 12, cornerHeight: 12, transform: nil))
        ctx.setFillColor(rgb(hex)); ctx.fillPath()
        let c: UInt32 = darkSwatch ? 0xFFFFFF : ink
        text(ctx, name, at: CGPoint(x: x + 10, y: 90), size: 13, weight: .medium, color: c)
        text(ctx, String(format: "#%06X", hex), at: CGPoint(x: x + 10, y: 72), size: 11, color: c, mono: true)
        if [Palette.amberLight, Palette.amber, Palette.studioAmber].contains(hex) {
            text(ctx, String(format: "%.2f : 1 vs mark", contrast(hex, Palette.markSilver)), at: CGPoint(x: x + 10, y: 188), size: 10, color: c, mono: true)
        }
        x += 103
    }
    text(ctx, "The family's accent rule: the dot's top stop about 1.4 : 1 and its bottom about 2 : 1 against the mark's silver,",
         at: CGPoint(x: 620, y: 250), size: 12)
    text(ctx, "so it parts from the M by brightness, not only hue, at 16 to 32 px. The app's UI keeps Studio amber for selection and focus.",
         at: CGPoint(x: 620, y: 232), size: 12)
    return ctx.makeImage()!
}

// MARK: - Files

func writePNG(_ image: CGImage, to url: URL) throws {
    guard let dest = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil) else {
        throw CocoaError(.fileWriteUnknown, userInfo: [NSFilePathErrorKey: url.path])
    }
    CGImageDestinationAddImage(dest, image, nil)
    guard CGImageDestinationFinalize(dest) else { throw CocoaError(.fileWriteUnknown, userInfo: [NSFilePathErrorKey: url.path]) }
}

/// What the board and brand.md promise, checked: the glyphs fit the 18 pt
/// box, the cuts stay open, the ink matches Chronato's, the accent rule holds.
func check() {
    for state in BrandMark.State.allCases {
        let box = glyph(state).boundingBoxOfPath
        precondition(CGRect(x: 0, y: 0, width: 18, height: 18).contains(box), "\(state) glyph leaves the 18 pt box: \(box)")
    }
    precondition(BrandMark.master.slit >= 5.5, "the cuts close up: \(BrandMark.master.slit)")
    let box = BrandMark.master.lines.boundingBoxOfPath
    precondition(abs(box.midX - 32) < 0.01 && abs(box.midY - 32) < 0.01, "the master is off centre: \(box)")
    let cover = inkCover(BrandMark.icon(1024))
    precondition(abs(cover - 0.167) < 0.005, "ink \(cover) no longer matches Chronato's 16.7 %")
    let (top, bottom) = (contrast(Palette.amberLight, Palette.markSilver), contrast(Palette.amber, Palette.markSilver))
    precondition((1.3...1.5).contains(top) && (1.85...2.1).contains(bottom), "accent rule: \(top), \(bottom)")
}

@main
enum MakeIcon {
    static func main() throws {
        check()
        let out = URL(fileURLWithPath: CommandLine.arguments.dropFirst().first ?? "Branding", isDirectory: true)
        let fm = FileManager.default
        let layers = out.appendingPathComponent("Meetfacts.icon/Assets", isDirectory: true)
        try fm.createDirectory(at: layers, withIntermediateDirectories: true)

        let iconset = fm.temporaryDirectory.appendingPathComponent("Meetfacts-\(UUID().uuidString).iconset", isDirectory: true)
        try fm.createDirectory(at: iconset, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: iconset) }
        for points in [16, 32, 128, 256, 512] {
            for factor in [1, 2] {
                try writePNG(BrandMark.icon(points * factor),
                             to: iconset.appendingPathComponent("icon_\(points)x\(points)\(factor == 2 ? "@2x" : "").png"))
            }
        }
        let iconutil = Process()
        iconutil.executableURL = URL(fileURLWithPath: "/usr/bin/iconutil")
        iconutil.arguments = ["-c", "icns", iconset.path, "-o", out.appendingPathComponent("AppIcon.icns").path]
        try iconutil.run()
        iconutil.waitUntilExit()
        guard iconutil.terminationStatus == 0 else {
            FileHandle.standardError.write(Data("iconutil failed\n".utf8))
            exit(1)
        }

        try writePNG(BrandMark.icon(1024), to: out.appendingPathComponent("logo-1024.png"))
        try writePNG(drawBoard(), to: out.appendingPathComponent("brand-board.png"))
        try markSVG().write(to: out.appendingPathComponent("mark.svg"), atomically: true, encoding: .utf8)
        try logoSVG().write(to: out.appendingPathComponent("logo.svg"), atomically: true, encoding: .utf8)
        try layerSVG("<path d=\"\(svgPath(BrandMark.master.lines, scale: 16))\" fill=\"#FFFFFF\"/>")
            .write(to: layers.appendingPathComponent("m.svg"), atomically: true, encoding: .utf8)
        try layerSVG(svgDot(16, fill: "#D98E3A")).write(to: layers.appendingPathComponent("dot.svg"), atomically: true, encoding: .utf8)
        print("✓ \(out.path): AppIcon.icns, logo-1024.png, brand-board.png, mark.svg, logo.svg, Meetfacts.icon/Assets")
    }
}
