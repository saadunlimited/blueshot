import AppKit

/// Set by the self-test: windows are made transparent and moved off every screen, HUDs don't appear.
@MainActor
enum Headless {
    static var active = false

    static func conceal(_ w: NSWindow?) {
        guard active, let w else { return }
        w.alphaValue = 0
        w.ignoresMouseEvents = true
        w.setFrameOrigin(CGPoint(x: -30000, y: -30000))
    }
}

/// Blueshot → Settings… : shortcuts, clipboard history, capture-screen pointer speed.
@MainActor
final class SettingsWindowController: NSWindowController, NSWindowDelegate {
    static let shared = SettingsWindowController()

    static let contentWidth: CGFloat = 420
    static let inset: CGFloat = 20

    let slider = NSSlider(value: 1, minValue: Double(VirtualPointer.range.lowerBound),
                          maxValue: Double(VirtualPointer.range.upperBound), target: nil, action: nil)
    let valueLabel = NSTextField(labelWithString: "")
    let recorders = Shortcuts.Action.globals.map { ShortcutRecorder(action: $0) }
    let shortcutWarning = NSTextField(wrappingLabelWithString: "")
    let keyboardSettingsButton = NSButton(title: "Open Keyboard Shortcuts…", target: nil, action: nil)
    let allShortcutsButton = NSButton(title: "All Keyboard Shortcuts…", target: nil, action: nil)
    let historyToggle = NSButton(checkboxWithTitle: "Keep clipboard history", target: nil, action: nil)
    let pasteStatus = NSTextField(labelWithString: "")
    let accessibilityButton = NSButton(title: "Allow…", target: nil, action: nil)
    let clearButton = NSButton(title: "Clear History…", target: nil, action: nil)
    private var stack: NSStackView!

    private init() {
        let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 460, height: 400),
                              styleMask: [.titled, .closable], backing: .buffered, defer: false)
        window.title = "Blueshot Settings"
        window.isReleasedWhenClosed = false
        super.init(window: window)
        window.delegate = self
        buildUI()
        load()
    }

    required init?(coder: NSCoder) { fatalError() }

    private func heading(_ s: String) -> NSTextField {
        let t = NSTextField(labelWithString: s)
        t.font = .systemFont(ofSize: 13, weight: .semibold)
        return t
    }

    private func note(_ s: String) -> NSTextField {
        let n = NSTextField(wrappingLabelWithString: s)
        n.font = .systemFont(ofSize: 11)
        n.textColor = .secondaryLabelColor
        n.preferredMaxLayoutWidth = Self.contentWidth
        return n
    }

    private func rule() -> NSBox {
        let b = NSBox()
        b.boxType = .separator
        return b
    }

    private func buildUI() {
        guard let content = window?.contentView else { return }

        // Shortcuts
        let grid = NSGridView(views: Shortcuts.Action.globals.enumerated().map { i, a in
            let l = NSTextField(labelWithString: a.title)
            recorders[i].onChange = { [weak self] in self?.load() }
            recorders[i].onMessage = { [weak self] m in self?.recorderMessage = m; self?.load() }
            return [l, recorders[i]]
        })
        grid.rowSpacing = 8
        grid.columnSpacing = 16
        grid.column(at: 0).width = 140
        grid.rowAlignment = .firstBaseline
        shortcutWarning.font = .systemFont(ofSize: 11)
        shortcutWarning.textColor = .systemOrange
        shortcutWarning.preferredMaxLayoutWidth = Self.contentWidth
        keyboardSettingsButton.target = self
        keyboardSettingsButton.action = #selector(openKeyboardSettings(_:))
        keyboardSettingsButton.controlSize = .small
        let shortcutsNote = note("Click a shortcut, then press the keys you want. ⌫ puts back the default. Every other key (tools, colours, editor commands, the history window) is in All Keyboard Shortcuts.")
        allShortcutsButton.target = self
        allShortcutsButton.action = #selector(openAllShortcuts(_:))

        // Clipboard history
        historyToggle.target = self
        historyToggle.action = #selector(historyToggled(_:))
        let historyNote = note("Remembers your last 200 copies (text, images and files) on this Mac. Pinned items are kept until you delete them. Passwords copied from password managers are never saved.")
        let pasteLabel = NSTextField(labelWithString: "Paste into apps:")
        pasteStatus.textColor = .secondaryLabelColor
        accessibilityButton.target = self
        accessibilityButton.action = #selector(allowPasting(_:))
        accessibilityButton.controlSize = .small
        let pasteRow = NSStackView(views: [pasteLabel, pasteStatus, accessibilityButton])
        pasteRow.spacing = 8
        clearButton.target = self
        clearButton.action = #selector(clearHistory(_:))

        // Selection speed
        slider.target = self
        slider.action = #selector(sliderMoved(_:))
        slider.isContinuous = true
        slider.numberOfTickMarks = 7            // 0.5, 0.75, 1, 1.25, 1.5, 1.75, 2
        slider.allowsTickMarkValuesOnly = false
        slider.translatesAutoresizingMaskIntoConstraints = false
        slider.widthAnchor.constraint(equalToConstant: 240).isActive = true
        valueLabel.font = .monospacedDigitSystemFont(ofSize: 13, weight: .medium)
        valueLabel.alignment = .right
        valueLabel.translatesAutoresizingMaskIntoConstraints = false
        valueLabel.widthAnchor.constraint(equalToConstant: 48).isActive = true
        let slow = NSTextField(labelWithString: "Slower")
        let fast = NSTextField(labelWithString: "Faster")
        for l in [slow, fast] { l.font = .systemFont(ofSize: 11); l.textColor = .secondaryLabelColor }
        let speedNote = note("How far the pointer moves while you pick a capture region. 1× is your Mac's normal speed. Only the capture screen is affected.")
        let reset = NSButton(title: "Reset to 1×", target: self, action: #selector(resetSpeed(_:)))
        let row = NSStackView(views: [slow, slider, fast, valueLabel])
        row.spacing = 8

        let rule1 = rule(), rule2 = rule()
        stack = NSStackView(views: [
            heading("Shortcuts"), grid, shortcutWarning, keyboardSettingsButton, shortcutsNote, allShortcutsButton,
            rule1,
            heading("Clipboard history"), historyToggle, historyNote, pasteRow, clearButton,
            rule2,
            heading("Selection speed"), row, speedNote, reset,
        ])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 10
        stack.setCustomSpacing(14, after: allShortcutsButton)
        stack.setCustomSpacing(14, after: rule1)
        stack.setCustomSpacing(14, after: clearButton)
        stack.setCustomSpacing(14, after: rule2)
        stack.edgeInsets = NSEdgeInsets(top: 18, left: Self.inset, bottom: 18, right: Self.inset)
        stack.translatesAutoresizingMaskIntoConstraints = false
        content.addSubview(stack)
        let w = Self.contentWidth
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: content.topAnchor),
            stack.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            stack.bottomAnchor.constraint(equalTo: content.bottomAnchor),
            stack.widthAnchor.constraint(equalToConstant: w + 2 * Self.inset),
            rule1.widthAnchor.constraint(equalToConstant: w),
            rule2.widthAnchor.constraint(equalToConstant: w),
            shortcutWarning.widthAnchor.constraint(equalToConstant: w),
            shortcutsNote.widthAnchor.constraint(equalToConstant: w),
            historyNote.widthAnchor.constraint(equalToConstant: w),
            speedNote.widthAnchor.constraint(equalToConstant: w),
        ])
        stack.setHuggingPriority(.defaultHigh, for: .vertical)
        fitWindow()
    }

    /// Size the window to its contents so nothing runs into the edges (and it shrinks when the warning hides).
    private func fitWindow() {
        guard let window, let content = window.contentView else { return }
        content.layoutSubtreeIfNeeded()
        let size = stack.fittingSize
        let top = window.frame.maxY
        window.setContentSize(size)
        if window.isVisible { window.setFrameTopLeftPoint(CGPoint(x: window.frame.minX, y: top)) }
    }

    func load() {
        let v = VirtualPointer.savedSpeed
        slider.doubleValue = Double(v)
        updateLabel(v)
        for r in recorders { r.refresh() }

        var problems: [String] = recorderMessage.map { [$0] } ?? []
        var systemConflict = false
        for a in Shortcuts.Action.globals {
            guard let s = Shortcuts.shortcut(for: a) else { continue }
            if let name = Shortcuts.systemConflict(for: s) {
                systemConflict = true
                problems.append("\(s.display) is also macOS's “\(name)” shortcut, and macOS gets it first. Turn that off in Keyboard Shortcuts → Screenshots, or pick another shortcut for \(a.title.lowercased()).")
            } else if AppDelegate.unavailable.contains(a) {
                problems.append("\(s.display) is taken by another app, so \(a.title.lowercased()) can't use it. Pick another shortcut.")
            }
        }
        shortcutWarning.stringValue = problems.joined(separator: "\n")
        shortcutWarning.isHidden = problems.isEmpty
        keyboardSettingsButton.isHidden = !systemConflict

        historyToggle.state = ClipboardHistory.isEnabled ? .on : .off
        let allowed = Paster.canPaste
        pasteStatus.stringValue = allowed ? "On (↩ pastes right away)" : "Off (↩ copies, then you press ⌘V)"
        accessibilityButton.isHidden = allowed
        let n = ClipboardHistory.shared.items.count
        clearButton.isEnabled = n > 0
        clearButton.title = n > 0 ? "Clear History (\(n))…" : "Clear History…"
        fitWindow()
    }

    private func updateLabel(_ v: CGFloat) {
        valueLabel.stringValue = String(format: "%.2f×", Double(v))
    }

    // MARK: Actions

    @objc func sliderMoved(_ sender: NSSlider) {
        let v = VirtualPointer.normalized(CGFloat(sender.doubleValue))
        VirtualPointer.savedSpeed = v
        updateLabel(v)
        if NSApp.currentEvent?.type == .leftMouseUp { sender.doubleValue = Double(v) }   // settle on the snapped value
    }

    @objc func resetSpeed(_ sender: Any?) {
        VirtualPointer.savedSpeed = 1
        load()
    }

    @objc func openKeyboardSettings(_ sender: Any?) { Shortcuts.openKeyboardShortcutSettings() }

    @objc func openAllShortcuts(_ sender: Any?) { KeyboardShortcutsWindowController.shared.show() }

    /// Why the last recorded key was refused (shown with the other shortcut warnings).
    private var recorderMessage: String?

    @objc func historyToggled(_ sender: NSButton) {
        ClipboardHistory.isEnabled = sender.state == .on
    }

    @objc func allowPasting(_ sender: Any?) {
        Paster.requestAccess()
        Paster.openAccessibilitySettings()
    }

    @objc func clearHistory(_ sender: Any?) {
        let history = ClipboardHistory.shared
        let pinned = history.items.filter(\.pinned).count
        let alert = NSAlert()
        alert.messageText = "Clear clipboard history?"
        alert.informativeText = pinned > 0
            ? "Removes \(history.items.count - pinned) items. Your \(pinned) pinned item\(pinned == 1 ? " is" : "s are") kept. This can't be undone."
            : "Removes all \(history.items.count) items. This can't be undone."
        alert.addButton(withTitle: "Clear")
        alert.addButton(withTitle: "Cancel")
        guard let window else { return }
        alert.beginSheetModal(for: window) { [weak self] response in
            MainActor.assumeIsolated {
                if response == .alertFirstButtonReturn { history.clear() }
                self?.load()
            }
        }
    }

    func windowDidBecomeKey(_ notification: Notification) { load() }

    func windowWillClose(_ notification: Notification) {
        for r in recorders where r.isRecording { r.stop() }
    }

    func show() {
        load()
        window?.center()
        NSApp.activate()
        showWindow(nil)
        window?.makeKeyAndOrderFront(nil)
    }
}
