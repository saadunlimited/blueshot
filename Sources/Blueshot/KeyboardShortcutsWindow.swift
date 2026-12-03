import AppKit

/// Blueshot → Keyboard Shortcuts… : every action with its key, grouped; click one and press new keys.
@MainActor
final class KeyboardShortcutsWindowController: NSWindowController, NSWindowDelegate {
    static let shared = KeyboardShortcutsWindowController()

    private(set) var recorders: [Shortcuts.Action: ShortcutRecorder] = [:]
    private(set) var resetButtons: [Shortcuts.Action: NSButton] = [:]
    private(set) var clearButtons: [Shortcuts.Action: NSButton] = [:]
    let message = NSTextField(wrappingLabelWithString: "")
    let restoreAllButton = NSButton(title: "Restore All Defaults", target: nil, action: nil)
    private var refused: String?

    private init() {
        let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 560, height: 660),
                              styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: false)
        window.title = "Keyboard Shortcuts"
        window.isReleasedWhenClosed = false
        window.contentMinSize = CGSize(width: 560, height: 360)
        super.init(window: window)
        window.delegate = self
        buildUI()
        load()
        NotificationCenter.default.addObserver(forName: Shortcuts.changed, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.load() }
        }
    }

    required init?(coder: NSCoder) { fatalError() }

    private final class FlippedView: NSView {
        override var isFlipped: Bool { true }
    }

    private func buildUI() {
        guard let content = window?.contentView else { return }

        let intro = NSTextField(wrappingLabelWithString: "Click a shortcut, then press the keys you want. Esc cancels. Editor keys can be single letters (like R); shortcuts that work anywhere need ⌘, ⌥ or ⌃.")
        intro.font = .systemFont(ofSize: 12)
        intro.textColor = .secondaryLabelColor

        let list = NSStackView()
        list.orientation = .vertical
        list.alignment = .leading
        list.spacing = 6
        list.edgeInsets = NSEdgeInsets(top: 4, left: 20, bottom: 16, right: 20)
        for group in Shortcuts.Group.allCases {
            let actions = Shortcuts.Action.allCases.filter { $0.group == group }
            guard !actions.isEmpty else { continue }
            let heading = NSTextField(labelWithString: group.rawValue)
            heading.font = .systemFont(ofSize: 13, weight: .semibold)
            list.addArrangedSubview(heading)
            if let first = list.arrangedSubviews.dropLast().last { list.setCustomSpacing(18, after: first) }
            let grid = NSGridView(views: actions.map(row))
            grid.rowSpacing = 6
            grid.columnSpacing = 10
            grid.column(at: 0).width = 250
            grid.column(at: 1).width = 130
            grid.column(at: 2).width = 22
            grid.column(at: 3).width = 22
            grid.setContentHuggingPriority(.required, for: .horizontal)
            grid.rowAlignment = .firstBaseline
            list.addArrangedSubview(grid)
        }

        let document = FlippedView()
        document.translatesAutoresizingMaskIntoConstraints = false
        list.translatesAutoresizingMaskIntoConstraints = false
        document.addSubview(list)
        let scroll = NSScrollView()
        scroll.hasVerticalScroller = true
        scroll.drawsBackground = false
        scroll.documentView = document
        scroll.translatesAutoresizingMaskIntoConstraints = false

        message.font = .systemFont(ofSize: 11)
        message.textColor = .systemOrange
        restoreAllButton.target = self
        restoreAllButton.action = #selector(restoreAll(_:))
        let rule = NSBox()
        rule.boxType = .separator
        for v in [intro, rule, scroll, message, restoreAllButton] as [NSView] {
            v.translatesAutoresizingMaskIntoConstraints = false
            content.addSubview(v)
        }
        let topRule = NSBox()
        topRule.boxType = .separator
        topRule.translatesAutoresizingMaskIntoConstraints = false
        content.addSubview(topRule)
        NSLayoutConstraint.activate([
            intro.topAnchor.constraint(equalTo: content.topAnchor, constant: 16),
            intro.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 20),
            intro.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -20),
            topRule.topAnchor.constraint(equalTo: intro.bottomAnchor, constant: 12),
            topRule.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            topRule.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            scroll.topAnchor.constraint(equalTo: topRule.bottomAnchor),
            scroll.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            rule.topAnchor.constraint(equalTo: scroll.bottomAnchor),
            rule.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            rule.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            message.topAnchor.constraint(equalTo: rule.bottomAnchor, constant: 10),
            message.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 20),
            message.trailingAnchor.constraint(equalTo: restoreAllButton.leadingAnchor, constant: -12),
            message.bottomAnchor.constraint(lessThanOrEqualTo: content.bottomAnchor, constant: -12),
            restoreAllButton.topAnchor.constraint(equalTo: rule.bottomAnchor, constant: 10),
            restoreAllButton.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -20),
            restoreAllButton.bottomAnchor.constraint(equalTo: content.bottomAnchor, constant: -14),
            list.topAnchor.constraint(equalTo: document.topAnchor),
            list.leadingAnchor.constraint(equalTo: document.leadingAnchor),
            list.trailingAnchor.constraint(equalTo: document.trailingAnchor),
            list.bottomAnchor.constraint(equalTo: document.bottomAnchor),
            document.widthAnchor.constraint(equalTo: scroll.contentView.widthAnchor),
        ])
        message.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
    }

    private func row(_ a: Shortcuts.Action) -> [NSView] {
        let label = NSTextField(labelWithString: a.title)
        let recorder = ShortcutRecorder(action: a, width: 130)
        recorder.onMessage = { [weak self] m in self?.refused = m; self?.load() }
        recorders[a] = recorder
        let reset = iconButton("arrow.uturn.backward", "Put back the default", #selector(resetOne(_:)), a)
        let clear = iconButton("xmark", "No shortcut", #selector(clearOne(_:)), a)
        resetButtons[a] = reset
        clearButtons[a] = clear
        return [label, recorder, reset, clear]
    }

    private func iconButton(_ symbol: String, _ tip: String, _ action: Selector, _ a: Shortcuts.Action) -> NSButton {
        let b = NSButton(image: NSImage(systemSymbolName: symbol, accessibilityDescription: tip) ?? NSImage(),
                         target: self, action: action)
        b.bezelStyle = .inline
        b.isBordered = false
        b.toolTip = tip
        b.tag = Shortcuts.Action.allCases.firstIndex(of: a) ?? 0
        return b
    }

    private func action(_ sender: NSButton) -> Shortcuts.Action { Shortcuts.Action.allCases[sender.tag] }

    func load() {
        for (a, r) in recorders {
            r.refresh()
            let current = Shortcuts.shortcut(for: a)
            resetButtons[a]?.isEnabled = !Shortcuts.isDefault(a)
            resetButtons[a]?.toolTip = "Put back the default (\(a.defaultShortcut?.display ?? "none"))"
            clearButtons[a]?.isEnabled = current != nil
        }
        var notes: [String] = refused.map { [$0] } ?? []
        for a in Shortcuts.Action.globals {
            guard let s = Shortcuts.shortcut(for: a) else { continue }
            if let name = Shortcuts.systemConflict(for: s) {
                notes.append("\(s.display) is also macOS's “\(name)” shortcut, and macOS gets it first. Change it here or in System Settings → Keyboard → Keyboard Shortcuts → Screenshots.")
            } else if AppDelegate.unavailable.contains(a) {
                notes.append("\(s.display) is taken by another app, so \(a.title.lowercased()) can't use it.")
            }
        }
        message.stringValue = notes.joined(separator: "\n")
        restoreAllButton.isEnabled = Shortcuts.Action.allCases.contains { !Shortcuts.isDefault($0) }
    }

    // MARK: Actions

    @objc func resetOne(_ sender: NSButton) {
        let a = action(sender)
        let d = a.defaultShortcut
        // The default might have been given to something else in the meantime.
        if let d, let other = Shortcuts.Action.allCases.first(where: {
            $0 != a && Shortcuts.overlaps($0.zone, a.zone) && Shortcuts.shortcut(for: $0) == d
        }) {
            refused = "\(d.display) is now used for “\(other.title)”. Change that one first."
            NSSound.beep()
            return load()
        }
        refused = nil
        Shortcuts.set(nil, for: a)
    }

    @objc func clearOne(_ sender: NSButton) {
        refused = nil
        Shortcuts.clear(action(sender))
    }

    @objc func restoreAll(_ sender: Any?) {
        refused = nil
        for r in recorders.values where r.isRecording { r.stop() }
        Shortcuts.resetAll()
    }

    func windowWillClose(_ notification: Notification) {
        for r in recorders.values where r.isRecording { r.stop() }
        refused = nil
    }

    func show() {
        load()
        if window?.isVisible != true { window?.center() }
        NSApp.activate()
        showWindow(nil)
        window?.makeKeyAndOrderFront(nil)
    }
}
