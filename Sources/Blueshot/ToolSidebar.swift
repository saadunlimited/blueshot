import AppKit

/// Vertical tool palette on the editor's left edge. Hovering a tool instantly shows its name and key.
@MainActor
final class ToolSidebar: NSView {
    static let width: CGFloat = 48
    private static let groups: [[Tool]] = [
        [.select],
        [.rectangle, .ellipse, .arrow, .line],
        [.text, .step],
        [.pen, .highlighter],
        [.crop],
    ]

    var onPick: ((Tool) -> Void)?
    var selected: Tool = .rectangle {
        didSet { for (t, b) in buttons { b.isSelected = t == selected } }
    }

    private var buttons: [Tool: ToolButton] = [:]
    private let callout = HoverCallout()

    init() {
        super.init(frame: .zero)
        let stack = NSStackView()
        stack.orientation = .vertical
        stack.alignment = .centerX
        stack.spacing = 2
        stack.edgeInsets = NSEdgeInsets(top: 8, left: 0, bottom: 8, right: 0)
        for (i, group) in Self.groups.enumerated() {
            if i > 0 {
                let line = NSBox()
                line.boxType = .separator
                line.translatesAutoresizingMaskIntoConstraints = false
                line.widthAnchor.constraint(equalToConstant: 26).isActive = true
                stack.addArrangedSubview(line)
                stack.setCustomSpacing(6, after: stack.arrangedSubviews[stack.arrangedSubviews.count - 2])
                stack.setCustomSpacing(6, after: line)
            }
            for t in group {
                let b = ToolButton(tool: t)
                b.onClick = { [weak self] in
                    self?.callout.hide()
                    self?.onPick?(t)
                }
                b.onHover = { [weak self, weak b] inside in
                    guard let self, let b else { return }
                    inside ? self.callout.show(for: b) : self.callout.hide()
                }
                buttons[t] = b
                stack.addArrangedSubview(b)
            }
        }
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: topAnchor),
            stack.leadingAnchor.constraint(equalTo: leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: trailingAnchor),
            stack.bottomAnchor.constraint(lessThanOrEqualTo: bottomAnchor),
            widthAnchor.constraint(equalToConstant: Self.width),
        ])
        selected = .rectangle
    }

    required init?(coder: NSCoder) { fatalError() }

    /// Height the palette needs, for the window's minimum size.
    var requiredHeight: CGFloat { fittingSize.height }
}

@MainActor
final class ToolButton: NSView {
    let tool: Tool
    var onClick: (() -> Void)?
    var onHover: ((Bool) -> Void)?
    var isSelected = false { didSet { needsDisplay = true } }
    private var isHovered = false { didSet { needsDisplay = true } }

    init(tool: Tool) {
        self.tool = tool
        super.init(frame: CGRect(x: 0, y: 0, width: 36, height: 32))
        translatesAutoresizingMaskIntoConstraints = false
        widthAnchor.constraint(equalToConstant: 36).isActive = true
        heightAnchor.constraint(equalToConstant: 32).isActive = true
        setAccessibilityRole(.button)
        setAccessibilityLabel("\(tool.title)")
    }

    required init?(coder: NSCoder) { fatalError() }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect],
                                       owner: self))
    }

    override func mouseEntered(with event: NSEvent) { isHovered = true; onHover?(true) }
    override func mouseExited(with event: NSEvent) { isHovered = false; onHover?(false) }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func mouseDown(with event: NSEvent) { onClick?() }

    override func draw(_ dirtyRect: NSRect) {
        let bg = NSBezierPath(roundedRect: bounds.insetBy(dx: 1, dy: 1), xRadius: 7, yRadius: 7)
        if isSelected {
            NSColor.controlAccentColor.setFill()
            bg.fill()
        } else if isHovered {
            NSColor.quaternaryLabelColor.setFill()
            bg.fill()
        }
        let isDark = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        let tint: NSColor = isSelected ? .white : NSColor(white: isDark ? 0.92 : 0.18, alpha: 1)
        guard let symbol = NSImage(systemSymbolName: tool.symbol, accessibilityDescription: tool.title)?
            .withSymbolConfiguration(.init(pointSize: 15, weight: .regular)) else { return }
        let s = symbol.size
        let rect = CGRect(x: (bounds.width - s.width) / 2, y: (bounds.height - s.height) / 2, width: s.width, height: s.height)
        // Tint by compositing, which resolves dynamic colours (light/dark) at draw time.
        let tinted = NSImage(size: s, flipped: false) { r in
            symbol.draw(in: r)
            tint.set()
            r.fill(using: .sourceAtop)
            return true
        }
        tinted.draw(in: rect)
    }
}

/// Small dark label beside a hovered tool: "Rectangle  [R]".
@MainActor
final class HoverCallout: NSView {
    private let label = NSTextField(labelWithString: "")

    init() {
        super.init(frame: .zero)
        wantsLayer = true
        layer?.backgroundColor = NSColor(white: 0.12, alpha: 0.94).cgColor
        layer?.cornerRadius = 6
        label.translatesAutoresizingMaskIntoConstraints = false
        addSubview(label)
        NSLayoutConstraint.activate([
            label.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 9),
            label.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -9),
            label.topAnchor.constraint(equalTo: topAnchor, constant: 5),
            label.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -5),
        ])
    }

    required init?(coder: NSCoder) { fatalError() }

    // Never intercept clicks meant for the canvas underneath.
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    func show(for button: ToolButton) {
        guard let host = button.window?.contentView else { return }
        let text = NSMutableAttributedString(string: button.tool.title, attributes: [
            .font: NSFont.systemFont(ofSize: 12, weight: .medium), .foregroundColor: NSColor.white,
        ])
        let key = Shortcuts.Action.tools[Tool.allCases.firstIndex(of: button.tool) ?? 0]
        let keyText = Shortcuts.display(for: key)
        if !keyText.isEmpty { text.append(NSAttributedString(string: "   ")) }
        text.append(NSAttributedString(string: keyText.isEmpty ? "" : " \(keyText) ", attributes: [
            .font: NSFont.monospacedSystemFont(ofSize: 11, weight: .semibold),
            .foregroundColor: NSColor.white,
            .backgroundColor: NSColor(white: 1, alpha: 0.22),
        ]))
        label.attributedStringValue = text
        if superview !== host { removeFromSuperview(); host.addSubview(self, positioned: .above, relativeTo: nil) }
        let size = fittingSize
        let b = button.convert(button.bounds, to: host)
        setFrameSize(size)
        setFrameOrigin(CGPoint(x: b.maxX + 6, y: b.midY - size.height / 2))
        alphaValue = 1
        isHidden = false
    }

    func hide() { isHidden = true }
}

/// Pull-down colour chooser with a "None" option: used for Fill and Border.
@MainActor
final class ColorMenuButton: NSPopUpButton {
    var color: NSColor? { didSet { refreshTitle() } }
    var onChange: ((NSColor?) -> Void)?
    var onCustom: (() -> Void)?
    private let caption: String
    private let noneItem = NSMenuItem(title: "None", action: #selector(pick(_:)), keyEquivalent: "")
    /// Whether "None" can be picked, and why not (shown as its tooltip).
    func setNoneAllowed(_ allowed: Bool, reason: String? = nil) {
        noneItem.isEnabled = allowed
        noneItem.toolTip = allowed ? nil : reason
    }
    var noneAllowed: Bool { noneItem.isEnabled }

    init(caption: String, toolTip: String) {
        self.caption = caption
        super.init(frame: .zero, pullsDown: true)
        self.toolTip = toolTip
        (cell as? NSPopUpButtonCell)?.arrowPosition = .arrowAtBottom
        let m = NSMenu()
        m.autoenablesItems = false   // so "None" can be turned off (see setNoneAllowed)
        m.addItem(NSMenuItem(title: caption, action: nil, keyEquivalent: ""))   // title row of a pull-down
        let none = noneItem
        none.image = Self.swatch(nil)
        none.target = self
        m.addItem(none)
        m.addItem(.separator())
        for (i, entry) in Palette.colors.enumerated() {
            let item = NSMenuItem(title: entry.name, action: #selector(pick(_:)), keyEquivalent: "")
            item.image = Self.swatch(entry.color)
            item.tag = i + 1
            item.target = self
            m.addItem(item)
        }
        m.addItem(.separator())
        let custom = NSMenuItem(title: "Custom…", action: #selector(custom(_:)), keyEquivalent: "")
        custom.target = self
        m.addItem(custom)
        menu = m
        refreshTitle()
    }

    required init?(coder: NSCoder) { fatalError() }

    @objc private func pick(_ sender: NSMenuItem) {
        let c: NSColor? = sender.tag == 0 ? nil : Palette.colors[sender.tag - 1].color
        color = c
        onChange?(c)
    }

    @objc private func custom(_ sender: NSMenuItem) { onCustom?() }

    private func refreshTitle() {
        guard let first = menu?.items.first else { return }
        first.title = caption
        first.image = Self.swatch(color)
        synchronizeTitleAndSelectedItem()
    }

    /// 14×14 swatch; "none" is a white square with a red slash.
    static func swatch(_ c: NSColor?) -> NSImage {
        NSImage(size: NSSize(width: 14, height: 14), flipped: false) { r in
            let box = NSBezierPath(roundedRect: r.insetBy(dx: 1, dy: 1), xRadius: 3, yRadius: 3)
            (c ?? .white).setFill()
            box.fill()
            if c == nil {
                let slash = NSBezierPath()
                slash.move(to: CGPoint(x: 3, y: 3))
                slash.line(to: CGPoint(x: 11, y: 11))
                slash.lineWidth = 1.5
                NSColor.systemRed.setStroke()
                slash.stroke()
            }
            NSColor.black.withAlphaComponent(0.3).setStroke()
            box.lineWidth = 1
            box.stroke()
            return true
        }
    }
}
