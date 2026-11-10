import CoreGraphics

/// Meetfacts' mark, "Meeting point": an M whose two halves stop just short of
/// an amber dot, the fact the meeting lands on (Branding/brand.md).
///
/// The one copy of the mark. The app draws its icon (`AppIcon`), the menu-bar
/// glyph (`MenuBarController`) and the lockups from here, and
/// scripts/make-icon.swift is compiled together with this file to write
/// Branding/. CoreGraphics only and no app types, so both build it.
/// Grid units, y up.
struct BrandMark: Sendable {
    var axis: CGFloat = 32   // x of the vertical axis; the stems' centre lines are axis ± half
    var half: CGFloat
    var foot: CGFloat        // y of the feet: the round caps' centres, or the flat ends
    var apex: CGFloat        // y of the round apexes' centres
    var vertex: CGFloat      // y of V on the axis: the diagonals aim at it, the dot sits on it
    var stem: CGFloat        // stem weight
    var diagonal: CGFloat    // diagonal weight
    var dot: CGFloat         // dot diameter
    var gap: CGFloat         // clear distance, dot → each diagonal's cut
    var roundFeet = true
    var ring: CGFloat = 0    // 0: a solid dot; otherwise a ring with this wall
    var bars = false         // a pause sign in the dot's place

    /// The master on the 64-unit grid. The diagonals are 89 % of the stems, so
    /// the shoulders stay light; the bounding box is centred on the grid.
    static let master = BrandMark(half: 15, foot: 17.6, apex: 46.4, vertex: 29.5, stem: 7.2, diagonal: 6.4, dot: 8.8, gap: 3.6)

    /// Optical redraw for 16 px icons, in pixels of the 16 px canvas (not grid
    /// units): stems 2 px on x 3–5 and 11–13, flat feet on y 4, the round top
    /// at y 13, diagonals 1.4 px, the dot 2.2 px at (8, 7), 1.3 px clear.
    static let small = BrandMark(axis: 8, half: 4, foot: 4, apex: 12, vertex: 7, stem: 2, diagonal: 1.4, dot: 2.2, gap: 1.3, roundFeet: false)

    enum State: Sendable, CaseIterable {
        case idle, recording, paused, transcribing

        /// Recording wins over transcribing: a new recording can start while
        /// the last one is still transcribing. A paused one is still a recording.
        init(recording: Bool, paused: Bool = false, transcribing: Bool) {
            self = recording ? (paused ? .paused : .recording) : transcribing ? .transcribing : .idle
        }
    }

    /// The 18 pt menu-bar template, an optical redraw. Idle: a thin M with a
    /// small dot whose cuts close up at 1x. Recording: heavy, the cuts open, a
    /// big dot. Paused: the recording's M with a pause sign for the dot.
    /// Transcribing: the thin M round a hollow ring. The stems' edges sit on
    /// half points, so they are whole pixels at 2x.
    static func glyph(_ state: State) -> BrandMark {
        switch state {
        case .idle: BrandMark(axis: 9, half: 5.75, foot: 4.15, apex: 13.9, vertex: 8, stem: 1.5, diagonal: 1.5, dot: 3.2, gap: 0.45)
        case .recording: BrandMark(axis: 9, half: 6.25, foot: 4.5, apex: 13.6, vertex: 7.8, stem: 2.5, diagonal: 2.5, dot: 4.6, gap: 1)
        // The recording's cuts (dot / 2 + gap is the same 3.3), and the
        // whole circle up to them for the pause sign, which is bigger than
        // the dot it replaces.
        case .paused: BrandMark(axis: 9, half: 6.25, foot: 4.5, apex: 13.6, vertex: 7.8, stem: 2.5, diagonal: 2.5, dot: 6.6, gap: 0, bars: true)
        case .transcribing: BrandMark(axis: 9, half: 5.75, foot: 4.15, apex: 13.9, vertex: 7.8, stem: 1.5, diagonal: 1.5, dot: 5, gap: 0.8, ring: 1.2)
        }
    }

    /// A problem on the menu-bar glyph (`Health`): critical, while you are
    /// not being recorded, is a solid disc; a warning is a ring.
    enum Badge: Sendable, CaseIterable {
        case warning, critical
    }

    /// Where the badge sits on the 18 pt glyph: in the top-right corner, where
    /// a badge is looked for, in the room the M leaves there and inside the
    /// box. `badgeClear` is cut out of the M round it, which only nicks the
    /// apex, so the shoulder stays and it still reads as an M, not an "Mi".
    /// On whole points, with a 1 pt wall, so the ring is whole pixels at 1x.
    static let badgeCentre = CGPoint(x: 16, y: 16)
    static let badgeSize: CGFloat = 4
    static let badgeWall: CGFloat = 1
    static let badgeClear: CGFloat = 0.75

    /// The badge alone: a disc, or a ring of `badgeWall`.
    static func badgePath(_ badge: Badge) -> CGPath {
        badge == .critical ? disc(badgeCentre, badgeSize)
            : disc(badgeCentre, badgeSize - badgeWall)
                .copy(strokingWithWidth: badgeWall, lineCap: .butt, lineJoin: .round, miterLimit: 10)
    }

    /// Everything the menu-bar glyph inks, one path: the state's M and dot,
    /// and with a badge, the M cut back round it and the badge in the gap.
    /// The box stays 18 pt, so the status item never changes width.
    static func glyphPath(_ state: State, badge: Badge? = nil) -> CGPath {
        let mark = glyph(state)
        let ink = mark.lines.union(mark.dotPath)
        guard let badge else { return ink }
        return ink.subtracting(disc(badgeCentre, badgeSize + 2 * badgeClear)).union(badgePath(badge))
    }

    /// One half of the M (side −1 left, +1 right): the stem from foot to apex,
    /// and the diagonal from the apex round to its cut. The diagonal's centre
    /// line runs through V and is tangent to a circle of radius
    /// (stem − diagonal) / 2 round the apex, so its upper edge flows out of the
    /// apex's round; it ends in a straight cut ⟂ the stroke, dot / 2 + gap from V.
    func side(_ s: CGFloat) -> (top: CGPoint, foot: CGPoint, start: CGPoint, cut: CGPoint, direction: CGPoint) {
        let v = CGPoint(x: axis, y: vertex), c = CGPoint(x: axis + s * half, y: apex)
        let length = hypot(c.x - v.x, c.y - v.y)
        let u0 = CGPoint(x: (c.x - v.x) / length, y: (c.y - v.y) / length)
        let turn = asin((stem - diagonal) / 2 / length)
        var best = (u0, c)
        for a in [turn, -turn] {   // of the two tangents, the one passing above the apex's centre
            let u = CGPoint(x: u0.x * cos(a) - u0.y * sin(a), y: u0.x * sin(a) + u0.y * cos(a))
            let t = (c.x - v.x) * u.x + (c.y - v.y) * u.y, f = CGPoint(x: v.x + u.x * t, y: v.y + u.y * t)
            if f.y >= c.y - 1e-9 { best = (u, f) }
        }
        let l = dot / 2 + gap
        return (c, CGPoint(x: c.x, y: foot), best.1, CGPoint(x: v.x + best.0.x * l, y: v.y + best.0.y * l), best.0)
    }

    /// The two halves, one outline.
    var lines: CGPath {
        var parts: [CGPath] = []
        for s: CGFloat in [-1, 1] {
            let h = side(s)
            parts += [Self.line(h.foot, h.top, stem), Self.disc(h.top, stem), Self.line(h.start, h.cut, diagonal)]
            if roundFeet { parts.append(Self.disc(h.foot, stem)) }
        }
        return parts.dropFirst().reduce(parts[0]) { $0.union($1) }
    }

    /// The dot on V, the ring while transcribing, or the pause sign: two
    /// 1 pt bars, 4 pt tall and 2 pt apart, on whole points either side of
    /// the axis, so they are whole pixels at 1x as well as 2x — bars 1.5 pt
    /// wide came out as two grey specks at 1x. They sit a little below V,
    /// where the M is open, inside the dot's circle and so clear of the cuts.
    var dotPath: CGPath {
        let v = CGPoint(x: axis, y: vertex)
        if bars {
            let top = vertex.rounded(.down) + 2
            let bars = [-2.0, 1.0].map { x -> CGPath in
                let bar = CGRect(x: axis + x, y: top - 4, width: 1, height: 4)
                return CGPath(roundedRect: bar, cornerWidth: 0.5, cornerHeight: 0.5, transform: nil)
            }
            return bars[0].union(bars[1])
        }
        return ring > 0 ? Self.disc(v, dot - ring).copy(strokingWithWidth: ring, lineCap: .butt, lineJoin: .round, miterLimit: 10)
            : Self.disc(v, dot)
    }

    /// Clear width between the two cuts' inner corners, where the M opens.
    var slit: CGFloat {
        let h = side(-1), n = CGPoint(x: -h.direction.y, y: h.direction.x)
        let a = h.cut.x + n.x * diagonal / 2, b = h.cut.x - n.x * diagonal / 2
        return 2 * (axis - max(a, b))
    }

    private static func line(_ a: CGPoint, _ b: CGPoint, _ width: CGFloat) -> CGPath {
        let p = CGMutablePath()
        p.addLines(between: [a, b])
        return p.copy(strokingWithWidth: width, lineCap: .butt, lineJoin: .round, miterLimit: 10)
    }

    static func disc(_ c: CGPoint, _ d: CGFloat) -> CGPath {
        CGPath(ellipseIn: CGRect(x: c.x - d / 2, y: c.y - d / 2, width: d, height: d), transform: nil)
    }
}

// MARK: - The app icon

extension BrandMark {
    /// Tile, mark and dot, each a top-to-bottom gradient: a soft top light, no bevel.
    struct Look: Sendable {
        var tile: (UInt32, UInt32), mark: (UInt32, UInt32), dot: (UInt32, UInt32)
        /// The app icon, in palette C ("Sister pair"): a warm dark tile, a cream mark, the amber dot. Flat.
        static let dark = Look(tile: (0x2A2113, 0x2A2113), mark: (0xF3E6D2, 0xF3E6D2), dot: (0xFFB547, 0xFFB547))
        /// For print and light documents, never shipped as the icon: paper tile, graphite mark.
        static let light = Look(tile: (0xFBFAF7, 0xE9E7E2), mark: (0x2C2F35, 0x1C1E22), dot: (0xFFB547, 0xFFB547))
    }

    static func color(_ hex: UInt32, _ alpha: CGFloat = 1) -> CGColor {
        CGColor(srgbRed: CGFloat((hex >> 16) & 0xFF) / 255, green: CGFloat((hex >> 8) & 0xFF) / 255,
                blue: CGFloat(hex & 0xFF) / 255, alpha: alpha)
    }

    static func fill(_ ctx: CGContext, _ path: CGPath, _ ramp: (UInt32, UInt32)) {
        let box = path.boundingBoxOfPath
        let gradient = CGGradient(colorsSpace: CGColorSpace(name: CGColorSpace.sRGB),
                                  colors: [color(ramp.0), color(ramp.1)] as CFArray, locations: [0, 1])!
        ctx.saveGState()
        ctx.addPath(path)
        ctx.clip()
        ctx.drawLinearGradient(gradient, start: CGPoint(x: box.midX, y: box.maxY), end: CGPoint(x: box.midX, y: box.minY),
                               options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
        ctx.restoreGState()
    }

    /// The macOS icon in `canvas` (y up): the Big Sur grid, an 824 squircle on
    /// the 1024 canvas with a soft drop shadow and a hairline of light along
    /// the top edge, as Chronato's. At 16 px and below the mark is `small`,
    /// drawn on the pixel grid.
    static func drawIcon(_ ctx: CGContext, in canvas: CGRect, look: Look = .dark) {
        let k = canvas.width / 1024, rect = canvas.insetBy(dx: 100 * k, dy: 100 * k)
        let tile = squircle(rect, radius: rect.width * 0.225)
        ctx.saveGState()
        ctx.saveGState()
        ctx.setShadow(offset: CGSize(width: 0, height: -10 * k), blur: 24 * k, color: color(0, 0.35))
        ctx.addPath(tile)
        ctx.setFillColor(color(look.tile.1))
        ctx.fillPath()
        ctx.restoreGState()
        fill(ctx, tile, look.tile)
        // Edge light: the tile minus itself moved down 2.5 units, inside the tile.
        ctx.saveGState()
        ctx.addPath(tile)
        ctx.clip()
        let lip = CGMutablePath()
        lip.addPath(tile)
        var down = CGAffineTransform(translationX: 0, y: -2.5 * k)
        lip.addPath(tile.copy(using: &down)!)
        ctx.addPath(lip)
        ctx.setFillColor(color(0xFFFFFF, 0.16))
        ctx.fillPath(using: .evenOdd)
        ctx.restoreGState()
        let (mark, units): (BrandMark, CGFloat) = canvas.width <= 16 ? (small, 16) : (master, 64)
        let grid = canvas.width <= 16 ? canvas : rect
        var t = CGAffineTransform(translationX: grid.minX, y: grid.minY).scaledBy(x: grid.width / units, y: grid.height / units)
        fill(ctx, mark.lines.copy(using: &t)!, look.mark)
        fill(ctx, mark.dotPath.copy(using: &t)!, look.dot)
        ctx.restoreGState()
    }

    /// The icon as a square bitmap, `pixels` wide.
    static func icon(_ pixels: Int, look: Look = .dark) -> CGImage {
        let ctx = CGContext(data: nil, width: pixels, height: pixels, bitsPerComponent: 8, bytesPerRow: 0,
                            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        ctx.interpolationQuality = .high
        drawIcon(ctx, in: CGRect(x: 0, y: 0, width: pixels, height: pixels), look: look)
        return ctx.makeImage()!
    }

    /// Rounded rectangle with continuous corners, the app-icon shape: the
    /// well-known approximation of Apple's corner curve (Chronato's).
    static func squircle(_ rect: CGRect, radius r: CGFloat) -> CGPath {
        let corner: [(CGFloat, CGFloat)] = [
            (1.08849323, 0), (0.86840689, 0), (0.66993427, 0.06245183), (0.63149399, 0.07491100),
            (0.37282392, 0.16905899), (0.16906013, 0.37282401), (0.07491100, 0.63149399), (0.06245183, 0.66993427),
            (0, 0.86840689), (0, 1.08849323), (0, 1.52866483),
        ]
        // Vertex, direction back along the incoming edge, direction along the outgoing edge.
        let vertices: [(CGPoint, CGVector, CGVector)] = [
            (CGPoint(x: rect.maxX, y: rect.maxY), CGVector(dx: -1, dy: 0), CGVector(dx: 0, dy: -1)),
            (CGPoint(x: rect.maxX, y: rect.minY), CGVector(dx: 0, dy: 1), CGVector(dx: -1, dy: 0)),
            (CGPoint(x: rect.minX, y: rect.minY), CGVector(dx: 1, dy: 0), CGVector(dx: 0, dy: 1)),
            (CGPoint(x: rect.minX, y: rect.maxY), CGVector(dx: 0, dy: -1), CGVector(dx: 1, dy: 0)),
        ]
        let path = CGMutablePath()
        path.move(to: CGPoint(x: rect.minX + 1.52866483 * r, y: rect.maxY))
        for (v, e1, e2) in vertices {
            func p(_ ab: (CGFloat, CGFloat)) -> CGPoint {
                CGPoint(x: v.x + (ab.0 * e1.dx + ab.1 * e2.dx) * r, y: v.y + (ab.0 * e1.dy + ab.1 * e2.dy) * r)
            }
            path.addLine(to: p((1.52866483, 0)))
            path.addCurve(to: p(corner[2]), control1: p(corner[0]), control2: p(corner[1]))
            path.addLine(to: p(corner[3]))
            path.addCurve(to: p(corner[6]), control1: p(corner[4]), control2: p(corner[5]))
            path.addLine(to: p(corner[7]))
            path.addCurve(to: p(corner[10]), control1: p(corner[8]), control2: p(corner[9]))
        }
        path.closeSubpath()
        return path
    }
}
