import AppKit
import Carbon.HIToolbox
import UniformTypeIdentifiers

@MainActor
protocol CanvasViewDelegate: AnyObject {
    func canvasStyle(for tool: Tool) -> Style
    func canvasStateChanged()          // selection, tool, crop or editing state changed (toolbar refresh)
    func canvasDocumentChanged()       // the document was modified
    func canvasRequestCopy()
    func canvasRequestCopyAndClose()
    func canvasRequestClose()
    func canvasPickColor(index: Int)   // number keys 1–7
}

/// The drawing surface. Frame = image size in points; the enclosing scroll view handles zoom.
@MainActor
final class CanvasView: NSView, NSTextViewDelegate, NSMenuItemValidation {
    let doc: EditorDocument
    weak var delegate: CanvasViewDelegate?

    private(set) var tool: Tool = .rectangle
    /// Everything selected (drag a marquee or ⇧-click to select several).
    private(set) var selectedIDs: Set<UUID> = [] {
        didSet { if oldValue != selectedIDs { needsDisplay = true; delegate?.canvasStateChanged() } }
    }
    /// The selected element when exactly one is selected (it gets resize handles).
    private(set) var selectedID: UUID? {
        get { selectedIDs.count == 1 ? selectedIDs.first : nil }
        set { selectedIDs = newValue.map { [$0] } ?? [] }
    }
    /// The marquee being dragged out with the select tool.
    private(set) var marquee: CGRect?
    private(set) var cropRect: CGRect?
    private var toolBeforeCrop: Tool = .rectangle
    private var draft: Annotation?

    private enum Drag {
        case none
        case drawing(start: CGPoint)
        case freehand
        case moving(start: CGPoint, original: Annotation, before: EditorDocument.Snapshot, isNew: Bool)
        case movingMany(start: CGPoint, originals: [Annotation], before: EditorDocument.Snapshot)
        case marquee(start: CGPoint, base: Set<UUID>)                 // select tool: dragging a selection rectangle
        case resizing(handle: Handle, original: Annotation, before: EditorDocument.Snapshot)
        case cropNew(start: CGPoint)
        case cropMove(start: CGPoint, original: CGRect)
        case cropResize(handle: Handle, original: CGRect)
        case textBoxNew(start: CGPoint)                          // text tool: dragging out a new box
        case resizingEdit(handle: Handle, original: Annotation)  // resizing the box being typed in
    }
    private var textBoxDraft: CGRect?
    private var drag: Drag = .none
    /// Text box pressed with the text tool: edit it on mouse-up unless it was dragged.
    private var pendingEditID: UUID?

    // Inline text editing
    private(set) var textView: NSTextView?
    private var editingID: UUID?
    private var editingOrigin: CGPoint = .zero
    private(set) var editingStyle: Style?

    init(doc: EditorDocument) {
        self.doc = doc
        super.init(frame: CGRect(origin: .zero, size: doc.size))
        registerForDraggedTypes([.fileURL, .png, .tiff, .URL])
    }

    required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    var magnification: CGFloat { enclosingScrollView?.magnification ?? 1 }
    var selectedAnnotation: Annotation? { doc.annotation(id: selectedID) }
    /// Selected elements in layer order (bottom first).
    var selectedIDsForTesting: Set<UUID> { get { selectedIDs } set { selectedIDs = newValue } }
    var selectedAnnotations: [Annotation] { doc.annotations.filter { selectedIDs.contains($0.id) } }
    /// The element whose style the toolbar shows: the selection, or the topmost of several.
    var styleAnnotation: Annotation? { selectedAnnotation ?? selectedAnnotations.last }
    var isEditingText: Bool { textView != nil }
    private var tolerance: CGFloat { 4 / magnification }
    private var handleSize: CGFloat { 9 / magnification }

    private func style(for t: Tool) -> Style {
        delegate?.canvasStyle(for: t) ?? Style(color: Palette.red, lineWidth: 3, fontSize: 20)
    }

    // MARK: Public API

    func setTool(_ t: Tool) {
        commitTextEditing()
        if t == .crop && tool != .crop { toolBeforeCrop = tool }
        if t != .crop { cropRect = nil }
        if t != .select { selectedID = nil }
        tool = t
        draft = nil
        drag = .none
        window?.invalidateCursorRects(for: self)
        needsDisplay = true
        delegate?.canvasStateChanged()
    }

    func syncFrame() {
        if frame.size != doc.size { setFrameSize(doc.size) }
        needsDisplay = true
    }

    /// Apply a style change to the selection (with undo) or to the text being edited.
    private var lastCoalescedStyle: (ids: Set<UUID>, at: Date)?

    /// `coalesce`: merge with the previous style change on the same shape if it was < 1.5 s ago
    /// (the colour panel fires continuously while you drag in it).
    func applyStyle(coalesce: Bool = false, _ mutate: (inout Style) -> Void) {
        applyStyle(coalesce: coalesce, perTool: { s, _ in mutate(&s) })
    }

    /// Like `applyStyle`, for changes that mean something different per element (Border: a text box's border,
    /// a rectangle's outline).
    func applyStyle(coalesce: Bool = false, perTool mutate: (inout Style, Tool) -> Void) {
        if let tv = textView, var s = editingStyle {
            mutate(&s, .text)
            editingStyle = s
            configure(tv, s)
            resizeTextView()
            return
        }
        let targets = selectedAnnotations
        guard !targets.isEmpty else { return }
        let before = doc.snapshot()
        var updated: [Annotation] = []
        for var a in targets {
            var s = a.style
            mutate(&s, a.tool)
            // With several selected, each element only takes the settings its tool uses (no fill on an arrow).
            let next = targets.count == 1 ? s : Self.merge(a.style, s, a.tool)
            if next != a.style { a.style = next; updated.append(a) }
        }
        guard !updated.isEmpty else { return }
        let now = Date()
        if !(coalesce && lastCoalescedStyle?.ids == selectedIDs && now.timeIntervalSince(lastCoalescedStyle!.at) < 1.5) {
            doc.registerUndo(before)
        }
        lastCoalescedStyle = coalesce ? (selectedIDs, now) : nil
        for a in updated { doc.update(a) }
        changed()
    }

    static func merge(_ old: Style, _ new: Style, _ t: Tool) -> Style {
        var r = old
        if t.usesColor { r.color = new.color }
        if t.usesWidth { r.lineWidth = new.lineWidth }
        if t.usesFill { r.fillColor = new.fillColor }
        if t.usesBorder { r.borderColor = new.borderColor }
        if t.usesFont {
            r.fontSize = new.fontSize; r.bold = new.bold; r.italic = new.italic; r.underline = new.underline
            r.hAlign = new.hAlign; r.vAlign = new.vAlign
        }
        if t.usesArrowHeads { r.arrowHeads = new.arrowHeads }
        if t.usesOutline { r.outline = new.outline }
        return r
    }

    /// Finish anything half-done so an export sees the final picture.
    func commitPendingEdits() {
        commitTextEditing()
        if cropRect != nil { applyCrop() }
    }

    func applyCrop() {
        guard let r = cropRect, doc.crop(to: r) else { return }
        cropRect = nil
        selectedID = nil
        syncFrame()
        changed()
        setTool(toolBeforeCrop == .crop ? .select : toolBeforeCrop)
    }

    // MARK: Drawing

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        let size = doc.size
        ctx.saveGState()
        ctx.interpolationQuality = magnification > 1.01 ? .none : .high
        ctx.translateBy(x: 0, y: size.height)
        ctx.scaleBy(x: 1, y: -1)
        ctx.draw(doc.image, in: CGRect(origin: .zero, size: size))
        ctx.restoreGState()

        // Always draw every annotation (cheap): never trust a bounds estimate to skip one during a partial redraw.
        Renderer.drawAll(doc.annotations, numbers: doc.stepNumbers(), in: ctx, skipping: editingID)
        if let d = draft { Renderer.draw(d, stepNumber: doc.nextStepNumber, in: ctx) }
        if let r = textBoxDraft {
            let st = style(for: .text)
            Renderer.drawTextBox(r, st, in: ctx)
            ctx.saveGState()
            ctx.setStrokeColor(NSColor.controlAccentColor.cgColor)
            ctx.setLineWidth(1 / magnification)
            ctx.setLineDash(phase: 0, lengths: [4 / magnification, 3 / magnification])
            ctx.stroke(r)
            ctx.restoreGState()
        }
        if let e = editingAnnotation {
            let box = Renderer.bounds(e)
            Renderer.drawTextBox(box, e.style, in: ctx)
            drawHandles(Renderer.handles(e).map(\.1), ctx)
            ctx.saveGState()
            ctx.setStrokeColor(NSColor.controlAccentColor.cgColor)
            ctx.setLineWidth(1 / magnification)
            ctx.setLineDash(phase: 0, lengths: [4 / magnification, 3 / magnification])
            ctx.stroke(box.insetBy(dx: -3 / magnification, dy: -3 / magnification))
            ctx.restoreGState()
        }
        if tool != .crop {
            let sel = selectedAnnotations.filter { $0.id != editingID }
            if sel.count == 1 { drawSelection(sel[0], ctx) } else { for a in sel { drawSelectionOutline(a, ctx) } }
        }
        if let r = marquee {
            ctx.saveGState()
            ctx.setFillColor(NSColor.controlAccentColor.withAlphaComponent(0.12).cgColor)
            ctx.fill(r)
            ctx.setStrokeColor(NSColor.controlAccentColor.cgColor)
            ctx.setLineWidth(1 / magnification)
            ctx.stroke(r.insetBy(dx: 0.5 / magnification, dy: 0.5 / magnification))
            ctx.restoreGState()
        }
        if tool == .crop, let r = cropRect { drawCrop(r, ctx) }
    }

    private func drawHandles(_ points: [CGPoint], _ ctx: CGContext) {
        let hs = handleSize
        ctx.setLineDash(phase: 0, lengths: [])
        ctx.setLineWidth(1 / magnification)
        ctx.setFillColor(NSColor.white.cgColor)
        ctx.setStrokeColor(NSColor.controlAccentColor.cgColor)
        for p in points {
            let r = CGRect(x: p.x - hs / 2, y: p.y - hs / 2, width: hs, height: hs)
            ctx.fill(r)
            ctx.stroke(r)
        }
    }

    private func drawSelection(_ a: Annotation, _ ctx: CGContext) {
        ctx.saveGState()
        defer { ctx.restoreGState() }
        let m = magnification
        let handles = Renderer.handles(a)
        if a.tool != .line && a.tool != .arrow {
            let box: CGRect
            switch a.shape {
            case .rectangle(let r), .ellipse(let r), .image(let r, _): box = r.standardized
            default: box = Renderer.bounds(a).insetBy(dx: -3 / m, dy: -3 / m)
            }
            ctx.setStrokeColor(NSColor.controlAccentColor.cgColor)
            ctx.setLineWidth(1 / m)
            ctx.setLineDash(phase: 0, lengths: [4 / m, 3 / m])
            ctx.stroke(box)
        }
        drawHandles(handles.map(\.1), ctx)
    }

    /// One of several selected elements: a dashed outline, no handles.
    private func drawSelectionOutline(_ a: Annotation, _ ctx: CGContext) {
        ctx.saveGState()
        defer { ctx.restoreGState() }
        let m = magnification
        ctx.setStrokeColor(NSColor.controlAccentColor.cgColor)
        ctx.setLineWidth(1.5 / m)
        ctx.setLineDash(phase: 0, lengths: [4 / m, 3 / m])
        ctx.stroke(Renderer.bounds(a).insetBy(dx: -3 / m, dy: -3 / m))
    }

    private func drawCrop(_ r: CGRect, _ ctx: CGContext) {
        ctx.saveGState()
        defer { ctx.restoreGState() }
        let m = magnification
        let path = CGMutablePath()
        path.addRect(bounds)
        path.addRect(r)
        ctx.addPath(path)
        ctx.setFillColor(CGColor(gray: 0, alpha: 0.55))
        ctx.fillPath(using: .evenOdd)
        ctx.setStrokeColor(NSColor.white.cgColor)
        ctx.setLineWidth(1 / m)
        ctx.setLineDash(phase: 0, lengths: [5 / m, 4 / m])
        ctx.stroke(r)
        drawHandles(Geometry.boxHandles(r).map(\.1), ctx)

        let label = "\(Int((r.width * doc.scale).rounded())) × \(Int((r.height * doc.scale).rounded()))"
        let attrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.monospacedDigitSystemFont(ofSize: 11 / m, weight: .medium),
            .foregroundColor: NSColor.white,
        ]
        let str = NSAttributedString(string: label, attributes: attrs)
        let sz = str.size()
        var bg = CGRect(x: r.minX, y: r.minY - sz.height - 8 / m, width: sz.width + 10 / m, height: sz.height + 4 / m)
        if bg.minY < 0 { bg.origin.y = r.minY + 4 / m; bg.origin.x += 4 / m }
        ctx.setFillColor(CGColor(gray: 0, alpha: 0.75))
        ctx.addPath(CGPath(roundedRect: bg, cornerWidth: 3 / m, cornerHeight: 3 / m, transform: nil))
        ctx.fillPath()
        str.draw(at: CGPoint(x: bg.minX + 5 / m, y: bg.minY + 2 / m))
    }

    private func invalidate(_ rects: CGRect...) {
        let pad = 14 / magnification + 4
        for r in rects where !r.isNull && !r.isInfinite {
            let padded = r.insetBy(dx: -pad, dy: -pad)
            // Partly beside the screenshot: a partial repaint could be cut off at the canvas edge, so redraw it all.
            if bounds.contains(padded) { setNeedsDisplay(padded) } else { needsDisplay = true }
        }
    }

    override func resetCursorRects() {
        let cursor: NSCursor
        switch tool {
        case .select: cursor = .arrow
        case .text: cursor = .iBeam
        default: cursor = .crosshair
        }
        addCursorRect(visibleRect, cursor: cursor)
    }

    // MARK: Hit testing

    private func topAnnotation(at p: CGPoint) -> Annotation? {
        doc.annotations.reversed().first { $0.id != editingID && Renderer.hitTest($0, p, tolerance: tolerance) }
    }

    private func handle(at p: CGPoint, in handles: [(Handle, CGPoint)]) -> Handle? {
        let reach = handleSize / 2 + 3 / magnification
        return handles
            .filter { abs($0.1.x - p.x) <= reach && abs($0.1.y - p.y) <= reach }
            .min { $0.1.distance(to: p) < $1.1.distance(to: p) }?.0   // nearest wins when handles crowd
    }

    /// Who gets a click beside the screenshot (`p` in canvas coordinates): the text being typed in, or the canvas
    /// when there's something to grab there, typing to finish, or a selection to change. nil = nobody, so a drawing
    /// tool can't start a new shape out where it wouldn't be exported.
    func viewForClickOutside(at p: CGPoint) -> NSView? {
        if let tv = textView { return tv.frame.contains(p) ? tv.hitTest(p) ?? self : self }
        if tool == .crop {
            return cropRect.flatMap { handle(at: p, in: Geometry.boxHandles($0)) } == nil ? nil : self
        }
        if tool == .select || topAnnotation(at: p) != nil { return self }
        return selectedAnnotation.flatMap { handle(at: p, in: Renderer.handles($0)) } == nil ? nil : self
    }

    // MARK: Mouse

    private func point(_ e: NSEvent) -> CGPoint { convert(e.locationInWindow, from: nil) }

    private func clampToImage(_ p: CGPoint) -> CGPoint {
        CGPoint(x: min(max(p.x, 0), doc.size.width), y: min(max(p.y, 0), doc.size.height))
    }

    override func mouseDown(with event: NSEvent) {
        let p = point(event)
        if isEditingText {
            // Clicks on the box's handles resize it while you keep typing; anything else finishes editing.
            if let e = editingAnnotation, let h = handle(at: p, in: Renderer.handles(e)) {
                drag = .resizingEdit(handle: h, original: e)
                return
            }
            // Anywhere else inside the box (its padding, or the strip kept clear for the handles) just moves the
            // caret. Only clicks outside the box finish editing. (A double-click's second click used to land in
            // that strip and close the box it had just opened, so no caret showed.)
            if let box = editingBounds, box.insetBy(dx: -tolerance, dy: -tolerance).contains(p) {
                placeCaret(at: p)
                return
            }
            commitTextEditing()
            return
        }
        window?.makeFirstResponder(self)

        if tool == .crop { cropMouseDown(p, event); return }

        if let sel = selectedAnnotation, let h = handle(at: p, in: Renderer.handles(sel)) {
            drag = .resizing(handle: h, original: sel, before: doc.snapshot())
            return
        }

        switch tool {
        case .select:
            let adding = event.modifierFlags.contains(.shift) || event.modifierFlags.contains(.command)
            if let a = topAnnotation(at: p) {
                if event.clickCount >= 2, a.shape.isText { beginTextEditing(existing: a, caretAt: p); return }
                if adding {
                    // ⇧-click adds or removes one element.
                    if selectedIDs.contains(a.id) { selectedIDs.remove(a.id); return }
                    selectedIDs.insert(a.id)
                } else if !selectedIDs.contains(a.id) {
                    selectedID = a.id
                }
                let sel = selectedAnnotations
                if sel.count > 1 {
                    drag = .movingMany(start: p, originals: sel, before: doc.snapshot())   // drag one, move them all
                } else {
                    drag = .moving(start: p, original: a, before: doc.snapshot(), isNew: false)
                }
            } else {
                // Empty space: drag a rectangle to select everything inside it (⇧ adds to the selection).
                let base = adding ? selectedIDs : []
                selectedIDs = base
                marquee = CGRect(origin: p, size: .zero)
                drag = .marquee(start: p, base: base)
            }

        case .rectangle, .ellipse, .line, .arrow:
            if let sel = selectedAnnotation, Renderer.hitTest(sel, p, tolerance: tolerance) {
                drag = .moving(start: p, original: sel, before: doc.snapshot(), isNew: false)
                return
            }
            selectedID = nil
            let shape: Shape
            switch tool {
            case .rectangle: shape = .rectangle(CGRect(origin: p, size: .zero))
            case .ellipse: shape = .ellipse(CGRect(origin: p, size: .zero))
            case .line: shape = .line(p, p)
            default: shape = .arrow(p, p)
            }
            draft = Annotation(shape: shape, style: style(for: tool))
            drag = .drawing(start: p)

        case .pen, .highlighter:
            selectedID = nil
            draft = Annotation(shape: tool == .pen ? .pen([p]) : .highlighter([p]), style: style(for: tool))
            drag = .freehand
            if let d = draft { invalidate(Renderer.bounds(d)) }

        case .text:
            if let a = topAnnotation(at: p), a.shape.isText {
                selectedID = a.id
                pendingEditID = a.id
                drag = .moving(start: p, original: a, before: doc.snapshot(), isNew: false)
            } else {
                selectedID = nil
                textBoxDraft = CGRect(origin: p, size: .zero)
                drag = .textBoxNew(start: p)   // a click makes an auto-sized box; a drag draws its size
            }

        case .step:
            if let a = topAnnotation(at: p), a.shape.isStep {
                selectedID = a.id
                drag = .moving(start: p, original: a, before: doc.snapshot(), isNew: false)
                return
            }
            let before = doc.snapshot()
            let a = Annotation(shape: .step(p), style: style(for: .step))
            doc.annotations.append(a)
            selectedID = a.id
            drag = .moving(start: p, original: a, before: before, isNew: true)
            invalidate(Renderer.bounds(a))

        case .crop, .picture:
            break
        }
    }

    override func mouseDragged(with event: NSEvent) {
        let p = point(event)
        let shift = event.modifierFlags.contains(.shift)
        switch drag {
        case .none:
            return

        case .drawing(let start):
            guard var d = draft else { return }
            let old = Renderer.bounds(d)
            switch d.shape {
            case .rectangle: d.shape = .rectangle(shift ? Geometry.square(start, p) : Geometry.rect(start, p))
            case .ellipse: d.shape = .ellipse(shift ? Geometry.square(start, p) : Geometry.rect(start, p))
            case .line: d.shape = .line(start, shift ? Geometry.snap45(from: start, to: p) : p)
            case .arrow: d.shape = .arrow(start, shift ? Geometry.snap45(from: start, to: p) : p)
            default: break
            }
            draft = d
            invalidate(old, Renderer.bounds(d))

        case .freehand:
            guard var d = draft else { return }
            let old = Renderer.bounds(d)
            switch d.shape {
            case .pen(var pts):
                if let last = pts.last, last.distance(to: p) < 0.75 / magnification { return }
                pts.append(p)
                d.shape = .pen(pts)
            case .highlighter(var pts):
                if shift, let first = pts.first {
                    pts = [first, Geometry.snap45(from: first, to: p)]
                } else {
                    if let last = pts.last, last.distance(to: p) < 0.75 / magnification { return }
                    pts.append(p)
                }
                d.shape = .highlighter(pts)
            default:
                break
            }
            draft = d
            invalidate(old, Renderer.bounds(d))

        case .moving(let start, let original, _, _):
            var dx = p.x - start.x, dy = p.y - start.y
            if shift { if abs(dx) > abs(dy) { dy = 0 } else { dx = 0 } }
            let old = doc.annotation(id: original.id).map(Renderer.bounds) ?? .null
            var a = original
            a.shape = original.shape.offsetBy(dx: dx, dy: dy)
            doc.update(a)
            invalidate(old, Renderer.bounds(a))

        case .movingMany(let start, let originals, _):
            var dx = p.x - start.x, dy = p.y - start.y
            if shift { if abs(dx) > abs(dy) { dy = 0 } else { dx = 0 } }
            for o in originals {
                var a = o
                a.shape = o.shape.offsetBy(dx: dx, dy: dy)
                doc.update(a)
            }
            needsDisplay = true

        case .marquee(let start, let base):
            let r = Geometry.rect(start, p)
            marquee = r
            selectedIDs = base.union(Self.marqueeHits(r, in: doc.annotations).filter { $0 != editingID })
            needsDisplay = true

        case .resizing(let h, let original, _):
            let old = doc.annotation(id: original.id).map(Renderer.bounds) ?? .null
            let a = Renderer.resized(original, handle: h, to: p, constrain: shift)
            doc.update(a)
            invalidate(old, Renderer.bounds(a))

        case .cropNew(let start):
            cropRect = Geometry.rect(start, clampToImage(p))
            needsDisplay = true

        case .textBoxNew(let start):
            let old = textBoxDraft ?? .null
            textBoxDraft = shift ? Geometry.square(start, p) : Geometry.rect(start, p)
            invalidate(old, textBoxDraft ?? .null)

        case .resizingEdit(let h, let original):
            let a = Renderer.resized(original, handle: h, to: p, constrain: shift)
            guard case .text(let o, _, let box) = a.shape, let tv = textView, let st = editingStyle else { return }
            editingOrigin = o
            editingBox = box
            configure(tv, st)
            resizeTextView()
            needsDisplay = true

        case .cropMove(let start, let original):
            var r = original.offsetBy(dx: p.x - start.x, dy: p.y - start.y)
            r.origin.x = min(max(r.minX, 0), doc.size.width - r.width)
            r.origin.y = min(max(r.minY, 0), doc.size.height - r.height)
            cropRect = r
            needsDisplay = true

        case .cropResize(let h, let original):
            if case .box(let hx, let hy) = h {
                cropRect = Geometry.resize(original, hx: hx, hy: hy, to: clampToImage(p), constrain: shift)
                needsDisplay = true
            }
        }
    }

    override func mouseUp(with event: NSEvent) {
        let state = drag
        drag = .none
        defer { pendingEditID = nil }
        switch state {
        case .none:
            break

        case .drawing:
            guard let d = draft else { return }
            draft = nil
            if isSignificant(d) {
                doc.registerUndo(doc.snapshot())
                doc.annotations.append(d)
                selectedID = d.id
                changed()
            }
            needsDisplay = true

        case .freehand:
            guard let d = draft else { return }
            draft = nil
            doc.registerUndo(doc.snapshot())
            doc.annotations.append(d)
            changed()
            invalidate(Renderer.bounds(d))

        case .moving(_, let original, let before, let isNew):
            let moved = doc.annotation(id: original.id) != original
            if isNew || moved {
                doc.registerUndo(before)
                changed()
            }
            if pendingEditID == original.id, !moved, let a = doc.annotation(id: original.id) {
                pendingEditID = nil
                beginTextEditing(existing: a, caretAt: point(event))
            }

        case .movingMany(_, let originals, let before):
            if originals.contains(where: { doc.annotation(id: $0.id) != $0 }) {
                doc.registerUndo(before)
                changed()
            }

        case .marquee:
            marquee = nil
            needsDisplay = true

        case .resizing(_, let original, let before):
            if doc.annotation(id: original.id) != original {
                doc.registerUndo(before)
                changed()
            }

        case .textBoxNew(let start):
            let r = textBoxDraft ?? .zero
            textBoxDraft = nil
            needsDisplay = true
            if r.width >= 12 && r.height >= 12 {
                beginTextEditing(inBox: r)
            } else {
                beginTextEditing(at: start)
            }

        case .resizingEdit:
            if let tv = textView { window?.makeFirstResponder(tv) }

        case .cropNew, .cropMove, .cropResize:
            if let r = cropRect, r.width < 2 || r.height < 2 { cropRect = nil }
            needsDisplay = true
            delegate?.canvasStateChanged()
        }
    }

    private func cropMouseDown(_ p: CGPoint, _ event: NSEvent) {
        if let r = cropRect {
            if let h = handle(at: p, in: Geometry.boxHandles(r)) {
                drag = .cropResize(handle: h, original: r)
                return
            }
            if r.contains(p) {
                if event.clickCount >= 2 { applyCrop(); return }
                drag = .cropMove(start: p, original: r)
                return
            }
        }
        let start = clampToImage(p)
        cropRect = CGRect(origin: start, size: .zero)
        drag = .cropNew(start: start)
        needsDisplay = true
    }

    private func isSignificant(_ a: Annotation) -> Bool {
        switch a.shape {
        case .rectangle(let r), .ellipse(let r): return max(r.width, r.height) >= 4 && min(r.width, r.height) >= 1
        case .line(let s, let e), .arrow(let s, let e): return s.distance(to: e) >= 4
        default: return true
        }
    }

    private func changed() {
        needsDisplay = true
        delegate?.canvasDocumentChanged()
        delegate?.canvasStateChanged()
    }

    // MARK: Keyboard

    override func keyDown(with event: NSEvent) {
        let flags = event.modifierFlags.intersection([.command, .option, .control, .shift])
        let code = Int(event.keyCode)
        // The user's shortcuts first (tools, colours, Copy & close, Delete, and any menu command given a plain key).
        // Menu commands with ⌘/⌥/⌃ are left to the menu bar, which checks whether they're available right now.
        if let s = Shortcut.any(event), let a = Shortcuts.action(for: s, in: .editor),
           a.selector == nil || !s.hasCommandModifier, perform(a) { return }
        switch code {
        case kVK_Return, kVK_ANSI_KeypadEnter:
            if tool == .crop, cropRect != nil { applyCrop(); return }
        case kVK_Escape:
            if draft != nil {
                draft = nil
                drag = .none
                needsDisplay = true
            } else if tool == .crop, cropRect != nil {
                cropRect = nil
                needsDisplay = true
                delegate?.canvasStateChanged()
            } else if tool != .select {
                setTool(.select)       // Esc never closes the editor: it backs out to the select tool…
            } else if !selectedIDs.isEmpty {
                selectedIDs = []       // …and then clears the selection.
            }
            return
        case kVK_LeftArrow, kVK_RightArrow, kVK_UpArrow, kVK_DownArrow where flags.subtracting(.shift).isEmpty:
            let sel = selectedAnnotations
            guard !sel.isEmpty else { break }
            let step: CGFloat = flags.contains(.shift) ? 10 : 1
            let dx: CGFloat = code == kVK_LeftArrow ? -step : (code == kVK_RightArrow ? step : 0)
            let dy: CGFloat = code == kVK_UpArrow ? -step : (code == kVK_DownArrow ? step : 0)
            doc.registerUndo(doc.snapshot())
            for var a in sel {
                a.shape = a.shape.offsetBy(dx: dx, dy: dy)
                doc.update(a)
            }
            changed()
            return
        default:
            break
        }
        // Spare keys that still do the obvious thing unless you've given them to something else:
        // ⌦ deletes, F (freehand) and I (counter) pick the pen and step tools as in Greenshot.
        if flags.isEmpty, let s = Shortcut.any(event), Shortcuts.action(for: s, in: .editor) == nil {
            switch code {
            case kVK_ForwardDelete: deleteSelected(); return
            case kVK_ANSI_F: setTool(.pen); return
            case kVK_ANSI_I: setTool(.step); return
            default: break
            }
        }
        super.keyDown(with: event)
    }

    /// Runs a shortcut's action. False if it doesn't apply here (so the key goes on as usual).
    @discardableResult
    func perform(_ a: Shortcuts.Action) -> Bool {
        if let t = a.tool { setTool(t); return true }
        if let i = a.colourIndex { delegate?.canvasPickColor(index: i); return true }
        switch a {
        case .delete:
            deleteSelected()
            return true
        case .copyAndClose:
            if tool == .crop, cropRect != nil { applyCrop() } else { delegate?.canvasRequestCopyAndClose() }
            return true
        default:
            guard let sel = a.selector else { return false }
            // Walk this editor's own responder chain first (canvas → window → editor controller).
            if tryToPerform(sel, with: self) { return true }
            return NSApp.sendAction(sel, to: nil, from: self)
        }
    }

    func deleteSelected() {
        let ids = selectedIDs.filter { doc.index(of: $0) != nil }
        guard !ids.isEmpty else { return }
        doc.registerUndo(doc.snapshot())
        doc.annotations.removeAll { ids.contains($0.id) }
        selectedIDs = []
        changed()
    }

    /// Elements that lie entirely inside a marquee.
    static func marqueeHits(_ r: CGRect, in annotations: [Annotation]) -> Set<UUID> {
        guard r.width > 1 || r.height > 1 else { return [] }
        return Set(annotations.filter { r.contains(Renderer.bounds($0).insetBy(dx: 1, dy: 1)) }.map(\.id))
    }

    /// ⌘A: select every element (switches to the select tool so they can be moved).
    @objc override func selectAll(_ sender: Any?) {
        commitTextEditing()
        guard !doc.annotations.isEmpty else { return }
        if tool != .select { setTool(.select) }
        selectedIDs = Set(doc.annotations.map(\.id))
        window?.makeFirstResponder(self)   // so ⌫, arrows and 1–7 act on the selection next
    }

    // MARK: Menu actions (responder chain)

    @objc func undo(_ sender: Any?) {
        if isEditingText { window?.undoManager?.undo(); return }
        guard case .none = drag else { NSSound.beep(); return }   // finish the gesture first
        draft = nil
        if doc.undo() { afterHistoryChange() }
    }

    @objc func redo(_ sender: Any?) {
        if isEditingText { window?.undoManager?.redo(); return }
        guard case .none = drag else { NSSound.beep(); return }   // finish the gesture first
        draft = nil
        if doc.redo() { afterHistoryChange() }
    }

    @objc func copy(_ sender: Any?) { delegate?.canvasRequestCopy() }

    // MARK: Pasting & dropping pictures

    /// ⌘V: put the picture on the clipboard (a screenshot, a copied image, an image file from Finder) on top.
    @objc func paste(_ sender: Any?) {
        if !insertImages(Self.images(from: Self.pasteboard)) { NSSound.beep() }
    }

    nonisolated(unsafe) static var pasteboard: NSPasteboard = .general

    static func canReadImage(_ pb: NSPasteboard) -> Bool {
        pb.canReadObject(forClasses: [NSImage.self], options: nil) || !imageFileURLs(pb).isEmpty
    }

    private static func imageFileURLs(_ pb: NSPasteboard) -> [URL] {
        (pb.readObjects(forClasses: [NSURL.self], options: [
            .urlReadingFileURLsOnly: true,
            .urlReadingContentsConformToTypes: [UTType.image.identifier],
        ]) as? [URL]) ?? []
    }

    /// Every picture on a pasteboard, as (bitmap, size in points). Image files come first, at full resolution.
    static func images(from pb: NSPasteboard) -> [(CGImage, CGSize)] {
        let files = imageFileURLs(pb).compactMap { NSImage(contentsOf: $0) }
        let images = files.isEmpty ? (pb.readObjects(forClasses: [NSImage.self], options: nil) as? [NSImage] ?? []) : files
        return images.compactMap(bitmap)
    }

    /// The sharpest bitmap of an NSImage, and its size in points (respects Retina / DPI).
    static func bitmap(_ img: NSImage) -> (CGImage, CGSize)? {
        let size = img.size
        guard size.width >= 1, size.height >= 1 else { return nil }
        let best = img.representations.compactMap { $0 as? NSBitmapImageRep }.max { $0.pixelsWide < $1.pixelsWide }
        if let cg = best?.cgImage { return (cg, size) }
        var r = CGRect(origin: .zero, size: CGSize(width: size.width * 2, height: size.height * 2))   // PDF etc.
        return img.cgImage(forProposedRect: &r, context: nil, hints: nil).map { ($0, size) }
    }

    /// Adds pictures as movable, resizable elements, scaled down to fit what's on screen, and selects them.
    @discardableResult
    func insertImages(_ images: [(CGImage, CGSize)], centeredAt center: CGPoint? = nil) -> Bool {
        guard !images.isEmpty, case .none = drag else { return false }
        commitTextEditing()
        let shown = visibleRect.intersection(bounds)
        let region = shown.width >= 20 && shown.height >= 20 ? shown : bounds
        let before = doc.snapshot()
        var ids: Set<UUID> = []
        for (i, (img, pts)) in images.enumerated() {
            let f = min(1, region.width * 0.9 / pts.width, region.height * 0.9 / pts.height)
            let size = CGSize(width: max(1, (pts.width * f).rounded()), height: max(1, (pts.height * f).rounded()))
            let c = center ?? CGPoint(x: region.midX, y: region.midY)
            var r = CGRect(x: (c.x - size.width / 2 + CGFloat(i) * 20).rounded(),
                           y: (c.y - size.height / 2 + CGFloat(i) * 20).rounded(), width: size.width, height: size.height)
            r.origin.x = min(max(r.minX, 0), max(0, doc.size.width - r.width))     // keep it on the screenshot
            r.origin.y = min(max(r.minY, 0), max(0, doc.size.height - r.height))
            let a = Annotation(shape: .image(r, PastedImage(img)), style: style(for: .picture))   // last border you used
            doc.annotations.append(a)
            ids.insert(a.id)
        }
        doc.registerUndo(before)
        if tool != .select { setTool(.select) }
        selectedIDs = ids
        window?.makeFirstResponder(self)
        changed()
        return true
    }

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        Self.canReadImage(sender.draggingPasteboard) ? .copy : []
    }

    override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation { draggingEntered(sender) }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        insertImages(Self.images(from: sender.draggingPasteboard), centeredAt: convert(sender.draggingLocation, from: nil))
    }
    @objc func delete(_ sender: Any?) { deleteSelected() }

    private func afterHistoryChange() {
        selectedIDs = selectedIDs.filter { doc.index(of: $0) != nil }
        cropRect = nil
        syncFrame()
        changed()
    }

    // MARK: Layers

    @objc func bringToFront(_ sender: Any?) { arrangeSelection(.front) }
    @objc func bringForward(_ sender: Any?) { arrangeSelection(.forward) }
    @objc func sendBackward(_ sender: Any?) { arrangeSelection(.backward) }
    @objc func sendToBack(_ sender: Any?) { arrangeSelection(.back) }

    private func arrangeSelection(_ op: Arrange) {
        commitTextEditing()
        guard !selectedIDs.isEmpty else { return }
        if doc.arrange(selectedIDs, op) { changed() } else { NSSound.beep() }
    }

    private static let arrangeActions: [Selector: Arrange] = [
        #selector(bringToFront(_:)): .front, #selector(bringForward(_:)): .forward,
        #selector(sendBackward(_:)): .backward, #selector(sendToBack(_:)): .back,
    ]

    /// If Blueshot isn't really the active app (it can happen over a full-screen video), macOS drops the
    /// context menu. Take focus first, then show the menu ourselves.
    override func rightMouseDown(with event: NSEvent) {
        guard !NSApp.isActive || window?.isKeyWindow == false else { return super.rightMouseDown(with: event) }
        (window?.windowController as? EditorWindowController)?.ensureFrontmost(reason: "right-click")
        let menu = self.menu(for: event)
        Diagnostics.log("right-click while inactive: menu=\(menu != nil) \(Diagnostics.state(window))")
        if let menu { NSMenu.popUpContextMenu(menu, with: event, for: self) }
    }

    /// Right-click (or ⌃-click) on any element: select it and offer layer + delete commands.
    override func menu(for event: NSEvent) -> NSMenu? {
        let p = point(event)
        if let e = editingAnnotation, Renderer.bounds(e).contains(p) { return super.menu(for: event) }
        commitTextEditing()
        guard tool != .crop, let a = topAnnotation(at: p) else { return nil }
        if !selectedIDs.contains(a.id) { selectedID = a.id }   // right-clicking one of several keeps them all
        let menu = NSMenu()
        menu.autoenablesItems = true
        let items: [(String, Selector, String, NSEvent.ModifierFlags)] = [
            ("Bring to Front", #selector(bringToFront(_:)), "]", [.command, .option]),
            ("Bring Forward", #selector(bringForward(_:)), "]", [.command]),
            ("Send Backward", #selector(sendBackward(_:)), "[", [.command]),
            ("Send to Back", #selector(sendToBack(_:)), "[", [.command, .option]),
        ]
        for (title, action, key, mods) in items {
            let item = NSMenuItem(title: title, action: action, keyEquivalent: key)
            item.keyEquivalentModifierMask = mods
            item.target = self
            menu.addItem(item)
        }
        menu.addItem(.separator())
        let del = NSMenuItem(title: "Delete", action: #selector(delete(_:)), keyEquivalent: "")
        del.target = self
        menu.addItem(del)
        return menu
    }

    func validateMenuItem(_ item: NSMenuItem) -> Bool {
        if let action = item.action, let op = Self.arrangeActions[action] {
            return !isEditingText && doc.canArrange(selectedIDs, op)
        }
        switch item.action {
        case #selector(undo(_:)):
            return isEditingText ? (window?.undoManager?.canUndo ?? false) : doc.canUndo
        case #selector(redo(_:)):
            return isEditingText ? (window?.undoManager?.canRedo ?? false) : doc.canRedo
        case #selector(delete(_:)):
            return !selectedIDs.isEmpty
        case #selector(paste(_:)):
            return Self.canReadImage(Self.pasteboard)
        case #selector(selectAll(_:)):
            return !isEditingText && !doc.annotations.isEmpty
        default:
            return true
        }
    }

    // MARK: Text editing

    private var editingBox = TextBox.auto
    private var editingShownWidth: CGFloat = 0

    var editingBounds: CGRect? { editingAnnotation.map(Renderer.bounds) }

    private func minEditingWidth(_ s: Style) -> CGFloat { max(40, s.fontSize * 2) }

    /// The text box being edited, as it would render (for drawing its background/border live).
    private var editingAnnotation: Annotation? {
        guard let tv = textView, let s = editingStyle else { return nil }
        // An auto-sized box is shown at least `minEditingWidth` wide while typing so its handles don't pile up.
        let shown = editingShownWidth > 0 ? editingShownWidth
            : max(Renderer.measuredText(tv.string, s, width: editingBox.maxWidth).width, minEditingWidth(s))
        var box = editingBox
        if box.wrapWidth == nil { box.minSize.width = max(box.minSize.width, shown) }
        return Annotation(id: editingID ?? UUID(), shape: .text(editingOrigin, tv.string, box), style: s)
    }

    /// New text box with a size you dragged out; type into it straight away.
    private func beginTextEditing(inBox r: CGRect) {
        let s = style(for: .text)
        let pad = Renderer.boxPadding(s)
        beginTextEditing(at: .zero, override: (CGPoint(x: r.minX + pad.width, y: r.minY + pad.height),
                                               CGSize(width: max(Renderer.minTextWidth, r.width - pad.width * 2),
                                                      height: max(0, r.height - pad.height * 2))))
    }

    /// Put the caret at the character nearest a canvas point (and make sure the text box has focus).
    func placeCaret(at p: CGPoint) {
        guard let tv = textView else { return }
        let i = tv.characterIndexForInsertion(at: tv.convert(p, from: self))
        let n = (tv.string as NSString).length
        tv.setSelectedRange(NSRange(location: i == NSNotFound ? n : min(max(i, 0), n), length: 0))
        window?.makeFirstResponder(tv)
        (tv as? BoxTextView)?.openedAt = ProcessInfo.processInfo.systemUptime
    }

    private func beginTextEditing(existing: Annotation? = nil, caretAt: CGPoint? = nil, at p: CGPoint = .zero,
                                  override box: (CGPoint, CGSize)? = nil) {
        let s: Style
        let text: String
        if let a = existing, case .text(let o, let str, let box) = a.shape {
            s = a.style
            text = str
            editingOrigin = o
            editingBox = box
            editingID = a.id
        } else {
            s = style(for: .text)
            text = ""
            if let (o, size) = box {
                editingOrigin = o
                editingBox = TextBox(wrapWidth: size.width, minSize: size)   // a drawn box keeps its width: text wraps and it grows down
            } else {
                let lineHeight = Renderer.textSize(" ", s).height
                editingOrigin = CGPoint(x: p.x, y: p.y - lineHeight / 2)
                // A clicked box widens up to ~400pt (or the image edge), then wraps and grows downward.
                editingBox = TextBox(maxWidth: max(120, min(400, doc.size.width - p.x - 16)))
            }
            editingID = nil
        }
        selectedID = nil
        editingStyle = s
        editingShownWidth = 0

        let tv = BoxTextView(frame: CGRect(origin: editingOrigin, size: CGSize(width: 10, height: 10)))
        tv.edgeMargin = { [weak self] in (self?.handleSize ?? 9) / 2 + 3 / (self?.magnification ?? 1) }
        tv.isRichText = false
        tv.importsGraphics = false
        tv.allowsUndo = true
        tv.isAutomaticQuoteSubstitutionEnabled = false
        tv.isAutomaticDashSubstitutionEnabled = false
        tv.isAutomaticTextReplacementEnabled = false
        tv.isContinuousSpellCheckingEnabled = false
        // macOS's inline predictions put grey "ghost" text into the text storage while you type. The box is
        // sized and centred from that text, so a prediction shifted the layout (and the caret) away from what
        // you see. Annotations don't need any of the auto-text features.
        tv.inlinePredictionType = .no
        tv.isAutomaticTextCompletionEnabled = false
        tv.isAutomaticSpellingCorrectionEnabled = false
        tv.isGrammarCheckingEnabled = false
        tv.isAutomaticLinkDetectionEnabled = false
        tv.isAutomaticDataDetectionEnabled = false
        tv.smartInsertDeleteEnabled = false
        tv.isVerticallyResizable = false   // resizeTextView sets the frame (the box size) itself
        tv.textContainer?.heightTracksTextView = false
        tv.textContainer?.lineFragmentPadding = 0
        tv.maxSize = CGSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        tv.minSize = CGSize(width: 4, height: 4)
        tv.focusRingType = .none
        tv.drawsBackground = false   // the canvas draws the box (background + border) behind the text
        configure(tv, s)
        tv.string = text
        tv.delegate = self
        addSubview(tv)
        textView = tv
        resizeTextView()
        window?.makeFirstResponder(tv)
        // Always a visible caret: where you clicked, or at the end (selecting all hid the caret behind a highlight).
        if let c = caretAt { placeCaret(at: c) } else { tv.setSelectedRange(NSRange(location: (text as NSString).length, length: 0)) }
        tv.openedAt = ProcessInfo.processInfo.systemUptime
        needsDisplay = true
        delegate?.canvasStateChanged()
    }

    private func configure(_ tv: NSTextView, _ s: Style) {
        let color = Renderer.textColor(s).srgb
        tv.font = Renderer.font(s)
        tv.alignment = [.left, .center, .right][s.hAlign.rawValue] as NSTextAlignment
        tv.textColor = color
        // macOS's own caret was drawn half a line off in vertically aligned boxes; BoxTextView draws its own.
        tv.insertionPointColor = .clear
        (tv as? BoxTextView)?.caretColor = color
        tv.typingAttributes = Renderer.textAttributes(s)
        if let storage = tv.textStorage, storage.length > 0 {
            storage.setAttributes(Renderer.textAttributes(s), range: NSRange(location: 0, length: storage.length))
        }
        tv.textContainerInset = Renderer.boxPadding(s)
        // The container is always exactly the box width (set in resizeTextView) so alignment matches the render.
        tv.isHorizontallyResizable = false
        tv.textContainer?.widthTracksTextView = false
    }

    private func resizeTextView() {
        guard let tv = textView, let s = editingStyle, let lm = tv.layoutManager, let tc = tv.textContainer else { return }
        let pad = Renderer.boxPadding(s)
        let minH = Renderer.textSize(" ", s).height
        let natural = Renderer.measuredText(tv.string, s, width: editingBox.maxWidth).width
        // Box width shown = what it will be after you finish; the container gets 2pt slack so the
        // last character never wraps early from rounding.
        let textW = editingBox.wrapWidth ?? max(natural, editingBox.minSize.width, minEditingWidth(s))
        editingShownWidth = textW
        let containerW = editingBox.wrapWidth ?? textW + 2
        tc.containerSize = CGSize(width: containerW, height: .greatestFiniteMagnitude)
        lm.ensureLayout(for: tc)
        let textOnly = max(Renderer.measuredText(tv.string, s, width: editingBox.layoutLimit).height, minH)
        let textH = max(textOnly, editingBox.minSize.height)
        let offset = ((textH - textOnly) * [0, 0.5, 1][s.vAlign.rawValue]).rounded(.down)   // same as Renderer.verticalOffset
        (tv as? BoxTextView)?.verticalOffset = offset
        // Middle/bottom alignment = a bigger top inset. This is the standard API, so the caret, selection and
        // click-to-place all follow it. (An overridden textContainerOrigin moved the text but not macOS's caret,
        // which stayed where top-aligned text would be.)
        let inset = NSSize(width: pad.width, height: pad.height + offset)
        if tv.textContainerInset != inset { tv.textContainerInset = inset }
        let old = tv.frame
        tv.setFrameOrigin(CGPoint(x: editingOrigin.x - pad.width, y: editingOrigin.y - pad.height))
        tv.setFrameSize(CGSize(width: containerW + pad.width * 2, height: textH + pad.height * 2))
        invalidate(old, tv.frame)
    }

    func textDidChange(_ notification: Notification) {
        resizeTextView()
        needsDisplay = true
    }

    func textView(_ textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        if selector == #selector(NSResponder.insertNewline(_:)) {
            if NSApp.currentEvent?.modifierFlags.contains(.shift) == true {
                textView.insertNewlineIgnoringFieldEditor(nil)
            } else {
                commitTextEditing()
            }
            return true
        }
        if selector == #selector(NSResponder.cancelOperation(_:)) {
            commitTextEditing()
            let keep = selectedID
            setTool(.select)
            selectedID = keep
            return true
        }
        return false
    }

    func commitTextEditing() {
        guard let tv = textView, let s = editingStyle else { return }
        let str = tv.string
        let id = editingID
        let boxAsMade = editingBox
        // The box keeps the width you saw while typing: finishing never shrinks or shifts it.
        var finalBox = editingBox
        if finalBox.wrapWidth == nil { finalBox.minSize.width = max(finalBox.minSize.width, editingShownWidth) }
        let shape = Shape.text(editingOrigin, str, finalBox)
        textView = nil
        editingID = nil
        editingStyle = nil
        editingBox = .auto
        tv.delegate = nil
        window?.makeFirstResponder(self)
        tv.removeFromSuperview()
        defer { needsDisplay = true; displayIfNeeded() }   // repaint everything now that the editor is gone
        window?.undoManager?.removeAllActions(withTarget: tv)
        window?.undoManager?.removeAllActions(withTarget: tv.textStorage as Any)

        // An empty box survives if you can see or grab it: it has a fill/border, or you drew it to a size.
        // Only an empty, invisible click-made box is discarded.
        let isEmpty = str.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && !Renderer.hasBox(s) && boxAsMade.minSize == .zero && boxAsMade.wrapWidth == nil
        if let id, let old = doc.annotation(id: id) {
            if isEmpty {
                doc.registerUndo(doc.snapshot())
                doc.remove(id: id)
                changed()
            } else {
                var a = old
                a.shape = shape
                a.style = s
                if a != old {
                    doc.registerUndo(doc.snapshot())
                    doc.update(a)
                    changed()
                }
                selectedID = id   // keep the box selected: drag it, resize it, restyle it, or ⌫
            }
        } else if !isEmpty {
            let a = Annotation(shape: shape, style: s)
            doc.registerUndo(doc.snapshot())
            doc.annotations.append(a)
            selectedID = a.id
            changed()
        }
        needsDisplay = true
        delegate?.canvasStateChanged()
    }
}


/// The inline text editor. Clicks near its edges fall through to the canvas so the box's resize
/// handles stay grabbable while you type.
final class BoxTextView: NSTextView {
    var edgeMargin: () -> CGFloat = { 6 }
    /// How far middle/bottom alignment pushes the text down (applied as extra top inset).
    var verticalOffset: CGFloat = 0
    /// When the box was opened for editing (uptime).
    var openedAt: TimeInterval = 0

    // MARK: Caret
    // macOS draws its caret separately from the text, and in boxes with vertical alignment it landed about half a
    // line too high even though every geometry API agreed with the text. So the system caret is hidden and the caret
    // is drawn here, from the same layout that draws the glyphs.

    /// Pasting a picture (no text on the clipboard) while typing in a box drops it onto the screenshot instead.
    override func paste(_ sender: Any?) {
        let pb = CanvasView.pasteboard
        if pb.string(forType: .string) == nil, CanvasView.canReadImage(pb), let canvas = superview as? CanvasView {
            canvas.paste(sender)
        } else if pb == .general {
            super.paste(sender)
        } else {
            _ = readSelection(from: pb, type: .string)   // self-test pasteboard
            didChangeText()
        }
    }

    var caretColor: NSColor = .labelColor
    /// Tests draw the caret without a key window.
    var showsCaretForTesting = false
    private(set) var caretOn = true
    private var blinkTimer: Timer?

    private var caretActive: Bool {
        showsCaretForTesting || (window?.isKeyWindow == true && window?.firstResponder === self)
    }

    /// The caret, in this view's coordinates (zero width; nil while text is selected).
    func caretRect() -> CGRect? {
        guard let lm = layoutManager, let tc = textContainer else { return nil }
        let sel = selectedRange()
        guard sel.length == 0 else { return nil }
        lm.ensureLayout(for: tc)
        let text = string as NSString
        let len = text.length
        let o = textContainerOrigin
        if len == 0 || (sel.location >= len && text.character(at: len - 1) == 10) {
            // Empty box, or after a final newline: the empty last line.
            let line = lm.extraLineFragmentRect
            let x: CGFloat
            switch alignment {
            case .center: x = line.midX
            case .right: x = line.maxX
            default: x = line.minX
            }
            return CGRect(x: o.x + x, y: o.y + line.minY, width: 0, height: line.height)
        }
        let atEnd = sel.location >= len
        let ci = atEnd ? len - 1 : sel.location
        let gi = lm.glyphIndexForCharacter(at: ci)
        let line = lm.lineFragmentRect(forGlyphAt: gi, effectiveRange: nil)
        let glyph = lm.boundingRect(forGlyphRange: NSRange(location: gi, length: 1), in: tc)
        return CGRect(x: o.x + (atEnd ? glyph.maxX : glyph.minX), y: o.y + line.minY, width: 0, height: line.height)
    }

    var caretWidth: CGFloat { 2 / max(enclosingScrollView?.magnification ?? 1, 0.05) }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        guard caretActive, caretOn, let r = caretRect() else { return }
        caretColor.setFill()
        CGRect(x: r.minX - caretWidth / 2, y: r.minY, width: caretWidth, height: r.height).fill()
    }

    /// Hide the old-style caret too.
    override func drawInsertionPoint(in rect: NSRect, color: NSColor, turnedOn flag: Bool) {}

    override func didAddSubview(_ subview: NSView) {
        super.didAddSubview(subview)
        if NSStringFromClass(type(of: subview)).contains("InsertionIndicator") { subview.alphaValue = 0 }
    }

    /// Solid while you type or move the caret; blinks when idle.
    func restartBlink() {
        caretOn = true
        needsDisplay = true
        blinkTimer?.invalidate()
        guard window != nil else { return }
        blinkTimer = Timer.scheduledTimer(withTimeInterval: 0.53, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.caretOn.toggle()
                self.needsDisplay = true
            }
        }
    }

    override func setSelectedRanges(_ ranges: [NSValue], affinity: NSSelectionAffinity, stillSelecting: Bool) {
        super.setSelectedRanges(ranges, affinity: affinity, stillSelecting: stillSelecting)
        restartBlink()
    }

    override func didChangeText() {
        super.didChangeText()
        restartBlink()
    }

    override func becomeFirstResponder() -> Bool {
        defer { restartBlink() }
        return super.becomeFirstResponder()
    }

    override func resignFirstResponder() -> Bool {
        needsDisplay = true
        return super.resignFirstResponder()
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window == nil { blinkTimer?.invalidate(); blinkTimer = nil }
    }

    /// The second click of the double-click that opened this box places the caret instead of selecting a word.
    /// Later double-clicks select words as usual.
    static func isOpeningDoubleClick(_ e: NSEvent, openedAt: TimeInterval) -> Bool {
        e.clickCount == 2 && e.timestamp - openedAt < NSEvent.doubleClickInterval + 0.1
    }

    override func mouseDown(with event: NSEvent) {
        if Self.isOpeningDoubleClick(event, openedAt: openedAt) {
            let i = characterIndexForInsertion(at: convert(event.locationInWindow, from: nil))
            let n = (string as NSString).length
            setSelectedRange(NSRange(location: i == NSNotFound ? n : min(max(i, 0), n), length: 0))
            openedAt = 0
            return
        }
        super.mouseDown(with: event)
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        let m = edgeMargin()
        if frame.contains(point) && !frame.insetBy(dx: m, dy: m).contains(point) { return nil }
        return super.hitTest(point)
    }
}
