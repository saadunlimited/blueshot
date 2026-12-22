import AppKit
import UniformTypeIdentifiers

/// Centres the canvas when it is smaller than the viewport.
final class CenteringClipView: NSClipView {
    override func constrainBoundsRect(_ proposedBounds: NSRect) -> NSRect {
        var r = super.constrainBoundsRect(proposedBounds)
        guard let doc = documentView else { return r }
        let f = doc.frame
        if r.width > f.width { r.origin.x = (f.width - r.width) / 2 }
        if r.height > f.height { r.origin.y = (f.height - r.height) / 2 }
        return r
    }

    /// The canvas is exactly as big as the screenshot, so clicks on the grey area around it land here. Hand them
    /// to the canvas when they're meant for something on it, like a text box hanging over the edge.
    override func hitTest(_ point: NSPoint) -> NSView? {
        let hit = super.hitTest(point)
        guard hit === self, let canvas = documentView as? CanvasView else { return hit }
        return canvas.viewForClickOutside(at: canvas.convert(point, from: superview)) ?? hit
    }
}

final class ColorSwatch: NSView {
    let color: NSColor
    var isSelected = false { didSet { needsDisplay = true } }
    var isEnabled = true { didSet { alphaValue = isEnabled ? 1 : 0.35 } }
    var onClick: (() -> Void)?

    init(color: NSColor, name: String) {
        self.color = color
        super.init(frame: CGRect(x: 0, y: 0, width: 22, height: 22))
        toolTip = name
        translatesAutoresizingMaskIntoConstraints = false
        widthAnchor.constraint(equalToConstant: 22).isActive = true
        heightAnchor.constraint(equalToConstant: 22).isActive = true
    }

    required init?(coder: NSCoder) { fatalError() }

    override func draw(_ dirtyRect: NSRect) {
        let dot = NSBezierPath(ovalIn: bounds.insetBy(dx: 4, dy: 4))
        color.setFill()
        dot.fill()
        NSColor.black.withAlphaComponent(0.25).setStroke()
        dot.lineWidth = 1
        dot.stroke()
        if isSelected {
            let ring = NSBezierPath(ovalIn: bounds.insetBy(dx: 1, dy: 1))
            ring.lineWidth = 2
            NSColor.controlAccentColor.setStroke()
            ring.stroke()
        }
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func mouseDown(with event: NSEvent) { if isEnabled { onClick?() } }
}

@MainActor
final class EditorWindowController: NSWindowController, NSWindowDelegate, CanvasViewDelegate, NSMenuItemValidation {
    private static var openEditors: [EditorWindowController] = []
    static var hasOpenEditors: Bool { !openEditors.isEmpty }
    static var unexportedCount: Int { openEditors.filter(\.hasUnexportedChanges).count }
    /// The app the user was in before capturing; focus goes back there when the last editor closes.
    static var returnApp: NSRunningApplication?

    let doc: EditorDocument
    let canvas: CanvasView
    private let scrollView = NSScrollView()
    let toolSidebar = ToolSidebar()
    private(set) var swatches: [ColorSwatch] = []
    private let colorWell = NSColorWell(style: .minimal)
    let widthControl = NSSegmentedControl()
    /// Arrows: head at the end, at the start, or at both ends.
    let arrowHeadsControl = NSSegmentedControl()
    private let fillButton = ColorMenuButton(caption: "Fill", toolTip: "Fill colour for shapes, background for text boxes")
    let borderButton = ColorMenuButton(caption: "Border", toolTip: "Outline of rectangles and ellipses (None hides it once the shape has a Fill), border of text boxes and pasted pictures")
    private enum PanelTarget { case fill, border }
    private var panelTarget: PanelTarget?
    private let fontPopup = NSPopUpButton(frame: .zero, pullsDown: false)
    /// One size down / up, next to the size menu.
    let fontStepControl = NSSegmentedControl()
    private let formatControl = NSSegmentedControl()
    private let hAlignControl = NSSegmentedControl()
    private let vAlignControl = NSSegmentedControl()
    private(set) var textBar: NSView?
    private let textCaption = NSTextField(labelWithString: "Text")
    private let hintLabel = NSTextField(labelWithString: "")
    private let zoomLabel = NSTextField(labelWithString: "")
    private var toolbarView: NSView!
    private var statusView: NSView!

    private(set) var changeCount = 0
    private(set) var exportedChangeCount = 0
    var hasUnexportedChanges: Bool { changeCount != exportedChangeCount }
    private var store: StyleStore { .shared }

    // MARK: Lifecycle

    static func open(image: CGImage, scale: CGFloat) {
        let controller = EditorWindowController(doc: EditorDocument(image: image, scale: scale))
        openEditors.append(controller)
        let overFullScreen = Self.frontAppIsFullScreen()
        NSApp.setActivationPolicy(.regular)
        controller.positionWindow()
        controller.showWindow(nil)
        controller.window?.makeKeyAndOrderFront(nil)
        NSApp.activate()
        controller.window?.makeFirstResponder(controller.canvas)
        Diagnostics.log("editor opened overFullScreen=\(overFullScreen) \(Diagnostics.state(controller.window))")
        // Over another app's full-screen space (a video, say) macOS can leave the editor on screen without
        // Blueshot becoming the active app; context menus and shortcuts then go nowhere. Make sure it takes.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { [weak controller] in
            MainActor.assumeIsolated { controller?.ensureFrontmost(reason: "open") }
        }
    }

    /// Becomes the active app with this editor as the key window, if it isn't already.
    func ensureFrontmost(reason: String) {
        guard let window, window.isVisible, !Headless.active else { return }
        guard !NSApp.isActive || !window.isKeyWindow else { return }
        Diagnostics.log("ensureFrontmost(\(reason)) before: \(Diagnostics.state(window))")
        NSRunningApplication.current.activate(options: [.activateAllWindows])
        NSApp.activate()
        window.makeKeyAndOrderFront(nil)
        window.makeFirstResponder(canvas)
        Diagnostics.log("ensureFrontmost(\(reason)) after: \(Diagnostics.state(window))")
    }

    /// Whether the frontmost app has a window covering a whole screen (a full-screen video or app).
    private static func frontAppIsFullScreen() -> Bool {
        guard let pid = NSWorkspace.shared.frontmostApplication?.processIdentifier,
              pid != ProcessInfo.processInfo.processIdentifier,
              let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]]
        else { return false }
        let screens = NSScreen.screens.map(\.frame.size)
        return list.contains { w in
            guard (w[kCGWindowOwnerPID as String] as? Int32) == pid, (w[kCGWindowLayer as String] as? Int) == 0,
                  let b = w[kCGWindowBounds as String] as? [String: CGFloat] else { return false }
            return screens.contains { $0.width == b["Width"] && $0.height == b["Height"] }
        }
    }

    static func closeAll() {
        for e in openEditors { e.window?.performClose(nil) }
    }

    init(doc: EditorDocument) {
        self.doc = doc
        canvas = CanvasView(doc: doc)
        let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 900, height: 600),
                              styleMask: [.titled, .closable, .miniaturizable, .resizable],
                              backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.tabbingMode = .disallowed
        // Lets the editor open on top of a full-screen app (a video, say) instead of fighting its space.
        window.collectionBehavior.insert(.fullScreenAuxiliary)
        window.title = "Blueshot"
        window.subtitle = "\(doc.image.width) × \(doc.image.height) px"
        super.init(window: window)
        window.delegate = self
        canvas.delegate = self
        buildUI()
        canvas.setTool(store.lastTool)
        sizeWindowToFit()
    }

    required init?(coder: NSCoder) { fatalError() }

    // MARK: UI

    private func buildUI() {
        guard let window else { return }
        let content = NSView()
        window.contentView = content

        toolbarView = makeToolbar()
        statusView = makeStatusBar()

        scrollView.contentView = CenteringClipView()
        scrollView.documentView = canvas
        scrollView.hasVerticalScroller = true
        scrollView.hasHorizontalScroller = true
        scrollView.autohidesScrollers = true
        scrollView.allowsMagnification = true
        scrollView.minMagnification = 0.1
        scrollView.maxMagnification = 8
        scrollView.borderType = .noBorder
        scrollView.drawsBackground = true
        scrollView.backgroundColor = .underPageBackgroundColor

        let topLine = NSBox(), bottomLine = NSBox()
        topLine.boxType = .separator
        bottomLine.boxType = .separator

        let sideLine = NSBox()
        sideLine.boxType = .separator
        toolSidebar.onPick = { [weak self] t in
            guard let self else { return }
            self.canvas.setTool(t)
            self.window?.makeFirstResponder(self.canvas)
        }

        for v in [toolbarView!, topLine, toolSidebar, sideLine, scrollView, bottomLine, statusView!] {
            v.translatesAutoresizingMaskIntoConstraints = false
            content.addSubview(v)
        }
        NSLayoutConstraint.activate([
            toolbarView.topAnchor.constraint(equalTo: content.topAnchor),
            toolbarView.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            toolbarView.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            topLine.topAnchor.constraint(equalTo: toolbarView.bottomAnchor),
            topLine.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            topLine.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            toolSidebar.topAnchor.constraint(equalTo: topLine.bottomAnchor),
            toolSidebar.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            toolSidebar.bottomAnchor.constraint(equalTo: bottomLine.topAnchor),
            sideLine.topAnchor.constraint(equalTo: topLine.bottomAnchor),
            sideLine.bottomAnchor.constraint(equalTo: bottomLine.topAnchor),
            sideLine.leadingAnchor.constraint(equalTo: toolSidebar.trailingAnchor),
            sideLine.widthAnchor.constraint(equalToConstant: 1),
            scrollView.topAnchor.constraint(equalTo: topLine.bottomAnchor),
            scrollView.leadingAnchor.constraint(equalTo: sideLine.trailingAnchor),
            scrollView.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            bottomLine.topAnchor.constraint(equalTo: scrollView.bottomAnchor),
            bottomLine.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            bottomLine.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            statusView.topAnchor.constraint(equalTo: bottomLine.bottomAnchor),
            statusView.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            statusView.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            statusView.bottomAnchor.constraint(equalTo: content.bottomAnchor),
        ])

        NotificationCenter.default.addObserver(forName: NSScrollView.didEndLiveMagnifyNotification,
                                               object: scrollView, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.magnificationChanged() }
        }
    }

    private func separator() -> NSView {
        let box = NSBox()
        box.boxType = .separator
        box.translatesAutoresizingMaskIntoConstraints = false
        box.widthAnchor.constraint(equalToConstant: 1).isActive = true
        box.heightAnchor.constraint(equalToConstant: 22).isActive = true
        return box
    }

    /// → / ← / ↔ drawn to the same, longer length (the stock ↔ symbol is much shorter than → and ←).
    static func arrowImage(_ h: ArrowHeads) -> NSImage {
        let size = NSSize(width: 24, height: 14)
        let img = NSImage(size: size, flipped: false) { _ in
            let y = size.height / 2, left: CGFloat = 1.5, right = size.width - 1.5, head: CGFloat = 4.5
            let path = NSBezierPath()
            path.lineWidth = 1.6
            path.lineCapStyle = .round
            path.lineJoinStyle = .round
            path.move(to: CGPoint(x: left, y: y))
            path.line(to: CGPoint(x: right, y: y))
            if h.atEnd {
                path.move(to: CGPoint(x: right - head, y: y + head))
                path.line(to: CGPoint(x: right, y: y))
                path.line(to: CGPoint(x: right - head, y: y - head))
            }
            if h.atStart {
                path.move(to: CGPoint(x: left + head, y: y + head))
                path.line(to: CGPoint(x: left, y: y))
                path.line(to: CGPoint(x: left + head, y: y - head))
            }
            NSColor.black.setStroke()
            path.stroke()
            return true
        }
        img.isTemplate = true
        return img
    }

    private static func lineImage(_ thickness: CGFloat) -> NSImage {
        let img = NSImage(size: NSSize(width: 20, height: 14), flipped: false) { _ in
            NSColor.black.setFill()
            NSBezierPath(roundedRect: NSRect(x: 2, y: (14 - thickness) / 2, width: 16, height: thickness),
                         xRadius: thickness / 2, yRadius: thickness / 2).fill()
            return true
        }
        img.isTemplate = true
        return img
    }

    private func makeToolbar() -> NSView {

        let swatchStack = NSStackView()
        swatchStack.orientation = .horizontal
        swatchStack.spacing = 0
        for (name, color) in Palette.colors {
            let s = ColorSwatch(color: color, name: name)
            s.onClick = { [weak self] in self?.setColor(color) }
            swatches.append(s)
            swatchStack.addArrangedSubview(s)
        }
        colorWell.target = self
        colorWell.action = #selector(colorWellChanged(_:))
        colorWell.toolTip = "Custom colour"

        let thickness: [CGFloat] = [1.5, 2.5, 4, 6]
        widthControl.segmentCount = Palette.widths.count
        widthControl.trackingMode = .selectOne
        for i in 0..<Palette.widths.count {
            widthControl.setImage(Self.lineImage(thickness[i]), forSegment: i)
            widthControl.setWidth(30, forSegment: i)
            widthControl.setToolTip("Line width: \(Palette.widthNames[i])", forSegment: i)
        }
        widthControl.target = self
        widthControl.action = #selector(widthPicked(_:))

        arrowHeadsControl.segmentCount = ArrowHeads.allCases.count
        arrowHeadsControl.trackingMode = .selectOne
        for h in ArrowHeads.allCases {
            let tip = switch h {
            case .end: "Arrowhead at the end"
            case .start: "Arrowhead at the start"
            case .both: "Arrowheads at both ends"
            }
            let img = Self.arrowImage(h)
            img.accessibilityDescription = tip
            arrowHeadsControl.setImage(img, forSegment: h.rawValue)
            arrowHeadsControl.setToolTip(tip, forSegment: h.rawValue)
            arrowHeadsControl.setWidth(36, forSegment: h.rawValue)
        }
        arrowHeadsControl.target = self
        arrowHeadsControl.action = #selector(arrowHeadsPicked(_:))

        fillButton.onChange = { [weak self] c in self?.changeStyle { $0.fillColor = c } }
        borderButton.onChange = { [weak self] c in self?.borderPicked(c) }
        fillButton.onCustom = { [weak self] in self?.openColorPanel(.fill) }
        borderButton.onCustom = { [weak self] in self?.openColorPanel(.border) }

        fontPopup.addItems(withTitles: Palette.fontSizes.map { "\(Int($0)) pt" })
        fontPopup.toolTip = "Text size"
        fontPopup.target = self
        fontPopup.action = #selector(fontPicked(_:))

        let saveButton = NSButton(title: "Save…", target: self, action: #selector(saveImage(_:)))
        saveButton.toolTip = "Save as PNG or JPEG (⌘S)"
        let copyButton = NSButton(title: "Copy", target: self, action: #selector(copyImage(_:)))
        copyButton.image = NSImage(systemSymbolName: "doc.on.doc", accessibilityDescription: nil)
        copyButton.imagePosition = .imageLeading
        copyButton.bezelColor = .controlAccentColor
        copyButton.toolTip = "Copy to clipboard (⌘C) · ↩ copies and closes"

        let spacer = NSView()
        spacer.setContentHuggingPriority(.init(1), for: .horizontal)
        spacer.setContentCompressionResistancePriority(.init(1), for: .horizontal)

        let stack = NSStackView(views: [swatchStack, colorWell, separator(),
                                        widthControl, arrowHeadsControl, fillButton, borderButton, spacer, saveButton, copyButton])
        stack.orientation = .horizontal
        stack.alignment = .centerY
        stack.spacing = 8
        stack.edgeInsets = NSEdgeInsets(top: 8, left: 10, bottom: 8, right: 10)
        stack.setCustomSpacing(4, after: swatchStack)
        stack.setCustomSpacing(4, after: widthControl)
        stack.setHuggingPriority(.required, for: .vertical)

        // Second row for text: size, B/I/U, alignment.
        let textRow = makeTextRow()
        textBar = textRow
        let bars = NSStackView(views: [stack, textRow])
        bars.orientation = .vertical
        bars.alignment = .leading
        bars.spacing = 0
        bars.setHuggingPriority(.required, for: .vertical)
        stack.widthAnchor.constraint(equalTo: bars.widthAnchor).isActive = true
        return bars
    }

    private static func symbol(_ name: String, _ label: String) -> NSImage? {
        NSImage(systemSymbolName: name, accessibilityDescription: label)?
            .withSymbolConfiguration(.init(pointSize: 13, weight: .regular))
    }

    private func makeTextRow() -> NSView {
        let caption = textCaption
        caption.font = .systemFont(ofSize: 11, weight: .semibold)
        caption.textColor = .secondaryLabelColor

        fontStepControl.segmentCount = 2
        fontStepControl.trackingMode = .momentary
        for (i, (sym, tip)) in [("chevron.down", "Smaller text"), ("chevron.up", "Bigger text")].enumerated() {
            fontStepControl.setImage(Self.symbol(sym, tip), forSegment: i)
            fontStepControl.setWidth(30, forSegment: i)
        }
        fontStepControl.target = self
        fontStepControl.action = #selector(fontStepPicked(_:))

        formatControl.segmentCount = 3
        formatControl.trackingMode = .selectAny
        for (i, (sym, tip)) in [("bold", "Bold (⌘B)"), ("italic", "Italic (⌘I)"), ("underline", "Underline (⌘U)")].enumerated() {
            formatControl.setImage(Self.symbol(sym, tip), forSegment: i)
            formatControl.setToolTip(tip, forSegment: i)
            formatControl.setWidth(30, forSegment: i)
        }
        formatControl.target = self
        formatControl.action = #selector(formatPicked(_:))

        hAlignControl.segmentCount = 3
        hAlignControl.trackingMode = .selectOne
        for (i, (sym, tip)) in [("text.alignleft", "Align left"), ("text.aligncenter", "Align centre"),
                                ("text.alignright", "Align right")].enumerated() {
            hAlignControl.setImage(Self.symbol(sym, tip), forSegment: i)
            hAlignControl.setToolTip(tip, forSegment: i)
            hAlignControl.setWidth(30, forSegment: i)
        }
        hAlignControl.target = self
        hAlignControl.action = #selector(hAlignPicked(_:))

        vAlignControl.segmentCount = 3
        vAlignControl.trackingMode = .selectOne
        for (i, (sym, tip)) in [("align.vertical.top", "Align top"), ("align.vertical.center", "Align middle"),
                                ("align.vertical.bottom", "Align bottom")].enumerated() {
            vAlignControl.setImage(Self.symbol(sym, tip), forSegment: i)
            vAlignControl.setToolTip(tip + " (in a box taller than its text)", forSegment: i)
            vAlignControl.setWidth(30, forSegment: i)
        }
        vAlignControl.target = self
        vAlignControl.action = #selector(vAlignPicked(_:))

        let row = NSStackView(views: [caption, fontPopup, fontStepControl, formatControl, separator(), hAlignControl, vAlignControl])
        row.setCustomSpacing(4, after: fontPopup)
        row.orientation = .horizontal
        row.alignment = .centerY
        row.spacing = 8
        row.edgeInsets = NSEdgeInsets(top: 0, left: 10, bottom: 8, right: 10)
        row.setHuggingPriority(.required, for: .vertical)
        return row
    }

    @objc private func formatPicked(_ sender: NSSegmentedControl) {
        let b = sender.isSelected(forSegment: 0), i = sender.isSelected(forSegment: 1), u = sender.isSelected(forSegment: 2)
        changeStyle { $0.bold = b; $0.italic = i; $0.underline = u }
    }

    @objc private func hAlignPicked(_ sender: NSSegmentedControl) {
        guard let a = TextHAlign(rawValue: sender.selectedSegment) else { return }
        changeStyle { $0.hAlign = a }
    }

    @objc private func vAlignPicked(_ sender: NSSegmentedControl) {
        guard let a = TextVAlign(rawValue: sender.selectedSegment) else { return }
        changeStyle { $0.vAlign = a }
    }

    // ⌘B / ⌘I / ⌘U (Format menu): toggle on the selected or edited text box.
    @objc func toggleTextBold(_ sender: Any?) { if styleTargetTool.usesFont { changeStyle { $0.bold.toggle() } } }
    @objc func toggleTextItalic(_ sender: Any?) { if styleTargetTool.usesFont { changeStyle { $0.italic.toggle() } } }
    @objc func toggleTextUnderline(_ sender: Any?) { if styleTargetTool.usesFont { changeStyle { $0.underline.toggle() } } }

    private func makeStatusBar() -> NSView {
        hintLabel.font = .systemFont(ofSize: 11)
        hintLabel.textColor = .secondaryLabelColor
        hintLabel.lineBreakMode = .byTruncatingTail
        hintLabel.setContentCompressionResistancePriority(.init(100), for: .horizontal)
        let keys = NSTextField(labelWithString: "↩ Copy & Close   ⌘C Copy   ⌘S Save   ⌘W Close   Esc Select tool")
        keys.font = .systemFont(ofSize: 11)
        keys.textColor = .tertiaryLabelColor
        keys.setContentCompressionResistancePriority(.init(200), for: .horizontal)
        zoomLabel.font = .monospacedDigitSystemFont(ofSize: 11, weight: .regular)
        zoomLabel.textColor = .secondaryLabelColor
        let spacer = NSView()
        spacer.setContentHuggingPriority(.init(1), for: .horizontal)
        let stack = NSStackView(views: [hintLabel, spacer, keys, zoomLabel])
        stack.orientation = .horizontal
        stack.spacing = 14
        stack.edgeInsets = NSEdgeInsets(top: 4, left: 10, bottom: 5, right: 10)
        stack.setHuggingPriority(.required, for: .vertical)
        return stack
    }

    private func sizeWindowToFit() {
        guard let window, let content = window.contentView else { return }
        content.layoutSubtreeIfNeeded()
        let screen = NSScreen.screens.first { $0.frame.contains(NSEvent.mouseLocation) } ?? NSScreen.main
        let visible = screen?.visibleFrame ?? CGRect(x: 0, y: 0, width: 1440, height: 900)
        let chromeH = toolbarView.fittingSize.height + statusView.fittingSize.height + 2
        let chromeW = ToolSidebar.width + 1
        let minW = max(toolbarView.fittingSize.width + chromeW, 520)
        let minH = toolSidebar.requiredHeight + chromeH
        let maxW = visible.width * 0.92, maxH = visible.height * 0.92 - chromeH - 28
        let img = doc.size
        let mag = min(1, (maxW - chromeW) / img.width, maxH / img.height)
        let w = min(max(minW, ceil(img.width * mag) + chromeW), visible.width)
        let h = max(ceil(img.height * mag) + chromeH, minH)
        window.setContentSize(CGSize(width: w, height: h))
        window.contentMinSize = CGSize(width: min(minW, visible.width), height: minH)
        scrollView.magnification = mag
        updateZoomLabel()
    }

    private func positionWindow() {
        guard let window else { return }
        let screen = NSScreen.screens.first { $0.frame.contains(NSEvent.mouseLocation) } ?? NSScreen.main
        let visible = screen?.visibleFrame ?? .zero
        var f = window.frame
        let cascade = CGFloat((Self.openEditors.count - 1) % 8) * 24
        f.origin.x = visible.midX - f.width / 2 + cascade
        f.origin.y = visible.midY - f.height / 2 - cascade
        f.origin.y = max(f.origin.y, visible.minY)
        f.origin.x = max(min(f.origin.x, visible.maxX - f.width), visible.minX)
        window.setFrameOrigin(f.origin)
    }

    // MARK: Toolbar state

    /// The tool whose settings the toolbar is currently showing / editing.
    private var styleTargetTool: Tool {
        if canvas.isEditingText { return .text }
        return canvas.styleAnnotation?.tool ?? canvas.tool
    }

    private var effectiveStyle: Style {
        canvas.editingStyle ?? canvas.styleAnnotation?.style ?? store.style(for: canvas.tool)
    }

    private func syncToolbar() {
        toolSidebar.selected = canvas.tool
        let s = effectiveStyle
        let target = styleTargetTool
        for sw in swatches {
            sw.isSelected = sw.color.isClose(to: s.color)
            sw.isEnabled = target.usesColor
        }
        colorWell.color = s.color
        colorWell.isEnabled = target.usesColor
        widthControl.selectedSegment = Palette.widths.firstIndex(of: s.lineWidth) ?? -1
        widthControl.isEnabled = target.usesWidth
        let heads = arrowHeadsInPlay
        arrowHeadsControl.selectedSegment = heads?.rawValue ?? -1
        arrowHeadsControl.isEnabled = heads != nil
        fillButton.color = s.fillColor
        fillButton.isEnabled = target.usesFill
        borderButton.color = target.usesOutline ? (s.showsOutline ? s.color : nil) : s.borderColor
        // A shape needs a fill or an outline, or you couldn't see it.
        borderButton.setNoneAllowed(!target.usesOutline || s.filled,
                                    reason: "Give the shape a Fill first: without one, hiding the outline would make it invisible")
        if let i = Palette.fontSizes.firstIndex(of: s.fontSize) { fontPopup.selectItem(at: i) }
        formatControl.setSelected(s.bold, forSegment: 0)
        formatControl.setSelected(s.italic, forSegment: 1)
        formatControl.setSelected(s.underline, forSegment: 2)
        hAlignControl.selectedSegment = s.hAlign.rawValue
        vAlignControl.selectedSegment = s.vAlign.rawValue
        // The text row never hides (hiding it would shift the canvas); its controls just enable for text.
        for control in [fontPopup, fontStepControl, formatControl, hAlignControl, vAlignControl] as [NSControl] { control.isEnabled = target.usesFont }
        for (i, dir, name, action) in [(0, -1, "Smaller text", Shortcuts.Action.smaller), (1, 1, "Bigger text", .bigger)] {
            fontStepControl.setEnabled(target.usesFont && nextFontSize(dir) != nil, forSegment: i)
            let keys = Shortcuts.shortcut(for: action).map { " (\($0.display))" } ?? ""
            fontStepControl.setToolTip(name + keys, forSegment: i)
        }
        borderButton.isEnabled = target.usesBorder || target.usesOutline
        textCaption.textColor = target.usesFont ? .secondaryLabelColor : .tertiaryLabelColor
        hintLabel.stringValue = target == .picture && !canvas.isEditingText ? Tool.picture.hint : canvas.tool.hint
    }

    private func changeStyle(coalesce: Bool = false, _ mutate: (inout Style) -> Void) {
        store.update(for: styleTargetTool, mutate)
        canvas.applyStyle(coalesce: coalesce, mutate)
        syncToolbar()
    }

    private func changeStyle(coalesce: Bool = false, perTool mutate: (inout Style, Tool) -> Void) {
        let tool = styleTargetTool
        store.update(for: tool) { mutate(&$0, tool) }
        canvas.applyStyle(coalesce: coalesce, perTool: mutate)
        syncToolbar()
    }

    /// Picking a colour also brings back a hidden outline, so the click visibly does something.
    private func setColor(_ c: NSColor, coalesce: Bool = false) {
        changeStyle(coalesce: coalesce) { $0.color = c; $0.outline = true }
    }

    /// Border: a text box's or picture's border; a rectangle's or ellipse's outline (None hides it when filled).
    func borderPicked(_ c: NSColor?, coalesce: Bool = false) {
        changeStyle(coalesce: coalesce) { s, tool in
            guard tool.usesOutline else { s.borderColor = c; return }
            if let c { s.color = c; s.outline = true } else if s.filled { s.outline = false }
        }
    }

    @objc private func colorWellChanged(_ sender: NSColorWell) {
        panelTarget = nil
        setColor(sender.color, coalesce: true)
    }

    /// The heads the picker shows: the arrow tool's, or the selected arrow's (even among other selected shapes).
    /// nil when no arrow is involved, which turns the picker off.
    private var arrowHeadsInPlay: ArrowHeads? {
        if canvas.isEditingText { return nil }
        if let a = canvas.styleAnnotation?.tool == .arrow ? canvas.styleAnnotation
            : canvas.selectedAnnotations.last(where: { $0.tool == .arrow }) { return a.style.arrowHeads }
        return canvas.styleAnnotation == nil && canvas.tool == .arrow ? store.style(for: .arrow).arrowHeads : nil
    }

    @objc func arrowHeadsPicked(_ sender: NSSegmentedControl) {
        guard let h = ArrowHeads(rawValue: sender.selectedSegment), arrowHeadsInPlay != nil else { return syncToolbar() }
        store.update(for: .arrow) { $0.arrowHeads = h }
        canvas.applyStyle { $0.arrowHeads = h }
        syncToolbar()
    }

    @objc func widthPicked(_ sender: NSSegmentedControl) {
        guard sender.selectedSegment >= 0 else { return }
        let w = Palette.widths[sender.selectedSegment]
        // A picture with no border: picking a thickness turns a border on, so the click visibly does something.
        let addBorder = styleTargetTool == .picture && effectiveStyle.borderColor == nil
        let black = Palette.colors.first { $0.name == "Black" }!.color
        changeStyle { $0.lineWidth = w; if addBorder { $0.borderColor = black } }
    }

    private func openColorPanel(_ target: PanelTarget) {
        colorWell.deactivate()
        panelTarget = target
        let panel = NSColorPanel.shared
        panel.showsAlpha = true
        let border = styleTargetTool.usesOutline ? effectiveStyle.color : effectiveStyle.borderColor
        panel.color = (target == .fill ? effectiveStyle.fillColor : border) ?? .white
        panel.setTarget(self)
        panel.setAction(#selector(panelColorChanged(_:)))
        panel.orderFront(nil)
    }

    @objc private func panelColorChanged(_ sender: NSColorPanel) {
        guard let target = panelTarget else { return }
        let c = sender.color
        switch target {
        case .fill: changeStyle(coalesce: true) { $0.fillColor = c }
        case .border: borderPicked(c, coalesce: true)
        }
    }

    @objc private func fontPicked(_ sender: NSPopUpButton) {
        let size = Palette.fontSizes[max(sender.indexOfSelectedItem, 0)]
        changeStyle { $0.fontSize = size }
    }

    // MARK: CanvasViewDelegate

    func canvasStyle(for tool: Tool) -> Style { store.style(for: tool) }

    func canvasStateChanged() {
        if canvas.tool != .crop, store.lastTool != canvas.tool {
            store.lastTool = canvas.tool
            store.save()
        }
        syncToolbar()
    }

    func canvasDocumentChanged() {
        changeCount += 1
        window?.isDocumentEdited = hasUnexportedChanges
        window?.subtitle = "\(doc.image.width) × \(doc.image.height) px"
    }

    func canvasRequestCopy() { copyImage(nil) }
    func canvasRequestCopyAndClose() { copyAndClose(nil) }
    func canvasRequestClose() { window?.performClose(nil) }

    func canvasPickColor(index: Int) {
        guard Palette.colors.indices.contains(index), styleTargetTool.usesColor else { NSSound.beep(); return }
        setColor(Palette.colors[index].color)
    }

    // MARK: Font size (⌘↑ / ⌘↓)

    /// ⌘A when a toolbar control has keyboard focus: still selects every element on the canvas.
    @objc override func selectAll(_ sender: Any?) { canvas.selectAll(sender) }

    @objc func increaseFontSize(_ sender: Any?) { stepFontSize(+1) }
    @objc func decreaseFontSize(_ sender: Any?) { stepFontSize(-1) }

    @objc func fontStepPicked(_ sender: NSSegmentedControl) {
        switch sender.selectedSegment {
        case 0: stepFontSize(-1)
        case 1: stepFontSize(+1)
        default: break
        }
    }

    /// The next size up (+1) or down (-1) in the size menu; nil at either end.
    private func nextFontSize(_ dir: Int) -> CGFloat? {
        let sizes = Palette.fontSizes, cur = effectiveStyle.fontSize
        return dir > 0 ? sizes.first { $0 > cur + 0.01 } : sizes.last { $0 < cur - 0.01 }
    }

    private func stepFontSize(_ dir: Int) {
        guard styleTargetTool.usesFont else { return }
        guard let next = nextFontSize(dir) else { NSSound.beep(); return }
        changeStyle { $0.fontSize = next }
    }

    func validateMenuItem(_ item: NSMenuItem) -> Bool {
        switch item.action {
        case #selector(increaseFontSize(_:)), #selector(decreaseFontSize(_:)),
             #selector(toggleTextBold(_:)), #selector(toggleTextItalic(_:)), #selector(toggleTextUnderline(_:)):
            return styleTargetTool.usesFont
        case #selector(selectAll(_:)):
            return !canvas.isEditingText && !canvas.doc.annotations.isEmpty
        default:
            return true
        }
    }

    // MARK: Export actions

    private func renderForExport() -> CGImage? {
        canvas.commitPendingEdits()
        return doc.render()
    }

    private func markExported() {
        exportedChangeCount = changeCount
        window?.isDocumentEdited = false
    }

    @discardableResult func performCopy() -> Bool {
        guard let img = renderForExport() else { NSSound.beep(); return false }
        ImageExport.copyToClipboard(img, pointSize: doc.size)
        markExported()
        return true
    }

    @objc func copyImage(_ sender: Any?) {
        if performCopy() { toast("Copied to clipboard") }
    }

    @objc func copyAndClose(_ sender: Any?) {
        if performCopy() { window?.close() }
    }

    @objc func saveImage(_ sender: Any?) {
        guard let window, let img = renderForExport() else { return }
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.png, .jpeg]
        panel.canCreateDirectories = true
        panel.isExtensionHidden = false
        panel.nameFieldStringValue = Self.defaultFileName()
        panel.directoryURL = store.lastSaveDirectory
            ?? FileManager.default.urls(for: .desktopDirectory, in: .userDomainMask).first
        let size = doc.size
        panel.beginSheetModal(for: window) { [weak self] response in
            guard response == .OK, let url = panel.url, let self else { return }
            do {
                try ImageExport.write(img, pointSize: size, to: url)
                self.store.lastSaveDirectory = url.deletingLastPathComponent()
                self.markExported()
                self.toast("Saved \(url.lastPathComponent)")
            } catch {
                NSAlert(error: error).beginSheetModal(for: window)
            }
        }
    }

    static func defaultFileName() -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd 'at' HH.mm.ss"
        return "Screenshot \(f.string(from: Date())).png"
    }

    // MARK: Zoom

    private func setMagnification(_ m: CGFloat) {
        let clamped = min(max(m, scrollView.minMagnification), scrollView.maxMagnification)
        let v = canvas.visibleRect
        scrollView.setMagnification(clamped, centeredAt: CGPoint(x: v.midX, y: v.midY))
        magnificationChanged()
    }

    private func magnificationChanged() {
        updateZoomLabel()
        canvas.needsDisplay = true
        window?.invalidateCursorRects(for: canvas)
    }

    private func updateZoomLabel() {
        zoomLabel.stringValue = "\(Int((scrollView.magnification * 100).rounded()))%"
    }

    @objc func zoomIn(_ sender: Any?) { setMagnification(scrollView.magnification * 1.25) }
    @objc func zoomOut(_ sender: Any?) { setMagnification(scrollView.magnification / 1.25) }
    @objc func zoomActualSize(_ sender: Any?) { setMagnification(1) }
    @objc func zoomToFit(_ sender: Any?) {
        let avail = scrollView.contentSize
        setMagnification(min(avail.width / doc.size.width, avail.height / doc.size.height, 1))
    }

    // MARK: Toast

    private func toast(_ text: String) {
        guard let content = window?.contentView else { return }
        let label = NSTextField(labelWithString: text)
        label.font = .systemFont(ofSize: 13, weight: .medium)
        label.textColor = .white
        let box = NSView()
        box.wantsLayer = true
        box.layer?.backgroundColor = NSColor.black.withAlphaComponent(0.78).cgColor
        box.layer?.cornerRadius = 8
        label.translatesAutoresizingMaskIntoConstraints = false
        box.translatesAutoresizingMaskIntoConstraints = false
        box.addSubview(label)
        content.addSubview(box)
        NSLayoutConstraint.activate([
            label.leadingAnchor.constraint(equalTo: box.leadingAnchor, constant: 14),
            label.trailingAnchor.constraint(equalTo: box.trailingAnchor, constant: -14),
            label.topAnchor.constraint(equalTo: box.topAnchor, constant: 7),
            label.bottomAnchor.constraint(equalTo: box.bottomAnchor, constant: -7),
            box.centerXAnchor.constraint(equalTo: scrollView.centerXAnchor),
            box.bottomAnchor.constraint(equalTo: scrollView.bottomAnchor, constant: -18),
        ])
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.1) {
            NSAnimationContext.runAnimationGroup({ ctx in
                ctx.duration = 0.35
                box.animator().alphaValue = 0
            }, completionHandler: { box.removeFromSuperview() })
        }
    }

    // MARK: NSWindowDelegate

    func windowShouldClose(_ sender: NSWindow) -> Bool {
        canvas.commitTextEditing()
        guard hasUnexportedChanges else { return true }
        let alert = NSAlert()
        alert.messageText = "Copy your annotated screenshot?"
        alert.informativeText = "Your markup hasn't been copied or saved yet."
        alert.addButton(withTitle: "Copy & Close")
        alert.addButton(withTitle: "Discard")
        alert.addButton(withTitle: "Cancel")
        alert.beginSheetModal(for: sender) { [weak self] response in
            switch response {
            case .alertFirstButtonReturn: self?.copyAndClose(nil)
            case .alertSecondButtonReturn: sender.close()
            default: break
            }
        }
        return false
    }

    func windowWillClose(_ notification: Notification) {
        DispatchQueue.main.async {
            Self.openEditors.removeAll { $0 === self }
            if Self.openEditors.isEmpty {
                NSApp.setActivationPolicy(.accessory)
                Self.returnApp?.activate()
                Self.returnApp = nil
            }
        }
    }
}
