import AppKit
import Carbon.HIToolbox
import ServiceManagement
import UniformTypeIdentifiers

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private var statusItem: NSStatusItem?
    private var captureHotKey: HotKey?
    private var historyHotKey: HotKey?
    private var captureMenuItem: NSMenuItem?
    private var historyMenuItem: NSMenuItem?
    private let capture = CaptureController()
    private var launchAtLoginItem: NSMenuItem?

    func applicationDidFinishLaunching(_ notification: Notification) {
        let args = CommandLine.arguments
        if let i = args.firstIndex(of: "--selftest") {
            SelfTest.run(outputDir: i + 1 < args.count ? args[i + 1] : NSTemporaryDirectory())
            return
        }

        NSApp.setActivationPolicy(.accessory)
        NSApp.applicationIconImage = AppIcon.image(size: 512)
        MainMenu.install()
        setUpStatusItem()
        registerHotKeys(announceFailures: true)
        NotificationCenter.default.addObserver(forName: Shortcuts.changed, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.registerHotKeys(announceFailures: false) }
        }
        ClipboardHistory.shared.start()
        watchForUpdates()
        enableLaunchAtLoginOnFirstRun()

        if let i = args.firstIndex(of: "--edit"), i + 1 < args.count {
            open(url: URL(fileURLWithPath: args[i + 1]))
        }
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        let dirty = EditorWindowController.unexportedCount
        guard dirty > 0 else { return .terminateNow }
        NSApp.activate()
        let alert = NSAlert()
        alert.messageText = dirty == 1 ? "Quit and lose your markup?" : "Quit and lose markup in \(dirty) editors?"
        alert.informativeText = "Annotations you haven't copied or saved will be lost."
        alert.addButton(withTitle: "Cancel")
        alert.addButton(withTitle: "Quit Anyway")
        return alert.runModal() == .alertSecondButtonReturn ? .terminateNow : .terminateCancel
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }

    // Clicking Blueshot's icon (Finder, Dock, Spotlight, Launchpad) pops up its menu at the pointer,
    // so settings are reachable even when the menu bar icon is hidden (notch / crowded menu bar).
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if !flag { showMenuAtPointer() }
        return true
    }

    private func showMenuAtPointer() {
        guard let menu = statusItem?.menu else { return }
        NSApp.activate()
        DispatchQueue.main.async {
            menu.popUp(positioning: menu.items.first, at: NSEvent.mouseLocation, in: nil)
        }
    }

    // MARK: Status item

    private func setUpStatusItem() {
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        item.button?.image = NSImage(systemSymbolName: "camera.viewfinder", accessibilityDescription: "Blueshot")
        item.button?.image?.isTemplate = true

        let menu = NSMenu()
        menu.delegate = self
        let captureItem = NSMenuItem(title: "Capture Region", action: #selector(captureRegion(_:)), keyEquivalent: "")
        captureItem.target = self
        menu.addItem(captureItem)
        captureMenuItem = captureItem
        let historyItem = NSMenuItem(title: "Clipboard History", action: #selector(showClipboardHistory(_:)), keyEquivalent: "")
        historyItem.target = self
        menu.addItem(historyItem)
        historyMenuItem = historyItem
        updateShortcutMenuItems()
        menu.addItem(.separator())
        let openItem = NSMenuItem(title: "Open Image…", action: #selector(openImage(_:)), keyEquivalent: "")
        openItem.target = self
        menu.addItem(openItem)
        menu.addItem(.separator())
        let settings = NSMenuItem(title: "Settings…", action: #selector(openSettings(_:)), keyEquivalent: ",")
        settings.target = self
        menu.addItem(settings)
        let login = NSMenuItem(title: "Launch at Login", action: #selector(toggleLaunchAtLogin(_:)), keyEquivalent: "")
        login.target = self
        menu.addItem(login)
        launchAtLoginItem = login
        let perms = NSMenuItem(title: "Screen Recording Settings…", action: #selector(openPermissions(_:)), keyEquivalent: "")
        perms.target = self
        menu.addItem(perms)
        menu.addItem(.separator())
        let about = NSMenuItem(title: "About Blueshot", action: #selector(showAbout(_:)), keyEquivalent: "")
        about.target = self
        menu.addItem(about)
        let quit = NSMenuItem(title: "Quit Blueshot", action: #selector(quit(_:)), keyEquivalent: "")
        quit.target = self
        menu.addItem(quit)
        item.menu = menu
        item.isVisible = true
        statusItem = item
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        launchAtLoginItem?.state = SMAppService.mainApp.status == .enabled ? .on : .off
        updateShortcutMenuItems()
    }

    private func updateShortcutMenuItems() {
        for (item, action) in [(captureMenuItem, Shortcuts.Action.capture), (historyMenuItem, .history)] {
            let s = Shortcuts.shortcut(for: action)
            item?.keyEquivalent = s.menuKey
            item?.keyEquivalentModifierMask = s.menuModifiers
        }
    }

    // MARK: Hotkeys

    /// Shortcuts that couldn't be registered (another app owns them).
    private(set) static var unavailable: Set<Shortcuts.Action> = []

    private func registerHotKeys(announceFailures: Bool) {
        // Release the old registrations first (a HotKey unregisters itself on deinit).
        captureHotKey = nil
        historyHotKey = nil
        Self.unavailable = []
        if Shortcuts.suspended { return }
        let cap = Shortcuts.shortcut(for: .capture), hist = Shortcuts.shortcut(for: .history)
        captureHotKey = HotKey(keyCode: cap.keyCode, modifiers: cap.modifiers, id: 1) { [weak self] in
            MainActor.assumeIsolated { self?.capture.captureRegion() }
        }
        if cap != hist {
            historyHotKey = HotKey(keyCode: hist.keyCode, modifiers: hist.modifiers, id: 2) {
                MainActor.assumeIsolated { HistoryPanelController.shared.toggle() }
            }
        }
        if captureHotKey == nil { Self.unavailable.insert(.capture) }
        if historyHotKey == nil { Self.unavailable.insert(.history) }
        updateShortcutMenuItems()
        guard announceFailures, !Self.unavailable.isEmpty else { return }
        let names = Self.unavailable.map { "\(Shortcuts.shortcut(for: $0).display) (\($0.title.lowercased()))" }.sorted()
        let alert = NSAlert()
        alert.messageText = "\(names.joined(separator: " and ")) \(names.count == 1 ? "is" : "are") already in use"
        alert.informativeText = "Another app has claimed it, so Blueshot can't use it. Pick a different shortcut in Blueshot Settings, or use the Blueshot menu bar icon."
        alert.addButton(withTitle: "Open Settings")
        alert.addButton(withTitle: "OK")
        NSApp.activate()
        if alert.runModal() == .alertFirstButtonReturn { SettingsWindowController.shared.show() }
    }

    // MARK: Quiet self-update

    /// build.sh replaces the installed app in place. The running copy notices and restarts into the new version
    /// the next time it's idle (no editor, settings, capture or history window open), in the background.
    private var launchedBuildDate: Date?

    private static func executableDate() -> Date? {
        guard let url = Bundle.main.executableURL else { return nil }
        return try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate
    }

    private func watchForUpdates() {
        guard Bundle.main.bundlePath.contains("/Applications/") else { return }
        launchedBuildDate = Self.executableDate()
        // Default run-loop mode only: never fires while a menu is open.
        let t = Timer(timeInterval: 3, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.restartIfUpdatedAndIdle() }
        }
        RunLoop.main.add(t, forMode: .default)
    }

    private var isIdle: Bool {
        !NSApp.windows.contains { w in
            w.isVisible && w.alphaValue > 0.01 && w.level != .statusBar && !w.className.contains("StatusBar")
        }
    }

    private func restartIfUpdatedAndIdle() {
        guard let launched = launchedBuildDate, let now = Self.executableDate(), now != launched, isIdle else { return }
        let relaunch = Process()
        relaunch.executableURL = URL(fileURLWithPath: "/bin/sh")
        relaunch.arguments = ["-c", "sleep 1; /usr/bin/open -g \"$0\"", Bundle.main.bundlePath]
        guard (try? relaunch.run()) != nil else { return }
        NSApp.terminate(nil)
    }

    // MARK: Launch at login

    private func enableLaunchAtLoginOnFirstRun() {
        // Only the installed copy should claim the login item, not dev builds run from ./build.
        let key = "didConfigureLaunchAtLogin"
        guard Bundle.main.bundlePath.contains("/Applications/"),
              !UserDefaults.standard.bool(forKey: key) else { return }
        UserDefaults.standard.set(true, forKey: key)
        try? SMAppService.mainApp.register()
    }

    @objc private func toggleLaunchAtLogin(_ sender: Any?) {
        do {
            if SMAppService.mainApp.status == .enabled {
                try SMAppService.mainApp.unregister()
            } else {
                try SMAppService.mainApp.register()
            }
        } catch {
            NSApp.activate()
            NSAlert(error: error).runModal()
        }
    }

    // MARK: Actions

    @objc func captureRegion(_ sender: Any?) {
        // Let the status menu finish closing so it isn't in the frozen frame.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { [weak self] in self?.capture.captureRegion() }
    }

    @objc func showClipboardHistory(_ sender: Any?) {
        // Let the status menu finish closing first.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { HistoryPanelController.shared.show() }
    }

    @objc func openImage(_ sender: Any?) {
        NSApp.activate()
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.image]
        panel.allowsMultipleSelection = true
        guard panel.runModal() == .OK else { return }
        for url in panel.urls { open(url: url) }
    }

    func application(_ application: NSApplication, open urls: [URL]) {
        for url in urls { open(url: url) }
    }

    private func open(url: URL) {
        guard let (image, scale) = ImageExport.load(url: url) else {
            NSApp.activate()
            let alert = NSAlert()
            alert.messageText = "Couldn't open “\(url.lastPathComponent)”"
            alert.informativeText = "The file isn't an image Blueshot can read."
            alert.runModal()
            return
        }
        EditorWindowController.open(image: image, scale: scale)
    }

    @objc private func openPermissions(_ sender: Any?) { ScreenCapture.openSettings() }

    @objc func openSettings(_ sender: Any?) { SettingsWindowController.shared.show() }

    /// Never leave the real cursor frozen if Blueshot quits mid-capture.
    func applicationWillTerminate(_ notification: Notification) { VirtualPointer.active?.end() }


    @objc private func showAbout(_ sender: Any?) {
        NSApp.activate()
        NSApp.orderFrontStandardAboutPanel(options: [
            .credits: NSAttributedString(string: "Press \(Shortcuts.shortcut(for: .capture).display) to capture a region. It's copied right away, and ↩ copies your markup and closes the editor. Press \(Shortcuts.shortcut(for: .history).display) for your clipboard history."),
        ])
    }

    @objc private func quit(_ sender: Any?) { NSApp.terminate(nil) }

    /// ⌘Q in an editor closes editors instead of quitting, so the hotkey keeps working.
    @objc func closeAllEditors(_ sender: Any?) { EditorWindowController.closeAll() }
}

// MARK: - Main menu (only visible while an editor is open; also carries the key equivalents)

@MainActor
enum MainMenu {
    static func install() {
        let main = NSMenu()

        let app = submenu(main, "Blueshot")
        app.addItem(withTitle: "About Blueshot", action: #selector(NSApplication.orderFrontStandardAboutPanel(_:)), keyEquivalent: "")
        app.addItem(.separator())
        app.addItem(withTitle: "Settings…", action: #selector(AppDelegate.openSettings(_:)), keyEquivalent: ",")
        app.addItem(.separator())
        app.addItem(withTitle: "Hide Blueshot", action: #selector(NSApplication.hide(_:)), keyEquivalent: "h")
        app.addItem(.separator())
        app.addItem(withTitle: "Close All Editors", action: #selector(AppDelegate.closeAllEditors(_:)), keyEquivalent: "q")
        app.addItem(withTitle: "Quit Blueshot", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "")

        let file = submenu(main, "File")
        file.addItem(withTitle: "Capture Region", action: #selector(AppDelegate.captureRegion(_:)), keyEquivalent: "")
        file.addItem(withTitle: "Open Image…", action: #selector(AppDelegate.openImage(_:)), keyEquivalent: "o")
        file.addItem(.separator())
        file.addItem(withTitle: "Copy & Close", action: #selector(EditorWindowController.copyAndClose(_:)), keyEquivalent: "\r")
        file.addItem(withTitle: "Save…", action: #selector(EditorWindowController.saveImage(_:)), keyEquivalent: "s")
        file.addItem(withTitle: "Close", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")

        let edit = submenu(main, "Edit")
        edit.addItem(withTitle: "Undo", action: #selector(CanvasView.undo(_:)), keyEquivalent: "z")
        let redo = edit.addItem(withTitle: "Redo", action: #selector(CanvasView.redo(_:)), keyEquivalent: "z")
        redo.keyEquivalentModifierMask = [.command, .shift]
        edit.addItem(.separator())
        edit.addItem(withTitle: "Cut", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        edit.addItem(withTitle: "Copy", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        edit.addItem(withTitle: "Paste", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        edit.addItem(withTitle: "Delete", action: #selector(NSText.delete(_:)), keyEquivalent: "")
        edit.addItem(withTitle: "Select All", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")

        let format = submenu(main, "Format")
        format.addItem(withTitle: "Bold", action: #selector(EditorWindowController.toggleTextBold(_:)), keyEquivalent: "b")
        format.addItem(withTitle: "Italic", action: #selector(EditorWindowController.toggleTextItalic(_:)), keyEquivalent: "i")
        format.addItem(withTitle: "Underline", action: #selector(EditorWindowController.toggleTextUnderline(_:)), keyEquivalent: "u")
        format.addItem(.separator())
        format.addItem(withTitle: "Bigger", action: #selector(EditorWindowController.increaseFontSize(_:)),
                       keyEquivalent: String(UnicodeScalar(NSUpArrowFunctionKey)!))
        format.addItem(withTitle: "Smaller", action: #selector(EditorWindowController.decreaseFontSize(_:)),
                       keyEquivalent: String(UnicodeScalar(NSDownArrowFunctionKey)!))

        let arrange = submenu(main, "Arrange")
        for (title, action, key, mods) in [
            ("Bring to Front", #selector(CanvasView.bringToFront(_:)), "]", NSEvent.ModifierFlags([.command, .option])),
            ("Bring Forward", #selector(CanvasView.bringForward(_:)), "]", NSEvent.ModifierFlags([.command])),
            ("Send Backward", #selector(CanvasView.sendBackward(_:)), "[", NSEvent.ModifierFlags([.command])),
            ("Send to Back", #selector(CanvasView.sendToBack(_:)), "[", NSEvent.ModifierFlags([.command, .option])),
        ] {
            let item = arrange.addItem(withTitle: title, action: action, keyEquivalent: key)
            item.keyEquivalentModifierMask = mods
        }

        let view = submenu(main, "View")
        view.addItem(withTitle: "Zoom In", action: #selector(EditorWindowController.zoomIn(_:)), keyEquivalent: "=")
        view.addItem(withTitle: "Zoom Out", action: #selector(EditorWindowController.zoomOut(_:)), keyEquivalent: "-")
        view.addItem(withTitle: "Actual Size", action: #selector(EditorWindowController.zoomActualSize(_:)), keyEquivalent: "0")
        view.addItem(withTitle: "Zoom to Fit", action: #selector(EditorWindowController.zoomToFit(_:)), keyEquivalent: "9")

        let window = submenu(main, "Window")
        window.addItem(withTitle: "Minimize", action: #selector(NSWindow.performMiniaturize(_:)), keyEquivalent: "m")
        NSApp.windowsMenu = window

        NSApp.mainMenu = main
    }

    private static func submenu(_ main: NSMenu, _ title: String) -> NSMenu {
        let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
        let menu = NSMenu(title: title)
        item.submenu = menu
        main.addItem(item)
        return menu
    }
}

// MARK: - App icon (drawn in code so the build needs no asset tooling)

enum AppIcon {
    /// A dot-matrix "B": light-blue lit dots on a dark-blue tile, with the unlit dots of the grid faintly visible.
    static let letterB = [
        "####.",
        "#...#",
        "#...#",
        "####.",
        "#...#",
        "#...#",
        "####.",
    ]

    static func draw(in rect: CGRect) {
        let inset = rect.width * 0.08
        let r = rect.insetBy(dx: inset, dy: inset)
        let tile = NSBezierPath(roundedRect: r, xRadius: r.width * 0.22, yRadius: r.width * 0.22)
        NSGradient(colors: [NSColor(srgbRed: 0.07, green: 0.20, blue: 0.42, alpha: 1),
                            NSColor(srgbRed: 0.03, green: 0.09, blue: 0.22, alpha: 1)])?.draw(in: tile, angle: -90)

        // 7×9 grid; the letter sits in columns 1–5, rows 1–7 (row 0 at the top).
        let cols = 7, rows = 9
        let pitch = r.width * 0.78 / CGFloat(rows - 1)
        let dot = pitch * 0.74
        let origin = CGPoint(x: r.midX - pitch * CGFloat(cols - 1) / 2, y: r.midY + pitch * CGFloat(rows - 1) / 2)
        let showUnlit = rect.width >= 48           // too busy at menu/Finder-list sizes
        let unlit = NSColor(srgbRed: 0.14, green: 0.32, blue: 0.62, alpha: 0.55)
        let lit = NSGradient(colors: [NSColor(srgbRed: 0.62, green: 0.88, blue: 1.0, alpha: 1),
                                      NSColor(srgbRed: 0.30, green: 0.66, blue: 1.0, alpha: 1)])
        for row in 0..<rows {
            for col in 0..<cols {
                let line = Array(row >= 1 && row <= 7 ? letterB[row - 1] : "")
                let on = col >= 1 && col <= 5 && line.count == 5 && line[col - 1] == "#"
                guard on || showUnlit else { continue }
                let c = CGPoint(x: origin.x + CGFloat(col) * pitch, y: origin.y - CGFloat(row) * pitch)
                let d = on ? dot : dot * 0.8
                let circle = NSBezierPath(ovalIn: CGRect(x: c.x - d / 2, y: c.y - d / 2, width: d, height: d))
                if on {
                    NSGraphicsContext.saveGraphicsState()
                    let glow = NSShadow()
                    glow.shadowColor = NSColor(srgbRed: 0.35, green: 0.70, blue: 1.0, alpha: 0.7)
                    glow.shadowBlurRadius = dot * 0.6
                    glow.set()
                    NSColor(srgbRed: 0.45, green: 0.78, blue: 1.0, alpha: 1).setFill()
                    circle.fill()
                    NSGraphicsContext.restoreGraphicsState()
                    lit?.draw(in: circle, angle: -90)
                } else {
                    unlit.setFill()
                    circle.fill()
                }
            }
        }
    }

    static func image(size: CGFloat) -> NSImage {
        NSImage(size: NSSize(width: size, height: size), flipped: false) { rect in
            draw(in: rect)
            return true
        }
    }

    /// Writes an .iconset folder (used by build.sh → iconutil).
    static func writeIconset(to dir: URL) throws {
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        for base in [16, 32, 128, 256, 512] {
            for scale in [1, 2] {
                let px = base * scale
                guard let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: px, pixelsHigh: px,
                                                 bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                                 colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0) else { continue }
                NSGraphicsContext.saveGraphicsState()
                NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
                draw(in: CGRect(x: 0, y: 0, width: px, height: px))
                NSGraphicsContext.restoreGraphicsState()
                let name = scale == 1 ? "icon_\(base)x\(base).png" : "icon_\(base)x\(base)@2x.png"
                try rep.representation(using: .png, properties: [:])?.write(to: dir.appendingPathComponent(name))
            }
        }
    }
}
