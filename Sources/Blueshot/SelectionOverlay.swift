import AppKit
import Carbon.HIToolbox
import QuartzCore

/// Full-screen, frozen-frame region picker: one borderless window per display.
@MainActor
final class SelectionOverlayController {
    private let frozen: [FrozenScreen]
    private let completion: (CGImage?, CGFloat) -> Void
    private var windows: [NSWindow] = []
    private var views: [OverlayView] = []
    private var finished = false
    private var pointer: VirtualPointer?
    private weak var dragView: OverlayView?
    /// The app to hand focus back to if a custom-speed capture is cancelled.
    private var appBeforePointer: NSRunningApplication?

    init(frozen: [FrozenScreen], completion: @escaping (CGImage?, CGFloat) -> Void) {
        self.frozen = frozen
        self.completion = completion
    }

    func show() {
        let mouse = NSEvent.mouseLocation
        var keyWindow: NSWindow?
        for f in frozen {
            let frame = f.screen.frame
            let window = OverlayWindow(contentRect: frame, styleMask: [.borderless, .nonactivatingPanel],
                                       backing: .buffered, defer: false)
            window.isFloatingPanel = true
            window.hidesOnDeactivate = false
            window.setFrame(frame, display: false)
            window.level = .screenSaver
            window.isOpaque = true
            window.backgroundColor = .black
            window.hasShadow = false
            window.acceptsMouseMovedEvents = true
            window.isReleasedWhenClosed = false
            window.animationBehavior = .none
            window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]

            let view = OverlayView(frame: CGRect(origin: .zero, size: frame.size), image: f.image,
                                   backingScale: f.screen.backingScaleFactor)
            view.onComplete = { [weak self, weak view] rect in
                guard let self, let view else { return }
                self.complete(view: view, rect: rect)
            }
            view.onCancel = { [weak self] in self?.finish(nil, 1) }
            views.append(view)
            window.contentView = view
            windows.append(window)
            window.orderFrontRegardless()
            if frame.contains(mouse) { keyWindow = window }
            view.setMouse(view.convert(window.convertPoint(fromScreen: mouse), from: nil), inside: frame.contains(mouse))
        }
        let key = keyWindow ?? windows.first
        key?.makeKeyAndOrderFront(nil)
        for w in windows { w.makeFirstResponder(w.contentView) }

        let speed = VirtualPointer.savedSpeed
        if speed != 1 {
            // macOS only lets the active app freeze and hide the real pointer. Without this, capturing from another
            // app left the real "+" moving at 1× while the capture point moved at `speed`, so they drifted apart.
            if !NSApp.isActive {
                let front = NSWorkspace.shared.frontmostApplication
                appBeforePointer = front?.processIdentifier == ProcessInfo.processInfo.processIdentifier ? nil : front
                NSApp.activate()
                key?.makeKeyAndOrderFront(nil)
            }
            for v in views { v.hidesSystemCursor = true; v.window?.invalidateCursorRects(for: v) }
            NSCursor.blank.set()
            let vp = VirtualPointer(gain: speed, start: mouse, screens: NSScreen.screens.map(\.frame),
                                    primaryHeight: NSScreen.screens.first?.frame.height ?? 0)
            vp.start()
            pointer = vp
            for v in views { v.router = { [weak self] e, phase in self?.route(e, phase) ?? false } }
        }
    }

    /// Virtual-pointer mode: whichever window received the event, move the shared pointer and
    /// drive the overlay on the display it is over (a drag stays on the display it started on).
    private func route(_ e: NSEvent, _ phase: OverlayView.Phase) -> Bool {
        guard let vp = pointer else { return false }
        let g = (phase == .moved || phase == .dragged) ? vp.advance(e) : vp.point
        let over = views.first { $0.window?.frame.contains(g) == true } ?? dragView ?? views.first
        switch phase {
        case .moved:
            for v in views where v !== over { v.pointerLeft() }
            if let over { over.pointerMoved(over.local(fromGlobal: g)) }
        case .down:
            dragView = over
            over?.window?.makeKey()
            if let over { over.pointerDown(over.local(fromGlobal: g)) }
        case .dragged:
            guard let v = dragView else { return true }
            v.pointerDragged(v.local(fromGlobal: g), square: e.modifierFlags.contains(.shift))
        case .up:
            let v = dragView
            dragView = nil
            v?.pointerUp()
        }
        return true
    }

    private func complete(view: OverlayView, rect: CGRect) {
        let (image, scale) = Self.crop(view.image, viewSize: view.bounds.size, rect: rect)
        finish(image, scale)
    }

    /// `rect` is in the view's top-left point space; returns the pixel crop and its pixels-per-point scale.
    static func crop(_ image: CGImage, viewSize: CGSize, rect: CGRect) -> (CGImage?, CGFloat) {
        let sx = CGFloat(image.width) / viewSize.width
        let sy = CGFloat(image.height) / viewSize.height
        let x0 = (rect.minX * sx).rounded(), y0 = (rect.minY * sy).rounded()
        let x1 = (rect.maxX * sx).rounded(), y1 = (rect.maxY * sy).rounded()
        guard x1 - x0 >= 1, y1 - y0 >= 1 else { return (nil, sx) }
        return (image.cropping(to: CGRect(x: x0, y: y0, width: x1 - x0, height: y1 - y0)), sx)
    }

    private func finish(_ image: CGImage?, _ scale: CGFloat) {
        guard !finished else { return }
        finished = true
        pointer?.end()      // put the real cursor where the virtual one ended, and give it back
        pointer = nil
        for w in windows {
            w.orderOut(nil)
            w.close()
        }
        windows.removeAll()
        // Cancelled: give focus back to the app you were in (a capture opens the editor, which takes it anyway).
        if image == nil, let app = appBeforePointer { app.activate() }
        appBeforePointer = nil
        completion(image, scale)
    }
}

private final class OverlayWindow: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { true }
}

/// Layer-based so mouse tracking stays smooth on 5K/6K displays: nothing is redrawn on the CPU per frame.
final class OverlayView: NSView {
    let image: CGImage
    var onComplete: ((CGRect) -> Void)?
    var onCancel: (() -> Void)?

    private let backingScale: CGFloat
    private var mouse: CGPoint?
    private var dragStart: CGPoint?
    private var selection: CGRect?

    private let imageLayer = CALayer()
    private let dimLayer = CAShapeLayer()
    private let borderLayer = CAShapeLayer()
    private let crossH = CALayer()
    private let crossV = CALayer()
    private let magnifier = CALayer()
    private let magnifierCenter = CALayer()
    private let sizeBadge = CALayer()
    private let sizeText = CATextLayer()
    private let hintBadge = CALayer()
    private let hintText = CATextLayer()

    private let zoomPixels = 15       // odd, so there is a centre pixel
    private let zoomFactor: CGFloat = 8

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    init(frame: CGRect, image: CGImage, backingScale: CGFloat) {
        self.image = image
        self.backingScale = backingScale
        super.init(frame: frame)
        let root = CALayer()
        layer = root
        wantsLayer = true   // layer-hosting: root geometry is bottom-left; see `L(_:)`

        imageLayer.contents = image
        imageLayer.contentsGravity = .resize
        imageLayer.frame = bounds

        dimLayer.fillColor = CGColor(gray: 0, alpha: 0.35)
        dimLayer.fillRule = .evenOdd

        borderLayer.fillColor = nil
        borderLayer.strokeColor = CGColor(gray: 1, alpha: 0.95)
        borderLayer.lineWidth = 1

        for l in [crossH, crossV] {
            l.backgroundColor = CGColor(gray: 1, alpha: 0.85)
            l.shadowColor = CGColor(gray: 0, alpha: 1)
            l.shadowOpacity = 0.7
            l.shadowRadius = 0.6
            l.shadowOffset = .zero
        }

        magnifier.magnificationFilter = .nearest
        magnifier.backgroundColor = CGColor(gray: 0, alpha: 1)
        magnifier.borderColor = CGColor(gray: 1, alpha: 1)
        magnifier.borderWidth = 2
        magnifier.cornerRadius = 10
        magnifier.masksToBounds = true
        magnifierCenter.borderColor = CGColor(gray: 1, alpha: 1)
        magnifierCenter.borderWidth = 1
        magnifierCenter.shadowColor = CGColor(gray: 0, alpha: 1)
        magnifierCenter.shadowOpacity = 0.8
        magnifierCenter.shadowRadius = 0.5
        magnifierCenter.shadowOffset = .zero

        for (badge, text) in [(sizeBadge, sizeText), (hintBadge, hintText)] {
            badge.backgroundColor = CGColor(gray: 0, alpha: 0.72)
            badge.cornerRadius = 5
            text.font = NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .medium)
            text.fontSize = 12
            text.foregroundColor = CGColor(gray: 1, alpha: 1)
            text.alignmentMode = .center
            text.contentsScale = backingScale
            badge.addSublayer(text)
        }

        for l in [imageLayer, dimLayer, borderLayer, crossH, crossV, sizeBadge, magnifier, magnifierCenter, hintBadge] {
            root.addSublayer(l)
        }
        setBadge(hintBadge, hintText, "Drag to capture · Esc to cancel")
        render()
    }

    required init?(coder: NSCoder) { fatalError() }

    // MARK: Coordinates

    /// Top-left view rect → root-layer rect. AppKit may or may not flip a hosted root layer's
    /// geometry for a flipped view, so ask the layer instead of assuming.
    private func L(_ r: CGRect) -> CGRect {
        if layer?.isGeometryFlipped == true { return r }
        return CGRect(x: r.minX, y: bounds.height - r.maxY, width: r.width, height: r.height)
    }

    /// For tests: where the selection border actually lands, in top-left view coordinates.
    var debugBorderFrameInView: CGRect? {
        guard !borderLayer.isHidden, let box = borderLayer.path?.boundingBoxOfPath else { return nil }
        let a = convertFromLayer(box.origin), b = convertFromLayer(CGPoint(x: box.maxX, y: box.maxY))
        return Geometry.rect(a, b).insetBy(dx: 0.5, dy: 0.5)
    }

    private func snap(_ v: CGFloat) -> CGFloat { (v * backingScale).rounded() / backingScale }

    private func location(_ e: NSEvent) -> CGPoint {
        let p = convert(e.locationInWindow, from: nil)
        return CGPoint(x: snap(min(max(p.x, 0), bounds.width)), y: snap(min(max(p.y, 0), bounds.height)))
    }

    func setMouse(_ p: CGPoint, inside: Bool) {
        mouse = inside ? p : nil
        render()
    }

    // MARK: Events

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: .zero,
                                       options: [.mouseMoved, .mouseEnteredAndExited, .activeAlways, .inVisibleRect, .cursorUpdate],
                                       owner: self))
    }

    /// Custom pointer speed: the system pointer is invisible; the drawn crosshair is the only "+" (and it's
    /// exactly where the capture happens).
    var hidesSystemCursor = false
    private var cursor: NSCursor { hidesSystemCursor ? .blank : .crosshair }
    override func resetCursorRects() { addCursorRect(bounds, cursor: cursor) }
    override func cursorUpdate(with event: NSEvent) { cursor.set() }

    enum Phase { case moved, down, dragged, up }
    /// Set when the capture uses a custom pointer speed: the controller moves one virtual pointer
    /// across all displays and calls the pointer methods below. Returns true if it handled the event.
    var router: ((NSEvent, Phase) -> Bool)?

    override func mouseMoved(with e: NSEvent) {
        if router?(e, .moved) == true { return }
        pointerMoved(location(e))
    }
    override func mouseEntered(with e: NSEvent) {
        if router != nil { return }
        pointerMoved(location(e))
    }
    override func mouseExited(with e: NSEvent) {
        if router != nil { return }
        pointerLeft()
    }
    override func mouseDown(with e: NSEvent) {
        if router?(e, .down) == true { return }
        window?.makeKey()
        pointerDown(location(e))
    }
    override func mouseDragged(with e: NSEvent) {
        if router?(e, .dragged) == true { return }
        pointerDragged(location(e), square: e.modifierFlags.contains(.shift))
    }
    override func mouseUp(with e: NSEvent) {
        if router?(e, .up) == true { return }
        pointerUp()
    }

    // MARK: Pointer (local top-left coordinates; shared by real and virtual pointers)

    /// Global (Cocoa) point → this view's clamped, pixel-snapped local point.
    func local(fromGlobal g: CGPoint) -> CGPoint {
        guard let window else { return g }
        let p = convert(window.convertPoint(fromScreen: g), from: nil)
        return CGPoint(x: snap(min(max(p.x, 0), bounds.width)), y: snap(min(max(p.y, 0), bounds.height)))
    }

    var isSelecting: Bool { dragStart != nil }

    func pointerMoved(_ p: CGPoint) {
        mouse = p
        render()
    }

    func pointerLeft() {
        guard dragStart == nil, mouse != nil else { return }
        mouse = nil
        render()
    }

    func pointerDown(_ p: CGPoint) {
        dragStart = p
        selection = CGRect(origin: p, size: .zero)
        mouse = p
        render()
    }

    func pointerDragged(_ p: CGPoint, square: Bool) {
        guard let start = dragStart else { return }
        var r = square ? Geometry.square(start, p) : Geometry.rect(start, p)
        r = r.intersection(bounds)
        selection = r
        mouse = p
        render()
    }

    func pointerUp() {
        guard dragStart != nil else { return }
        dragStart = nil
        if let sel = selection, sel.width >= 3, sel.height >= 3 {
            onComplete?(sel)
        } else {
            selection = nil
            render()
        }
    }

    override func rightMouseDown(with e: NSEvent) { onCancel?() }

    override func keyDown(with e: NSEvent) {
        if Int(e.keyCode) == kVK_Escape { onCancel?() } else { super.keyDown(with: e) }
    }

    override func cancelOperation(_ sender: Any?) { onCancel?() }

    // MARK: Rendering

    /// Always below-right of the cursor; it never flips sides. At the screen's right/bottom edge it
    /// slides just enough to stay fully visible.
    static func magnifierFrame(cursor m: CGPoint, size: CGFloat, bounds: CGRect) -> CGRect {
        let gap: CGFloat = 24
        let x = min(m.x + gap, bounds.width - 8 - size)
        let y = min(m.y + gap, bounds.height - 8 - size)
        return CGRect(x: max(x, 8), y: max(y, 8), width: size, height: size)
    }

    private func setBadge(_ badge: CALayer, _ text: CATextLayer, _ string: String) {
        text.string = string
        let w = ceil((string as NSString).size(withAttributes: [.font: NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .medium)]).width)
        badge.bounds = CGRect(x: 0, y: 0, width: w + 14, height: 22)
        text.frame = CGRect(x: 0, y: 3, width: w + 14, height: 16)
    }

    private func render() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }

        let path = CGMutablePath()
        path.addRect(bounds)
        if let sel = selection, sel.width > 0, sel.height > 0 {
            path.addRect(L(sel))
            borderLayer.path = CGPath(rect: L(sel).insetBy(dx: -0.5, dy: -0.5), transform: nil)
            borderLayer.isHidden = false
            let px = "\(Int((sel.width * backingScale).rounded())) × \(Int((sel.height * backingScale).rounded()))"
            setBadge(sizeBadge, sizeText, px)
            var badge = CGRect(x: sel.minX, y: sel.maxY + 6, width: sizeBadge.bounds.width, height: 22)
            if badge.maxY > bounds.height - 4 { badge.origin.y = sel.maxY - 28 }
            if badge.maxX > bounds.width - 4 { badge.origin.x = bounds.width - badge.width - 4 }
            sizeBadge.frame = L(badge)
            sizeBadge.isHidden = false
        } else {
            borderLayer.isHidden = true
            sizeBadge.isHidden = true
        }
        dimLayer.path = path

        hintBadge.isHidden = dragStart != nil || mouse == nil
        hintBadge.frame = L(CGRect(x: (bounds.width - hintBadge.bounds.width) / 2, y: 40,
                                   width: hintBadge.bounds.width, height: 22))

        guard let m = mouse else {
            for l in [crossH, crossV, magnifier, magnifierCenter] { l.isHidden = true }
            return
        }

        let showCross = dragStart == nil
        crossH.isHidden = !showCross
        crossV.isHidden = !showCross
        crossH.frame = L(CGRect(x: 0, y: m.y, width: bounds.width, height: 1 / backingScale))
        crossV.frame = L(CGRect(x: m.x, y: 0, width: 1 / backingScale, height: bounds.height))

        // Magnifier: a nearest-neighbour zoom of the pixels under the cursor.
        let sx = CGFloat(image.width) / bounds.width, sy = CGFloat(image.height) / bounds.height
        let half = CGFloat(zoomPixels / 2)
        let src = CGRect(x: floor(m.x * sx) - half, y: floor(m.y * sy) - half,
                         width: CGFloat(zoomPixels), height: CGFloat(zoomPixels))
        let full = CGRect(x: 0, y: 0, width: image.width, height: image.height)
        let size = CGFloat(zoomPixels) * zoomFactor
        if src.intersection(full) == src, let piece = image.cropping(to: src) {
            magnifier.contents = piece
            let r = Self.magnifierFrame(cursor: m, size: size, bounds: bounds)
            magnifier.frame = L(r)
            magnifierCenter.frame = L(CGRect(x: r.midX - zoomFactor / 2, y: r.midY - zoomFactor / 2,
                                             width: zoomFactor, height: zoomFactor))
            magnifier.isHidden = false
            magnifierCenter.isHidden = false
        } else {
            magnifier.isHidden = true
            magnifierCenter.isHidden = true
        }
    }
}


/// Custom pointer speed for the capture screen only. The real cursor is frozen and hidden while
/// the overlay is up; Blueshot moves its own crosshair by hardware movement × `gain`, then puts the
/// real cursor at the end point. No cursor warping happens per event (that's what made it wonky).
@MainActor
final class VirtualPointer {
    static let range: ClosedRange<CGFloat> = 0.5...2.0
    nonisolated(unsafe) private(set) static weak var active: VirtualPointer?

    static var savedSpeed: CGFloat {
        get {
            let v = UserDefaults.standard.double(forKey: "captureSpeed")
            return v > 0 ? normalized(CGFloat(v)) : 1
        }
        set { UserDefaults.standard.set(Double(normalized(newValue)), forKey: "captureSpeed") }
    }

    /// Clamp to the slider range, round to 0.05, and snap near-1 values to exactly 1 (= native pointer).
    static func normalized(_ v: CGFloat) -> CGFloat {
        let c = min(max(v, range.lowerBound), range.upperBound)
        if abs(c - 1) < 0.04 { return 1 }
        return (c * 20).rounded() / 20
    }

    let gain: CGFloat
    private(set) var point: CGPoint          // Cocoa global coordinates
    private let screens: [CGRect]
    private let primaryHeight: CGFloat
    private var lastEvent: (time: TimeInterval, type: NSEvent.EventType)?
    private var running = false
    /// Where the real cursor was frozen, and how to read it (tests inject this).
    private let frozenAt: CGPoint
    var realLocation: () -> CGPoint = { NSEvent.mouseLocation }
    /// Set if macOS let the real cursor move anyway: from then on the crosshair follows it exactly (1×),
    /// so the two can never drift apart.
    private(set) var followsRealCursor = false

    init(gain: CGFloat, start: CGPoint, screens: [CGRect], primaryHeight: CGFloat) {
        self.gain = gain
        self.point = start
        self.frozenAt = start
        self.screens = screens
        self.primaryHeight = primaryHeight
    }

    func start() {
        guard !running else { return }
        running = true
        Self.active = self
        CGAssociateMouseAndMouseCursorPosition(0)   // the real cursor stops moving; deltas still arrive
        NSCursor.hide()
    }

    func end() {
        guard running else { return }
        running = false
        CGWarpMouseCursorPosition(CGPoint(x: point.x, y: primaryHeight - point.y))
        CGAssociateMouseAndMouseCursorPosition(1)
        NSCursor.unhide()
        if Self.active === self { Self.active = nil }
    }

    /// Apply one mouse-moved/dragged event (each physical event once; AppKit may deliver it twice).
    func advance(_ e: NSEvent) -> CGPoint {
        if isDuplicate(e) { return point }
        lastEvent = (e.timestamp, e.type)
        let real = realLocation()
        if !followsRealCursor, hypot(real.x - frozenAt.x, real.y - frozenAt.y) > 2 { followsRealCursor = true }
        point = followsRealCursor ? real : Self.step(from: point, dx: e.deltaX, dy: e.deltaY, gain: gain, screens: screens)
        return point
    }

    func isDuplicate(_ e: NSEvent) -> Bool {
        guard let last = lastEvent else { return false }
        return last.time == e.timestamp && last.type == e.type
    }

    /// Pure maths (tested). NSEvent deltaY is positive downward; Cocoa y grows upward.
    static func step(from p: CGPoint, dx: CGFloat, dy: CGFloat, gain: CGFloat, screens: [CGRect]) -> CGPoint {
        let n = CGPoint(x: p.x + dx * gain, y: p.y - dy * gain)
        if screens.isEmpty || screens.contains(where: { $0.contains(n) }) { return n }
        let home = screens.first { $0.contains(p) } ?? screens.min { distance(p, $0) < distance(p, $1) }!
        return CGPoint(x: min(max(n.x, home.minX), home.maxX - 1), y: min(max(n.y, home.minY), home.maxY - 1))
    }

    private static func distance(_ p: CGPoint, _ r: CGRect) -> CGFloat {
        hypot(max(r.minX - p.x, 0, p.x - r.maxX), max(r.minY - p.y, 0, p.y - r.maxY))
    }
}

extension NSCursor {
    /// An invisible cursor (for when Blueshot draws its own crosshair).
    static let blank: NSCursor = {
        let img = NSImage(size: NSSize(width: 1, height: 1), flipped: false) { _ in true }
        return NSCursor(image: img, hotSpot: .zero)
    }()
}
