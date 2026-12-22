import AppKit
import Carbon.HIToolbox

/// `Blueshot --selftest <dir>`: exercises the renderer, document, and real editor event handling
/// headlessly (no screen capture, private pasteboard), writes PNGs for visual inspection, exits 0/1.
@MainActor
enum SelfTest {
    private static var failures = 0

    private static func check(_ ok: Bool, _ name: String) {
        print(ok ? "PASS" : "FAIL", name)
        if !ok { failures += 1 }
    }

    static func run(outputDir: String) {
        setvbuf(stdout, nil, _IONBF, 0)   // keep output even if a check crashes
        Headless.active = true             // nothing the suite opens is ever visible, and nothing takes focus
        let frontBefore = NSWorkspace.shared.frontmostApplication?.processIdentifier
        let dir = URL(fileURLWithPath: outputDir, isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        ImageExport.pasteboard = NSPasteboard(name: NSPasteboard.Name("local.blueshot.selftest"))
        // Start from default tool settings every run (never the installed app's real settings).
        let domain = Bundle.main.bundleIdentifier ?? ProcessInfo.processInfo.processName
        guard domain != "io.github.saadunlimited.blueshot" && domain != "local.snapmark.app" else {
            // Inside the app bundle the tests would read and write the user's real settings.
            print("Run the self-test from the bare binary (.build/release/Blueshot), not from Blueshot.app")
            exit(2)
        }
        UserDefaults.standard.removePersistentDomain(forName: domain)

        renderTests(dir)
        nothingOnScreen("renderTests")
        documentTests()
        nothingOnScreen("documentTests")
        editorTests(dir)
        nothingOnScreen("editorTests")
        overlayMathTests()
        nothingOnScreen("overlayMathTests")
        layerTests()
        nothingOnScreen("layerTests")
        multiSelectTests(dir)
        nothingOnScreen("multiSelectTests")
        pasteImageTests(dir)
        nothingOnScreen("pasteImageTests")
        arrowHeadTests(dir)
        nothingOnScreen("arrowHeadTests")
        outlineTests(dir)
        nothingOnScreen("outlineTests")
        outsideTests(dir)
        nothingOnScreen("outsideTests")
        textFormatTests()
        nothingOnScreen("textFormatTests")
        speedTests()
        nothingOnScreen("speedTests")
        historyTests(dir)
        nothingOnScreen("historyTests")
        shortcutTests(dir)
        nothingOnScreen("shortcutTests")
        renameMigrationTests()
        iconTests(dir)
        customShortcutTests(dir)
        nothingOnScreen("customShortcutTests")

        check(NSWorkspace.shared.frontmostApplication?.processIdentifier == frontBefore,
              "the self-test never takes focus from the app you're using")
        print(failures == 0 ? "ALL PASSED" : "\(failures) FAILED")
        exit(failures == 0 ? 0 : 1)
    }

    /// Keyboard Shortcuts…: every action's key can be changed, cleared and restored, and the editor follows.
    static func customShortcutTests(_ dir: URL) {
        typealias A = Shortcuts.Action
        Shortcuts.resetAll()
        defer { Shortcuts.resetAll() }
        let defaults = A.tools.map(Shortcuts.display(for:)).joined()
        check(defaults == "VREALTPHNC" && A.colours.map(Shortcuts.display(for:)).joined() == "1234567"
              && Shortcuts.display(for: .delete) == "⌫" && Shortcuts.display(for: .copyAndClose) == "↩",
              "default keys: tools V R E A L T P H N C, colours 1–7, ⌫ delete, ↩ copy & close (\(defaults))")
        let clashes = A.allCases.flatMap { a in A.allCases.compactMap { b -> String? in
            guard a.rawValue < b.rawValue, Shortcuts.overlaps(a.zone, b.zone), let s = a.defaultShortcut, s == b.defaultShortcut else { return nil }
            return "\(a)/\(b)"
        } }
        check(clashes.isEmpty, "no two default shortcuts clash (\(clashes))")
        check(A.allCases.allSatisfy { a in a.defaultShortcut.map { Shortcuts.problem(with: $0, for: a) == nil } ?? true },
              "every default passes the rules it enforces")

        // Rules.
        let g = Shortcut(kVK_ANSI_G)
        check(Shortcuts.problem(with: g, for: .capture) != nil && Shortcuts.problem(with: g, for: .toolRectangle) == nil,
              "a plain letter can be an editor key but not a shortcut that works anywhere")
        check(Shortcuts.problem(with: .historyDefault, for: .toolRectangle)?.contains("Clipboard history") == true,
              "an editor key can't take a shortcut that works anywhere")
        check(Shortcuts.problem(with: Shortcut(kVK_Escape), for: .toolText) != nil
              && Shortcuts.problem(with: Shortcut(kVK_LeftArrow, shiftKey), for: .zoomIn) != nil
              && Shortcuts.problem(with: Shortcut(kVK_LeftArrow, cmdKey), for: .zoomIn) == nil,
              "Esc and the nudge arrows are reserved; ⌘← is allowed")
        check(Shortcuts.problem(with: Shortcut(kVK_Return), for: .historyPin)?.contains("Paste into your app") == true
              && Shortcuts.problem(with: Shortcut(kVK_Return), for: .toolRectangle)?.contains("Copy & close") == true
              && Shortcuts.problem(with: Shortcut(kVK_ANSI_3, cmdKey), for: .historyPin) != nil,
              "↩ is taken separately in the editor and the history window; ⌘1–9 stay reserved there")

        // The window, driven like a person would.
        let w = KeyboardShortcutsWindowController.shared
        w.window?.contentView?.layoutSubtreeIfNeeded()
        check(w.recorders.count == A.allCases.count && w.recorders[.toolRectangle]?.title == "R",
              "Keyboard Shortcuts lists every action (\(w.recorders.count))")
        let rect = w.recorders[.toolRectangle]!
        rect.start()
        rect.handle(keyEvent(kVK_ANSI_E, chars: "e"))
        check(rect.isRecording && Shortcuts.display(for: .toolRectangle) == "R" && w.message.stringValue.contains("Ellipse"),
              "a key that's already used is refused, with a note saying where (\(w.message.stringValue))")
        rect.handle(keyEvent(kVK_ANSI_G, chars: "g"))
        check(!rect.isRecording && rect.title == "G" && Shortcuts.display(for: .toolRectangle) == "G" && w.message.stringValue.isEmpty
              && w.resetButtons[.toolRectangle]?.isEnabled == true, "pressing a free key saves it (Rectangle → G)")

        let ed = EditorWindowController(doc: EditorDocument(image: testImage(width: 800, height: 500), scale: 1))
        let c = ed.canvas
        ed.window?.contentView?.layoutSubtreeIfNeeded()
        c.setTool(.select)
        key(c, "g", code: kVK_ANSI_G)
        check(c.tool == .rectangle, "the editor follows: G picks the rectangle")
        c.setTool(.select)
        key(c, "r", code: kVK_ANSI_R)
        check(c.tool == .select, "…and R no longer does")

        w.clearButtons[.toolEllipse]?.performClick(nil)
        check(Shortcuts.shortcut(for: .toolEllipse) == nil && w.recorders[.toolEllipse]?.title == "None", "✕ leaves an action without a shortcut")
        key(c, "e", code: kVK_ANSI_E)
        check(c.tool == .select, "a cleared key does nothing")
        // The freed E can now go to something else, and plain keys can run menu commands too.
        let st = Style(color: Palette.red, lineWidth: 3, fontSize: 20)
        let shape = Annotation(shape: .rectangle(CGRect(x: 50, y: 50, width: 80, height: 60)), style: st)
        ed.doc.annotations = [shape]
        c.setTool(.select)
        click(c, CGPoint(x: 50, y: 80))
        check(c.selectedIDs == [shape.id], "(setup) the shape is selected")
        Shortcuts.set(Shortcut(kVK_ANSI_E), for: .delete)
        key(c, "e", code: kVK_ANSI_E)
        check(ed.doc.annotations.isEmpty, "Delete moved to E: pressing E deletes the selection")
        Shortcuts.set(Shortcut(kVK_ANSI_U), for: .undo)
        key(c, "u", code: kVK_ANSI_U)
        check(ed.doc.annotations.count == 1, "Undo moved to plain U: pressing U undoes")

        // Menus pick up the change; plain keys stay out of the menu bar so typing in a text box is never hijacked.
        Shortcuts.set(Shortcut(kVK_ANSI_E, cmdKey | shiftKey), for: .save)
        MainMenu.install()
        func item(_ title: String) -> NSMenuItem? {
            NSApp.mainMenu?.items.lazy.compactMap { $0.submenu?.items.first { $0.title == title } }.first
        }
        check(item("Save…")?.keyEquivalent == "e" && item("Save…")?.keyEquivalentModifierMask == [.command, .shift],
              "the menu bar shows the new ⌘⇧E for Save")
        check(item("Undo")?.keyEquivalent == "" && item("Delete")?.keyEquivalent == "",
              "plain-key commands aren't menu key equivalents (text boxes keep their letters)")
        check(item("Copy & Close")?.keyEquivalent == "\r" && item("Copy & Close")?.keyEquivalentModifierMask == [.command],
              "Copy & close keeps ⌘↩ in the menu, so it works while typing")
        check(item("Keyboard Shortcuts…")?.keyEquivalent == "k" && item("Keyboard Shortcuts…")?.keyEquivalentModifierMask == [.command, .option],
              "the app menu has Keyboard Shortcuts… (⌥⌘K)")
        check(Shortcut(kVK_UpArrow, cmdKey).menuKey == String(UnicodeScalar(UInt16(NSUpArrowFunctionKey))!)
              && Shortcut(kVK_F5).menuKey == String(UnicodeScalar(UInt16(NSF5FunctionKey))!),
              "arrow and F-keys become proper menu key equivalents")

        // Reset one / everything.
        w.resetButtons[.toolRectangle]?.performClick(nil)
        check(Shortcuts.display(for: .toolRectangle) == "R" && Shortcuts.isDefault(.toolRectangle), "↺ puts back one default")
        w.restoreAllButton.performClick(nil)
        check(A.allCases.allSatisfy(Shortcuts.isDefault) && w.recorders[.toolEllipse]?.title == "E" && !w.restoreAllButton.isEnabled,
              "Restore All Defaults puts every key back")
        MainMenu.install()
        check(item("Save…")?.keyEquivalent == "s", "menus go back to the defaults too")

        w.window?.appearance = NSAppearance(named: .aqua)
        defer { w.window?.appearance = nil }
        if let v = w.window?.contentView, let rep = v.bitmapImageRepForCachingDisplay(in: v.bounds) {
            v.cacheDisplay(in: v.bounds, to: rep)
            try? rep.representation(using: .png, properties: [:])?.write(to: dir.appendingPathComponent("keyboard-shortcuts.png"))
        }
        ed.window?.close()
    }

    /// Settings and clipboard history carry over from the app's old name (Snapmark) exactly once.
    static func renameMigrationTests() {
        let oldName = "local.blueshot.selftest.old", newName = "local.blueshot.selftest.new"
        let new = UserDefaults(suiteName: newName)!
        new.removePersistentDomain(forName: newName)
        new.setPersistentDomain(["fontSize": 30], forName: newName)
        new.setPersistentDomain(["lineWidth": 8, "fontSize": 12, "captureSpeed": 1.4, "didConfigureLaunchAtLogin": true,
                                 "requestedScreenCapture": true, "NSWindow Frame X": "0 0 1 1"], forName: oldName)
        let support = FileManager.default.temporaryDirectory.appendingPathComponent("blueshot-migrate-\(UUID().uuidString)")
        defer {
            try? FileManager.default.removeItem(at: support)
            new.removePersistentDomain(forName: oldName); new.removePersistentDomain(forName: newName)
        }
        let oldHistory = support.appendingPathComponent("Snapmark/ClipboardHistory", isDirectory: true)
        try? FileManager.default.createDirectory(at: oldHistory, withIntermediateDirectories: true)
        try? Data("x".utf8).write(to: oldHistory.appendingPathComponent("item"))

        RenameMigration.run(defaults: new, oldDomain: oldName, appSupport: support)
        check(new.double(forKey: "lineWidth") == 8 && new.double(forKey: "captureSpeed") == 1.4,
              "rename: Snapmark's tool settings carry over to Blueshot")
        check(new.double(forKey: "fontSize") == 30, "rename: a Blueshot setting is never overwritten by the old one")
        check(new.object(forKey: "didConfigureLaunchAtLogin") == nil && new.object(forKey: "requestedScreenCapture") == nil
              && new.object(forKey: "NSWindow Frame X") == nil,
              "rename: login-item, permission-prompt and window-frame state are not copied")
        check(FileManager.default.fileExists(atPath: support.appendingPathComponent("Blueshot/ClipboardHistory/item").path)
              && !FileManager.default.fileExists(atPath: oldHistory.path),
              "rename: clipboard history moves to the Blueshot folder")

        new.set(3, forKey: "lineWidth")
        RenameMigration.run(defaults: new, oldDomain: oldName, appSupport: support)
        check(new.double(forKey: "lineWidth") == 3, "rename: migration runs only once")
    }

    /// The app icon: a dot-matrix "B", light blue on a dark-blue tile.
    static func iconTests(_ dir: URL) {
        let px = 256
        guard let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: px, pixelsHigh: px, bitsPerSample: 8,
                                         samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
                                         bytesPerRow: 0, bitsPerPixel: 0) else { return check(false, "icon renders") }
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
        AppIcon.draw(in: CGRect(x: 0, y: 0, width: px, height: px))
        NSGraphicsContext.restoreGraphicsState()
        try? rep.representation(using: .png, properties: [:])?.write(to: dir.appendingPathComponent("app-icon.png"))
        // Grid geometry mirrors AppIcon.draw: pitch = inner width × 0.78 / 8, centred.
        let inner = CGFloat(px) * 0.84, pitch = inner * 0.78 / 8
        func colour(col: Int, row: Int) -> NSColor? {
            let x = CGFloat(px) / 2 + (CGFloat(col) - 3) * pitch, yFromTop = CGFloat(px) / 2 + (CGFloat(row) - 4) * pitch
            return rep.colorAt(x: Int(x), y: Int(yFromTop))?.usingColorSpace(.sRGB)
        }
        let litDot = colour(col: 1, row: 1), unlitDot = colour(col: 5, row: 1), between = colour(col: 6, row: 4)
        let isLightBlue = { (c: NSColor?) in (c?.blueComponent ?? 0) > 0.9 && (c?.redComponent ?? 1) < 0.75 && (c?.greenComponent ?? 0) > 0.6 }
        let isDarkBlue = { (c: NSColor?) in (c?.blueComponent ?? 0) > (c?.redComponent ?? 1) && (c?.blueComponent ?? 1) < 0.75 }
        check(isLightBlue(litDot) && isLightBlue(colour(col: 5, row: 2)) && isLightBlue(colour(col: 2, row: 4)),
              "icon: the B's dots are light blue (\(String(describing: litDot)))")
        check(isDarkBlue(unlitDot) && isDarkBlue(between) && !isLightBlue(colour(col: 5, row: 4 - 3)),
              "icon: the tile and unlit dots are dark blue (\(String(describing: unlitDot)))")
    }

    /// Fails if any window the suite created could be seen on a display.
    private static func nothingOnScreen(_ section: String) {
        let seen = NSApp.windows.filter { w in
            w.isVisible && w.alphaValue > 0.01 && NSScreen.screens.contains { $0.frame.intersects(w.frame) }
        }
        check(seen.isEmpty, "\(section): nothing visible on your screen \(seen.map { "\(type(of: $0)) \($0.frame)" })")
    }

    // MARK: Fixtures

    static func testImage(width: Int, height: Int) -> CGImage {
        let ctx = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                            space: CGColorSpace(name: CGColorSpace.sRGB)!,
                            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        ctx.setFillColor(CGColor(red: 0.96, green: 0.97, blue: 0.98, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
        ctx.setFillColor(CGColor(red: 0.85, green: 0.88, blue: 0.92, alpha: 1))
        for i in stride(from: 0, to: width, by: 80) { ctx.fill(CGRect(x: i, y: 0, width: 2, height: height)) }
        for j in stride(from: 0, to: height, by: 80) { ctx.fill(CGRect(x: 0, y: j, width: width, height: 2)) }
        // Orientation marker: pure red block at the image's TOP-left (CG y is bottom-up).
        ctx.setFillColor(CGColor(red: 1, green: 0, blue: 0, alpha: 1))
        ctx.fill(CGRect(x: 0, y: height - 40, width: 40, height: 40))
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: ctx, flipped: false)
        NSAttributedString(string: "Fake app window — Blueshot self-test", attributes: [
            .font: NSFont.systemFont(ofSize: CGFloat(height) / 18, weight: .bold), .foregroundColor: NSColor.darkGray,
        ]).draw(at: CGPoint(x: 40, y: CGFloat(height) * 0.8))
        NSGraphicsContext.restoreGraphicsState()
        return ctx.makeImage()!
    }

    static func pixel(_ img: CGImage, _ x: Int, _ y: Int) -> (r: CGFloat, g: CGFloat, b: CGFloat) {
        var data = [UInt8](repeating: 0, count: 4)
        let ctx = CGContext(data: &data, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
                            space: CGColorSpace(name: CGColorSpace.sRGB)!,
                            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        // Image y is top-down; CG draw space is bottom-up.
        ctx.draw(img, in: CGRect(x: -x, y: -(img.height - 1 - y), width: img.width, height: img.height))
        return (CGFloat(data[0]) / 255, CGFloat(data[1]) / 255, CGFloat(data[2]) / 255)
    }

    static func isRed(_ p: (r: CGFloat, g: CGFloat, b: CGFloat)) -> Bool { p.r > 0.8 && p.g < 0.35 && p.b < 0.35 }

    static func write(_ img: CGImage, _ url: URL, pointSize: CGSize) {
        try? ImageExport.write(img, pointSize: pointSize, to: url)
        print("wrote", url.path)
    }

    // MARK: Renderer

    static func renderTests(_ dir: URL) {
        let doc = EditorDocument(image: testImage(width: 1600, height: 1000), scale: 2)
        check(doc.size == CGSize(width: 800, height: 500), "document point size is pixels / scale")
        let red = Style(color: Palette.red, lineWidth: 3, fontSize: 20)
        var blue = red; blue.color = Palette.colors[4].color
        var filledYellow = red; filledYellow.color = Palette.colors[5].color; filledYellow.fillColor = Palette.yellow
        var hl = red; hl.color = Palette.yellow

        doc.annotations = [
            Annotation(shape: .rectangle(CGRect(x: 40, y: 40, width: 200, height: 120)), style: red),
            Annotation(shape: .ellipse(CGRect(x: 280, y: 40, width: 160, height: 120)), style: blue),
            Annotation(shape: .arrow(CGPoint(x: 480, y: 160), CGPoint(x: 620, y: 60)), style: red),
            Annotation(shape: .line(CGPoint(x: 480, y: 200), CGPoint(x: 760, y: 200)), style: blue),
            Annotation(shape: .pen((0..<40).map { CGPoint(x: 60 + CGFloat($0) * 6, y: 260 + sin(CGFloat($0) / 4) * 20) }), style: red),
            Annotation(shape: .highlighter([CGPoint(x: 40, y: 400), CGPoint(x: 420, y: 400)]), style: hl),
            Annotation(shape: .text(CGPoint(x: 480, y: 240), "Click here", .auto), style: red),
            Annotation(shape: .text(CGPoint(x: 480, y: 300), "Filled label", .auto), style: filledYellow),
            Annotation(shape: .step(CGPoint(x: 600, y: 420)), style: red),
            Annotation(shape: .step(CGPoint(x: 660, y: 420)), style: blue),
            Annotation(shape: .step(CGPoint(x: 720, y: 420)), style: red),
        ]
        guard let out = doc.render() else { check(false, "render returns an image"); return }
        check(out.width == 1600 && out.height == 1000, "export keeps full Retina resolution")
        // Rectangle left edge at x=40pt → 80px, mid-height y=100pt → 200px (top-down).
        check(isRed(pixel(out, 80, 200)), "rectangle stroke lands at the expected pixel (top-left origin)")
        check(!isRed(pixel(out, 280, 200)), "outline rectangle interior is not filled")
        check(isRed(pixel(out, 1200 - 22, 840)), "step bubble is filled (sampled beside the digit)")
        let lb = Renderer.bounds(doc.annotations[7])
        let lbPx = pixel(out, Int((lb.minX + 3) * 2), Int((lb.minY + 3) * 2))
        check(lbPx.r > 0.9 && lbPx.g > 0.75 && lbPx.b < 0.2, "text background colour fills the padded box")
        let numbers = doc.stepNumbers()
        check(numbers[doc.annotations[8].id] == 1 && numbers[doc.annotations[10].id] == 3, "steps number 1…3 in order")
        doc.annotations.remove(at: 9)
        check(doc.stepNumbers()[doc.annotations[9].id] == 2, "deleting a step renumbers the rest")
        write(out, dir.appendingPathComponent("render.png"), pointSize: doc.size)

        // Hit testing
        let rect = doc.annotations[0]
        check(Renderer.hitTest(rect, CGPoint(x: 41, y: 100), tolerance: 4), "outline rect hit on its border")
        check(!Renderer.hitTest(rect, CGPoint(x: 140, y: 100), tolerance: 4), "outline rect not hit in its middle")
        var filled = rect; filled.style.fillColor = Palette.red
        check(Renderer.hitTest(filled, CGPoint(x: 140, y: 100), tolerance: 4), "filled rect hit in its middle")
    }

    // MARK: Document

    static func documentTests() {
        let doc = EditorDocument(image: testImage(width: 1600, height: 1000), scale: 2)
        let s = Style(color: Palette.red, lineWidth: 3, fontSize: 20)
        let a = Annotation(shape: .rectangle(CGRect(x: 200, y: 100, width: 50, height: 50)), style: s)
        doc.annotations = [a]
        check(doc.crop(to: CGRect(x: 100, y: 50, width: 400, height: 300)), "crop succeeds")
        check(doc.image.width == 800 && doc.image.height == 600, "crop produces 800×600 px")
        check(doc.annotations[0].shape == .rectangle(CGRect(x: 100, y: 50, width: 50, height: 50)), "crop shifts annotations")
        doc.undo()
        check(doc.image.width == 1600 && doc.annotations[0].shape == a.shape, "undo restores image and annotations")
        doc.redo()
        check(doc.image.width == 800, "redo re-applies crop")
        check(!doc.crop(to: CGRect(x: 5000, y: 5000, width: 10, height: 10)), "crop outside the image is rejected")
    }

    // MARK: Editor (real controller, synthesized events)

    private static func mouse(_ type: NSEvent.EventType, _ p: CGPoint, _ canvas: CanvasView,
                              clicks: Int = 1, flags: NSEvent.ModifierFlags = []) -> NSEvent {
        NSEvent.mouseEvent(with: type, location: canvas.convert(p, to: nil), modifierFlags: flags,
                           timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: canvas.window?.windowNumber ?? 0,
                           context: nil, eventNumber: 0, clickCount: clicks, pressure: 1)!
    }

    private static func drag(_ c: CanvasView, _ a: CGPoint, _ b: CGPoint, flags: NSEvent.ModifierFlags = []) {
        c.mouseDown(with: mouse(.leftMouseDown, a, c, flags: flags))
        for i in 1...6 {
            let t = CGFloat(i) / 6
            c.mouseDragged(with: mouse(.leftMouseDragged, CGPoint(x: a.x + (b.x - a.x) * t, y: a.y + (b.y - a.y) * t), c, flags: flags))
        }
        c.mouseUp(with: mouse(.leftMouseUp, b, c, flags: flags))
    }

    private static func click(_ c: CanvasView, _ p: CGPoint, clicks: Int = 1) {
        c.mouseDown(with: mouse(.leftMouseDown, p, c, clicks: clicks))
        c.mouseUp(with: mouse(.leftMouseUp, p, c, clicks: clicks))
    }

    private static func key(_ c: CanvasView, _ chars: String, code: Int, flags: NSEvent.ModifierFlags = []) {
        let e = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags,
                                 timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: c.window?.windowNumber ?? 0,
                                 context: nil, characters: chars, charactersIgnoringModifiers: chars,
                                 isARepeat: false, keyCode: UInt16(code))!
        c.keyDown(with: e)
    }

    private static func sidebarButton(_ v: NSView, _ t: Tool) -> ToolButton? {
        if let b = v as? ToolButton, b.tool == t { return b }
        for sub in v.subviews { if let b = sidebarButton(sub, t) { return b } }
        return nil
    }

    private static func style(_ c: CanvasView) -> Style { StyleStore.shared.style(for: .text) }

    static func editorTests(_ dir: URL) {
        let ed = EditorWindowController(doc: EditorDocument(image: testImage(width: 1600, height: 1000), scale: 2))
        check(ed.window?.collectionBehavior.contains(.fullScreenAuxiliary) == true, "the editor can open on top of a full-screen app")
        let c = ed.canvas, doc = ed.doc
        ed.window?.contentView?.layoutSubtreeIfNeeded()
        c.setTool(.rectangle)

        drag(c, CGPoint(x: 50, y: 50), CGPoint(x: 200, y: 150))
        check(doc.annotations.count == 1 && doc.annotations[0].shape == .rectangle(CGRect(x: 50, y: 50, width: 150, height: 100)),
              "drag with rectangle tool draws the rectangle")
        check(c.selectedID == doc.annotations[0].id, "new shape is selected for quick tweaks")

        drag(c, CGPoint(x: 300, y: 300), CGPoint(x: 400, y: 340), flags: .shift)
        if case .rectangle(let r) = doc.annotations.last?.shape { check(r.width == r.height, "shift draws a square") }
        else { check(false, "shift draws a square") }

        key(c, "a", code: kVK_ANSI_A)
        check(c.tool == .arrow, "A switches to arrow")
        check(ed.toolSidebar.selected == .arrow, "sidebar highlights the tool chosen by keyboard")
        ed.toolSidebar.onPick?(.ellipse)
        check(c.tool == .ellipse && ed.toolSidebar.selected == .ellipse, "clicking a sidebar tool selects it")
        if let btn = sidebarButton(ed.toolSidebar, .ellipse), let host = ed.window?.contentView {
            btn.onHover?(true)
            let callout = host.subviews.compactMap { $0 as? HoverCallout }.first
            let label = callout?.subviews.compactMap { $0 as? NSTextField }.first?.stringValue ?? ""
            let b = btn.convert(btn.bounds, to: host)
            check(callout?.isHidden == false && label.contains("Ellipse") && label.contains("E")
                  && (callout?.frame.minX ?? 0) > b.maxX, "hover shows name + shortcut to the right of the tool (\(label))")
            btn.onHover?(false)
            check(callout?.isHidden == true, "callout hides when the mouse leaves")
        } else { check(false, "sidebar button found") }
        key(c, "a", code: kVK_ANSI_A)
        drag(c, CGPoint(x: 450, y: 200), CGPoint(x: 600, y: 90))
        check(doc.annotations.count == 3 && doc.annotations[2].tool == .arrow, "arrow drawn")

        key(c, "n", code: kVK_ANSI_N)
        click(c, CGPoint(x: 650, y: 300))
        click(c, CGPoint(x: 700, y: 300))
        let steps = doc.annotations.filter { $0.shape.isStep }
        check(steps.count == 2 && doc.stepNumbers()[steps[1].id] == 2, "step tool drops 1 then 2")

        key(c, "v", code: kVK_ANSI_V)
        let rectID = doc.annotations[0].id
        drag(c, CGPoint(x: 50, y: 100), CGPoint(x: 70, y: 130))   // grab left border, move by (20, 30)
        check(doc.annotation(id: rectID)?.shape == .rectangle(CGRect(x: 70, y: 80, width: 150, height: 100)),
              "select tool moves a shape by its border")
        c.undo(nil)
        check(doc.annotation(id: rectID)?.shape == .rectangle(CGRect(x: 50, y: 50, width: 150, height: 100)), "undo reverts the move")
        c.redo(nil)
        check(doc.annotation(id: rectID)?.shape == .rectangle(CGRect(x: 70, y: 80, width: 150, height: 100)), "redo re-applies the move")

        // Resize from the bottom-right handle.
        click(c, CGPoint(x: 70, y: 130))
        drag(c, CGPoint(x: 220, y: 180), CGPoint(x: 260, y: 200))
        check(doc.annotation(id: rectID)?.shape == .rectangle(CGRect(x: 70, y: 80, width: 190, height: 120)), "handle resizes the shape")

        // Recolour the selection from the toolbar path.
        c.applyStyle { $0.color = Palette.colors[4].color }
        check(doc.annotation(id: rectID)?.style.color.isClose(to: Palette.colors[4].color) == true, "style change applies to selection")

        let before = doc.annotations.count
        key(c, "\u{8}", code: kVK_Delete)
        check(doc.annotations.count == before - 1 && doc.annotation(id: rectID) == nil, "delete removes the selection")
        c.undo(nil)
        check(doc.annotation(id: rectID) != nil, "undo restores the deleted shape")

        // Text: click, type, Return commits.
        key(c, "t", code: kVK_ANSI_T)
        click(c, CGPoint(x: 300, y: 420))
        if let tv = c.textView {
            tv.insertText("Hello Blueshot", replacementRange: NSRange(location: NSNotFound, length: 0))
            _ = c.textView(tv, doCommandBy: #selector(NSResponder.insertNewline(_:)))
        }
        check(!c.isEditingText && doc.annotations.contains { if case .text(_, "Hello Blueshot", _) = $0.shape { true } else { false } },
              "text tool types and commits on Return")

        // Re-edit existing text by clicking it with the text tool, then clear it → it is removed.
        let textCount = doc.annotations.filter { $0.shape.isText }.count
        click(c, CGPoint(x: 310, y: 420))
        check(c.isEditingText, "clicking existing text re-opens it for editing")
        c.textView?.string = "Hello again"
        c.commitTextEditing()
        check(doc.annotations.contains { if case .text(_, "Hello again", _) = $0.shape { true } else { false } }
              && doc.annotations.filter { $0.shape.isText }.count == textCount, "editing text updates in place")

        // Text box: drag moves it (text tool stays active), side handle sets wrap width, styles apply.
        guard let tIdx = doc.annotations.lastIndex(where: { $0.shape.isText }),
              case .text(let o0, _, _) = doc.annotations[tIdx].shape else { check(false, "text box exists"); return }
        let tID = doc.annotations[tIdx].id
        check(c.selectedID == tID, "committed text box stays selected")
        drag(c, CGPoint(x: o0.x + 20, y: o0.y + 8), CGPoint(x: o0.x + 70, y: o0.y + 28))
        if case .text(let o1, _, _) = doc.annotation(id: tID)?.shape {
            check(abs(o1.x - o0.x - 50) < 0.01 && abs(o1.y - o0.y - 20) < 0.01 && !c.isEditingText,
                  "dragging a text box with the text tool moves it (no edit)")
        }
        c.undo(nil)
        if case .text(let o2, _, _) = doc.annotation(id: tID)?.shape { check(o2 == o0, "undo puts the text box back") }

        if let t = doc.annotation(id: tID) {
            let b0 = Renderer.bounds(t)
            let right = Renderer.handles(t).first { $0.0 == .box(1, 0) }!.1
            drag(c, right, CGPoint(x: b0.minX + 60, y: right.y))
            if let t2 = doc.annotation(id: tID), case .text(_, _, let w) = t2.shape {
                let b1 = Renderer.bounds(t2)
                check(w.wrapWidth != nil && abs(b1.width - 60) < 1.5 && b1.height > b0.height * 1.5,
                      "right handle narrows the box and the text wraps (\(b0.size) → \(b1.size))")
            } else { check(false, "right handle sets a wrap width") }
        }

        c.applyStyle { $0.fillColor = Palette.yellow; $0.borderColor = Palette.colors[4].color }
        if let t = doc.annotation(id: tID) {
            check(t.style.fillColor?.isClose(to: Palette.yellow) == true && t.style.borderColor != nil,
                  "fill + border apply to the selected text box")
            let b = Renderer.bounds(t)
            if let img = doc.render() {
                let sc = doc.scale
                let bg = pixel(img, Int((b.minX + 6) * sc), Int((b.maxY - 4) * sc))
                let border = pixel(img, Int((b.minX + 1) * sc), Int(b.midY * sc))
                check(bg.r > 0.9 && bg.g > 0.75 && bg.b < 0.2, "text box background renders yellow")
                check(border.b > 0.8 && border.r < 0.3, "text box border renders blue")
            }
        }

        // Text box sizing: draw before typing, 8 handles, clamping, resize while typing.
        key(c, "t", code: kVK_ANSI_T)
        drag(c, CGPoint(x: 520, y: 40), CGPoint(x: 700, y: 140))
        let drawn = c.editingBounds ?? .zero
        check(c.isEditingText && abs(drawn.width - 180) < 1 && abs(drawn.height - 100) < 1,
              "dragging with the text tool draws an empty box at that size, ready to type (\(drawn.size))")
        if let tv = c.textView {
            tv.insertText("Sized box", replacementRange: NSRange(location: NSNotFound, length: 0))
            _ = c.textView(tv, doCommandBy: #selector(NSResponder.insertNewline(_:)))
        }
        guard let boxID = c.selectedID, let box0 = doc.annotation(id: boxID).map(Renderer.bounds) else {
            check(false, "drawn text box committed and selected"); return
        }
        check(abs(box0.width - 180) < 1 && abs(box0.height - 100) < 1, "typed box keeps the drawn size (\(box0.size))")

        func handlePoint(_ hx: Int, _ hy: Int) -> CGPoint {
            Renderer.handles(doc.annotation(id: boxID)!).first { $0.0 == .box(hx, hy) }!.1
        }
        var h = handlePoint(0, 1)
        drag(c, h, CGPoint(x: h.x, y: h.y + 40))
        var b = Renderer.bounds(doc.annotation(id: boxID)!)
        check(abs(b.height - 140) < 1 && abs(b.width - 180) < 1 && abs(b.minY - box0.minY) < 0.5,
              "bottom handle makes the box taller only (\(b.size))")
        h = handlePoint(1, 1)
        drag(c, h, CGPoint(x: h.x + 30, y: h.y + 30))
        b = Renderer.bounds(doc.annotation(id: boxID)!)
        check(abs(b.width - 210) < 1 && abs(b.height - 170) < 1 && b.origin == box0.origin,
              "corner handle resizes diagonally (\(b.size))")
        h = handlePoint(0, 1)
        drag(c, h, CGPoint(x: h.x, y: box0.minY - 50))
        b = Renderer.bounds(doc.annotation(id: boxID)!)
        let oneLine = Renderer.textBounds(.zero, "Sized box", doc.annotation(id: boxID)!.style).height
        check(abs(b.minY - box0.minY) < 0.5 && abs(b.height - oneLine) < 1.5,
              "box can't shrink smaller than its text (height \(b.height) vs text \(oneLine))")
        let bottomBefore = b.maxY
        h = handlePoint(0, -1)
        drag(c, h, CGPoint(x: h.x, y: bottomBefore + 200))
        b = Renderer.bounds(doc.annotation(id: boxID)!)
        check(abs(b.maxY - bottomBefore) < 0.5, "top handle keeps the bottom edge anchored")
        // The top-handle drag above was a no-op (box already as short as its text), so 3 resizes to undo.
        c.undo(nil); c.undo(nil); c.undo(nil)
        let undone = doc.annotation(id: boxID).map(Renderer.bounds)
        check(undone == box0, "undo walks back every resize (\(undone.map { "\($0)" } ?? "box gone"))")

        // Resize the box while typing in it.
        click(c, CGPoint(x: 560, y: 320))
        if let e0 = c.editingBounds {
            let right = CGPoint(x: e0.maxX, y: e0.midY)
            if let tv = c.textView {
                check(tv.hitTest(right) == nil && tv.hitTest(CGPoint(x: e0.midX, y: e0.midY)) === tv,
                      "clicks on the box edge fall through to the handles while typing")
            }
            drag(c, right, CGPoint(x: e0.maxX + 120, y: e0.midY))
            let e1 = c.editingBounds ?? .zero
            check(c.isEditingText && e1.width > e0.width + 100, "box resizes while typing (\(e0.width) → \(e1.width))")
            let bottom = CGPoint(x: e1.midX, y: e1.maxY)
            drag(c, bottom, CGPoint(x: e1.midX, y: e1.maxY + 60))
            check(c.isEditingText && (c.editingBounds?.height ?? 0) > e1.height + 50, "box grows taller while typing")
            c.textView?.insertText("typed after resizing", replacementRange: NSRange(location: NSNotFound, length: 0))
            c.commitTextEditing()
            if let id = c.selectedID, let a = doc.annotation(id: id) {
                check(abs(Renderer.bounds(a).width - (c.editingBounds ?? Renderer.bounds(a)).width) < 1
                      && Renderer.bounds(a).height > e1.height + 50, "resized empty box keeps its size once text is typed")
            }
        } else { check(false, "click starts a text box") }

        // Drawn box: keeps its width, fills its own empty space first, then grows downward.
        c.setTool(.text)
        drag(c, CGPoint(x: 420, y: 330), CGPoint(x: 520, y: 400))   // 100×70 drawn box
        let drawnW = c.editingBounds?.width ?? 0
        c.textView?.insertText("two short lines", replacementRange: NSRange(location: NSNotFound, length: 0))
        let filled = c.editingBounds ?? .zero
        check(abs(filled.width - drawnW) < 0.5 && abs(filled.height - 70) < 0.5,
              "text wraps inside the drawn box and uses its empty space before growing (\(filled.size))")
        c.textView?.insertText(" and then finally, when starting a text box that keeps on going", replacementRange: NSRange(location: NSNotFound, length: 0))
        let grown = c.editingBounds ?? .zero
        check(abs(grown.width - drawnW) < 0.5 && grown.height > 70 + 20,
              "once full, the box grows downward, not sideways (\(drawnW) wide → \(grown.size))")
        // ⇧↩ then a letter: the empty new line is already its final height, so typing on it doesn't shrink the box,
        // and the box is exactly as tall as the text view lays the text out (no spare line under the caret).
        if let tv = c.textView, let lm = tv.layoutManager, let tc = tv.textContainer {
            func laidOut() -> CGFloat { lm.ensureLayout(for: tc); return lm.usedRect(for: tc).height }
            tv.insertNewlineIgnoringFieldEditor(nil)
            let blankLine = c.editingBounds ?? .zero
            let blankLaid = laidOut()
            tv.insertText("M", replacementRange: NSRange(location: NSNotFound, length: 0))
            let typedLine = c.editingBounds ?? .zero
            check(blankLine.height > grown.height + 10 && abs(typedLine.height - blankLine.height) < 0.5,
                  "an empty new line makes the box one line taller, and typing on it keeps that height (\(grown.height) → \(blankLine.height) → \(typedLine.height))")
            check(abs(blankLine.height - ceil(blankLaid)) < 1.5,
                  "the box fits the text view's own layout with the caret on an empty last line (\(blankLine.height) vs \(blankLaid))")
            tv.deleteBackward(nil); tv.deleteBackward(nil)
            check(abs((c.editingBounds ?? .zero).height - grown.height) < 0.5, "deleting the new line shrinks the box back")
        }
        _ = c.textView(c.textView!, doCommandBy: #selector(NSResponder.insertNewline(_:)))
        guard let gID = c.selectedID, let g0 = doc.annotation(id: gID).map(Renderer.bounds) else { check(false, "grown box committed"); return }
        check(abs(g0.width - grown.width) < 1.5 && abs(g0.height - grown.height) < 1, "committed box matches what you saw while typing")
        let rh = Renderer.handles(doc.annotation(id: gID)!).first { $0.0 == .box(1, 0) }!.1
        drag(c, rh, CGPoint(x: g0.minX + 70, y: rh.y))
        let narrow = Renderer.bounds(doc.annotation(id: gID)!)
        check(abs(narrow.width - 70) < 1.5 && narrow.height > g0.height && narrow.minY == g0.minY,
              "narrowing wraps the text more and the box extends downward (\(narrow.size))")
        let rh2 = Renderer.handles(doc.annotation(id: gID)!).first { $0.0 == .box(1, 0) }!.1
        drag(c, rh2, CGPoint(x: g0.minX + 360, y: rh2.y))
        let wide = Renderer.bounds(doc.annotation(id: gID)!)
        check(abs(wide.width - 360) < 1.5 && wide.height < narrow.height && wide.height >= 70 - 0.5,
              "widening again unwraps it, keeping the drawn height as the minimum (\(wide.size))")
        // Typing more into a box you sized: it wraps at that width and grows downward.
        click(c, CGPoint(x: wide.midX, y: wide.midY))
        c.textView?.moveToEndOfDocument(nil)   // re-opening selects all; add to the end instead
        c.textView?.insertText(String(repeating: " and more words to fill the box", count: 6), replacementRange: NSRange(location: NSNotFound, length: 0))
        let more = c.editingBounds ?? .zero
        check(abs(more.width - 360) < 1.5 && more.height > wide.height,
              "typing into a resized box wraps at its width and grows downward (editing \(c.isEditingText) \(more) vs \(wide) text: \(c.textView?.string.count ?? -1))")
        c.commitTextEditing()

        // Clicked (auto) box: widens up to ~400pt, then wraps and grows downward.
        c.setTool(.text)
        click(c, CGPoint(x: 60, y: 60))
        c.textView?.insertText(String(repeating: "a clicked text box that should wrap ", count: 4),
                               replacementRange: NSRange(location: NSNotFound, length: 0))
        let auto = c.editingBounds ?? .zero
        let autoLine = Renderer.textBounds(.zero, "x", style(c)).height
        check(auto.width <= 401 && auto.width > 300 && auto.height > autoLine * 2,
              "a clicked box widens to a limit, then grows downward (\(auto.size))")
        c.commitTextEditing()

        // ⌘↑ / ⌘↓ change the selected text box's size; disabled for non-text.
        let fsBefore = doc.annotation(id: c.selectedID)?.style.fontSize ?? 0
        ed.increaseFontSize(nil)
        let fsUp = doc.annotation(id: c.selectedID)?.style.fontSize ?? 0
        ed.decreaseFontSize(nil)
        check(fsUp > fsBefore && doc.annotation(id: c.selectedID)?.style.fontSize == fsBefore,
              "⌘↑ / ⌘↓ step the text size up and back down (\(fsBefore) → \(fsUp))")
        let bigger = NSMenuItem(title: "Bigger", action: #selector(EditorWindowController.increaseFontSize(_:)), keyEquivalent: "")
        check(ed.validateMenuItem(bigger), "Bigger is enabled for a text box")
        c.setTool(.rectangle)
        check(!ed.validateMenuItem(bigger), "Bigger is disabled when no text is involved (arrows keep working)")

        // Number keys set the colour of the selection.
        drag(c, CGPoint(x: 600, y: 60), CGPoint(x: 700, y: 120))
        let rID = c.selectedID
        key(c, "5", code: kVK_ANSI_5)
        check(doc.annotation(id: rID)?.style.color.isClose(to: Palette.colors[4].color) == true, "pressing 5 turns the selected shape blue")
        key(c, "1", code: kVK_ANSI_1)
        check(doc.annotation(id: rID)?.style.color.isClose(to: Palette.colors[0].color) == true, "pressing 1 turns it red")
        key(c, "2", code: kVK_ANSI_2)
        c.setTool(.rectangle)
        drag(c, CGPoint(x: 600, y: 160), CGPoint(x: 700, y: 220))
        check(doc.annotation(id: c.selectedID)?.style.color.isClose(to: Palette.colors[1].color) == true,
              "the colour you pick also applies to the next shape you draw")
        // Border sits on the main toolbar row with Fill.
        if let content = ed.window?.contentView {
            func menus(_ v: NSView) -> [ColorMenuButton] { (v as? ColorMenuButton).map { [$0] } ?? v.subviews.flatMap(menus) }
            let m = menus(content)
            check(m.count == 2 && m[0].superview === m[1].superview, "Border and Fill sit on the same toolbar row")
        }

        // Empty text boxes: drawn or visible ones survive Esc; an empty invisible click-made one doesn't.
        func escapeTyping() { if let tv = c.textView { _ = c.textView(tv, doCommandBy: #selector(NSResponder.cancelOperation(_:))) } }
        c.setTool(.text)
        let countBefore = doc.annotations.count
        drag(c, CGPoint(x: 600, y: 300), CGPoint(x: 720, y: 380))
        escapeTyping()
        let kept = doc.annotations.last
        check(doc.annotations.count == countBefore + 1 && kept.map { Renderer.bounds($0).size == CGSize(width: 120, height: 80) } == true,
              "an empty drawn text box stays when you press Esc, at the size you drew")
        c.setTool(.text)
        click(c, CGPoint(x: 660, y: 340))
        c.textView?.moveToEndOfDocument(nil)
        c.textView?.insertText("filled in later", replacementRange: NSRange(location: NSNotFound, length: 0))
        c.commitTextEditing()
        check(doc.annotation(id: kept?.id).map { if case .text(_, "filled in later", _) = $0.shape { true } else { false } } == true,
              "you can click the empty box later and type into it")
        let n1 = doc.annotations.count
        StyleStore.shared.update(for: .text) { $0.fillColor = .white }
        c.setTool(.text)
        click(c, CGPoint(x: 760, y: 20))
        escapeTyping()
        check(doc.annotations.count == n1 + 1, "an empty clicked box with a background stays on Esc")
        StyleStore.shared.update(for: .text) { $0.fillColor = nil; $0.borderColor = nil }
        c.setTool(.text)
        click(c, CGPoint(x: 760, y: 240))
        escapeTyping()
        check(doc.annotations.count == n1 + 1, "an empty, invisible clicked box is discarded (nothing to see or grab)")

        // Esc: back to the select tool, then deselect; never closes.
        key(c, "r", code: kVK_ANSI_R)
        key(c, "\u{1b}", code: kVK_Escape)
        check(c.tool == .select, "Esc switches to the select tool")
        click(c, CGPoint(x: 70, y: 130))
        key(c, "\u{1b}", code: kVK_Escape)
        check(c.selectedID == nil, "second Esc clears the selection")
        key(c, "\u{1b}", code: kVK_Escape)
        check(c.tool == .select, "extra Esc does nothing (editor stays open)")
        key(c, "t", code: kVK_ANSI_T)
        click(c, CGPoint(x: 500, y: 120))
        if let tv = c.textView {
            tv.insertText("Esc test", replacementRange: NSRange(location: NSNotFound, length: 0))
            _ = c.textView(tv, doCommandBy: #selector(NSResponder.cancelOperation(_:)))
        }
        check(!c.isEditingText && c.tool == .select && doc.annotation(id: c.selectedID)?.shape.isText == true,
              "Esc while typing keeps the text and returns to select with the box selected")

        // Pen + highlighter
        key(c, "p", code: kVK_ANSI_P)
        drag(c, CGPoint(x: 40, y: 460), CGPoint(x: 240, y: 470))
        key(c, "h", code: kVK_ANSI_H)
        drag(c, CGPoint(x: 280, y: 460), CGPoint(x: 520, y: 462), flags: .shift)
        check(doc.annotations.last?.tool == .highlighter, "highlighter stroke drawn")
        if case .highlighter(let pts) = doc.annotations.last?.shape {
            check(pts.count == 2 && abs(pts[1].y - pts[0].y) < 0.001, "shift makes a straight horizontal highlight")
        }

        // Snapshot the full editor UI before cropping (on screen, so native controls draw).
        Headless.conceal(ed.window)   // drawn for real, but transparent and off every screen
        ed.window?.orderFrontRegardless()
        RunLoop.current.run(until: Date().addingTimeInterval(0.6))
        if ProcessInfo.processInfo.environment["BLUESHOT_DUMP"] != nil, let v = ed.window?.contentView {
            print("window", ed.window!.frame, "ambiguous:", v.hasAmbiguousLayout)
            for sub in v.subviews { print(" ", type(of: sub), sub.frame, sub.hasAmbiguousLayout) }
            if let sb = sidebarButton(ed.toolSidebar, .select) { print("  select btn", sb.convert(sb.bounds, to: v)) }
        }
        if let v = ed.window?.contentView, let rep = v.bitmapImageRepForCachingDisplay(in: v.bounds) {
            v.cacheDisplay(in: v.bounds, to: rep)
            try? rep.representation(using: .png, properties: [:])?.write(to: dir.appendingPathComponent("editor.png"))
            print("wrote", dir.appendingPathComponent("editor.png").path)
        }

        // Close guard: uncopied changes must block a silent close.
        check(ed.hasUnexportedChanges, "editor tracks uncopied markup")

        // Copy: clipboard gets PNG + TIFF at full resolution.
        ed.copyImage(nil)
        let pb = ImageExport.pasteboard
        let png = pb.data(forType: .png).flatMap { NSBitmapImageRep(data: $0) }
        check(png?.pixelsWide == 1600 && png?.pixelsHigh == 1000, "⌘C puts a full-res PNG on the clipboard")
        check(pb.data(forType: .tiff) != nil, "clipboard also carries TIFF")
        check(!ed.hasUnexportedChanges, "copy clears the unsaved-markup flag")

        // Crop with Return.
        key(c, "c", code: kVK_ANSI_C)
        drag(c, CGPoint(x: 20, y: 20), CGPoint(x: 420, y: 320))
        key(c, "\r", code: kVK_Return)
        check(doc.size == CGSize(width: 400, height: 300) && c.frame.size == doc.size, "crop tool + Return crops canvas")
        check(c.tool != .crop, "crop hands back the previous tool")
        c.undo(nil)
        check(doc.size == CGSize(width: 800, height: 500) && c.frame.size == doc.size, "undo un-crops")

        if let out = doc.render() { write(out, dir.appendingPathComponent("editor-export.png"), pointSize: doc.size) }
        ed.window?.orderOut(nil)
    }

    // MARK: Overlay

    static func overlayMathTests() {
        let img = testImage(width: 3024, height: 1964)   // 1512×982 pt @2x
        let viewSize = CGSize(width: 1512, height: 982)
        let (crop, scale) = SelectionOverlayController.crop(img, viewSize: viewSize,
                                                             rect: CGRect(x: 100, y: 50, width: 300.5, height: 200))
        check(scale == 2, "overlay derives a 2× scale on Retina")
        check(crop?.width == 601 && crop?.height == 400, "overlay crops at pixel precision")
        let topLeft = SelectionOverlayController.crop(img, viewSize: viewSize, rect: CGRect(x: 0, y: 0, width: 10, height: 10)).0
        let bottomLeft = SelectionOverlayController.crop(img, viewSize: viewSize, rect: CGRect(x: 0, y: 972, width: 10, height: 10)).0
        check(topLeft.map { isRed(pixel($0, 5, 5)) } == true && bottomLeft.map { !isRed(pixel($0, 5, 5)) } == true,
              "overlay crop uses a top-left origin (red marker found top-left only)")

        // Drive a real OverlayView hosted in a window, like the app does.
        let view = OverlayView(frame: CGRect(origin: .zero, size: viewSize), image: img, backingScale: 2)
        let win = NSWindow(contentRect: CGRect(origin: CGPoint(x: -4000, y: -4000), size: viewSize),
                           styleMask: .borderless, backing: .buffered, defer: false)
        win.contentView = view
        var completed: CGRect?
        view.onComplete = { completed = $0 }
        func ev(_ t: NSEvent.EventType, _ p: CGPoint) -> NSEvent {
            NSEvent.mouseEvent(with: t, location: view.convert(p, to: nil), modifierFlags: [], timestamp: 0,
                               windowNumber: win.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!
        }
        view.mouseDown(with: ev(.leftMouseDown, CGPoint(x: 100, y: 50)))
        view.mouseDragged(with: ev(.leftMouseDragged, CGPoint(x: 400, y: 250)))
        let border = view.debugBorderFrameInView
        check(border.map { abs($0.minX - 100) < 1 && abs($0.minY - 50) < 1 && abs($0.width - 300) < 1 && abs($0.height - 200) < 1 } == true,
              "overlay border is drawn where the user drags (top of screen stays at top) \(border.map { "\($0)" } ?? "nil")")

        // Render the layer tree. Whatever vertical convention render(in:) uses, the red marker (image top)
        // and the clear selection hole (dragged near the top) must land on the same side, or the user
        // would see the highlight over a different region than the one captured.
        if let root = view.layer {
            let h = Int(viewSize.height)
            let ctx = CGContext(data: nil, width: Int(viewSize.width), height: h, bitsPerComponent: 8,
                                bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
            root.render(in: ctx)
            if let shot = ctx.makeImage() {
                func redish(_ p: (r: CGFloat, g: CGFloat, b: CGFloat)) -> Bool { p.r > 0.5 && p.g < 0.15 && p.b < 0.15 }
                let markerAtTop = redish(pixel(shot, 5, 5)), markerAtBottom = redish(pixel(shot, 5, h - 6))
                let holeAtTop = pixel(shot, 250, 150).r > pixel(shot, 250, h - 151).r + 0.15
                let holeAtBottom = pixel(shot, 250, h - 151).r > pixel(shot, 250, 150).r + 0.15
                check(markerAtTop != markerAtBottom && holeAtTop != holeAtBottom, "overlay renders a marker and a selection hole")
                check(markerAtTop == holeAtTop, "selection highlight sits over the captured region (image and overlay agree)")
            }
        }
        view.mouseUp(with: ev(.leftMouseUp, CGPoint(x: 400, y: 250)))
        check(completed.map { $0 == CGRect(x: 100, y: 50, width: 300, height: 200) } == true, "overlay completes with the dragged rect")
        // Magnifier stays below-right of the cursor and never flips to the other side.
        let b = CGRect(origin: .zero, size: viewSize)
        let f1 = OverlayView.magnifierFrame(cursor: CGPoint(x: 400, y: 300), size: 120, bounds: b)
        let f2 = OverlayView.magnifierFrame(cursor: CGPoint(x: 1450, y: 950), size: 120, bounds: b)
        check(f1.origin == CGPoint(x: 424, y: 324), "magnifier sits below-right of the cursor")
        check(f2.minX >= 1450 - 120 && f2.maxX <= viewSize.width && f2.maxY <= viewSize.height && f2.minX > 1300,
              "near the corner it slides to stay on screen instead of flipping left/up (\(f2))")
        // Virtual pointer path: a global (Cocoa) point maps to the right local top-left point.
        let g = CGPoint(x: win.frame.minX + 100, y: win.frame.maxY - 50)
        check(view.local(fromGlobal: g) == CGPoint(x: 100, y: 50), "global pointer position maps to overlay coordinates")
        view.pointerDown(CGPoint(x: 10, y: 10))
        view.pointerDragged(CGPoint(x: 5000, y: 5000), square: false)
        check(view.debugBorderFrameInView.map { $0.maxX <= viewSize.width + 1 && $0.maxY <= viewSize.height + 1 } == true,
              "a drag that runs off the display is clamped to it")
    }

    // MARK: Multi-select

    // MARK: Pasting pictures

    /// Solid blue picture with a green block in its top-left corner (to catch upside-down drawing).
    static func bluePicture(width: Int, height: Int) -> CGImage {
        let ctx = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                            space: CGColorSpace(name: CGColorSpace.sRGB)!,
                            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        ctx.setFillColor(CGColor(red: 0, green: 0, blue: 1, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
        ctx.setFillColor(CGColor(red: 0, green: 1, blue: 0, alpha: 1))
        ctx.fill(CGRect(x: 0, y: height - height / 4, width: width / 4, height: height / 4))
        return ctx.makeImage()!
    }

    private static var textBorderAtStart: NSColor?? = .none
    private static func savedTextBorder(_ store: StyleStore) -> NSColor? { textBorderAtStart ?? nil }

    static func pasteImageTests(_ dir: URL) {
        textBorderAtStart = .some(StyleStore.shared.borderColor)
        let ed = EditorWindowController(doc: EditorDocument(image: testImage(width: 1600, height: 1000), scale: 2))
        let c = ed.canvas, doc = ed.doc
        ed.window?.contentView?.layoutSubtreeIfNeeded()
        let pb = NSPasteboard(name: .init("local.blueshot.selftest.paste"))
        let realPB = CanvasView.pasteboard
        CanvasView.pasteboard = pb
        defer { CanvasView.pasteboard = realPB }
        func put(_ img: CGImage, points: CGSize) {
            let real = ImageExport.pasteboard       // the same path a Blueshot/screenshot copy takes
            ImageExport.pasteboard = pb
            ImageExport.copyToClipboard(img, pointSize: points)
            ImageExport.pasteboard = real
        }
        func images() -> [Annotation] { doc.annotations.filter(\.shape.isImage) }
        func rect(_ a: Annotation?) -> CGRect { a.map(Renderer.bounds) ?? .null }

        pb.clearContents(); pb.setString("just text", forType: .string)
        check(!CanvasView.canReadImage(pb) && !c.validateMenuItem(NSMenuItem(title: "Paste", action: #selector(CanvasView.paste(_:)), keyEquivalent: "v")),
              "Paste is off when the clipboard has no picture")

        c.setTool(.rectangle)
        put(bluePicture(width: 400, height: 200), points: CGSize(width: 200, height: 100))
        check(c.validateMenuItem(NSMenuItem(title: "Paste", action: #selector(CanvasView.paste(_:)), keyEquivalent: "v")), "Paste is on with a picture on the clipboard")
        c.paste(nil)
        let first = images().first
        let shown = c.visibleRect.intersection(c.bounds)
        check(images().count == 1 && rect(first).size == CGSize(width: 200, height: 100),
              "⌘V adds the picture at its real size (Retina-aware: 400×200 px → 200×100 pt) (\(rect(first)))")
        check(abs(rect(first).midX - shown.midX) <= 1 && abs(rect(first).midY - shown.midY) <= 1, "the picture lands in the middle of what you can see")
        check(c.tool == .select && c.selectedIDs == [first!.id], "the pasted picture is selected, ready to move or resize")

        let flat = doc.render()!
        let r = rect(first)
        let mid = pixel(flat, Int(r.midX * 2), Int(r.midY * 2))
        let corner = pixel(flat, Int((r.minX + 10) * 2), Int((r.minY + 10) * 2))
        check(mid.b > 0.9 && mid.r < 0.1 && corner.g > 0.9 && corner.b < 0.1,
              "the picture is in the copied/saved image, the right way up (mid \(mid), top-left \(corner))")

        // Resizing: corners keep proportions, ⇧ frees them, sides stretch.
        let a0 = first!
        let big = Renderer.resized(a0, handle: .box(1, 1), to: CGPoint(x: r.maxX + 100, y: r.maxY + 10), constrain: false)
        check(abs(rect(big).width / rect(big).height - 2) < 0.01 && rect(big).minX == r.minX && rect(big).minY == r.minY,
              "dragging a corner keeps the picture's proportions (\(rect(big).size))")
        let free = Renderer.resized(a0, handle: .box(1, 1), to: CGPoint(x: r.maxX + 100, y: r.maxY + 10), constrain: true)
        check(rect(free).size == CGSize(width: 300, height: 110), "⇧-dragging a corner resizes freely (\(rect(free).size))")
        let side = Renderer.resized(a0, handle: .box(1, 0), to: CGPoint(x: r.maxX + 50, y: r.midY), constrain: false)
        check(rect(side).size == CGSize(width: 250, height: 100), "a side handle stretches one way")
        let tiny = Renderer.resized(a0, handle: .box(1, 1), to: CGPoint(x: r.minX - 500, y: r.minY - 500), constrain: false)
        check(rect(tiny).width >= 8 && rect(tiny).height >= 8, "a picture can't be shrunk to nothing")
        drag(c, CGPoint(x: r.maxX, y: r.maxY), CGPoint(x: r.maxX + 100, y: r.maxY + 50))
        let afterDrag = rect(images().first)
        check(abs(afterDrag.width / afterDrag.height - 2) < 0.01 && afterDrag.width > 250, "dragging its corner handle in the editor resizes it (\(afterDrag.size))")
        drag(c, CGPoint(x: afterDrag.midX, y: afterDrag.midY), CGPoint(x: afterDrag.midX - 40, y: afterDrag.midY + 30))
        check(rect(images().first).origin == CGPoint(x: afterDrag.minX - 40, y: afterDrag.minY + 30), "dragging the picture moves it")

        c.undo(nil); c.undo(nil); c.undo(nil)
        check(images().isEmpty, "⌘Z takes the paste back in one step")
        c.redo(nil)
        check(images().count == 1, "⌘⇧Z puts it back")

        // A huge picture is scaled down to fit the view.
        put(bluePicture(width: 8000, height: 6000), points: CGSize(width: 4000, height: 3000))
        c.paste(nil)
        let huge = rect(images().last)
        check(images().count == 2 && huge.width <= shown.width * 0.9 + 1 && huge.height <= shown.height * 0.9 + 1
              && abs(huge.width / huge.height - 4.0 / 3) < 0.01, "a huge picture is shrunk to fit, keeping its shape (\(huge.size))")
        check(c.selectedIDs == [images().last!.id], "only the newest paste is selected")

        // Layering works like any other element.
        let topID = images().last!.id
        c.setTool(.select)
        c.selectedIDsForTesting = [topID]
        c.sendToBack(nil)
        check(doc.annotations.first?.id == topID, "a picture can be sent behind other elements")

        // Pasting while typing in a text box: a picture goes on the screenshot, text still pastes as text.
        doc.annotations.removeAll()
        c.setTool(.text)
        click(c, CGPoint(x: 100, y: 400))
        let tv = c.subviews.compactMap { $0 as? BoxTextView }.first
        check(c.isEditingText && tv != nil, "clicking with the text tool opens a box to type in")
        put(bluePicture(width: 60, height: 60), points: CGSize(width: 30, height: 30))
        tv?.paste(nil)
        check(images().count == 1 && !c.isEditingText, "pasting a picture while typing puts it on the screenshot")
        c.setTool(.text)
        click(c, CGPoint(x: 300, y: 400))
        pb.clearContents(); pb.setString("hello", forType: .string)
        let tv2 = c.subviews.compactMap { $0 as? BoxTextView }.first
        tv2?.paste(nil)
        check(tv2?.string == "hello" && c.isEditingText, "pasting text while typing still pastes text")
        c.commitPendingEdits()

        // File copied in Finder.
        let file = dir.appendingPathComponent("paste-me.png")
        try? ImageExport.write(bluePicture(width: 120, height: 80), pointSize: CGSize(width: 120, height: 80), to: file)
        pb.clearContents(); pb.writeObjects([file as NSURL])
        let fromFile = CanvasView.images(from: pb)
        check(fromFile.count == 1 && fromFile.first?.0.width == 120, "an image file copied in Finder pastes as the picture")

        // Border: colour (or None) from the Border menu, thickness from the width buttons. Remembered for the next paste.
        let store = StyleStore.shared
        let savedBorder = (store.pictureBorderColor, store.pictureBorderWidth)
        defer { store.pictureBorderColor = savedBorder.0; store.pictureBorderWidth = savedBorder.1; store.save() }
        store.pictureBorderColor = nil; store.pictureBorderWidth = 3
        doc.annotations.removeAll()
        put(bluePicture(width: 400, height: 200), points: CGSize(width: 200, height: 100))
        c.paste(nil)
        ed.canvasStateChanged()
        func pic() -> Annotation { images().last! }
        let plain = pic()
        guard case .image(let pr, _) = plain.shape else { return }
        check(plain.style.borderColor == nil && rect(plain) == pr, "a pasted picture starts with no border")
        check(ed.borderButton.isEnabled && ed.widthControl.isEnabled && !ed.swatches.contains { $0.isEnabled },
              "with a picture selected, Border and width are available (colour swatches aren't)")
        func pickBorder(_ name: String) {
            guard let m = ed.borderButton.menu, let i = m.items.firstIndex(where: { $0.title == name }) else { return check(false, "Border menu has \(name)") }
            m.performActionForItem(at: i)
        }
        let blue = Palette.colors.first { $0.name == "Blue" }!.color
        pickBorder("Blue")
        check(pic().style.borderColor?.isClose(to: blue) == true && pic().style.lineWidth == 3, "Border → Blue frames the picture")
        ed.widthControl.selectedSegment = Palette.widths.firstIndex(of: 8)!
        ed.widthPicked(ed.widthControl)
        check(pic().style.lineWidth == 8 && rect(pic()) == pr.insetBy(dx: -8, dy: -8),
              "the width buttons set its thickness; the frame sits outside the picture (\(rect(pic())))")
        if case .image(let r2, _) = pic().shape { check(r2 == pr, "adding a border doesn't move or shrink the picture") }

        let framed = doc.render()!
        let outside = pixel(framed, Int((pr.minX - 4) * 2), Int(pr.midY * 2))
        let edgeIn = pixel(framed, Int((pr.minX + 1) * 2), Int((pr.maxY - 2) * 2))
        check(outside.b > 0.8 && outside.r < 0.3 && outside.g > 0.3, "the frame is in the copied/saved image (\(outside))")
        check(edgeIn.b > 0.9 && edgeIn.g < 0.25, "the frame doesn't cover the picture's own edge (\(edgeIn))")

        c.undo(nil)
        check(pic().style.lineWidth == 3 && pic().style.borderColor != nil, "⌘Z undoes the thickness change")
        c.redo(nil)

        put(bluePicture(width: 100, height: 100), points: CGSize(width: 50, height: 50))
        c.paste(nil)
        check(pic().style.borderColor?.isClose(to: blue) == true && pic().style.lineWidth == 8, "the next paste gets the same border")
        pickBorder("None")
        check(pic().style.borderColor == nil && rect(pic()).width == 50, "Border → None takes the frame off")
        ed.widthControl.selectedSegment = Palette.widths.firstIndex(of: 2)!
        ed.widthPicked(ed.widthControl)
        check(pic().style.borderColor != nil && pic().style.lineWidth == 2, "picking a thickness on a picture with no border turns a border on")

        // Text boxes keep their own border setting.
        check(store.borderColor == savedTextBorder(store), "picture borders don't change the text box border")

        // Snapshot for a visual check.
        doc.annotations.removeAll()
        put(bluePicture(width: 400, height: 200), points: CGSize(width: 200, height: 100))
        c.paste(nil)
        ed.canvasStateChanged()
        pickBorder("Red")
        ed.widthControl.selectedSegment = Palette.widths.firstIndex(of: 5)!
        ed.widthPicked(ed.widthControl)
        if let img = doc.render() { write(img, dir.appendingPathComponent("pasted-picture.png"), pointSize: doc.size) }
        ed.window?.close()
    }

    static func arrowHeadTests(_ dir: URL) {
        // Rendering: a head only where asked. Arrows run left → right along y = 100, 160, 220 (points; ×2 in pixels).
        let doc = EditorDocument(image: testImage(width: 1600, height: 1000), scale: 2)
        var st = Style(color: Palette.red, lineWidth: 3, fontSize: 20)
        func arrow(_ y: CGFloat, _ h: ArrowHeads) -> Annotation {
            st.arrowHeads = h
            return Annotation(shape: .arrow(CGPoint(x: 100, y: y), CGPoint(x: 300, y: y)), style: st)
        }
        doc.annotations = [arrow(100, .end), arrow(160, .start), arrow(220, .both),
                           arrow(280, .both), arrow(340, .end)]
        doc.annotations[3].shape = .arrow(CGPoint(x: 100, y: 280), CGPoint(x: 116, y: 280))   // shorter than two heads
        doc.annotations[4].style.lineWidth = 8
        guard let img = doc.render() else { return check(false, "arrows render") }
        write(img, dir.appendingPathComponent("arrow-heads.png"), pointSize: doc.size)
        // 12pt in from a tip and 5pt off the shaft is inside a head (3pt line → 17pt head), outside the shaft.
        func headAt(_ x: CGFloat, _ y: CGFloat) -> Bool { isRed(pixel(img, Int(x * 2), Int((y + 5) * 2))) }
        check(headAt(288, 100) && !headAt(112, 100), "an end arrow has its head only at the end")
        check(headAt(112, 160) && !headAt(288, 160), "a start arrow has its head only at the start")
        check(headAt(112, 220) && headAt(288, 220), "a double arrow has a head at both ends")
        check(isRed(pixel(img, 400, 440)), "the double arrow's shaft still joins the two heads")
        check(isRed(pixel(img, 203, 560)) && isRed(pixel(img, 229, 560)) && !isRed(pixel(img, 216, 548)),
              "a double arrow shorter than two heads shrinks them to meet in the middle")
        check(Renderer.bounds(doc.annotations[2]).contains(CGRect(x: 100, y: 211.5, width: 200, height: 17)),
              "a double arrow's bounds cover both heads")

        // Editor: the toolbar picker, undo, and remembering it for the next arrow.
        let ed = EditorWindowController(doc: EditorDocument(image: testImage(width: 1600, height: 1000), scale: 2))
        let c = ed.canvas, edoc = ed.doc
        ed.window?.contentView?.layoutSubtreeIfNeeded()
        let control = ed.arrowHeadsControl
        let iconWidths = ArrowHeads.allCases.map { control.image(forSegment: $0.rawValue)?.size.width ?? 0 }
        check(Set(iconWidths).count == 1 && iconWidths[0] >= 22, "→ / ← / ↔ icons are all the same, longer length (\(iconWidths))")
        for h in ArrowHeads.allCases {
            let img = EditorWindowController.arrowImage(h)
            if let tiff = img.tiffRepresentation, let rep = NSBitmapImageRep(data: tiff),
               let png = rep.representation(using: .png, properties: [:]) {
                try? png.write(to: dir.appendingPathComponent("arrow-icon-\(h).png"))
            }
        }
        c.setTool(.rectangle)
        check(!control.isEnabled, "the arrowhead picker is off for tools that aren't arrows")
        c.setTool(.arrow)
        check(control.isEnabled && control.selectedSegment == ArrowHeads.end.rawValue,
              "with the arrow tool the picker is on, and new arrows start with a head at the end")
        drag(c, CGPoint(x: 100, y: 300), CGPoint(x: 300, y: 300))
        guard let drawn = edoc.annotations.last, drawn.tool == .arrow else { return check(false, "arrow drawn") }
        check(drawn.style.arrowHeads == .end, "a drawn arrow has its head where the drag finished")
        c.setTool(.select)
        click(c, CGPoint(x: 200, y: 300))
        check(c.selectedID == drawn.id && control.isEnabled, "selecting an arrow turns the picker on")
        control.selectedSegment = ArrowHeads.both.rawValue
        ed.arrowHeadsPicked(control)
        check(edoc.annotation(id: drawn.id)?.style.arrowHeads == .both, "picking ↔ gives the selected arrow both heads")
        control.selectedSegment = ArrowHeads.start.rawValue
        ed.arrowHeadsPicked(control)
        check(edoc.annotation(id: drawn.id)?.style.arrowHeads == .start, "picking ← moves the head to the start")
        c.undo(nil)
        check(edoc.annotation(id: drawn.id)?.style.arrowHeads == .both && control.selectedSegment == ArrowHeads.both.rawValue,
              "⌘Z puts the previous heads back, and the picker follows")
        c.setTool(.arrow)
        drag(c, CGPoint(x: 100, y: 400), CGPoint(x: 300, y: 400))
        check(edoc.annotations.last?.style.arrowHeads == .start,
              "the next arrow uses the heads picked last (⌘Z undoes the arrow, not the setting, like colours)")

        // Several selected: only arrows take it.
        let rect = Annotation(shape: .rectangle(CGRect(x: 500, y: 100, width: 100, height: 80)), style: st)
        edoc.annotations.append(rect)
        c.selectAll(nil)
        control.selectedSegment = ArrowHeads.start.rawValue
        ed.arrowHeadsPicked(control)
        check(edoc.annotations.filter { $0.tool == .arrow }.allSatisfy { $0.style.arrowHeads == .start }
              && edoc.annotation(id: rect.id)?.style == rect.style,
              "with several selected, the picker changes every arrow and leaves other shapes alone")
        ed.window?.close()
        StyleStore.shared.update(for: .arrow) { $0.arrowHeads = .end }
    }

    /// A narrow strip with a text box hanging over both sides. Clicks go through the window's own hit testing,
    /// because that's where they used to get lost.
    static func outsideTests(_ dir: URL) {
        let ed = EditorWindowController(doc: EditorDocument(image: testImage(width: 300, height: 1000), scale: 2))
        let c = ed.canvas, doc = ed.doc   // 150×500 points
        guard let content = ed.window?.contentView, let frameView = content.superview else { return check(false, "editor has a window") }
        content.layoutSubtreeIfNeeded()
        func target(_ p: CGPoint) -> NSView? { content.hitTest(frameView.convert(c.convert(p, to: nil), from: nil)) }
        func handlePoint(_ id: UUID, _ h: Handle) -> CGPoint {
            Renderer.handles(doc.annotation(id: id)!).first { $0.0 == h }!.1
        }
        let st = Style(color: Palette.red, lineWidth: 3, fontSize: 20)
        let t = Annotation(shape: .text(CGPoint(x: -60, y: 100), "a note wider than the strip", TextBox(wrapWidth: 270, minSize: CGSize(width: 270, height: 60))), style: st)
        doc.annotations = [t]

        c.setTool(.rectangle)
        check(target(CGPoint(x: 200, y: 400)) !== c, "a drawing tool can't start a shape beside the screenshot")
        c.setTool(.select)
        let right = CGPoint(x: 190, y: 130), left = CGPoint(x: -40, y: 130)
        check(target(right) === c && target(left) === c, "clicks on the part of a text box beside the screenshot reach it (both sides)")
        click(c, right)
        check(c.selectedID == t.id, "clicking that part selects the box")

        let b0 = Renderer.bounds(doc.annotation(id: t.id)!)
        let rh = handlePoint(t.id, .box(1, 0))
        check(rh.x > 150 && target(rh) === c, "its right handle, beside the screenshot, can be clicked")
        drag(c, rh, CGPoint(x: rh.x + 40, y: rh.y))
        let b1 = Renderer.bounds(doc.annotation(id: t.id)!)
        check(abs(b1.width - b0.width - 40) < 1.5 && abs(b1.minX - b0.minX) < 0.5, "dragging it makes the box wider (\(b0.width) → \(b1.width))")
        let lh = handlePoint(t.id, .box(-1, 0))
        check(lh.x < 0 && target(lh) === c, "its left handle can be clicked too")
        drag(c, lh, CGPoint(x: lh.x + 30, y: lh.y))
        let b2 = Renderer.bounds(doc.annotation(id: t.id)!)
        check(abs(b2.minX - b1.minX - 30) < 1.5 && abs(b2.maxX - b1.maxX) < 1.5, "dragging it moves the left edge only")
        c.setTool(.text)
        click(c, right)
        check(c.isEditingText && target(right) === c.textView, "while typing, clicks on the text beside the screenshot go to the text")
        let eh = c.editingBounds.map { CGPoint(x: $0.maxX, y: $0.midY) } ?? .zero
        check(target(eh) === c, "while typing, the handles beside the screenshot still resize")
        let w0 = c.editingBounds?.width ?? 0
        drag(c, eh, CGPoint(x: eh.x - 30, y: eh.y))
        check(c.isEditingText && abs((c.editingBounds?.width ?? 0) - w0 + 30) < 1.5, "and the box changes width without closing")
        let empty = CGPoint(x: 200, y: 450)
        check(target(empty) === c, "while typing, a click on the empty grey area counts as a click outside the box")
        click(c, empty)
        check(!c.isEditingText, "and finishes editing")
        c.setTool(.select)
        click(c, CGPoint(x: 100, y: 130))
        click(c, empty)
        check(c.selectedIDs.isEmpty, "with the select tool, clicking the empty grey area clears the selection")

        // Font size buttons.
        let steps = ed.fontStepControl
        // A real click on the left / right half: the mouse-up is queued first, so the control's tracking ends at once.
        func press(_ i: Int) {
            let at = steps.convert(CGPoint(x: steps.bounds.width * (i == 0 ? 0.25 : 0.75), y: steps.bounds.midY), to: nil)
            func event(_ type: NSEvent.EventType) -> NSEvent {
                NSEvent.mouseEvent(with: type, location: at, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                   windowNumber: ed.window?.windowNumber ?? 0, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!
            }
            NSApp.postEvent(event(.leftMouseUp), atStart: true)
            steps.mouseDown(with: event(.leftMouseDown))
        }
        func size() -> CGFloat { doc.annotation(id: t.id)!.style.fontSize }
        c.setTool(.rectangle)
        check(!steps.isEnabled, "the size buttons are off when no text is involved")
        c.setTool(.select)
        click(c, CGPoint(x: 100, y: 130))
        check(c.selectedID == t.id && steps.isEnabled, "selecting text turns the size buttons on")
        press(1)
        check(size() == 24, "the bigger button goes one size up (20 → \(size()))")
        press(0); press(0)
        check(size() == 18, "the smaller button goes one size down each click (24 → 20 → \(size()))")
        for _ in 0..<20 where steps.isEnabled(forSegment: 0) { press(0) }
        check(size() == Palette.fontSizes.first && !steps.isEnabled(forSegment: 0) && steps.isEnabled(forSegment: 1),
              "at the smallest size only the bigger button is on")
        for _ in 0..<20 where steps.isEnabled(forSegment: 1) { press(1) }
        check(size() == Palette.fontSizes.last && !steps.isEnabled(forSegment: 1), "at the largest size the bigger button is off")
        for i in 0..<2 {
            check(steps.image(forSegment: i) != nil, "size button \(i) has an icon")
            if let tiff = steps.image(forSegment: i)?.tiffRepresentation, let rep = NSBitmapImageRep(data: tiff) {
                try? rep.representation(using: .png, properties: [:])?.write(to: dir.appendingPathComponent("size-icon-\(i).png"))
            }
        }
        ed.window?.close()
        StyleStore.shared.update(for: .text) { $0.fontSize = 20 }
    }

    static func outlineTests(_ dir: URL) {
        // Rendering: a filled shape can drop its outline; an unfilled one always keeps it (or it would vanish).
        let doc = EditorDocument(image: testImage(width: 1600, height: 1000), scale: 2)
        var st = Style(color: Palette.red, lineWidth: 5, fontSize: 20)
        st.fillColor = .white
        var noLine = st; noLine.outline = false
        var bare = noLine; bare.fillColor = nil
        doc.annotations = [
            Annotation(shape: .rectangle(CGRect(x: 100, y: 100, width: 200, height: 100)), style: st),
            Annotation(shape: .rectangle(CGRect(x: 100, y: 250, width: 200, height: 100)), style: noLine),
            Annotation(shape: .ellipse(CGRect(x: 400, y: 250, width: 200, height: 100)), style: noLine),
            Annotation(shape: .rectangle(CGRect(x: 100, y: 400, width: 200, height: 80)), style: bare),
        ]
        guard let img = doc.render() else { return check(false, "outlines render") }
        write(img, dir.appendingPathComponent("outlines.png"), pointSize: doc.size)
        func px(_ x: CGFloat, _ y: CGFloat) -> (r: CGFloat, g: CGFloat, b: CGFloat) { pixel(img, Int(x * 2), Int(y * 2)) }
        func white(_ p: (r: CGFloat, g: CGFloat, b: CGFloat)) -> Bool { p.r > 0.97 && p.g > 0.97 && p.b > 0.97 }
        check(isRed(px(100, 150)) && white(px(200, 150)), "a filled rectangle shows its outline by default")
        check(white(px(100.5, 300)) && white(px(200, 300)) && !white(px(97, 300)),
              "with the outline off, a filled rectangle is just its fill: no red edge, nothing outside it")
        check(white(px(400.5, 300)) && !isRed(px(400, 300)), "with the outline off, a filled ellipse has no edge either")
        check(isRed(px(100, 440)), "a shape with no fill keeps its outline even when it's turned off, so it never vanishes")

        // Editor: Border on a selected rectangle.
        let ed = EditorWindowController(doc: EditorDocument(image: testImage(width: 1600, height: 1000), scale: 2))
        let c = ed.canvas, edoc = ed.doc
        ed.window?.contentView?.layoutSubtreeIfNeeded()
        c.setTool(.rectangle)
        check(ed.borderButton.isEnabled, "Border is available for the rectangle tool")
        drag(c, CGPoint(x: 100, y: 100), CGPoint(x: 300, y: 220))
        guard let r = edoc.annotations.last, r.tool == .rectangle else { return check(false, "rectangle drawn") }
        c.setTool(.select)
        click(c, CGPoint(x: 100, y: 160))
        check(c.selectedID == r.id && ed.borderButton.isEnabled && ed.borderButton.color?.isClose(to: r.style.color) == true,
              "a selected rectangle shows its outline colour under Border")
        check(!ed.borderButton.noneAllowed, "without a fill, Border's None is off (the rectangle would disappear)")
        ed.borderPicked(nil)
        check(edoc.annotation(id: r.id)?.style.showsOutline == true, "None on an unfilled rectangle leaves it visible")

        c.applyStyle { $0.fillColor = .white }
        ed.canvasStateChanged()
        check(ed.borderButton.noneAllowed, "with a fill, Border's None is available")
        ed.borderPicked(nil)
        let hidden = edoc.annotation(id: r.id)?.style
        check(hidden?.showsOutline == false && hidden?.filled == true && ed.borderButton.color == nil,
              "Border → None hides a filled rectangle's outline, and Border shows None")
        c.undo(nil)
        check(edoc.annotation(id: r.id)?.style.showsOutline == true, "⌘Z brings the outline back")
        c.redo(nil)
        let blue = Palette.colors[4].color
        ed.borderPicked(blue)
        let shown = edoc.annotation(id: r.id)?.style
        check(shown?.showsOutline == true && shown?.color.isClose(to: blue) == true,
              "picking a Border colour shows the outline again, in that colour")
        ed.borderPicked(nil)
        key(c, "2", code: kVK_ANSI_2)
        check(edoc.annotation(id: r.id)?.style.showsOutline == true, "a colour key (1–7) also brings the outline back")

        // Mixed selection: Border → None hides the rectangle's outline and removes the text box's border.
        ed.borderPicked(nil)
        var boxed = Style(color: Palette.red, lineWidth: 3, fontSize: 20); boxed.borderColor = Palette.red
        let t = Annotation(shape: .text(CGPoint(x: 400, y: 300), "Note", .auto), style: boxed)
        edoc.annotations.append(t)
        ed.borderPicked(Palette.red)   // outline back on the rectangle
        c.selectAll(nil)
        ed.borderPicked(nil)
        check(edoc.annotation(id: r.id)?.style.showsOutline == false && edoc.annotation(id: t.id)?.style.borderColor == nil
              && edoc.annotation(id: t.id)?.style.color.isClose(to: Palette.red) == true,
              "with several selected, None hides shape outlines and text borders (text colour untouched)")

        // Remembered for the next rectangle (when you set the fill from the toolbar, which the tool remembers too).
        click(c, CGPoint(x: 700, y: 450))
        c.setTool(.rectangle)
        StyleStore.shared.update(for: .rectangle) { $0.fillColor = .white }
        ed.borderPicked(nil)
        drag(c, CGPoint(x: 500, y: 100), CGPoint(x: 700, y: 200))
        check(edoc.annotations.last?.style.showsOutline == false, "the next filled rectangle is drawn without an outline")
        ed.window?.close()
        StyleStore.shared.update(for: .rectangle) { $0.fillColor = nil; $0.outline = true }
    }

    static func multiSelectTests(_ dir: URL) {
        let ed = EditorWindowController(doc: EditorDocument(image: testImage(width: 1600, height: 1000), scale: 2))
        let c = ed.canvas, doc = ed.doc
        ed.window?.contentView?.layoutSubtreeIfNeeded()
        let st = Style(color: Palette.red, lineWidth: 3, fontSize: 20)
        let a = Annotation(shape: .rectangle(CGRect(x: 100, y: 100, width: 120, height: 80)), style: st)
        let b = Annotation(shape: .arrow(CGPoint(x: 250, y: 120), CGPoint(x: 350, y: 200)), style: st)
        let t = Annotation(shape: .text(CGPoint(x: 120, y: 230), "Note", .auto), style: st)
        let far = Annotation(shape: .ellipse(CGRect(x: 600, y: 300, width: 100, height: 80)), style: st)
        doc.annotations = [a, b, t, far]
        c.setTool(.select)
        func pos(_ id: UUID) -> CGRect { doc.annotation(id: id).map(Renderer.bounds) ?? .null }

        // Marquee: mid-drag snapshot for a visual check.
        c.mouseDown(with: mouse(.leftMouseDown, CGPoint(x: 60, y: 60), c))
        c.mouseDragged(with: mouse(.leftMouseDragged, CGPoint(x: 420, y: 290), c))
        check(c.marquee != nil && c.selectedIDs == [a.id, b.id, t.id], "dragging on empty space selects everything inside the rectangle (\(c.selectedIDs.count))")
        if let rep = c.bitmapImageRepForCachingDisplay(in: CGRect(x: 0, y: 0, width: 800, height: 500)) {
            c.cacheDisplay(in: CGRect(x: 0, y: 0, width: 800, height: 500), to: rep)
            try? rep.representation(using: .png, properties: [:])?.write(to: dir.appendingPathComponent("multi-select.png"))
        }
        c.mouseUp(with: mouse(.leftMouseUp, CGPoint(x: 420, y: 290), c))
        check(c.marquee == nil && c.selectedIDs.count == 3 && c.selectedID == nil, "releasing keeps the selection and hides the rectangle")

        drag(c, CGPoint(x: 60, y: 60), CGPoint(x: 300, y: 200))
        check(c.selectedIDs == [a.id], "only elements entirely inside are selected (the arrow sticks out)")

        drag(c, CGPoint(x: 60, y: 60), CGPoint(x: 420, y: 290))
        let a0 = pos(a.id), b0 = pos(b.id), t0 = pos(t.id), f0 = pos(far.id)
        drag(c, CGPoint(x: 160, y: 100), CGPoint(x: 200, y: 130))   // grab the rectangle's top edge
        check(pos(a.id) == a0.offsetBy(dx: 40, dy: 30) && pos(b.id) == b0.offsetBy(dx: 40, dy: 30)
              && pos(t.id) == t0.offsetBy(dx: 40, dy: 30) && pos(far.id) == f0,
              "dragging one selected element moves them all")
        c.undo(nil)
        check(pos(a.id) == a0 && pos(b.id) == b0 && pos(t.id) == t0 && c.selectedIDs.count == 3, "one ⌘Z undoes the group move")

        key(c, "", code: kVK_RightArrow, flags: .shift)
        check(pos(a.id) == a0.offsetBy(dx: 10, dy: 0) && pos(t.id) == t0.offsetBy(dx: 10, dy: 0), "arrow keys nudge the whole selection")
        c.undo(nil)

        c.mouseDown(with: mouse(.leftMouseDown, CGPoint(x: 650, y: 300), c, flags: .shift))
        c.mouseUp(with: mouse(.leftMouseUp, CGPoint(x: 650, y: 300), c, flags: .shift))
        check(c.selectedIDs == [a.id, b.id, t.id, far.id], "⇧-click adds an element")
        c.mouseDown(with: mouse(.leftMouseDown, CGPoint(x: 160, y: 100), c, flags: .shift))
        c.mouseUp(with: mouse(.leftMouseUp, CGPoint(x: 160, y: 100), c, flags: .shift))
        check(c.selectedIDs == [b.id, t.id, far.id], "⇧-click on a selected element removes it")
        drag(c, CGPoint(x: 60, y: 60), CGPoint(x: 240, y: 200), flags: .shift)
        check(c.selectedIDs == [a.id, b.id, t.id, far.id], "⇧-drag adds the rectangle's contents to the selection")

        key(c, "2", code: kVK_ANSI_2)
        check(doc.annotations.allSatisfy { $0.style.color.isClose(to: Palette.colors[1].color) }, "number keys recolour every selected element")
        c.undo(nil)
        check(doc.annotations.allSatisfy { $0.style.color.isClose(to: Palette.red) }, "one ⌘Z undoes the group recolour")
        c.applyStyle { $0.fillColor = Palette.yellow }
        check(doc.annotation(id: a.id)?.style.fillColor != nil && doc.annotation(id: b.id)?.style.fillColor == nil,
              "a group change only applies where it fits (fill on the rectangle, not the arrow)")
        c.undo(nil)

        c.bringToFront(nil)   // all four selected: nothing can move
        c.setTool(.arrow)
        c.selectAll(nil)
        check(c.selectedIDs.count == 4 && c.tool == .select, "⌘A selects every element and switches to the select tool")
        click(c, CGPoint(x: 900, y: 450))
        MainMenu.install()
        let selectAllItem = NSApp.mainMenu?.items.compactMap(\.submenu).flatMap(\.items)
            .first { $0.action == #selector(NSText.selectAll(_:)) }
        check(selectAllItem?.keyEquivalent == "a" && selectAllItem?.keyEquivalentModifierMask == .command,
              "Edit ▸ Select All is on ⌘A")
        if let item = selectAllItem {
            check(c.validateMenuItem(item) && ed.validateMenuItem(item), "Select All is enabled while there are elements")
        }
        ed.window?.makeFirstResponder(nil)   // focus off the canvas (e.g. a toolbar control)
        ed.selectAll(nil as Any?)
        check(c.selectedIDs.count == 4 && ed.window?.firstResponder === c,
              "⌘A works even when the canvas didn't have focus, and hands focus back to it")
        click(c, CGPoint(x: 900, y: 450))
        check(c.selectedIDs.isEmpty, "clicking empty space clears the selection")

        // Layers with several selected keep their order among themselves.
        let x1 = Annotation(shape: .rectangle(CGRect(x: 10, y: 400, width: 20, height: 20)), style: st)
        let x2 = Annotation(shape: .rectangle(CGRect(x: 40, y: 400, width: 20, height: 20)), style: st)
        doc.annotations = [a, x1, b, x2, t]
        func order() -> [UUID] { doc.annotations.map(\.id) }
        check(doc.arrange([a.id, b.id], .front) && order() == [x1.id, x2.id, t.id, a.id, b.id], "Bring to Front moves the group to the top, in order")
        check(doc.arrange([a.id, b.id], .back) && order() == [a.id, b.id, x1.id, x2.id, t.id], "Send to Back moves the group to the bottom, in order")
        check(doc.arrange([a.id, b.id], .forward) && order() == [x1.id, a.id, b.id, x2.id, t.id], "Bring Forward moves the group up one layer")
        check(doc.arrange([a.id, b.id], .backward) && order() == [a.id, b.id, x1.id, x2.id, t.id], "Send Backward moves the group down one layer")
        check(!doc.canArrange([a.id, b.id], .back) && doc.canArrange([a.id, b.id], .front), "a group at the bottom can't go lower")

        doc.annotations = [a, b, t, far]
        drag(c, CGPoint(x: 60, y: 60), CGPoint(x: 420, y: 290))
        let menu = c.menu(for: mouse(.rightMouseDown, CGPoint(x: 160, y: 100), c))
        check(menu != nil && c.selectedIDs.count == 3, "right-clicking one of several keeps them all selected")
        key(c, "", code: kVK_Escape)
        check(c.selectedIDs.isEmpty, "Esc clears a multiple selection")
        drag(c, CGPoint(x: 60, y: 60), CGPoint(x: 420, y: 290))
        key(c, "", code: kVK_Delete)
        check(doc.annotations.map(\.id) == [far.id] && c.selectedIDs.isEmpty, "⌫ deletes every selected element")
        c.undo(nil)
        check(doc.annotations.count == 4, "one ⌘Z brings them all back")

        // Opening a text box always shows a caret where you clicked.
        let boxStyle = Style(color: Palette.red, lineWidth: 3, fontSize: 20, fillColor: .white, borderColor: Palette.red, bold: false)
        let hello = Annotation(shape: .text(CGPoint(x: 700, y: 300), "Hello world", .auto), style: boxStyle)
        doc.annotations = [hello]
        c.setTool(.select)
        let hb = Renderer.bounds(hello)
        func caret() -> NSRange? { c.textView?.selectedRange() }
        click(c, CGPoint(x: hb.maxX - 12, y: hb.midY))
        c.mouseDown(with: mouse(.leftMouseDown, CGPoint(x: hb.maxX - 12, y: hb.midY), c, clicks: 2))
        c.mouseUp(with: mouse(.leftMouseUp, CGPoint(x: hb.maxX - 12, y: hb.midY), c, clicks: 2))
        check(c.isEditingText && caret()?.length == 0 && (caret()?.location ?? 0) >= 9,
              "double-clicking a box shows the caret where you clicked, nothing highlighted (\(String(describing: caret())))")
        c.commitTextEditing()
        click(c, CGPoint(x: hb.minX + 14, y: hb.midY))
        c.mouseDown(with: mouse(.leftMouseDown, CGPoint(x: hb.minX + 14, y: hb.midY), c, clicks: 2))
        check(caret() == NSRange(location: 0, length: 0) || caret() == NSRange(location: 1, length: 0),
              "double-clicking near the start puts the caret at the start (\(String(describing: caret())))")
        // The second click lands in the strip kept clear for the handles: it must not close the box.
        let strip = CGPoint(x: hb.midX + 20, y: hb.minY + 2)
        c.mouseDown(with: mouse(.leftMouseDown, strip, c, clicks: 2))
        c.mouseUp(with: mouse(.leftMouseUp, strip, c, clicks: 2))
        check(c.isEditingText && caret()?.length == 0, "a click near the box's edge keeps editing and moves the caret")
        if let tv = c.textView as? BoxTextView {
            check(BoxTextView.isOpeningDoubleClick(mouse(.leftMouseDown, strip, c, clicks: 2), openedAt: tv.openedAt)
                  && !BoxTextView.isOpeningDoubleClick(mouse(.leftMouseDown, strip, c, clicks: 2), openedAt: tv.openedAt - 5)
                  && !BoxTextView.isOpeningDoubleClick(mouse(.leftMouseDown, strip, c, clicks: 1), openedAt: tv.openedAt),
                  "only the double-click that opened the box skips word selection; later double-clicks select words")
        }
        click(c, CGPoint(x: 100, y: 450))
        check(!c.isEditingText, "clicking outside the box still finishes editing")
        c.setTool(.text)
        click(c, CGPoint(x: hb.midX, y: hb.midY))
        check(c.isEditingText && caret()?.length == 0, "the text tool opens a box with a caret too (no select-all)")
        c.commitTextEditing()
        doc.annotations = [a, b, t, far]

        // The caret as actually drawn (pixels) sits on the text line in a centred box, before and after wrapping.
        let blue = Palette.colors[4].color
        let midStyle = Style(color: blue, lineWidth: 3, fontSize: 20, fillColor: .white, borderColor: Palette.red,
                             bold: false, hAlign: .center, vAlign: .middle)
        let tall = Annotation(shape: .text(CGPoint(x: 450, y: 250), "again, what", TextBox(wrapWidth: 220, minSize: CGSize(width: 220, height: 130))),
                              style: midStyle)
        doc.annotations = [tall]
        c.setTool(.select)
        let tb = Renderer.bounds(tall)
        click(c, CGPoint(x: tb.midX, y: tb.midY))
        c.mouseDown(with: mouse(.leftMouseDown, CGPoint(x: tb.midX, y: tb.midY), c, clicks: 2))
        c.mouseUp(with: mouse(.leftMouseUp, CGPoint(x: tb.midX, y: tb.midY), c, clicks: 2))
        if let tv = c.textView as? BoxTextView {
            tv.showsCaretForTesting = true
            check(tv.insertionPointColor.alphaComponent == 0, "macOS's own caret is hidden (Blueshot draws the caret)")
            func drawnCaretMatchesLine(_ label: String) {
                tv.setSelectedRange(NSRange(location: (tv.string as NSString).length, length: 0))
                guard let cr = tv.caretRect(), let lm = tv.layoutManager else { check(false, "\(label): caret"); return }
                let caret = tv.convert(cr, to: c)
                let lastGlyph = max(lm.numberOfGlyphs - 1, 0)
                let line = tv.convert(lm.lineFragmentRect(forGlyphAt: lastGlyph, effectiveRange: nil)
                    .offsetBy(dx: tv.textContainerOrigin.x, dy: tv.textContainerOrigin.y), to: c)
                let region = tb.insetBy(dx: -2, dy: -2)
                c.layoutSubtreeIfNeeded()
                guard let rep = c.bitmapImageRepForCachingDisplay(in: region) else { return }
                c.cacheDisplay(in: region, to: rep)
                let k = CGFloat(rep.pixelsWide) / region.width
                let px = Int(((caret.minX + tv.caretWidth * 0.3) - region.minX) * k)
                var rows: [CGFloat] = []
                for py in 0..<rep.pixelsHigh {
                    if let col = rep.colorAt(x: px, y: py)?.usingColorSpace(.sRGB),
                       col.blueComponent > 0.6, col.redComponent < 0.45, col.greenComponent < 0.7 {
                        rows.append(region.minY + CGFloat(py) / k)
                    }
                }
                guard let top = rows.min(), let bottom = rows.max() else { check(false, "\(label): no caret pixels drawn"); return }
                check(top >= line.minY - 1 && bottom <= line.maxY + 1 && bottom - top >= line.height * 0.7,
                      "\(label): the drawn caret sits on the text line (caret \(top)–\(bottom), line \(line.minY)–\(line.maxY))")
            }
            drawnCaretMatchesLine("one line, centred box")
            tv.setSelectedRange(NSRange(location: (tv.string as NSString).length, length: 0))
            let firstLineTop = tv.caretRect().map { tv.convert($0, to: c).minY } ?? 0
            tv.insertText(" is needed? some more words here", replacementRange: tv.selectedRange())
            let lines = tv.layoutManager.map { lm -> Int in
                var n = 0, i = 0
                while i < lm.numberOfGlyphs { var r = NSRange(); _ = lm.lineFragmentRect(forGlyphAt: i, effectiveRange: &r); n += 1; i = NSMaxRange(r) }
                return n
            } ?? 0
            let lastLineTop = tv.caretRect().map { tv.convert($0, to: c).minY } ?? 0
            check(lines >= 2 && lastLineTop > firstLineTop, "the test text really wraps (\(lines) lines)")
            drawnCaretMatchesLine("after wrapping to a second line")
            tv.showsCaretForTesting = false
        } else { check(false, "editing the centred box") }
        c.commitTextEditing()
        doc.annotations = [a, b, t, far]

        // Text boxes never get macOS's predictive "ghost" text (it shifted the layout and caret).
        c.setTool(.text)
        drag(c, CGPoint(x: 900, y: 100), CGPoint(x: 1100, y: 180))
        let tv = c.textView
        check(tv?.inlinePredictionType == .no && tv?.isAutomaticTextCompletionEnabled == false
              && tv?.isAutomaticSpellingCorrectionEnabled == false, "text boxes have predictive text and autocorrect off")
        c.commitTextEditing()
    }

    // MARK: Layers

    static func layerTests() {
        let ed = EditorWindowController(doc: EditorDocument(image: testImage(width: 1600, height: 1000), scale: 2))
        let c = ed.canvas, doc = ed.doc
        ed.window?.contentView?.layoutSubtreeIfNeeded()
        let st = Style(color: Palette.red, lineWidth: 3, fontSize: 20)
        let a = Annotation(shape: .rectangle(CGRect(x: 100, y: 100, width: 200, height: 150)), style: st)
        let s1 = Annotation(shape: .step(CGPoint(x: 150, y: 150)), style: st)
        let b = Annotation(shape: .text(CGPoint(x: 120, y: 120), "Label", .auto), style: st)
        let s2 = Annotation(shape: .step(CGPoint(x: 250, y: 150)), style: st)
        doc.annotations = [a, s1, b, s2]
        func order() -> [UUID] { doc.annotations.map(\.id) }

        check(doc.arrange(a.id, .front) && order().last == a.id, "Bring to Front puts it on top")
        check(doc.arrange(a.id, .backward) && order()[2] == a.id, "Send Backward moves down one layer")
        check(doc.arrange(a.id, .back) && order().first == a.id, "Send to Back puts it at the bottom")
        check(doc.arrange(a.id, .forward) && order()[1] == a.id, "Bring Forward moves up one layer")
        check(!doc.canArrange(order().last, .front) && !doc.canArrange(order().first, .back),
              "top can't go higher, bottom can't go lower")
        let before = order()
        doc.arrange(s1.id, .front)
        let n = doc.stepNumbers()
        check(n[s1.id] == 1 && n[s2.id] == 2, "re-layering a step keeps its number")
        doc.undo()
        check(order() == before, "undo restores the previous layer order")

        // Right-click selects the element and offers only the moves that make sense.
        c.setTool(.rectangle)
        let ev = NSEvent.mouseEvent(with: .rightMouseDown, location: c.convert(CGPoint(x: 150, y: 150), to: nil),
                                    modifierFlags: [], timestamp: 0, windowNumber: ed.window?.windowNumber ?? 0,
                                    context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!
        let menu = c.menu(for: ev)
        let topID = doc.annotations.last { Renderer.hitTest($0, CGPoint(x: 150, y: 150), tolerance: 4) }?.id
        check(menu != nil && c.selectedID == topID, "right-click selects the top element under the pointer")
        if let menu {
            menu.update()
            let enabled = Dictionary(uniqueKeysWithValues: menu.items.filter { !$0.isSeparatorItem }.map { ($0.title, $0.isEnabled) })
            let isTop = doc.annotations.last?.id == c.selectedID
            let isBottom = doc.annotations.first?.id == c.selectedID
            check(enabled["Bring to Front"] == !isTop && enabled["Bring Forward"] == !isTop
                  && enabled["Send to Back"] == !isBottom && enabled["Send Backward"] == !isBottom && enabled["Delete"] == true,
                  "context menu enables only valid moves (top \(isTop), bottom \(isBottom): \(enabled))")
            if let front = menu.items.first(where: { $0.title == "Bring to Front" }), let action = front.action, !isTop {
                NSApp.sendAction(action, to: front.target, from: front)
                check(doc.annotations.last?.id == topID, "choosing Bring to Front from the menu works")
            }
        }
        let empty = NSEvent.mouseEvent(with: .rightMouseDown, location: c.convert(CGPoint(x: 700, y: 450), to: nil),
                                       modifierFlags: [], timestamp: 0, windowNumber: ed.window?.windowNumber ?? 0,
                                       context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!
        check(c.menu(for: empty) == nil, "right-click on empty canvas shows no menu")
    }

    // MARK: Capture pointer speed (never starts the virtual pointer: that would freeze the real cursor)

    static func speedTests() {
        check(VirtualPointer.normalized(1.02) == 1 && VirtualPointer.normalized(0.97) == 1, "values near 1× snap to exactly 1× (native pointer)")
        check(VirtualPointer.normalized(1.234) == 1.25 && VirtualPointer.normalized(0.7) == 0.7, "slider rounds to 0.05 steps")
        check(VirtualPointer.normalized(3) == 2 && VirtualPointer.normalized(0.1) == 0.5, "slider value is clamped to 0.5×–2×")

        let screens = [CGRect(x: 0, y: 0, width: 3008, height: 1692), CGRect(x: 3008, y: 0, width: 1920, height: 1080)]
        let p = VirtualPointer.step(from: CGPoint(x: 1000, y: 800), dx: 10, dy: 4, gain: 1.2, screens: screens)
        check(abs(p.x - 1012) < 0.001 && abs(p.y - 795.2) < 0.001, "1.2× moves 12pt for a 10pt swipe; down is −y (\(p))")
        let slow = VirtualPointer.step(from: CGPoint(x: 1000, y: 800), dx: 10, dy: 0, gain: 0.5, screens: screens)
        check(slow.x == 1005, "0.5× halves the movement")
        let edge = VirtualPointer.step(from: CGPoint(x: 5, y: 800), dx: -40, dy: 0, gain: 2, screens: screens)
        check(edge.x == 0, "virtual pointer stops at the screen edge")
        let gap = VirtualPointer.step(from: CGPoint(x: 3100, y: 1070), dx: 0, dy: -40, gain: 2, screens: screens)
        check(gap.y == 1079, "virtual pointer can't enter the gap above a shorter display")

        let vp = VirtualPointer(gain: 1.2, start: CGPoint(x: 100, y: 100), screens: screens, primaryHeight: 1692)
        let e1 = NSEvent.mouseEvent(with: .mouseMoved, location: .zero, modifierFlags: [], timestamp: 42,
                                    windowNumber: 0, context: nil, eventNumber: 0, clickCount: 0, pressure: 0)!
        let e2 = NSEvent.mouseEvent(with: .mouseMoved, location: .zero, modifierFlags: [], timestamp: 43,
                                    windowNumber: 0, context: nil, eventNumber: 0, clickCount: 0, pressure: 0)!
        vp.realLocation = { CGPoint(x: 100, y: 100) }    // frozen, as it should be
        _ = vp.advance(e1)
        check(vp.isDuplicate(e1) && !vp.isDuplicate(e2), "each physical move is applied once")

        // If macOS lets the real cursor move anyway, the crosshair follows it exactly instead of drifting away.
        func moved(_ t: TimeInterval, dx: CGFloat) -> NSEvent {
            let cg = CGEvent(mouseEventSource: nil, mouseType: .mouseMoved, mouseCursorPosition: .zero, mouseButton: .left)!
            cg.setIntegerValueField(.mouseEventDeltaX, value: Int64(dx))
            cg.timestamp = UInt64(t * 1e9)
            return NSEvent(cgEvent: cg)!
        }
        let vp2 = VirtualPointer(gain: 1.1, start: CGPoint(x: 100, y: 100), screens: screens, primaryHeight: 1692)
        var real = CGPoint(x: 100, y: 100)
        vp2.realLocation = { real }
        let p1 = vp2.advance(moved(1, dx: 100))
        check(abs(p1.x - 210) < 0.01 && !vp2.followsRealCursor, "while the real cursor stays frozen, 1.1× applies (\(p1.x))")
        real = CGPoint(x: 300, y: 100)                   // freeze didn't hold: the real "+" moved
        let p2 = vp2.advance(moved(2, dx: 100))
        check(vp2.followsRealCursor && p2 == real, "when the real cursor moves anyway, the crosshair jumps onto it")
        real = CGPoint(x: 900, y: 400)
        check(vp2.advance(moved(3, dx: 5)) == real, "and keeps following it exactly for the rest of the capture")
        let ov = OverlayView(frame: CGRect(x: 0, y: 0, width: 200, height: 100), image: testImage(width: 400, height: 200), backingScale: 2)
        ov.hidesSystemCursor = true
        check(NSCursor.blank.image.size == NSSize(width: 1, height: 1), "custom speed hides the system pointer (blank cursor)")

        // Settings slider saves the snapped value and shows it.
        let saved = VirtualPointer.savedSpeed
        let settings = SettingsWindowController.shared
        if let content = settings.window?.contentView {
            content.layoutSubtreeIfNeeded()
            func framesInside(_ v: NSView) -> Bool {
                v.subviews.filter { !$0.isHidden }.allSatisfy { sub in
                    let f = sub.convert(sub.bounds, to: content)
                    return (sub is NSStackView || (f.minX >= 17.5 && f.maxX <= content.bounds.width - 17.5)) && framesInside(sub)
                }
            }
            func offenders(_ v: NSView) -> [String] {
                v.subviews.filter { !$0.isHidden }.flatMap { sub -> [String] in
                    let f = sub.convert(sub.bounds, to: content)
                    let bad = !(sub is NSStackView) && (f.minX < 17.5 || f.maxX > content.bounds.width - 17.5)
                    return (bad ? ["\(type(of: sub)) \(f)"] : []) + offenders(sub)
                }
            }
            check(framesInside(content), "settings controls keep a 20pt margin from the window edges (labels have a 2pt built-in inset) (width \(content.bounds.width)) \(offenders(content))")
        }
        settings.slider.doubleValue = 1.37
        settings.sliderMoved(settings.slider)
        check(VirtualPointer.savedSpeed == 1.35 && settings.valueLabel.stringValue == "1.35×",
              "moving the slider saves the speed (\(settings.valueLabel.stringValue))")
        settings.resetSpeed(nil)
        check(VirtualPointer.savedSpeed == 1 && settings.slider.doubleValue == 1, "Reset to 1× restores the native pointer")
        VirtualPointer.savedSpeed = saved
    }

    // MARK: Text formatting

    /// Bounding box (in points) of red-ish pixels inside `area` (points) of a rendered @2x image.
    static func redBox(_ img: CGImage, in area: CGRect, scale: CGFloat) -> CGRect? {
        var minX = CGFloat.infinity, minY = CGFloat.infinity, maxX = -CGFloat.infinity, maxY = -CGFloat.infinity
        let step = 2
        for py in stride(from: Int(area.minY * scale), to: Int(area.maxY * scale), by: step) {
            for px in stride(from: Int(area.minX * scale), to: Int(area.maxX * scale), by: step) where isRed(pixel(img, px, py)) {
                minX = min(minX, CGFloat(px)); maxX = max(maxX, CGFloat(px))
                minY = min(minY, CGFloat(py)); maxY = max(maxY, CGFloat(py))
            }
        }
        guard minX.isFinite else { return nil }
        return CGRect(x: minX / scale, y: minY / scale, width: (maxX - minX) / scale, height: (maxY - minY) / scale)
    }

    static func textFormatTests() {
        var st = Style(color: Palette.red, lineWidth: 3, fontSize: 24)
        st.bold = true; st.italic = true; st.underline = true
        let f = Renderer.font(st)
        check(f.fontDescriptor.symbolicTraits.contains(.italic) && f.fontDescriptor.symbolicTraits.contains(.bold),
              "bold + italic produce a bold italic font")
        check(Renderer.textAttributes(st)[.underlineStyle] != nil, "underline is applied")
        st.bold = false; st.italic = false; st.underline = false
        check(!Renderer.font(st).fontDescriptor.symbolicTraits.contains(.bold) && Renderer.textAttributes(st)[.underlineStyle] == nil,
              "turning formatting off removes it")

        // An empty last line (after ⇧↩) is exactly one line: the box doesn't grow an extra line, then
        // shrink when you type on it.
        for (w, name) in [(nil, "unwrapped"), (CGFloat(60), "wrapped")] as [(CGFloat?, String)] {
            let one = Renderer.measuredText("aaaa aaaa aaaa", st, width: w).height
            let blank = Renderer.measuredText("aaaa aaaa aaaa\n", st, width: w).height
            let typed = Renderer.measuredText("aaaa aaaa aaaa\nM", st, width: w).height
            let twoBlank = Renderer.measuredText("aaaa aaaa aaaa\n\n", st, width: w).height
            let twoTyped = Renderer.measuredText("aaaa aaaa aaaa\n\nM", st, width: w).height
            check(blank > one && blank == typed && twoBlank == twoTyped && twoBlank > blank,
                  "\(name): an empty last line is as tall as a typed one (\(one) / \(blank) / \(typed) / \(twoBlank) / \(twoTyped))")
            check(Renderer.measuredText("aaaa aaaa aaaa\n", st, width: w).width == Renderer.measuredText("aaaa aaaa aaaa", st, width: w).width,
                  "\(name): the empty last line adds no width")
        }

        // Vertical alignment inside a box made taller than its text.
        let boxSize = CGSize(width: 300, height: 160)
        let box = TextBox(wrapWidth: nil, minSize: boxSize)
        let textH = Renderer.measuredText("Hi", st, width: 300).height
        st.vAlign = .top;    let top = Renderer.verticalOffset("Hi", st, box: box)
        st.vAlign = .middle; let mid = Renderer.verticalOffset("Hi", st, box: box)
        st.vAlign = .bottom; let bot = Renderer.verticalOffset("Hi", st, box: box)
        check(top == 0 && abs(mid - (160 - textH) / 2) < 0.5 && abs(bot - (160 - textH)) < 0.5,
              "top / middle / bottom place the text at 0 / half / all of the spare height")

        // Pixel checks on a real render: centre + bottom alignment.
        let doc = EditorDocument(image: testImage(width: 1600, height: 1000), scale: 2)
        st.hAlign = .center; st.vAlign = .bottom
        let origin = CGPoint(x: 200, y: 250)
        doc.annotations = [Annotation(shape: .text(origin, "WWW", box), style: st)]
        if let img = doc.render(), let r = redBox(img, in: CGRect(origin: origin, size: boxSize), scale: 2) {
            check(abs(r.midX - (origin.x + 150)) < 4, "centre-aligned text renders centred in its box (mid x \(r.midX))")
            check(r.maxY > origin.y + 160 - 12 && r.minY > origin.y + 100, "bottom-aligned text renders at the bottom (\(r))")
        } else { check(false, "aligned text renders") }
        st.hAlign = .right; st.vAlign = .top
        doc.annotations = [Annotation(shape: .text(origin, "WWW", box), style: st)]
        if let img = doc.render(), let r = redBox(img, in: CGRect(origin: origin, size: boxSize), scale: 2) {
            check(r.maxX > origin.x + 300 - 6 && r.minY < origin.y + 12, "right + top alignment renders top-right (\(r))")
        }

        // Editor: live formatting while typing, keep width for centred auto boxes, text row visibility, ⌘B.
        let ed = EditorWindowController(doc: EditorDocument(image: testImage(width: 1600, height: 1000), scale: 2))
        let c = ed.canvas, edoc = ed.doc
        ed.window?.contentView?.layoutSubtreeIfNeeded()
        c.setTool(.rectangle)
        ed.window?.contentView?.layoutSubtreeIfNeeded()
        let canvasTop = c.enclosingScrollView?.frame.maxY ?? 0
        let rowHidden = ed.textBar?.isHidden ?? true
        c.setTool(.text)
        ed.window?.contentView?.layoutSubtreeIfNeeded()
        check(!rowHidden && ed.textBar?.isHidden == false && c.enclosingScrollView?.frame.maxY == canvasTop,
              "switching to text doesn't move the canvas (text row is always there)")
        click(c, CGPoint(x: 300, y: 300))
        c.textView?.insertText("Centred", replacementRange: NSRange(location: NSNotFound, length: 0))
        c.applyStyle { $0.hAlign = .center; $0.vAlign = .top; $0.bold = true }
        check(c.textView?.alignment == .center, "alignment applies live while typing")
        let shown = c.editingBounds?.width ?? 0
        c.commitTextEditing()
        if let a = edoc.annotations.last, case .text(_, "Centred", let size) = a.shape {
            check(size.minSize.width > 0 && abs(Renderer.bounds(a).width - shown) < 1, "centred auto-sized box keeps its on-screen width")
        } else { check(false, "centred text committed") }
        // Bottom alignment while typing in a tall box.
        drag(c, CGPoint(x: 100, y: 50), CGPoint(x: 300, y: 200))
        c.textView?.insertText("Low", replacementRange: NSRange(location: NSNotFound, length: 0))
        c.applyStyle { $0.vAlign = .bottom }
        check(((c.textView as? BoxTextView)?.verticalOffset ?? 0) > 50, "bottom alignment pushes the text down while typing")
        func caretMatchesText(_ label: String) {
            guard let tv = c.textView, let lm = tv.layoutManager, let tc = tv.textContainer, let box = c.editingBounds,
                  let win = tv.window, let st = c.editingStyle else { check(false, "\(label): editing"); return }
            lm.ensureLayout(for: tc)
            let line = lm.lineFragmentRect(forGlyphAt: 0, effectiveRange: nil)
            let lineTop = tv.frame.minY + tv.textContainerOrigin.y + line.minY            // where the text view draws it
            let expected = box.minY + Renderer.boxPadding(st).height + ((tv as? BoxTextView)?.verticalOffset ?? 0)  // where export draws it
            let screen = tv.firstRect(forCharacterRange: NSRange(location: 0, length: 0), actualRange: nil)
            let caret = c.convert(win.convertFromScreen(screen), from: nil)               // where macOS puts the caret
            check(abs(lineTop - expected) < 0.5 && abs(caret.minY - lineTop) < 0.5 && abs(caret.height - line.height) < 0.5,
                  "\(label): caret, typed text and exported text line up (line \(lineTop), export \(expected), caret \(caret.minY))")
        }
        caretMatchesText("bottom-aligned box")
        c.applyStyle { $0.vAlign = .middle }
        caretMatchesText("middle-aligned box")
        c.textView?.insertText(" and a few more words to wrap onto another line", replacementRange: NSRange(location: NSNotFound, length: 0))
        caretMatchesText("middle-aligned box after wrapping")
        let base = class_getInstanceMethod(NSTextView.self, #selector(getter: NSTextView.textContainerOrigin))
        let mine = class_getInstanceMethod(BoxTextView.self, #selector(getter: NSTextView.textContainerOrigin))
        check(base == mine, "the text editor uses the standard text origin (an override moved text but not macOS's caret)")
        c.commitTextEditing()
        let boldBefore = edoc.annotation(id: c.selectedID)?.style.bold
        ed.toggleTextBold(nil)
        check(edoc.annotation(id: c.selectedID)?.style.bold == !(boldBefore ?? true), "⌘B toggles bold on the selected text box")
        let fs0 = edoc.annotation(id: c.selectedID)?.style
        ed.toggleTextItalic(nil); ed.toggleTextUnderline(nil)
        let fs = edoc.annotation(id: c.selectedID)?.style
        check(fs?.italic == !(fs0?.italic ?? false) && fs?.underline == !(fs0?.underline ?? false), "⌘I / ⌘U toggle italic and underline")
    }

    // MARK: Clipboard history (private pasteboards and a temp folder: never the real clipboard or history)

    static func keyEvent(_ code: Int, _ flags: NSEvent.ModifierFlags = [], chars: String = "") -> NSEvent {
        NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags, timestamp: 0, windowNumber: 0,
                         context: nil, characters: chars, charactersIgnoringModifiers: chars, isARepeat: false,
                         keyCode: UInt16(code))!
    }

    static func historyTests(_ dir: URL) {
        let tmp = FileManager.default.temporaryDirectory
        let folder = tmp.appendingPathComponent("blueshot-history-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let pb = NSPasteboard(name: .init("local.blueshot.selftest.history"))
        pb.clearContents()
        let h = ClipboardHistory(directory: folder, pasteboard: pb)
        h.frontApp = { nil }
        var clock = Date(timeIntervalSince1970: 1_800_000_000)
        h.now = { clock }
        check(h.poll() == nil && h.items.isEmpty, "nothing is recorded until the clipboard changes")

        func copyText(_ text: String, extra: [(String, Data)] = []) {
            pb.clearContents()
            let it = NSPasteboardItem()
            it.setString(text, forType: .string)
            for (t, d) in extra { it.setData(d, forType: .init(t)) }
            pb.writeObjects([it])
        }

        copyText("hello world")
        let a = h.poll()
        check(a?.kind == .text && a?.text == "hello world" && h.items.count == 1, "copied text is recorded")
        check(h.poll() == nil && h.items.count == 1, "the same copy isn't recorded twice")

        let rtf = NSAttributedString(string: "Bold", attributes: [.font: NSFont.boldSystemFont(ofSize: 12)])
            .rtf(from: NSRange(location: 0, length: 4), documentAttributes: [:])!
        clock += 1
        copyText("Bold", extra: [(NSPasteboard.PasteboardType.rtf.rawValue, rtf)])
        let rich = h.poll()
        check(rich?.types.contains(NSPasteboard.PasteboardType.rtf.rawValue) == true, "rich text keeps its formatting data")

        copyText("hunter2", extra: [("org.nspasteboard.ConcealedType", Data())])
        check(h.poll() == nil && !h.items.contains { $0.text == "hunter2" }, "password-manager (concealed) copies are never saved")
        copyText("   \n  ")
        check(h.poll() == nil, "blank text isn't recorded")

        let real = ImageExport.pasteboard
        ImageExport.pasteboard = pb
        ImageExport.copyToClipboard(testImage(width: 200, height: 100), pointSize: CGSize(width: 100, height: 50))
        ImageExport.pasteboard = real
        clock += 1
        let img = h.poll()
        check(img?.kind == .image && img?.imageSize == CGSize(width: 200, height: 100) && img?.appName == "Blueshot",
              "Blueshot captures are recorded as images, credited to Blueshot (\(String(describing: img?.imageSize)))")
        check(img.flatMap { h.thumbnail(for: $0) } != nil && img?.title == "Image 200×100", "image items get a thumbnail and a size title")
        check(img?.types.contains("local.blueshot.source") == false, "Blueshot's marker isn't stored")

        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let fileURL = folder.appendingPathComponent("notes.txt")
        try? "x".write(to: fileURL, atomically: true, encoding: .utf8)
        pb.clearContents()
        pb.writeObjects([fileURL as NSURL])
        clock += 1
        let files = h.poll()
        check(files?.kind == .files && files?.title == "notes.txt", "copied files are recorded by name (\(files?.title ?? "nil"))")

        clock += 60
        copyText("hello world")
        _ = h.poll()
        check(h.items.first?.id == a?.id && h.items.filter { $0.text == "hello world" }.count == 1 && h.items.first?.date == clock,
              "copying something again moves it to the top instead of duplicating it")

        let other = NSPasteboard(name: .init("local.blueshot.selftest.restore"))
        if let rich {
            h.restore(rich, to: other)
            check(other.data(forType: .rtf) == rtf && other.string(forType: .string) == "Bold", "putting rich text back keeps its formatting")
            h.restore(rich, plainText: true, to: other)
            check(other.data(forType: .rtf) == nil && other.string(forType: .string) == "Bold", "paste as plain text drops the formatting")
        }
        if let img {
            h.restore(img, to: other)
            check(other.data(forType: .png) != nil && other.data(forType: .tiff) != nil, "images go back on the clipboard as PNG + TIFF")
        }
        if let files {
            h.restore(files, to: other)
            let urls = other.readObjects(forClasses: [NSURL.self], options: nil) as? [URL]
            check(urls?.first?.lastPathComponent == "notes.txt", "files go back on the clipboard as files")
        }
        let before = h.items.count
        if let rich { h.restore(rich) }
        check(h.poll() == nil && h.items.count == before && h.items.first?.id == rich?.id,
              "re-copying from history moves the item to the top without recording it twice")

        check(h.visibleItems(query: "HELLO").map(\.id) == [a!.id], "search ignores case")
        check(h.visibleItems(query: "", kind: .image).map(\.id) == [img!.id], "type filter shows only that type")
        check(h.visibleItems(query: "blueshot").contains { $0.id == img!.id }, "search matches the source app")

        h.togglePin(a!.id)
        h.limit = 3
        for i in 0..<5 { clock += 1; copyText("filler \(i)"); _ = h.poll() }
        check(h.items.count == 3 && h.items.contains { $0.id == a!.id }, "oldest items are trimmed past the limit; pinned ones stay")
        check(h.visibleItems(query: "").first?.id == a!.id, "pinned items list first")
        let folders = ((try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []).filter { UUID(uuidString: $0) != nil }
        check(Set(folders) == Set(h.items.map(\.id.uuidString)), "trimmed items' data is deleted from disk")

        let reloaded = ClipboardHistory(directory: folder, pasteboard: pb)
        check(reloaded.items == h.items && reloaded.items.first(where: { $0.id == a!.id })?.pinned == true,
              "history (and pins) survive a relaunch")
        h.delete(h.items.first { !$0.pinned }!.id)
        check(h.items.count == 2, "⌘⌫ deletes one item")
        h.clear()
        check(h.items.map(\.id) == [a!.id], "Clear History keeps pinned items")

        ClipboardHistory.isEnabled = false
        copyText("while off")
        check(h.poll() == nil, "nothing is recorded while history is off")
        UserDefaults.standard.removeObject(forKey: ClipboardHistory.enabledKey)
        check(ClipboardHistory.isEnabled, "history is on by default")

        h.maxItemBytes = 10
        copyText("this text is longer than ten bytes")
        check(h.poll() == nil, "copies over the size cap are skipped")

        // Panel: real controller, synthesized keys, paste handler stubbed (never presses ⌘V for real).
        let folder2 = tmp.appendingPathComponent("blueshot-history-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: folder2) }
        let pb2 = NSPasteboard(name: .init("local.blueshot.selftest.history2"))
        pb2.clearContents()
        let h2 = ClipboardHistory(directory: folder2, pasteboard: pb2)
        h2.frontApp = { nil }
        for t in ["alpha", "beta\nsecond line", "gamma one", "delta"] {
            pb2.clearContents(); pb2.setString(t, forType: .string); _ = h2.poll()
        }
        let p = HistoryPanelController(history: h2)
        var pasted: [Bool] = []
        p.pasteHandler = { pasted.append($0) }
        p.show()
        check(p.isVisible && p.rows.map { $0.text ?? "" } == ["delta", "gamma one", "beta\nsecond line", "alpha"] && p.selectedIndex == 0,
              "panel lists newest first with the top row selected")
        check(p.rows[2].title == "beta", "multi-line text shows its first line as the title")
        check(p.panel.isKeyWindow && p.panel.styleMask.contains(.nonactivatingPanel), "the panel takes keyboard focus as a non-activating panel")
        check(p.panel.firstResponder === p.panel.fieldEditor(false, for: p.searchField) || p.panel.firstResponder === p.searchField,
              "typing goes straight into the search box")
        _ = p.handleKey(keyEvent(kVK_DownArrow)); _ = p.handleKey(keyEvent(kVK_DownArrow))
        check(p.selectedIndex == 2, "↓ moves the selection")
        _ = p.handleKey(keyEvent(kVK_UpArrow))
        check(p.selectedIndex == 1, "↑ moves the selection back")
        _ = p.handleKey(keyEvent(kVK_DownArrow, .command))
        check(p.selectedIndex == 3, "⌘↓ jumps to the bottom")
        check(p.handleKey(keyEvent(kVK_ANSI_A, chars: "a")) == false, "plain letters go to the search box")
        p.searchField.stringValue = "GAM"
        p.controlTextDidChange(Notification(name: NSControl.textDidChangeNotification))
        check(p.rows.map { $0.text ?? "" } == ["gamma one"] && p.selectedIndex == 0, "typing filters the list")
        _ = p.handleKey(keyEvent(kVK_Return))
        check(pasted == [false] && pb2.string(forType: .string) == "gamma one" && !p.isVisible,
              "↩ puts the item on the clipboard, closes, and pastes")
        check(h2.items.first?.text == "gamma one", "the pasted item moves to the top")

        p.show()
        check(p.query.isEmpty && p.rows.count == 4, "reopening starts with an empty search")
        _ = p.handleKey(keyEvent(kVK_ANSI_3, .command, chars: "3"))
        check(pasted == [false, false] && pb2.string(forType: .string) == "beta\nsecond line", "⌘3 pastes the third row")

        p.show()
        _ = p.handleKey(keyEvent(kVK_DownArrow))
        _ = p.handleKey(keyEvent(kVK_Return, .command))
        check(pasted.last == true && !p.isVisible, "⌘↩ copies without pasting")

        p.show()
        let target = p.rows[3].id
        p.select(3)
        _ = p.handleKey(keyEvent(kVK_ANSI_P, .command, chars: "p"))
        check(h2.items.first { $0.id == target }?.pinned == true && p.rows.first?.id == target && p.selectedItem?.id == target,
              "⌘P pins the item; it moves to the top and stays selected")
        _ = p.handleKey(keyEvent(kVK_Delete, .command))
        check(!h2.items.contains { $0.id == target } && p.rows.count == 3, "⌘⌫ deletes the selected item")

        p.searchField.stringValue = "zzz"
        p.controlTextDidChange(Notification(name: NSControl.textDidChangeNotification))
        check(p.rows.isEmpty && !p.emptyLabel.isHidden && p.emptyLabel.stringValue == "No matches", "no matches shows a message")
        _ = p.handleKey(keyEvent(kVK_Escape))
        check(p.isVisible && p.query.isEmpty && p.rows.count == 3, "Esc clears the search first")
        _ = p.handleKey(keyEvent(kVK_Return, .shift))
        check(!p.isVisible && pasted.count == 4, "⇧↩ pastes as plain text")
        p.show()
        _ = p.handleKey(keyEvent(kVK_Escape))
        check(!p.isVisible, "Esc with an empty search closes the panel")

        // The panel is always the same size, whatever is being previewed.
        let real2 = ImageExport.pasteboard
        ImageExport.pasteboard = pb2
        for (w, hgt) in [(5120, 2880), (24, 12), (400, 3000)] {
            ImageExport.copyToClipboard(testImage(width: w, height: hgt), pointSize: CGSize(width: w / 2, height: hgt / 2))
            _ = h2.poll()
        }
        ImageExport.pasteboard = real2
        pb2.clearContents(); pb2.setString(String(repeating: "a very long line of copied text ", count: 400), forType: .string); _ = h2.poll()
        p.show()
        var sizes: Set<String> = []
        for i in 0..<p.rows.count {
            p.select(i)
            p.panel.layoutIfNeeded(); p.panel.displayIfNeeded()
            sizes.insert("\(Int(p.panel.frame.width))×\(Int(p.panel.frame.height))")
        }
        let want = "\(Int(HistoryPanelController.size.width))×\(Int(HistoryPanelController.size.height))"
        check(sizes == [want], "the panel stays \(want) for big, tiny, tall images and long text (saw \(sizes.sorted()))")
        p.close()

        // Snapshot for a visual check (no blur: the effect view can't render offscreen).
        p.show()
        p.select(0)
        if let v = p.panel.contentView, let rep = v.bitmapImageRepForCachingDisplay(in: v.bounds) {
            v.cacheDisplay(in: v.bounds, to: rep)
            let url = dir.appendingPathComponent("history-panel.png")
            try? rep.representation(using: .png, properties: [:])?.write(to: url)
            print("wrote", url.path)
        }
        p.close()
    }

    // MARK: Shortcuts

    static func shortcutTests(_ dir: URL) {
        check(Shortcut.captureDefault.display == "⌘⇧3" && Shortcut.historyDefault.display == "⌘⇧2", "default shortcuts: capture ⌘⇧3, history ⌘⇧2 (\(Shortcut.captureDefault.display) \(Shortcut.historyDefault.display))")
        let cmdShift3 = Shortcut(keyCode: kVK_ANSI_3, modifiers: cmdKey | shiftKey)
        let e = keyEvent(kVK_ANSI_3, [.command, .shift], chars: "#")
        check(Shortcut.from(e) == cmdShift3 && cmdShift3 == .captureDefault, "recording ⌘⇧3 stores ⌘⇧3 (not ⌘⇧#)")
        check(Shortcut.from(keyEvent(kVK_ANSI_2, [.command, .shift], chars: "@")) == .historyDefault, "recording ⌘⇧2 stores the history default")
        check(Shortcut.from(keyEvent(kVK_ANSI_A, chars: "a")) == nil && Shortcut.from(keyEvent(kVK_ANSI_A, .shift, chars: "A")) == nil,
              "a shortcut needs ⌘, ⌃ or ⌥")
        check(Shortcut.from(keyEvent(kVK_F5)) != nil, "function keys can stand alone")
        let ctrlOptV = Shortcut(keyCode: kVK_ANSI_V, modifiers: controlKey | optionKey)
        check(ctrlOptV.display == "⌃⌥V" && ctrlOptV.menuModifiers == [.control, .option] && ctrlOptV.menuKey == "v", "display and menu forms")

        check(Shortcuts.systemConflict(for: .historyDefault, symbolicHotKeys: nil) == nil, "⌘⇧2 doesn't clash with macOS's screenshot shortcuts")
        let movedTo6: [String: Any] = ["28": ["enabled": true, "value": ["parameters": [NSNumber(value: 54), NSNumber(value: kVK_ANSI_6),
                                                                                      NSNumber(value: 1_179_648)], "type": "standard"]]]
        check(Shortcuts.systemConflict(for: .captureDefault, symbolicHotKeys: movedTo6) == nil
              && Shortcuts.systemConflict(for: Shortcut(keyCode: kVK_ANSI_6, modifiers: cmdKey | shiftKey), symbolicHotKeys: movedTo6) != nil,
              "with macOS's full-screen shot moved to ⌘⇧6, ⌘⇧3 is free for Blueshot")
        check(Shortcuts.systemConflict(for: cmdShift3, symbolicHotKeys: nil) == "Save picture of screen as a file",
              "⌘⇧3 is flagged as macOS's screenshot shortcut (on by default)")
        check(Shortcuts.systemConflict(for: cmdShift3, symbolicHotKeys: ["28": ["enabled": false]]) == nil,
              "no warning once macOS's ⌘⇧3 is turned off")
        check(Shortcuts.systemConflict(for: .captureDefault, symbolicHotKeys: nil) != nil, "on a stock Mac, ⌘⇧3 capture is flagged (macOS gets it first)")
        let moved: [String: Any] = ["28": ["enabled": true, "value": ["parameters": [NSNumber(value: 51), NSNumber(value: kVK_ANSI_8),
                                                                                   NSNumber(value: 1_048_576 | 131_072)], "type": "standard"]]]
        check(Shortcuts.systemConflict(for: cmdShift3, symbolicHotKeys: moved) == nil
              && Shortcuts.systemConflict(for: Shortcut(keyCode: kVK_ANSI_8, modifiers: cmdKey | shiftKey), symbolicHotKeys: moved) != nil,
              "a remapped macOS shortcut is read from its saved keys")

        let settings = SettingsWindowController.shared
        let rec = settings.recorders[1]
        rec.start()
        check(rec.title == "Type shortcut…" && Shortcuts.suspended, "recording shows a prompt and pauses the global shortcuts")
        rec.handle(keyEvent(kVK_ANSI_V, [.command, .option], chars: "v"))
        check(Shortcuts.display(for: .history) == "⌥⌘V" && rec.title == "⌥⌘V" && !Shortcuts.suspended,
              "pressing new keys saves the shortcut")
        rec.start()
        rec.handle(keyEvent(kVK_ANSI_3, [.command, .shift], chars: "#"))
        check(Shortcuts.display(for: .history) == "⌥⌘V" && rec.isRecording, "a shortcut already used for capture is refused")
        rec.handle(keyEvent(kVK_Delete))
        check(Shortcuts.shortcut(for: .history) == .historyDefault && !rec.isRecording, "⌫ puts back the default")
        settings.load()
        let asText: [String: Any] = ["28": ["enabled": "1", "value": ["parameters": ["54", "22", "1179648"], "type": "standard"]]]
        check(Shortcuts.systemConflict(for: .captureDefault, symbolicHotKeys: asText) == nil,
              "shortcut prefs stored as text are read too")
        let expectWarning = Shortcuts.Action.globals.contains { Shortcuts.shortcut(for: $0).flatMap(Shortcuts.systemConflict(for:)) != nil }
        check(settings.shortcutWarning.isHidden == !expectWarning && settings.keyboardSettingsButton.isHidden == !expectWarning,
              "settings warn when macOS's own screenshot shortcut would win (\(expectWarning ? "on" : "off") here: \(Shortcuts.Action.globals.map { "\(Shortcuts.display(for: $0))=\(Shortcuts.shortcut(for: $0).flatMap(Shortcuts.systemConflict(for:)) ?? "free")" }))")
        settings.window?.appearance = NSAppearance(named: .aqua)   // the offscreen cache is white
        defer { settings.window?.appearance = nil }
        if let v = settings.window?.contentView, let rep = v.bitmapImageRepForCachingDisplay(in: v.bounds) {
            v.cacheDisplay(in: v.bounds, to: rep)
            let url = dir.appendingPathComponent("settings.png")
            try? rep.representation(using: .png, properties: [:])?.write(to: url)
            print("wrote", url.path)
        }
    }
}
