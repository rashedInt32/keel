import AppKit
import CoreText

// Draws one grid row into a bitmap. Each row is drawn once and then reused
// until its cells change, so scrolling only moves finished images.
final class Rasterizer {
    let scale: CGFloat
    let font: CTFont
    let bold: CTFont
    let italic: CTFont
    let boldItalic: CTFont
    let cellW: CGFloat
    let cellH: CGFloat
    let baseY: CGFloat  // baseline, measured up from the cell's bottom edge
    let fontFamily: String
    let ligatures: Bool
    private let cs = CGColorSpace(name: CGColorSpace.sRGB)!
    private unowned let model: Model
    private var colorCache: [Int: CGColor] = [:]
    var count = 0
    let glass: Bool  // the window background is see-through (vim.g.keel_opacity below 1)

    // `linespace` is nvim's option: extra points between lines.
    init(model: Model, spec: FontSpec, linespace: CGFloat, ligatures: Bool, scale: CGFloat, glass: Bool = false) {
        self.model = model
        self.scale = scale
        self.ligatures = ligatures
        self.glass = glass
        let plain = CTFontCreateWithName(spec.name as CFString, spec.size, nil)
        func variant(_ extra: CTFontSymbolicTraits) -> CTFont {
            var t = extra
            if spec.bold { t.insert(.traitBold) }
            if spec.italic { t.insert(.traitItalic) }
            var v = t.isEmpty ? plain : (CTFontCreateCopyWithSymbolicTraits(plain, 0, nil, t, t) ?? plain)
            if !ligatures {
                // JetBrains Mono builds its ligatures with `calt`, so both features go off.
                let off: [[CFString: Any]] = [
                    [kCTFontOpenTypeFeatureTag: "calt", kCTFontOpenTypeFeatureValue: 0],
                    [kCTFontOpenTypeFeatureTag: "liga", kCTFontOpenTypeFeatureValue: 0],
                ]
                let d = CTFontDescriptorCreateWithAttributes([kCTFontFeatureSettingsAttribute: off] as CFDictionary)
                v = CTFontCreateCopyWithAttributes(v, 0, nil, d)
            }
            return v
        }
        let f = variant([])
        font = f
        fontFamily = CTFontCopyFamilyName(f) as String
        bold = variant(.traitBold)
        italic = variant(.traitItalic)
        boldItalic = variant([.traitBold, .traitItalic])

        var ch: [UniChar] = [77]
        var gl: [CGGlyph] = [0]
        CTFontGetGlyphsForCharacters(f, &ch, &gl, 1)
        var adv = CGSize.zero
        CTFontGetAdvancesForGlyphs(f, .horizontal, &gl, &adv, 1)
        cellW = max(1, (adv.width * scale).rounded() / scale)

        let asc = CTFontGetAscent(f), desc = CTFontGetDescent(f), lead = CTFontGetLeading(f)
        let natural = asc + desc + lead
        // Whole points. JetBrainsMono 20 with linespace 2 gives 28, the same cell Rex uses.
        cellH = max(4, (natural + linespace).rounded())
        let extra = cellH - natural
        baseY = ((extra / 2 + desc + lead / 2) * scale).rounded() / scale
    }

    func cg(_ rgb: Int) -> CGColor {
        if let c = colorCache[rgb] { return c }
        let c = CGColor(colorSpace: cs, components: [
            CGFloat((rgb >> 16) & 0xff) / 255, CGFloat((rgb >> 8) & 0xff) / 255, CGFloat(rgb & 0xff) / 255, 1,
        ])!
        colorCache[rgb] = c
        return c
    }

    struct Paint {
        var fg: Int
        var bg: Int
        var sp: Int
        var hl: HL
    }

    func paint(_ id: Int) -> Paint {
        let h = id == 0 ? HL() : (model.hls[id] ?? HL())
        var fg = h.fg ?? model.defFg
        var bg = h.bg ?? model.defBg
        if h.reverse { swap(&fg, &bg) }
        return Paint(fg: fg, bg: bg, sp: h.sp ?? fg, hl: h)
    }

    // Columns that need drawing. Trailing cells that look like plain background are skipped.
    func usedCols(_ row: [Cell]) -> Int {
        var n = row.count
        var lastHl = -1
        var lastBlank = false
        while n > 0 {
            let c = row[n - 1]
            if c.text != " " { break }
            if c.hl != lastHl {
                lastHl = c.hl
                if c.hl == 0 { lastBlank = true }
                else {
                    let p = paint(c.hl)
                    lastBlank = p.bg == model.defBg && !p.hl.underline && !p.hl.undercurl && !p.hl.strike
                }
            }
            if !lastBlank { break }
            n -= 1
        }
        // One spare column: icon glyphs are often wider than their cell.
        if n > 0 && n < row.count { n += 1 }
        return n
    }

    // winblend and pumblend arrive as `blend` on a float's highlights.
    func blend(_ id: Int) -> Int { id == 0 ? 0 : (model.hls[id]?.blend ?? 0) }

    func hasBlend(_ row: [Cell]) -> Bool {
        var last = -1
        for c in row where c.hl != last {
            last = c.hl
            if blend(c.hl) > 0 { return true }
        }
        return false
    }

    func hash(_ row: [Cell], _ used: Int, _ translucent: Bool = false) -> Int {
        var h = Hasher()
        h.combine(model.epoch)
        h.combine(used)
        h.combine(translucent)
        for i in 0..<used {
            h.combine(row[i].text)
            h.combine(row[i].hl)
        }
        return h.finalize()
    }

    private func context(cols: Int, alpha: Bool = false) -> CGContext? {
        let wpx = Int((CGFloat(cols) * cellW * scale).rounded())
        let hpx = Int((cellH * scale).rounded())
        guard wpx > 0, hpx > 0, let ctx = CGContext(
            data: nil, width: wpx, height: hpx, bitsPerComponent: 8, bytesPerRow: 0, space: cs,
            bitmapInfo: (alpha ? CGImageAlphaInfo.premultipliedFirst : CGImageAlphaInfo.noneSkipFirst).rawValue
                | CGBitmapInfo.byteOrder32Little.rawValue
        ) else { return nil }
        ctx.scaleBy(x: scale, y: scale)
        ctx.setShouldSmoothFonts(false)
        ctx.textMatrix = .identity
        return ctx
    }

    // `translucent`: a blended float row. Each background lets `blend` percent through;
    // the text stays solid, as in nvim's own compositor.
    // With `glass` on, cells in the default background stay clear, so the window's
    // see-through background shows. Every other background is drawn as usual.
    func image(_ row: [Cell], _ used: Int, translucent: Bool = false) -> CGImage? {
        guard let ctx = context(cols: used, alpha: translucent || glass) else { return nil }
        count += 1
        if !translucent && !glass {
            ctx.setFillColor(cg(model.defBg))
            ctx.fill(CGRect(x: 0, y: 0, width: CGFloat(used) * cellW, height: cellH))
        }
        var c = 0
        while c < used {
            let hl = row[c].hl
            var e = c + 1
            while e < used && row[e].hl == hl { e += 1 }
            let a = translucent ? CGFloat(100 - blend(hl)) / 100 : 1
            drawRun(ctx, row, c, e, paint(hl), originCol: 0, forceBg: translucent, bgAlpha: a)
            c = e
        }
        return ctx.makeImage()
    }

    // The block cursor: one cell redrawn in the cursor's colours.
    // `wide` is true on a double-width character; the image then spans two cells.
    func cursorImage(_ cell: Cell, wide: Bool, fg: Int, bg: Int) -> CGImage? {
        let n = wide ? 2 : 1
        guard let ctx = context(cols: n) else { return nil }
        var p = paint(cell.hl)
        p.fg = fg
        p.bg = bg
        p.sp = fg
        ctx.setFillColor(cg(bg))
        ctx.fill(CGRect(x: 0, y: 0, width: CGFloat(n) * cellW, height: cellH))
        let cells = wide ? [cell, Cell(text: "", hl: cell.hl)] : [cell]
        drawRun(ctx, cells, 0, n, p, originCol: 0, forceBg: true)
        return ctx.makeImage()
    }

    private func drawRun(
        _ ctx: CGContext, _ row: [Cell], _ c: Int, _ e: Int, _ p: Paint, originCol: Int, forceBg: Bool = false, bgAlpha: CGFloat = 1
    ) {
        let x0 = CGFloat(c - originCol) * cellW
        let w = CGFloat(e - c) * cellW
        if forceBg || p.bg != model.defBg {
            ctx.setFillColor(bgAlpha < 1 ? (cg(p.bg).copy(alpha: bgAlpha) ?? cg(p.bg)) : cg(p.bg))
            ctx.fill(CGRect(x: x0, y: 0, width: w, height: cellH))
        }

        var s = ""
        var map: [Int] = []  // utf16 offset -> column
        var wide = Set<Int>()
        var ink = false
        for i in c..<e {
            let t = row[i].text
            if t.isEmpty { continue }
            if i + 1 < row.count && row[i + 1].text.isEmpty { wide.insert(i) }
            if t == " " {
                s += " "
                map.append(i)
                continue
            }
            let sc = t.unicodeScalars
            if let u = sc.first, sc.index(after: sc.startIndex) == sc.endIndex,
               (u.value >= 0x2500 && u.value <= 0x259f) || (u.value >= 0xe0b0 && u.value <= 0xe0bf),
               sprite(ctx, u.value, x: CGFloat(i - originCol) * cellW, fg: p.fg) {
                s += " "
                map.append(i)
                continue
            }
            ink = true
            s += t
            for _ in 0..<t.utf16.count { map.append(i) }
        }

        if ink {
            let f = p.hl.bold ? (p.hl.italic ? boldItalic : bold) : (p.hl.italic ? italic : font)
            var attrs: [NSAttributedString.Key: Any] = [NSAttributedString.Key(kCTFontAttributeName as String): f]
            if !ligatures { attrs[NSAttributedString.Key(kCTLigatureAttributeName as String)] = 0 }
            let line = CTLineCreateWithAttributedString(NSAttributedString(string: s, attributes: attrs))
            ctx.setFillColor(cg(p.fg))
            struct Piece {
                var font: CTFont
                var glyphs: [CGGlyph]
                var pos: [CGPoint]
                var cols: [Int]
            }
            var pieces: [Piece] = []
            var firstX: [Int: CGFloat] = [:]
            var width: [Int: CGFloat] = [:]
            for run in CTLineGetGlyphRuns(line) as! [CTRun] {
                let n = CTRunGetGlyphCount(run)
                if n == 0 { continue }
                var glyphs = [CGGlyph](repeating: 0, count: n)
                var pos = [CGPoint](repeating: .zero, count: n)
                var adv = [CGSize](repeating: .zero, count: n)
                var idx = [CFIndex](repeating: 0, count: n)
                CTRunGetGlyphs(run, CFRangeMake(0, 0), &glyphs)
                CTRunGetPositions(run, CFRangeMake(0, 0), &pos)
                CTRunGetAdvances(run, CFRangeMake(0, 0), &adv)
                CTRunGetStringIndices(run, CFRangeMake(0, 0), &idx)
                let ra = CTRunGetAttributes(run) as NSDictionary
                let rf = ra[kCTFontAttributeName as String] as! CTFont
                var cols = [Int](repeating: 0, count: n)
                for i in 0..<n {
                    let col = idx[i] >= 0 && idx[i] < map.count ? map[idx[i]] : e - 1
                    cols[i] = col
                    firstX[col] = min(firstX[col] ?? pos[i].x, pos[i].x)
                    width[col, default: 0] += adv[i].width
                }
                pieces.append(Piece(font: rf, glyphs: glyphs, pos: pos, cols: cols))
            }
            for var pc in pieces {
                for i in 0..<pc.glyphs.count {
                    let col = pc.cols[i]
                    // Pin every glyph to its own cell. Fallback fonts have other advances,
                    // so a glyph narrower than its cell (or its two cells) sits in the middle.
                    let span = (wide.contains(col) ? 2 : 1) * cellW
                    let slack = max(0, span - (width[col] ?? span)) / 2
                    let dx = (slack * scale).rounded() / scale
                    pc.pos[i] = CGPoint(
                        x: CGFloat(col - originCol) * cellW + dx + (pc.pos[i].x - (firstX[col] ?? 0)), y: baseY + pc.pos[i].y)
                }
                CTFontDrawGlyphs(pc.font, pc.glyphs, pc.pos, pc.glyphs.count, ctx)
            }
        }

        if p.hl.underline {
            ctx.setFillColor(cg(p.sp))
            ctx.fill(CGRect(x: x0, y: max(0, baseY - 2.5), width: w, height: 1))
        }
        if p.hl.undercurl {
            ctx.setStrokeColor(cg(p.sp))
            ctx.setLineWidth(1)
            let yb = max(1.5, baseY - 3)
            let half = cellW / 2
            var x = x0
            var up = true
            ctx.move(to: CGPoint(x: x, y: yb))
            while x < x0 + w - 0.01 {
                ctx.addQuadCurve(to: CGPoint(x: x + half, y: yb), control: CGPoint(x: x + half / 2, y: yb + (up ? 2 : -2)))
                x += half
                up.toggle()
            }
            ctx.strokePath()
        }
        if p.hl.strike {
            ctx.setFillColor(cg(p.fg))
            ctx.fill(CGRect(x: x0, y: baseY + CTFontGetXHeight(font) / 2, width: w, height: 1))
        }
    }

    // Box, block and powerline shapes drawn by hand, so they always fill the cell.
    // Font glyphs for these leave gaps when the cell is taller than the font's line.
    private func sprite(_ ctx: CGContext, _ code: UInt32, x: CGFloat, fg: Int) -> Bool {
        let W = cellW, H = cellH
        let t = max(1 / scale, (1.0 * scale).rounded() / scale)
        let cx = x + ((W - t) / 2 * scale).rounded() / scale
        let cy = ((H - t) / 2 * scale).rounded() / scale
        ctx.setFillColor(cg(fg))
        func hl(_ a: CGFloat, _ b: CGFloat, _ th: CGFloat = 0) {
            let k = th > 0 ? th : t
            ctx.fill(CGRect(x: a, y: cy - (k - t) / 2, width: b - a, height: k))
        }
        func vl(_ a: CGFloat, _ b: CGFloat, _ th: CGFloat = 0) {
            let k = th > 0 ? th : t
            ctx.fill(CGRect(x: cx - (k - t) / 2, y: a, width: k, height: b - a))
        }
        func tri(_ a: CGPoint, _ b: CGPoint, _ c: CGPoint) {
            ctx.move(to: a)
            ctx.addLine(to: b)
            ctx.addLine(to: c)
            ctx.closePath()
            ctx.fillPath()
        }
        func round(_ fromY: CGFloat, _ dirX: CGFloat) {
            let mx = cx + t / 2, my = cy + t / 2, r = W / 2
            let sy: CGFloat = fromY < my ? -1 : 1
            ctx.setStrokeColor(cg(fg))
            ctx.setLineWidth(t)
            ctx.move(to: CGPoint(x: mx, y: fromY))
            ctx.addLine(to: CGPoint(x: mx, y: my + sy * r))
            // A true quarter circle of radius r, so a rounded float can be cut to match it.
            ctx.addArc(tangent1End: CGPoint(x: mx, y: my), tangent2End: CGPoint(x: mx + dirX * r, y: my), radius: r)
            ctx.addLine(to: CGPoint(x: dirX > 0 ? x + W : x, y: my))
            ctx.strokePath()
        }
        switch code {
        case 0x2500: hl(x, x + W)
        case 0x2501: hl(x, x + W, 2 * t)
        case 0x2502: vl(0, H)
        case 0x2503: vl(0, H, 2 * t)
        case 0x250c: hl(cx, x + W); vl(0, cy + t)
        case 0x2510: hl(x, cx + t); vl(0, cy + t)
        case 0x2514: hl(cx, x + W); vl(cy, H)
        case 0x2518: hl(x, cx + t); vl(cy, H)
        case 0x251c: vl(0, H); hl(cx, x + W)
        case 0x2524: vl(0, H); hl(x, cx + t)
        case 0x252c: hl(x, x + W); vl(0, cy + t)
        case 0x2534: hl(x, x + W); vl(cy, H)
        case 0x253c: hl(x, x + W); vl(0, H)
        case 0x256d: round(0, 1)
        case 0x256e: round(0, -1)
        case 0x256f: round(H, -1)
        case 0x2570: round(H, 1)
        case 0x2580: ctx.fill(CGRect(x: x, y: H / 2, width: W, height: H / 2))
        case 0x2581...0x2587: ctx.fill(CGRect(x: x, y: 0, width: W, height: H * CGFloat(code - 0x2580) / 8))
        case 0x2588: ctx.fill(CGRect(x: x, y: 0, width: W, height: H))
        case 0x2589...0x258f: ctx.fill(CGRect(x: x, y: 0, width: W * CGFloat(0x2590 - code) / 8, height: H))
        case 0x2590: ctx.fill(CGRect(x: x + W / 2, y: 0, width: W / 2, height: H))
        case 0x2594: ctx.fill(CGRect(x: x, y: H * 7 / 8, width: W, height: H / 8))
        case 0x2595: ctx.fill(CGRect(x: x + W * 7 / 8, y: 0, width: W / 8, height: H))
        case 0xe0b0: tri(CGPoint(x: x, y: 0), CGPoint(x: x + W, y: H / 2), CGPoint(x: x, y: H))
        case 0xe0b2: tri(CGPoint(x: x + W, y: 0), CGPoint(x: x, y: H / 2), CGPoint(x: x + W, y: H))
        case 0xe0b4:
            ctx.saveGState()
            ctx.clip(to: CGRect(x: x, y: 0, width: W, height: H))
            ctx.fillEllipse(in: CGRect(x: x - W, y: 0, width: 2 * W, height: H))
            ctx.restoreGState()
        case 0xe0b6:
            ctx.saveGState()
            ctx.clip(to: CGRect(x: x, y: 0, width: W, height: H))
            ctx.fillEllipse(in: CGRect(x: x, y: 0, width: 2 * W, height: H))
            ctx.restoreGState()
        case 0xe0b8: tri(CGPoint(x: x, y: 0), CGPoint(x: x + W, y: 0), CGPoint(x: x, y: H))
        case 0xe0ba: tri(CGPoint(x: x, y: 0), CGPoint(x: x + W, y: 0), CGPoint(x: x + W, y: H))
        case 0xe0bc: tri(CGPoint(x: x, y: H), CGPoint(x: x + W, y: H), CGPoint(x: x, y: 0))
        case 0xe0be: tri(CGPoint(x: x, y: H), CGPoint(x: x + W, y: H), CGPoint(x: x + W, y: 0))
        default: return false
        }
        return true
    }
}
