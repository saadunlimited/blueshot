import AppKit

/// Draws annotations. Used by both the on-screen canvas and the exporter, so what you see is what you paste.
/// All coordinates are in image points with a top-left origin; callers must provide a flipped context
/// (and set it as the current NSGraphicsContext so text can draw).
enum Renderer {
    static let textPadding = CGSize(width: 8, height: 5)
    static let minTextWidth: CGFloat = 24
    private static let textOptions: NSString.DrawingOptions = [.usesLineFragmentOrigin, .usesFontLeading]

    static func stepRadius(_ lw: CGFloat) -> CGFloat { 9 + lw * 2 }
    static func highlighterWidth(_ lw: CGFloat) -> CGFloat { lw * 4 + 6 }
    static func arrowHeadLength(_ lw: CGFloat) -> CGFloat { max(10, lw * 3 + 8) }

    static func font(_ size: CGFloat) -> NSFont { .systemFont(ofSize: size, weight: .semibold) }

    /// The text box font: system font, bold/regular, optionally italic.
    static func font(_ s: Style) -> NSFont {
        let base = NSFont.systemFont(ofSize: s.fontSize, weight: s.bold ? .bold : .regular)
        guard s.italic else { return base }
        let d = base.fontDescriptor.withSymbolicTraits(base.fontDescriptor.symbolicTraits.union(.italic))
        return NSFont(descriptor: d, size: s.fontSize) ?? base
    }

    static func paragraph(_ s: Style) -> NSParagraphStyle {
        let p = NSMutableParagraphStyle()
        p.alignment = [.left, .center, .right][s.hAlign.rawValue] as NSTextAlignment
        return p
    }

    static func textColor(_ s: Style) -> NSColor { s.color }

    static func textAttributes(_ s: Style) -> [NSAttributedString.Key: Any] {
        var a: [NSAttributedString.Key: Any] = [
            .font: font(s), .foregroundColor: textColor(s).srgb, .paragraphStyle: paragraph(s),
        ]
        if s.underline { a[.underlineStyle] = NSUnderlineStyle.single.rawValue }
        return a
    }

    /// Text boxes with a background or border get padding around the text.
    static func hasBox(_ s: Style) -> Bool { s.fillColor != nil || s.borderColor != nil }
    static func boxPadding(_ s: Style) -> CGSize { hasBox(s) ? textPadding : .zero }
    static func borderWidth(_ s: Style) -> CGFloat { min(s.lineWidth, 6) }

    // MARK: Paths

    static func smoothPath(_ pts: [CGPoint]) -> CGPath {
        let path = CGMutablePath()
        guard let first = pts.first else { return path }
        path.move(to: first)
        if pts.count == 1 {
            path.addLine(to: CGPoint(x: first.x + 0.01, y: first.y))
        } else if pts.count == 2 {
            path.addLine(to: pts[1])
        } else {
            for i in 1..<(pts.count - 1) {
                let mid = CGPoint(x: (pts[i].x + pts[i + 1].x) / 2, y: (pts[i].y + pts[i + 1].y) / 2)
                path.addQuadCurve(to: mid, control: pts[i])
            }
            path.addLine(to: pts[pts.count - 1])
        }
        return path
    }

    static func strokePath(_ a: Annotation) -> CGPath? {
        switch a.shape {
        case .rectangle(let r): return CGPath(rect: r.standardized, transform: nil)
        case .ellipse(let r): return CGPath(ellipseIn: r.standardized, transform: nil)
        case .line(let s, let e), .arrow(let s, let e):
            let p = CGMutablePath()
            p.move(to: s)
            p.addLine(to: e)
            return p
        case .pen(let pts), .highlighter(let pts): return smoothPath(pts)
        case .text, .step, .image: return nil
        }
    }

    /// The head at `e` of an arrow from `s`. `maxHead` caps its length (half the arrow when both ends have one).
    static func arrowGeometry(_ s: CGPoint, _ e: CGPoint, lw: CGFloat, maxHead: CGFloat? = nil) -> (shaftEnd: CGPoint, head: [CGPoint])? {
        let len = s.distance(to: e)
        guard len > 0.5 else { return nil }
        let ux = (e.x - s.x) / len, uy = (e.y - s.y) / len
        let headLen = min(arrowHeadLength(lw), maxHead ?? len)
        let halfW = headLen * 0.5
        let base = CGPoint(x: e.x - ux * headLen, y: e.y - uy * headLen)
        let left = CGPoint(x: base.x - uy * halfW, y: base.y + ux * halfW)
        let right = CGPoint(x: base.x + uy * halfW, y: base.y - ux * halfW)
        let shaftEnd = CGPoint(x: e.x - ux * headLen * 0.8, y: e.y - uy * headLen * 0.8)
        return (shaftEnd, [e, left, right])
    }

    /// Height of the text itself when wrapped at `width` (nil = no wrapping).
    static func measuredText(_ str: String, _ s: Style, width: CGFloat?) -> CGSize {
        // A trailing newline leaves an empty last line (where the caret sits). Some macOS versions count it in the
        // bounding rect and some don't, so put an invisible zero-width character on it: always exactly one line.
        let measuredString = str.isEmpty ? " " : str.hasSuffix("\n") ? str + "\u{200B}" : str
        let attr = NSAttributedString(string: measuredString, attributes: textAttributes(s))
        let limit = CGSize(width: width ?? .greatestFiniteMagnitude, height: .greatestFiniteMagnitude)
        let measured = attr.boundingRect(with: limit, options: textOptions).size
        return CGSize(width: ceil(measured.width), height: ceil(measured.height))
    }

    /// Size of the text area (no padding). Width: the wrap width if set, else the text's natural width
    /// but at least the box's minimum width. Height: what the text needs, but at least the minimum height.
    static func textSize(_ str: String, _ s: Style, box: TextBox = .auto) -> CGSize {
        let m = measuredText(str, s, width: box.layoutLimit)
        let w = box.wrapWidth ?? max(m.width, box.minSize.width)
        return CGSize(width: w, height: max(m.height, box.minSize.height))
    }

    /// How far the text sits below the top of its area: 0 for top, half the spare height for middle,
    /// all of it for bottom (spare height exists when a box was made taller than its text).
    static func verticalOffset(_ str: String, _ s: Style, box: TextBox) -> CGFloat {
        let spare = textSize(str, s, box: box).height - measuredText(str, s, width: box.layoutLimit).height
        // Whole points, exactly like the text editor's inset, so text doesn't shift when you finish typing.
        return (max(0, spare) * [0, 0.5, 1][s.vAlign.rawValue]).rounded(.down)
    }

    /// The text box: text area plus padding (when it has a background or border).
    static func textBounds(_ origin: CGPoint, _ str: String, _ s: Style, box: TextBox = .auto) -> CGRect {
        let pad = boxPadding(s)
        return CGRect(origin: origin, size: textSize(str, s, box: box)).insetBy(dx: -pad.width, dy: -pad.height)
    }

    /// Resize a text box by one of its 8 handles. Side/corner handles set a fixed wrap width (text reflows
    /// and the box grows downward); top/bottom handles set the minimum height. Width never drops below
    /// `minTextWidth`, height never below what the text needs. The edge opposite the handle stays put.
    static func resizedTextBox(origin o: CGPoint, _ str: String, _ s: Style, box: TextBox,
                               hx: Int, hy: Int, to p: CGPoint, constrain: Bool) -> (CGPoint, TextBox) {
        let pad = boxPadding(s)
        let b = textBounds(o, str, s, box: box)
        // Move only the dragged edges; the opposite edges stay anchored (no flipping past them).
        var minX = b.minX, maxX = b.maxX, minY = b.minY, maxY = b.maxY
        if hx == -1 { minX = min(p.x, maxX) } else if hx == 1 { maxX = max(p.x, minX) }
        if hy == -1 { minY = min(p.y, maxY) } else if hy == 1 { maxY = max(p.y, minY) }
        if constrain && hx != 0 && hy != 0 {   // ⇧ on a corner keeps the box's proportions
            let k = max((maxX - minX) / b.width, (maxY - minY) / b.height)
            if hx == -1 { minX = maxX - b.width * k } else { maxX = minX + b.width * k }
            if hy == -1 { minY = maxY - b.height * k } else { maxY = minY + b.height * k }
        }
        var out = box
        if hx != 0 {
            let w = max(minTextWidth, (maxX - minX) - pad.width * 2)
            out.wrapWidth = w
            out.minSize.width = w
        }
        let needed = measuredText(str, s, width: out.layoutLimit).height
        if hy != 0 {
            out.minSize.height = max(needed, (maxY - minY) - pad.height * 2)
        }
        let size = textSize(str, s, box: out)
        if hx == -1 { minX = maxX - (size.width + pad.width * 2) }
        if hy == -1 { minY = maxY - (size.height + pad.height * 2) }
        return (CGPoint(x: minX + pad.width, y: minY + pad.height), out)
    }

    /// Background + border of a text box (the text itself is drawn separately).
    static func drawTextBox(_ box: CGRect, _ s: Style, in ctx: CGContext) {
        let path = CGPath(roundedRect: box, cornerWidth: 5, cornerHeight: 5, transform: nil)
        if let fill = s.fillColor {
            ctx.setFillColor(fill.srgb.cgColor)
            ctx.addPath(path)
            ctx.fillPath()
        }
        if let border = s.borderColor {
            let w = borderWidth(s)
            ctx.setStrokeColor(border.srgb.cgColor)
            ctx.setLineWidth(w)
            ctx.addPath(CGPath(roundedRect: box.insetBy(dx: w / 2, dy: w / 2), cornerWidth: 5, cornerHeight: 5, transform: nil))
            ctx.strokePath()
        }
    }

    static func stepRect(_ c: CGPoint, _ lw: CGFloat) -> CGRect {
        let r = stepRadius(lw)
        return CGRect(x: c.x - r, y: c.y - r, width: r * 2, height: r * 2)
    }

    // MARK: Bounds & hit testing

    static func bounds(_ a: Annotation) -> CGRect {
        let lw = a.style.lineWidth
        switch a.shape {
        case .text(let o, let str, let box): return textBounds(o, str, a.style, box: box)
        case .step(let c): return stepRect(c, lw)
        case .image(let r, _): return r.standardized.insetBy(dx: -pictureBorder(a.style), dy: -pictureBorder(a.style))
        case .arrow(let s, let e):
            let pad = arrowHeadLength(lw) * 0.6
            return Geometry.rect(s, e).insetBy(dx: -pad, dy: -pad)
        case .highlighter(let pts):
            return smoothPath(pts).boundingBoxOfPath.insetBy(dx: -highlighterWidth(lw) / 2, dy: -highlighterWidth(lw) / 2)
        default:
            return (strokePath(a)?.boundingBoxOfPath ?? .zero).insetBy(dx: -lw / 2 - 1, dy: -lw / 2 - 1)
        }
    }

    static func hitTest(_ a: Annotation, _ p: CGPoint, tolerance t: CGFloat) -> Bool {
        switch a.shape {
        case .text, .step, .image:
            return bounds(a).insetBy(dx: -t, dy: -t).contains(p)
        case .rectangle(let r) where a.style.filled:
            return r.standardized.insetBy(dx: -t, dy: -t).contains(p)
        case .ellipse(let r) where a.style.filled:
            return CGPath(ellipseIn: r.standardized.insetBy(dx: -t, dy: -t), transform: nil).contains(p)
        default:
            guard let path = strokePath(a) else { return false }
            let w = (a.tool == .highlighter ? highlighterWidth(a.style.lineWidth) : a.style.lineWidth) + t * 2
            return path.copy(strokingWithWidth: w, lineCap: .round, lineJoin: .round, miterLimit: 10).contains(p)
        }
    }

    static func handles(_ a: Annotation) -> [(Handle, CGPoint)] {
        switch a.shape {
        case .rectangle(let r), .ellipse(let r), .image(let r, _): return Geometry.boxHandles(r.standardized)
        case .line(let s, let e), .arrow(let s, let e): return [(.start, s), (.end, e)]
        case .text: return Geometry.boxHandles(bounds(a))
        default: return []
        }
    }

    static func resized(_ original: Annotation, handle: Handle, to p: CGPoint, constrain: Bool) -> Annotation {
        var a = original
        switch (original.shape, handle) {
        case (.rectangle(let r), .box(let hx, let hy)):
            a.shape = .rectangle(Geometry.resize(r.standardized, hx: hx, hy: hy, to: p, constrain: constrain))
        case (.ellipse(let r), .box(let hx, let hy)):
            a.shape = .ellipse(Geometry.resize(r.standardized, hx: hx, hy: hy, to: p, constrain: constrain))
        case (.line(_, let e), .start):
            a.shape = .line(constrain ? Geometry.snap45(from: e, to: p) : p, e)
        case (.line(let s, _), .end):
            a.shape = .line(s, constrain ? Geometry.snap45(from: s, to: p) : p)
        case (.text(let o, let str, let box), .box(let hx, let hy)):
            let (no, nb) = resizedTextBox(origin: o, str, original.style, box: box, hx: hx, hy: hy, to: p, constrain: constrain)
            a.shape = .text(no, str, nb)
        case (.image(let r, let img), .box(let hx, let hy)):
            a.shape = .image(resizedImageRect(r.standardized, aspect: img.aspect, hx: hx, hy: hy, to: p, free: constrain), img)
        case (.arrow(_, let e), .start):
            a.shape = .arrow(constrain ? Geometry.snap45(from: e, to: p) : p, e)
        case (.arrow(let s, _), .end):
            a.shape = .arrow(s, constrain ? Geometry.snap45(from: s, to: p) : p)
        default:
            break
        }
        return a
    }

    /// A pasted picture's frame thickness (drawn outside the picture, so nothing in it is covered).
    static func pictureBorder(_ s: Style) -> CGFloat { s.borderColor == nil ? 0 : s.lineWidth }

    /// Pictures: corner handles keep the proportions (⇧ frees them), side handles stretch one way.
    static func resizedImageRect(_ r: CGRect, aspect: CGFloat, hx: Int, hy: Int, to p: CGPoint, free: Bool) -> CGRect {
        let minSide: CGFloat = 8
        guard hx != 0 && hy != 0 && !free else {
            var out = Geometry.resize(r, hx: hx, hy: hy, to: p, constrain: false)
            out.size.width = max(out.width, minSide); out.size.height = max(out.height, minSide)
            return out
        }
        let anchor = CGPoint(x: hx == -1 ? r.maxX : r.minX, y: hy == -1 ? r.maxY : r.minY)
        let dx = (p.x - anchor.x) * CGFloat(hx), dy = (p.y - anchor.y) * CGFloat(hy)   // > 0 = growing outward
        var w = max(dx, dy * aspect, minSide * max(aspect, 1))
        var h = w / aspect
        if h < minSide { h = minSide; w = h * aspect }
        return CGRect(x: hx == -1 ? anchor.x - w : anchor.x, y: hy == -1 ? anchor.y - h : anchor.y, width: w, height: h)
    }

    // MARK: Drawing

    static func draw(_ a: Annotation, stepNumber: Int, in ctx: CGContext) {
        let s = a.style
        let color = s.color.srgb.cgColor
        ctx.saveGState()
        defer { ctx.restoreGState() }
        ctx.setLineWidth(s.lineWidth)
        ctx.setStrokeColor(color)
        ctx.setFillColor(color)
        ctx.setLineCap(.round)
        ctx.setLineJoin(.round)

        switch a.shape {
        case .rectangle(let r):
            let rr = r.standardized
            if let f = s.fillColor { ctx.setFillColor(f.srgb.cgColor); ctx.fill(rr) }
            ctx.setLineJoin(.miter)
            if s.showsOutline { ctx.stroke(rr) }

        case .ellipse(let r):
            let rr = r.standardized
            if let f = s.fillColor { ctx.setFillColor(f.srgb.cgColor); ctx.fillEllipse(in: rr) }
            if s.showsOutline { ctx.strokeEllipse(in: rr) }

        case .line(let p0, let p1):
            ctx.move(to: p0)
            ctx.addLine(to: p1)
            ctx.strokePath()

        case .arrow(let p0, let p1):
            let len = p0.distance(to: p1)
            guard len > 0.5 else { return }
            let heads = s.arrowHeads
            let count = CGFloat(heads == .both ? 2 : 1)
            let maxHead = len / count
            let endHead = heads.atEnd ? arrowGeometry(p0, p1, lw: s.lineWidth, maxHead: maxHead) : nil
            let startHead = heads.atStart ? arrowGeometry(p1, p0, lw: s.lineWidth, maxHead: maxHead) : nil
            let a = startHead?.shaftEnd ?? p0, b = endHead?.shaftEnd ?? p1
            if a.distance(to: b) > 0.5 && len > arrowHeadLength(s.lineWidth) * count {
                ctx.setLineCap(.butt)
                ctx.move(to: a)
                ctx.addLine(to: b)
                ctx.strokePath()
                // Round a bare end without rounding the ends hidden in a head.
                let r = s.lineWidth / 2
                for (p, head) in [(p0, startHead), (p1, endHead)] where head == nil {
                    ctx.fillEllipse(in: CGRect(x: p.x - r, y: p.y - r, width: r * 2, height: r * 2))
                }
            }
            ctx.setLineJoin(.miter)
            ctx.setLineWidth(1)
            for g in [startHead, endHead].compactMap({ $0 }) {
                ctx.move(to: g.head[0])
                ctx.addLine(to: g.head[1])
                ctx.addLine(to: g.head[2])
                ctx.closePath()
                ctx.drawPath(using: .fillStroke)
            }

        case .pen(let pts):
            ctx.addPath(smoothPath(pts))
            ctx.strokePath()

        case .highlighter(let pts):
            ctx.setBlendMode(.multiply)
            ctx.setStrokeColor(s.color.srgb.withAlphaComponent(0.45).cgColor)
            ctx.setLineWidth(highlighterWidth(s.lineWidth))
            ctx.addPath(smoothPath(pts))
            ctx.strokePath()

        case .text(let o, let str, let box):
            drawTextBox(textBounds(o, str, s, box: box), s, in: ctx)
            let size = textSize(str, s, box: box)
            let dy = verticalOffset(str, s, box: box)
            NSAttributedString(string: str, attributes: textAttributes(s))
                .draw(with: CGRect(x: o.x, y: o.y + dy, width: box.wrapWidth ?? size.width + 1,
                                   height: size.height + font(s).pointSize * 2),   // real height: no infinite layout rects
                      options: textOptions)

        case .image(let r, let img):
            let rr = r.standardized
            ctx.interpolationQuality = .high
            ctx.translateBy(x: rr.minX, y: rr.maxY)     // our context is flipped; CGImage draws bottom-up
            ctx.scaleBy(x: 1, y: -1)
            ctx.draw(img.cgImage, in: CGRect(origin: .zero, size: rr.size))
            if let border = s.borderColor {
                let w = pictureBorder(s)
                ctx.setStrokeColor(border.srgb.cgColor)
                ctx.setLineWidth(w)
                ctx.setLineJoin(.miter)
                ctx.stroke(CGRect(origin: .zero, size: rr.size).insetBy(dx: -w / 2, dy: -w / 2))
            }

        case .step(let c):
            let rect = stepRect(c, s.lineWidth)
            ctx.fillEllipse(in: rect)
            ctx.setStrokeColor(NSColor.white.cgColor)
            ctx.setLineWidth(2)
            ctx.strokeEllipse(in: rect.insetBy(dx: 1, dy: 1))
            let f = NSFont.systemFont(ofSize: stepRadius(s.lineWidth) * 1.05, weight: .bold)
            let label = NSAttributedString(string: "\(stepNumber)", attributes: [
                .font: f, .foregroundColor: s.color.contrasting.srgb,
            ])
            let w = label.size().width
            // Centre the digits' cap height on the bubble centre.
            label.draw(at: CGPoint(x: c.x - w / 2, y: c.y + f.capHeight / 2 - f.ascender))
        }
    }

    static func drawAll(_ annotations: [Annotation], numbers: [UUID: Int], in ctx: CGContext,
                        skipping skip: UUID? = nil, clip: CGRect? = nil) {
        for a in annotations where a.id != skip {
            if let clip, !bounds(a).intersects(clip) { continue }
            draw(a, stepNumber: numbers[a.id] ?? 1, in: ctx)
        }
    }
}
