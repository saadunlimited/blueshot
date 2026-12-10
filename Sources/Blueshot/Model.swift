import AppKit

// MARK: - Tools

enum Tool: Int, CaseIterable {
    case select, rectangle, ellipse, arrow, line, text, pen, highlighter, step, crop
    /// Not in the sidebar: the "tool" of a pasted picture, so the toolbar shows its border settings.
    case picture

    var title: String {
        switch self {
        case .select: "Select"
        case .rectangle: "Rectangle"
        case .ellipse: "Ellipse"
        case .arrow: "Arrow"
        case .line: "Line"
        case .text: "Text"
        case .pen: "Pen"
        case .highlighter: "Highlighter"
        case .step: "Numbered Step"
        case .crop: "Crop"
        case .picture: "Picture"
        }
    }

    /// Default key (the user can change it in Keyboard Shortcuts).
    var shortcut: String {
        switch self {
        case .select: "v"
        case .rectangle: "r"
        case .ellipse: "e"
        case .arrow: "a"
        case .line: "l"
        case .text: "t"
        case .pen: "p"
        case .highlighter: "h"
        case .step: "n"
        case .crop: "c"
        case .picture: ""
        }
    }

    var symbol: String {
        switch self {
        case .select: "cursorarrow"
        case .rectangle: "rectangle"
        case .ellipse: "circle"
        case .arrow: "arrow.up.right"
        case .line: "line.diagonal"
        case .text: "textformat"
        case .pen: "scribble"
        case .highlighter: "highlighter"
        case .step: "1.circle"
        case .crop: "crop"
        case .picture: "photo"
        }
    }

    var usesColor: Bool { self != .select && self != .crop && self != .picture }
    var usesWidth: Bool { [.rectangle, .ellipse, .arrow, .line, .pen, .highlighter, .step, .text, .picture].contains(self) }
    var usesFill: Bool { [.rectangle, .ellipse, .text].contains(self) }
    var usesBorder: Bool { self == .text || self == .picture }
    var usesFont: Bool { self == .text }
    var usesArrowHeads: Bool { self == .arrow }
    /// Rectangles and ellipses: Border shows or hides their outline (hidden only works when they have a fill).
    var usesOutline: Bool { self == .rectangle || self == .ellipse }

    var hint: String {
        switch self {
        case .select: "Click to select · drag to move · ⌫ delete · double-click text to edit · ⌘V pastes a picture"
        case .rectangle, .ellipse: "Drag to draw · ⇧ for square / circle"
        case .arrow: "Drag to draw · ⇧ snaps to 45° · the toolbar picks a head at the end, the start or both"
        case .line: "Drag to draw · ⇧ snaps to 45°"
        case .text: "Click to add a text box · drag a box to move it · click it to edit · side handles set wrap width · ↩ finish"
        case .pen: "Drag to draw"
        case .highlighter: "Drag to highlight · ⇧ for a straight line"
        case .step: "Click to drop the next number"
        case .crop: "Drag the area to keep · ↩ apply · Esc cancel"
        case .picture: "Picture: Border sets its frame colour (None = no frame) · width buttons set the thickness · corners resize (⇧ free)"
        }
    }
}

// MARK: - Style

/// How a text box sizes itself.
/// - `minSize`: the box is at least this big (from drawing it, or dragging its top/bottom edge).
///   Typing past the minimum width grows the box wider.
/// - `wrapWidth`: once you drag a side/corner handle, the width is fixed: text wraps and the box grows downward.
struct TextBox: Equatable {
    var wrapWidth: CGFloat? = nil
    var minSize: CGSize = .zero
    /// For click-made boxes: grow sideways only up to this, then wrap and grow downward.
    var maxWidth: CGFloat? = nil
    static let auto = TextBox()
    /// The width text wraps at (nil = never wraps).
    var layoutLimit: CGFloat? { wrapWidth ?? maxWidth }
}

enum TextHAlign: Int, CaseIterable { case left, center, right }

/// Which ends of an arrow get a head. `end` is where the drag finished.
enum ArrowHeads: Int, CaseIterable {
    case end, start, both
    var atStart: Bool { self != .end }
    var atEnd: Bool { self != .start }
}
enum TextVAlign: Int, CaseIterable { case top, middle, bottom }

struct Style: Equatable {
    var color: NSColor              // stroke colour; text colour for text
    var lineWidth: CGFloat          // stroke width; border width for text boxes
    var fontSize: CGFloat
    var fillColor: NSColor? = nil   // rect/ellipse fill, text-box background (nil = none)
    var borderColor: NSColor? = nil // text-box border (nil = none)
    // Text formatting (whole box)
    var bold = true
    var italic = false
    var underline = false
    var hAlign: TextHAlign = .left
    var vAlign: TextVAlign = .top
    var arrowHeads: ArrowHeads = .end
    /// Rectangles/ellipses: draw the outline. Ignored without a fill, so a shape never turns invisible.
    var outline = true

    var filled: Bool { fillColor != nil }
    var showsOutline: Bool { outline || fillColor == nil }
}

enum Palette {
    static let colors: [(name: String, color: NSColor)] = [
        ("Red", NSColor(srgbRed: 0.93, green: 0.20, blue: 0.18, alpha: 1)),
        ("Orange", NSColor(srgbRed: 1.00, green: 0.55, blue: 0.00, alpha: 1)),
        ("Yellow", NSColor(srgbRed: 1.00, green: 0.84, blue: 0.00, alpha: 1)),
        ("Green", NSColor(srgbRed: 0.18, green: 0.72, blue: 0.29, alpha: 1)),
        ("Blue", NSColor(srgbRed: 0.10, green: 0.46, blue: 0.95, alpha: 1)),
        ("Black", NSColor(srgbRed: 0.08, green: 0.08, blue: 0.08, alpha: 1)),
        ("White", NSColor(srgbRed: 1.00, green: 1.00, blue: 1.00, alpha: 1)),
    ]
    static let widths: [CGFloat] = [2, 3, 5, 8]
    static let widthNames = ["Thin", "Medium", "Thick", "Extra thick"]
    static let fontSizes: [CGFloat] = [10, 12, 14, 16, 18, 20, 24, 28, 32, 40, 48, 64, 72]
    static var red: NSColor { colors[0].color }
    static var yellow: NSColor { colors[2].color }
}

extension NSColor {
    var srgb: NSColor { usingColorSpace(.sRGB) ?? self }

    func isClose(to other: NSColor) -> Bool {
        let a = srgb, b = other.srgb
        return abs(a.redComponent - b.redComponent) < 0.01
            && abs(a.greenComponent - b.greenComponent) < 0.01
            && abs(a.blueComponent - b.blueComponent) < 0.01
            && abs(a.alphaComponent - b.alphaComponent) < 0.01
    }

    /// Black or white, whichever reads better on top of this colour.
    var contrasting: NSColor {
        let c = srgb
        let lum = 0.299 * c.redComponent + 0.587 * c.greenComponent + 0.114 * c.blueComponent
        return lum > 0.65 ? NSColor(srgbRed: 0.08, green: 0.08, blue: 0.08, alpha: 1) : .white
    }
}

// MARK: - Annotations

/// A picture pasted or dropped onto the screenshot. Compared by identity: the bitmap never changes.
final class PastedImage: Equatable {
    let cgImage: CGImage
    init(_ cgImage: CGImage) { self.cgImage = cgImage }
    static func == (a: PastedImage, b: PastedImage) -> Bool { a === b }
    var aspect: CGFloat { CGFloat(cgImage.width) / CGFloat(max(cgImage.height, 1)) }
}

enum Shape: Equatable {
    case rectangle(CGRect)
    case ellipse(CGRect)
    case line(CGPoint, CGPoint)
    case arrow(CGPoint, CGPoint)
    case pen([CGPoint])
    case highlighter([CGPoint])
    case text(CGPoint, String, TextBox)   // top-left of the text area; how the box sizes itself
    case step(CGPoint)           // centre of the bubble
    case image(CGRect, PastedImage)

    var tool: Tool {
        switch self {
        case .rectangle: .rectangle
        case .ellipse: .ellipse
        case .line: .line
        case .arrow: .arrow
        case .pen: .pen
        case .highlighter: .highlighter
        case .text: .text
        case .step: .step
        case .image: .picture
        }
    }

    func offsetBy(dx: CGFloat, dy: CGFloat) -> Shape {
        let o = { (p: CGPoint) in CGPoint(x: p.x + dx, y: p.y + dy) }
        switch self {
        case .rectangle(let r): return .rectangle(r.offsetBy(dx: dx, dy: dy))
        case .ellipse(let r): return .ellipse(r.offsetBy(dx: dx, dy: dy))
        case .line(let a, let b): return .line(o(a), o(b))
        case .arrow(let a, let b): return .arrow(o(a), o(b))
        case .pen(let pts): return .pen(pts.map(o))
        case .highlighter(let pts): return .highlighter(pts.map(o))
        case .text(let p, let s, let w): return .text(o(p), s, w)
        case .step(let p): return .step(o(p))
        case .image(let r, let img): return .image(r.offsetBy(dx: dx, dy: dy), img)
        }
    }

    var isText: Bool { if case .text = self { true } else { false } }
    var isStep: Bool { if case .step = self { true } else { false } }
    var isImage: Bool { if case .image = self { true } else { false } }
}

struct Annotation: Equatable, Identifiable {
    var id = UUID()
    var shape: Shape
    var style: Style
    /// Creation order. Steps are numbered by this, so changing layer order never renumbers them.
    var serial = Annotation.nextSerial()
    var tool: Tool { shape.tool }

    nonisolated(unsafe) private static var counter = 0
    static func nextSerial() -> Int { counter += 1; return counter }
}

enum Arrange { case front, forward, backward, back }

enum Handle: Equatable {
    case box(Int, Int)   // (-1|0|1, -1|0|1): which edges the handle drags
    case start, end
}

// MARK: - Geometry helpers

extension CGPoint {
    func distance(to p: CGPoint) -> CGFloat { hypot(p.x - x, p.y - y) }
}

enum Geometry {
    static func rect(_ a: CGPoint, _ b: CGPoint) -> CGRect {
        CGRect(x: min(a.x, b.x), y: min(a.y, b.y), width: abs(b.x - a.x), height: abs(b.y - a.y))
    }

    static func square(_ a: CGPoint, _ b: CGPoint) -> CGRect {
        let dx = b.x - a.x, dy = b.y - a.y
        let s = max(abs(dx), abs(dy))
        return rect(a, CGPoint(x: a.x + (dx < 0 ? -s : s), y: a.y + (dy < 0 ? -s : s)))
    }

    static func snap45(from a: CGPoint, to b: CGPoint) -> CGPoint {
        let len = a.distance(to: b)
        guard len > 0 else { return b }
        let step = CGFloat.pi / 4
        let angle = (atan2(b.y - a.y, b.x - a.x) / step).rounded() * step
        return CGPoint(x: a.x + cos(angle) * len, y: a.y + sin(angle) * len)
    }

    static func boxHandles(_ r: CGRect) -> [(Handle, CGPoint)] {
        var out: [(Handle, CGPoint)] = []
        for hy in -1...1 {
            for hx in -1...1 where !(hx == 0 && hy == 0) {
                let x = hx == -1 ? r.minX : (hx == 0 ? r.midX : r.maxX)
                let y = hy == -1 ? r.minY : (hy == 0 ? r.midY : r.maxY)
                out.append((.box(hx, hy), CGPoint(x: x, y: y)))
            }
        }
        return out
    }

    /// Drag the edges named by (hx, hy) of `r` to `p`. Constrained corner drags keep a square.
    static func resize(_ r: CGRect, hx: Int, hy: Int, to p: CGPoint, constrain: Bool) -> CGRect {
        if constrain && hx != 0 && hy != 0 {
            let anchor = CGPoint(x: hx == -1 ? r.maxX : r.minX, y: hy == -1 ? r.maxY : r.minY)
            return square(anchor, p)
        }
        var minX = r.minX, maxX = r.maxX, minY = r.minY, maxY = r.maxY
        if hx == -1 { minX = p.x } else if hx == 1 { maxX = p.x }
        if hy == -1 { minY = p.y } else if hy == 1 { maxY = p.y }
        return CGRect(x: minX, y: minY, width: maxX - minX, height: maxY - minY).standardized
    }
}
