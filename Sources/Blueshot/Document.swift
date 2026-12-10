import AppKit
import UniformTypeIdentifiers

/// One screenshot being edited: the base bitmap plus vector annotations, with snapshot-based undo.
final class EditorDocument {
    struct Snapshot {
        let image: CGImage
        let annotations: [Annotation]
    }

    private(set) var image: CGImage
    /// Pixels per point (2 on Retina captures).
    let scale: CGFloat
    var annotations: [Annotation] = []

    private var undoStack: [Snapshot] = []
    private var redoStack: [Snapshot] = []
    private let undoLimit = 500

    init(image: CGImage, scale: CGFloat) {
        self.image = image
        self.scale = max(scale, 1)
    }

    /// Size in points; this is the canvas coordinate space.
    var size: CGSize { CGSize(width: CGFloat(image.width) / scale, height: CGFloat(image.height) / scale) }

    // MARK: Undo

    func snapshot() -> Snapshot { Snapshot(image: image, annotations: annotations) }

    func registerUndo(_ s: Snapshot) {
        undoStack.append(s)
        if undoStack.count > undoLimit { undoStack.removeFirst() }
        redoStack.removeAll()
    }

    var canUndo: Bool { !undoStack.isEmpty }
    var canRedo: Bool { !redoStack.isEmpty }

    @discardableResult func undo() -> Bool {
        guard let s = undoStack.popLast() else { return false }
        redoStack.append(snapshot())
        restore(s)
        return true
    }

    @discardableResult func redo() -> Bool {
        guard let s = redoStack.popLast() else { return false }
        undoStack.append(snapshot())
        restore(s)
        return true
    }

    private func restore(_ s: Snapshot) {
        image = s.image
        annotations = s.annotations
    }

    // MARK: Annotations

    func index(of id: UUID?) -> Int? {
        guard let id else { return nil }
        return annotations.firstIndex { $0.id == id }
    }

    func annotation(id: UUID?) -> Annotation? { index(of: id).map { annotations[$0] } }

    func update(_ a: Annotation) {
        if let i = index(of: a.id) { annotations[i] = a }
    }

    func remove(id: UUID) { annotations.removeAll { $0.id == id } }

    /// Steps are numbered in the order they were placed (not layer order); deleting one renumbers the rest.
    func stepNumbers() -> [UUID: Int] {
        var map: [UUID: Int] = [:]
        for (i, a) in annotations.filter({ $0.shape.isStep }).sorted(by: { $0.serial < $1.serial }).enumerated() {
            map[a.id] = i + 1
        }
        return map
    }

    // MARK: Layers (index 0 = bottom)

    func canArrange(_ id: UUID?, _ op: Arrange) -> Bool {
        guard let i = index(of: id) else { return false }
        switch op {
        case .front, .forward: return i < annotations.count - 1
        case .back, .backward: return i > 0
        }
    }

    /// Several elements: can any of them move that way (past an unselected element)?
    func canArrange(_ ids: Set<UUID>, _ op: Arrange) -> Bool {
        let picked = annotations.map { ids.contains($0.id) }
        switch op {
        case .front, .forward:
            guard let first = picked.firstIndex(of: true) else { return false }
            return picked[first...].contains(false)
        case .back, .backward:
            guard let last = picked.lastIndex(of: true) else { return false }
            return picked[...last].contains(false)
        }
    }

    /// Moves several elements together, keeping their order among themselves. One undo step.
    @discardableResult func arrange(_ ids: Set<UUID>, _ op: Arrange) -> Bool {
        guard canArrange(ids, op) else { return false }
        registerUndo(snapshot())
        let isPicked = { (a: Annotation) in ids.contains(a.id) }
        switch op {
        case .front: annotations = annotations.filter { !isPicked($0) } + annotations.filter(isPicked)
        case .back: annotations = annotations.filter(isPicked) + annotations.filter { !isPicked($0) }
        case .forward:
            var i = annotations.count - 2
            while i >= 0 {
                if isPicked(annotations[i]) && !isPicked(annotations[i + 1]) { annotations.swapAt(i, i + 1) }
                i -= 1
            }
        case .backward:
            var i = 1
            while i < annotations.count {
                if isPicked(annotations[i]) && !isPicked(annotations[i - 1]) { annotations.swapAt(i, i - 1) }
                i += 1
            }
        }
        return true
    }

    /// Changes stacking order with one undo step. Returns false if nothing moved.
    @discardableResult func arrange(_ id: UUID?, _ op: Arrange) -> Bool {
        guard canArrange(id, op), let i = index(of: id) else { return false }
        registerUndo(snapshot())
        let a = annotations.remove(at: i)
        switch op {
        case .front: annotations.append(a)
        case .back: annotations.insert(a, at: 0)
        case .forward: annotations.insert(a, at: i + 1)
        case .backward: annotations.insert(a, at: i - 1)
        }
        return true
    }

    var nextStepNumber: Int { annotations.filter { $0.shape.isStep }.count + 1 }

    // MARK: Crop

    /// Crops to `rect` (points). Registers its own undo. Returns false if the rect is empty.
    @discardableResult func crop(to rect: CGRect) -> Bool {
        let r = rect.standardized.intersection(CGRect(origin: .zero, size: size))
        guard !r.isNull else { return false }
        let x0 = (r.minX * scale).rounded(), y0 = (r.minY * scale).rounded()
        let x1 = (r.maxX * scale).rounded(), y1 = (r.maxY * scale).rounded()
        guard x1 - x0 >= 1, y1 - y0 >= 1,
              let cropped = image.cropping(to: CGRect(x: x0, y: y0, width: x1 - x0, height: y1 - y0))
        else { return false }
        registerUndo(snapshot())
        image = cropped
        let dx = -x0 / scale, dy = -y0 / scale
        annotations = annotations.map { a in
            var b = a
            b.shape = a.shape.offsetBy(dx: dx, dy: dy)
            return b
        }
        return true
    }

    // MARK: Export

    /// Flattens image + annotations at full pixel resolution.
    func render() -> CGImage? {
        let w = image.width, h = image.height
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        else { return nil }
        ctx.interpolationQuality = .high
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))

        // Switch to top-left-origin point space, the same space the canvas draws in.
        ctx.scaleBy(x: scale, y: scale)
        ctx.translateBy(x: 0, y: size.height)
        ctx.scaleBy(x: 1, y: -1)

        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: ctx, flipped: true)
        Renderer.drawAll(annotations, numbers: stepNumbers(), in: ctx)
        NSGraphicsContext.restoreGraphicsState()
        return ctx.makeImage()
    }
}

// MARK: - Clipboard & files

enum ImageExport {
    /// Overridable so the self-test never touches the user's real clipboard.
    nonisolated(unsafe) static var pasteboard: NSPasteboard = .general

    static func bitmap(_ img: CGImage, pointSize: CGSize) -> NSBitmapImageRep {
        let rep = NSBitmapImageRep(cgImage: img)
        rep.size = pointSize   // records 144 dpi for Retina, so Apple apps size it correctly
        return rep
    }

    static func copyToClipboard(_ img: CGImage, pointSize: CGSize) {
        let rep = bitmap(img, pointSize: pointSize)
        let item = NSPasteboardItem()
        if let png = rep.representation(using: .png, properties: [:]) { item.setData(png, forType: .png) }
        if let tiff = rep.tiffRepresentation(using: .lzw, factor: 0) { item.setData(tiff, forType: .tiff) }
        item.setData(Data(), forType: NSPasteboard.PasteboardType("local.blueshot.source"))   // clipboard history credits Blueshot
        pasteboard.clearContents()
        pasteboard.writeObjects([item])
    }

    static func write(_ img: CGImage, pointSize: CGSize, to url: URL) throws {
        let rep = bitmap(img, pointSize: pointSize)
        let ext = url.pathExtension.lowercased()
        let isJPEG = ext == "jpg" || ext == "jpeg"
        guard let data = rep.representation(using: isJPEG ? .jpeg : .png,
                                            properties: isJPEG ? [.compressionFactor: 0.9] : [:])
        else { throw CocoaError(.fileWriteUnknown) }
        try data.write(to: url, options: .atomic)
    }

    static func load(url: URL) -> (CGImage, CGFloat)? {
        guard let src = CGImageSourceCreateWithURL(url as CFURL, nil),
              let img = CGImageSourceCreateImageAtIndex(src, 0, nil) else { return nil }
        let props = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any]
        let dpi = (props?[kCGImagePropertyDPIWidth] as? NSNumber)?.doubleValue ?? 72
        return (img, CGFloat(min(max((dpi / 72).rounded(), 1), 3)))
    }
}

// MARK: - Remembered tool settings

@MainActor
final class StyleStore {
    static let shared = StyleStore()
    private let defaults = UserDefaults.standard

    var color: NSColor
    var highlighterColor: NSColor
    var lineWidth: CGFloat
    var fontSize: CGFloat
    var fillColor: [Tool: NSColor] = [:]   // rect / ellipse / text background; absent = none
    var borderColor: NSColor?              // text-box border
    var pictureBorderColor: NSColor?       // pasted-picture frame; nil = no border
    var pictureBorderWidth: CGFloat
    var bold: Bool
    var italic: Bool
    var underline: Bool
    var hAlign: TextHAlign
    var vAlign: TextVAlign
    var arrowHeads: ArrowHeads
    var outline: [Tool: Bool] = [:]   // rectangle / ellipse; absent = shown
    var lastTool: Tool
    private static let fillTools: [Tool] = [.rectangle, .ellipse, .text]

    private init() {
        color = Self.loadColor(defaults, "color") ?? Palette.red
        highlighterColor = Self.loadColor(defaults, "highlighterColor") ?? Palette.yellow
        let w = defaults.double(forKey: "lineWidth")
        lineWidth = w > 0 ? CGFloat(w) : 3
        let f = defaults.double(forKey: "fontSize")
        fontSize = f > 0 ? CGFloat(f) : 20
        for t in Self.fillTools {
            if let c = Self.loadColor(defaults, "fillColor.\(t)") { fillColor[t] = c }
        }
        borderColor = Self.loadColor(defaults, "borderColor.text")
        pictureBorderColor = Self.loadColor(defaults, "borderColor.picture")
        let pw = defaults.double(forKey: "picture.borderWidth")
        pictureBorderWidth = pw > 0 ? CGFloat(pw) : 3
        bold = defaults.object(forKey: "text.bold") as? Bool ?? true
        italic = defaults.bool(forKey: "text.italic")
        underline = defaults.bool(forKey: "text.underline")
        hAlign = TextHAlign(rawValue: defaults.integer(forKey: "text.hAlign")) ?? .left
        vAlign = TextVAlign(rawValue: defaults.integer(forKey: "text.vAlign")) ?? .top
        arrowHeads = ArrowHeads(rawValue: defaults.integer(forKey: "arrow.heads")) ?? .end
        for t in Tool.allCases where t.usesOutline { outline[t] = defaults.object(forKey: "outline.\(t)") as? Bool }
        lastTool = Tool(rawValue: defaults.object(forKey: "lastTool") as? Int ?? -1) ?? .rectangle
        if lastTool == .crop { lastTool = .rectangle }
    }

    func style(for tool: Tool) -> Style {
        if tool == .picture {
            return Style(color: .clear, lineWidth: pictureBorderWidth, fontSize: fontSize, borderColor: pictureBorderColor)
        }
        return Style(color: tool == .highlighter ? highlighterColor : color,
              lineWidth: lineWidth,
              fontSize: fontSize,
              fillColor: tool.usesFill ? fillColor[tool] : nil,
              borderColor: tool.usesBorder ? borderColor : nil,
              bold: bold, italic: italic, underline: underline, hAlign: hAlign, vAlign: vAlign,
              arrowHeads: tool.usesArrowHeads ? arrowHeads : .end,
              outline: tool.usesOutline ? outline[tool] ?? true : true)
    }

    func update(for tool: Tool, _ mutate: (inout Style) -> Void) {
        var s = style(for: tool)
        mutate(&s)
        if tool == .picture {    // pictures remember their own border, separate from text boxes and line widths
            pictureBorderColor = s.borderColor
            pictureBorderWidth = s.lineWidth
            save()
            return
        }
        if tool == .highlighter { highlighterColor = s.color } else { color = s.color }
        lineWidth = s.lineWidth
        fontSize = s.fontSize
        if tool.usesFill { fillColor[tool] = s.fillColor }
        if tool.usesBorder { borderColor = s.borderColor }
        if tool.usesFont {
            bold = s.bold; italic = s.italic; underline = s.underline; hAlign = s.hAlign; vAlign = s.vAlign
        }
        if tool.usesArrowHeads { arrowHeads = s.arrowHeads }
        if tool.usesOutline { outline[tool] = s.outline }
        save()
    }

    func save() {
        Self.saveColor(defaults, "color", color)
        Self.saveColor(defaults, "highlighterColor", highlighterColor)
        defaults.set(Double(lineWidth), forKey: "lineWidth")
        defaults.set(Double(fontSize), forKey: "fontSize")
        for t in Self.fillTools { Self.saveColor(defaults, "fillColor.\(t)", fillColor[t]) }
        Self.saveColor(defaults, "borderColor.text", borderColor)
        Self.saveColor(defaults, "borderColor.picture", pictureBorderColor)
        defaults.set(Double(pictureBorderWidth), forKey: "picture.borderWidth")
        defaults.set(bold, forKey: "text.bold")
        defaults.set(italic, forKey: "text.italic")
        defaults.set(underline, forKey: "text.underline")
        defaults.set(hAlign.rawValue, forKey: "text.hAlign")
        defaults.set(vAlign.rawValue, forKey: "text.vAlign")
        defaults.set(arrowHeads.rawValue, forKey: "arrow.heads")
        for t in Tool.allCases where t.usesOutline { defaults.set(outline[t] ?? true, forKey: "outline.\(t)") }
        defaults.set(lastTool.rawValue, forKey: "lastTool")
    }

    var lastSaveDirectory: URL? {
        get { defaults.string(forKey: "lastSaveDirectory").map { URL(fileURLWithPath: $0, isDirectory: true) } }
        set { defaults.set(newValue?.path, forKey: "lastSaveDirectory") }
    }

    private static func loadColor(_ d: UserDefaults, _ key: String) -> NSColor? {
        guard let c = d.array(forKey: key) as? [Double], c.count == 4 else { return nil }
        return NSColor(srgbRed: c[0], green: c[1], blue: c[2], alpha: c[3])
    }

    private static func saveColor(_ d: UserDefaults, _ key: String, _ color: NSColor?) {
        guard let color else { d.removeObject(forKey: key); return }
        let c = color.srgb
        d.set([c.redComponent, c.greenComponent, c.blueComponent, c.alphaComponent].map(Double.init), forKey: key)
    }
}
